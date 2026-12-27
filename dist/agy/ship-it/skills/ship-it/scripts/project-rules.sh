#!/usr/bin/env bash
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the MIT License.
#
# Prints the named sections of a project's ship-it instructions.
#
#   project-rules.sh <section>...      e.g. project-rules.sh prune-it
#
# Uses the first of AGENTS_ship-it.md, AGENTS/AGENTS_ship-it.md and docs/ship-it.md in the
# repository root. A missing file or section is reported, not an error.
# Exit: 0 printed or reported, 2 usage error or not a git repository.

set -u
unset CDPATH

[ $# -gt 0 ] || { echo "usage: project-rules.sh <section>..." >&2; exit 2; }
root=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$root" ] || {
  echo "project-rules: not inside a git work tree" >&2
  exit 2
}

file=
for f in AGENTS_ship-it.md AGENTS/AGENTS_ship-it.md docs/ship-it.md; do
  if [ -f "$root/$f" ]; then
    file=$f
    break
  fi
done
if [ -z "$file" ]; then
  echo "== Project instructions: none (no ship-it file); use the defaults"
  exit 0
fi

for section in "$@"; do
  # A "## " line inside a fenced code block is not a heading.
  text=$(awk -v want="$section" '
    /^ *(```|~~~)/ { fence = !fence }
    !fence && /^## / {
      name = $0
      sub(/^## +/, "", name)
      sub(/[ \t\r]+$/, "", name)
      on = (name == want)
      next
    }
    on' "$root/$file")
  if [[ $text == *[![:space:]]* ]]; then
    echo "== Project instructions: $file, section '$section'"
    printf '%s\n' "$text"
  else
    echo "== Project instructions: $file has no '$section' section; use the defaults"
  fi
done
