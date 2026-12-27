---
name: prune-it
description: Syncs the default branch and deletes merged or orphaned branches, this session's own without asking and others once the user agrees. Runs by itself after every merge.
version: 3.2.0
user-invocable: true
author: Rootiest
---

# /ship-it:prune-it

Phase 5 of `/ship-it`, and the step every post-merge skill (`merge-it`, `sync-it`, `deploy-it`)
ends with when it runs on its own. Also runs on its own.

## Project instructions
Projects can spell out how this step runs for them. Unless `/ship-it` already handed you this
step's section, look for the project's ship-it instructions and use the first file that exists:

1. `AGENTS_ship-it.md` in the repo root
2. `AGENTS/AGENTS_ship-it.md`
3. `docs/ship-it.md`

Read only the `## prune-it` section. Where it conflicts with the defaults in this skill, the
section wins; anything it leaves out falls back to the defaults. No file, or no `## prune-it`
section, means use the defaults. Say in your report which file and section you used, or that
there were none.

Things the section typically sets: `--keep` names, any change to the approval policy below
(see "Project overrides"), and what to suggest about the context afterwards.

## Objective
Sweep up after merged work: fetch and prune the remote, fast-forward the default branch, and
delete every local and remote branch whose content is already in the default branch, plus local
branches whose remote branch was deleted. All of the logic lives in a bundled bash script, so the
result is the same whatever shell or config the user runs.

## Trigger Conditions
Activate this skill when one of the following is met:
1. The user types `/ship-it:prune-it` or `/prune-it`.
2. The user asks to run `git-clean` (the Rootiest fish function this skill replaces), or to clean
   up, prune, tidy, or sweep up branches, e.g. "delete merged branches", "clean up stale
   branches", "get rid of old branches", "tidy up the repo after the merge".
3. `/ship-it` reaches Phase 5.
4. `merge-it`, `sync-it` or `deploy-it` finishes a standalone run and hands off to this skill.
5. A PR you merged, or the user says was merged, leaves its head branch behind, locally or on
   the remote. Run this skill without waiting to be asked.

## Constraints
- **Not `git clean`**: "git-clean" here means branch cleanup. NEVER run the built-in `git clean`,
  which deletes untracked files in the working tree.
- **Use the script**: do not reimplement its checks with ad-hoc `git branch -d` loops. It detects
  merge-commit, fast-forward, rebase, and squash merges; plain `git branch --merged` misses the
  last two.
- **Always dry-run first**, and show the user the plan before deleting anything.
- **Approval follows the policy below**, not a blanket rule: your own merged branches go without
  asking by default, everyone else's are offered, never deleted unasked.
- **`--force` only on request**: pass it only when the user explicitly asks to delete branches
  that have unmerged commits. Otherwise report the kept branches and stop.
- **Never delete by hand** a branch the script kept. Each one was kept for a reason it prints
  (open PR, unmerged commits, another worktree, protected name).

## Prerequisites
- `git` and `bash`.
- Nothing else is required for local cleanup. To delete **remote** branches, the script must list
  open PRs, and it tries every way it knows until one works. It needs none of them in particular:
  1. The forge's CLI, scoped to the remote's host: `gh`, `gt` (the Gitea CLI), or `glab`.
  2. `curl` with a token from the environment, sent only to the host the token belongs to:
     `GH_TOKEN`/`GITHUB_TOKEN`/`GITHUB_PERSONAL_ACCESS_TOKEN` (github.com),
     `GITEA_TOKEN`/`GITEA_ACCESS_TOKEN`/`FORGEJO_TOKEN` (the host in `GITEA_HOST`/`GITEA_URL`),
     `GITLAB_TOKEN`/`GITLAB_PRIVATE_TOKEN` (`GITLAB_HOST`, else gitlab.com).
  3. Anonymous `curl`, which works for public repositories.

  The forge is guessed from the host only to order the attempts, so self-hosted Gitea, Forgejo,
  GitLab, and GitHub Enterprise work without configuration. Responses are parsed with `jq`, or
  `python3` when `jq` is missing. If nothing works, the script skips remote deletion and still
  cleans local branches. Never print or echo a token yourself.
