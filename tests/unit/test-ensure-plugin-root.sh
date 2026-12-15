#!/usr/bin/env bash
set -euo pipefail

_c9_orig_pwd="$(pwd -P)"
_c9_suite_dir_arg="${BASH_SOURCE[0]%/*}"
[[ "$_c9_suite_dir_arg" == "${BASH_SOURCE[0]}" ]] && _c9_suite_dir_arg="."
case "$_c9_suite_dir_arg" in
    /*) ;;
    *) _c9_suite_dir_arg="${_c9_orig_pwd%/}/$_c9_suite_dir_arg" ;;
esac
_C9_SUITE_DIR="$(CDPATH='' cd -P -- "$_c9_suite_dir_arg" && pwd -P)"
unset _c9_orig_pwd _c9_suite_dir_arg

# shellcheck source=tests/helpers/c9-group-supervisor.sh
source "$_C9_SUITE_DIR/../helpers/c9-group-supervisor.sh"
c9_supervisor_init

# Ensure plugin root
c9_begin_group ensure-plugin-root
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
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

test_case "an adapter-only CLAUDE_PLUGIN_ROOT preserves a working stable link"
ADAPTER_ONLY_ROOT="$TEST_HOME/droid-adapter-cache"
mkdir -p "$ADAPTER_ONLY_ROOT/.factory-plugin" "$ADAPTER_ONLY_ROOT/commands"
rm -f "$TEST_HOME/.claude-octopus/plugin"
ln -s "$NEW_ROOT" "$TEST_HOME/.claude-octopus/plugin"
rc=0
HOME="$TEST_HOME" CLAUDE_PLUGIN_ROOT="$ADAPTER_ONLY_ROOT" DROID_PLUGIN_ROOT="$ADAPTER_ONLY_ROOT" \
    bash "$PROJECT_ROOT/scripts/helpers/ensure-plugin-root.sh" >/dev/null 2>&1 || rc=$?
resolved="$(cd "$TEST_HOME/.claude-octopus/plugin" 2>/dev/null && pwd -P || true)"
if [[ "$rc" -eq 0 && "$resolved" == "$NEW_ROOT_PHYSICAL" && -x "$TEST_HOME/.claude-octopus/plugin/scripts/orchestrate.sh" ]]; then
    test_pass
else
    test_fail "adapter-only CLAUDE_PLUGIN_ROOT broke stable link: rc=$rc resolved=${resolved:-missing} expected=$NEW_ROOT_PHYSICAL"
fi

test_case "an adapter-only CLAUDE_PLUGIN_ROOT repairs a missing link from the runtime checkout"
rm -f "$TEST_HOME/.claude-octopus/plugin"
rc=0
HOME="$TEST_HOME" CLAUDE_PLUGIN_ROOT="$ADAPTER_ONLY_ROOT" DROID_PLUGIN_ROOT="$ADAPTER_ONLY_ROOT" \
    bash "$PROJECT_ROOT/scripts/helpers/ensure-plugin-root.sh" >/dev/null 2>&1 || rc=$?
resolved="$(cd "$TEST_HOME/.claude-octopus/plugin" 2>/dev/null && pwd -P || true)"
if [[ "$rc" -eq 0 && "$resolved" == "$PROJECT_ROOT" && -x "$TEST_HOME/.claude-octopus/plugin/scripts/orchestrate.sh" ]]; then
    test_pass
else
    test_fail "adapter-only CLAUDE_PLUGIN_ROOT failed to repair missing link from runtime: rc=$rc resolved=${resolved:-missing}"
fi

# A partial checkout whose scripts/orchestrate.sh is a searchable directory
# passes a bare -x test. Without scripts/lib/plugin-root.sh the helper must
# fail instead of repointing a working stable link at that checkout.
PARTIAL_ROOT="$TEST_HOME/partial-checkout"
mkdir -p "$PARTIAL_ROOT/scripts/orchestrate.sh" "$PARTIAL_ROOT/scripts/helpers"
cp "$PROJECT_ROOT/scripts/helpers/ensure-plugin-root.sh" "$PARTIAL_ROOT/scripts/helpers/ensure-plugin-root.sh"

test_case "a partial checkout with a directory orchestrate.sh via CLAUDE_PLUGIN_ROOT fails and preserves the stable link"
rm -f "$TEST_HOME/.claude-octopus/plugin"
ln -s "$NEW_ROOT" "$TEST_HOME/.claude-octopus/plugin"
rc=0
HOME="$TEST_HOME" CLAUDE_PLUGIN_ROOT="$PARTIAL_ROOT" \
    bash "$PARTIAL_ROOT/scripts/helpers/ensure-plugin-root.sh" >/dev/null 2>&1 || rc=$?
resolved="$(cd "$TEST_HOME/.claude-octopus/plugin" 2>/dev/null && pwd -P || true)"
if [[ "$rc" -ne 0 && "$resolved" == "$NEW_ROOT_PHYSICAL" && -f "$TEST_HOME/.claude-octopus/plugin/scripts/orchestrate.sh" ]]; then
    test_pass
else
    test_fail "directory orchestrate.sh via CLAUDE_PLUGIN_ROOT: rc=$rc resolved=${resolved:-missing} expected non-zero and $NEW_ROOT_PHYSICAL"
fi

test_case "direct invocation from a partial checkout with a directory orchestrate.sh fails and preserves the stable link"
rm -f "$TEST_HOME/.claude-octopus/plugin"
ln -s "$NEW_ROOT" "$TEST_HOME/.claude-octopus/plugin"
rc=0
env -u CLAUDE_PLUGIN_ROOT "HOME=${TEST_HOME}" \
    bash "$PARTIAL_ROOT/scripts/helpers/ensure-plugin-root.sh" >/dev/null 2>&1 || rc=$?
resolved="$(cd "$TEST_HOME/.claude-octopus/plugin" 2>/dev/null && pwd -P || true)"
if [[ "$rc" -ne 0 && "$resolved" == "$NEW_ROOT_PHYSICAL" && -f "$TEST_HOME/.claude-octopus/plugin/scripts/orchestrate.sh" ]]; then
    test_pass
else
    test_fail "directory orchestrate.sh via direct invocation: rc=$rc resolved=${resolved:-missing} expected non-zero and $NEW_ROOT_PHYSICAL"
fi

test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group ensure-plugin-root "$group_pid"
set -e

# Octo init symlink
c9_begin_group octo-init-symlink
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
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
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group octo-init-symlink "$group_pid"
set -e

# C9 shared group supervisor contracts
c9_begin_group c9-group-supervisor
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group c9-group-supervisor || exit 1
set +uo pipefail
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
HELPER="$SCRIPT_DIR/../helpers/c9-group-supervisor.sh"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "C9 Group Supervisor"

test_case "relative TMPDIR='-' resolves without OLDPWD lookup"
dash_cwd="$TEST_TMP_DIR/dash-cwd"
mkdir -p "$dash_cwd"
if (
    cd "$dash_cwd"
    env -i PATH="$PATH" TMPDIR="-" "$BASH" -c '
        set -euo pipefail
        source "$1"
        c9_supervisor_init
        [[ "$suite_tmp" == "$2"/-/octo-suite.* && -d "$suite_tmp" ]]
    ' _ "$HELPER" "$(cd "$dash_cwd" && pwd -P)"
) && [[ -d "$dash_cwd/-" ]] && [[ -z "$(find "$dash_cwd/-" -mindepth 1 -maxdepth 1 2>/dev/null)" ]]; then
    test_pass
else
    test_fail "TMPDIR=- failed to resolve or leaked suite_tmp"
fi

test_case "cleanup failure fails the suite without discarding a passing group"
if out="$(OCTO_C9_PYTHON=/nonexistent-python-for-c9-test TMPDIR="$TEST_TMP_DIR" "$BASH" -c '
    set -euo pipefail
    source "$1"
    c9_supervisor_init
    c9_begin_group pass-then-bad-cleanup
    set +e
    set -m
    (
        export OCTO_C9_GROUP_TAG="$group_tag"
        prepare_group pass-then-bad-cleanup || exit 1
        exit 0
    ) </dev/null &
    group_pid=$!
    group_pgid=$group_pid
    set +m
    c9_finish_group pass-then-bad-cleanup "$group_pid"
    set -e
    (( group_failures == 0 ))
' _ "$HELPER" 2>&1)"; then
    test_fail "missing python3 cleanup helper unexpectedly passed: $out"
elif grep -Fq "Test group pass-then-bad-cleanup cleanup failed" <<< "$out"; then
    test_pass
else
    test_fail "missing expected cleanup failure diagnostic: $out"
fi

test_case "first SIGTERM during EXIT cleanup still terminates by SIGTERM"
marker="$TEST_TMP_DIR/cleanup-ready"
set +e
TMPDIR="$TEST_TMP_DIR" "$BASH" -c '
    set -euo pipefail
    _marker="$2"
    source "$1"
    c9_supervisor_init
    _c9_remove_dir() {
        printf ready > "$_marker"
        sleep 0.4
        rm -rf -- "$1" 2>/dev/null || :
    }
    exit 0
' _ "$HELPER" "$marker" &
cleanup_pid=$!
tries=0
while [[ ! -f "$marker" && "$tries" -lt 100 ]]; do
    sleep 0.02
    tries=$((tries + 1))
done
kill -TERM "$cleanup_pid" 2>/dev/null || true
wait "$cleanup_pid"
cleanup_rc=$?
set -e
if [[ -f "$marker" && "$cleanup_rc" -eq 143 ]]; then
    test_pass
else
    test_fail "expected exit 143 when SIGTERM hits EXIT cleanup (marker=$(test -f "$marker" && echo yes || echo no) rc=$cleanup_rc)"
fi

test_case "PID-directed SIGTERM reaps env -i child via dedicated process group"
child_pid_file="$TEST_TMP_DIR/envi-child.pid"
set +e
TMPDIR="$TEST_TMP_DIR" "$BASH" -c '
    set -euo pipefail
    source "$1"
    c9_supervisor_init
    c9_begin_group envi-reap
    set +e
    set -m
    (
        export OCTO_C9_GROUP_TAG="$group_tag"
        prepare_group envi-reap || exit 1
        env -i PATH="$PATH" "$3" -c '\''trap "" TERM; printf "%s\n" "$$" > "$1"; sleep 30'\'' _ "$2"
    ) </dev/null &
    group_pid=$!
    group_pgid=$group_pid
    set +m
    c9_finish_group envi-reap "$group_pid"
    set -e
' _ "$HELPER" "$child_pid_file" "$BASH" &
suite_pid=$!
tries=0
while [[ ! -s "$child_pid_file" && "$tries" -lt 100 ]]; do
    sleep 0.02
    tries=$((tries + 1))
done
child_pid="$(cat "$child_pid_file" 2>/dev/null || true)"
kill -TERM "$suite_pid" 2>/dev/null || true
wait "$suite_pid"
suite_rc=$?
set -e
child_alive=no
if [[ -n "$child_pid" ]] && kill -0 "$child_pid" 2>/dev/null; then
    child_alive=yes
    kill -KILL "$child_pid" 2>/dev/null || true
fi
if [[ -n "$child_pid" && "$suite_rc" -eq 143 && "$child_alive" == "no" ]]; then
    test_pass
else
    test_fail "expected env -i child reaped and rc=143 (child_pid=${child_pid:-empty} alive=$child_alive rc=$suite_rc)"
fi

test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group c9-group-supervisor "$group_pid"
set -e

(( group_failures == 0 ))
