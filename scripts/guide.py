#!/usr/bin/env python3
"""Read the installed command catalog without initializing a workflow."""

from __future__ import annotations

import argparse
import json
import os
from pathlib import Path
import re
import sys

SKILL_TIERS = ("public", "backing", "internal")


class DuplicateSkillError(ValueError):
    """Raised when two distinct registered skill files declare the same skill name."""


def extract_frontmatter(text: str) -> dict[str, str]:
    """Parse YAML frontmatter using the same delimiter and scalar rules as validate-plugin-assembly.py."""
    if not text.startswith("---\n") and not text.startswith("---\r\n"):
        raise ValueError("missing frontmatter")
    lines = text.splitlines()
    if not lines or lines[0] != "---":
        raise ValueError("missing frontmatter")
    end = None
    for idx, line in enumerate(lines[1:], start=1):
        if line.strip() == "---":
            end = idx
            break
    if end is None:
        raise ValueError("missing closing frontmatter delimiter")

    meta: dict[str, str] = {}
    current_key: str | None = None
    for raw in lines[1:end]:
        line = raw.rstrip()
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        if re.match(r"^[A-Za-z0-9_-]+:", line):
            key, value = line.split(":", 1)
            key = key.strip()
            value = value.strip().strip("\"'")
            meta[key] = value
            current_key = key
            continue
        if current_key and line.startswith((" ", "\t")):
            if meta[current_key] in ("|", ">"):
                meta[current_key] = line.strip()
            elif line.strip() and not meta[current_key]:
                meta[current_key] = line.strip().strip("\"'")
    return meta


def read_description(root: Path, relative: str, suffix: str = "") -> tuple[Path, str]:
    """Return (path, description) for one registered entry inside root."""
    path = (root / relative / suffix).resolve() if suffix else (root / relative).resolve()
    path.relative_to(root)
    if not path.is_file():
        raise ValueError("entry path is not a file")
    meta = extract_frontmatter(path.read_text(encoding="utf-8"))
    return path, meta.get("description", "")


def safe_is_dir(path: Path) -> bool:
    """Return True if path is a directory, returning False on OSError (e.g. Python 3.9 PermissionError)."""
    try:
        return path.is_dir()
    except OSError:
        return False


def safe_is_file(path: Path) -> bool:
    """Return True if path is a regular file, returning False on OSError (e.g. Python 3.9 PermissionError)."""
    try:
        return path.is_file()
    except OSError:
        return False


def iter_skill_files(directory: Path) -> list[Path]:
    """Walk directory without following directory symlinks, keeping broken/looping/directory SKILL.md entries."""
    found: list[Path] = []
    for dirpath, dirnames, filenames in os.walk(directory, followlinks=False):
        dirnames.sort()
        if "SKILL.md" in filenames:
            found.append(Path(dirpath) / "SKILL.md")
        if "SKILL.md" in dirnames:
            found.append(Path(dirpath) / "SKILL.md")
            dirnames.remove("SKILL.md")
    return sorted(found)


