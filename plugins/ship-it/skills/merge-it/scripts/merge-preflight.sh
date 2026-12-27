#!/usr/bin/env bash
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the MIT License.
#
# Prints, in one go, what merge-it needs to order, check and approve PRs: the project's
# merge-it section, the open PRs, and for each PR to merge its state, review decision, files,
# and the issues it refers to. It changes nothing. CI is not covered: verify-it watches it.
#
#   merge-preflight.sh [<pr-number>...]
#
# Without numbers it takes the open PR of the current branch and those stacked on it.
# Needs jq, and gh (github.com) or gt (Gitea), logged in.
# Exit: 0 printed, 1 a PR could not be read or none was found, 2 usage error, missing tool,
# or not a git repository.

set -u
unset CDPATH

MAX_ISSUES=15
MAX_COMMENTS=10

here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd) || exit 2
for n in "$@"; do
  case $n in
    '' | *[!0-9]*) echo "usage: merge-preflight.sh [<pr-number>...]" >&2; exit 2 ;;
  esac
done
url=$(git remote get-url origin 2>/dev/null) || {
  echo "merge-preflight: not a git repository with an 'origin' remote" >&2
  exit 2
}
case $url in
  *github.com[:/]*) cli=gh decision=reviewDecision ;;
  *) cli=gt decision=review_decision ;;
esac
for tool in "$cli" jq; do
  command -v "$tool" >/dev/null || { echo "merge-preflight: $tool is required" >&2; exit 2; }
done

api() { "$cli" api "$1" </dev/null; }

bash "$here/../../ship-it/scripts/project-rules.sh" merge-it

# ── Open PRs ─────────────────────────────────────────────────────────────────

open=$(api "repos/{owner}/{repo}/pulls?state=open&limit=50&per_page=50") &&
  jq -e 'type == "array"' <<<"$open" >/dev/null 2>&1 || {
  echo "merge-preflight: could not list the open PRs" >&2
  exit 1
}
echo
echo "== Open PRs (up to 50)"
jq -r '.[] | "#\(.number) \(.head.ref) -> \(.base.ref): \(.title)"' <<<"$open"

if [ $# -eq 0 ]; then
  # The current branch's PR, then each PR whose base is the head of one already taken. Heads
  # in forks are left out: their names can match a branch here by chance.
  current=$(git branch --show-current)
  numbers=$(jq -r --arg b "$current" '
    [.[] | select(.head.repo.full_name == .base.repo.full_name)] as $all
    | def stack($heads): [$all[] | select(.base.ref as $x | $heads | index($x))]
        | if length == 0 then empty else (.[].number, stack(map(.head.ref))) end;
    [$all[] | select(.head.ref == $b)] | (.[].number, (if length > 0 then stack([$b]) else empty end))' <<<"$open")
  [ -n "$numbers" ] || {
    echo "merge-preflight: no open PR for '${current:-detached HEAD}'; name the PRs to merge" >&2
    exit 1
  }
  # shellcheck disable=SC2086 # one number per line
  set -- $numbers
fi

# ── Each PR ──────────────────────────────────────────────────────────────────

failed=0
refs=
for n in "$@"; do
  echo
  echo "== PR #$n"
  if ! pr=$(api "repos/{owner}/{repo}/pulls/$n") || ! jq -e .number <<<"$pr" >/dev/null 2>&1; then
    echo "could not read it"
    failed=1
    continue
  fi
  repo=$(jq -r .base.repo.full_name <<<"$pr")
  jq -r --argjson open "$open" '
    .base.ref as $base | .number as $n
    | "title: \(.title)",
      "state: \(if .merged_at then "merged" else .state end)\(if .draft then " (DRAFT)" else "" end)",
      "mergeable: \(if .mergeable == null then "not known yet" else .mergeable end)",
      "branch: \(.head.ref) -> \(.base.ref)",
      "head commit: \(.head.sha)",
      "author: \(.user.login)",
      "labels: \([.labels[]?.name] | join(", "))",
      ($open[] | select(.head.ref == $base and .number != $n) | "stacked on: #\(.number)")' <<<"$pr"
  if review=$("$cli" pr view "$n" --json "$decision" -q ".$decision" </dev/null 2>/dev/null); then
    echo "review decision: ${review:-none}"
  else
    echo "review decision: could not read it"
  fi

  if files=$(api "repos/{owner}/{repo}/pulls/$n/files?limit=50&per_page=50") &&
    list=$(jq -r '.[] | "  \(.status) \(.filename)"' <<<"$files" 2>/dev/null); then
    echo "files ($(jq -r '.changed_files // "?"' <<<"$pr") changed, up to 50 listed):"
    printf '%s\n' "$list"
  else
    echo "files: could not list them"
  fi

  if commits=$(api "repos/{owner}/{repo}/pulls/$n/commits?limit=50&per_page=50") &&
    messages=$(jq -r '.[].commit.message' <<<"$commits" 2>/dev/null); then
    echo "commits:"
    jq -r '.[] | "  \(.sha[0:9]) \(.commit.message | split("\n")[0])"' <<<"$commits"
  else
    echo "commits: could not list them; look for issue references in their messages yourself"
    messages=
  fi
  echo "body:"
  jq -r '.body // ""' <<<"$pr" | sed 's/^/  | /'

  # "#1", "owner/repo#1" and issue URLs, as "owner/repo#1", without the PR itself.
  text=$(jq -r '.title, (.body // "")' <<<"$pr")$'\n'$messages
  refs+=$(
    {
      grep -oE '[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+/issues/[0-9]+' <<<"$text" | sed 's|/issues/|#|'
      grep -oE '([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)?#[0-9]+' <<<"$text" | sed "s|^#|$repo#|"
    } | grep -vxF "$repo#$n"
  )$'\n'
done

# ── Issues ───────────────────────────────────────────────────────────────────

echo
echo "== Issues the PRs refer to"
refs=$(grep . <<<"$refs" | sort -u)
[ -n "$refs" ] || echo "none"
count=0
while IFS= read -r ref; do
  [ -n "$ref" ] || continue
  count=$((count + 1))
  if [ $count -gt $MAX_ISSUES ]; then
    echo "$ref: not read (over $MAX_ISSUES references)"
    continue
  fi
  path=repos/${ref%#*}/issues/${ref##*#}
  if ! issue=$(api "$path" 2>/dev/null) || ! jq -e .number <<<"$issue" >/dev/null 2>&1; then
    echo "$ref: could not read it"
    continue
  fi
  if jq -e '.pull_request != null' <<<"$issue" >/dev/null; then
    echo "$ref: a pull request, not an issue"
    continue
  fi
  jq -r --arg ref "$ref" '"-- \($ref) (\(.state)): \(.title)", (.body // "")' <<<"$issue"
  [ "$(jq -r '.comments // 0' <<<"$issue")" != 0 ] || continue
  if comments=$(api "$path/comments?per_page=100" 2>/dev/null); then
    jq -r --argjson max "$MAX_COMMENTS" --argjson total "$(jq '.comments' <<<"$issue")" '
      "-- comments (\([length, $max] | min) of \($total)):", (.[-$max:][] | "[\(.user.login) \(.created_at)] \(.body)")' <<<"$comments"
  else
    echo "-- comments: could not read them"
  fi
done <<<"$refs"

exit $failed
