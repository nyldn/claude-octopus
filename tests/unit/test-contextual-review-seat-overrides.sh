#!/usr/bin/env bash

set -euo pipefail

SUITE_FILE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/${BASH_SOURCE[0]##*/}"
SUITE_DIR="${SUITE_FILE%/*}"

_section_signal_tree() {
    local mode="$1" root="${2:-0}" skip_root="${3:-0}" tag="${4:-}"
    python3 -I - "$mode" "$root" "$skip_root" "$tag" "$$" <<'PY_TREE'
import ctypes
import os
import signal
import struct
import subprocess
import sys
import time

mode, root_s, skip_s, tag, self_s = sys.argv[1:6]
root = int(root_s) if root_s.isdigit() else 0
skip_root = skip_s == "1"
self_pid = int(self_s)
my_pgid = os.getpgrp()
entry = f"OCTO_C5_SECTION_TAG={tag}".encode() if tag else b""


def procargs2_env(buf):
    argc = int.from_bytes(buf[:4], sys.byteorder)
    rest = buf[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = rest[pos:].split(b"\0")
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


_DARWIN_LIBC = None
_DARWIN_ARGMAX = None


def darwin_env(pid):
    global _DARWIN_LIBC, _DARWIN_ARGMAX
    if _DARWIN_LIBC is None:
        _DARWIN_LIBC = ctypes.CDLL(None, use_errno=True)
        size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
        argmax = ctypes.c_int(0)
        mib = (ctypes.c_int * 3)(1, 8, 0)
        if _DARWIN_LIBC.sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
            _DARWIN_ARGMAX = 0
        else:
            _DARWIN_ARGMAX = argmax.value
    if not _DARWIN_ARGMAX:
        return []
    buf = ctypes.create_string_buffer(_DARWIN_ARGMAX)
    size = ctypes.c_size_t(_DARWIN_ARGMAX)
    mib = (ctypes.c_int * 3)(1, 49, pid)
    if _DARWIN_LIBC.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    return procargs2_env(buf.raw[: size.value])


def has_tag(pid):
    if not entry:
        return False
    try:
        if sys.platform.startswith("linux"):
            with open(f"/proc/{pid}/environ", "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
    except OSError:
        return False


def scan_procs():
    procs = {}
    if sys.platform.startswith("linux"):
        try:
            names = os.listdir("/proc")
        except OSError:
            return procs
        for name in names:
            if not name.isdecimal():
                continue
            pid = int(name)
            try:
                with open(f"/proc/{pid}/stat", "rb") as handle:
                    fields = handle.read().rsplit(b")", 1)[1].split()
                if fields[0] == b"Z":
                    continue
                procs[pid] = (int(fields[1]), int(fields[2]))
            except (OSError, IndexError, ValueError):
                continue
        return procs
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "pgid=", "-o", "stat="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError):
        return procs
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 4 or not (parts[0].isdecimal() and parts[1].isdecimal() and parts[2].isdecimal()):
            continue
        if parts[3].startswith("Z"):
            continue
        procs[int(parts[0])] = (int(parts[1]), int(parts[2]))
    return procs


def scan_owned():
    procs = scan_procs()
    owned = {}
    if root > 1 and not skip_root and root != self_pid and root in procs:
        owned[root] = procs[root][1]
    elif root > 1 and not skip_root and root != self_pid and not procs:
        # ps/proc unavailable: still target the known worker PID directly.
        try:
            os.kill(root, 0)
            owned[root] = os.getpgid(root)
        except OSError:
            pass
    for pid, (ppid, pgid) in procs.items():
        if pid == self_pid or pid == os.getpid():
            continue
        if skip_root and pid == root:
            continue
        matched = False
        if root > 1:
            cur = pid
            seen = set()
            while cur > 1 and cur not in seen:
                if cur == root:
                    matched = True
                    break
                seen.add(cur)
                info = procs.get(cur)
                if info is None:
                    break
                cur = info[0]
        if not matched and has_tag(pid):
            matched = True
        if matched:
            owned[pid] = pgid
    return owned


if mode == "term":
    for pid, pgid in scan_owned().items():
        try:
            os.kill(pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGTERM)
            except (ProcessLookupError, PermissionError):
                pass
    sys.exit(0)

# mode == "kill": stop newly discovered descendants until quiescent, then SIGKILL and verify gone.
stopped = set()
groups = set()
for _ in range(30):
    found_new = False
    for pid, pgid in scan_owned().items():
        if pid not in stopped:
            found_new = True
            stopped.add(pid)
            try:
                os.kill(pid, signal.SIGSTOP)
            except (ProcessLookupError, PermissionError):
                pass
            if pid == pgid and pid != self_pid and pgid != my_pgid:
                groups.add(pgid)
                try:
                    os.killpg(pgid, signal.SIGSTOP)
                except (ProcessLookupError, PermissionError):
                    pass
    if not found_new:
        break
    time.sleep(0.005)

for pgid in groups:
    try:
        os.killpg(pgid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
for pid in stopped:
    try:
        os.kill(pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass

deadline = time.monotonic() + 2.0
while time.monotonic() < deadline:
    rem = scan_owned()
    if not rem:
        break
    for pid, pgid in rem.items():
        try:
            os.kill(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
    time.sleep(0.01)
PY_TREE
}

# Keep the framework counters in the supervisor. Each section starts a fresh
# Bash with its own fixtures and writes its results before its EXIT trap runs.
if [[ "${1:-}" != --section ]]; then
    temp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
    mkdir -p -- "$temp_base" || exit 1
    temp_base="$(CDPATH='' cd -P -- "$temp_base" && pwd -P)" || exit 1
    TEST_TMP_DIR="$(mktemp -d "$temp_base/octopus-merged.XXXXXXXX")"
    # shellcheck source=tests/helpers/test-framework.sh
    source "$SUITE_DIR/../helpers/test-framework.sh"

    section_bash="$BASH"
    if ! "$section_bash" -c : >/dev/null 2>&1; then
        section_bash="$(command -v bash)"
    fi

    section_pid=
    section_tag=
    stop_section() {
        local target="${section_pid:-}" tag="${section_tag:-}" tries=0 stat="" ps_rc=0
        if [[ -z "$target" && -z "$tag" ]]; then
            return 0
        fi
        if [[ -n "$target" ]]; then
            kill -TERM "$target" 2>/dev/null || :
            _section_signal_tree term "$target" 0 "$tag" || :
            while [[ "$tries" -lt 40 ]]; do
                ps_rc=0
                stat="$(ps -o stat= -p "$target" 2>/dev/null | tr -d '[:space:]')" || ps_rc=$?
                if [[ "$ps_rc" -ne 0 ]]; then
                    if ! kill -0 "$target" 2>/dev/null; then
                        break
                    fi
                elif [[ -z "$stat" || "$stat" == Z* ]]; then
                    break
                fi
                sleep 0.02
                tries=$((tries + 1))
            done
        fi
        _section_signal_tree kill "${target:-0}" 0 "$tag" || :
        if [[ -n "$target" ]]; then
            kill -KILL "$target" 2>/dev/null || :
            wait "$target" 2>/dev/null || :
        fi
        section_pid=
        section_tag=
    }

    cleanup_suite() {
        trap '' INT TERM HUP
        stop_section
        cleanup_test_environment
    }

    run_section() {
        local name="$1" section="$TEST_TMP_DIR/$1" status=0
        local total passed failed skipped kind detail
        mkdir -p "$section"/{home,tmp,workspace,data,fixtures/mock-bin}

        section_tag="$$.${name}.${RANDOM}.$(date +%s)"
        # Stay in the caller's process group so SIGKILL to the caller stops workers.
        OCTO_C5_SECTION_TAG="$section_tag" "$section_bash" "$SUITE_FILE" --section "$name" "$section" </dev/null &
        section_pid=$!
        wait "$section_pid" || status=$?
        section_pid=
        stop_section

        if [[ "$status" -ne 0 || ! -f "$section/results" ]]; then
            test_case "$name section completion"
            test_fail "Section exited before reporting results (status $status)"
            return
        fi

        {
            read -r total passed failed skipped
            TESTS_TOTAL=$((TESTS_TOTAL + total))
            TESTS_PASSED=$((TESTS_PASSED + passed))
            TESTS_FAILED=$((TESTS_FAILED + failed))
            TESTS_SKIPPED=$((TESTS_SKIPPED + skipped))
            while IFS= read -r -d '' kind && IFS= read -r -d '' detail; do
                case "$kind" in
                    failed) FAILED_TESTS+=("$detail") ;;
                    skipped) SKIPPED_TESTS+=("$detail") ;;
                esac
            done
        } < "$section/results"
    }

    trap cleanup_suite EXIT
    interrupt_suite() {
        local sig="$1"
        trap '' INT TERM HUP
        if [[ -z "${section_pid:-}" ]]; then
            section_pid="$(jobs -p 2>/dev/null | head -n 1 || true)"
        fi
        stop_section
        cleanup_test_environment
        trap - EXIT "$sig"
        kill -"$sig" $$
    }
    trap 'interrupt_suite INT' INT
    trap 'interrupt_suite TERM' TERM
    trap 'interrupt_suite HUP' HUP
    test_suite "Contextual review seat overrides"
    run_section contextual-review-seat-overrides
    run_section contextual-review-fleet-cli
    run_section reviewer-flip-legacy-values
    run_section review-security-native-first
    run_section review-context-profile
    run_section review-profile-batch

    test_summary
    exit
fi

_section_interrupt() {
    local sig="$1" sig_num=15
    trap '' INT TERM HUP
    case "$sig" in
        HUP) sig_num=1 ;;
        INT) sig_num=2 ;;
        TERM) sig_num=15 ;;
    esac
    _section_signal_tree kill "$$" 1 "${OCTO_C5_SECTION_TAG:-}" || :
    trap - EXIT INT TERM HUP
    kill -"$sig" "$$" 2>/dev/null || :
    exit $((128 + sig_num))
}
# INT is inert when launched in the background without job control; SIGINT
# teardown arrives via the supervisor's TERM signal.
trap '_section_interrupt INT' INT
trap '_section_interrupt TERM' TERM
trap '_section_interrupt HUP' HUP

