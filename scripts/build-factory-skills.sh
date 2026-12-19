#!/usr/bin/env bash
# build-factory-skills.sh — Generate shared portable skills plus
# Cursor-compatible .cursor-plugin/commands/<name>.md from commands/*.md.
#
# Shared format: skills/<skill-name>/SKILL.md with frontmatter: name, description
# Cursor command format: .cursor-plugin/commands/<name>.md with frontmatter: description
# Our source format: .claude/skills/*.md and commands/*.md
#
# Usage: bash scripts/build-factory-skills.sh [--check|--clean]

set -euo pipefail

# Keep generated metadata and index ordering byte-stable across locales.
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SKILLS_SRC="$PLUGIN_ROOT/.claude/skills"
SKILLS_OUT="$PLUGIN_ROOT/skills"
COMMANDS_SRC="$PLUGIN_ROOT/commands"
COMMANDS_OUT="$PLUGIN_ROOT/.cursor-plugin/commands"
DROIDS_OUT="$PLUGIN_ROOT/agents/droids"
FACTORY_PKG="$PLUGIN_ROOT/adapters/factory"
CHECK_MODE=false
CHECK_ROOT=""

log() {
  local level="$1"
  shift
  printf '[%s] %s\n' "$level" "$*" >&2
}

if [[ "${1:-}" == "--check" ]]; then
  CHECK_MODE=true
  CHECK_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/octo-factory-check.XXXXXX")"
  trap 'rm -rf "$CHECK_ROOT"' EXIT INT TERM
fi

# Refuse to delete, create, copy or compare through a symlinked in-repository
# parent, which would redirect generated output outside the checkout.
assert_no_symlink_components() {
  local rel_path
  for rel_path in skills codex-skills portable-skills \
      adapters adapters/factory adapters/factory/.factory-plugin \
      adapters/factory/skills adapters/factory/commands adapters/factory/droids \
      adapters/factory/portable adapters/factory/portable/OCTOPUS.md adapters/factory/README.md \
      .cursor-plugin .cursor-plugin/commands agents agents/droids; do
    if [[ -L "$PLUGIN_ROOT/$rel_path" ]]; then
      log ERROR "Refusing to use symlinked path component: $rel_path"
      exit 1
    fi
  done
  if [[ -d "$FACTORY_PKG" && -n "$(find "$FACTORY_PKG" -type l -print -quit)" ]]; then
    log ERROR "adapters/factory must contain no symlinks"
    exit 1
  fi
}
assert_no_symlink_components

normalize_single_line() {
  printf '%s' "$1" | tr '\n' ' ' | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//'
}

yaml_quote() {
  local value
  value="$(normalize_single_line "$1")"
  value=${value//\\/\\\\}
  value=${value//\"/\\\"}
  printf '"%s"' "$value"
}

# Frontmatter extraction reads scalar text rather than parsing YAML. Remove one
# matching quote layer before re-encoding it for Factory so a quoted source
# description does not become a string containing quote characters.
yaml_unquote_scalar() {
  local value="$1"
  case "$value" in
    \"*\")
      value="${value#\"}"
      value="${value%\"}"
      case "$value" in
        *\\*) ;;
        *) printf '%s' "$value"; return ;;
      esac
      if ! command -v python3 >/dev/null 2>&1; then
        log ERROR "python3 is required to decode quoted YAML metadata"
        return 1
      fi
      YAML_QUOTED_SCALAR="$value" python3 - <<'PY'
import os
import sys

value = os.environ["YAML_QUOTED_SCALAR"]
simple = {
    "a": "\a", "b": "\b", "t": "\t", "n": "\n", "v": "\v",
    "f": "\f", "r": "\r", "e": "\x1b", " ": " ", '"': '"',
    "/": "/", "\\": "\\", "_": "\u00a0", "N": "\u0085",
    "L": "\u2028", "P": "\u2029",
}
widths = {"x": 2, "u": 4, "U": 8}
decoded = []
i = 0
try:
    while i < len(value):
        if value[i] != "\\":
            decoded.append(value[i])
            i += 1
            continue
        i += 1
        if i >= len(value):
            raise ValueError("trailing backslash")
        escape = value[i]
        if escape == "0":
            raise ValueError(r"\0 cannot be represented by the shell")
        if escape in simple:
            decoded.append(simple[escape])
            i += 1
            continue
        if escape in widths:
            width = widths[escape]
            digits = value[i + 1:i + 1 + width]
            if len(digits) != width or any(c not in "0123456789abcdefABCDEF" for c in digits):
                raise ValueError(f"invalid \\{escape} escape")
            codepoint = int(digits, 16)
            if codepoint > 0x10FFFF or 0xD800 <= codepoint <= 0xDFFF:
                raise ValueError(f"invalid Unicode scalar U+{codepoint:04X}")
            decoded.append(chr(codepoint))
            i += width + 1
            continue
        raise ValueError(f"unsupported YAML escape \\{escape}")
except ValueError as error:
    print(f"ERROR: invalid quoted YAML metadata: {error}", file=sys.stderr)
    raise SystemExit(1)

sys.stdout.write("".join(decoded))
PY
      return
      ;;
    \'*\')
      value="${value#\'}"
      value="${value%\'}"
      value="${value//\'\'/\'}"
      ;;
  esac
  printf '%s' "$value"
}

