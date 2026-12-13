#!/usr/bin/env python3
"""Validate Claude Octopus plugin assembly structure.

This is intentionally dependency-free. It validates the file contracts that keep
skills, commands, agents, and connector metadata wired in a predictable Claude
Code plugin shape.
"""

from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path


REQUIRED_PLUGIN_FIELDS = ("name", "version", "description")
KEBAB_RE = re.compile(r"^[a-z0-9]+(?:-[a-z0-9]+)*$")


def rel(root: Path, path: Path) -> str:
    try:
        return str(path.relative_to(root))
    except ValueError:
        return str(path)


def extract_frontmatter(text: str) -> tuple[dict[str, str], str | None]:
    if not text.startswith("---\n") and not text.startswith("---\r\n"):
        return {}, "missing frontmatter"

    lines = text.splitlines()
    if not lines or lines[0] != "---":
        return {}, "missing frontmatter"

    end = None
    for i, line in enumerate(lines[1:], start=1):
        if line.strip() == "---":
            end = i
            break

    if end is None:
        return {}, "missing closing frontmatter delimiter"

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
            # Accept basic YAML continuation lines without parsing full YAML.
            if meta[current_key] in ("|", ">"):
                meta[current_key] = line.strip()
            elif line.strip() and not meta[current_key]:
                meta[current_key] = line.strip().strip("\"'")

    return meta, None


def require_frontmatter(
    root: Path,
    file: Path,
    required: tuple[str, ...],
    errors: list[str],
    *,
    validate_name: bool = False,
    match_parent_dir: bool = False,
    expected: dict[str, str] | None = None,
) -> None:
    text = file.read_text(encoding="utf-8", errors="replace")
    meta, err = extract_frontmatter(text)
    if err:
        errors.append(f"{rel(root, file)}: {err}")
        return

    for field in required:
        if not meta.get(field):
            errors.append(f"{rel(root, file)}: missing required frontmatter field: {field}")

    for field, value in (expected or {}).items():
        if meta.get(field) != value:
            errors.append(
                f"{rel(root, file)}: frontmatter {field} must be {value}"
            )

    if validate_name and meta.get("name") and not KEBAB_RE.match(meta["name"]):
        errors.append(f"{rel(root, file)}: name must be kebab-case: {meta['name']}")
    if match_parent_dir and meta.get("name") and meta["name"] != file.parent.name:
        errors.append(
            f"{rel(root, file)}: frontmatter name ({meta['name']}) must match directory ({file.parent.name})"
        )


def validate_json(root: Path, file: Path, errors: list[str]) -> dict | None:
    try:
        return json.loads(file.read_text(encoding="utf-8"))
    except json.JSONDecodeError as exc:
        errors.append(f"{rel(root, file)}: invalid JSON: {exc.msg} at line {exc.lineno}")
        return None


def registered_skill_files(
    root: Path, path: str, errors: list[str], *, required: bool = True,
) -> list[Path]:
    """Resolve one Claude registration and validate files within the plugin root.

    Append diagnostics and return safe files. The automatic root scan may be empty.
    """
    prefix = ".claude-plugin/plugin.json"
    if path != "." and not path.startswith("./"):
        errors.append(f"{prefix}: skill path must be . or start with ./: {path}")
        return []
    directory = (root / path).resolve()
    if not directory.is_relative_to(root) or not directory.is_dir():
        errors.append(f"{prefix}: missing or unsafe skill path: {path}")
        return []
    direct = directory / "SKILL.md"
    files = [direct] if required and direct.is_file() else sorted(directory.rglob("SKILL.md"))
    if required and not files:
        errors.append(f"{prefix}: no skills found at: {path}")
    safe = []
    for skill in files:
        if not skill.resolve().is_relative_to(root) or not skill.is_file():
            errors.append(f"{prefix}: missing or unsafe skill file: {rel(root, skill)}")
            continue
        require_frontmatter(
            root, skill, ("name", "description"), errors, validate_name=True,
            expected={"disable-model-invocation": "true"},
        )
        if "Host: Codex CLI" in skill.read_text(encoding="utf-8", errors="replace"):
            errors.append(
                f"{prefix}: Claude Code registers a Codex-adapted skill: {path} ({rel(root, skill)})"
            )
        safe.append(skill)
    return safe


