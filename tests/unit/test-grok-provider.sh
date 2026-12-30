#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
# shellcheck source=tests/unit/test-provider-registry.sh
source "$SCRIPT_DIR/test-provider-registry.sh"

group_grok_provider() {
    # Contract coverage for the xAI Grok CLI provider (#542 follow-ups):
    #   1. dispatch routes through the stdin->-p shim (helpers/grok-exec.sh).
    #   2. config/env model selection is wired to runtime (get_agent_model +
    #      OCTOPUS_GROK_MODEL env prefix) so providers.json picks reach the shim.
    #   3. providers.json grok model resolves and grok-exec.sh emits --model;
    #      "default" emits no --model.
    #   4. provider-routing isolates grok by default (env -i) with a full-env opt-in,
    #      matching codex/gemini/agy.
    #   5. grok_execute propagates a non-zero exit even when stdout is non-empty.
    #   6. grok_is_available requires the binary AND auth.
    #   7. large prompts use a private prompt file, cleaned up on exit or signals.
    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"

    test_suite "xAI Grok CLI Provider"

    # Stub log() — grok.sh/model-resolver.sh call it outside orchestrate.sh.
    log() { :; }

    # ── 1. dispatch routes through the shim ───────────────────────────────────────
    test_grok_dispatch_shim() {
        test_case "dispatch.sh routes grok through helpers/grok-exec.sh"
        if grep -q 'scripts/helpers/grok-exec.sh' "$PROJECT_ROOT/scripts/lib/dispatch.sh" &&
            grep -q 'grok -p "$prompt"' "$PROJECT_ROOT/scripts/helpers/grok-exec.sh"; then
            test_pass
        else
            test_fail "grok dispatch should use scripts/helpers/grok-exec.sh"
        fi
    }

    # ── 2. dispatch wires config/env model to the shim ────────────────────────────
    test_grok_dispatch_wires_model() {
        test_case "dispatch grok arm resolves model and env-prefixes OCTOPUS_GROK_MODEL"
        local arm
        arm="$(sed -n '/grok|grok-research)/,/kimi|kimi-research)/p' "$PROJECT_ROOT/scripts/lib/dispatch.sh")"
        if [[ "$arm" == *"get_agent_model"* ]] && [[ "$arm" == *"env OCTOPUS_GROK_MODEL="* ]]; then
            test_pass
        else
            test_fail "grok arm should call get_agent_model and pass OCTOPUS_GROK_MODEL to the shim"
        fi
    }

    # ── 3. provider-routing env isolation parity ──────────────────────────────────
    test_grok_env_isolation() {
        test_case "provider routing isolates grok by default with full-env opt-in"
        if (
            source "$PROJECT_ROOT/scripts/lib/provider-routing.sh" || exit 1
            export "XAI_API_KEY=grok-fixture" "XINDU_API_KEY=foreign-fixture" DESKTOP_MARKER=retained
            unset OCTOPUS_ALLOW_FULL_GROK_ENV
            build_provider_env grok || exit 1
            "${PROVIDER_ENV_ARRAY[@]}" bash -c '
                [[ "$XAI_API_KEY" == grok-fixture && -z "${DESKTOP_MARKER+x}" && -z "${XINDU_API_KEY+x}" ]]
            ' || exit 1
            OCTOPUS_ALLOW_FULL_GROK_ENV=true build_provider_env grok || exit 1
            "${PROVIDER_ENV_ARRAY[@]}" bash -c '
                [[ "$DESKTOP_MARKER" == retained && "$XAI_API_KEY" == grok-fixture && -z "${XINDU_API_KEY+x}" ]]
            '
        ); then
            test_pass
        else
            test_fail "grok should isolate by default (env -i + XAI_API_KEY) and honor OCTOPUS_ALLOW_FULL_GROK_ENV=true"
        fi
    }

    # ── 4. config-file model resolves and reaches the shim as --model ─────────────
    test_grok_config_runtime_model() {
        test_case "providers.json grok model resolves and grok-exec.sh emits --model"
        local tmp_bin capture config_home old_path old_home resolved
        tmp_bin="$TEST_TMP_DIR/grok-bin"
        capture="$TEST_TMP_DIR/grok-argv.txt"
        config_home="$TEST_TMP_DIR/grok-home"
        mkdir -p "$tmp_bin" "$config_home/.claude-octopus/config"
        cat >"$tmp_bin/grok" <<'MOCK'
#!/usr/bin/env bash
if [[ "${1:-}" == --help ]]; then printf '%s\n' '--tools <TOOLS>' '--deny <RULE>' '--no-subagents'; exit 0; fi
printf '%s\n' "$@" > "${GROK_ARG_CAPTURE:?}"
exit 0
MOCK
        chmod +x "$tmp_bin/grok"
        cat >"$config_home/.claude-octopus/config/providers.json" <<'JSON'
{"providers":{"grok":{"default":"grok-4-fast"}}}
JSON
        old_path="$PATH"
        old_home="$HOME"
        PATH="$tmp_bin:$PATH"
        export GROK_ARG_CAPTURE="$capture"
        source "$PROJECT_ROOT/scripts/lib/model-resolver.sh" 2>/dev/null || true

        HOME="$config_home"
        resolved="$(resolve_octopus_model grok grok "" "" 2>/dev/null || true)"
        HOME="$old_home"
        if [[ "$resolved" != "grok-4-fast" ]]; then
            PATH="$old_path"
            unset GROK_ARG_CAPTURE
            test_fail "config providers.json grok model should resolve to grok-4-fast, got: '$resolved'"
            return
        fi

        OCTOPUS_GROK_MODEL="grok-4-fast" bash "$PROJECT_ROOT/scripts/helpers/grok-exec.sh" <<<"probe" >/dev/null 2>&1 || true
        PATH="$old_path"
        unset GROK_ARG_CAPTURE
        if grep -Fxq -- '--model' "$capture" && grep -Fxq -- 'grok-4-fast' "$capture"; then
            test_pass
        else
            test_fail "grok-exec.sh should pass the resolved model as --model; argv: $(tr '\n' ' ' <"$capture" 2>/dev/null)"
        fi
    }

    # ── 5. "default" model => no --model flag ─────────────────────────────────────
    test_grok_default_no_model() {
        test_case "OCTOPUS_GROK_MODEL=default is not passed to grok --model"
        local tmp_bin capture old_path
        tmp_bin="$TEST_TMP_DIR/grok-bin-def"
        capture="$TEST_TMP_DIR/grok-argv-def.txt"
        mkdir -p "$tmp_bin"
        cat >"$tmp_bin/grok" <<'MOCK'
#!/usr/bin/env bash
if [[ "${1:-}" == --help ]]; then printf '%s\n' '--tools <TOOLS>' '--deny <RULE>' '--no-subagents'; exit 0; fi
printf '%s\n' "$@" > "${GROK_ARG_CAPTURE:?}"
exit 0
MOCK
        chmod +x "$tmp_bin/grok"
        old_path="$PATH"
        PATH="$tmp_bin:$PATH"
        export GROK_ARG_CAPTURE="$capture"
        OCTOPUS_GROK_MODEL="default" bash "$PROJECT_ROOT/scripts/helpers/grok-exec.sh" <<<"probe" >/dev/null 2>&1 || true
        PATH="$old_path"
        unset GROK_ARG_CAPTURE
        if grep -q -- '--model' "$capture"; then
            test_fail "default should not be passed to grok --model; argv: $(tr '\n' ' ' <"$capture" 2>/dev/null)"
        else
            test_pass
        fi
    }

    # ── 6. non-zero exit propagates even with stdout ──────────────────────────────
    test_grok_exit_propagation() {
        test_case "grok_execute returns non-zero when grok exits non-zero (even with stdout)"
        local tmp_bin old_path rc
        tmp_bin="$TEST_TMP_DIR/grok-bin-fail"
        mkdir -p "$tmp_bin"
        cat >"$tmp_bin/grok" <<'MOCK'
#!/usr/bin/env bash
printf 'partial answer before crash\n'   # non-empty stdout
exit 3
MOCK
        chmod +x "$tmp_bin/grok"
        old_path="$PATH"
        PATH="$tmp_bin:$PATH"
        source "$PROJECT_ROOT/scripts/lib/grok.sh" 2>/dev/null || true
        rc=0
        grok_execute grok "probe" >/dev/null 2>&1 || rc=$?
        PATH="$old_path"
        if [[ "$rc" -ne 0 ]]; then
            test_pass
        else
            test_fail "grok_execute masked a non-zero exit (returned 0) despite grok exiting 3"
        fi
    }

    # ── 7. availability requires binary AND auth ──────────────────────────────────
    test_grok_detection() {
        test_case "grok_is_available requires the grok binary and auth"
        local tmp_bin old_path old_home old_key rc_auth rc_noauth
        tmp_bin="$TEST_TMP_DIR/grok-bin-det"
        mkdir -p "$tmp_bin"
        printf '#!/usr/bin/env bash\nexit 0\n' >"$tmp_bin/grok"
        chmod +x "$tmp_bin/grok"
        old_path="$PATH"
        old_home="$HOME"
        old_key="${XAI_API_KEY:-}"
        PATH="$tmp_bin:$PATH"
        HOME="$TEST_TMP_DIR/grok-empty-home"
        mkdir -p "$HOME"
        source "$PROJECT_ROOT/scripts/lib/grok.sh" 2>/dev/null || true

        XAI_API_KEY="xai-test-key"
        rc_auth=0
        grok_is_available >/dev/null 2>&1 || rc_auth=$?
        unset XAI_API_KEY
        rc_noauth=0
        grok_is_available >/dev/null 2>&1 || rc_noauth=$?

        PATH="$old_path"
        HOME="$old_home"
        [[ -n "$old_key" ]] && export XAI_API_KEY="$old_key"
        if [[ "$rc_auth" -eq 0 && "$rc_noauth" -ne 0 ]]; then
            test_pass
        else
            test_fail "grok_is_available should be true with XAI_API_KEY ($rc_auth) and false without auth ($rc_noauth)"
        fi
    }

    # Exercise the real shim with a stub that saves the prompt before cleanup.
    # NUL-delimited argv captures also catch argument ordering and splitting bugs.
    check_grok_prompt_transport() {
        local limit="$1" size="$2" transport="$3" stub_rc="${4:-0}" signal="${5:-}"
        local fixture input capture prompt_path rc expected_rc
        fixture="$TEST_TMP_DIR/grok-transport-$RANDOM"
        input="$fixture/input"
        capture="$fixture/argv"
        mkdir -p "$fixture/bin" "$fixture/tmp"
        {
            printf '%*s' "$((size - 8))" '' | tr ' ' x
            printf '\303\251\nend\n\n' # Eight bytes, including UTF-8 and trailing newlines.
        } >"$input"
        [[ "${GROK_TEST_NUL:-0}" != 1 ]] || printf '\0Z' >>"$input"
        cat >"$fixture/bin/grok" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
printf '%s\0' "$@" > "${GROK_TEST_DIR:?}/argv"
for arg in "$@"; do
    printf '%s' "$arg" | wc -c >> "$GROK_TEST_DIR/lengths"
done
if [[ "$1" == --prompt-file ]]; then
    printf '%s' "$2" > "$GROK_TEST_DIR/path"
    cp "$2" "$GROK_TEST_DIR/received"
    # GNU and BSD stat spell their mode query differently.
    stat -c '%a' "$2" > "$GROK_TEST_DIR/mode" 2>/dev/null ||
        stat -f '%Lp' "$2" > "$GROK_TEST_DIR/mode"
    if [[ -n "${GROK_TEST_SIGNAL:-}" ]]; then
        printf '%s\n' "$$" > "$GROK_TEST_DIR/child-pid"
        finish() {
            sleep 0.2
            [[ -f "$2" ]]  # The shim must retain the prompt until this child exits.
            printf 'exited\n' > "$GROK_TEST_DIR/child-exit"
            exit 0
        }
        prompt_path="$2"
        trap 'finish ignored "$prompt_path"' TERM
        [[ "${GROK_TEST_IGNORE_TERM:-0}" != 1 ]] || trap '' TERM
        kill -s "$GROK_TEST_SIGNAL" "$PPID"
        # Stay alive after signalling the parent, unlike the original stub.
        for attempt in {1..100}; do sleep 0.1; done
    fi
fi
exit "${GROK_TEST_RC:-0}"
MOCK
        chmod +x "$fixture/bin/grok"
        if [[ "${GROK_TEST_SLOW_POLL:-0}" == 1 ]]; then
            # Simulate scheduling overhead in each external poll, not a longer budget.
            cat >"$fixture/bin/sleep" <<'MOCK_SLEEP'
#!/bin/bash
if [[ "${1:-}" == 0.1 ]]; then exec /bin/sleep 0.2; fi
exec /bin/sleep "$@"
MOCK_SLEEP
            chmod +x "$fixture/bin/sleep"
        fi
        rc=0
        env "PATH=$fixture/bin:$PATH" "TMPDIR=$fixture/tmp" \
            "OCTOPUS_GROK_ARGV_MAX=$limit" "OCTOPUS_GROK_MODEL=grok-4-fast" \
            OCTOPUS_GROK_APPROVE=0 OCTOPUS_GROK_TOOL_POLICY=full \
            "OCTOPUS_GROK_CWD=$fixture/work dir" "GROK_TEST_DIR=$fixture" \
            "GROK_TEST_RC=$stub_rc" "GROK_TEST_SIGNAL=$signal" \
            "GROK_TEST_IGNORE_TERM=${GROK_TEST_IGNORE_TERM:-0}" \
            python3 -I - "$input" "$PROJECT_ROOT/scripts/helpers/grok-exec.sh" \
            >"$fixture/stdout" 2>"$fixture/stderr" <<'PY_GROK_SHIM' || rc=$?
import os
import signal
import sys

# The background suite worker inherits SIGINT ignored. Let the shim install
# its own handler and feed it the unchanged binary prompt on stdin.
signal.signal(signal.SIGINT, signal.SIG_DFL)
with open(sys.argv[1], "rb") as prompt:
    os.dup2(prompt.fileno(), 0)
os.execvp("bash", ["bash", sys.argv[2]])
PY_GROK_SHIM
        expected_rc="$stub_rc"
        case "$signal" in
        TERM) expected_rc=143 ;;
        INT) expected_rc=130 ;;
        esac
        if [[ "$rc" -ne "$expected_rc" ]]; then
            test_fail "expected exit $expected_rc, got $rc: $(cat "$fixture/stderr")"
            return 1
        fi
        if [[ -n "$signal" ]]; then
            if kill -0 "$(cat "$fixture/child-pid")" 2>/dev/null ||
                { [[ "${GROK_TEST_IGNORE_TERM:-0}" != 1 ]] && [[ ! -f "$fixture/child-exit" ]]; }; then
                test_fail "cancellation must reap the direct child before removing its prompt"
                return 1
            fi
        fi
        if [[ "$transport" == --prompt-file ]]; then
            prompt_path="$(cat "$fixture/path" 2>/dev/null || true)"
            if [[ "$prompt_path" != "$fixture/tmp/"* || -e "$prompt_path" ]] ||
                ! cmp -s "$input" "$fixture/received" ||
                [[ "$(cat "$fixture/mode" 2>/dev/null || true)" != 600 ]] ||
                ! awk '$1 > 100000 { exit 1 }' "$fixture/lengths"; then
                test_fail "prompt file must preserve bytes, use mode 0600 in TMPDIR, leave short argv, and be removed"
                return 1
            fi
            printf '%s\0' --prompt-file "$prompt_path" >"$fixture/expected"
        else
            # The legacy inline path strips trailing newlines via command substitution.
            printf '%s\0' -p "$(cat "$input")" >"$fixture/expected"
        fi
        printf '%s\0' --output-format plain --cwd "$fixture/work dir" \
            --disable-web-search --model grok-4-fast >>"$fixture/expected"
        if ! cmp -s "$fixture/expected" "$capture"; then
            test_fail "prompt transport and all other argv must match byte-for-byte"
            return 1
        fi
    }

    test_grok_prompt_transport() {
        test_case "prompts below and at the byte threshold use -p; above it uses a file"
        if check_grok_prompt_transport 1024 1023 -p &&
            check_grok_prompt_transport 1024 1024 -p &&
            check_grok_prompt_transport 1024 1025 --prompt-file; then
            test_pass
        fi

        test_case "200 KB prompt uses a byte-identical private file and removes it on success"
        if check_grok_prompt_transport 100000 200000 --prompt-file; then test_pass; fi

        test_case "prompt file is removed on failure and grok exit 3 propagates"
        if check_grok_prompt_transport 100000 200000 --prompt-file 3; then test_pass; fi

        test_case "file transport preserves embedded NUL bytes instead of truncating stdin"
        if GROK_TEST_NUL=1 check_grok_prompt_transport 100000 200000 --prompt-file; then test_pass; fi

        test_case "OCTOPUS_GROK_ARGV_MAX=0 forces a file for a tiny prompt"
        if check_grok_prompt_transport 0 8 --prompt-file; then test_pass; fi

        test_case "non-integer OCTOPUS_GROK_ARGV_MAX falls back to 100000 bytes"
        if check_grok_prompt_transport invalid 99999 -p &&
            check_grok_prompt_transport invalid 100001 --prompt-file; then test_pass; fi

        local signal
        for signal in TERM INT; do
            test_case "prompt file is removed when the shim receives $signal"
            if check_grok_prompt_transport 0 8 --prompt-file 0 "$signal"; then test_pass; fi
        done
        test_case "cancellation escalates for a TERM-ignoring child within three seconds"
        local started=$SECONDS
        if GROK_TEST_IGNORE_TERM=1 check_grok_prompt_transport 0 8 --prompt-file 0 INT &&
            ((SECONDS - started <= 3)); then test_pass; else test_fail "cancellation must remain bounded"; fi

        test_case "cancellation retains the three-second bound with delayed polls"
        started=$SECONDS
        if GROK_TEST_IGNORE_TERM=1 GROK_TEST_SLOW_POLL=1 check_grok_prompt_transport 0 8 --prompt-file 0 INT &&
            ((SECONDS - started <= 3)); then test_pass; else test_fail "poll overhead extended cancellation"; fi

        test_case "oversized and overflowing threshold settings retain a safe argv ceiling"
        if check_grok_prompt_transport 999999 200000 --prompt-file &&
            check_grok_prompt_transport 18446744073709551616 200000 --prompt-file &&
            check_grok_prompt_transport 000000 8 --prompt-file; then test_pass; fi
    }
    # Capture complete argv, including argument boundaries and ordering. No provider
    # is contacted; dispatch also runs through its real isolated environment.
    test_grok_headless_approval() {
        local tmp_bin="$TEST_TMP_DIR/grok-approval-bin" capture="$TEST_TMP_DIR/approval-argv"
        local expected="$TEST_TMP_DIR/approval-expected" errors="$TEST_TMP_DIR/approval-stderr"
        local workdir="$TEST_TMP_DIR/work dir" profile rc
        mkdir -p "$tmp_bin" "$workdir"
        cat >"$tmp_bin/grok" <<'MOCK'
#!/usr/bin/env bash
if [[ "${1:-}" == --help ]]; then printf '%s\n' '--tools <TOOLS>' '--deny <RULE>' '--no-subagents'; exit 0; fi
printf '%s\0' "$@"
MOCK
        chmod +x "$tmp_bin/grok"
        local -a base=(-p 'run a shell command' --output-format plain --cwd "$workdir" --disable-web-search)

        for profile in default workspace strict off read-only bogus; do
            test_case "headless approval: sandbox $profile preserves complete argv"
            local sandbox="$profile" warning_lines=0
            [[ "$profile" == default || "$profile" == bogus ]] && sandbox=read-only
            [[ "$profile" == bogus ]] && warning_lines=1
            printf '%s\0' "${base[@]}" --tools read_file,grep,list_dir --deny 'MCPTool(*)' --no-subagents --always-approve --sandbox "$sandbox" >"$expected"
            rc=0
            env -u OCTOPUS_GROK_APPROVE -u OCTOPUS_GROK_MODEL -u OCTOPUS_GROK_TOOL_POLICY \
                "PATH=$tmp_bin:$PATH" "OCTOPUS_GROK_CWD=$workdir" \
                "OCTOPUS_GROK_SANDBOX=${profile/default/}" \
                bash "$PROJECT_ROOT/scripts/helpers/grok-exec.sh" <<<'run a shell command' >"$capture" 2>"$errors" || rc=$?
            if [[ "$rc" -eq 0 && "$(wc -l <"$errors")" -eq "$warning_lines" ]] &&
                cmp -s "$expected" "$capture" &&
                { [[ "$profile" != bogus ]] || grep -q 'bogus.*read-only' "$errors"; }; then
                test_pass
            else
                test_fail "expected approval with $sandbox and $warning_lines warning(s), rc=$rc"
            fi
        done

        test_case "approval opt-out retains the read-tool ceiling; approval flags precede --model"
        local approve
        rc=0
        for approve in 0 1; do
            printf '%s\0' "${base[@]}" --tools read_file,grep,list_dir --deny 'MCPTool(*)' --no-subagents >"$expected"
            [[ "$approve" != 1 ]] || printf '%s\0' --always-approve --sandbox strict >>"$expected"
            printf '%s\0' --model grok-4-fast >>"$expected"
            env "PATH=$tmp_bin:$PATH" "OCTOPUS_GROK_CWD=$workdir" \
                "OCTOPUS_GROK_APPROVE=$approve" OCTOPUS_GROK_SANDBOX=strict OCTOPUS_GROK_MODEL=grok-4-fast \
                OCTOPUS_GROK_TOOL_POLICY=read-only \
                bash "$PROJECT_ROOT/scripts/helpers/grok-exec.sh" <<<'run a shell command' >"$capture" 2>"$errors" || rc=1
            cmp -s "$expected" "$capture" && [[ ! -s "$errors" ]] || rc=1
        done
        if [[ "$rc" -eq 0 ]]; then test_pass; else test_fail "approval toggle changed original args or model ordering"; fi
    }

    test_grok_dispatch_sandbox() {
        local scenario phase role codex_sandbox override expected_sandbox fixture_model approve expected_policy cmd rc
        local capture="$TEST_TMP_DIR/dispatch-argv" expected="$TEST_TMP_DIR/dispatch-expected"
        while IFS='|' read -r scenario phase role codex_sandbox override expected_sandbox fixture_model approve expected_policy; do
            test_case "dispatch sandbox: $scenario"
            rc=0
            (
                export "PLUGIN_DIR=$PROJECT_ROOT" "PATH=$TEST_TMP_DIR/grok-approval-bin:$PATH"
                export "OCTOPUS_CODEX_SANDBOX=$codex_sandbox" "OCTOPUS_GROK_SANDBOX=$override"
                export "OCTOPUS_GROK_APPROVE=$approve" OCTOPUS_ALLOW_FULL_GROK_ENV=false
                export OCTOPUS_GROK_TOOL_POLICY=full # Dispatch must narrow inherited operator settings.
                source "$PROJECT_ROOT/scripts/lib/utils.sh"
                source "$PROJECT_ROOT/scripts/lib/provider-routing.sh"
                source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
                if [[ "$scenario" == "read-only persona" ]]; then get_agent_readonly() { printf 'true\n'; }; fi
                get_agent_model() { printf '%s\n' "$fixture_model"; }
                cmd="$(get_agent_command grok "$phase" "$role")" || exit 1
                # Assert transport even for opt-out, which intentionally retains old argv.
                [[ " $cmd " == *" OCTOPUS_GROK_SANDBOX=$expected_sandbox "* ]] || exit 1
                [[ " $cmd " == *" OCTOPUS_GROK_TOOL_POLICY=$expected_policy "* ]] || exit 1
                validate_agent_command "$cmd" || exit 1
                # Keep the assignment prefix bound to the immediate shim executable.
                local injected="${cmd% "$PROJECT_ROOT/scripts/helpers/grok-exec.sh"} echo pwned $PROJECT_ROOT/scripts/helpers/grok-exec.sh"
                if validate_agent_command "$injected" >/dev/null 2>&1; then exit 1; fi
                octo_dispatch_command_to_argv "$cmd" || exit 1
                build_provider_env grok
                "${PROVIDER_ENV_ARRAY[@]}" "${OCTO_COMMAND_ARGV[@]}" <<<probe
            ) >"$capture" 2>"$TEST_TMP_DIR/dispatch-stderr" || rc=$?
            # env -i drops logical PWD; the isolated shim starts with the physical cwd.
            local -a args=(-p probe --output-format plain --cwd "$(pwd -P)" --disable-web-search)
            [[ "$expected_policy" != read-only ]] || args+=(--tools 'read_file,grep,list_dir' --deny 'MCPTool(*)' --no-subagents)
            [[ "$approve" != 0 ]] && args+=(--always-approve --sandbox "$expected_sandbox")
            [[ "$fixture_model" != default ]] && args+=(--model "$fixture_model")
            printf '%s\0' "${args[@]}" >"$expected"
            if [[ "$rc" -eq 0 ]] && cmp -s "$expected" "$capture"; then
                test_pass
            else
                test_fail "expected validated, isolated dispatch with $expected_sandbox (rc=$rc): $(cat "$TEST_TMP_DIR/dispatch-stderr")"
            fi
        done <<'CASES'
review|review|code-reviewer|||read-only|default|1|read-only
review during implementation|tangle|code-reviewer|||read-only|grok-4-fast|1|read-only
consult|consult|implementer|danger-full-access||read-only|default|1|read-only
council|council|implementer|danger-full-access||read-only|grok-4-fast|1|read-only
design review|ceremony|implementer|danger-full-access||read-only|default|1|read-only
implementation default|tangle|implementer|||workspace|default|1|full
implementation full access|develop|implementer|danger-full-access||workspace|grok-4-fast|1|full
Codex read-only override|tangle|implementer|read-only||read-only|default|1|read-only
Grok explicit override|review|code-reviewer||strict|strict|grok-4-fast|1|read-only
approval opt-out survives isolation|tangle|implementer|||workspace|default|0|full
unknown context|||||read-only|default|1|read-only
read-only Grok implementation override|develop|implementer||read-only|read-only|default|1|read-only
off cannot raise advisory tools|review|code-reviewer||off|off|default|1|read-only
workspace cannot raise council tools|council|implementer||workspace|workspace|default|1|read-only
read-only persona|develop|implementer|||read-only|default|1|read-only
CASES
    }

    test_grok_tool_controls() {
        local fixture="$TEST_TMP_DIR/grok-controls" scenario policy rc
        mkdir -p "$fixture/bin" "$fixture/tmp"
        cat >"$fixture/bin/grok" <<'MOCK'
#!/usr/bin/env bash
if [[ "${1:-}" == --help ]]; then
    case "${GROK_HELP_CASE:-supported}" in
        supported) printf '%s\n' '--tools <TOOLS>' '--deny <RULE>' '--no-subagents' ;;
        missing-tools) printf '%s\n' '--deny <RULE>' '--no-subagents' ;;
        missing-deny) printf '%s\n' '--tools <TOOLS>' '--no-subagents' ;;
        missing-subagents) printf '%s\n' '--tools <TOOLS>' '--deny <RULE>' ;;
        error) exit 3 ;;
    esac
    exit 0
