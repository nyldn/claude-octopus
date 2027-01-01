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

# Codex exec guard
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# Tests for direct provider CLI guard hook.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Provider CLI guard"

HOOK="$PROJECT_ROOT/hooks/codex-exec-guard.sh"

run_hook() {
    local command="$1"
    printf '{"tool_input":{"command":%s}}\n' "$(printf '%s' "$command" | jq -Rs .)" | bash "$HOOK"
}

test_case "blocks obsolete approval-mode quiet dispatch"
output="$(run_hook 'codex --approval-mode full-auto -q "hello"')"
if [[ "$output" == *'"permissionDecision":"deny"'* ]] \
   && [[ "$output" == *'codex exec --skip-git-repo-check'* ]] \
   && [[ "$output" != *'codex exec --full-auto'* ]]; then
    test_pass
else
    test_fail "expected block with current codex exec guidance, got: ${output:-<empty>}"
fi

test_case "allows current codex exec dispatch"
output="$(run_hook 'codex exec --skip-git-repo-check "hello"')"
if [[ -z "$output" ]]; then
    test_pass
else
    test_fail "expected allow for codex exec, got: ${output:-<empty>}"
fi

test_case "blocks direct Qwen prompt dispatch before OAuth can open a browser"
output="$(run_hook '( qwen -p "$PROMPT" > raw-qwen.md ) &')"
if [[ "$output" == *'"permissionDecision":"deny"'* ]] \
   && [[ "$output" == *'Qwen CLI'* ]] \
   && [[ "$output" == *'Octopus'* ]]; then
    test_pass
else
    test_fail "expected direct Qwen dispatch to be denied, got: ${output:-<empty>}"
fi

test_case "blocks environment-prefixed Qwen prompt dispatch"
output="$(run_hook 'NO_BROWSER=1 qwen --prompt "hello"')"
if [[ "$output" == *'"permissionDecision":"deny"'* ]]; then
    test_pass
else
    test_fail "expected prefixed Qwen dispatch to be denied, got: ${output:-<empty>}"
fi

test_case "blocks escaped and command-wrapped provider dispatch"
for command in \
    'q\wen -p hello' \
    'command -- qwen -p hello' \
    'command -p qwen -p hello' \
    'command -p codex "hello"' \
    'exec qwen -p hello' \
    'exec -- gemini -p hello' \
    'exec -a provider codex "hello"'; do
    output="$(run_hook "$command")"
    if [[ "$output" != *'"permissionDecision":"deny"'* ]]; then
        test_fail "expected wrapped provider dispatch to be denied for $command, got: ${output:-<empty>}"
        break
    fi
done
[[ "$output" == *'"permissionDecision":"deny"'* ]] && test_pass

test_case "allows safe command-wrapped Codex exec"
for command in \
    'command -p codex exec --skip-git-repo-check "hello"' \
    'exec codex exec --skip-git-repo-check "hello"'; do
    output="$(run_hook "$command")"
    if [[ -n "$output" ]]; then
        test_fail "expected command-wrapped codex exec to be allowed for $command, got: $output"
        break
    fi
done
[[ -z "${output:-}" ]] && test_pass

test_case "allows Codex subcommands that run without a TTY"
denied=""
for command in \
    'codex review' \
    'codex review --base main' \
    'codex mcp list' \
    'codex doctor' \
    'codex features list' \
    'codex apply TASK_ID' \
    'codex logout' \
    'codex help review' \
    'codex -V' \
    'codex e --skip-git-repo-check -' \
    'cd repo && codex review --uncommitted'; do
    output="$(run_hook "$command")"
    [[ -z "$output" ]] || denied="$denied [$command]"
done
if [[ -z "$denied" ]]; then
    test_pass
else
    test_fail "expected non-interactive Codex subcommands to be allowed, denied:$denied"
fi

test_case "allows --help anywhere on a Codex command line"
denied=""
for command in \
    'codex review --help' \
    'codex mcp add -h' \
    'codex resume --help' \
    'codex --model gpt-5.4 --help'; do
    output="$(run_hook "$command")"
    [[ -z "$output" ]] || denied="$denied [$command]"
