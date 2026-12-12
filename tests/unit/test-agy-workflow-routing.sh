#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=tests/unit/test-provider-registry.sh
source "$SCRIPT_DIR/test-provider-registry.sh"

group_agy_workflow_routing() {
    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    mkdir -p "$TEST_TMP_DIR/home-default" "$TEST_TMP_DIR/home-configured"
    test_suite "agy is the Google seat across workflows (Gemini CLI sunset 2026-06-18)"

    test_role_map_research_design_copywriting_is_agy() {
        test_case "get_agent_for_task routes research/design/copywriting to agy"
        local out
        out="$(bash -c 'source "'"$PROJECT_ROOT"'/scripts/lib/agents.sh" 2>/dev/null
        for r in research design copywriting; do get_agent_for_task "$r" || exit; done')"
        if [[ "$(echo "$out" | grep -c '^agy$')" == "3" ]]; then
            test_pass
        else test_fail "expected 3x agy, got: $(echo "$out" | tr '\n' ' ')"; fi
    }

    test_fallback_chain_is_configuration_driven() {
        test_case "get_fallback_agent fails closed when every candidate is unavailable"
        local out rc=0
        out="$(env \
            "HOME=$TEST_TMP_DIR/home-default" \
            "OCTOPUS_PROVIDERS_CONFIG=$TEST_TMP_DIR/missing-providers.json" \
            bash -c 'source "'"$PROJECT_ROOT"'/scripts/lib/model-resolver.sh" 2>/dev/null
        is_agent_available(){ [[ "$1" == agy ]]; }
        is_agent_available_v2(){ [[ "$1" == agy ]]; }
        get_fallback_agent codex coding')" || rc=$?
        if [[ "$rc" -eq 1 && -z "$out" ]]; then
            test_pass
        else
            test_fail "expected empty output and status 1, got rc=$rc out=[$out]"
        fi
    }

    test_tiered_routing_propagates_exhaustion() {
        test_case "get_tiered_agent propagates fallback exhaustion"
        local out rc=0
        out="$(env \
            "HOME=$TEST_TMP_DIR/home-tiered" \
            "OCTOPUS_PROVIDERS_CONFIG=$TEST_TMP_DIR/missing-tiered-providers.json" \
            bash -c 'source "'"$PROJECT_ROOT"'/scripts/lib/model-resolver.sh" 2>/dev/null
        source "'"$PROJECT_ROOT"'/scripts/lib/agents.sh" 2>/dev/null
        load_user_config(){ USER_RESOURCE_TIER=standard; }
        get_resource_adjusted_tier(){ printf "%s\n" "$1"; }
        is_agent_available_v2(){ return 1; }
        get_tiered_agent coding 2' 2>/dev/null)" || rc=$?
        if [[ "$rc" -eq 1 && -z "$out" ]]; then
            test_pass
        else
            test_fail "expected routing failure to propagate, got rc=$rc out=[$out]"
        fi
    }

    test_configured_fallback_chain_routes_native_resolver() {
        test_case "get_fallback_agent honors routing.fallbackChains and routing.roles"
        local cfg out
        cfg="$TEST_TMP_DIR/providers-configured.json"
        cat >"$cfg" <<'JSON'
{"routing":{"roles":{"architect":{"provider":"claude","model":"claude-opus-5"}},"fallbackChains":{"default":[{"role":"architect"}]}}}
JSON
        out="$(env \
            "HOME=$TEST_TMP_DIR/home-configured" \
            "OCTOPUS_PROVIDERS_CONFIG=$cfg" \
            bash -c 'source "'"$PROJECT_ROOT"'/scripts/lib/model-resolver.sh" 2>/dev/null
        is_agent_available(){ [[ "$1" == claude ]]; }
        is_agent_available_v2(){ [[ "$1" == claude ]]; }
        get_fallback_agent codex coding')"
        [[ "$out" == "claude:claude-opus-5" ]] && test_pass || test_fail "expected configured qualified claude fallback, got: $out"
    }

    test_no_functional_gemini_dispatch() {
        test_case "no functional gemini dispatch remains in the workflow libs"
        local hits rc=0
        hits=$(grep -nE 'run_agent_sync "gemini"|echo "gemini"|agent="gemini"' \
            "$PROJECT_ROOT/scripts/lib/workflows.sh" \
            "$PROJECT_ROOT/scripts/lib/agents.sh" \
            "$PROJECT_ROOT/scripts/lib/quality.sh" \
            "$PROJECT_ROOT/scripts/lib/model-resolver.sh" 2>&1) || rc=$?
        case "$rc" in
            0) test_fail "stale gemini dispatch: $hits" ;;
            1) test_pass ;;
            *) test_fail "gemini dispatch scan failed (status=$rc): $hits" ;;
        esac
    }

    test_tangle_decompose_default_is_agy() {
        test_case "tangle decompose default agent is agy"
        if grep -q 'tangle_decompose_agent="agy"' "$PROJECT_ROOT/scripts/lib/workflows.sh" &&
            grep -q 'octopus_execution_profile_provider "tangle" "decompose" "researcher" "agy"' "$PROJECT_ROOT/scripts/lib/workflows.sh"; then
            test_pass
        else test_fail "tangle decompose still defaults to gemini"; fi
    }

    provider_state_fallback() {
        local state="$1" task="$2"
        env -i "PATH=$PATH" "HOME=$TEST_TMP_DIR/home-provider-state" \
            "WORKSPACE_DIR=$TEST_TMP_DIR/provider-state" "VERBOSE=false" \
            "OCTOPUS_PROVIDERS_CONFIG=$TEST_TMP_DIR/missing-provider-routes.json" \
            bash -c '
            # Model an absent Antigravity CLI without replacing availability or routing.
            command() {
                if [[ "$*" == "-v agy" ]]; then return 1; fi
                builtin command "$@"
            }
            source "$1/scripts/lib/smoke.sh"
            source "$1/scripts/lib/model-resolver.sh"
            PROVIDERS_CONFIG_FILE="$2"
            get_fallback_agent agy "$3"
        ' _ "$PROJECT_ROOT" "$state" "$task"
    }

    test_loaded_provider_state_fallback() {
        local state="$TEST_TMP_DIR/provider-state.yaml" task out rc
        mkdir -p "$TEST_TMP_DIR/home-provider-state"
        printf 'codex:\n  installed: true\n  auth_method: oauth\nclaude:\n  installed: false\n' >"$state"
        test_case "real fallback loads smoke's default false flags for research/design/copywriting/image (#1174)"
        for task in research design copywriting image; do
            rc=0
            out="$(provider_state_fallback "$state" "$task")" || rc=$?
            if [[ "$rc" -ne 0 || "$out" != "codex-review" ]]; then
                test_fail "expected authenticated Codex fallback for $task, got rc=$rc out=[$out]"
                return
            fi
        done
        test_pass

        test_case "real fallback can load a Claude-only provider configuration (#1174)"
        printf 'codex:\n  installed: false\nclaude:\n  installed: true\n' >"$state"
        rc=0
        out="$(provider_state_fallback "$state" research)" || rc=$?
        if [[ "$rc" -eq 0 && "$out" == "claude-opus" ]]; then
            test_pass
        else test_fail "expected Claude fallback, got rc=$rc out=[$out]"; fi

        test_case "loaded provider configuration still rejects unauthenticated Codex (#1174)"
        printf 'codex:\n  installed: true\n  auth_method: none\nclaude:\n  installed: false\n' >"$state"
        rc=0
        out="$(provider_state_fallback "$state" research)" || rc=$?
        if [[ "$rc" -eq 1 && -z "$out" ]]; then
            test_pass
        else test_fail "expected fallback exhaustion, got rc=$rc out=[$out]"; fi
    }

    test_role_map_research_design_copywriting_is_agy
    test_fallback_chain_is_configuration_driven
    test_tiered_routing_propagates_exhaustion
    test_configured_fallback_chain_routes_native_resolver
    test_no_functional_gemini_dispatch
    test_tangle_decompose_default_is_agy
    test_loaded_provider_state_fallback

    test_case "Claude-only discovery runs once when Codex remains unavailable"
    discovery_log="$TEST_TMP_DIR/provider-discovery.log"
    discovery_rc=0
    env -i "PATH=$PATH" "HOME=$TEST_TMP_DIR/home-provider-state" "VERBOSE=false" \
        bash -e -c '
        source "$1/scripts/lib/smoke.sh"
        source "$1/scripts/lib/model-resolver.sh"
        PROVIDERS_CONFIG_FILE="$2/missing-provider-state"
        discovery_log="$2/provider-discovery.log"
        detect_providers() { printf "called\n" >> "$discovery_log"; printf "claude:oauth\n"; }
        detect_tier_claude() { printf "pro\n"; }
        get_cost_tier_for_subscription() { printf "medium\n"; }
        is_agent_available_v2 claude-opus
        is_agent_available_v2 claude-sonnet
        is_agent_available_v2 claude-opus-fast
    ' _ "$PROJECT_ROOT" "$TEST_TMP_DIR" || discovery_rc=$?
    discovery_count=0
    [[ ! -f "$discovery_log" ]] || discovery_count="$(wc -l <"$discovery_log" | tr -d " ")"
    if [[ "$discovery_rc" -eq 0 && "$discovery_count" -eq 1 ]]; then
        test_pass
    else test_fail "expected one successful discovery, got rc=$discovery_rc calls=$discovery_count"; fi

    test_case "saving provider state marks it loaded and explicit refresh still reloads"
    if env -i "PATH=$PATH" "HOME=$TEST_TMP_DIR/home-provider-state" "VERBOSE=false" \
        bash -e -c '
        source "$1/scripts/lib/smoke.sh"
        PROVIDERS_CONFIG_FILE="$2/saved-provider-state"
        log() { :; }
        PROVIDER_CLAUDE_INSTALLED=true
        save_providers_config
        [[ "$PROVIDERS_CONFIG_LOADED" == "true" ]]
        PROVIDER_CLAUDE_INSTALLED=false
        load_providers_config
        [[ "$PROVIDER_CLAUDE_INSTALLED" == "true" ]]
    ' _ "$PROJECT_ROOT" "$TEST_TMP_DIR"; then
        test_pass
    else test_fail "saved state was not marked loaded or explicit refresh was skipped"; fi

    test_case "failed provider saves do not mark the configuration loaded"
    mkdir -p "$TEST_TMP_DIR/provider-state-directory"
    if env -i "PATH=$PATH" "HOME=$TEST_TMP_DIR/home-provider-state" "VERBOSE=false" \
        bash -e -c '
        source "$1/scripts/lib/smoke.sh"
        PROVIDERS_CONFIG_FILE="$2/provider-state-directory"
        if save_providers_config 2>/dev/null; then exit 1; fi
        [[ "$PROVIDERS_CONFIG_LOADED" == "false" ]]
    ' _ "$PROJECT_ROOT" "$TEST_TMP_DIR"; then
        test_pass
    else test_fail "a failed save reported success or marked the configuration loaded"; fi

    test_case "failed provider writes and replacements preserve the last good configuration"
    if env -i "PATH=$PATH" "HOME=$TEST_TMP_DIR/home-provider-state" "VERBOSE=false" \
        bash -e -c '
        source "$1/scripts/lib/smoke.sh"
        PROVIDERS_CONFIG_FILE="$2/replace-provider-state"
        log() { :; }
        invalidations=0
        tier_cache_invalidate() { invalidations=$((invalidations + 1)); }
        PROVIDER_CODEX_INSTALLED=true
        PROVIDER_CODEX_AUTH_METHOD=oauth
        save_providers_config
        cp "$PROVIDERS_CONFIG_FILE" "$2/expected-provider-state"

        PROVIDER_CODEX_INSTALLED=false
        PROVIDER_CODEX_AUTH_METHOD=none
        PROVIDERS_CONFIG_LOADED=false
        cat() { printf "partial write\n"; return 7; }
        rc=0
        save_providers_config || rc=$?
        unset -f cat
        [[ "$rc" == 7 ]]
        cmp "$2/expected-provider-state" "$PROVIDERS_CONFIG_FILE"

        mv() { return 9; }
        rc=0
        save_providers_config || rc=$?
        unset -f mv
        [[ "$rc" == 9 ]]
        cmp "$2/expected-provider-state" "$PROVIDERS_CONFIG_FILE"
        [[ "$PROVIDERS_CONFIG_LOADED" == false && "$invalidations" == 1 ]]
        set -- "$PROVIDERS_CONFIG_FILE".tmp.*
        [[ ! -e "$1" ]]

        load_providers_config
        [[ "$PROVIDER_CODEX_INSTALLED" == true && "$PROVIDER_CODEX_AUTH_METHOD" == oauth ]]
        PROVIDER_CODEX_INSTALLED=false
        save_providers_config
        load_providers_config
        [[ "$PROVIDER_CODEX_INSTALLED" == false && "$invalidations" == 2 ]]
    ' _ "$PROJECT_ROOT" "$TEST_TMP_DIR"; then
        test_pass
    else test_fail "failed replacement lost config, left a temporary file, or broke retry"; fi

    test_case "a provider file-open failure remains retryable in the same shell"
    if env -i "PATH=$PATH" "HOME=$TEST_TMP_DIR/home-provider-state" "VERBOSE=false" \
        bash -e -c '
        source "$1/scripts/lib/smoke.sh"
        source "$1/scripts/lib/model-resolver.sh"
        PROVIDERS_CONFIG_FILE="$2/retry-provider-state"
        printf "claude:\n  installed: true\n" > "$PROVIDERS_CONFIG_FILE"
        # Remove the file after the existence check, before the real loop opens it.
        set -T
        trap '\''if [[ "$BASH_COMMAND" == "local current_provider="* ]]; then
            rm "$PROVIDERS_CONFIG_FILE"
            trap - DEBUG
        fi'\'' DEBUG
        if load_providers_config 2>/dev/null; then exit 1; fi
        set +T
        trap - DEBUG
        [[ "$PROVIDERS_CONFIG_LOADED" == "false" ]]
        printf "claude:\n  installed: true\n" > "$PROVIDERS_CONFIG_FILE"
        is_agent_available_v2 claude-opus
        [[ "$PROVIDERS_CONFIG_LOADED" == "true" ]]
    ' _ "$PROJECT_ROOT" "$TEST_TMP_DIR"; then
        test_pass
    else test_fail "file-open failure was cached or availability did not retry the repaired file"; fi

    test_case "failed provider discovery remains retryable in the same shell"
    if env -i "PATH=$PATH" "HOME=$TEST_TMP_DIR/home-provider-state" "VERBOSE=false" \
        bash -e -c '
        source "$1/scripts/lib/smoke.sh"
        source "$1/scripts/lib/model-resolver.sh"
        PROVIDERS_CONFIG_FILE="$2/missing-retry-discovery-state"
        detect_providers() { return 7; }
        if load_providers_config; then exit 1; fi
        [[ "$PROVIDERS_CONFIG_LOADED" == "false" ]]
        detect_providers() { printf "claude:oauth\n"; }
        detect_tier_claude() { printf "pro\n"; }
        get_cost_tier_for_subscription() { printf "medium\n"; }
        is_agent_available_v2 claude-opus
        [[ "$PROVIDERS_CONFIG_LOADED" == "true" ]]
    ' _ "$PROJECT_ROOT" "$TEST_TMP_DIR"; then
        test_pass
    else test_fail "discovery failure was cached or availability did not retry discovery"; fi

    test_summary
}

