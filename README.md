# Rootiest AI Repository

A shareable extension library for **Claude Code** and **Antigravity CLI**
(`agy`). The unit of distribution is a **plugin** — a bundle that can carry
any mix of skills (structured prompt protocols), MCP servers, lifecycle
hooks, and tool-specific extras (slash commands, subagents, rules) — built
from one source tree and published as a native marketplace for both tools.

---

## Table of Contents

- [Plugins](#plugins)
  - [systematic-enumeration](#systematic-enumeration)
  - [date-time](#date-time)
  - [technical-devlog-scribe](#technical-devlog-scribe)
  - [ship-it](#ship-it)
  - [core-essentials](#core-essentials)
  - [file-guard](#file-guard)
  - [task-watch](#task-watch)
  - [github-mcp](#github-mcp)
  - [gitea-mcp](#gitea-mcp)
  - [mattpocock-skills](#mattpocock-skills)
  - [inline-images (deprecated)](#inline-images)
- [Installation](#installation)
  - [Claude Code](#claude-code)
  - [Antigravity CLI (agy)](#antigravity-cli-agy)
- [Repository Structure](#repository-structure)
  - [Anatomy of a Plugin](#anatomy-of-a-plugin)
  - [Restricting a Plugin (or a Skill) to Specific Targets](#restricting-a-plugin-or-a-skill-to-specific-targets)
  - [How Generation Works](#how-generation-works)
- [Private Overlay Builds](#private-overlay-builds)
- [License](#license)

---

## Plugins

### `systematic-enumeration`

**Purpose:** Eliminate counting and membership errors caused by the model's
tendency toward holistic pattern recognition.

When invoked, the AI is required to work through three explicit phases:

1. **Set Definition** — enumerate every member of the finite set before any
   analysis begins.
2. **Atomic Element Testing** — test each item individually, producing a
   `[Item] → [Logic] → [Boolean]` record for every element. For
   character-level checks, the string is split into individual characters to
   bypass tokenization bias.
3. **Reduction & Summation** — aggregate results and self-verify that the number
   of items tested exactly matches the set size; if there is a mismatch, Phase 2
   restarts.

**Use when:** counting characters in a string, verifying a property across a
list of files or variables, or any membership test where a false negative
carries real cost.

---

### `date-time`

**Purpose:** Retrieve the exact, real-time current date and time when a task
depends on the present moment.

The skill runs the system `date` command rather than guessing, then uses the
result for time-sensitive reasoning.

**Use when:** the request asks for the current date/time, uses relative
expressions ("today", "next week", "recently"), or needs an age, duration,
countdown, or check of whether an event has already occurred.

---

### `technical-devlog-scribe`

**Purpose:** Produce a dense, objective technical summary of a development
session as a durable historical record optimized for future context loading.

The skill writes a structured Markdown file to
`AGENTS/devlogs/<kebab-case-short-description>.md`, with YAML frontmatter (date,
title, tags, status) followed by the session summary. It relies strictly on
what happened in the session — no hallucinated external constraints — and
avoids conversational filler.

**Use when:** you say "session wrap-up," "write a devlog," "done for the day,"
or want an auditable record of what changed and why.

---

### `ship-it`

**Purpose:** Ship pending work end to end in one command: docs sync and code
audit, PR, CI, merge, syncing `main`, cleaning up branches, and deploying.

`/ship-it` runs each step as its own sub-skill, in order, and stops when a step
fails its gate. Every sub-skill can also be run on its own:

| Phase | Sub-skill | What it does |
|-------|-----------|--------------|
| 1 | `/ship-it:doc-it` | Syncs the docs with the code, then audits the changed code. **Halts the whole workflow** on any breaking issue. |
| 2 | `/ship-it:push-it` | Branches, commits, tests, pushes, and opens the PR. |
| 3 | `/ship-it:verify-it` | Waits for CI on the PR head. |
| 4a | `/ship-it:merge-it` | Merges the PR once you approve, or without asking when the project's rules allow it or on a full-ship. Decline and it stops with the PR link. |
| 4b | `/ship-it:sync-it` | After the merge (or once you say you merged it yourself): watches CI on the merge commit and fast-forwards local `main`. |
| 5 | `/ship-it:prune-it` | Right after Phase 4b, without asking: deletes this run's merged branches and offers any other merged branches. |
| 6 | `/ship-it:deploy-it` | Deploys `main` with the project's deploy steps, once you approve, when the project's rules allow it, or on a full-ship. A project with nothing to deploy just reports that. |

**Use when:** you say "Ship this," "Publish my changes," or invoke `/ship-it`.

**Full-ship:** say "full-ship" (also "fully-ship" or "full-ship-it", always
hyphenated) and the run goes from start to finish without stopping for
approvals: it merges, force-pushes stacked branches when a squash merge needs
it, and deploys without asking. Failed gates still stop it, rollbacks and other
people's branches keep their usual rules, and it still shows the deploy plan it
runs. "Full ship" or "fully ship" with a space is a standard run. A project
can turn it off with "No full-ship runs." in its `## ship-it` section (the
agent then asks "Are you sure?" the first time you request one), or keep some
approvals, e.g. for production deploys.

**Forge CLIs:** `gh` on GitHub, and `gt` on Gitea: the official
[Gitea CLI](https://gitea.com/gitea/cli), which replaced the deprecated
`tea`. Log in once with `gt auth login`.

#### Project instructions

A project can tell each step how it ships, so the agent doesn't have to work
it out each run. Steps look for the first of these files:

1. `AGENTS_ship-it.md` in the repo root
2. `AGENTS/AGENTS_ship-it.md`
3. `docs/ship-it.md`

Each `##` section is read by the step of the same name (`## push-it`,
`## verify-it`, …), and `## ship-it` holds rules for the whole run. A section
overrides that step's defaults; anything left out keeps them. Commit
`docs/ship-it.md` to share the rules, or use `AGENTS_ship-it.md` to keep them
local; when both exist, `AGENTS_ship-it.md` is used.

You don't have to write it from scratch: after a run that had to work something
out, `/ship-it` offers to save what it learned, and you can ask an agent to
write one for a project. To write or review one yourself, start from
[the template](plugins/ship-it/skills/ship-it/templates/ship-it.md), which
lists every section with what goes in it, or see
[a filled-in example](plugins/ship-it/skills/ship-it/templates/example.md) for
a small web app with staging and production deploys.

#### `doc-it`

Keeps the project's documentation accurate. It first finds the docs root: a
dedicated `docs/`, `wiki/`, or site config (e.g. `mkdocs.yml`) becomes the
Single Source of Truth (SSoT) and gets the detailed updates, with `README.md`
kept as a landing page that links into it. Without one, `README.md` is the
SSoT.

1. **Delta Analysis** — find the last commit that touched the SSoT, diff all
   code changes to `HEAD`, and extract undocumented environment variables, CLI
   flags, or API changes.
2. **Pruning & Update Audit** — route detailed changes to the right files,
   remove stale steps, correct versions and paths, and document new features.
3. **Structural Integrity Check** — verify Quick Start commands, configuration
   keys, and usage examples still match the implementation.
4. **Code Audit** — check the changed code for syntax errors and regressions,
   and stop if anything is breaking.

#### `push-it`

Takes uncommitted local work to an open Pull Request:

1. **Base** — fetch, then branch from `origin/<default>`. On the session's own
   feature branch it stacks a new PR on top of that branch instead; on anyone
   else's it works in a separate worktree and leaves the checkout alone.
2. **Scope** — if staged changes exist, use only those; otherwise the files the
   session changed, staged by name. Other modified or untracked files are
   listed and left out unless you say so; lock files of running programs, logs,
   `.env` files and keys are never committed.
3. **Safe-Commit** — create a `kebab-case` branch, write a
   [Conventional Commits](https://www.conventionalcommits.org/) message, and
   run the project's test/lint/build command. If that fails, nothing is pushed.
4. **Remote** — push and open the PR with a "Why/What" summary and a manual
   verification checklist.

A bundled script, `scripts/push-preflight.sh`, gathers everything the first two
steps need in one call: the project's rules, branches, changed files, PRs from
this branch and labels. Every tool call re-sends the conversation, so fewer
calls make a push cheaper and faster.

#### `verify-it`

Waits on a commit with a single background watcher instead of sleep-polling.
On GitHub it uses `gh pr checks --watch --fail-fast` for a PR head, or
`gh run watch` for a merge commit. On Gitea it runs the bundled
`scripts/gitea-ci-watch.sh` (requires `gt`, the Gitea CLI, and `jq`), which waits until every
Actions run for the commit — including runs still queued, which Gitea does
not yet report as commit statuses — has completed and the combined commit
status is no longer pending. It fails fast on the first failed or cancelled
check; a commit with no CI is reported, not treated as a failure. Requests that
fail while the forge restarts or is unreachable are repeated for up to a minute;
a rejected login or a missing repository ends the watch at once.

#### `merge-it`

Merges one PR or several, one at a time. Stacked PRs (a PR based on another
open PR's branch) merge bottom-up; independent ones by PR number. Before each
merge it checks the PR is open and mergeable, has no requested changes, and
has green CI (via `verify-it`).

The facts for that come from one run of the bundled
`scripts/merge-preflight.sh` (requires `jq`, and `gt` or `gh`), which also reads
the issues each PR refers to.

It asks before merging unless you already asked it to merge those PRs, the
run is a full-ship, or the project's `## merge-it` section allows it for this
PR, e.g. "merge without approval if the PR only touches docs." It says which
rule matched.

After each merge it updates the issues the PR refers to (`Closes`, `Refs`, or a
plain mention, in this repository or another): it ticks the checklist items the
merged change finished, comments with what is done and what is still open, and
reopens an issue that `Closes` shut with boxes still open. It ticks only what
the diff shows done, never items that wait on a deploy or a decision.

Between merges it waits for the merge commit's CI and any automated commits
the project expects, then retargets stacked children to the new base. After a
squash or rebase merge, the child also has to be rebased and force-pushed
(`--force-with-lease`), which it asks about first unless the project allows it.
It uses the project's merge method, else a merge commit, and leaves branch
deletion to `prune-it`.

#### `sync-it`

Gets the merge commit from the PR (not from `origin/main`), watches its CI with
`verify-it`, then runs `git pull --ff-only` on `main` to pick up any automated
post-merge commits. It never merges or rebases local `main` itself. In a linked
worktree, when `main` is checked out in another one, it detaches the worktree at
`origin/main` instead.

#### `prune-it`

**Purpose:** Sweep up after merged work. A bundled bash script does the
work, so it behaves the same in any shell and without the fish config; it
makes the same decisions as the fish config's `git-sweep` function (the
successor to `git-clean`).

It fetches and prunes the remote, fast-forwards the local default branch,
then deletes:

- **Local branches** merged into `origin/<default>`, or whose remote branch
  is gone and whose content is merged.
- **Remote branches** merged into `origin/<default>`, unless they are the
  head of an open PR.

Open PRs are listed with whatever works: `gh`, `gt` or `glab`, else
`curl` with a token from the environment (sent only to the host it belongs
to), else anonymous `curl` for a public repository. GitHub, Gitea/Forgejo
and GitLab are supported, self-hosted included. If nothing works, no remote
branch is deleted; local cleanup never needs any of it.

"Merged" covers merge commits, fast-forwards, rebase merges, and squash
merges; `git branch --merged` alone misses the last two. A branch with
unmerged commits is kept (gone local branches are deleted with `--force`;
unmerged remote branches never are). Also kept: protected names (`main`,
`master`, `develop`, `release/*`, …), `--keep` names, branches checked out
in another worktree, and new branches with no commits yet. It switches off
the current branch before deleting it (in a linked worktree it detaches at
`origin/<default>` when the default branch is checked out elsewhere), and keeps
the branch instead if tracked files have uncommitted changes. The skill always
dry-runs and shows the plan before deleting anything.

Pruning always follows a merge, without being asked: `/ship-it` runs it right
after syncing `main`, and `merge-it`, `sync-it` and `deploy-it` end with it
when they run on their own (unless it already ran since the last merge). It
sorts what the dry run would delete into two groups:

- **Own:** the head branches of PRs merged in this session and branches the
  session or its sub-agents created. Deleted without asking.
- **Other:** older merged branches and anything another session may be using.
  Listed with an offer to delete them, and left alone unless you agree.

Asking for the cleanup outright (`/ship-it:prune-it`, "prune the merged
branches") approves both groups. The script's `--only` option deletes just the
named branches and lists the rest as `skip`. A project's `## prune-it` section
can change the rules: prune every merged branch without asking, always ask
first, stop offering other branches, or not prune unless asked.

After a merge, the run ends by freeing up the conversation. A skill can't run
`/clear` or `/compact` itself, so it suggests one: `/clear` when the task is
done, or `/compact` with a focus filled in when work goes on. With a plugin that
gives Claude a compaction tool, such as
[smart-compact](https://github.com/hellosverre/smart-compact), it calls that
instead, and the plugin asks you or compacts on its own, as you set it. The
`## prune-it` section can fix the choice ("Suggest `/clear`", "Suggest
`/compact`", "Suggest both") or turn it off ("Don't suggest clearing the
context").

**Use when:** you invoke `/ship-it:prune-it` or `git-clean`, or ask to clean
up, prune, or tidy branches. It also runs by itself after every merge.

#### `deploy-it`

Deploys what is on the default branch, after checking local `main` matches
the remote and has no uncommitted changes. The project's `## deploy-it`
section is the source of truth: commands, environments, verification,
rollback, and when no approval is needed (e.g. "staging without asking,
production needs approval").

Without a section it works out the plan from the repo: a CI workflow that
deploys on merge, a `deploy` target or script, or container and hosting
config. A plan it worked out is always shown and approved before anything
runs (a full-ship shows it and goes ahead), and afterwards it offers to save it to `docs/ship-it.md`. When the
deploy happens in CI, it watches that run instead of deploying by hand. If
nothing turns up, it reports "no deploy configured" and `/ship-it` still
succeeds.

After deploying it verifies (health-check URL, service status, or the CI job)
and reports. On failure it stops; it rolls back only if the project says how,
and asks first unless told to roll back automatically.

**Use when:** you invoke `/ship-it:deploy-it` or ask to deploy, release, or
roll out the project. `/ship-it` runs it last, after branch cleanup.

---

### `core-essentials`

**Purpose:** Cross-tool utilities that don't belong to a single workflow.

Bundles two skills:

- `delegate-agy` hands a subtask off to the Antigravity CLI (`agy`) in
  headless mode — useful for a second opinion, external grounded research,
  or a large multi-file audit (>500 lines) that would otherwise bloat the
  current context. The job gets a scratch copy of the files it needs, the
  terminal sandbox, a time limit and a JSON schema for its answer. Only
  makes sense run *from* Claude Code, so its `SKILL.md` declares `targets: [claude-code]` and has no agy output.
- `agents-housekeeping` tells an agent what to do with the uncommitted
  cleanup `agents-init` leaves when it retires an old layout (today, the
  `.gitignore` lines of the superpowers `docs/` wiring): commit it on its
  own, in the next commit or a PR of its own as the project or user
  directs, and never revert it. Built for both targets.

---

### `file-guard`

**Purpose:** Keep agents away from files you name, such as one that holds
credentials, in both Claude Code and agy.

A `PreToolUse` hook refuses any tool call whose arguments name a listed file,
whether it is a file tool, a search or a shell command. List the files in
`~/.config/file-guard/files`, one name per line (`#` starts a comment; of a
path, only the last part counts):

```
# files agents must not open
keys.env
```

Without that file the hook does nothing. It needs `python3`. The text of an
edit is not checked, so documentation may mention a listed name, and neither
are the agent's questions and plans. A shell command that mentions the name is
refused whatever it does, and a short name also matches inside longer ones. If
the hook fails or takes over 10 seconds, the tool reports that and the call
goes ahead.

The hook only sees names. A recursive search or a copy of the whole folder
does not name the file, so also deny the path in each tool's own settings:

- Claude Code, `~/.claude/settings.json`:
  `{"permissions": {"deny": ["Read(~/path/to/keys.env)", "Edit(~/path/to/keys.env)"]}}`
- agy, `~/.gemini/antigravity-cli/settings.json` (absolute path; also blocks
  writing): `{"permissions": {"deny": ["read_file(/home/you/path/to/keys.env)"]}}`

---

### `task-watch`

**Purpose:** Find background shells that are stuck or left over, such as a
`wait` or a check loop on something that no longer exists, before they sit
there for hours. Claude Code only.

A `PostToolUse` hook gives every background shell its own watcher, which ends
with the shell and costs no tokens while there is nothing to report. When the
shell has written nothing and used next to no CPU for 15 minutes, the hook
wakes the session, idle or not, and Claude is told the task's id, command, age
and processes. Two minutes are enough when the task's working folder was
deleted. Claude then stops the task if its work is done or can never finish,
leaves it if it is meant to keep running, or asks you. Each task is reported
once at most.

The hook itself never stops anything. It only looks at processes that write to
the task's own output file, and their children, so it never reports another
session's or your own processes.

To change the defaults, set these variables under `env` in
`~/.claude/settings.json`, or in a project's `.claude/settings.json`:

| Variable | Default | Meaning |
|---|---|---|
| `TASK_WATCH_MINUTES` | `15` | Minutes of silence before a report; `0` turns the hook off |
| `TASK_WATCH_IGNORE` | none | Regular expression; matching commands are never reported |

```json
{ "env": { "TASK_WATCH_MINUTES": "30", "TASK_WATCH_IGNORE": "npm run dev|vite" } }
```

It needs `python3` and `/proc` (Linux or WSL); elsewhere it does nothing.
Silence is all it can see: a build on a remote host that prints nothing is
reported too, and a stuck loop that keeps printing or keeps the CPU busy is
not. There is no `agy` build, because agy documents no way for a hook to wake
an idle session.

---

### `github-mcp`

**Purpose:** Connect Claude Code/agy to GitHub via the official
`@modelcontextprotocol/server-github`, authenticated with a
`GITHUB_PERSONAL_ACCESS_TOKEN` you set locally — never stored in the repo.

---

### `gitea-mcp`

**Purpose:** Connect Claude Code/agy to a Gitea instance via the official
`gitea-mcp` server, authenticated with `GITEA_HOST`/`GITEA_ACCESS_TOKEN`
you set locally.

Split from `github-mcp` into its own plugin so you can install either,
both, or neither independently.

---

### `mattpocock-skills`

**Purpose:** Matt Pocock's agent skills for real engineering — grilling,
spec/ticket flows, TDD, code review, domain modelling and more.

This is a third-party plugin from
[mattpocock/skills](https://github.com/mattpocock/skills), not maintained in
this repo. Our marketplace entry points straight at that repo (via
`source: {"source": "github", "repo": "mattpocock/skills"}`), so installing
it through us always fetches the current upstream version — nothing is
vendored or copied. Claude Code-only; see
[Antigravity CLI (agy)](#antigravity-cli-agy) below for why.

---

### `inline-images`

> **Deprecated.** Claude Code now draws images in the terminal itself, so with
> this plugin they appear twice. Remove it with
> `claude plugin uninstall inline-images@rootiest-ai`.

**Purpose:** Draw PNG images inline in the Claude Code terminal instead of a
one-line `[image] file.png` reference: the images Claude reads, the ones it
sends you, and the ones you paste into the prompt (drawn under your message
once you send it).

`inline-images` is by Brian Pravato
([kbrianps/claude-inline-images](https://github.com/kbrianps/claude-inline-images),
MIT). Our marketplace entry installs it from the
[rootiest/claude-inline-images](https://github.com/rootiest/claude-inline-images)
fork's `feat/pasted-images` branch, which adds the pasted images; nothing is
vendored here. It needs a terminal that speaks the kitty graphics protocol
(Ghostty, kitty, or tmux with passthrough) and Claude Code 2.1.287 or newer.
Claude Code-only.

---

## Installation

This repository is a native plugin marketplace for both tools — there is no
install script. Each plugin can be installed individually, or the skills of
all of them as one bundle (`rootiest-ai-all`).

### Claude Code

From inside a Claude Code session:

```
/plugin marketplace add rootiest/rootiest-ai
/plugin install ship-it@rootiest-ai
```

Or from a regular shell, before starting a session:

```bash
claude plugin marketplace add rootiest/rootiest-ai
```

The `owner/repo` shorthand resolves against GitHub, so it works because
this repo is mirrored to
[github.com/rootiest/rootiest-ai](https://github.com/rootiest/rootiest-ai)
on every push to our canonical Gitea remote. If you're pointing at a fork
or a private mirror instead, use the full clone URL:
`/plugin marketplace add https://git.rootiest.dev/rootiest/rootiest-ai.git`.

Install every skill at once (hooks and MCP servers come only with their own
plugins):

```
/plugin install rootiest-ai-all@rootiest-ai
```

Run `/plugin marketplace update` to pick up newly published plugins.

### Antigravity CLI (`agy`)

Third-party plugins pulled in via `external` (see below) aren't offered
here at all — agy has no marketplace-style external-source mechanism, and
their hooks/MCP servers are built assuming Claude Code's plugin runtime
(e.g. resolving `${CLAUDE_PLUGIN_ROOT}`), so there'd be nothing correct to
translate even if we vendored them.

agy documents a `plugins.json` "entries" mechanism for pointing it at an
external directory of plugins, but empirically it doesn't reliably load
one as a bundle — hooks and MCP servers inside a `plugins/<name>/` folder
are never picked up that way, only a stray skill occasionally surfaces via
agy's generic skill-walk. What does reliably work is placing things
directly where agy actually looks: `~/.gemini/config/skills/<name>/`,
`~/.gemini/config/mcp_config.json`, `~/.gemini/config/hooks.json`.
`scripts/install_agy.py` does exactly that from a generated `dist/agy`:

```bash
git clone https://git.rootiest.dev/rootiest/rootiest-ai.git ~/rootiest-ai
cd ~/rootiest-ai
python3 scripts/generate_plugins.py          # produces dist/agy/**
python3 scripts/install_agy.py --all         # symlinks skills, merges MCP/hooks into ~/.gemini/config
```

It symlinks each skill (so `git pull` + re-running the script — or just
`git pull` alone, since skills are live symlinks — keeps them current) and
merges each plugin's `mcpServers`/hooks into the shared global config
files without touching unrelated entries already there. Install specific
plugins by name instead of `--all`, add `--project` to target a project's
`.agents/` instead of the global config, or `--uninstall` to cleanly
remove exactly what was added.

What it installed is recorded in `rootiest-ai-installed.json` next to those
files. The next run removes recorded entries that the build no longer has:
with `--all` those of every plugin, otherwise those of the plugins you name.
Entries of another build stay while its folder exists. Entries it did not
install, or that you changed since, stay as they are. A skill with a name the build
needs stops the run before anything changes; an MCP server or hook group is
kept with a warning. Links from versions without the record are adopted when
they point to the build being installed; remove older ones by hand.

---

## Repository Structure

### Anatomy of a Plugin

Every plugin lives under `plugins/<name>/` and is the single source of
truth for that name — nothing under `plugins/` is ever written by the
generator. A plugin can bundle any subset of:

```
plugins/<name>/
├── plugin.json          # required: name, description, version, author
├── skills/<skill>/SKILL.md   # 0+ skills (YAML frontmatter: name, description, version, author)
├── skills/<skill>/scripts/   # optional: helper scripts, shipped with the skill
├── hooks.json            # optional: lifecycle hooks, Claude-shaped event → matcher groups
├── scripts/               # optional: what hooks.json runs, as "${CLAUDE_PLUGIN_ROOT}/scripts/<file>"
├── mcp.json              # optional: {"mcpServers": {...}}
├── rules/AGENTS.md        # optional: agy-only, always-on project rules
├── commands/*.md          # optional: Claude Code-only slash commands
└── agents/*.md            # optional: Claude Code-only subagents
```

Anything else at the plugin root fails validation, since the generator would
not ship it. Each skill directory is copied whole, so a skill reaches its
helper scripts by a path relative to its own `SKILL.md`. Skill names must be
unique across all plugins of a target, because the bundle and agy keep them in
one folder; `--check` names both plugins when two clash.

`hooks.json` and `mcp.json` are translated per target rather than copied
verbatim where the two tools' schemas diverge:

- MCP: the shared `mcpServers` shape passes straight through to Claude's
  `.mcp.json`; a `url`/`serverUrl` remote entry becomes agy's
  `serverUrl` field in `mcp_config.json` (agy gets only the URL, no headers).
  A server may carry an `"agy"` object that replaces the whole entry for agy
  and is left out of Claude's `.mcp.json`: for example a remote server with
  an `Authorization` header for Claude Code and a local stdio server for agy.
- Hooks: Claude Code has far more event types than agy documents. Events
  agy doesn't support (`SessionStart`, `TaskCreated`, etc.) simply stay
  Claude-only — the agy output only carries `PreToolUse`/`PostToolUse`
  (kept grouped with their `matcher`) and `PreInvocation`/`PostInvocation`/
  `Stop` (flattened to agy's handler-list shape, since agy doesn't group
  those by matcher). `${CLAUDE_PLUGIN_ROOT}` in a hook's `command` becomes
  agy's `${PLUGIN_ROOT}`; any other `CLAUDE_PLUGIN_*` variable that would
  reach agy, in hooks or MCP servers, fails validation.
- `rules/` has no Claude Code plugin equivalent and is skipped for that
  target; `commands/`/`agents/` have no agy equivalent and are skipped for
  that target.

A plugin can instead declare `external` in its `plugin.json` — a
target-keyed map of Claude Code marketplace `source` objects — to point at
a third-party plugin we don't own or vendor, instead of carrying any of
the local content above:

```json
{
  "name": "mattpocock-skills",
  "description": "...",
  "targets": ["claude-code"],
  "external": {
    "claude-code": { "source": "github", "repo": "owner/repo" }
  }
}
```

The generator emits that `source` object verbatim into
`.claude-plugin/marketplace.json` instead of a local `./dist/...` path, so
`/plugin install` fetches the plugin's real content straight from upstream
at install time — it's never copied into this repo and never goes stale.
A plugin with `external` must not also carry local skills/hooks/mcp/rules/
commands/agents, and today only the `claude-code` target supports it (see
[mattpocock-skills](#mattpocock-skills) above).

### Restricting a Plugin (or a Skill) to Specific Targets

Some content only makes sense for one tool — `delegate-agy` (Claude Code
shelling out to `agy`) has no reason to exist *inside* agy, for instance.
Declare a `targets` list wherever it's needed:

- In `plugin.json`, `"targets": ["claude-code"]` restricts the **whole
  plugin** — including any hooks/mcp/rules/commands/agents it bundles —
  to just the listed targets.
- In a skill's own `SKILL.md` frontmatter, `targets: [claude-code]`
  restricts **just that skill**, independent of its sibling skills in the
  same plugin. A skill's targets are narrowed to, never wider than, its
  plugin's own targets.

Omitting `targets` (the default everywhere) means "every target in
`manifest.yaml`" — today's behavior for every existing plugin. A plugin
left with no content at all for a given target (every skill excluded, and
nothing of its own) is skipped entirely for that target — no empty output
directory, no marketplace entry.

### How Generation Works

`scripts/generate_plugins.py` reads `manifest.yaml` (marketplace metadata,
bundle id, target list) and every `plugins/<name>/`, then regenerates:

| Path | Generated for |
|---|---|
| `.claude-plugin/marketplace.json` | Claude Code plugin marketplace |
| `dist/claude-code/**` | Claude Code plugin directories (linked from the marketplace) |
| `dist/agy/**` | Antigravity CLI (`agy`) plugin directories — an intermediate; run `scripts/install_agy.py` to actually get them into agy |

CI (`.github/workflows/plugins.yml`) runs the generator on every push to
`main` that touches `plugins/`, `manifest.yaml`, or the generator itself,
and commits the regenerated output; it can also be re-run on demand from
the Actions tab (`workflow_dispatch`). Pull requests run the same generator
with `--check --since "$BASE_REF"` (where `BASE_REF` is `origin/<base_ref>`,
with `fetch-depth: 0`) to catch missing/invalid `plugin.json`/`SKILL.md`
frontmatter and require a higher semantic `version` in `plugins/<name>/plugin.json`
whenever any file in `plugins/<name>/` changed since the merge base (installed
copies are updated only when `version` changes; added or removed plugins pass,
and generated files outside `plugins/<name>/` do not trigger a bump). `--since` requires `--check`, and an unknown ref or missing git history fails
validation. Pull requests also run `bash tests/run.sh`,
which tests the generator output and `ship-it`'s scripts in throwaway
repositories with stub forge CLIs (it needs `git`, `jq` and the generator's
Python requirements).

Don't hand-edit anything under `.claude-plugin/` or `dist/` — edit the
source plugin or `manifest.yaml` and let the generator regenerate them.

---

## Private Overlay Builds

The generator supports layering an additional, non-public source of
plugins on top of this repo — for keeping PII, tokens, API keys, or
personal-only plugins out of a public repo's git history entirely, while
still reusing the same plugin format and generator.

```bash
# Layer a second, already-cloned repo on top of this one (here its path is in ROOTIEST_AI_PRIVATE)
python3 scripts/generate_plugins.py --source . --source "$ROOTIEST_AI_PRIVATE"

# Or have the generator clone it (token read from an env var, never a CLI argument)
export PRIVATE_TOKEN=...
python3 scripts/generate_plugins.py \
  --private-repo https://git.example.com/you/rootiest-ai-private.git \
  --private-ref main \
  --private-token-env PRIVATE_TOKEN
```

A later `--source` overlays the earlier ones per plugin: a plugin name that
only exists in the private source is added; a plugin name that exists in
both is merged file-by-file, with the private copy winning on conflicts
(e.g. supplying a real `mcp.json` where the public plugin ships a
placeholder).

Output never lands in this repo's tracked paths for an overlaid build —
`--out` defaults to `dist-private/` (gitignored) whenever more than one
source is in play. Add `--install-local` to also drop the result straight
into `~/.claude/plugins/marketplaces/<name>-private/` and print the
`~/.gemini/config/plugins.json` entry for agy, so a personal build is
usable immediately without committing anything anywhere.

---

## License

This project is licensed under the **GNU General Public License v3.0 or later (GPL-3.0-or-later)**.

See [LICENSE](LICENSE) for the full license text, or visit <https://www.gnu.org/licenses/gpl-3.0.html>.
