---
name: push-it
description: Branches, commits (Conventional Commits), tests, pushes, and opens a PR for uncommitted or staged work. Handles both independent and stacked PRs.
version: 3.2.0
user-invocable: true
author: Rootiest
---

# /ship-it:push-it

Phase 2 of `/ship-it`. Also runs on its own.

## Project instructions
Projects can spell out how this step runs for them. Unless `/ship-it` already handed you this
step's section, look for the project's ship-it instructions and use the first file that exists:

1. `AGENTS_ship-it.md` in the repo root
2. `AGENTS/AGENTS_ship-it.md`
3. `docs/ship-it.md`

Read only the `## push-it` section. Where it conflicts with the defaults in this skill, the
section wins; anything it leaves out falls back to the defaults. No file, or no `## push-it`
section, means use the defaults. Say in your report which file and section you used, or that
there were none.

## **Objective**
To provide a hands-off, end-to-end automation for moving local changes into a formal Pull Request, ensuring code quality through automated and manual verification steps, while intelligently routing Stacked PRs.

## **Execution Protocol**

### **Phase 1: Base & Scope Determination**
Run `git fetch origin` first; if it fails, stop and report it. `<default>` below is the name of the remote's default branch, usually `main` (`git symbolic-ref --short refs/remotes/origin/HEAD` prints it as `origin/<default>`; if that ref is missing, run `git remote set-head origin --auto` first). "This session's" means created or changed in this session, or named by the user as theirs.

1. **Base Branch Detection**: Identify the currently checked-out branch.
   * **Independent PR**: If the current branch is `<default>`, or a branch already merged into `origin/<default>`, base the new branch on `origin/<default>`, never on the local copy, which may be behind or hold unrelated commits. The PR target is `<default>`. If local `<default>` has commits that `origin/<default>` lacks (`git log origin/<default>..<default>`), include them only when they are this session's; otherwise list them in the report.
   * **Stacked PR**: If the current branch is a feature branch of this session, or the user asked to stack on it, assume the new changes are dependent. The new branch will be created from the current branch. The PR target will be the current feature branch (NOT `<default>`).
   * *Safety Check*: If creating a Stacked PR, output a brief terminal message stating: "Detected active feature branch. Stacking new PR on top of `[current-branch-name]`."
   * **Someone else's branch**: If the current branch is neither, another session may be working in this checkout. Don't stack on the branch or switch away from it. Work in a new worktree, based on `origin/<default>`, and take only the files in scope there (see Phase 2).
2. **Scope Check**: Determine the work boundary from `git status --porcelain`:
   * **Case A (Partial):** If staged changes exist, operate **ONLY** on staged changes.
   * **Case B (Full):** If no changes are staged, operate on the files this session changed, tracked or not. When the user asks for a PR of work this session didn't do ("my current changes"), that is every modified tracked file; ask about the untracked ones. Stage each file by name; never use `git add -A`, `git add .` or `git commit -a`.
   * **Left out:** List every other modified or untracked file in the report, and commit it only when the user says so. If a file holds this session's edits mixed with others, ask.
   * **Never commit**, even when asked for everything: a running program's lock and PID files (dependency lockfiles such as `package-lock.json` or `Cargo.lock` are fine), logs, `.env` files (a template such as `.env.example` is fine), private keys, tokens and other credentials. If one is already staged, stop and report it. Only the user naming that exact file overrides this.
   * **Housekeeping:** `.gitignore` lines removed from an `Added by agents-init` block come from the agent wrappers, not the user. Never revert them or mix them into the feature commit: give them a commit of their own, `chore(gitignore): drop retired agents-init lines`, unless the user or the project says how to handle unrelated changes. The `agents-housekeeping` skill (`core-essentials` plugin) has the details, when it is available.

### **Phase 2: The "Safe-Commit" Sequence**
1. **Branching**: Generate a `kebab-case` branch name (e.g., `feat-auth-logic` or `fix-header-css`) and create it from the base determined in Phase 1. Uncommitted changes come along:
   * Independent: `git switch --no-track -c <branch> origin/<default>`. If git refuses because the changes touch files that differ there, note `git rev-parse HEAD` as `<old>`, use `git switch -c <branch>`, and after the commit run `git rebase --autostash --onto origin/<default> <old>`. To include this session's local `<default>` commits, use `git switch -c <branch>` too, but run `git rebase --autostash origin/<default>`. Stop and report a conflict you can't resolve with certainty. Never discard changes.
   * Stacked: `git switch -c <branch>`.
   * Someone else's branch: `git worktree add --no-track -b <branch> <path> origin/<default>`, then copy the changes over: `git diff --binary HEAD -- <files> | git -C <path> apply --3way` for tracked files (`git diff --binary --cached` when the scope is the staged changes), and `cp` for untracked ones. Leave the originals in place and say so in the report.
2. **Committing**: Read `git diff --cached` before committing: it must hold only the files in scope, and no secrets. Use **Conventional Commits** for the message (e.g., `feat(ui): add logout button`).
3. **Verification**: 
   * Identify the project type (e.g., Rust/Cargo, Python/Poetry, Node/NPM).
   * Run the primary `test`, `lint`, or `build` command.
   * **Abort Policy**: If verification fails, stop the sequence and report the error. Do not push.

### **Phase 3: Remote Integration**
1. **Push**: Upload the new branch to `origin`.
2. **PR Creation**: Open a Pull Request targeting the base branch determined in Phase 1 (either `<default>` or the parent feature branch).
3. **Documentation**: Populate the PR description with:
   * **Summary**: A high-level overview of "Why" and "What."
   * **Manual Verification Checklist**: Provide a Markdown list (`- [ ]`) of 3-5 tactical steps for a human to verify the change in a live environment.

## **Constraints & Rules**
* **Atomic Commits**: If multiple distinct features are found in the scope, suggest splitting the work instead of one giant commit.
* **No Force Push**: Never use `--force` unless explicitly requested in the follow-up prompt.
* **Clean State**: Ensure the workflow ends with the user on the new branch, not the original branch. When the work went to a new worktree, the original checkout stays as it was; report the worktree's path.

## **Trigger Scenarios**
* User says: "Make a PR for my current changes" or "push this up".
* Invoked via `/ship-it:push-it`.
* `/ship-it` reaches Phase 2. ("Ship this" means the full `/ship-it` workflow, not this step alone.)
