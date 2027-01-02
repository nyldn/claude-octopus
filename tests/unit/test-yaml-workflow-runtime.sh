#!/usr/bin/env bash
# Fixture variables are consumed by sourced runtime code.
# shellcheck disable=SC2034
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/test-flow-state-api.sh"

if [[ "${1:-}" != --c4-group ]]; then
    run_groups 'yaml-workflow-runtime
        phases-1-2-3
        embrace-fail-fast' "$@"
fi

group_name=$2
prepare_group "$3"
shift 3
set +uo pipefail

case "$group_name" in
yaml-workflow-runtime)
# Regression checks for the YAML workflow runtime (scripts/lib/yaml-workflow.sh).
#
# Covers the v9.52.x embrace-flow defects:
#   1. Phase quality-gate thresholds parsed as empty (awk fallback missed the
#      nested quality_gate.threshold key) and the last phase bled into the
#      document-level quality_gates: block.
#   2. prompt_template blocks silently discarded when yq is not installed.
#   3. execute_workflow_phase/run_yaml_workflow stdout polluted by banners,
#      corrupting the synthesis-path handoff between phases.
#   4. Sequential (parallel: false) agents never awaited before synthesis.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
YAML_LIB="$PROJECT_ROOT/scripts/lib/yaml-workflow.sh"
EMBRACE_YAML="$PROJECT_ROOT/config/workflows/embrace.yaml"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

set +e

test_suite "yaml workflow runtime"

test_case "yaml-workflow.sh has valid bash syntax"
if bash -n "$YAML_LIB" 2>/dev/null; then
    test_pass
else
    test_fail "syntax error in yaml-workflow.sh"
fi

log() { :; }

# shellcheck source=/dev/null
source "$YAML_LIB"

test_case "a finished workflow releases the bridge ledger and a stale one is recovered"
ledger_result=$(
    export HOME="$TEST_TMP_DIR/bridge-home" OCTOPUS_AGENT_TEAMS_BRIDGE=enabled
    trap 'rm -rf "$HOME"' EXIT
    mkdir -p "$HOME/.claude-octopus/bridge" "$HOME/config/workflows"
    ledger="$HOME/.claude-octopus/bridge/run-ledger.json"
    # An older version may still be running. Its ledger is never touched.
    legacy="$HOME/.claude-octopus/bridge/task-ledger.json"
    printf '{"status":"running","workflow":"old","tasks":{"old-task":{"agent_id":"old-agent"}}}' > "$legacy"
    cp "$legacy" "$HOME/legacy.before"
    source "$PROJECT_ROOT/scripts/agent-teams-bridge.sh"
    parse_yaml_workflow() { return 0; }
    yaml_get_phases() { printf 'probe\n'; }
    handle_autonomy_checkpoint() { :; }
    sleep() { :; }
    CYAN="" NC="" PLUGIN_DIR="$HOME"
    execute_workflow_phase() { jq -r '.status + ":" + .workflow' "$ledger" >&3; echo /tmp/synthesis.md; }
    { run_yaml_workflow first prompt 2>/dev/null; } 3>&1
    jq -r .status "$ledger"
    execute_workflow_phase() { return 1; }
    run_yaml_workflow second prompt >/dev/null 2>&1
    jq -r '.status + ":" + .workflow' "$ledger"
    # The owner is the workflow subshell, not the orchestrator that started it.
    ( bridge_init_ledger child g; [[ "$(jq -r .owner_pid "$ledger")" != "$$" ]] && echo own-pid )
    bridge_init_ledger live g; bridge_init_ledger nested g || jq -r '.status + ":" + .workflow' "$ledger"
    # A run must not close a ledger another run has claimed.
    jq '.run_token = "other"' "$ledger" > "$ledger.new" && mv "$ledger.new" "$ledger"
    bridge_mark_workflow_complete || jq -r .status "$ledger"
    bridge_register_task foreign codex probe || jq -c .tasks "$ledger"
    # A refused run keeps working but never writes, even once the slot reopens.
    execute_workflow_phase() {
        jq '.status = "completed"' "$ledger" > "$ledger.new" && mv "$ledger.new" "$ledger"
        bridge_register_task refused codex probe; echo /tmp/refused.md
    }
    run_yaml_workflow refused prompt 2>/dev/null; jq -c '[.status, .tasks]' "$ledger"
    # A lock left by a dead workflow shell is cleared although its parent lives.
    ( _bridge_lock "$ledger" )
    OCTO_EVENT_LOCK_STALE_SECS=0 bridge_init_ledger after-crash g && jq -r .workflow "$ledger"
    # Agent IDs outlive the ledger, and storing one never touches it.
    ( _BRIDGE_RUN_TOKEN=""; bridge_store_agent_id late-task agent-1 )
    bridge_mark_workflow_complete; bridge_init_ledger successor g
    echo "$(bridge_get_agent_id late-task) $(jq -c .tasks "$ledger")"
    # IDs from older versions still resolve; only month-old ones are dropped.
    ids="$HOME/.claude-octopus/bridge/agent-ids.json"
    jq '.expired = {agent_id: "x", stored_at: (now - 2600000)}' "$ids" > "$ids.new" && mv "$ids.new" "$ids"
    bridge_store_agent_id newer agent-2
    echo "$(bridge_get_agent_id old-task) $(jq -c keys "$ids")"
    ( set -e; echo '{' > "$ids"; bridge_get_agent_id old-task )
    cmp -s "$legacy" "$HOME/legacy.before" && echo legacy-untouched
    # A live process that merely reused the owner's PID does not hold the ledger.
    jq '.owner_start = "another process"' "$ledger" > "$ledger.new" && mv "$ledger.new" "$ledger"
    bridge_init_ledger reused-pid g && jq -r .workflow "$ledger"
    # Simultaneous recoveries of one abandoned ledger and lock: exactly one wins.
    jq '.owner_pid = 99999999' "$ledger" > "$ledger.new" && mv "$ledger.new" "$ledger"
    ( _bridge_lock "$ledger" )
    export OCTO_EVENT_LOCK_STALE_SECS=0
    unset -f sleep
    for i in 1 2 3 4 5 6; do
        (
            bridge_init_ledger "racer$i" g && echo won >> "$HOME/won"
            : > "$HOME/raced.$i"
            # The winner must stay alive until every attempt has returned.
            for ((t = 0; t < 600; t++)); do
                [[ -e "$HOME/raced.1" && -e "$HOME/raced.2" && -e "$HOME/raced.3" &&
                   -e "$HOME/raced.4" && -e "$HOME/raced.5" && -e "$HOME/raced.6" ]] && break
                command sleep 0.1
            done
            [[ "$t" -lt 600 ]] || : > "$HOME/race-timed-out"
        ) >/dev/null 2>&1 &
    done
    wait
    [[ ! -e "$HOME/race-timed-out" ]] || echo "inconclusive: an attempt did not return within 60s"
    grep -c won "$HOME/won"
)
if [[ "$ledger_result" == $'running:first\n/tmp/synthesis.md\ncompleted\nfailed:second\nown-pid\nrunning:live\nrunning\n{}\n/tmp/refused.md\n["completed",{}]\nafter-crash\nagent-1 {}\nold-agent ["late-task","newer"]\nold-agent\nlegacy-untouched\nreused-pid\n1' ]]; then
    test_pass
else
    test_fail "unexpected ledger states: $ledger_result"
fi

# Force the awk fallback paths even when yq is installed on the host: the
# machines this bug bit had no yq, and the fallback must stand on its own.
# Shadow `command` so `command -v yq` fails inside the sourced functions.
# Also force `command -v codex` to fail: provider-availability tests below
# rely on codex being "not installed" (compensating with OPENAI_API_KEY
# where they need it available) — a host that happens to have the real
# codex binary on PATH must not change their outcome.
command() {
    if [[ "$1" == "-v" && ( "$2" == "yq" || "$2" == "codex" ) ]]; then
        return 1
    fi
    builtin command "$@"
}

