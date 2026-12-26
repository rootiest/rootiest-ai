#!/usr/bin/env bash
#
# Copyright (c) 2026 Christopher Robert Laprade (Rootiest)
# Licensed under the MIT License.
#
# Checks for prune-it's prune-it.sh, in throwaway clones of throwaway repositories. The
# remote has an ssh URL, which the stub ssh serves from a folder, and a stub gt lists the
# open PRs.

# shellcheck source=tests/lib.sh
. "$(dirname "$0")/lib.sh"
PRUNE=$REPO_ROOT/plugins/ship-it/skills/prune-it/scripts/prune-it.sh

# 'ssh -G' names the host; anything else runs git's command on the repository in $STUB.
stub ssh <<'EOF'
#!/bin/sh
[ "$1" = -G ] && { echo "hostname forge.test"; exit 0; }
[ ! -e "$STUB/offline" ] || exit 255
for command; do :; done
case $command in
  "git-upload-pack '/owner/repo.git'") exec git-upload-pack "$STUB/remote.git" ;;
  "git-receive-pack '/owner/repo.git'") exec git-receive-pack "$STUB/remote.git" ;;
esac
exit 1
EOF
# Prints the head branches of open PRs, one page, like gt's --jq would.
stub gt <<'EOF'
#!/bin/sh
[ -e "$STUB/open-prs" ] || exit 1
[ ! -x "$STUB/while-listing" ] || "$STUB/while-listing"
case "$*" in
  "api --host https://forge.test repos/owner/repo/pulls?state=open&limit=50&page=1 "*) cat "$STUB/open-prs" ;;
  "api --host https://forge.test repos/owner/repo/pulls?state=open&limit=50&page=2 "*) ;;
  *) exit 1 ;;
esac
EOF
for cli in gh glab curl; do
  printf '#!/bin/sh\nexit 1\n' | stub "$cli"
done

g() { clean_env git -C "$T/$1" "${@:2}"; }

# commit <dir> <file> [content]
commit() {
  echo "${3:-$2}" >"$T/$1/$2"
  g "$1" add "$2"
  g "$1" commit -qm "add $2"
}

# A branch off main with two commits, pushed. branch <name>
branch() {
  g clone switch -qc "$1" main
  commit clone "${1//\//-}-1"
  commit clone "${1//\//-}-2"
  g clone push -qu origin "$1"
  g clone switch -q main
}

# A clone with branches merged each way, not merged, and new; main moved on at the remote
# only. No PR is open.
setup() {
  begin "$1"
  rm -rf "$T/remote.git" "$T/bare.git" "$T/clone" "$T/other" "$T/wt" "$T/offline"
  : >"$T/open-prs"
  g . init -q --bare remote.git
  g . clone -q ssh://git@forge.test/owner/repo.git clone 2>/dev/null
  commit clone README
  g clone push -qu origin main
  g clone remote set-head origin main

  for b in feat/merge feat/squash feat/rebase feat/open release/1; do branch "$b"; done
  g . clone -q ssh://git@forge.test/owner/repo.git other
  g other merge -q --no-ff -m merge origin/feat/merge
  g other merge -q --squash origin/feat/squash >/dev/null 2>&1
  g other commit -qm squashed
  g other cherry-pick origin/main..origin/feat/rebase >/dev/null
  g other merge -q --no-ff -m merge origin/release/1
  commit other later
  g other push -q origin main
  g clone branch feat/new
}

prune() { prune_in clone "$@"; }
prune_in() {
  OUT=$(cd "$T/$1" && clean_env timeout 60 bash "$PRUNE" "${@:2}" 2>&1)
  RC=$?
}
heads() { g "$1" for-each-ref --format='%(refname:short)' refs/heads/ | paste -sd' '; }
expect_heads() { expect_eq "$(heads "$1")" "$2" "branches in $1"; }
sha() { g "$1" rev-parse "$2"; }

ALL="feat/merge feat/open feat/rebase feat/squash main release/1"

# ── What is deleted ──────────────────────────────────────────────────────────

