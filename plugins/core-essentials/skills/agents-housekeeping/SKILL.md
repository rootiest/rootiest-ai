---
name: agents-housekeeping
description: Use when git status shows changes you did not make that come from agents-init, the scaffolder the claude and agy wrappers run at launch - most often .gitignore lines removed from an "Added by agents-init" block - before committing, opening a PR, or reporting the working tree as dirty.
version: 1.0.0
user-invocable: true
author: Rootiest
---

# agents-init housekeeping

The `claude` and `agy` wrappers run `agents-init` in the project before every launch. Besides
keeping `AGENTS/` in shape, it takes apart layouts it no longer supports and leaves the result
**uncommitted** in the project, so that no clone turns dirty or gets a commit behind the
user's back. Getting that change into history falls to whoever commits next: you.

## Recognising it

The change is agents-init housekeeping when it is limited to:

- `.gitignore` losing lines from a block that starts with
  `#   ──────────────── Added by agents-init ──────────────────`, usually the block labelled
  `#   agents-init --plugins` (`docs/superpowers`, `docs/plans`, `docs/specs`, `docs/devlogs`),
  or losing that whole block and the blank line before it.
- The removal of `docs/superpowers/` and its `plans`/`specs` symlinks, or of a `docs/` that held
  nothing else. These paths were ignored, so they usually do not show in `git status` at all.

Lines outside an `Added by agents-init` block, or any other file, are not housekeeping. Treat
them as the user's work. If unsure, run `git diff -- .gitignore` and check that every removed
line sits inside such a block.

## What to do

Never revert it, and never stop or ask just because it made the tree dirty. Keep it out of
unrelated commits, then pick one of these, in this order of authority:

1. **The user said how.** Do that.
2. **The project says how.** Its AGENTS.md, AGENTS.local.md, CONTRIBUTING or ship-it
   instructions may say how to handle unrelated changes (for example, "unrelated fixes go in
   their own branch and PR"). Follow them.
3. **Default: its own commit on the branch you are working on.** Commit it as a separate,
   self-contained commit next to your work, before or after your own commits:

   ```
   chore(gitignore): drop retired agents-init lines
   ```

   With no work branch to put it on (you are on the default branch with nothing else to ship),
   give it a branch and PR of its own, following the project's usual PR rules (labels,
   reviewers, merge approval).

Mention it in your report or PR description in one line, so nobody mistakes it for a stray
edit.

## Not covered

- Changes inside `AGENTS/`, such as the removal of an empty `AGENTS/plans/` or
  `AGENTS/specs/`: that sub-repository commits itself. Never commit or push it.
- An `AGENTS/plans/` or `AGENTS/specs/` that still holds files is kept on purpose. Do not
  delete it.
