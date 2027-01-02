#!/usr/bin/env bash
# Fixture variables are consumed by sourced runtime code.
# shellcheck disable=SC2034
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/test-flow-state-api.sh"

if [[ "${1:-}" != --c4-group ]]; then
    run_groups 'workflow-result
        workflow-method-contracts
        done-criteria
        gate-thresholds
        embrace-gate-failure-reason
        embrace-result-lookup' "$@"
fi

group_name=$2
prepare_group "$3"
shift 3
set +uo pipefail

case "$group_name" in
workflow-result)
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Workflow result gates"
test_case "native and generated workflow invocations validate their fresh reports"
if python3 "$SCRIPT_DIR/test-workflow-result.py"; then
    test_pass
else
    test_fail "workflow result gate regressions failed"
fi
test_summary
;;

workflow-method-contracts)
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=../helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Workflow method adaptation contracts"

ARCH="$PROJECT_ROOT/.claude/skills/skill-architecture/SKILL.md"
TDD="$PROJECT_ROOT/.claude/skills/skill-tdd/SKILL.md"
DEBUG="$PROJECT_ROOT/.claude/skills/skill-debug/SKILL.md"
PLAN="$PROJECT_ROOT/.claude/skills/skill-writing-plans/SKILL.md"
SLICE="$PROJECT_ROOT/.claude/skills/skill-work-slicing/SKILL.md"
DOMAIN="$PROJECT_ROOT/skills/blocks/domain-modeling.md"
CASES="$PROJECT_ROOT/data/evals/workflow-skill-cases.json"

test_case "architecture uses evidence, deletion test, caller example, and host-only default"
if grep -qi 'recent churn' "$ARCH" &&
   grep -qi 'concrete caller' "$ARCH" &&
   grep -qi 'zero additional provider dispatches' "$ARCH" &&
   grep -qi 'correlated alternatives' "$ARCH" &&
   grep -qi 'unknown family means unknown independence' "$ARCH"; then
    test_pass
else
    test_fail "architecture simplification or competing-design contract is incomplete"
fi

test_case "routine TDD is host-native and consolidation requires mutant evidence"
if grep -qi 'zero additional provider dispatches' "$TDD" &&
   grep -q '`mutant`' "$TDD" && grep -qi 'five isolated runs' "$TDD" &&
   ! grep -q 'orchestrate\.sh' "$TDD"; then
    test_pass
else
    test_fail "TDD still mandates dispatch or lacks behavior-led consolidation"
fi

test_case "host-native debug and TDD do not carry Codex enforced-dispatch metadata"
DEBUG_CODEX="$PROJECT_ROOT/skills/skill-debug/SKILL.md"
TDD_CODEX="$PROJECT_ROOT/skills/skill-tdd/SKILL.md"
if [[ ! -r "$DEBUG" || ! -r "$TDD" || ! -r "$DEBUG_CODEX" || ! -r "$TDD_CODEX" ]]; then
    test_fail "host-native workflow contract files are missing or unreadable"
elif ! grep -q '^execution_mode: enforced$' "$DEBUG" &&
     ! grep -q '^execution_mode: enforced$' "$TDD" &&
     ! grep -q 'This generated Codex skill preserves an enforced workflow contract' "$DEBUG_CODEX" &&
     ! grep -q 'This generated Codex skill preserves an enforced workflow contract' "$TDD_CODEX"; then
    test_pass
else
    test_fail "host-native methods still advertise an enforced Codex dispatch contract"
fi

test_case "debugging requires the symptom, bounded replay, and original scenario"
if grep -qi "user's observable symptom" "$DEBUG" &&
   grep -qi 'synchronization barrier' "$DEBUG" &&
   grep -qi 'original scenario' "$DEBUG" &&
   grep -qi 'inconclusive' "$DEBUG"; then
    test_pass
else
    test_fail "debug feedback-loop evidence is incomplete"
fi

test_case "domain definitions separate transport, access, billing, and contributions"
if grep -q '| provider |' "$DOMAIN" && grep -q '| entitlement |' "$DOMAIN" &&
   grep -q '| billing mode |' "$DOMAIN" && grep -q '| contribution |' "$DOMAIN" &&
   grep -qi 'does not prove' "$DOMAIN"; then
    test_pass
else
    test_fail "shared definitions collapse distinct routing evidence"
fi

test_case "planning records decision dependencies and safe claim semantics"
if grep -qi 'dependency graph' "$PLAN" && grep -qi 'atomic operation' "$PLAN" &&
   grep -qi 'read ownership back' "$PLAN" && grep -qi 'fabricate IDs' "$PLAN" &&
   grep -qi 'dependency cycle' "$SLICE"; then
    test_pass
else
    test_fail "decision dependency or claim rules are incomplete"
fi