def validate_plugin_manifest(root: Path, errors: list[str]) -> None:
    manifest = root / ".claude-plugin" / "plugin.json"
    if not manifest.is_file():
        errors.append(".claude-plugin/plugin.json: missing plugin manifest")
        return

    data = validate_json(root, manifest, errors)
    if not isinstance(data, dict):
        return

    for field in REQUIRED_PLUGIN_FIELDS:
        if not data.get(field):
            errors.append(f"{rel(root, manifest)}: missing required field: {field}")

    if data.get("name") in {"octo", "claude-octopus"}:
        authored = root / ".claude" / "skills"
        if (not authored.is_dir() or not authored.resolve().is_relative_to(root)
                or not any(authored.rglob("SKILL.md"))):
            errors.append(".claude/skills/: missing or unsafe required Octopus command catalog")

    skills = data.get("skills", [])
    if isinstance(skills, str):
        skills = [skills]
    if not isinstance(skills, list) or any(not isinstance(path, str) for path in skills):
        errors.append(f"{rel(root, manifest)}: skills must be a path or list of relative paths")
        return
    registrations = [(path, True) for path in skills]
    # Claude also scans root skills; an empty default directory is harmless.
    if (root / "skills").exists():
        registrations.insert(0, ("./skills", False))
    for path, required in registrations:
        registered_skill_files(root, path, errors, required=required)

    hooks = data.get("hooks")
    if hooks is not None:
        hook_entries = [hooks] if isinstance(hooks, str) else hooks
        if not isinstance(hook_entries, list) or not hook_entries:
            errors.append(f"{rel(root, manifest)}: hooks must be a relative path or non-empty list")
        else:
            for entry in hook_entries:
                if not isinstance(entry, str) or not entry.startswith("./"):
                    errors.append(f"{rel(root, manifest)}: hook path must start with ./: {entry!r}")
                    continue
                target = (root / entry).resolve()
                if not target.is_relative_to(root) or not target.is_file():
                    errors.append(f"{rel(root, manifest)}: hook manifest does not exist: {entry}")
                    continue
                before_errors = len(errors)
                hook_data = validate_json(root, target, errors)
                if len(errors) == before_errors and (
                    not isinstance(hook_data, dict) or not isinstance(hook_data.get("hooks"), dict)
                ):
                    errors.append(f"{rel(root, target)}: missing top-level hooks object")


def validate_json_files(root: Path, errors: list[str]) -> None:
    candidates = [
        root / ".codex-plugin" / "plugin.json",
        root / ".claude-plugin" / "marketplace.json",
        root / ".claude-plugin" / "hooks.json",
        root / ".mcp.json",
        root / ".lsp.json",
        root / "settings.json",
    ]
    for file in candidates:
        if file.is_file():
            validate_json(root, file, errors)


def validate_codex_policy(root: Path, skill: Path, errors: list[str]) -> None:
    if not skill.is_relative_to(root / "codex-skills"):
        return
    metadata = skill.parent / "agents" / "openai.yaml"
    if not metadata.is_file() or not metadata.resolve().is_relative_to(root):
        errors.append(f"{rel(root, metadata)}: missing or unsafe Codex invocation metadata")
        return
    # Accept only the generator's block-style subset, so alternate YAML spellings
    # cannot introduce duplicate keys that override the explicit-only policy.
    text = metadata.read_text(encoding="utf-8")
    scalar = r'"(?:[^"\\\x00-\x1f]|\\["\\])*"'
    generated_form = (
        rf"(?:interface:\n  display_name: {scalar}\n(?:  short_description: {scalar}\n)?)?"
        r"policy:\n  allow_implicit_invocation: false\n?"
    )
    if not re.fullmatch(generated_form, text):
        errors.append(f"{rel(root, metadata)}: policy.allow_implicit_invocation must be false")