group_agy_heuristics_synthesis() {
    set -euo pipefail

    # Regression tests for the RUNTIME-effective synthesis path.
    #
    # orchestrate.sh sources scripts/lib/parallel.sh and then scripts/lib/heuristics.sh,
    # and BOTH define aggregate_results(). Because heuristics.sh is sourced last, its
    # copy wins at runtime — so the parallel.sh agy fix (#538) was shadowed and the
    # probe/parallel synthesis still routed to the bare gemini CLI. These tests pin
    # the heuristics.sh copy (aggregate_results + synthesize_probe_results) to the
    # agy-capable run_agent_sync path and prove the runtime-effective routing.

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "agy is the runtime synthesizer in heuristics.sh (parallel.sh aggregate_results is shadowed)"

    HEUR_LIB="$PROJECT_ROOT/scripts/lib/heuristics.sh"
    PARALLEL_LIB="$PROJECT_ROOT/scripts/lib/parallel.sh"
    ORCH="$PROJECT_ROOT/scripts/orchestrate.sh"

    # ─────────────────────────────────────────────────────────────────────────────
    # Static assertions
    # ─────────────────────────────────────────────────────────────────────────────

    test_heuristics_is_sourced_after_parallel() {
        test_case "orchestrate.sh sources heuristics.sh after parallel.sh (heuristics aggregate_results wins)"
        local p_line h_line
        p_line=$(grep -n 'source .*lib/parallel\.sh' "$ORCH" | head -1 | cut -d: -f1)
        h_line=$(grep -n 'source .*lib/heuristics\.sh' "$ORCH" | head -1 | cut -d: -f1)
        if [[ -n "$p_line" && -n "$h_line" && "$h_line" -gt "$p_line" ]]; then
            test_pass
        else
            test_fail "expected heuristics.sh sourced after parallel.sh (parallel=$p_line heuristics=$h_line)"
        fi
    }

    test_heuristics_no_bare_gemini_synthesis() {
        test_case "heuristics.sh aggregate_results/synthesize_probe_results no longer dispatch the bare gemini CLI"
        if grep -Eq 'run_with_timeout +"\$TIMEOUT" +gemini|run_agent_sync +"gemini"' "$HEUR_LIB"; then
            test_fail "stale gemini synthesis dispatch still present in heuristics.sh"
        else
            test_pass
        fi
    }

    test_both_aggregate_results_route_agy() {
        test_case "both aggregate_results copies route synthesis through run_agent_sync (shadow is harmless)"
        # Whichever copy wins at runtime, neither may pipe synthesis to a bare gemini.
        if grep -q 'run_agent_sync "\$synth_agent"' "$HEUR_LIB" &&
            grep -q 'run_agent_sync "\$synth_agent"' "$PARALLEL_LIB"; then
            test_pass
        else
            test_fail "one of the aggregate_results copies does not route through run_agent_sync"
        fi
    }

    # ─────────────────────────────────────────────────────────────────────────────
    # Functional: source BOTH libs in runtime order, then drive aggregate_results.
    # The active definition is heuristics.sh's; _aggregate_pick_synth_agent comes
    # from parallel.sh (sourced first), exactly as at runtime.
    # ─────────────────────────────────────────────────────────────────────────────

    _run_runtime_aggregate() {
        # $1 = "agy" (fake agy present) or "none"
        local mode="$1" workdir hbin
        workdir=$(mktemp -d "${TEST_TMP_DIR}/wd.XXXXXX")
        hbin="$workdir/hbin"
        mkdir -p "$hbin" "$workdir/results"
        [[ "$mode" == "agy" ]] && {
            printf '#!/bin/sh\necho agy\n' >"$hbin/agy"
            chmod +x "$hbin/agy"
        }
        printf 'Result A\n' >"$workdir/results/codex-probe-1.md"
        printf 'Result B\n' >"$workdir/results/agy-probe-2.md"

        # Prepend the fake CLI dir; keep the real PATH so coreutils resolve. agy is
        # checked first by the picker, so the choice is deterministic regardless of
        # whether the host has gemini.
        PROJECT_ROOT="$PROJECT_ROOT" WORKDIR="$workdir" HBIN="$hbin" MODE="$mode" bash -c '
        set -euo pipefail
        export PATH="$HBIN:$PATH"
        RESULTS_DIR="$WORKDIR/results"; DRY_RUN=false; TIMEOUT=30; GREEN=""; NC=""
        source "$PROJECT_ROOT/scripts/lib/parallel.sh"
        source "$PROJECT_ROOT/scripts/lib/heuristics.sh"   # runtime order: this wins
        # Stub deps after sourcing so our versions win (functions resolve at call time)
        log() { :; }
        guard_output() { :; }
        probe_result_file_is_usable() { return 0; }
        rank_results_by_signals() { printf "%s\n%s\n" "$RESULTS_DIR/codex-probe-1.md" "$RESULTS_DIR/agy-probe-2.md"; }
        score_result_file() { echo 80; }
        run_agent_sync() { echo "SYNTH_AGENT=$1" >> "$WORKDIR/agent.log"; echo "SYNTH BODY via $1"; }
        aggregate_results >/dev/null 2>&1
        echo "=== AGG ==="; cat "$RESULTS_DIR"/aggregate-*.md 2>/dev/null || true
        echo "=== LOG ==="; cat "$WORKDIR/agent.log" 2>/dev/null || true
    '
        rm -rf "$workdir"
    }

    test_runtime_aggregate_synthesizes_via_agy() {
        test_case "runtime aggregate_results (heuristics.sh) synthesizes via agy, not concatenation"
        local out
        out="$(_run_runtime_aggregate agy)"
        if [[ "$out" == *"Synthesized Results"* ]] &&
            [[ "$out" == *"Synthesizer: agy"* ]] &&
            [[ "$out" == *"SYNTH_AGENT=agy"* ]] &&
            [[ "$out" != *"Aggregated Results"* ]]; then
            test_pass
        else
            test_fail "expected runtime synthesis via agy, got:\n$out"
        fi
    }

    test_heuristics_is_sourced_after_parallel
    test_heuristics_no_bare_gemini_synthesis
    test_both_aggregate_results_route_agy
    test_runtime_aggregate_synthesizes_via_agy

    test_summary
}