test_case "awk fallback parses per-phase quality gate thresholds"
# Bash 3.2 floor (macOS /bin/bash 3.2.57) has no associative arrays: the
# subscript is evaluated arithmetically and the suite aborts with
# `probe: unbound variable` before reaching any runtime assertion.
threshold_failures=""
for pair in "probe=0.5" "grasp=0.75" "tangle=0.75" "ink=0.80"; do
    phase="${pair%%=*}"
    want="${pair#*=}"
    got=$(yaml_get_phase_config "$EMBRACE_YAML" "$phase" "threshold") || got="(empty)"
    if [[ "$got" != "$want" ]]; then
        threshold_failures+=" $phase=$got(want $want)"
    fi
done
if [[ -z "$threshold_failures" ]]; then
    test_pass
else
    test_fail "wrong thresholds:$threshold_failures"
fi

test_case "missing field returns non-zero so callers can default"
if yaml_get_phase_config "$EMBRACE_YAML" "probe" "no_such_field" >/dev/null; then
    test_fail "expected non-zero exit for missing field"
else
    test_pass
fi

test_case "awk fallback extracts prompt_template block scalars"
tpl=$(yaml_get_agent_prompt "$EMBRACE_YAML" "grasp" "claude")
if [[ "$tpl" == *"{{probe_synthesis}}"* && "$tpl" == *"consensus definition"* ]]; then
    test_pass
else
    test_fail "grasp/claude template missing expected content: $(printf '%s' "$tpl" | head -c 120)"
fi

test_case "prompt_template extraction scoped to requested phase+provider"
tpl_probe_codex=$(yaml_get_agent_prompt "$EMBRACE_YAML" "probe" "codex")
if [[ "$tpl_probe_codex" == *"technical implementation perspective"* \
      && "$tpl_probe_codex" != *"{{probe_synthesis}}"* ]]; then
    test_pass
else
    test_fail "probe/codex template wrong or bled across blocks"
fi

# ── execute_workflow_phase behavior (stubbed spawns) ─────────────────────────

trap 'rm -rf "$TEST_TMP_DIR"' EXIT INT TERM
RESULTS_DIR="$TEST_TMP_DIR/workflow results"
WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
PLUGIN_DIR="$PROJECT_ROOT"
mkdir -p "$RESULTS_DIR" "$WORKSPACE_DIR/.octo/agents"

CYAN="" GREEN="" MAGENTA="" NC="" _BOX_TOP="" _BOX_BOT=""
OCTOPUS_CONVERGENCE_ENABLED=false
TIMEOUT=30
OCTOPUS_YAML_DONE_WAIT=3

SPAWN_LOG="$TEST_TMP_DIR/spawn.log"
DEDUP_LOG="$TEST_TMP_DIR/dedup.log"
: > "$SPAWN_LOG"

# Stub the spawn/bridge/support surface used by execute_workflow_phase
fleet_dispatch_begin() { echo "fleet:begin" >> "$SPAWN_LOG"; }
fleet_dispatch_end() { echo "fleet:end" >> "$SPAWN_LOG"; }
bridge_update_current_phase() { :; }
bridge_inject_gate_task() { :; }
bridge_generate_phase_summary() { :; }
bridge_evaluate_gate() { return 0; }
bridge_mark_task_complete() { echo "bridge-complete:$1:$2" >> "$SPAWN_LOG"; }
refresh_provider_stats() { :; }
verify_result_integrity() { return 0; }
deduplicate_results() { printf '%s\n' "$@" >> "$DEDUP_LOG"; }
_ucfirst() { echo "$1"; }

# Each stubbed spawn writes its result + done marker after a short delay from
# a background process, and echoes that background PID (mirroring the real
# spawn contract). Sequential agents must be awaited for the file to exist at
# synthesis time.
spawn_agent_capture_pid() {
    local agent_type="$1" agent_prompt="$2" task_id="$3"
    echo "spawn:$agent_type:$task_id" >> "$SPAWN_LOG"
    printf '%s\n' "$agent_prompt" > "$TEST_TMP_DIR/prompt-${task_id}.txt"
    (
        sleep 1
        echo "output of $agent_type for $task_id" > "$RESULTS_DIR/${agent_type}-${task_id}.md"
        echo "0" > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
    ) &
    echo $!
}
spawn_agent() { spawn_agent_capture_pid "$@" >/dev/null; }

TEST_YAML="$TEST_TMP_DIR/mini.yaml"
cat > "$TEST_YAML" <<'EOF'
name: mini
description: "mini workflow"
version: "1.0.0"

phases:
  - name: alpha
    alias: alpha
    description: "Alpha phase"
    emoji: "A"
    agents:
      - provider: claude
        role: "Parallel worker"
        parallel: true
        prompt_template: |
          Parallel: {{prompt}}
      - provider: claude
        role: "Sequential finisher"
        parallel: false
        prompt_template: |
          Sequential: {{prompt}}
    quality_gate:
      threshold: 1.0

quality_gates:
  consensus:
    threshold: 0.75
EOF

test_case "phase stdout carries only the synthesis file path"
phase_stdout=$(execute_workflow_phase "$TEST_YAML" "alpha" "test prompt" "" "tg1" 2>/dev/null)
phase_rc=$?
if [[ $phase_rc -eq 0 && "$phase_stdout" == "$RESULTS_DIR/alpha-synthesis-tg1.md" && -f "$phase_stdout" ]]; then
    test_pass
else
    test_fail "rc=$phase_rc stdout='$phase_stdout'"
fi

test_case "phase synthesis contains both worker outputs with spaced result paths"
synthesis="$RESULTS_DIR/alpha-synthesis-tg1.md"
if grep -Fq "output of claude-sonnet for alpha-tg1-0" "$synthesis" \
   && grep -Fq "output of claude-sonnet for alpha-tg1-1" "$synthesis"; then
    test_pass
else
    test_fail "phase synthesis missing worker output: $(head -c 200 "$synthesis" 2>/dev/null)"
fi

test_case "deduplication receives each full spaced result path as one argument"
if diff -u <(printf '%s\n' "$RESULTS_DIR/claude-sonnet-alpha-tg1-0.md" "$RESULTS_DIR/claude-sonnet-alpha-tg1-1.md") \
    <(sort "$DEDUP_LOG"); then
    test_pass
else
    test_fail "unexpected deduplication arguments"
fi

test_case "completions recorded in bridge ledger"
if grep -q "bridge-complete:alpha-tg1-0:completed" "$SPAWN_LOG" \
   && grep -q "bridge-complete:alpha-tg1-1:completed" "$SPAWN_LOG"; then
    test_pass
else
    test_fail "bridge_mark_task_complete not called for all tasks: $(grep bridge-complete "$SPAWN_LOG" | tr '\n' ' ')"
fi

# ── same-phase sibling substitution (issue #944) ─────────────────────────────
# embrace.yaml's ink phase briefs its sequential synthesis agent with
# {{ink_codex}} / {{ink_agy}} — the outputs of the two parallel agents in the
# *same* phase, not a cross-phase variable like {{tangle_implementation}}.
# resolve_prompt_template never substituted those, so the synthesis agent
# received the literal placeholder text instead of its siblings' output.

BETA_YAML="$TEST_TMP_DIR/beta.yaml"
cat > "$BETA_YAML" <<'EOF'
name: beta-workflow
description: "same-phase sibling substitution"
version: "1.0.0"

phases:
  - name: beta
    alias: beta
    description: "Beta phase"
    emoji: "B"
    agents:
      - provider: codex
        role: "Quality review"
        parallel: true
        prompt_template: |
          Codex: {{prompt}}
      - provider: agy
        role: "Security review"
        parallel: true
        prompt_template: |
          Agy: {{prompt}}
      - provider: claude
        role: "Synthesis"
        parallel: false
        prompt_template: |
          Quality review: {{beta_codex}}
          Security review: {{beta_agy}}
    quality_gate:
      threshold: 1.0

quality_gates:
  consensus:
    threshold: 0.75
EOF