done
if [[ -z "$denied" ]]; then
    test_pass
else
    test_fail "expected Codex help requests to be allowed, denied:$denied"
fi

test_case "allows Codex subcommands after root options"
denied=""
for command in \
    'codex -m gpt-5.4 exec --skip-git-repo-check "hello"' \
    'codex --model gpt-5.4 e -' \
    'codex -c model_reasoning_effort=high exec "hello"' \
    'codex --config sandbox_mode=read-only --enable web_search exec -' \
    'codex --cd repo review --uncommitted' \
    'codex -s read-only --oss exec "hello"' \
    'codex --image=photo.png exec "caption"' \
    'codex -i=photo.png review --uncommitted' \
    'codex --model=gpt-5.4 exec -' \
    'codex --model=gpt-5.4 exec - </dev/null' \
    'codex exec --model "$ROOT_MODEL" -' \
    'codex -c key=value app-server generate-ts --out bindings'; do
    output="$(run_hook "$command")"
    [[ -z "$output" ]] || denied="$denied [$command]"
done
if [[ -z "$denied" ]]; then
    test_pass
else
    test_fail "expected subcommands after root options to be allowed, denied:$denied"
fi

test_case "allows Codex app-server schema generators"
denied=""
for command in \
    'codex app-server generate-json-schema --out schema' \
    'codex app-server generate-ts --out bindings' \
    'cd repo && codex app-server generate-ts --out bindings'; do
    output="$(run_hook "$command")"
    [[ -z "$output" ]] || denied="$denied [$command]"
done
if [[ -z "$denied" ]]; then
    test_pass
else
    test_fail "expected app-server generators to be allowed, denied:$denied"
fi

test_case "still blocks bare Codex prompts and interactive entry points"
allowed=""
for command in \
    'codex' \
    'codex "fix the bug"' \
    'codex --model gpt-5.4 "fix the bug"' \
    'codex -m gpt-5.4 -c key=value "fix the bug"' \
    'codex -m exec' \
    'codex --fictitious-root-option exec "hello"' \
    'codex -m $ROOT_MODEL exec -' \
    'codex --model=$ROOT_MODEL exec -' \
    'codex -m models/* exec -' \
    'codex -m </dev/null exec -' \
    'codex -m 2>/dev/null exec -' \
    'codex --image photo.png "caption"' \
    'codex --image photo.png exec' \
    'codex -i photo.png review' \
    'codex -i photo.png' \
    'codex -c key=value -- exec' \
    'codex --full-auto resume --last' \
    'codex -m gpt-5.4 app-server' \
    'codex "explain what --help does"' \
    'codex resume --last' \
    'codex fork' \
    'codex app' \
    'codex cloud' \
    'codex app-server' \
    'codex app-server --listen stdio' \
    'codex -- --help' \
    'codex -- -h'; do
    output="$(run_hook "$command")"
    [[ "$output" == *'"permissionDecision":"deny"'* && "$output" == *'codex exec --skip-git-repo-check'* ]] \
        || allowed="$allowed [$command]"
done
if [[ -z "$allowed" ]]; then
    test_pass
else
    test_fail "expected interactive Codex invocations to be denied, allowed:$allowed"
fi

test_case "blocks direct Gemini dispatch and points to Antigravity"
output="$(run_hook 'cd /tmp && (gemini -p "hello")')"
if [[ "$output" == *'"permissionDecision":"deny"'* ]] \
   && [[ "$output" == *'retired'* ]] \
   && [[ "$output" == *'Antigravity'* ]]; then
    test_pass
else
    test_fail "expected direct Gemini dispatch to be denied, got: ${output:-<empty>}"
fi

test_case "blocks direct provider dispatch in a multiline generated workflow"
output="$(run_hook $'PROMPT="hello"\n( codex exec "$PROMPT" ) &\n( qwen -p "$PROMPT" ) &\nwait')"
if [[ "$output" == *'"permissionDecision":"deny"'* ]]; then
    test_pass
else
    test_fail "expected multiline direct Qwen dispatch to be denied, got: ${output:-<empty>}"
fi

