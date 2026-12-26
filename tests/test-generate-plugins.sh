#!/usr/bin/env bash
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the MIT License.
#
# Generates the plugins into a throwaway folder and checks that ship-it arrives whole in
# every place it is installed from.

# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
SRC=$REPO_ROOT/plugins/ship-it

begin "generate"
OUT=$(python3 "$REPO_ROOT/scripts/generate_plugins.py" --out "$T/out" 2>&1)
RC=$?
expect_rc 0

for skill in "$SRC"/skills/*/; do
  name=$(basename "$skill")
  for plugin in claude-code/ship-it claude-code/rootiest-ai-all agy/ship-it agy/rootiest-ai-all; do
    begin "$name in $plugin"
    OUT=$(diff -r "$skill" "$T/out/dist/$plugin/skills/$name" 2>&1) || fail "differs from the source"
  done
done

begin "version"
version() { python3 -c 'import json, sys; print(json.load(open(sys.argv[1]))["version"])' "$1"; }
expect_eq "$(version "$T/out/dist/claude-code/ship-it/.claude-plugin/plugin.json")" \
  "$(version "$SRC/plugin.json")" "generated version"

# ── Hook scripts and name clashes, with made-up plugins ──────────────────────

# plugin <name> [plugin.json fields]: a plugin in the made-up source
plugin() {
  mkdir -p "$T/src/plugins/$1"
  echo "{\"name\": \"$1\", \"description\": \"d\"${2:+, $2}}" >"$T/src/plugins/$1/plugin.json"
}
# skill <plugin> <name>
skill() {
  mkdir -p "$T/src/plugins/$1/skills/$2"
  printf -- '---\nname: %s\ndescription: d\n---\n' "$2" >"$T/src/plugins/$1/skills/$2/SKILL.md"
}
# hook <plugin> <command>
hook() {
  jq -n --arg c "$2" '{PreToolUse: [{matcher: "*", hooks: [{type: "command", command: $c}]}],
    Stop: [{hooks: [{type: "command", command: $c}]}]}' >"$T/src/plugins/$1/hooks.json"
}
generate() {
  OUT=$(python3 "$REPO_ROOT/scripts/generate_plugins.py" --source "$T/src" --out "$T/made" "$@" 2>&1)
  RC=$?
}
start() { begin "$1"; rm -rf "$T/src" "$T/made"; }

start "ships hook scripts to both tools"
plugin guard
# shellcheck disable=SC2016 # the variable is for the tool that runs the hook
hook guard '"${CLAUDE_PLUGIN_ROOT}/scripts/run.sh"'
mkdir "$T/src/plugins/guard/scripts"
printf '#!/bin/sh\n' >"$T/src/plugins/guard/scripts/run.sh"
chmod +x "$T/src/plugins/guard/scripts/run.sh"
generate
expect_rc 0
for tool in claude-code agy; do
  [ -x "$T/made/dist/$tool/guard/scripts/run.sh" ] || fail "no executable script for $tool"
done
# shellcheck disable=SC2016
{
  expect_eq "$(jq -r '.hooks.PreToolUse[0].hooks[0].command' "$T/made/dist/claude-code/guard/hooks/hooks.json")" \
    '"${CLAUDE_PLUGIN_ROOT}/scripts/run.sh"' "command for Claude Code"
  expect_eq "$(jq -r '.guard | .PreToolUse[0].hooks[0].command, .Stop[0].command' "$T/made/dist/agy/guard/hooks.json" | uniq)" \
    '"${PLUGIN_ROOT}/scripts/run.sh"' "commands for agy"
}

start "rejects scripts without hooks"
plugin lonely
mkdir "$T/src/plugins/lonely/scripts"
generate --check
expect_rc 1
expect_out "scripts/ is for hooks.json"

start "rejects variables agy does not have"
plugin server
# shellcheck disable=SC2016
echo '{"mcpServers": {"s": {"command": "${CLAUDE_PLUGIN_ROOT}/s"}}}' >"$T/src/plugins/server/mcp.json"
generate --check
expect_rc 1
expect_out "plugins/server/mcp.json: agy has no"
plugin server '"targets": ["claude-code"]'
generate --check
expect_rc 0

start "finds two skills with the same name"
plugin one
skill one same
plugin two
skill two same
generate --check
expect_rc 1
expect_out "skill 'same' is in both plugins/one and plugins/two"

start "allows the same name for different tools"
plugin one '"targets": ["claude-code"]'
skill one same
plugin two '"targets": ["agy"]'
skill two same
generate --check
expect_rc 0
generate
expect_rc 0

start "--install-local fails when agy's part does"
plugin one
skill one same
mkdir -p "$T/home/.gemini/config/skills/same"
OUT=$(clean_env python3 "$REPO_ROOT/scripts/generate_plugins.py" --source "$T/src" --out "$T/made" --install-local 2>&1)
RC=$?
expect_rc 1
expect_out "was not installed by this script"

finish
