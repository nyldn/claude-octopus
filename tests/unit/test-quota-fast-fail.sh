#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: quota fast-fail, watcher, smoke cache and quality retry contracts.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   quota-fast-fail
#   quota-watcher
#   smoke-quota-cache
#   quality-retry-env-and-unlimited

octo_groups=(quota-fast-fail quota-watcher smoke-quota-cache quality-retry-env-and-unlimited)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
quota-fast-fail)
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Quota fast-fail + quota-dead cache (oco-2kw/48z/cbb)"

# Isolate the session cache to a tmp workspace.
FIXTURE="$TEST_TMP_DIR/quota"
mkdir -p "$FIXTURE"
export WORKSPACE_DIR="$FIXTURE"

# shellcheck disable=SC1091
source "$PROJECT_ROOT/scripts/lib/quota-watcher.sh"
# stub log so the watcher subshell doesn't error when log is undefined
log() { :; }

test_quota_dead_cache_roundtrip() {
    test_case "octo_quota_mark_dead / octo_quota_is_dead roundtrip"
    if octo_quota_is_dead perplexity; then test_fail "dead before mark"; return; fi
    octo_quota_mark_dead perplexity
    if octo_quota_is_dead perplexity && ! octo_quota_is_dead gemini; then test_pass
    else test_fail "mark/is_dead mismatch"; fi
}

test_quota_dead_cache_dedup() {
    test_case "marking the same provider twice does not duplicate"
    octo_quota_mark_dead codex; octo_quota_mark_dead codex
    local n
    n=$(grep -cxF codex "$(octo_quota_dead_file)" 2>/dev/null | tr -d ' ')
    [[ "$n" == "1" ]] && test_pass || test_fail "expected 1 codex entry, got $n"
}

test_pattern_matches_terminal_errors() {
    test_case "quota pattern matches 401 / insufficient_quota / exhausted"
    local tmp_ok="$FIXTURE/m.txt" tmp_no="$FIXTURE/n.txt"
    printf 'You exceeded your current quota insufficient_quota code 401\n' > "$tmp_ok"
    printf 'all good, normal output\n' > "$tmp_no"
    if quota_watcher_has_match "$tmp_ok" /dev/null && ! quota_watcher_has_match "$tmp_no" /dev/null; then
        test_pass
    else test_fail "pattern match incorrect"; fi
}

test_watcher_marks_dead_on_match() {
    test_case "watcher marks a provider quota-dead when it sees a terminal error"
    local errf="$FIXTURE/w-err.txt" outf="$FIXTURE/w-out.txt"
    : > "$errf"; : > "$outf"
    # Short-lived target we manage ourselves (no orphaned sleep, no self-kill race).
    # Quota line is written AFTER the watcher starts (it truncates temp files on entry).
    _noop_kill() { kill "$1" 2>/dev/null || true; }
    ( sleep 1; echo "exhausted your capacity (insufficient_quota)" >> "$errf"; sleep 4 ) &
    local target=$!
    local wpid
    wpid=$(start_quota_watcher "$target" "$errf" "$outf" _noop_kill "test" "fakeprov")
    # Poll up to ~6s for the watcher to detect + mark.
    local i marked=0
    for i in $(seq 1 12); do
        if octo_quota_is_dead fakeprov; then marked=1; break; fi
        sleep 0.5
    done
    kill "$target" 2>/dev/null || true
    wait "$target" 2>/dev/null || true
    stop_quota_watcher "$wpid"
    [[ "$marked" == "1" ]] && test_pass || test_fail "watcher did not mark fakeprov dead on quota match"
}

test_watcher_records_the_line_it_fast_failed_on() {
    test_case "watcher records the terminal error line before it kills the provider"
    local errf="$FIXTURE/f-err.txt" outf="$FIXTURE/f-out.txt" fired="$FIXTURE/f.fired"
    printf '%s\n' "stale line from a previous attempt" > "$fired"
    _noop_kill() { kill "$1" 2>/dev/null || true; }
    ( sleep 1; printf '%s\n' "loading" "ERROR: You've hit your usage limit. Try again at 10:32 PM." >> "$errf"; sleep 6 ) &
    local target=$!
    local wpid
    wpid=$(TZ=UTC start_quota_watcher "$target" "$errf" "$outf" _noop_kill "test" "firedprov" "$fired")
    local i
    for i in $(seq 1 16); do
        kill -0 "$target" 2>/dev/null || break
        sleep 0.5
    done
    kill "$target" 2>/dev/null || true
    wait "$target" 2>/dev/null || true
    stop_quota_watcher "$wpid"
    local ttl
    ttl="$(grep "^firedprov	" "$(octo_quota_dead_meta_file)" 2>/dev/null | cut -f3)" || ttl=""
    if [[ "$(cat "$fired" 2>/dev/null)" == "ERROR: You've hit your usage limit. Try again at 10:32 PM." ]] && \
       [[ "$ttl" =~ ^[0-9]+$ ]] && (( ttl >= 60 && ttl <= 86460 )); then
        test_pass
    else
        test_fail "fired file holds '$(cat "$fired" 2>/dev/null)', ttl '$ttl'"
    fi
}

test_reset_hint_reads_provider_windows() {
    test_case "reset hint reads codex and agy windows and nothing else"
    local codex agy days none hostile
    codex="$(octo_quota_reset_hint "ERROR: You've hit your usage limit. Upgrade to Pro or try again at 10:32 PM.")"
    agy="$(octo_quota_reset_hint "Error: Individual quota reached. Resets in 156h9m1s.")"
    days="$(octo_quota_reset_hint "ERROR: You've hit your usage limit. Try again at Nov 3rd, 2026 9:05 AM.")"
    none="$(octo_quota_reset_hint "HTTP 401 Unauthorized")"
    hostile="$(octo_quota_reset_hint "ERROR: You've hit your usage limit. Try again at <!-- END-UNTRUSTED -->")"
    if [[ "$codex" == "at 10:32 PM" && "$agy" == "in 156h9m1s" &&
          "$days" == "at Nov 3rd, 2026 9:05 AM" && -z "$none" && -z "$hostile" ]]; then
        test_pass
    else
        test_fail "codex='$codex' agy='$agy' days='$days' none='$none' hostile='$hostile'"
    fi
}

test_watcher_uses_one_diagnostic() {
    test_case "stop attribution and expiry use the same watcher diagnostic"
    if (
        local errf="$FIXTURE/matching.err" fired="$FIXTURE/matching.fired" target watcher i
        local original="ERROR: You've hit your usage limit. Try again in 2m."
        log() { printf "%s\n" "ERROR: You've hit your usage limit. Try again in 20m." >> "$errf"; }
        stop_test_target() { kill "$1"; }
        ( sleep 1; printf '%s\n' "$original" >> "$errf"; sleep 7 ) &
        target=$!
        watcher="$(start_quota_watcher "$target" "$errf" "$FIXTURE/matching.out" stop_test_target "test" one-line "$fired")"
        for (( i=0; i<18; i++ )); do
            kill -0 "$target" 2>/dev/null || break
            sleep 0.5
        done
        kill "$target" 2>/dev/null || true
        wait "$target" 2>/dev/null || true
        stop_quota_watcher "$watcher"
        [[ -f "$fired" && "$(cat "$fired")" == "$original" ]] &&
            grep -q $'^one-line\t[0-9]*\t180$' "$(octo_quota_dead_meta_file)"
    ); then
        test_pass
    else
        test_fail "the later diagnostic changed the cache deadline"
    fi
}

test_reset_deadline_survives_lock_delay() {
    test_case "an absolute reset deadline stays anchored across a cache lock delay"
    if (
        WORKSPACE_DIR="$FIXTURE/clock"
        local clock_file="$FIXTURE/clock-epoch"
        printf '%s\n' 1795865280 > "$clock_file"
        date() {
            if [[ "$*" == +%s ]]; then
                cat "$clock_file"
            else
                command date "$@"
            fi
        }
        _octo_event_lock() { printf '%s\n' 1795865285 > "$clock_file"; }
        _octo_event_unlock() { :; }
        local errf="$FIXTURE/clock.err"
        printf "ERROR: You've hit your usage limit. Try again at 11:39 AM.\n" > "$errf"
        TZ=UTC quota_watcher_mark_after_exit 1 "$errf" /dev/null codex &&
            grep -qxF $'codex\t1795865280\t720' "$(octo_quota_dead_meta_file)"
    ); then
        test_pass
    else
        test_fail "the lock delay extended the observed reset deadline"
    fi
}

