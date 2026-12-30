#!/usr/bin/env bash
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the MIT License.
#
# Checks for the task-watch hook on real background processes, with a limit of a few
# seconds instead of minutes. The cases run at the same time, since each has to wait.

# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"

if [ ! -e /proc/self/stat ]; then
  echo "skipped: needs /proc"
  exit 0
fi

begin "generate"
OUT=$(python3 "$REPO_ROOT/scripts/generate_plugins.py" --out "$T/out" 2>&1)
RC=$?
expect_rc 0
PLUGIN=$T/out/dist/claude-code/task-watch
HOOK=$(jq -r '.hooks.PostToolUse[0].hooks[0].command' "$PLUGIN/hooks/hooks.json")
expect_eq "$(jq -r '.hooks.PostToolUse[0].hooks[0].asyncRewake' "$PLUGIN/hooks/hooks.json")" true "wakes the session"
[ ! -e "$T/out/dist/agy/task-watch" ] || fail "built for agy"

# hook <case> <command> [VAR=value...]: run the hook for a task whose output is <case>.output
hook() {
  local name=$1 command=$2
  shift 2
  jq -n --arg c "$command" --arg id "$name" --arg o "$T/$name.output" '{hook_event_name: "PostToolUse",
    tool_name: "Bash", tool_input: {command: $c},
    tool_response: {stdout: "", backgroundTaskId: $id, backgroundOutputPath: $o}}' |
    clean_env CLAUDE_PLUGIN_ROOT="$PLUGIN" TASK_WATCH_MINUTES=0.05 "$@" \
      timeout 12 sh -c "$HOOK" >"$T/$name.out" 2>&1
  echo "$?" >"$T/$name.rc"
}
# watch <case> <command> [VAR=value...]: start the command as a task and the hook on it
watch() {
  mkdir -p "$T/$1.dir"
  (cd "$T/$1.dir" && exec bash -c "$2" >"$T/$1.output" 2>&1 </dev/null) &
  TASKS+=("$!")
  hook "$@" &
  HOOKS+=("$!")
}
result() {
  begin "$1"
  OUT=$(cat "$T/$1.out")
  RC=$(cat "$T/$1.rc")
}
TASKS=() HOOKS=()

# Every command ends by itself after a while, in case the test is interrupted
watch silent 'sleep 20; true'
watch loop 'for _ in $(seq 40); do sleep 0.5; done'
watch talking 'for _ in $(seq 100); do echo x; sleep 0.2; done'
watch working 'timeout 20 sh -c "while :; do :; done"'
watch child 'timeout 20 sh -c "while :; do :; done" >/dev/null 2>&1; true'
watch finished 'sleep 1'
watch ignored 'sleep 20; true' TASK_WATCH_IGNORE='^sleep [0-9]+'
watch off 'sleep 20; true' TASK_WATCH_MINUTES=0
watch gone 'rmdir "$PWD"; sleep 20; true'
# Someone reading the output of a finished task is not the task
echo finished >"$T/reader.output"
(exec tail -f "$T/reader.output" >/dev/null) &
TASKS+=("$!")
hook reader 'true' &
HOOKS+=("$!")
wait "${HOOKS[@]}"

for name in silent loop gone; do
  result "$name"
  expect_rc 2
  expect_out "background task $name looks stuck"
  expect_out "Command: "
  expect_out "Processes: bash ("
done
expect_out "Its working folder was deleted."
result silent
expect_no_out "folder was deleted"

# Still watching when `timeout` ended the hook
for name in talking working child; do
  result "$name"
  expect_rc 124
  expect_eq "$OUT" "" "output"
done
for name in finished ignored off reader; do
  result "$name"
  expect_rc 0
  expect_eq "$OUT" "" "output"
done

begin "never stops the task"
kill -0 "${TASKS[0]}" 2>/dev/null || fail "the silent task is gone"
for pid in "${TASKS[@]}"; do
  pkill -P "$pid" 2>/dev/null
  kill "$pid" 2>/dev/null
done

# run_hook <input>: a call that leaves nothing to watch
run_hook() {
  OUT=$(printf '%s' "$1" | clean_env CLAUDE_PLUGIN_ROOT="$PLUGIN" timeout 5 sh -c "$HOOK" 2>&1)
  RC=$?
}
for input in '{"tool_input": {"command": "ls"}, "tool_response": {"stdout": "x"}}' \
  '{"tool_input": {"command": "ls"}, "tool_response": "x"}' '{}'; do
  begin "nothing in the background: $input"
  run_hook "$input"
  expect_rc 0
  expect_eq "$OUT" "" "output"
done

begin "an error does not wake the session"
run_hook nonsense
expect_rc 1
PLUGIN=$T/nowhere run_hook '{}'
expect_rc 1

finish
