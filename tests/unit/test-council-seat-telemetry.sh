#!/usr/bin/env bash
# Council provider stderr, failure provenance, and token accounting.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

# Fixture assignments are read by the sourced production functions.
# shellcheck disable=SC2034
council_seat_stderr_cases() {
    # Council seat failure capture (sail-cruisey #3032).
    #
    # Council seats run detached, so when a Claude seat exited non-zero the only
    # trace was "Agent claude failed with exit code 1" in the caller's log and
    # "no-response" in summary.json. run_agent_sync records the terminal failure in
    # _OCTOPUS_SEAT_STDERR_FILE. Retried crashes keep separate diagnostic files so
    # their quota text cannot classify a later failure. The advice phase reads the
    # terminal capture.

    test_suite "Council seat stderr capture"

    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/secure.sh"

    # Drive the real run_agent_sync failure path with a fake provider. Mirrors the
    # harness in test-agent-sync-signal-retry.sh.
    run_failing_seat() (
        local scenario="$1" mode="$2" capture="$3" agent="${4:-claude}"
        local fixture_root="$TEST_TMP_DIR/$scenario"
        local fake_provider="$fixture_root/provider.sh"
        mkdir -p "$fixture_root/results"
        export RESULTS_DIR="$fixture_root/results"
        cat > "$fake_provider" <<EOF
#!/usr/bin/env bash
case "$mode" in
    stderr) printf 'ERROR: claude session limit reached (key sk-abcdefghijklmnopqrstuvwxyz0123)\n' >&2 ;;
    stdout) printf '{"type":"result","is_error":true,"result":"Invalid model: claude-fable-5-1"}\n' ;;
    stdout-error) printf 'ERROR: authentication failed (key sk-abcdefghijklmnopqrstuvwxyz0123)\n' ;;
    session-warning)
        printf 'warning: optional integration unavailable\n' >&2
        printf "You've hit your session limit · resets 7:10pm\n" ;;
    session-only)
        printf "You've hit your session limit · resets 7:10pm\n" ;;
    quoted-session-tail)
        printf '%s\n' 'The probe printed:'
        printf '%4096s' '' | tr ' ' '\n'
        printf "You've hit your session limit · resets 7:10pm\n" ;;
    quoted-session-warning)
        printf 'warning: optional integration unavailable\n' >&2
        printf '%s\n' 'The probe printed:' "You've hit your session limit · resets 7:10pm" ;;
    quoted-session-space-tail)
        printf 'The probe printed:\n%4096s\n' ''; printf "You've hit your session limit · resets 7:10pm\n" ;;
    stderr-cut) printf 'sk-abcdefghijklmnopqrstuvwxyz0123%16352s' '' >&2 ;;
    stdout-cut) printf 'sk-abcdefghijklmnopqrstuvwxyz0123%4064s' '' ;;
    stderr-basic) printf 'Authorization: Basic Zml4dHVyZS11c2VyOmZpeHR1cmUtcGFzcw==\n' >&2 ;;
    stdout-basic) printf 'aUtHoRiZaTiOn: bAsIc Zml4dHVyZS11c2VyOmZpeHR1cmUtcGFzcw==\n' ;;
    silent) : ;;
    segv) printf 'agy native crash\n' >&2; exit 139 ;;
    segv-quota)
        if [[ ! -f "$fixture_root/first-crash" ]]; then
            touch "$fixture_root/first-crash"
            printf 'TerminalQuotaError before native crash\n' >&2
            exit 139
        fi
        printf 'ordinary terminal failure\n' >&2 ;;