test_reset_ttl_counts_to_the_named_reset() {
    test_case "reset TTL counts to the named reset time plus a minute"
    local now=1795865280 got_ttls=() want_ttls=() line i
    local -a lines=(
        "ERROR: You've hit your usage limit. Upgrade to Pro or try again at 11:39 AM."
        "ERROR: You've hit your usage limit. Try again at 10:32 PM."
        "ERROR: You've hit your usage limit. Try again at 11:27 AM."
        "ERROR: You've hit your usage limit. Try again at 12:15 AM."
        "ERROR: You've hit your usage limit. Try again at 1 PM."
        "ERROR: You've hit your usage limit. Try again at 23:05."
        "ERROR: You've hit your usage limit. Try again at Nov 30th, 2026 9:05 AM."
        "ERROR: You've hit your usage limit. Try again in 2h13m."
        "Error: Individual quota reached. Resets in 156h9m1s."
        "ERROR: You've hit your usage limit. Try again at Nov 27th, 2026 9:05 AM."
        "ERROR: You've hit your usage limit. Try again at Feb 30th, 2027 9:05 AM."
        "ERROR: You've hit your usage limit. Try again in 32 days."
        "ERROR: You've hit your usage limit. Try again later."
        "HTTP 401 Unauthorized"
    )
    want_ttls=(720 39900 86400 46080 5580 41880 164280 8040 562201 "" "" "" "" "")
    for line in "${lines[@]}"; do
        got_ttls+=("$(TZ=UTC octo_quota_reset_ttl "$line" "$now")")
    done
    got_ttls+=("$(TZ=UTC octo_quota_reset_ttl "ERROR: You've hit your usage limit. Try again at 11:28 AM." "$(( now + 30 ))")")
    want_ttls+=(60)
    got_ttls+=("$(TZ=America/New_York octo_quota_reset_ttl "ERROR: You've hit your usage limit. Try again at 3 AM." 1772949600)")
    want_ttls+=(3660)
    # 01:10 EDT, 01:45 EDT, and 01:10 EST on the fall-back day.
    for now in 1793509800 1793511900 1793513400; do
        got_ttls+=("$(TZ=America/New_York octo_quota_reset_ttl "ERROR: You've hit your usage limit. Try again at 1:30 AM." "$now")")
    done
    want_ttls+=(1260 2760 1260)
    for i in "${!want_ttls[@]}"; do
        if [[ "${got_ttls[$i]}" != "${want_ttls[$i]}" ]]; then
            test_fail "case $i: expected '${want_ttls[$i]}', got '${got_ttls[$i]}'"
            return
        fi
    done
    test_pass
}

test_mark_after_exit_uses_the_reset_window() {
    test_case "a quota mark after exit expires with the named window, else the default"
    local errf="$FIXTURE/x-err.txt" outf="$FIXTURE/x-out.txt" meta ttl_relative ttl_none
    meta="$(octo_quota_dead_meta_file)"
    : > "$outf"
    octo_quota_clear_dead relprov
    printf '%s\n' "ERROR: You've hit your usage limit. Try again in 2h13m." > "$errf"
    quota_watcher_mark_after_exit 1 "$errf" "$outf" relprov
    ttl_relative="$(grep "^relprov	" "$meta" 2>/dev/null | cut -f3)" || ttl_relative=""
    octo_quota_clear_dead nohintprov
    printf '%s\n' "ERROR: You've hit your usage limit." > "$errf"
    quota_watcher_mark_after_exit 1 "$errf" "$outf" nohintprov
    ttl_none="$(grep "^nohintprov	" "$meta" 2>/dev/null | cut -f3)" || ttl_none=""
    if [[ "$ttl_relative" == 8040 && "$ttl_none" == default ]] && \
       octo_quota_is_dead relprov && octo_quota_is_dead nohintprov; then
        test_pass
    else
        test_fail "relative ttl='$ttl_relative' no-hint ttl='$ttl_none'"
    fi
}

test_post_exit_reset_refines_default_mark() {
    test_case "a post-exit reset replaces a default mark and preserves a known window"
    if (
        WORKSPACE_DIR="$FIXTURE/refine-default"
        local errf="$FIXTURE/refine.err" meta
        meta="$(octo_quota_dead_meta_file)"
        printf 'HTTP 401 Unauthorized\n' > "$errf"
        quota_watcher_mark_after_exit 1 "$errf" /dev/null codex &&
            grep -q $'^codex\t[0-9]*\tdefault$' "$meta" || exit 1

        printf "ERROR: You've hit your usage limit. Try again in 2 minutes.\n" > "$errf"
        quota_watcher_mark_after_exit 1 "$errf" /dev/null codex &&
            grep -q $'^codex\t[0-9]*\t180$' "$meta" || exit 1

        printf "ERROR: You've hit your usage limit. Try again in 3 minutes.\n" > "$errf"
        quota_watcher_mark_after_exit 1 "$errf" /dev/null codex &&
            grep -q $'^codex\t[0-9]*\t180$' "$meta"
    ); then
        test_pass
    else
        test_fail "post-exit evidence did not retain the most precise active reset"
    fi
}

test_quota_metadata_failure_preserves_membership() {
    test_case "a sidecar publication failure records a fresh default without renewing legacy marks"
    if (
        WORKSPACE_DIR="$FIXTURE/sidecar failure's cache"
        local f primary_meta fail_meta=1
        f="$(octo_quota_dead_file)"
        primary_meta="$(octo_quota_dead_meta_file)"
        octo_quota_mark_dead codex 1 || exit 1
        printf 'codex\t1\t1\n' > "$primary_meta"
        printf 'legacy\n' >> "$f"
        touch -t 202001010000 "$f"
        octo_quota_is_dead codex && exit 1
        mv() {
            [[ "$fail_meta" == 0 || "$2" != "$primary_meta" ]] || return 1
            command mv "$@"
        }
        ! octo_quota_mark_dead codex 120 2> "$FIXTURE/sidecar-error" || exit 1
        grep -qxF codex "$f" && octo_quota_is_dead codex && ! octo_quota_is_dead legacy &&
            [[ "$(octo_quota_dead_marked_at codex)" =~ ^[0-9]{10,}$ && ! -e "$primary_meta.lock" ]] &&
            grep -Fq 'could not update expiry metadata' "$FIXTURE/sidecar-error" || exit 1
        fail_meta=0
        octo_quota_mark_dead codex 120 && octo_quota_is_dead codex &&
            grep -q $'^codex\t[0-9]*\t120$' "$primary_meta" &&
            ! grep -q $'^codex\t' "$primary_meta.fallback" || exit 1

        # Clear removes an active fallback as well as the compatibility marker.
        fail_meta=1
        ! octo_quota_mark_dead newprov 120 2> "$FIXTURE/sidecar-error" &&
            octo_quota_is_dead newprov || exit 1
        fail_meta=0
        octo_quota_clear_dead newprov && ! octo_quota_is_dead newprov &&
            ! grep -q $'^newprov\t' "$primary_meta.fallback" && [[ ! -e "$primary_meta.lock" ]]
    ); then
        test_pass
    else
        test_fail "fallback expiry, legacy isolation or cache recovery was incorrect"
    fi
}

test_hintless_failure_replaces_expired_reset() {
    test_case "a new hintless failure refreshes an expired quota mark"
    local f meta errf="$FIXTURE/expired.err"
    f="$(octo_quota_dead_file)"
    meta="$(octo_quota_dead_meta_file)"
    octo_quota_mark_dead expiredprov 1
    printf 'expiredprov\t1\t1\n' > "$meta"
    touch -t 202001010000 "$f"
    if octo_quota_is_dead expiredprov; then
        test_fail "expired reset was still active"
        return
    fi
    printf 'HTTP 401 Unauthorized\n' > "$errf"
    quota_watcher_mark_after_exit 1 "$errf" /dev/null expiredprov
    if octo_quota_is_dead expiredprov && grep -q $'^expiredprov\t[0-9]*\tdefault$' "$meta"; then
        test_pass
    else
        test_fail "the new failure did not replace the expired reset with a fresh default mark"
    fi
}

test_hintless_mark_preserves_other_windows() {
    test_case "a hintless mark leaves an expired legacy provider eligible and preserves an active reset"
    if (
        WORKSPACE_DIR="$FIXTURE/legacy"
        local f meta
        f="$(octo_quota_dead_file)"
        meta="$(octo_quota_dead_meta_file)"
        mkdir -p "${f%/*}"
        printf '%s\n' legacy > "$f"
        touch -t 202001010000 "$f"
        octo_quota_mark_dead active 0 && octo_quota_mark_dead active && octo_quota_mark_dead recent &&
            octo_quota_is_dead active && octo_quota_is_dead recent && ! octo_quota_is_dead legacy &&
            grep -q $'^active\t[0-9]*\t0$' "$meta"
    ); then
        test_pass
    else
        test_fail "a fresh mark changed another provider's eligibility or shortened an active reset"
    fi
}

test_quota_lock_failure_is_reported() {
    test_case "mark and clear report lock failure without changing the cache"
    if (
        WORKSPACE_DIR="$FIXTURE/lock-failure"
        octo_quota_mark_dead original 0 || exit 1
        _octo_event_lock() { return 75; }
        ! octo_quota_mark_dead blocked 120 2> "$FIXTURE/mark-error" &&
            ! octo_quota_clear_dead original 2> "$FIXTURE/clear-error" &&
            grep -Fq 'could not acquire the cache lock' "$FIXTURE/mark-error" &&
            grep -Fq 'could not acquire the cache lock' "$FIXTURE/clear-error" &&
            octo_quota_is_dead original && ! octo_quota_is_dead blocked
    ); then
        test_pass
    else
        test_fail "lock refusal must be visible and leave persisted marks alone"
    fi
}

test_concurrent_marks_keep_both_reset_windows() {
    test_case "concurrent marks preserve both reset windows"
    local cache_meta barrier="$FIXTURE/quota-writers" first second
    cache_meta="$(octo_quota_dead_meta_file)"
    mkdir -p "$barrier"
    (
        mv() {
            if [[ "${2:-}" == "$cache_meta" ]]; then
                : > "$barrier/first-ready"
                local i
                for (( i=0; i<150; i++ )); do
                    [[ ! -f "$barrier/second-blocked" ]] || break
                    sleep 0.02
                done
                [[ -f "$barrier/second-blocked" ]] || return 1
            fi
            command mv "$@"
        }
        octo_quota_mark_dead firstwriter 111
    ) &
    first=$!
    local i
    for (( i=0; i<100; i++ )); do
        [[ ! -f "$barrier/first-ready" ]] || break
        sleep 0.02
    done
    if [[ ! -f "$barrier/first-ready" ]]; then
        wait "$first" || true
        test_fail "first writer failed to reach the publication barrier"
        return
    fi
    (
        python3() {
            local status=0
            command python3 "$@" || status=$?
            if [[ "$status" == 75 && "${2:-}" == "$cache_meta.lock" ]]; then
                : > "$barrier/second-blocked"
            fi
            return "$status"
        }
        octo_quota_mark_dead secondwriter 222
    ) &
    second=$!
    local status=0
    wait "$first" || status=1
    wait "$second" || status=1
    if [[ "$status" == 0 && -f "$barrier/second-blocked" ]] &&
       grep -q $'^firstwriter\t[0-9]*\t111$' "$cache_meta" &&
       grep -q $'^secondwriter\t[0-9]*\t222$' "$cache_meta"; then
        test_pass
    else
        test_fail "a concurrent writer lost a reset window"
    fi
}

test_codex_env_retains_timezone() {
    test_case "Codex's isolated process sees the quota parser timezone"
    local received
    received="$(CODEX_HOME="$FIXTURE/empty-codex" bash -c '
        cd "$1" || exit 1
        source scripts/lib/validation.sh
        source scripts/lib/provider-routing.sh
        resolve_provider_env() { :; }
        TZ=Pacific/Honolulu
        build_provider_env codex
        "${PROVIDER_ENV_ARRAY[@]}" bash -c '\''printf "%s\n" "${TZ:-unset}"'\''
    ' _ "$PROJECT_ROOT")"
    if [[ "$received" == Pacific/Honolulu ]]; then test_pass
    else test_fail "Codex received the timezone '$received'"; fi
}

test_is_agent_available_skips_dead() {
    test_case "is_agent_available returns false for a quota-dead provider"
    octo_quota_mark_dead perplexity
    # Minimal harness: define the guard exactly as orchestrate.sh uses it.
    _is_avail() {
        if declare -f octo_quota_is_dead >/dev/null 2>&1 && octo_quota_is_dead "${1%%-*}"; then
            return 1
        fi
        return 0
    }
    if ! _is_avail perplexity && _is_avail copilot; then test_pass
    else test_fail "quota-dead skip gate wrong"; fi
}

test_retired_gemini_timeout_override_absent() {
    test_case "spawn.sh uses the supervised workflow timeout without a Gemini-only override"
    if ! grep -q 'OCTOPUS_GEMINI_TIMEOUT' "$PROJECT_ROOT/scripts/lib/spawn.sh" && \
       grep -q 'octopus_effective_agent_timeout "${TIMEOUT:-0}"' "$PROJECT_ROOT/scripts/lib/spawn.sh" && \
       grep -q '"\$enhanced_prompt" "\$_attempt_timeout" "\$temp_input"' "$PROJECT_ROOT/scripts/lib/spawn.sh" && \
       grep -q 'run_with_timeout "\$timeout_secs"' "$PROJECT_ROOT/scripts/lib/heartbeat.sh"; then
        test_pass
    else test_fail "spawn.sh still exposes retired Gemini timeout behavior"; fi
}


# ── agy/gemini terminal signatures + marker TTL (oco-004 follow-up) ──────────

test_pattern_matches_agy_and_gemini_terminal_errors() {
    test_case "quota pattern matches agy 'Individual quota reached' and gemini IneligibleTierError"
    local errf="$FIXTURE/agy-gemini.err" outf="$FIXTURE/agy-gemini.out"
    : > "$outf"
    printf 'Error: Individual quota reached. Please upgrade your subscription to increase your limits. Resets in 156h9m1s.\n' > "$errf"
    if ! quota_watcher_has_match "$errf" "$outf"; then
        test_fail "agy 'Individual quota reached' not matched by OCTOPUS_QUOTA_PATTERN"
        return
    fi
    printf 'An unexpected critical error occurred:IneligibleTierError: This client is no longer supported for Gemini Code Assist for individuals.\n' > "$errf"
    if ! quota_watcher_has_match "$errf" "$outf"; then
        test_fail "gemini IneligibleTierError not matched by OCTOPUS_QUOTA_PATTERN"
        return
    fi
    test_pass
}

test_quota_dead_mark_expires() {
    test_case "quota-dead mark expires after TTL so a recovered provider is not retired forever"
    local f
    f="$(octo_quota_dead_file)"
    mkdir -p "$(dirname "$f")"
    : > "$f"
    octo_quota_mark_dead "ttl-probe"
    if ! octo_quota_is_dead "ttl-probe"; then
        test_fail "fresh mark should read as dead"
        return
    fi
    # Age this provider's row well past the default TTL.
    printf 'ttl-probe\t1\tdefault\n' > "$(octo_quota_dead_meta_file)"
    if octo_quota_is_dead "ttl-probe"; then
        test_fail "stale mark still reads as dead — provider would never recover"
        return
    fi
    # TTL=0 preserves the previous permanent behaviour for operators who want it.
    if ! OCTOPUS_QUOTA_DEAD_TTL=0 octo_quota_is_dead "ttl-probe"; then
        test_fail "OCTOPUS_QUOTA_DEAD_TTL=0 should disable expiry"
        return
    fi
    test_pass
}

test_check_providers_applies_dead_marker_to_every_provider() {
    test_case "shared readiness routes every available provider through the quota-dead downgrade"
    # The downgrade used to be opt-in per renderer. It now belongs to the
    # registry-backed readiness evaluator consumed by check-providers.sh.
    local checker="$PROJECT_ROOT/scripts/helpers/check-providers.sh"
    local readiness="$PROJECT_ROOT/scripts/lib/preflight.sh"
    if grep -Fq 'octo_provider_readiness_legacy' "$checker" &&
       grep -Fq 'octo_quota_is_dead "$provider"' "$readiness" &&
       ! grep -Eq '^(_octo_provider_state|provider_status)\(\)' "$checker"; then
        test_pass
    else
        test_fail "quota-dead policy is not centralized in shared readiness"
    fi
}

# A dead-mark written by a shim running under `env -i` must be visible to the
# reader. agy-exec.sh marks dead from inside the isolated
# environment; if WORKSPACE_DIR is not forwarded they write to the
# $HOME/.claude-octopus fallback while check-providers.sh reads
# $CLAUDE_PLUGIN_DATA, so the provider keeps advertising `available` and is
# reseated every session.
test_provider_env_forwards_workspace_dir() {
    test_case "build_provider_env forwards WORKSPACE_DIR into every isolated env"
    local out missing=""
    for p in agy codex; do
        out="$(WORKSPACE_DIR=/tmp/octo-wsdir-probe bash -c '
            cd "$1" || exit 1
            source scripts/lib/validation.sh 2>/dev/null
            source scripts/lib/provider-routing.sh
            build_provider_env "$2"
            printf "%s\n" "${PROVIDER_ENV_ARRAY[@]}"
        ' _ "$PROJECT_ROOT" "$p" 2>/dev/null)"
        printf '%s\n' "$out" | grep -q '^WORKSPACE_DIR=/tmp/octo-wsdir-probe$' || missing="$missing $p"
    done
    if [[ -z "$missing" ]]; then
        test_pass
    else
        test_fail "WORKSPACE_DIR not forwarded for:$missing"
    fi
}

test_dead_mark_survives_isolated_env() {
    test_case "a dead-mark written under the isolated env is visible to the reader"
    local th pd res
    th="$(mktemp -d)"; pd="$(mktemp -d)"
    res="$(HOME="$th" WORKSPACE_DIR="$pd" bash -c '
        cd "$1" || exit 1
        source scripts/lib/validation.sh 2>/dev/null
        source scripts/lib/provider-routing.sh
        build_provider_env agy
        "${PROVIDER_ENV_ARRAY[@]}" bash -c "cd \"$1\"; source scripts/lib/quota-watcher.sh; octo_quota_mark_dead agy 0" _ "$1"
        source scripts/lib/quota-watcher.sh
        octo_quota_is_dead agy && echo DEAD || echo ALIVE
    ' _ "$PROJECT_ROOT" 2>/dev/null)"
    rm -rf "$th" "$pd"
    if [[ "$res" == "DEAD" ]]; then
        test_pass
    else
        test_fail "mark written under env -i was invisible to the reader (got '$res')"
    fi
}

test_quota_cleanup_preserves_supervisor_owned_groups() {
    test_case "quota cleanup stops owned groups when supervisor cleanup is delayed"
    if (
        source "$PROJECT_ROOT/scripts/lib/heartbeat.sh"
        source "$PROJECT_ROOT/scripts/lib/spawn.sh"
        export QUOTA_SUPERVISION_FIXTURE="$FIXTURE/supervision"
        mkdir -p "$QUOTA_SUPERVISION_FIXTURE"
        eval "$(declare -f _octo_timeout_supervisor_handle_signal |
            sed '1s/_octo_timeout_supervisor_handle_signal/real_supervisor_handle_signal/')"
        _octo_timeout_supervisor_handle_signal() {
            # Model a handler scheduled after the old one-second KILL grace.
            sleep 3
            real_supervisor_handle_signal "$@"
        }
        cat > "$QUOTA_SUPERVISION_FIXTURE/provider" <<'PROVIDER'
#!/usr/bin/env bash
cat >/dev/null
printf '%s\n' "$$" > "$QUOTA_SUPERVISION_FIXTURE/provider.pid"
printf '%s\n' 'ERROR: Individual quota reached.' >&2
exec sleep 30
PROVIDER
        chmod +x "$QUOTA_SUPERVISION_FIXTURE/provider"
        quota_start=$SECONDS
        # The outer substitution must finish, not just the worker's capture.
        # A stranded 60-second timer otherwise retains its output descriptor.
        worker=$(
            set -m
            (
                octo_capture_current_shell_pid || exit 1
                PID_FILE="$QUOTA_SUPERVISION_FIXTURE/pids"
                worker_identity=$(octopus_pid_register "$OCTO_CAPTURED_SHELL_PID" fixture quota) || exit 1
                watcher=$(start_quota_watcher "$OCTO_CAPTURED_SHELL_PID" \
                    "$QUOTA_SUPERVISION_FIXTURE/err" "$QUOTA_SUPERVISION_FIXTURE/out" \
                    quota_watcher_kill_spawn_children quota supervision-fixture \
                    "$QUOTA_SUPERVISION_FIXTURE/fired" "$worker_identity")
                capture_rc=0
                octopus_capture_provider_output question 60 "$QUOTA_SUPERVISION_FIXTURE/in" \
                    "$QUOTA_SUPERVISION_FIXTURE/out" "$QUOTA_SUPERVISION_FIXTURE/err" \
                    "$QUOTA_SUPERVISION_FIXTURE/provider" || capture_rc=$?
                printf '%s\n' "$capture_rc" > "$QUOTA_SUPERVISION_FIXTURE/status"
                stop_quota_watcher "$watcher"
            ) &
            printf '%s\n' "$!"
        )
        elapsed=$((SECONDS - quota_start))
        [[ "$worker" =~ ^[0-9]+$ && "$elapsed" -lt 15 && \
           -s "$QUOTA_SUPERVISION_FIXTURE/fired" ]] || exit 1
        [[ "$(cat "$QUOTA_SUPERVISION_FIXTURE/status")" =~ ^(137|143)$ ]] || exit 1
        provider_pid=$(cat "$QUOTA_SUPERVISION_FIXTURE/provider.pid")
        provider_state=$(ps -o stat= -p "$provider_pid" 2>/dev/null || true)
        [[ -z "$provider_state" || "$provider_state" == *Z* ]]
    ); then test_pass
    else test_fail "quota cleanup orphaned a provider/timer or lost termination status"; fi
}

test_quota_cleanup_stops_reparented_group_member() {
    local admission_mode="${1:-stable}"
    test_case "quota cleanup stops a reparented helper with $admission_mode leader admission"
    if (
        source "$PROJECT_ROOT/scripts/lib/heartbeat.sh"
        source "$PROJECT_ROOT/scripts/lib/spawn.sh"
        export QUOTA_ORPHAN_FIXTURE="$FIXTURE/orphan-$admission_mode"
        export QUOTA_ADMISSION_MODE="$admission_mode"
        mkdir -p "$QUOTA_ORPHAN_FIXTURE"
        cat > "$QUOTA_ORPHAN_FIXTURE/provider.py" <<'PROVIDER'
import os
from pathlib import Path
import signal
import sys
import time

root = Path(os.environ["QUOTA_ORPHAN_FIXTURE"])
sys.stdin.read()
(root / "provider.pid").write_text(str(os.getpid()))
intermediate = os.fork()
if intermediate == 0:
    if os.fork() != 0:
        os._exit(0)
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    (root / "helper.pid").write_text(str(os.getpid()))
    while True:
        time.sleep(1)
os.waitpid(intermediate, 0)
while not (root / "helper.pid").exists():
    time.sleep(0.01)
print("ERROR: Individual quota reached.", file=sys.stderr, flush=True)
time.sleep(30)
PROVIDER
        if [[ "$admission_mode" == reaped ]]; then
            eval "$(declare -f _octo_timeout_job_is_running |
                sed '1s/_octo_timeout_job_is_running/real_job_is_running/')"
            _octo_timeout_job_is_running() {
                local status=0
                real_job_is_running "$@" || status=$?
                if [[ "$1" == "${provider_pid:-}" && "$status" == 0 &&
                      -e "$QUOTA_ORPHAN_FIXTURE/helper.pid" &&
                      ! -e "$QUOTA_ORPHAN_FIXTURE/reaped" ]]; then
                    # The supervisor owns this unreaped job. Reap it after the
                    # real running check, then hold its pending group cleanup.
                    kill -KILL "$provider_pid"
                    wait "$provider_pid" 2>/dev/null || true
                    touch "$QUOTA_ORPHAN_FIXTURE/reaped"
                    while :; do /bin/sleep 0.02; done
                fi
                return "$status"
            }
        elif [[ "$admission_mode" == churn ]]; then
            cat > "$QUOTA_ORPHAN_FIXTURE/churn.py" <<'CHURN'
from contextlib import contextmanager
import importlib.util
import os
from pathlib import Path
import subprocess
import sys

spec = importlib.util.spec_from_file_location("process_control", sys.argv.pop(1))
control = importlib.util.module_from_spec(spec)
spec.loader.exec_module(control)
root = Path(os.environ["QUOTA_ORPHAN_FIXTURE"])
original_scandir = os.scandir
original_read = Path.read_bytes
pending = {}

@contextmanager
def scandir(path):
    if str(path) != "/proc":
        with original_scandir(path) as entries:
            yield entries
        return
    # Each real procfs snapshot contains an unrelated process that exits just
    # before its stat read. Complete global scans therefore never stabilize.
    with subprocess.Popen([sys.executable, "-c", "import time; time.sleep(30)"]) as child:
        pending[str(Path("/proc", str(child.pid), "stat"))] = child
        try:
            with original_scandir(path) as entries:
                yield iter(list(entries))
        finally:
            child.kill()
            child.wait()
            pending.clear()

def read(path):
    child = pending.get(str(path))
    if child is not None:
        child.kill()
        child.wait()
        with (root / "churn").open("a") as record:
            record.write("exit\n")
    return original_read(path)

os.scandir = scandir
Path.read_bytes = read
sys.exit(control.main())
CHURN
            eval "$(declare -f _octo_pid_python_run | sed '1s/_octo_pid_python_run/real_pid_python_run/')"
            _octo_pid_python_run() {
                if [[ "$1" == */process_control.py ]]; then
                    real_pid_python_run "$QUOTA_ORPHAN_FIXTURE/churn.py" "$@"
                else
                    real_pid_python_run "$@"
                fi
            }
        fi
        quota_start=$SECONDS
        worker=$(
            set -m
            (
                octo_capture_current_shell_pid || exit 1
                PID_FILE="$QUOTA_ORPHAN_FIXTURE/pids"
                worker_identity=$(octopus_pid_register "$OCTO_CAPTURED_SHELL_PID" fixture quota) || exit 1
                watcher=$(start_quota_watcher "$OCTO_CAPTURED_SHELL_PID" \
                    "$QUOTA_ORPHAN_FIXTURE/err" "$QUOTA_ORPHAN_FIXTURE/out" \
                    quota_watcher_kill_spawn_children quota orphan-fixture \
                    "$QUOTA_ORPHAN_FIXTURE/fired" "$worker_identity")
                capture_rc=0
                octopus_capture_provider_output question 16 "$QUOTA_ORPHAN_FIXTURE/in" \
                    "$QUOTA_ORPHAN_FIXTURE/out" "$QUOTA_ORPHAN_FIXTURE/err" \
                    python3 "$QUOTA_ORPHAN_FIXTURE/provider.py" || capture_rc=$?
                printf '%s\n' "$capture_rc" > "$QUOTA_ORPHAN_FIXTURE/status"
                stop_quota_watcher "$watcher"
            ) &
            printf '%s\n' "$!"
        )
        elapsed=$((SECONDS - quota_start))
        helper_pid=$(cat "$QUOTA_ORPHAN_FIXTURE/helper.pid")
        helper_state=$(ps -o stat= -p "$helper_pid" 2>/dev/null || true)
        # Always clean the inert helper, even when the regression fails.
        _octo_pid_python_run "${PROJECT_ROOT}/scripts/helpers/process_control.py" \
            "$helper_pid" --frozen >/dev/null 2>&1 || true
        [[ "$worker" =~ ^[0-9]+$ && "$elapsed" -lt 15 && \
           -s "$QUOTA_ORPHAN_FIXTURE/fired" ]] || exit 1
        [[ "$(cat "$QUOTA_ORPHAN_FIXTURE/status")" =~ ^(137|143)$ ]] || exit 1
        if [[ "$admission_mode" == reaped ]]; then
            [[ -e "$QUOTA_ORPHAN_FIXTURE/reaped" ]] || exit 1
        fi
        [[ -z "$helper_state" || "$helper_state" == *Z* ]]
    ); then test_pass
    else test_fail "quota cleanup left an already-reparented group member alive"; fi
}

test_quota_cleanup_retries_refusal() {
    test_case "quota cleanup retries transient refusal and bounds persistent refusal"
    if (
        source "${QUOTA_RETRY_LIB_ROOT:-$PROJECT_ROOT}/scripts/lib/quota-watcher.sh"
        sleep() { command sleep 0.02; }
        for mode in recover refuse; do
            retry_dir="$FIXTURE/retry-$mode"
            mkdir -p "$retry_dir"
            _retry_stop() {
                [[ "${2:-}" == registered-worker ]] || return 1
                printf 'attempt\n' >> "$retry_dir/attempts"
                [[ "$mode" == recover && "$(wc -l < "$retry_dir/attempts")" -ge 3 ]] || return 1
                kill "$1"
            }
            _octo_quota_mark() { printf 'dead\n' >> "$retry_dir/dead"; }
            log() { printf '%s\n' "$1" >> "$retry_dir/log"; }
            command sleep 30 &
            target=$!
            watcher=$(start_quota_watcher "$target" "$retry_dir/err" "$retry_dir/out" \
                _retry_stop retry retry-fixture "$retry_dir/fired" registered-worker)
            printf 'ERROR: Individual quota reached.\n' > "$retry_dir/err"
            for attempt in {1..250}; do
                count=$(wc -l < "$retry_dir/attempts" 2>/dev/null || printf 0)
                if [[ "$mode" == recover && "$count" -ge 3 ]] || \
                   { [[ "$mode" == refuse ]] && grep -q ERROR "$retry_dir/log" 2>/dev/null; }; then break; fi
                sleep 0.02
            done
            sleep 0.02
            count=$(wc -l < "$retry_dir/attempts" 2>/dev/null || printf 0)
            kill "$target" 2>/dev/null || true
            wait "$target" 2>/dev/null || true
            stop_quota_watcher "$watcher"
            expected=3
            [[ "$mode" != refuse ]] || expected=5
            [[ "$count" -eq "$expected" && -s "$retry_dir/fired" ]] || exit 1
            [[ "$(wc -l < "$retry_dir/dead")" -eq 1 ]] || exit 1
            [[ "$(grep -c WARN "$retry_dir/log")" -eq 1 ]] || exit 1
            [[ "$mode" != refuse ]] || grep -q ERROR "$retry_dir/log" || exit 1
        done
    ); then test_pass
    else test_fail "cleanup was not retried safely or exceeded its retry bound"; fi
}

test_quota_cleanup_refuses_unverified_processes() {
    test_case "refused native quota cleanup never falls back to numeric signals"
    if (
        source "$PROJECT_ROOT/scripts/lib/spawn.sh"
        _octo_pid_python_run() { touch "$FIXTURE/native-refusal-reached"; return 1; }
        kill() { touch "$FIXTURE/unsafe-signal"; }
        pkill() { touch "$FIXTURE/unsafe-signal"; }
        log() { printf '%s\n' "$2" > "$FIXTURE/cleanup-refusal"; }
        cleanup_rc=0
        quota_watcher_kill_spawn_children 999999 fixture-identity || cleanup_rc=$?
        [[ "$cleanup_rc" != 0 && ! -e "$FIXTURE/unsafe-signal" &&
           -e "$FIXTURE/native-refusal-reached" ]] &&
            grep -Fq 'owned descendants could not be verified' "$FIXTURE/cleanup-refusal"
    ); then test_pass
    else test_fail "unverified cleanup signalled a numeric PID or claimed success"; fi
}

test_quota_dead_cache_roundtrip
test_quota_dead_cache_dedup
test_provider_env_forwards_workspace_dir
test_dead_mark_survives_isolated_env
test_pattern_matches_terminal_errors
test_watcher_marks_dead_on_match
test_watcher_records_the_line_it_fast_failed_on
test_reset_hint_reads_provider_windows
test_watcher_uses_one_diagnostic
test_reset_deadline_survives_lock_delay
test_reset_ttl_counts_to_the_named_reset
test_mark_after_exit_uses_the_reset_window
test_post_exit_reset_refines_default_mark
test_quota_metadata_failure_preserves_membership
test_hintless_failure_replaces_expired_reset
test_hintless_mark_preserves_other_windows
test_quota_lock_failure_is_reported
test_concurrent_marks_keep_both_reset_windows
test_codex_env_retains_timezone
test_is_agent_available_skips_dead
test_retired_gemini_timeout_override_absent
test_pattern_matches_agy_and_gemini_terminal_errors
test_quota_dead_mark_expires
test_check_providers_applies_dead_marker_to_every_provider
test_quota_cleanup_preserves_supervisor_owned_groups
test_quota_cleanup_stops_reparented_group_member
test_quota_cleanup_stops_reparented_group_member reaped
test_quota_cleanup_stops_reparented_group_member churn
test_quota_cleanup_retries_refusal
test_quota_cleanup_refuses_unverified_processes

test_summary
;;
quota-watcher)
# Unit tests for shared quota fast-fail watcher helpers.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/quota-watcher.sh"