check_writing_plans_contract() {
    awk '
        /^# Writing Plans$/ { body = 1 }
        body && /orchestrate\.sh|\/octo[:-]|\$flow-[[:alnum:]-]+/ { dispatch = 1 }
        body && /^### Execution Options$/ { section = "execution"; next }
        body && /^### Plan Storage$/ { section = "storage"; next }
        /^#+[[:space:]]/ { section = ""; next }
        section == "storage" && /plan-storage\.sh/ { storage_helper = 1 }
        section == "execution" && NF { $1 = $1; execution = execution " " $0 }
        section == "storage" && !storage_helper && NF { $1 = $1; storage = storage " " $0 }
        END {
            plan_first = "After presenting the plan, offer these options and wait for the user to choose an execution step."
            sequential = "1. **Sequential** — Carry out the tasks in this session after the user asks."
            read_only = "In read-only planning mode, show the draft in the conversation and say that it was not saved. Skip destination resolution and file writes in this mode."
            exit (!body || dispatch || !storage_helper ||
                  index(execution, " " plan_first) != 1 ||
                  !index(execution, " " sequential) ||
                  index(storage, " " read_only) != 1)
        }
    ' "$@"
}

test_case "Writing Plans can finish without dispatch or a saved artifact"
if (
    for tree in skills .claude/skills codex-skills portable-skills adapters/factory/skills; do
        plan_skill="$PROJECT_ROOT/$tree/skill-writing-plans/SKILL.md"
        if grep -Eq '(^execution_mode: enforced$|orchestrate_sh_executed|output_artifact_exists|preserves an enforced workflow contract)' "$plan_skill" ||
           ! check_writing_plans_contract "$plan_skill"; then
            printf '%s has an invalid plan-only completion or execution option\n' "$tree" >&2
            exit 1
        fi
        if sed 's/Skip destination resolution and file writes in this mode\./Resolve a destination and write the draft in this mode./' "$plan_skill" |
           check_writing_plans_contract; then
            printf '%s accepted a write during read-only planning\n' "$tree" >&2
            exit 1
        fi
        if sed 's/show the draft in the conversation/do not show the draft in the conversation/g' "$plan_skill" |
           check_writing_plans_contract; then
            printf '%s accepted withholding the read-only draft\n' "$tree" >&2
            exit 1
        fi
        if sed 's/wait for the user to choose/require the user to choose/' "$plan_skill" |
           check_writing_plans_contract ||
           sed 's/after the user asks\./immediately./' "$plan_skill" |
           check_writing_plans_contract; then
            printf '%s accepted execution without a user request\n' "$tree" >&2
            exit 1
        fi
        for invocation in '`$flow-develop`' '`/octo:develop`' '`/octo-develop`'; do
            # Preserve the required introduction so only the dispatch check rejects this fixture.
            if { cat "$plan_skill" && printf '\nBefore completing the plan, you must run %s.\n' "$invocation"; } |
               check_writing_plans_contract; then
                printf '%s accepted mandatory execution via %s\n' "$tree" "$invocation" >&2
                exit 1
            fi
        done
        if sed 's/^### Execution Options$/### Plan Execution Options/' "$plan_skill" |
           check_writing_plans_contract; then
            printf '%s accepted a missing execution options heading\n' "$tree" >&2
            exit 1
        fi
    done
); then test_pass; else test_fail "Writing Plans has an invalid plan-only contract"; fi

test_case "prototype is explicit, bounded, and registered"
prototype="$PROJECT_ROOT/.claude/skills/skill-prototype/SKILL.md"
if grep -q '^disable-model-invocation: true$' "$prototype" &&
   grep -qi 'deadline' "$prototype" && grep -qi 'read-only plan mode' "$prototype" &&
   jq -e '.skills | index("./skills/skill-prototype")' "$PROJECT_ROOT/.claude-plugin/plugin.json" >/dev/null; then
    test_pass
else
    test_fail "prototype invocation, budget, or registration contract is missing"
fi

test_case "portable acceptance fixture covers every approved case exactly once"
if jq -e '(.cases | length) == 50 and
          ([.cases[].id] | unique | length) == 50 and
          ([.cases[].id] | index("F01")) != null and
          ([.cases[].id] | index("R8-06")) != null and
          ([.cases[].id] | index("X04")) != null' "$CASES" >/dev/null; then
    test_pass
else
    test_fail "acceptance scenario fixture is incomplete or duplicated"
fi

test_case "test consolidation records comparable samples and keeps distinct coverage"
ledger="$PROJECT_ROOT/data/evals/workflow-test-consolidation.json"
if jq -e '.removed_tests == [] and .decision == "keep all existing tests" and
          (.measurements | length) == 3 and
          all(.measurements[]; (.baseline_ms | length) == 5 and
                               (.candidate_ms | length) == 5 and
                               (.review_trigger | type) == "boolean")' "$ledger" >/dev/null; then
    test_pass
else
    test_fail "consolidation decision lacks measured behavior evidence"
fi

test_case "shared references are shipped source files, not generated skill edits"
missing=""
for file in architecture-simplification.md debug-feedback-loop.md domain-modeling.md; do
    [[ -f "$PROJECT_ROOT/skills/blocks/$file" ]] || missing="$missing $file"
done
if [[ -z "$missing" ]]; then test_pass; else test_fail "missing references:$missing"; fi