# Octopus-only frontmatter keys to strip (Factory doesn't understand these)
STRIP_KEYS="agent|aliases|category|context|cost_optimization|created|execution_mode|invocation|pattern|pre_execution_contract|providers|tags|task_dependencies|task_management|trigger|updated|use_native_tasks|validation_gates|version"

if [[ "${1:-}" == "--clean" ]]; then
  log INFO "Cleaning generated skills and cursor command directories..."
  # Keep the hand-maintained shared sources in skills/ while removing only
  # generated native/Codex output. Reuse the generator's preservation list.
  source "$SCRIPT_DIR/build-codex-skills.sh"
  prepare_target_dir "$NATIVE_OUTPUT_DIR"
  # Keep adapters/factory/.factory-plugin/plugin.json; only generated mirrors go.
  rm -rf "$OUTPUT_DIR" "$COMMANDS_OUT" "$DROIDS_OUT" \
    "$FACTORY_PKG/skills" "$FACTORY_PKG/commands" "$FACTORY_PKG/droids" \
    "$FACTORY_PKG/portable" "$FACTORY_PKG/README.md"
  log INFO "Done."
  exit 0
fi

# --- Shared skills generation ---

if $CHECK_MODE; then
  bash "$SCRIPT_DIR/build-codex-skills.sh" --check
else
  bash "$SCRIPT_DIR/build-codex-skills.sh"
fi

# --- Commands generation ---
# Factory only supports: description, argument-hint, allowed-tools, disable-model-invocation
# Strip Claude Code-specific keys: command, aliases, redirect, version, category, tags, created, updated

COMMANDS_DEST="$COMMANDS_OUT"
if $CHECK_MODE; then
  COMMANDS_DEST="$CHECK_ROOT/commands"
fi
rm -rf "$COMMANDS_DEST"
mkdir -p "$COMMANDS_DEST"

cmd_count=0
cmd_skipped=0

# Frontmatter keys to strip from commands (Claude Code / Octopus-specific)
CMD_STRIP_KEYS="command|aliases|redirect|version|category|tags|created|updated|agent|context|cost_optimization|execution_mode|invocation|pattern|pre_execution_contract|providers|task_dependencies|task_management|trigger|use_native_tasks|validation_gates"

generate_cursor_command() {
    local src="$1"
    local out_filename="$2"
    local allowed_tools_override="${3:-}"
    local filename
    filename="$(basename "$src")"

    # Extract frontmatter (only first block between --- delimiters)
    local frontmatter
    frontmatter="$(awk 'BEGIN{c=0} /^---$/{c++; if(c==2) exit; next} c==1{print}' "$src")"

    # Extract description
    local cmd_desc
    cmd_desc="$(echo "$frontmatter" | grep "^description:" | head -1 | sed 's/^description: *//')"
    cmd_desc="$(normalize_single_line "$cmd_desc")"
    if ! cmd_desc="$(yaml_unquote_scalar "$cmd_desc")"; then
      log ERROR "Invalid description metadata: $filename"
      return 2
    fi
    if [[ -z "$cmd_desc" ]]; then
      log WARN "SKIP (no description): $filename"
      return 1
    fi

    # Extract optional Factory-compatible fields (|| true to avoid exit on no-match)
    local arg_hint disable_model allowed_tools
    arg_hint="$(echo "$frontmatter" | grep "^argument-hint:" | head -1 | sed 's/^argument-hint: *//' || true)"
    arg_hint="$(normalize_single_line "$arg_hint")"
    if ! arg_hint="$(yaml_unquote_scalar "$arg_hint")"; then
      log ERROR "Invalid argument-hint metadata: $filename"
      return 2
    fi
    disable_model="$(echo "$frontmatter" | grep "^disable-model-invocation:" | head -1 | sed 's/^disable-model-invocation: *//' || true)"
    allowed_tools="$(echo "$frontmatter" | grep "^allowed-tools:" | head -1 | sed 's/^allowed-tools: *//' || true)"
    [[ -n "$allowed_tools_override" ]] && allowed_tools="$allowed_tools_override"

    # Extract body (everything after the closing --- of frontmatter)
    local cmd_body
    cmd_body="$(awk 'BEGIN{c=0} /^---$/{c++; if(c==2){found=1; next}} found{print}' "$src")"

    # Cursor installs /octo-* commands rather than Claude's /octo:* namespace.
    # Rewrite the experimental notice in octo-factory.md to Cursor command names.
    if [[ "$out_filename" == "octo-factory.md" ]]; then
      cmd_body="$(printf '%s\n' "$cmd_body" | sed -E '/^> \*\*\[experimental\]\*\*/s|/octo:([a-z][a-z0-9-]*)|/octo-\1|g')"
    fi

    # Build Factory-compatible command file
    {
      echo "---"
      printf 'description: %s\n' "$(yaml_quote "$cmd_desc")"
      [[ -n "$arg_hint" ]] && printf 'argument-hint: %s\n' "$(yaml_quote "$arg_hint")"
      [[ -n "$disable_model" ]] && echo "disable-model-invocation: $disable_model"
      [[ -n "$allowed_tools" ]] && echo "allowed-tools: $allowed_tools"
      echo "---"
      echo "$cmd_body"
    } > "$COMMANDS_DEST/$out_filename"

    log INFO "GEN: $out_filename"
}

