---
name: ship-it
description: Ships pending work end to end - syncs docs and audits code, opens a PR, waits for CI, merges with approval, syncs main, prunes merged branches, and deploys. "Full-ship" or "fully-ship" runs it all without stopping for approvals.
version: 3.4.0
user-invocable: true
author: Rootiest
---

# /ship-it

## Instructions
Run the phases below in order. Each phase is a sub-skill of this plugin: invoke it and follow
its instructions. Do not repeat its steps here, and do not start the next phase unless the
current one passed its gate.

Sub-skills are named by skill, not plugin: `/ship-it:doc-it` is the `doc-it` skill. When installed
from the `rootiest-ai-all` bundle, the same skills sit under that prefix instead.

Pass along what earlier phases produced (PR number, branch, commit SHAs) so the sub-skills don't
have to rediscover it.

## Project instructions
Before Phase 1, look for the project's ship-it instructions once and use the first file that
exists. Read the whole file in one call, then don't read it again:

1. `AGENTS_ship-it.md` in the repo root
2. `AGENTS/AGENTS_ship-it.md`
3. `docs/ship-it.md`

- The `## ship-it` section holds rules for the whole run (e.g. phases to skip). Follow it.
- Each other `## <sub-skill>` section belongs to that step. Hand it to the sub-skill when you
  invoke it, so it doesn't search again. Where a section conflicts with a sub-skill's defaults,
  the section wins.
- No file means every step uses its defaults.

`templates/ship-it.md` in this skill's directory is a starting point listing every section, and
`templates/example.md` is a filled-in example.

## Full-ship
A full-ship is a `/ship-it` run that goes from start to finish without stopping to ask for
approval at any step, even where a sub-skill or the project's instructions would normally ask.

**What starts one.** The user's request says "full-ship", "fully-ship" or "full-ship-it", with
the hyphen (any case, e.g. "full-ship this", "full-ship #42"). Nothing else does: "full ship" or
"fully ship" with a space, "ship it all", or "ship everything" is a standard run that asks as
usual.
Don't infer a full-ship from urgency or from earlier runs.

**What it approves.** Every approval the run would otherwise wait for, decided up front:
- Phase 4a: merging every PR in the run (`merge-it` Step 3), and force-pushing stacked children
  after a squash or rebase merge (`merge-it` Step 6).
- Phase 6: deploying, with a documented plan or one `deploy-it` worked out (`deploy-it` Step 3).
  Still show the plan in your output before running it, so the user can see what ran.
- Any "ask before" in the project's own sections that guards a normal step of the run.

Hand `full-ship` to each sub-skill you invoke, with this section's limits, so it skips its
approval prompt. Where a sub-skill would have asked, say in its report that the full-ship
approved it.

**What it doesn't change.**
- Gates still gate. A breaking issue in Phase 1, a failed push or check, red CI, requested
  changes, an unmergeable PR, or a failed deploy stops the run exactly as it would otherwise.
- A stop for something unexpected is not an approval step: a dirty or off-branch checkout, a
  state the project's section says to "report and ask" about, an ambiguous input. Report it and
  ask, as a standard run would.
- It approves only what the standard run does. Rolling back a failed deploy, `--force` pruning,
  uninstalling or deleting anything outside the run, and other people's merged branches (still
  offered at the end, never deleted) all keep their usual rules.
- Tool permission prompts and the session's own permission rules are outside this skill and
  still apply.

**When the project disallows it.** The project's `## ship-it` section may say full-ship is not
allowed (e.g. "No full-ship runs."), or keep particular approvals (e.g. "Full-ship may merge but
production deploys still need approval."). For a partial rule, run the full-ship and keep asking
at the steps it names. When full-ship is disallowed, before Phase 1 ask once:

> Are you sure? This project's ship-it rules disallow full-ship runs. A full-ship merges and
> deploys without asking for approval at any step, including steps the project would normally
> ask about. Run as a full-ship anyway, or as a standard ship-it that asks at each approval?

"Yes" (or "full-ship anyway") runs the full-ship; anything else runs a standard `/ship-it`.
Ask only the first time a full-ship is requested in this project in the conversation: a later
full-ship request there, after a "yes", doesn't ask again. After a "no", ask again next time.

## Phases

| Phase | Sub-skill | Gate to continue |
|-------|-----------|------------------|
| 1. Docs sync & code audit | `/ship-it:doc-it` | No breaking code issues found. If any are, HALT and report; publish nothing. |
| 2. Publish | `/ship-it:push-it` | Branch pushed and PR opened (includes the Phase 1 docs changes). |
| 3. CI | `/ship-it:verify-it` on the PR head commit | Pass, or no CI registered. On failure or a repeated timeout, report and stop. |
| 4a. Merge | `/ship-it:merge-it` | The PR merged. It asks for approval unless the project's rules allow merging without it, or this is a full-ship. If the user declines, report the PR link and STOP. |
| 4b. Post-merge sync | `/ship-it:sync-it` | Runs after 4a merged the PR, or when the user later says they merged it. |
| 5. Branch cleanup | `/ship-it:prune-it` | Runs right after Phase 4b, only if 4b ran, without asking. |
| 6. Deploy | `/ship-it:deploy-it` | Runs after Phase 5, whatever its result, only if 4b ran. It asks for approval unless the project's rules allow deploying without it, or this is a full-ship. "Nothing to deploy" and a declined deploy both end the run successfully. |

## Phase notes
- **Phase 4a:** hand `merge-it` the PR number and the head commit Phase 3 already watched, so it
  doesn't watch CI again. When the user stops at 4a and later says the PR is merged (or asks you
  to merge it), continue from there: run `merge-it`'s issue step (Step 5) on the merged PR before
  4b, so its issues' checklists catch up.
- **Phase 4b:** hand `sync-it` the merge commit, and its CI result if `merge-it` watched it.
- **Phase 5:** pruning is not a step to offer or confirm: once 4b has run, it always runs. Hand
  `prune-it` this run's own branches: the head branch of every PR merged in this run, and any
  branch this session or its sub-agents created. It deletes those without asking, offers the
  other merged branches it finds, and leaves them alone unless the user agrees. Don't hold up
  Phase 6 for that answer: put the offer at the end of the final report. Skip it only when the
  user said not to prune, or the project's `## ship-it` or `## prune-it` section says not to
  prune automatically. Don't pass
  `--force` unless the user asked for it.
- **Phase 6:** a failed deploy is reported as the run's result; don't retry or roll back unless
  the project's `## deploy-it` section says to.
- **Fallback:** if a sub-skill is unavailable, do its job inline from its description. For Phase 5
  that means deleting only this run's merged head branches: `git push origin --delete <branch>`
  (skip if the remote branch is already gone), then `git fetch --prune` and
  `git branch -D <branch>`.

## Final report
One summary covering every phase that ran. On a full-ship, say so first, list each approval it
stood in for, and any step that still asked and why. Then: docs changes, the PR link, CI results
(PR head and merge commit), the merge and any approval rule applied, commits pulled into `main`, branches
deleted and kept, and the deploy result (or that there was nothing to deploy). End with
`prune-it`'s offer of other merged branches, if it made one, and after it free up the context as
`prune-it`'s "Afterwards" section describes (a compaction request, or a line suggesting `/clear` or
`/compact`), as the project's `## prune-it` section sets it. Skip that when the run merged nothing. Name the project
instructions file used, or say there was none.

If there was none and a step had to work out something project-specific (which checks to run,
where the docs live, an expected automated commit), offer to save what you learned to
`docs/ship-it.md`, starting from `templates/ship-it.md`, so the next run doesn't have to work
it out again. Only offer; don't write it unasked.
