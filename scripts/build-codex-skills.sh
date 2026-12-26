#!/usr/bin/env bash
# build-codex-skills.sh — Generate native skills/, codex-skills/, and portable-skills/ from .claude/skills/
#
# Transforms Claude Code skill files (.claude/skills/*.md or
# .claude/skills/*/SKILL.md) into Codex CLI (codex-skills/<name>/SKILL.md) or
# host-neutral Agent Skills (portable-skills/<name>/SKILL.md) directories.
#
# Requires Bash and Python 3 for Unicode character validation.
#
# Usage:
#   ./scripts/build-codex-skills.sh [--target codex|portable|all] [--check] [--verbose]
#
# Options:
#   --target    Output target: codex (default: skills/ + codex-skills/),
#               portable (portable-skills/ only), or all (all three trees)
#   --check     Dry-run mode — exits non-zero if generated files would change
#   --verbose   Show per-skill processing details
#
# Codex skill format requirements:
#   - Directory per skill: codex-skills/<name>/SKILL.md
#   - Frontmatter: name (max 64 chars), description (max 1024 chars)
#   - Name charset: a-zA-Z0-9_- (colons added by auto-namespacing)
#   - Invocation: $skill-name (not /skill-name)

set -euo pipefail

# Keep generated metadata byte-stable across CI and contributor locales.
export LC_ALL=C

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
SKILLS_DIR="$PLUGIN_ROOT/.claude/skills"
OUTPUT_DIR="$PLUGIN_ROOT/codex-skills"
NATIVE_OUTPUT_DIR="$PLUGIN_ROOT/skills"
PORTABLE_OUTPUT_DIR="$PLUGIN_ROOT/portable-skills"
TARGET_MODE="codex"
CHECK_MODE=false
VERBOSE=false

# Skills to skip (templates, not directly invocable)
SKIP_PATTERNS="*.tmpl"

