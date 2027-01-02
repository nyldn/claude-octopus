#!/usr/bin/env bash
# Regression tests for workflow terminal-state and skill metadata contracts.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TEST_TMP_DIR="/tmp/octopus-tests-$$"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Workflow Meta Contracts"

DELIVER="$PROJECT_ROOT/skills/flow-deliver/SKILL.md"
DEVELOP="$PROJECT_ROOT/skills/flow-develop/SKILL.md"
DISCOVER="$TEST_TMP_DIR/discover-contract.md"
read_claude_skill_contract flow-discover > "$DISCOVER"
DOCTOR="$PROJECT_ROOT/skills/skill-doctor/SKILL.md"
SECURITY_AUDIT="$PROJECT_ROOT/skills/octopus-security-audit/SKILL.md"
UI_UX_DESIGN="$PROJECT_ROOT/skills/octopus-ui-ux-design/SKILL.md"
CLAUDE_UI_UX_DESIGN="$PROJECT_ROOT/.claude/skills/skill-ui-ux-design/SKILL.md"
UI_UX_DESIGNS=("$UI_UX_DESIGN" "$CLAUDE_UI_UX_DESIGN")
VERIFY_GATE="$PROJECT_ROOT/skills/skill-verification-gate/SKILL.md"
ENFORCEMENT="$PROJECT_ROOT/skills/blocks/enforcement-patterns.md"
FABLE_RUNTIME="$PROJECT_ROOT/scripts/lib/fable5.sh"
CLAUDE_SDK_SHIM="$PROJECT_ROOT/scripts/helpers/claude-sdk-exec.sh"

delivery_block=$(sed -n '/^## Post-Delivery: Route to Ship/,/^\*\*Ready to validate!/p' "$DELIVER")
test_case "Review-only delivery stops without entering the shipping state"
if grep -q "route according to the user's explicit" <<< "$delivery_block" &&
   grep -q '^\- \*\*Ship requested:\*\*' <<< "$delivery_block" &&
   grep -q '^\- \*\*Branch wrap-up requested:\*\*' <<< "$delivery_block" &&
   grep -q '^\- \*\*Review only:\*\*' <<< "$delivery_block" &&
   grep -q 'Do not update the project' <<< "$delivery_block" &&
   grep -q 'Run this block only when the user explicitly requested shipping' <<< "$delivery_block" &&
   grep -q 'Read .*skill-ship/SKILL.md' <<< "$delivery_block" &&
   ! grep -q '^Suggest:' <<< "$delivery_block"; then
    test_pass
else
    test_fail "Post-Delivery must explicitly keep review-only requests out of shipping"
fi

develop_block=$(sed -n '/^## Post-Development: Checkpoint/,/^## /p' "$DEVELOP")
test_line=$(grep -n 'fresh targeted tests' <<< "$develop_block" | head -1 | cut -d: -f1 || true)
checkpoint_line=$(grep -n '^git tag ' <<< "$develop_block" | head -1 | cut -d: -f1 || true)
develop_complete_line=$(grep -n 'update_state' <<< "$develop_block" | head -1 | cut -d: -f1 || true)

test_case "Development verifies and checkpoints before completion state"
if [[ -n "$test_line" && -n "$checkpoint_line" && -n "$develop_complete_line" ]] &&
   (( test_line < checkpoint_line && checkpoint_line < develop_complete_line )); then
    test_pass
else
    test_fail "Post-Development must require fresh targeted tests and a checkpoint before update_state"
fi

for skill_root in .claude/skills skills codex-skills; do
    test_case "$skill_root Visual Feedback routes new components to Develop"
    feedback="$PROJECT_ROOT/$skill_root/skill-visual-feedback/SKILL.md"
    continuation=$(sed -n 's/^→ Use \(flow-[a-z-]*\) to implement the component$/\1/p' "$feedback")
    if [[ "$continuation" == flow-develop && -f "$PROJECT_ROOT/$skill_root/$continuation/SKILL.md" ]] &&
        grep -Fxq "### With $continuation" "$feedback"; then
        test_pass
    else
        test_fail "Visual Feedback points to a missing or incorrect development workflow: $continuation"
    fi
done

discover_block=$(sed -n '/^## Post-Discovery: State Update/,/^## /p' "$DISCOVER")

extract_bash_fence() {
    awk '
        /^```bash$/ { if (!inside) { inside=1; next } }
        inside && /^```$/ { exit }
        inside { print }
    '
}
# Run the documented Status recipes from projects outside the installed plugin.
status_legacy_project="$TEST_TMP_DIR/status legacy project"
status_workflow_project="$TEST_TMP_DIR/status workflow project"
status_empty_project="$TEST_TMP_DIR/status empty project"
status_incomplete_project="$TEST_TMP_DIR/status incomplete project"
status_home="$TEST_TMP_DIR/status home"
status_plugin="$status_home/.claude-octopus/plugin"
status_data="$TEST_TMP_DIR/status plugin data"
mkdir -p "$status_legacy_project/.octo" "$status_workflow_project" \
    "$status_empty_project" "$status_incomplete_project/.octo" "$status_plugin"
ln -s "$PROJECT_ROOT/scripts" "$status_plugin/scripts"
ln -s "$PROJECT_ROOT/bin" "$status_plugin/bin"
cat > "$status_legacy_project/.octo/STATE.md" <<'EOF'
**Schema:** 1.0
**Last Updated:** 2026-11-24T00:00:00Z
**Current Phase:** 2
**Current Position:** define-fixture
**Status:** in_progress
EOF
printf '%s\n' '# Fixture roadmap' > "$status_legacy_project/.octo/ROADMAP.md"

# An explicit project root in the caller must not select a different checkout.
# Seed valid workflow state even in the legacy checkout to verify precedence.
status_workflow_file=""
for status_project in "$status_legacy_project" "$status_workflow_project"; do
    status_workflow_file=$(
        cd "$status_project"
        export CLAUDE_PLUGIN_DATA="$status_data"
        unset OCTOPUS_WORKFLOW_STATE_DIR OCTOPUS_STATE_PROJECT_ROOT
        "$status_plugin/scripts/state-manager.sh" init_state >/dev/null
        "$status_plugin/scripts/state-manager.sh" set_current_workflow flow-develop develop >/dev/null
        "$status_plugin/bin/octopus" state-path
    )
done

run_status_recipe() (
    cd "$1" || exit 1
    shift
    unset OCTOPUS_WORKFLOW_STATE_DIR
    HOME="$status_test_home" CLAUDE_PLUGIN_ROOT="$status_claude" CODEX_PLUGIN_ROOT="$status_codex" \
        CLAUDE_PLUGIN_DATA="$status_data" OCTOPUS_STATE_PROJECT_ROOT="$status_empty_project" \
        bash -euc "$1"
)