if [[ -d "$COMMANDS_SRC" ]]; then
  for src in "$COMMANDS_SRC"/*.md; do
    [[ -f "$src" ]] || continue
    filename="$(basename "$src")"
    basename_no_ext="$(basename "$src" .md)"

    # Cursor has no plugin namespacing — prefix with "octo-" so all commands
    # appear under /octo-* (mirrors Claude Code's /octo:* namespace).
    # Skip prefixing "octo.md" itself (already named correctly).
    if [[ "$basename_no_ext" == "octo" ]]; then
      out_filename="$filename"
    else
      out_filename="octo-${filename}"
    fi

    if generate_cursor_command "$src" "$out_filename"; then
      cmd_count=$((cmd_count + 1))
    else
      generate_status=$?
      if [[ "$generate_status" -eq 1 ]]; then
        cmd_skipped=$((cmd_skipped + 1))
      else
        exit "$generate_status"
      fi
    fi
  done
fi

# Doctor is a canonical skill rather than a Claude command, but Cursor users
# still need the established /octo-doctor adapter. Generate it from the skill
# source so a clean rebuild cannot silently delete the shipped command.
DOCTOR_SKILL_SRC="$SKILLS_SRC/skill-doctor/SKILL.md"
if [[ -f "$DOCTOR_SKILL_SRC" ]]; then
  if generate_cursor_command "$DOCTOR_SKILL_SRC" "octo-doctor.md" \
      "Bash, Read, Glob, Grep, AskUserQuestion"; then
    cmd_count=$((cmd_count + 1))
  else
    generate_status=$?
    if [[ "$generate_status" -eq 1 ]]; then
      cmd_skipped=$((cmd_skipped + 1))
    else
      exit "$generate_status"
    fi
  fi
fi

log INFO "Factory commands generated: $cmd_count"
[[ $cmd_skipped -gt 0 ]] && log WARN "Skipped: $cmd_skipped"
log INFO "Output: $COMMANDS_OUT/"

if $CHECK_MODE && ! diff -qr "$COMMANDS_DEST" "$COMMANDS_OUT" >/dev/null 2>&1; then
  log ERROR "CHECK: .cursor-plugin/commands is out of date — run scripts/build-factory-skills.sh"
  diff -ru "$COMMANDS_OUT" "$COMMANDS_DEST" >&2 || true
  exit 1
fi

# --- Agents/Droids generation (v8.41.0) ---
# Factory discovers droids from agents/ directory. The personas are already there
# via agents/config.yaml + agents/personas/*.md. This section generates
# Factory-compatible droid entries from .claude/agents/ definitions so
# both Claude Code and Factory can invoke them as native subagents.

AGENTS_SRC="$PLUGIN_ROOT/.claude/agents"
DROIDS_DEST="$DROIDS_OUT"
if $CHECK_MODE; then
  DROIDS_DEST="$CHECK_ROOT/droids"
fi

if [[ -d "$AGENTS_SRC" ]]; then
  rm -rf "$DROIDS_DEST"
  mkdir -p "$DROIDS_DEST"

  droid_count=0

  for src in "$AGENTS_SRC"/*.md; do
    [[ -f "$src" ]] || continue
    filename="$(basename "$src")"
    agent_name="$(basename "$src" .md)"

    # Factory has no plugin namespacing — prefix with "octo-" so all droids
    # appear under octo-* (mirrors commands/ prefix convention).
    out_filename="octo-${filename}"
    out_name="octo-${agent_name}"

    # Extract frontmatter
    frontmatter="$(awk 'BEGIN{c=0} /^---$/{c++; if(c==2) exit; next} c==1{print}' "$src")"

    # Extract key fields
    desc="$(echo "$frontmatter" | grep "^description:" | head -1 | sed 's/^description: *//')"
    desc="$(normalize_single_line "$desc")"
    if ! desc="$(yaml_unquote_scalar "$desc")"; then
      log ERROR "Invalid description metadata: $filename"
      exit 2
    fi
    model="$(echo "$frontmatter" | grep "^model:" | head -1 | sed 's/^model: *//')"
    # Factory Droid rejects bare Claude aliases; inherit the session model instead.
    case "$model" in
      ""|opus|sonnet|haiku) model=inherit ;;
    esac

    # Extract body
    body="$(awk 'BEGIN{c=0} /^---$/{c++; if(c==2){found=1; next}} found{print}' "$src")"

    # Write Factory-compatible droid definition
    {
      echo "---"
      echo "name: $out_name"
      printf 'description: %s\n' "$(yaml_quote "$desc")"
      echo "model: $model"
      echo "---"
      printf '%s\n' "$body"
    } > "$DROIDS_DEST/$out_filename"

    log INFO "GEN droid: $out_name"
    droid_count=$((droid_count + 1))
  done

  log INFO "Factory droids generated: $droid_count"
  log INFO "Output: $DROIDS_OUT/"

  if $CHECK_MODE && ! diff -qr "$DROIDS_DEST" "$DROIDS_OUT" >/dev/null 2>&1; then
    log ERROR "CHECK: agents/droids is out of date — run scripts/build-factory-skills.sh"
    diff -ru "$DROIDS_OUT" "$DROIDS_DEST" >&2 || true
    exit 1
  fi
fi

# --- Isolated Factory AI Droid plugin root (adapters/factory/) ---
# Droid discovers skills/, commands/ and droids/ by fixed convention inside the
# marketplace source directory and ignores a manifest "skills" path, so the
# package carries plain copies of the generated host-neutral outputs. Droid sets
# CLAUDE_PLUGIN_ROOT and DROID_PLUGIN_ROOT to its cached copy of this package,
# which has no scripts/, so Factory commands resolve the separate local runtime.

