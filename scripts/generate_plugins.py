#!/usr/bin/env python3
"""Generate per-agent plugin/marketplace trees from the plugins/ SSoT.

A "plugin" is a directory under `plugins/<name>/` that may bundle any mix of:

  - plugin.json        (required marker + metadata: name, description, version, author,
                         optional targets: ["claude-code", "agy", ...] — restricts the
                         WHOLE plugin, including its hooks/mcp/rules/commands/agents, to
                         only the listed targets; default is every target in manifest.yaml)
  - skills/<name>/SKILL.md   (0+ skills; the whole skill directory is shipped verbatim,
                         so helper scripts belong in skills/<name>/scripts/; a
                         skill's own frontmatter may also declare
                         `targets:` to further restrict just that one skill, independent
                         of its sibling skills — narrowed to, never wider than, the
                         plugin's own `targets`)
  - hooks.json          (canonical, Claude-shaped: {"<EventName>": [<matcher-group>, ...]})
  - scripts/            (what hooks.json runs, as "${CLAUDE_PLUGIN_ROOT}/scripts/<file>";
                         needs a hooks.json)
  - mcp.json            ({"mcpServers": {...}}, shared shape across targets; a server
                         may carry an "agy" object that replaces it for agy only)
  - rules/AGENTS.md     (agy-only; ignored by the Claude Code target)
  - commands/*.md       (Claude Code-only slash commands)
  - agents/*.md         (Claude Code-only subagents)

Alternatively, a plugin.json may declare `external` instead of carrying any local
content at all — a target-keyed map of Claude Code marketplace `source` objects
pointing at a third-party plugin we don't own or vendor, e.g.:

  {
    "name": "mattpocock-skills",
    "external": { "claude-code": { "source": "github", "repo": "owner/repo" } }
  }

For each listed target, the marketplace entry's `source` is emitted verbatim instead
of a `./dist/<target>/<name>` path — the plugin's real content is fetched straight
from upstream at install time, so it's never copied into this repo and never goes
stale. A plugin with `external` must not also carry local skills/hooks/mcp/rules/
commands/agents (pick one or the other), and today only the claude-code target
supports it — agy has no marketplace-style external-source mechanism.

A plugin that ends up with no content at all for a given target (every
skill excluded, and no hooks/mcp/rules/commands/agents of its own) is
skipped entirely for that target — it never gets an empty output directory
or marketplace entry.

One or more source roots (each containing its own `plugins/` directory) are
layered together — a later source overlays/overrides an earlier one on a
per-plugin, per-file basis. This is how a private repo (PII/tokens/local-only
plugins) can extend or override the public plugin set without either repo
knowing about the other's internals.

Regenerates, under --out (default: repo root, i.e. today's committed paths):

  - .claude-plugin/marketplace.json      (Claude Code target)
  - dist/agy/**                          (Antigravity CLI target)

Run with --check to only validate the SSoT (plugin.json/SKILL.md frontmatter,
manifest.yaml) and skip writing any output — used as the pull-request gate.
Add --since <git ref> with --check to also fail when any file under a plugin
directory changed between the merge base of <git ref> and HEAD without a
higher semantic version in that plugin's plugin.json.
"""
from __future__ import annotations

import argparse
import copy
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tempfile
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
MANIFEST_PATH = ROOT / "manifest.yaml"

REQUIRED_PLUGIN_FIELDS = ("name", "description")
REQUIRED_SKILL_FIELDS = ("name", "description")

# agy only documents these five hook events; everything else is Claude-only.
AGY_GROUPED_EVENTS = ("PreToolUse", "PostToolUse")
AGY_FLAT_EVENTS = ("PreInvocation", "PostInvocation", "Stop")

# Everything else at a plugin's root would be silently dropped from dist/, so reject it.
PLUGIN_ENTRIES = {"plugin.json", "skills", "hooks.json", "scripts", "mcp.json", "rules", "commands", "agents"}

# The plugin's own folder: Claude Code puts its path in for ${CLAUDE_PLUGIN_ROOT}, and agy sets
# PLUGIN_ROOT for the hooks of a plugin. scripts/install_agy.py fills it in for merged hooks.
CLAUDE_PLUGIN_ROOT = "${CLAUDE_PLUGIN_ROOT}"
AGY_PLUGIN_ROOT = "${PLUGIN_ROOT}"


class ValidationError(Exception):
    pass


# ── Manifest / Frontmatter Loading ───────────────────────────────────────────


def load_manifest() -> dict:
    with MANIFEST_PATH.open("r", encoding="utf-8") as f:
        manifest = yaml.safe_load(f)
    for key in ("marketplace", "bundle", "targets"):
        if key not in manifest:
            raise ValidationError(f"manifest.yaml is missing required key '{key}'")
    return manifest


