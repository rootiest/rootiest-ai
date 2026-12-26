#!/usr/bin/env python3
"""Install generated agy plugins into agy's real, working config locations.

agy documents a `plugins.json` "entries" indirection for discovering plugin
bundles from an arbitrary directory, but empirically (tested against a live
agy session) it does not reliably surface a `plugins/<name>/plugin.json`
bundle as a plugin — hooks and MCP servers inside it are never loaded, and
only a stray skill occasionally surfaces via agy's generic skill-walk. The
mechanism that IS confirmed working is placing things directly where agy
actually looks:

  - skills:        <root>/skills/<skill>/            (symlinked from dist/agy)
  - MCP servers:    <root>/mcp_config.json            (merged in, "mcpServers" key)
  - lifecycle hooks: <root>/hooks.json                (merged in, one top-level key per plugin)

where <root> is `~/.gemini/config` (global, default) or `.agents` at the
project's git root (--project).

<root>/rootiest-ai-installed.json records what was installed. Each run removes the
recorded entries that the build no longer has (with --all, of every plugin, else of the
named ones), but not those of another build whose folder still exists. Skills, servers
and hooks that this script did not install, or that were changed since, are never
replaced or removed.

Run `scripts/generate_plugins.py` first to produce `dist/agy/**`; this
script only consumes that output, it doesn't generate anything itself.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

RECORD_NAME = "rootiest-ai-installed.json"
KINDS = ("skills", "mcp", "hooks")
CONFIG_FILES = {"mcp": "mcp_config.json", "hooks": "hooks.json"}
PLUGIN_ROOT = "${PLUGIN_ROOT}"


class InstallError(Exception):
    pass


def load_json(path: Path) -> dict:
    if not path.exists():
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except ValueError as e:
        raise InstallError(f"{path}: invalid JSON ({e})")
    if not isinstance(data, dict):
        raise InstallError(f"{path}: not a JSON object")
    return data


def write_json(path: Path, data: dict) -> None:
    """Replace the file in one step, so an interrupted run leaves the old or the new one, never half."""
    path = Path(os.path.realpath(path))  # keep a link to a file elsewhere
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=f".{path.name}.")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(json.dumps(data, indent=2) + "\n")
        if path.exists():
            shutil.copymode(path, tmp)
        os.replace(tmp, path)
    except BaseException:
        os.unlink(tmp)
        raise


def lock(root: Path):
    """Wait for another run on the same folder. Held until the returned file is closed."""
    try:
        import fcntl
    except ImportError:  # Windows
        return None
    fd = os.open(root, os.O_RDONLY)
    fcntl.flock(fd, fcntl.LOCK_EX)
    return fd


def resolve_target_root(project: bool) -> Path:
    if not project:
        return Path.home() / ".gemini" / "config"
    result = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"], capture_output=True, text=True
    )
    project_root = Path(result.stdout.strip()) if result.returncode == 0 else Path.cwd()
    return project_root / ".agents"


def discover_plugin_names(dist_agy: Path, bundle_id: "str | None") -> list[str]:
    names = [p.name for p in sorted(dist_agy.iterdir()) if p.is_dir()] if dist_agy.is_dir() else []
    if not names:
        raise InstallError(
            f"{dist_agy} has no plugins. Run `python3 scripts/generate_plugins.py` first."
        )
    if bundle_id and bundle_id in names:
        names.remove(bundle_id)  # would just re-symlink every skill a second time
    return names


def fill_plugin_root(value, plugin_dir: Path):
    """Put the plugin's path in for ${PLUGIN_ROOT}, which agy sets only for hooks it loads from a plugin."""
    if isinstance(value, dict):
        return {k: fill_plugin_root(v, plugin_dir) for k, v in value.items()}
    if isinstance(value, list):
        return [fill_plugin_root(v, plugin_dir) for v in value]
    if isinstance(value, str) and PLUGIN_ROOT in value:
        path = str(plugin_dir.resolve())
        if any(c in path for c in '"$`\\'):
            raise InstallError(f"{path}: a hook command cannot hold this path; build somewhere else")
        return value.replace(PLUGIN_ROOT, path)
    return value