# Every Factory command resolves the first runtime root whose scripts/orchestrate.sh
# is a regular executable file: OCTOPUS_PLUGIN_ROOT, OCTO_ROOT, `octopus root`
# (exit 0 only), ~/.claude-octopus/plugin, then Claude Code's plugin cache.
FACTORY_RUNTIME_ROOT='$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")'
FACTORY_FORBIDDEN_ROOT_RE='\$\{CLAUDE_PLUGIN_ROOT(\}|:-\$\{)|\$\{?CLAUDE_PLUGIN_ROOT[^[:space:]]*/(scripts|\.claude)/'

generate_factory_commands() {
  local src_dir="$1" dest_dir="$2"
  rm -rf "$dest_dir"
  mkdir -p "$dest_dir"
  if ! command -v python3 >/dev/null 2>&1; then
    log ERROR "python3 is required to generate Factory commands"
    exit 1
  fi
  FACTORY_RUNTIME_ROOT="$FACTORY_RUNTIME_ROOT" python3 - "$src_dir" "$dest_dir" "$PLUGIN_ROOT/portable-skills" <<'PY'
import os
import pathlib
import re
import sys

src_dir = pathlib.Path(sys.argv[1])
dest_dir = pathlib.Path(sys.argv[2])
portable_skills = {p.parent.name for p in pathlib.Path(sys.argv[3]).glob("*/SKILL.md")}
runtime_root = os.environ["FACTORY_RUNTIME_ROOT"]
package_root = "${DROID_PLUGIN_ROOT:-" + runtime_root + "/adapters/factory}"

src_files = sorted(p for p in src_dir.glob("*.md") if p.is_file())
installed_cmds = {
    p.stem[len("octo-"):]
    for p in src_files
    if p.stem.startswith("octo-")
}

root_replacements = (
    ("${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${OCTO_ROOT:-${HOME}/.claude-octopus/plugin}}}", runtime_root),
    ("${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}", runtime_root),
    ("${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-}}", runtime_root),
    ("${CLAUDE_PLUGIN_ROOT}", runtime_root),
    ("$CLAUDE_PLUGIN_ROOT/", f"{runtime_root}/"),
)

cmd_re = re.compile(r"/octo:([a-z][a-z0-9-]*)(?![a-z0-9-])")
heading_re = re.compile(r"^(#{1,6})\s+(.*)$")
setup_host_block_re = re.compile(
    r'if \[\[ -n "\$\{DROID_PLUGIN_ROOT:-\}" \]\]; then\n'
    r"  SETUP_HOST=factory\n"
    r'elif \[\[ -n "\$\{CODEX_THREAD_ID:-\}\$\{CODEX_SANDBOX:-\}" \]\]; then\n'
    r"  SETUP_HOST=codex\n"
    r"else\n"
    r"  SETUP_HOST=claude\n"
    r"fi"
)

def rewrite_cmd(match: re.Match) -> str:
    name = match.group(1)
    if name == "skill-doctor" and "doctor" in installed_cmds:
        return "/octo-doctor"
    if name in installed_cmds:
        return f"/octo-{name}"
    return match.group(0)

def rewrite_factory_command_names(text: str, filename: str) -> str:
    if filename == "octo-setup.md":
        return cmd_re.sub(rewrite_cmd, text)
    out_lines = []
    claude_section_level = None
    for line in text.splitlines(keepends=True):
        heading = heading_re.match(line.rstrip("\r\n"))
        if heading:
            level = len(heading.group(1))
            title = heading.group(2)
            if "claude code" in title.lower():
                claude_section_level = level
            elif claude_section_level is not None and level <= claude_section_level:
                claude_section_level = None
        if claude_section_level is not None:
            out_lines.append(line)
            continue
        if filename == "octo-doctor.md" and "| `/octo:skill-doctor` | Run all 15 categories inside Claude Code |" in line:
            line = line.replace(
                "| `/octo:skill-doctor` | Run all 15 categories inside Claude Code |",
                "| `/octo-doctor` | Run all 15 categories inside Factory Droid |",
            )
            out_lines.append(line)
            continue
        if filename == "octo-review.md" and "| `/octo:review` (this) |" in line:
            line = line.replace(
                "| `/octo:review` (this) |",
                "| `/octo:review` (`/octo-review` in Droid) |",
            )
            out_lines.append(line)
            continue
        if "claude code" in line.lower():
            out_lines.append(line)
            continue
        out_lines.append(cmd_re.sub(rewrite_cmd, line))
    return "".join(out_lines)

HOOK_FREE_NOTICE = (
    "> **Factory Droid Host Notice (Hook-Free Package):** This command depends on\n"
    "> Claude Code `PreToolUse` hooks, which are not bundled in `adapters/factory/`.\n"
    "> In Factory Droid, stop and tell the user that hook-enforced careful, freeze,\n"
    "> and guard protection requires Claude Code. Do not write guard state and do\n"
    "> not claim that any protection is active.\n\n"
)
DISCIPLINE_NOTICE = (
    "> **Factory Droid Host Notice (Hook-Free Package):** Factory Droid does not run\n"
    "> Claude Code's `SessionStart` hook, so saving this setting does not inject the\n"
    "> discipline directives into future Droid sessions. They apply only when loaded\n"
    "> explicitly in a session; say so when reporting the setting.\n\n"
)
SCHEDULE_NOTE = (
    "> **Factory Droid host note:** Choose `coworkd` only when `CronCreate` is exposed\n"
    "> as an active tool in the current Droid session. Otherwise set `backend: daemon`.\n\n"
)

def insert_after_frontmatter(text: str, block: str) -> str:
    if text.startswith("---\n"):
        end = text.find("\n---\n", 4)
        if end != -1:
            cut = end + len("\n---\n")
            return text[:cut] + "\n" + block + text[cut:].lstrip("\n")
    return block + text

def require_replace(text: str, old: str, new: str, filename: str) -> str:
    if old not in text:
        raise SystemExit(f"ERROR: expected text not found in {filename}: {old[:60]!r}")
    return text.replace(old, new)

skill_ref_re = re.compile(re.escape(runtime_root) + r"/\.claude/skills/([A-Za-z0-9_-]+)(?:/SKILL)?\.md")
source_skill_aliases = {
    "extract-skill": "skill-extract",
    "skill-architecture": "octopus-architecture",
    "skill-deep-research": "octopus-research",
    "skill-quick": "octopus-quick",
    "skill-security-audit": "octopus-security-audit",
    "skill-task-management-v2": "skill-task-management",
    "skill-ui-ux-design": "octopus-ui-ux-design",
}

def rewrite_skill_ref(match: re.Match) -> str:
    name = source_skill_aliases.get(match.group(1), match.group(1))
    if name in portable_skills:
        return f"{package_root}/skills/{name}/SKILL.md"
    return match.group(0)

for src in src_files:
    text = src.read_text(encoding="utf-8")
    for old, new in root_replacements:
        text = text.replace(old, new)
    text = text.replace(
        "from `CLAUDE_PLUGIN_ROOT`, then `CODEX_PLUGIN_ROOT`,",
        "from `OCTOPUS_PLUGIN_ROOT`, `octopus root`,",
    )
    text = text.replace("If `CLAUDE_PLUGIN_ROOT` is unset, use `", "Use `")
    text = text.replace('[[ ! -x "$OCTO_ROOT/scripts/orchestrate.sh" ]]', '[[ ! -f "$OCTO_ROOT/scripts/orchestrate.sh" || ! -x "$OCTO_ROOT/scripts/orchestrate.sh" ]]')
    text = text.replace('test -x "$OCTO_ROOT/scripts/orchestrate.sh"', 'test -f "$OCTO_ROOT/scripts/orchestrate.sh" && test -x "$OCTO_ROOT/scripts/orchestrate.sh"')
    text = rewrite_factory_command_names(text, src.name)
    text = text.replace("`/octo:*`", "`/octo-*`")
    text = re.sub(r"\$ARGUMENTS\.[A-Za-z_][A-Za-z0-9_]*", "$ARGUMENTS", text)
    text = skill_ref_re.sub(rewrite_skill_ref, text)
    text = text.replace('subagent_type: "feature-dev:code-reviewer"', 'subagent_type: "octo-code-reviewer"')
    refine_ref = f"`{package_root}/skills/skill-refine/SKILL.md`"
    if src.name == "octo-auto.md":
        text = require_replace(
            text,
            "If it reports a Native workflow request, load the named installed command and\nfollow that command's contract in the current conversation.",
            f"If it reports a Native workflow request (`/octo:<name>`), map it to `{package_root}/commands/octo-<name>.md` (for example `/octo:parallel` -> `commands/octo-parallel.md`), read that packaged command, and\nfollow its contract in the current conversation.",
            src.name,
        )
    elif src.name == "octo-refine.md":
        text, n = re.subn(
            r"Read and follow `skills/skill-refine/SKILL\.md` from the installed Octopus\nroot\..*?Do not invoke this command recursively\.",
            lambda _m: f"Read and follow\n{refine_ref}.\nDo not invoke this command recursively.",
            text,
            flags=re.S,
        )
        if n != 1:
            raise SystemExit("ERROR: octo-refine.md skill reference not found")
    elif src.name == "octo-ladder.md":
        text, n = re.subn(
            r"Read `skills/skill-refine/SKILL\.md` from .*? when unset, and execute it with \$ARGUMENTS\.",
            lambda _m: f"Read {refine_ref}\nand execute it with $ARGUMENTS.",
            text,
            flags=re.S,
        )
        if n != 1:
            raise SystemExit("ERROR: octo-ladder.md skill reference not found")
    elif src.name == "octo-design-ui-ux.md":
        text = require_replace(
            text,
            "invoke the skill `skill-ui-ux-design.md`",
            f"read and follow `{package_root}/skills/octopus-ui-ux-design/SKILL.md` directly (do not use the Skill tool; Factory hides packaged skills from model invocation)",
            src.name,
        )
    elif src.name == "octo-doctor.md":
        if "Step 5: Interactive Remediation" in text:
            text = require_replace(
                text,
                "After running diagnostics, if ANY fixable issues are found, you MUST use\nAskUserQuestion to offer fixes. Do not just print instructions. Offer to\nexecute them.",
                "After running diagnostics, if ANY fixable issues are found, use Factory's\n`AskUser` questionnaire tool (or ask the user directly for explicit\nconfirmation) to offer fixes. Do not just print instructions or run repairs\nwithout confirmation.",
                src.name,
            )
            text = text.replace("allowed-tools: Bash, Read, Glob, Grep, AskUserQuestion", "allowed-tools: Bash, Read, Glob, Grep, AskUser")
            text = text.replace("AskUserQuestion({", "AskUser({ /* adapt options to Factory AskUser questionnaire format */")
            text = text.replace("single AskUserQuestion with multiSelect", "single `AskUser` questionnaire")
            text = text.replace("Use AskUserQuestion to offer brew vs cargo install.", "Use `AskUser` to offer brew vs cargo install.")
        if "### Optional context profile summary" in text:
            text = require_replace(
                text,
                "| Safety and lifecycle hooks | Active | Active | Active |",
                "| Safety and lifecycle hooks | Not bundled in Factory Droid (run explicit checks) | Not bundled in Factory Droid | Not bundled in Factory Droid |",
                src.name,
            )
    elif src.name == "octo-guide.md":
        text = require_replace(
            text,
            "Recommend only commands present in the returned catalog.",
            "Recommend only commands present in the returned catalog, translating `/octo:octo` to `/octo` and other runtime `/octo:<name>` labels to Factory's `/octo-<name>` command syntax before showing them.",
            src.name,
        )
    elif src.name == "octo-plan.md":
        text = require_replace(text, f"{runtime_root}/commands/embrace.md", f"{package_root}/commands/octo-embrace.md", src.name)
        text = require_replace(text, f"{runtime_root}/commands/debate.md", f"{package_root}/commands/octo-debate.md", src.name)
    elif src.name == "octo-usage.md":
        text = require_replace(
            text,
            "For table output, if the helper prints `No usage records found`, say so and point the user at `OCTOPUS_SUBAGENT_GATE_STRICT` and the SubagentStop gate hook (`hooks/subagent-stop-gate.sh`), which populates the usage log as subagents complete.",
            "For table output, if the helper prints `No usage records found`, say so and explain that Factory Droid does not bundle Claude Code's `SubagentStop` usage-logging hook, so records appear only when populated by an Octopus runtime workflow or Claude Code session.",
            src.name,
        )
    elif src.name == "octo-whats-new.md":
        text = require_replace(
            text,
            "Read the current plugin version from `.claude-plugin/plugin.json` (`.version`).",
            "Read the current runtime version from `${OCTO_ROOT}/.claude-plugin/plugin.json` (`.version`) so feature decisions match the sourced runtime library.",
            src.name,
        )
    elif src.name == "octo-model-config.md":
        text = re.sub(
            r'(?<![/"\w.-])scripts/helpers/octo-model-config\.sh',
            lambda _m: f'"{runtime_root}/scripts/helpers/octo-model-config.sh"',
            text,
        )
    elif src.name == "octo.md":
        text = require_replace(text, f"{runtime_root}/commands/auto.md", f"{package_root}/commands/octo-auto.md", src.name)
    elif src.name == "octo-multi.md":
        text = require_replace(text, "[TRIGGERS.md](../../docs/TRIGGERS.md)", "[OCTOPUS.md](../portable/OCTOPUS.md)", src.name)
    elif src.name in ("octo-careful.md", "octo-freeze.md", "octo-unfreeze.md", "octo-guard.md"):
        text = insert_after_frontmatter(text, HOOK_FREE_NOTICE)
    elif src.name == "octo-discipline.md":
        text = insert_after_frontmatter(text, DISCIPLINE_NOTICE)
        text = require_replace(text, f"{runtime_root}/.claude/skills/", f"{package_root}/skills/", src.name)
        text = require_replace(
            text,
            "1. Parse the argument: `on`, `off`, or `status`\n",
            "1. Inspect the user's requested action in prose (`on`, `off`, or `status`/empty) and pass only that fixed literal token as `$1` to the block below (never interpolate raw user text into shell syntax).\n",
            src.name,
        )
        for state in ("on", "off"):
            text = require_replace(
                text,
                f'echo "OCTOPUS_DISCIPLINE={state}" > ~/.claude-octopus/config/discipline.conf\n',
                f'echo "OCTOPUS_DISCIPLINE={state}" > ~/.claude-octopus/config/discipline.conf || {{ echo "Could not save discipline mode; it was not changed." >&2; exit 1; }}\n',
                src.name,
            )
            text = require_replace(
                text,
                f'        echo "OCTOPUS_DISCIPLINE={state}" > "$DISCIPLINE_CONF"\n',
                f'        if ! echo "OCTOPUS_DISCIPLINE={state}" > "$DISCIPLINE_CONF"; then\n'
                f'            echo "Could not save discipline mode to $DISCIPLINE_CONF; it was not changed." >&2\n'
                f'            exit 1\n'
                f'        fi\n',
                src.name,
            )
    elif src.name == "octo-schedule.md":
        heading = re.search(r"^### Step 2: Backend Detection[^\n]*\n", text, flags=re.M)
        if heading is None:
            raise SystemExit("ERROR: octo-schedule.md backend selection heading not found")
        text = text[:heading.end()] + "\n" + SCHEDULE_NOTE + text[heading.end():].lstrip("\n")
    if src.name == "octo-setup.md":
        text = require_replace(
            text,
            '_octo_incoming_root="${OCTO_ROOT:-}"\n'
            'OCTO_ROOT="${OCTOPUS_PLUGIN_ROOT:-}"\n'
            '[[ -r "$OCTO_ROOT/scripts/helpers/preflight.sh" ]] || OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-}"\n'
            'if [[ ! -r "$OCTO_ROOT/scripts/helpers/preflight.sh" ]]; then\n'
            '  OCTO_ROOT=""\n'
            '  # A host root without scripts/ (such as a hook-free Droid package) falls through.\n'
            '  for _octo_cand in "$_octo_incoming_root" "${DROID_PLUGIN_ROOT:-}" "${CODEX_PLUGIN_ROOT:-}" "$(_r=; command -v octopus >/dev/null 2>&1 && _r=$(octopus root 2>/dev/null) || _r=; printf %s "$_r")" "${HOME}/.claude-octopus/plugin"; do\n'
            '    if [[ -n "$_octo_cand" ]] && test -r "$_octo_cand/scripts/helpers/preflight.sh"; then\n'
            '      OCTO_ROOT="$_octo_cand"\n'
            '      break\n'
            '    fi\n'
            '  done\n'
            '  [[ -n "$OCTO_ROOT" ]] || OCTO_ROOT="$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path \'*/nyldn-plugins/octo/*/scripts/helpers/preflight.sh\' -exec test -r \'{}\' \\; -print -quit 2>/dev/null | sed \'s#/scripts/helpers/preflight.sh$##\')"\n'
            'fi\n'
            '[[ -r "$OCTO_ROOT/scripts/helpers/preflight.sh" ]] || {',
            '_octo_incoming_root="${OCTO_ROOT:-}"\n'
            'OCTO_ROOT=""\n'
            '# A host root without a complete Factory-capable runtime (such as a hook-free Droid package or an older checkout) falls through.\n'
            'for _octo_cand in "${OCTOPUS_PLUGIN_ROOT:-}" "$_octo_incoming_root" "${CODEX_PLUGIN_ROOT:-}" "$(_r=; command -v octopus >/dev/null 2>&1 && _r=$(OCTOPUS_PLUGIN_ROOT= octopus root 2>/dev/null) || _r=; printf %s "$_r")" "${HOME}/.claude-octopus/plugin"; do\n'
            '  if [[ -n "$_octo_cand" ]] && test -f "$_octo_cand/scripts/orchestrate.sh" && test -x "$_octo_cand/scripts/orchestrate.sh" && test -f "$_octo_cand/scripts/helpers/preflight.sh" && test -r "$_octo_cand/scripts/helpers/preflight.sh" && test -f "$_octo_cand/scripts/helpers/setup-state.py" && test -r "$_octo_cand/scripts/helpers/setup-state.py" && test -f "$_octo_cand/scripts/helpers/readiness-contract.py" && test -r "$_octo_cand/scripts/helpers/readiness-contract.py" && grep -Fq \'"factory"\' "$_octo_cand/scripts/helpers/setup-state.py"; then\n'
            '    OCTO_ROOT="$_octo_cand"\n'
            '    break\n'
            '  fi\n'
            'done\n'
            'if [[ -z "$OCTO_ROOT" ]]; then\n'
            '  OCTO_ROOT="$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path \'*/nyldn-plugins/octo/*/scripts/orchestrate.sh\' -type f 2>/dev/null | while IFS= read -r _f; do _d="${_f%/scripts/orchestrate.sh}"; if test -x "$_f" && test -f "$_d/scripts/helpers/preflight.sh" && test -r "$_d/scripts/helpers/preflight.sh" && test -f "$_d/scripts/helpers/setup-state.py" && test -r "$_d/scripts/helpers/setup-state.py" && test -f "$_d/scripts/helpers/readiness-contract.py" && test -r "$_d/scripts/helpers/readiness-contract.py" && grep -Fq \'"factory"\' "$_d/scripts/helpers/setup-state.py"; then printf %s "$_d"; break; fi; done)"\n'
            'fi\n'
            '[[ -f "$OCTO_ROOT/scripts/orchestrate.sh" && -x "$OCTO_ROOT/scripts/orchestrate.sh" && -f "$OCTO_ROOT/scripts/helpers/preflight.sh" && -r "$OCTO_ROOT/scripts/helpers/preflight.sh" && -f "$OCTO_ROOT/scripts/helpers/setup-state.py" && -r "$OCTO_ROOT/scripts/helpers/setup-state.py" && -f "$OCTO_ROOT/scripts/helpers/readiness-contract.py" && -r "$OCTO_ROOT/scripts/helpers/readiness-contract.py" ]] && grep -Fq \'"factory"\' "$OCTO_ROOT/scripts/helpers/setup-state.py" || {',
            src.name,
        )
        text = text.replace(
            'echo "Octopus installation not found. Reinstall octo@nyldn-plugins, then run /octo-setup again."',
            'echo "Octopus runtime not found. Install Claude Octopus at ~/.claude-octopus/plugin (or set OCTOPUS_PLUGIN_ROOT / put octopus on PATH), then run /octo-setup again."',
        )
        text = text.replace(
            'echo "Octopus installation not found. Reinstall octo@nyldn-plugins, then run /octo:setup again."',
            'echo "Octopus runtime not found. Install Claude Octopus at ~/.claude-octopus/plugin (or set OCTOPUS_PLUGIN_ROOT / put octopus on PATH), then run /octo-setup again."',
        )
        text = require_replace(
            text,
            "> Octopus can now suggest a matching command when a prompt clearly fits. It\n> never runs a provider on its own. Set `OCTOPUS_AUTO_ROUTER_MODE=off` to turn\n> suggestions off.",
            "> Factory Droid uses a hook-free package and does not run automatic prompt-time\n> command suggestions. Invoke `/octo-auto \"<task>\"` or any `/octo-<command>`\n> explicitly when you want Octopus orchestration.",
            src.name,
        )
        text = setup_host_block_re.sub(
            'if ! grep -Fq \'"factory"\' "$SETUP_STATE_HELPER"; then\n'
            '  echo "The Octopus runtime at $OCTO_ROOT does not support Factory Droid setup receipts yet. Update that checkout, then run /octo-setup again." >&2\n'
            '  exit 1\n'
            'fi\n'
            'SETUP_HOST=factory',
            text,
        )
        text = text.replace("in Claude Code", "in Factory Droid")
        text = text.replace("inside Claude Code", "inside Factory Droid")
        text = text.replace("inside\nClaude Code", "inside\nFactory Droid")
    (dest_dir / src.name).write_text(text, encoding="utf-8")
PY
  if grep -REl "$FACTORY_FORBIDDEN_ROOT_RE" "$dest_dir" >&2; then
    log ERROR "Factory commands above still resolve the runtime from CLAUDE_PLUGIN_ROOT"
    exit 1
  fi
}