test_suite "quota watcher helper"

log() { :; }

test_case "quota_watcher_has_match detects quota text in stderr"
tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT
err_file="$tmp_dir/agent.err"
out_file="$tmp_dir/agent.out"
printf '%s\n' "RetryableQuotaError: exhausted your capacity" > "$err_file"
touch "$out_file"
if quota_watcher_has_match "$err_file" "$out_file"; then
    test_pass
else
    test_fail "quota pattern was not detected"
fi

test_case "quota_watcher_has_match detects the codex usage-limit error line"
printf '%s\n' "ERROR: You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/codex/settings/usage to purchase more credits or try again at 10:25 PM." > "$out_file"
: > "$err_file"
if quota_watcher_has_match "$err_file" "$out_file"; then
    test_pass
else
    test_fail "codex usage-limit error line was not detected"
fi

test_case "quota_watcher_has_match ignores the codex message quoted in grep output"
printf '%s\n' "scripts/lib/quota-watcher.sh:22:#   \"ERROR: You've hit your usage limit\" — codex CLI" > "$out_file"
if quota_watcher_has_match "$err_file" "$out_file"; then
    test_fail "a grepped quote of the codex message matched as a live quota error"
else
    test_pass
fi

test_case "quota_watcher_has_match detects the claude session-limit line (sail-cruisey council 2026-11-05)"
printf '%s\n' "You've hit your session limit · resets 7:10pm (America/New_York)" > "$out_file"
: > "$err_file"
if quota_watcher_has_match "$err_file" "$out_file"; then
    test_pass