test_case "sequential agent prompt receives same-phase sibling outputs"
# Availability checks require a binary or an API key; the sandbox has
# neither codex nor agy installed, so fake the API keys to reach the spawn.
# Scoped to this subshell so it doesn't leak into later test cases.
beta_stdout=$(
    export "OPENAI_API_KEY=test-key" "ANTIGRAVITY_API_KEY=test-key"
    execute_workflow_phase "$BETA_YAML" "beta" "test prompt" "" "tg-sib" 2>/dev/null
)
beta_rc=$?
synthesis_prompt="$TEST_TMP_DIR/prompt-beta-tg-sib-2.txt"
if [[ $beta_rc -eq 0 \
      && -f "$synthesis_prompt" \
      && "$(cat "$synthesis_prompt")" == *"output of codex for beta-tg-sib-0"* \
      && "$(cat "$synthesis_prompt")" == *"output of agy for beta-tg-sib-1"* \
      && "$(cat "$synthesis_prompt")" != *"{{beta_codex}}"* \
      && "$(cat "$synthesis_prompt")" != *"{{beta_agy}}"* ]]; then
    test_pass
else
    test_fail "rc=$beta_rc prompt='$(cat "$synthesis_prompt" 2>/dev/null)'"
fi

test_case "sibling placeholder resolves by configured provider, not result-file prefix"
# claude's result-file prefix is "claude-sonnet" (agent_type), not "claude"
# (provider). A sibling placeholder like {{delta_claude}} must resolve via
# the configured provider name, or it never resolves for a claude sibling.
DELTA_YAML="$TEST_TMP_DIR/delta.yaml"
cat > "$DELTA_YAML" <<'EOF'
name: delta-workflow
description: "provider-name sibling substitution"
version: "1.0.0"

phases:
  - name: delta
    alias: delta
    description: "Delta phase"
    emoji: "D"
    agents:
      - provider: claude
        role: "First opinion"
        parallel: true
        prompt_template: |
          Claude: {{prompt}}
      - provider: codex
        role: "Synthesis"
        parallel: false
        prompt_template: |
          First opinion: {{delta_claude}}
    quality_gate:
      threshold: 1.0

quality_gates:
  consensus:
    threshold: 0.75
EOF
delta_stdout=$(
    export "OPENAI_API_KEY=test-key" "ANTIGRAVITY_API_KEY=test-key"
    execute_workflow_phase "$DELTA_YAML" "delta" "test prompt" "" "tg-provider" 2>/dev/null
)
delta_rc=$?
delta_prompt="$TEST_TMP_DIR/prompt-delta-tg-provider-1.txt"
if [[ $delta_rc -eq 0 \
      && -f "$delta_prompt" \
      && "$(cat "$delta_prompt")" == *"output of claude-sonnet for delta-tg-provider-0"* \
      && "$(cat "$delta_prompt")" != *"{{delta_claude}}"* ]]; then
    test_pass
else
    test_fail "rc=$delta_rc prompt='$(cat "$delta_prompt" 2>/dev/null)'"
fi

test_case "second sequential agent sees the first sequential agent's own output"
# Sibling gathering must reflect everything completed so far in the phase,
# not just the most recent parallel batch — otherwise a phase with two
# sequential agents in a row can never let the second reference the first.
IOTA_YAML="$TEST_TMP_DIR/iota.yaml"
cat > "$IOTA_YAML" <<'EOF'
name: iota-workflow
description: "two consecutive sequential agents"
version: "1.0.0"

phases:
  - name: iota
    alias: iota
    description: "Iota phase"
    emoji: "I"
    agents:
      - provider: codex
        role: "Parallel worker"
        parallel: true
        prompt_template: |
          Codex: {{prompt}}
      - provider: agy
        role: "First sequential agent"
        parallel: false
        prompt_template: |
          Parallel sibling: {{iota_codex}}
      - provider: claude
        role: "Second sequential agent"
        parallel: false
        prompt_template: |
          Parallel sibling: {{iota_codex}}
          First sequential sibling: {{iota_agy}}
    quality_gate:
      threshold: 1.0

quality_gates:
  consensus:
    threshold: 0.75
EOF
iota_stdout=$(
    export "OPENAI_API_KEY=test-key" "ANTIGRAVITY_API_KEY=test-key"
    execute_workflow_phase "$IOTA_YAML" "iota" "test prompt" "" "tg-iota" 2>/dev/null
)
iota_rc=$?
iota_prompt="$TEST_TMP_DIR/prompt-iota-tg-iota-2.txt"
if [[ $iota_rc -eq 0 \
      && -f "$iota_prompt" \
      && "$(cat "$iota_prompt")" == *"output of codex for iota-tg-iota-0"* \
      && "$(cat "$iota_prompt")" == *"output of agy for iota-tg-iota-1"* \
      && "$(cat "$iota_prompt")" != *"{{iota_codex}}"* \
      && "$(cat "$iota_prompt")" != *"{{iota_agy}}"* ]]; then
    test_pass
else
    test_fail "rc=$iota_rc prompt='$(cat "$iota_prompt" 2>/dev/null)'"
fi

test_case "tampered sibling result is excluded, not injected into the next prompt"
verify_result_integrity() {
    [[ "$1" == *"codex-"* ]] && return 1
    return 0
}
epsilon_rc=0
epsilon_out=$(
    export "OPENAI_API_KEY=test-key" "ANTIGRAVITY_API_KEY=test-key"
    execute_workflow_phase "$BETA_YAML" "beta" "test prompt" "" "tg-tamper" 2>&1
) || epsilon_rc=$?
verify_result_integrity() { return 0; }
if [[ $epsilon_rc -ne 0 ]]; then
    test_pass
else
    test_fail "expected the phase to halt when a sibling result fails integrity verification: $epsilon_out"
fi

test_case "unavailable-provider note survives the sib_providers rebuild"
# sib_providers/sib_outputs are rebuilt from spawned_tasks on every agent
# iteration (so a later agent can see an earlier one's output). A skipped
# provider never enters spawned_tasks, so without preserving it separately
# the rebuild would silently drop the "(unavailable)" note the very next
# iteration and its placeholder would go unresolved instead.
KAPPA_YAML="$TEST_TMP_DIR/kappa.yaml"
cat > "$KAPPA_YAML" <<'EOF'
name: kappa-workflow
description: "unavailable-provider note must survive the rebuild"
version: "1.0.0"

phases:
  - name: kappa
    alias: kappa
    description: "Kappa phase"
    emoji: "K"
    agents:
      - provider: codex
        role: "Parallel worker"
        parallel: true
        prompt_template: |
          Codex: {{prompt}}
      - provider: agy
        role: "Other parallel worker"
        parallel: true
        prompt_template: |
          Agy: {{prompt}}
      - provider: claude
        role: "Synthesis"
        parallel: false
        prompt_template: |
          Codex says: {{kappa_codex}}
          Agy says: {{kappa_agy}}
    quality_gate:
      threshold: 0.5

quality_gates:
  consensus:
    threshold: 0.75
EOF
kappa_stdout=$(
    export "ANTIGRAVITY_API_KEY=test-key"
    unset -v OPENAI_API_KEY 2>/dev/null || true
    execute_workflow_phase "$KAPPA_YAML" "kappa" "test prompt" "" "tg-kappa" 2>/dev/null
)
kappa_rc=$?
kappa_prompt="$TEST_TMP_DIR/prompt-kappa-tg-kappa-2.txt"
if [[ $kappa_rc -eq 0 \
      && -f "$kappa_prompt" \
      && "$(cat "$kappa_prompt")" == *"(codex unavailable — skipped this run)"* \
      && "$(cat "$kappa_prompt")" == *"output of agy for kappa-tg-kappa-1"* \
      && "$(cat "$kappa_prompt")" != *"{{kappa_codex}}"* \
      && "$(cat "$kappa_prompt")" != *"{{kappa_agy}}"* ]]; then
    test_pass
else
    test_fail "rc=$kappa_rc prompt='$(cat "$kappa_prompt" 2>/dev/null)'"
fi