SECTION_NAME="$2"
SECTION_DIR="$3"
shift 3
export HOME="$SECTION_DIR/home"
export TMPDIR="$SECTION_DIR/tmp"
export WORKSPACE_DIR="$SECTION_DIR/workspace"
export CLAUDE_PLUGIN_DATA="$SECTION_DIR/data"
export PYTHONDONTWRITEBYTECODE=1
TEST_TMP_DIR="$SECTION_DIR/fixtures"
# shellcheck source=tests/helpers/test-framework.sh
source "$SUITE_DIR/../helpers/test-framework.sh"

case "$SECTION_NAME" in
contextual-review-seat-overrides)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

export PLUGIN_DIR="$PROJECT_ROOT"
export HOME="$TEST_TMP_DIR/contextual-review-seat-overrides"
mkdir -p "$HOME/.claude-octopus/config"
source "$PROJECT_ROOT/scripts/lib/provider-registry.sh"
source "$PROJECT_ROOT/scripts/lib/agent-spec.sh"
source "$PROJECT_ROOT/scripts/lib/model-resolver.sh"
source "$PROJECT_ROOT/scripts/lib/review.sh"

log() { :; }
octo_provider_allowed() {
  case "$(octo_agent_spec_provider "$1")" in
    codex|claude|commandcode) return 0 ;;
    *) return 1 ;;
  esac
}
unset OCTOPUS_REVIEW_SINGLE_PROVIDER
export OCTOPUS_REVIEW_LOGIC_AGENT='openai:gpt-5.6-luna'
export OCTOPUS_REVIEW_SECURITY_AGENT='claude:claude-opus-5'
export OCTOPUS_REVIEW_ARCHITECTURE_AGENT='anthropic:claude-opus-5'
export OCTOPUS_REVIEW_CVE_AGENT='command-code:tencent/hy3-paid'
export OCTOPUS_REVIEW_DIVERSITY_AGENT='commandcode:qwen/qwen3.8-27b'
export OCTOPUS_REVIEW_VERIFIER_AGENT='codex:gpt-5.6-luna'
export OCTOPUS_REVIEW_DEBATER_AGENT='commandcode:qwen/qwen3.8-27b'
export OCTOPUS_REVIEW_SYNTHESIZER_AGENT='commandcode:thinkingmachines/inkling-small'