else
    test_fail "claude session-limit line was not detected"
fi

test_case "quota_watcher_has_match ignores the claude message quoted mid-line"
printf '%s\n' "The seat wrote: You've hit your session limit, so I stopped." > "$out_file"
if quota_watcher_has_match "$err_file" "$out_file"; then
    test_fail "a quoted session-limit message matched as a live quota error"
else
    test_pass
fi

test_case "quota_watcher_mark_after_exit marks a provider that failed on a quota error"
export WORKSPACE_DIR="$tmp_dir/workspace"
printf '%s\n' "ERROR: You've hit your usage limit. Try again at 10:25 PM." > "$err_file"
: > "$out_file"
quota_watcher_mark_after_exit 1 "$err_file" "$out_file" codex
if octo_quota_is_dead codex; then
    test_pass
else
    test_fail "codex was not marked quota-dead after a failed exit with the usage-limit error"
fi

test_case "quota_watcher_mark_after_exit leaves a successful exit unmarked"
octo_quota_clear_dead codex
quota_watcher_mark_after_exit 0 "$err_file" "$out_file" codex
if octo_quota_is_dead codex; then
    test_fail "a zero exit was marked quota-dead"
else
    test_pass
fi

test_case "quota_watcher_mark_after_exit leaves a failure without a quota signature unmarked"
printf '%s\n' "error: unexpected argument '--foo' found" > "$err_file"
quota_watcher_mark_after_exit 2 "$err_file" "$out_file" codex
if octo_quota_is_dead codex; then
    test_fail "a non-quota failure was marked quota-dead"
