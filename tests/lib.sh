# shellcheck shell=bash
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the MIT License.
#
# Shared test setup. Everything runs in a throwaway folder with an empty HOME, no git
# config, no tokens and stub forge CLIs first on PATH, so no real repository, login or
# forge is ever used.

set -u
unset CDPATH

REPO_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
export REPO_ROOT
T=$(mktemp -d) || exit 2
T=$(cd "$T" && pwd -P) || exit 2
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/bin" "$T/home"
cat >"$T/home/gitconfig" <<'EOF'
[user]
	name = Test
	email = test@example.invalid
[init]
	defaultBranch = main
[commit]
	gpgSign = false
EOF

# Run a command with only the test environment. GIT_CEILING_DIRECTORIES keeps git from
# finding a repository above the throwaway folder.
clean_env() {
  env -i PATH="$T/bin:$PATH" HOME="$T/home" TMPDIR="$T" LC_ALL=C STUB="$T" \
    GIT_CONFIG_GLOBAL="$T/home/gitconfig" GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 \
    GIT_CEILING_DIRECTORIES="$(dirname "$T")" "$@"
}

# Write an executable stub named $1 from stdin.
stub() {
  cat >"$T/bin/$1"
  chmod +x "$T/bin/$1"
}

FAILS=0
OUT=
CASE=
SHOWN=
begin() { CASE=$1 OUT='' SHOWN=''; }
fail() {
  FAILS=$((FAILS + 1))
  echo "FAIL [$CASE]: $1" >&2
  # The output, once per run of the tested script
  [ "$OUT" = "$SHOWN" ] || printf '%s\n' "$OUT" | sed 's/^/    | /' >&2
  SHOWN=$OUT
}
expect_rc() { [ "$RC" = "$1" ] || fail "exit code is $RC, expected $1"; }
expect_out() { grep -qF -- "$1" <<<"$OUT" || fail "output lacks: $1"; }
expect_no_out() { ! grep -qF -- "$1" <<<"$OUT" || fail "output has: $1"; }
expect_eq() { [ "$1" = "$2" ] || fail "$3: got '$1', expected '$2'"; }

finish() {
  if [ "$FAILS" -gt 0 ]; then
    echo "$FAILS check(s) failed" >&2
    exit 1
  fi
  echo "ok"
}