test_case "semantic seats canonicalize registered aliases to executable provider:model specs"
if [[ "$(review_agent_for_seat codex implementation-logic-reviewer)" == 'codex:gpt-5.6-luna' ]] && \
   [[ "$(review_agent_for_seat claude-sonnet implementation-security-reviewer)" == "$OCTOPUS_REVIEW_SECURITY_AGENT" ]] && \
   [[ "$(review_agent_for_seat claude-sonnet implementation-architecture-reviewer)" == 'claude:claude-opus-5' ]] && \
   [[ "$(review_agent_for_seat perplexity implementation-cve-reviewer)" == 'commandcode:tencent/hy3-paid' ]] && \
   [[ "$(review_agent_for_seat codex implementation-verifier)" == "$OCTOPUS_REVIEW_VERIFIER_AGENT" ]] && \
   [[ "$(review_agent_for_seat codex implementation-debater)" == "$OCTOPUS_REVIEW_DEBATER_AGENT" ]] && \
   [[ "$(review_agent_for_seat claude-sonnet implementation-synthesizer)" == "$OCTOPUS_REVIEW_SYNTHESIZER_AGENT" ]]; then
  test_pass
else
  test_fail "semantic seat override mismatch"
fi

test_case "blank whitespace and provider-only seat overrides fail closed"
malformed_ok=true
for malformed in '' '   ' 'claude' 'claude:' ' claude:claude-opus-5' 'claude:claude-opus-5 '; do
  OCTOPUS_REVIEW_SECURITY_AGENT="$malformed"
  rc=0
  review_agent_for_seat claude-sonnet implementation-security-reviewer >/dev/null 2>&1 || rc=$?
  [[ "$rc" -ne 0 ]] || malformed_ok=false
done
if [[ "$malformed_ok" == true ]]; then
  test_pass
else
  test_fail "a malformed contextual seat override was admitted"