else
    test_pass
fi
unset WORKSPACE_DIR

test_case "streaming session-limit text cannot stop a provider before it exits"
printf '%s\n' "You've hit your session limit · resets 7:10pm" > "$out_file"
: > "$err_file"
if quota_watcher_has_match "$err_file" "$out_file" stream; then
    test_fail "an incomplete stdout reply was treated as a terminal CLI status"
else
    test_pass
fi

test_case "a failed standalone session-limit status marks Claude unavailable"
export WORKSPACE_DIR="$tmp_dir/session-status"
quota_watcher_mark_after_exit 1 "$err_file" "$out_file" claude
if octo_quota_is_dead claude; then test_pass; else test_fail "standalone failed CLI status was ignored"; fi

for quote_style in fence context; do
    test_case "a session-limit line inside $quote_style reply text leaves the provider available"
    octo_quota_clear_dead claude
    if [[ "$quote_style" == fence ]]; then
        printf '%s\n' '```text' "You've hit your session limit · resets 7:10pm" '```' > "$out_file"
    else
        printf '%s\n' 'The fixture printed this diagnostic:' "You've hit your session limit · resets 7:10pm" > "$out_file"
    fi
    quota_watcher_mark_after_exit 1 "$err_file" "$out_file" claude
    if octo_quota_is_dead claude; then test_fail "quoted status marked a healthy provider dead"; else test_pass; fi