# Exercise the real prompt builder; no model or external process dispatch.
source "$PROJECT_ROOT/scripts/lib/engineering-methods.sh"
test_case "method transport preserves literal task data and limits phase scope"
task=$'fix "expiry"; $(not-a-command)\nsecond line'
if [[ "$(octo_with_engineering_methods probe "$task")" == "$task" ]] &&
   [[ "$(octo_with_engineering_methods review "$task")" == *"$task" ]] &&
   [[ "$(octo_with_engineering_methods tangle "$task")" == *"Engineering method selection"* ]]; then
    test_pass
else
    test_fail "method contract was lost, altered task bytes, or entered research"
fi

test_case "missing method reference fails before returning a dispatch prompt"
saved_root="$_octo_methods_root"
_octo_methods_root="$PROJECT_ROOT/tests/nonexistent-method-root"
if octo_with_engineering_methods review "$task" >/dev/null 2>&1; then
    test_fail "missing method reference returned a usable prompt"
else
    test_pass
fi
_octo_methods_root="$saved_root"

test_case "fallback transport does not duplicate the method contract"
enriched="$(octo_with_engineering_methods tangle "$task")"
if [[ "$(octo_with_engineering_methods tangle "$enriched")" == "$enriched" ]]; then
    test_pass
else
    test_fail "fallback duplicated method instructions"
fi

test_case "selection contract is small and installed before context budgeting"
if [[ "$(wc -c < "$PROJECT_ROOT/skills/blocks/engineering-method-selection.md")" -lt 4096 ]] &&
   awk '/enhanced_prompt=\$\(octo_with_engineering_methods/ { injected=1 }
        /enhanced_prompt=\$\(enforce_context_budget/ { exit !injected }' "$PROJECT_ROOT/scripts/lib/spawn.sh"; then
    test_pass
else
    test_fail "contract too large or omitted from budgeted provider prompt"
fi

test_summary
;;

done-criteria)
# Tests for done-criteria.sh — compound task detection and DONE criteria injection
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "done-criteria.sh — compound task detection and DONE criteria injection"

HOOK="$PROJECT_ROOT/hooks/done-criteria.sh"
HOOKS_JSON="$PROJECT_ROOT/hooks/claude-hooks.json"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── File existence and permissions ────────────────────────────────────────────

if [[ -f "$HOOK" ]]; then
    pass "Hook script exists"
else
    fail "Hook script exists" "not found: $HOOK"
fi

if [[ -x "$HOOK" ]]; then
    pass "Hook script is executable"
else
    fail "Hook script is executable" "not executable"
fi

# ── Valid bash syntax ─────────────────────────────────────────────────────────

if bash -n "$HOOK" 2>/dev/null; then
    pass "Hook has valid bash syntax"
else
    fail "Hook has valid bash syntax" "syntax error"
fi

# ── Registered in hooks.json ──────────────────────────────────────────────────

if grep -q 'user-prompt-dispatch.sh' "$HOOKS_JSON" 2>/dev/null \
    && grep -q 'done-criteria.sh' "$PROJECT_ROOT/hooks/user-prompt-dispatch.sh" 2>/dev/null; then
    pass "Registered in hooks.json"
else
    fail "Registered in hooks.json" "done-criteria.sh not wired via user-prompt-dispatch.sh in hooks.json"
fi

if python3 -I -B - "$HOOKS_JSON" 2>/dev/null <<'PY_HOOKS'
import json, sys
with open(sys.argv[1]) as f:
    h = json.load(f)
h = h.get('hooks', h)
found = False
for entry in h.get('UserPromptSubmit', []):
    for hook in entry.get('hooks', []):
        if 'user-prompt-dispatch.sh' in hook.get('command', ''):
            found = True
sys.exit(0 if found else 1)
PY_HOOKS
then
    pass "Registered under UserPromptSubmit event"
else
    fail "Registered under UserPromptSubmit event" "user-prompt-dispatch.sh not under UserPromptSubmit"
fi

# ── Numbered list detection ───────────────────────────────────────────────────

if grep -q '[0-9]\+\[.)\]' "$HOOK" 2>/dev/null || grep -qE '\[0-9\]' "$HOOK" 2>/dev/null; then
    pass "Detects numbered list patterns"
else
    fail "Detects numbered list patterns" "no numbered list regex found"
fi

# ── Conjunction/verb patterns ─────────────────────────────────────────────────

if grep -q 'and\|then\|also\|additionally' "$HOOK" 2>/dev/null; then
    pass "Detects conjunction patterns (and/then/also)"
else
    fail "Detects conjunction patterns (and/then/also)" "missing conjunction detection"
fi

if grep -qE 'verb_pattern|add\|create\|fix\|update' "$HOOK" 2>/dev/null; then
    pass "Has action verb patterns for compound detection"
else
    fail "Has action verb patterns for compound detection" "missing verb patterns"
fi

# ── Bullet list detection ────────────────────────────────────────────────────

if grep -q 'bullet_count\|bullet' "$HOOK" 2>/dev/null; then
    pass "Detects bullet list patterns"
else
    fail "Detects bullet list patterns" "missing bullet detection"
fi

if grep -qE 'bullet_count.*-ge 2|>= *2' "$HOOK" 2>/dev/null; then
    pass "Requires 2+ bullets for compound detection"
else
    fail "Requires 2+ bullets for compound detection" "missing threshold"
fi

# ── Kill switch ───────────────────────────────────────────────────────────────

