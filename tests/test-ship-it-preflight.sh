#!/usr/bin/env bash
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the MIT License.
#
# Checks for ship-it's project-rules.sh, push-preflight.sh and merge-preflight.sh, in a
# throwaway clone. A stub gt answers API requests from files.

# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
SKILLS=$REPO_ROOT/plugins/ship-it/skills

# 'gt api <path>' prints $STUB/api/<path>, with "/" and "?..." replaced; 'gt pr view <n>'
# prints the review decision.
stub gt <<'EOS'
#!/bin/sh
case $1 in
  api) f=$(printf '%s' "${2%%\?*}" | tr / _); [ -f "$STUB/api/$f" ] && cat "$STUB/api/$f" ;;
  pr) cat "$STUB/api/review-$3" 2>/dev/null ;;
  *) exit 1 ;;
esac
EOS
R='repos_{owner}_{repo}'
g() { clean_env git -C "$T/clone" "$@"; }
answer() { cat >"$T/api/$1"; }
# run <skill> <script> [args]. CDPATH must not leak into the script's own cd.
run() {
  OUT=$(cd "$T/clone" && clean_env CDPATH=. timeout 60 bash "$SKILLS/$1/scripts/$2" "${@:3}" 2>&1)
  RC=$?
}

setup() {
  begin "$1"
  rm -rf "$T/remote.git" "$T/clone" "$T/api"
  mkdir "$T/api"
  clean_env git init -q --bare "$T/remote.git"
  clean_env git clone -q "$T/remote.git" "$T/clone" 2>/dev/null
  mkdir "$T/clone/docs"
  cat >"$T/clone/docs/ship-it.md" <<'EOS'
# Shipping
## push-it
- run the checks
```bash
## not a heading
echo still push-it
```
## merge-it
- squash
EOS
  g add docs
  g commit -qm "add docs"
  g push -qu origin main
  g remote set-head origin main
}

# ── project-rules.sh ─────────────────────────────────────────────────────────

setup "prints only the named sections"
run ship-it project-rules.sh push-it prune-it
expect_rc 0
expect_out "- run the checks"
expect_out "echo still push-it"
expect_no_out "- squash"
expect_out "no 'prune-it' section"

setup "prefers AGENTS_ship-it.md"
printf '## push-it\n- local rule\n' >"$T/clone/AGENTS_ship-it.md"
run ship-it project-rules.sh push-it
expect_out "- local rule"
expect_no_out "- run the checks"

setup "reports a project without instructions"
rm "$T/clone/docs/ship-it.md"
run ship-it project-rules.sh push-it
expect_rc 0
expect_out "none (no ship-it file)"

setup "needs a section"
run ship-it project-rules.sh
expect_rc 2

# ── push-preflight.sh ────────────────────────────────────────────────────────

setup "reports branches, changes, PRs and labels"
g switch -qc feat/x
echo a >"$T/clone/a"
g add a
g commit -qm "feat: add a"
echo b >"$T/clone/b"
g add b
echo c >"$T/clone/c"
echo '[{"name":"Kind/Bug"},{"name":"Area/CI"}]' | answer "${R}_labels"
cat <<'EOS' | answer "${R}_pulls"
[{"number":7,"state":"closed","merged_at":"2026-01-01","title":"done","head":{"ref":"refs/pull/7/head","label":"feat/x"},"base":{"ref":"main"}},
 {"number":8,"state":"open","merged_at":null,"title":"unrelated","head":{"ref":"feat/y","label":"feat/y"},"base":{"ref":"main"}}]
EOS
before=$(g status --porcelain; g rev-parse HEAD)
run push-it push-preflight.sh
expect_rc 0
expect_out "- run the checks"
expect_out "default branch: main"
expect_out "current branch: feat/x"
expect_out "Test: feat: add a"
expect_out "some are STAGED"
expect_out "A  b"
expect_out "?? c"
expect_out "#7 merged into main: done"
expect_no_out "unrelated"
expect_out "Kind/Bug, Area/CI"
expect_eq "$(g status --porcelain; g rev-parse HEAD)" "$before" "the repository"