done
unset WORKSPACE_DIR

test_case "start_quota_watcher invokes callback and stops target"
flag_file="$tmp_dir/callback.flag"
test_quota_callback() {
    local target_pid="$1"
    printf '%s\n' "$target_pid" > "$flag_file"
    kill "$target_pid" 2>/dev/null || true
}

( trap 'exit 0' TERM; while true; do sleep 1; done ) &
target_pid=$!
watcher_pid=$(start_quota_watcher "$target_pid" "$err_file" "$out_file" test_quota_callback "quota test")
printf '%s\n' "TerminalQuotaError" > "$out_file"

for _ in 1 2 3 4 5; do
    [[ -s "$flag_file" ]] && break
    sleep 1
done
stop_quota_watcher "$watcher_pid"
kill "$target_pid" 2>/dev/null || true
wait "$target_pid" 2>/dev/null || true

if [[ -s "$flag_file" ]]; then
    test_pass
else
    test_fail "quota watcher did not invoke callback"
fi

test_summary
;;
smoke-quota-cache)
# A smoke-test failure that is not a definitive quota or auth rejection must not
# outlive the run that saw it. An unknown error, a timeout or a sandbox denial
# once wrote the provider to the quota-dead cache, and the next preflight then
# reported it as "degraded (quota)" without calling it (sail-cruisey #2905).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "smoke failures and the quota-dead cache"

log() { :; }
unset CODEX_SANDBOX SANDBOX_RUNTIME OCTOPUS_QUOTA_DEAD_TTL || true

WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
HOME="$TEST_TMP_DIR/home"
mkdir -p "$WORKSPACE_DIR" "$HOME"

# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/quota-watcher.sh"
# shellcheck source=/dev/null
source "$PROJECT_ROOT/scripts/lib/smoke.sh"

pass_count=0
fail_count=0
skip_count=0

reset_cache() {
    rm -f "$(octo_quota_dead_file)" "$(octo_quota_dead_meta_file)"
    _OCTO_QUOTA_RUN_DEAD=" "
    _OCTO_QUOTA_RUN_RECHECK=" "
}

# A fresh shell that sources the libraries again: what the next preflight sees.
next_run_is_dead() {
    WORKSPACE_DIR="$WORKSPACE_DIR" bash -c '
        log() { :; }
        source "$1/scripts/lib/quota-watcher.sh"
        octo_quota_is_dead "$2"' _ "$PROJECT_ROOT" "$1"
}

for result in "UNKNOWN:model" "TIMEOUT:model" "SANDBOX_DENIED:model" "MODEL_NOT_FOUND:model" "POLICY_BLOCKED:model"; do
    test_case "a ${result%%:*} smoke result is not written to the quota-dead cache"
    reset_cache
    _smoke_tally_result "claude" "$result"
    if [[ ! -s "$(octo_quota_dead_file)" ]] && ! next_run_is_dead claude; then
        test_pass
    else
        test_fail "${result%%:*} was cached: $(cat "$(octo_quota_dead_file)" 2>/dev/null)"
    fi
done

test_case "an unknown smoke failure still excludes the provider for the rest of this run"
reset_cache
_smoke_tally_result "claude" "UNKNOWN:model"
if octo_quota_is_dead claude; then
    test_pass
else
    test_fail "a provider that just failed its smoke test is selectable again in the same run"
fi

test_case "a passing smoke result clears the run-local exclusion"
_smoke_tally_result "claude" "PASS"
if ! octo_quota_is_dead claude; then
    test_pass
else
    test_fail "claude passed but stayed excluded"
fi

for result in "AUTH_FAILURE:model" "RATE_LIMITED:model"; do
    test_case "a ${result%%:*} smoke result is cached with its own timestamp"
    reset_cache
    _smoke_tally_result "agy" "$result"
    if grep -qxF agy "$(octo_quota_dead_file)" 2>/dev/null &&
       grep -qE '^agy	[0-9]+	default$' "$(octo_quota_dead_meta_file)" 2>/dev/null &&
       next_run_is_dead agy; then
        test_pass
    else
        test_fail "${result%%:*} was not cached per provider: file=$(cat "$(octo_quota_dead_file)" 2>/dev/null) meta=$(cat "$(octo_quota_dead_meta_file)" 2>/dev/null)"
    fi
done

test_case "a smoke default and a provider reset retain the explicit window in either order"
reset_cache
reset_line="$TEST_TMP_DIR/reset.err"
printf "ERROR: You've hit your usage limit. Try again in 2m.\n" > "$reset_line"
_smoke_tally_result codex RATE_LIMITED:model
quota_watcher_mark_after_exit 1 "$reset_line" /dev/null codex
if grep -q $'^codex\t[0-9]*\t180$' "$(octo_quota_dead_meta_file)"; then
    _smoke_tally_result codex AUTH_FAILURE:model
    if grep -q $'^codex\t[0-9]*\t180$' "$(octo_quota_dead_meta_file)"; then
        test_pass
    else
        test_fail "the later smoke result replaced the provider reset"
    fi
else
    test_fail "the earlier smoke result prevented a provider reset"
fi

test_case "nothing is cached while running inside a Codex sandbox"
reset_cache
CODEX_SANDBOX=seatbelt _smoke_tally_result "agy" "AUTH_FAILURE:model"
if [[ ! -s "$(octo_quota_dead_file)" ]] && ! next_run_is_dead agy && octo_quota_is_dead agy; then
    test_pass
else
    test_fail "a sandboxed auth failure was cached: $(cat "$(octo_quota_dead_file)" 2>/dev/null)"
fi

test_case "nothing is cached while running inside a sandbox runtime"
reset_cache
SANDBOX_RUNTIME=1 _smoke_tally_result "agy" "RATE_LIMITED:model"
if [[ ! -s "$(octo_quota_dead_file)" ]]; then
    test_pass
else
    test_fail "a sandboxed rate-limit failure was cached"
fi

