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

finish