fi
printf '%s\0' "$@" > "$GROK_CONTROLS_DIR/argv"
touch "$GROK_CONTROLS_DIR/executed"
MOCK
        chmod +x "$fixture/bin/grok"
        for scenario in missing-tools missing-deny missing-subagents error invalid-policy; do
            test_case "read-tool authority fails closed: $scenario"
            rm -f "$fixture/executed"
            policy=read-only
            [[ "$scenario" != invalid-policy ]] || policy=unknown
            rc=0
            env "PATH=$fixture/bin:$PATH" "TMPDIR=$fixture/tmp" "GROK_CONTROLS_DIR=$fixture" \
                "GROK_HELP_CASE=$scenario" "OCTOPUS_GROK_TOOL_POLICY=$policy" OCTOPUS_GROK_ARGV_MAX=0 \
                bash "$PROJECT_ROOT/scripts/helpers/grok-exec.sh" <<<probe >/dev/null 2>"$fixture/stderr" || rc=$?
            if [[ "$rc" == 64 && ! -e "$fixture/executed" && -z "$(find "$fixture/tmp" -type f -print)" ]]; then
                test_pass
            else test_fail "unsupported tool controls must reject before execution and remove the prompt (rc=$rc)"; fi
        done
        test_case "explicit standalone full authority retains the operator's sandbox override"
        rc=0
        env "PATH=$fixture/bin:$PATH" "TMPDIR=$fixture/tmp" "GROK_CONTROLS_DIR=$fixture" \
            OCTOPUS_GROK_TOOL_POLICY=full OCTOPUS_GROK_SANDBOX=off \
            bash "$PROJECT_ROOT/scripts/helpers/grok-exec.sh" <<<probe >/dev/null 2>"$fixture/stderr" || rc=$?
        printf '%s\0' -p probe --output-format plain --cwd "$PWD" --disable-web-search --always-approve --sandbox off >"$fixture/expected"
        if [[ "$rc" == 0 && -e "$fixture/executed" ]] && cmp -s "$fixture/argv" "$fixture/expected"; then
            test_pass
        else test_fail "explicit full policy must preserve complete argv"; fi
    }

    test_grok_dispatch_shim
    test_grok_dispatch_wires_model
    test_grok_env_isolation
    test_grok_config_runtime_model
    test_grok_default_no_model
    test_grok_exit_propagation
    test_grok_detection
    test_grok_prompt_transport

    test_grok_headless_approval
    test_grok_dispatch_sandbox
    test_grok_tool_controls

    test_summary
}

