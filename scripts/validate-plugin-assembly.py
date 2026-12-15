#!/usr/bin/env python3
"""Validate Claude Octopus plugin assembly structure.

This is intentionally dependency-free. It validates the file contracts that keep
skills, commands, agents, and connector metadata wired in a predictable Claude
Code plugin shape.
"""

from __future__ import annotations

import argparse
import json
import os
import re
import sys
from pathlib import Path


REQUIRED_PLUGIN_FIELDS = ("name", "version", "description")
KEBAB_RE = re.compile(r"\A[a-z0-9]+(?:-[a-z0-9]+)*\Z")


def rel(root: Path, path: Path) -> str:
    try:
        return str(path.relative_to(root))
    except ValueError:
        return str(path)


def _extract_quoted_value(text: str) -> tuple[str, bool]:
    """Return (inner_value, is_closed) for a single- or double-quoted scalar fragment."""
    if text.startswith('"'):
        m = re.match(r'^"((?:[^"\\]|\\.)*)"(?:[ \t]+#.*)?$', text)
        if m:
            return m.group(1), True
        return text[1:], False
    m = re.match(r"^'((?:[^']|'')*)'(?:[ \t]+#.*)?$", text)
    if m:
        return m.group(1).replace("''", "'"), True
    return text[1:], False


def _ends_with_unescaped_backslash(text: str) -> bool:
    count = 0
    for ch in reversed(text):
        if ch == "\\":
            count += 1
        else:
            break
    return count % 2 == 1


def _parse_block_header(header: str) -> tuple[str, int | None, str]:
    style = header[0]
    m = re.search(r"[1-9]", header)
    indent = int(m.group(0)) if m else None
    chomp = "-" if "-" in header else ("+" if "+" in header else "")
    return style, indent, chomp


def _extract_frontmatter_with_kinds(text: str) -> tuple[dict[str, str], dict[str, str], str | None]:
    if not text.startswith("---\n") and not text.startswith("---\r\n"):
        return {}, {}, "missing frontmatter"

    lines = text.splitlines()
    if not lines or lines[0] != "---":
        return {}, {}, "missing frontmatter"

    end = None
    for i, line in enumerate(lines[1:], start=1):
        if line.rstrip(" \t") == "---":
            end = i
            break

    if end is None:
        return {}, {}, "missing closing frontmatter delimiter"

    meta: dict[str, str] = {}
    meta_kinds: dict[str, str] = {}
    current_key: str | None = None
    current_kind: str = "plain"
    quote_char: str = ""
    block_pending = False
    block_indent: int | None = None
    block_max_leading_spaces = 0
    block_style: str = ""
    block_chomp: str = ""
    block_prev_more_indented = False
    blank_run = 0

    def _finalize_block() -> None:
        nonlocal current_kind, block_pending, block_indent, block_max_leading_spaces
        nonlocal block_style, block_chomp, block_prev_more_indented, blank_run
        if current_key is not None and current_kind == "block":
            if block_pending:
                meta[current_key] = "\n" * blank_run if block_chomp == "+" else ""
            elif block_chomp == "":
                meta[current_key] = f"{meta[current_key]}\n"
            elif block_chomp == "+":
                meta[current_key] = f"{meta[current_key]}\n" + ("\n" * blank_run)
        current_kind = "closed"
        block_pending = False
        block_indent = None
        block_max_leading_spaces = 0
        block_style = ""
        block_chomp = ""
        block_prev_more_indented = False
        blank_run = 0

    for raw in lines[1:end]:
        line = raw.rstrip()
        if current_kind == "block":
            if raw.strip(" ") == "":
                if block_indent is None or len(raw) <= block_indent:
                    if block_pending and block_indent is None:
                        block_max_leading_spaces = max(block_max_leading_spaces, len(raw))
                    blank_run += 1
                    continue
        elif not line.strip():
            blank_run += 1
            continue
        leading_spaces = len(raw) - len(raw.lstrip(" "))
        if current_kind == "block" and (
            (block_indent is not None and leading_spaces < block_indent)
            or (block_indent is None and not raw.startswith(" "))
        ):
            _finalize_block()
        is_indented_scalar_cont = (
            current_key is not None
            and raw.startswith((" ", "\t"))
            and current_kind in ("block", "quoted")
        )
        if not is_indented_scalar_cont and line.lstrip().startswith("#"):
            blank_run = 0
            continue

        if re.match(r"^[A-Za-z0-9_-]+:(?:[ \t]|$)", line):
            if current_kind == "quoted":
                return {}, {}, "unterminated quoted frontmatter scalar"
            if current_kind == "block":
                _finalize_block()
            key, raw_value = line.split(":", 1)
            key = key.strip()
            raw_stripped = raw_value.strip()
            block_pending = False
            block_indent = None
            block_max_leading_spaces = 0
            block_style = ""
            block_chomp = ""
            block_prev_more_indented = False
            quote_char = ""
            blank_run = 0
            if raw_stripped.startswith(('"', "'")):
                quote_char = raw_stripped[0]
                value, closed = _extract_quoted_value(raw_stripped)
                current_kind = "closed" if closed else "quoted"
                meta_kinds[key] = "quoted"
            elif re.match(r"^[>|](?:[+-]?[1-9]?|[1-9]?[+-]?)(?:[ \t]+#.*)?$", raw_stripped):
                current_kind = "block"
                block_pending = True
                hdr = re.sub(r"[ \t]+#.*$", "", raw_stripped).strip()
                block_style, block_indent, block_chomp = _parse_block_header(hdr)
                value = ""
                meta_kinds[key] = "block"
            else:
                current_kind = "plain"
                value = re.sub(r"(?:^|[ \t]+)#.*$", "", raw_stripped).strip()
                meta_kinds[key] = "plain"
            meta[key] = value
            current_key = key
            continue

        if not raw.startswith((" ", "\t")):
            if current_kind == "quoted":
                return {}, {}, "unterminated quoted frontmatter scalar"
            if current_kind == "block":
                _finalize_block()
            current_key = None
            current_kind = "plain"
            block_pending = False
            block_indent = None
            block_max_leading_spaces = 0
            block_style = ""
            block_chomp = ""
            block_prev_more_indented = False
            quote_char = ""
            blank_run = 0
            continue

        if current_key and raw.startswith((" ", "\t")):
            # Accept basic YAML continuation lines without parsing full YAML,
            # excluding YAML comments from plain-scalar continuations while
            # preserving literal '#' characters in quoted and block scalars.
            cont = line.strip()
            if current_kind == "quoted":
                closed = False
                if quote_char == '"':
                    m = re.match(r'^((?:[^"\\]|\\.)*)"(?:[ \t]+#.*)?$', cont)
                    if m:
                        cont = m.group(1)
                        closed = True
                elif quote_char == "'":
                    m = re.match(r"^((?:[^']|'')*)'(?:[ \t]+#.*)?$", cont)
                    if m:
                        cont = m.group(1).replace("''", "'")
                        closed = True
                if closed:
                    current_kind = "closed"
                if quote_char == '"' and _ends_with_unescaped_backslash(meta[current_key]):
                    sep = "\n" * blank_run
                    meta[current_key] = f"{meta[current_key][:-1]}{sep}{cont}"
                else:
                    sep = "\n" * blank_run if blank_run > 0 else " "
                    meta[current_key] = f"{meta[current_key]}{sep}{cont}"
            elif block_pending:
                if block_indent is None:
                    if leading_spaces < block_max_leading_spaces:
                        return {}, {}, "invalid block scalar indentation"
                    block_indent = leading_spaces
                block_text = raw[block_indent:]
                prefix = "\n" * blank_run
                meta[current_key] = f"{prefix}{block_text}"
                block_prev_more_indented = block_text.startswith((" ", "\t"))
                block_pending = False
            elif current_kind == "block":
                block_text = raw[block_indent:] if block_indent is not None else cont
                cur_more = block_text.startswith((" ", "\t"))
                if block_style == "|":
                    sep = "\n" * (blank_run + 1)
                elif block_prev_more_indented or cur_more:
                    sep = "\n" * (blank_run + 1)
                elif blank_run > 0:
                    sep = "\n" * blank_run
                else:
                    sep = " "
                meta[current_key] = f"{meta[current_key]}{sep}{block_text}"
                block_prev_more_indented = cur_more
            elif current_kind == "plain":
                if not meta[current_key] and cont.startswith(('"', "'")):
                    quote_char = cont[0]
                    val, closed = _extract_quoted_value(cont)
                    current_kind = "closed" if closed else "quoted"
                    meta[current_key] = val
                    meta_kinds[current_key] = "quoted"
                elif not meta[current_key] and re.match(r"^[>|](?:[+-]?[1-9]?|[1-9]?[+-]?)(?:[ \t]+#.*)?$", cont):
                    current_kind = "block"
                    block_pending = True
                    hdr = re.sub(r"[ \t]+#.*$", "", cont).strip()
                    block_style, block_indent, block_chomp = _parse_block_header(hdr)
                    block_max_leading_spaces = 0
                    block_prev_more_indented = False
                    meta[current_key] = ""
                    meta_kinds[current_key] = "block"
                else:
                    cont = re.sub(r"(?:^|[ \t]+)#.*$", "", cont).strip()
                    if cont:
                        sep = "\n" * blank_run if blank_run > 0 else " "
                        meta[current_key] = f"{meta[current_key]}{sep}{cont}" if meta[current_key] else cont
            blank_run = 0

    if current_kind == "block":
        _finalize_block()
    if current_kind == "quoted":
        return {}, {}, "unterminated quoted frontmatter scalar"

    return meta, meta_kinds, None