for status_skill in .claude/skills/skill-status skills/skill-status codex-skills/skill-status; do
    status_file="$PROJECT_ROOT/$status_skill/SKILL.md"
    status_recipe=$(sed -n '/^### Phase 1:/,/^### Phase 2:/p' "$status_file" | extract_bash_fence)
    status_roadmap=$(sed -n '/^### Phase 2:/,/^### Phase 3:/p' "$status_file" | extract_bash_fence)
    for status_source in claude codex default; do
        status_claude="" status_codex="" status_test_home="$TEST_TMP_DIR"
        case "$status_source" in
            claude) status_claude="$status_plugin" ;;
            codex) status_codex="$status_plugin" ;;
            default) status_test_home="$status_home" ;;
        esac

        test_case "$status_skill prefers existing project state ($status_source)"
        if status_output=$(run_status_recipe "$status_legacy_project" "$status_recipe" 2>&1) &&
            grep -Fxq 'current_position=define-fixture' <<< "$status_output" &&
            grep -Fxq 'status=in_progress' <<< "$status_output"; then
            test_pass
        else
            test_fail "Installed status helper did not read project state: $status_output"
        fi

        test_case "$status_skill reads checkout workflow state without .octo ($status_source)"
        if status_output=$(run_status_recipe "$status_workflow_project" "$status_recipe" 2>&1) &&
            grep -Fxq 'Current Workflow: flow-develop' <<< "$status_output" &&
            grep -Fxq 'Current Phase: develop' <<< "$status_output" &&
            [[ ! -e "$status_workflow_project/.octo" ]]; then
            test_pass
        else
            test_fail "Installed status helper did not read workflow state: $status_output"
        fi
    done

    test_case "$status_skill distinguishes missing and incomplete project state"
    if ! status_output=$(run_status_recipe "$status_empty_project" "$status_recipe" 2>&1) &&
        [[ "$status_output" == 'No project initialized.' ]] &&
        ! status_output=$(run_status_recipe "$status_incomplete_project" "$status_recipe" 2>&1) &&
        [[ "$status_output" == 'Project state is missing from .octo/STATE.md.' ]]; then
        test_pass
    else
        test_fail "Unexpected status for missing or incomplete state: $status_output"
    fi

    test_case "$status_skill reads a roadmap only when available"
    if [[ -n "$status_roadmap" ]] &&
        status_output=$(run_status_recipe "$status_workflow_project" "$status_roadmap" 2>&1) &&
        [[ -z "$status_output" ]] &&
        status_output=$(run_status_recipe "$status_legacy_project" "$status_roadmap" 2>&1) &&
        [[ "$status_output" == '# Fixture roadmap' ]]; then
        test_pass
    else
        test_fail "Unexpected roadmap result: $status_output"
    fi
done

printf '%s\n' '{broken json' > "$status_workflow_file"
for status_skill in .claude/skills/skill-status skills/skill-status codex-skills/skill-status; do
    status_file="$PROJECT_ROOT/$status_skill/SKILL.md"
    status_recipe=$(sed -n '/^### Phase 1:/,/^### Phase 2:/p' "$status_file" | extract_bash_fence)
    test_case "$status_skill fails on corrupt workflow state without classifying it as missing"
    if ! status_output=$(run_status_recipe "$status_workflow_project" "$status_recipe" 2>&1) &&
        [[ "$status_output" != *'No project initialized.'* ]] &&
        [[ "$status_output" != *'Current Workflow:'* ]] &&
        [[ $(cat "$status_workflow_file") == '{broken json' ]]; then
        test_pass
    else
        test_fail "Unexpected result for corrupt workflow state: $status_output"
    fi
done

test_case "Discovery delegates terminal writes to the recoverable run transaction"
discover_post_code=$(extract_bash_fence <<< "$discover_block")
if grep -Fq 'discovery-handoff.py" publish' <<< "$discover_post_code" &&
   grep -Fq 'Restore the discovery run ID' <<< "$discover_post_code" &&
   ! grep -q 'scripts/octo-state.sh\|cp \|mv ' <<< "$discover_post_code" &&
   grep -q 'restores them on failure' <<< "$(tr '\n' ' ' <<< "$discover_block")"; then
    test_pass
else
    test_fail "Discover terminal writes bypass the locked, recoverable handoff"
fi

test_case "Discovery terminal state requires an opted-in phase summary and preserves project goals"
discover_terminal=$(sed -n '/^## Terminal State/,/^\*\*Ready to research!/p' "$DISCOVER")
if grep -q '\.octo/phases/phase-1-summary\.md' <<< "$discover_terminal" &&
   grep -q 'Preserve .*\.octo/PROJECT\.md' <<< "$discover_terminal" &&
   grep -q 'OCTOPUS_PROJECT_PERSISTENCE=true' <<< "$discover_terminal"; then
    test_pass
else
    test_fail "Discover terminal state omitted the project persistence opt-in boundary"
fi

test_case "Discovery project persistence fails closed on every lifecycle write"
discover_pre=$(sed -n '/^## Pre-Discovery: Optional Project Persistence/,/^## /p' "$DISCOVER")
discover_pre_code=$(extract_bash_fence <<< "$discover_pre")
discover_post_code=$(extract_bash_fence <<< "$discover_block")
persistence_home="$TEST_TMP_DIR/persistence-home"
persistence_project="$TEST_TMP_DIR/persistence-project"
persistence_synthesis="$persistence_home/.claude-octopus/results/probe-synthesis-persistence-fixture.md"
mkdir -p "$persistence_home/.claude-octopus/plugin/scripts/helpers" "$persistence_project" "$(dirname "$persistence_synthesis")"
ln -s "$PROJECT_ROOT/scripts/state-manager.sh" "$persistence_home/.claude-octopus/plugin/scripts/state-manager.sh"
ln -s "$PROJECT_ROOT/scripts/helpers/discovery-handoff.py" "$persistence_home/.claude-octopus/plugin/scripts/helpers/discovery-handoff.py"
ln -s "$PROJECT_ROOT/scripts/helpers/discovery-project-complete.sh" "$persistence_home/.claude-octopus/plugin/scripts/helpers/discovery-project-complete.sh"
printf '%s\n' fixture > "$persistence_synthesis"
cat > "$persistence_home/.claude-octopus/plugin/scripts/octo-state.sh" <<'EOF'
#!/usr/bin/env bash
[[ "${1:-}" == "${OCTOPUS_TEST_FAIL_COMMAND:-}" ]] && exit 42
exit 0
EOF
chmod +x "$persistence_home/.claude-octopus/plugin/scripts/octo-state.sh"
cat > "$persistence_home/.claude-octopus/plugin/scripts/cp" <<'EOF'
#!/usr/bin/env bash
[[ "${OCTOPUS_TEST_FAIL_COMMAND:-}" == persist_summary ]] && exit 42
exec /bin/cp "$@"
EOF
chmod +x "$persistence_home/.claude-octopus/plugin/scripts/cp"

persistence_baseline_ok=true
for lifecycle_code in "$discover_pre_code" "$discover_post_code"; do
    fixture_stage=pre
    [[ "$lifecycle_code" != "$discover_post_code" ]] || fixture_stage=post
    if ! (
        cd "$persistence_project" || exit 1
        rm -rf .octo
        HOME="$persistence_home" \
        PATH="$persistence_home/.claude-octopus/plugin/scripts:$PATH" \
        OCTO_ROOT="$persistence_home/.claude-octopus/plugin" \
        OCTOPUS_PROJECT_PERSISTENCE=true \
        SYNTHESIS_FILE="$persistence_synthesis" \
        PERSISTENCE_STAGE="$fixture_stage" \
        RUN_ID=persistence-fixture \
        CLAUDE_PLUGIN_DATA="$persistence_home/workspace" \
        OCTOPUS_WORKFLOW_STATE_DIR="$persistence_home/workflow-state" \
        bash -c 'python3 "$OCTO_ROOT/scripts/helpers/discovery-handoff.py" begin "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" "$RUN_ID" || exit 1; if [[ "$PERSISTENCE_STAGE" == post ]]; then OCTOPUS_TEST_FAIL_COMMAND= python3 "$OCTO_ROOT/scripts/helpers/discovery-handoff.py" prepare "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" "$RUN_ID" || exit 1; fi; bash -c "$1"' _ "$lifecycle_code"
    ) >/dev/null 2>&1; then
        persistence_baseline_ok=false
        break
    fi