- The same checks back the `git-sweep` fish function in Rootiest's fish-config, so this skill
  and that function delete exactly the same branches.

## What It Deletes and Keeps

| Branch | Result |
|--------|--------|
| Local branch merged into `<remote>/<default>` (any merge strategy) | Deleted |
| Local branch whose remote branch is gone, content merged | Deleted |
| Local branch whose remote branch is gone, unmerged commits | Kept; deleted with `--force` |
| Remote branch merged into `<remote>/<default>`, no open PR | Deleted |
| Remote branch that is the head of an open PR, and local branches tracking it | Kept |
| Any branch with unmerged commits whose remote branch still exists | Kept |
| Default branch; `main`, `master`, `develop`, `dev`, `trunk`, `staging`, `production`, `gh-pages`, `release/*`; `--keep` names | Kept |
| Local branch checked out in another worktree | Kept |
| Local branch created but never committed to (no upstream) | Kept |

If the current branch is to be deleted, the script switches to the default branch first. In a linked
worktree, when the default branch is checked out in another one, it detaches this worktree at
`<remote>/<default>` instead and leaves the other alone. A bare repository checks nothing out, so
its worktrees do switch to the default branch. If tracked files have uncommitted changes, or git
refuses to switch, it keeps that branch and carries on with the others.

## Whose branches: own and other
Sort every `delete` line of the dry run into one of two groups.

**Own:** branches this session is responsible for. That is:
- the head branch of every PR merged in this session, by you, a sub-agent or workflow you
  started, or by the user when they said so and asked you to carry on;
- branches this session created or pushed (`push-it`, a sub-agent's worktree branch, a branch
  you made for a fix);
- branches the caller handed you as its own (`/ship-it` and the post-merge skills pass the PR
  head branches they merged).

**Other:** every other branch the dry run would delete. Older merged branches, branches from
earlier sessions, and branches another session may still be using all land here. When it is
unclear whether a branch is own, it is other.

## Approval policy
Defaults, which the project can change (see "Project overrides"):

| Group | Default |
|-------|---------|
| Own | Deleted without asking, as soon as the merge (and sync, when it runs) is done. |
| Other | Not touched. Listed in the report with an offer to delete them; deleted only once the user says yes. |

Two cases count as approval for every branch in the plan, own and other:
- The user asked for the cleanup outright (typed `/ship-it:prune-it` or `/prune-it`, said "clean
  up the merged branches", "prune everything", and so on).
- The user says yes to the offer.

"Not now" or no answer leaves the other branches alone; don't ask again in the same run.

### Project overrides
The `## prune-it` section (or the user, in this conversation) can change any of this. Read it
for what it means, not for exact wording. Common rules:

| Rule | Effect |
|------|--------|
| "Prune all merged branches without asking" | Other branches are deleted without asking too. |
| "Always ask before pruning" / "never prune without approval" | Nothing is deleted unasked: show the plan, own and other, and ask once. |
| "Don't offer other branches" | Delete own branches as usual; mention the others only as a count. |
| "Don't prune automatically" / "skip prune-it" (also in `## ship-it`) | Callers don't run this skill at all. Run it only when the user asks. |
| "Local only" | Pass `--local-only` every time. |

A user instruction in the conversation ("don't prune this time", "leave the branches") outranks
the section for that run.

## Options

| User says | Flag |
|-----------|------|
| "keep X", "don't delete X" | `--keep X` (repeatable) |
| "local only", "don't touch the remote" | `--local-only` |
| "force", "delete unmerged gone branches too" | `--force` |
| A remote other than `origin` | `--remote NAME` |
| Delete only some of the qualifying branches | `--only NAME` (repeatable); the rest print as `skip` |

`--only` keeps every safety check: a named branch the script would keep is still kept.

## Execution Steps
The script is `scripts/prune-it.sh` in this skill's directory (the directory holding this
SKILL.md). Use its absolute path; it is not on `PATH`. Run it from inside the target repository.