def extract_frontmatter(text: str) -> tuple[dict[str, str], str | None]:
    meta, _, err = _extract_frontmatter_with_kinds(text)
    return meta, err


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
    meta, meta_kinds, err = _extract_frontmatter_with_kinds(text)
    if err:
        errors.append(f"{rel(root, file)}: {err}")
        return

    for field in required:
        if not meta.get(field):
            errors.append(f"{rel(root, file)}: missing required frontmatter field: {field}")

    for field, value in (expected or {}).items():
        if meta.get(field) != value or (value in ("true", "false") and meta_kinds.get(field) != "plain"):
            errors.append(
                f"{rel(root, file)}: frontmatter {field} must be {value}"
            )

    if validate_name and meta.get("name") and not KEBAB_RE.fullmatch(meta["name"]):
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
    except (UnicodeDecodeError, OSError) as exc:
        errors.append(f"{rel(root, file)}: unreadable UTF-8 JSON: {exc}")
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


def validate_user_config(config, errors: list[str]) -> None:
    label = ".claude-plugin/plugin.json: userConfig"
    if not isinstance(config, dict):
        errors.append(f"{label} must be an object")
        return
    for key, entry in config.items():
        field = f"{label}.{key}"
        if not re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]*", key):
            errors.append(f"{field}: invalid key name")
        if not isinstance(entry, dict):
            errors.append(f"{field} must be an object")
            continue
        if entry.get("type") not in ("string", "number", "boolean", "directory", "file"):
            errors.append(f"{field}: invalid type")
        for prop in ("title", "description"):
            if not isinstance(entry.get(prop), str) or not entry[prop].strip():
                errors.append(f"{field}: {prop} must be a non-empty string")
        if "sensitive" in entry and not isinstance(entry["sensitive"], bool):
            errors.append(f"{field}: sensitive must be boolean")
        if entry.get("sensitive") is True:
            for prop in ("default", "options"):
                if prop in entry:
                    errors.append(f"{field}: sensitive fields cannot define {prop}")