setup "says when the forge cannot be asked"
run push-it push-preflight.sh
expect_rc 0
expect_out "nothing staged"
expect_out "could not list them"

setup "finds the default branch without origin/HEAD"
g remote set-head origin --delete
run push-it push-preflight.sh
expect_rc 0
expect_out "default branch: main"

setup "stops when the fetch fails"
rm -rf "$T/remote.git"
run push-it push-preflight.sh
expect_rc 1
expect_out "'git fetch origin' failed"

# ── merge-preflight.sh ───────────────────────────────────────────────────────

# pr <n> <head> <base> <body> [head repo]
pr() {
  jq -n --argjson n "$1" --arg h "$2" --arg b "$3" --arg body "$4" --arg r "${5:-o/r}" \
    '{number:$n,title:"PR \($n)",state:"open",draft:false,mergeable:true,merged_at:null,body:$body,
      changed_files:1,user:{login:"me"},labels:[],head:{ref:$h,sha:"sha\($n)",repo:{full_name:$r}},
      base:{ref:$b,repo:{full_name:"o/r"}}}'
}
prs() {
  setup "$1"
  g switch -qc a
  pr 1 a main 'Closes #5, see other/repo#6 and https://forge.test/o/r/issues/9' | answer "${R}_pulls_1"
  pr 2 b a '' | answer "${R}_pulls_2"
  pr 3 c main '' | answer "${R}_pulls_3"
  pr 4 d a '' fork/r | answer "${R}_pulls_4"
  jq -s . "$T/api/${R}"_pulls_[1-4] | answer "${R}_pulls"
  for n in 1 2 3 4; do
    echo '[{"status":"changed","filename":"f'$n'"}]' | answer "${R}_pulls_${n}_files"
    echo '[{"sha":"0123456789ab","commit":{"message":"fix: it\n\nRefs #1, #8"}}]' | answer "${R}_pulls_${n}_commits"
  done
  echo REQUEST_CHANGES | answer review-1
  echo '{"number":5,"state":"open","title":"five","body":"- [ ] box","comments":1,"pull_request":null}' | answer repos_o_r_issues_5
  echo '[{"user":{"login":"you"},"created_at":"today","body":"a comment"}]' | answer repos_o_r_issues_5_comments
  echo '{"number":8,"state":"open","title":"eight","body":"","comments":0,"pull_request":{}}' | answer repos_o_r_issues_8
  echo '{"number":9,"state":"closed","title":"nine","body":"","comments":0}' | answer repos_o_r_issues_9
}

prs "takes the current branch's PR and its stack"
run merge-it merge-preflight.sh
expect_rc 0
expect_out "- squash"
expect_out "== PR #1"
expect_out "== PR #2"
expect_out "stacked on: #1"
expect_no_out "== PR #3"
expect_no_out "== PR #4"
expect_out "review decision: REQUEST_CHANGES"
expect_out "head commit: sha1"
expect_out "changed f2"

prs "reads the issues a PR refers to"
run merge-it merge-preflight.sh 1
expect_rc 0
expect_no_out "== PR #2"
expect_out "-- o/r#5 (open): five"
expect_out "- [ ] box"
expect_out "a comment"
expect_out "-- o/r#9 (closed): nine"
expect_out "o/r#8: a pull request, not an issue"
expect_out "other/repo#6: could not read it"
expect_no_out "o/r#1:"

prs "fails for a PR it cannot read, after printing the others"
run merge-it merge-preflight.sh 99 3
expect_rc 1
expect_out "could not read it"
expect_out "title: PR 3"

prs "needs a PR for the current branch"
g switch -q main
run merge-it merge-preflight.sh
expect_rc 1
expect_out "name the PRs to merge"

prs "rejects what is not a number"
run merge-it merge-preflight.sh '1;x'
expect_rc 2

finish