group_agy_parallel_decompose() {
    set -euo pipefail

    # Regression tests for the agy migration of parallel.sh map_reduce/fan_out.
    #
    # The v9.45.0 agy migration (#524, Gemini CLI sunset 2026-06-18) left Gemini-CLI
    # dispatch in the parallel primitives: map_reduce() decomposed tasks with the
    # bare `gemini` binary and both fan_out()/map_reduce() defaulted their second
    # dispatch seat to `gemini`. When the (sunset) Gemini CLI is absent these paths
    # break or skip agy. These tests pin the fix:
    #   1. _parallel_google_seat() uses agy and falls back to claude-sonnet. A
    #      lingering Gemini CLI installation is never selected.
    #   2. map_reduce() decomposition routes through run_agent_sync (agy), not the
    #      bare gemini CLI.
    #   3. fan_out()/map_reduce() default pairs prefer agy over gemini.

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "agy is the Google seat in parallel.sh map_reduce/fan_out (Gemini CLI sunset 2026-06-18)"

    PARALLEL_LIB="$PROJECT_ROOT/scripts/lib/parallel.sh"

    # ─────────────────────────────────────────────────────────────────────────────
    # Static assertions
    # ─────────────────────────────────────────────────────────────────────────────

    test_no_bare_gemini_decompose() {
        test_case "map_reduce no longer decomposes with the bare gemini CLI"
        if grep -Eq 'gemini +"\$decompose_prompt"' "$PARALLEL_LIB"; then
            test_fail "stale 'gemini \$decompose_prompt' decomposition still present"
        else
            test_pass
        fi
    }

    test_decompose_routes_run_agent_sync() {
        test_case "map_reduce decomposition routes through run_agent_sync + _parallel_google_seat"
        if grep -q '_parallel_google_seat' "$PARALLEL_LIB" &&
            grep -q 'run_agent_sync "\$decompose_agent"' "$PARALLEL_LIB"; then
            test_pass
        else
            test_fail "decomposition does not route through run_agent_sync/_parallel_google_seat"
        fi
    }

    test_default_pairs_use_google_seat() {
        test_case "fan_out and map_reduce default pairs use _parallel_google_seat (not hard-coded gemini)"
        local hits
        hits=$(grep -c 'agents=("codex" "\$(_parallel_google_seat)")' "$PARALLEL_LIB")
        if [[ "$hits" -ge 2 ]] && ! grep -q 'agents=("codex" "gemini")' "$PARALLEL_LIB"; then
            test_pass
        else
            test_fail "expected 2 google-seat default pairs and no hard-coded codex/gemini pair (found $hits)"
        fi
    }

    # ─────────────────────────────────────────────────────────────────────────────
    # Unit: _parallel_google_seat preference order (hermetic PATH)
    # ─────────────────────────────────────────────────────────────────────────────

    _seat_with_clis() {
        # $@ = CLI names to install as fakes on a hermetic PATH; echoes the seat
        local workdir hbin b p cli
        workdir=$(mktemp -d "${TEST_TMP_DIR}/wd.XXXXXX")
        hbin="$workdir/hbin"
        mkdir -p "$hbin"
        for b in cat basename; do p=$(command -v "$b" 2>/dev/null) && ln -sf "$p" "$hbin/$b"; done
        for cli in "$@"; do
            printf '#!/bin/sh\necho ok\n' >"$hbin/$cli"
            chmod +x "$hbin/$cli"
        done
        PROJECT_ROOT="$PROJECT_ROOT" HBIN="$hbin" bash -c '
        set -euo pipefail
        export PATH="$HBIN"
        source "$PROJECT_ROOT/scripts/lib/parallel.sh"
        _parallel_google_seat
    '
        rm -rf "$workdir"
    }

    test_seat_prefers_agy() {
        test_case "_parallel_google_seat returns agy when agy is available"
        local out
        out="$(_seat_with_clis agy gemini)"
        [[ "$out" == "agy" ]] && test_pass || test_fail "expected agy, got: $out"
    }

    test_seat_ignores_stale_gemini_when_no_agy() {
        test_case "_parallel_google_seat ignores a stale gemini binary when agy is absent"
        local out
        out="$(_seat_with_clis gemini)"
        [[ "$out" == "claude-sonnet" ]] && test_pass || test_fail "expected claude-sonnet, got: $out"
    }

    test_seat_claude_fallback() {
        test_case "_parallel_google_seat falls back to claude-sonnet when neither agy nor gemini present"
        local out
        out="$(_seat_with_clis)"
        [[ "$out" == "claude-sonnet" ]] && test_pass || test_fail "expected claude-sonnet, got: $out"
    }

    # ─────────────────────────────────────────────────────────────────────────────
    # Functional: drive map_reduce / fan_out in a hermetic env with a fake agy.
    # run_agent_sync and spawn_agent_capture_pid are stubbed to record which agent
    # each path selected; the bare gemini CLI is deliberately absent from PATH.
    # ─────────────────────────────────────────────────────────────────────────────

    test_mapreduce_decomposes_via_agy() {
        test_case "map_reduce decomposes via run_agent_sync(agy) and seats agy in the subtask rotation"
        local workdir hbin b p out
        workdir=$(mktemp -d "${TEST_TMP_DIR}/wd.XXXXXX")
        hbin="$workdir/hbin"
        mkdir -p "$hbin" "$workdir/results"
        for b in date cat basename rm mkdir sed sleep; do p=$(command -v "$b" 2>/dev/null) && ln -sf "$p" "$hbin/$b"; done
        printf '#!/bin/sh\necho ok\n' >"$hbin/agy"
        chmod +x "$hbin/agy" # agy present, gemini absent

        out="$(PROJECT_ROOT="$PROJECT_ROOT" WORKDIR="$workdir" HBIN="$hbin" bash -c '
        set -euo pipefail
        export PATH="$HBIN"
        RESULTS_DIR="$WORKDIR/results"; DRY_RUN=false; TIMEOUT=30; CYAN=""; NC=""
        # Source FIRST, then override parallel.sh-defined functions (aggregate_results)
        # plus the cross-lib helpers (log/run_agent_sync/spawn_agent_capture_pid).
        source "$PROJECT_ROOT/scripts/lib/parallel.sh"
        log() { :; }
        aggregate_results() { :; }
        run_agent_sync() { echo "DECOMPOSE_AGENT=$1" >> "$WORKDIR/ras.log"; printf "1. alpha subtask\n2. beta subtask\n"; }
        spawn_agent_capture_pid() { echo "$1" >> "$WORKDIR/spawn.log"; echo 2147480000; }
        map_reduce "build a thing" >/dev/null 2>&1
        echo "=== RAS ==="; cat "$WORKDIR/ras.log" 2>/dev/null || true
        echo "=== SPAWN ==="; cat "$WORKDIR/spawn.log" 2>/dev/null || true
    ')"
        rm -rf "$workdir"

        # Scope the rotation assertion to the SPAWN section only — otherwise the
        # DECOMPOSE_AGENT=agy line in the RAS section would satisfy *"agy"* even if a
        # regression dropped agy from the spawned subtask pair (CodeRabbit, #539).
        local spawn_section="${out##*=== SPAWN ===}"
        if [[ "$out" == *"DECOMPOSE_AGENT=agy"* ]] &&
            [[ "$out" != *"DECOMPOSE_AGENT=gemini"* ]] &&
            [[ "$spawn_section" == *"codex"* ]] && [[ "$spawn_section" == *"agy"* ]] &&
            [[ "$spawn_section" != *"gemini"* ]]; then
            test_pass
        else
            test_fail "expected decomposition via agy + agy in subtask rotation, got:\n$out"
        fi
    }

    test_fanout_default_pair_prefers_agy() {
        test_case "fan_out default pair is (codex, agy) when no wizard config and agy is available"
        local workdir hbin b p out
        workdir=$(mktemp -d "${TEST_TMP_DIR}/wd.XXXXXX")
        hbin="$workdir/hbin"
        mkdir -p "$hbin" "$workdir/results"
        for b in date cat basename rm mkdir tr sleep; do p=$(command -v "$b" 2>/dev/null) && ln -sf "$p" "$hbin/$b"; done
        printf '#!/bin/sh\necho ok\n' >"$hbin/agy"
        chmod +x "$hbin/agy" # agy present, gemini absent

        out="$(PROJECT_ROOT="$PROJECT_ROOT" WORKDIR="$workdir" HBIN="$hbin" bash -c '
        set -euo pipefail
        export PATH="$HBIN"
        RESULTS_DIR="$WORKDIR/results"; DRY_RUN=false; CYAN=""; NC=""
        # Source FIRST, then override _fan_out_agents_from_config (defined in
        # parallel.sh) to force the default-pair path, plus cross-lib stubs.
        source "$PROJECT_ROOT/scripts/lib/parallel.sh"
        log() { :; }
        _fan_out_agents_from_config() { :; }   # force the default-pair path
        spawn_agent_capture_pid() { echo "$1" >> "$WORKDIR/spawn.log"; echo 2147480000; }
        fan_out "do work" >/dev/null 2>&1
        cat "$WORKDIR/spawn.log" 2>/dev/null | tr "\n" " "
    ')"
        rm -rf "$workdir"

        if [[ "$out" == *"codex"* ]] && [[ "$out" == *"agy"* ]] && [[ "$out" != *"gemini"* ]]; then
            test_pass
        else
            test_fail "expected fan_out to spawn (codex, agy), got: $out"
        fi
    }

    test_no_bare_gemini_decompose
    test_decompose_routes_run_agent_sync
    test_default_pairs_use_google_seat
    test_seat_prefers_agy
    test_seat_ignores_stale_gemini_when_no_agy
    test_seat_claude_fallback
    test_mapreduce_decomposes_via_agy
    test_fanout_default_pair_prefers_agy

    test_summary
}