test_case "blocks provider dispatch in shell substitutions"
for command in \
    'printf "%s" "`gemini -p hello`"' \
    'printf "%s" "$(qwen -p hello)"' \
    'echo $(gemini -p hello)'; do
    output="$(run_hook "$command")"
    if [[ "$output" != *'"permissionDecision":"deny"'* ]]; then
        test_fail "expected substitution dispatch to be denied for $command, got: ${output:-<empty>}"
        break
    fi
done
[[ "$output" == *'"permissionDecision":"deny"'* ]] && test_pass

test_case "blocks quoted and absolute provider executables"
for command in '"qwen" -p hello' '/opt/homebrew/bin/qwen -p hello'; do
    output="$(run_hook "$command")"
    if [[ "$output" != *'"permissionDecision":"deny"'* ]]; then
        test_fail "expected executable to be denied for $command, got: ${output:-<empty>}"
        break
    fi
done
[[ "$output" == *'"permissionDecision":"deny"'* ]] && test_pass

test_case "allows harmless provider introspection"
for command in 'qwen --version' '/opt/homebrew/bin/qwen --help' 'gemini --version' 'command -v qwen'; do
    output="$(run_hook "$command")"
    if [[ -n "$output" ]]; then
        test_fail "expected introspection to be allowed for $command, got: $output"
        break
    fi
done
[[ -z "${output:-}" ]] && test_pass

test_case "does not block provider names inside data"
output="$(run_hook 'printf "%s\\n" "safe; qwen -p is unsafe text"')"
if [[ -z "$output" ]]; then
    test_pass
else
    test_fail "expected quoted provider text to be allowed, got: ${output:-<empty>}"
fi

test_case "does not parse quoted heredoc bodies as commands"
for command in \
    $'python3 <<\'PY\'\nfrom pathlib import Path\nPath(\'/etc/codex\')\nPY' \
    $'cat <<"DOC"\nqwen -p this is documentation\nDOC' \
    $'cat <<-\'DOC\'\n\tgemini -p this is indented documentation\n\tDOC'; do
    output="$(run_hook "$command")"
    if [[ -n "$output" ]]; then
        test_fail "expected quoted heredoc data to be allowed, got: ${output:-<empty>}"
        break
    fi
done
[[ -z "${output:-}" ]] && test_pass

test_case "quoted heredoc parsing preserves following provider commands"
output="$(run_hook $'cat <<\'DOC\'\nqwen -p documentation only\nDOC\nqwen -p real-dispatch')"
if [[ "$output" == *'"permissionDecision":"deny"'* ]]; then
    test_pass
else
    test_fail "provider command after quoted heredoc bypassed guard"
fi

test_case "unquoted heredoc command substitutions remain guarded"
output="$(run_hook $'cat <<DOC\n$(qwen -p real-dispatch)\nDOC')"
if [[ "$output" == *'"permissionDecision":"deny"'* ]]; then
    test_pass
else
    test_fail "provider substitution in an unquoted heredoc bypassed guard"
fi

test_case "heredoc-looking data in an unquoted body does not hide later commands"
output="$(run_hook $'cat <<OUT\ncat <<\'DOC\'\nOUT\nqwen -p real-dispatch')"
if [[ "$output" == *'"permissionDecision":"deny"'* ]]; then
    test_pass
else
    test_fail "heredoc-looking body data hid a following provider command"
fi

test_case "does not treat heredoc-looking quoted text as shell syntax"
output="$(run_hook $'printf "%s" "<<\'DOC\'"\nqwen -p real-dispatch')"
if [[ "$output" == *'"permissionDecision":"deny"'* ]]; then
    test_pass
else
    test_fail "quoted heredoc text hid a following provider command"
fi

test_summary
)
group_status=$?
set -e
record_group codex-exec-guard "$group_status"

# Codex pull guard
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Test: codex-run.sh guard against the codex CLI's built-in OSS/local-model
# auto-pull (the SECOND unbounded-`ollama pull` vector — distinct from Octopus's
# own ollama provider, which ollama-run.sh already guards). Verifies the shim
# FAILS CLOSED when codex is pinned to an absent gpt-oss/local model unless the
# user has explicitly opted into downloads, enforces a size cap when pulls are
# allowed, leaves cloud codex models untouched, and that dispatch routes an
# OSS-model codex through the shim (not a bare `codex exec`).

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Codex OSS auto-pull guard"

