#!/usr/bin/env python3
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the GNU General Public License v3.0 or later.
#
"""PostToolUse hook for Claude Code: watch a background shell and report it when it goes quiet.

Runs in the background (asyncRewake) after every Bash call and exits at once unless the
call left a task running. Otherwise it stays until that task ends, or until the task has
written nothing and used next to no CPU for $TASK_WATCH_MINUTES (15 by default, 0 turns
the hook off). It then prints what it knows and exits 2, which wakes the session, once
per task. Commands matching the regular expression $TASK_WATCH_IGNORE are not watched.

It never stops anything: the session decides. The task's processes are those that write
to its output file, and their children, so no other session's process is ever looked at.
Needs /proc (Linux, WSL); without it the hook does nothing.
"""
import json
import os
import re
import stat
import sys
import time
from pathlib import Path

DEFAULT_MINUTES = 15
GONE_FOLDER_SECONDS = 120  # enough silence when the task's working folder was deleted
BUSY = 0.03  # share of one CPU core; a loop that only sleeps and checks stays below it
FEWEST_TICKS = 5  # CPU time is counted in ticks, too coarse to judge a share by fewer
PROC = Path("/proc")


def quiet_limit() -> float:
    try:
        return float(os.environ.get("TASK_WATCH_MINUTES") or DEFAULT_MINUTES) * 60
    except ValueError:
        return DEFAULT_MINUTES * 60


def ignored(command: str) -> bool:
    pattern = os.environ.get("TASK_WATCH_IGNORE")
    if not pattern:
        return False
    try:
        return re.search(pattern, command) is not None
    except re.error:
        return pattern in command


def writes_to(pid: int, target: str) -> bool:
    try:
        for fd in (PROC / str(pid) / "fd").iterdir():
            # The link's own mode tells how the file is open: a reader such as `tail` does not count
            if os.readlink(fd) == target and fd.lstat().st_mode & stat.S_IWUSR:
                return True
    except OSError:  # ended meanwhile, or another user's
        pass
    return False


def task_processes(target: str) -> "dict[int, tuple[str, int]]":
    """pid -> (name, CPU ticks with those of finished children) of the task's processes."""
    table = {}
    for entry in PROC.iterdir():
        if entry.name.isdigit():
            try:
                head, _, tail = (entry / "stat").read_text(errors="replace").rpartition(")")
            except OSError:
                continue
            fields = tail.split()  # from the state, field 3 in proc(5)
            if fields[0] != "Z":
                table[int(entry.name)] = (head.partition("(")[2], int(fields[1]), sum(map(int, fields[11:15])))
    skip = {os.getpid(), os.getppid()}
    found = {pid for pid in table if pid not in skip and writes_to(pid, target)}
    grew = bool(found)
    while grew:
        children = {pid for pid, (_, parent, _) in table.items() if parent in found} - found - skip
        found |= children
        grew = bool(children)
    return {pid: (table[pid][0], table[pid][2]) for pid in sorted(found)}


def folder_gone(pids) -> bool:
    for pid in pids:
        try:
            if os.readlink(PROC / str(pid) / "cwd").endswith(" (deleted)"):
                return True
        except OSError:
            pass
    return False


def duration(seconds: float) -> str:
    minutes = round(seconds / 60)
    return f"{minutes // 60} h {minutes % 60} min" if minutes >= 60 else f"{minutes} min"


def report(task: str, command: str, output: str, processes: dict, gone: bool, age: float, quiet: float) -> str:
    names = ", ".join(f"{name} ({pid})" for pid, (name, _) in list(processes.items())[:8])
    shown = command if len(command) <= 500 else command[:500] + " ..."
    return "\n".join([
        f"task-watch: background task {task} looks stuck or left over. It has written nothing and used next to "
        f"no CPU for {duration(quiet)}; it started {duration(age)} ago.",
        f"Command: {shown}",
        f"Processes: {names}",
        f"Output: {output}",
        *(["Its working folder was deleted."] if gone else []),
        "Decide from what you started it for, checking first (read-only) whether what it waits for still exists:",
        "- Its work is finished, or it can never finish: stop this task and tell the user in one line.",
        "- It is meant to keep running, or is still working or waiting for something real: leave it and carry on.",
        "- You can't tell: tell the user its age and purpose, and ask.",
        f"Stop it only by its task id ({task}), or by the process ids above if the task is already closed; never by "
        "name, and nothing else. If you start it again, give it a time limit. This is the only report for this task.",
    ])


def main() -> int:
    call = json.load(sys.stdin)
    response = call.get("tool_response")
    if not isinstance(response, dict):
        return 0
    task, output = response.get("backgroundTaskId"), response.get("backgroundOutputPath")
    command = str((call.get("tool_input") or {}).get("command") or "")
    limit = quiet_limit()
    if not task or not output or limit <= 0 or not (PROC / "self" / "stat").exists() or ignored(command):
        return 0

    target = os.path.realpath(output)
    session = os.getppid()
    interval = min(60.0, limit / 5)
    ticks_per_second = os.sysconf("SC_CLK_TCK")
    # The monotonic clock stands still while the computer sleeps, so that is not taken for silence
    started = last_check = quiet_since = time.monotonic()
    last_output, last_ticks = None, 0
    while True:
        processes = task_processes(target)
        if not processes or os.getppid() != session:  # the task or the session ended
            return 0
        now = time.monotonic()
        try:
            info = os.stat(target)
            written = (info.st_size, info.st_mtime_ns)
        except OSError:
            written = None
        ticks = sum(used for _, used in processes.values())
        busy = ticks - last_ticks > max(FEWEST_TICKS, BUSY * ticks_per_second * (now - last_check))
        if written != last_output or busy:
            quiet_since = now
        last_output, last_ticks, last_check = written, ticks, now

        quiet, gone = now - quiet_since, folder_gone(processes)
        if quiet >= (min(limit, GONE_FOLDER_SECONDS) if gone else limit):
            print(report(task, command, output, processes, gone, now - started, quiet), file=sys.stderr)
            return 2
        time.sleep(interval)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as error:  # exit 2 would wake the session
        print(f"task-watch: {type(error).__name__}: {error}", file=sys.stderr)
        sys.exit(1)