group_agy_parallel_synthesis() {
    set -euo pipefail

    # Regression tests for the agy migration in the parallel fan-out aggregator.
    #
    # The v9.45.0 agy migration (#524) updated the Double-Diamond phase synthesizers
    # in workflows.sh but missed scripts/lib/parallel.sh, which hard-coded synthesis
    # to the literal `gemini` CLI and degraded to plain concatenation whenever the
    # (now sunset, 2026-06-18) Gemini CLI was absent. These tests pin the fix:
    #   1. parallel.sh routes synthesis through the agy-capable run_agent_sync
    #      abstraction and SELECTS agy (not concatenation) when agy is available.
    #   2. embrace.sh get_dispatch_strategy seats agy in the probe/discover fan-out.

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "agy is the synthesizer/Google seat in the parallel aggregator (Gemini CLI sunset 2026-06-18)"

    PARALLEL_LIB="$PROJECT_ROOT/scripts/lib/parallel.sh"
    EMBRACE_LIB="$PROJECT_ROOT/scripts/lib/embrace.sh"

    # ─────────────────────────────────────────────────────────────────────────────
    # Static assertions
    # ─────────────────────────────────────────────────────────────────────────────

    test_no_bare_gemini_synthesis_in_parallel() {
        test_case "parallel.sh no longer pipes synthesis to the bare gemini CLI"
        if grep -Eq 'run_with_timeout +"\$TIMEOUT" +gemini' "$PARALLEL_LIB"; then
            test_fail "stale 'run_with_timeout \$TIMEOUT gemini' synthesis still present in parallel.sh"
        else
            test_pass
        fi
    }

    test_parallel_routes_through_run_agent_sync() {
        test_case "parallel.sh aggregate_results synthesizes via run_agent_sync + agy picker"
        if grep -q '_aggregate_pick_synth_agent' "$PARALLEL_LIB" &&
            grep -q 'run_agent_sync "\$synth_agent"' "$PARALLEL_LIB"; then
            test_pass
        else
            test_fail "parallel.sh does not route synthesis through run_agent_sync/_aggregate_pick_synth_agent"
        fi
    }

    test_picker_prefers_agy() {
        test_case "_aggregate_pick_synth_agent prefers agy over the claude-sonnet fallback"
        # agy listed before claude-sonnet in the picker body
        local body
        body=$(awk '/^_aggregate_pick_synth_agent\(\)/{f=1} f{print} /^}/{if(f)exit}' "$PARALLEL_LIB")
        if [[ "$body" == *'echo "agy"'* && "$body" == *'echo "claude-sonnet"'* ]] &&
            [[ "$(echo "$body" | grep -n 'echo "agy"' | head -1 | cut -d: -f1)" -lt "$(echo "$body" | grep -n 'echo "claude-sonnet"' | head -1 | cut -d: -f1)" ]]; then
            test_pass
        else
            test_fail "picker does not prefer agy ahead of claude-sonnet"
        fi
    }

    test_embrace_dispatch_seats_agy() {
        test_case "embrace.sh get_dispatch_strategy detects and seats agy"
        if grep -q 'has_agy=true' "$EMBRACE_LIB" &&
            grep -q 'cli_providers+=(agy)' "$EMBRACE_LIB" &&
            grep -q '"2:agy,claude-sonnet:high"' "$EMBRACE_LIB"; then
            test_pass
        else
            test_fail "get_dispatch_strategy does not seat agy (probe/discover would still skip it)"
        fi
    }

    # ─────────────────────────────────────────────────────────────────────────────
    # Functional assertion — drive aggregate_results in a hermetic env
    #
    # A fresh bash sources parallel.sh, stubs the surrounding lib helpers, and points
    # PATH at a temp dir holding ONLY coreutils plus (optionally) a fake `agy`. This
    # makes the gemini and claude CLIs deterministically absent regardless of the
    # host, so the picker's choice is unambiguous. run_agent_sync is stubbed to log
    # which agent synthesis used.
    # ─────────────────────────────────────────────────────────────────────────────

    _run_aggregate_scenario() {
        # $1 = scenario:
        #   "agy"       install a fake agy CLI (agy synthesizes)
        #   "agy-fails" install fake agy + claude CLIs; the run_agent_sync stub fails
        #              for agy so aggregate_results must retry via claude-sonnet
        #   "none"      install neither (forces concatenation)
        local mode="$1"
        local workdir hbin
        workdir=$(mktemp -d "${TEST_TMP_DIR}/wd.XXXXXX")
        hbin="$workdir/hbin"
        mkdir -p "$hbin" "$workdir/results"

        local b p
        for b in date cat basename rm mkdir ln; do
            p=$(command -v "$b" 2>/dev/null) && ln -sf "$p" "$hbin/$b"
        done
        if [[ "$mode" == "agy" || "$mode" == "agy-fails" ]]; then
            printf '#!/bin/sh\necho agy-output\n' >"$hbin/agy"
            chmod +x "$hbin/agy"
        fi
        # The claude-sonnet retry branch gates on `command -v claude`; provide it so
        # the agy-failure path can fall through to claude-sonnet.
        if [[ "$mode" == "agy-fails" ]]; then
            printf '#!/bin/sh\necho claude-output\n' >"$hbin/claude"
            chmod +x "$hbin/claude"
        fi
        # Agent whose run_agent_sync stub should fail (empty/non-zero), or empty.
        local fail_agent=""
        [[ "$mode" == "agy-fails" ]] && fail_agent="agy"

        printf 'Result A: problem analysis content\n' >"$workdir/results/codex-probe-1.md"
        printf 'Result B: solution research content\n' >"$workdir/results/agy-probe-2.md"

        PROJECT_ROOT="$PROJECT_ROOT" WORKDIR="$workdir" HBIN="$hbin" FAIL_AGENT="$fail_agent" bash -c '
        set -euo pipefail
        export PATH="$HBIN"
        RESULTS_DIR="$WORKDIR/results"
        DRY_RUN=false
        TIMEOUT=30
        GREEN=""; NC=""
        # Stubs for helpers that live in sibling libs (not sourced here)
        log() { :; }
        guard_output() { :; }
        rank_results_by_signals() {
            printf "%s\n%s\n" "$RESULTS_DIR/codex-probe-1.md" "$RESULTS_DIR/agy-probe-2.md"
        }
        score_result_file() { echo 80; }
        run_agent_sync() {
            echo "SYNTH_AGENT=$1" >> "$WORKDIR/agent.log"
            if [ -n "${FAIL_AGENT:-}" ] && [ "$1" = "$FAIL_AGENT" ]; then return 1; fi
            echo "SYNTHESIZED BODY via $1"
        }
        source "$PROJECT_ROOT/scripts/lib/parallel.sh"
        aggregate_results >/dev/null 2>&1
        echo "=== AGGREGATE ==="
        cat "$RESULTS_DIR"/aggregate-*.md 2>/dev/null || true
        echo "=== AGENTLOG ==="
        cat "$WORKDIR/agent.log" 2>/dev/null || true
    '
        rm -rf "$workdir"
    }

    test_aggregator_selects_agy_when_available() {
        test_case "aggregate_results SYNTHESIZES via agy (not concatenation) when gemini is missing but agy is available"
        local out
        out="$(_run_aggregate_scenario agy)"
        if [[ "$out" == *"Synthesized Results"* ]] &&
            [[ "$out" == *"Synthesizer: agy"* ]] &&
            [[ "$out" == *"SYNTH_AGENT=agy"* ]] &&
            [[ "$out" != *"Aggregated Results"* ]]; then
            test_pass
        else
            test_fail "expected agy-synthesized aggregate, got:\n$out"
        fi
    }

    test_aggregator_concatenates_when_no_provider() {
        test_case "aggregate_results falls back to concatenation when NO synthesis provider is reachable"
        local out
        out="$(_run_aggregate_scenario none)"
        if [[ "$out" == *"Aggregated Results"* ]] &&
            [[ "$out" != *"Synthesized Results"* ]] &&
            [[ "$out" != *"SYNTH_AGENT="* ]]; then
            test_pass
        else
            test_fail "expected plain concatenation with no provider, got:\n$out"
        fi
    }

    test_aggregator_retries_claude_sonnet_when_agy_fails() {
        test_case "aggregate_results retries via claude-sonnet (not concatenation) when the agy synthesizer fails"
        local out
        out="$(_run_aggregate_scenario agy-fails)"
        # agy must be attempted first, then claude-sonnet must produce the synthesis
        if [[ "$out" == *"Synthesized Results"* ]] &&
            [[ "$out" == *"Synthesizer: claude-sonnet"* ]] &&
            [[ "$out" == *"SYNTH_AGENT=agy"* ]] &&
            [[ "$out" == *"SYNTH_AGENT=claude-sonnet"* ]] &&
            [[ "$out" != *"Aggregated Results"* ]]; then
            test_pass
        else
            test_fail "expected claude-sonnet retry synthesis after agy failure, got:\n$out"
        fi
    }

    # ─────────────────────────────────────────────────────────────────────────────
    # Allowlist authorization — the picker must not fall back to claude-sonnet when
    # OCTO_ALLOWED_PROVIDERS excludes it (probe context must not reach a disabled
    # provider). Hermetic PATH: fake claude present, agy absent, no real PATH.
    # ─────────────────────────────────────────────────────────────────────────────

    _pick_with_allowlist() {
        # $1 = OCTO_ALLOWED_PROVIDERS value ("" = unset/allow-all)
        local allow="$1" workdir hbin b p
        workdir=$(mktemp -d "${TEST_TMP_DIR}/wd.XXXXXX")
        hbin="$workdir/hbin"
        mkdir -p "$hbin"
        for b in tr sed cat basename; do p=$(command -v "$b" 2>/dev/null) && ln -sf "$p" "$hbin/$b"; done
        printf '#!/bin/sh\necho claude\n' >"$hbin/claude"
        chmod +x "$hbin/claude" # claude present, agy absent
        PROJECT_ROOT="$PROJECT_ROOT" HBIN="$hbin" ALLOW="$allow" bash -c '
        set -euo pipefail
        export PATH="$HBIN"                       # hermetic — agy deliberately absent
        export OCTO_ALLOWED_PROVIDERS="$ALLOW"
        source "$PROJECT_ROOT/scripts/lib/provider-allowlist.sh"
        source "$PROJECT_ROOT/scripts/lib/parallel.sh"
        _aggregate_pick_synth_agent
    '
        rm -rf "$workdir"
    }

    test_picker_withholds_claude_when_allowlist_excludes_it() {
        test_case "_aggregate_pick_synth_agent returns empty (no claude-sonnet) when allowlist=agy and agy is unavailable"
        local out
        out="$(_pick_with_allowlist "agy")"
        [[ -z "$out" ]] && test_pass || test_fail "expected empty pick (claude disallowed), got: '$out'"
    }

    test_picker_allows_claude_when_permitted() {
        test_case "_aggregate_pick_synth_agent returns claude-sonnet when the allowlist permits claude"
        local out
        out="$(_pick_with_allowlist "claude")"
        [[ "$out" == "claude-sonnet" ]] && test_pass || test_fail "expected claude-sonnet, got: '$out'"
    }

    test_no_bare_gemini_synthesis_in_parallel
    test_parallel_routes_through_run_agent_sync
    test_picker_prefers_agy
    test_embrace_dispatch_seats_agy
    test_aggregator_selects_agy_when_available
    test_aggregator_concatenates_when_no_provider
    test_aggregator_retries_claude_sonnet_when_agy_fails
    test_picker_withholds_claude_when_allowlist_excludes_it
    test_picker_allows_claude_when_permitted

    test_summary
}

