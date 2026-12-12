#!/usr/bin/env bash
set -euo pipefail

# Keep fixture state, shell options and framework counters local to each group.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1
cleanup_suite() {
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
interrupt_suite() {
    local signal=$1 pid
    for pid in $(jobs -p); do
        wait "$pid"
    done
    cleanup_suite
    trap - EXIT "$signal"
    kill -s "$signal" "$$"
}
trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP

export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group="$suite_tmp/$1"
    export HOME="$group/home" TMPDIR="$group/tmp" TEST_TMP_DIR="$group/test"
    export WORKSPACE_DIR="$HOME/.claude-octopus" CLAUDE_OCTOPUS_WORKSPACE="$HOME/.claude-octopus"
    export CLAUDE_PLUGIN_DATA="$group/plugin-data" CODEX_HOME="$group/codex"
    export OCTOPUS_WORKFLOW_STATE_DIR="$group/workflow-state" XDG_CONFIG_HOME="$HOME/.config"
    export XDG_CACHE_HOME="$HOME/.cache" XDG_DATA_HOME="$HOME/.local/share"
    mkdir -p "$HOME" "$TMPDIR"
}

group_failures=0
record_group() {
    local name=$1 status=$2
    if (( status != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$name" "$status" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Ensure plugin root
set +e
(
prepare_group ensure-plugin-root || exit 1
set +uo pipefail
# Stable plugin entrypoint must advance to the version loaded by the host.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Stable plugin root follows the loaded version"

TEST_HOME="$(mktemp -d "${TMPDIR:-/tmp}/octo-plugin-root.XXXXXX")"
trap 'rm -rf "$TEST_HOME"' EXIT
OLD_ROOT="$TEST_HOME/cache/9.63.0"
NEW_ROOT="$TEST_HOME/cache/9.64.0"
mkdir -p "$OLD_ROOT/scripts" "$NEW_ROOT/scripts" "$TEST_HOME/.claude-octopus"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$OLD_ROOT/scripts/orchestrate.sh"
printf '%s\n' '#!/usr/bin/env bash' 'exit 0' > "$NEW_ROOT/scripts/orchestrate.sh"
chmod +x "$OLD_ROOT/scripts/orchestrate.sh" "$NEW_ROOT/scripts/orchestrate.sh"
ln -s "$OLD_ROOT" "$TEST_HOME/.claude-octopus/plugin"
NEW_ROOT_PHYSICAL="$(cd "$NEW_ROOT" && pwd -P)"

test_case "a valid but stale symlink advances to CLAUDE_PLUGIN_ROOT"
HOME="$TEST_HOME" CLAUDE_PLUGIN_ROOT="$NEW_ROOT" \
    bash "$PROJECT_ROOT/scripts/helpers/ensure-plugin-root.sh" >/dev/null 2>&1 || true
resolved="$(cd "$TEST_HOME/.claude-octopus/plugin" 2>/dev/null && pwd -P || true)"
if [[ "$resolved" == "$NEW_ROOT_PHYSICAL" ]]; then
    test_pass
else
    test_fail "stable root still resolves to ${resolved:-missing}; expected $NEW_ROOT_PHYSICAL"
fi

test_case "the refreshed stable entrypoint remains executable"
if [[ -x "$TEST_HOME/.claude-octopus/plugin/scripts/orchestrate.sh" ]]; then
    test_pass
else
    test_fail "refreshed stable root has no executable orchestrator"
fi

test_case "a checkout without CLAUDE_PLUGIN_ROOT does not take over a working link"
# check-providers.sh runs this helper on every provider check. From a
# development checkout the inferred root must not redirect other sessions.
rm -f "$TEST_HOME/.claude-octopus/plugin"
ln -s "$NEW_ROOT" "$TEST_HOME/.claude-octopus/plugin"
env -u CLAUDE_PLUGIN_ROOT "HOME=${TEST_HOME}" \
    bash "$PROJECT_ROOT/scripts/helpers/ensure-plugin-root.sh" >/dev/null 2>&1 || true
resolved="$(cd "$TEST_HOME/.claude-octopus/plugin" 2>/dev/null && pwd -P || true)"
if [[ "$resolved" == "$NEW_ROOT_PHYSICAL" ]]; then
    test_pass
else
    test_fail "inferred checkout root took over a working link: ${resolved:-missing}"
fi

test_case "a checkout without CLAUDE_PLUGIN_ROOT still repairs a missing link"
rm -f "$TEST_HOME/.claude-octopus/plugin"
env -u CLAUDE_PLUGIN_ROOT "HOME=${TEST_HOME}" \
    bash "$PROJECT_ROOT/scripts/helpers/ensure-plugin-root.sh" >/dev/null 2>&1 || true
resolved="$(cd "$TEST_HOME/.claude-octopus/plugin" 2>/dev/null && pwd -P || true)"
if [[ "$resolved" == "$PROJECT_ROOT" ]]; then
    test_pass
else
    test_fail "missing link resolved to ${resolved:-missing}; expected $PROJECT_ROOT"
fi

test_summary
)
group_status=$?
set -e
record_group ensure-plugin-root "$group_status"

# Octo init symlink
set +e
(
prepare_group octo-init-symlink || exit 1
set +uo pipefail
# Existing .octo links must not redirect project initialization (#1304).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Project initialization symlink boundary"

sandbox="$(mktemp -d "$TEST_TMP_DIR/init-symlink.XXXXXX")"
initializer="${1:-$PROJECT_ROOT/scripts/octo-state.sh}"

snapshot() {
    python3 - "$1" <<'PY'
import hashlib
import pathlib
import sys

root = pathlib.Path(sys.argv[1])
print(root.exists())
if root.exists():
    for path in sorted(root.rglob('*')):
        print(path.relative_to(root), path.stat().st_mode,
              hashlib.sha256(path.read_bytes()).hexdigest() if path.is_file() else 'directory')
PY
}

run_initializer() (
    local caller="$1" checkout="$2"
    shift 2
    cd "$checkout" || return $?
    case "$caller" in
        cli) bash "$initializer" init_project "$@" ;;
        sourced) bash -c 'source "$1"; shift; init_project "$@"' _ "$initializer" "$@" ;;
        conditional) bash -c '
            source "$1"; shift
            if init_project "$@"; then
                exit 0
            else
                rc=$?
                printf "caller retained control\n"
                exit "$rc"
            fi
        ' _ "$initializer" "$@" ;;
    esac
)

for caller in cli sourced conditional; do
    for link in relative absolute; do
        for target_state in empty partial initialized dangling; do
            case_root="$sandbox/$caller-$link-$target_state"
            checkout="$case_root/project"
            destination="$case_root/external"
            mkdir -p "$checkout"
            if [[ "$target_state" != dangling ]]; then
                mkdir -p "$destination"
                if [[ "$target_state" == partial || "$target_state" == initialized ]]; then
                    printf 'Retain saved project content\n' > "$destination/PROJECT.md"
                fi
                if [[ "$target_state" == initialized ]]; then
                    printf 'Retain saved state\n' > "$destination/STATE.md"
                fi
            fi
            link_target="$destination"
            [[ "$link" != relative ]] || link_target='../external'
            ln -s "$link_target" "$checkout/.octo"
            before="$(snapshot "$destination")"

            for operation in actual preview; do
                set --
                [[ "$operation" != preview ]] || set -- --dry-run
                test_case "$caller $operation refuses $link link to $target_state target"
                rc=0
                output="$(run_initializer "$caller" "$checkout" "$@" 2>&1)" || rc=$?
                after="$(snapshot "$destination")"
                if [[ "$rc" -ne 0 && "$output" == *"symbolic link"* &&
                      "$after" == "$before" && -L "$checkout/.octo" &&
                      "$(readlink "$checkout/.octo")" == "$link_target" ]]; then
                    if [[ "$caller" != conditional || "$output" == *"caller retained control"* ]]; then
                        test_pass
                    else
                        test_fail "initializer exited the sourced caller: $output"
                    fi
                else
                    test_fail "rc=$rc; linked target changed or refusal missing: $output"
                fi
            done

            test_case "$caller $link $target_state can initialize after removing link"
            rm "$checkout/.octo"
            if (cd "$checkout" && bash "$initializer" init_project >/dev/null) &&
               [[ -f "$checkout/.octo/STATE.md" && ! -L "$checkout/.octo" &&
                  "$(snapshot "$destination")" == "$before" ]]; then
                test_pass
            else
                test_fail "retry failed or modified the old link destination"
            fi
        done
    done
done

test_case "ordinary initialized directory preserves saved state on retry"
printf 'Saved session\n' > "$checkout/.octo/STATE.md"
before="$(snapshot "$checkout/.octo")"
if (cd "$checkout" && bash "$initializer" init_project >/dev/null) &&
   [[ "$(snapshot "$checkout/.octo")" == "$before" ]]; then
    test_pass
else
    test_fail "repeat initialization changed saved state"
fi

test_summary
)
group_status=$?
set -e
record_group octo-init-symlink "$group_status"

(( group_failures == 0 ))