done

persistence_failed_closed=true
for lifecycle_case in init_project pre_update_state persist_summary post_update_state; do
    case "$lifecycle_case" in
        init_project) failure_command=init_project; lifecycle_code="$discover_pre_code" ;;
        pre_update_state) failure_command=update_state; lifecycle_code="$discover_pre_code" ;;
        persist_summary) failure_command=persist_summary; lifecycle_code="$discover_post_code" ;;
        post_update_state) failure_command=update_state; lifecycle_code="$discover_post_code" ;;
    esac
    fixture_stage=pre
    [[ "$lifecycle_code" != "$discover_post_code" ]] || fixture_stage=post
    if (
        cd "$persistence_project" || exit 1
        rm -rf .octo
        HOME="$persistence_home" \
        PATH="$persistence_home/.claude-octopus/plugin/scripts:$PATH" \
        OCTO_ROOT="$persistence_home/.claude-octopus/plugin" \
        OCTOPUS_PROJECT_PERSISTENCE=true \
        OCTOPUS_TEST_FAIL_COMMAND="$failure_command" \
        SYNTHESIS_FILE="$persistence_synthesis" \
        PERSISTENCE_STAGE="$fixture_stage" \
        RUN_ID=persistence-fixture \
        CLAUDE_PLUGIN_DATA="$persistence_home/workspace" \
        OCTOPUS_WORKFLOW_STATE_DIR="$persistence_home/workflow-state" \
        bash -c 'python3 "$OCTO_ROOT/scripts/helpers/discovery-handoff.py" begin "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" "$RUN_ID" || exit 1; if [[ "$PERSISTENCE_STAGE" == post ]]; then OCTOPUS_TEST_FAIL_COMMAND= python3 "$OCTO_ROOT/scripts/helpers/discovery-handoff.py" prepare "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" "$RUN_ID" || exit 1; fi; bash -c "$1"' _ "$lifecycle_code"
    ) >/dev/null 2>&1; then
        persistence_failed_closed=false
        break
    fi
done
if [[ "$persistence_baseline_ok" != "true" ]]; then
    test_fail "Discover persistence fixture never succeeds; failure injection would prove nothing"
elif [[ "$persistence_failed_closed" == "true" ]]; then
    test_pass
else
    test_fail "Discover persistence continued after $lifecycle_case failed"
fi

test_case "Doctor quick-reference commands use the resolved plugin root"
doctor_quick_ref=$(sed -n '/^## Quick Reference/,$p' "$DOCTOR")
if grep -q '\$OCTO_PLUGIN_ROOT/scripts/orchestrate\.sh.*doctor auth --verbose' <<< "$doctor_quick_ref" &&
   grep -q '\$OCTO_PLUGIN_ROOT/scripts/orchestrate\.sh.*doctor --json' <<< "$doctor_quick_ref" &&
   ! grep -q '`bash scripts/orchestrate\.sh' <<< "$doctor_quick_ref"; then
    test_pass
else
    test_fail "Doctor quick reference bypasses its plugin-root resolver"
fi

test_case "Security audit fallback matches the runtime safety contract"
runtime_default=$(env -u OCTOPUS_FABLE5_FALLBACK_MODEL bash -c \
    'log(){ :; }; source "$1"; fable5_fallback_model' _ "$FABLE_RUNTIME")
runtime_invalid=$(env OCTOPUS_FABLE5_FALLBACK_MODEL=claude-fable-5 bash -c \
    'log(){ :; }; source "$1"; fable5_fallback_model' _ "$FABLE_RUNTIME")
if [[ "$runtime_default" == "claude-opus-5" && "$runtime_invalid" == "claude-opus-5" ]] &&
   grep -q 'OCTOPUS_FABLE5_FALLBACK_MODEL' "$SECURITY_AUDIT" &&
   grep -q 'OCTOPUS_FABLE5_NO_RETRY=1' "$SECURITY_AUDIT" &&
   grep -qi 'reject.*claude-fable-5\|claude-fable-5.*reject' "$SECURITY_AUDIT" &&
   grep -q 'OCTOPUS_FABLE5_NO_RETRY.*!=.*"1"' "$CLAUDE_SDK_SHIM" &&
   grep -q '_is_fable "$fallback_model"' "$CLAUDE_SDK_SHIM"; then
    test_pass
else
    test_fail "Security audit fallback, runtime default, invalid-target guard, or no-retry path drifted"
fi

test_case "UI/UX workflow resolves dials and stops on failed preflight"
ui_contract_ok=true
for ui_skill in "${UI_UX_DESIGNS[@]}"; do
    ui_flat=$(tr '\n' ' ' < "$ui_skill")
    if ! grep -q 'explicit user answer takes precedence' "$ui_skill" ||
       ! grep -q 'skip the Dials question' <<< "$ui_flat" ||
       ! grep -q 'integers from 1 through 10' "$ui_skill" ||
       ! grep -Eq '^\| Corporate / enterprise .*\| 3 \| 2 \| 4 \|' "$ui_skill" ||
       ! grep -Eq '^\| Brutalist / maximal .*\| 9 \| 8 \| 6 \|' "$ui_skill" ||
       ! grep -q 'Only continue to Step 4 when preflight returns `READY`' <<< "$ui_flat"; then
        ui_contract_ok=false
        break
    fi
done
if [[ "$ui_contract_ok" == true ]]; then
    test_pass
else
    test_fail "UI/UX dial or preflight branches are incomplete"
fi

test_case "UI/UX comparison only offers completed variants and critique covers the design-taste dimensions"
variant_contract_ok=true
for ui_skill in "${UI_UX_DESIGNS[@]}" "$PROJECT_ROOT/codex-skills/octopus-ui-ux-design/SKILL.md"; do
    variants=$(sed -n '/^### STEP 4b:/,/^### STEP 5:/p' "$ui_skill")
    comparison=$(sed -n '/^For the comparison board,/,/^Offer one choice/p' <<< "$variants")
    critique=$(sed -n '/^Critique dimensions:/,/^For each issue found/p' "$ui_skill")
    if grep -Eq '3 Variants|VARIANT_[ABC]_|label: "Variant [ABC]"' <<< "$variants" ||
       grep -Eq 'Alpine Signal|Bold Industrial|Cobalt Editorial|#EDF6F3|Azeret Mono' <<< "$comparison" ||
       ! grep -Fq '${VARIANT_COUNT} Variants' <<< "$comparison" ||
       ! grep -Fq 'Variant ${VARIANT_NUMBER} (${VARIANT_PROVIDER})' <<< "$comparison" ||
       ! grep -Fxq '${VARIANT_RESULT}' <<< "$comparison" ||
       ! grep -Fq 'Omit failed, timed-out, or still-incomplete results.' <<< "$variants" ||
       ! grep -Eq '^\| 0 \|.*Step 5 in standard single-direction mode' <<< "$variants" ||
       ! grep -Eq '^\| 1 \|.*without opening a comparison menu' <<< "$variants" ||
       ! grep -Eq '^\| 2 or more \|.*choose from the usable variants' <<< "$variants" ||
       ! grep -Fq 'Offer one choice per displayed variant' <<< "$variants" ||
       ! grep -q '^```text$' <<< "$comparison" ||
       ! grep -q 'all five dimensions' "$ui_skill" ||
       [[ "$(grep -cE '^[1-5]\. (ACCESSIBILITY|PRACTICALITY|FIT|GAPS|SLOP)' <<< "$critique")" -ne 5 ]]; then
        variant_contract_ok=false
        break
    fi