esac
exit 1
EOF
        chmod 755 "$fake_provider"

        log() { :; }
        classify_task() { printf 'standard\n'; }
        get_role_for_context() { printf 'reviewer\n'; }
        apply_persona() { printf '%s\n' "$2"; }
        load_earned_skills() { :; }
        build_provider_context() { :; }
        enforce_context_budget() { printf '%s\n' "$1"; }
        get_agent_model() { printf 'fixture-model\n'; }
        estimate_agent_call_cost() { printf '0.000000\n'; }
        check_provider_health() { return 0; }
        record_agent_call() { :; }
        get_agent_command() { printf '%s\n' "$fake_provider"; }
        build_provider_env() { PROVIDER_ENV_ARRAY=(); }
        run_with_timeout() { shift; "$@"; }
        stop_quota_watcher() { :; }
        update_agent_status() { :; }
        octo_estimate_tokens_for_file() { printf '0\n'; }
        write_agent_status() { :; }

        set +e
        _OCTOPUS_SEAT_STDERR_FILE="$capture" OCTOPUS_PERSISTENCE_AVAILABLE=true \
            run_agent_sync "$agent" 'review this change' 30 reviewer council >/dev/null 2>&1
    )

    CAP_DIR="$(mktemp -d "${TEST_TMP_DIR:-/tmp}/seat-stderr.XXXXXX")"

    test_case "a Claude seat that exits non-zero leaves its provider stderr in the capture file"
    cap="$CAP_DIR/stderr/02-code-reviewer.log"
    run_failing_seat stderr-case stderr "$cap" && rc=0 || rc=$?
    if [[ "$rc" == 1 && -s "$cap" ]] &&
       grep -q '^== .* claude exited 1: ' "$cap" &&
       grep -q '^-- stderr --$' "$cap" &&
       grep -q 'claude session limit reached' "$cap"; then
        test_pass
    else
        test_fail "rc=$rc capture=$(tr '\n' '|' < "$cap" 2>/dev/null)"
    fi

    test_case "captured stderr is private and secrets in the reason header and body are scrubbed"
    mode="$(stat -c '%a' "$cap" 2>/dev/null || stat -f '%Lp' "$cap" 2>/dev/null)"
    if [[ "$mode" == 600 ]] && ! grep -q 'sk-abcdefghijklmnopqrstuvwxyz0123' "$cap" &&
       grep -q '^== .*Exit code 1: claude session limit reached (key \[REDACTED-API-KEY\])' "$cap" &&
       grep -q '^ERROR: claude session limit reached (key \[REDACTED-API-KEY\])' "$cap"; then
        test_pass
    else
        test_fail "mode=$mode capture=$(tr '\n' '|' < "$cap")"
    fi

    test_case "when stderr is empty the stdout tail is captured instead (CLIs that print errors there)"
    cap="$CAP_DIR/stderr/stdout-case.log"
    run_failing_seat stdout-case stdout "$cap" || true
    if grep -q '^-- stdout tail (stderr was empty) --$' "$cap" && grep -q 'Invalid model: claude-fable-5-1' "$cap"; then
        test_pass
    else
        test_fail "capture=$(tr '\n' '|' < "$cap" 2>/dev/null)"
    fi

    test_case "stdout-only errors redact secrets from both the extracted reason and captured body"
    cap="$CAP_DIR/stderr/stdout-error.log"
    run_failing_seat stdout-error stdout-error "$cap" || true
    if [[ -s "$cap" ]] && ! grep -q 'sk-abcdefghijklmnopqrstuvwxyz0123' "$cap" &&
       grep -q '^== .*Exit code 1: authentication failed (key \[REDACTED-API-KEY\])' "$cap" &&
       grep -q '^ERROR: authentication failed (key \[REDACTED-API-KEY\])' "$cap"; then
        test_pass
    else
        test_fail "stdout error was not fully redacted"
    fi

    test_case "without the sanitizer no provider diagnostic is persisted"
    cap="$CAP_DIR/stderr/no-sanitizer.log"
    (unset -f sanitize_secrets; run_failing_seat no-sanitizer stderr "$cap") || true
    if [[ ! -e "$cap" ]]; then test_pass; else test_fail "capture exists without a sanitizer"; fi

    for stream in stderr stdout; do
        test_case "$stream credentials crossing the byte-tail boundary are redacted before truncation"
        cap="$CAP_DIR/stderr/$stream-cut.log"
        run_failing_seat "$stream-cut" "$stream-cut" "$cap" || true
        if [[ -s "$cap" ]] && ! grep -q 'abcdefghijklmnopqrstuvwxyz0123' "$cap" &&
           grep -q 'REDACTED-API-KEY' "$cap"; then
            test_pass
        else
            test_fail "$stream capture retained a credential fragment at the byte boundary"
        fi
    done

    test_case "a sanitizer that emits output and then fails cannot persist a partial diagnostic"
    cap="$CAP_DIR/stderr/failed-sanitizer.log"
    (
        sanitize_secrets() {
            if (( $# )); then printf '%s\n' "$1"; else cat; fi
            return 1
        }
        run_failing_seat failed-sanitizer stderr "$cap"
    ) || true
    if [[ ! -e "$cap" ]]; then test_pass; else test_fail "capture exists after sanitization failed"; fi

    test_case "a silent failure still records the exit code"
    cap="$CAP_DIR/stderr/silent-case.log"
    run_failing_seat silent-case silent "$cap" || true
    if grep -q '^== .* claude exited 1: ' "$cap" && grep -q '^-- no stderr or stdout --$' "$cap"; then
        test_pass
    else
        test_fail "capture=$(tr '\n' '|' < "$cap" 2>/dev/null)"
    fi

    test_case "without a capture file nothing is written"
    before="$(find "$CAP_DIR" -type f | wc -l | tr -d ' ')"
    run_failing_seat no-capture stderr "" || true
    after="$(find "$CAP_DIR" -type f | wc -l | tr -d ' ')"
    if [[ "$before" == "$after" ]]; then test_pass; else test_fail "files before=$before after=$after"; fi

    test_case "an AGY SIGSEGV retry retains each attempt in its own capture"
    cap="$CAP_DIR/stderr/agy-segv.log"
    run_failing_seat agy-segv segv "$cap" agy || true
    if [[ "$(grep -c '^== .* agy exited 139: ' "$cap")" == 1 ]] &&
       grep -q 'SIGSEGV; retrying once' "${cap}.attempt-1" &&
       grep -q 'agy native crash' "$cap" && grep -q 'agy native crash' "${cap}.attempt-1"; then
        test_pass
    else
        test_fail "capture=$(tr '\n' '|' < "$cap" 2>/dev/null)"
    fi

    # ── Advice phase: the seat record and warnings carry the cause.
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/council.sh" 2>/dev/null

    for session_mode in session-warning session-only quoted-session-warning quoted-session-tail quoted-session-space-tail; do
        test_case "complete stdout determines terminal status: $session_mode"
        cap="$CAP_DIR/stderr/$session_mode.log"
        run_failing_seat "$session_mode" "$session_mode" "$cap" || true
        quota=no
        council_seat_quota_limited "$cap" && quota=yes
        if [[ "$session_mode" == *warning ]] && ! grep -q 'warning: optional integration unavailable' "$cap"; then
            test_fail "stderr warning missing: $session_mode"
            continue
        fi
        if { [[ "$session_mode" == session-warning || "$session_mode" == session-only ]] && [[ "$quota" == yes ]]; } ||
           { [[ "$session_mode" == quoted-session-* ]] && [[ "$quota" == no ]]; }; then
            test_pass
        else
            test_fail "session_mode=$session_mode quota=$quota"
        fi
    done

    test_case "a relocated seat classifier loads quota helpers from the council library"
    cap="$CAP_DIR/stderr/relocated-classifier.log"
    printf '%s\n' 'TerminalQuotaError: fixture quota exhausted' > "$cap"
    if (
        export -f council_seat_quota_limited
        export _council_registry_dir
        /bin/bash -c 'set -eu; council_seat_quota_limited "$1"' _ "$cap"
    ); then test_pass; else test_fail "relocated classifier lost its quota helper"; fi

    test_case "a forged terminal-status marker in stderr cannot claim a session limit"
    cap="$CAP_DIR/stderr/forged-session-marker.log"
    printf '%s\n' '== fixture claude exited 1: warning' '-- stderr --' '-- terminal stdout status --' "You've hit your session limit · resets 7:10pm" > "$cap"
    if council_seat_quota_limited "$cap"; then test_fail "stderr impersonated capture metadata"; else test_pass; fi

    for stream in stderr stdout; do
        test_case "$stream Basic authorization is redacted from captures and failure details"
        cap="$CAP_DIR/stderr/$stream-basic.log"
        run_failing_seat "$stream-basic" "$stream-basic" "$cap" || true
        detail="$(council_seat_failure_detail "$cap" 1)"
        if [[ -s "$cap" ]] && ! grep -Fq 'Zml4dHVyZS11c2VyOmZpeHR1cmUtcGFzcw==' "$cap" &&
           grep -Fq '[REDACTED-BASIC]' "$cap" && [[ "$detail" == *'[REDACTED-BASIC]'* ]] &&
           [[ "$detail" != *'Zml4dHVyZS11c2VyOmZpeHR1cmUtcGFzcw=='* ]]; then
            test_pass
        else
            test_fail "$stream Basic authorization was retained in diagnostic output"
        fi
    done

    # Exercise both retained streams and the summary/warning detail with inert
    # credentials. Keep the original dispatch tests above as the integration path.
    for stream in stderr stdout; do
        while IFS='|' read -r label input secret; do
            # Assemble this inert token so secret scanners do not flag the fixture.
            if [[ "$label" == slack-app ]]; then
                input="xoxa-$input"; secret="xoxa-$secret"
            fi
            test_case "$stream $label is redacted before capture and failure detail"
            cap="$CAP_DIR/stderr/$stream-$label.log"
            err="$CAP_DIR/provider.err"; out="$CAP_DIR/provider.out"
            : > "$err"; : > "$out"
            if [[ "$stream" == stderr ]]; then
                printf '%s\n' "$input" > "$err"
            else
                printf '%s\n' "$input" > "$out"
            fi
            _OCTOPUS_SEAT_STDERR_FILE="$cap" octo_capture_seat_failure claude 1 "$input" "$err" "$out"
            detail="$(council_seat_failure_detail "$cap" 1)"
            if [[ -s "$cap" && "$detail" == *'[REDACTED-'* && "$detail" != *"$secret"* ]] &&
               ! grep -Fq "$secret" "$cap"; then
                test_pass
            else
                test_fail "$stream $label was retained in the capture or failure detail"
            fi
        done <<'CREDENTIALS'
json-basic|{"Authorization":"Basic dXNlcjpwYXNz"}|dXNlcjpwYXNz
bare-basic|bAsIc dXNlcjpwYXNz|dXNlcjpwYXNz
json-basic-short|{"Authorization":"Basic dTpw"}|dTpw
bare-basic-short|bAsIc dTpw|dTpw
basic-one-padding|Basic dTo=|dTo=
basic-two-padding|Basic Og==|Og==
basic-delimited|Basic dTpw; request rejected|dTpw
lower-bearer|authorization: bearer fixture-credential-value-12345|fixture-credential-value-12345
mixed-bearer|{"Authorization":"bEaReR fixture+credential/value~12345="}|fixture+credential/value~12345=
short-bearer|authorization: bearer tok|tok
short-json-bearer|{"Authorization":"bearer tok"}|tok
url-auth|https://fixture-user:fixture-password@example.invalid/api|fixture-password
mongo-srv|mongodb+srv://fixture-user:fixture-password@example.invalid/db|fixture-password
fine-grained-pat|github_pat_fixturecredential1234567890|github_pat_fixturecredential1234567890
github-app|ghs_fixturecredential1234567890|ghs_fixturecredential1234567890
perplexity|pplx-fixturecredential1234567890|pplx-fixturecredential1234567890
google|AIzaFixtureCredential1234567890|AIzaFixtureCredential1234567890
huggingface|hf_fixturecredential1234567890|hf_fixturecredential1234567890
aws-session|ASIA1234567890ABCDEF|ASIA1234567890ABCDEF
slack-app|fixturecredential1234567890|fixturecredential1234567890
CREDENTIALS
    done

    test_case "Basic prose survives argument and stdin sanitization"
    prose='basic usage; Basic example; BASIC authentication'
    if [[ "$(sanitize_secrets "$prose")" == "$prose" &&
          "$(printf '%s\n' "$prose" | sanitize_secrets)" == "$prose" ]]; then
        test_pass
    else
        test_fail "ordinary Basic prose was redacted"
    fi

    test_case "short Basic redaction preserves punctuation and JSON boundaries"
    if [[ "$(sanitize_secrets 'Basic dTpw; request rejected')" == 'Basic [REDACTED-BASIC]; request rejected' &&
          "$(sanitize_secrets '{"Authorization":"Basic dTo="}')" == '{"Authorization":"Basic [REDACTED-BASIC]"}' ]]; then
        test_pass
    else
        test_fail "short Basic redaction lost a token boundary"
    fi

    for stream in stderr stdout; do
        test_case "$stream rejects an opaque named credential before the byte-tail limit"
        cap="$CAP_DIR/stderr/$stream-opaque.log"
        err="$CAP_DIR/opaque.err"; out="$CAP_DIR/opaque.out"
        : > "$err"; : > "$out"
        opaque='fixture-opaque-credential'
        limit=16384; target="$err"
        if [[ "$stream" == stdout ]]; then limit=4096; target="$out"; fi
        printf '%s=%s%*s\n' MISTRAL_API_KEY "$opaque" "$((limit - ${#opaque}))" '' > "$target"
        _OCTOPUS_SEAT_STDERR_FILE="$cap" octo_capture_seat_failure claude 1 'provider failed' "$err" "$out"
        if [[ ! -e "$cap" ]]; then test_pass; else test_fail "opaque credential was retained after truncation"; fi
    done

    test_case "an opaque credential in the reason alone is withheld"
    cap="$CAP_DIR/stderr/opaque-reason.log"
    reason="$(printf '%s=%s' CURSOR_API_KEY "$opaque")"
    _OCTOPUS_SEAT_STDERR_FILE="$cap" octo_capture_seat_failure claude 1 "$reason" /dev/null /dev/null
    if [[ ! -e "$cap" ]]; then test_pass; else test_fail "opaque reason was retained"; fi

    test_case "oversized diagnostics are withheld before the byte-tail limit"
    cap="$CAP_DIR/stderr/oversized.log"
    err="$CAP_DIR/oversized.err"
    printf '%1048577s' '' > "$err"
    _OCTOPUS_SEAT_STDERR_FILE="$cap" octo_capture_seat_failure claude 1 'provider failed' "$err" /dev/null
    if [[ ! -e "$cap" ]]; then test_pass; else test_fail "oversized diagnostic was retained"; fi

    test_case "a failing artifact-safety gate cannot publish partial output"
    cap="$CAP_DIR/stderr/failed-certifier.log"
    (
        python3() { printf 'partial provider diagnostic\n'; return 1; }
        _OCTOPUS_SEAT_STDERR_FILE="$cap" octo_capture_seat_failure claude 1 'provider failed' /dev/null /dev/null
    )
    if [[ ! -e "$cap" ]]; then test_pass; else test_fail "capture exists after certification failed"; fi

    test_case "ordinary Basic prose remains in a retained diagnostic"
    cap="$CAP_DIR/stderr/basic-prose.log"
    err="$CAP_DIR/prose.err"
    printf '%s\n' "$prose" > "$err"
    _OCTOPUS_SEAT_STDERR_FILE="$cap" octo_capture_seat_failure claude 1 'provider failed' "$err" /dev/null
    if [[ -s "$cap" ]] && grep -Fq "$prose" "$cap"; then test_pass; else test_fail "Basic prose was discarded or redacted"; fi

    _advice_run() {
        local d="$1" roster="$2"
        mkdir -p "$d/responses"
        COUNCIL_RUN_DIR="$d"
        COUNCIL_ROSTER_JSON="$roster"
        COUNCIL_FIXTURE=""
        COUNCIL_TIMEOUT_WARNINGS=""
        COUNCIL_SEAT_RECORDS_JSON='[]'
        council_run_chair_fallback() { :; }
        council_run_advice_phase >/dev/null 2>&1 || true
        unset -f council_run_chair_fallback
    }

    test_case "advice phase records a failed Claude seat's exit code, cause, and stderr file in summary data"
    d="$(mktemp -d "$TEST_TMP_DIR/council-seat-fail.XXXXXX")"
    council_dispatch_member_detached() {
        # Stand-in for run_agent_sync appending its failure capture.
        mkdir -p "$(dirname "$_OCTOPUS_SEAT_STDERR_FILE")"
        printf '== 2026-10-17T03:12:42Z claude exited 1: Exit code 1\n-- stdout tail (stderr was empty) --\nError: nested Claude session refused (CLAUDECODE is set)\n' \
            >> "$_OCTOPUS_SEAT_STDERR_FILE"
        return 1
    }
    _advice_run "$d" '[{"persona":"code-reviewer","seat":"verifier","provider":"claude","provider_org":"anthropic","model":"claude-fable-5-1"}]'
    unset -f council_dispatch_member_detached
    rec="$(jq -c '.[0]' <<< "$COUNCIL_SEAT_RECORDS_JSON")"
    if jq -e --arg f "$d/stderr/00-code-reviewer.log" '.status == "no-response" and .failure.exit_code == 1
        and .failure.detail == "Error: nested Claude session refused (CLAUDECODE is set)"
        and .failure.stderr_file == $f' <<< "$rec" >/dev/null &&
       [[ -s "$d/stderr/00-code-reviewer.log" ]] &&
       [[ "$COUNCIL_TIMEOUT_WARNINGS" == "seat claude (code-reviewer) exited 1: Error: nested Claude session refused (CLAUDECODE is set); full output in $d/stderr/00-code-reviewer.log" ]]; then
        test_pass
    else
        test_fail "record=$rec warns=[$COUNCIL_TIMEOUT_WARNINGS]"
    fi

    test_case "a failure without retained diagnostics names an honest fallback and a file"
    d="$(mktemp -d "$TEST_TMP_DIR/council-seat-early.XXXXXX")"
    council_dispatch_member_detached() { return 1; }
    _advice_run "$d" '[{"persona":"code-reviewer","seat":"verifier","provider":"claude","provider_org":"anthropic","model":"m"}]'
    unset -f council_dispatch_member_detached
    rec="$(jq -c '.[0]' <<< "$COUNCIL_SEAT_RECORDS_JSON")"
    if jq -e '.failure.exit_code == 1 and (.failure.detail | contains("no provider diagnostics were retained"))' <<< "$rec" >/dev/null &&
       grep -q '^== .* dispatch exited 1$' "$d/stderr/00-code-reviewer.log"; then
        test_pass
    else
        test_fail "record=$rec"
    fi

    test_case "a seat that succeeds keeps no stderr file and no failure field"
    d="$(mktemp -d "$TEST_TMP_DIR/council-seat-ok.XXXXXX")"
    council_dispatch_member_detached() {
        mkdir -p "$(dirname "$_OCTOPUS_SEAT_STDERR_FILE")"
        printf 'stale attempt\n' >> "$_OCTOPUS_SEAT_STDERR_FILE"
        printf 'Reviewed the plan; the guard is correct.\n\nVERDICT: APPROVE\n' > "$3"
        return 0
    }
    _advice_run "$d" '[{"persona":"code-reviewer","seat":"verifier","provider":"claude","provider_org":"anthropic","model":"m"}]'
    unset -f council_dispatch_member_detached
    rec="$(jq -c '.[0]' <<< "$COUNCIL_SEAT_RECORDS_JSON")"
    if jq -e 'has("failure") | not' <<< "$rec" >/dev/null && [[ ! -e "$d/stderr/00-code-reviewer.log" ]]; then
        test_pass
    else
        test_fail "record=$rec files=$(ls "$d/stderr" 2>/dev/null)"
    fi

    test_case "an accepted advice response removes its capture even when the provider exited nonzero"
    d="$(mktemp -d "$TEST_TMP_DIR/council-seat-salvaged.XXXXXX")"
    council_dispatch_member_detached() {
        mkdir -p "$(dirname "$_OCTOPUS_SEAT_STDERR_FILE")"
        printf 'trailing transport error\n' > "$_OCTOPUS_SEAT_STDERR_FILE"
        printf 'Reviewed scripts/lib/agent-sync.sh:1289; the capture guard handles missing sanitizers.\n\nVERDICT: APPROVE\n' > "$3"
        return 1
    }
    _advice_run "$d" '[{"persona":"code-reviewer","seat":"verifier","provider":"claude","provider_org":"anthropic","model":"m"}]'
    unset -f council_dispatch_member_detached
    rec="$(jq -c '.[0]' <<< "$COUNCIL_SEAT_RECORDS_JSON")"
    if jq -e '.status == "responded" and .verdict == "APPROVE" and (has("failure") | not)' <<< "$rec" >/dev/null &&
       [[ ! -e "$d/stderr/00-code-reviewer.log" && -z "$COUNCIL_TIMEOUT_WARNINGS" ]]; then
        test_pass
    else
        test_fail "accepted response retained failure metadata or capture: $rec"
    fi

    for retry_output in empty partial; do
        test_case "a rejected $retry_output retry retains the failed advice attempt and its exit code"
        d="$(mktemp -d "$TEST_TMP_DIR/council-seat-retry.XXXXXX")"
        council_dispatch_member_detached() {
            mkdir -p "$(dirname "$_OCTOPUS_SEAT_STDERR_FILE")"
            printf '== 2026-10-17T03:12:42Z agy exited 139: SIGSEGV; retrying once\n-- stderr --\nError: native crash\n' > "$_OCTOPUS_SEAT_STDERR_FILE"
            if [[ "$retry_output" == partial ]]; then
                printf 'I cannot access the plan files\n' > "$3"
            fi
            return 0
        }
        _advice_run "$d" '[{"persona":"code-reviewer","seat":"verifier","provider":"agy","provider_org":"google","model":"m"}]'
        unset -f council_dispatch_member_detached
        rec="$(jq -c '.[0]' <<< "$COUNCIL_SEAT_RECORDS_JSON")"
        if jq -e '.status != "responded" and .failure.exit_code == 139 and .failure.detail == "Error: native crash"' <<< "$rec" >/dev/null &&
           [[ -s "$d/stderr/00-code-reviewer.log" && "$COUNCIL_TIMEOUT_WARNINGS" == *"exited 139: Error: native crash;"* && "$COUNCIL_TIMEOUT_WARNINGS" != *"exited 0:"* ]]; then
            test_pass
        else
            test_fail "retry discarded or misreported the failed attempt: $rec warns=[$COUNCIL_TIMEOUT_WARNINGS]"
        fi
    done

    test_case "a rejected chair-fallback attempt keeps its capture even when it left a partial response"
    # _advice_run unset its chair-fallback stub, which also removed the real one.
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/council.sh" 2>/dev/null
    d="$(mktemp -d "$TEST_TMP_DIR/council-fallback.XXXXXX")"; mkdir -p "$d/responses"
    COUNCIL_RUN_DIR="$d"; COUNCIL_FIXTURE=""; COUNCIL_TIMEOUT_WARNINGS=""; COUNCIL_SEAT_RECORDS_JSON='[]'
    council_pick_provider() { printf 'claude\n'; }
    council_provider_is_available() { return 0; }
    council_dispatch_member_detached() {
        mkdir -p "$(dirname "$_OCTOPUS_SEAT_STDERR_FILE")"
        printf '== 2026-10-17T03:12:42Z claude exited 1: Exit code 1\n-- stderr --\nError: rate limited\n' >> "$_OCTOPUS_SEAT_STDERR_FILE"
        printf 'Let me start by reading the plan\n' > "$3"
        return 1
    }
    council_run_chair_fallback sha256:test >/dev/null 2>&1 || true
    unset -f council_pick_provider council_provider_is_available council_dispatch_member_detached
    logs="$({ find "$d/stderr" -name '*chair-fallback*.log' 2>/dev/null || true; } | wc -l | tr -d ' ')"
    if [[ "$logs" -ge 1 && "$COUNCIL_TIMEOUT_WARNINGS" == *"(chair fallback "*") exited 1: Error: rate limited; full output in $d/stderr/"* ]] &&
       [[ -z "$(find "$d/responses" -name '*chair-fallback*' 2>/dev/null || true)" ]]; then
        test_pass
    else
        test_fail "logs=$logs warns=[$COUNCIL_TIMEOUT_WARNINGS]"
    fi


    test_case "a rejected chair retry retains the failed first attempt and reports its exit code"
    d="$(mktemp -d "$TEST_TMP_DIR/council-fallback-retry.XXXXXX")"; mkdir -p "$d/responses"
    COUNCIL_RUN_DIR="$d"; COUNCIL_FIXTURE=""; COUNCIL_TIMEOUT_WARNINGS=""; COUNCIL_SEAT_RECORDS_JSON='[]'
    council_pick_provider() { printf 'agy\n'; }
    council_provider_is_available() { return 0; }
    council_dispatch_member_detached() {
        mkdir -p "$(dirname "$_OCTOPUS_SEAT_STDERR_FILE")"
        printf '== 2026-10-17T03:12:42Z agy exited 139: SIGSEGV; retrying once\n-- stderr --\nError: native crash\n' > "$_OCTOPUS_SEAT_STDERR_FILE"
        printf 'I cannot access the plan files\n' > "$3"
        return 0
    }
    council_run_chair_fallback sha256:test >/dev/null 2>&1 || true
    unset -f council_pick_provider council_provider_is_available council_dispatch_member_detached
    logs="$({ find "$d/stderr" -name '*chair-fallback*.log' 2>/dev/null || true; } | wc -l | tr -d ' ')"
    if [[ "$logs" -ge 1 && "$COUNCIL_TIMEOUT_WARNINGS" == *"exited 139: Error: native crash;"* && "$COUNCIL_TIMEOUT_WARNINGS" != *"exited 0:"* ]] &&
       [[ -z "$(find "$d/responses" -name '*chair-fallback*' 2>/dev/null || true)" ]]; then
        test_pass
    else
        test_fail "retry captures=$logs warns=[$COUNCIL_TIMEOUT_WARNINGS]"
    fi

    test_case "an accepted chair response removes its capture despite a nonzero exit"
    d="$(mktemp -d "$TEST_TMP_DIR/council-fallback-salvaged.XXXXXX")"; mkdir -p "$d/responses"
    COUNCIL_RUN_DIR="$d"; COUNCIL_FIXTURE=""; COUNCIL_TIMEOUT_WARNINGS=""; COUNCIL_SEAT_RECORDS_JSON='[]'
    council_pick_provider() { printf 'claude\n'; }
    council_provider_is_available() { return 0; }
    council_dispatch_member_detached() {
        mkdir -p "$(dirname "$_OCTOPUS_SEAT_STDERR_FILE")"
        printf 'trailing transport error\n' > "$_OCTOPUS_SEAT_STDERR_FILE"
        printf 'Reviewed scripts/lib/agent-sync.sh:1289; the capture guard handles missing sanitizers.\n\nVERDICT: APPROVE\n' > "$3"
        return 1
    }
    council_run_chair_fallback sha256:test >/dev/null 2>&1 || true
    unset -f council_pick_provider council_provider_is_available council_dispatch_member_detached
    if [[ "$COUNCIL_CHAIR_RESPONSE_RECEIVED" == true && -z "$COUNCIL_TIMEOUT_WARNINGS" ]] &&
       [[ -z "$(find "$d/stderr" -name '*chair-fallback*.log' 2>/dev/null || true)" ]] &&
       jq -e 'length == 1 and (.[0] | .status == "responded" and (has("failure") | not))' <<< "$COUNCIL_SEAT_RECORDS_JSON" >/dev/null; then
        test_pass
    else
        test_fail "accepted chair retained diagnostic state: $COUNCIL_SEAT_RECORDS_JSON warns=[$COUNCIL_TIMEOUT_WARNINGS]"
    fi

    test_case "an agy chair fallback records the answering model and busy origin"
    d="$(mktemp -d "$TEST_TMP_DIR/council-chair-model.XXXXXX")"; mkdir -p "$d/responses"
    COUNCIL_RUN_DIR="$d"; COUNCIL_FIXTURE=""; COUNCIL_TIMEOUT_WARNINGS=""; COUNCIL_SEAT_RECORDS_JSON='[]'
    council_pick_provider() { printf 'agy\n'; }
    council_provider_is_available() { return 0; }
    council_dispatch_member_detached() {
        if [[ -n "${_OCTOPUS_AGY_MODEL_USED_FILE:-}" ]]; then
            mkdir -p "$(dirname "$_OCTOPUS_AGY_MODEL_USED_FILE")"
            printf '%s\n' 'gemini-answer' 'gemini-busy' > "$_OCTOPUS_AGY_MODEL_USED_FILE"
        fi
        printf 'Reviewed scripts/lib/agent-sync.sh:1289; the capture guard handles missing sanitizers.\n\nVERDICT: APPROVE\n' > "$3"
    }
    council_run_chair_fallback sha256:test >/dev/null 2>&1 || true
    unset -f council_pick_provider council_provider_is_available council_dispatch_member_detached
    if jq -e 'length == 1 and (.[0] | .status == "responded" and .model == "gemini-answer" and .model_family == "google" and .model_fallback == {from:"gemini-busy",reason:"no-capacity-503"})' <<< "$COUNCIL_SEAT_RECORDS_JSON" >/dev/null; then
        test_pass
    else
        test_fail "chair fallback lost answering-model provenance: $COUNCIL_SEAT_RECORDS_JSON"
    fi

    test_case "quota text from a retried crash cannot classify the terminal failure"
    cap="$CAP_DIR/stderr/agy-stale-quota.log"
    run_failing_seat agy-stale-quota segv-quota "$cap" agy || true
    if grep -q 'ordinary terminal failure' "$cap" &&
       ! grep -q 'TerminalQuotaError' "$cap" &&
       grep -q 'TerminalQuotaError' "${cap}.attempt-1" &&
       ! council_seat_quota_limited "$cap"; then
        test_pass
    else
        test_fail "retry quota leaked into terminal classification"
    fi

    test_summary
}

# Fixture assignments are read by the sourced production functions.
# shellcheck disable=SC2034
council_seat_usage_cases() {
    # Council seat token usage and cost in summary.json.
    #
    # A council round's cost was invisible: summary.json carried only the up-front
    # estimate. When the council sets _OCTOPUS_SEAT_USAGE_FILE, claude seats run
    # with --output-format json and codex seats with --json; run_agent_sync turns
    # that output back into the answer text and appends one usage line per dispatch.
    # summary.json reports per-seat usage and the round total.

    test_suite "Council seat usage"

    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/secure.sh"

    HELPER="$PROJECT_ROOT/scripts/helpers/seat-usage.py"
    WORK="$(mktemp -d "${TEST_TMP_DIR:-/tmp}/seat-usage.XXXXXX")"
    WORK="$(cd -- "$WORK" && pwd -P)"

    CLAUDE_JSON='{"type":"result","subtype":"success","is_error":false,"result":"Reviewed it.\nVERDICT: APPROVE","total_cost_usd":0.0421,"usage":{"input_tokens":9,"cache_creation_input_tokens":1000,"cache_read_input_tokens":0,"output_tokens":41},"modelUsage":{"claude-opus-5-5":{"inputTokens":12,"outputTokens":300,"cacheReadInputTokens":5000,"cacheCreationInputTokens":2000,"costUSD":0.0421}}}'
    CODEX_JSONL='{"type":"thread.started","thread_id":"t"}
{"type":"turn.started"}
{"type":"item.completed","item":{"id":"item_0","type":"agent_message","text":"Looking at the diff."}}
{"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"cat x"}}
{"type":"error","message":"Retrying a disconnected transport"}
{"type":"item.completed","item":{"id":"item_2","type":"agent_message","text":"Found nothing.\nVERDICT: APPROVE"}}
{"type":"turn.completed","usage":{"input_tokens":10000,"cached_input_tokens":8000,"cache_write_input_tokens":0,"output_tokens":500,"reasoning_output_tokens":200}}'
    CODEX_FAILED_JSONL='{"type":"turn.started"}
{"type":"item.completed","item":{"type":"agent_message","text":"Looking at the diff."}}
{"type":"error","message":"Retrying a disconnected transport"}
{"type":"turn.failed","error":{"message":"Connection lost after retries"}}'

    test_case "claude JSON becomes the answer text and a usage line with the CLI's own cost"
    out="$WORK/claude.out"; ledger="$WORK/claude.jsonl"
    printf '%s\n' "$CLAUDE_JSON" > "$out"
    python3 "$HELPER" claude "$out" "$ledger" "independent-advice|strategy-analyst" claude-opus-5-5 "" ""
    if [[ "$(cat "$out")" == $'Reviewed it.\nVERDICT: APPROVE' ]] &&
       jq -e '.phase == "independent-advice" and .persona == "strategy-analyst" and .provider == "claude"
          and .input_tokens == 12 and .cache_read_tokens == 5000 and .cache_write_tokens == 2000
          and .output_tokens == 300 and .cost_usd == 0.0421 and .cost_source == "claude-cli"' "$ledger" >/dev/null; then
        test_pass
    else
        test_fail "out=$(cat "$out") ledger=$(cat "$ledger" 2>/dev/null)"
    fi

    test_case "claude error without answer retains diagnostics and records billed usage"
    out="$WORK/claude-error.out"; ledger="$WORK/claude-error.jsonl"
    printf '%s\n' '{"type":"result","is_error":true,"errors":["Budget limit reached"],"usage":{"input_tokens":120},"total_cost_usd":0.017}' > "$out"
    if python3 "$HELPER" claude "$out" "$ledger" "critique|analyst" fixture "" "" &&
       [[ "$(cat "$out")" == "Budget limit reached" ]] &&
       jq -e '.input_tokens == 120 and .cost_usd == 0.017 and .cost_source == "claude-cli"' "$ledger" >/dev/null; then
        test_pass
    else
        test_fail "Claude error text or usage was lost"
    fi

    test_case "claude error without diagnostic text retains the CLI subtype and cost"
    out="$WORK/claude-subtype.out"; ledger="$WORK/claude-subtype.jsonl"
    printf '%s\n' '{"type":"result","is_error":true,"subtype":"error_max_budget_usd","result":"","errors":[],"total_cost_usd":0.02}' > "$out"
    if python3 "$HELPER" claude "$out" "$ledger" "critique|analyst" fixture "" "" &&
       grep -Fq 'error_max_budget_usd' "$out" &&
       jq -e '.cost_usd == 0.02' "$ledger" >/dev/null; then
        test_pass
    else
        test_fail "Claude error subtype or cost was lost"
    fi

    test_case "codex JSONL keeps the last agent message and prices cached input at a tenth"
    out="$WORK/codex.out"; ledger="$WORK/codex.jsonl"
    printf '%s\n' "$CODEX_JSONL" > "$out"
    python3 "$HELPER" codex "$out" "$ledger" "critique|backend-architect" gpt-5.6-sol 4 20
    # fresh 2000 * 4 + cached 8000 * 0.4 + output 500 * 20 = 8000 + 3200 + 10000 per MTok
    if [[ "$(cat "$out")" == $'Found nothing.\nVERDICT: APPROVE' ]] &&
       jq -e '.input_tokens == 2000 and .cache_read_tokens == 8000 and .output_tokens == 500
          and .reasoning_tokens == 200 and .cost_usd == 0.0212 and .cost_source == "estimated-list-price"' "$ledger" >/dev/null; then
        test_pass
    else
        test_fail "out=$(cat "$out") ledger=$(cat "$ledger" 2>/dev/null)"
    fi

    test_case "OCTOPUS_CODEX_CACHED_INPUT_RATIO sets the cached input price"
    out="$WORK/codex-ratio.out"; ledger="$WORK/codex-ratio.jsonl"
    printf '%s\n' "$CODEX_JSONL" > "$out"
    OCTOPUS_CODEX_CACHED_INPUT_RATIO=0.5 python3 "$HELPER" codex "$out" "$ledger" "critique|x" m 4 20
    # fresh 2000 * 4 + cached 8000 * 2 + output 500 * 20 per MTok
    if jq -e '.cost_usd == 0.034' "$ledger" >/dev/null; then test_pass; else test_fail "$(cat "$ledger")"; fi

    test_case "invalid cache ratios and overrides fall back to valid rates"
    out="$WORK/codex-invalid.out"; ledger="$WORK/codex-invalid.jsonl"
    for ratio in -1 nan inf bad; do
        printf '%s\n' "$CODEX_JSONL" > "$out"
        OCTOPUS_CODEX_CACHED_INPUT_RATIO="$ratio" python3 "$HELPER" codex "$out" "$ledger" "critique|x" m 4 20 0.05 "$ratio"
    done
    # The model's 0.05 read rate survives: 2000 * 4 + 8000 * 0.2 + 500 * 20 per MTok
    if jq -se 'length == 4 and all(.[]; .cost_usd == 0.0196)' "$ledger" >/dev/null; then test_pass; else test_fail "$(cat "$ledger")"; fi

    test_case "a malformed cache-rule row uses the default rates"
    out="$WORK/codex-malformed.out"; ledger="$WORK/codex-malformed.jsonl"
    printf '%s\n' "$CODEX_JSONL" > "$out"
    printf 'cache-rule\tgpt-test\t\t1.25\t1.00\n' > "$WORK/malformed.tsv"
    if (
        get_model_pricing() { printf '4:20\n'; }
        unset OCTOPUS_CODEX_CACHED_INPUT_RATIO
        OCTOPUS_MODEL_PRICING_FILE="$WORK/malformed.tsv"
        _OCTOPUS_SEAT_USAGE_FILE="$ledger" _OCTOPUS_SEAT_USAGE_LABEL="critique|x"
        octo_seat_usage_record codex "$out" gpt-test codex
    ) && jq -e '.cost_usd == 0.0212' "$ledger" >/dev/null; then test_pass; else test_fail "$(cat "$ledger" 2>/dev/null)"; fi

    test_case "codex seats use the model's own cached and cache-write rates"
    out="$WORK/codex-rates.out"; ledger="$WORK/codex-rates.jsonl"
    if (
        WORKSPACE_DIR="$WORK"
        source "$PROJECT_ROOT/scripts/lib/models.sh"
        source "$PROJECT_ROOT/scripts/lib/cost.sh"
        source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"
        unset OCTOPUS_CODEX_CACHED_INPUT_RATIO
        _OCTOPUS_SEAT_USAGE_FILE="$ledger" _OCTOPUS_SEAT_USAGE_LABEL="critique|x"
        for model in gpt-6.2-sol gpt-5.2-codex; do
            printf '%s\n' '{"type":"turn.completed","usage":{"input_tokens":12000,"cached_input_tokens":4000,"cache_write_input_tokens":7000,"output_tokens":100}}' > "$out"
            octo_seat_usage_record codex "$out" "$model" codex
        done
    ) &&
       # gpt-6.2-sol: fresh 1000 * 2 + read 4000 * 0.10 + write 7000 * 2.50 + output 100 * 10 per MTok
       # gpt-5.2-codex has no rates of its own: 1000 * 1.75 + 4000 * 0.175 + 7000 * 1.75 + 100 * 14
       jq -se 'map(.cost_usd) == [0.0209, 0.0161] and all(.[]; .input_tokens == 1000)' "$ledger" >/dev/null; then
        test_pass
    else
        test_fail "$(cat "$ledger" 2>/dev/null)"
    fi

    test_case "codex requests above the long-input threshold use the long rates"
    out="$WORK/codex-long.out"; ledger="$WORK/codex-long.jsonl"
    sessions="$WORK/codex-home/sessions/2026/12/22"
    mkdir -p "$sessions"
    # Three requests; the second is repeated by a rate-limit update and only the third is long.
    # Write one event per "input,cached" request, twice, as Codex does when only limits change.
    session() {
        local input=0 cached=0 output=0 request event
        for request in "$@"; do
            input=$((input + ${request%,*})); cached=$((cached + ${request#*,})); output=$((output + 100))
            event="$(printf '{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":%s,"cached_input_tokens":%s,"output_tokens":%s},"last_token_usage":{"input_tokens":%s,"cached_input_tokens":%s,"output_tokens":100}}}}' \
                "$input" "$cached" "$output" "${request%,*}" "${request#*,}")"
            printf '%s\n%s\n' "$event" "$event"
        done
    }
    session 100000,0 200000,100000 300000,200000 > "$sessions/rollout-2026-12-22T10-00-00-long-1.jsonl"
    if (
        WORKSPACE_DIR="$WORK"
        source "$PROJECT_ROOT/scripts/lib/models.sh"
        source "$PROJECT_ROOT/scripts/lib/cost.sh"
        source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"
        unset OCTOPUS_CODEX_CACHED_INPUT_RATIO
        export CODEX_HOME="$WORK/codex-home"
        _OCTOPUS_SEAT_USAGE_FILE="$ledger" _OCTOPUS_SEAT_USAGE_LABEL="critique|x"
        # The second total does not match the session; the third thread has no session file.
        for run in "long-1 300 gpt-6.2-sol" "long-1 301 gpt-6.2-sol" "gone 300 gpt-6.2-sol" "gone 300 gpt-5.2-codex"; do
            read -r thread output model <<< "$run"
            printf '{"type":"thread.started","thread_id":"%s"}\n{"type":"turn.completed","usage":{"input_tokens":600000,"cached_input_tokens":300000,"output_tokens":%s}}\n' "$thread" "$output" > "$out"
            octo_seat_usage_record codex "$out" "$model" codex
        done
    ) &&
       # The seat records the base price; only settling reads the session.
       jq -se 'all(.[:3][]; .cost_source == "estimated-list-price-minimum") and .[0].cost_usd == 0.633' "$ledger" >/dev/null &&
       # Base: 300000 * 2 + 300000 * 0.10 + 300 * 10 = 0.633 per MTok.
       # The long request adds (100000 * 2 + 200000 * 0.10) * 1 + 100 * 10 * 0.5 = 0.2205.
       CODEX_HOME="$WORK/codex-home" python3 -I "$HELPER" settle "$ledger" |
       jq -se 'map([.cost_usd, .cost_source]) == [[0.8535, "estimated-list-price"],
          [0.63301, "estimated-list-price-minimum"], [0.633, "estimated-list-price-minimum"],
          [0.5817, "estimated-list-price"]]' >/dev/null; then
        test_pass
    else
        test_fail "$(cat "$ledger" 2>/dev/null)"
    fi

    test_case "codex long rates survive odd settings and unreadable sessions do not block the answer"
    out="$WORK/codex-odd.out"; ledger="$WORK/codex-odd.jsonl"
    # Impossible cached counts that still add up to the turn; a pipe nobody writes to.
    session 300000,350000 200000,50000 > "$sessions/rollout-2026-12-22T10-00-01-bad-1.jsonl"
    mkfifo "$sessions/rollout-2026-12-22T10-00-02-pipe-1.jsonl"
    # Two turns whose totals swap a request, though all of them add up overall.
    session 300000,0 100000,0 > "$sessions/rollout-2026-12-22T10-00-03-swap-1.jsonl"
    session 300000,0 > "$sessions/rollout-2026-12-22T10-00-04-one-1.jsonl"
    session 300000,-1 > "$sessions/rollout-2026-12-22T10-00-05-negative-1.jsonl"
    session 300000,0 | sed 's/"cached_input_tokens":0/"cached_input_tokens":false/g' > "$sessions/rollout-2026-12-22T10-00-06-false-1.jsonl"
    # The first running total contradicts its request, and a line too deep to parse.
    session 300000,0 100000,0 | sed 's/"total_token_usage":{"input_tokens":300000/"total_token_usage":{"input_tokens":200000/' \
        > "$sessions/rollout-2026-12-22T10-00-07-total-1.jsonl"
    { printf '{"token_count":'; head -c 200000 /dev/zero | tr '\0' '['; } | sed 's/"token_count"/"type":"token_count","x"/' \
        > "$sessions/rollout-2026-12-22T10-00-08-deep-1.jsonl"
    awk -F'\t' -v OFS='\t' '$1 == "request-rule" && $2 == "gpt-6.2-sol" {$3 = "0280000"} {print}' \
        "$PROJECT_ROOT/config/model-pricing.tsv" > "$WORK/padded.tsv"
    { cat "$PROJECT_ROOT/config/model-pricing.tsv"; printf 'provider-override\tcodex\t0.00\t0.00\tfixture\n'; } > "$WORK/override.tsv"
    if (
        WORKSPACE_DIR="$WORK"
        source "$PROJECT_ROOT/scripts/lib/models.sh"
        source "$PROJECT_ROOT/scripts/lib/cost.sh"
        source "$PROJECT_ROOT/scripts/lib/agent-sync.sh"
        unset OCTOPUS_CODEX_CACHED_INPUT_RATIO CODEX_HOME
        CODEX_HOME="$WORK/codex-home" # Not exported.
        _OCTOPUS_SEAT_USAGE_FILE="$ledger" _OCTOPUS_SEAT_USAGE_LABEL="critique|x"
        seat() {
            local thread="$1" table="$2" usage; shift 2
            {
                printf '{"type":"thread.started","thread_id":"%s"}\n{"type":"item.completed","item":{"type":"agent_message","text":"kept"}}\n' "$thread"
                for usage in "$@"; do printf '{"type":"turn.completed","usage":{"input_tokens":%s,"cached_input_tokens":%s,"output_tokens":%s}}\n' ${usage//,/ }; done
            } > "$out"
            OCTOPUS_MODEL_PRICING_FILE="$table" octo_seat_usage_record codex "$out" gpt-6.2-sol codex
            [[ "$(cat "$out")" == kept ]]
        }
        real="$PROJECT_ROOT/config/model-pricing.tsv"
        seat bad-1 "$real" 500000,400000,200 && seat pipe-1 "$real" 300000,0,100 &&
            seat swap-1 "$real" 100000,0,100 300000,0,100 && seat negative-1 "$real" 300000,0,100 &&
            seat false-1 "$real" 300000,0,100 && seat total-1 "$real" 400000,0,200 && seat deep-1 "$real" 300000,0,100 &&
            seat one-1 "$WORK/padded.tsv" 300000,0,100 && seat gone "$WORK/override.tsv" 300000,0,100
    ) && CODEX_HOME="$WORK/codex-home" python3 -I "$HELPER" settle "$ledger" | jq -se 'map([.cost_usd, .cost_source]) == [[0.242, "estimated-list-price-minimum"],
          [0.601, "estimated-list-price-minimum"], [0.802, "estimated-list-price-minimum"],
          [0.601, "estimated-list-price-minimum"], [0.601, "estimated-list-price-minimum"],
          [0.802, "estimated-list-price-minimum"], [0.601, "estimated-list-price-minimum"],
          [1.2015, "estimated-list-price"], [0, "estimated-list-price"]]' >/dev/null; then
        test_pass
    else
        test_fail "$(cat "$ledger" 2>/dev/null)"
    fi

    test_case "a stalled session lookup is abandoned"
    if python3 - "$HELPER" "$ledger" "$WORK/stalled-python" <<'PY'
import importlib.util, os, sys, time
spec = importlib.util.spec_from_file_location("seat_usage", sys.argv[1])
helper = importlib.util.module_from_spec(spec)
spec.loader.exec_module(helper)
with open(sys.argv[3], "w") as handle:
    handle.write("#!/bin/sh\nexec sleep 120\n")
os.chmod(sys.argv[3], 0o755)
helper.sys.executable = sys.argv[3]
limits, communicate = [], helper.subprocess.Popen.communicate
def recorded(self, *args, timeout=None):
    limits.append(timeout)
    return communicate(self, *args, timeout=timeout)
helper.subprocess.Popen.communicate = recorded
started = time.monotonic()
stalled = helper.main(["", "settle", sys.argv[2]]) == 1 and time.monotonic() - started < 20
sys.exit(not stalled or limits[0] != 5)
PY
    then
        test_pass
    else
        test_fail "settling waited for the stalled reader"
    fi

    test_case "plain text output is left untouched and records nothing"
    out="$WORK/plain.out"; ledger="$WORK/plain.jsonl"
    printf 'Plain answer.\nVERDICT: REVISE\n' > "$out"
    python3 "$HELPER" claude "$out" "$ledger" "independent-advice|x" m "" "" && rc=0 || rc=$?
    if [[ "$rc" == 1 && "$(cat "$out")" == $'Plain answer.\nVERDICT: REVISE' && ! -e "$ledger" ]]; then
        test_pass
    else
        test_fail "rc=$rc out=$(cat "$out")"
    fi

    test_case "usage mode applies only to claude --print and codex exec seats with a ledger"
    kinds=""
    _OCTOPUS_SEAT_USAGE_FILE="$WORK/l.jsonl"
    for argv in "claude|claude --print --model m" "claude-opus|/x/octo-claude-keyed --print --model m" \
                "codex|codex exec --model m -" "codex-review|codex exec review --model m -" \
                "claude-sdk|claude --print" "copilot|copilot -p x" "agy|/p/agy-exec.sh" \
                "claude|claude --print --output-format json" "claude|claude -p"; do
        read -r -a words <<< "${argv#*|}"
        kinds+="$(octo_seat_usage_kind "${argv%%|*}" "${words[@]}" || echo -),"
    done
    unset _OCTOPUS_SEAT_USAGE_FILE
    off="$(octo_seat_usage_kind claude claude --print || echo -)"
    disabled="$(_OCTOPUS_SEAT_USAGE_FILE=x OCTOPUS_COUNCIL_SEAT_USAGE=0 octo_seat_usage_kind claude claude --print || echo -)"
    if [[ "$kinds" == "claude,claude,codex,codex,-,-,-,-,-," && "$off" == - && "$disabled" == - ]]; then
        test_pass
    else
        test_fail "kinds=$kinds off=$off disabled=$disabled"
    fi

    # Drive run_agent_sync with fake CLIs that answer in JSON only when asked to.
    run_seat() (
        local agent="$1" ledger="$2" fake="$WORK/bin-$3/$1"
        local codex_output="${4:-$CODEX_JSONL}" fake_rc="${5:-0}" claude_output="${6:-$CLAUDE_JSON}"
        mkdir -p "${fake%/*}" "$WORK/results-$3"
        export RESULTS_DIR="$WORK/results-$3" WORKSPACE_DIR="$WORK/workspace-$3"
        cat > "$fake" <<EOF
#!/usr/bin/env bash
cat >/dev/null
case " \$* " in
    *" --output-format json "*) printf '%s\n' '$claude_output' ;;
    *" --json "*) cat <<'JSONL'