setup "deletes merged branches, however they were merged"
prune
expect_rc 0
expect_out "origin/feat/merge  (merged)"
expect_out "origin/feat/squash  (squash-merged)"
expect_out "origin/feat/rebase  (rebase-merged)"
expect_heads remote.git "feat/open main release/1"
expect_heads clone "feat/new feat/open main release/1"
expect_eq "$(sha clone main)" "$(sha remote.git main)" "main after the fast-forward"

setup "dry run changes nothing"
before=$(sha clone main)
prune --dry-run
expect_rc 0
expect_out "delete  feat/merge  (merged)"
expect_heads remote.git "$ALL"
expect_heads clone "feat/merge feat/new feat/open feat/rebase feat/squash main release/1"
expect_eq "$(sha clone main)" "$before" "main"

setup "--only deletes the named branches"
prune --only feat/merge --only feat/open
expect_rc 0
expect_out "skip    origin/feat/squash"
expect_heads remote.git "feat/open feat/rebase feat/squash main release/1"
expect_heads clone "feat/new feat/open feat/rebase feat/squash main release/1"

setup "--keep and --local-only"
prune --keep feat/merge --local-only
expect_rc 0
expect_heads remote.git "$ALL"
expect_heads clone "feat/merge feat/new feat/open main release/1"

# ── Open PRs ─────────────────────────────────────────────────────────────────

setup "keeps the head of an open PR"
echo feat/merge >"$T/open-prs"
prune
expect_rc 0
expect_out "keep    origin/feat/merge  (head of an open PR)"
expect_heads remote.git "feat/merge feat/open main release/1"
expect_heads clone "feat/merge feat/new feat/open main release/1"

setup "deletes nothing on the remote when open PRs cannot be listed"
rm "$T/open-prs"
prune
expect_rc 0
expect_out "Could not list open PRs"
expect_heads remote.git "$ALL"
expect_heads clone "feat/new feat/open main release/1"

setup "deletes nothing on the remote when the fetch fails"
g clone fetch -q
touch "$T/offline"
prune
expect_rc 0
expect_heads remote.git "$ALL"
expect_heads clone "feat/new feat/open main release/1"

setup "a refused remote deletion is a failure"
g remote.git config receive.denyDeletes true
prune
expect_rc 1
expect_heads remote.git "$ALL"
expect_heads clone "feat/new feat/open main release/1"

setup "keeps a remote branch that got a commit after the check"
g other switch -q feat/merge
commit other new-work
cat >"$T/while-listing" <<'EOF'
#!/bin/sh
git -C "$STUB/other" push -q origin feat/merge
EOF
chmod +x "$T/while-listing"
prune
rm "$T/while-listing"
expect_rc 1
expect_heads remote.git "feat/merge feat/open main release/1"
expect_eq "$(sha remote.git feat/merge)" "$(sha other feat/merge)" "the new commit"

# ── Merge commits on a branch ────────────────────────────────────────────────