test_case "sequential agent does not start while a parallel sibling is still running past its wait window"
# _yaml_wait_for_pids always returns 0, even when it gives up at its
# max_wait with a pid still alive (it has other bare, unchecked call sites
# under this file's set -e caller, so its contract can't change here). The
# sequential-agent wait must catch that itself instead of trusting it.
#
# _yaml_wait_for_pids is stubbed to an instant no-op rather than timed
# against a real sleeping agent, and the "still running" pid is a process
# launched directly at this test's own top level rather than backgrounded
# from inside the stub: whether `pid=$(spawn_agent_capture_pid ...)` itself
# blocks until a job it backgrounds completes is shell/environment-
# dependent (it does on some CI runners, not in every sandbox), so a job
# backgrounded *inside* that command substitution can already be dead by
# the time the check below runs. A pid from outside that boundary is alive
# regardless.
_theta_orig_spawn=$(declare -f spawn_agent_capture_pid)
_theta_orig_wait=$(declare -f _yaml_wait_for_pids)
_theta_orig_markers=$(declare -f _yaml_wait_for_done_markers)
# Stubbed to instant success too, so this test isolates the kill -0
# liveness check specifically (its name promise) rather than incidentally
# passing via the separate missing-.done-marker path — codex's stub below
# never writes a marker either way, since it must appear to run forever.
_yaml_wait_for_done_markers() { return 0; }
sleep 60 &
_theta_long_pid=$!
spawn_agent_capture_pid() {
    local agent_type="$1" agent_prompt="$2" task_id="$3"
    echo "spawn:$agent_type:$task_id" >> "$SPAWN_LOG"
    printf '%s\n' "$agent_prompt" > "$TEST_TMP_DIR/prompt-${task_id}.txt"
    if [[ "$agent_type" == "codex" ]]; then
        # Never writes a result or .done marker — this agent must appear to
        # still be running for the lifetime of this test case.
        echo "$_theta_long_pid"
    else
        # Only reached if the fix under test fails to halt the phase; spawn
        # for real so the test fails fast on the assertion below instead of
        # hanging.
        echo "output of $agent_type for $task_id" > "$RESULTS_DIR/${agent_type}-${task_id}.md"
        echo "0" > "$WORKSPACE_DIR/.octo/agents/${task_id}.done"
        echo $$
    fi
}
_yaml_wait_for_pids() { return 0; }
THETA_YAML="$TEST_TMP_DIR/theta.yaml"
cat > "$THETA_YAML" <<'EOF'
name: theta-workflow
description: "sibling still running past its wait window"
version: "1.0.0"

phases:
  - name: theta
    alias: theta
    description: "Theta phase"
    emoji: "T"
    agents:
      - provider: codex
        role: "Slow parallel worker"
        parallel: true
        prompt_template: |
          Codex: {{prompt}}
      - provider: claude
        role: "Synthesis"
        parallel: false
        prompt_template: |
          Synthesis: {{prompt}}
    quality_gate:
      threshold: 1.0

quality_gates:
  consensus:
    threshold: 0.75
EOF
theta_rc=0
theta_out=$(
    export "OPENAI_API_KEY=test-key"
    execute_workflow_phase "$THETA_YAML" "theta" "test prompt" "" "tg-theta" 2>&1
) || theta_rc=$?
kill "$_theta_long_pid" 2>/dev/null || true
wait "$_theta_long_pid" 2>/dev/null || true
eval "$_theta_orig_spawn"
eval "$_theta_orig_wait"
eval "$_theta_orig_markers"
if [[ $theta_rc -ne 0 && ! -f "$TEST_TMP_DIR/prompt-theta-tg-theta-1.txt" ]]; then
    test_pass
else
    test_fail "rc=$theta_rc (expected non-zero, and the sequential agent should never have been prompted): $theta_out"
fi

test_case "literal double-curly-brace text in prompt/previous_output does not false-positive halt"
# {{prompt}} and {{grasp_consensus}}/{{tangle_implementation}} substitute raw
# text verbatim (a user's own request, or a prior phase's AI output). If that
# text happens to quote a Jinja/Helm/GH Actions template, it must not be
# mistaken for one of this mechanism's own unresolved {{<phase>_<provider>}}
# sibling placeholders.
ETA_YAML="$TEST_TMP_DIR/eta.yaml"
cat > "$ETA_YAML" <<'EOF'
name: eta-workflow
description: "literal curly braces must not false-positive"
version: "1.0.0"

phases:
  - name: eta
    alias: eta
    description: "Eta phase"
    emoji: "E"
    agents:
      - provider: claude
        role: "Synthesis"
        parallel: false
        prompt_template: |
          {{prompt}}
    quality_gate:
      threshold: 1.0

quality_gates:
  consensus:
    threshold: 0.75
EOF
literal_prompt='Explain this Helm snippet: {{ .Release.Name }} and this GH Actions expr: ${{ secrets.TOKEN }}'
if execute_workflow_phase "$ETA_YAML" "eta" "$literal_prompt" "" "tg-literal" >/dev/null 2>&1; then
    test_pass
else
    test_fail "literal {{...}} text in the prompt incorrectly halted the phase"
fi

test_case "unresolved-placeholder halt drains parallel siblings and closes fleet_dispatch"
ZETA_YAML="$TEST_TMP_DIR/zeta.yaml"
cat > "$ZETA_YAML" <<'EOF'
name: zeta-workflow
description: "halt path must not leak pids or dispatch state"
version: "1.0.0"

phases:
  - name: zeta
    alias: zeta
    description: "Zeta phase"
    emoji: "Z"
    agents:
      - provider: codex
        role: "Parallel worker"
        parallel: true
        prompt_template: |
          Codex: {{prompt}}
      - provider: claude
        role: "Synthesis"
        parallel: false
        prompt_template: |
          Real sibling: {{zeta_codex}}
          Bogus sibling: {{zeta_bogus}}
    quality_gate:
      threshold: 1.0

quality_gates:
  consensus:
    threshold: 0.75
EOF
fleet_begin_before=$(grep -c "^fleet:begin$" "$SPAWN_LOG" 2>/dev/null || echo 0)
fleet_end_before=$(grep -c "^fleet:end$" "$SPAWN_LOG" 2>/dev/null || echo 0)
zeta_rc=0
(
    export "OPENAI_API_KEY=test-key"
    execute_workflow_phase "$ZETA_YAML" "zeta" "test prompt" "" "tg-zeta" >/dev/null 2>&1
) || zeta_rc=$?
fleet_begin_after=$(grep -c "^fleet:begin$" "$SPAWN_LOG" 2>/dev/null || echo 0)
fleet_end_after=$(grep -c "^fleet:end$" "$SPAWN_LOG" 2>/dev/null || echo 0)
if [[ $zeta_rc -ne 0 \
      && $(( fleet_begin_after - fleet_begin_before )) -eq 1 \
      && $(( fleet_end_after - fleet_end_before )) -eq 1 \
      && -f "$RESULTS_DIR/codex-zeta-tg-zeta-0.md" ]]; then
    test_pass
else
    test_fail "rc=$zeta_rc begin_delta=$(( fleet_begin_after - fleet_begin_before )) end_delta=$(( fleet_end_after - fleet_end_before )) codex_result_exists=$([[ -f "$RESULTS_DIR/codex-zeta-tg-zeta-0.md" ]] && echo yes || echo no)"
fi

test_case "phase halts instead of spawning with an unresolved sibling placeholder"
# Shaped like this mechanism's own {{<phase>_<provider>}} convention (unlike
# an arbitrary {{nonexistent_thing}}, which the halt no longer flags — see
# the literal-curly-brace false-positive test above).
GAMMA_YAML="$TEST_TMP_DIR/gamma.yaml"
cat > "$GAMMA_YAML" <<'EOF'
name: gamma-workflow
description: "unresolved placeholder"
version: "1.0.0"

phases:
  - name: gamma
    alias: gamma
    description: "Gamma phase"
    emoji: "G"
    agents:
      - provider: claude
        role: "Synthesis"
        parallel: false
        prompt_template: |
          Never resolved: {{gamma_missingprovider}}
    quality_gate:
      threshold: 1.0

quality_gates:
  consensus:
    threshold: 0.75
EOF
if execute_workflow_phase "$GAMMA_YAML" "gamma" "test prompt" "" "tg-fail" >/dev/null 2>&1; then
    test_fail "expected non-zero exit for an unresolved sibling-shaped placeholder"
else
    test_pass
fi

