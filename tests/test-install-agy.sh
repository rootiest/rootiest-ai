#!/usr/bin/env bash
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the MIT License.
#
# Checks for scripts/install_agy.py, with made-up builds and an empty home folder.

# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
DIST=$T/dist/agy
CONFIG=$T/home/.gemini/config

# skill <plugin> <name>
skill() {
  mkdir -p "$DIST/$1/skills/$2"
  echo "$2" >"$DIST/$1/skills/$2/SKILL.md"
}
# mcp <plugin> <server> <command>
mcp() {
  mkdir -p "$DIST/$1"
  jq -n --arg s "$2" --arg c "$3" '{mcpServers: {($s): {command: $c}}}' >"$DIST/$1/mcp_config.json"
}
# hooks <plugin> <command>
hooks() {
  mkdir -p "$DIST/$1"
  jq -n --arg p "$1" --arg c "$2" '{($p): {Stop: [{type: "command", command: $c}]}}' >"$DIST/$1/hooks.json"
}
install() {
  OUT=$(clean_env python3 "$REPO_ROOT/scripts/install_agy.py" --dist-dir "$DIST" "$@" 2>&1)
  RC=$?
}
names() { find "$CONFIG/skills" -mindepth 1 -printf '%f\n' 2>/dev/null | sort | paste -sd' '; }
servers() { jq -r '.mcpServers | keys | join(" ")' "$CONFIG/mcp_config.json"; }
groups() { jq -r 'keys | join(" ")' "$CONFIG/hooks.json"; }

# Plugin a with two skills, a server and a hook, and plugin b with a skill.
setup() {
  begin "$1"
  rm -rf "$DIST" "$CONFIG"
  mkdir -p "$CONFIG/skills"
  skill a one
  skill a two
  mcp a server-a run-a
  hooks a run-hook
  skill b three
}

setup "installs every plugin"
install --all
expect_rc 0
expect_eq "$(names)" "one three two" "skills"
expect_eq "$(readlink "$CONFIG/skills/one")" "$DIST/a/skills/one" "link"
expect_eq "$(servers)" server-a "servers"
expect_eq "$(groups)" a "hook groups"
install --all
expect_rc 0
expect_eq "$(names)" "one three two" "skills after a second run"

setup "removes what the build no longer has, and nothing else"
mkdir "$CONFIG/skills/mine" "$T/elsewhere"
ln -s "$T/elsewhere" "$CONFIG/skills/linked"
echo '{"mcpServers": {"mine": {"command": "x"}}, "other": 1}' >"$CONFIG/mcp_config.json"
echo '{"mine": {}}' >"$CONFIG/hooks.json"
install --all
expect_rc 0
rm -r "$DIST/a"
skill c four
install --all
expect_rc 0
expect_eq "$(names)" "four linked mine three" "skills"
expect_eq "$(servers)" mine "servers"
expect_eq "$(jq .other "$CONFIG/mcp_config.json")" 1 "other settings"
expect_eq "$(groups)" mine "hook groups"

setup "a named plugin only cleans up after itself"
install --all
rm -r "$DIST/a/skills/two" "$DIST/b"
install a
expect_rc 0
expect_eq "$(names)" "one three" "skills"

setup "follows a skill to another plugin"
install --all
mv "$DIST/a/skills/two" "$DIST/b/skills/two"
install --all
expect_rc 0
expect_eq "$(readlink "$CONFIG/skills/two")" "$DIST/b/skills/two" "link"

setup "keeps an entry that was replaced after the install"
install --all
ln -sfn "$T/home" "$CONFIG/skills/two"
mcp a server-a changed
cp "$DIST/a/mcp_config.json" "$CONFIG/mcp_config.json"
rm -r "$DIST/a"
install --all
expect_rc 0
expect_out "kept skills 'two'"
expect_out "kept mcp 'server-a'"
expect_eq "$(names)" "three two" "skills"
expect_eq "$(servers)" server-a "servers"

setup "stops before any change when a skill is in the way"
ln -s "$T/home" "$CONFIG/skills/three"
install --all
expect_rc 1
expect_out "was not installed by this script"
expect_eq "$(names)" three "skills"
expect_eq "$(readlink "$CONFIG/skills/three")" "$T/home" "link"

setup "keeps a server and a hook it did not install"
echo '{"mcpServers": {"server-a": {"command": "mine"}}}' >"$CONFIG/mcp_config.json"
echo '{"a": {"enabled": false}}' >"$CONFIG/hooks.json"
install --all
expect_rc 0
expect_out "kept mcp 'server-a'"
expect_out "kept hooks 'a'"
expect_eq "$(jq -r '.mcpServers["server-a"].command' "$CONFIG/mcp_config.json")" mine "command"
expect_eq "$(jq -c . "$CONFIG/hooks.json")" '{"a":{"enabled":false}}' "hooks"
install --all --uninstall
expect_rc 0
expect_eq "$(names)" "" "skills after the uninstall"
expect_eq "$(servers)" server-a "servers after the uninstall"