def built_entries(name: str, dist_agy: Path) -> "dict[str, dict]":
    """What a generated plugin installs: skill -> folder, MCP server -> config, hook group -> spec."""
    plugin_dir = dist_agy / name
    skills_dir = plugin_dir / "skills"
    skills = sorted(d for d in skills_dir.iterdir() if d.is_dir()) if skills_dir.is_dir() else []
    return {
        "skills": {d.name: str(d.resolve()) for d in skills},
        "mcp": load_json(plugin_dir / "mcp_config.json").get("mcpServers", {}),
        "hooks": fill_plugin_root(load_json(plugin_dir / "hooks.json"), plugin_dir),
    }


def fingerprint(kind: str, value) -> str:
    """How the record remembers an entry. Configs are hashed, since they may hold tokens."""
    if kind == "skills":
        return value
    return "sha256:" + hashlib.sha256(json.dumps(value, sort_keys=True).encode()).hexdigest()


class Target:
    """agy's config folder, and the record of what this script put there.

    The record maps kind -> entry name -> {"plugin", "dist", "installed"}. Only entries that
    are as recorded, or identical to the current build (installed before there was a record),
    count as ours.
    """

    def __init__(self, root: Path, dist_agy: Path):
        self.root = root
        self.dist = str(dist_agy)
        self.record_path = root / RECORD_NAME
        record = load_json(self.record_path)
        self.record = {kind: record.get(kind, {}) for kind in KINDS}
        for entries in self.record.values():
            if not isinstance(entries, dict) or not all(isinstance(info, dict) for info in entries.values()):
                raise InstallError(f"{self.record_path}: damaged; move it aside and run again")
        self.configs = {kind: load_json(root / file) for kind, file in CONFIG_FILES.items()}
        if self.configs["mcp"].get("mcpServers") is None:
            self.configs["mcp"]["mcpServers"] = {}
        if not isinstance(self.configs["mcp"]["mcpServers"], dict):
            raise InstallError(f"{root / CONFIG_FILES['mcp']}: mcpServers is not a JSON object")

    def _entries(self, kind: str) -> dict:
        config = self.configs[kind]
        return config["mcpServers"] if kind == "mcp" else config

    def current(self, kind: str, name: str) -> "str | None":
        """Fingerprint of the entry that is there now, "" for a real file or folder, None for nothing."""
        if kind == "skills":
            link = self.root / "skills" / name
            if link.is_symlink():
                return os.readlink(link)
            return "" if link.exists() else None
        entries = self._entries(kind)
        return fingerprint(kind, entries[name]) if name in entries else None

    def is_ours(self, kind: str, name: str, built: "str | None") -> bool:
        """The entry is as this script left it, or is what the build has."""
        now = self.current(kind, name)
        return now is not None and now in (self.record[kind].get(name, {}).get("installed"), built)

    def is_retired(self, kind: str, name: str) -> bool:
        """Whether an entry that this build lacks may go: not if another build, still there, has it."""
        dist = self.record[kind][name].get("dist", self.dist)
        return dist == self.dist or not Path(dist).is_dir()

    def install(self, kind: str, name: str, plugin: str, value) -> None:
        if kind == "skills":
            link = self.root / "skills" / name
            link.parent.mkdir(parents=True, exist_ok=True)
            if link.is_symlink():
                link.unlink()
            link.symlink_to(value)
        elif self._entries(kind).get(name) != value:
            self._entries(kind)[name] = value
            self._save_config(kind)
        self.record[kind][name] = {"plugin": plugin, "dist": self.dist, "installed": fingerprint(kind, value)}
        self._save_record()

    def remove(self, kind: str, name: str, built: "str | None" = None) -> None:
        """Remove an entry of ours. One changed since is kept, and no longer counts as ours."""
        if self.is_ours(kind, name, built):
            if kind == "skills":
                (self.root / "skills" / name).unlink()
            else:
                del self._entries(kind)[name]
                self._save_config(kind)
            print(f"  removed {kind}: {name}")
        elif self.current(kind, name) is not None:
            print(f"warning: kept {kind} '{name}': this script did not install it as it is now", file=sys.stderr)
        if self.record[kind].pop(name, None) is not None:
            self._save_record()

    def _save_config(self, kind: str) -> None:
        write_json(self.root / CONFIG_FILES[kind], self.configs[kind])

    def _save_record(self) -> None:
        write_json(self.record_path, self.record)