if grep -q 'OCTO_DONE_CRITERIA' "$HOOK" 2>/dev/null; then
    pass "Has OCTO_DONE_CRITERIA kill switch"
else
    fail "Has OCTO_DONE_CRITERIA kill switch" "missing kill switch"
fi

if grep -qE 'OCTO_DONE_CRITERIA.*on' "$HOOK" 2>/dev/null; then
    pass "Feature requires explicit 'on' opt-in"
else
    fail "Feature requires explicit 'on' opt-in" "opt-in gate not wired to on"
fi

test_case "ordinary prompts are silent by default"
output=$(printf '%s' '{"session_id":"ordinary","prompt":"fix the parser and then add regression tests for it"}' | HOME="$TEST_TMP_DIR/done-default" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" "$HOOK")
if [[ -z "$output" ]]; then
    test_pass
else
    test_fail "expected default silence, got: $output"
fi

test_case "explicit opt-in enables compound-task guidance"
output=$(printf '%s' '{"session_id":"opt-in","prompt":"fix the parser and then add regression tests for it"}' | HOME="$TEST_TMP_DIR/done-opt-in" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" OCTO_DONE_CRITERIA=on "$HOOK")
if [[ "$output" == *'completion criteria'* ]]; then
    test_pass
else
    test_fail "expected opt-in guidance, got: ${output:-<empty>}"
fi

# ── Timeout guard on stdin ────────────────────────────────────────────────────

if grep -q 'timeout.*cat' "$HOOK" 2>/dev/null; then
    pass "Has timeout guard on stdin read"
else
    fail "Has timeout guard on stdin read" "missing timeout guard"
fi

# ── Output format ────────────────────────────────────────────────────────────

if grep -q 'additionalContext' "$HOOK" 2>/dev/null; then
    pass "Returns additionalContext in JSON output"
else
    fail "Returns additionalContext in JSON output" "missing additionalContext"
fi

if grep -qi 'verifiable completion criteria\|completion criteria' "$HOOK" 2>/dev/null; then
    pass "Mentions verifiable completion criteria"
else
    fail "Mentions verifiable completion criteria" "missing criteria language"
fi

# ── Short prompt skip ─────────────────────────────────────────────────────────

if grep -qE '#prompt.*lt 30|\$\{#prompt\}.*-lt 30' "$HOOK" 2>/dev/null; then
    pass "Skips short prompts (< 30 chars)"
else
    fail "Skips short prompts (< 30 chars)" "missing short prompt guard"
fi

# ── No attribution references ────────────────────────────────────────────────

if grep -qi 'temm1e\|DONE Definition Engine' "$HOOK" 2>/dev/null; then
    fail "No attribution references" "found prohibited attribution"
else
    pass "No attribution references"
fi
test_summary
;;

gate-thresholds)
# Tests configurable quality gate thresholds (v8.19.0)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Configurable Quality Gate Thresholds"

# Combined search target (functions decomposed to lib/ in v9.7.7+)
ALL_SRC=$(mktemp)
cat "$PROJECT_ROOT/scripts/orchestrate.sh" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ALL_SRC" 2>/dev/null

test_gate_function_exists() {
    test_case "get_gate_threshold function exists"

    if grep -q "get_gate_threshold()" "$ALL_SRC"; then
        test_pass
    else
        test_fail "get_gate_threshold function not found"
    fi
}

test_gate_env_vars_defined() {
    test_case "Gate threshold env vars are defined"

    local found=true
    for var in OCTOPUS_GATE_PROBE OCTOPUS_GATE_GRASP OCTOPUS_GATE_TANGLE OCTOPUS_GATE_INK OCTOPUS_GATE_SECURITY; do
        if ! grep -q "$var" "$ALL_SRC"; then
            test_fail "Missing env var: $var"
            found=false
            break
        fi
    done

    if [[ "$found" == "true" ]]; then
        test_pass
    fi
}

test_gate_probe_default() {
    test_case "Probe phase default threshold is 50"

    if grep -q 'OCTOPUS_GATE_PROBE.*50' "$ALL_SRC"; then
        test_pass
    else
        test_fail "Probe default not 50"
    fi
}

test_gate_security_floor() {
    test_case "Security gate has floor enforcement"

    if grep -q 'Security floor\|security.*clamp\|threshold.*-lt 100' "$ALL_SRC"; then
        test_pass
    else
        test_fail "Security floor enforcement not found"
    fi
}

test_gate_alias_support() {
    test_case "Phase aliases (discover/define/develop/deliver) are supported"

    # Check directly in the get_gate_threshold function
    if grep -A 30 "get_gate_threshold()" "$ALL_SRC" | grep "discover\|define\|develop\|deliver" >/dev/null; then
        test_pass
    else
        test_fail "Phase aliases not found in get_gate_threshold"
    fi
}

test_gate_fallback() {
    test_case "Unknown phases fall back to QUALITY_THRESHOLD"

    if grep -A 65 "get_gate_threshold()" "$ALL_SRC" | grep "QUALITY_THRESHOLD" >/dev/null; then
        test_pass
    else
        test_fail "Fallback to QUALITY_THRESHOLD not found"
    fi
}

test_tangle_uses_gate_threshold() {
    test_case "validate_tangle_results uses get_gate_threshold"

    if grep -A 80 "validate_tangle_results()" "$ALL_SRC" | grep "get_gate_threshold" >/dev/null; then
        test_pass
    else
        test_fail "validate_tangle_results doesn't use get_gate_threshold"
    fi
}

test_dry_run_with_thresholds() {
    test_case "Dry-run works with threshold env vars"

    local output
    output=$(OCTOPUS_GATE_TANGLE=60 "$PROJECT_ROOT/scripts/orchestrate.sh" -n tangle "test" 2>&1)
    local exit_code=$?

    if [[ $exit_code -eq 0 ]]; then
        test_pass
    else
        test_fail "Dry-run failed: $exit_code"
    fi
}

test_gate_env_override() {
    test_case "Gate threshold env var override works"

    # Verify the env var pattern allows override
    if grep -q 'OCTOPUS_GATE_PROBE.*:-50' "$ALL_SRC" || \
       grep -q 'OCTOPUS_GATE_PROBE:-50' "$ALL_SRC"; then
        test_pass
    else
        test_fail "Env var override pattern not found"
    fi
}

# Run tests
test_gate_function_exists
test_gate_env_vars_defined
test_gate_probe_default
test_gate_security_floor
test_gate_alias_support
test_gate_fallback
test_tangle_uses_gate_threshold
test_dry_run_with_thresholds
test_gate_env_override

rm -f "$ALL_SRC"
test_summary
;;

embrace-gate-failure-reason)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "embrace debate gate provider failure reasons"

