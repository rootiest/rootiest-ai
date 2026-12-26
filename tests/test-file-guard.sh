#!/usr/bin/env bash
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the MIT License.
#
# Checks for the file-guard hook, with a made-up file name and the payloads of both tools.
# It runs the generated plugins the way each tool does.

# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
LIST=$T/home/.config/file-guard/files
mkdir -p "${LIST%/*}"

begin "generate and install"
OUT=$(python3 "$REPO_ROOT/scripts/generate_plugins.py" --out "$T/out" 2>&1 &&
  clean_env python3 "$REPO_ROOT/scripts/install_agy.py" --dist-dir "$T/out/dist/agy" file-guard 2>&1)
RC=$?
expect_rc 0
CLAUDE_DIR=$T/out/dist/claude-code/file-guard
CLAUDE_HOOK=$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$CLAUDE_DIR/hooks/hooks.json")
AGY_HOOK=$(jq -r '."file-guard".PreToolUse[0].hooks[0].command' "$T/home/.gemini/config/hooks.json")

# claude <tool input> / agy <tool arguments>: run the hook on a call
claude() {
  OUT=$(jq -n --argjson i "$1" '{hook_event_name: "PreToolUse", tool_name: "Any", tool_input: $i}' |
    clean_env CLAUDE_PLUGIN_ROOT="$CLAUDE_DIR" sh -c "$CLAUDE_HOOK" 2>&1)
  RC=$?
}
agy() {
  OUT=$(jq -n --argjson a "$1" '{toolCall: {name: "any", args: $a}, lastUserInput: "dummy-keys.env"}' |
    clean_env sh -c "$AGY_HOOK" 2>&1)
  RC=$?
}
denied() {
  expect_rc 0
  expect_eq "$(jq -r '.hookSpecificOutput.permissionDecision // .decision' <<<"$OUT")" deny "decision"
}
passed() {
  expect_rc 0
  expect_eq "$OUT" "{}" "answer"
}

begin "no list"
claude '{"command": "cat dummy-keys.env"}'
passed
agy '{"CommandLine": "cat dummy-keys.env"}'
passed

printf '# made up\n\n  ~/some/where/dummy-keys.env\nother.key\n' >"$LIST"

for args in '{"command": "cd ~/some/where && cat dummy-keys.env"}' '{"CommandLine": "head other.key"}' \
  '{"file_path": "/x/dummy-keys.env"}' '{"AbsolutePath": "/x/dummy-keys.env.bak"}' \
  '{"pattern": "a", "glob": "dummy-keys.env"}' '{"edits": [{"path": "/x/dummy-keys.env"}]}' \
  '{"command": "cat dummy-\"keys\".env"}' '{"content": {"path": "dummy-keys.env"}}'; do
  begin "refuses $args"
  claude "$args"
  denied
  agy "$args"
  denied
  expect_eq "$(jq -r 'keys | join(" ")' <<<"$OUT")" "decision reason" "agy's fields"
done

for args in '{"command": "ls ~/some/where"}' '{}' \
  '{"file_path": "/x/README.md", "new_string": "keep dummy-keys.env out", "old_string": ""}' \
  '{"TargetFile": "/x/README.md", "CodeContent": "dummy-keys.env"}'; do
  begin "leaves alone $args"
  claude "$args"
  passed
  agy "$args"
  passed
done

begin "leaves an answer alone"
OUT=$(echo '{"toolCall": {"name": "finish", "args": {"errors": ["dummy-keys.env"]}}}' |
  clean_env sh -c "$AGY_HOOK" 2>&1)
RC=$?
passed

for tool in AskUserQuestion ExitPlanMode TaskCreate; do
  begin "leaves alone what $tool says"
  OUT=$(jq -n --arg t "$tool" '{tool_name: $t, tool_input: {plan: "keep dummy-keys.env", subject: "dummy-keys.env",
    questions: [{question: "Open dummy-keys.env?"}]}}' |
    clean_env CLAUDE_PLUGIN_ROOT="$CLAUDE_DIR" sh -c "$CLAUDE_HOOK" 2>&1)
  RC=$?
  passed
done

begin "a list elsewhere"
OUT=$(echo '{"tool_input": {"command": "cat third.pem"}}' |
  clean_env FILE_GUARD_LIST=<(echo third.pem) python3 "$CLAUDE_DIR/scripts/file-guard.py" 2>&1)
RC=$?
denied

begin "reports a call it cannot read"
OUT=$(echo nonsense | clean_env python3 "$CLAUDE_DIR/scripts/file-guard.py" 2>&1)
RC=$?
expect_rc 1
expect_out "file-guard: JSONDecodeError"

begin "a missing script is an error, not a refusal"
OUT=$(echo '{}' | clean_env CLAUDE_PLUGIN_ROOT="$T/nowhere" sh -c "$CLAUDE_HOOK" 2>&1)
RC=$?
expect_rc 1

finish