# feat/mixed with one commit and a merge of main, and its commit picked onto main.
# mixed [file]: a file that only the merge commit adds
mixed() {
  g clone switch -qc feat/mixed main
  commit clone mixed
  g clone switch -q main
  commit clone meanwhile
  g clone switch -q feat/mixed
  g clone merge -q --no-commit main >/dev/null 2>&1
  if [ $# -gt 0 ]; then
    echo "$1" >"$T/clone/$1"
    g clone add "$1"
  fi
  g clone commit -qm "merge main"
  g clone switch -q main
  g clone cherry-pick "feat/mixed^1" >/dev/null
  g clone fetch -q
  g clone merge -q -m sync origin/main
  g clone push -q origin main
}

setup "keeps a branch whose merge commit has a change of its own"
mixed only-here
prune --only feat/mixed
expect_rc 0
expect_heads clone "feat/merge feat/mixed feat/new feat/open feat/rebase feat/squash main release/1"

setup "deletes a rebase-merged branch with a plain merge of main"
mixed
prune --only feat/mixed
expect_rc 0
expect_out "feat/mixed  (rebase-merged)"
expect_heads clone "feat/merge feat/new feat/open feat/rebase feat/squash main release/1"

# ── Gone branches ────────────────────────────────────────────────────────────

setup "a gone branch with unmerged commits needs --force"
g remote.git branch -qD feat/open
prune
expect_rc 0
expect_heads clone "feat/new feat/open main release/1"
prune --force
expect_rc 0
expect_heads clone "feat/new main release/1"

# ── The current branch ───────────────────────────────────────────────────────

setup "switches to the default branch to delete the current one"
g clone switch -q feat/merge
prune
expect_rc 0
expect_eq "$(g clone branch --show-current)" main "current branch"
expect_heads clone "feat/new feat/open main release/1"
expect_eq "$(sha clone main)" "$(sha remote.git main)" "main after the fast-forward"

setup "creates a missing default branch to delete the current one"
g clone switch -q feat/merge
g clone branch -qD main
prune
expect_rc 0
expect_eq "$(g clone branch --show-current)" main "current branch"
expect_heads clone "feat/new feat/open main release/1"

setup "keeps the current branch when tracked files changed"
g clone switch -q feat/merge
echo changed >"$T/clone/README"
prune
expect_rc 0
expect_eq "$(g clone branch --show-current)" feat/merge "current branch"
expect_heads clone "feat/merge feat/new feat/open main release/1"
expect_heads remote.git "feat/open main release/1"
expect_eq "$(cat "$T/clone/README")" changed "the changed file"

# ── Worktrees ────────────────────────────────────────────────────────────────

setup "keeps a branch checked out in another worktree"
g clone worktree add -q "$T/wt" feat/merge
prune
expect_rc 0
expect_out "keep    feat/merge  (checked out in worktree $T/wt)"
expect_heads clone "feat/merge feat/new feat/open main release/1"
expect_eq "$(g wt branch --show-current)" feat/merge "branch in the worktree"

setup "deletes a linked worktree's own branch"
g clone worktree add -q "$T/wt" feat/merge
before=$(sha clone main)
prune_in wt --only feat/merge
expect_rc 0
expect_heads remote.git "feat/open feat/rebase feat/squash main release/1"
expect_heads clone "feat/new feat/open feat/rebase feat/squash main release/1"
expect_out "'main' is checked out in $T/clone"
expect_eq "$(g wt branch --show-current)" "" "branch in the worktree"
expect_eq "$(sha wt HEAD)" "$(sha remote.git main)" "commit in the worktree"
expect_eq "$(g clone branch --show-current)" main "branch in the main checkout"
expect_eq "$(sha clone main)" "$before" "main in the main checkout"
expect_eq "$(g clone status --porcelain)" "" "changes in the main checkout"

setup "deletes a linked worktree's own branch when main is free"
g clone switch -q feat/new
g clone worktree add -q "$T/wt" feat/merge
prune_in wt --only feat/merge
expect_rc 0
expect_eq "$(g wt branch --show-current)" main "branch in the worktree"
expect_heads clone "feat/new feat/open feat/rebase feat/squash main release/1"

setup "switches a bare repository's worktree to the default branch"
g . clone -q --bare remote.git bare.git
g bare.git remote set-url origin ssh://git@forge.test/owner/repo.git
g bare.git config remote.origin.fetch '+refs/heads/*:refs/remotes/origin/*'
g bare.git worktree add -q "$T/wt" feat/merge
prune_in wt --only feat/merge
expect_rc 0
expect_no_out "detached"
expect_eq "$(g wt branch --show-current)" main "branch in the worktree"
expect_eq "$(sha wt HEAD)" "$(sha remote.git main)" "commit in the worktree"
expect_heads bare.git "feat/open feat/rebase feat/squash main release/1"

setup "keeps the current branch when it cannot be left, and still does the rest"
g clone worktree add -q "$T/wt" feat/merge
echo mine >"$T/wt/later"
prune_in wt
expect_rc 0
expect_out "Keeping current branch 'feat/merge'"
expect_eq "$(g wt branch --show-current)" feat/merge "branch in the worktree"
expect_eq "$(cat "$T/wt/later")" mine "the untracked file"
expect_heads remote.git "feat/open main release/1"
expect_heads clone "feat/merge feat/new feat/open main release/1"

# ── Usage ────────────────────────────────────────────────────────────────────

setup "unknown option"
prune --nonsense
expect_rc 2

begin "outside a repository"
prune_in home
expect_rc 2

finish