def load_json(path: Path) -> dict:
    try:
        return json.loads(path.read_text(encoding="utf-8"))
    except json.JSONDecodeError as e:
        raise ValidationError(f"{path}: invalid JSON ({e})")


def parse_skill_frontmatter(skill_md: Path) -> dict:
    text = skill_md.read_text(encoding="utf-8")
    if not text.startswith("---\n"):
        raise ValidationError(f"{skill_md}: missing YAML frontmatter delimiter")
    end = text.find("\n---", 4)
    if end == -1:
        raise ValidationError(f"{skill_md}: unterminated YAML frontmatter")
    data = yaml.safe_load(text[4:end]) or {}
    for field in REQUIRED_SKILL_FIELDS:
        if not data.get(field):
            raise ValidationError(f"{skill_md}: frontmatter missing required field '{field}'")
    return data


# ── Source Discovery & Layering ──────────────────────────────────────────────


def collect_layers(source_roots: list[Path]) -> "dict[str, list[Path]]":
    """Map plugin name -> ordered list of source dirs (base first, overlays after)."""
    layers: dict[str, list[Path]] = {}
    for root in source_roots:
        plugins_dir = root / "plugins"
        if not plugins_dir.is_dir():
            continue
        for plugin_dir in sorted(plugins_dir.iterdir()):
            if not plugin_dir.is_dir():
                continue
            layers.setdefault(plugin_dir.name, []).append(plugin_dir)
    if not layers:
        raise ValidationError(
            f"no plugins found under plugins/ in any source root: {[str(r) for r in source_roots]}"
        )
    return layers


def merge_layers(layers: "dict[str, list[Path]]", workdir: Path) -> Path:
    """Flatten each plugin's layers into a single merged directory (later wins)."""
    merged_root = workdir / "merged-plugins"
    merged_root.mkdir(parents=True, exist_ok=True)
    for name, dirs in layers.items():
        dest = merged_root / name
        dest.mkdir(parents=True, exist_ok=True)
        for d in dirs:
            shutil.copytree(d, dest, dirs_exist_ok=True)
    return merged_root


def validate_targets(value: "list | None", valid_targets: list[str], context: str) -> "list[str] | None":
    """Validate an optional 'targets' restriction list. None means 'all targets'."""
    if value is None:
        return None
    if not isinstance(value, list) or not value:
        raise ValidationError(f"{context}: 'targets' must be a non-empty list")
    for t in value:
        if t not in valid_targets:
            raise ValidationError(f"{context}: unknown target '{t}' (valid: {', '.join(valid_targets)})")
    return value


def validate_author(value: "dict | str | None", context: str) -> None:
    """Validate an optional 'author' field. The Claude Code marketplace/plugin
    schemas both require an object ({"name": ...}), not a bare string."""
    if value is None:
        return
    if not isinstance(value, dict) or not value.get("name"):
        raise ValidationError(
            f'{context}: \'author\' must be an object with a \'name\' field, e.g. {{"name": "..."}}'
        )


def validate_external(value: "dict | None", valid_targets: list[str], context: str) -> "dict | None":
    """Validate an optional 'external' map of target -> marketplace source object."""
    if value is None:
        return None
    if not isinstance(value, dict) or not value:
        raise ValidationError(f"{context}: 'external' must be a non-empty object keyed by target")
    for target, source in value.items():
        if target not in valid_targets:
            raise ValidationError(f"{context}: unknown target '{target}' in 'external' (valid: {', '.join(valid_targets)})")
        if not isinstance(source, dict) or not source.get("source"):
            raise ValidationError(f"{context}: external.{target} must be an object with a 'source' field")
    return value