# --- Truncate string to max length ---
truncate() {
    local str="$1"
    local max="$2"
    if [[ ${#str} -gt $max ]]; then
        echo "${str:0:$((max - 3))}..."
    else
        echo "$str"
    fi
}

# --- Sanitize name for Codex (a-zA-Z0-9_- only) ---
sanitize_name() {
    local name="$1"
    # Remove characters not in allowed set
    echo "$name" | tr -cd 'a-zA-Z0-9_-'
}

normalize_single_line() {
    printf '%s' "$1" | tr '\n' ' ' | sed -E 's/[[:space:]]+/ /g; s/^ //; s/ $//'
}

yaml_quote() {
    local value
    value="$(normalize_single_line "$1")" || return 1
    value=${value//\\/\\\\}
    value=${value//\"/\\\"}
    printf '"%s"' "$value"
}

display_name() {
    local name="$1"
    name="${name#skill-}"
    name="${name#flow-}"
    name="${name#sys-}"
    name="${name#octopus-}"
    printf '%s\n' "$name" | tr '_-' '  ' | awk '{
        for (i = 1; i <= NF; i++) {
            $i = toupper(substr($i, 1, 1)) substr($i, 2)
        }
        print
    }'
}

ui_short_description() {
    local description="$1"
    local skill_display_name="$2"

    description="$(normalize_single_line "$description")"
    if [[ ${#description} -lt 25 ]]; then
        description="Help with ${skill_display_name} tasks and workflows"
    fi
    if [[ ${#description} -le 64 ]]; then
        printf '%s\n' "$description"
        return 0
    fi

    local limit=61
    local prefix="${description:0:$limit}"
    local next_character="${description:$limit:1}"
    prefix="$(printf '%s' "$prefix" | sed -E 's/[[:space:]]+$//')"

    # If the boundary lands inside a word, remove that partial word. A string
    # with no usable boundary gets a stable complete fallback phrase.
    if [[ -n "$next_character" && "$next_character" != [[:space:]] ]]; then
        if [[ "$prefix" == *" "* ]]; then
            prefix="${prefix% *}"
        else
            prefix="Help with this skill and related workflows"
        fi
    fi
    if [[ ${#prefix} -lt 22 ]]; then
        prefix="Help with this skill and related workflows"
    fi
    printf '%s...\n' "$prefix"
}

codex_concise_description() {
    local description="$1"
    local explicit_short="${2:-}"
    local max_len="${3:-90}"

    CODEX_DESC_RAW="$description" CODEX_SHORT_RAW="$explicit_short" CODEX_DESC_MAX="$max_len" python3 - <<'PY'
import os
import re
import sys

def norm(val: str) -> str:
    return re.sub(r"\s+", " ", val).strip()

max_len = int(os.environ.get("CODEX_DESC_MAX", "90"))
explicit = norm(os.environ.get("CODEX_SHORT_RAW", ""))
text = explicit if explicit else norm(os.environ.get("CODEX_DESC_RAW", ""))

if len(text) <= max_len:
    sys.stdout.write(text)
    raise SystemExit(0)

# Prefer a clean clause or sentence boundary when it keeps meaningful detail.
for sep in (". ", " — ", " - ", "; "):
    idx = text.find(sep)
    while idx != -1:
        next_idx = text.find(sep, idx + len(sep))
        if next_idx != -1 and next_idx <= max_len:
            idx = next_idx
        else:
            break
    if 30 <= idx <= max_len:
        candidate = text[:idx].rstrip(" ,;:-—(")
        if 25 <= len(candidate) <= max_len:
            sys.stdout.write(candidate)
            raise SystemExit(0)

limit = max_len - 3
prefix = text[:limit]
next_char = text[limit:limit + 1]
if next_char and not next_char.isspace():
    if " " in prefix:
        prefix = prefix.rsplit(" ", 1)[0]
prefix = prefix.rstrip(" ,;:-—(")
if not prefix:
    prefix = text[:limit].rstrip()
sys.stdout.write(f"{prefix}...")
PY
}

compat_alias_for() {
    local name="$1"
    case "$name" in
        skill-verification-gate)
            echo "skill-verify"
            ;;
    esac
}

# --- Extract frontmatter field value ---
extract_field() {
    local file="$1"
    local field="$2"
    local in_frontmatter=false
    local in_multiline=false

    while IFS= read -r line; do
        if [[ "$line" == "---" ]]; then
            if $in_frontmatter; then
                break
            else
                in_frontmatter=true
                continue
            fi
        fi
        if $in_frontmatter; then
            # Match "field: value" or "field: \"value\""
            if [[ "$line" =~ ^${field}:\ *(.*) ]]; then
                local val="${BASH_REMATCH[1]}"
                # Strip surrounding quotes
                val="${val#\"}"
                val="${val%\"}"
                val="${val#\'}"
                val="${val%\'}"
                # Check for multiline (pipe or >)
                if [[ "$val" == "|" || "$val" == ">" ]]; then
                    in_multiline=true
                    continue
                fi
                echo "$val"
                return
            fi
            if $in_multiline; then
                if [[ "$line" =~ ^[a-zA-Z] ]]; then
                    # New field started, multiline is over
                    return
                fi
                # Return first non-empty line of multiline
                local trimmed
                trimmed="$(echo "$line" | sed 's/^[[:space:]]*//')"
                if [[ -n "$trimmed" ]]; then
                    echo "$trimmed"
                    return
                fi
            fi
        fi
    done < "$file"
}

# --- Extract body (everything after frontmatter) ---
extract_body() {
    local file="$1"
    local past_frontmatter=false
    local frontmatter_count=0

    while IFS= read -r line; do
        if [[ "$line" == "---" ]]; then
            ((frontmatter_count++)) || true
            if [[ $frontmatter_count -ge 2 ]]; then
                past_frontmatter=true
                continue
            fi
            continue
        fi
        if $past_frontmatter; then
            echo "$line" || return 1
        fi
    done < "$file"
}

list_skill_sources() {
    local dir="$1"

    find "$dir" -maxdepth 1 -type f -name '*.md' -print 2>/dev/null
    find "$dir" -mindepth 2 -maxdepth 2 -type f -name 'SKILL.md' -print 2>/dev/null
}

source_skill_basename() {
    local file="$1"

    if [[ "$(basename "$file")" == "SKILL.md" ]]; then
        basename "$(dirname "$file")"
    else
        basename "$file"
    fi
}

source_has_enforced_execution() {
    local file="$1"
    awk '
        BEGIN { in_frontmatter = 0 }
        /^---$/ {
            if (in_frontmatter) {
                exit
            }
            in_frontmatter = 1
            next
        }
        in_frontmatter && /^execution_mode:[[:space:]]*enforced[[:space:]]*$/ { found = 1 }
        END { exit found ? 0 : 1 }
    ' "$file"
}

body_has_enforcement() {
    local file="$1"
    awk '
        BEGIN {
            frontmatter_count = 0
            in_body = 0
            in_fence = 0
            in_contract = 0
            contract_level = 0
            found = 0
        }
        /^---$/ {
            frontmatter_count++
            if (frontmatter_count >= 2) {
                in_body = 1
            }
            next
        }

        !in_body { next }

        /^[[:space:]]*(```|~~~)/ {
            in_fence = !in_fence
            next
        }
        in_fence { next }

        /^#+[[:space:]]/ &&
            (/Execution Contract/ || /EXECUTION CONTRACT/ || /MANDATORY COMPLIANCE/) {
            match($0, /^#+/)
            in_contract = 1
            contract_level = RLENGTH
            if ($0 ~ /MANDATORY COMPLIANCE|EXECUTION CONTRACT.*MANDATORY|CANNOT SKIP/) {
                found = 1
                exit
            }
            next
        }
        in_contract && /^#+[[:space:]]/ {
            match($0, /^#+/)
            if (RLENGTH <= contract_level) {
                in_contract = 0
            }
        }
        in_contract &&
            /(^|[^[:alnum:]_])(MUST|MANDATORY|PROHIBITED|CANNOT|CANNOT SKIP|DO NOT)([^[:alnum:]_]|$)/ {
            found = 1
            exit
        }
        END { exit found ? 0 : 1 }
    ' "$file"
}

generated_enforcement_block() {
    local host="${1:-Codex}"
    cat <<EOF

## Execution Contract (MANDATORY - CANNOT SKIP)

This generated ${host} skill preserves an enforced workflow contract from the source skill.

**PROHIBITED:**
- Do not summarize, simulate, or skip the referenced workflow command when this skill requires execution.
- Do not claim provider output or validation artifacts exist without checking the actual files or command output.
- Do not continue silently when a required provider, command, or host capability is unavailable; report the unavailable dependency and use a supported fallback.

EOF
}

# Read skill prose from stdin and write host-local resource paths to stdout.
# Bare source-directory mentions remain literal; no files are changed.
adapt_shared_paths_for_codex() {
    # Route delivery continuations and the shared TDD reference to Codex. Keep other
    # .claude/skills source paths intact while routing loaded entries and
    # phase resources to this host's generated tree. Bare inline directory
    # names describe source roots rather than a file to load.
    sed -E \
        -e 's@\.claude/skills/(skill-doc-sync|skill-ship|skill-finish-branch)/SKILL\.md@codex-skills/\1/SKILL.md@g' \
        -e 's@\.claude/skills/skill-tdd([,/])@codex-skills/skill-tdd\1@g' \
        -e 's@(^|[^[:alnum:]_.:/-])skills/([^`]|$)@\1codex-skills/\2@g' \
        -e 's@(\$\{?OCTO_ROOT\}?)/skills/([^`]|$)@\1/codex-skills/\2@g'
}

# Translate only commands with an installed skill equivalent. Keep unknown
# commands, URLs, file paths, and executable examples literal. A chat skill
# invocation is not a shell command or a replacement for a program string.
# Rewrite installed chat-skill references on stdin for Codex and print the result.
# Unknown routes, paths, URLs and executable fenced examples remain literal.
adapt_skill_references_for_codex() {
    awk '
        BEGIN {
            skill["parallel"] = "flow-parallel"
            skill["discover"] = "flow-discover"
            skill["define"] = "flow-define"
            skill["develop"] = "flow-develop"
            skill["deliver"] = "flow-deliver"
            skill["spec"] = "flow-spec"
            skill["quick"] = "octopus-quick"
            skill["research"] = "octopus-research"
            skill["security"] = "octopus-security-audit"
            skill["design-ui-ux"] = "octopus-ui-ux-design"
            skill["setup"] = "sys-configure"
            skill["review"] = "skill-code-review"
            skill["debate"] = "skill-debate"
            skill["docs"] = "skill-doc-delivery"
            skill["deck"] = "skill-deck"
            skill["prd"] = "skill-prd"
            skill["brainstorm"] = "skill-thought-partner"
            skill["km"] = "skill-knowledge-work"
            skill["debug"] = "skill-debug"
            skill["tdd"] = "skill-tdd"
            skill["factory"] = "skill-factory"
            skill["refine"] = "skill-refine"
            skill["resume"] = "skill-resume"
            skill["staged-review"] = "skill-staged-review"
            skill["status"] = "skill-status"
            skill["issues"] = "skill-issues"
            skill["ship"] = "skill-ship"
            skill["rollback"] = "skill-rollback"
            skill["extract"] = "skill-extract"
            skill["council"] = "skill-council"
            skill["multi"] = "skill-parallel-agents"
            skill["skill-doctor"] = "skill-doctor"
        }
        {
            marker = $0
            sub(/^[ \t]*/, "", marker)
            if (marker ~ /^```/ || marker ~ /^~~~/) {
                char = substr(marker, 1, 1)
                run = 0
                while (substr(marker, run + 1, 1) == char) run++
                language = substr(marker, run + 1)
                sub(/[ \t]*$/, "", language)
                if (!fenced) {
                    fenced = 1
                    fence_char = char
                    fence_length = run
                    prose_fence = language == "" || language == "text" || language == "markdown"
                } else if (char == fence_char && run >= fence_length && language == "") {
                    fenced = 0
                }
                print
                next
            }
            if (fenced && !prose_fence) {
                print
                next
            }
            rest = $0
            out = ""
            while (match(rest, /\/octo:[a-z][a-z0-9-]*/)) {
                prefix = substr(rest, 1, RSTART - 1)
                command = substr(rest, RSTART, RLENGTH)
                tail = substr(rest, RSTART + RLENGTH)
                name = substr(command, 7)
                before = substr(prefix, length(prefix), 1)
                after = substr(tail, 1, 1)
                if (name in skill && before !~ /[[:alnum:]_.\/:~-]/ && after !~ /[[:alnum:]_.\/:~-]/) {
                    command = "$" skill[name]
                }
                out = out prefix command
                rest = tail
            }
            print out rest
        }
    '
}

# Adapt narrator/tool references while preserving explicitly labelled native
# call examples, whose argument names must remain valid for their own host.
# Read a skill on stdin and replace its unsupported Claude freeze recipe.
# Preserve later sections and write only Codex-supported guidance to stdout.
adapt_freeze_for_codex() {
    awk '
        /^## Scoped freeze guard$/ {
            print "## Scoped editing in Codex"
            print ""
            print "This repository does not bind its Claude freeze-check hook to Codex."
            print "Do not run the freeze-state recipe or report automatic edit blocking."
            print "Keep edits within the user-approved module and inspect the final diff."
            print "If enforced boundaries are required, stop until the active host provides"
            print "a verified permission boundary for that scope."
            skip = 1
            next
        }
        skip && /^## / { skip = 0 }
        !skip { print }
    '
}

# Read native instructions on stdin and write their Codex host adaptation.
# Preserve native tool-call examples while translating prose and resource paths.
adapt_host_context_for_codex() {
    adapt_shared_paths_for_codex | adapt_skill_references_for_codex | adapt_freeze_for_codex | sed -E \
        -e 's@\$\{CLAUDE_PLUGIN_ROOT\}/scripts/@${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${OCTO_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/@g' \
        -e 's/Bash tool/native shell command tool/g' \
        -e 's/Agent tool/host subagent tool/g' \
        -e 's/Task tool/host subagent tool/g' \
        -e 's/host subagent tool subagents/host subagents/g' \
        -e 's/TodoWrite/task plan tool/g' \
        -e 's/You \(Claude\)/You (the host model)/g' \
        -e 's/Claude Synthesizes/Host Synthesizes/g' \
        -e 's/Claude \(Sonnet\)/current host model/g' \
        -e 's/counting Claude as always available/using only providers returned by readiness checks/g' \
        -e 's@^This skill is an alias for `\$sys-configure`\. When triggered, invoke the setup command directly\.@This skill delegates configuration to `commands/setup.md`. Read and follow that workflow; do not invoke this skill recursively.@' \
        -e 's@^\*\*Action:\*\* Run `\$sys-configure`.*@**Action:** Read `${OCTO_ROOT:?}/commands/setup.md` and follow the interactive setup wizard for the requested configuration:@' \
        -e 's/if \[\[ -n "\$\{PLAN_MODE_ACTIVE\}" \]\] \|\| claude-code plan status 2>\/dev\/null \| grep -q "active"; then/if [[ -n "${PLAN_MODE_ACTIVE:-}" ]]; then/g'
}

adapt_body_for_codex() {
    local file="$1"
    if source_has_enforced_execution "$file" && ! body_has_enforcement "$file"; then
        generated_enforcement_block || return 1
    fi

    extract_body "$file" | adapt_host_context_for_codex | sed -E \
        -e 's/codex exec --skip-git-repo-check --full-auto/codex exec --skip-git-repo-check/g' \
        -e 's/codex exec --full-auto/codex exec --skip-git-repo-check/g' \
        -e 's/, or deprecated `--full-auto`//g' \
        -e 's/ or deprecated `--full-auto`//g' \
        -e 's/`--full-auto`/`--skip-git-repo-check`/g' \
        -e 's/Do NOT pipe stdin to codex — pass prompt as positional argument after flags/Prefer stdin-based prompt delivery for long prompts; use scripts\/lib\/dispatch.sh when possible/g' \
        -e 's/Core four always participate:/Core participants must be selected from actual available providers:/g' \
        -e 's/🟠 Sonnet 5: Available ✓ \(via host subagent tool — no extra cost\)/🟠 Sonnet 5: available only when this Codex session exposes a compatible host subagent tool/g' \
        -e 's/🟠 Sonnet 5 - Pragmatic implementer perspective/🟠 Sonnet 5 - Pragmatic implementer perspective if host subagents are available/g' \
        -e 's/Claude \(Opus\)/current host model/g' \
        -e 's/Claude\/Opus/current host model/g' \
        -e 's/You are Claude \(Opus\)/You are the current host model/g' \
        -e 's/launch Sonnet as an independent analyst via host subagent tool/use a Sonnet-style implementer perspective only when a compatible host subagent tool is available/g' \
        -e 's/Launch Sonnet/Launch optional host subagent/g'
}

# --- Portable host adaptation helpers ---
adapt_shared_paths_for_portable() {
    local blocks_rel="${1:-../blocks/}"
    sed -E \
        -e 's@\.claude/skills/(skill-doc-sync|skill-ship|skill-finish-branch)/SKILL\.md@portable-skills/\1/SKILL.md@g' \
        -e 's@\.claude/skills/skill-tdd([,/])@portable-skills/skill-tdd\1@g' \
        -e "s@(^|[^[:alnum:]_.:/-])skills/blocks/@\\1${blocks_rel}@g" \
        -e 's@(^|[^[:alnum:]_.:/-])skills/([^`]|$)@\1portable-skills/\2@g' \
        -e 's@(\$\{?OCTO_ROOT\}?)/skills/([^`]|$)@\1/portable-skills/\2@g'
}

adapt_skill_references_for_portable() {
    awk '
        BEGIN {
            skill["parallel"] = "flow-parallel"
            skill["discover"] = "flow-discover"
            skill["define"] = "flow-define"
            skill["develop"] = "flow-develop"
            skill["deliver"] = "flow-deliver"
            skill["spec"] = "flow-spec"
            skill["quick"] = "octopus-quick"
            skill["research"] = "octopus-research"
            skill["security"] = "octopus-security-audit"
            skill["design-ui-ux"] = "octopus-ui-ux-design"
            skill["setup"] = "sys-configure"
            skill["review"] = "skill-code-review"
            skill["debate"] = "skill-debate"
            skill["docs"] = "skill-doc-delivery"
            skill["deck"] = "skill-deck"
            skill["prd"] = "skill-prd"
            skill["brainstorm"] = "skill-thought-partner"
            skill["km"] = "skill-knowledge-work"
            skill["debug"] = "skill-debug"
            skill["tdd"] = "skill-tdd"
            skill["factory"] = "skill-factory"
            skill["refine"] = "skill-refine"
            skill["resume"] = "skill-resume"
            skill["staged-review"] = "skill-staged-review"
            skill["status"] = "skill-status"
            skill["issues"] = "skill-issues"
            skill["ship"] = "skill-ship"
            skill["rollback"] = "skill-rollback"
            skill["extract"] = "skill-extract"
            skill["council"] = "skill-council"
            skill["multi"] = "skill-parallel-agents"
            skill["skill-doctor"] = "skill-doctor"
        }
        {
            marker = $0
            sub(/^[ \t]*/, "", marker)
            if (marker ~ /^```/ || marker ~ /^~~~/) {
                char = substr(marker, 1, 1)
                run = 0
                while (substr(marker, run + 1, 1) == char) run++
                language = substr(marker, run + 1)
                sub(/[ \t]*$/, "", language)
                if (!fenced) {
                    fenced = 1
                    fence_char = char
                    fence_length = run
                    prose_fence = language == "" || language == "text" || language == "markdown"
                } else if (char == fence_char && run >= fence_length && language == "") {
                    fenced = 0
                }
                print
                next
            }
            if (fenced && !prose_fence) {
                print
                next
            }
            rest = $0
            out = ""
            while (match(rest, /\/octo:[a-z][a-z0-9-]*/)) {
                prefix = substr(rest, 1, RSTART - 1)
                command = substr(rest, RSTART, RLENGTH)
                tail = substr(rest, RSTART + RLENGTH)
                name = substr(command, 7)
                before = substr(prefix, length(prefix), 1)
                after = substr(tail, 1, 1)
                if (name in skill && before !~ /[[:alnum:]_.\/:~-]/ && after !~ /[[:alnum:]_.\/:~-]/) {
                    command = skill[name]
                }
                out = out prefix command
                rest = tail
            }
            print out rest
        }
    '
}

adapt_freeze_for_portable() {
    awk '
        /^## Scoped freeze guard$/ {
            print "## Scoped editing in portable hosts"
            print ""
            print "This portable skill does not bind Claude Code'\''s freeze-check hook."
            print "Do not run the freeze-state recipe or report automatic edit blocking."
            print "Keep edits within the user-approved module and inspect the final diff."
            print "If enforced boundaries are required, stop until the active host provides"
            print "a verified permission boundary for that scope."
            skip = 1
            next
        }
        skip && /^## / { skip = 0 }
        !skip { print }
    '
}

adapt_host_context_for_portable() {
    local blocks_rel="${1:-../blocks/}"
    adapt_shared_paths_for_portable "$blocks_rel" | adapt_skill_references_for_portable | adapt_freeze_for_portable | sed -E \
        -e 's@\$\{CLAUDE_PLUGIN_ROOT:-\$\{CODEX_PLUGIN_ROOT:-\$\{HOME\}/\.claude-octopus/plugin\}\}@${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}@g' \
        -e 's@\$\{CLAUDE_PLUGIN_ROOT:-(\$HOME|\$\{HOME\})/\.claude-octopus/plugin\}@${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}@g' \
        -e 's@\$\{CLAUDE_PLUGIN_ROOT\}/scripts/@${OCTO_ROOT:-${HOME}/.claude-octopus/plugin}/scripts/@g' \
        -e 's@`\$\{OCTO_ROOT:-\$\{HOME\}/\.claude-octopus/plugin\}/scripts/helpers/check-versions\.sh`@`bash "${OCTO_ROOT:-${HOME}/.claude-octopus/plugin}/scripts/helpers/check-versions.sh"`@g' \
        -e 's@blocks/codex-host-adapter\.md@blocks/portable-host-adapter.md@g' \
        -e 's@feature-dev:code-reviewer@octo-code-reviewer@g' \
        -e 's@`\$skill-doctor`@`skill-doctor`@g' \
        -e 's@^## First use in Codex$@## First use@' \
        -e 's/Bash tool/host shell tool/g' \
        -e 's/Agent tool/host subagent tool/g' \
        -e 's/Task tool/host subagent tool/g' \
        -e 's/host subagent tool subagents/host subagents/g' \
        -e 's/TodoWrite/task plan tool/g' \
        -e 's/You \(Claude\)/You (the host model)/g' \
        -e 's/Claude Synthesizes/Host Synthesizes/g' \
        -e 's/Claude \(Sonnet\)/current host model/g' \
        -e 's/counting Claude as always available/using only providers returned by readiness checks/g' \
        -e 's@^This skill is an alias for `sys-configure`\. When triggered, invoke the setup command directly\.@This skill delegates configuration to `${DROID_PLUGIN_ROOT}/commands/octo-setup.md` when running in Factory Droid, or `commands/setup.md` otherwise. Read and follow that workflow; do not invoke this skill recursively.@' \
        -e 's@^\*\*Action:\*\* Run `sys-configure`.*@**Action:** Ensure the verified `OCTO_ROOT` contains `scripts/helpers/setup-state.py` and `scripts/helpers/readiness-contract.py`. When `DROID_PLUGIN_ROOT` is set, check Factory receipt support only in `scripts/helpers/setup-state.py` while selecting each candidate, and skip a candidate that lacks it. Then export `OCTOPUS_PLUGIN_ROOT="${OCTO_ROOT:?}"`, then if `DROID_PLUGIN_ROOT` is set, read `${DROID_PLUGIN_ROOT}/commands/octo-setup.md`; otherwise read `${OCTO_ROOT}/commands/setup.md`, and follow the interactive setup wizard for the requested configuration:@' \
        -e 's@`\$\{OCTO_ROOT:-\$\{CLAUDE_PLUGIN_ROOT:-\$\{CODEX_PLUGIN_ROOT:-\$\{HOME\}/\.claude-octopus/plugin\}\}\}/commands/setup\.md`@the selected setup command (`${DROID_PLUGIN_ROOT}/commands/octo-setup.md` when `DROID_PLUGIN_ROOT` is set, otherwise `${OCTO_ROOT}/commands/setup.md`)@g' \
        -e 's@WORKFLOW_STATE_FILE="\$\(octopus state-path\)"@WORKFLOW_STATE_FILE="$("${OCTO_ROOT}/bin/octopus" state-path)"@g' \
        -e 's/if \[\[ -n "\$\{PLAN_MODE_ACTIVE\}" \]\] \|\| claude-code plan status 2>\/dev\/null \| grep -q "active"; then/if [[ -n "${PLAN_MODE_ACTIVE:-}" ]]; then/g'
}

adapt_body_for_portable() {
    local file="$1"
    local blocks_rel="${2:-../blocks/}"
    if source_has_enforced_execution "$file" && ! body_has_enforcement "$file"; then
        generated_enforcement_block "portable" || return 1
    fi

    extract_body "$file" | adapt_host_context_for_portable "$blocks_rel" | sed -E \
        -e 's/codex exec --skip-git-repo-check --full-auto/codex exec --skip-git-repo-check/g' \
        -e 's/codex exec --full-auto/codex exec --skip-git-repo-check/g' \
        -e 's/, or deprecated `--full-auto`//g' \
        -e 's/ or deprecated `--full-auto`//g' \
        -e 's/`--full-auto`/`--skip-git-repo-check`/g' \
        -e 's/Do NOT pipe stdin to codex — pass prompt as positional argument after flags/Prefer stdin-based prompt delivery for long prompts; use scripts\/lib\/dispatch.sh when possible/g' \
        -e 's/Core four always participate:/Core participants must be selected from actual available providers:/g' \
        -e 's/🟠 Sonnet 5: Available ✓ \(via host subagent tool — no extra cost\)/🟠 Sonnet 5: available only when the active host session exposes a compatible subagent tool/g' \
        -e 's/🟠 Sonnet 5 - Pragmatic implementer perspective/🟠 Sonnet 5 - Pragmatic implementer perspective if host subagents are available/g' \
        -e 's/Claude \(Opus\)/current host model/g' \
        -e 's/Claude\/Opus/current host model/g' \
        -e 's/You are Claude \(Opus\)/You are the current host model/g' \
        -e 's/launch Sonnet as an independent analyst via host subagent tool/use a pragmatic implementer perspective only when a compatible host subagent tool is available/g' \
        -e 's/Launch Sonnet/Launch optional host subagent/g'
}

portable_host_preamble() {
    local skill_id="${1:-}"
    local blocks_rel="${2:-../blocks/}"
    local pkg_rel="${3:-../../}"
    cat <<PREAMBLE || return 1

> **Host: Portable Agent Skill** — Follow \`${pkg_rel}portable/OCTOPUS.md\` (package root \`portable/OCTOPUS.md\`) and \`${blocks_rel}portable-host-adapter.md\` for full runtime root discovery, host tool mappings, and hook-free safety rules.
> Resolve and \`export OCTO_ROOT\` to a verified Octopus runtime containing executable \`scripts/orchestrate.sh\` and required helpers (such as \`scripts/helpers/check-providers.sh\`) before calling any \`\${OCTO_ROOT}\` path; do not infer the root from the project directory or claim unavailable providers/checks ran.

PREAMBLE
    if [[ -n "$skill_id" ]]; then
        printf '> Portable skill identifier: `%s`. Code-fenced Claude command examples are reference text, not literal host shell commands.\n\n' "$skill_id" || return 1
    fi
}

write_portable_index() {
    local target_dir="$1"
    local index_file="$target_dir/INDEX.md"
    local rel_path skill_label
    {
        cat <<'EOF'
# Portable Skills Index

Generated index of host-neutral Claude Octopus Agent Skills under `portable-skills/`.
See [portable/OCTOPUS.md](../portable/OCTOPUS.md) for CLI entrypoints and
[blocks/portable-host-adapter.md](blocks/portable-host-adapter.md) for host tool mapping.

## Skills

EOF
        while IFS= read -r rel_path; do
            [[ -n "$rel_path" ]] || continue
            skill_label="${rel_path%/SKILL.md}"
            printf -- '- [%s](%s)\n' "$skill_label" "$rel_path"
        done < <(CDPATH='' cd "$target_dir" && find . -type f -name 'SKILL.md' | sed 's|^\./||' | LC_ALL=C sort)

        cat <<'EOF'

## Shared Blocks and References

EOF
        while IFS= read -r rel_path; do
            [[ -n "$rel_path" ]] || continue
            case "$rel_path" in
                INDEX.md|*/SKILL.md|SKILL.md) continue ;;
            esac
            printf -- '- [%s](%s)\n' "$rel_path" "$rel_path"
        done < <(CDPATH='' cd "$target_dir" && find . -type f -name '*.md' | sed 's|^\./||' | LC_ALL=C sort)
    } > "$index_file"
}

write_portable_adapter_block() {
    local target_dir="$1"
    mkdir -p "$target_dir/blocks"
    cat > "$target_dir/blocks/portable-host-adapter.md" <<'EOF'
# Portable Host Adapter

Claude Octopus portable skills are generated from the canonical source skills for Agent Skills compatible hosts without bundled hooks.

When a generated skill references a host tool, use the active host equivalent:

| Skill wording | Portable host equivalent |
| --- | --- |
| host shell tool | use the active host's shell command execution tool |
| host subagent tool | use the active host's delegation/subagent tool only when available and authorized |
| task plan tool | use the active host's task list or planning tool when present |
| `AskUserQuestion` | use the active host's user-question tool, or ask in conversation and wait for the answer |
| `TaskCreate`, `TaskUpdate`, `background_task`, `SendMessage` | use only session-exposed planning or delegation tools with their documented arguments |
| `WebFetch`, `Read`, `read_file` | use an exposed fetch or local file reader; report inputs that could not be read |
| `EnterPlanMode` and `/security-review` | Claude-only examples; use a verified host equivalent or report that the action is unavailable |
| `/octo:*` command examples | invoke the installed portable skill or run `"${OCTO_ROOT}/scripts/orchestrate.sh"` directly |

Provider and model availability must be checked at runtime. If `OCTO_ALLOWED_PROVIDERS` is set, treat providers outside that list as unavailable even when installed. If a skill names a provider that is missing or disallowed in the current session, mark it unavailable and continue only with available providers.

Portable hosts do not run Claude Code `PostToolUse` hooks; invoke explicit CLI checks (for example `"${OCTO_ROOT}/scripts/orchestrate.sh"` or `bash "${OCTO_ROOT}/scripts/security-audit.sh"`) directly instead of assuming automatic hook gates. On hosts without a background subagent tool, execute required verification steps sequentially in the current session and report any check that could not run.

## Runtime Root Discovery

Before the first helper call or read under `${OCTO_ROOT}`, check candidates in order and pick the first directory whose `scripts/orchestrate.sh` is an executable regular file, whose `.claude-plugin/plugin.json` declares `"name": "octo"`, and that contains every helper script, library, template, reference doc, or vendored asset required by the skill:

1. `OCTOPUS_PLUGIN_ROOT`, then an existing `OCTO_ROOT`, then `CLAUDE_PLUGIN_ROOT`
2. This loaded skill's ancestor directory containing `config/adapters.json`
3. `CODEX_PLUGIN_ROOT`
4. Output of `octopus root` (only when `octopus` is on `PATH` and exits 0)
5. `~/.claude-octopus/plugin`, then Claude Code's plugin cache (`nyldn-plugins/octo/<version>`)

Canonicalize the verified directory to an absolute path, `export OCTO_ROOT` for each shell invocation, and stop with remediation instructions if no candidate satisfies all required files. Never infer the root from the user's project directory, and attribute commits only to actual contributors.
EOF
}

copy_skill_references() {
    local source_file="$1"
    local dest_dir="$2"
    local host="$3"
    local blocks_rel="${4:-../../blocks/}"
    local src_refs
    src_refs="$(dirname "$source_file")/references"
    [[ -d "$src_refs" ]] || return 0

    local ref_file rel_ref out_file
    while IFS= read -r ref_file; do
        [[ -f "$ref_file" ]] || continue
        rel_ref="${ref_file#"$src_refs/"}"
        out_file="$dest_dir/references/$rel_ref"
        mkdir -p "$(dirname "$out_file")" || return 1
        if [[ "$host" == "codex" && "$ref_file" == *.md ]]; then
            adapt_host_context_for_codex < "$ref_file" > "$out_file" || return 1
        elif [[ "$host" == "portable" && "$ref_file" == *.md ]]; then
            adapt_host_context_for_portable "$blocks_rel" < "$ref_file" > "$out_file" || return 1
        else
            cp "$ref_file" "$out_file" || return 1
        fi
    done < <(find "$src_refs" -type f | LC_ALL=C sort)
}

write_portable_skill() {
    local file="$1"
    local skill_dir="$2"
    local skill_name="$3"
    local skill_desc="$4"
    local blocks_rel="${5:-../blocks/}"
    local pkg_rel="${6:-../../}"
    local disable_model quoted_desc
    disable_model="$(extract_field "$file" "disable-model-invocation")" || return 1
    quoted_desc="$(yaml_quote "$skill_desc")" || return 1
    mkdir -p "$skill_dir" || return 1

    {
        printf '%s\n' '---' "name: $skill_name" || return 1
        printf 'description: %s\n' "$quoted_desc" || return 1
        if [[ -n "$disable_model" ]]; then
            printf 'disable-model-invocation: %s\n' "$disable_model" || return 1
        fi
        printf '%s\n' '---' || return 1
        portable_host_preamble "$skill_name" "$blocks_rel" "$pkg_rel" || return 1
        adapt_body_for_portable "$file" "$blocks_rel" || return 1
    } > "$skill_dir/SKILL.md" || return 1
    copy_skill_references "$file" "$skill_dir" portable "../${blocks_rel}" || return 1
}

# --- Host adaptation preamble ---
host_preamble() {
    cat <<'PREAMBLE' || return 1

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

PREAMBLE
    if [[ -n "${1:-}" ]]; then
        printf '> Invoke this entry as `$%s` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.\n\n' "$1" || return 1
    fi
}

write_codex_adapter_block() {
    local target_dir="$1"
    mkdir -p "$target_dir/blocks"
    cat > "$target_dir/blocks/codex-host-adapter.md" <<'EOF'
# Codex Host Adapter

Claude Octopus skills are authored from the Claude Code source surface and then adapted for Codex.

When a generated skill references a host tool, use the active Codex equivalent:

| Skill wording | Codex equivalent |
| --- | --- |
| native shell command tool | use the available Codex shell execution tool |
| host subagent tool | use `spawn_agent`, `wait_agent`, and `close_agent` only when those tools are available and the user has authorized delegation |
| task plan tool | use Codex task planning/status tools when present |
| `AskUserQuestion` | use the active host question tool, or ask in the conversation and wait for the answer |
| `TaskCreate`, `TaskUpdate`, `background_task`, `SendMessage` | use only session-exposed planning/delegation tools with their own arguments; Claude examples are prompt templates, not Codex calls |
| `WebFetch`, `Read`, `read_file` | use an exposed fetch/document tool or an available local reader; do not invent a tool or its arguments, and report inputs that could not be read |
| `EnterPlanMode` and `/security-review` | Claude-only examples; use a session-exposed equivalent only if its availability is verified, otherwise report that this host action is unavailable |
| Claude-native call examples such as `Agent(run_in_background: true)` | translate the call to the available host tool and its documented arguments; never invent a Codex argument with the same spelling |
| `/octo:*` command examples | use the installed skill name or run `scripts/orchestrate.sh` directly |

Provider and model availability must be checked at runtime. If `OCTO_ALLOWED_PROVIDERS` is set, treat providers outside that list as unavailable even when installed. If a skill names a provider that is missing or disallowed in the current Codex session, mark it unavailable and continue only with available providers.
EOF
}

write_skill() {
    local file="$1"
    local skill_dir="$2"
    local codex_name="$3"
    local codex_desc="$4"
    local codex_display_name="${5:-}"
    local codex_short_desc="${6:-}"
    local disable_model short_length codex_meta_short quoted_desc quoted_meta_short quoted_display quoted_short
    disable_model="$(extract_field "$file" "disable-model-invocation")" || return 1

    local explicit_short_desc="$codex_short_desc"
    if [[ -z "$codex_display_name" ]]; then
        codex_display_name="$(display_name "$codex_name")" || return 1
    fi
    if [[ -z "$codex_short_desc" ]]; then
        codex_short_desc="$(ui_short_description "$codex_desc" "$codex_display_name")" || return 1
    fi

    codex_short_desc="$(normalize_single_line "$codex_short_desc")" || return 1
    # Match the manifest validator's Unicode character count under every locale.
    short_length="$(printf '%s' "$codex_short_desc" | python3 -c 'import sys; print(len(sys.stdin.buffer.read().decode("utf-8")))')" || return 1
    if [[ "$short_length" -lt 25 || "$short_length" -gt 64 ]]; then
        printf 'Invalid Codex short description for %s: expected 25-64 characters\n' "$codex_name" >&2
        return 1
    fi

    codex_desc="$(normalize_single_line "$codex_desc")" || return 1
    codex_desc="$(truncate "$codex_desc" 1024)" || return 1
    codex_meta_short="$(codex_concise_description "$codex_desc" "$explicit_short_desc" 90)" || return 1
    quoted_desc="$(yaml_quote "$codex_desc")" || return 1
    quoted_meta_short="$(yaml_quote "$codex_meta_short")" || return 1
    quoted_display="$(yaml_quote "$codex_display_name")" || return 1
    quoted_short="$(yaml_quote "$codex_short_desc")" || return 1
    mkdir -p "$skill_dir" || return 1

    {
        printf '%s\n' '---' "name: $codex_name" || return 1
        printf 'description: %s\n' "$quoted_desc" || return 1
        printf 'metadata:\n  short-description: %s\n' "$quoted_meta_short" || return 1
        if [[ -n "$disable_model" ]]; then
            printf 'disable-model-invocation: %s\n' "$disable_model" || return 1
        fi
        printf '%s\n' '---' || return 1
        host_preamble "$codex_name" || return 1
        adapt_body_for_codex "$file" || return 1
    } > "$skill_dir/SKILL.md" || return 1
    copy_skill_references "$file" "$skill_dir" codex || return 1

    mkdir -p "$skill_dir/agents" || return 1
    {
        printf '%s\n' 'interface:' || return 1
        printf '  display_name: %s\n' "$quoted_display" || return 1
        printf '  short_description: %s\n' "$quoted_short" || return 1
        if [[ "$disable_model" == true ]]; then
            printf 'policy:\n  allow_implicit_invocation: false\n' || return 1
        fi
    } > "$skill_dir/agents/openai.yaml" || return 1
}

# Directories under skills/ that are hand-maintained rather than generated.
# Everything else is wiped and rebuilt from .claude/skills/, so anything listed
# here MUST be excluded or a plain regeneration silently deletes it.
#
#   blocks               shared prose fragments, no per-skill source
#   octopus-starter-pack a bundle of four sub-skills with no .claude/skills
#                        counterpart, registered in plugin.json
#   skill-council        has never had a source (no delete recorded in git
#                        history); generating without this exclusion removes it
#   skill-refine and flow-discover are canonical root skills with phase resources
PRESERVED_SKILL_DIRS=(blocks octopus-starter-pack skill-council skill-refine flow-discover)

_preserve_find_args() {
    local d
    for d in "${PRESERVED_SKILL_DIRS[@]}"; do
        printf '%s\n' "!" "-name" "$d"
    done
}

# Portable skill-refine: validate each candidate by its judge adapter so a
# scriptless host root or skill ancestor cannot replace a working runtime.
portable_rewrite_refine_root() {
    local file="$1"
    [[ -f "$file" ]] || return 0
    python3 - "$file" <<'PY' || return 1
import pathlib
import re
import sys

path = pathlib.Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
block = r"""```bash
_octo_refine_canon() {
  local d="${1:-}"
  [[ -n "$d" && -d "$d" ]] && (unset CDPATH; cd -P -- "$d" 2>/dev/null && pwd -P)
}
_octo_refine_manifest_ok() {
  local m="$1/.claude-plugin/plugin.json"
  [[ -f "$m" && -r "$m" ]] || return 1
  if command -v jq >/dev/null 2>&1; then
    jq -se 'length == 1 and (.[0] | type == "object" and .name == "octo")' "$m" >/dev/null 2>&1
  elif command -v python3 >/dev/null 2>&1; then
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1],encoding="utf-8")); sys.exit(0 if isinstance(d,dict) and d.get("name")=="octo" else 1)' "$m" >/dev/null 2>&1
  else
    return 1
  fi
}
_octo_refine_root_ok() {
  local d="${1:-}" c
  [[ -n "$d" && -f "$d/scripts/orchestrate.sh" && -x "$d/scripts/orchestrate.sh" && \
     -f "$d/scripts/state-manager.sh" && -x "$d/scripts/state-manager.sh" && \
     -f "$d/scripts/helpers/codex-run.sh" && -x "$d/scripts/helpers/codex-run.sh" && \
     -f "$d/scripts/refinement-judge.sh" && -x "$d/scripts/refinement-judge.sh" ]] || return 1
  _octo_refine_manifest_ok "$d" || return 1
  for c in scripts/state-manager.sh scripts/refinement-pair.py scripts/refinement-score.py scripts/refinement-run.py \
    scripts/helpers/preflight.sh scripts/helpers/ollama-pull-guard.lib.sh scripts/helpers/refinement-admission.sh \
    scripts/helpers/refinement-input-boundary.py scripts/helpers/refinement-codex-policy.py \
    scripts/lib/json-contract.sh scripts/lib/dispatch.sh \
    scripts/lib/preflight.sh scripts/lib/provider-policy.sh \
    scripts/lib/provider-registry.sh scripts/lib/atlascloud.sh \
    scripts/lib/cheaperinference.sh scripts/lib/uberllm.sh \
    scripts/lib/trustedrouter.sh \
    scripts/lib/api-route.sh scripts/lib/litellm.sh \
    scripts/lib/claude-native.sh scripts/lib/models.sh \
    scripts/lib/provider-versions.sh scripts/lib/command-argv.sh \
    scripts/lib/bounded-probe.sh scripts/lib/host-runtime.sh \
    scripts/metrics-tracker.sh scripts/provider-router.sh \
    scripts/agent-teams-bridge.sh scripts/async-tmux-features.sh \
    scripts/lib/state-root.sh scripts/lib/lifecycle.sh scripts/lib/providers.sh \
    scripts/lib/install-root.sh scripts/lib/plugin-root.sh scripts/lib/hook-activation.sh \
    scripts/lib/workflows.sh scripts/lib/model-resolver.sh scripts/lib/cursor-agent.sh \
    scripts/lib/agent-spec.sh scripts/lib/cost.sh scripts/lib/heartbeat.sh \
    scripts/lib/keenable.sh scripts/lib/kimi-model-name.sh scripts/lib/pid-ledger.sh \
    scripts/lib/provider-allowlist.sh scripts/lib/provider-failure.sh scripts/lib/result-file.sh \
    scripts/lib/run-contract.sh scripts/lib/secure.sh scripts/lib/usage-help.sh \
    scripts/lib/utils.sh scripts/lib/feature-scheduler.sh scripts/lib/feature-tasks.sh \
    docs/REFINEMENT.md config/refinement-rubrics.md portable-skills/skill-refine/SKILL.md \
    portable-skills/skill-refine/references/phase-2.md \
    portable-skills/skill-refine/references/phase-3.md \
    portable-skills/skill-refine/references/phase-4.md \
    portable-skills/skill-refine/references/phase-5.md; do
    [[ -f "$d/$c" && -r "$d/$c" ]] || return 1
  done
}
OCTO_ROOT_PICK=""
for cand in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "${CLAUDE_PLUGIN_ROOT:-}"; do
  if _abs="$(_octo_refine_canon "$cand")" && _octo_refine_root_ok "$_abs"; then OCTO_ROOT_PICK="$_abs"; break; fi
done
if [[ -z "$OCTO_ROOT_PICK" && "${OCTO_SKILL_FILE:-}" == /* && -f "${OCTO_SKILL_FILE:-}" ]]; then
  if cand="$(_octo_refine_canon "$(dirname -- "$OCTO_SKILL_FILE")")"; then
    while [[ "$cand" != / ]] && ! { [[ -f "$cand/config/adapters.json" && -r "$cand/config/adapters.json" ]] && _octo_refine_root_ok "$cand"; }; do cand="$(dirname -- "$cand")"; done
    if [[ -f "$cand/config/adapters.json" && -r "$cand/config/adapters.json" ]] && _octo_refine_root_ok "$cand"; then OCTO_ROOT_PICK="$cand"; fi
  fi
fi
cand="${CODEX_PLUGIN_ROOT:-}"
if [[ -z "$OCTO_ROOT_PICK" ]] && _abs="$(_octo_refine_canon "$cand")" && _octo_refine_root_ok "$_abs"; then
  OCTO_ROOT_PICK="$_abs"
fi
if [[ -z "$OCTO_ROOT_PICK" ]] && command -v octopus >/dev/null 2>&1; then
  if cand="$(OCTOPUS_PLUGIN_ROOT= octopus root 2>/dev/null)" && _abs="$(_octo_refine_canon "$cand")" && _octo_refine_root_ok "$_abs"; then OCTO_ROOT_PICK="$_abs"; fi
fi
if [[ -z "$OCTO_ROOT_PICK" ]] && _abs="$(_octo_refine_canon "${HOME:-/dev/null}/.claude-octopus/plugin")" && _octo_refine_root_ok "$_abs"; then
  OCTO_ROOT_PICK="$_abs"
fi
if [[ -z "$OCTO_ROOT_PICK" ]]; then
  for _cache in "${HOME:-/dev/null}/.claude/plugins/cache" "${HOME:-/dev/null}/Library/Application Support/Claude" "${XDG_DATA_HOME:-${HOME:-/dev/null}/.local/share}/Claude" "${LOCALAPPDATA:-/dev/null}/Claude"; do
    [[ -d "$_cache" ]] || continue
    while IFS= read -r _f; do
      _d="${_f%/scripts/refinement-judge.sh}"
      if _abs="$(_octo_refine_canon "$_d")" && _octo_refine_root_ok "$_abs"; then OCTO_ROOT_PICK="$_abs"; break 2; fi
    done < <(find "$_cache" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/refinement-judge.sh" -type f 2>/dev/null || true)
  done
fi
OCTO_ROOT="$OCTO_ROOT_PICK"
[[ -n "$OCTO_ROOT" && -d "$OCTO_ROOT" ]] || {
  printf '%s\n' 'Cannot resolve this installed Octopus skill' >&2
  exit 1
}
"""
pattern = re.compile(r"```bash\nOCTO_ROOT=\"\$\{CLAUDE_PLUGIN_ROOT:-.*?\n\[\[ -n \"\$OCTO_ROOT\" && -d \"\$OCTO_ROOT\" \]\] \|\| \{\n  printf '%s\\n' 'Cannot resolve this installed Octopus skill' >&2\n  exit 1\n\}\n", re.S)
text, count = pattern.subn(lambda _m: block, text)
if count != 1:
    print(f"ERROR: skill-refine root block not found in {path}", file=sys.stderr)
    raise SystemExit(1)
path.write_text(text, encoding="utf-8")
PY
}

# Portable flow-discover: validate runtime root in documented preamble order so
# a scriptless adapter package (such as Factory CLAUDE_PLUGIN_ROOT) cannot
# replace a verified Octopus runtime.
portable_rewrite_discover_root() {
    local file="$1"
    [[ -f "$file" ]] || return 0
    python3 - "$file" "$PLUGIN_ROOT" <<'PY' || return 1
import pathlib
import re
import sys

path = pathlib.Path(sys.argv[1])
repo_root = pathlib.Path(sys.argv[2])
text = path.read_text(encoding="utf-8")
if not (repo_root / "scripts" / "orchestrate.sh").is_file() and 'OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-' not in text:
    raise SystemExit(0)
block = r"""```bash
_octo_discover_canon() {
  local d="${1:-}"
  [[ -n "$d" && -d "$d" ]] && (unset CDPATH; cd -P -- "$d" 2>/dev/null && pwd -P)
}
_octo_discover_manifest_ok() {
  local m="$1/.claude-plugin/plugin.json"
  [[ -f "$m" && -r "$m" ]] || return 1
  if command -v jq >/dev/null 2>&1; then
    jq -se 'length == 1 and (.[0] | type == "object" and .name == "octo")' "$m" >/dev/null 2>&1
  elif command -v python3 >/dev/null 2>&1; then
    python3 -I -c 'import json,sys; d=json.load(open(sys.argv[1],encoding="utf-8")); sys.exit(0 if isinstance(d,dict) and d.get("name")=="octo" else 1)' "$m" >/dev/null 2>&1
  else
    return 1
  fi
}
_octo_discover_root_ok() {
  local d="${1:-}" c
  [[ -n "$d" && -f "$d/scripts/orchestrate.sh" && -x "$d/scripts/orchestrate.sh" && \
     -f "$d/scripts/state-manager.sh" && -x "$d/scripts/state-manager.sh" && \
     -f "$d/scripts/helpers/build-fleet.sh" && -x "$d/scripts/helpers/build-fleet.sh" ]] || return 1
  _octo_discover_manifest_ok "$d" || return 1
  for c in scripts/helpers/discovery-handoff.py scripts/helpers/build-fleet.sh \
    scripts/helpers/check-providers.sh scripts/lib/preflight.sh \
    scripts/lib/provider-allowlist.sh scripts/lib/provider-registry.sh \
    scripts/lib/provider-policy.sh scripts/lib/agent-spec.sh \
    scripts/lib/model-resolver.sh scripts/lib/review.sh scripts/lib/result-file.sh \
    scripts/lib/atlascloud.sh scripts/lib/cheaperinference.sh scripts/lib/uberllm.sh \
    scripts/lib/trustedrouter.sh \
    scripts/lib/api-route.sh scripts/lib/litellm.sh scripts/lib/kimi-model-name.sh \
    scripts/lib/models.sh scripts/lib/pid-ledger.sh scripts/lib/spawn.sh \
    scripts/lib/host-runtime.sh scripts/metrics-tracker.sh \
    scripts/provider-router.sh scripts/agent-teams-bridge.sh scripts/async-tmux-features.sh \
    scripts/lib/state-root.sh scripts/lib/lifecycle.sh scripts/lib/providers.sh \
    scripts/lib/install-root.sh scripts/lib/plugin-root.sh scripts/lib/hook-activation.sh \
    scripts/lib/workflows.sh scripts/lib/cursor-agent.sh scripts/lib/command-argv.sh \
    scripts/lib/cost.sh scripts/lib/heartbeat.sh scripts/lib/json-contract.sh \
    scripts/lib/keenable.sh scripts/lib/provider-failure.sh scripts/lib/run-contract.sh \
    scripts/lib/secure.sh scripts/lib/usage-help.sh scripts/lib/utils.sh \
    scripts/lib/feature-scheduler.sh scripts/lib/feature-tasks.sh \
    scripts/lib/session-id.sh scripts/lib/validation.sh \
    portable-skills/flow-discover/SKILL.md \
    portable-skills/flow-discover/references/prepare.md \
    portable-skills/flow-discover/references/dispatch.md \
    portable-skills/flow-discover/references/synthesize.md \
    portable-skills/flow-discover/references/complete.md \
    portable-skills/flow-discover/references/guidance.md \
    portable-skills/flow-discover/references/security.md; do
    [[ -f "$d/$c" && -r "$d/$c" ]] || return 1
  done
}
OCTO_ROOT_PICK=""
for cand in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "${CLAUDE_PLUGIN_ROOT:-}"; do
  if _abs="$(_octo_discover_canon "$cand")" && _octo_discover_root_ok "$_abs"; then OCTO_ROOT_PICK="$_abs"; break; fi
done
if [[ -z "$OCTO_ROOT_PICK" && "${OCTO_SKILL_FILE:-}" == /* && -f "${OCTO_SKILL_FILE:-}" ]]; then
  if cand="$(_octo_discover_canon "$(dirname -- "$OCTO_SKILL_FILE")")"; then
    while [[ "$cand" != / ]] && ! { [[ -f "$cand/config/adapters.json" && -r "$cand/config/adapters.json" ]] && _octo_discover_root_ok "$cand"; }; do cand="$(dirname -- "$cand")"; done
    if [[ -f "$cand/config/adapters.json" && -r "$cand/config/adapters.json" ]] && _octo_discover_root_ok "$cand"; then OCTO_ROOT_PICK="$cand"; fi
  fi
fi
cand="${CODEX_PLUGIN_ROOT:-}"
if [[ -z "$OCTO_ROOT_PICK" ]] && _abs="$(_octo_discover_canon "$cand")" && _octo_discover_root_ok "$_abs"; then
  OCTO_ROOT_PICK="$_abs"
fi
if [[ -z "$OCTO_ROOT_PICK" ]] && command -v octopus >/dev/null 2>&1; then
  if cand="$(OCTOPUS_PLUGIN_ROOT= octopus root 2>/dev/null)" && _abs="$(_octo_discover_canon "$cand")" && _octo_discover_root_ok "$_abs"; then OCTO_ROOT_PICK="$_abs"; fi
fi
if [[ -z "$OCTO_ROOT_PICK" ]] && _abs="$(_octo_discover_canon "${HOME:-/dev/null}/.claude-octopus/plugin")" && _octo_discover_root_ok "$_abs"; then
  OCTO_ROOT_PICK="$_abs"
fi
if [[ -z "$OCTO_ROOT_PICK" ]]; then
  for _cache in "${HOME:-/dev/null}/.claude/plugins/cache" "${HOME:-/dev/null}/Library/Application Support/Claude" "${XDG_DATA_HOME:-${HOME:-/dev/null}/.local/share}/Claude" "${LOCALAPPDATA:-/dev/null}/Claude"; do
    [[ -d "$_cache" ]] || continue
    while IFS= read -r _f; do
      _d="${_f%/scripts/orchestrate.sh}"
      if _abs="$(_octo_discover_canon "$_d")" && _octo_discover_root_ok "$_abs"; then OCTO_ROOT_PICK="$_abs"; break 2; fi
    done < <(find "$_cache" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null || true)
  done
fi
OCTO_ROOT="$OCTO_ROOT_PICK"
[[ -n "$OCTO_ROOT" && -f "$OCTO_ROOT/scripts/orchestrate.sh" && -f "$OCTO_ROOT/portable-skills/flow-discover/SKILL.md" ]] || {
  printf '%s\n' 'Cannot resolve this installed Octopus skill' >&2
  exit 1
}
```"""
pattern = re.compile(r"```bash\nOCTO_ROOT=\"\$\{CLAUDE_PLUGIN_ROOT:-.*?\n\[\[ -n \"\$OCTO_ROOT\" && -f \"\$OCTO_ROOT/scripts/orchestrate\.sh\" && -f \"\$OCTO_ROOT/portable-skills/flow-discover/SKILL\.md\" \]\] \|\| \{\n  printf '%s\\n' 'Cannot resolve this installed Octopus skill' >&2\n  exit 1\n\}\n```", re.S)
text, count = pattern.subn(lambda _m: block, text)
if count != 1:
    print(f"ERROR: flow-discover root block not found in {path}", file=sys.stderr)
    raise SystemExit(1)
path.write_text(text, encoding="utf-8")
PY
}

# Portable reference paths are relative to the installed skills root.
portable_note_reference_root() {
    local file="$1"
    [[ -f "$file" ]] || return 0
    python3 - "$file" <<'PY' || return 1
import pathlib
import sys

path = pathlib.Path(sys.argv[1])
text = path.read_text(encoding="utf-8")
old = "not a path in the target repository."
new = (
    "not a path in the target repository. Relative reference paths such as\n"
    "`blocks/...` and `skill-.../SKILL.md` resolve under the installed skills root:\n"
    "`portable-skills/` in a repository checkout, or `skills/` inside the Factory\n"
    "package."
)
if text.count(old) != 1:
    print(f"ERROR: reference-root anchor not found in {path}", file=sys.stderr)
    raise SystemExit(1)
text = text.replace(old, new)
text = text.replace("portable-skills/skill-tdd,", "skill-tdd/SKILL.md,")
path.write_text(text, encoding="utf-8")
PY
}

# Clarify skill-relative base for `../blocks/...` references that originally
# named the installed or resolved plugin root.
portable_normalize_block_base_wording() {
    local target_dir="$1"
    [[ -d "$target_dir" ]] || return 0
    python3 - "$target_dir" <<'PY' || return 1
import pathlib
import re
import sys

root = pathlib.Path(sys.argv[1])
pattern = re.compile(
    r"(`(?:\.\./)+blocks/[^`]+`)\s+from the (?:installed|resolved)\s+plugin(?:\s+root)?",
)
for path in sorted(root.rglob("SKILL.md")):
    text = path.read_text(encoding="utf-8")
    updated = pattern.sub(r"\1 (relative to this skill directory)", text)
    if updated != text:
        path.write_text(updated, encoding="utf-8")

flow_dev = root / "flow-develop" / "SKILL.md"
if flow_dev.is_file():
    fd_text = flow_dev.read_text(encoding="utf-8")
    old_fb = (
        "Use the installation that loaded this skill for both execution and validation.\n"
        "If `CLAUDE_PLUGIN_ROOT` is absent, replace every `OCTO_ROOT` fallback in this skill with\n"
        "the absolute plugin root derived from this loaded skill's path. Do not infer it\n"
        "from the project directory or an existing stable link. The root helper refreshes\n"
        "installed copies while preserving another session's working root when called\n"
        "from an inferred development checkout.\n\n"
        "```bash\n"
        'OCTO_ROOT="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}"\n'
        'bash "$OCTO_ROOT/scripts/helpers/feature-workflow.sh" boundary develop "${OCTOPUS_FEATURE:-}"\n'
        "```"
    )
    new_fb = (
        "Use a verified Octopus runtime installation containing `scripts/orchestrate.sh`\n"
        "and `scripts/helpers/feature-workflow.sh` for both execution and validation.\n"
        "Select the first validated candidate from the preamble order above\n"
        "(`OCTOPUS_PLUGIN_ROOT` first, then an already-bound valid `OCTO_ROOT`, and never\n"
        "a scriptless adapter package root or the project directory).\n\n"
        "```bash\n"
        '_octo_fb_canon() {\n'
        '  local d="${1:-}"\n'
        '  [[ -n "$d" && -d "$d" ]] && (unset CDPATH; cd -P -- "$d" 2>/dev/null && pwd -P)\n'
        '}\n'
        '_octo_fb_manifest_ok() {\n'
        '  local m="$1/.claude-plugin/plugin.json"\n'
        '  [[ -f "$m" && -r "$m" ]] || return 1\n'
        '  if command -v jq >/dev/null 2>&1; then\n'
        '    jq -se \'length == 1 and (.[0] | type == "object" and .name == "octo")\' "$m" >/dev/null 2>&1\n'
        '  elif command -v python3 >/dev/null 2>&1; then\n'
        '    python3 -I -c \'import json,sys; d=json.load(open(sys.argv[1],encoding="utf-8")); sys.exit(0 if isinstance(d,dict) and d.get("name")=="octo" else 1)\' "$m" >/dev/null 2>&1\n'
        '  else\n'
        '    return 1\n'
        '  fi\n'
        '}\n'
        '_octo_fb_root_ok() {\n'
        '  local d="${1:-}" c\n'
        '  [[ -n "$d" && -f "$d/scripts/orchestrate.sh" && -x "$d/scripts/orchestrate.sh" && \\\n'
        '     -f "$d/scripts/octo-state.sh" && -x "$d/scripts/octo-state.sh" && \\\n'
        '     -f "$d/scripts/state-manager.sh" && -x "$d/scripts/state-manager.sh" && \\\n'
        '     -f "$d/scripts/helpers/workflow-result.sh" && -x "$d/scripts/helpers/workflow-result.sh" ]] || return 1\n'
        '  _octo_fb_manifest_ok "$d" || return 1\n'
        '  for c in scripts/helpers/feature-workflow.sh scripts/helpers/feature-workflow.py \\\n'
        '    scripts/helpers/feature-contract.py scripts/helpers/feature-policy.py \\\n'
        '    scripts/helpers/feature-clarifications.py scripts/helpers/feature-tasks.py \\\n'
        '    scripts/helpers/check-providers.sh scripts/helpers/ensure-plugin-root.sh \\\n'
        '    scripts/helpers/workflow-result.sh \\\n'
        '    scripts/metrics-tracker.sh scripts/provider-router.sh \\\n'
        '    scripts/agent-teams-bridge.sh scripts/async-tmux-features.sh \\\n'
        '    scripts/lib/state-root.sh scripts/lib/lifecycle.sh scripts/lib/providers.sh \\\n'
        '    scripts/lib/install-root.sh scripts/lib/hook-activation.sh \\\n'
        '    scripts/lib/workflows.sh scripts/lib/model-resolver.sh scripts/lib/cursor-agent.sh \\\n'
        '    scripts/lib/agent-spec.sh scripts/lib/api-route.sh scripts/lib/atlascloud.sh \\\n'
        '    scripts/lib/cheaperinference.sh scripts/lib/command-argv.sh scripts/lib/cost.sh \\\n'
        '    scripts/lib/heartbeat.sh scripts/lib/json-contract.sh scripts/lib/keenable.sh \\\n'
        '    scripts/lib/kimi-model-name.sh scripts/lib/litellm.sh scripts/lib/models.sh \\\n'
        '    scripts/lib/pid-ledger.sh scripts/lib/provider-allowlist.sh scripts/lib/provider-failure.sh \\\n'
        '    scripts/lib/provider-registry.sh scripts/lib/result-file.sh scripts/lib/run-contract.sh \\\n'
        '    scripts/lib/secure.sh scripts/lib/trustedrouter.sh scripts/lib/uberllm.sh scripts/lib/usage-help.sh \\\n'
        '    scripts/lib/utils.sh scripts/lib/feature-scheduler.sh scripts/lib/feature-tasks.sh \\\n'
        '    scripts/lib/feature-workflow.sh scripts/lib/feature-contract.sh \\\n'
        '    scripts/lib/feature-policy.sh scripts/lib/preflight.sh \\\n'
        '    scripts/lib/provider-policy.sh scripts/lib/plugin-root.sh \\\n'
        '    scripts/lib/host-runtime.sh; do\n'
        '    [[ -f "$d/$c" && -r "$d/$c" ]] || return 1\n'
        '  done\n'
        '}\n'
        '_octo_fb_root=""\n'
        '_octo_fb_fallback=""\n'
        '_octo_fb_pick() {\n'
        '  local _p="${1:-}"\n'
        '  _octo_fb_root_ok "$_p" || return 1\n'
        '  if [[ -f "$_p/scripts/lib/loop-regulation.sh" && -r "$_p/scripts/lib/loop-regulation.sh" ]]; then\n'
        '    _octo_fb_root="$_p"; return 0\n'
        '  fi\n'
        '  [[ -z "$_octo_fb_fallback" ]] && _octo_fb_fallback="$_p"\n'
        '  return 1\n'
        '}\n'
        'for _octo_cand in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "${CLAUDE_PLUGIN_ROOT:-}"; do\n'
        '  if _octo_abs="$(_octo_fb_canon "$_octo_cand")" && _octo_fb_pick "$_octo_abs"; then break; fi\n'
        'done\n'
        'if [[ -z "$_octo_fb_root" && "${OCTO_SKILL_FILE:-}" == /* && -f "${OCTO_SKILL_FILE:-}" ]]; then\n'
        '  if _octo_cand="$(_octo_fb_canon "$(dirname -- "$OCTO_SKILL_FILE")")"; then\n'
        '    while [[ "$_octo_cand" != / ]] && ! { [[ -f "$_octo_cand/config/adapters.json" && -r "$_octo_cand/config/adapters.json" ]] && _octo_fb_root_ok "$_octo_cand"; }; do _octo_cand="$(dirname -- "$_octo_cand")"; done\n'
        '    if [[ -f "$_octo_cand/config/adapters.json" && -r "$_octo_cand/config/adapters.json" ]]; then _octo_fb_pick "$_octo_cand" || true; fi\n'
        '  fi\n'
        'fi\n'
        'if [[ -z "$_octo_fb_root" ]] && _octo_abs="$(_octo_fb_canon "${CODEX_PLUGIN_ROOT:-}")"; then\n'
        '  _octo_fb_pick "$_octo_abs" || true\n'
        'fi\n'
        'if [[ -z "$_octo_fb_root" ]] && command -v octopus >/dev/null 2>&1; then\n'
        '  if _octo_cand="$(OCTOPUS_PLUGIN_ROOT= octopus root 2>/dev/null)" && _octo_abs="$(_octo_fb_canon "$_octo_cand")"; then _octo_fb_pick "$_octo_abs" || true; fi\n'
        'fi\n'
        'if [[ -z "$_octo_fb_root" ]] && _octo_abs="$(_octo_fb_canon "${HOME:-/dev/null}/.claude-octopus/plugin")"; then\n'
        '  _octo_fb_pick "$_octo_abs" || true\n'
        'fi\n'
        'if [[ -z "$_octo_fb_root" ]]; then\n'
        '  for _cache in "${HOME:-/dev/null}/.claude/plugins/cache" "${HOME:-/dev/null}/Library/Application Support/Claude" "${XDG_DATA_HOME:-${HOME:-/dev/null}/.local/share}/Claude" "${LOCALAPPDATA:-/dev/null}/Claude"; do\n'
        '    [[ -d "$_cache" ]] || continue\n'
        '    while IFS= read -r _f; do\n'
        '      _d="${_f%/scripts/orchestrate.sh}"\n'
        '      if _octo_abs="$(_octo_fb_canon "$_d")" && _octo_fb_pick "$_octo_abs"; then break 2; fi\n'
        '    done < <(find "$_cache" -maxdepth 8 -path \'*/nyldn-plugins/octo/*/scripts/orchestrate.sh\' -type f 2>/dev/null || true)\n'
        '  done\n'
        'fi\n'
        'OCTO_ROOT="${_octo_fb_root:-$_octo_fb_fallback}"\n'
        '[[ -n "$OCTO_ROOT" && -f "$OCTO_ROOT/scripts/helpers/feature-workflow.sh" ]] || { echo "Octopus runtime with feature-workflow.sh not found." >&2; exit 1; }\n'
        'export OCTO_ROOT\n'
        'bash "$OCTO_ROOT/scripts/helpers/feature-workflow.sh" boundary develop "${OCTOPUS_FEATURE:-}" || exit 1\n'
        "```"
    )
    if old_fb in fd_text:
        flow_dev.write_text(fd_text.replace(old_fb, new_fb, 1), encoding="utf-8")

for renderer_skill in ("skill-deck", "skill-doc-delivery"):
    rs_path = root / renderer_skill / "SKILL.md"
    if rs_path.is_file():
        rs_text = rs_path.read_text(encoding="utf-8")
        old_rs = (
            "Set `OCTO_ROOT` to the installed Octopus root identified by this loaded skill or\n"
            "the host's plugin-root metadata. Verify that it contains\n"
            "`scripts/helpers/document-renderer.py`"
        )
        new_rs = (
            "Use the verified `OCTO_ROOT` resolved by the portable root-discovery rule above\n"
            "(do not replace it with a scriptless adapter package root). Verify that it\n"
            "contains `scripts/helpers/document-renderer.py`"
        )
        if old_rs in rs_text:
            rs_path.write_text(rs_text.replace(old_rs, new_rs, 1), encoding="utf-8")

old_loaded_only = (
    "Use the installation that loaded this skill for both execution and validation.\n"
    "If `CLAUDE_PLUGIN_ROOT` is absent, replace the `OCTO_ROOT` fallback below with\n"
    "the absolute plugin root derived from this loaded skill's path. Do not infer it\n"
    "from the project directory or an existing stable link. The root helper refreshes\n"
    "installed copies while preserving another session's working root when called\n"
    "from an inferred development checkout."
)
new_loaded_aligned = (
    "Use the verified Octopus runtime resolved by the preamble order above for both\n"
    "execution and validation (`OCTOPUS_PLUGIN_ROOT` and an existing valid `OCTO_ROOT`\n"
    "override the loaded installation when explicitly set; never use a scriptless\n"
    "adapter package root or the project directory). The root helper refreshes\n"
    "installed copies while preserving another session's working root when called\n"
    "from an inferred development checkout."
)
for aligned_skill in ("skill-ship", "flow-deliver", "flow-define"):
    ap = root / aligned_skill / "SKILL.md"
    if ap.is_file():
        atext = ap.read_text(encoding="utf-8")
        if old_loaded_only in atext:
            ap.write_text(atext.replace(old_loaded_only, new_loaded_aligned), encoding="utf-8")

doc_path = root / "skill-doctor" / "SKILL.md"
if doc_path.is_file():
    dtext = doc_path.read_text(encoding="utf-8")
    old_doc_block = (
        "```bash\n"
        'OCTO_PLUGIN_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-}}"\n'
        'if [[ -z "$OCTO_PLUGIN_ROOT" || ! -x "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" ]]; then\n'
        '  OCTO_PLUGIN_ROOT="${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}"\n'
        "fi\n"
        'if [[ ! -x "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" ]] && command -v octopus >/dev/null 2>&1; then\n'
        '  OCTO_BIN="$(command -v octopus)"\n'
        "  OCTO_LINK_HOPS=0\n"
        '  while [[ -L "$OCTO_BIN" ]]; do\n'
        "    OCTO_LINK_HOPS=$((OCTO_LINK_HOPS + 1))\n"
        '    if [[ "$OCTO_LINK_HOPS" -le 40 ]]; then\n'
        '      OCTO_BIN_DIR="$(cd -P "$(dirname "$OCTO_BIN")" 2>/dev/null && pwd -P)" || { OCTO_BIN=""; break; }\n'
        '      OCTO_LINK_TARGET="$(readlink "$OCTO_BIN")" || { OCTO_BIN=""; break; }\n'
        '      case "$OCTO_LINK_TARGET" in\n'
        '        /*) OCTO_BIN="$OCTO_LINK_TARGET" ;;\n'
        '        *) OCTO_BIN="$OCTO_BIN_DIR/$OCTO_LINK_TARGET" ;;\n'
        "      esac\n"
        "    else\n"
        '      OCTO_BIN=""\n'
        "      break\n"
        "    fi\n"
        "  done\n"
        '  if [[ -n "$OCTO_BIN" ]]; then\n'
        '    OCTO_BIN_DIR="$(cd -P "$(dirname "$OCTO_BIN")" 2>/dev/null && pwd -P)" || OCTO_BIN_DIR=""\n'
        '    [[ -z "$OCTO_BIN_DIR" ]] || OCTO_PLUGIN_ROOT="$(cd "$OCTO_BIN_DIR/.." 2>/dev/null && pwd -P)"\n'
        "  fi\n"
        "fi\n"
        'if [[ ! -x "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" ]]; then\n'
        '  OCTO_PLUGIN_ROOT="$(\n'
        '    find "${HOME}/.claude/plugins" -type f -path "*/scripts/orchestrate.sh" -print 2>/dev/null \\\n'
        "      | sed 's#/scripts/orchestrate.sh$##' \\\n"
        "      | { grep -E '(nyldn-plugins|claude-octopus|/octo(/[0-9]|$))' || true; } \\\n"
        "      | sort \\\n"
        "      | tail -1\n"
        '  )"\n'
        "fi\n"
        'if [[ -z "$OCTO_PLUGIN_ROOT" || ! -x "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" ]]; then\n'
        '  echo "Claude Octopus plugin root not found. Reinstall the octo plugin, then retry doctor diagnostics."\n'
        "  exit 1\n"
        "fi\n"
        "export OCTO_PLUGIN_ROOT\n"
        'bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor --verbose\n'
        "```"
    )
    new_doc_block = (
        "```bash\n"
        '_octo_doc_canon() {\n'
        '  local d="${1:-}"\n'
        '  [[ -n "$d" && -d "$d" ]] && (unset CDPATH; cd -P -- "$d" 2>/dev/null && pwd -P)\n'
        '}\n'
        '_octo_doc_manifest_ok() {\n'
        '  local m="$1/.claude-plugin/plugin.json"\n'
        '  [[ -f "$m" && -r "$m" ]] || return 1\n'
        '  if command -v jq >/dev/null 2>&1; then\n'
        '    jq -se \'length == 1 and (.[0] | type == "object" and .name == "octo")\' "$m" >/dev/null 2>&1\n'
        '  elif command -v python3 >/dev/null 2>&1; then\n'
        '    python3 -I -c \'import json,sys; d=json.load(open(sys.argv[1],encoding="utf-8")); sys.exit(0 if isinstance(d,dict) and d.get("name")=="octo" else 1)\' "$m" >/dev/null 2>&1\n'
        '  else\n'
        '    _octo_doc_no_parser=1\n'
        '    return 1\n'
        '  fi\n'
        '}\n'
        '_octo_doc_root_ok() {\n'
        '  local d="${1:-}" c\n'
        '  [[ -n "$d" && -f "$d/scripts/orchestrate.sh" && -x "$d/scripts/orchestrate.sh" && \\\n'
        '     -f "$d/scripts/state-manager.sh" && -x "$d/scripts/state-manager.sh" ]] || return 1\n'
        '  _octo_doc_manifest_ok "$d" || return 1\n'
        '  for c in scripts/metrics-tracker.sh scripts/provider-router.sh \\\n'
        '    scripts/agent-teams-bridge.sh scripts/async-tmux-features.sh \\\n'
        '    scripts/lib/host-runtime.sh scripts/lib/state-root.sh \\\n'
        '    scripts/lib/lifecycle.sh scripts/lib/install-root.sh \\\n'
        '    scripts/lib/plugin-root.sh scripts/lib/hook-activation.sh \\\n'
        '    scripts/lib/providers.sh scripts/lib/workflows.sh \\\n'
        '    scripts/lib/model-resolver.sh scripts/lib/cursor-agent.sh \\\n'
        '    scripts/doctor.sh scripts/lib/doctor.sh scripts/lib/agent-spec.sh scripts/lib/api-route.sh \\\n'
        '    scripts/lib/atlascloud.sh scripts/lib/cheaperinference.sh \\\n'
        '    scripts/lib/command-argv.sh scripts/lib/cost.sh scripts/lib/heartbeat.sh \\\n'
        '    scripts/lib/json-contract.sh scripts/lib/keenable.sh \\\n'
        '    scripts/lib/kimi-model-name.sh scripts/lib/litellm.sh scripts/lib/models.sh \\\n'
        '    scripts/lib/pid-ledger.sh scripts/lib/provider-allowlist.sh \\\n'
        '    scripts/lib/provider-failure.sh scripts/lib/provider-policy.sh \\\n'
        '    scripts/lib/provider-registry.sh scripts/lib/result-file.sh \\\n'
        '    scripts/lib/run-contract.sh scripts/lib/secure.sh scripts/lib/trustedrouter.sh scripts/lib/uberllm.sh \\\n'
        '    scripts/lib/usage-help.sh scripts/lib/utils.sh; do\n'
        '    [[ -f "$d/$c" && -r "$d/$c" ]] || return 1\n'
        '  done\n'
        '}\n'
        'OCTO_PLUGIN_ROOT=""\n'
        '_octo_doc_no_parser=0\n'
        'for _octo_cand in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "${CLAUDE_PLUGIN_ROOT:-}"; do\n'
        '  if _octo_abs="$(_octo_doc_canon "$_octo_cand")" && _octo_doc_root_ok "$_octo_abs"; then OCTO_PLUGIN_ROOT="$_octo_abs"; break; fi\n'
        'done\n'
        'if [[ -z "$OCTO_PLUGIN_ROOT" && "${OCTO_SKILL_FILE:-}" == /* && -f "${OCTO_SKILL_FILE:-}" ]]; then\n'
        '  if _octo_cand="$(_octo_doc_canon "$(dirname -- "$OCTO_SKILL_FILE")")"; then\n'
        '    while [[ "$_octo_cand" != / ]] && ! { [[ -f "$_octo_cand/config/adapters.json" && -r "$_octo_cand/config/adapters.json" ]] && _octo_doc_root_ok "$_octo_cand"; }; do _octo_cand="$(dirname -- "$_octo_cand")"; done\n'
        '    if [[ -f "$_octo_cand/config/adapters.json" && -r "$_octo_cand/config/adapters.json" ]] && _octo_doc_root_ok "$_octo_cand"; then OCTO_PLUGIN_ROOT="$_octo_cand"; fi\n'
        '  fi\n'
        'fi\n'
        'if [[ -z "$OCTO_PLUGIN_ROOT" ]] && _octo_abs="$(_octo_doc_canon "${CODEX_PLUGIN_ROOT:-}")" && _octo_doc_root_ok "$_octo_abs"; then\n'
        '  OCTO_PLUGIN_ROOT="$_octo_abs"\n'
        'fi\n'
        'if [[ -z "$OCTO_PLUGIN_ROOT" ]] && command -v octopus >/dev/null 2>&1; then\n'
        '  if _octo_cand="$(OCTOPUS_PLUGIN_ROOT= octopus root 2>/dev/null)" && _octo_abs="$(_octo_doc_canon "$_octo_cand")" && _octo_doc_root_ok "$_octo_abs"; then OCTO_PLUGIN_ROOT="$_octo_abs"; fi\n'
        'fi\n'
        'if [[ -z "$OCTO_PLUGIN_ROOT" ]] && _octo_abs="$(_octo_doc_canon "${HOME:-/dev/null}/.claude-octopus/plugin")" && _octo_doc_root_ok "$_octo_abs"; then\n'
        '  OCTO_PLUGIN_ROOT="$_octo_abs"\n'
        'fi\n'
        'if [[ -z "$OCTO_PLUGIN_ROOT" ]]; then\n'
        '  for _cache in "${HOME:-/dev/null}/.claude/plugins/cache" "${HOME:-/dev/null}/Library/Application Support/Claude" "${XDG_DATA_HOME:-${HOME:-/dev/null}/.local/share}/Claude" "${LOCALAPPDATA:-/dev/null}/Claude"; do\n'
        '    [[ -d "$_cache" ]] || continue\n'
        '    while IFS= read -r _f; do\n'
        '      _d="${_f%/scripts/orchestrate.sh}"\n'
        '      if _octo_abs="$(_octo_doc_canon "$_d")" && _octo_doc_root_ok "$_octo_abs"; then OCTO_PLUGIN_ROOT="$_octo_abs"; break 2; fi\n'
        '    done < <(find "$_cache" -maxdepth 8 -path \'*/nyldn-plugins/octo/*/scripts/orchestrate.sh\' -type f 2>/dev/null || true)\n'
        '  done\n'
        'fi\n'
        'if [[ -z "$OCTO_PLUGIN_ROOT" || ! -x "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" ]]; then\n'
        '  if [[ "$_octo_doc_no_parser" == 1 ]]; then\n'
        '    echo "Claude Octopus requires jq or python3 to verify the plugin manifest. Install jq or python3, then retry doctor diagnostics." >&2\n'
        '  else\n'
        '    echo "Claude Octopus plugin root not found. Reinstall the octo plugin, then retry doctor diagnostics." >&2\n'
        '  fi\n'
        '  exit 1\n'
        'fi\n'
        'OCTO_ROOT="$OCTO_PLUGIN_ROOT"\n'
        'export OCTO_ROOT OCTO_PLUGIN_ROOT\n'
        'bash "$OCTO_PLUGIN_ROOT/scripts/orchestrate.sh" doctor --verbose\n'
        "```"
    )
    if old_doc_block in dtext:
        doc_path.write_text(dtext.replace(old_doc_block, new_doc_block, 1), encoding="utf-8")
PY
}

prepare_target_dir() {
    local target_dir="$1" d host="${2:-codex}"
    if [[ "$target_dir" == "$NATIVE_OUTPUT_DIR" ]]; then
        mkdir -p "$target_dir"
        local -a keep=()
        while IFS= read -r d; do keep+=("$d"); done < <(_preserve_find_args)
        find "$target_dir" -mindepth 1 -maxdepth 1 -type d "${keep[@]}" -exec rm -rf {} +
        find "$target_dir" -mindepth 1 -maxdepth 1 -type f -delete
    else
        rm -rf "$target_dir"
        mkdir -p "$target_dir"
        for d in "${PRESERVED_SKILL_DIRS[@]}"; do
            if [[ -d "$NATIVE_OUTPUT_DIR/$d" ]]; then
                mkdir -p "$target_dir/$d"
                cp -R "$NATIVE_OUTPUT_DIR/$d/." "$target_dir/$d/"
            fi
        done
        # Copied shared blocks and resource files also belong to this host tree.
        if [[ "$host" == codex ]]; then
            local file
            while IFS= read -r file; do
                if [[ "$(basename "$file")" == SKILL.md ]]; then
                    local source="$NATIVE_OUTPUT_DIR/${file#"$target_dir/"}"
                    local preserved_short=""
                    preserved_short="$(extract_field "$source" "codex_short_description")" || preserved_short=""
                    write_skill "$source" "$(dirname "$file")" \
                        "$(extract_field "$source" name)" "$(extract_field "$source" description)" \
                        "$(extract_field "$source" codex_display_name)" "$preserved_short"
                    # Preserve authored interface labels and explicit-invocation policy.
                    if [[ -f "$(dirname "$source")/agents/openai.yaml" ]]; then
                        cp "$(dirname "$source")/agents/openai.yaml" "$(dirname "$file")/agents/openai.yaml"
                    fi
                else
                    adapt_host_context_for_codex < "$file" > "$file.tmp"
                    mv "$file.tmp" "$file"
                fi
            done < <(find "$target_dir" -type f -name '*.md')
        elif [[ "$host" == portable ]]; then
            # Strip Codex-specific interface metadata and adapter blocks from copied preserved dirs.
            rm -f "$target_dir/blocks/codex-host-adapter.md"
            find "$target_dir" -path '*/agents/openai.yaml' -delete 2>/dev/null || true
            find "$target_dir" -type d -name 'agents' -empty -delete 2>/dev/null || true
            local file rel_skill rel_dir p_blocks p_pkg
            while IFS= read -r file; do
                if [[ "$(basename "$file")" == SKILL.md ]]; then
                    local source="$NATIVE_OUTPUT_DIR/${file#"$target_dir/"}"
                    local p_name p_desc
                    p_name="$(extract_field "$source" name)"
                    [[ -n "$p_name" ]] || p_name="$(basename "$(dirname "$file")")"
                    p_desc="$(extract_field "$source" description)"
                    [[ -n "$p_desc" ]] || p_desc="Claude Octopus skill: $p_name"
                    rel_skill="${file#"$target_dir/"}"
                    rel_dir="${rel_skill%/SKILL.md}"
                    p_blocks="../blocks/"
                    p_pkg="../../"
                    if [[ "$rel_dir" == */* ]]; then
                        p_blocks="../../blocks/"
                        p_pkg="../../../"
                    fi
                    write_portable_skill "$source" "$(dirname "$file")" "$p_name" "$(truncate "$p_desc" 1024)" "$p_blocks" "$p_pkg"
                else
                    rel_skill="${file#"$target_dir/"}"
                    p_blocks="../blocks/"
                    if [[ "$rel_skill" == "blocks/engineering-method-selection.md" ]]; then
                        p_blocks="blocks/"
                    elif [[ "$rel_skill" == blocks/* ]]; then
                        p_blocks="./"
                    elif [[ "$rel_skill" == */*/* ]]; then
                        p_blocks="../../blocks/"
                    fi
                    adapt_host_context_for_portable "$p_blocks" < "$file" > "$file.tmp"
                    mv "$file.tmp" "$file"
                fi
            done < <(find "$target_dir" -type f -name '*.md')
        fi
    fi
}

# Write a native entry from source path $1 into directory $2 with name $3.
# Preserve body/frontmatter, adding only the existing enforced-execution contract.
write_native_skill() {
    local file="$1" target="$2" name="$3"
    mkdir -p "$target"
    # Preserve native frontmatter and tools. Only a compatibility alias changes name.
    awk -v name="$name" '
        NR == 1 { frontmatter = 1; ending = /\r$/ ? "\r" : ""; print; next }
        frontmatter && /^---[[:space:]]*$/ {
            if (!renamed) print "name: " name ending
            frontmatter = 0
        }
        frontmatter && /^name:/ { print "name: " name ending; renamed = 1; next }
        { print }
    ' \
        "$file" > "$target/SKILL.md"
    # Canonical preserved entries carry their contract in their own resources.
    # Do not append generated text to a tree that is itself an authored input.
    if [[ "$name" != flow-discover && "$name" != skill-refine ]] &&
       source_has_enforced_execution "$file" && ! body_has_enforcement "$file"; then
        generated_enforcement_block "Claude Code" | sed '${/^$/d;}' >> "$target/SKILL.md"
    fi
    copy_skill_references "$file" "$target" native || return 1
}

# --- Main ---
main() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --check) CHECK_MODE=true ;;
            --verbose) VERBOSE=true ;;
            --target)
                shift
                if [[ $# -eq 0 || -z "${1:-}" ]]; then
                    printf 'error: --target requires a value (codex|portable|all)\n' >&2
                    return 2
                fi
                TARGET_MODE="$1"
                ;;
            --target=*)
                TARGET_MODE="${1#--target=}"
                ;;
            -h|--help)
                printf 'Usage: build-codex-skills.sh [--target codex|portable|all] [--check] [--verbose]\n'
                return 0
                ;;
            *)
                printf 'error: unknown option: %s\n' "$1" >&2
                return 2
                ;;
        esac
        shift
    done

    case "$TARGET_MODE" in
        codex|portable|all) ;;
        *)
            printf 'error: unsupported --target value: %s (expected codex, portable, or all)\n' "$TARGET_MODE" >&2
            return 2
            ;;
    esac

    local build_codex=false
    local build_portable=false
    [[ "$TARGET_MODE" == "codex" || "$TARGET_MODE" == "all" ]] && build_codex=true
    [[ "$TARGET_MODE" == "portable" || "$TARGET_MODE" == "all" ]] && build_portable=true

    local count=0
    local skipped=0
    local errors=0

    # Refuse symlinked output directories before cleaning, writing, or checking.
    local out_root
    local -a out_roots=("$NATIVE_OUTPUT_DIR")
    $build_codex && out_roots+=("$OUTPUT_DIR")
    $build_portable && out_roots+=("$PORTABLE_OUTPUT_DIR")
    for out_root in "${out_roots[@]}"; do
        if [[ -L "$out_root" ]]; then
            printf 'error: refusing symlinked output directory: %s\n' "$out_root" >&2
            return 1
        fi
    done

    # Validate canonical inputs before cleaning any generated output tree.
    local canonical
    for canonical in skill-refine flow-discover; do
        if [[ -e "$NATIVE_OUTPUT_DIR/$canonical" || -e "$SKILLS_DIR/$canonical" ]]; then
            [[ -f "$NATIVE_OUTPUT_DIR/$canonical/SKILL.md" ]] || {
                printf 'Missing canonical skill entry: %s\n' "$NATIVE_OUTPUT_DIR/$canonical/SKILL.md" >&2
                return 1
            }
        fi
    done

    local tmp_dir=""
    if $CHECK_MODE; then
        tmp_dir=$(mktemp -d)
        trap 'rm -rf "'"$tmp_dir"'"' EXIT
    fi

    local target_dir="$OUTPUT_DIR" native_target="$NATIVE_OUTPUT_DIR" portable_target="$PORTABLE_OUTPUT_DIR"
    if $CHECK_MODE; then
        target_dir="$tmp_dir/codex-skills"
        native_target="$tmp_dir/native-skills"
        portable_target="$tmp_dir/portable-skills"
    fi

    if $build_codex; then
        prepare_target_dir "$target_dir" codex
        prepare_target_dir "$native_target" native
        write_codex_adapter_block "$target_dir"
    fi

    if $build_portable; then
        prepare_target_dir "$portable_target" portable
        write_portable_adapter_block "$portable_target"
    fi

    # Canonical root entries own their native bytes and phase resources.
    # Refresh the source entry before generating host adaptations.
    if $build_codex; then
        for canonical in skill-refine flow-discover; do
            # A partial source fixture may contain neither canonical skill. If either
            # side exists, require the canonical root copy rather than losing it.
            if [[ ! -e "$NATIVE_OUTPUT_DIR/$canonical" && ! -e "$SKILLS_DIR/$canonical" ]]; then
                continue
            fi
            if $CHECK_MODE; then
                cmp -s "$NATIVE_OUTPUT_DIR/$canonical/SKILL.md" "$SKILLS_DIR/$canonical/SKILL.md" || {
                    echo "CHECK: .claude/skills/$canonical is stale; run skill sync" >&2
                    return 1
                }
            else
                mkdir -p "$SKILLS_DIR/$canonical"
                cp "$NATIVE_OUTPUT_DIR/$canonical/SKILL.md" "$SKILLS_DIR/$canonical/SKILL.md"
            fi
        done
    fi

    while IFS= read -r file; do
        [[ -f "$file" ]] || continue

        local basename
        basename=$(source_skill_basename "$file")

        # Skip templates
        for pattern in $SKIP_PATTERNS; do
            if [[ "$basename" == $pattern ]]; then
                $VERBOSE && echo "  SKIP: $basename (template)"
                ((skipped++)) || true
                continue 2
            fi
        done

        # Extract metadata
        local name
        name=$(extract_field "$file" "name")
        if [[ -z "$name" ]]; then
            name="${basename%.md}"
        fi

        local description
        description=$(extract_field "$file" "description")
        if [[ -z "$description" ]]; then
            description="Claude Octopus skill: $name"
        fi

        # Sanitize and truncate for host limits
        local codex_name
        codex_name=$(sanitize_name "$name")
        codex_name=$(truncate "$codex_name" 64)

        local codex_desc
        codex_desc=$(truncate "$description" 1024)

        if $build_codex; then
            local codex_display_name
            codex_display_name=$(extract_field "$file" "codex_display_name")
            [[ -n "$codex_display_name" ]] || codex_display_name="$(display_name "$codex_name")"

            local codex_short_desc
            codex_short_desc=$(extract_field "$file" "codex_short_description")

            write_native_skill "$file" "$native_target/$codex_name" "$codex_name"
            write_skill "$file" "$target_dir/$codex_name" "$codex_name" "$codex_desc" "$codex_display_name" "$codex_short_desc" || return 1
            if [[ "$codex_name" == flow-discover || "$codex_name" == skill-refine ]] &&
               [[ -f "$NATIVE_OUTPUT_DIR/$codex_name/agents/openai.yaml" ]]; then
                cp "$NATIVE_OUTPUT_DIR/$codex_name/agents/openai.yaml" "$target_dir/$codex_name/agents/openai.yaml"
            fi
        fi

        if $build_portable; then
            local portable_source="$file"
            local portable_desc="$codex_desc"
            if [[ "$codex_name" == flow-discover || "$codex_name" == skill-refine ]] &&
               [[ -f "$NATIVE_OUTPUT_DIR/$codex_name/SKILL.md" ]]; then
                portable_source="$NATIVE_OUTPUT_DIR/$codex_name/SKILL.md"
                portable_desc=$(extract_field "$portable_source" "description")
                [[ -n "$portable_desc" ]] || portable_desc="$codex_desc"
                portable_desc=$(truncate "$portable_desc" 1024)
            fi
            write_portable_skill "$portable_source" "$portable_target/$codex_name" "$codex_name" "$portable_desc" || return 1
        fi

        ((count++)) || true
        $VERBOSE && echo "  OK: $basename -> $codex_name/SKILL.md"

        local alias_name
        alias_name="$(compat_alias_for "$codex_name")"
        if [[ -n "$alias_name" ]]; then
            local alias_desc
            alias_desc=$(extract_field "$file" "codex_alias_description")
            [[ -n "$alias_desc" ]] || alias_desc="$codex_desc"
            alias_desc=$(truncate "$alias_desc" 1024)

            if $build_codex; then
                local alias_display_name
                alias_display_name=$(extract_field "$file" "codex_alias_display_name")
                [[ -n "$alias_display_name" ]] || alias_display_name="$(display_name "$alias_name")"

                local alias_short_desc
                alias_short_desc=$(extract_field "$file" "codex_alias_short_description")

                write_native_skill "$file" "$native_target/$alias_name" "$alias_name"
                write_skill "$file" "$target_dir/$alias_name" "$alias_name" "$alias_desc" "$alias_display_name" "$alias_short_desc" || return 1
            fi

            if $build_portable; then
                write_portable_skill "$file" "$portable_target/$alias_name" "$alias_name" "$alias_desc" || return 1
            fi

            ((count++)) || true
            $VERBOSE && echo "  OK: $basename -> $alias_name/SKILL.md (compat alias)"
        fi
    done < <(list_skill_sources "$SKILLS_DIR" | LC_ALL=C sort)

    if $build_portable; then
        write_portable_index "$portable_target" || return 1
        portable_rewrite_refine_root "$portable_target/skill-refine/SKILL.md" || return 1
        portable_rewrite_discover_root "$portable_target/flow-discover/SKILL.md" || return 1
        portable_note_reference_root "$portable_target/blocks/engineering-method-selection.md" || return 1
        portable_normalize_block_base_wording "$portable_target" || return 1
    fi

    echo "build-codex-skills ($TARGET_MODE): $count skills generated, $skipped skipped, $errors errors"

    if $CHECK_MODE; then
        local missing_tree=false
        local check_failed=false
        if $build_codex; then
            if [[ ! -d "$OUTPUT_DIR" ]]; then
                printf 'CHECK: Codex skill tree does not exist: %s\n' "$OUTPUT_DIR" >&2
                missing_tree=true
            fi
            if [[ ! -d "$NATIVE_OUTPUT_DIR" ]]; then
                printf 'CHECK: native skill tree does not exist: %s\n' "$NATIVE_OUTPUT_DIR" >&2
                missing_tree=true
            fi
        fi
        if $build_portable; then
            if [[ ! -d "$PORTABLE_OUTPUT_DIR" ]]; then
                printf 'CHECK: portable skill tree does not exist: %s\n' "$PORTABLE_OUTPUT_DIR" >&2
                missing_tree=true
            fi
        fi
        $missing_tree && return 1

        if $build_codex; then
            if ! diff -rq "$target_dir" "$OUTPUT_DIR" >/dev/null 2>&1 ||
               ! diff -rq "$native_target" "$NATIVE_OUTPUT_DIR" >/dev/null 2>&1; then
                echo "CHECK: native and Codex skills/ is out of date — run scripts/build-codex-skills.sh" >&2
                check_failed=true
            fi
        fi
        if $build_portable; then
            if ! diff -rq "$portable_target" "$PORTABLE_OUTPUT_DIR" >/dev/null 2>&1; then
                echo "CHECK: portable-skills/ is out of date — run scripts/build-codex-skills.sh --target portable" >&2
                check_failed=true
            fi
        fi
        if $check_failed; then
            return 1
        fi
        echo "CHECK: skill trees ($TARGET_MODE) are up to date"
        return 0
    fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
    main "$@"
fi