group_agy_research_defaults() {
    set -euo pipefail

    # Session-level octo overrides (e.g. exported via ~/.claude/settings.json env)
    # change model resolution and must not leak into these assertions.
    unset OCTOPUS_AGY_MODEL OCTOPUS_AGENT_TIMEOUT

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "research defaults use Antigravity instead of Gemini API"

    test_case "default researcher role maps to agy"
    role_mapping="$(bash -c 'source "$1/scripts/lib/agent-utils.sh" 2>/dev/null; get_role_mapping researcher' bash "$PROJECT_ROOT")"
    if [[ "$role_mapping" == "agy:Gemini 3.1 Pro (High)" ]]; then
        test_pass
    else
        test_fail "expected agy:Gemini 3.1 Pro (High), got: $role_mapping"
    fi

    test_case "legacy role mode also migrates the researcher to agy"
    legacy_mapping="$(bash -c 'export OCTOPUS_LEGACY_ROLES=1; source "$1/scripts/lib/agent-utils.sh" 2>/dev/null; get_role_mapping researcher' bash "$PROJECT_ROOT")"
    if [[ "$legacy_mapping" == "agy:default" ]]; then
        test_pass
    else
        test_fail "expected legacy role mode to use agy:default, got: $legacy_mapping"
    fi

    test_case "new model config routes research phase to agy"
    config_hits="$(grep -R '"research": "gemini:default"' "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" "$PROJECT_ROOT/scripts/lib/provider-routing.sh" 2>/dev/null || true)"
    phase_fallback_out="$({
        tmp_home="$(mktemp -d)"
        trap 'rm -rf "$tmp_home"' EXIT
        HOME="$tmp_home" "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" show phases
    } 2>/dev/null)"
    if [[ -z "$config_hits" ]] &&
        grep -q '"research": "agy"' "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" &&
        grep -q '"research": "agy"' "$PROJECT_ROOT/scripts/lib/provider-routing.sh" &&
        grep -q '"default": "Gemini 3.1 Pro (High)"' "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh" &&
        grep -q '"default": "Gemini 3.1 Pro (High)"' "$PROJECT_ROOT/scripts/lib/provider-routing.sh" &&
        [[ "$phase_fallback_out" == *"research"*"agy"* ]]; then
        test_pass
    else
        test_fail "research config defaults are not consistently agy; stale hits: $config_hits; phases: $phase_fallback_out"
    fi

    test_case "research phase resolves to explicit agy Pro label"
    resolve_out="$({
        tmp_home=""
        tmp_bin=""
        cleanup_research_defaults_tmp() {
            rm -rf "$tmp_home" "$tmp_bin"
        }
        trap cleanup_research_defaults_tmp EXIT

        tmp_home="$(mktemp -d)"
        tmp_bin="$(mktemp -d)"
        mkdir -p "$tmp_home/.claude-octopus/config"
        cat >"$tmp_home/.claude-octopus/config/providers.json" <<'JSON'
{"providers":{"agy":{"default":"Gemini 3.1 Pro (High)"}},"routing":{"phases":{"research":"agy"}}}
JSON
        cat >"$tmp_bin/agy" <<'MOCK_AGY'