def install_plugins(names: list[str], dist_agy: Path, target: Target, everything: bool) -> None:
    for name in names:
        if not (dist_agy / name).is_dir():
            raise InstallError(f"no such generated plugin: {name} (looked in {dist_agy / name})")
    built = {name: built_entries(name, dist_agy) for name in names}

    # A skill that is not ours stops the install before anything changes. Any skill that is
    # still there after this check may be replaced.
    for entries in built.values():
        for skill, folder in entries["skills"].items():
            now = target.current("skills", skill)
            if now and Path(now).is_relative_to(dist_agy.resolve()):
                continue  # from an earlier build in this folder, where another plugin had the skill
            if now is not None and not target.is_ours("skills", skill, folder):
                raise InstallError(
                    f"{target.root / 'skills' / skill} already exists and was not installed by this script "
                    "— remove it manually if you want to replace it"
                )

    for kind in KINDS:
        wanted = {entry for entries in built.values() for entry in entries[kind]}
        for entry, info in sorted(target.record[kind].items()):
            if entry not in wanted and (everything or info.get("plugin") in names) and target.is_retired(kind, entry):
                target.remove(kind, entry)

    for name, entries in built.items():
        print(f"{name}:")
        for kind in KINDS:
            for entry, value in entries[kind].items():
                foreign = target.current(kind, entry) is not None and not target.is_ours(
                    kind, entry, fingerprint(kind, value)
                )
                if foreign and kind != "skills":
                    print(
                        f"warning: kept {kind} '{entry}' in {target.root / CONFIG_FILES[kind]}: this script did not "
                        f"install it as it is now; remove it to get the one from '{name}'",
                        file=sys.stderr,
                    )
                    continue
                target.install(kind, entry, name, value)
                print(f"  {kind}: {entry}")
        if not any(entries.values()):
            print(f"  (nothing to install for '{name}')")


def uninstall_plugins(names: list[str], dist_agy: Path, target: Target) -> None:
    for name in names:
        recorded = {
            kind: [e for e, info in target.record[kind].items() if info.get("plugin") == name] for kind in KINDS
        }
        if not (dist_agy / name).is_dir() and not any(recorded.values()):
            raise InstallError(f"no such plugin, generated or installed: {name}")
        built = built_entries(name, dist_agy)
        print(f"{name}:")
        for kind in KINDS:
            # Entries of this build that have no record were installed before there was one.
            unrecorded = {
                e
                for e, value in built[kind].items()
                if e not in target.record[kind] and target.is_ours(kind, e, fingerprint(kind, value))
            }
            for entry in sorted({*recorded[kind], *unrecorded}):
                value = built[kind].get(entry)
                target.remove(kind, entry, None if value is None else fingerprint(kind, value))


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("plugins", nargs="*", help="plugin name(s) to install/uninstall")
    parser.add_argument("--all", action="store_true", help="install/uninstall every generated plugin")
    parser.add_argument("--uninstall", action="store_true", help="remove instead of install")
    parser.add_argument("--project", action="store_true", help="target .agents/ at the project's git root instead of ~/.gemini/config")
    parser.add_argument("--dist-dir", help="path to a generated dist/agy directory (default: <repo>/dist/agy)")
    args = parser.parse_args(sys.argv[1:])

    try:
        dist_agy = Path(args.dist_dir).expanduser().resolve() if args.dist_dir else ROOT / "dist" / "agy"
        target_root = resolve_target_root(args.project)
        if not args.uninstall:
            target_root.mkdir(parents=True, exist_ok=True)
        held = lock(target_root) if target_root.is_dir() else None  # noqa: F841 (released on exit)

        bundle_id = None
        manifest_path = ROOT / "manifest.yaml"
        if manifest_path.exists():
            import yaml

            bundle_id = yaml.safe_load(manifest_path.read_text(encoding="utf-8")).get("bundle", {}).get("id")

        target = Target(target_root, dist_agy)

        if args.all and args.uninstall:
            recorded = {info.get("plugin") for kind in KINDS for info in target.record[kind].values()}
            built = {p.name for p in dist_agy.iterdir() if p.is_dir()} if dist_agy.is_dir() else set()
            names = sorted(built - {bundle_id} | recorded)
        elif args.all:
            names = discover_plugin_names(dist_agy, bundle_id)
        elif args.plugins:
            names = args.plugins
        else:
            parser.error("specify plugin name(s) or --all")

        verb = "Uninstalling" if args.uninstall else "Installing"
        print(f"{verb} {len(names)} plugin(s) -> {target_root}")
        if args.uninstall:
            uninstall_plugins(names, dist_agy, target)
        else:
            install_plugins(names, dist_agy, target, everything=args.all)

        return 0
    except (InstallError, OSError) as e:
        print(f"error: {e}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