test_case "phase fails its gate when no results are produced"
spawn_agent_capture_pid() {
    ( : ) &
    echo $!
}
spawn_agent() { spawn_agent_capture_pid "$@" >/dev/null; }
if execute_workflow_phase "$TEST_YAML" "alpha" "test prompt" "" "tg2" >/dev/null 2>&1; then
    test_fail "expected non-zero exit when zero results produced"
else
    test_pass
fi

test_summary
;;

phases-1-2-3)
# Comprehensive test suite for Phases 1-3
# Tests state management, validation gates, and context capture


SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Comprehensive test suite for Phases 1-3"

set -euo pipefail


# Change to plugin directory
cd "$(dirname "$0")/../.."
export OCTOPUS_WORKFLOW_STATE_DIR="$TEST_TMP_DIR/.claude-octopus"

echo -e "${BLUE}═══════════════════════════════════════════════════════${NC}"
echo -e "${BLUE}  Phase 1-3 Integration Test Suite${NC}"
echo -e "${BLUE}═══════════════════════════════════════════════════════${NC}"
echo ""

# Assertion helpers backed by test-framework.sh test_case/test_pass/test_fail
assert_file_exists() {
    if [ -f "$1" ]; then
        return 0
    else
        test_fail "File does not exist: $1"
        return 1
    fi
}

assert_command_succeeds() {
    if "$@" > /dev/null 2>&1; then
        return 0
    else
        test_fail "Command failed: $*"
        return 1
    fi
}

assert_equals() {
    if [ "$1" = "$2" ]; then
        return 0
    else
        test_fail "Expected '$2', got '$1'"
        return 1
    fi
}

assert_contains() {
    if grep -q "$2" <<< "$1"; then
        return 0
    else
        test_fail "Output does not contain '$2'"
        return 1
    fi
}

# ═══════════════════════════════════════════════════════
# PHASE 1: State Management Tests
# ═══════════════════════════════════════════════════════

echo -e "${BLUE}═══════════════════════════════════════════════════════${NC}"
echo -e "${BLUE}  PHASE 1: State Management${NC}"
echo -e "${BLUE}═══════════════════════════════════════════════════════${NC}"
echo ""

# Clean up any existing state
rm -rf "$OCTOPUS_WORKFLOW_STATE_DIR" 2>/dev/null || true

# Test 1: State initialization
test_case "State initialization"
if assert_command_succeeds ./scripts/state-manager.sh init_state; then
    if assert_file_exists "$OCTOPUS_WORKFLOW_STATE_DIR/state.json"; then
        test_pass
    fi
fi

# Test 2: State file is valid JSON
test_case "State file is valid JSON"
if jq empty "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" 2>/dev/null; then
    test_pass
else
    test_fail "State file is not valid JSON"
fi

# Test 3: State has required fields
test_case "State has required fields"
required_fields=("version" "decisions" "blockers" "context" "metrics")
all_present=true
for field in "${required_fields[@]}"; do
    if ! jq -e ".$field" "$OCTOPUS_WORKFLOW_STATE_DIR/state.json" > /dev/null 2>&1; then
        test_fail "Missing required field: $field"
        all_present=false
    fi
done
if [ "$all_present" = true ]; then
    test_pass
fi

# Test 4: Write decision
test_case "Write decision"
if assert_command_succeeds ./scripts/state-manager.sh write_decision \
    "define" "React 19 + Next.js 15" "Modern stack with best DX"; then
    decision_count=$(jq '.decisions | length' "$OCTOPUS_WORKFLOW_STATE_DIR/state.json")
    if assert_equals "$decision_count" "1"; then
        test_pass
    fi
fi

# Test 5: Update context
test_case "Update context"
if assert_command_succeeds ./scripts/state-manager.sh update_context \
    "discover" "Researched auth patterns, chose JWT"; then
    discover_context=$(jq -r '.context.discover' "$OCTOPUS_WORKFLOW_STATE_DIR/state.json")
    if assert_equals "$discover_context" "Researched auth patterns, chose JWT"; then
        test_pass
    fi
fi

# Test 6: Update metrics
test_case "Update metrics - phases completed"
if assert_command_succeeds ./scripts/state-manager.sh update_metrics "phases_completed" "1"; then
    phases=$(jq '.metrics.phases_completed' "$OCTOPUS_WORKFLOW_STATE_DIR/state.json")
    if assert_equals "$phases" "1"; then
        test_pass
    fi
fi

# Test 7: Update provider metrics
test_case "Update metrics - provider usage"
if assert_command_succeeds ./scripts/state-manager.sh update_metrics "provider" "gemini"; then
    gemini_usage=$(jq '.metrics.provider_usage.gemini' "$OCTOPUS_WORKFLOW_STATE_DIR/state.json")
    if assert_equals "$gemini_usage" "1"; then
        test_pass
    fi
fi

# Test 8: Write blocker
test_case "Write blocker"
if assert_command_succeeds ./scripts/state-manager.sh write_blocker \
    "Waiting for API deployment" "develop" "active"; then
    blocker_count=$(jq '.blockers | length' "$OCTOPUS_WORKFLOW_STATE_DIR/state.json")
    if assert_equals "$blocker_count" "1"; then
        test_pass
    fi
fi

# Test 9: Get decisions
test_case "Get decisions"
decisions=$(./scripts/state-manager.sh get_decisions "all")
if assert_contains "$decisions" "React 19"; then
    test_pass
fi

# Test 10: State backup created
test_case "State backup created on write"
if assert_file_exists "$OCTOPUS_WORKFLOW_STATE_DIR/state.json.backup"; then
    test_pass
fi

# ═══════════════════════════════════════════════════════
# PHASE 2: Validation Gates Tests
# ═══════════════════════════════════════════════════════

echo -e "${BLUE}═══════════════════════════════════════════════════════${NC}"
echo -e "${BLUE}  PHASE 2: Validation Gates${NC}"
echo -e "${BLUE}═══════════════════════════════════════════════════════${NC}"
echo ""

# Test 11: Validation gates reference exists
test_case "Validation gates reference file exists"
if assert_file_exists ".claude/references/validation-gates.md"; then
    test_pass
fi

# Test 12: All flow skills have enforcement
test_case "All flow skills have enforcement"
flow_skills=("flow-discover" "flow-define" "flow-develop" "flow-deliver")
all_have_enforcement=true
for skill in "${flow_skills[@]}"; do
    if ! grep -q "execution_mode: enforced" "$(resolve_claude_skill_path "$skill")" 2>/dev/null; then
        test_fail "$skill missing enforcement"
        all_have_enforcement=false
    fi
done
if [ "$all_have_enforcement" = true ]; then
    test_pass
fi

# Test 13: Count skills with enforcement
test_case "Skills with enforcement count"
skills_with_enforcement=$(list_claude_skill_files | xargs grep -l "execution_mode: enforced" 2>/dev/null || true)
enforcement_count=$(echo "$skills_with_enforcement" | sed '/^$/d' | wc -l | tr -d ' ')
if [ "$enforcement_count" -ge 15 ]; then
    test_pass
else
    test_fail "Expected at least 15 skills with enforcement, got $enforcement_count"
fi

# Test 14: Validation gates have required fields
test_case "Enforcement skills have validation_gates"
all_have_gates=true
for skill in $skills_with_enforcement; do
    if ! grep -q "validation_gates:" "$skill" 2>/dev/null; then
        test_fail "$(basename "$skill") missing validation_gates"
        all_have_gates=false
    fi
done
if [ "$all_have_gates" = true ]; then
    test_pass
fi

# Test 15: Skills have pre_execution_contract (most enforced skills have it)
test_case "Enforcement skills have pre_execution_contract"
contract_count=0
for skill in $skills_with_enforcement; do
    if grep -q "pre_execution_contract:" "$skill" 2>/dev/null; then
        contract_count=$((contract_count + 1))
    fi
done
if [ "$contract_count" -ge 4 ]; then
    test_pass
else
    test_fail "Only $contract_count skills have pre_execution_contract (expected at least 4)"
fi

# ═══════════════════════════════════════════════════════
# PHASE 3: Context Capture Tests
# ═══════════════════════════════════════════════════════