done
if [[ "$variant_contract_ok" == true ]]; then
    test_pass
else
    test_fail "UI/UX comparison or five-dimension critique is incomplete in ${ui_skill#"$PROJECT_ROOT/"}"
fi

test_case "Design Shotgun admits and credits only explicitly selected provider routes"
shotgun_contract_ok=true
for ui_skill in "${UI_UX_DESIGNS[@]}" \
    "$PROJECT_ROOT/codex-skills/octopus-ui-ux-design/SKILL.md" \
    "$PROJECT_ROOT/portable-skills/octopus-ui-ux-design/SKILL.md" \
    "$PROJECT_ROOT/adapters/factory/skills/octopus-ui-ux-design/SKILL.md"; do
    variants=$(sed -n '/^### STEP 4b:/,/^### STEP 5:/p' "$ui_skill" | tr '\n' ' ')
    if ! grep -Fq 'readiness result, allowlist approval' <<< "$variants" ||
       ! grep -Fq 'explicitly select that provider' <<< "$variants" ||
       ! grep -Fq 'If fewer than three routes meet these conditions, use standard single-direction mode in Step 5.' <<< "$variants" ||
       ! grep -Fq 'Use the dispatch route as the source of the provider label.' <<< "$variants" ||
       ! grep -Fq 'Omit results whose provider route cannot be confirmed.' <<< "$variants" ||
       grep -Eq 'run_in_background: true|counting Claude as always available' <<< "$variants"; then
        printf 'Inconsistent provider routing or attribution in %s\n' "${ui_skill#"$PROJECT_ROOT/"}" >&2
        shotgun_contract_ok=false
    fi
done
if [[ "$shotgun_contract_ok" == true ]]; then
    test_pass
else
    test_fail "Design Shotgun can credit a provider that never received the brief"
fi

critique_fixture="$TEST_TMP_DIR/design critique"
mkdir -p "$critique_fixture"/{bin,config,plugin/scripts,tmp}
ln -s "$PROJECT_ROOT/scripts/lib" "$critique_fixture/plugin/scripts/lib"
for provider in codex agy; do
    printf '#!/bin/sh\nexit 0\n' > "$critique_fixture/bin/$provider"
    chmod +x "$critique_fixture/bin/$provider"
done
cat > "$critique_fixture/plugin/scripts/orchestrate.sh" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
[[ "$1" == spawn && "$2" == --response-file && "$5" == $'Design\nbrief' ]]
[[ "$OCTOPUS_SPAWN_ROLE" == advisor && "$OCTOPUS_CODEX_SANDBOX" == read-only ]]
printf '%s\n' "$4" >> "$CRITIQUE_CALLS"
printf 'response from %s\n' "$4" > "$3"
printf 'launcher log\n'
[[ "$4" != "$CRITIQUE_FAIL_PROVIDER" ]]
EOF
chmod +x "$critique_fixture/plugin/scripts/orchestrate.sh"
printf '%s\n' codex > "$critique_fixture/config/provider-allowlist"
printf '%s\n' agy > "$critique_fixture/config/provider-allowlist.fixture"

for ui_skill in "${UI_UX_DESIGNS[@]}" "$PROJECT_ROOT/codex-skills/octopus-ui-ux-design/SKILL.md"; do
    critique_recipe=$(sed -n '/^### STEP 5b:/,/^### /p' "$ui_skill" | extract_bash_fence)
    for allowed in '' claude 'codex agy'; do
        expected_calls=agy
        expected_result=$'\n### agy critique\n\nresponse from agy'
        case "$allowed" in
            claude) expected_calls="" expected_result="" ;;
            'codex agy') expected_calls=$'agy\ncodex' ;;
        esac
        calls="$critique_fixture/calls"
        : > "$calls"
        test_case "${ui_skill#"$PROJECT_ROOT/"} honors critique allowlist ${allowed:-from session}"
        if result=$(PATH="$critique_fixture/bin:$PATH" TMPDIR="$critique_fixture/tmp" \
            CLAUDE_PLUGIN_ROOT="" CODEX_PLUGIN_ROOT="$critique_fixture/plugin" \
            OCTOPUS_CONFIG_DIR="$critique_fixture/config" CLAUDE_CODE_SESSION_ID=fixture \
            OCTO_ALLOWED_PROVIDERS="$allowed" CRITIQUE_CALLS="$calls" \
            CRITIQUE_PROMPT=$'Design\nbrief' CRITIQUE_FAIL_PROVIDER=codex \
            bash -euc "$critique_recipe" 2>"$critique_fixture/stderr") &&
           [[ "$(sort "$calls")" == "$expected_calls" && "$result" == "$expected_result" ]] &&
           [[ -z "$(find "$critique_fixture/tmp" -name 'octo-design-critique.*' -print)" ]]; then
            test_pass
        else
            test_fail "Unexpected critique dispatch: calls=$(sort "$calls"), output=$result, stderr=$(cat "$critique_fixture/stderr")"
        fi
    done
done