fi
OCTOPUS_REVIEW_SECURITY_AGENT='claude:claude-opus-5'

test_case "every explicitly blank review seat override fails closed"
blank_overrides_ok=true
for role in \
  implementation-logic-reviewer \
  implementation-security-reviewer \
  implementation-architecture-reviewer \
  implementation-cve-reviewer \
  implementation-diversity-reviewer \
  implementation-verifier \
  implementation-debater \
  implementation-synthesizer; do
  env_name="$(review_seat_override_env_name "$role")"
  saved_value="${!env_name-}"
  printf -v "$env_name" '%s' ''
  export "${env_name?}"
  rc=0
  review_agent_for_seat codex "$role" >/dev/null 2>&1 || rc=$?
  [[ "$rc" -ne 0 ]] || blank_overrides_ok=false
  printf -v "$env_name" '%s' "$saved_value"
  export "${env_name?}"
done
if [[ "$blank_overrides_ok" == true ]]; then
  test_pass
else
  test_fail "an explicitly blank review seat override was treated as unset"
fi

test_case "Round 1 rejects an explicitly blank diversity override"
saved_diversity="$OCTOPUS_REVIEW_DIVERSITY_AGENT"
OCTOPUS_REVIEW_DIVERSITY_AGENT=''
blank_diversity_rc=0
review_fleet_with_override_seats 'codex:implementation-logic-reviewer:logic' >/dev/null 2>&1 || blank_diversity_rc=$?
OCTOPUS_REVIEW_DIVERSITY_AGENT="$saved_diversity"
if [[ "$blank_diversity_rc" -ne 0 ]]; then
  test_pass
else
  test_fail "blank diversity override was skipped instead of rejected"
fi

test_case "single-provider override keeps global precedence"
OCTOPUS_REVIEW_SINGLE_PROVIDER=codex
if [[ "$({
  review_single_provider_is_available() { [[ "$1" == codex ]]; }
  review_agent_for_seat claude-sonnet implementation-synthesizer
})" == 'codex' ]]; then
  test_pass
else
  test_fail "single-provider override did not take precedence"
fi
unset OCTOPUS_REVIEW_SINGLE_PROVIDER

test_case "disallowed seat override fails closed"
OCTOPUS_REVIEW_SECURITY_AGENT='agy:gemini-3.1-pro'
rc=0
review_agent_for_seat claude-sonnet implementation-security-reviewer >/dev/null 2>&1 || rc=$?
if [[ "$rc" -ne 0 ]]; then
  test_pass
else
  test_fail "disallowed seat override was accepted"
fi
OCTOPUS_REVIEW_SECURITY_AGENT='claude:claude-opus-5'

test_case "unknown seat providers fail closed when the allowlist is unset"
octo_provider_allowed() { return 0; }
OCTOPUS_REVIEW_SECURITY_AGENT='unknown-provider:some-model'
rc=0
review_agent_for_seat claude-sonnet implementation-security-reviewer >/dev/null 2>&1 || rc=$?
if [[ "$rc" -ne 0 ]]; then
  test_pass
else
  test_fail "unknown provider was admitted when the allowlist allowed all registered providers"
fi
octo_provider_allowed() {
  case "$(octo_agent_spec_provider "$1")" in
    codex|claude|commandcode) return 0 ;;
    *) return 1 ;;
  esac
}
OCTOPUS_REVIEW_SECURITY_AGENT='claude:claude-opus-5'

test_case "Round 1 override seats are emitted exactly once with configured providers"
# build_review_fleet obtains its configured fleet through command substitution,
# which strips the producer's trailing newline before override seats are added.
fleet=$'codex:implementation-logic-reviewer:correctness and logic bugs, edge cases, regressions\nclaude-sonnet:implementation-architecture-reviewer:architecture, integration, API contracts, breaking changes'
expanded="$(review_fleet_with_override_seats "$fleet")"
# shellcheck disable=SC2034
logic_provider="${OCTOPUS_REVIEW_LOGIC_AGENT%%:*}"
security_provider="${OCTOPUS_REVIEW_SECURITY_AGENT%%:*}"
# shellcheck disable=SC2034
cve_provider="${OCTOPUS_REVIEW_CVE_AGENT%%:*}"
diversity_provider="${OCTOPUS_REVIEW_DIVERSITY_AGENT%%:*}"
expanded_line_count="$(printf '%s\n' "$expanded" | sed '/^$/d' | wc -l | tr -d '[:space:]')"
if [[ "$expanded_line_count" -eq 5 ]] && \
   [[ "$(grep -cE '^[^:]+:implementation-logic-reviewer:' <<< "$expanded")" -eq 1 ]] && \
   [[ "$(grep -cE '^[^:]+:implementation-architecture-reviewer:' <<< "$expanded")" -eq 1 ]] && \
   [[ "$(grep -cE '^[^:]+:implementation-security-reviewer:' <<< "$expanded")" -eq 1 ]] && \
   [[ "$(grep -cE '^[^:]+:implementation-cve-reviewer:' <<< "$expanded")" -eq 1 ]] && \
   [[ "$(grep -cE '^[^:]+:implementation-diversity-reviewer:' <<< "$expanded")" -eq 1 ]] && \
   [[ "$(grep -cE '^codex:implementation-logic-reviewer:' <<< "$expanded")" -eq 1 ]] && \
   [[ "$(grep -cE "^${security_provider}:implementation-security-reviewer:" <<< "$expanded")" -eq 1 ]] && \
   [[ "$(grep -cE '^commandcode:implementation-cve-reviewer:' <<< "$expanded")" -eq 1 ]] && \
   [[ "$(grep -cE "^${diversity_provider}:implementation-diversity-reviewer:" <<< "$expanded")" -eq 1 ]]; then
  test_pass