echo -e "${BLUE}═══════════════════════════════════════════════════════${NC}"
echo -e "${BLUE}  PHASE 3: Context Capture${NC}"
echo -e "${BLUE}═══════════════════════════════════════════════════════${NC}"
echo ""

# Test 16: Context manager script exists
test_case "Context manager script exists"
if assert_file_exists "scripts/context-manager.sh"; then
    test_pass
fi

# Test 17: Context manager is executable
test_case "Context manager is executable"
if [ -x "scripts/context-manager.sh" ]; then
    test_pass
else
    test_fail "context-manager.sh is not executable"
fi

# Test 18: Context directory initialization
test_case "Context directory initialization"
if assert_command_succeeds ./scripts/context-manager.sh init_context_dir; then
    if [ -d "$OCTOPUS_WORKFLOW_STATE_DIR/context" ]; then
        test_pass
    else
        test_fail "Directory $OCTOPUS_WORKFLOW_STATE_DIR/context not created"
    fi
fi

# Test 19: Create templated context
test_case "Create templated context"
if assert_command_succeeds ./scripts/context-manager.sh create_templated_context \
    "test-workflow" "Test Feature" "Test vision" "Test approach"; then
    if assert_file_exists "$OCTOPUS_WORKFLOW_STATE_DIR/context/test-workflow-context.md"; then
        test_pass
    fi
fi

# Test 20: Context file has required sections
test_case "Context file has required sections"
context_file="$OCTOPUS_WORKFLOW_STATE_DIR/context/test-workflow-context.md"
required_sections=("User Vision" "Technical Approach" "Scope" "Decisions Made")
all_sections_present=true
for section in "${required_sections[@]}"; do
    if ! grep -q "$section" "$context_file" 2>/dev/null; then
        test_fail "Context file missing section: $section"
        all_sections_present=false
    fi
done
if [ "$all_sections_present" = true ]; then
    test_pass
fi

# Test 21: Read context
test_case "Read context"
context_content=$(./scripts/context-manager.sh read_context "test-workflow")
if assert_contains "$context_content" "Test Feature"; then
    test_pass
fi

# Test 22: List contexts
test_case "List contexts"
context_list=$(./scripts/context-manager.sh list_contexts)
if assert_contains "$context_list" "test-workflow-context.md"; then
    test_pass
fi

# Test 23: flow-define has phase discussion step
test_case "flow-define has phase discussion step"
if grep -q "Phase Discussion" "$(resolve_claude_skill_path "flow-define")"; then
    test_pass
else
    test_fail "flow-define missing phase discussion step"
fi

# Test 24: flow-define uses AskUserQuestion
test_case "flow-define references AskUserQuestion"
if grep -q "AskUserQuestion" "$(resolve_claude_skill_path "flow-define")"; then
    test_pass
else
    test_fail "flow-define missing AskUserQuestion reference"
fi

# Test 25: flow-define creates context file
test_case "flow-define creates context file"
if grep -q "create_templated_context" "$(resolve_claude_skill_path "flow-define")"; then
    test_pass
else
    test_fail "flow-define missing context creation"
fi

# ═══════════════════════════════════════════════════════
# Integration Tests
# ═══════════════════════════════════════════════════════

echo -e "${BLUE}═══════════════════════════════════════════════════════${NC}"
echo -e "${BLUE}  Integration Tests${NC}"
echo -e "${BLUE}═══════════════════════════════════════════════════════${NC}"
echo ""

# Test 26: State manager integration in orchestrate.sh
test_case "orchestrate.sh sources state-manager.sh"
if grep -q "source.*state-manager.sh" "scripts/orchestrate.sh"; then
    test_pass
else
    test_fail "orchestrate.sh doesn't source state-manager.sh"
fi

# Test 27: orchestrate.sh initializes state
test_case "orchestrate.sh initializes state"
if grep -q "init_state" "scripts/orchestrate.sh"; then
    test_pass
else
    test_fail "orchestrate.sh doesn't call init_state"
fi

# Test 28: All flow skills read state
test_case "Flow skills read prior state"
flow_with_state=0
for skill in "${flow_skills[@]}"; do
    if grep -q "state-manager.sh.*read_state\|get_context\|get_decisions" <<< "$(read_claude_skill_contract "$skill")"; then
        flow_with_state=$((flow_with_state + 1))
    fi
done
if [ "$flow_with_state" -eq 4 ]; then
    test_pass
else
    test_fail "Only $flow_with_state/4 flow skills read state"
fi

# Test 29: All flow skills update state
test_case "Flow skills update state"
flow_with_updates=0
for skill in "${flow_skills[@]}"; do
    if grep -q "update_context\|write_decision\|update_metrics" <<< "$(read_claude_skill_contract "$skill")"; then
        flow_with_updates=$((flow_with_updates + 1))
    fi
done
if [ "$flow_with_updates" -eq 4 ]; then
    test_pass
else
    test_fail "Only $flow_with_updates/4 flow skills update state"
fi

# Test 30: Directory structure is complete
test_case "Directory structure is complete"
required_dirs=(
    "$OCTOPUS_WORKFLOW_STATE_DIR"
    "$OCTOPUS_WORKFLOW_STATE_DIR/context"
    "$OCTOPUS_WORKFLOW_STATE_DIR/summaries"
    "$OCTOPUS_WORKFLOW_STATE_DIR/quick"
)
all_dirs_exist=true
for dir in "${required_dirs[@]}"; do
    if [ ! -d "$dir" ]; then
        test_fail "Directory missing: $dir"
        all_dirs_exist=false
    fi
done
if [ "$all_dirs_exist" = true ]; then
    test_pass
fi

# ═══════════════════════════════════════════════════════
# Summary
# ═══════════════════════════════════════════════════════

echo -e "${BLUE}═══════════════════════════════════════════════════════${NC}"
echo -e "${BLUE}  Test Summary${NC}"
test_summary
;;

embrace-fail-fast)
# Regression checks for /octo:embrace hardcoded phase fail-fast behavior.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
WORKFLOWS="$PROJECT_ROOT/scripts/lib/workflows.sh"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

# This suite intentionally exercises non-zero workflow exits. Keep errexit off
# after loading the shared framework so Bash 5/Linux does not abort before
# assertions run.
set +e

test_suite "embrace phase fail-fast"

# shellcheck source=/dev/null
source "$WORKFLOWS"

HOME="$TEST_TMP_DIR/home"
RESULTS_DIR="$TEST_TMP_DIR/results"
LOGS_DIR="$TEST_TMP_DIR/logs"
WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
PLUGIN_DIR="$PROJECT_ROOT"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT INT TERM
mkdir -p "$HOME" "$RESULTS_DIR" "$LOGS_DIR" "$WORKSPACE_DIR"

CYAN=""
GREEN=""
MAGENTA=""
NC=""
_BOX_TOP=""
_BOX_BOT=""
AUTONOMY_MODE="semi-autonomous"
LOOP_UNTIL_APPROVED=false
RESUME_SESSION=false
DRY_RUN=false
OCTOPUS_YAML_RUNTIME=disabled
OCTOPUS_EMBRACE_DEBATE_GATES=none
SUPPORTS_DISABLE_CRON_ENV=false

CASE_NAME=""
PHASE_CALLS=""
CHECKPOINTS=""
EMBRACE_STATUS=0

log() { :; }
cleanup_old_results() { :; }
show_cost_estimate() { :; }
cleanup_expired_checkpoints() { :; }
reset_provider_lockouts() { :; }
search_observations() { :; }
init_session() { :; }
display_workflow_cost_estimate() { return 0; }
preflight_check() { return 0; }
display_phase_metrics() { :; }
update_context() { :; }
handle_autonomy_checkpoint() { :; }
complete_session() { :; }
write_structured_decision() { :; }
earn_skill() { :; }
sleep() { :; }
run_agent_sync() {
    if [[ "$CASE_NAME" == "gate_agents_fail" && "${5:-}" == "embrace-gate" ]]; then
        return 2
    fi
    printf '%s\n' "gate response from ${1:-agent}"
}
save_session_checkpoint() {
    CHECKPOINTS+="${1}:${2}:${3:-}"$'\n'
}