test_case "UI/UX persistence atomically writes unique branch-scoped lineage"
persistence_contract_ok=true
for ui_skill in "${UI_UX_DESIGNS[@]}"; do
    persistence=$(sed -n '/^### STEP 8: Present Results and Persist/,/^\*\*Offer next steps:/p' "$ui_skill")
    lock_line=$(grep -nF 'exec 9>>"$LOCK_FILE"' <<< "$persistence" | head -1 | cut -d: -f1 || true)
    prior_line=$(grep -nF -- '--branch-designs="$RAW_BRANCH"' <<< "$persistence" | head -1 | cut -d: -f1 || true)
    temp_line=$(grep -n 'TEMP_PATH=.*mktemp' <<< "$persistence" | head -1 | cut -d: -f1 || true)
    write_guard_line=$(grep -nFx 'if ! (' <<< "$persistence" | head -1 | cut -d: -f1 || true)
    temp_check_line=$(grep -nF '[[ ! -s "$TEMP_PATH" ]]' <<< "$persistence" | head -1 | cut -d: -f1 || true)
    publish_line=$(grep -nF 'os.link(sys.argv[1], sys.argv[2])' <<< "$persistence" | head -1 | cut -d: -f1 || true)
    cleanup_line=$(grep -nFx 'cleanup_design_persistence' <<< "$persistence" | head -1 | cut -d: -f1 || true)
    if [[ -z "$lock_line" || -z "$prior_line" || -z "$temp_line" || -z "$write_guard_line" || -z "$temp_check_line" || -z "$publish_line" || -z "$cleanup_line" ]] ||
       ! (( lock_line < prior_line && prior_line < temp_line && temp_line < write_guard_line && write_guard_line < temp_check_line && temp_check_line < publish_line && publish_line < cleanup_line )) ||
       ! grep -Fq 'sha256sum' <<< "$persistence" ||
       ! grep -Fq 'shasum -a 256' <<< "$persistence" ||
       ! grep -Fq 'printf '\''%s'\'' "$RAW_BRANCH" | sha256sum' <<< "$persistence" ||
       ! grep -q 'no supported SHA-256 utility' <<< "$persistence" ||
       ! grep -Fq 'LOCK_FILE="${DESIGNS_DIR}/.${LOCK_DIGEST}.lineage.lock"' <<< "$persistence" ||
       grep -Fq 'LOCK_FILE="${DESIGNS_DIR}/.${BRANCH_KEY}.lineage.lock"' <<< "$persistence" ||
       ! grep -Fq 'flock -n 9' <<< "$persistence" ||
       ! grep -Fq 'lockf -s -t 0 9' <<< "$persistence" ||
       ! grep -q 'no supported file-lock utility' <<< "$persistence" ||
       ! grep -Fq 'LOCK_HELD=true' <<< "$persistence" ||
       ! grep -q 'another revision is being persisted' <<< "$persistence" ||
       grep -Fq 'mkdir "$LOCK_DIR"' <<< "$persistence" ||
       ! grep -q 'git_revision:' <<< "$persistence" ||
       ! grep -q 'supersedes:' <<< "$persistence" ||
       ! grep -q 'DESIGN_BODY' <<< "$persistence" ||
       ! grep -Fq 'mktemp "$DESIGNS_DIR/.design-XXXXXXXX"' <<< "$persistence" ||
       grep -Fq '> "$FILEPATH"' <<< "$persistence" ||
       ! grep -q 'identity-checked discovery recipe' <<< "$persistence" ||
       ! grep -Fq 'detached:<full-commit>' <<< "$persistence"; then
        persistence_contract_ok=false
        break
    fi
done
if [[ "$persistence_contract_ok" == true ]]; then
    test_pass
else
    test_fail "UI/UX persisted-design contract lacks a complete write, verification, or branch filter"
fi

run_documented_ui_persistence() {
    local test_home="$1"
    local design_body="$2"

    (
        cd "$PROJECT_ROOT"
        awk '
            /^### STEP 8: Present Results and Persist$/ { in_step = 1; next }
            in_step && /^```bash$/ { in_code = 1; next }
            in_code && /^```$/ { exit }
            in_code { print }
        ' "$CLAUDE_UI_UX_DESIGN" |
            env "HOME=${test_home}" "CLAUDE_PLUGIN_ROOT=$PROJECT_ROOT" \
                "USER=octopus-test" "DESIGN_BODY=${design_body}" bash
    )
}

test_case "UI/UX OS lock blocks live writers and recovers after SIGKILL"
lock_fixture="$TEST_TMP_DIR/ui-lock-runtime"
lock_home="$lock_fixture/home"
lock_ready="$lock_fixture/ready"
lock_branch=$(git -C "$PROJECT_ROOT" branch --show-current || true)
lock_revision=$(git -C "$PROJECT_ROOT" rev-parse HEAD)
if [[ -n "$lock_branch" ]]; then
    lock_raw_branch="$lock_branch"
else
    lock_raw_branch="detached:${lock_revision}"
fi
lock_designs_dir=$(cd "$PROJECT_ROOT" && env "HOME=$lock_home" bash scripts/helpers/design-storage-path.sh)
if command -v sha256sum >/dev/null 2>&1; then
    lock_digest=$(printf '%s' "$lock_raw_branch" | sha256sum | awk '{print $1}')
else
    lock_digest=$(printf '%s' "$lock_raw_branch" | shasum -a 256 | awk '{print $1}')
fi
lock_file="$lock_designs_dir/.${lock_digest}.lineage.lock"
mkdir -p "$lock_designs_dir"

(
    exec 9>"$lock_file" || exit 1
    if command -v flock >/dev/null 2>&1; then
        flock -n 9 || exit 1
    elif command -v lockf >/dev/null 2>&1; then
        lockf -s -t 0 9 || exit 1
    else
        exit 1
    fi
    : > "$lock_ready"
    while :; do
        # The child must not inherit fd 9; otherwise it could retain the lock
        # briefly after the holder is killed and make recovery timing flaky.
        sleep 1 9>&-
    done
) &
lock_holder_pid=$!

for lock_attempt in {1..50}; do
    [[ -f "$lock_ready" ]] && break
    sleep 0.1
done

set +e
lock_contention_output=$(run_documented_ui_persistence "$lock_home" "blocked design" 2>&1)
lock_contention_status=$?
set -e

kill -9 "$lock_holder_pid" 2>/dev/null || true
wait "$lock_holder_pid" 2>/dev/null || true

set +e
lock_recovery_output=$(run_documented_ui_persistence "$lock_home" "recovered design" 2>&1)
lock_recovery_status=$?
set -e
lock_document_count=$(find "$lock_designs_dir" -maxdepth 1 -type f -name '*.md' | wc -l | tr -d ' ')

if [[ -f "$lock_ready" ]] &&
   [[ "$lock_contention_status" -eq 1 ]] &&
   grep -q 'another revision is being persisted' <<< "$lock_contention_output" &&
   [[ "$lock_recovery_status" -eq 0 ]] &&
   grep -q 'Persisted design:' <<< "$lock_recovery_output" &&
   [[ "$lock_document_count" -eq 1 ]]; then
    test_pass
else
    test_fail "descriptor lock did not block a live writer or recover after SIGKILL"
fi

iron_law_count=$(grep -c '^NO COMPLETION CLAIMS WITHOUT FRESH VERIFICATION EVIDENCE$' "$VERIFY_GATE" || true)
test_case "Verification gate states its Iron Law exactly once"
if [[ "$iron_law_count" -eq 1 ]]; then
    test_pass
else
    test_fail "found $iron_law_count copies"
fi