def discover_skill_entries(
    root: Path,
    manifest: dict,
) -> tuple[list[tuple[str, str]], set[str]]:
    """Discover registered Claude skills (direct or collection paths).

    Returns (valid_entries, all_registered_names) where valid_entries is a list
    of (skill_name, description) pairs in registration order, and
    all_registered_names includes any damaged/skipped skills so tier validation
    can still verify the full registered set without aborting on one bad skill.
    """
    raw_skills = manifest.get("skills", [])
    if isinstance(raw_skills, str):
        skill_paths = [raw_skills]
    elif isinstance(raw_skills, list) and all(isinstance(p, str) for p in raw_skills):
        skill_paths = list(raw_skills)
    else:
        raise ValueError("plugin.json skills must be a path or list of relative paths")

    registrations: list[tuple[str, bool]] = [(p, True) for p in skill_paths]
    if (root / "skills").exists():
        registrations.append(("./skills", False))

    entries: list[tuple[str, str]] = []
    registered_names: set[str] = set()
    seen_files: set[Path] = set()
    seen_names: dict[str, Path] = {}

    for relative, required in registrations:
        fallback_name = Path(relative.rstrip("/")).name
        try:
            if relative != "." and not relative.startswith("./"):
                raise ValueError("skill path must be . or start with ./")
            directory = (root / relative).resolve()
            directory.relative_to(root)
            if not directory.is_dir():
                raise ValueError("missing skill directory")
            direct = directory / "SKILL.md"
            if required and (safe_is_file(direct) or (direct.is_symlink() and not safe_is_dir(direct))):
                candidates = [direct]
            else:
                candidates = iter_skill_files(directory)
                if required and not candidates:
                    raise ValueError("no skills found")
        except (OSError, ValueError, TypeError, RuntimeError) as exc:
            print(f"Skipping skill {relative!r}: {exc}", file=sys.stderr)
            if required and fallback_name and fallback_name not in (".", "skills"):
                registered_names.add(fallback_name)
            continue

        is_collection = len(candidates) > 1 or any(c.parent != directory for c in candidates)
        for skill_file in candidates:
            entry_fallback = skill_file.parent.name
            declared_name = ""
            try:
                resolved_file = skill_file.resolve()
                resolved_file.relative_to(root)
                if resolved_file in seen_files:
                    continue
                seen_files.add(resolved_file)
                if not resolved_file.is_file():
                    raise ValueError("skill path is not a file")
                meta = extract_frontmatter(resolved_file.read_text(encoding="utf-8"))
                declared_name = meta.get("name", "")
                if not declared_name:
                    raise ValueError("missing name")
                previous = seen_names.get(declared_name)
                if previous is not None and previous != resolved_file:
                    raise DuplicateSkillError(
                        f"duplicate registered skill name {declared_name!r} in {previous} and {resolved_file}"
                    )
                seen_names[declared_name] = resolved_file
                registered_names.add(declared_name)
                description = meta.get("description", "")
                if not description:
                    raise ValueError("missing description")
                entries.append((declared_name, description))
            except DuplicateSkillError:
                raise
            except (OSError, ValueError, TypeError, RuntimeError) as exc:
                print(f"Skipping skill {str(skill_file)!r}: {exc}", file=sys.stderr)
                if (
                    not declared_name
                    and entry_fallback
                    and not (
                        (is_collection or not required)
                        and skill_file.parent == directory
                        and safe_is_dir(skill_file)
                    )
                ):
                    registered_names.add(entry_fallback)

    return entries, registered_names


def load_skill_tiers(
    root: Path,
    registered_skills: set[str],
    registered_commands: set[str],
) -> tuple[dict[str, str], dict[str, str]]:
    """Validate config/skill-tiers.json with the same fail-closed checks as validate-plugin-assembly.py."""
    path = root / "config" / "skill-tiers.json"
    if path.is_symlink() or not path.is_file():
        raise ValueError("config/skill-tiers.json is missing or unsafe")
    path.resolve().relative_to(root)
    data = json.loads(path.read_text(encoding="utf-8"))
    if not isinstance(data, dict):
        raise ValueError("config/skill-tiers.json must be a JSON object")
    schema_version = data.get("schema_version")
    tiers, commands = data.get("tiers"), data.get("backing_commands")
    if (
        type(schema_version) is not int
        or schema_version != 1
        or not isinstance(tiers, dict)
        or set(tiers) != set(SKILL_TIERS)
        or not isinstance(commands, dict)
    ):
        raise ValueError("config/skill-tiers.json has an unsupported shape")

    lookup: dict[str, str] = {}
    for tier in SKILL_TIERS:
        names = tiers[tier]
        if not isinstance(names, list) or any(not isinstance(name, str) or not name for name in names):
            raise ValueError(f"config/skill-tiers.json tiers.{tier} is invalid")
        for name in names:
            if name in lookup:
                raise ValueError(
                    f"config/skill-tiers.json duplicate skill {name!r} in tiers.{lookup[name]} and tiers.{tier}"
                )
            lookup[name] = tier

    missing_tiers = sorted(registered_skills - set(lookup))
    if missing_tiers:
        raise ValueError(f"registered skill {missing_tiers[0]!r} has no tier in config/skill-tiers.json")
    unknown_tiers = sorted(set(lookup) - registered_skills)
    if unknown_tiers:
        raise ValueError(
            f"unknown skill {unknown_tiers[0]!r} in config/skill-tiers.json is not registered in .claude-plugin/plugin.json"
        )

    expected_backing = set(tiers["backing"])
    missing_backing = sorted(expected_backing - set(commands))
    if missing_backing:
        raise ValueError(f"backing skill {missing_backing[0]!r} has no backing_commands entry")
    extra_backing = sorted(set(commands) - expected_backing)
    if extra_backing:
        raise ValueError(f"backing_commands entry {extra_backing[0]!r} is not a backing skill")
    for name, command in sorted(commands.items()):
        if not isinstance(command, str) or not command or command not in registered_commands:
            raise ValueError(f"backing_commands.{name} names an unregistered command: {command!r}")

    return lookup, commands


