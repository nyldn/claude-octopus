#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"

# Shared lifecycle for the consolidated provider suites. Other entry points
# source these functions without running the registry tests below.
prepare_group() {
    local suite_var
    while IFS= read -r suite_var; do
        case "$suite_var" in
        OCTOPUS_* | SUPPORTS_* | CLAUDE_* | CODEX_* | AGY_* | OPENCODE_* | OPENAI_* | \
            API_ROUTE_* | LITELLM_* | UBERLLM_* | TRUSTEDROUTER_* | OLLAMA_* | XDG_* | \
            *_API_KEY | *_TOKEN | *_API_URL | *_BASE_URL | *_ENDPOINT | *_SESSION | *_SESSION_ID | \
            *_API_KEY_ENV | AWS_* | PYTHONPATH | PYTHONHOME | BASH_ENV | ENV | PLUGIN_DIR | _BARE_OPT)
            unset "$suite_var"
            ;;
        esac
    done < <(compgen -e)
    unset CDPATH
    export TMPDIR="$1/tmp" TEST_TMP_DIR="$1/test" HOME="$1/home"
    export OCTOPUS_SKIP_PROVIDER_PROBES=true PYTHONDONTWRITEBYTECODE=1
    mkdir -p -- "$TMPDIR" "$TEST_TMP_DIR" "$HOME"
}

terminate_group() {
    python3 -I - "$@" <<'PY'
import errno
import os
from pathlib import Path
import signal
import struct
import subprocess
import sys
import time

tag = os.fsencode("OCTO_GROUP_TAG=" + sys.argv[1])
roots = {int(pid) for pid in sys.argv[2:]}
linux = sys.platform.startswith("linux")
known = {}

if not linux:
    import ctypes

    # Cache the sysctl handle and argument buffer for all scans on macOS.
    sysctl = ctypes.CDLL(None, use_errno=True).sysctl
    argmax = ctypes.c_int()
    size = ctypes.c_size_t(ctypes.sizeof(argmax))
    mib = (ctypes.c_int * 2)(1, 8)  # CTL_KERN, KERN_ARGMAX
    if sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0):
        raise OSError(ctypes.get_errno(), "KERN_ARGMAX")
    buffer = ctypes.create_string_buffer(argmax.value)


def has_tag(pid):
    if linux:
        try:
            return tag in Path(f"/proc/{pid}/environ").read_bytes().split(b"\0")
        except OSError:
            return False

    mib = (ctypes.c_int * 3)(1, 49, pid)  # CTL_KERN, KERN_PROCARGS2
    size = ctypes.c_size_t(len(buffer))
    if sysctl(mib, 3, buffer, ctypes.byref(size), None, 0):
        return False
    raw = buffer.raw[:size.value]
    argc = int.from_bytes(raw[:4], sys.byteorder)
    rest = raw[4:]
    start = rest.find(b"\0") + 1  # skip executable path
    if not start:
        return False
    aligned = start + (-start) % struct.calcsize("P")
    if not rest[start:aligned].strip(b"\0"):
        start = aligned
    for field in rest[start:].split(b"\0")[argc:]:
        if not field:
            break
        if field == tag:
            return True
    return False


def linux_stat(pid):
    try:
        # The command name can itself contain spaces or parentheses.
        fields = Path(f"/proc/{pid}/stat").read_bytes().rsplit(b")", 1)[1].split()
        return int(fields[1]), fields[0].decode(), fields[19]
    except (OSError, IndexError):
        return None


def snapshot():
    if linux:
        result = {}
        for name in os.listdir("/proc"):
            if name.isdecimal():
                pid = int(name)
                stat = linux_stat(pid)
                if stat is not None:
                    result[pid] = stat
        return result

    rows = subprocess.check_output(
        ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "stat=", "-o", "lstart="],
        text=True,
    )
    result = {}
    for row in rows.splitlines():
        fields = row.split(maxsplit=3)
        if len(fields) == 4 and fields[0].isdecimal():
            pid, ppid, state, started = fields
            result[int(pid)] = (int(ppid), state, started)
    return result


def owned_processes():
    live = {
        pid: stat for pid, stat in snapshot().items()
        if pid not in (1, os.getpid()) and not stat[1].startswith(("Z", "X"))
    }
    owned = {
        pid for pid, (_, _, started) in live.items()
        if pid in roots or known.get(pid) == started or has_tag(pid)
    }
    while True:
        descendants = {pid for pid, (ppid, _, _) in live.items() if ppid in owned}
        if descendants <= owned:
            break
        owned.update(descendants)
    known.update((pid, live[pid][2]) for pid in owned)
    return {pid: live[pid] for pid in owned}


def send(pid, sig):
    pidfd = None
    try:
        if linux and hasattr(os, "pidfd_open") and hasattr(signal, "pidfd_send_signal"):
            try:
                pidfd = os.pidfd_open(pid)
            except OSError as exc:
                if exc.errno != errno.ENOSYS:
                    raise
        if linux:
            current = linux_stat(pid)
            if current is None or current[2] != known.get(pid):
                return
        if pidfd is None:
            os.kill(pid, sig)
        else:
            signal.pidfd_send_signal(pidfd, sig)
    except ProcessLookupError:
        pass
    finally:
        if pidfd is not None:
            os.close(pidfd)


def root_running(pid):
    try:
        state = subprocess.check_output(["/bin/ps", "-p", str(pid), "-o", "stat="], text=True)
        return bool(state.strip()) and not state.lstrip().startswith(("Z", "X"))
    except (OSError, subprocess.CalledProcessError):
        try:
            os.kill(pid, 0)
            return True
        except ProcessLookupError:
            return False


if roots:
    term_roots = roots.copy()
    try:
        live = owned_processes()
    except (OSError, subprocess.CalledProcessError):
        live = {}
    # Take the tree snapshot before signaling a parent that may immediately exit.
    for pid in sorted(live.keys() - roots):
        send(pid, signal.SIGTERM)
    for pid in roots:
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    roots.clear()  # Track surviving workers by identity, not by a reusable PID.
    deadline = time.monotonic() + 0.8
    while time.monotonic() < deadline:
        try:
            active = bool(owned_processes()) or any(root_running(pid) for pid in term_roots)
        except (OSError, subprocess.CalledProcessError):
            active = any(root_running(pid) for pid in term_roots | known.keys())
        if not active:
            break
        time.sleep(0.02)