synthesis_home="$TEST_TMP_DIR/verification-home"
synthesis_results="$synthesis_home/.claude-octopus/results"
mkdir -p "$synthesis_results"
printf '# Earlier synthesis\nEarlier findings.\n' > "$synthesis_results/probe-synthesis-older.md"
empty_synthesis="$synthesis_results/probe-synthesis-empty.md"
headings_synthesis="$synthesis_results/probe-synthesis-headings.md"
comment_synthesis="$synthesis_results/probe-synthesis-comment.md"
separators_synthesis="$synthesis_results/probe-synthesis-separators.md"
commented_separator_synthesis="$synthesis_results/probe-synthesis-commented-separator.md"
multiline_separator_synthesis="$synthesis_results/probe-synthesis-multiline-separator.md"
separator_then_finding_synthesis="$synthesis_results/probe-synthesis-separator-then-finding.md"
setext_synthesis="$synthesis_results/probe-synthesis-setext.md"
indented_setext_synthesis="$synthesis_results/probe-synthesis-indented-setext.md"
tabbed_setext_synthesis="$synthesis_results/probe-synthesis-tabbed-setext.md"
finding_after_setext_synthesis="$synthesis_results/probe-synthesis-finding-after-setext.md"
hash_text_synthesis="$synthesis_results/probe-synthesis-hash-text.md"
comment_heading_synthesis="$synthesis_results/probe-synthesis-comment-heading.md"
split_separator_synthesis="$synthesis_results/probe-synthesis-split-separator.md"
reference_only_synthesis="$synthesis_results/probe-synthesis-reference-only.md"
reference_followed_by_finding="$synthesis_results/probe-synthesis-reference-and-finding.md"
invalid_reference_synthesis="$synthesis_results/probe-synthesis-invalid-reference.md"
escaped_closing_bracket_synthesis="$synthesis_results/probe-synthesis-escaped-closing-bracket.md"
escaped_reference_synthesis="$synthesis_results/probe-synthesis-escaped-reference.md"
escaped_reference_destination="$synthesis_results/probe-synthesis-escaped-reference-destination.md"
escaped_reference_title="$synthesis_results/probe-synthesis-escaped-reference-title.md"
unterminated_reference_destination="$synthesis_results/probe-synthesis-unterminated-reference-destination.md"
unterminated_reference_title="$synthesis_results/probe-synthesis-unterminated-reference-title.md"
list_then_separator_synthesis="$synthesis_results/probe-synthesis-list-then-separator.md"
valid_synthesis="$synthesis_results/probe-synthesis-current [2].md"
literal_comment_synthesis="$synthesis_results/probe-synthesis-literal-comment.md"
indented_comment_synthesis="$synthesis_results/probe-synthesis-indented-comment.md"
indented_separator_synthesis="$synthesis_results/probe-synthesis-indented-separator.md"
indented_hidden_synthesis="$synthesis_results/probe-synthesis-indented-hidden.md"
empty_containers_synthesis="$synthesis_results/probe-synthesis-empty-containers.md"
empty_task_synthesis="$synthesis_results/probe-synthesis-empty-task.md"
empty_ordered_task_synthesis="$synthesis_results/probe-synthesis-empty-ordered-task.md"
empty_quoted_task_synthesis="$synthesis_results/probe-synthesis-empty-quoted-task.md"
task_finding_synthesis="$synthesis_results/probe-synthesis-task-finding.md"
commented_task_synthesis="$synthesis_results/commented-task.md"
multiline_comment_task_synthesis="$synthesis_results/multiline-comment-task.md"
task_after_comment_synthesis="$synthesis_results/task-after-comment.md"
tight_comment_task_synthesis="$synthesis_results/tight-comment-task.md"
padded_list_code_synthesis="$synthesis_results/padded-list-code.md"
padded_ordered_list_code_synthesis="$synthesis_results/padded-ordered-list-code.md"
literal_brackets_synthesis="$synthesis_results/probe-synthesis-literal-brackets.md"
quoted_comment_synthesis="$synthesis_results/probe-synthesis-quoted-comment.md"
closed_quote_comment_synthesis="$synthesis_results/probe-synthesis-closed-quote-comment.md"
nested_quote_comment_synthesis="$synthesis_results/probe-synthesis-nested-quote-comment.md"
quoted_rule_comment_synthesis="$synthesis_results/probe-synthesis-quoted-rule-comment.md"
quoted_finding_synthesis="$synthesis_results/probe-synthesis-quoted-finding.md"
empty_fence_synthesis="$synthesis_results/probe-synthesis-empty-fence.md"
empty_quoted_fence_synthesis="$synthesis_results/probe-synthesis-empty-quoted-fence.md"
closed_quote_synthesis="$synthesis_results/probe-synthesis-closed-quote.md"
quoted_fence_synthesis="$synthesis_results/probe-synthesis-quoted-fence.md"
fenced_finding_synthesis="$synthesis_results/probe-synthesis-fenced-finding.md"
tilde_finding_synthesis="$synthesis_results/probe-synthesis-tilde-finding.md"
: > "$empty_synthesis"
printf '# Current synthesis\n\n## Findings\n' > "$headings_synthesis"
printf '# Current synthesis\n<!-- Add findings here.\nThe template remains unfilled. -->\n## Findings <!-- heading comment -->\n' > "$comment_synthesis"
printf '# Current synthesis\n---\n* * *\n___\n' > "$separators_synthesis"
printf '# Findings\n--- <!-- pending findings -->\n' > "$commented_separator_synthesis"
printf '# Findings\n--- <!-- pending findings\nInternal draft text. -->\n' > "$multiline_separator_synthesis"
printf '# Findings\n--- <!-- author note\ncontinued --> Verified finding.\n' > "$separator_then_finding_synthesis"
printf 'Findings\n---\n\nMore\nfindings\n===\n' > "$setext_synthesis"
printf 'Pending\n    findings\n---\n' > "$indented_setext_synthesis"
printf 'Pending\n\tfindings\n===\n' > "$tabbed_setext_synthesis"
printf 'Pending\n    findings\n---\n\nVerified finding.\n' > "$finding_after_setext_synthesis"
printf '<!-- author note --> ####### Verified finding.\n' > "$hash_text_synthesis"
printf '<!-- note --> # Finding: authentication failed.\n' > "$comment_heading_synthesis"
printf '# Findings\n--<!-- note -->-\n' > "$split_separator_synthesis"
printf '# Findings\n[ref]: https://example.com\n[other ref]: <https://example.com> "Source title"\n' > "$reference_only_synthesis"
printf '# Findings\n[ref]: https://example.com\n[Verification failed][ref]\n' > "$reference_followed_by_finding"
printf '# Findings\n[ref]: https://example.com extra unquoted text\n' > "$invalid_reference_synthesis"
printf '%s\n' '# Findings' '[finding\]: https://example.com' > "$escaped_closing_bracket_synthesis"
printf '%s\n' '# Findings' '[finding\] detail]: https://example.com' \
    '[finding\\]: https://example.com' > "$escaped_reference_synthesis"