run_gate() (
    local scenario="$1" codex_mode="$2" claude_mode="${3:-ok}"
    local root="$TEST_TMP_DIR/$scenario"
    mkdir -p "$root/home" "$root/results" "$root/logs" "$root/workspace"
    export HOME="$root/home" WORKSPACE_DIR="$root/workspace"
    export RESULTS_DIR="$root/results" LOGS_DIR="$root/logs"
    export OCTOPUS_TASK_GROUP="$scenario" FIXTURE_ROOT="$root"

    cat > "$root/codex" <<EOF
#!/usr/bin/env bash
cat >/dev/null
case "$codex_mode" in
    stdout-quote)
        printf '%s\n' 'The provider documentation uses insufficient_quota as an example.'
        exit 1 ;;
    stdout-limit)
        printf '%s\n' "You've hit your session limit - try again in 2 hours."
        exit 1 ;;
esac
printf '%s\n' 'OpenAI Codex v0.150.0 (research preview)' '--------' 'user' 'review the change' >&2
case "$codex_mode" in
    usage-limit)
        printf '%s\n' "ERROR: You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at Nov 20th, 2026 12:27 AM." >&2 ;;
    other)
        printf '%s\n' 'ERROR: The model gpt-unknown does not exist or you do not have access to it.' >&2 ;;
esac
exit 1
EOF
    cat > "$root/claude" <<EOF
#!/usr/bin/env bash
prompt="\$(cat)"
if [[ "$claude_mode" == fail ]]; then
    printf '%s\n' 'ERROR: claude reported an internal server error' >&2
    exit 1
fi
if [[ "\$prompt" == *"Synthesize this Embrace"* ]]; then
    printf '%s' "\$prompt" > "\$FIXTURE_ROOT/synthesis-prompt"
    printf '%s\n' 'Gate verdict: PROCEED_WITH_RISKS. Codex did not participate.'
else
    printf '%s' "\$prompt" > "\$FIXTURE_ROOT/review-prompt"
    printf '%s\n' 'Verdict: PROCEED_WITH_RISKS' 'Blocking issues: none found in the context artifact.'