SHIM="$PROJECT_ROOT/scripts/helpers/codex-run.sh"
TMP="$TEST_TMP_DIR/codex-guard"
mkdir -p "$TMP"
FAKE_OLLAMA="$TMP/ollama"
FAKE_CODEX="$TMP/codex"
ERRF="$TMP/stderr.txt"

# ── A fake `ollama` CLI (same shape as test-ollama-pull-guard.sh): `list`
#    reports models named in $FAKE_OLLAMA_STATE; `pull` emits a progress line
#    carrying a configurable total size, optionally stalls, then registers the
#    model. Every subcommand is appended to $FAKE_OLLAMA_LOG. ──
cat > "$FAKE_OLLAMA" <<'SH'
#!/usr/bin/env bash
sub="${1:-}"; shift 2>/dev/null || true
printf '%s %s\n' "$sub" "$*" >> "$FAKE_OLLAMA_LOG"
case "$sub" in
  list)
    echo "NAME	ID	SIZE	MODIFIED"
    if [[ -f "$FAKE_OLLAMA_STATE" ]]; then
      while IFS= read -r m; do
        [[ -n "$m" ]] && printf '%s\tabc123\t4.0 GB\t2 days ago\n' "$m"
      done < "$FAKE_OLLAMA_STATE"
    fi
    ;;
  pull)
    model="${1:-}"
    gb="${FAKE_OLLAMA_PULL_GB:-1.0}"
    echo "pulling manifest"
    echo "pulling deadbeef:   0% |   | 119 KB/ ${gb} GB  2.0 MB/s  1h2m"
    [[ "${FAKE_OLLAMA_PULL_SLOW:-0}" == "1" ]] && sleep 3
    printf '%s\n' "$model" >> "$FAKE_OLLAMA_STATE"
    echo "success"
    ;;
  *) echo "fake-ollama: unknown subcommand $sub" >&2; exit 2 ;;
esac
SH
chmod +x "$FAKE_OLLAMA"

# ── A fake `codex` CLI. A REAL codex pinned to an absent gpt-oss model would
#    itself trigger an unbounded `ollama pull` — this fake does NOT, so "codex
#    ran" in a test means the guard let execution through. It consumes the prompt
#    on stdin, records the call, and echoes a marker with the resolved model. ──
cat > "$FAKE_CODEX" <<'SH'
#!/usr/bin/env bash
printf 'codex %s\n' "$*" >> "$FAKE_CODEX_LOG"
cat >/dev/null 2>&1 || true   # consume the prompt on stdin
model=""; prev=""
for a in "$@"; do
  case "$prev" in --model|-m) model="$a";; esac
  case "$a" in --model=*) model="${a#--model=}";; -m=*) model="${a#-m=}";; esac
  prev="$a"
done
echo "CODEX_RAN:${model}"
SH
chmod +x "$FAKE_CODEX"

export FAKE_OLLAMA_STATE="$TMP/state"
export FAKE_OLLAMA_LOG="$TMP/ollama-calls.log"
export FAKE_CODEX_LOG="$TMP/codex-calls.log"

reset_state() { : > "$FAKE_OLLAMA_STATE"; : > "$FAKE_OLLAMA_LOG"; : > "$FAKE_CODEX_LOG"; }
seed_model()  { printf '%s\n' "$1" >> "$FAKE_OLLAMA_STATE"; }
ollama_called() { grep -q "^$1 " "$FAKE_OLLAMA_LOG" 2>/dev/null; }
codex_ran()     { grep -q "^codex " "$FAKE_CODEX_LOG" 2>/dev/null; }

# Run the shim wrapping the fake codex, exactly as dispatch would build the argv.
# Captures GRC / GOUT / GERR.
run_codex_guard() {
    local m="$1"
    GRC=0
    GOUT="$(printf 'test-prompt' | OCTOPUS_OLLAMA_BIN="$FAKE_OLLAMA" "$SHIM" \
        "$FAKE_CODEX" exec --skip-git-repo-check --model "$m" --sandbox workspace-write - \
        2>"$ERRF")" || GRC=$?
    GERR="$(cat "$ERRF" 2>/dev/null || true)"
}