else
  test_fail "Round 1 generated fleet did not preserve unique configured-provider seats: $(tr '\n' '|' <<< "$expanded")"
fi

test_case "unconfigured roles preserve upstream default executor"
unset OCTOPUS_REVIEW_LOGIC_AGENT
if [[ "$(review_agent_for_seat codex implementation-logic-reviewer)" == 'codex' ]]; then
  test_pass
else
  test_fail "unconfigured seat changed upstream default"
fi

test_case "model-qualified CommandCode seats retain provider telemetry identity"
if [[ "$(review_provider_key_from_agent_type "$OCTOPUS_REVIEW_DIVERSITY_AGENT")" == 'commandcode' ]]; then
  test_pass
else
  test_fail "CommandCode review seat was not classified as commandcode"
fi

test_case "model-qualified registry seats omit the model from provider telemetry"
if [[ "$(review_provider_key_from_agent_type 'vibe:provider/model-id')" == 'vibe' ]]; then
  test_pass
else
  test_fail "model-qualified Vibe review seat leaked its model into provider telemetry"
fi
    ;;

contextual-review-fleet-cli)
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

checker="$TEST_TMP_DIR/provider-checker.sh"
cat > "$checker" <<'CHECKER'
#!/usr/bin/env bash
printf '%s\n' \
  'codex:available' \
  'commandcode:available' \
  'claude:available' \
  'agy:available' \
  'openrouter:available' \
  'orcarouter:available' \
  'vibe:available' \
  'atlascloud:available'
CHECKER
chmod +x "$checker"

agy_bin="$TEST_TMP_DIR/agy-bin"
mkdir -p "$agy_bin"
cat > "$agy_bin/agy" <<'AGY'
#!/usr/bin/env bash
if [[ "${1:-}" == "models" ]]; then
  printf '%s\n' 'gemini-exact' 'gemini-known'
  exit 0
fi
exit 1
AGY
chmod +x "$agy_bin/agy"

run_fleet() {
  env -i \
    "HOME=$HOME" "TMPDIR=$TMPDIR" \
    "WORKSPACE_DIR=$WORKSPACE_DIR" "CLAUDE_PLUGIN_DATA=$CLAUDE_PLUGIN_DATA" \
    "PATH=$agy_bin:$PATH" \
    "OCTOPUS_PROVIDER_CHECKER=$checker" \
    "OCTO_ALLOWED_PROVIDERS=codex commandcode claude agy openrouter orcarouter vibe atlascloud" \
    "$@" \
    "$PROJECT_ROOT/bin/octopus" fleet review standard target
}

test_case "fleet review shows all eight effective model-qualified seat overrides"
export OCTOPUS_REVIEW_SINGLE_PROVIDER=claude
fleet="$(run_fleet \
  "OCTOPUS_REVIEW_LOGIC_AGENT=openai:gpt-5.6-luna" \
  "OCTOPUS_REVIEW_SECURITY_AGENT=agy:gemini-exact" \
  "OCTOPUS_REVIEW_ARCHITECTURE_AGENT=anthropic:claude-opus-5" \
  "OCTOPUS_REVIEW_CVE_AGENT=command-code:tencent/hy3-paid" \
  "OCTOPUS_REVIEW_DIVERSITY_AGENT=openrouter:deepseek/deepseek-v4" \
  "OCTOPUS_REVIEW_VERIFIER_AGENT=orcarouter:anthropic/claude-sonnet-4.6" \
  "OCTOPUS_REVIEW_DEBATER_AGENT=vibe:mistral-large-latest" \
  "OCTOPUS_REVIEW_SYNTHESIZER_AGENT=atlas-cloud:qwen/qwen3.5")"