fi
EOF
    chmod 755 "$root/codex" "$root/claude"
    local context="$root/context.md"
    printf '%s\n' '# Develop summary' 'All slices implemented.' > "$context"

    source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"
    source "$PROJECT_ROOT/scripts/lib/secure.sh"
    source "$PROJECT_ROOT/scripts/lib/workflows.sh"

    if [[ "$scenario" == map-* ]]; then
        export OCTOPUS_PROJECT_DIR="$root/other-project"
        PROJECT_ROOT="$root/selected-project"
        mkdir -p "$PROJECT_ROOT" "$OCTOPUS_PROJECT_DIR"
        printf '%s\n' 'export function buildFixture() {}' > "$PROJECT_ROOT/build.mjs"
        printf '%s\n' 'export function unpublishedOutline() {}' > "$PROJECT_ROOT/draft.mjs"
        printf '%s\n' 'export function otherProject() {}' > "$OCTOPUS_PROJECT_DIR/other.mjs"
        if [[ "$scenario" != map-no-git ]]; then
            git -C "$PROJECT_ROOT" init -q || return 1
            git -C "$PROJECT_ROOT" add build.mjs || return 1
        fi
        if [[ "$scenario" == map-run-* ]]; then
            local run_worktree="$root/run" start
            local -a fixture_commit=(-c user.name=Test -c user.email=test@example.invalid -c core.hooksPath=/dev/null commit -qm fixture)
            context="$root/tangle-validation-7.md"
            [[ "$scenario" != map-run-isolated ]] || context="$root/tangle-validation-7-wave-2.md"
            mv "$root/context.md" "$context"
            mkdir -p "$PROJECT_ROOT/pkg" "$PROJECT_ROOT/sibling"
            printf '%s\n' 'export function packageCode() {}' > "$PROJECT_ROOT/pkg/a.mjs"
            printf '%s\n' 'export function siblingCode() {}' > "$PROJECT_ROOT/sibling/a.mjs"
            git -C "$PROJECT_ROOT" add pkg sibling || return 1
            git -C "$PROJECT_ROOT" "${fixture_commit[@]}" || return 1
            start=$(git -C "$PROJECT_ROOT" rev-parse HEAD) || return 1
            git -C "$PROJECT_ROOT" worktree add -q --detach "$run_worktree" || return 1
            case "$scenario" in
                map-run-isolated)
                    printf '%s\n' 'export function changedInRun() {}' > "$run_worktree/build.mjs"
                    git -C "$run_worktree" "${fixture_commit[@]}" -a || return 1
                    printf '%s\n' 'export function addedInRun() {}' > "$run_worktree/added.mjs"
                    rm "$run_worktree/pkg/a.mjs" ;;
                map-run-package) PROJECT_ROOT="$PROJECT_ROOT/pkg" ;;
                map-run-link)
                    rm -r "$run_worktree/pkg"
                    ln -s sibling "$run_worktree/pkg"
                    PROJECT_ROOT="$PROJECT_ROOT/pkg" ;;
                map-run-foreign)
                    # A clone shares the start commit. Inherited routing must not make it look like this repository.
                    run_worktree="$root/clone"
                    git clone -q "$PROJECT_ROOT" "$run_worktree" || return 1
                    export GIT_DIR="$PROJECT_ROOT/.git" GIT_WORK_TREE="$PROJECT_ROOT" ;;
            esac
            jq -n --arg worktree "$run_worktree" --arg start "$start" '{runWorktree:$worktree,sourceCommit:$start}' > "$root/.tangle-7-git.json"
            if [[ "$scenario" == map-run-newest ]]; then
                # Without a named file, the newest one may belong to another run.
                mv "$context" "$root/.tangle-7-git.json" "$RESULTS_DIR/" || return 1
                context=""
            fi
        fi
    fi

    log() { :; }
    classify_task() { printf 'standard\n'; }
    compute_dynamic_timeout() { printf '30\n'; }
    get_role_for_context() { printf 'reviewer\n'; }
    apply_persona() { printf '%s\n' "$2"; }
    load_earned_skills() { :; }
    build_provider_context() { :; }
    enforce_context_budget() {
        [[ "$codex_mode" != budget || "$3" != codex ]] || return 2
        printf '%s\n' "$1"
    }
    get_agent_model() { printf 'fixture-model\n'; }
    estimate_agent_call_cost() { printf '0.000000\n'; }
    check_provider_health() { return 0; }
    record_agent_call() { :; }
    get_agent_command() {
        local bin_path
        case "$1" in
            codex*) bin_path="$FIXTURE_ROOT/codex" ;;
            *) bin_path="$FIXTURE_ROOT/claude" ;;
        esac
        printf "'%s'\n" "${bin_path//\'/\'\\\'\'}"
    }
    build_provider_env() { PROVIDER_ENV_ARRAY=(); }
    run_with_timeout() { shift; "$@"; }
    stop_quota_watcher() { :; }
    update_agent_status() { :; }
    octo_estimate_tokens_for_file() { printf '0\n'; }
    write_agent_status() { :; }
    octo_provider_allowed() { [[ "$1" != agy ]]; }
    save_session_checkpoint() { :; }
    write_structured_decision() { :; }

    set +e
    OCTOPUS_PERSISTENCE_AVAILABLE=true CODEX_SUBAGENT_PREAMBLE="" \
        embrace_debate_gate develop-deliver 'Review delivery readiness' "$context" >"$root/gate.out" 2>&1
)

test_case "Embrace sends only the selected project's tracked map when enabled"
if OCTOPUS_REPO_MAP=1 OCTOPUS_EMBRACE_REPO_MAP=1 run_gate map-enabled other &&
   grep -Fq 'buildFixture' "$TEST_TMP_DIR/map-enabled/review-prompt" &&
   grep -Fq '<<<OCTO_REPO_MAP_UNTRUSTED_DATA>>>' "$TEST_TMP_DIR/map-enabled/review-prompt" &&
   ! grep -Eq 'otherProject|unpublishedOutline' "$TEST_TMP_DIR/map-enabled/review-prompt" &&
   ! grep -Fq '<<<OCTO_REPO_MAP_UNTRUSTED_DATA>>>' "$TEST_TMP_DIR/map-enabled/synthesis-prompt" &&
   OCTOPUS_REPO_MAP=1 OCTOPUS_EMBRACE_REPO_MAP='' run_gate map-default other &&
   OCTOPUS_REPO_MAP=0 OCTOPUS_EMBRACE_REPO_MAP=1 run_gate map-disabled other &&
   OCTOPUS_REPO_MAP=1 OCTOPUS_EMBRACE_REPO_MAP=1 run_gate map-no-git other &&
   [[ -s "$TEST_TMP_DIR/map-default/review-prompt" && -s "$TEST_TMP_DIR/map-disabled/review-prompt" &&
      -s "$TEST_TMP_DIR/map-no-git/review-prompt" ]] &&
   ! grep -Fq '<<<OCTO_REPO_MAP_UNTRUSTED_DATA>>>' \
       "$TEST_TMP_DIR"/map-{default,disabled,no-git}/review-prompt; then
    test_pass