printf '%s\n' '# Findings' '[ref]: <https://example.com/a\>b>' > "$escaped_reference_destination"
printf '%s\n' '# Findings' '[ref]: https://example.com "A \"quoted\" title"' > "$escaped_reference_title"
printf '%s\n' '# Findings' '[ref]: <https://example.com\>' > "$unterminated_reference_destination"
printf '%s\n' '# Findings' '[ref]: https://example.com "Authentication failed\"' > "$unterminated_reference_title"
printf '# Findings\n- Verified finding.\n---\n' > "$list_then_separator_synthesis"
printf '# Current synthesis\n<!-- author note\ncontinued --> <!-- second note --> Verified finding without a trailing newline' > "$valid_synthesis"
printf '# Handling `<!--`\nVerified finding.\n' > "$literal_comment_synthesis"
printf '# Findings\n\n    <!-- Verified finding. -->\n' > "$indented_comment_synthesis"
printf '# Findings\n\n \t--- <!-- Authentication failed -->\n' > "$indented_separator_synthesis"
printf '# Findings\n\n   <!-- Pending findings.\n    Hidden draft notes.\n   -->\n    \n' > "$indented_hidden_synthesis"
printf '# Findings\n\n-\n1.\n>\n> - ## Pending\n' > "$empty_containers_synthesis"
printf '# Findings\n- [ ]\n' > "$empty_task_synthesis"
printf '# Findings\n1. [x]\n' > "$empty_ordered_task_synthesis"
printf '# Findings\n> - [X]   \n' > "$empty_quoted_task_synthesis"
printf '# Findings\n- [ ] Authentication failed.\n' > "$task_finding_synthesis"
printf '# Findings\n- [ ] <!-- pending -->\n' > "$commented_task_synthesis"
printf '# Findings\n> 1. [x] <!-- pending\n>    internal notes -->\n' > "$multiline_comment_task_synthesis"
printf '# Findings\n- [X] <!-- note --> Verified finding.\n' > "$task_after_comment_synthesis"
printf '# Findings\n- [ ]<!-- note -->\n' > "$tight_comment_task_synthesis"
printf '# Findings\n-    \n      # Verified finding.\n' > "$padded_list_code_synthesis"
printf '# Findings\n10.    \n        # Verified finding.\n' > "$padded_ordered_list_code_synthesis"
printf '# Findings\n[ ]\n' > "$literal_brackets_synthesis"
printf '# Findings\n> - <!-- Pending findings.\n>   Hidden draft notes. -->\n' > "$quoted_comment_synthesis"
printf '# Findings\n> <!-- Pending findings.\n\nVerified finding.\n' > "$closed_quote_comment_synthesis"
printf '# Findings\n> > <!-- Pending findings.\n> Verified finding.\n' > "$nested_quote_comment_synthesis"
printf '# Findings\n> --- <!-- Pending findings.\n\nVerified finding.\n' > "$quoted_rule_comment_synthesis"
list_comment="$synthesis_results/list-comment.md"
after_list_comment="$synthesis_results/after-list-comment.md"
after_quoted_list_comment="$synthesis_results/after-quoted-list-comment.md"
after_quote_code="$synthesis_results/after-quote-code.md"
html_after_finding="$synthesis_results/html-after-finding.md"
empty_html_synthesis="$synthesis_results/empty-html.md"
commented_html_synthesis="$synthesis_results/commented-html.md"
closing_tag_synthesis="$synthesis_results/closing-tag.md"
malformed_closing_tag_synthesis="$synthesis_results/malformed-closing-tag.md"
blank_entity_synthesis="$synthesis_results/blank-entity.md"
blank_entity_html_synthesis="$synthesis_results/blank-entity-html.md"
blank_entity_task_synthesis="$synthesis_results/blank-entity-task.md"
literal_entity_synthesis="$synthesis_results/literal-entity.md"
visible_entity_synthesis="$synthesis_results/visible-entity.md"
inline_html_synthesis="$synthesis_results/inline-html.md"
finding_after_html_synthesis="$synthesis_results/finding-after-html.md"
html_literal_synthesis="$synthesis_results/html-literal.md"
html_block_text_synthesis="$synthesis_results/html-block-text.md"
quoted_html_text_synthesis="$synthesis_results/quoted-html-text.md"
headings_after_html_synthesis="$synthesis_results/headings-after-html.md"
longest_reference="$synthesis_results/longest-reference.md"
overlong_reference="$synthesis_results/overlong-reference.md"
unicode_reference="$synthesis_results/unicode-reference.md"
empty_list_fence="$synthesis_results/empty-list-fence.md"
list_fence_finding="$synthesis_results/list-fence-finding.md"
list_indented_finding="$synthesis_results/list-indented-finding.md"
indented_list_comment="$synthesis_results/indented-list-comment.md"
list_continuation_code="$synthesis_results/list-continuation-code.md"
printf '# Findings\n- <!-- draft\n\n  Hidden note. -->\n' > "$list_comment"
printf '# Findings\n- <!-- draft\n\nVerified finding.\n' > "$after_list_comment"
printf '# Findings\n> 10. <!-- draft\n>     Hidden note.\n>\n> Verified finding.\n' > "$after_quoted_list_comment"
printf '# Findings\n> <!-- draft\n    # Verified finding.\n' > "$after_quote_code"
printf 'Verified finding.\n<div>\n---\n' > "$html_after_finding"
printf '# Findings\n<div></div>\n' > "$empty_html_synthesis"
printf '</span  >\n' > "$closing_tag_synthesis"
printf '%s\n' '</span note="Verified finding">' > "$malformed_closing_tag_synthesis"
printf '# Findings\n&nbsp; &#160; &#x00A0; &Tab;\n' > "$blank_entity_synthesis"
printf '# Findings\n<div><!-- note --> &ensp; &#32;</div>\n' > "$blank_entity_html_synthesis"
printf '# Findings\n> - [x] &nbsp; &#x20;\n' > "$blank_entity_task_synthesis"
printf '# Findings\n~~~text\n&nbsp;\n~~~\n' > "$literal_entity_synthesis"
printf '# Findings\n&amp;nbsp;\n' > "$visible_entity_synthesis"
printf '%s\n' '# Findings' '<div data-note="a > b">' '<!-- internal draft' 'notes -->' '</div>' > "$commented_html_synthesis"
printf '# Findings\n<div>Verified finding</div>\n' > "$inline_html_synthesis"
printf '# Findings\n<div><!-- note --></div>\n\nVerified finding.\n' > "$finding_after_html_synthesis"
printf '# Findings\n~~~html\n<div></div>\n~~~\n' > "$html_literal_synthesis"
printf '# Findings\n<div>\n# Verified finding.\n</div>\n' > "$html_block_text_synthesis"
printf '# Findings\n> <div>\n> # Verified finding.\n> </div>\n' > "$quoted_html_text_synthesis"
printf '# Findings\n<div>\n</div>\n\n# Pending\n' > "$headings_after_html_synthesis"
printf '# Findings\n- ~~~\n  ~~~\n' > "$empty_list_fence"
printf '# Findings\n1. ~~~\n   # Verified finding.\n   ~~~\n' > "$list_fence_finding"
printf '# Findings\n-     # Verified finding.\n' > "$list_indented_finding"
printf '# Findings\n-\n    <!-- Hidden note. -->\n' > "$indented_list_comment"
printf '# Findings\n-\n      # Verified finding.\n' > "$list_continuation_code"
printf '[%0999d]: https://example.com\n' 0 > "$longest_reference"
printf '[%01000d]: https://example.com\n' 0 > "$overlong_reference"
{
    printf '['
    for ((letter=0; letter<999; letter++)); do printf 'é'; done
    printf ']: https://example.com\n'
} > "$unicode_reference"
printf '# Findings\n> - Verified finding.\n---\n' > "$quoted_finding_synthesis"
printf '# Findings\n```text\n  \n```\n---\n' > "$empty_fence_synthesis"
printf '# Findings\n> > ~~~text\n> >\n> > ~~~\n' > "$empty_quoted_fence_synthesis"
printf '# Findings\n> ~~~\n---\n' > "$closed_quote_synthesis"
printf '# Findings\n> > ~~~text\n> > # Verified finding.\n> > ~~~\n' > "$quoted_fence_synthesis"
printf '# Findings\n```text\nVerified finding.\n```\n---\n' > "$fenced_finding_synthesis"
printf '# Findings\n~~~~text\n<!-- Literal finding -->\n~~~~\n---\n' > "$tilde_finding_synthesis"

