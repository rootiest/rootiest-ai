#!/usr/bin/env python3
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the GNU General Public License v3.0 or later.
#
"""PreToolUse hook for Claude Code and agy: refuse tool calls that name a listed file.

The list is $FILE_GUARD_LIST, else $XDG_CONFIG_HOME/file-guard/files (~/.config by
default): one file name per line, "#" starts a comment line. Of a path, only the last
part counts, so a call is refused from any folder. Without a list nothing is refused.

A call is refused when any of its arguments contains the name, whatever the command.
Text being written, descriptions, and the agent's answers, questions and plans are not
looked at, so they may mention the file. A search or copy of the whole folder does not name the file and is not caught:
add the tool's own deny rules for the path too.

Prints a refusal in the calling tool's format, or {} for "no opinion", which leaves the
normal permission checks in charge. Exits 1 when the call or the list cannot be read;
both tools then report the error and carry on. hooks.json turns every other failure into
exit 1 too, because Claude Code takes the 2 of a missing script for a refusal.
"""
import json
import os
import sys
from pathlib import Path

# Arguments that hold prose or file content, in lowercase without underscores.
TEXT_ARGUMENTS = {
    "body", "codecontent", "content", "contents", "description", "instruction", "message", "newsource",
    "newstring", "oldstring", "prompt", "replacementcontent", "summary", "targetcontent", "title", "toolaction",
    "toolsummary",
}
# Tools of agy and Claude Code whose arguments are the agent's own words: answers, questions, plans and task lists.
ANSWER_TOOLS = {
    "finish", "ask_question", "notify_user",
    "StructuredOutput", "AskUserQuestion", "ExitPlanMode", "TaskCreate", "TaskUpdate", "TodoWrite",
}


def guarded_names() -> list[str]:
    config = os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config"
    path = Path(os.environ.get("FILE_GUARD_LIST") or Path(config) / "file-guard" / "files")
    if not path.exists():
        return []
    lines = (line.strip() for line in path.read_text(encoding="utf-8").splitlines())
    return [Path(line).name for line in lines if line and not line.startswith("#") and Path(line).name]


def strings(value):
    """Every string in the arguments, except prose and file content."""
    if isinstance(value, str):
        yield value
    elif isinstance(value, list):
        for item in value:
            yield from strings(item)
    elif isinstance(value, dict):
        for key, item in value.items():
            if not (isinstance(item, str) and key.lower().replace("_", "") in TEXT_ARGUMENTS):
                yield from strings(item)


def main() -> int:
    call = json.load(sys.stdin)
    from_agy = "toolCall" in call
    arguments = call["toolCall"].get("args") if from_agy else call.get("tool_input")

    if (call["toolCall"].get("name") if from_agy else call.get("tool_name")) in ANSWER_TOOLS:
        arguments = None

    text = "\n".join(strings(arguments))
    text += "\n" + text.translate(str.maketrans("", "", "'\"\\"))  # the name with shell quoting taken out
    named = next((name for name in guarded_names() if name in text), None)

    if named is None:
        answer = {}
    else:
        reason = (
            f"This call names {named}, which is on the user's list of files agents must not open. "
            "Do not reach it another way. If the task needs it, say so and let the user do that step."
        )
        answer = {"decision": "deny", "reason": reason} if from_agy else {
            "hookSpecificOutput": {
                "hookEventName": "PreToolUse",
                "permissionDecision": "deny",
                "permissionDecisionReason": reason,
            }
        }
    json.dump(answer, sys.stdout)
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as e:
        print(f"file-guard: {type(e).__name__}: {e}", file=sys.stderr)
        sys.exit(1)