probe_discover() {
    PHASE_CALLS+="probe "
    printf '%s\n' "# unrelated probe synthesis" > "$RESULTS_DIR/probe-synthesis-other.md"
    touch -t 209912310000 "$RESULTS_DIR/probe-synthesis-other.md"
    [[ "$CASE_NAME" == "missing_probe_output" ]] && return 0
    printf '%s\n' "# probe synthesis" > "$RESULTS_DIR/probe-synthesis-test.md"
    if [[ -n "${2:-}" ]]; then
        printf -v "$2" '%s' "$RESULTS_DIR/probe-synthesis-test.md"
    fi
}

grasp_define() {
    PHASE_CALLS+="grasp "
    GRASP_INPUT="$2"
    printf '%s\n' "# grasp consensus" > "$RESULTS_DIR/grasp-consensus-test.md"
    printf '%s\n' "# unrelated consensus" > "$RESULTS_DIR/grasp-consensus-other.md"
    touch -t 209912310000 "$RESULTS_DIR/grasp-consensus-other.md"
    printf -v "${3:-unused_grasp_output}" '%s' "$RESULTS_DIR/grasp-consensus-test.md"
}

tangle_develop() {
    PHASE_CALLS+="tangle "
    local expected_root="${EXPECTED_GRASP_ROOT:-$RESULTS_DIR}"
    if [[ "$2" != "$expected_root/grasp-consensus-test.md" || "${3:-}" != "$expected_root" ]]; then
        return 9
    fi
    if [[ "$CASE_NAME" == "tangle_fails" ]]; then
        TANGLE_VALIDATION_FILE="$RESULTS_DIR/tangle-validation-test.md"
        return 7
    fi
    printf '%s\n' "# unrelated validation" > "$RESULTS_DIR/tangle-validation-other.md"
    touch -t 209912310000 "$RESULTS_DIR/tangle-validation-other.md"
    [[ "$CASE_NAME" != "no_own_validation" ]] || return 0
    printf '%s\n' "### Quality Gate: PASSED" > "$RESULTS_DIR/tangle-validation-test.md"
    TANGLE_VALIDATION_FILE="$RESULTS_DIR/tangle-validation-test.md"
}

ink_deliver() {
    PHASE_CALLS+="ink "
    INK_INPUT="${2:-}"
    printf '%s\n' "# unrelated delivery" > "$RESULTS_DIR/delivery-other.md"
    touch -t 209912310000 "$RESULTS_DIR/delivery-other.md"
    [[ "$CASE_NAME" == "missing_ink_output" ]] && return 0
    INK_DELIVERY_FILE="$RESULTS_DIR/delivery-test.md"
    if [[ "$CASE_NAME" == "partial_ink_output" ]]; then
        printf '%s\n' "## Status: PARTIAL - Review Required" > "$INK_DELIVERY_FILE"
    else
        INK_DELIVERY_COMPLETE=true
        printf '%s\n' "# delivery" > "$INK_DELIVERY_FILE"
    fi
}

run_embrace_case() {
    set +e
    CASE_NAME="$1"
    OCTOPUS_EMBRACE_DEBATE_GATES="${2:-none}"
    PHASE_CALLS=""
    CHECKPOINTS=""
    EMBRACE_STATUS=0
    EMBRACE_DEBATE_GATE_OUTPUT=""
    rm -rf "$RESULTS_DIR" "$LOGS_DIR" "$WORKSPACE_DIR"
    mkdir -p "$RESULTS_DIR" "$LOGS_DIR" "$WORKSPACE_DIR" "$HOME"

    embrace_full_workflow "Implement the requested feature" >/dev/null 2>&1
    EMBRACE_STATUS=$?

    return 0
}

test_case "no debate gates by default"
run_embrace_case "all_ok" "none" || true
if [[ "$EMBRACE_STATUS" -eq 0 ]] && \
   [[ "$PHASE_CALLS" == "probe grasp tangle ink " ]] && \
   [[ "$CHECKPOINTS" != *"debate-"* ]] && \
   ! ls "$RESULTS_DIR"/embrace-gate-*.md >/dev/null 2>&1; then
    test_pass
else
    test_fail "embrace ran debate gates even though none were requested"
fi

test_case "Embrace checkpoints and passes only the Discover result returned by this run"
run_embrace_case "all_ok" || true
if [[ "$EMBRACE_STATUS" -eq 0 &&
      "$GRASP_INPUT" == "$RESULTS_DIR/probe-synthesis-test.md" &&
      "$CHECKPOINTS" == *"probe:completed:$GRASP_INPUT"* ]]; then
    test_pass
else
    test_fail "Embrace used a newer synthesis from another run"
fi

test_case "requested debate gates run before develop and deliver"
run_embrace_case "all_ok" "both" || true
if [[ "$EMBRACE_STATUS" -eq 0 ]] && \
   [[ "$PHASE_CALLS" == "probe grasp tangle ink " ]] && \
   [[ "$CHECKPOINTS" == *"debate-define-develop:completed:"* ]] && \
   [[ "$CHECKPOINTS" == *"debate-develop-deliver:completed:"* ]] && \
   [[ "$CHECKPOINTS" == *"tangle:completed:$RESULTS_DIR/tangle-validation-test.md"* ]] && \
   [[ "$INK_INPUT" == "$RESULTS_DIR/tangle-validation-test.md" ]] && \
   grep -Fq "tangle-validation-test.md" "$RESULTS_DIR"/embrace-gate-develop-deliver-*.md && \
   ls "$RESULTS_DIR"/embrace-gate-define-develop-*.md >/dev/null 2>&1 && \
   ls "$RESULTS_DIR"/embrace-gate-develop-deliver-*.md >/dev/null 2>&1; then
    test_pass
else
    test_fail "embrace did not run both requested debate gates"
fi

test_case "requested debate gate failure stops before tangle"
run_embrace_case "gate_agents_fail" "define" || true
if [[ "$EMBRACE_STATUS" -ne 0 ]] && \
   [[ "$PHASE_CALLS" == "probe grasp " ]] && \
   [[ "$CHECKPOINTS" == *"debate-define-develop:failed:"* ]]; then
    test_pass
else
    test_fail "embrace continued after requested debate gate failure"
fi

test_case "missing probe synthesis stops before Grasp even if another result exists"
run_embrace_case "missing_probe_output" || true
if [[ "$EMBRACE_STATUS" -ne 0 ]] && \
   [[ "$PHASE_CALLS" == "probe " ]] && \
   [[ "$CHECKPOINTS" == *"probe:failed:"* ]]; then
    test_pass
else
    test_fail "embrace did not stop cleanly when probe produced no synthesis artifact"
fi

test_case "tangle failure stops before ink"
run_embrace_case "tangle_fails" || true
if [[ "$EMBRACE_STATUS" -ne 0 ]] && \
   [[ "$PHASE_CALLS" == "probe grasp tangle " ]] && \
   [[ "$CHECKPOINTS" == *"tangle:failed:$RESULTS_DIR/tangle-validation-test.md"* ]]; then
    test_pass
else
    test_fail "embrace did not stop cleanly when tangle returned non-zero"
fi

test_case "a Develop phase without its own report stops before the gate and ink"
run_embrace_case "no_own_validation" "both" || true
if [[ "$EMBRACE_STATUS" -ne 0 ]] && \
   [[ "$PHASE_CALLS" == "probe grasp tangle " ]] && \
   [[ "$CHECKPOINTS" == *"tangle:failed:"* ]] && \
   ! ls "$RESULTS_DIR"/embrace-gate-develop-deliver-*.md >/dev/null 2>&1; then
    test_pass
else
    test_fail "embrace continued with another run's validation report"
fi

test_case "Embrace checkpoints its own delivery even when another report is newer"
run_embrace_case "all_ok" || true
if [[ "$EMBRACE_STATUS" -eq 0 &&
      "$CHECKPOINTS" == *"ink:completed:$RESULTS_DIR/delivery-test.md"* ]]; then
    test_pass
else
    test_fail "embrace selected a different run's delivery report"
fi

