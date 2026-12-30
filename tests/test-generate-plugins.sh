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

# ── Version-bump checks with --since, in throwaway git repositories ──────────

git_plugin() {
  local repo=$1 name=$2 ver=$3
  mkdir -p "$T/$repo/plugins/$name/skills/$name"
  printf '{"name": "%s", "description": "d", "version": "%s"}\n' "$name" "$ver" >"$T/$repo/plugins/$name/plugin.json"
  printf -- '---\nname: %s\ndescription: d\n---\n' "$name" >"$T/$repo/plugins/$name/skills/$name/SKILL.md"
}
g() { clean_env git -C "$T/$1" "${@:2}"; }
commit_all() {
  g "$1" add -A
  g "$1" commit -qm "$2"
}
init_repo() {
  begin "$1"
  rm -rf "$T/repo" "$T/bare.git" "$T/shallow"
  mkdir -p "$T/repo"
  g repo init -q
  git_plugin repo alpha 1.0.0
  git_plugin repo beta 1.0.0
  commit_all repo "init"
  g repo switch -qc feat
}
check_since() {
  OUT=$(clean_env python3 "$REPO_ROOT/scripts/generate_plugins.py" --source "$T/repo" --check --since "$1" 2>&1)
  RC=$?
}

init_repo "since: unchanged"
check_since main
expect_rc 0

init_repo "since: changed without bump"
printf 'updated\n' >>"$T/repo/plugins/alpha/skills/alpha/SKILL.md"
printf 'updated\n' >>"$T/repo/plugins/beta/skills/beta/SKILL.md"
commit_all repo "touch plugins without bump"
check_since main
expect_rc 1
expect_out "plugins/alpha/plugin.json: version is still 1.0.0; bump 'version' in plugins/alpha/plugin.json"
expect_out "plugins/beta/plugin.json: version is still 1.0.0; bump 'version' in plugins/beta/plugin.json"

init_repo "since: changed with bump (merge-base ignores newer main)"
printf 'updated\n' >>"$T/repo/plugins/alpha/skills/alpha/SKILL.md"
git_plugin repo alpha 1.0.1
commit_all repo "bump alpha"
g repo switch -q main
printf 'main update\n' >>"$T/repo/plugins/beta/skills/beta/SKILL.md"
git_plugin repo beta 1.0.1
commit_all repo "bump beta on main"
g repo switch -q feat
check_since main
expect_rc 0

init_repo "since: 1.9.0 to 1.10.0"
g repo switch -q main
git_plugin repo alpha 1.9.0
commit_all repo "set 1.9.0"
g repo switch -qc feat2
printf 'updated\n' >>"$T/repo/plugins/alpha/skills/alpha/SKILL.md"
git_plugin repo alpha 1.10.0
commit_all repo "bump to 1.10.0"
check_since main
expect_rc 0

init_repo "since: lower version fails with its own message"
g repo switch -q main
git_plugin repo alpha 1.10.0
commit_all repo "set 1.10.0"
g repo switch -qc feat2
printf 'updated\n' >>"$T/repo/plugins/alpha/skills/alpha/SKILL.md"
git_plugin repo alpha 1.9.0
commit_all repo "downgrade to 1.9.0"
check_since main
expect_rc 1
expect_out "plugins/alpha/plugin.json: version 1.9.0 is lower than 1.10.0"
expect_no_out "is still"

init_repo "since: new plugin passes"
git_plugin repo gamma 0.1.0
commit_all repo "add gamma"
check_since main
expect_rc 0

init_repo "since: deleted plugin passes"
g repo rm -qr plugins/alpha
commit_all repo "remove alpha"
check_since main
expect_rc 0

init_repo "since: renamed file requires bump"
g repo switch -q main
printf 'note\n' >"$T/repo/plugins/alpha/skills/alpha/note.txt"
commit_all repo "add note"
g repo switch -qc feat2
g repo mv plugins/alpha/skills/alpha/note.txt plugins/alpha/skills/alpha/renamed.txt
commit_all repo "rename note"
check_since main
expect_rc 1
expect_out "plugins/alpha/plugin.json: version is still 1.0.0"
git_plugin repo alpha 1.0.1
commit_all repo "bump after rename"
check_since main
expect_rc 0

init_repo "since: only generated files outside plugins/ changed"
OUT=$(clean_env python3 "$REPO_ROOT/scripts/generate_plugins.py" --source "$T/repo" --out "$T/repo" 2>&1)
RC=$?
expect_rc 0
commit_all repo "generate dist"
check_since main
expect_rc 0

init_repo "since: unknown ref fails"
check_since no-such-branch
expect_rc 1
expect_out "unknown git ref"

init_repo "since: missing history in shallow clone fails"
printf 'feat\n' >>"$T/repo/plugins/alpha/skills/alpha/SKILL.md"
commit_all repo "feat change"
g repo switch -q main
printf 'main\n' >>"$T/repo/plugins/beta/skills/beta/SKILL.md"
commit_all repo "main change"
g . clone -q --bare "$T/repo" "$T/bare.git"
g . clone -q --depth 1 "file://$T/bare.git" "$T/shallow"
g shallow fetch -q --depth 1 origin feat
g shallow checkout -q FETCH_HEAD
OUT=$(clean_env python3 "$REPO_ROOT/scripts/generate_plugins.py" --source "$T/shallow" --check --since origin/main 2>&1)
RC=$?
expect_rc 1
expect_out "merge base"

begin "since: requires --check and a git repository"
OUT=$(clean_env python3 "$REPO_ROOT/scripts/generate_plugins.py" --source "$T/repo" --since main 2>&1)
RC=$?
expect_rc 1
expect_out "--since requires --check"
rm -rf "$T/src"
plugin one '"version": "1.0.0"'
OUT=$(clean_env python3 "$REPO_ROOT/scripts/generate_plugins.py" --source "$T/src" --check --since main 2>&1)
RC=$?
expect_rc 1
expect_out "cannot inspect git history"

begin "a plugin's targets cover its hooks"
rm -rf "$T/src" "$T/targets"
plugin one '"targets": ["claude-code"]'
hook one 'true'
plugin two '"targets": ["agy"]'
hook two 'true'
cp "$REPO_ROOT/manifest.yaml" "$T/src/"
OUT=$(clean_env python3 "$REPO_ROOT/scripts/generate_plugins.py" --source "$T/src" --out "$T/targets" 2>&1)
RC=$?
expect_rc 0
[ -e "$T/targets/dist/claude-code/one/hooks/hooks.json" ] || fail "one lacks its hooks for claude-code"
[ -e "$T/targets/dist/agy/two/hooks.json" ] || fail "two lacks its hooks for agy"
[ ! -e "$T/targets/dist/agy/one" ] || fail "one is built for agy"
[ ! -e "$T/targets/dist/claude-code/two" ] || fail "two is built for claude-code"
expect_eq "$(jq -r '.plugins[].name' "$T/targets/.claude-plugin/marketplace.json")" one "marketplace"

finish