def validate_plugin_manifest(root: Path, errors: list[str]) -> None:
    manifest = root / ".claude-plugin" / "plugin.json"
    if not manifest.is_file():
        errors.append(".claude-plugin/plugin.json: missing plugin manifest")
        return

    before_errors = len(errors)
    data = validate_json(root, manifest, errors)
    if len(errors) > before_errors:
        return
    if not isinstance(data, dict):
        errors.append(f"{rel(root, manifest)}: manifest must be a JSON object")
        return

    if "userConfig" in data:
        validate_user_config(data["userConfig"], errors)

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

    prefix = rel(root, manifest)
    hooks = data.get("hooks")
    has_modules = False
    if hooks is not None:
        hook_entries = [hooks] if isinstance(hooks, str) else hooks
        if not isinstance(hook_entries, list) or not hook_entries:
            errors.append(f"{prefix}: hooks must be a relative path or non-empty list")
        else:
            seen_hooks: set[Path] = set()
            for entry in hook_entries:
                if not isinstance(entry, str) or not entry.startswith("./") or not entry.endswith(".json"):
                    errors.append(f"{prefix}: hook path must be a ./ relative .json file: {entry!r}")
                    continue
                if not (root / entry).exists():
                    errors.append(f"{prefix}: hook manifest does not exist: {entry}")
                    continue
                target = validate_safe_rel_path(root, f"{prefix} hooks", entry, errors, expect_file=True)
                if target is None:
                    continue
                resolved_hook = target.resolve()
                if resolved_hook in seen_hooks:
                    errors.append(f"{prefix}: duplicate hook manifest registration: {entry}")
                    continue
                seen_hooks.add(resolved_hook)
                before_errors = len(errors)
                hook_data = validate_json(root, target, errors)
                if len(errors) > before_errors:
                    continue
                if isinstance(hook_data, dict) and "modules" in hook_data:
                    has_modules = True
                    validate_mod_modules(root, target, hook_data, errors)
                elif not isinstance(hook_data, dict) or not isinstance(hook_data.get("hooks"), dict):
                    errors.append(f"{rel(root, target)}: missing top-level hooks object")

    types = data.get("types")
    if types is not None:
        if not isinstance(types, str) or not types.startswith("./") or not types.endswith(".d.ts"):
            errors.append(f"{prefix}: types must be a ./ relative .d.ts file: {types!r}")
        else:
            validate_safe_rel_path(root, f"{prefix} types", types, errors, expect_file=True)
    elif has_modules:
        errors.append(f"{prefix}: hook modules require a types contract")


MOD_MODULE_SUFFIXES = (".ts", ".tsx", ".js", ".mjs")


def validate_mod_modules(root: Path, hook_manifest: Path, data: dict, errors: list[str]) -> None:
    prefix = rel(root, hook_manifest)
    if "hooks" in data:
        errors.append(f"{prefix}: a mod manifest must not mix modules with classic hooks")
    modules = data.get("modules")
    if not isinstance(modules, list) or not modules:
        errors.append(f"{prefix}: modules must be a non-empty list")
        return
    seen_modules: set[Path] = set()
    for module in modules:
        if not isinstance(module, str) or not module.startswith("./") or not module.endswith(MOD_MODULE_SUFFIXES):
            errors.append(f"{prefix}: module must be a ./ relative {'/'.join(MOD_MODULE_SUFFIXES)} file: {module!r}")
            continue
        # Resolved against the hook manifest's directory, which must stay inside it.
        mod_target = validate_safe_rel_path(hook_manifest.parent, f"{prefix} modules", module, errors, expect_file=True)
        if mod_target is None:
            continue
        resolved_mod = mod_target.resolve()
        if resolved_mod in seen_modules:
            errors.append(f"{prefix}: duplicate module registration: {module}")
            continue
        seen_modules.add(resolved_mod)


NON_CLAUDE_MANIFESTS = (
    ".codex-plugin/plugin.json",
    ".cursor-plugin/plugin.json",
    "adapters/factory/.factory-plugin/plugin.json",
    ".factory-plugin/plugin.json",
    ".github/plugin/plugin.json",
    "adapters/devin/.devin-plugin/plugin.json",
    "adapters/gemini/gemini-extension.json",
)