else
    test_fail "unexpected repository map in the Embrace prompts"
fi

test_case "Embrace maps the Tangle run's committed changes within the selected directory"
export OCTOPUS_REPO_MAP=1 OCTOPUS_EMBRACE_REPO_MAP=1
if run_gate map-run-isolated other && run_gate map-run-package other &&
   run_gate map-run-link other && run_gate map-run-foreign other && run_gate map-run-newest other &&
   grep -Eq '^build\.mjs \[diff\]' "$TEST_TMP_DIR/map-run-isolated/review-prompt" &&
   grep -Fq 'addedInRun' "$TEST_TMP_DIR/map-run-isolated/review-prompt" &&
   grep -Fq 'pkg/a.mjs [deleted]' "$TEST_TMP_DIR/map-run-isolated/review-prompt" &&
   grep -Fq 'changedInRun' "$TEST_TMP_DIR/map-run-isolated/review-prompt" &&
   grep -Fq 'packageCode' "$TEST_TMP_DIR/map-run-package/review-prompt" &&
   ! grep -Fq 'siblingCode' "$TEST_TMP_DIR/map-run-package/review-prompt" &&
   [[ -s "$TEST_TMP_DIR/map-run-link/review-prompt" && -s "$TEST_TMP_DIR/map-run-foreign/review-prompt" ]] &&
   grep -Fq 'All slices implemented.' "$TEST_TMP_DIR/map-run-newest/review-prompt" &&
   ! grep -Fq '<<<OCTO_REPO_MAP_UNTRUSTED_DATA>>>' "$TEST_TMP_DIR"/map-run-{link,foreign,newest}/review-prompt; then
    test_pass
else
    test_fail "the gate did not map the selected part of the run's worktree"
fi
unset OCTOPUS_REPO_MAP OCTOPUS_EMBRACE_REPO_MAP

test_case "a codex usage-limit failure is named in the gate artifact and the synthesis prompt"
run_gate usage-limit usage-limit && rc=0 || rc=$?
artifact="$TEST_TMP_DIR/usage-limit/results/embrace-gate-develop-deliver-usage-limit.md"
synthesis_prompt="$TEST_TMP_DIR/usage-limit/synthesis-prompt"
reason='usage limit reached; try again at Nov 20th, 2026 12:27 AM'
if [[ "$rc" -eq 0 && -f "$artifact" && -f "$synthesis_prompt" ]] &&
   grep -Fxq "**Provider Statuses:** codex=failed (${reason}), agy=skipped, claude=ok" "$artifact" &&
   grep -Fxq "No output. Failure reason: ${reason}" "$artifact" &&
   grep -Fxq "Provider statuses: codex=failed (${reason}), agy=skipped, claude=ok" "$synthesis_prompt" &&
   grep -Fxq "[no output; failure reason: ${reason}]" "$synthesis_prompt"; then
    test_pass
else
    test_fail "rc=$rc statuses=$(grep -F 'Provider Statuses' "$artifact" 2>/dev/null || echo missing)"
fi

test_case "the failed seat's diagnostic is kept privately next to the gate artifact"
capture="$TEST_TMP_DIR/usage-limit/results/embrace-gate-develop-deliver-usage-limit-codex.stderr.log"
mode="$(stat -c '%a' "$capture" 2>/dev/null || stat -f '%Lp' "$capture" 2>/dev/null || true)"
if [[ "$mode" == 600 ]] && grep -q "^ERROR: You've hit your usage limit" "$capture" &&
   [[ ! -e "$TEST_TMP_DIR/usage-limit/results/embrace-gate-develop-deliver-usage-limit-claude.stderr.log" ]]; then
    test_pass
else
    test_fail "mode=$mode capture=$(tr '\n' '|' < "$capture" 2>/dev/null)"
fi

test_case "a non-quota codex failure reports the provider's error line"
run_gate other-error other && rc=0 || rc=$?
artifact="$TEST_TMP_DIR/other-error/results/embrace-gate-develop-deliver-other-error.md"
reason='Exit code 1: The model gpt-unknown does not exist or you do not have access to it.'
if [[ "$rc" -eq 0 ]] &&
   grep -Fxq "**Provider Statuses:** codex=failed (${reason}), agy=skipped, claude=ok" "$artifact" &&
   grep -Fxq "No output. Failure reason: ${reason}" "$artifact" &&
   ! grep -Fq 'usage limit' "$artifact"; then
    test_pass
else
    test_fail "rc=$rc statuses=$(grep -F 'Provider Statuses' "$artifact" 2>/dev/null || echo missing)"
fi