# ── 1. Absent OSS model + no opt-in → refuse, NO ollama pull, codex never runs ─
test_case "Absent OSS model without opt-in is refused (no pull, no codex)"
reset_state
unset OCTOPUS_OLLAMA_ALLOW_PULL || true
run_codex_guard "gpt-oss:120b"
if [[ "$GRC" -eq 70 ]] && ! ollama_called pull && ! codex_ran \
   && [[ "$GERR" == *"Refusing to auto-pull"* ]]; then
    test_pass
else
    test_fail "rc=$GRC pull=$(ollama_called pull && echo y || echo n) codex=$(codex_ran && echo y || echo n) err=${GERR:0:80}"
fi

# ── 2. OSS model already present in ollama → codex runs directly, never pulls ──
test_case "Present OSS model lets codex run without pulling"
reset_state
seed_model "gpt-oss:120b"
unset OCTOPUS_OLLAMA_ALLOW_PULL || true
run_codex_guard "gpt-oss:120b"
if [[ "$GRC" -eq 0 ]] && codex_ran && ! ollama_called pull \
   && [[ "$GOUT" == *"CODEX_RAN:gpt-oss:120b"* ]]; then
    test_pass
else
    test_fail "rc=$GRC out=${GOUT:0:80} pull=$(ollama_called pull && echo y || echo n)"
fi

# ── 3. Cloud (non-OSS) model → codex runs directly, ollama never touched ───────
test_case "Cloud codex model bypasses the guard entirely"
reset_state
unset OCTOPUS_OLLAMA_ALLOW_PULL || true
run_codex_guard "gpt-5.4"
if [[ "$GRC" -eq 0 ]] && codex_ran && ! ollama_called list && ! ollama_called pull \
   && [[ "$GOUT" == *"CODEX_RAN:gpt-5.4"* ]]; then
    test_pass
else
    test_fail "rc=$GRC out=${GOUT:0:80} list=$(ollama_called list && echo y || echo n)"
fi

# ── 4. Opt-in + within cap → ollama pulls, then codex runs ─────────────────────
test_case "Opt-in OSS pull within size cap proceeds then runs codex"
reset_state
export OCTOPUS_OLLAMA_ALLOW_PULL=true
export OCTOPUS_OLLAMA_MAX_PULL_GB=20
export FAKE_OLLAMA_PULL_GB="1.0"
unset FAKE_OLLAMA_PULL_SLOW || true
run_codex_guard "gpt-oss:20b"
if [[ "$GRC" -eq 0 ]] && ollama_called pull && codex_ran; then
    test_pass
else
    test_fail "rc=$GRC pull=$(ollama_called pull && echo y || echo n) codex=$(codex_ran && echo y || echo n)"
fi
unset OCTOPUS_OLLAMA_ALLOW_PULL OCTOPUS_OLLAMA_MAX_PULL_GB FAKE_OLLAMA_PULL_GB || true

# ── 5. Opt-in + over cap → abort the pull, codex never runs ────────────────────
test_case "Opt-in OSS pull over size cap is aborted (no codex)"
reset_state
export OCTOPUS_OLLAMA_ALLOW_PULL=true
export OCTOPUS_OLLAMA_MAX_PULL_GB=20
export FAKE_OLLAMA_PULL_GB="99"
export FAKE_OLLAMA_PULL_SLOW=1
run_codex_guard "gpt-oss:120b"
if [[ "$GRC" -eq 75 ]] && ollama_called pull && ! codex_ran \
   && [[ "$GERR" == *"exceeds cap"* ]]; then
    test_pass
else
    test_fail "rc=$GRC codex=$(codex_ran && echo y || echo n) err=${GERR:0:80}"
fi
unset OCTOPUS_OLLAMA_ALLOW_PULL OCTOPUS_OLLAMA_MAX_PULL_GB FAKE_OLLAMA_PULL_GB FAKE_OLLAMA_PULL_SLOW || true