def discover_plugins(merged_root: Path, valid_targets: list[str]) -> list[dict]:
    plugins = []
    for plugin_dir in sorted(merged_root.iterdir()):
        if not plugin_dir.is_dir():
            continue
        manifest_path = plugin_dir / "plugin.json"
        if not manifest_path.exists():
            raise ValidationError(f"{plugin_dir}: missing plugin.json")
        meta = load_json(manifest_path)
        if meta.get("name") != plugin_dir.name:
            raise ValidationError(
                f"{manifest_path}: name '{meta.get('name')}' does not match directory name '{plugin_dir.name}'"
            )
        unknown = sorted(e.name for e in plugin_dir.iterdir() if e.name not in PLUGIN_ENTRIES)
        if unknown:
            raise ValidationError(
                f"plugins/{plugin_dir.name}: unsupported entries {unknown} would not be shipped; "
                "put helper files inside skills/<skill>/ instead"
            )
        for field in REQUIRED_PLUGIN_FIELDS:
            if not meta.get(field):
                raise ValidationError(f"{manifest_path}: missing required field '{field}'")
        validate_author(meta.get("author"), str(manifest_path))
        plugin_targets = validate_targets(meta.get("targets"), valid_targets, str(manifest_path))
        plugin_external = validate_external(meta.get("external"), valid_targets, str(manifest_path))
        if plugin_external is not None:
            for target in plugin_external:
                if plugin_targets is not None and target not in plugin_targets:
                    raise ValidationError(
                        f"{manifest_path}: external.{target} is set but 'targets' does not include '{target}'"
                    )

        skills = []
        skills_dir = plugin_dir / "skills"
        if skills_dir.is_dir():
            for skill_dir in sorted(skills_dir.iterdir()):
                if not skill_dir.is_dir():
                    continue
                skill_md = skill_dir / "SKILL.md"
                if not skill_md.exists():
                    raise ValidationError(f"{skill_dir}: missing SKILL.md")
                fm = parse_skill_frontmatter(skill_md)
                if fm["name"] != skill_dir.name:
                    raise ValidationError(
                        f"{skill_md}: frontmatter name '{fm['name']}' does not match directory name '{skill_dir.name}'"
                    )
                skill_targets = validate_targets(fm.get("targets"), valid_targets, str(skill_md))
                skills.append({"dir": skill_dir, "frontmatter": fm, "targets": skill_targets})

        hooks_path = plugin_dir / "hooks.json"
        hooks = load_json(hooks_path) if hooks_path.exists() else None

        mcp_path = plugin_dir / "mcp.json"
        mcp = load_json(mcp_path) if mcp_path.exists() else None

        scripts_dir = plugin_dir / "scripts" if (plugin_dir / "scripts").is_dir() else None
        if scripts_dir is not None and hooks is None:
            raise ValidationError(
                f"plugins/{plugin_dir.name}: scripts/ is for hooks.json, which is missing; "
                "put a skill's helper files inside skills/<skill>/ instead"
            )

        rules_dir = plugin_dir / "rules" if (plugin_dir / "rules").is_dir() else None
        commands_dir = plugin_dir / "commands" if (plugin_dir / "commands").is_dir() else None
        agents_dir = plugin_dir / "agents" if (plugin_dir / "agents").is_dir() else None

        if plugin_external is not None and any(
            (skills, hooks is not None, mcp is not None, rules_dir, commands_dir, agents_dir)
        ):
            raise ValidationError(
                f"{manifest_path}: a plugin with 'external' must not also carry local "
                "skills/hooks/mcp/rules/commands/agents content"
            )

        plugins.append(
            {
                "dir": plugin_dir,
                "meta": meta,
                "targets": plugin_targets,
                "external": plugin_external,
                "skills": skills,
                "hooks": hooks,
                "scripts_dir": scripts_dir,
                "mcp": mcp,
                "rules_dir": rules_dir,
                "commands_dir": commands_dir,
                "agents_dir": agents_dir,
            }
        )

    seen = set()
    for p in plugins:
        name = p["meta"]["name"]
        if name in seen:
            raise ValidationError(f"duplicate plugin name '{name}'")
        seen.add(name)

    for target in valid_targets:
        check_skill_names(plugins, target)
        if target == "agy":
            check_agy_variables(plugins)
    return plugins


def check_skill_names(plugins: list[dict], target: str) -> None:
    """The bundle and agy keep the skills of every plugin in one folder, so names must differ."""
    owners: dict[str, str] = {}
    for p in plugins:
        for s in active_skills(p, target):
            skill = s["frontmatter"]["name"]
            if skill in owners:
                raise ValidationError(
                    f"skill '{skill}' is in both plugins/{owners[skill]} and plugins/{p['meta']['name']} "
                    f"(target {target}); rename one"
                )
            owners[skill] = p["meta"]["name"]


def check_agy_variables(plugins: list[dict]) -> None:
    """Refuse Claude Code's own variables where agy would get them unresolved."""
    for p in plugins:
        if not plugin_supports(p, "agy"):
            continue
        name = p["meta"]["name"]
        outputs = {
            "hooks.json": translate_hooks_for_agy(p["hooks"], name) if p["hooks"] else None,
            "mcp.json": translate_mcp_for_agy(p["mcp"]) if p["mcp"] else None,
        }
        for file, output in outputs.items():
            if "CLAUDE_PLUGIN_" in json.dumps(output):
                raise ValidationError(
                    f"plugins/{name}/{file}: agy has no CLAUDE_PLUGIN_* variables; only "
                    f"{CLAUDE_PLUGIN_ROOT} in a hook's command is translated"
                )