def validate_skills(root: Path, errors: list[str]) -> int:
    checked = 0
    if (root / ".codex-plugin" / "plugin.json").is_file():
        manifest = root / ".codex-plugin" / "plugin.json"
        data = validate_json(root, manifest, errors)
        if not isinstance(data, dict):
            errors.append(".codex-plugin/plugin.json: manifest must be a JSON object")
        else:
            if data.get("skills") != "./codex-skills/":
                errors.append(".codex-plugin/plugin.json: skills must target ./codex-skills/")
            if "hooks" in data:
                errors.append(".codex-plugin/plugin.json: Codex plugin must not bundle hooks")
        if (root / "hooks" / "hooks.json").exists():
            errors.append("hooks/hooks.json: root hook manifest must not exist (Codex auto-discovers it)")
        codex = root / "codex-skills"
        if not codex.is_dir() or not codex.resolve().is_relative_to(root):
            errors.append("codex-skills/: missing or unsafe required generated skill directory")
            return checked
        if not any(codex.rglob("SKILL.md")):
            errors.append("codex-skills/: required generated skill directory is empty")
            return checked
    portable_dir = root / "portable-skills"
    adapters_manifest = root / "config" / "adapters.json"
    if adapters_manifest.is_file():
        adapters_data = validate_json(root, adapters_manifest, errors)
        if isinstance(adapters_data, dict) and adapters_data.get("portable_skills_dir") == "portable-skills":
            if not portable_dir.is_dir() or not portable_dir.resolve().is_relative_to(root):
                errors.append("portable-skills/: missing or unsafe required generated portable skill directory")
            elif not any(portable_dir.rglob("SKILL.md")):
                errors.append("portable-skills/: required generated portable skill directory is empty")

    for directory in (root / "skills", root / ".claude" / "skills", root / "codex-skills", portable_dir):
        if not directory.exists():
            continue
        if not directory.resolve().is_relative_to(root):
            errors.append(f"{rel(root, directory)}: unsafe skill directory")
            continue
        if directory == portable_dir:
            for leaked in sorted(directory.rglob("openai.yaml")):
                errors.append(f"{rel(root, leaked)}: Codex-specific openai.yaml must not ship in portable-skills/")
            for codex_block in sorted(directory.rglob("codex-host-adapter.md")):
                errors.append(f"{rel(root, codex_block)}: Codex-specific adapter block must not ship in portable-skills/")
            for hook_file in sorted(directory.rglob("*hooks.json")):
                errors.append(f"{rel(root, hook_file)}: bundled hooks must not ship in portable-skills/")
            for md_file in sorted(directory.rglob("*.md")):
                if not md_file.resolve().is_relative_to(root):
                    errors.append(f"{rel(root, md_file)}: unsafe portable markdown path")
                    continue
                if "Host: Codex CLI" in md_file.read_text(encoding="utf-8", errors="replace"):
                    errors.append(f"{rel(root, md_file)}: portable skill asset must not carry Codex host preamble")
        for file in sorted(directory.rglob("SKILL.md")):
            if not file.resolve().is_relative_to(root):
                errors.append(f"{rel(root, file)}: unsafe skill file path")
                continue
            require_frontmatter(
                root, file, ("name", "description"), errors,
                validate_name=True,
                match_parent_dir=(directory == portable_dir),
                expected={"disable-model-invocation": "true"},
            )
            validate_codex_policy(root, file, errors)
            checked += 1

    return checked


def validate_commands(root: Path, errors: list[str]) -> int:
    checked = 0
    for directory in (root / "commands", root / ".claude" / "commands"):
        if not directory.is_dir():
            continue
        for file in sorted(directory.glob("*.md")):
            require_frontmatter(
                root, file, ("description",), errors,
                expected={"disable-model-invocation": "true"},
            )
            checked += 1

    return checked


def validate_agents(root: Path, errors: list[str]) -> int:
    checked = 0
    patterns = [
        "agents/personas/*.md",
        "agents/droids/*.md",
        ".claude/agents/*.md",
    ]
    for pattern in patterns:
        for file in sorted(root.glob(pattern)):
            require_frontmatter(root, file, ("name", "description"), errors, validate_name=True)
            if pattern in ("agents/droids/*.md", ".claude/agents/*.md"):
                meta, _ = extract_frontmatter(file.read_text(encoding="utf-8", errors="replace"))
                if "explicitly starts an Octopus workflow" not in meta.get("description", ""):
                    errors.append(
                        f"{rel(root, file)}: subagent description must require an explicit Octopus workflow"
                    )
            checked += 1
    return checked


def validate_agent_config_refs(root: Path, errors: list[str]) -> int:
    config = root / "agents" / "config.yaml"
    if not config.is_file():
        return 0

    checked = 0
    base = config.parent
    for line_no, line in enumerate(config.read_text(encoding="utf-8", errors="replace").splitlines(), start=1):
        match = re.search(r"^\s*file:\s*([A-Za-z0-9_./-]+\.md)\s*$", line)
        if not match:
            continue
        checked += 1
        target = base / match.group(1)
        if not target.is_file():
            errors.append(
                f"{rel(root, config)}:{line_no}: file reference does not exist: {match.group(1)}"
            )
    return checked


def main(argv: list[str]) -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", default=".", help="plugin root to validate")
    args = parser.parse_args(argv)

    root = Path(args.root).resolve()
    errors: list[str] = []
    counts = {
        "skills": 0,
        "commands": 0,
        "agents": 0,
        "agent_refs": 0,
    }

    validate_plugin_manifest(root, errors)
    validate_json_files(root, errors)
    counts["skills"] = validate_skills(root, errors)
    counts["commands"] = validate_commands(root, errors)
    counts["agents"] = validate_agents(root, errors)
    counts["agent_refs"] = validate_agent_config_refs(root, errors)

    if errors:
        print(f"FAIL — plugin assembly has {len(errors)} issue(s):", file=sys.stderr)
        for error in errors:
            print(f"  - {error}", file=sys.stderr)
        return 1

    print(
        "OK — plugin assembly: "
        f"{counts['skills']} skills, "
        f"{counts['commands']} commands, "
        f"{counts['agents']} agents, "
        f"{counts['agent_refs']} agent config reference(s)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main(sys.argv[1:]))