unset OCTOPUS_REVIEW_SINGLE_PROVIDER
expected_specs=$'codex:gpt-5.6-luna\nagy:gemini-exact\nclaude:claude-opus-5\ncommandcode:tencent/hy3-paid\nopenrouter:deepseek/deepseek-v4\norcarouter:anthropic/claude-sonnet-4.6\nvibe:mistral-large-latest\natlascloud-agent:qwen/qwen3.5'
actual_specs="$(printf '%s\n' "$fleet" | cut -d'|' -f1)"
if [[ "$(printf '%s\n' "$fleet" | grep -c .)" -eq 8 && "$actual_specs" == "$expected_specs" ]]; then
  test_pass
else
  test_fail "fleet review did not render all effective overrides: $(tr '\n' ';' <<< "$fleet")"
fi

test_case "single-provider override takes precedence and canonicalizes registry aliases"
fleet="$(run_fleet \
  "OCTOPUS_REVIEW_SINGLE_PROVIDER=openai" \
  "OCTOPUS_REVIEW_LOGIC_AGENT=commandcode:model-a" \
  "OCTOPUS_REVIEW_SYNTHESIZER_AGENT=vibe:model-b")"
if [[ "$(printf '%s\n' "$fleet" | grep -c .)" -eq 8 ]] && \
   [[ "$(printf '%s\n' "$fleet" | cut -d'|' -f1 | grep -vc '^codex$' || true)" -eq 0 ]]; then
  test_pass
else
  test_fail "single-provider precedence or canonical identity was not reflected in fleet review: $(tr '\n' ';' <<< "$fleet")"
fi

test_case "fleet review rejects an unavailable single-provider override"
unavailable_rc=0
unavailable_error="$TEST_TMP_DIR/unavailable.err"
unavailable_fleet="$(run_fleet \
  "OCTO_ALLOWED_PROVIDERS=codex commandcode claude agy openrouter orcarouter vibe atlascloud perplexity" \
  "OCTOPUS_REVIEW_SINGLE_PROVIDER=perplexity" 2>"$unavailable_error")" || unavailable_rc=$?
if [[ "$unavailable_rc" -ne 0 && -z "$unavailable_fleet" ]] && \
   grep -Fc "OCTOPUS_REVIEW_SINGLE_PROVIDER 'perplexity' is unavailable" "$unavailable_error" >/dev/null; then
  test_pass
else
  test_fail "unavailable single-provider override escaped admission: rc=$unavailable_rc fleet=[$unavailable_fleet]"
fi

test_case "fleet review rejects an unknown single-provider override"
unknown_rc=0
unknown_error="$TEST_TMP_DIR/unknown.err"
unknown_fleet="$(run_fleet \
  "OCTO_ALLOWED_PROVIDERS=mystery-provider" \
  "OCTOPUS_REVIEW_SINGLE_PROVIDER=mystery-provider" 2>"$unknown_error")" || unknown_rc=$?
if [[ "$unknown_rc" -ne 0 && -z "$unknown_fleet" ]] && \
   grep -Fc "Unknown OCTOPUS_REVIEW_SINGLE_PROVIDER: mystery-provider" "$unknown_error" >/dev/null; then
  test_pass
else
  test_fail "unknown single-provider override escaped registry validation: rc=$unknown_rc fleet=[$unknown_fleet]"
fi

test_case "fleet review rejects a policy-disallowed single-provider override"
disallowed_rc=0
disallowed_error="$TEST_TMP_DIR/disallowed.err"
disallowed_fleet="$(run_fleet \
  "OCTO_ALLOWED_PROVIDERS=agy" \
  "OCTOPUS_REVIEW_SINGLE_PROVIDER=codex" 2>"$disallowed_error")" || disallowed_rc=$?
if [[ "$disallowed_rc" -ne 0 && -z "$disallowed_fleet" ]] && \
   grep -Fc "OCTOPUS_REVIEW_SINGLE_PROVIDER 'codex' is not admitted by the active allowlist" "$disallowed_error" >/dev/null; then
  test_pass
else
  test_fail "policy-disallowed single-provider override escaped admission: rc=$disallowed_rc fleet=[$disallowed_fleet]"
fi

test_case "fleet review rejects an exact model outside the dispatch allowlist"
restricted_rc=0
restricted_error="$TEST_TMP_DIR/restricted.err"
restricted_fleet="$(run_fleet \
  "OCTOPUS_CODEX_ALLOWED_MODELS=gpt-allowed" \
  "OCTOPUS_REVIEW_LOGIC_AGENT=codex:gpt-blocked" 2>"$restricted_error")" || restricted_rc=$?
if [[ "$restricted_rc" -ne 0 && "$restricted_fleet" != *'codex:gpt-blocked'* ]] && \
   grep -Fc "is blocked by the provider model allowlist" "$restricted_error" >/dev/null; then
  test_pass
else
  test_fail "fleet review called a dispatch-rejected model effective: rc=$restricted_rc fleet=[$restricted_fleet]"
fi

