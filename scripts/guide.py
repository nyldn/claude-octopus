#!/usr/bin/env python3
"""Read the installed command catalog without initializing a workflow."""

from __future__ import annotations

import argparse
import json
from pathlib import Path
import re
import sys

SKILL_TIERS = ("public", "backing", "internal")


def read_description(root, relative, suffix=""):
    """Return (path, description) for one registered entry inside root."""
    path = (root / relative / suffix).resolve() if suffix else (root / relative).resolve()
    path.relative_to(root)
    content = path.read_text().split("---", 2)
    if len(content) != 3 or content[0].strip():
        raise ValueError("missing frontmatter")
    match = re.search(r"^description:\s*(.+)$", content[1], re.MULTILINE)
    return path, (match.group(1).strip().strip("\"'") if match else "")


def load_skill_tiers(root):
    """Return ({skill: tier}, {skill: command}) or raise ValueError."""
    path = root / "config" / "skill-tiers.json"
    if path.is_symlink() or not path.is_file():
        raise ValueError("config/skill-tiers.json is missing or unsafe")
    path.resolve().relative_to(root)
    data = json.loads(path.read_text())
    if not isinstance(data, dict):
        raise ValueError("config/skill-tiers.json must be a JSON object")
    tiers, commands = data.get("tiers"), data.get("backing_commands")
    if data.get("schema_version") != 1 or not isinstance(tiers, dict) or set(tiers) != set(SKILL_TIERS) \
            or not isinstance(commands, dict):
        raise ValueError("config/skill-tiers.json has an unsupported shape")
    lookup = {}
    for tier in SKILL_TIERS:
        names = tiers[tier]
        if not isinstance(names, list) or any(not isinstance(name, str) or name in lookup for name in names):
            raise ValueError(f"config/skill-tiers.json tiers.{tier} is invalid")
        lookup.update((name, tier) for name in names)
    return lookup, commands


def skill_catalog(root, manifest, scope, topic):
    lookup, backing = load_skill_tiers(root)
    skills = []
    for relative in manifest["skills"]:
        name = Path(relative.rstrip("/")).name
        if name not in lookup:
            raise ValueError(f"registered skill {name!r} has no tier in config/skill-tiers.json")
        if scope == "public" and lookup[name] != "public":
            continue
        try:
            _, description = read_description(root, relative, "SKILL.md")
        except (OSError, ValueError, TypeError) as exc:
            print(f"Skipping skill {relative!r}: {exc}", file=sys.stderr)
            continue
        entry = {"skill": name, "tier": lookup[name], "description": description}
        if scope == "all" and lookup[name] == "backing":
            entry["backing_command"] = f"/octo:{backing.get(name, '')}"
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
                path, description = read_description(root, relative)
            except (OSError, ValueError, TypeError) as exc:
                print(f"Skipping command {relative!r}: {exc}", file=sys.stderr)
                continue
            commands.append({"command": f"/octo:{path.stem}", "description": description})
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
    except (OSError, ValueError, KeyError, TypeError, IndexError, AttributeError) as exc:
        print(f"Cannot read installed {catalog} catalog: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