def plugin_supports(plugin: dict, target: str) -> bool:
    allowed = plugin["targets"]
    return allowed is None or target in allowed


def skill_supports(skill: dict, plugin: dict, target: str) -> bool:
    if not plugin_supports(plugin, target):
        return False
    allowed = skill["targets"]
    return allowed is None or target in allowed


def active_skills(plugin: dict, target: str) -> list[dict]:
    return [s for s in plugin["skills"] if skill_supports(s, plugin, target)]


# ── Private Repo Cloning ─────────────────────────────────────────────────────

_ASKPASS_SCRIPT = """#!/bin/sh
case "$1" in
  *sername*) echo "x-access-token" ;;
  *) echo "$GIT_ASKPASS_TOKEN" ;;
esac
"""


def clone_private_repo(url: str, ref: str, token_env: str | None, workdir: Path) -> Path:
    clone_dir = workdir / "private-repo"
    env = os.environ.copy()
    env["GIT_TERMINAL_PROMPT"] = "0"

    if token_env:
        token = os.environ.get(token_env)
        if not token:
            raise ValidationError(f"--private-token-env={token_env} is not set in the environment")
        askpass_path = workdir / "git-askpass.sh"
        askpass_path.write_text(_ASKPASS_SCRIPT, encoding="utf-8")
        askpass_path.chmod(askpass_path.stat().st_mode | stat.S_IEXEC)
        env["GIT_ASKPASS"] = str(askpass_path)
        env["GIT_ASKPASS_TOKEN"] = token

    result = subprocess.run(
        ["git", "clone", "--quiet", "--depth", "1", "--branch", ref, url, str(clone_dir)],
        env=env,
        capture_output=True,
        text=True,
    )
    if result.returncode != 0:
        raise ValidationError(f"failed to clone private repo '{url}' (ref {ref}): {result.stderr.strip()}")
    return clone_dir


# ── Hook / MCP Translation ───────────────────────────────────────────────────


def translate_hooks_for_agy(hooks: dict, plugin_name: str) -> "dict | None":
    hooks = copy.deepcopy(hooks)
    agy_events: dict = {}
    for event in AGY_GROUPED_EVENTS:
        if event in hooks:
            agy_events[event] = hooks[event]
    for event in AGY_FLAT_EVENTS:
        if event in hooks:
            flat = []
            for group in hooks[event]:
                flat.extend(group.get("hooks", []))
            agy_events[event] = flat
    if not agy_events:
        return None
    for event, entries in agy_events.items():
        handlers = entries if event in AGY_FLAT_EVENTS else [h for g in entries for h in g.get("hooks", [])]
        for handler in handlers:
            if "command" in handler:
                handler["command"] = handler["command"].replace(CLAUDE_PLUGIN_ROOT, AGY_PLUGIN_ROOT)
    return {plugin_name: agy_events}


def translate_mcp_for_agy(mcp: dict) -> dict:
    servers = {}
    for name, cfg in mcp.get("mcpServers", {}).items():
        # An "agy" object replaces the whole entry for agy, e.g. a local stdio server where
        # Claude Code uses a remote one whose auth header agy's serverUrl entry cannot carry.
        cfg = cfg.get("agy", cfg)
        if "command" in cfg:
            out = {"command": cfg["command"]}
            if "args" in cfg:
                out["args"] = cfg["args"]
            if "env" in cfg:
                out["env"] = cfg["env"]
            servers[name] = out
        else:
            url = cfg.get("serverUrl") or cfg.get("url")
            if url:
                servers[name] = {"serverUrl": url}
    return {"mcpServers": servers}


# ── Claude Code Target ───────────────────────────────────────────────────────