def validate_no_foreign_mods(root: Path, errors: list[str]) -> None:
    """The Claude Code Mod band is Claude-only; other hosts must not carry it."""
    for rel_path in NON_CLAUDE_MANIFESTS:
        manifest = root / rel_path
        if not manifest.is_file():
            continue
        try:
            data = json.loads(manifest.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            continue  # validate_json_files and the host checks report unreadable manifests
        if not isinstance(data, dict):
            continue
        for forbidden in ("modules", "types", "band"):
            if forbidden in data:
                errors.append(f"{rel_path}: non-Claude manifest must not declare Claude Code mod field: {forbidden}")


def validate_safe_rel_path(
    base_root: Path,
    prefix: str,
    raw_path: object,
    errors: list[str],
    *,
    expect_dir: bool = False,
    expect_file: bool = False,
    reject_symlinks: bool = True,
) -> Path | None:
    if not isinstance(raw_path, str) or not raw_path:
        errors.append(f"{prefix}: expected non-empty relative path, got {raw_path!r}")
        return None
    if raw_path.startswith("/") or "\\" in raw_path or ":" in raw_path or any(c in raw_path for c in "\r\n\0"):
        errors.append(f"{prefix}: path must be repo-relative POSIX: {raw_path}")
        return None
    base_real = base_root.resolve()
    candidate = base_real / raw_path
    if reject_symlinks:
        probe = base_real
        for part in Path(raw_path).parts:
            if part == ".":
                continue
            if part == "..":
                if probe == base_real:
                    errors.append(f"{prefix}: path escapes plugin root: {raw_path}")
                    return None
                probe = probe.parent
                continue
            probe = probe / part
            if probe.is_symlink():
                errors.append(f"{prefix}: symlink not allowed in packaged path: {raw_path}")
                return None
    else:
        lexical = candidate.resolve(strict=False)
        if not lexical.is_relative_to(base_real):
            errors.append(f"{prefix}: path escapes plugin root: {raw_path}")
            return None
    try:
        resolved = candidate.resolve(strict=True)
    except OSError:
        errors.append(f"{prefix}: target path does not exist or is a dangling symlink: {raw_path}")
        return None
    if not resolved.is_relative_to(base_real):
        errors.append(f"{prefix}: path escapes plugin root: {raw_path}")
        return None
    if expect_dir and not resolved.is_dir():
        errors.append(f"{prefix}: expected directory at: {raw_path}")
        return None
    if expect_file and not resolved.is_file():
        errors.append(f"{prefix}: expected file at: {raw_path}")
        return None
    return resolved


def validate_tier2_manifests(root: Path, errors: list[str]) -> None:
    def load_tier2_obj(rel_path: str) -> dict | None:
        manifest = root / rel_path
        if not manifest.exists() and not manifest.is_symlink():
            return None
        resolved = validate_safe_rel_path(root, rel_path, rel_path, errors, expect_file=True)
        if resolved is None:
            return None
        before_errors = len(errors)
        data = validate_json(root, resolved, errors)
        if len(errors) > before_errors:
            return None
        if not isinstance(data, dict):
            errors.append(f"{rel_path}: manifest must be a JSON object")
            return None
        return data

    def validate_skills_dir_tree(prefix: str, raw_entry: object, *, base_root: Path | None = None) -> None:
        search_root = base_root or root
        resolved_dir = validate_safe_rel_path(search_root, prefix, raw_entry, errors, expect_dir=True)
        if resolved_dir is None:
            return
        skill_files: list[Path] = []
        for dirpath, dirnames, filenames in os.walk(resolved_dir, followlinks=False):
            current = Path(dirpath)
            dirnames.sort()
            filenames.sort()
            safe_dirs: list[str] = []
            for dname in dirnames:
                dpath = current / dname
                if dpath.is_symlink():
                    errors.append(f"{prefix}: unsafe symlink inside skills directory: {rel(root, dpath)}")
                    continue
                if dname == "SKILL.md":
                    errors.append(f"{prefix}: SKILL.md must be a regular file, not a directory: {rel(root, dpath)}")
                    continue
                safe_dirs.append(dname)
            dirnames[:] = safe_dirs
            for fname in filenames:
                fpath = current / fname
                if fpath.is_symlink():
                    errors.append(f"{prefix}: unsafe symlink inside skills directory: {rel(root, fpath)}")
                    continue
                if fname == "SKILL.md":
                    if not fpath.is_file() or not fpath.resolve().is_relative_to(root):
                        errors.append(f"{prefix}: invalid or unsafe SKILL.md file: {rel(root, fpath)}")
                        continue
                    require_frontmatter(
                        root,
                        fpath,
                        ("name", "description"),
                        errors,
                        validate_name=True,
                        expected={"disable-model-invocation": "true"},
                    )
                    if "Host: Codex CLI" in fpath.read_text(encoding="utf-8", errors="replace"):
                        errors.append(f"{prefix}: portable skills must not carry Codex host preamble: {rel(root, fpath)}")
                    skill_files.append(fpath)
        if not skill_files:
            errors.append(f"{prefix}: skills directory contains no valid SKILL.md files: {raw_entry}")

    def validate_skills_pointer(rel_path: str, data: dict, *, base_root: Path | None = None) -> None:
        skills_val = data.get("skills")
        entries = [skills_val] if isinstance(skills_val, str) else skills_val
        if not isinstance(entries, list) or not entries:
            errors.append(f"{rel_path}: skills must be a relative path or non-empty list")
            return
        for entry in entries:
            validate_skills_dir_tree(rel_path, entry, base_root=base_root)

    def check_forbidden_auto_hooks(base: Path, host_label: str) -> None:
        for rel_hook in ("hooks.json", "hooks/hooks.json"):
            candidate = base / rel_hook
            if candidate.exists() or candidate.is_symlink():
                errors.append(
                    f"{rel(root, candidate)}: auto-discovered hook manifest must not exist ({host_label} must stay hook-free)"
                )

    def validate_marketplace_source(label: str, src: object) -> None:
        if isinstance(src, str):
            validate_safe_rel_path(root, label, src, errors, expect_dir=True)
            return
        if isinstance(src, dict):
            kind = src.get("source")
            optional_keys = {"ref", "sha", "path"}
            if kind == "url":
                allowed = {"source", "url"} | optional_keys
                url_val = src.get("url")
                if not set(src.keys()).issubset(allowed) or not isinstance(url_val, str) or not url_val.startswith(("https://", "http://")):
                    errors.append(f"{label}: unsupported or malformed source object: {src!r}")
                    return
            elif kind == "github":
                allowed = {"source", "repo"} | optional_keys
                repo_val = src.get("repo")
                repo_ok = (
                    isinstance(repo_val, str)
                    and re.fullmatch(r"[A-Za-z0-9._-]+/[A-Za-z0-9._-]+", repo_val) is not None
                    and all(seg not in {".", ".."} for seg in repo_val.split("/"))
                )
                if not set(src.keys()).issubset(allowed) or not repo_ok:
                    errors.append(f"{label}: unsupported or malformed source object: {src!r}")
                    return
            elif kind == "git-subdir":
                allowed = {"source", "url", "path", "ref", "sha"}
                url_val = src.get("url")
                path_val = src.get("path")
                if (
                    not set(src.keys()).issubset(allowed)
                    or not isinstance(url_val, str)
                    or not url_val.startswith(("https://", "http://"))
                    or not isinstance(path_val, str)
                    or not path_val
                ):
                    errors.append(f"{label}: unsupported or malformed source object: {src!r}")
                    return
            else:
                errors.append(f"{label}: unsupported or malformed source object: {src!r}")
                return
            for opt in ("ref", "sha"):
                if opt in src and (not isinstance(src[opt], str) or not src[opt].strip()):
                    errors.append(f"{label}: source.{opt} must be a non-empty string")
            if "path" in src:
                p_val = src["path"]
                if (
                    not isinstance(p_val, str)
                    or not p_val
                    or p_val.startswith("/")
                    or "\\" in p_val
                    or ":" in p_val
                    or ".." in Path(p_val).parts
                    or any(c in p_val for c in "\r\n\0")
                ):
                    errors.append(f"{label}: source.path must be a safe relative POSIX path: {p_val!r}")
            return
        errors.append(f"{label}: source must be a relative directory path or supported source object")

    def check_synced_portable_doc(target_file: Path, label: str) -> None:
        portable_doc = root / "portable" / "OCTOPUS.md"
        if portable_doc.is_file() and target_file.is_file():
            if target_file.read_bytes() != portable_doc.read_bytes():
                errors.append(f"{label}: must match portable/OCTOPUS.md byte-for-byte")

    # Root placement of Gemini or Devin manifests leaks Claude skills/ or contributor AGENTS.md.
    for forbidden_root_manifest, reason in (
        ("gemini-extension.json", "root gemini-extension.json exposes Claude skills/ and agents/ to Gemini/Qwen; use adapters/gemini/"),
        (".devin-plugin/plugin.json", "root .devin-plugin/plugin.json exposes contributor AGENTS.md to Devin sessions; use adapters/devin/"),
        (".factory-plugin/plugin.json", "root .factory-plugin/plugin.json exposes Claude skills/ and commands/ to Factory Droid; use adapters/factory/"),
    ):
        cand = root / forbidden_root_manifest
        if cand.exists() or cand.is_symlink():
            errors.append(f"{forbidden_root_manifest}: {reason}")

    # 1. GitHub Copilot CLI plugin manifest
    copilot_data = load_tier2_obj(".github/plugin/plugin.json")
    if copilot_data is not None:
        check_forbidden_auto_hooks(root, "Copilot CLI")
        for field in REQUIRED_PLUGIN_FIELDS:
            if not copilot_data.get(field):
                errors.append(f".github/plugin/plugin.json: missing required field: {field}")
        if "hooks" in copilot_data:
            errors.append(".github/plugin/plugin.json: Copilot CLI plugin must not bundle hooks")
        validate_skills_pointer(".github/plugin/plugin.json", copilot_data)

    # 2. GitHub Copilot CLI marketplace manifest
    copilot_market = load_tier2_obj(".github/plugin/marketplace.json")
    if copilot_market is not None:
        if not copilot_market.get("name"):
            errors.append(".github/plugin/marketplace.json: missing required field: name")
        if "hooks" in copilot_market:
            errors.append(".github/plugin/marketplace.json: marketplace must not bundle hooks")
        metadata = copilot_market.get("metadata")
        if not isinstance(metadata, dict) or not metadata.get("version"):
            errors.append(".github/plugin/marketplace.json: metadata.version is required")
        plugins = copilot_market.get("plugins")
        if not isinstance(plugins, list) or not plugins:
            errors.append(".github/plugin/marketplace.json: plugins must be a non-empty array")
        else:
            for idx, item in enumerate(plugins):
                label = f".github/plugin/marketplace.json: plugins[{idx}]"
                if not isinstance(item, dict):
                    errors.append(f"{label} must be a JSON object")
                    continue
                if "hooks" in item:
                    errors.append(f"{label} must not bundle hooks")
                for field in ("name", "version"):
                    if not item.get(field):
                        errors.append(f"{label} missing required field: {field}")
                if "source" not in item:
                    errors.append(f"{label} missing required field: source")
                else:
                    validate_marketplace_source(label, item["source"])

    # 3. Isolated Gemini CLI / Qwen Code extension package (adapters/gemini/)
    gemini_rel = "adapters/gemini/gemini-extension.json"
    gemini_data = load_tier2_obj(gemini_rel)
    if gemini_data is not None:
        gemini_root = root / "adapters" / "gemini"
        check_forbidden_auto_hooks(gemini_root, "Gemini CLI / Qwen Code")
        for forbidden_dir in ("skills", "agents"):
            leaked = gemini_root / forbidden_dir
            if leaked.exists() or leaked.is_symlink():
                errors.append(
                    f"{rel(root, leaked)}: isolated Gemini/Qwen extension root must not contain auto-discovered {forbidden_dir}/"
                )
        for field in REQUIRED_PLUGIN_FIELDS:
            if not gemini_data.get(field):
                errors.append(f"{gemini_rel}: missing required field: {field}")
        for forbidden in ("hooks", "hooksFile", "hooksPath"):
            if forbidden in gemini_data:
                errors.append(f"{gemini_rel}: Gemini/Qwen extension must not bundle hooks ({forbidden})")
        ctx_val = gemini_data.get("contextFileName")
        ctx_entries = [ctx_val] if isinstance(ctx_val, str) else ctx_val
        if not isinstance(ctx_entries, list) or not ctx_entries:
            errors.append(f"{gemini_rel}: contextFileName must be a relative path or non-empty list")
        else:
            for entry in ctx_entries:
                resolved_ctx = validate_safe_rel_path(gemini_root, gemini_rel, entry, errors, expect_file=True)
                if resolved_ctx is not None:
                    check_synced_portable_doc(resolved_ctx, rel(root, resolved_ctx))

    # 4. Isolated Devin plugin package (adapters/devin/)
    devin_rel = "adapters/devin/.devin-plugin/plugin.json"
    devin_data = load_tier2_obj(devin_rel)
    if devin_data is not None:
        devin_root = root / "adapters" / "devin"
        if copilot_data is None:
            check_forbidden_auto_hooks(root, "Devin")
        check_forbidden_auto_hooks(devin_root, "Devin")
        for field in REQUIRED_PLUGIN_FIELDS:
            if not devin_data.get(field):
                errors.append(f"{devin_rel}: missing required field: {field}")
        if "hooks" in devin_data:
            errors.append(f"{devin_rel}: Devin plugin must not bundle hooks")
        if "skills" in devin_data:
            validate_skills_pointer(devin_rel, devin_data, base_root=devin_root)
        for forbidden_dir in ("skills", "agents"):
            leaked = devin_root / forbidden_dir
            if leaked.exists() or leaked.is_symlink():
                errors.append(
                    f"{rel(root, leaked)}: isolated Devin plugin root must not contain auto-discovered {forbidden_dir}/"
                )
        devin_agents = validate_safe_rel_path(devin_root, devin_rel, "AGENTS.md", errors, expect_file=True)
        if devin_agents is not None:
            check_synced_portable_doc(devin_agents, rel(root, devin_agents))

    # 5. Pi / omp package.json skills declaration
    pkg_data = load_tier2_obj("package.json")
    if pkg_data is not None and "pi" in pkg_data:
        pi_obj = pkg_data.get("pi")
        if not isinstance(pi_obj, dict):
            errors.append("package.json: pi must be a JSON object")
        else:
            if "hooks" in pi_obj:
                errors.append("package.json: pi section must not bundle hooks")
            pi_skills = pi_obj.get("skills")
            if not isinstance(pi_skills, list) or not pi_skills:
                errors.append("package.json: pi.skills must be a non-empty array of relative paths")
            else:
                for entry in pi_skills:
                    validate_skills_dir_tree("package.json (pi.skills)", entry)


    # 6. OpenCode / Kilo root opencode.json (required once the .opencode/ package ships)
    opencode_rel = "opencode.json"
    opencode_path = root / opencode_rel
    if not opencode_path.exists() and not opencode_path.is_symlink():
        if (root / ".opencode").exists():
            errors.append(f"{opencode_rel}: missing; required for the OpenCode / Kilo integration")
    else:
        opencode_data = load_tier2_obj(opencode_rel)
        if opencode_data is not None:
            validate_opencode_config(root, opencode_rel, opencode_data, errors)

    # 7. Cursor and the isolated Factory AI Droid package (adapters/factory/)
    validate_cursor_factory_packages(root, errors)


HOOK_KEYS = ("hooks", "hooksFile", "hooksPath")
FACTORY_MIRRORS = (
    ("skills", "portable-skills"),
    ("droids", "agents/droids"),
)
FACTORY_BARE_MODEL_RE = re.compile(r"^model:[ \t]*(opus|sonnet|haiku)?[ \t]*$", re.M)
FACTORY_COMMAND_FORBIDDEN = (
    (re.compile(r"\$ARGUMENTS\.[A-Za-z_]"), "uses $ARGUMENTS.<property>, which Droid does not expand"),
    (re.compile(r"feature-dev:code-reviewer"), "names a Claude-only subagent; use octo-code-reviewer"),
)
FACTORY_CLAUDE_SKILL_RE = re.compile(r"/\.claude/skills/([A-Za-z0-9_-]+)(?:/SKILL)?\.md")
# Droid points CLAUDE_PLUGIN_ROOT at the cached adapters/factory/ copy, which has
# no scripts/, so Factory commands must resolve the separate Octopus runtime.
FACTORY_FORBIDDEN_ROOT_RE = re.compile(
    r"\$\{CLAUDE_PLUGIN_ROOT(?:\}|:-\$\{)|\$\{?CLAUDE_PLUGIN_ROOT\S*/(?:scripts|\.claude)/"
)


def is_octopus_package(root: Path) -> bool:
    try:
        data = json.loads((root / ".claude-plugin" / "plugin.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return False
    return (
        isinstance(data, dict)
        and data.get("name") == "octo"
        and (
            data.get("repository") == "nyldn/claude-octopus"
            or data.get("homepage") == "https://github.com/nyldn/claude-octopus"
        )
    )


def implemented_adapter_ids(root: Path) -> set[str]:
    try:
        data = json.loads((root / "config" / "adapters.json").read_text(encoding="utf-8"))
        return {a["id"] for a in data["adapters"] if isinstance(a, dict) and a.get("implemented") is True}
    except (OSError, ValueError, KeyError, TypeError):
        return set()


def load_regular_manifest(root: Path, rel_path: str, required: bool, errors: list[str]) -> dict | None:
    """Load a manifest that must be a regular, non-symlinked file inside the package."""
    path = root / rel_path
    if not path.exists() and not path.is_symlink():
        if required:
            errors.append(f"{rel_path}: required manifest is missing")
        return None
    if validate_safe_rel_path(root, rel_path, rel_path, errors, expect_file=True) is None:
        return None
    before = len(errors)
    data = validate_json(root, path, errors)
    if len(errors) > before:
        return None
    if not isinstance(data, dict):
        errors.append(f"{rel_path}: manifest must be a JSON object")
        return None
    return data


def snapshot_tree(root: Path, directory: Path, label: str, errors: list[str]) -> dict[str, bytes] | None:
    if directory.is_symlink() or not directory.is_dir():
        errors.append(f"{label}: {rel(root, directory)} must be a real directory")
        return None
    files: dict[str, bytes] = {}
    for dirpath, dirnames, filenames in os.walk(directory, followlinks=False):
        current = Path(dirpath)
        for name in dirnames + filenames:
            entry = current / name
            if entry.is_symlink():
                errors.append(f"{label}: symlink not allowed: {rel(root, entry)}")
            elif name in ("hooks", "hooks.json"):
                errors.append(f"{label}: hooks must not ship: {rel(root, entry)}")
        for name in filenames:
            entry = current / name
            if not entry.is_symlink():
                files[entry.relative_to(directory).as_posix()] = entry.read_bytes()
    return files


def validate_cursor_factory_packages(root: Path, errors: list[str]) -> None:
    octopus = is_octopus_package(root)
    implemented = implemented_adapter_ids(root)

    cursor_rel = ".cursor-plugin/plugin.json"
    cursor = load_regular_manifest(root, cursor_rel, octopus or "cursor" in implemented, errors)
    if cursor is not None:
        if cursor.get("skills") != "./portable-skills/":
            errors.append(f"{cursor_rel}: skills must target ./portable-skills/")
        for key in HOOK_KEYS:
            if key in cursor:
                errors.append(f"{cursor_rel}: Tier 2 plugin must not bundle hooks ({key})")

    factory_required = octopus or "factory" in implemented
    market_rel = ".factory-plugin/marketplace.json"
    market = load_regular_manifest(root, market_rel, factory_required, errors)
    if market is not None:
        plugins = market.get("plugins")
        if not (isinstance(plugins, list) and len(plugins) > 0):
            errors.append(f"{market_rel}: plugins must be a non-empty array of objects")
            plugins = []
        for idx, item in enumerate(plugins):
            if not isinstance(item, dict):
                errors.append(f"{market_rel}: plugins[{idx}] must be an object")
                continue
            if item.get("source") != "./adapters/factory":
                errors.append(f"{market_rel}: plugins[{idx}].source must be ./adapters/factory")
            for key in HOOK_KEYS:
                if key in item:
                    errors.append(f"{market_rel}: plugins[{idx}] must not bundle hooks ({key})")

    factory_rel = "adapters/factory/.factory-plugin/plugin.json"
    factory = load_regular_manifest(root, factory_rel, factory_required, errors)
    if factory is None:
        return
    if (
        market is not None
        and plugins
        and isinstance(plugins[0], dict)
        and factory.get("name") != plugins[0].get("name")
    ):
        errors.append(f"{factory_rel}: name must match {market_rel} plugins[0].name")
    for key in ("skills",) + HOOK_KEYS:
        if key in factory:
            errors.append(f"{factory_rel}: Factory discovers components by convention; remove {key}")
    package = root / "adapters" / "factory"
    snapshot_tree(root, package / ".factory-plugin", "adapters/factory", errors)
    for name in ("hooks", "hooks.json"):
        if (package / name).exists() or (package / name).is_symlink():
            errors.append(f"adapters/factory/{name}: hooks must not ship in the Factory package")
    for mirror, source in FACTORY_MIRRORS:
        label = f"adapters/factory/{mirror}"
        copied = snapshot_tree(root, package / mirror, label, errors)
        expected = snapshot_tree(root, root / source, source, errors)
        if copied is not None and expected is not None and copied != expected:
            errors.append(f"{label}: must match {source}/ exactly; run make sync")
    commands = snapshot_tree(root, package / "commands", "adapters/factory/commands", errors)
    cursor_commands = snapshot_tree(root, root / ".cursor-plugin" / "commands", ".cursor-plugin/commands", errors)
    if commands is not None and cursor_commands is not None and set(commands) != set(cursor_commands):
        errors.append("adapters/factory/commands: file names must match .cursor-plugin/commands/; run make sync")
    for name, data in sorted((commands or {}).items()):
        text = data.decode("utf-8", "replace")
        if FACTORY_FORBIDDEN_ROOT_RE.search(text):
            errors.append(
                f"adapters/factory/commands/{name}: resolves the runtime from CLAUDE_PLUGIN_ROOT; run make sync"
            )
        for pattern, reason in FACTORY_COMMAND_FORBIDDEN:
            if pattern.search(text):
                errors.append(f"adapters/factory/commands/{name}: {reason}; run make sync")
        for match in FACTORY_CLAUDE_SKILL_RE.finditer(text):
            if (package / "skills" / match.group(1) / "SKILL.md").is_file():
                errors.append(
                    f"adapters/factory/commands/{name}: reads Claude skill {match.group(1)}; "
                    "use the packaged skills/ copy; run make sync"
                )
    droids = snapshot_tree(root, package / "droids", "adapters/factory/droids", errors)
    for name, data in sorted((droids or {}).items()):
        if FACTORY_BARE_MODEL_RE.search(data.decode("utf-8", "replace")):
            errors.append(f"adapters/factory/droids/{name}: model must not be empty or a bare Claude alias; use inherit")
    # skills/INDEX.md links ../portable/OCTOPUS.md, so the package carries a copy.
    portable_src = root / "portable" / "OCTOPUS.md"
    portable_copy = package / "portable" / "OCTOPUS.md"
    if portable_src.is_file():
        if (package / "portable").is_symlink() or portable_copy.is_symlink() or not portable_copy.is_file():
            errors.append("adapters/factory/portable/OCTOPUS.md: missing or not a regular file; run make sync")
        elif portable_copy.read_bytes() != portable_src.read_bytes():
            errors.append("adapters/factory/portable/OCTOPUS.md: must match portable/OCTOPUS.md exactly; run make sync")
    readme = package / "README.md"
    if readme.is_symlink() or not readme.is_file():
        errors.append("adapters/factory/README.md: missing or not a regular file; run make sync")
    else:
        readme_text = readme.read_text(encoding="utf-8", errors="replace")
        links = ["portable/OCTOPUS.md", "skills/INDEX.md"]
        links += [f"commands/{n}" for n in sorted(commands or {})]
        links += [f"droids/{n}" for n in sorted(droids or {})]
        for link in links:
            if f"]({link})" not in readme_text:
                errors.append(f"adapters/factory/README.md: must link {link}; run make sync")


OPENCODE_SCHEMA_URL = "https://opencode.ai/config.json"
OPENCODE_FORBIDDEN_KEYS = ("hooks", "hooksFile", "hooksPath", "plugin", "plugins")
OPENCODE_ALLOWED_KEYS = frozenset(("$schema", "instructions", "skills"))
OPENCODE_DISALLOWED_SKILL_ROOTS = ("skills", ".claude/skills", "codex-skills")


def _validate_no_nested_symlinks(root: Path, directory: Path, label: str, errors: list[str]) -> None:
    stack = [directory]
    while stack:
        current = stack.pop()
        try:
            entries = sorted(current.iterdir(), key=lambda p: p.name)
        except OSError as exc:
            errors.append(f"{label}: unable to read directory {rel(root, current)}: {exc}")
            continue
        for child in entries:
            if child.is_symlink():
                errors.append(f"{label}: unsafe symlink inside skills directory: {rel(root, child)}")
                continue
            if child.is_dir():
                stack.append(child)


def validate_opencode_config(root: Path, rel_path: str, data: dict, errors: list[str]) -> None:
    for forbidden in OPENCODE_FORBIDDEN_KEYS:
        if forbidden in data:
            errors.append(f"{rel_path}: OpenCode config must not bundle hooks or plugins ({forbidden})")
    extra_keys = sorted(k for k in data if k not in OPENCODE_ALLOWED_KEYS and k not in OPENCODE_FORBIDDEN_KEYS)
    if extra_keys:
        errors.append(f"{rel_path}: unsupported top-level key(s) in OpenCode config: {', '.join(extra_keys)}")
    if data.get("$schema") != OPENCODE_SCHEMA_URL:
        errors.append(f"{rel_path}: $schema must be {OPENCODE_SCHEMA_URL}")
    root_real = root.resolve()
    for key, required, expect_dir in (
        ("instructions", "portable/OCTOPUS.md", False),
        ("skills", "portable-skills", True),
    ):
        entries = data.get(key)
        if (
            not isinstance(entries, list)
            or not entries
            or not all(isinstance(e, str) and e for e in entries)
        ):
            errors.append(f"{rel_path}: {key} must be a non-empty array of relative path strings")
            continue
        resolved_rels: list[str] = []
        for entry in entries:
            before_count = len(errors)
            target = validate_safe_rel_path(
                root, f"{rel_path} ({key})", entry, errors,
                expect_dir=expect_dir, expect_file=not expect_dir,
            )
            if target is None or len(errors) != before_count:
                continue
            try:
                resolved_rel = target.resolve().relative_to(root_real).as_posix()
            except ValueError:
                errors.append(f"{rel_path} ({key}): path escapes plugin root: {entry}")
                continue
            resolved_rels.append(resolved_rel)
            if key == "skills":
                if (
                    resolved_rel in ("", ".")
                    or any(
                        resolved_rel == bad
                        or resolved_rel.startswith(f"{bad}/")
                        or bad.startswith(f"{resolved_rel}/")
                        for bad in OPENCODE_DISALLOWED_SKILL_ROOTS
                    )
                ):
                    errors.append(f"{rel_path}: skills must not expose Claude-specific skills: {entry}")
                    continue
                _validate_no_nested_symlinks(root, target, f"{rel_path} ({key})", errors)
        if required not in resolved_rels:
            errors.append(f"{rel_path}: {key} must include {required}")


SKILL_TIERS = ("public", "backing", "internal")


def validate_skill_tiers(root: Path, errors: list[str]) -> None:
    """Check that config/skill-tiers.json partitions every registered Claude skill."""
    label = "config/skill-tiers.json"
    file = root / "config" / "skill-tiers.json"

    manifest_data: dict | None = None
    manifest_file = root / ".claude-plugin" / "plugin.json"
    if manifest_file.is_file():
        try:
            loaded = json.loads(manifest_file.read_text(encoding="utf-8"))
            if isinstance(loaded, dict):
                manifest_data = loaded
        except (OSError, ValueError):
            manifest_data = None

    # Require skill tiers for the Claude Octopus package and any fixture shipping command tiers.
    required = is_octopus_package(root) or (root / "config" / "command-compatibility.json").is_file()
    if not file.exists() and not file.is_symlink():
        if required:
            errors.append(f"{label}: missing required skill tier table")
        return
    if file.is_symlink() or not file.resolve().is_relative_to(root) or not file.is_file():
        errors.append(f"{label}: missing or unsafe skill tier table")
        return
    before = len(errors)
    data = validate_json(root, file, errors)
    if len(errors) > before:
        return
    schema_version = data.get("schema_version") if isinstance(data, dict) else None
    if not isinstance(data, dict) or type(schema_version) is not int or schema_version != 1:
        errors.append(f"{label}: schema_version must be 1")
        return
    tiers = data.get("tiers")
    if not isinstance(tiers, dict) or set(tiers) != set(SKILL_TIERS):
        errors.append(f"{label}: tiers must contain exactly {', '.join(SKILL_TIERS)}")
        return
    seen: dict[str, str] = {}
    for tier in SKILL_TIERS:
        names = tiers[tier]
        if not isinstance(names, list) or any(not isinstance(name, str) or not name for name in names):
            errors.append(f"{label}: tiers.{tier} must be a list of skill names")
            return
        for name in names:
            if name in seen:
                errors.append(f"{label}: duplicate skill {name} in tiers.{seen[name]} and tiers.{tier}")
            seen[name] = tier

    try:
        if manifest_data is None:
            raise ValueError("missing or invalid .claude-plugin/plugin.json")
        raw_skills = manifest_data.get("skills", [])
        skill_paths = [raw_skills] if isinstance(raw_skills, str) else raw_skills
        if not isinstance(skill_paths, list) or any(not isinstance(p, str) for p in skill_paths):
            raise ValueError("plugin.json skills must be a path or list of relative paths")
        command_paths = manifest_data.get("commands", [])
        if not isinstance(command_paths, list):
            raise ValueError("plugin.json commands must be a list")

        registrations: list[tuple[str, bool]] = [(path, True) for path in skill_paths]
        if (root / "skills").exists():
            registrations.insert(0, ("./skills", False))

        registered_owners: dict[str, Path] = {}
        seen_files: set[Path] = set()
        probe_errors: list[str] = []
        for reg_path, reg_required in registrations:
            for skill in registered_skill_files(root, reg_path, probe_errors, required=reg_required):
                resolved_skill = skill.resolve()
                if resolved_skill in seen_files:
                    continue
                seen_files.add(resolved_skill)
                meta, _ = extract_frontmatter(resolved_skill.read_text(encoding="utf-8", errors="replace"))
                skill_name = meta.get("name")
                if skill_name:
                    previous = registered_owners.get(skill_name)
                    if previous is not None and previous != resolved_skill:
                        errors.append(
                            f"{label}: duplicate registered skill name {skill_name} in {rel(root, previous)} and {rel(root, resolved_skill)}"
                        )
                    else:
                        registered_owners[skill_name] = resolved_skill
        registered = set(registered_owners)
        commands: set[str] = set()
        for rel_cmd in command_paths:
            if not isinstance(rel_cmd, str) or not rel_cmd:
                continue
            try:
                cmd_path = (root / rel_cmd).resolve()
                if not cmd_path.is_relative_to(root) or not cmd_path.is_file():
                    continue
                _, fm_err = extract_frontmatter(cmd_path.read_text(encoding="utf-8"))
                if fm_err is not None:
                    continue
            except (OSError, ValueError, RuntimeError):
                continue
            commands.add(Path(rel_cmd).stem)
    except (OSError, ValueError, TypeError, AttributeError, RuntimeError) as exc:
        errors.append(f"{label}: cannot read registered skills: {exc}")
        return
    for name in sorted(registered - set(seen)):
        errors.append(f"{label}: registered skill {name} has no tier")
    for name in sorted(set(seen) - registered):
        errors.append(f"{label}: unknown skill {name} is not registered in .claude-plugin/plugin.json")

    backing = data.get("backing_commands")
    if not isinstance(backing, dict):
        errors.append(f"{label}: backing_commands must map each backing skill to a command")
        return
    expected = set(tiers["backing"])
    for name in sorted(expected - set(backing)):
        errors.append(f"{label}: backing skill {name} has no backing_commands entry")
    for name in sorted(set(backing) - expected):
        errors.append(f"{label}: backing_commands entry {name} is not a backing skill")
    for name, command in sorted(backing.items()):
        if not isinstance(command, str) or not command or command not in commands:
            errors.append(f"{label}: backing_commands.{name} names an unregistered command: {command!r}")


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
    validate_skill_tiers(root, errors)
    validate_tier2_manifests(root, errors)
    validate_no_foreign_mods(root, errors)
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