$codex_output
JSONL
    ;;
    *) printf 'plain answer\nVERDICT: APPROVE\n' ;;
esac
printf '%s' "\${OCTO_TEST_CLAUDE_STDERR:-}" >&2
exit $fake_rc
EOF
        chmod 755 "$fake"
        log() { :; }
        classify_task() { printf 'standard\n'; }
        get_role_for_context() { printf 'reviewer\n'; }
        apply_persona() { printf '%s\n' "$2"; }
        load_earned_skills() { :; }
        build_provider_context() { :; }
        enforce_context_budget() { printf '%s\n' "$1"; }
        get_agent_model() { printf 'fixture-model\n'; }
        estimate_agent_call_cost() { printf '0.000000\n'; }
        check_provider_health() { return 0; }
        record_agent_call() { :; }
        get_model_pricing() { printf '4:20\n'; }
        if [[ "$agent" == codex ]]; then
            get_agent_command() { printf '%s exec --model m -\n' "$fake"; }
        else
            get_agent_command() { printf '%s --print --model m\n' "$fake"; }
        fi
        build_provider_env() { PROVIDER_ENV_ARRAY=(); }
        run_with_timeout() { shift; "$@"; }
        stop_quota_watcher() { :; }
        update_agent_status() { :; }
        octo_estimate_tokens_for_file() { printf '0\n'; }
        write_agent_status() { printf '%s\n' "$5" >> "$RESULTS_DIR/status-reasons"; }
        CODEX_SUBAGENT_PREAMBLE=""
        wrap_cli_output() { printf '%s\n' "$2"; }
        _OCTOPUS_SEAT_USAGE_FILE="$ledger" _OCTOPUS_SEAT_USAGE_LABEL="independent-advice|seat-$3" \
            OCTOPUS_PERSISTENCE_AVAILABLE=true \
            run_agent_sync "$agent" 'review this change' 30 reviewer council 2>"$WORK/err-$3"
    )

    test_case "a live claude seat returns its answer text and appends its usage"
    ledger="$WORK/live.jsonl"
    answer="$(run_seat claude "$ledger" claude)" || true
    if [[ "$answer" == *"Reviewed it."* && "$answer" != *total_cost_usd* ]] &&
       jq -e 'select(.persona == "seat-claude") | .cost_usd == 0.0421' "$ledger" >/dev/null; then
        test_pass
    else
        test_fail "answer=$answer ledger=$(cat "$ledger" 2>/dev/null)"
    fi

    test_case "a live codex seat returns its last message and appends its usage"
    answer="$(run_seat codex "$ledger" codex)" || true
    if [[ "$answer" == *"Found nothing."* && "$answer" != *turn.completed* ]] &&
       jq -e 'select(.persona == "seat-codex") | .cost_usd == 0.0212' "$ledger" >/dev/null; then
        test_pass
    else
        test_fail "answer=$answer err=$(tail -c 600 "$WORK/err-codex" 2>/dev/null)"
    fi

    for provider_rc in 0 7; do
        test_case "a Claude error result preserves usage and fails the seat with wrapper exit $provider_rc"
        ledger="$WORK/claude-failed-$provider_rc.jsonl"
        capture="$WORK/claude-failed-$provider_rc.log"
        error_result='{"type":"result","is_error":true,"errors":["Budget limit reached"],"total_cost_usd":0.017}'
        rc=0
        answer="$(_OCTOPUS_SEAT_STDERR_FILE="$capture" run_seat claude "$ledger" "claude-failed-$provider_rc" \
        "" "$provider_rc" "$error_result")" || rc=$?
        expected_rc="$provider_rc"
        [[ "$expected_rc" != 0 ]] || expected_rc=1
        if [[ "$rc" == "$expected_rc" && -z "$answer" ]] &&
           grep -qxF 'Budget limit reached' "$capture" &&
           jq -e '.provider == "claude" and .cost_usd == 0.017' "$ledger" >/dev/null; then
            test_pass
        else
            test_fail "rc=$rc answer=$answer diagnostic=$(cat "$capture" 2>/dev/null)"
        fi
    done

    test_case "a failed Codex seat captures the terminal error after progress on stdout"
    ledger="$WORK/failed.jsonl"
    capture="$WORK/failed-diagnostic.log"
    rc=0
    answer="$(_OCTOPUS_SEAT_STDERR_FILE="$capture" run_seat codex "$ledger" codex-failed "$CODEX_FAILED_JSONL" 1)" || rc=$?
    if [[ "$rc" == 1 && -z "$answer" ]] &&
       grep -qxF 'Connection lost after retries' "$capture" &&
       ! grep -qF 'Looking at the diff.' "$capture" &&
       jq -e '.provider == "codex" and .input_tokens == null and .cost_usd == null' "$ledger" >/dev/null; then
        test_pass
    else
        test_fail "rc=$rc answer=$answer diagnostic=$(cat "$capture" 2>/dev/null)"
    fi

    test_case "a detail-free Codex turn failure retains the stream error"
    out="$WORK/codex-failure.out"
    printf '%s\n' "${CODEX_FAILED_JSONL%$'\n'*}" '{"type":"turn.failed"}' > "$out"
    if python3 "$HELPER" codex "$out" "" "critique|x" m 4 20 &&
       [[ "$(cat "$out")" == 'Retrying a disconnected transport' ]]; then
        test_pass
    else
        test_fail "out=$(cat "$out")"
    fi

    test_case "a later completed Codex turn returns its answer after a failed turn"
    out="$WORK/codex-recovered.out"
    printf '%s\n' "$CODEX_FAILED_JSONL" "$CODEX_JSONL" > "$out"
    if python3 "$HELPER" codex "$out" "" "critique|x" m 4 20 &&
       [[ "$(cat "$out")" == $'Found nothing.\nVERDICT: APPROVE' ]]; then
        test_pass
    else
        test_fail "out=$(cat "$out")"
    fi

    test_case "without a ledger the seat runs exactly as before"
    answer="$(run_seat claude "" plainclaude)" || true
    if [[ "$answer" == *"plain answer"* ]]; then test_pass; else test_fail "answer=$answer"; fi

    test_case "summary.json totals the ledger by phase and attaches each seat's usage"
    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/council.sh"

    test_case "a decoded Claude seat error does not mark the provider quota-dead"
    ledger="$WORK/claude-tool-error.jsonl"
    capture="$WORK/claude-tool-error.log"
    error_result='{"type":"result","is_error":true,"errors":["Tool returned HTTP 401"],"total_cost_usd":0.017}'
    rc=0
    answer="$(OCTO_TEST_CLAUDE_STDERR='Warning: optional MCP integration unavailable' \
    _OCTOPUS_SEAT_STDERR_FILE="$capture" run_seat claude "$ledger" tool-error "" 0 "$error_result")" || rc=$?
    if [[ "$rc" == 1 && -z "$answer" && ! -e "$WORK/workspace-tool-error/state/.provider-quota-dead" ]] &&
       grep -qxF 'Warning: optional MCP integration unavailable' "$capture" &&
       grep -qxF -- '-- decoded Claude error --' "$capture" &&
       grep -qxF 'Tool returned HTTP 401' "$capture" && ! council_seat_quota_limited "$capture"; then
        test_pass
    else
        test_fail "rc=$rc diagnostic=$(cat "$capture") quota=$(cat "$WORK/workspace-tool-error/state/.provider-quota-dead" 2>/dev/null)"
    fi

    test_case "a real nonzero Claude CLI authentication error on stderr still marks the provider dead"
    ledger="$WORK/claude-auth-error.jsonl"
    capture="$WORK/claude-auth-error.log"
    rc=0
    answer="$(OCTO_TEST_CLAUDE_STDERR='HTTP 401 Unauthorized' _OCTOPUS_SEAT_STDERR_FILE="$capture" \
    run_seat claude "$ledger" auth-error "" 7 "$error_result")" || rc=$?
    if [[ "$rc" == 7 && -z "$answer" ]] &&
       grep -qxF claude "$WORK/workspace-auth-error/state/.provider-quota-dead" &&
       council_seat_quota_limited "$capture"; then
        test_pass
    else
        test_fail "rc=$rc diagnostic=$(cat "$capture")"
    fi

    test_case "a Claude error envelope keeps CLI detail out of the shared status reason"
    ledger="$WORK/claude-status-error.jsonl"
    capture="$WORK/claude-status-error.log"
    rc=0
    answer="$(OCTO_TEST_CLAUDE_STDERR='ERROR: internal request detail' _OCTOPUS_SEAT_STDERR_FILE="$capture" \
    run_seat claude "$ledger" status-error "" 0 "$error_result")" || rc=$?
    if [[ "$rc" == 1 && -z "$answer" ]] &&
       grep -qxF 'Claude returned an error result' "$WORK/results-status-error/status-reasons" &&
       ! grep -qF 'internal request detail' "$WORK/results-status-error/status-reasons" &&
       grep -qxF 'ERROR: internal request detail' "$capture"; then
        test_pass
    else
        test_fail "rc=$rc status=$(cat "$WORK/results-status-error/status-reasons")"
    fi

    COUNCIL_RUN_DIR="$WORK/run"; mkdir -p "$COUNCIL_RUN_DIR"
    {
        jq -c '.persona = "strategy-analyst"' "$WORK/claude.jsonl"
        jq -c '.persona = "backend-architect"' "$WORK/codex.jsonl"
        printf 'not json\n'
        printf '%s\n' '{"phase":"chair-synthesis","persona":"strategy-analyst","provider":"claude","input_tokens":1,"cache_read_tokens":0,"cache_write_tokens":0,"output_tokens":9,"cost_usd":0.01}'
    } > "$COUNCIL_RUN_DIR/usage.jsonl"
    u="$(council_usage_summary_json)"
    minimum="$(jq -c '.cost_source = "estimated-list-price-minimum"' "$WORK/codex.jsonl")"
    printf '%s\n' "$minimum" > "$WORK/run/minimum.jsonl"
    mv "$COUNCIL_RUN_DIR/usage.jsonl" "$WORK/usage-full.jsonl"
    mv "$WORK/run/minimum.jsonl" "$COUNCIL_RUN_DIR/usage.jsonl"
    minimum="$(council_usage_summary_json)"
    mv "$WORK/usage-full.jsonl" "$COUNCIL_RUN_DIR/usage.jsonl"
    if jq -e '.total.cost_complete == false' <<< "$minimum" >/dev/null &&
       jq -e '.total.dispatches == 3 and .total.output_tokens == 809 and .total.cache_read_tokens == 13000
          and .total.cost_usd == 0.0733 and .total.cost_complete == true
          and .by_phase["chair-synthesis"].dispatches == 1 and .by_phase.critique.cost_usd == 0.0212
          and .by_persona["strategy-analyst"].cost_usd == 0.0521' <<< "$u" >/dev/null; then
        test_pass
    else
        test_fail "usage=$u"
    fi

    test_case "the summary settles a long codex turn from its session"
    COUNCIL_RUN_DIR="$WORK/settle-run"; mkdir -p "$COUNCIL_RUN_DIR"
    head -1 "$WORK/codex-long.jsonl" > "$COUNCIL_RUN_DIR/usage.jsonl"
    u="$(CODEX_HOME="$WORK/codex-home"; council_usage_summary_json)"
    if jq -e '.total.cost_usd == 0.8535 and .total.cost_complete and (.dispatches[0] | has("session") | not)' <<< "$u" >/dev/null; then
        test_pass
    else
        test_fail "usage=$u"
    fi

    test_case "no ledger means usage is null"
    COUNCIL_RUN_DIR="$WORK/empty-run"; mkdir -p "$COUNCIL_RUN_DIR"
    if [[ "$(council_usage_summary_json)" == null ]]; then test_pass; else test_fail "$(council_usage_summary_json)"; fi

    test_case "relative output directory remains visible from the seat workspace"
    if (
        mkdir -p "$WORK/other/relative output" && cd "$WORK" &&
            CDPATH="$WORK/other" COUNCIL_OUTPUT_DIR="relative output" council_create_run_dir &&
            cd "$WORK/run" && [[ "$COUNCIL_RUN_DIR" == "$WORK/relative output/"* &&
                -s "$COUNCIL_RUN_DIR/run-status.json" ]]
    ); then
        test_pass
    else
        test_fail "the published run is unavailable from the seat's working directory"
    fi

    test_summary
}

run_isolated_test_groups --supervised council_seat_stderr_cases council_seat_usage_cases
