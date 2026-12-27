#!/usr/bin/env bash
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the MIT License.
#
# Prints, in one go, what push-it needs to choose a base, a scope and a PR: the project's
# push-it section, the branches, the changed files, and the forge's PRs and labels. It
# fetches origin and changes nothing else.
#
#   push-preflight.sh
#
# The forge part needs jq and gh (github.com) or gt (Gitea); without them it says so.
# Exit: 0 printed, 1 the fetch failed or there is no default branch, 2 not a git repository.

set -u
unset CDPATH

MAX_FILES=100

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 2
root=$(git rev-parse --show-toplevel 2>/dev/null) && [ -n "$root" ] || {
  echo "push-preflight: not inside a git work tree" >&2
  exit 2
}
cd "$root" || exit 2

# Print stdin, cut after $1 lines with a note of how many are missing.
cap() { awk -v max="$1" 'NR <= max; END { if (NR > max) print "... " NR - max " more line(s) not shown" }'; }

bash "$here/../../ship-it/scripts/project-rules.sh" push-it

# ── Branches ─────────────────────────────────────────────────────────────────

git fetch --quiet origin || { echo "push-preflight: 'git fetch origin' failed" >&2; exit 1; }
ref=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD) || {
  git remote set-head origin --auto >/dev/null 2>&1
  ref=$(git symbolic-ref --quiet --short refs/remotes/origin/HEAD) || {
    echo "push-preflight: cannot determine origin's default branch" >&2
    exit 1
  }
}
default=${ref#origin/}
current=$(git branch --show-current)

echo
echo "== Branches"
echo "repository root: $root"
echo "default branch: $default"
echo "current branch: ${current:-(detached HEAD)}"
if [ -n "$current" ]; then
  echo "upstream: $(git rev-parse --abbrev-ref '@{upstream}' 2>/dev/null || echo none)"
fi
echo "HEAD is $(git rev-list --count "HEAD..origin/$default") commit(s) behind origin/$default"
echo "commits on HEAD that origin/$default lacks:"
git log --format='  %h %an: %s' "origin/$default..HEAD" | cap 30
if [ "$current" != "$default" ] && git show-ref --verify --quiet "refs/heads/$default"; then
  echo "commits on local $default that origin/$default lacks:"
  git log --format='  %h %an: %s' "origin/$default..refs/heads/$default" | cap 30
fi

# ── Changes ──────────────────────────────────────────────────────────────────

echo
if git diff --cached --quiet; then
  echo "== Changes (nothing staged)"
else
  echo "== Changes (some are STAGED: the scope is the staged changes only)"
fi
git status --porcelain --untracked-files=all | cap "$MAX_FILES"
echo "-- unstaged"
git diff --stat | cap "$MAX_FILES"
echo "-- staged"
git diff --cached --stat | cap "$MAX_FILES"

echo
echo "== Project files"
for f in package.json Cargo.toml pyproject.toml go.mod Makefile justfile \
  tests/run.sh .gitea/pull_request_template.md .gitea/PULL_REQUEST_TEMPLATE.md \
  .github/pull_request_template.md .github/PULL_REQUEST_TEMPLATE.md; do
  [ ! -f "$f" ] || echo "$f"
done

# ── Forge ────────────────────────────────────────────────────────────────────

echo
case $(git remote get-url origin) in
  *github.com[:/]*) cli=gh ;;
  *) cli=gt ;;
esac
if ! command -v "$cli" >/dev/null || ! command -v jq >/dev/null; then
  echo "== Forge: not checked ($cli or jq is missing)"
  exit 0
fi

if [ -n "$current" ] && [ "$current" != "$default" ]; then
  echo "== Pull requests from $current (of the 50 newest)"
  # Gitea names the head of a merged PR refs/pull/<n>/head once its branch is deleted; the
  # label keeps the branch name.
  if prs=$("$cli" api "repos/{owner}/{repo}/pulls?state=all&limit=50&per_page=50" </dev/null 2>/dev/null) &&
    prs=$(jq -r --arg b "$current" '.[]
      | select(.head.ref == $b or ((.head.label // "") | sub("^[^:]*:"; "")) == $b)
      | "#\(.number) \(if .merged_at then "merged" else .state end) into \(.base.ref): \(.title)"' <<<"$prs" 2>/dev/null); then
    printf '%s\n' "${prs:-none}"
  else
    echo "could not list them"
  fi
fi

echo "== Labels"
if labels=$("$cli" api "repos/{owner}/{repo}/labels?limit=50&per_page=50" </dev/null 2>/dev/null) &&
  labels=$(jq -r '[.[].name] | join(", ")' <<<"$labels" 2>/dev/null); then
  printf '%s\n' "${labels:-none}"
else
  echo "could not list them"
fi