test_case "a gate whose every seat fails names each reason in its error"
run_gate all-failed usage-limit fail && rc=0 || rc=$?
gate_out="$TEST_TMP_DIR/all-failed/gate.out"
if [[ "$rc" -ne 0 && ! -e "$TEST_TMP_DIR/all-failed/results/embrace-gate-develop-deliver-all-failed.md" ]] &&
   grep -Fq 'produced no provider output: codex=failed (usage limit reached; try again at Nov 20th, 2026 12:27 AM), agy=skipped, claude=failed (Exit code 1: claude reported an internal server error)' "$gate_out"; then
    test_pass
else
    test_fail "rc=$rc output=$(tr '\n' '|' < "$gate_out" 2>/dev/null)"
fi

test_case "ordinary stdout from a failed seat cannot classify it as quota-limited"
run_gate stdout-quote stdout-quote && rc=0 || rc=$?
artifact="$TEST_TMP_DIR/stdout-quote/results/embrace-gate-develop-deliver-stdout-quote.md"
if [[ "$rc" -eq 0 && -s "$artifact" ]] &&
   ! grep -Fq 'terminal quota or auth error' "$artifact"; then
    test_pass
else
    test_fail "rc=$rc statuses=$(grep -F 'Provider Statuses' "$artifact" 2>/dev/null || echo missing)"
fi

test_case "a standalone terminal stdout session-limit message retains retry guidance"
run_gate stdout-limit stdout-limit && rc=0 || rc=$?
artifact="$TEST_TMP_DIR/stdout-limit/results/embrace-gate-develop-deliver-stdout-limit.md"
if [[ "$rc" -eq 0 && -s "$artifact" ]] &&
   grep -Fq 'codex=failed (usage limit reached; try again in 2 hours)' "$artifact"; then
    test_pass
else
    test_fail "rc=$rc statuses=$(grep -F 'Provider Statuses' "$artifact" 2>/dev/null || echo missing)"
fi

test_case "a context-budget rejection retains its reason before provider dispatch"
run_gate budget budget && rc=0 || rc=$?
artifact="$TEST_TMP_DIR/budget/results/embrace-gate-develop-deliver-budget.md"
if [[ "$rc" -eq 0 && -s "$artifact" ]] &&
   grep -Fq 'codex=failed (Prompt exceeded context budget)' "$artifact" &&
   grep -Fq '[no output; failure reason: Prompt exceeded context budget]' "$TEST_TMP_DIR/budget/synthesis-prompt"; then
    test_pass
else
    test_fail "rc=$rc statuses=$(grep -F 'Provider Statuses' "$artifact" 2>/dev/null || echo missing)"
fi

test_summary
;;

embrace-result-lookup)
# Embrace looks up phase artifacts in the session RESULTS_DIR. The lookup must
# return the newest match, and must survive a RESULTS_DIR containing a space.
# The previous helper read only its first argument (the alphabetically first,
# which for epoch-stamped names is the oldest) and re-split it unquoted.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "embrace result lookup"

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/workflows.sh"

OLD_EPOCH="1700000000"
NEW_EPOCH="1790000000"

make_results() {
    local dir="$1"
    mkdir -p "$dir"
    touch -t 202601010000 "$dir/probe-synthesis-${OLD_EPOCH}.md"
    touch -t 202609010000 "$dir/probe-synthesis-${NEW_EPOCH}.md"
}

test_case "the newest artifact wins, not the alphabetically first"
plain="$TEST_TMP_DIR/results"
make_results "$plain"
got="$(octo_newest_existing_file "$plain"/probe-synthesis-*.md)"
if [[ "$got" == "$plain/probe-synthesis-${NEW_EPOCH}.md" ]]; then
    test_pass
else
    test_fail "got ${got:-nothing}; expected probe-synthesis-${NEW_EPOCH}.md"
fi

test_case "a RESULTS_DIR containing a space still resolves"
spaced="$TEST_TMP_DIR/results dir"
make_results "$spaced"
got="$(octo_newest_existing_file "$spaced"/probe-synthesis-*.md)"
if [[ "$got" == "$spaced/probe-synthesis-${NEW_EPOCH}.md" ]]; then
    test_pass
else
    test_fail "got ${got:-nothing} for a directory with a space"
fi

test_case "no matching artifact prints nothing and fails"
empty="$TEST_TMP_DIR/empty"
mkdir -p "$empty"
set +e
got="$(octo_newest_existing_file "$empty"/probe-synthesis-*.md)"
rc=$?
set -e
if [[ -z "$got" && "$rc" -ne 0 ]]; then
    test_pass
else
    test_fail "unmatched glob returned '${got}' with rc=$rc"
fi

test_case "the debate gate and the phase lookups share the helper"
workflows_source="$(cat "$PROJECT_ROOT/scripts/lib/workflows.sh")"
if [[ "$workflows_source" == *'context_file=$(octo_newest_existing_file "${RESULTS_DIR}/${artifact_prefix}"*.md)'* ]] && \
   [[ "$workflows_source" != *'ls -t $expected_pattern'* ]] && \
   [[ "$workflows_source" != *'ls -t $pattern'* ]]; then
    test_pass
else
    test_fail "an embrace artifact lookup still expands an unquoted path"
fi

test_summary
;;
*)
    printf 'Unknown test group: %s\n' "$group_name" >&2
    exit 2
    ;;
esac