test_case "Operation not permitted is classified as a sandbox denial"
if [[ "$(_classify_smoke_error 'bash: /dev/fd/62: Operation not permitted')" == SANDBOX_DENIED ]] &&
   [[ "$(_classify_smoke_error 'connect EPERM 127.0.0.1:443 (forbidden by sandbox)')" == SANDBOX_DENIED ]] &&
   [[ "$(_classify_smoke_error 'Error: 401 Unauthorized')" == AUTH_FAILURE ]]; then
    test_pass
else
    test_fail "sandbox stderr was not classified as SANDBOX_DENIED"
fi

test_case "the sandbox denial message names the sandbox, not the provider"
out="$(RED="" YELLOW="" NC="" DIM="" _display_smoke_test_error claude SANDBOX_DENIED model)"
if [[ "$out" == *sandbox* && "$out" != *"unknown error"* ]]; then
    test_pass
else
    test_fail "unexpected message: $out"
fi

test_case "preflight labels a cached quota entry as cached, with when it was written"
reset_cache
octo_quota_mark_dead codex 3600
marked="$(cut -f2 "$(octo_quota_dead_meta_file)")"
expected_time="$(date -r "$marked" +%H:%M 2>/dev/null || date -d "@$marked" +%H:%M)"
readiness="$(
    log() { :; }
    source "$PROJECT_ROOT/scripts/lib/preflight.sh" 2>/dev/null
    codex() { :; }
    export "OPENAI_API_KEY=sk-test-not-a-real-key"
    octo_provider_readiness_result codex static 2>/dev/null
)"
if jq -e --arg t "$expected_time" '.reason_code == "quota" and (.remediation | test("cached " + $t)) and (.remediation | test("not re-checked"))' <<< "$readiness" >/dev/null 2>&1; then
    test_pass
else
    test_fail "readiness did not label the cached entry: $readiness"
fi

test_case "a run-local failure is reported as this run's failure, not a cached quota mark"
reset_cache
octo_quota_mark_failed_this_run codex
readiness="$(
    log() { :; }
    source "$PROJECT_ROOT/scripts/lib/preflight.sh" 2>/dev/null
    codex() { :; }
    export "OPENAI_API_KEY=sk-test-not-a-real-key"
    octo_provider_readiness_result codex static 2>/dev/null
)"
if jq -e '.status == "degraded" and .reason_code == "health-failed" and (.remediation | test("not cached")) and (.remediation | test("[Cc]ached [0-9]|quota") | not)' <<< "$readiness" >/dev/null 2>&1; then
    test_pass
else
    test_fail "run-local failure reported as: $readiness"
fi

test_case "a cached mark without its own timestamp is labelled cached with no time"
reset_cache
octo_quota_mark_dead agy 3600
# Simulate a provider marked by a version that only wrote the membership file.
printf '%s\n' codex >> "$(octo_quota_dead_file)"
readiness="$(
    log() { :; }
    source "$PROJECT_ROOT/scripts/lib/preflight.sh" 2>/dev/null
    codex() { :; }
    export "OPENAI_API_KEY=sk-test-not-a-real-key"
    octo_provider_readiness_result codex static 2>/dev/null
)"
if jq -e '.reason_code == "quota" and (.remediation | test("\\(cached, not re-checked\\)"))' <<< "$readiness" >/dev/null 2>&1; then
    test_pass
else
    test_fail "a shared mtime was shown as codex's mark time: $readiness"
fi

# provider_smoke_test with every probe stubbed: claude passes, agy as given.
smoke_bin="$TEST_TMP_DIR/smoke-bin"
mkdir -p "$smoke_bin"
printf '#!/usr/bin/env bash\nexit 0\n' > "$smoke_bin/agy"
printf '#!/usr/bin/env bash\nexit 0\n' > "$smoke_bin/claude"
chmod +x "$smoke_bin/agy" "$smoke_bin/claude"
secure_tempfile() { mktemp "$TEST_TMP_DIR/${1:-tmp}.XXXXXX"; }
STUB_AGY_RESULT="PASS"
_smoke_test_provider() {
    case "$1" in
        claude) echo "PASS" > "$3" ;;
        agy) echo "$STUB_AGY_RESULT" > "$3" ;;
        *) echo "SKIP" > "$3" ;;
    esac
}
SKIP_SMOKE_TEST=false
SMOKE_TEST_CACHE_FILE="$WORKSPACE_DIR/.smoke-cache"
PREFLIGHT_CACHE_TTL=3600
run_smoke() {
    reset_cache
    rm -f "$SMOKE_TEST_CACHE_FILE"
    pass_count=0 fail_count=0 skip_count=0
    (
        unset OCTOPUS_SKIP_PROVIDER_PROBES CLAUDE_CODE_REMOTE OCTOPUS_REMOTE_SESSION OCTOPUS_COUNCIL_DEFAULT_PROVIDERS
        RED="" YELLOW="" GREEN="" NC="" DIM="" CYAN=""
        PATH="$smoke_bin:/usr/bin:/bin" provider_smoke_test true >/dev/null 2>&1
    )
}

test_case "a degraded smoke pass with an unknown failure does not cache a pass"
STUB_AGY_RESULT="UNKNOWN:model"
if run_smoke && [[ "$(sed -n '3p' "$SMOKE_TEST_CACHE_FILE" 2>/dev/null)" == 1 ]] && ! smoke_test_cache_valid; then
    test_pass
else
    test_fail "the next process would reuse a pass: cache=$(tr '\n' '|' < "$SMOKE_TEST_CACHE_FILE" 2>/dev/null)"
fi

test_case "a timeout does not stop a smoke pass from being cached (slow is not dead)"
STUB_AGY_RESULT="TIMEOUT:model"
if run_smoke && [[ "$(sed -n '3p' "$SMOKE_TEST_CACHE_FILE" 2>/dev/null)" == 0 ]]; then
    test_pass
else
    test_fail "cache=$(tr '\n' '|' < "$SMOKE_TEST_CACHE_FILE" 2>/dev/null)"
fi

test_case "a clean smoke pass is still cached"
STUB_AGY_RESULT="PASS"
if run_smoke && [[ "$(sed -n '3p' "$SMOKE_TEST_CACHE_FILE" 2>/dev/null)" == 0 ]]; then
    test_pass
else
    test_fail "cache=$(tr '\n' '|' < "$SMOKE_TEST_CACHE_FILE" 2>/dev/null)"
fi

test_case "preflight does not cache a pass after an inconclusive smoke failure"
pf_out="$(
    log() { :; }
    source "$PROJECT_ROOT/scripts/lib/config-display.sh" 2>/dev/null
    source "$PROJECT_ROOT/scripts/lib/preflight.sh" 2>/dev/null
    PREFLIGHT_CACHE_FILE="$WORKSPACE_DIR/.preflight-cache"
    rm -f "$PREFLIGHT_CACHE_FILE"
    RED="" YELLOW="" GREEN="" NC="" DIM="" CYAN=""
    octo_provider_readiness_result() { printf '{"provider":"%s","status":"available","reason_code":"ready","remediation":""}\n' "$1"; }
    check_codex_auth_freshness() { return 0; }
    detect_enterprise_backend() { :; }
    init_workspace() { :; }
    provider_smoke_test() { octo_quota_mark_failed_this_run agy; return 0; }
    preflight_check true >/dev/null 2>&1; rc=$?
    printf '%s %s\n' "$rc" "$(preflight_cache_read 2>/dev/null)"
)"
if [[ "$pf_out" == "0 1" ]]; then
    test_pass
else
    test_fail "rc and cached status: $pf_out"
fi

test_summary
;;
quality-retry-env-and-unlimited)
# Regression checks for quality retry environment overrides and unlimited retry mode.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
TEST_TMP_DIR="${TEST_TMP_DIR:-/tmp/octopus-tests-$$}"
trap 'rm -rf "$TEST_TMP_DIR"' EXIT INT TERM

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "quality retry env and unlimited"

prepare_quality_fixture() {
    export WORKSPACE_DIR="$TEST_TMP_DIR/workspace"
    export RESULTS_DIR="$TEST_TMP_DIR/results"
    mkdir -p "$WORKSPACE_DIR" "$RESULTS_DIR"
}

test_case "quality.sh preserves LOOP_UNTIL_APPROVED and MAX_QUALITY_RETRIES from env"
if (
    prepare_quality_fixture
    export LOOP_UNTIL_APPROVED=true
    export MAX_QUALITY_RETRIES=unlimited
    export CLAUDE_OCTOPUS_MAX_RETRIES=3
    source "$PROJECT_ROOT/scripts/lib/quality.sh"
    [[ "$LOOP_UNTIL_APPROVED" == "true" ]] && [[ "$MAX_QUALITY_RETRIES" == "unlimited" ]]
); then
    test_pass
else
    test_fail "quality.sh overwrote retry env overrides"
fi