# ── 6. Empty argv → usage error ───────────────────────────────────────────────
test_case "Missing codex command exits 64"
GRC=0
printf 'x' | OCTOPUS_OLLAMA_BIN="$FAKE_OLLAMA" "$SHIM" >/dev/null 2>&1 || GRC=$?
if [[ "$GRC" -eq 64 ]]; then
    test_pass
else
    test_fail "rc=$GRC"
fi

# ── 7. OSS model matcher classifies gpt-oss/tagged as OSS, cloud models as not ─
test_case "_codex_model_is_oss matcher classifies models correctly"
(
    set +u
    # shellcheck source=/dev/null
    source "$SHIM"   # source-guarded: loads functions, runs no work
    _codex_model_is_oss "gpt-oss:120b" \
        && _codex_model_is_oss "GPT-OSS:20B" \
        && _codex_model_is_oss "qwen2.5-coder:7b" \
        && ! _codex_model_is_oss "gpt-5.4" \
        && ! _codex_model_is_oss "o3" \
        && ! _codex_model_is_oss "gpt-5.2-codex" \
        && ! _codex_model_is_oss ""
) && test_pass || test_fail "OSS model matcher misclassified a model"

# ── 8. Dispatch routes an OSS-model codex through the shim, cloud models direct ─
test_case "dispatch get_agent_command routes OSS codex through codex-run.sh"
(
    set +u
    log() { :; }
    export PLUGIN_DIR="$PROJECT_ROOT"
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
    get_agent_model() { echo "gpt-oss:120b"; }
    cmd="$(get_agent_command codex)"
    [[ "$cmd" == *"/scripts/helpers/codex-run.sh "* ]] \
        && [[ "$cmd" == *"codex exec --skip-git-repo-check --model gpt-oss:120b"* ]]
) && test_pass || test_fail "OSS codex dispatch did not route through codex-run.sh"

test_case "dispatch leaves cloud codex models as a bare codex exec"
(
    set +u
    log() { :; }
    export PLUGIN_DIR="$PROJECT_ROOT"
    source "$PROJECT_ROOT/scripts/lib/dispatch.sh"
    get_agent_model() { echo "gpt-5.4"; }
    cmd="$(get_agent_command codex)"
    [[ "$cmd" == "codex exec --skip-git-repo-check --model gpt-5.4 --sandbox workspace-write -" ]] \
        && [[ "$cmd" != *codex-run.sh* ]]
) && test_pass || test_fail "cloud codex dispatch was unexpectedly wrapped"

# ── 9. validate_agent_command accepts the shim path, rejects it when embedded ──
test_case "validate_agent_command accepts the codex-run shim path"
(
    set +u
    log() { :; }
    source "$PROJECT_ROOT/scripts/lib/utils.sh"
    validate_agent_command "$PROJECT_ROOT/scripts/helpers/codex-run.sh codex exec --model gpt-oss:120b -" \
        && ! validate_agent_command "echo $PROJECT_ROOT/scripts/helpers/codex-run.sh" 2>/dev/null
) && test_pass || test_fail "validate_agent_command did not gate the codex-run shim correctly"

# ── 10. build_provider_env forwards the pull-guard opt-in into codex's env ─────
test_case "build_provider_env forwards OCTOPUS_OLLAMA_* into the isolated codex env"
(
    set +u
    log() { :; }
    log_warn() { :; }
    source "$PROJECT_ROOT/scripts/lib/provider-routing.sh"
    resolve_provider_env() { return 0; }
    export OCTOPUS_OLLAMA_ALLOW_PULL=true
    export OCTOPUS_OLLAMA_MAX_PULL_GB=15
    build_provider_env codex
    joined="${PROVIDER_ENV_ARRAY[*]}"
    [[ "$joined" == *"OCTOPUS_OLLAMA_ALLOW_PULL=true"* ]] \
        && [[ "$joined" == *"OCTOPUS_OLLAMA_MAX_PULL_GB=15"* ]]
) && test_pass || test_fail "codex isolated env did not carry the pull-guard opt-in"

test_summary
)
group_status=$?
set -e
record_group codex-pull-guard "$group_status"

(( group_failures == 0 ))