#!/usr/bin/env bash
if [[ "${1:-}" == "models" ]]; then
    printf '%s
' 'Gemini 3.1 Pro (High)' 'Gemini 3.5 Flash (High)' 'Gemini 3.5 Flash (Low)'
    exit 0
fi
exit 0
MOCK_AGY
        chmod +x "$tmp_bin/agy"
        HOME="$tmp_home" PATH="$tmp_bin:$PATH" bash -c 'log(){ :; }; source "$1/scripts/lib/model-resolver.sh"; resolve_octopus_model agy agy research researcher' bash "$PROJECT_ROOT"
    } 2>/dev/null)"
    if [[ "$resolve_out" == "Gemini 3.1 Pro (High)" ]]; then
        test_pass
    else
        test_fail "expected Gemini 3.1 Pro (High), got: $resolve_out"
    fi

    test_case "council accepts and detects agy provider"
    council_detect_out="$({
        tmp_bin="$(mktemp -d)"
        cleanup_council_agy_tmp() { rm -rf "$tmp_bin"; }
        trap cleanup_council_agy_tmp EXIT
        cat >"$tmp_bin/agy" <<'MOCK_AGY'
#!/usr/bin/env bash
exit 0
MOCK_AGY
        chmod +x "$tmp_bin/agy"
        PATH="$tmp_bin:$PATH" bash -c 'source "$1/scripts/lib/council.sh" 2>/dev/null; COUNCIL_PROVIDERS=auto; council_validate_provider_list agy && council_detect_providers && jq -r ".agy // empty" <<< "$COUNCIL_PROVIDER_STATUS_JSON"' bash "$PROJECT_ROOT"
    } 2>/dev/null)"
    if [[ "$council_detect_out" == "available" ]]; then
        test_pass
    else
        test_fail "expected council to accept and detect agy provider, got: $council_detect_out"
    fi

    test_case "council research fallback defaults to agy"
    council_out="$(bash -c 'source "$1/scripts/lib/council.sh" 2>/dev/null; council_agent_config_value(){ return 0; }; council_persona_default_provider research-synthesizer; council_persona_model research-synthesizer' bash "$PROJECT_ROOT")"
    if [[ "$council_out" == $'agy\nGemini 3.1 Pro (High)' ]]; then
        test_pass
    else
        test_fail "expected agy/Gemini 3.1 Pro (High), got: $(printf '%s' "$council_out" | tr '\n' '/')"
    fi

    test_summary
}

run_provider_suite "$@" -- \
    group_agy_workflow_routing \
    group_agy_heuristics_synthesis \
    group_agy_parallel_decompose \
    group_agy_parallel_synthesis \
    group_agy_research_defaults