if $CHECK_MODE; then
  bash "$SCRIPT_DIR/build-codex-skills.sh" --target portable --check
  generate_factory_commands "$COMMANDS_DEST" "$CHECK_ROOT/factory-commands"
  FACTORY_COMMANDS_SRC="$CHECK_ROOT/factory-commands"
else
  bash "$SCRIPT_DIR/build-codex-skills.sh" --target portable
  mkdir -p "$FACTORY_PKG"
  generate_factory_commands "$COMMANDS_DEST" "$FACTORY_PKG/commands"
  FACTORY_COMMANDS_SRC=""
fi

for pair in "skills:$PLUGIN_ROOT/portable-skills" "commands:$FACTORY_COMMANDS_SRC" "droids:$DROIDS_DEST"; do
  dest="$FACTORY_PKG/${pair%%:*}"
  src="${pair#*:}"
  if $CHECK_MODE; then
    if [[ -L "$dest" ]] || ! diff -r "$src" "$dest" >/dev/null 2>&1; then
      log ERROR "CHECK: adapters/factory/${pair%%:*} is out of date; run make sync"
      exit 1
    fi
  elif [[ -n "$src" ]]; then
    rm -rf "$dest"
    cp -R "$src" "$dest"
  fi
done
# The package index and the portable instructions it links must resolve inside
# an installed Factory package, which has no repository root above it.
write_factory_readme() {
  local out="$1" commands_dir="$2" droids_dir="$3" name
  {
    printf '%s\n' \
      '# Claude Octopus for Factory AI Droid' '' \
      'Generated by `scripts/build-factory-skills.sh`; do not edit by hand.' '' \
      'This hook-free package needs a local Octopus runtime checkout. See' \
      '[portable/OCTOPUS.md](portable/OCTOPUS.md) for host-neutral instructions and' \
      '[skills/INDEX.md](skills/INDEX.md) for the packaged skills.' '' '## Commands' ''
    while IFS= read -r name; do
      [[ -n "$name" ]] && printf -- '- [%s](commands/%s)\n' "${name%.md}" "$name"
    done < <(find "$commands_dir" -maxdepth 1 -type f -name '*.md' -exec basename {} \; | LC_ALL=C sort)
    printf '\n%s\n\n' '## Droids'
    while IFS= read -r name; do
      [[ -n "$name" ]] && printf -- '- [%s](droids/%s)\n' "${name%.md}" "$name"
    done < <(find "$droids_dir" -maxdepth 1 -type f -name '*.md' -exec basename {} \; | LC_ALL=C sort)
  } > "$out"
}