test_case "fleet review rejects an exact Fable security seat"
fable_rc=0
fable_error="$TEST_TMP_DIR/fable.err"
fable_fleet="$(run_fleet \
  "OCTOPUS_REVIEW_SECURITY_AGENT=anthropic:claude-fable-5" 2>"$fable_error")" || fable_rc=$?
if [[ "$fable_rc" -ne 0 && "$fable_fleet" != *'claude:claude-fable-5'* ]] && \
   grep -Fc "is unsafe for role 'implementation-security-reviewer'" "$fable_error" >/dev/null; then
  test_pass
else
  test_fail "fleet review called an unsafe Fable security seat effective: rc=$fable_rc fleet=[$fable_fleet]"
fi

test_case "fleet review rejects an AGY model absent from the live catalog"
agy_rc=0
agy_error="$TEST_TMP_DIR/agy-missing-model.err"
agy_fleet="$(run_fleet \
  "OCTOPUS_REVIEW_SECURITY_AGENT=agy:missing-model" 2>"$agy_error")" || agy_rc=$?
if [[ "$agy_rc" -ne 0 && "$agy_fleet" != *'agy:missing-model'* ]] && \
   grep -Fc "is not a valid model for provider 'agy'" "$agy_error" >/dev/null; then
  test_pass
else
  test_fail "fleet review did not clearly reject a dispatch-rejected AGY model: rc=$agy_rc fleet=[$agy_fleet] error=[$(tr '\n' ';' < "$agy_error")]"
fi
    ;;

reviewer-flip-legacy-values)
# Regression test for #720: _octo_reviewer_flip_active() documented legacy
# truthy/falsy OCTOPUS_REVIEWER_FLIP values (1/on/true/yes/0/off/false/no) as
# honoured, but octo_features_choice() only passes an env value through when
# it matches a declared choice ("claude"/"codex") for the codex-reviewer-flip
# feature. On the normal path (features.sh sourced, as orchestrate.sh does),
# the legacy values were silently dropped and resolution fell through to the
# ledger/manifest default instead. This must be run with features.sh sourced
# to exercise the real path — asserting on the case arms in isolation passes
# while the underlying bug is present.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

trap 'rm -rf "$TEST_TMP_DIR"' EXIT
tmp_bin="$TEST_TMP_DIR/bin"
tmp_home="$TEST_TMP_DIR/home"
mkdir -p "$tmp_bin" "$tmp_home"
cat > "$tmp_bin/codex" <<'MOCK_CODEX'
#!/usr/bin/env bash
exit 0
MOCK_CODEX
chmod +x "$tmp_bin/codex"


run_reviewer_flip() {
    local value="$1"
    env "HOME=$tmp_home" "PATH=$tmp_bin:$PATH" "OCTOPUS_REVIEWER_FLIP=$value" "OCTOPUS_LEGACY_ROLES=0" \
        bash -c '
            set -euo pipefail
            export PLUGIN_DIR="$1"
            source "$1/scripts/lib/features.sh"
            source "$1/scripts/lib/agent-utils.sh"
            mapping="$(get_role_mapping reviewer)"
            case "$mapping" in
                claude-opus:*) echo FLIPPED ;;
                codex-review:*) echo not-flipped ;;
                *) printf "unexpected reviewer mapping: %s\n" "$mapping" >&2; exit 1 ;;
            esac
        ' bash "$PROJECT_ROOT"
}

for value in claude 1 on true yes; do
    test_case "OCTOPUS_REVIEWER_FLIP=$value flips review to claude"
    got="$(run_reviewer_flip "$value")"
    if [[ "$got" == "FLIPPED" ]]; then
        test_pass
    else
        test_fail "expected FLIPPED, got $got"
    fi
done

for value in codex 0 off false no; do
    test_case "OCTOPUS_REVIEWER_FLIP=$value keeps review on codex"
    got="$(run_reviewer_flip "$value")"
    if [[ "$got" == "not-flipped" ]]; then
        test_pass
    else
        test_fail "expected not-flipped, got $got"
    fi
done
    ;;

review-security-native-first)
PROJECT_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"


REVIEW_CMD="$PROJECT_ROOT/commands/review.md"
SECURITY_CMD="$PROJECT_ROOT/commands/security.md"
CONTEXT_SKILL="$(resolve_claude_skill_path "skill-context-detection")"

test_case "review and security surfaces reflect native-first escalation semantics"
if grep -q 'enhanced multi-LLM review' "$REVIEW_CMD" &&
   grep -q 'Claude-native `/review`' "$REVIEW_CMD" &&
   grep -q 'enhanced multi-LLM or adversarial security audit' "$SECURITY_CMD" &&
   grep -q 'Claude-native `/security-review`' "$SECURITY_CMD" &&
   grep -q 'Claude-native `/review` for ordinary review' "$CONTEXT_SKILL" &&
   grep -q 'Claude-native `/security-review` for ordinary security review' "$CONTEXT_SKILL"; then
    test_pass
