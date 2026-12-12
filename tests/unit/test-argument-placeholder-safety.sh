#!/usr/bin/env bash
set -euo pipefail

# Run each contract in its own shell state and temporary directory. A group can
# retain its own framework summary, traps, mocks, and errexit behavior.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-test.XXXXXX")" || exit 1
cleanup_suite() {
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
trap cleanup_suite EXIT
export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group_root="$suite_tmp/$1"
    export HOME="$group_root/home" TMPDIR="$group_root/tmp"
    export TEST_TMP_DIR="$group_root/test" WORKSPACE_DIR="$HOME/.claude-octopus"
    export CLAUDE_OCTOPUS_WORKSPACE="$WORKSPACE_DIR"
    export CLAUDE_PLUGIN_DATA="$group_root/plugin-data" CODEX_HOME="$group_root/codex"
    mkdir -p "$HOME" "$TMPDIR"
}

group_failures=0
record_group() {
    if (( $2 == 130 )); then
        if ! cleanup_suite; then
            printf 'Warning: failed to clean up %s after interruption\n' "$suite_tmp" >&2
        fi
        trap - EXIT
        exit 130
    fi
    if (( $2 != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$1" "$2" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Argument placeholder safety
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Command and skill bodies survive Claude Code argument substitution"

find_substituted_positionals() {
    python3 - "$@" <<'PY'
import re
import sys

placeholder = re.compile(r"\$(\d+)(?!\w)")

def body_lines(text):
    lines = text.split("\n")
    start = 0
    if lines and lines[0].strip() == "---":
        for index in range(1, len(lines)):
            if lines[index].strip() == "---":
                start = index + 1
                break
    return enumerate(lines[start:], start + 1)

def escaped(line, dollar):
    return dollar >= 1 and line[dollar - 1] == "\\" and not (dollar >= 2 and line[dollar - 2] == "\\")

for path in sys.argv[1:]:
    with open(path, encoding="utf-8") as handle:
        text = handle.read()
    for number, line in body_lines(text):
        for match in placeholder.finditer(line):
            if not escaped(line, match.start()):
                print(f"{path}:{number}: {match.group(0)} in: {line.strip()}")
PY
}

find_escaped_prices() {
    python3 - "$@" <<'PY'
import re
import sys

price = re.compile(r"\\\$[0-9]")
for path in sys.argv[1:]:
    with open(path, encoding="utf-8") as handle:
        for number, line in enumerate(handle, 1):
            if price.search(line):
                print(f"{path}:{number}: {line.strip()}")
PY
}

surface_files() {
    local surface="$1"
    case "$surface" in
        commands)
            find "$PROJECT_ROOT/commands" -maxdepth 1 -type f -name '*.md' ;;
        cursor-commands)
            find "$PROJECT_ROOT/.cursor-plugin/commands" -maxdepth 1 -type f -name '*.md' ;;
        skill-sources)
            find "$PROJECT_ROOT/.claude/skills" -maxdepth 2 -type f \( -name 'SKILL.md' -o -name '*.tmpl' \)
            find "$PROJECT_ROOT/.claude/skills" -maxdepth 1 -type f -name '*.md' ;;
        shipped-skills)
            find "$PROJECT_ROOT/skills" -mindepth 2 -maxdepth 3 -type f -name 'SKILL.md' ;;
    esac | LC_ALL=C sort
}

test_case "scanner flags exactly the positional forms Claude Code substitutes"
fixture="$TEST_TMP_DIR/placeholder-fixture.md"
cat > "$fixture" <<'EOF'
---
description: frontmatter is not substituted $1
---
status_cli() { command -v "$1" >/dev/null 2>&1; }
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
Estimated Cost: $0.01-0.05
awk '{print $10}'
doubled backslash still expands \\$2
braced ${1} and ${0}
awk field expression $(1)
escaped \$3.00
word suffix $1abc
all arguments $ARGUMENTS and $ARGUMENTS[0]
EOF
expected="$fixture:4: \$1 in: status_cli() { command -v \"\$1\" >/dev/null 2>&1; }
$fixture:5: \$0 in: SCRIPT_DIR=\"\$(cd \"\$(dirname \"\$0\")\" && pwd)\"
$fixture:6: \$0 in: Estimated Cost: \$0.01-0.05
$fixture:7: \$10 in: awk '{print \$10}'
$fixture:8: \$2 in: doubled backslash still expands \\\\\$2"
actual="$(find_substituted_positionals "$fixture")"
if [[ "$actual" == "$expected" ]]; then
    test_pass