group_orcarouter_provider() {
    # Tests for the OrcaRouter provider: registry capabilities, model resolution,
    # model catalog entries, dispatch command, and API-key detection.
    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "OrcaRouter provider"

    pass() {
        test_case "$1"
        test_pass
    }
    fail() {
        test_case "$1"
        test_fail "${2:-$1}"
    }

    source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"

    test_case "registry declares orcarouter with full provider capabilities"
    if octo_provider_valid "orcarouter" &&
        octo_provider_has_capability "orcarouter" dispatch &&
        octo_provider_has_capability "orcarouter" health &&
        octo_provider_has_capability "orcarouter" detect &&
        octo_provider_has_capability "orcarouter" model-config &&
        octo_provider_has_capability "orcarouter" env; then
        test_pass
    else
        test_fail "orcarouter registry capabilities incomplete"
    fi

    test_case "registry command and organization resolve for orcarouter"
    if [[ "$(octo_provider_command "orcarouter")" == "orcarouter" ]] &&
        [[ "$(octo_provider_org "orcarouter")" == "orcarouter" ]]; then
        test_pass
    else
        test_fail "orcarouter command/org metadata missing"
    fi

    MODEL_RESOLVER="$PROJECT_ROOT/scripts/lib/model-resolver.sh"
    MODEL_CATALOG="$PROJECT_ROOT/scripts/lib/models.sh"

    if bash -n "$MODEL_RESOLVER" "$MODEL_CATALOG"; then
        pass "orcarouter model scripts have valid bash syntax"
    else
        fail "orcarouter model scripts have valid bash syntax" "syntax error"
    fi

    TEST_HOME="$TEST_TMP_DIR/orca-home"
    mkdir -p "$TEST_HOME"

    # shellcheck source=scripts/lib/model-resolver.sh
    source "$MODEL_RESOLVER"
    # shellcheck source=scripts/lib/model-catalog.sh
    source "$MODEL_CATALOG"

    test_case "bare orcarouter resolves to a namespaced OrcaRouter ID"
    if [[ "$(HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="orcarouter-default" resolve_octopus_model orcarouter orcarouter 2>/dev/null)" == "anthropic/claude-sonnet-4.6" ]]; then
        test_pass
    else
        test_fail "expected anthropic/claude-sonnet-4.6"
    fi

    test_case "suffixed orcarouter agents keep a namespaced OrcaRouter ID"
    if [[ "$(HOME="$TEST_HOME" USER="octo-test-$$" CLAUDE_CODE_SESSION="orcarouter-suffix" resolve_octopus_model orcarouter orcarouter-reviewer 2>/dev/null)" == "anthropic/claude-sonnet-4.6" ]]; then
        test_pass
    else
        test_fail "suffixed OrcaRouter agent fell through to another provider default"
    fi

    test_case "model catalog lists supported OrcaRouter fallbacks and preserves native Opus"
    if is_known_model "anthropic/claude-sonnet-4.6" &&
        is_known_model "anthropic/claude-haiku-4.5" &&
        [[ "$(get_model_capability "anthropic/claude-sonnet-4.6" provider)" == "orcarouter" ]] &&
        [[ "$(get_model_capability "anthropic/claude-sonnet-4.6" context_k)" == "1000" ]] &&
        [[ "$(_octo_get_model_catalog_raw "anthropic/claude-opus-4.8")" == *"|unknown" ]] &&
        [[ "$(get_model_capability "claude-opus-4.8" provider)" == "claude" ]]; then
        test_pass
    else
        test_fail "orcarouter models missing or mislabeled in catalog"
    fi

    source "$PROJECT_ROOT/scripts/lib/providers.sh"
    test_case "complex OrcaRouter reviews use the standard Sonnet route"
    if [[ "$(get_orcarouter_model review 3)" == "anthropic/claude-sonnet-4.6" ]]; then
        test_pass
    else
        test_fail "expected complex reviews to use anthropic/claude-sonnet-4.6"
    fi

    # Dispatch: the command builder must emit the shell-function executor for the
    # orcarouter agent type, the same shape openrouter uses.
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
    test_case "get_agent_command emits orcarouter_execute"
    cmd="$(get_agent_command orcarouter tangle implementer 2>/dev/null)" || cmd=""
    if [[ "$cmd" == "orcarouter_execute" ]]; then
        test_pass
    else
        test_fail "expected 'orcarouter_execute', got: '$cmd'"
    fi

    source "$PROJECT_ROOT/scripts/lib/perplexity.sh"
    ORCAROUTER_CAPTURED_MODEL=""
    orcarouter_execute_model() {
        ORCAROUTER_CAPTURED_MODEL="$1"
    }
    test_case "orcarouter execution enforces its model allowlist"
    # Read by the sourced provider code.
    # shellcheck disable=SC2034
    OCTOPUS_ORCAROUTER_MODEL="anthropic/claude-sonnet-4.6"
    # Read by the sourced provider code.
    # shellcheck disable=SC2034
    OCTOPUS_ORCAROUTER_ALLOWED_MODELS="anthropic/claude-haiku-4.5"
    if orcarouter_execute "review this" review 2 >/dev/null 2>&1 &&
        [[ "$ORCAROUTER_CAPTURED_MODEL" == "anthropic/claude-haiku-4.5" ]]; then
        test_pass
    else
        test_fail "blocked model reached execution: ${ORCAROUTER_CAPTURED_MODEL:-none}"
    fi
    unset OCTOPUS_ORCAROUTER_MODEL OCTOPUS_ORCAROUTER_ALLOWED_MODELS
    source "$PROJECT_ROOT/scripts/lib/perplexity.sh"

    test_case "orcarouter retry increment is safe under errexit"
    if grep -Ec -- '\(\([[:space:]]*\+\+attempt[[:space:]]*\)\)' \
        "$PROJECT_ROOT/scripts/lib/perplexity.sh" >/dev/null &&
        ! grep -Eq -- '\(\([[:space:]]*attempt\+\+[[:space:]]*\)\)' \
            "$PROJECT_ROOT/scripts/lib/perplexity.sh"; then
        test_pass
    else
        test_fail "OrcaRouter retry still uses a zero-valued post-increment"
    fi

    test_case "orcarouter execution fails when a successful response has no message content"
    curl() {
        printf '%s' '{"choices":[{"message":{"content":""}}]}200'
    }
    # Read by the sourced provider code.
    # shellcheck disable=SC2034
    ORCAROUTER_API_KEY="sk-orca-empty-response-test"
    # Read by the sourced provider code.
    # shellcheck disable=SC2034
    VERBOSE="false"
    set +e
    empty_response_output=$(orcarouter_execute_model \
        "anthropic/claude-sonnet-4.6" "review this" review 2 2>/dev/null)
    empty_response_rc=$?
    set -e
    unset -f curl
    unset ORCAROUTER_API_KEY
    if [[ "$empty_response_rc" -ne 0 && "$empty_response_output" == *'"choices"'* ]]; then
        test_pass
    else
        test_fail "empty OrcaRouter content returned status=$empty_response_rc"
    fi

    test_case "orcarouter execution removes its header file when interrupted"
    interrupt_tmp="$TEST_TMP_DIR/orcarouter-interrupt"
    mkdir -p "$interrupt_tmp"
    TMPDIR="$interrupt_tmp" ORCAROUTER_API_KEY="sk-orca-interrupt-test" \
        "$BASH" -c '
        log() { :; }
        json_escape() { printf "%s" "$1"; }
        curl() {
            while [[ $# -gt 1 ]]; do
                if [[ "$1" == "-D" ]]; then
                    printf "Retry-After: 2\r\n" > "$2"
                    printf "%s\n" "$2" > "$TMPDIR/header.path"
                    printf "%s" "{}429"
                    return
                fi
                shift
            done
            return 1
        }
        sleep() {
            # This function runs in the header-owning shell, outside the
            # curl command substitution. A new child reports its parent PID.
            "$BASH" -c '\''printf "%s\n" "$PPID"'\'' > "$TMPDIR/request.pid"
            local attempt
            for ((attempt=0; attempt<250; attempt++)); do
                [[ ! -e "$TMPDIR/term-sent" ]] || return 0
                command sleep 0.02
            done
        }
        # Read by the sourced provider code.
        # shellcheck disable=SC2034
        VERBOSE=false
        source "$1/scripts/lib/perplexity.sh"
        orcarouter_execute_model "anthropic/claude-sonnet-4.6" "review this" review 2
    ' _ "$PROJECT_ROOT" >"$interrupt_tmp/output" 2>&1 &
    interrupt_pid=$!
    term_sent=false
    header_file=""
    for _attempt in {1..250}; do
        if [[ -s "$interrupt_tmp/request.pid" ]] &&
            read -r request_pid <"$interrupt_tmp/request.pid" &&
            read -r header_file <"$interrupt_tmp/header.path" &&
            [[ -f "$header_file" ]]; then
            if kill -TERM "$request_pid" 2>/dev/null; then
                term_sent=true
            fi
            break
        fi
        sleep 0.02
    done
    : >"$interrupt_tmp/term-sent"
    interrupt_rc=0
    wait "$interrupt_pid" 2>/dev/null || interrupt_rc=$?
    if [[ "$term_sent" == true && "$interrupt_rc" -eq 143 && ! -e "$header_file" ]]; then
        test_pass
    else
        test_fail "expected delivered TERM, exit 143, and header removal (sent=$term_sent, status=$interrupt_rc, header=$header_file)"
    fi

    # Detection: an ORCAROUTER_API_KEY alone must surface orcarouter in the
    # provider inventory, mirroring the openrouter api-key detection.
    test_case "detect_providers surfaces orcarouter with an API key"
    stub_dir=$(mktemp -d "$TEST_TMP_DIR/orcarouter-detect.XXXXXX")
    set +e
    detected=$(env "HOME=$stub_dir" "PATH=$PATH" "ORCAROUTER_API_KEY=sk-orca-test" \
        "OCTO_ALLOWED_PROVIDERS=orcarouter" bash -c \
        'log(){ :; }; source "$1/scripts/lib/providers.sh"; detect_providers' \
        _ "$PROJECT_ROOT")
    detected_rc=$?
    set -e
    rm -rf "$stub_dir"
    if [[ "$detected_rc" -eq 0 && "$detected" == *"orcarouter:api-key"* ]]; then
        test_pass
    else
        test_fail "orcarouter detection failed (status=$detected_rc): $detected"
    fi

    test_case "detect_providers resolves a profile-backed OrcaRouter key"
    profile_home="$TEST_TMP_DIR/profile-backed-home"
    mkdir -p "$profile_home"
    printf '%s\n' 'ORCAROUTER_API_KEY=sk-orca-profile-test' >"$profile_home/.env"
    set +e
    profile_detected=$(env -u ORCAROUTER_API_KEY "HOME=$profile_home" "PATH=$PATH" \
        "OCTO_ALLOWED_PROVIDERS=orcarouter" bash -c \
        'log(){ :; }; source "$1/scripts/lib/providers.sh"; detect_providers' \
        _ "$PROJECT_ROOT")
    profile_detected_rc=$?
    set -e
    if [[ "$profile_detected_rc" -eq 0 && "$profile_detected" == *"orcarouter:api-key"* ]]; then
        test_pass
    else
        test_fail "profile-backed OrcaRouter key was not resolved"
    fi

    test_case "detect_providers resolves a legacy zshrc-backed OrcaRouter key"
    zshrc_home="$TEST_TMP_DIR/zshrc-backed-home"
    mkdir -p "$zshrc_home"
    printf '%s\n' 'export ORCAROUTER_API_KEY=sk-orca-zshrc-test' >"$zshrc_home/.zshrc"
    set +e
    zshrc_detected=$(env -u ORCAROUTER_API_KEY "HOME=$zshrc_home" "PATH=$PATH" \
        "OCTO_ALLOWED_PROVIDERS=orcarouter" bash -c \
        'log(){ :; }; source "$1/scripts/lib/providers.sh"; detect_providers' \
        _ "$PROJECT_ROOT")
    zshrc_detected_rc=$?
    set -e
    if [[ "$zshrc_detected_rc" -eq 0 && "$zshrc_detected" == *"orcarouter:api-key"* ]]; then
        test_pass
    else
        test_fail "legacy zshrc-backed OrcaRouter key was not resolved"
    fi

    test_case "provider status resolves a legacy zshrc-backed OrcaRouter key"
    set +e
    zshrc_status=$(env -u ORCAROUTER_API_KEY "HOME=$zshrc_home" "PATH=$PATH" \
        "OCTO_ALLOWED_PROVIDERS=orcarouter" \
        bash "$PROJECT_ROOT/scripts/helpers/check-providers.sh")
    zshrc_status_rc=$?
    set -e
    if [[ "$zshrc_status_rc" -eq 0 && "$zshrc_status" == *"orcarouter:available"* ]]; then
        test_pass
    else
        test_fail "provider status did not resolve the legacy OrcaRouter key"
    fi

    test_case "provider status does not advertise disabled OrcaRouter configuration"
    disabled_workspace="$TEST_TMP_DIR/orcarouter-disabled"
    mkdir -p "$disabled_workspace"
    printf '%s\n' \
        'providers:' \
        '  orcarouter:' \
        '    enabled: false' \
        '    api_key_set: true' \
        >"$disabled_workspace/.providers-config"
    set +e
    disabled_status=$(env "HOME=$TEST_TMP_DIR" "PATH=$PATH" \
        "WORKSPACE_DIR=$disabled_workspace" \
        "ORCAROUTER_API_KEY=sk-orca-disabled-test" \
        "OCTO_ALLOWED_PROVIDERS=orcarouter" \
        bash "$PROJECT_ROOT/scripts/helpers/check-providers.sh")
    disabled_status_rc=$?
    set -e
    if [[ "$disabled_status_rc" -eq 0 && "$disabled_status" == *"orcarouter:missing"* ]]; then
        test_pass
    else
        test_fail "disabled OrcaRouter configuration was advertised as available"
    fi

    test_case "OrcaRouter availability requires api_key_set in explicit configuration"
    old_providers_config_file="${PROVIDERS_CONFIG_FILE:-}"
    printf '%s\n' \
        'providers:' \
        '  orcarouter:' \
        '    enabled: true' \
        '    api_key_set: false' \
        >"$disabled_workspace/.providers-config"
    PROVIDERS_CONFIG_FILE="$disabled_workspace/.providers-config"
    # Read by the sourced provider code.
    # shellcheck disable=SC2034
    ORCAROUTER_API_KEY="sk-orca-unconfigured-test"
    if octo_api_key_provider_is_available "orcarouter" "ORCAROUTER_API_KEY"; then
        test_fail "api_key_set=false was ignored"
    else
        test_pass
    fi
    unset ORCAROUTER_API_KEY

    source "$PROJECT_ROOT/scripts/lib/council.sh"
    test_case "Council does not seat disabled OrcaRouter configuration"
    printf '%s\n' \
        'providers:' \
        '  orcarouter:' \
        '    enabled: false' \
        '    api_key_set: true' \
        >"$disabled_workspace/.providers-config"
    # Read by the sourced provider code.
    # shellcheck disable=SC2034
    COUNCIL_PROVIDERS="orcarouter"
    # Read by the sourced provider code.
    # shellcheck disable=SC2034
    ORCAROUTER_API_KEY="sk-orca-disabled-test"
    council_detect_providers
    if [[ "$(jq -r '.orcarouter' <<<"$COUNCIL_PROVIDER_STATUS_JSON")" == "missing" ]]; then
        test_pass
    else
        test_fail "Council seated OrcaRouter despite enabled=false"
    fi
    PROVIDERS_CONFIG_FILE="$old_providers_config_file"
    unset ORCAROUTER_API_KEY

    test_case "OrcaRouter setup keeps the API key out of terminal output"
    config_display="$PROJECT_ROOT/scripts/lib/config-display.sh"
    if grep -Eq -- 'read -r -s -p .*OrcaRouter API key' "$config_display" &&
        grep -Ec -- 'export "ORCAROUTER_API_KEY=[$][{]orcarouter_key[}]"' \
            "$config_display" >/dev/null &&
        grep -Eq -- 'persist_provider_secret .*ORCAROUTER_API_KEY' "$config_display" &&
        ! grep -Eq -- 'keys_to_add=.*ORCAROUTER_API_KEY' "$config_display"; then
        test_pass
    else
        test_fail "OrcaRouter setup still exposes or prints the raw API key"
    fi

    # shellcheck source=scripts/lib/config-display.sh
    source "$config_display"
    test_case "OrcaRouter secret persistence is private, atomic, and silent"
    secret_env="$TEST_TMP_DIR/provider-secrets.env"
    secret_output="$TEST_TMP_DIR/provider-secrets.out"
    printf '%s\n' \
        'KEEP_ME=yes' \
        'export ORCAROUTER_API_KEY=older-exported-value' \
        'ORCAROUTER_API_KEY=old-value' \
        >"$secret_env"
    chmod 644 "$secret_env"
    umask_before=$(umask)
    set +e
    OCTOPUS_SECRET_ENV_FILE="$secret_env" \
        persist_provider_secret "ORCAROUTER_API_KEY" "sk-orca-replacement" \
        >"$secret_output" 2>&1
    persist_rc=$?
    set -e
    umask_after=$(umask)
    umask "$umask_before"
    if stat -f '%Lp' "$secret_env" >/dev/null 2>&1; then
        secret_mode=$(stat -f '%Lp' "$secret_env")
    else
        secret_mode=$(stat -c '%a' "$secret_env")
    fi
    secret_count=$(grep -Ec -- '^[[:space:]]*(export[[:space:]]+)?ORCAROUTER_API_KEY=' "$secret_env")
    if [[ "$persist_rc" -eq 0 && ! -s "$secret_output" &&
        "$umask_before" == "$umask_after" && "$secret_mode" == "600" &&
        "$secret_count" -eq 1 ]] &&
        grep -Fxq -- 'KEEP_ME=yes' "$secret_env" &&
        grep -Fxq -- 'ORCAROUTER_API_KEY=sk-orca-replacement' "$secret_env"; then
        test_pass
    else
        test_fail "secret persistence changed umask, permissions, content, or terminal output"
    fi

    test_case "OrcaRouter smoke selection and status require an API key"
    smoke_file="$PROJECT_ROOT/scripts/lib/smoke.sh"
    smoke_guard_count=$(grep -Ec -- 'PROVIDER_ORCAROUTER_ENABLED.*true.*PROVIDER_ORCAROUTER_API_KEY_SET.*true' "$smoke_file")
    if [[ "$smoke_guard_count" -ge 3 ]]; then
        test_pass
    else
        test_fail "only $smoke_guard_count OrcaRouter smoke paths require both flags"
    fi

    test_case "Council uses the shared OrcaRouter availability gate"
    if grep -A8 -E '^[[:space:]]*orcarouter\)' "$PROJECT_ROOT/scripts/lib/council.sh" |
        grep -Ec -- 'octo_api_key_provider_is_available "orcarouter" "ORCAROUTER_API_KEY"' >/dev/null; then
        test_pass
    else
        test_fail "Council bypasses the shared enabled-plus-key gate"
    fi

    test_summary
}

group_perplexity_agent_api() {
    # perplexity_execute talks to the Perplexity Agent API (POST /v1/agent).
    # These tests stub curl, so they never reach the network and need no key.

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"

    test_suite "Perplexity Agent API request and response handling"

    WORK_DIR="$TEST_TMP_DIR/perplexity-agent-api"
    trap 'exit 130' INT
    trap 'exit 143' TERM
    mkdir -p "$WORK_DIR"
    REAL_JQ="$(command -v jq)"
    mkdir -p "$WORK_DIR/bin"
    cat >"$WORK_DIR/bin/jq" <<'BASH'
#!/usr/bin/env bash
printf '%s\0' "$@" >> "$PPX_TEST_JQ_ARGV"
exec "$PPX_TEST_REAL_JQ" "$@"
BASH
    chmod +x "$WORK_DIR/bin/jq"

    # Runs perplexity_execute in a clean subshell with curl replaced by a stub that
    # records the URL and the -d payload, then prints the fixture file as the body.
    # Usage: run_ppx <model> <fixture-file> [output-file]
    # Records the request, stdout, logs, quota marker, and exit status in WORK_DIR.
    run_ppx() {
        local model="$1" fixture="$2" output_file="${3:-}"
        rm -f "$WORK_DIR"/{url.txt,payload.json,out.txt,rc.txt,curl-called,log.txt,quota-dead,jq-argv}
        (
            export PERPLEXITY_API_KEY="test-key-not-real"
            export PPX_TEST_REAL_JQ="$REAL_JQ" PPX_TEST_JQ_ARGV="$WORK_DIR/jq-argv"
            export PATH="$WORK_DIR/bin:$PATH"
            # Read by the sourced provider code.
            # shellcheck disable=SC2034
            VERBOSE=false
            log() { printf '%s %s\n' "$1" "$2" >>"$WORK_DIR/log.txt"; }
            octo_quota_mark_dead() { printf '%s' "$1" >"$WORK_DIR/quota-dead"; }
            source "$PROJECT_ROOT/scripts/lib/utils.sh" >/dev/null 2>&1
            source "$PROJECT_ROOT/scripts/lib/perplexity.sh" >/dev/null 2>&1
            curl() {
                : >"$WORK_DIR/curl-called"
                local prev=""
                for arg in "$@"; do
                    case "$prev" in
                    -d|--data-binary)
                        if [[ "$arg" == @* ]]; then
                            cat "${arg#@}" >"$WORK_DIR/payload.json"
                        else
                            printf '%s' "$arg" >"$WORK_DIR/payload.json"
                        fi
                        ;;
                    -X) : ;;
                    esac
                    case "$arg" in https://*) printf '%s' "$arg" >"$WORK_DIR/url.txt" ;; esac
                    prev="$arg"
                done
                cat "$fixture"
            }
            local rc=0
            perplexity_execute "$model" "What changed in AI agents this week?" "$output_file" >"$WORK_DIR/out.txt" 2>/dev/null || rc=$?
            echo "$rc" >"$WORK_DIR/rc.txt"
        ) </dev/null
    }

    cat >"$WORK_DIR/reply-annotated.json" <<'JSON'
{"id":"resp_1","object":"response","status":"completed","error":null,
 "output":[
  {"type":"search_results","queries":["ai agents"],"results":[
    {"id":1,"url":"https://example.com/search-a","title":"A","snippet":"a"},
    {"id":2,"url":"https://example.com/search-b","title":"B","snippet":"b"}]},
  {"type":"message","role":"assistant","status":"completed","content":[
    {"type":"output_text","text":"B supports this claim.[2] A supports the next claim.[1]","annotations":[
      {"type":"url_citation","url":"https://example.com/search-b","title":"B","start_index":22,"end_index":25},
      {"type":"url_citation","url":"https://example.com/search-a","title":"A","start_index":52,"end_index":55}]}]}],
 "usage":{"input_tokens":120,"output_tokens":9,"cost":{"total_cost":0.00141,"currency":"USD"}}}
JSON

    cat >"$WORK_DIR/reply-search-only.json" <<'JSON'
{"status":"completed","error":null,
 "output":[
  {"type":"search_results","queries":["q"],"results":[
    {"id":1,"url":"https://example.com/search-a"},
    {"id":2,"url":"https://example.com/search-b"},
    {"id":3,"url":"https://example.com/search-a"}]},
  {"type":"message","role":"assistant","content":[{"type":"output_text","text":"A.[3] B.[2] A again.[1]","annotations":[]}]}]}
JSON

    cat >"$WORK_DIR/reply-error.json" <<'JSON'
{"error":{"message":"Invalid API key","type":"authentication_error","code":"401"}}
JSON

    cat >"$WORK_DIR/reply-legacy-chat.json" <<'JSON'
{"choices":[{"message":{"role":"assistant","content":"legacy shape"}}],"citations":["https://example.com/legacy"]}
JSON

    test_posts_to_agent_endpoint() {
        test_case "requests go to POST https://api.perplexity.ai/v1/agent"
        run_ppx sonar-pro "$WORK_DIR/reply-annotated.json"
        assert_equals "https://api.perplexity.ai/v1/agent" "$(cat "$WORK_DIR/url.txt" 2>/dev/null)" "request URL" && test_pass
    }

    test_sonar_pro_maps_to_fast_preset() {
        test_case "sonar-pro is sent as effort fast with input, instructions and max_output_tokens"
        run_ppx sonar-pro "$WORK_DIR/reply-annotated.json"
        local summary
        summary=$(jq -c '{effort, preset, model, has_input: (.input|type), has_instr: (.instructions|type), mot: .max_output_tokens, messages, max_tokens, tools}' "$WORK_DIR/payload.json" 2>/dev/null)
        assert_equals '{"effort":"fast","preset":null,"model":null,"has_input":"string","has_instr":"string","mot":4096,"messages":null,"max_tokens":null,"tools":null}' "$summary" "payload fields" && test_pass
    }

    test_legacy_ids_follow_migration_guide() {
        test_case "sonar, sonar-reasoning-pro and sonar-deep-research map to fast, low and high"
        local got=""
        for m in sonar sonar-reasoning-pro sonar-deep-research; do
            run_ppx "$m" "$WORK_DIR/reply-annotated.json"
            got+="$m=$(jq -r .effort "$WORK_DIR/payload.json" 2>/dev/null) "
        done
        assert_equals "sonar=fast sonar-reasoning-pro=low sonar-deep-research=high " "$got" "preset mapping" && test_pass
    }

    test_explicit_model_adds_web_search_tool() {
        test_case "a provider/model id is sent as model plus the web_search tool"
        run_ppx perplexity/sonar "$WORK_DIR/reply-annotated.json"
        local summary
        summary=$(jq -c '{model, effort, tools}' "$WORK_DIR/payload.json" 2>/dev/null)
        assert_equals '{"model":"perplexity/sonar","effort":null,"tools":[{"type":"web_search"}]}' "$summary" "payload fields" && test_pass
    }

    test_prompt_is_json_escaped() {
        test_case "a prompt with quotes and newlines still produces valid JSON"
        rm -f "$WORK_DIR/payload.json"
        (
            export PERPLEXITY_API_KEY="test-key-not-real"
            # Read by the sourced provider code.
            # shellcheck disable=SC2034
            VERBOSE=false
            log() { :; }
            source "$PROJECT_ROOT/scripts/lib/utils.sh" >/dev/null 2>&1
            source "$PROJECT_ROOT/scripts/lib/perplexity.sh" >/dev/null 2>&1
            curl() {
                local p=""
                for a in "$@"; do
                    if [[ "$p" == "-d" || "$p" == "--data-binary" ]]; then
                        if [[ "$a" == @* ]]; then
                            cat "${a#@}" >"$WORK_DIR/payload.json"
                        else
                            printf '%s' "$a" >"$WORK_DIR/payload.json"
                        fi
                    fi
                    p="$a"
                done
                cat "$WORK_DIR/reply-annotated.json"
            }
            perplexity_execute fast $'He said "hi"\nthen left' >/dev/null 2>&1 || true
        ) </dev/null
        assert_equals $'He said "hi"\nthen left' "$(jq -r .input "$WORK_DIR/payload.json" 2>/dev/null)" "round-tripped input" && test_pass
    }

    test_reads_text_and_cited_sources() {
        test_case "answer text comes from output[].content[] and sources from url_citation annotations"
        run_ppx sonar-pro "$WORK_DIR/reply-annotated.json"
        local out
        out=$(cat "$WORK_DIR/out.txt")
        assert_equals "0" "$(cat "$WORK_DIR/rc.txt")" "exit status" &&
            assert_contains "$out" "B supports this claim.[2] A supports the next claim.[1]" "answer text" &&
            assert_contains "$out" "[1] https://example.com/search-a" "A keeps its result ID" &&
            assert_contains "$out" "[2] https://example.com/search-b" "B keeps its result ID" &&
            assert_not_contains "$out" "[1] https://example.com/search-b" "B is not renumbered" && test_pass
    }

    test_falls_back_to_search_results() {
        test_case "with no annotations, sources retain result IDs even when URLs repeat"
        run_ppx fast "$WORK_DIR/reply-search-only.json"
        local out
        out=$(cat "$WORK_DIR/out.txt")
        assert_contains "$out" "A.[3] B.[2] A again.[1]" "answer markers preserved" &&
            assert_contains "$out" "[1] https://example.com/search-a" "first source" &&
            assert_contains "$out" "[2] https://example.com/search-b" "second source" &&
            assert_contains "$out" "[3] https://example.com/search-a" "same URL keeps its other result ID" && test_pass
    }

    test_error_body_fails() {
        test_case "an Agent API error body returns non-zero"
        run_ppx sonar-pro "$WORK_DIR/reply-error.json"
        assert_not_equals "0" "$(cat "$WORK_DIR/rc.txt")" "exit status" && test_pass
    }

    test_legacy_chat_shape_is_not_success() {
        test_case "a Sonar-shaped reply is not mistaken for an Agent API answer"
        run_ppx sonar-pro "$WORK_DIR/reply-legacy-chat.json"
        assert_not_equals "0" "$(cat "$WORK_DIR/rc.txt")" "exit status" && test_pass
    }

    test_unknown_model_refused_before_request() {
        test_case "a model with no Agent API mapping is refused without an HTTP call"
        run_ppx 'sonar"; rm -rf /' "$WORK_DIR/reply-annotated.json"
        assert_not_equals "0" "$(cat "$WORK_DIR/rc.txt")" "exit status" || return 0
        if [[ -e "$WORK_DIR/curl-called" ]]; then
            test_fail "curl was called for an unmapped model"
        else
            test_pass
        fi
    }

    test_quota_probe_uses_agent_endpoint() {
        test_case "the quota probe posts to /v1/agent with tools disabled"
        rm -f "$WORK_DIR"/probe-{url,method,payload,rc}.txt
        (
            export PERPLEXITY_API_KEY="test-key-not-real"
            source "$PROJECT_ROOT/scripts/lib/quota-watcher.sh"
            octo_quota_is_dead() { return 1; }
            octo_quota_mark_dead() { return 99; }
            curl() {
                local prev="" arg
                for arg in "$@"; do
                    case "$prev" in
                    -X) printf '%s' "$arg" >"$WORK_DIR/probe-method.txt" ;;
                    -d) printf '%s' "$arg" >"$WORK_DIR/probe-payload.txt" ;;
                    esac
                    case "$arg" in
                    https://*) printf '%s' "$arg" >"$WORK_DIR/probe-url.txt" ;;
                    esac
                    prev="$arg"
                done
                printf '200'
            }
            set +e
            octo_provider_probe perplexity
            printf '%s' "$?" >"$WORK_DIR/probe-rc.txt"
        )
        assert_equals "0" "$(cat "$WORK_DIR/probe-rc.txt")" "probe exit" || return 0
        assert_equals "https://api.perplexity.ai/v1/agent" "$(cat "$WORK_DIR/probe-url.txt")" "probe URL" || return 0
        assert_equals "POST" "$(cat "$WORK_DIR/probe-method.txt")" "probe method" || return 0
        assert_equals '{"effort":"fast","input":"hi","max_output_tokens":1,"max_tool_calls":0}' \
            "$(jq -c . "$WORK_DIR/probe-payload.txt")" "probe payload" || return 0
        test_pass
    }

    test_presets_keep_their_tools() {
        test_case "bare presets retain the configured preset and its provider-managed tools"
        local preset
        for preset in fast low medium high xhigh; do
            run_ppx "$preset" "$WORK_DIR/reply-annotated.json"
            assert_equals "$preset" "$(jq -r .effort "$WORK_DIR/payload.json")" "preset mapping" || return 0
            assert_equals "null" "$(jq -c .tools "$WORK_DIR/payload.json")" "preset tools are inherited" || return 0
        done
        test_pass
    }

    test_rejects_unfinished_and_invalid_responses_before_write() {
        local variant
        for variant in failed incomplete cancelled in_progress queued failed-error completed-error missing-status malformed missing-output empty-output nonarray-output nonstring-text empty-text; do
            test_case "$variant response cannot overwrite a saved result"
            case "$variant" in
            failed | incomplete | cancelled | in_progress | queued)
                jq --arg status "$variant" '.status = $status' "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-invalid.json"
                ;;
            failed-error) jq '.status = "failed" | .error = {message: "Generation stopped", type: "server_error"}' "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-invalid.json" ;;
            completed-error) jq '.error = {message: "Generation stopped", type: "server_error"}' "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-invalid.json" ;;
            missing-status) jq 'del(.status)' "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-invalid.json" ;;
            malformed) printf '{"status":"completed",' >"$WORK_DIR/reply-invalid.json" ;;
            missing-output) jq 'del(.output)' "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-invalid.json" ;;
            empty-output) jq '.output = []' "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-invalid.json" ;;
            nonarray-output) jq '.output = {message: "bad shape"}' "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-invalid.json" ;;
            nonstring-text) jq '.output[1].content[0].text = 42' "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-invalid.json" ;;
            empty-text) jq '.output[1].content[0].text = ""' "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-invalid.json" ;;
            esac
            printf 'saved sentinel\n' >"$WORK_DIR/saved.txt"
            run_ppx fast "$WORK_DIR/reply-invalid.json" "$WORK_DIR/saved.txt"
            assert_not_equals "0" "$(cat "$WORK_DIR/rc.txt")" "exit status" &&
                assert_equals "saved sentinel" "$(cat "$WORK_DIR/saved.txt")" "saved output survives" && test_pass
        done
    }

    test_completed_response_saves_output() {
        test_case "a completed response with null error writes its typed text"
        printf 'saved sentinel\n' >"$WORK_DIR/saved.txt"
        run_ppx fast "$WORK_DIR/reply-annotated.json" "$WORK_DIR/saved.txt"
        assert_equals "0" "$(cat "$WORK_DIR/rc.txt")" "exit status" &&
            assert_contains "$(cat "$WORK_DIR/saved.txt")" "B supports this claim.[2]" "answer saved" &&
            assert_contains "$(cat "$WORK_DIR/saved.txt")" "**Sources:**" "sources saved" && test_pass
    }

    test_partial_quota_failure_marks_provider_dead() {
        test_case "partial text cannot hide a terminal quota error"
        jq -c '.status = "failed" | .error = {message: "No quota left", type: "insufficient_quota", code: 401}' "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-quota.json"
        printf 'saved sentinel\n' >"$WORK_DIR/saved.txt"
        run_ppx fast "$WORK_DIR/reply-quota.json" "$WORK_DIR/saved.txt"
        assert_not_equals "0" "$(cat "$WORK_DIR/rc.txt")" "exit status" &&
            assert_equals "saved sentinel" "$(cat "$WORK_DIR/saved.txt")" "saved output survives" &&
            assert_equals "perplexity" "$(cat "$WORK_DIR/quota-dead" 2>/dev/null)" "provider marked dead" &&
            assert_contains "$(cat "$WORK_DIR/log.txt")" "TerminalQuotaError" "quota error logged" && test_pass
    }

    test_source_typed_and_noncontiguous_ids() {
        test_case "source-typed markers keep noncontiguous search-result IDs"
        jq '.output[0].results[0].id = 4 | .output[0].results[1].id = 9 | .output[1].content[0].text = "B.[web:9] A.[web:4]"' "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-typed.json"
        run_ppx high "$WORK_DIR/reply-typed.json"
        local out
        out=$(cat "$WORK_DIR/out.txt")
        assert_contains "$out" "B.[web:9] A.[web:4]" "answer markers preserved" &&
            assert_contains "$out" "[web:4] https://example.com/search-a" "A source label" &&
            assert_contains "$out" "[web:9] https://example.com/search-b" "B source label" &&
            assert_not_contains "$out" "[1]" "no invented consecutive ID" && test_pass
    }

    test_annotation_urls_without_result_ids_are_unnumbered() {
        local variant
        for variant in absent invalid; do
            test_case "annotation URLs with $variant result IDs stay unnumbered"
            if [[ "$variant" == absent ]]; then
                jq 'del(.output[0])' "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-urls.json"
            else
                jq '.output[0].results[0].id = "source_a" | .output[0].results[1].id = null' "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-urls.json"
            fi
            run_ppx fast "$WORK_DIR/reply-urls.json"
            local out
            out=$(cat "$WORK_DIR/out.txt")
            assert_contains "$out" "**Sources:**" "Sources header" &&
                assert_contains "$out" "- https://example.com/search-a" "A URL" &&
                assert_contains "$out" "- https://example.com/search-b" "B URL" &&
                assert_not_contains "$out" "[1] https://" "no invented numbered source" && test_pass
        done
    }

    test_answer_text_stays_off_jq_argv() {
        test_case "generated answer text reaches jq through stdin rather than process arguments"
        jq '.output[1].content[0].text = "INERT_PRIVATE_ANSWER_MARKER.[2]"' "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-private.json"
        run_ppx fast "$WORK_DIR/reply-private.json"
        assert_equals "0" "$(cat "$WORK_DIR/rc.txt")" "exit status" || return 0
        assert_contains "$(cat "$WORK_DIR/out.txt")" "INERT_PRIVATE_ANSWER_MARKER.[2]" "answer consumed" || return 0
        if [[ ! -s "$WORK_DIR/jq-argv" ]]; then
            test_fail "the executable jq wrapper did not record any arguments"
        elif grep -Fq 'INERT_PRIVATE_ANSWER_MARKER' "$WORK_DIR/jq-argv"; then
            test_fail "generated answer text appeared in jq process arguments"
        else
            test_pass
        fi
    }

    test_large_completed_answer_keeps_sources() {
        test_case "a completed answer above the platform argument limit retains Sources"
        local answer_bytes
        if [[ "$(uname -s)" == Darwin ]]; then
            answer_bytes=$(($(getconf ARG_MAX) + 8192))
        else
            answer_bytes=$((32 * $(getconf PAGESIZE) + 8192))
        fi
        jq ".output[1].content[0].text = ((\"x\" * $answer_bytes) + \".[web:2]\")" "$WORK_DIR/reply-annotated.json" >"$WORK_DIR/reply-large.json"
        run_ppx high "$WORK_DIR/reply-large.json" "$WORK_DIR/saved-large.txt"
        assert_equals "0" "$(cat "$WORK_DIR/rc.txt")" "exit status" || return 0
        if [[ "$(wc -c <"$WORK_DIR/saved-large.txt")" -le "$answer_bytes" ]]; then
            test_fail "the large completed answer was truncated"
        elif ! grep -Fq '**Sources:**' "$WORK_DIR/saved-large.txt" ||
            ! grep -Fqx '[web:2] https://example.com/search-b' "$WORK_DIR/saved-large.txt"; then
            test_fail "the large answer lost its Sources footer or source ID"
        else
            test_pass
        fi
    }

    test_posts_to_agent_endpoint || true
    test_sonar_pro_maps_to_fast_preset || true
    test_legacy_ids_follow_migration_guide || true
    test_explicit_model_adds_web_search_tool || true
    test_prompt_is_json_escaped || true
    test_presets_keep_their_tools || true
    test_rejects_unfinished_and_invalid_responses_before_write || true
    test_completed_response_saves_output || true
    test_partial_quota_failure_marks_provider_dead || true
    test_source_typed_and_noncontiguous_ids || true
    test_annotation_urls_without_result_ids_are_unnumbered || true
    test_answer_text_stays_off_jq_argv || true
    test_large_completed_answer_keeps_sources || true
    test_reads_text_and_cited_sources || true
    test_falls_back_to_search_results || true
    test_error_body_fails || true
    test_legacy_chat_shape_is_not_success || true
    test_unknown_model_refused_before_request || true
    test_quota_probe_uses_agent_endpoint || true

    rm -rf "$WORK_DIR"
    test_summary || true
}

run_provider_suite "$@" -- \
    group_grok_provider \
    group_orcarouter_provider \
    group_perplexity_agent_api