else
    test_fail "review and security surfaces missing expected native-first escalation text"
fi
    ;;

review-context-profile)
# Tests for code-review JSON profile contract context support.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"


REVIEW_SH="$PROJECT_ROOT/scripts/lib/review.sh"
ORCH="$PROJECT_ROOT/scripts/orchestrate.sh"

assert_contains() {
    local file="$1"
    local pattern="$2"
    local label="$3"
    test_case "$label"
    if grep -qF "$pattern" "$file"; then
        test_pass
    else
        test_fail "missing pattern: $pattern"
    fi
}

assert_contains "$REVIEW_SH" "contextFile" "review profile accepts contextFile"
assert_contains "$REVIEW_SH" "contextText" "review profile accepts contextText"
assert_contains "$REVIEW_SH" "contextLabel" "review profile accepts contextLabel"
assert_contains "$REVIEW_SH" "OCTOPUS_REVIEW_CONTEXT_CHARS" "review context has bounded size"
assert_contains "$REVIEW_SH" "fails the supplied task contract" "review prompt checks task contract conformance"
assert_contains "$REVIEW_SH" "contextFile is not readable" "missing contextFile fails clearly"
assert_contains "$REVIEW_SH" "contextFile escapes workspace root" "contextFile is restricted to workspace root"
assert_contains "$REVIEW_SH" "context_file_resolved" "contextFile is resolved before reading"
assert_contains "$REVIEW_SH" "octo_proof_finalize" "unreadable contextFile finalizes proof packet"
assert_contains "$REVIEW_SH" "provider_status_file" "unreadable contextFile cleans up provider status"
assert_contains "$REVIEW_SH" "...[truncated]" "truncated review context is marked"
assert_contains "$ORCH" "contextFile, contextText, contextLabel" "code-review help documents context fields"
assert_contains "$ORCH" "plan-conformance" "code-review help shows plan-conformance example"
    ;;

review-profile-batch)
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# Run the parser from review_run in isolation, without provider or credential access.
parser="$(sed -n '/^    local profile_values=()/,/^    artifact_id="/p' "$ROOT/scripts/lib/review.sh")"
[[ -n "$parser" && "$parser" == *'artifact_id="'* ]] || {
    printf '%s\n' 'Review profile parser extraction failed' >&2
    exit 1
}
# The extracted parser reads profile_json and assigns the output variables.
# shellcheck disable=SC2034,SC2154
parse() {
    local profile_json="$1"
    source "$TMP/parser.sh" || return 1
    printf '%s\0' "$target" "$focus" "$provenance" "$autonomy" "$publish" "$debate" "$history" "$context_file" "$context_text" "$context_label" "$artifact_id"
}
TMP="$TEST_TMP_DIR/review-profile"
mkdir -p "$TMP"
printf '%s\n' "$parser" > "$TMP/parser.sh"
test_case "missing and null values preserve all defaults and empty positions"
parse '{"target":null,"contextFile":null,"context_text":null}' > "$TMP/actual"
printf '%s\0' staged correctness,security,architecture,tdd unknown supervised ask auto auto '' '' 'Review context / task contract' '' > "$TMP/expected"
if cmp -s "$TMP/actual" "$TMP/expected"; then test_pass; else test_fail "default field mismatch"; fi
test_case "empty fields, embedded tabs/newlines, model-qualified values and trailing newline semantics"
parse '{"target":"codex:vendor/model","focus":[],"provenance":"","autonomy":"supervised","publish":"never","debate":"off","history":"fresh","context_file":"","contextText":"a\tb\nc\n\n","contextLabel":"x\ny","artifact_id":"test"}' > "$TMP/actual"
printf '%s\0' codex:vendor/model '' '' supervised never off fresh '' $'a\tb\nc' $'x\ny' test > "$TMP/expected"
if cmp -s "$TMP/actual" "$TMP/expected"; then test_pass; else test_fail "string fields changed"; fi
test_case "invalid JSON fails closed"
if parse '{' >/dev/null 2>&1; then test_fail "invalid profile accepted"; else test_pass; fi
    ;;

    *) exit 2 ;;
esac

if [[ -n "$AFTER_ALL_HOOK" ]]; then
    eval "$AFTER_ALL_HOOK"
fi
{
    printf '%s %s %s %s\n' "$TESTS_TOTAL" "$TESTS_PASSED" "$TESTS_FAILED" "$TESTS_SKIPPED"
    if [[ "$TESTS_FAILED" -gt 0 ]]; then
        for detail in "${FAILED_TESTS[@]}"; do printf 'failed\0%s\0' "$detail"; done
    fi
    if [[ "$TESTS_SKIPPED" -gt 0 ]]; then
        for detail in "${SKIPPED_TESTS[@]}"; do printf 'skipped\0%s\0' "$detail"; done
    fi
} > "$SECTION_DIR/results"