verification_entries=(
    .claude/skills/skill-verification-gate
    skills/skill-verification-gate
    skills/skill-verify
    codex-skills/skill-verification-gate
    codex-skills/skill-verify
    portable-skills/skill-verification-gate
    portable-skills/skill-verify
    adapters/factory/skills/skill-verification-gate
    adapters/factory/skills/skill-verify
)
for entry in "${verification_entries[@]}"; do
    synthesis_section=$(sed -n '/^## Multi-Provider Context$/,/^## When to Apply$/p' "$PROJECT_ROOT/$entry/SKILL.md")
    test_case "$entry requires new synthesis for fresh completion and labels reuse"
    if grep -Fq 'this invocation wrote a new synthesis' <<< "$synthesis_section" &&
       grep -Fq 'Treat `Synthesis already exists`, a completed resume, and a cache hit as reuse.' <<< "$synthesis_section" &&
       grep -Fq 'report the result as reused evidence' <<< "$synthesis_section"; then
        test_pass
    else
        test_fail "the skill must distinguish a newly written synthesis from an existing result"
    fi
    synthesis_check=$(extract_bash_fence <<< "$synthesis_section")
    for rejected_path in "" "$synthesis_results/probe-synthesis-missing.md" "$empty_synthesis" \
        "$headings_synthesis" "$comment_synthesis" "$separators_synthesis" \
        "$commented_separator_synthesis" "$multiline_separator_synthesis" "$setext_synthesis" \
        "$indented_setext_synthesis" "$tabbed_setext_synthesis" "$indented_hidden_synthesis" \
        "$empty_containers_synthesis" "$empty_task_synthesis" "$empty_ordered_task_synthesis" \
        "$empty_quoted_task_synthesis" "$commented_task_synthesis" "$multiline_comment_task_synthesis" \
        "$quoted_comment_synthesis" "$empty_fence_synthesis" \
        "$empty_quoted_fence_synthesis" "$closed_quote_synthesis" "$reference_only_synthesis" \
        "$escaped_reference_synthesis" "$escaped_reference_destination" "$escaped_reference_title" \
        "$list_comment" "$longest_reference" "$unicode_reference" "$empty_list_fence" \
        "$indented_list_comment" "$empty_html_synthesis" "$commented_html_synthesis" \
        "$headings_after_html_synthesis" "$closing_tag_synthesis" "$blank_entity_synthesis" \
        "$blank_entity_html_synthesis" "$blank_entity_task_synthesis"; do
        rejected_name="${rejected_path##*/}"
        test_case "$entry synthesis gate rejects ${rejected_name:-an unspecified path}"
        if [[ -z "$synthesis_check" ]] ||
           HOME="$synthesis_home" SYNTHESIS_FILE="$rejected_path" bash -euo pipefail -c "$synthesis_check" >/dev/null 2>&1; then
            test_fail "the synthesis check was missing or accepted an invalid current path"
        else
            test_pass
        fi
    done
    for accepted_path in "$valid_synthesis" "$literal_comment_synthesis" "$indented_comment_synthesis" \
        "$indented_separator_synthesis" "$separator_then_finding_synthesis" "$hash_text_synthesis" \
        "$list_then_separator_synthesis" "$quoted_finding_synthesis" "$fenced_finding_synthesis" \
        "$tilde_finding_synthesis" "$finding_after_setext_synthesis" "$quoted_fence_synthesis" \
        "$task_finding_synthesis" "$task_after_comment_synthesis" "$tight_comment_task_synthesis" \
        "$padded_list_code_synthesis" "$padded_ordered_list_code_synthesis" \
        "$literal_brackets_synthesis" "$comment_heading_synthesis" \
        "$split_separator_synthesis" "$reference_followed_by_finding" "$invalid_reference_synthesis" \
        "$escaped_closing_bracket_synthesis" "$unterminated_reference_destination" "$unterminated_reference_title" \
        "$closed_quote_comment_synthesis" "$nested_quote_comment_synthesis" "$quoted_rule_comment_synthesis" \
        "$after_list_comment" "$after_quoted_list_comment" "$after_quote_code" "$html_after_finding" \
        "$overlong_reference" "$list_fence_finding" "$list_indented_finding" \
        "$list_continuation_code" "$inline_html_synthesis" "$finding_after_html_synthesis" \
        "$html_literal_synthesis" "$html_block_text_synthesis" "$quoted_html_text_synthesis" \
        "$malformed_closing_tag_synthesis" "$literal_entity_synthesis" "$visible_entity_synthesis"; do
        test_case "$entry synthesis gate accepts ${accepted_path##*/} with findings"
        if [[ -n "$synthesis_check" ]] &&
           HOME="$synthesis_home" SYNTHESIS_FILE="$accepted_path" bash -euo pipefail -c "$synthesis_check" >/dev/null 2>&1; then
            test_pass
        else
            test_fail "the synthesis check rejected the specified valid path"
        fi
    done
done

test_case "Enforcement pattern examples use language-tagged fences"
if awk '
    /^```/ {
        if (!inside && $0 == "```") bad = 1
        inside = !inside
    }
    END { exit (bad || inside) ? 1 : 0 }
' "$ENFORCEMENT"; then
    test_pass
else
    test_fail "found an untagged fenced code block"
fi

trigger_only_contracts=(
    'skill-intent-contract|Use when starting a complex or ambiguous task that risks scope drift'
    'skill-native-escalation-routing|Use when choosing native or multi-LLM handling for init, review, or security requests'
    'skill-review-response|Use when a reviewer, CI bot, or another AI leaves feedback to address'
    'skill-staged-review|Use when a PR or feature needs both specification and code-quality review'
    'skill-verification-gate|Use when about to declare work complete, fixed, passing, or done'
    'skill-verify|Use when a nontrivial change needs end-to-end verification before committing or shipping'
)

metadata_ok=true
for contract in "${trigger_only_contracts[@]}"; do
    skill=${contract%%|*}
    expected=${contract#*|}
    description=$(sed -n 's/^description: *"\(.*\)"$/\1/p' \
        "$PROJECT_ROOT/codex-skills/$skill/SKILL.md" | head -1 || true)
    if [[ "$description" != "$expected" ]]; then
        metadata_ok=false
        break
    fi
done

test_case "Trigger-only skill descriptions state when to use the skill"
if [[ "$metadata_ok" == true ]]; then
    test_pass
else
    test_fail "$skill description must be the exact trigger-only contract"
fi

for skill_root in skills .claude/skills codex-skills portable-skills adapters/factory/skills; do
    test_case "$skill_root: Audit can track progress without a task tool"
    audit_checklist=$(sed -n '/^#### Step 2: Create Audit Checklist$/,/^### Phase 3:/p' \
        "$PROJECT_ROOT/$skill_root/skill-audit/SKILL.md")
    if grep -q 'task tools available in this session' <<< "$audit_checklist" &&
       grep -q 'update the checklist in the conversation' <<< "$audit_checklist"; then
        test_pass
    else
        test_fail "Audit must offer a checklist fallback before execution"
    fi
done

test_summary