test_case "unlimited retry mode keeps retrying regardless of retry count"
if (
    prepare_quality_fixture
    export LOOP_UNTIL_APPROVED=true
    source "$PROJECT_ROOT/scripts/lib/quality.sh"
    for unlimited_alias in unlimited infinite inf forever -1 UNLIMITED; do
        export MAX_QUALITY_RETRIES="$unlimited_alias"
        [[ "$(evaluate_quality_branch 66 0)" == "retry" ]] || exit 1
        [[ "$(evaluate_quality_branch 66 1000)" == "retry" ]] || exit 1
        [[ "$(quality_retry_limit)" == "∞" ]] || exit 1
    done
); then
    test_pass
else
    test_fail "unlimited retry mode did not keep retry branch open"
fi

test_case "finite retry mode still stops at configured limit"
if (
    prepare_quality_fixture
    export LOOP_UNTIL_APPROVED=true
    export MAX_QUALITY_RETRIES=2
    source "$PROJECT_ROOT/scripts/lib/quality.sh"
    [[ "$(evaluate_quality_branch 66 0)" == "retry" ]] &&
    [[ "$(evaluate_quality_branch 66 1)" == "retry" ]] &&
    [[ "$(evaluate_quality_branch 66 2)" == "abort" ]]
); then
    test_pass
else
    test_fail "finite retry limit no longer stops at configured max"
fi

test_case "CLAUDE_OCTOPUS_MAX_RETRIES remains fallback when MAX_QUALITY_RETRIES unset"
if (
    prepare_quality_fixture
    unset MAX_QUALITY_RETRIES || true
    export LOOP_UNTIL_APPROVED=true
    export CLAUDE_OCTOPUS_MAX_RETRIES=5
    source "$PROJECT_ROOT/scripts/lib/quality.sh"
    [[ "$MAX_QUALITY_RETRIES" == "5" ]] &&
    [[ "$(quality_retry_limit)" == "5" ]] &&
    [[ "$(evaluate_quality_branch 66 4)" == "retry" ]] &&
    [[ "$(evaluate_quality_branch 66 5)" == "abort" ]]
); then
    test_pass
else
    test_fail "CLAUDE_OCTOPUS_MAX_RETRIES fallback no longer works"
fi

test_summary
;;
*)
    printf 'unknown test group: %s\n' "$octo_group" >&2
    exit 2
    ;;
esac
exit
fi

suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1
group_pid=
group_tag=

# Usage: octo_reap TERM|KILL PID TAG. TERM signals the worker tree and tagged
# processes once. KILL freezes them until no new member appears, kills them,
# and fails unless none remain (including PPID=1 orphans that carry the tag).
octo_reap() {
    python3 -I - "$@" <<'OCTO_REAP_PY'
import os
import signal
import struct
import subprocess
import sys
import time

mode, root, tag = sys.argv[1], sys.argv[2], sys.argv[3]
root = int(root) if root else 0
entry = ("OCTO_GROUP_TAG=" + tag).encode() if tag else None
linux = sys.platform.startswith("linux")
skip = {0, 1, os.getpid(), os.getppid()}
libc = []


def darwin_env(pid):
    import ctypes

    if not libc:
        libc.append(ctypes.CDLL(None, use_errno=True))
    size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
    argmax = ctypes.c_int(0)
    mib = (ctypes.c_int * 3)(1, 8, 0)  # CTL_KERN, KERN_ARGMAX
    if libc[0].sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
        return []
    buf = ctypes.create_string_buffer(argmax.value)
    size = ctypes.c_size_t(argmax.value)
    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    if libc[0].sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    raw = buf.raw[: size.value]
    argc = int.from_bytes(raw[:4], sys.byteorder)
    rest = raw[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = [field for field in rest[pos:].split(b"\0")]
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


def table():
    rows = {}
    if linux:
        for name in os.listdir("/proc"):
            if not name.isdecimal():
                continue
            try:
                with open("/proc/%s/stat" % name, "rb") as handle:
                    fields = handle.read().rsplit(b")", 1)[1].split()
                rows[int(name)] = (int(fields[1]), fields[0] in (b"Z", b"X"))
            except (OSError, IndexError, ValueError):
                continue
        return rows
    # Separate -o flags: BSD ps treats text after the first '=' as a header.
    out = subprocess.check_output(["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "stat="], text=True)
    for line in out.splitlines():
        parts = line.split()
        if len(parts) >= 3 and parts[0].isdecimal() and parts[1].isdecimal():
            rows[int(parts[0])] = (int(parts[1]), parts[2].startswith("Z"))
    return rows


def tagged(pid):
    try:
        if linux:
            with open("/proc/%d/environ" % pid, "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
    except OSError:
        return False


def owned():
    rows = table()
    seeds = [root] if root in rows else []
    if entry:
        seeds.extend(pid for pid in rows if pid not in skip and tagged(pid))
    children = {}
    for pid, (ppid, _) in rows.items():
        children.setdefault(ppid, []).append(pid)
    found = set(seeds)
    while seeds:
        for child in children.get(seeds.pop(), ()):
            if child not in found:
                found.add(child)
                seeds.append(child)
    return {pid for pid in found if pid not in skip and not rows[pid][1]}


def send(pids, signum):
    for pid in pids:
        try:
            os.kill(pid, signum)
        except (ProcessLookupError, PermissionError):
            pass


if mode == "TERM":
    send(owned(), signal.SIGTERM)
    sys.exit(0)
deadline = time.monotonic() + 5
while True:
    stopped = set()
    while time.monotonic() < deadline:
        batch = owned() - stopped
        if not batch:
            break
        send(batch, signal.SIGSTOP)
        stopped |= batch
    send(stopped, signal.SIGKILL)
    left = owned()
    if not left:
        sys.exit(0)
    if time.monotonic() >= deadline:
        sys.stderr.write("test group processes survived teardown: %s\n" % sorted(left))
        sys.exit(1)
    time.sleep(0.02)
OCTO_REAP_PY
}

stop_group() {
    local pid="${group_pid:-}" tag="${group_tag:-}" state
    if [[ -n "$pid" ]]; then
        octo_reap TERM "$pid" "$tag" || :
        for _ in 1 2 3 4 5 6 7 8; do
            if state="$(ps -o stat= -p "$pid" 2>/dev/null)"; then
                [[ "$state" != *Z* ]] || break
            elif ! kill -0 "$pid" 2>/dev/null; then
                break
            fi
            sleep 0.1
        done
    fi
    if [[ -n "$pid" || -n "$tag" ]]; then
        octo_reap KILL "$pid" "$tag" || printf 'warning: group %s left processes behind\n' "$tag" >&2
    fi
    if [[ -n "$pid" ]]; then
        kill -KILL "$pid" 2>/dev/null || :
        wait "$pid" 2>/dev/null || :
    fi
    group_pid=
    group_tag=
}

cleanup_suite() {
    trap '' INT TERM HUP
    stop_group
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}

interrupt_suite() {
    local sig="$1" pid
    trap '' INT TERM HUP
    if [[ -z "${group_pid:-}" ]]; then
        for pid in $(jobs -p); do
            group_pid="$pid"
            stop_group
        done
    fi
    cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
    trap - EXIT "$sig"
    kill -s "$sig" "$$"
}

trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP

group_failures=0
failed_groups=
for octo_group in "${octo_groups[@]}"; do
    mkdir -p -- "$suite_tmp/$octo_group/tmp"
    group_tag="octo-group-$$-$octo_group-$RANDOM$RANDOM"
    set +e
    OCTO_GROUP_TAG="$group_tag" TMPDIR="$suite_tmp/$octo_group/tmp" \
        python3 -I - "$BASH" "${BASH_SOURCE[0]}" "$octo_group" 3<&0 <<'OCTO_LAUNCH_PY' &
import os
import signal
import sys

# Background lists start with SIGINT and SIGQUIT ignored; restore defaults.
for signum in (signal.SIGINT, signal.SIGQUIT):
    signal.signal(signum, signal.SIG_DFL)
os.dup2(3, 0)
os.close(3)
os.environ.pop("TEST_TMP_DIR", None)
os.execv(sys.argv[1], [sys.argv[1], sys.argv[2], "--octo-group", sys.argv[3]])
OCTO_LAUNCH_PY
    group_pid=$!
    wait "$group_pid"
    group_status=$?
    group_pid=
    stop_group
    set -e
    if (( group_status == 130 )); then
        cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
        trap - EXIT
        exit 130
    fi
    if (( group_status != 0 )); then
        group_failures=$((group_failures + 1))
        failed_groups="$failed_groups $octo_group($group_status)"
    fi
done

if (( group_failures > 0 )); then
    printf '\n%d test group(s) failed:%s\n' "$group_failures" "$failed_groups" >&2
    exit 1
fi
printf '\nAll %d test groups passed.\n' "${#octo_groups[@]}"