setup "adopts an install from before the record"
install --all
rm "$CONFIG/rootiest-ai-installed.json"
install --all
expect_rc 0
rm -r "$DIST/a"
install --all
expect_eq "$(names)" three "skills"
expect_eq "$(servers)" "" "servers"

setup "follows a skill to another plugin without a record"
install --all
rm "$CONFIG/rootiest-ai-installed.json"
mv "$DIST/a/skills/two" "$DIST/b/skills/two"
install --all
expect_rc 0
expect_eq "$(readlink "$CONFIG/skills/two")" "$DIST/b/skills/two" "link"

setup "updates a server it installed"
install --all
mcp a server-a newer
install --all
expect_rc 0
expect_eq "$(jq -r '.mcpServers["server-a"].command' "$CONFIG/mcp_config.json")" newer "command"

setup "keeps a server and a hook that were changed since"
install --all
jq '.mcpServers["server-a"].disabled = true' "$CONFIG/mcp_config.json" >"$T/edited" && cp "$T/edited" "$CONFIG/mcp_config.json"
jq '.a.enabled = false' "$CONFIG/hooks.json" >"$T/edited" && cp "$T/edited" "$CONFIG/hooks.json"
mcp a server-a newer
install --all
expect_rc 0
expect_out "kept mcp 'server-a'"
expect_eq "$(jq -c '.mcpServers["server-a"]' "$CONFIG/mcp_config.json")" '{"command":"run-a","disabled":true}' "server"
expect_eq "$(jq .a.enabled "$CONFIG/hooks.json")" false "hook switch"

setup "keeps what another build installed"
install --all
mkdir -p "$T/other/b/skills"
cp -R "$DIST/b/skills/three" "$T/other/b/skills/"
DIST=$T/other install --all
expect_rc 0
expect_eq "$(names)" "one three two" "skills"
expect_eq "$(servers)" server-a "servers"
rm -r "$DIST"
DIST=$T/other install --all
expect_rc 0
expect_eq "$(names)" three "skills once the other build is gone"

setup "keeps the config's link and permissions"
echo '{"other": 1, "mcpServers": null}' >"$T/elsewhere.json"
chmod 600 "$T/elsewhere.json"
ln -s "$T/elsewhere.json" "$CONFIG/mcp_config.json"
install --all
expect_rc 0
expect_eq "$(readlink "$CONFIG/mcp_config.json")" "$T/elsewhere.json" "link"
expect_eq "$(stat -c %a "$T/elsewhere.json")" 600 "permissions"
expect_eq "$(servers)" server-a "servers"

setup "keeps the config when it cannot be written in full"
echo '{"other": 1}' >"$CONFIG/mcp_config.json"
mcp a server-a "$(printf '%05000d' 0)"
OUT=$(ulimit -f 1; trap '' XFSZ; clean_env python3 "$REPO_ROOT/scripts/install_agy.py" --dist-dir "$DIST" --all 2>&1)
RC=$?
expect_rc 1
expect_eq "$(jq -c . "$CONFIG/mcp_config.json")" '{"other":1}' "config"
expect_eq "$(find "$CONFIG" -name '.*.json.*')" "" "leftover files"

for damage in '{"skills": []}' '{"skills": {"one": "x"}}' '{"ski'; do
  setup "changes nothing with a damaged record: $damage"
  echo "$damage" >"$CONFIG/rootiest-ai-installed.json"
  install --all
  expect_rc 1
  expect_out "error: "
  expect_no_out "Traceback"
  expect_eq "$(names)" "" "skills"
done

setup "waits for another run"
flock "$CONFIG" sleep 1 &
sleep 0.3
install --all
expect_rc 0
kill -0 $! 2>/dev/null && [ "$(jobs -r | wc -l)" != 0 ] && fail "did not wait"
wait

setup "the record holds no server settings"
mcp a server-a sample-token
install --all
expect_eq "$(grep -c sample-token "$CONFIG/mcp_config.json")" 1 "the config"
expect_eq "$(grep -c sample-token "$CONFIG/rootiest-ai-installed.json")" 0 "the record"

setup "uninstalls a plugin that is no longer built"
install --all
rm -r "$DIST/a"
install --uninstall a
expect_rc 0
expect_eq "$(names)" three "skills"
expect_eq "$(groups)" "" "hook groups"
install --uninstall never
expect_rc 1

setup "uninstalls everything without a build"
install --all
rm -r "$DIST"
mkdir "$DIST"
install --all --uninstall
expect_rc 0
expect_eq "$(names)" "" "skills"

setup "an empty build removes nothing"
install --all
rm -r "$DIST"
mkdir "$DIST"
install --all
expect_rc 1
expect_eq "$(names)" "one three two" "skills"

setup "fills in the plugin's folder in hooks"
# shellcheck disable=SC2016 # the variable is for the installer
hooks a 'python3 "${PLUGIN_ROOT}/scripts/x.py"'
install --all
expect_rc 0
expect_eq "$(jq -r '.a.Stop[0].command' "$CONFIG/hooks.json")" "python3 \"$DIST/a/scripts/x.py\"" "command"

finish