# Freezing the tree before killing it prevents a running worker from forking
# between the last snapshot and SIGKILL. Rescan for reparented tagged children.
deadline = time.monotonic() + 5
while True:
    live = owned_processes()
    if not live:
        break
    if time.monotonic() >= deadline:
        for pid in live:
            send(pid, signal.SIGKILL)
        raise SystemExit(f"provider suite workers survived teardown: {sorted(live)}")
    running = [pid for pid, (_, state, _) in live.items() if state[0] not in "Tt"]
    for pid in running or live:
        send(pid, signal.SIGSTOP if running else signal.SIGKILL)
    time.sleep(0.01)
PY
}

_provider_remove_dir() {
    local dir="${1:-}" pass=0
    [[ -n "$dir" && -d "$dir" ]] || return 0
    if rm -rf -- "$dir" 2>/dev/null; then
        return 0
    fi
    while [[ -d "$dir" && "$pass" -lt 8 ]]; do
        chmod u+rwx -- "$dir" 2>/dev/null || :
        find "$dir" -type d -exec chmod u+rwx {} + 2>/dev/null || :
        if rm -rf -- "$dir" 2>/dev/null; then
            return 0
        fi
        pass=$((pass + 1))
    done
    [[ ! -d "$dir" ]]
}

stop_group() {
    local suite_stop_status=0
    if [[ -n "$group_tag" ]]; then
        if [[ -n "$group_pid" ]]; then
            terminate_group "$group_tag" "$group_pid" || suite_stop_status=$?
            kill -KILL "$group_pid" 2>/dev/null || :
            wait "$group_pid" 2>/dev/null || :
        else
            terminate_group "$group_tag" || suite_stop_status=$?
        fi
    fi
    group_pid=
    if [[ "$suite_stop_status" -eq 0 ]]; then
        group_tag=
    fi
    return "$suite_stop_status"
}

cleanup_suite() {
    local exit_rc=$?
    local cleanup_sig="" suite_cleanup_status=0
    trap 'cleanup_sig=INT; trap "" INT TERM HUP' INT
    trap 'cleanup_sig=TERM; trap "" INT TERM HUP' TERM
    trap 'cleanup_sig=HUP; trap "" INT TERM HUP' HUP
    stop_group || suite_cleanup_status=$?
    if [[ -n "${suite_tmp:-}" ]]; then
        _provider_remove_dir "$suite_tmp" || suite_cleanup_status=1
    fi
    if [[ -n "$cleanup_sig" ]]; then
        trap - EXIT "$cleanup_sig"
        kill -s "$cleanup_sig" "$$"
    fi
    if [[ "$suite_cleanup_status" -ne 0 && "$exit_rc" -eq 0 ]]; then
        trap - EXIT
        exit 1
    fi
    return "$suite_cleanup_status"
}

interrupt_suite() {
    trap '' INT TERM HUP
    local sig="$1"
    if [[ -z "$group_pid" ]]; then
        group_pid="$(jobs -p 2>/dev/null | head -n 1 || true)"
    fi
    stop_group || printf 'warning: group teardown failed during %s\n' "$sig" >&2
    if [[ -n "${suite_tmp:-}" ]]; then
        _provider_remove_dir "$suite_tmp" || printf 'warning: temp cleanup failed during %s\n' "$sig" >&2
    fi
    trap - EXIT "$sig"
    kill -s "$sig" "$$"
}

run_group() {
    local suite_group="$1" group_status=0 suite_stop_status=0
    group_tag="$$.${suite_group}.${RANDOM}.$(date +%s)"
    set +e
    (
        # Start a new Bash so the tag is present in the worker's initial
        # environment, including in children that fork but never exec.
        export OCTO_GROUP_TAG="$group_tag"
        unset BASH_ENV
        exec "$BASH" "$suite_entry" --provider-suite-worker "$suite_group" "$suite_tmp/$suite_group"
    ) &
    group_pid=$!
    wait "$group_pid" || group_status=$?
    group_pid=
    stop_group || suite_stop_status=$?
    set -e
    if [[ "$group_status" -eq 130 ]]; then
        interrupt_suite INT
    fi
    if [[ "$group_status" -ne 0 || "$suite_stop_status" -ne 0 ]]; then
        printf 'Provider test group %s failed (status=%s, cleanup=%s)\n' \
            "$suite_group" "$group_status" "$suite_stop_status" >&2
        suite_status=1
    fi
}