test_case "a foreign delivery artifact cannot stand in for this run's report"
run_embrace_case "missing_ink_output" || true
if [[ "$EMBRACE_STATUS" -ne 0 ]] && \
   [[ "$PHASE_CALLS" == "probe grasp tangle ink " ]] && \
   [[ "$CHECKPOINTS" == *"ink:failed:"* ]]; then
    test_pass
else
    test_fail "embrace did not fail when ink produced no delivery artifact"
fi

test_case "Embrace keeps a partial delivery report without checkpointing Ink as complete"
run_embrace_case "partial_ink_output" || true
if [[ "$EMBRACE_STATUS" -ne 0 &&
      "$CHECKPOINTS" == *"ink:failed:"* &&
      "$CHECKPOINTS" != *"ink:completed:"* &&
      -s "$RESULTS_DIR/delivery-test.md" ]]; then
    test_pass
else
    test_fail "Embrace must preserve partial evidence and stop before completion"
fi

RESUME_SESSION=true
check_resume_session() { return 0; }
get_resume_phase() { printf '%s\n' grasp; }
get_phase_output() { printf '%s\n' "$RESULTS_DIR/probe-synthesis-test.md"; }
get_phase_checkpoint() { jq -nc --arg output "$SAVED_GRASP" '{output:$output}'; }
OCTOPUS_EMBRACE_DEBATE_GATES=none
CASE_NAME=resume
SAVED_GRASP="$RESULTS_DIR/grasp-consensus-test.md"
PHASE_CALLS=""
test_case "same-session resume supports older Grasp checkpoints without a results root"
embrace_full_workflow "Resume the requested feature" >/dev/null 2>&1
EMBRACE_STATUS=$?
if [[ "$EMBRACE_STATUS" -eq 0 && "$PHASE_CALLS" == "tangle ink " ]]; then
    test_pass
else
    test_fail "resume did not pass the saved Grasp artifact and its results root"
fi

SAVED_GRASP=""
PHASE_CALLS=""
CHECKPOINTS=""
test_case "resume refuses a missing Grasp checkpoint even with another result present"
embrace_full_workflow "Resume the requested feature" >/dev/null 2>&1
EMBRACE_STATUS=$?
if [[ "$EMBRACE_STATUS" -ne 0 && -z "$PHASE_CALLS" && "$CHECKPOINTS" == *"grasp:failed:"* ]]; then
    test_pass
else
    test_fail "resume substituted an unrelated Grasp artifact for the missing checkpoint"
fi
RESUME_SESSION=false

test_case "Embrace refuses to resume an absent Discover checkpoint"
if (
    RESUME_SESSION=true
    get_resume_phase() { printf '%s\n' probe; }
    get_phase_output() { return 0; }
    PHASE_CALLS=""
    CHECKPOINTS=""
    # The unrelated result is still available in the results directory.
    [[ -f "$RESULTS_DIR/probe-synthesis-other.md" ]] || exit 1
    if embrace_full_workflow "Resume the requested feature" >/dev/null 2>&1; then
        exit 1
    fi
    [[ -z "$PHASE_CALLS" && "$CHECKPOINTS" == *"probe:failed:"* ]]
); then
    test_pass
else
    test_fail "Embrace substituted an unrelated synthesis for the missing checkpoint"
fi

test_case "resume uses the results root recorded with Grasp in the prior session"
if (
    # Use the live checkpoint writer and reader. Stop the first process at
    # the completed Grasp checkpoint, before Tangle can write a later one.
    source "$PROJECT_ROOT/scripts/lib/session.sh"
    SESSION_FILE="$TEST_TMP_DIR/embrace-checkpoint.json"
    init_session() { printf '%s\n' '{"status":"in_progress","phases":{}}' > "$SESSION_FILE"; }
    check_resume_session() { return 0; }
    memory_available() { printf '%s\n' false; }
    handle_autonomy_checkpoint() {
        if [[ "$1:$2" == grasp:completed ]]; then
            exit 0
        fi
    }
    FEATURE_POLICY_SNAPSHOT="$TEST_TMP_DIR/policy.json"
    original_results="$TEST_TMP_DIR/old session"
    RESULTS_DIR="$original_results"
    mkdir -p "$RESULTS_DIR" "$TEST_TMP_DIR/new session"
    (embrace_full_workflow "Implement the requested feature") >/dev/null 2>&1 || exit 1
    jq -e --arg root "$original_results" '.phases.grasp.results_root == $root' "$SESSION_FILE" >/dev/null || exit 1
    RESULTS_DIR="$TEST_TMP_DIR/new session"
    RESUME_SESSION=true
    EXPECTED_GRASP_ROOT="$original_results"
    PHASE_CALLS=""
    embrace_full_workflow "Resume the requested feature" >/dev/null 2>&1 &&
        [[ "$PHASE_CALLS" == "tangle ink " ]] &&
        [[ -f "$RESULTS_DIR/delivery-test.md" ]]
); then
    test_pass
else
    test_fail "resume did not pass the original results root to Tangle"
fi

test_case "resume refuses a Develop phase that wrote no report of its own"
if (
    source "$PROJECT_ROOT/scripts/lib/session.sh"
    SESSION_FILE="$TEST_TMP_DIR/embrace-no-report.json"
    init_session() { printf '%s\n' '{"status":"in_progress","phases":{}}' > "$SESSION_FILE"; }
    check_resume_session() { return 0; }
    memory_available() { printf '%s\n' false; }
    FEATURE_POLICY_SNAPSHOT="$TEST_TMP_DIR/policy.json"
    RESULTS_DIR="$TEST_TMP_DIR/no report"
    mkdir -p "$RESULTS_DIR"
    OCTOPUS_EMBRACE_DEBATE_GATES=both
    CASE_NAME=no_own_validation
    PHASE_CALLS=""
    embrace_full_workflow "Implement the requested feature" >/dev/null 2>&1 && exit 1
    [[ "$PHASE_CALLS" == "probe grasp tangle " ]] || exit 1
    RESUME_SESSION=true
    # The second resume checks that a refused resume does not record a usable file.
    for attempt in 1 2 old-checkpoint; do
        if [[ "$attempt" == old-checkpoint ]]; then
            jq --arg output "$RESULTS_DIR/grasp-consensus-test.md" '.phases.tangle.output = $output' \
                "$SESSION_FILE" > "$SESSION_FILE.new" && mv "$SESSION_FILE.new" "$SESSION_FILE" || exit 1
        fi
        PHASE_CALLS=""
        embrace_full_workflow "Resume the requested feature" >/dev/null 2>&1 && exit 1
        [[ -z "$PHASE_CALLS" ]] || exit 1
    done
    ! ls "$RESULTS_DIR"/embrace-gate-develop-deliver-*.md >/dev/null 2>&1
); then
    test_pass
else
    test_fail "resume went on to the gate or Deliver without a validation report"
fi

test_case "debate gate without a context file reads only the session results directory"
CASE_NAME="context_free_gate"
EMBRACE_DEBATE_GATE_OUTPUT=""
rm -rf "$RESULTS_DIR" "$LOGS_DIR" "$HOME/.claude-octopus"
mkdir -p "$RESULTS_DIR" "$LOGS_DIR" "$HOME/.claude-octopus/results"
printf '%s\n' "# session consensus" > "$RESULTS_DIR/grasp-consensus-session.md"
touch -t 202001010000 "$RESULTS_DIR/grasp-consensus-session.md"
printf '%s\n' "# other session consensus" > "$HOME/.claude-octopus/results/grasp-consensus-other.md"
embrace_debate_gate "define-develop" "Implement the requested feature" >/dev/null 2>&1
gate_status=$?
if [[ "$gate_status" -eq 0 ]] && \
   grep -Fq "**Context Artifact:** $RESULTS_DIR/grasp-consensus-session.md" "$EMBRACE_DEBATE_GATE_OUTPUT" 2>/dev/null; then
    test_pass
else
    test_fail "context-free debate gate did not use the session consensus (status $gate_status)"
fi

test_summary
;;
*)
    printf 'Unknown test group: %s\n' "$group_name" >&2
    exit 2
    ;;
esac