def discover_registered_commands(root: Path, manifest: dict) -> set[str]:
    command_paths = manifest.get("commands", [])
    if not isinstance(command_paths, list):
        raise ValueError("plugin.json commands must be a list")
    readable: set[str] = set()
    for relative in command_paths:
        if not isinstance(relative, str) or not relative:
            continue
        try:
            read_description(root, relative)
        except (OSError, ValueError, TypeError, RuntimeError):
            continue
        readable.add(Path(relative).stem)
    return readable


def skill_catalog(root: Path, manifest: dict, scope: str, topic: str) -> list[dict[str, str]]:
    registered_commands = discover_registered_commands(root, manifest)
    discovered, registered_names = discover_skill_entries(root, manifest)
    lookup, backing = load_skill_tiers(root, registered_names, registered_commands)

    skills: list[dict[str, str]] = []
    for name, description in discovered:
        tier = lookup[name]
        if scope == "public" and tier != "public":
            continue
        entry: dict[str, str] = {"skill": name, "tier": tier, "description": description}
        if scope == "all" and tier == "backing":
            entry["backing_command"] = f"/octo:{backing[name]}"
        skills.append(entry)
    if topic and topic != "list":
        skills = [entry for entry in skills if topic in (entry["skill"] + " " + entry["description"]).lower()]
    return skills


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("topic", nargs="*", help="command or topic; list shows all commands")
    parser.add_argument("--json", action="store_true", help="print the installed catalog as JSON")
    scope = parser.add_mutually_exclusive_group()
    scope.add_argument("--skills", action="store_true", help="list public standalone skills")
    scope.add_argument("--all-skills", action="store_true", help="list every registered skill with its tier")
    args = parser.parse_args()
    root = Path(__file__).resolve().parent.parent
    catalog = "skill" if args.skills or args.all_skills else "command"
    try:
        manifest = json.loads((root / ".claude-plugin/plugin.json").read_text())
        topic = " ".join(args.topic).strip().lower().removeprefix("/octo:")
        if args.skills or args.all_skills:
            scope_name = "public" if args.skills else "all"
            skills = skill_catalog(root, manifest, scope_name, topic)
            if args.json:
                print(json.dumps({"version": manifest["version"], "scope": scope_name, "skills": skills}))
                return 0
            print("Claude Octopus public skills" if args.skills else "Claude Octopus registered skills")
            for entry in skills:
                tier = "" if args.skills else f'{entry["tier"]:9} '
                print(f'{entry["skill"]:28} {tier}{entry["description"]}')
            if not skills:
                print("No matching installed skill. Run octopus guide --skills.")
            return 0
        commands = []
        for relative in manifest["commands"]:
            try:
                _, description = read_description(root, relative)
            except (OSError, ValueError, TypeError, RuntimeError) as exc:
                print(f"Skipping command {relative!r}: {exc}", file=sys.stderr)
                continue
            commands.append({"command": f"/octo:{Path(relative).stem}", "description": description})
        if topic and topic != "list":
            commands = [entry for entry in commands if topic in (entry["command"] + " " + entry["description"]).lower()]
        if args.json:
            print(json.dumps({"version": manifest["version"], "commands": commands}))
        else:
            print("Claude Octopus command guide")
            if not topic:
                print('Start with /octo:setup, then /octo:auto "describe your task".\n')
                primary = {"setup", "auto", "guide", "review", "debug", "security", "resume", "usage"}
                commands = [entry for entry in commands if entry["command"].split(":")[1] in primary]
            for entry in commands:
                print(f'{entry["command"]:24} {entry["description"]}')
            if not commands:
                print("No matching installed command. Run octopus guide list.")
            elif not topic:
                print("\nUse /octo:guide <topic> or octopus guide list for more commands.")
        return 0
    except (OSError, ValueError, KeyError, TypeError, IndexError, AttributeError, RuntimeError) as exc:
        print(f"Cannot read installed {catalog} catalog: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