run_provider_suite() {
    local suite_group
    if [[ ${1:-} == --provider-suite-worker && -n ${OCTO_GROUP_TAG:-} ]]; then
        local suite_worker="$2" suite_scratch="$3"
        shift 4 # worker option, group, scratch root, separator
        for suite_group in "$@"; do
            if [[ "$suite_group" == "$suite_worker" ]]; then
                prepare_group "$suite_scratch"
                set +uo pipefail
                set +e
                "$suite_group"
                return
            fi
        done
        return 2
    fi
    [[ ${1:-} == -- ]] || return 2
    shift

    local orig_pwd suite_entry="$0" suite_status=0
    local suite_tmp_base candidate_tmp suite_tmp='' group_pid='' group_tag=''
    orig_pwd="$(pwd -P)"
    case "$suite_entry" in
        /*) ;;
        *) suite_entry="${orig_pwd%/}/$suite_entry" ;;
    esac
    trap 'cleanup_suite' EXIT
    trap 'interrupt_suite INT' INT
    trap 'interrupt_suite TERM' TERM
    trap 'interrupt_suite HUP' HUP

    suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
    case "$suite_tmp_base" in
        /*) ;;
        *) suite_tmp_base="${orig_pwd%/}/$suite_tmp_base" ;;
    esac
    mkdir -p -- "$suite_tmp_base" || exit 1
    suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
    candidate_tmp="${suite_tmp_base%/}/octo-suite.$$.${RANDOM}.${RANDOM}"
    if [[ -e "$candidate_tmp" || -L "$candidate_tmp" ]]; then
        printf 'ERROR: refusing to reuse existing suite temp path: %s\n' "$candidate_tmp" >&2
        exit 1
    fi
    suite_tmp="$candidate_tmp"
    if ! mkdir -- "$candidate_tmp"; then
        suite_tmp=''
        exit 1
    fi
    for suite_group in "$@"; do
        run_group "$suite_group"
        # A retained tag means the EXIT trap still needs to retry teardown.
        [[ -z "$group_tag" ]] || break
    done
    # Locals stay in scope while the EXIT trap tears down the suite.
    exit "$suite_status"
}

if [[ "$0" != "${BASH_SOURCE[0]}" ]]; then
    return
fi

group_provider_registry() {
    set -euo pipefail
    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"

    test_suite "Canonical provider registry"

    test_case "commandcode is a canonical provider"
    if [[ "$(octo_provider_canonical commandcode-research)" == "commandcode" ]]; then test_pass; else test_fail "commandcode alias not canonicalized"; fi

    test_case "commandcode exposes CLI and organization metadata"
    if [[ "$(octo_provider_command commandcode)" == "command-code" ]] && [[ "$(octo_provider_org commandcode)" == "commandcode" ]]; then test_pass; else test_fail "commandcode metadata missing"; fi

    test_case "Provider Registry 2.0 exposes every runtime metadata accessor"
    runtime_accessors="octo_provider_auth_mode octo_provider_health_handler octo_provider_detect_handler octo_provider_model_env octo_provider_default_model_resolver octo_provider_context_tokens octo_provider_cost_class octo_provider_sandbox_class octo_provider_independence_org"
    missing_accessor=""
    for accessor in $runtime_accessors; do
        if ! declare -f "$accessor" >/dev/null 2>&1; then
            missing_accessor="$accessor"
            break
        fi
    done
    if [[ -z "$missing_accessor" ]]; then test_pass; else test_fail "missing runtime accessor: $missing_accessor"; fi

    test_case "commandcode runtime contract is explicit and stable"
    if declare -f octo_provider_runtime_field >/dev/null 2>&1 &&
        [[ "$(octo_provider_auth_mode command-code-probe)" == "api-key-or-cli-session" ]] &&
        [[ "$(octo_provider_health_handler commandcode)" == "check_provider_health" ]] &&
        [[ "$(octo_provider_detect_handler commandcode)" == "detect_providers" ]] &&
        [[ "$(octo_provider_model_env commandcode)" == "OCTOPUS_COMMANDCODE_MODEL" ]] &&
        [[ "$(octo_provider_default_model_resolver commandcode)" == "resolve_octopus_model" ]] &&
        [[ "$(octo_provider_context_tokens commandcode)" == "12000" ]] &&
        [[ "$(octo_provider_cost_class commandcode)" == "variable" ]] &&
        [[ "$(octo_provider_sandbox_class commandcode)" == "provider-managed" ]] &&
        [[ "$(octo_provider_independence_org commandcode)" == "commandcode" ]]; then
        test_pass
    else
        test_fail "commandcode runtime contract missing or drifted"
    fi

    test_case "commandcode declares all core capabilities"
    failed=false
    for cap in model-config council health detect dispatch env; do
        if ! octo_provider_has_capability commandcode "$cap"; then
            test_fail "missing capability $cap"
            failed=true
            break
        fi
    done
    [[ "$failed" == true ]] || test_pass

    test_case "registry remains Bash 3.2 compatible"
    if grep -qE 'declare[[:space:]]+-A|\$\{[^}]*,,[^}]*\}' "$PROJECT_ROOT/scripts/lib/provider-registry.sh"; then test_fail "non-portable construct found"; else test_pass; fi

    test_case "model-config provider list derives from registry"
    source "$PROJECT_ROOT/scripts/lib/provider-routing.sh"
    if [[ " $OCTO_MODEL_CONFIG_PROVIDERS " == *" commandcode "* ]] && [[ "$OCTO_MODEL_CONFIG_PROVIDERS" == "$(octo_provider_ids model-config)" ]]; then test_pass; else test_fail "model config list drift"; fi

    test_case "registry context defaults and provider overrides drive dispatch"
    default_context=$(env -u OCTOPUS_CONTEXT_BUDGET -u OCTOPUS_COMMANDCODE_CONTEXT_BUDGET \
        bash -c 'source "$1/scripts/lib/dispatch.sh"; get_provider_context_limit commandcode-review' _ "$PROJECT_ROOT")
    override_context=$(env -u OCTOPUS_CONTEXT_BUDGET "OCTOPUS_COMMANDCODE_CONTEXT_BUDGET=54321" \
        bash -c 'source "$1/scripts/lib/dispatch.sh"; get_provider_context_limit commandcode-review' _ "$PROJECT_ROOT")
    sdk_context=$(env -u OCTOPUS_CONTEXT_BUDGET -u OCTOPUS_CLAUDE_SDK_CONTEXT_BUDGET \
        bash -c 'source "$1/scripts/lib/dispatch.sh"; get_provider_context_limit claude-sdk-review' _ "$PROJECT_ROOT")
    if [[ "$default_context" == "10464" && "$override_context" == "52785" && "$sdk_context" == "998464" ]]; then
        test_pass
    else
        test_fail "unexpected context routing: default=$default_context override=$override_context sdk=$sdk_context"
    fi

    test_case "smoke source order preserves Claude context override"
    source_order_context=$(env -u OCTOPUS_CONTEXT_BUDGET "OCTOPUS_CLAUDE_CONTEXT_BUDGET=200000" \
        bash -c '
        source "$1/scripts/lib/dispatch.sh"
        source "$1/scripts/lib/smoke.sh"
        get_provider_context_limit claude-opus
    ' _ "$PROJECT_ROOT")
    if [[ "$source_order_context" == "198464" ]]; then
        test_pass
    else
        test_fail "smoke source order changed Claude context override: $source_order_context"
    fi

    test_case "registry cost classes preserve dynamic authentication billing"
    bundled_costs=$(env -u OPENAI_API_KEY -u COMMAND_CODE_API_KEY -u QWEN_API_KEY -u OPENAI_BASE_URL bash -c '
    source "$1/scripts/lib/provider-routing.sh"
    for provider in codex commandcode claude ollama qwen; do
        if is_api_based_provider "$provider"; then printf "%s:metered " "$provider"; else printf "%s:included " "$provider"; fi
    done
' _ "$PROJECT_ROOT")
    metered_costs=$(env "OPENAI_API_KEY=test" "COMMAND_CODE_API_KEY=test" "QWEN_API_KEY=test" bash -c '
    source "$1/scripts/lib/provider-routing.sh"
    for provider in codex commandcode openrouter qwen; do
        if is_api_based_provider "$provider"; then printf "%s:metered " "$provider"; else printf "%s:included " "$provider"; fi
    done
' _ "$PROJECT_ROOT")
    oauth_qwen_cost=$(env -u QWEN_API_KEY -u OPENAI_API_KEY -u OPENAI_BASE_URL bash -c '
    source "$1/scripts/lib/provider-routing.sh"
    qwen_auth_method() { printf "%s\n" oauth; }
    if is_api_based_provider qwen; then printf "%s" metered; else printf "%s" included; fi
' _ "$PROJECT_ROOT")
    if [[ "$bundled_costs" == "codex:included commandcode:included claude:included ollama:included qwen:metered " ]] &&
        [[ "$metered_costs" == "codex:metered commandcode:metered openrouter:metered qwen:metered " ]] &&
        [[ "$oauth_qwen_cost" == "included" ]]; then
        test_pass
    else
        test_fail "unexpected cost classification: bundled='$bundled_costs' metered='$metered_costs' oauth-qwen='$oauth_qwen_cost'"
    fi

    test_case "Council support derives from registry while default policy is preserved"
    source "$PROJECT_ROOT/scripts/lib/council.sh"
    if [[ "$COUNCIL_DEFAULT_PROVIDERS" == "claude,codex,agy,qwen,opencode,openrouter,openai-compatible,openai-tools" ]] && council_validate_provider_list commandcode; then
        test_pass
    else
        test_fail "Council provider support or default policy drift"
    fi

    test_case "Council default provider policy is configurable"
    overridden=$(env "OCTOPUS_COUNCIL_DEFAULT_PROVIDERS=commandcode,claude" \
        bash -c 'source "$1/scripts/lib/council.sh"; printf "%s" "$COUNCIL_DEFAULT_PROVIDERS"' _ "$PROJECT_ROOT")
    if [[ "$overridden" == "commandcode,claude" ]]; then test_pass; else test_fail "Council default override ignored: $overridden"; fi

    test_case "Council command and organization use registry"
    if [[ "$(council_provider_command commandcode)" == "command-code" ]] && [[ "$(council_provider_org commandcode)" == "commandcode" ]]; then test_pass; else test_fail "Council metadata drift"; fi

    test_summary
}

group_provider_registry_contracts() {
    set -euo pipefail
    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"

    test_suite "Provider registry consumer contracts"

    test_case "health capability matches implemented health cases"
    expected="codex commandcode claude claude-sdk anthropic-api agy perplexity opencode openrouter orcarouter atlascloud cheaperinference api-route litellm uberllm trustedrouter cursor-agent grok qwen ollama copilot vibe kimi"
    actual="$(octo_provider_ids health)"
    if [[ "$actual" == "$expected" ]]; then test_pass; else test_fail "health set drift: $actual"; fi

    test_case "Council capability preserves current providers and adds commandcode"
    expected="codex commandcode claude agy opencode openrouter orcarouter openai-compatible openai-tools cursor-agent qwen"
    actual="$(octo_provider_ids council)"
    if [[ "$actual" == "$expected" ]]; then test_pass; else test_fail "Council set drift: $actual"; fi

    test_case "model-config capability unifies both former allowlists"
    failed=false
    for provider in codex commandcode claude claude-sdk anthropic-api agy perplexity opencode openrouter orcarouter atlascloud cheaperinference api-route litellm uberllm trustedrouter openai-compatible openai-tools openai-compatible-agent cursor-agent grok qwen ollama copilot vibe kimi; do
        if ! octo_provider_has_capability "$provider" model-config; then
            test_fail "model-config missing $provider"
            failed=true
            break
        fi
    done
    [[ "$failed" == true ]] || test_pass

    test_case "every health provider has an explicit check_provider_health case"
    body=$(sed -n '/^check_provider_health() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/providers.sh")
    failed=false
    for provider in $(octo_provider_ids health); do
        case "$provider" in agy) pattern='agy|antigravity)' ;; *) pattern="${provider})" ;; esac
        if ! grep -Fq "$pattern" <<<"$body"; then
            test_fail "health capability lacks implementation: $provider"
            failed=true
            break
        fi
    done
    [[ "$failed" == true ]] || test_pass

    test_case "commandcode is exposed by provider detection"
    if grep -q 'octo_provider_allowed commandcode' "$PROJECT_ROOT/scripts/lib/providers.sh" && grep -q 'result=.*commandcode:' "$PROJECT_ROOT/scripts/lib/providers.sh"; then test_pass; else test_fail "commandcode detection missing"; fi

    test_case "public help reflects configurable Council default policy"
    if grep -q 'octo_council_default_providers' "$PROJECT_ROOT/scripts/lib/usage-help.sh" && grep -q 'OCTOPUS_COUNCIL_DEFAULT_PROVIDERS' "$PROJECT_ROOT/scripts/lib/provider-policy.sh" && grep -q 'COMMAND_CODE_API_KEY' "$PROJECT_ROOT/scripts/lib/usage-help.sh"; then
        test_pass
    else
        test_fail "Council help does not use shared configurable policy or expose Command Code auth"
    fi

    test_case "preflight exposes and caches authenticated and unauthenticated commandcode states"
    preflight_fixture="$TEST_TMP_DIR/preflight-commandcode"
    mkdir -p "$preflight_fixture"
    commandcode_cache="$preflight_fixture/.provider-cache"
    (
        # Read by the sourced provider code.
        # shellcheck disable=SC2034
        WORKSPACE_DIR="$preflight_fixture"
        check_claude_version() {
            printf '%s\n' 'CLAUDE_CODE_VERSION=2.1.219' 'CLAUDE_CODE_STATUS=ok' 'CLAUDE_CODE_MINIMUM=2.1.14'
        }
        source "$PROJECT_ROOT/scripts/lib/preflight.sh"
        octo_provider_readiness_all() {
            printf '%s\n' '{"provider":"commandcode","status":"degraded","reason_code":"auth-missing","check_kind":"static","checked_at":"now","duration_ms":0,"remediation":"set key"}'
        }
        cmd_detect_providers >/dev/null
    )
    if grep -q '^COMMANDCODE_STATUS=unauthenticated$' "$commandcode_cache" &&
        grep -q '^COMMANDCODE_AUTH=none$' "$commandcode_cache" &&
        ! grep -q '_preflight_commandcode_auth_mode' "$PROJECT_ROOT/scripts/lib/preflight.sh"; then
        test_pass
    else
        test_fail "preflight commandcode auth contract missing"
    fi

    test_case "every detect-capable provider has a detection path"
    detect_body=$(sed -n '/^detect_providers() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/providers.sh")
    failed=false
    for provider in $(octo_provider_ids detect); do
        if ! grep -Fq "octo_provider_allowed $provider" <<<"$detect_body" && ! grep -Fq "${provider}:" <<<"$detect_body"; then
            test_fail "detect capability lacks implementation: $provider"
            failed=true
            break
        fi
    done
    [[ "$failed" == true ]] || test_pass

    test_case "every dispatch-capable provider is represented by dispatch or helper routing"
    failed=false
    for provider in $(octo_provider_ids dispatch); do
        if ! grep -Rqi --exclude=provider-registry.sh "$provider" \
            "$PROJECT_ROOT/scripts/lib/dispatch.sh" \
            "$PROJECT_ROOT/scripts/lib/provider-routing.sh" \
            "$PROJECT_ROOT/scripts/helpers"; then
            test_fail "dispatch capability lacks implementation: $provider"
            failed=true
            break
        fi
    done
    [[ "$failed" == true ]] || test_pass

    test_case "environment builder has a safe generic fallback"
    env_body=$(sed -n '/^_octo_build_provider_env_impl() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/provider-routing.sh")
    if grep -q 'Other providers: strip foreign provider credentials by default' <<<"$env_body" &&
       grep -A8 'Other providers: strip foreign provider credentials by default' <<<"$env_body" | grep -q '_octo_unset_foreign_provider_creds' &&
       grep -A8 'Other providers: strip foreign provider credentials by default' <<<"$env_body" | grep -q 'return 0'; then
        test_pass
    else
        test_fail "generic provider environment fallback missing"
    fi

    test_case "detect capability matches the complete implemented detection inventory"
    expected="codex commandcode claude claude-sdk anthropic-api agy perplexity opencode openrouter orcarouter atlascloud cheaperinference api-route litellm uberllm trustedrouter openai-compatible cursor-agent grok qwen ollama copilot vibe kimi"
    actual="$(octo_provider_ids detect)"
    if [[ "$actual" == "$expected" ]]; then test_pass; else test_fail "detect set drift: $actual"; fi

    test_case "canonical provider inventory is explicit and complete"
    expected="codex commandcode claude claude-sdk anthropic-api agy perplexity opencode openrouter orcarouter atlascloud cheaperinference api-route litellm uberllm trustedrouter openai-compatible openai-tools openai-compatible-agent cursor-agent grok qwen ollama copilot vibe kimi"
    actual="$(octo_provider_ids)"
    if [[ "$actual" == "$expected" ]]; then test_pass; else test_fail "canonical provider inventory drift: $actual"; fi

    test_case "cross-vendor model gateways are explicit registry metadata"
    expected="commandcode opencode openrouter orcarouter atlascloud cheaperinference api-route litellm uberllm trustedrouter openai-compatible openai-tools openai-compatible-agent cursor-agent ollama copilot"
    actual="$(octo_provider_ids model-gateway)"
    if [[ "$actual" == "$expected" ]]; then test_pass; else test_fail "model gateway inventory drift: $actual"; fi

    test_case "dynamic automatic model catalogs are explicit registry metadata"
    expected="commandcode agy opencode openrouter orcarouter atlascloud cheaperinference api-route litellm uberllm trustedrouter openai-compatible openai-tools openai-compatible-agent cursor-agent grok qwen ollama vibe kimi"
    actual="$(octo_provider_ids custom-model-auto)"
    if [[ "$actual" != "$expected" ]]; then
        test_fail "custom automatic model inventory drift: $actual"
    elif octo_provider_has_capability codex custom-model-auto ||
        octo_provider_has_capability claude custom-model-auto; then
        test_fail "curated Codex or Claude catalog became fail-open for unknown models"
    else
        test_pass
    fi

    test_case "registry self-validation enforces baseline and documented omissions"
    if octo_provider_validate_contracts; then test_pass; else test_fail "registry governance contract failed"; fi

    test_case "Command Code detection requires authentication"
    stub_dir=$(mktemp -d)
    printf '#!/usr/bin/env bash\n[[ "$1" == status && "$2" == --json ]] && exit "${COMMAND_CODE_STATUS_RC:-1}"\nexit 1\n' >"$stub_dir/command-code"
    chmod +x "$stub_dir/command-code"
    set +e
    unauth=$(env -u COMMAND_CODE_API_KEY "HOME=$stub_dir" "PATH=$stub_dir:$PATH" "OCTO_ALLOWED_PROVIDERS=commandcode" "COMMAND_CODE_STATUS_RC=1" bash -c 'log(){ :; }; source "'$PROJECT_ROOT'/scripts/lib/providers.sh"; detect_providers')
    unauth_rc=$?
    auth=$(env -u COMMAND_CODE_API_KEY "HOME=$stub_dir" "PATH=$stub_dir:$PATH" "OCTO_ALLOWED_PROVIDERS=commandcode" "COMMAND_CODE_STATUS_RC=0" bash -c 'log(){ :; }; source "'$PROJECT_ROOT'/scripts/lib/providers.sh"; detect_providers')
    auth_rc=$?
    api=$(env "HOME=$stub_dir" "PATH=$stub_dir:$PATH" "OCTO_ALLOWED_PROVIDERS=commandcode" "COMMAND_CODE_API_KEY=test" bash -c 'log(){ :; }; source "'$PROJECT_ROOT'/scripts/lib/providers.sh"; detect_providers')
    api_rc=$?
    set -e
    rm -rf "$stub_dir"
    if [[ "$unauth_rc" -ne 0 && "$unauth" != *"commandcode:"* && "$auth_rc" -eq 0 && "$auth" == *"commandcode:cli"* && "$api_rc" -eq 0 && "$api" == *"commandcode:api-key"* ]]; then test_pass; else test_fail "unexpected auth detection: unauth_rc=$unauth_rc unauth=$unauth auth_rc=$auth_rc auth=$auth api_rc=$api_rc api=$api"; fi

    test_summary
}

group_provider_registry_governance() {
    set -euo pipefail
    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-policy.sh"

    test_suite "Provider registry governance contracts"

    BASE_ROWS="$(octo_provider_registry_rows)"
    BASE_LIMITATIONS="$(octo_provider_limitations_rows)"

    restore_registry() {
        octo_provider_registry_rows() { printf '%s\n' "$BASE_ROWS"; }
        octo_provider_limitations_rows() { printf '%s\n' "$BASE_LIMITATIONS"; }
    }

    test_case "all registered providers satisfy the universal baseline"
    if octo_provider_validate_contracts; then test_pass; else test_fail "baseline contract validation failed"; fi

    test_case "removing a baseline capability fails validation"
    MUTATED_ROWS="$(printf '%s\n' "$BASE_ROWS" | sed 's/vibe||vibe|mistral|model-config,health,detect,dispatch,env/vibe||vibe|mistral|model-config,health,detect,dispatch/')"
    octo_provider_registry_rows() { printf '%s\n' "$MUTATED_ROWS"; }
    if octo_provider_validate_contracts >/dev/null 2>&1; then test_fail "missing env baseline was accepted"; else test_pass; fi
    restore_registry

    test_case "every omitted optional capability needs an explicit limitation"
    MUTATED_LIMITATIONS="$(printf '%s\n' "$BASE_LIMITATIONS" | grep -v '^vibe|council|')"
    octo_provider_limitations_rows() { printf '%s\n' "$MUTATED_LIMITATIONS"; }
    if octo_provider_validate_contracts >/dev/null 2>&1; then test_fail "undocumented Council omission was accepted"; else test_pass; fi
    restore_registry

    test_case "a limitation cannot contradict a declared capability"
    MUTATED_LIMITATIONS="${BASE_LIMITATIONS}
codex|council|contradictory-test-limitation"
    octo_provider_limitations_rows() { printf '%s\n' "$MUTATED_LIMITATIONS"; }
    if octo_provider_validate_contracts >/dev/null 2>&1; then test_fail "contradictory limitation was accepted"; else test_pass; fi
    restore_registry

    test_case "limitations cannot reference unknown providers"
    MUTATED_LIMITATIONS="${BASE_LIMITATIONS}
unknown-provider|council|invalid-provider"
    octo_provider_limitations_rows() { printf '%s\n' "$MUTATED_LIMITATIONS"; }
    if octo_provider_validate_contracts >/dev/null 2>&1; then test_fail "unknown limitation provider was accepted"; else test_pass; fi
    restore_registry

    test_case "Council policy rejects unknown providers"
    if OCTOPUS_COUNCIL_DEFAULT_PROVIDERS="claude,unknown-provider" octo_council_default_providers >/dev/null 2>&1; then
        test_fail "unknown Council provider was accepted"
    else
        test_pass
    fi

    test_case "Council policy rejects providers without Council capability and reports reason"
    set +e
    policy_error=$(OCTOPUS_COUNCIL_DEFAULT_PROVIDERS="claude-sdk" octo_council_default_providers 2>&1)
    policy_rc=$?
    set -e
    if [[ "$policy_rc" -eq 2 && "$policy_error" == *"sdk-agent-runtime-is-not-a-supported-council-seat"* ]]; then
        test_pass
    else
        test_fail "unsupported Council provider was not rejected with its limitation: rc=$policy_rc error=$policy_error"
    fi

    test_case "policy rejects canonical duplicates introduced through aliases"
    if OCTOPUS_COUNCIL_DEFAULT_PROVIDERS="commandcode,command-code" octo_council_default_providers >/dev/null 2>&1; then
        test_fail "duplicate canonical provider was accepted"
    else
        test_pass
    fi

    test_case "policy rejects empty entries"
    if OCTOPUS_COUNCIL_DEFAULT_PROVIDERS="claude,,codex" octo_council_default_providers >/dev/null 2>&1; then
        test_fail "empty provider entry was accepted"
    else
        test_pass
    fi

    test_case "Smoke routing policy rejects unknown providers"
    if OCTOPUS_SMOKE_ROUTING_PROVIDERS="codex unknown-provider" octo_smoke_routing_providers >/dev/null 2>&1; then
        test_fail "unknown smoke provider was accepted"
    else
        test_pass
    fi

    test_case "Council command fails early when its configured default policy is invalid"
    set +e
    command_output=$(OCTOPUS_COUNCIL_DEFAULT_PROVIDERS="claude-sdk" bash -c '
  source "'$PROJECT_ROOT'/scripts/lib/council.sh"
  council_validate_provider_list auto
' 2>&1)
    command_rc=$?
    set -e
    if [[ "$command_rc" -eq 2 && "$command_output" == *"invalid OCTOPUS_COUNCIL_DEFAULT_PROVIDERS policy"* ]]; then
        test_pass
    else
        test_fail "Council did not fail early for invalid policy: rc=$command_rc output=$command_output"
    fi

    test_summary
}

group_provider_registry_parity() {
    set -euo pipefail
    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"
    source "$PROJECT_ROOT/scripts/lib/provider-allowlist.sh"
    source "$PROJECT_ROOT/scripts/lib/council.sh"

    test_suite "Provider registry parity and collision safety"

    all_ids=$(octo_provider_ids)

    test_case "every canonical provider round-trips exactly"
    for id in $all_ids; do
        [[ "$(octo_provider_canonical "$id")" == "$id" ]] || {
            test_fail "$id canonicalized incorrectly"
            exit 1
        }
    done
    test_pass

    test_case "every alias resolves to its declared provider without collisions"
    while IFS='|' read -r id aliases _; do
        old_ifs="$IFS"
        IFS=','
        for alias in $aliases; do
            IFS="$old_ifs"
            [[ -n "$alias" ]] || {
                IFS=','
                continue
            }
            probe="$alias"
            case "$alias" in *'*') probe="${alias%\*}probe" ;; esac
            actual=$(octo_provider_canonical "$probe" || true)
            [[ "$actual" == "$id" ]] || {
                test_fail "alias $probe expected $id, got $actual"
                exit 1
            }
            IFS=','
        done
        IFS="$old_ifs"
    done <<EOF
$(octo_provider_registry_rows)
EOF
    test_pass

    test_case "registry exports configured provider identity for every executor alias"
    if declare -f octo_provider_identity_from_agent_type >/dev/null 2>&1 &&
        [[ "$(octo_provider_identity_from_agent_type codex-review)" == "codex" ]] &&
        [[ "$(octo_provider_identity_from_agent_type claude-sonnet)" == "anthropic" ]] &&
        [[ "$(octo_provider_identity_from_agent_type agy-research)" == "google" ]] &&
        [[ "$(octo_provider_identity_from_agent_type qwen-review)" == "qwen" ]] &&
        [[ "$(octo_provider_identity_from_agent_type not-registered)" == "unknown" ]]; then
        test_pass
    else
        test_fail "configured provider identity is not registry-owned or complete"
    fi

    test_case "all providers expose command organization and capabilities metadata"
    for id in $all_ids; do
        [[ -n "$(octo_provider_command "$id")" ]] || {
            test_fail "$id missing command"
            exit 1
        }
        [[ -n "$(octo_provider_org "$id")" ]] || {
            test_fail "$id missing organization"
            exit 1
        }
        [[ -n "$(octo_provider_field "$id" capabilities)" ]] || {
            test_fail "$id missing capabilities"
            exit 1
        }
    done
    test_pass

    test_case "runtime metadata inventory exactly matches canonical provider inventory"
    if declare -f octo_provider_runtime_ids >/dev/null 2>&1 &&
        [[ "$(octo_provider_runtime_ids | tr ' ' '\n' | LC_ALL=C sort)" == "$(printf '%s\n' "$all_ids" | tr ' ' '\n' | LC_ALL=C sort)" ]]; then
        test_pass
    else
        test_fail "runtime metadata inventory is missing or differs from canonical IDs"
    fi

    test_case "every provider has complete and valid runtime metadata"
    runtime_ok=true
    if ! declare -f octo_provider_runtime_field >/dev/null 2>&1; then
        runtime_ok=false
        test_fail "runtime metadata API is missing"
    else
        for id in $all_ids; do
            auth=$(octo_provider_auth_mode "$id" 2>/dev/null || true)
            health=$(octo_provider_health_handler "$id" 2>/dev/null || true)
            detect=$(octo_provider_detect_handler "$id" 2>/dev/null || true)
            model_env=$(octo_provider_model_env "$id" 2>/dev/null || true)
            resolver=$(octo_provider_default_model_resolver "$id" 2>/dev/null || true)
            context=$(octo_provider_context_tokens "$id" 2>/dev/null || true)
            cost=$(octo_provider_cost_class "$id" 2>/dev/null || true)
            sandbox=$(octo_provider_sandbox_class "$id" 2>/dev/null || true)
            independence=$(octo_provider_independence_org "$id" 2>/dev/null || true)
            case "$auth" in api-key | cli-session | api-key-or-cli-session | local-runtime | provider-config) ;; *)
                test_fail "$id has invalid auth mode '$auth'"
                runtime_ok=false
                break
                ;;
            esac
            case "$health" in check_provider_health | none) ;; *)
                test_fail "$id has invalid health handler '$health'"
                runtime_ok=false
                break
                ;;
            esac
            case "$detect" in detect_providers | none) ;; *)
                test_fail "$id has invalid detect handler '$detect'"
                runtime_ok=false
                break
                ;;
            esac
            [[ "$model_env" =~ ^[A-Z][A-Z0-9_]*$ ]] || {
                test_fail "$id has invalid model env '$model_env'"
                runtime_ok=false
                break
            }
            [[ "$resolver" == "resolve_octopus_model" ]] || {
                test_fail "$id has invalid model resolver '$resolver'"
                runtime_ok=false
                break
            }
            [[ "$context" =~ ^[0-9]+$ ]] && [[ "$context" -gt 0 ]] || {
                test_fail "$id has invalid context ceiling '$context'"
                runtime_ok=false
                break
            }
            case "$cost" in bundled | metered | local | variable) ;; *)
                test_fail "$id has invalid cost class '$cost'"
                runtime_ok=false
                break
                ;;
            esac
            case "$sandbox" in host-managed | plugin-isolated | provider-managed | local-runtime) ;; *)
                test_fail "$id has invalid sandbox class '$sandbox'"
                runtime_ok=false
                break
                ;;
            esac
            [[ -n "$independence" ]] || {
                test_fail "$id missing independence organization"
                runtime_ok=false
                break
            }
        done
    fi
    [[ "$runtime_ok" == true ]] && test_pass

    test_case "aliases share the canonical provider runtime contract"
    alias_runtime_ok=true
    if ! declare -f octo_provider_runtime_field >/dev/null 2>&1; then
        alias_runtime_ok=false
        test_fail "runtime metadata API is missing"
    else
        while IFS='|' read -r id aliases _; do
            old_ifs="$IFS"
            IFS=','
            for alias in $aliases; do
                IFS="$old_ifs"
                [[ -n "$alias" ]] || {
                    IFS=','
                    continue
                }
                probe="$alias"
                case "$alias" in *'*') probe="${alias%\*}probe" ;; esac
                if [[ "$(octo_provider_runtime_field "$probe" model_env)" != "$(octo_provider_runtime_field "$id" model_env)" ]] ||
                    [[ "$(octo_provider_runtime_field "$probe" independence_org)" != "$(octo_provider_runtime_field "$id" independence_org)" ]]; then
                    test_fail "alias $probe does not share $id runtime metadata"
                    alias_runtime_ok=false
                    break 2
                fi
                IFS=','
            done
            IFS="$old_ifs"
        done <<EOF
$(octo_provider_registry_rows)
EOF
    fi
    [[ "$alias_runtime_ok" == true ]] && test_pass

    test_case "shared context routing consumes registry metadata"
    if grep -A35 '^get_provider_context_limit() {' "$PROJECT_ROOT/scripts/lib/dispatch.sh" | grep -c 'octo_provider_context_tokens' >/dev/null; then
        test_pass
    else
        test_fail "dispatch context routing still owns a parallel provider list"
    fi

    test_case "sync health selection and model env resolution consume registry metadata"
    health_body=$(sed -n '/# v8.49.0: Pre-dispatch health check/,/run_contract_transition .*authenticated/p' "$PROJECT_ROOT/scripts/lib/agent-sync.sh")
    if grep -q 'octo_provider_health_handler' <<<"$health_body" &&
        ! grep -Eq 'codex\*\).*_provider_for_health|claude\*\).*_provider_for_health' <<<"$health_body" &&
        grep -q 'octo_provider_model_env' "$PROJECT_ROOT/scripts/lib/model-resolver.sh"; then
        test_pass
    else
        test_fail "shared dispatch/model consumers still own parallel provider identity metadata"
    fi

    test_case "dispatch identity cost policy and Council independence consume registry metadata"
    model_body=$(sed -n '/^get_agent_model() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/dispatch.sh")
    cost_body=$(sed -n '/^is_api_based_provider() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/provider-routing.sh")
    council_org_body=$(sed -n '/^council_provider_org() {/,/^}/p' "$PROJECT_ROOT/scripts/lib/council.sh")
    if grep -q 'octo_provider_canonical' <<<"$model_body" &&
        ! grep -Eq 'codex\*\).*provider=|claude\*\).*provider=' <<<"$model_body" &&
        grep -q 'octo_provider_cost_class' <<<"$cost_body" &&
        grep -q 'octo_provider_independence_org' <<<"$council_org_body"; then
        test_pass
    else
        test_fail "shared consumers still own provider identity, cost, or independence metadata"
    fi

    test_case "model-config consumers exactly match registry capability"
    source "$PROJECT_ROOT/scripts/lib/provider-routing.sh"
    expected=$(octo_provider_ids model-config)
    [[ "$OCTO_MODEL_CONFIG_PROVIDERS" == "$expected" ]] || {
        test_fail "provider-routing model list drift"
        exit 1
    }
    registry_home="$(mktemp -d)"
    original_home="$HOME"
    HOME="$registry_home"
    source "$PROJECT_ROOT/scripts/helpers/octo-model-config.sh"
    HOME="$original_home"
    rm -rf "$registry_home"
    [[ "$KNOWN_PROVIDERS" == "$expected" ]] || {
        test_fail "model-config helper list drift"
        exit 1
    }
    test_pass

    test_case "Council accepts every council-capable provider and rejects the rest"
    failed=false
    for id in $all_ids; do
        if octo_provider_has_capability "$id" council; then
            council_validate_provider_list "$id" >/dev/null 2>&1 || {
                test_fail "Council rejected $id"
                exit 1
            }
        else
            if council_validate_provider_list "$id" >/dev/null 2>&1; then
                test_fail "Council accepted unsupported $id"
                failed=true
                break
            fi
        fi
    done
    [[ "$failed" == true ]] || test_pass

    test_case "allowlist accepts every provider ID and declared alias"
    had_allowlist=false
    previous_allowlist=""
    failed=false
    if [[ ${OCTO_ALLOWED_PROVIDERS+x} ]]; then
        had_allowlist=true
        previous_allowlist="$OCTO_ALLOWED_PROVIDERS"
    fi
    for id in $all_ids; do
        OCTO_ALLOWED_PROVIDERS="$id"
        if ! octo_provider_allowed "$id"; then
            test_fail "allowlist rejected $id"
            failed=true
            break
        fi
    done
    if [[ "$failed" == false ]]; then
        while IFS='|' read -r id aliases _; do
            old_ifs="$IFS"
            IFS=','
            for alias in $aliases; do
                IFS="$old_ifs"
                [[ -n "$alias" ]] || {
                    IFS=','
                    continue
                }
                probe="$alias"
                case "$alias" in *'*') probe="${alias%\*}probe" ;; esac
                OCTO_ALLOWED_PROVIDERS="$probe"
                if ! octo_provider_allowed "$id"; then
                    test_fail "allowlist alias $probe rejected canonical $id"
                    failed=true
                    break 2
                fi
                IFS=','
            done
            IFS="$old_ifs"
        done <<EOF
$(octo_provider_registry_rows)
EOF
    fi
    if [[ "$had_allowlist" == true ]]; then OCTO_ALLOWED_PROVIDERS="$previous_allowlist"; else unset OCTO_ALLOWED_PROVIDERS; fi
    [[ "$failed" == true ]] || test_pass

    test_case "compound provider IDs are not truncated by router or bridge"
    if grep -q 'split("-")\[0\]' "$PROJECT_ROOT/scripts/provider-router.sh" "$PROJECT_ROOT/scripts/agent-teams-bridge.sh" ||
        grep -q '\${candidate%%-\*}' "$PROJECT_ROOT/scripts/provider-router.sh"; then
        test_fail "unsafe first-hyphen provider parsing remains"
    else
        test_pass
    fi

    test_case "Council default policy is configurable without changing registry support"
    defaults=$(bash -c 'source "$1/scripts/lib/council.sh"; printf "%s" "$COUNCIL_DEFAULT_PROVIDERS"' _ "$PROJECT_ROOT")
    override=$(env "OCTOPUS_COUNCIL_DEFAULT_PROVIDERS=commandcode,claude" bash -c 'source "$1/scripts/lib/council.sh"; printf "%s" "$COUNCIL_DEFAULT_PROVIDERS"' _ "$PROJECT_ROOT")
    if [[ "$defaults" == "claude,codex,agy,qwen,opencode,openrouter,openai-compatible,openai-tools" && "$override" == "commandcode,claude" ]]; then
        test_pass
    else
        test_fail "Council default/override mismatch"
    fi

    test_case "shared provider policy removes duplicated ordered defaults"
    source "$PROJECT_ROOT/scripts/lib/provider-policy.sh"
    if grep -q 'octo_council_default_providers' "$PROJECT_ROOT/scripts/lib/council.sh" &&
        grep -q 'octo_council_default_providers' "$PROJECT_ROOT/scripts/lib/usage-help.sh" &&
        grep -q 'octo_smoke_routing_providers' "$PROJECT_ROOT/scripts/lib/smoke.sh"; then
        for id in $(printf '%s' "$OCTOPUS_COUNCIL_DEFAULT_PROVIDERS_DEFAULT" | tr ',' ' ') $OCTOPUS_SMOKE_ROUTING_PROVIDERS_DEFAULT; do
            octo_provider_valid "$id" || {
                test_fail "policy references unknown provider $id"
                exit 1
            }
        done
        test_pass
    else
        test_fail "provider policy still duplicated or hardcoded"
    fi

    test_summary
}

group_provider_contract_audit() {
    set -euo pipefail

    PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

    source "$SCRIPT_DIR/../helpers/test-framework.sh"
    test_suite "Provider contract audit"

    AUDIT="$PROJECT_ROOT/scripts/helpers/audit-provider-contracts.sh"

    test_audit_script_syntax() {
        test_case "audit-provider-contracts.sh has valid syntax"
        if bash -n "$AUDIT"; then
            test_pass
        else test_fail "syntax check failed"; fi
    }

    test_audit_passes_current_tree() {
        test_case "provider contract audit passes current tree"
        local output
        if output="$(bash "$AUDIT" 2>&1)"; then
            if grep -q 'SUMMARY .*fail=0' <<< "$output"; then
                test_pass
            else test_fail "missing fail=0 summary: $output"; fi
        else
            test_fail "$output"
        fi
    }

    test_audit_guards_qwen_free_tier_guidance() {
        test_case "audit guards against stale qwen free-tier setup guidance"
        if grep -q 'Qwen:.*free tier' "$AUDIT"; then
            test_pass
        else test_fail "audit does not check stale qwen guidance"; fi
    }

    test_audit_guards_event_stream_contract() {
        test_case "audit guards provider.status event hook"
        if grep -q 'provider\\.status' "$AUDIT"; then
            test_pass
        else test_fail "audit does not check provider.status hook"; fi
    }

    test_audit_script_syntax
    test_audit_passes_current_tree
    test_audit_guards_qwen_free_tier_guidance
    test_audit_guards_event_stream_contract

    test_summary
}

run_provider_suite "$@" -- \
    group_provider_registry \
    group_provider_registry_contracts \
    group_provider_registry_governance \
    group_provider_registry_parity \
    group_provider_contract_audit