def write_claude_plugin(plugin: dict, dest: Path) -> bool:
    """Returns False (writing nothing) if the plugin has no claude-code content."""
    skills = active_skills(plugin, "claude-code")
    has_content = plugin_supports(plugin, "claude-code") and bool(
        skills or plugin["hooks"] or plugin["mcp"] or plugin["commands_dir"] or plugin["agents_dir"]
    )
    if not has_content:
        return False

    meta = plugin["meta"]
    dest.mkdir(parents=True, exist_ok=True)

    claude_plugin_dir = dest / ".claude-plugin"
    claude_plugin_dir.mkdir(exist_ok=True)
    manifest = {"name": meta["name"]}
    for field in ("description", "version", "author"):
        if meta.get(field):
            manifest[field] = meta[field]
    (claude_plugin_dir / "plugin.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

    if skills:
        skills_out = dest / "skills"
        for s in skills:
            shutil.copytree(s["dir"], skills_out / s["frontmatter"]["name"])

    for optional_dir in ("commands_dir", "agents_dir"):
        src = plugin[optional_dir]
        if src is not None:
            shutil.copytree(src, dest / src.name)

    if plugin["hooks"] is not None:
        hooks_out = dest / "hooks"
        hooks_out.mkdir(exist_ok=True)
        (hooks_out / "hooks.json").write_text(
            json.dumps({"hooks": plugin["hooks"]}, indent=2) + "\n", encoding="utf-8"
        )
        if plugin["scripts_dir"] is not None:
            shutil.copytree(plugin["scripts_dir"], dest / "scripts")

    if plugin["mcp"] is not None:
        claude_mcp = {
            **plugin["mcp"],
            "mcpServers": {
                name: {k: v for k, v in cfg.items() if k != "agy"}
                for name, cfg in plugin["mcp"].get("mcpServers", {}).items()
            },
        }
        (dest / ".mcp.json").write_text(json.dumps(claude_mcp, indent=2) + "\n", encoding="utf-8")

    return True


def gen_claude_code(manifest: dict, plugins: list[dict], out_dir: Path) -> None:
    # Generated output lives under dist/claude-code/ — never inside plugins/,
    # which is the SSoT and must stay untouched by generation.
    plugins_out = out_dir / "dist" / "claude-code"
    if plugins_out.exists():
        shutil.rmtree(plugins_out)
    plugins_out.mkdir(parents=True)

    def marketplace_entry(name: str, meta: dict, source) -> dict:
        entry: dict = {"name": name}
        if meta.get("description"):
            entry["description"] = meta["description"]
        if meta.get("author"):
            entry["author"] = meta["author"]
        entry["source"] = source
        return entry

    marketplace_entries = []
    for p in plugins:
        name = p["meta"]["name"]
        external_source = (p["external"] or {}).get("claude-code") if p["external"] else None
        if external_source is not None:
            if plugin_supports(p, "claude-code"):
                marketplace_entries.append(marketplace_entry(name, p["meta"], external_source))
            continue
        if write_claude_plugin(p, plugins_out / name):
            marketplace_entries.append(marketplace_entry(name, p["meta"], f"./dist/claude-code/{name}"))

    bundle_id = manifest["bundle"]["id"]
    bundle_skills = [(p, s) for p in plugins for s in active_skills(p, "claude-code")]
    if bundle_skills:
        bundle_dest = plugins_out / bundle_id
        (bundle_dest / ".claude-plugin").mkdir(parents=True)
        (bundle_dest / ".claude-plugin" / "plugin.json").write_text(
            json.dumps(
                {"name": bundle_id, "description": f"{manifest['marketplace']['description']} (all skills)"},
                indent=2,
            )
            + "\n",
            encoding="utf-8",
        )
        bundle_skills_dir = bundle_dest / "skills"
        for _, s in bundle_skills:
            shutil.copytree(s["dir"], bundle_skills_dir / s["frontmatter"]["name"])
        marketplace_entries.append(
            marketplace_entry(
                bundle_id,
                {"description": f"{manifest['marketplace']['description']} (all skills)"},
                f"./dist/claude-code/{bundle_id}",
            )
        )

    marketplace = {
        "name": manifest["marketplace"]["name"],
        "owner": manifest["marketplace"]["owner"],
        "description": manifest["marketplace"]["description"],
        "plugins": marketplace_entries,
    }
    plugin_dir = out_dir / ".claude-plugin"
    plugin_dir.mkdir(exist_ok=True)
    (plugin_dir / "marketplace.json").write_text(json.dumps(marketplace, indent=2) + "\n", encoding="utf-8")


# ── Antigravity CLI (agy) Target ─────────────────────────────────────────────


def write_agy_plugin(plugin: dict, dest: Path) -> bool:
    """Returns False (writing nothing) if the plugin has no agy content."""
    skills = active_skills(plugin, "agy")
    has_content = plugin_supports(plugin, "agy") and bool(
        skills or plugin["rules_dir"] or plugin["hooks"] or plugin["mcp"]
    )
    if not has_content:
        return False

    meta = plugin["meta"]
    name = meta["name"]
    dest.mkdir(parents=True, exist_ok=True)
    (dest / "plugin.json").write_text(json.dumps({"name": name}, indent=2) + "\n", encoding="utf-8")

    if skills:
        skills_out = dest / "skills"
        for s in skills:
            shutil.copytree(s["dir"], skills_out / s["frontmatter"]["name"])

    if plugin["rules_dir"] is not None:
        shutil.copytree(plugin["rules_dir"], dest / "rules")

    if plugin["hooks"] is not None:
        translated = translate_hooks_for_agy(plugin["hooks"], name)
        if translated is not None:
            (dest / "hooks.json").write_text(json.dumps(translated, indent=2) + "\n", encoding="utf-8")
            if plugin["scripts_dir"] is not None:
                shutil.copytree(plugin["scripts_dir"], dest / "scripts")

    if plugin["mcp"] is not None:
        (dest / "mcp_config.json").write_text(
            json.dumps(translate_mcp_for_agy(plugin["mcp"]), indent=2) + "\n", encoding="utf-8"
        )

    return True


def gen_agy(manifest: dict, plugins: list[dict], out_dir: Path) -> None:
    agy_dir = out_dir / "dist" / "agy"
    if agy_dir.exists():
        shutil.rmtree(agy_dir)
    agy_dir.mkdir(parents=True)

    for p in plugins:
        write_agy_plugin(p, agy_dir / p["meta"]["name"])

    bundle_id = manifest["bundle"]["id"]
    bundle_skills = [(p, s) for p in plugins for s in active_skills(p, "agy")]
    if bundle_skills:
        bundle_dest = agy_dir / bundle_id
        bundle_dest.mkdir(parents=True)
        (bundle_dest / "plugin.json").write_text(json.dumps({"name": bundle_id}, indent=2) + "\n", encoding="utf-8")
        bundle_skills_dir = bundle_dest / "skills"
        for _, s in bundle_skills:
            shutil.copytree(s["dir"], bundle_skills_dir / s["frontmatter"]["name"])

    dist_readme = out_dir / "dist" / "README.md"
    dist_readme.write_text(
        "# Generated\n\n"
        "This directory is generated by `scripts/generate_plugins.py` from "
        "`manifest.yaml` and `plugins/`. Do not edit files here directly — "
        "edit the source plugin instead and regenerate.\n",
        encoding="utf-8",
    )


GENERATORS = {
    "claude-code": gen_claude_code,
    "agy": gen_agy,
}


# ── Local Install Helper ─────────────────────────────────────────────────────


def install_local(manifest: dict, out_dir: Path) -> None:
    home = Path.home()
    mp_name = f"{manifest['marketplace']['name']}-private"

    claude_src = out_dir / ".claude-plugin"
    if claude_src.exists():
        claude_dest = home / ".claude" / "plugins" / "marketplaces" / mp_name
        if claude_dest.exists():
            shutil.rmtree(claude_dest)
        claude_dest.mkdir(parents=True)
        shutil.copytree(claude_src, claude_dest / ".claude-plugin")
        shutil.copytree(out_dir / "dist" / "claude-code", claude_dest / "dist" / "claude-code")
        print(f"Installed Claude Code marketplace locally: {claude_dest}")
        print(f"  /plugin marketplace add {claude_dest}")

    agy_src = out_dir / "dist" / "agy"
    if agy_src.exists():
        install_agy_script = ROOT / "scripts" / "install_agy.py"
        result = subprocess.run(
            [sys.executable, str(install_agy_script), "--all", "--dist-dir", str(agy_src)],
            capture_output=True,
            text=True,
        )
        print(result.stdout, end="")
        print(result.stderr, end="", file=sys.stderr)
        if result.returncode != 0:
            raise ValidationError("the agy part was not installed")


# ── Version-Bump Checks ──────────────────────────────────────────────────────

_SEMVER_RE = re.compile(
    r"^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)"
    r"(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?"
    r"(?:\+[0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*)?$"
)


def parse_semver(value: str, context: str) -> "tuple[tuple[int, int, int], tuple[str, ...] | None]":
    if not isinstance(value, str):
        raise ValidationError(f"{context}: version must be a string, got {type(value).__name__}")
    m = _SEMVER_RE.match(value)
    if not m:
        raise ValidationError(f"{context}: invalid semantic version '{value}'")
    core = (int(m.group(1)), int(m.group(2)), int(m.group(3)))
    prerelease = tuple(m.group(4).split(".")) if m.group(4) is not None else None
    return core, prerelease


def compare_semver(
    a: "tuple[tuple[int, int, int], tuple[str, ...] | None]",
    b: "tuple[tuple[int, int, int], tuple[str, ...] | None]",
) -> int:
    """Return >0 if a > b, 0 if a == b, <0 if a < b per SemVer 2.0.0."""
    if a[0] != b[0]:
        return 1 if a[0] > b[0] else -1
    pa, pb = a[1], b[1]
    if pa is None and pb is None:
        return 0
    if pa is None:
        return 1
    if pb is None:
        return -1
    for ia, ib in zip(pa, pb):
        if ia == ib:
            continue
        na, nb = ia.isdigit(), ib.isdigit()
        if na and nb:
            return 1 if int(ia) > int(ib) else -1
        if na != nb:
            return -1 if na else 1
        return 1 if ia > ib else -1
    if len(pa) != len(pb):
        return 1 if len(pa) > len(pb) else -1
    return 0


def _run_git(repo: Path, *args: str) -> "subprocess.CompletedProcess[str]":
    return subprocess.run(
        ["git", "-C", str(repo), *args],
        capture_output=True,
        text=True,
    )


def _git_show_optional(git_root: Path, rev: str, rel_path: str) -> "str | None":
    probe = _run_git(git_root, "ls-tree", "--full-tree", "-z", rev, "--", rel_path)
    if probe.returncode != 0:
        raise ValidationError(f"git ls-tree failed for {rev}:{rel_path}: {probe.stderr.strip()}")
    if not probe.stdout:
        return None
    res = _run_git(git_root, "show", f"{rev}:{rel_path}")
    if res.returncode != 0:
        raise ValidationError(f"git show failed for {rev}:{rel_path}: {res.stderr.strip()}")
    return res.stdout


def _changed_plugins_between(git_root: Path, plugins_prefix: str, base_sha: str, head_sha: str) -> set[str]:
    diff = _run_git(git_root, "-c", "diff.renames=true", "diff", "--name-status", "-z", base_sha, head_sha)
    if diff.returncode != 0:
        raise ValidationError(f"git diff failed between {base_sha} and {head_sha}: {diff.stderr.strip()}")

    tokens = diff.stdout.split("\0")
    if tokens and tokens[-1] == "":
        tokens.pop()

    changed: set[str] = set()
    i = 0
    while i < len(tokens):
        status = tokens[i]
        i += 1
        if status.startswith("R"):
            paths = tokens[i : i + 2]
            i += 2
        elif status.startswith("C"):
            paths = tokens[i + 1 : i + 2]
            i += 2
        else:
            paths = tokens[i : i + 1]
            i += 1

        for path in paths:
            if not path.startswith(plugins_prefix):
                continue
            rest = path[len(plugins_prefix) :]
            parts = rest.split("/", 1)
            if len(parts) == 2 and parts[0] and parts[1]:
                changed.add(parts[0])
    return changed


def check_version_bumps(source_root: Path, since_ref: str) -> None:
    """Require a higher semantic version in plugin.json for every plugin changed since merge-base(since_ref, HEAD)."""
    top_res = _run_git(source_root, "rev-parse", "--show-toplevel")
    if top_res.returncode != 0:
        detail = top_res.stderr.strip() or "not a git repository"
        raise ValidationError(f"{source_root}: cannot inspect git history ({detail})")
    git_root = Path(top_res.stdout.strip()).resolve()
    try:
        plugins_rel = (source_root.resolve() / "plugins").relative_to(git_root)
    except ValueError:
        raise ValidationError(f"{source_root}: plugins directory is outside git repository {git_root}")
    plugins_prefix = "" if plugins_rel == Path(".") else f"{plugins_rel.as_posix()}/"

    head_res = _run_git(git_root, "rev-parse", "--verify", "--end-of-options", "HEAD^{commit}")
    if head_res.returncode != 0:
        raise ValidationError(f"cannot resolve HEAD in {git_root}: {head_res.stderr.strip()}")
    head_sha = head_res.stdout.strip()

    if not since_ref:
        raise ValidationError("unknown git ref ''")
    ref_res = _run_git(git_root, "rev-parse", "--verify", "--end-of-options", f"{since_ref}^{{commit}}")
    if ref_res.returncode != 0:
        raise ValidationError(f"unknown git ref '{since_ref}': {ref_res.stderr.strip()}")
    ref_sha = ref_res.stdout.strip()

    mb_res = _run_git(git_root, "merge-base", ref_sha, head_sha)
    if mb_res.returncode != 0 or not mb_res.stdout.strip():
        raise ValidationError(f"cannot find merge base between '{since_ref}' and HEAD (missing history?)")
    base_sha = mb_res.stdout.strip()

    changed_plugins = _changed_plugins_between(git_root, plugins_prefix, base_sha, head_sha)
    errors: list[str] = []
    for name in sorted(changed_plugins):
        manifest_rel = f"{plugins_prefix}{name}/plugin.json"
        head_raw = _git_show_optional(git_root, head_sha, manifest_rel)
        if head_raw is None:
            continue
        base_raw = _git_show_optional(git_root, base_sha, manifest_rel)
        if base_raw is None:
            continue

        try:
            head_meta = json.loads(head_raw)
        except json.JSONDecodeError as e:
            errors.append(f"{manifest_rel}: invalid JSON at HEAD ({e})")
            continue
        try:
            base_meta = json.loads(base_raw)
        except json.JSONDecodeError as e:
            errors.append(f"{manifest_rel}: invalid JSON at merge base ({e})")
            continue

        old_ver_str = base_meta.get("version")
        new_ver_str = head_meta.get("version")

        if not new_ver_str:
            if old_ver_str:
                errors.append(
                    f"{manifest_rel}: missing 'version' (was {old_ver_str}); "
                    f"set 'version' in {manifest_rel} higher than {old_ver_str}"
                )
            else:
                errors.append(f"{manifest_rel}: missing 'version'; set a semantic 'version' in {manifest_rel}")
            continue

        try:
            new_ver = parse_semver(new_ver_str, manifest_rel)
        except ValidationError as e:
            errors.append(str(e))
            continue

        if not old_ver_str:
            continue

        try:
            old_ver = parse_semver(old_ver_str, f"{manifest_rel} at merge base")
        except ValidationError as e:
            errors.append(str(e))
            continue

        cmp = compare_semver(new_ver, old_ver)
        if cmp == 0:
            errors.append(f"{manifest_rel}: version is still {old_ver_str}; bump 'version' in {manifest_rel}")
        elif cmp < 0:
            errors.append(
                f"{manifest_rel}: version {new_ver_str} is lower than {old_ver_str}; "
                f"set 'version' in {manifest_rel} higher than {old_ver_str}"
            )

    if errors:
        raise ValidationError("\nerror: ".join(errors))


# ── CLI ───────────────────────────────────────────────────────────────────────


def parse_args(argv: list[str]) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", action="store_true", help="validate only, write nothing")
    parser.add_argument(
        "--since",
        metavar="REF",
        help="with --check, fail if a plugin changed since the merge base of REF and HEAD without bumping plugin.json version",
    )
    parser.add_argument(
        "--source",
        action="append",
        default=None,
        help="a directory containing its own plugins/ folder; repeatable, layered in order (default: repo root)",
    )
    parser.add_argument("--private-repo", help="git URL of a private overlay repo to clone and layer on top")
    parser.add_argument("--private-ref", default="main", help="branch/tag to clone from --private-repo (default: main)")
    parser.add_argument(
        "--private-token-env",
        help="name of an environment variable holding a token for --private-repo (read at run time, never taken as a literal value)",
    )
    parser.add_argument(
        "--out",
        help="output directory (default: '.' for a pure public build, 'dist-private' when overlaying a private source)",
    )
    parser.add_argument(
        "--install-local",
        action="store_true",
        help="after generating, install the result into local Claude Code / agy config",
    )
    return parser.parse_args(argv)


def main() -> int:
    args = parse_args(sys.argv[1:])

    try:
        if args.since is not None and not args.check:
            raise ValidationError("--since requires --check")

        manifest = load_manifest()
        for target in manifest["targets"]:
            if target not in GENERATORS:
                raise ValidationError(f"manifest.yaml: unknown target '{target}'")

        source_roots = [Path(s).expanduser().resolve() for s in (args.source or [str(ROOT)])]
        has_overlay = bool(args.private_repo) or len(source_roots) > 1

        with tempfile.TemporaryDirectory(prefix="rootiest-ai-build-") as tmp:
            workdir = Path(tmp)
            if args.private_repo:
                private_dir = clone_private_repo(args.private_repo, args.private_ref, args.private_token_env, workdir)
                source_roots.append(private_dir)

            layers = collect_layers(source_roots)
            merged_root = merge_layers(layers, workdir)
            plugins = discover_plugins(merged_root, manifest["targets"])

            if args.check:
                if args.since is not None:
                    check_version_bumps(source_roots[-1], args.since)
                print(f"OK: {len(plugins)} plugin(s), {len(manifest['targets'])} target(s) validated")
                return 0

            out_dir = Path(args.out).expanduser().resolve() if args.out else (
                (ROOT / "dist-private") if has_overlay else ROOT
            )
            out_dir.mkdir(parents=True, exist_ok=True)

            for target in manifest["targets"]:
                GENERATORS[target](manifest, plugins, out_dir)

            print(f"Generated plugins for {len(plugins)} plugin(s) -> {out_dir}, targets: {', '.join(manifest['targets'])}")

            if args.install_local:
                install_local(manifest, out_dir)

        return 0
    except ValidationError as e:
        print(f"error: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