1. Print the full plan without changing anything (it does fetch and prune remote-tracking refs).
   Don't pass `--only` here, so the plan shows every branch that qualifies. Print the project's
   rules in the same command, unless the caller handed them to you. A `--keep` or `--local-only`
   they ask for goes into the next step, and a kept branch stays out of the plan you show:
   ```bash
   bash "<skill-dir>/../ship-it/scripts/project-rules.sh" ship-it prune-it
   bash "<skill-dir>/scripts/prune-it.sh" --dry-run [flags]
   ```
   If it printed `Nothing to delete.`, report that and stop.
2. Sort the `delete` lines into own and other (a remote branch and its local branch share a
   name, so they go in the same group), then work out from the approval policy which branches
   may go now.
3. Show the plan in groups: what you are deleting now, what you are offering, and the `keep`
   lines. Then, when some branches may go now, run the cleanup with the same flags plus one
   `--only` per branch, without asking:
   ```bash
   bash "<skill-dir>/scripts/prune-it.sh" [flags] --only <branch> [--only <branch> ...]
   ```
   When every branch in the plan may go (an outright request, or a project rule that allows
   it), drop `--only`. When nothing may go unasked, skip this step.
   | Exit | Meaning | Action |
   |------|---------|--------|
   | 0 | Cleanup complete | Report |
   | 1 | A deletion failed (e.g. branch protection on the remote) | Report which, and the git error |
   | 2 | Not a repo, unknown option, or no default branch | Report the error, stop |
   If the fetch fails, the script warns, skips remote deletion, and still cleans local branches
   against the last fetched state. Say so in the report.
4. **Offer the rest.** List the other branches with why each qualifies (`merged`,
   `squash-merged`, `upstream gone`, ...) and ask once whether to delete them too. Under
   `/ship-it` or a post-merge skill, this question ends the run's report. On yes, run step 3
   again with `--only` for those branches; the script re-checks each one, so a branch that
   changed since the dry run is kept.
5. Report what was deleted (local and remote), what was offered and the answer, what was kept and
   why, a worktree the script left detached, and the `Deleted branch <name> (was <sha>)` lines, so
   the user can restore a local branch with `git branch <name> <sha>`.

## Afterwards: free up the context
A finished merge is the best moment to drop a long conversation: every later call re-sends all of
it. When this skill ends the run, do one of these; under `/ship-it`, leave it to the final report.

- **With a tool that requests a compaction** (such as `request_compact` from the `smart-compact`
  plugin): call it as the last step, with what the summary must keep: the outcome, open
  follow-ups, and the next step if there is one. It decides whether to ask the user first. If it
  turns the request down because the context is still small, say nothing more. Don't call it while
  an offer or question is waiting for an answer, or when the project or user chose `/clear`;
  suggest a command as below instead.
- **Without one**: close the report with one line that suggests `/clear` or `/compact`. The user
  has to type these: a skill can't run them. Don't wait for an answer.

| Situation | Suggest (the default, "auto") |
|-----------|-------------------------------|
| The task is done and nothing is left to continue | `/clear` |
| Work goes on in this conversation: a next step, an open PR, a failed deploy | `/compact <what to keep>`, with the focus filled in, e.g. `/compact keep the plan for PR 2 and its open issues` |

- If an offer or question is still open (such as step 4's), put it first and say to answer it
  before clearing.
- Before suggesting `/clear`, name anything that exists only in this conversation, such as a
  follow-up nobody wrote down, so it isn't lost.
- Do this once per finished run. Leave it out in a sub-agent or a run with nobody to read it,
  when more merges follow in this run, and when nothing was merged since the last suggestion
  and the user only asked for a branch cleanup.
- In a tool without these commands, name its equivalent or leave the line out.

The project's `## prune-it` section, or the user, can set this: "Suggest `/clear`" or "Suggest
`/compact`" always names that one, "Suggest both" lets the user pick, and "Don't suggest clearing
the context" turns all of this off, the tool included.