if $CHECK_MODE; then
  write_factory_readme "$CHECK_ROOT/factory-README.md" "$FACTORY_COMMANDS_SRC" "$DROIDS_DEST"
  if [[ -L "$FACTORY_PKG/README.md" ]] || ! cmp -s "$CHECK_ROOT/factory-README.md" "$FACTORY_PKG/README.md"; then
    log ERROR "CHECK: adapters/factory/README.md is out of date; run make sync"
    exit 1
  fi
  if [[ -L "$FACTORY_PKG/portable" || -L "$FACTORY_PKG/portable/OCTOPUS.md" ]] || \
     ! cmp -s "$PLUGIN_ROOT/portable/OCTOPUS.md" "$FACTORY_PKG/portable/OCTOPUS.md"; then
    log ERROR "CHECK: adapters/factory/portable/OCTOPUS.md is out of date; run make sync"
    exit 1
  fi
else
  rm -rf "$FACTORY_PKG/portable"
  mkdir -p "$FACTORY_PKG/portable"
  cp "$PLUGIN_ROOT/portable/OCTOPUS.md" "$FACTORY_PKG/portable/OCTOPUS.md"
  write_factory_readme "$FACTORY_PKG/README.md" "$FACTORY_PKG/commands" "$FACTORY_PKG/droids"
fi

if [[ -n "$(find "$FACTORY_PKG" -type l -print -quit)" ]] || \
   [[ -n "$(find "$FACTORY_PKG" \( -name hooks -o -name hooks.json \) -print -quit)" ]]; then
  log ERROR "adapters/factory must contain no symlinks and no hooks/ or hooks.json"
  exit 1
fi
log INFO "Factory plugin package: adapters/factory/{skills,commands,droids,portable,README.md}"