else
    test_fail "scanner output differs from the substitution rule; got:
$actual"
fi

for surface in commands cursor-commands skill-sources shipped-skills; do
    test_case "$surface contain no positional placeholder Claude Code would substitute"
    files=()
    while IFS= read -r file; do
        files+=("$file")
    done < <(surface_files "$surface")
    if [[ ${#files[@]} -eq 0 ]]; then
        test_fail "no $surface files found under $PROJECT_ROOT"
        continue
    fi
    hits="$(find_substituted_positionals "${files[@]}")"
    if [[ -z "$hits" ]]; then
        test_pass
    else
        test_fail "use \${N} in shell, \$(N) in awk, or write literal amounts in USD:
${hits//$PROJECT_ROOT\//}"
    fi

    test_case "$surface show literal prices without escape characters"
    hits="$(find_escaped_prices "${files[@]}")"
    if [[ -z "$hits" ]]; then
        test_pass
    else
        test_fail "write literal amounts in USD so they render on every host:
${hits//$PROJECT_ROOT\//}"
    fi
done

test_summary
)
group_status=$?
set -e
record_group argument-placeholder-safety "$group_status"

# Agent permissions audit
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Tests for agent tool permission audit — verify Agent tool only in 3 agents,
# readonly in 6 agents, security-auditor lacks Bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "agent tool permission audit — verify Agent tool only in 3 agents,"

AGENTS_DIR="$PROJECT_ROOT/.claude/agents"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── Only debugger, frontend-developer, tdd-orchestrator should have Agent tool ─

AGENTS_WITH_AGENT=0
for agent_file in "$AGENTS_DIR"/*.md; do
    name=$(basename "$agent_file" .md)
    # Extract frontmatter tools list
    has_agent=$(awk '/^---$/{n++; next} n==1 && /- Agent/{print "yes"; exit}' "$agent_file")
    if [[ "$has_agent" == "yes" ]]; then
        AGENTS_WITH_AGENT=$((AGENTS_WITH_AGENT + 1))
        case "$name" in
            debugger|frontend-developer|tdd-orchestrator)
                pass "$name keeps Agent tool (expected)"
                ;;
            *)
                fail "$name should NOT have Agent tool" "Agent tool found in frontmatter"
                ;;
        esac
    fi
done

if [[ $AGENTS_WITH_AGENT -eq 3 ]]; then
    pass "Exactly 3 agents have Agent tool"
else
    fail "Exactly 3 agents have Agent tool" "found $AGENTS_WITH_AGENT"
fi

# ── These 6 agents should have readonly: true ───────────────────────────────

for agent in backend-architect code-reviewer security-auditor performance-engineer cloud-architect database-architect; do
    agent_file="$AGENTS_DIR/${agent}.md"
    if awk '/^---$/{n++; next} n==1 && /readonly: true/{print "yes"; exit}' "$agent_file" | grep -q yes; then
        pass "$agent has readonly: true"
    else
        fail "$agent has readonly: true" "missing readonly frontmatter"
    fi
done

# ── security-auditor should NOT have Bash tool ──────────────────────────────

has_bash=$(awk '/^---$/{n++; next} n==1 && /- Bash/{print "yes"; exit}' "$AGENTS_DIR/security-auditor.md")
if [[ "$has_bash" == "yes" ]]; then
    fail "security-auditor lacks Bash tool" "Bash tool found in frontmatter"
else
    pass "security-auditor lacks Bash tool"
fi

# ── docs-architect should NOT have readonly (writes docs) ───────────────────

has_readonly=$(awk '/^---$/{n++; next} n==1 && /readonly: true/{print "yes"; exit}' "$AGENTS_DIR/docs-architect.md")
if [[ "$has_readonly" == "yes" ]]; then
    fail "docs-architect is NOT readonly" "readonly: true found (should be absent)"
else
    pass "docs-architect is NOT readonly (writes docs)"
fi
test_summary
)
group_status=$?
set -e
record_group agent-permissions-audit "$group_status"

(( group_failures == 0 ))
