#!/usr/bin/env bash
set -euo pipefail

# Consolidated runtime suite: flow-parallel worktree isolation and wave gate contracts.
# Each group below is a former standalone suite with its cases unchanged. The
# wrapper reruns this file once per group (--octo-group NAME) in a fresh Bash
# whose SIGINT and SIGQUIT are reset to SIG_DFL, so signal, timeout and
# cancellation contracts see the dispositions of a directly launched suite.
#
# Groups, each formerly tests/unit/test-<group>.sh:
#   flow-parallel-worktree-isolation
#   flow-parallel-wave-gates
#   worktree-bg-isolation

octo_groups=(flow-parallel-worktree-isolation flow-parallel-wave-gates worktree-bg-isolation)

if [[ "${1:-}" == --octo-group && $# -eq 2 ]]; then
octo_group="$2"
set --
set +euo pipefail
case "$octo_group" in
flow-parallel-worktree-isolation)
# flow-parallel renders one launch.sh per work package and runs them concurrently.
# The template used to reuse the session branch, so `git worktree add <dir>
# <current-branch>` succeeded for the first package and failed for every other
# one — git refuses to check a branch out in two worktrees, and the retry arm
# only covered an already-existing directory, so packages 2..N exited 1 before
# their agent ever started. It also ran under `set -e` with `EXIT_CODE=$?` after
# the agent call, so a non-zero `claude -p` aborted the script before exit-code
# and .done were written and the orchestrator's monitor waited out the whole
# wave timeout. Finally it force-removed the worktree unconditionally, on the
# claim that "changes are in output.md not the worktree", which destroyed the
# diff of every package that actually edited files.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=/dev/null
source "$SCRIPT_DIR/../helpers/test-framework.sh"
# Hook-provided Git variables must not redirect operations into a real repo.
while IFS= read -r git_var; do unset "$git_var"; done < <(git rev-parse --local-env-vars)
test_suite "flow-parallel worktree isolation"

SKILL_FILES=(
    "$(resolve_claude_skill_path flow-parallel)"
    "$PROJECT_ROOT/skills/flow-parallel/SKILL.md"
    "$PROJECT_ROOT/codex-skills/flow-parallel/SKILL.md"
)

# Helper: return SKILL.md plus sibling references/reference.md if present.
skill_bundle_files() {
    local skill="$1"
    local ref
    ref="$(dirname "$skill")/references/reference.md"
    printf '%s\n' "$skill"
    [[ -f "$ref" ]] && printf '%s\n' "$ref"
}

# Run the shipped validation block in a fresh shell for each artifact.
for skill in "${SKILL_FILES[@]}"; do
    gate="$TEST_TMP_DIR/wbs-gate.sh"
    awk '/^# Validate WBS was created$/{grab=1} grab && /^```$/{exit} grab' $(skill_bundle_files "$skill") > "$gate"
    fixture="$TEST_TMP_DIR/wbs"
    mkdir -p "$fixture/.octo/parallel"
    wbs="$fixture/.octo/parallel/wbs.json"
    rm -f "$wbs"

    for state in missing malformed invalid-utf8 NaN Infinity -Infinity null missing-packages object-packages \
        empty-packages non-object-package missing-id malformed-id duplicate-id dependency-string \
        dependency-empty-string dependency-null dependency-number dependency-object dependency-list-number \
        dependency-list-invalid-id dependency-empty-list valid; do
        test_case "${skill#"$PROJECT_ROOT"/} WBS validation with $state input"
        case "$state" in
            missing) expected=1; message='WBS validation: FAILED - file not found' ;;
            malformed)
                printf '{broken\n' > "$wbs"
                expected=1
                message='WBS validation: FAILED - could not read valid JSON'
                ;;
            invalid-utf8)
                printf '{"task":"\377","work_packages":[]}\n' > "$wbs"
                expected=1
                message='WBS validation: FAILED - could not read valid JSON'
                ;;
            NaN|Infinity|-Infinity)
                printf '{"estimate":%s,"work_packages":[{"id":"WP-1"}]}\n' "$state" > "$wbs"
                expected=1
                message='WBS validation: FAILED - could not read valid JSON'
                ;;
            null|missing-packages|object-packages|empty-packages)
                case "$state" in
                    null) printf '%s\n' 'null' ;;
                    missing-packages) printf '%s\n' '{}' ;;
                    object-packages) printf '%s\n' '{"work_packages":{"id":"WP-1"}}' ;;
                    empty-packages) printf '%s\n' '{"work_packages":[]}' ;;
                esac > "$wbs"
                expected=1
                message='WBS validation: FAILED - work_packages must be a nonempty list'
                ;;
            non-object-package|missing-id|malformed-id)
                case "$state" in
                    non-object-package) printf '%s\n' '{"work_packages":["WP-1"]}' ;;
                    missing-id) printf '%s\n' '{"work_packages":[{}]}' ;;
                    malformed-id) printf '%s\n' '{"work_packages":[{"id":"WP-0"}]}' ;;
                esac > "$wbs"
                expected=1
                message='WBS validation: FAILED - each work package needs a WP-N ID'
                ;;
            duplicate-id)
                printf '%s\n' '{"work_packages":[{"id":"WP-1"},{"id":"WP-1"}]}' > "$wbs"
                expected=1
                message='WBS validation: FAILED - duplicate package ID WP-1'
                ;;
            dependency-*)
                case "$state" in
                    dependency-string) dependencies='"WP-1"' ;;
                    dependency-empty-string) dependencies='""' ;;
                    dependency-null) dependencies=null ;;
                    dependency-number) dependencies=1 ;;
                    dependency-object) dependencies='{"WP-1":true}' ;;
                    dependency-list-number) dependencies='[1]' ;;
                    dependency-list-invalid-id) dependencies='["WP-0"]' ;;
                    dependency-empty-list) dependencies='[]' ;;
                esac
                printf '{"work_packages":[{"id":"WP-1"},{"id":"WP-2","dependencies":%s}]}\n' \
                    "$dependencies" > "$wbs"
                if [[ "$state" == dependency-empty-list ]]; then
                    expected=0
                    message='WBS validation: PASSED'
                else
                    expected=1
                    message='WBS validation: FAILED - WP-2 dependencies must be a list of WP-N IDs'
                fi
                ;;
            valid)
                printf '%s\n' '{"work_packages":[{"id":"WP-1"},{"id":"WP-2","dependencies":["WP-1"]}]}' > "$wbs"
                expected=0
                message='WBS validation: PASSED'
                ;;
        esac
        rc=0
        (cd "$fixture" && bash "$gate") > "$fixture/stdout" 2> "$fixture/stderr" || rc=$?
        actual_file="$fixture/stdout"
        empty_file="$fixture/stderr"
        if [[ "$expected" == 1 ]]; then
            actual_file="$fixture/stderr"
            empty_file="$fixture/stdout"
        fi
        if [[ "$rc" == "$expected" && "$(cat "$actual_file")" == "$message" && ! -s "$empty_file" ]]; then
            test_pass
        else
            test_fail "expected rc=$expected and $message, got rc=$rc: $(cat "$fixture/stdout" "$fixture/stderr")"
        fi
    done
done

# Run the shipped wave assignment with a serializer that writes part of the
# plan before the output fails, independently of platform file-limit signals.
for skill in "${SKILL_FILES[@]}" "$PROJECT_ROOT/portable-skills/flow-parallel/SKILL.md" \
    "$PROJECT_ROOT/adapters/factory/skills/flow-parallel/SKILL.md"; do
    gate="$TEST_TMP_DIR/wbs-waves.sh"
    awk '/^python3 .*DEPEOF/{grab=1} grab{print} grab && /^DEPEOF$/{exit}' $(skill_bundle_files "$skill") > "$gate"
    fixture=$(mktemp -d "$TEST_TMP_DIR/wbs-waves.XXXXXX")
    mkdir -p "$fixture/.octo/parallel"
    wbs="$fixture/.octo/parallel/wbs.json"
    jq -n '{
        task: "Keep the existing task description",
        work_packages: [{id: "WP-1"}, {id: "WP-2", dependencies: ["WP-1"]}]
    }' > "$fixture/original.json"
    cp "$fixture/original.json" "$wbs"
    chmod 640 "$wbs"

    test_case "${skill#"$PROJECT_ROOT"/} preserves the WBS when wave assignment cannot write"
    if (
        cd "$fixture" || exit 1
        python3() {
            {
                cat <<'PY_PARTIAL_WRITE'
import errno
import json

def partial_write(document, output, **options):
    output.write("{")
    raise OSError(errno.ENOSPC, "injected partial write")

json.dump = partial_write
PY_PARTIAL_WRITE
                cat
            } | command python3 "$@"
        }
        # shellcheck source=/dev/null
        source "$gate"
    ) > "$fixture/stdout" 2> "$fixture/stderr"; then
        test_fail "wave assignment returned success after a failed write"
    elif ! cmp -s "$fixture/original.json" "$wbs"; then
        test_fail "wave assignment damaged the previous WBS"
    elif ! grep -Eq 'could not save wave assignments: .*injected partial write' "$fixture/stderr"; then
        test_fail "wave assignment did not report the write failure: $(cat "$fixture/stderr")"
    elif [[ -n "$(find "$fixture/.octo/parallel" -name '.wbs.*' -print)" ]]; then
        test_fail "wave assignment left an incomplete staged file"
    else
        test_pass
    fi

    test_case "${skill#"$PROJECT_ROOT"/} publishes dependency waves on retry"
    if (cd "$fixture" && bash "$gate") > "$fixture/stdout" 2> "$fixture/stderr" &&
        jq -e '[.work_packages[].wave] == [1, 2] and .task == "Keep the existing task description"' "$wbs" >/dev/null &&
        [[ -n "$(find "$wbs" -perm 640 -print)" ]]; then
        test_pass
    else
        test_fail "wave assignment did not publish both dependency waves"
    fi

    test_case "${skill#"$PROJECT_ROOT"/} preserves both names of a linked WBS"
    cp "$fixture/original.json" "$wbs"
    alias_path="$fixture/linked-wbs.json"
    ln "$wbs" "$alias_path"
    if (cd "$fixture" && bash "$gate") > "$fixture/stdout" 2> "$fixture/stderr"; then
        test_fail "wave assignment accepted a shared WBS inode"
    elif [[ "$wbs" -ef "$alias_path" ]] &&
        cmp -s "$fixture/original.json" "$wbs" &&
        grep -Fq 'saved WBS must have a single hard link' "$fixture/stderr"; then
        test_pass
    else
        test_fail "wave assignment did not preserve the linked WBS and explain the refusal"
    fi
    rm -f -- "$alias_path"

    jq '.task = "A newer task description"' "$fixture/original.json" > "$fixture/newer.json"
    for change in mode contents replacement; do
        cp "$fixture/original.json" "$wbs"
        chmod 640 "$wbs"
        cp "$fixture/newer.json" "$fixture/replacement.json"
        expected_plan="$fixture/newer.json"
        expected_mode=640
        if [[ "$change" == mode ]]; then
            expected_plan="$fixture/original.json"
            expected_mode=600
        elif [[ "$change" == replacement ]]; then
            chmod 640 "$fixture/replacement.json"
        fi
        test_case "${skill#"$PROJECT_ROOT"/} keeps a concurrent WBS change ($change)"
        if (
            cd "$fixture" || exit 1
            export WBS_TEST_CHANGE="$change"
            python3() {
                {
                    cat <<'PY_CHANGE_PLAN'
import json
import os
from pathlib import Path

dump = json.dump
def change_plan(document, output, **options):
    dump(document, output, **options)
    plan = Path('.octo/parallel/wbs.json')
    change = os.environ['WBS_TEST_CHANGE']
    if change == 'mode':
        plan.chmod(0o600)
    elif change == 'contents':
        plan.write_bytes(Path('newer.json').read_bytes())
    else:
        Path('replacement.json').replace(plan)

json.dump = change_plan
PY_CHANGE_PLAN
                    cat
                } | command python3 "$@"
            }
            # shellcheck source=/dev/null
            source "$gate"
        ) > "$fixture/stdout" 2> "$fixture/stderr"; then
            test_fail "wave assignment returned success after a concurrent $change change"
        elif grep -Fq 'saved WBS changed during wave assignment' "$fixture/stderr" &&
            cmp -s "$expected_plan" "$wbs" &&
            [[ -n "$(find "$wbs" -perm "$expected_mode" -print)" ]] &&
            [[ -z "$(find "$fixture/.octo/parallel" -name '.wbs.*' -print)" ]]; then
            test_pass
        else
            test_fail "wave assignment did not retain the newer WBS and clean up staging"
        fi
    done

    for failure in no-xattrs denied-xattrs cleanup; do
        cp "$fixture/original.json" "$wbs"
        test_case "${skill#"$PROJECT_ROOT"/} reports the WBS save accurately ($failure)"
        if (
            cd "$fixture" || exit 1
            export WBS_TEST_FAILURE="$failure"
            python3() {
                {
                    cat <<'PY_SAVE_FAILURE'
import errno
import os
import tempfile

failure = os.environ['WBS_TEST_FAILURE']
if failure == 'cleanup':
    cleanup = tempfile.TemporaryDirectory.cleanup
    def fail_cleanup(directory):
        cleanup(directory)
        raise OSError('injected cleanup failure')
    tempfile.TemporaryDirectory.cleanup = fail_cleanup
else:
    def list_attributes(path):
        code = errno.ENOTSUP if failure == 'no-xattrs' else errno.EACCES
        raise OSError(code, 'injected xattr listing failure')
    os.listxattr = list_attributes
PY_SAVE_FAILURE
                    cat
                } | command python3 "$@"
            }
            # shellcheck source=/dev/null
            source "$gate"
        ) > "$fixture/stdout" 2> "$fixture/stderr"; then
            if [[ "$failure" != denied-xattrs ]] &&
                jq -e '[.work_packages[].wave] == [1, 2]' "$wbs" >/dev/null &&
                { [[ "$failure" != cleanup ]] || grep -Fq 'saved wave assignments but could not clean up' "$fixture/stderr"; }; then
                test_pass
            else
                test_fail "wave assignment reported success without the expected saved plan and diagnostics"
            fi
        elif [[ "$failure" == denied-xattrs ]] && cmp -s "$fixture/original.json" "$wbs" &&
            grep -Eq 'could not save wave assignments: .*injected xattr listing failure' "$fixture/stderr"; then
            test_pass
        else
            test_fail "unexpected wave assignment failure: $(cat "$fixture/stderr")"
        fi
    done

    if command -v setfacl >/dev/null && command -v getfacl >/dev/null &&
        setfacl -m d:u:65534:r-- "$(dirname "$wbs")" 2>/dev/null; then
        test_case "${skill#"$PROJECT_ROOT"/} retains the existing WBS access ACL"
        getfacl -cp "$wbs" > "$fixture/acl.before"
        if (cd "$fixture" && bash "$gate") > "$fixture/stdout" 2> "$fixture/stderr" &&
            getfacl -cp "$wbs" > "$fixture/acl.after" &&
            cmp -s "$fixture/acl.before" "$fixture/acl.after"; then
            test_pass
        else
            test_fail "wave assignment changed the WBS access ACL"
        fi
    fi
done

# Step 5 must fail in a plain shell before the workflow launches workers.
for skill in "${SKILL_FILES[@]}"; do
    gate="$TEST_TMP_DIR/instructions-gate.sh"
    awk '/^# Read the declared IDs so gaps in numbering do not change which workers are checked\.$/{grab=1} grab && /^```$/{exit} grab' $(skill_bundle_files "$skill") > "$gate"
    for state in missing-wbs malformed-wbs empty-packages missing-instructions missing-launch complete sparse-complete sparse-missing-launch; do
        test_case "${skill#"$PROJECT_ROOT"/} instruction validation with $state"
        fixture="$TEST_TMP_DIR/instructions-$state"
        parallel="$fixture/.octo/parallel"
        mkdir -p "$parallel/WP-1" "$parallel/WP-2"
        printf '%s\n' '{"work_packages":[{"id":"WP-1"},{"id":"WP-2"}]}' > "$parallel/wbs.json"
        touch "$parallel/WP-1/instructions.md" "$parallel/WP-1/launch.sh"
        touch "$parallel/WP-2/instructions.md" "$parallel/WP-2/launch.sh"
        expected=1
        case "$state" in
            missing-wbs) rm "$parallel/wbs.json" ;;
            malformed-wbs) printf '{broken\n' > "$parallel/wbs.json" ;;
            empty-packages) printf '%s\n' '{"work_packages":[]}' > "$parallel/wbs.json" ;;
            missing-instructions) rm "$parallel/WP-2/instructions.md" ;;
            missing-launch) rm "$parallel/WP-2/launch.sh" ;;
            complete) expected=0 ;;
            sparse-complete|sparse-missing-launch)
                printf '%s\n' '{"work_packages":[{"id":"WP-4"},{"id":"WP-1"}]}' > "$parallel/wbs.json"
                mkdir -p "$parallel/WP-4"
                touch "$parallel/WP-4/instructions.md"
                if [[ "$state" == sparse-complete ]]; then
                    touch "$parallel/WP-4/launch.sh"
                    rm "$parallel/WP-2/launch.sh"
                    expected=0
                fi
                ;;
        esac
        rc=0
        output="$(cd "$fixture" && bash "$gate" 2>&1)" || rc=$?
        if [[ "$rc" == "$expected" ]] &&
           { [[ "$expected" == 0 && "$output" == *"PASSED (2 work packages)"* ]] ||
             [[ "$expected" == 1 && "$output" == *"FAILED"* && "$output" != *"PASSED"* ]]; }; then
            test_pass
        else
            test_fail "expected rc=$expected and corresponding validation result, got rc=$rc: $output"
        fi
    done
done

# The launch template lives in a fenced heredoc inside the skill. Render it the
# way the orchestrator does rather than re-stating it here, so the test tracks
# the shipped text.
extract_launch_template() {
    # Read the authored heredoc so the test exercises the shipped launcher.
    awk '/^cat > "\.octo\/parallel\/WP-N\/launch\.sh" << .LAUNCHEOF.$/ {grab=1; next}
         grab && /^LAUNCHEOF$/ {exit}
         grab {print}' $(skill_bundle_files "$1")
}

render_launch() {
    # Substitute the package's explicit project, branch, and base ref.
    local skill="$1" root="$2" wp_id="$3" branch="$4" base="$5" out="$6"
    base="$(git -C "$root" rev-parse --verify "$base^{commit}")" || return 1
    extract_launch_template "$skill" \
        | sed -e "s|<absolute-project-root-path>|$root|g" \
              -e "s|WP_ID=\"WP-N\"|WP_ID=\"$wp_id\"|" \
              -e "s|<wp-branch-name>|$branch|g" \
              -e "s|<base-ref>|$base|g" > "$out"
    chmod +x "$out"
}

test_case "the launch template is extractable from each skill copy"
missing=""
for f in "${SKILL_FILES[@]}"; do
    [[ -s "$f" ]] || { missing="$missing ${f#"$PROJECT_ROOT"/}"; continue; }
    [[ -n "$(extract_launch_template "$f")" ]] || missing="$missing ${f#"$PROJECT_ROOT"/}"
done
if [[ -z "$missing" ]]; then test_pass; else test_fail "no launch template in:$missing"; fi

test_case "no copy pins work packages to the session branch"
bad=""
for f in "${SKILL_FILES[@]}"; do
    tpl="$(extract_launch_template "$f")"
    grep -q 'CURRENT_BRANCH' <<< "$tpl" && bad="$bad ${f#"$PROJECT_ROOT"/}(CURRENT_BRANCH)"
    grep -q 'WP_BRANCH' <<< "$tpl" || bad="$bad ${f#"$PROJECT_ROOT"/}(no WP_BRANCH)"
done
if [[ -z "$bad" ]]; then test_pass; else test_fail "session-branch reuse:$bad"; fi

test_case "no copy aborts before recording exit-code and .done"
bad=""
for f in "${SKILL_FILES[@]}"; do
    tpl="$(extract_launch_template "$f")"
    grep -qE '^set -e' <<< "$tpl" && bad="$bad ${f#"$PROJECT_ROOT"/}(set -e)"
done
if [[ -z "$bad" ]]; then test_pass; else test_fail "agent failure can skip the markers:$bad"; fi

# --- behavioural cases, against a throwaway repo and a stub agent -------------

FIXTURE="$TEST_TMP_DIR/repo"
STUB_BIN="$TEST_TMP_DIR/bin"
PLUGIN_DIR="$TEST_TMP_DIR/installed octopus"
PLUGIN_FIXTURE="$TEST_TMP_DIR/octopus link"
mkdir -p "$FIXTURE" "$STUB_BIN" "$PLUGIN_DIR/.claude-plugin"
cp "$PROJECT_ROOT/.claude-plugin/plugin.json" "$PLUGIN_DIR/.claude-plugin/plugin.json"
ln -s "$PLUGIN_DIR" "$PLUGIN_FIXTURE"
PLUGIN_PHYSICAL="$(cd "$PLUGIN_DIR" && pwd -P)"
unset CLAUDE_PLUGIN_ROOT
export CODEX_PLUGIN_ROOT="$PLUGIN_FIXTURE"

git -C "$FIXTURE" init --quiet -b main
git -C "$FIXTURE" config user.email octo@example.com
git -C "$FIXTURE" config user.name "Octo Test"
printf 'seed\n' > "$FIXTURE/seed.txt"
git -C "$FIXTURE" add seed.txt
git -C "$FIXTURE" commit --quiet -m "seed"
# The session branch is checked out, exactly as it is when the skill runs.
git -C "$FIXTURE" checkout --quiet -b session/in-progress

make_stub() {
    # Replace the billed agent with deterministic fixture behavior.
    cat > "$STUB_BIN/claude" <<SH
#!/usr/bin/env bash
cat > /dev/null
$1
SH
    chmod +x "$STUB_BIN/claude"
}

run_package() {
    # Render and run a package without a live provider or user registry.
    local wp_id="$1" branch="$2" dir="$TEST_TMP_DIR/$1" root="${3:-$FIXTURE}" base="${4:-main}"
    local skill="${5:-${SKILL_FILES[0]}}"
    mkdir -p "$dir"
    printf 'do the thing\n' > "$dir/instructions.md"
    render_launch "$skill" "$root" "$wp_id" "$branch" "$base" "$dir/launch.sh"
    ( PATH="$STUB_BIN:$PATH" HOME="$TEST_TMP_DIR/home" bash "$dir/launch.sh" ) >/dev/null 2>&1 || true
}

test_case "Claude and Codex launchers load the selected Octopus plugin explicitly"
make_stub 'printf "%s\n" "$@"'
for index in "${!SKILL_FILES[@]}"; do
    skill="${SKILL_FILES[$index]}"
    wp="WP-PLUGIN-$index"
    case "$skill" in
        */.claude/skills/*)
            CLAUDE_PLUGIN_ROOT="$PLUGIN_FIXTURE" CODEX_PLUGIN_ROOT="$TEST_TMP_DIR/missing" \
                run_package "$wp" "octo/$wp" "$FIXTURE" main "$skill"
            ;;
        *)
            run_package "$wp" "octo/$wp" "$FIXTURE" main "$skill"
            ;;
    esac
    if [[ "$(cat "$TEST_TMP_DIR/$wp/output.md" 2>/dev/null)" == "-p"$'\n'"--plugin-dir"$'\n'"$PLUGIN_PHYSICAL" ]]; then
        test_pass
    else
        test_fail "launch did not pass the selected plugin root as one argument: $skill"
    fi
done

test_case "a missing or unrelated plugin fails before worker launch"
WRONG_PLUGIN="$TEST_TMP_DIR/unrelated"
mkdir -p "$WRONG_PLUGIN/.claude-plugin"
printf '{"name":"unrelated"}\n' > "$WRONG_PLUGIN/.claude-plugin/plugin.json"
make_stub 'echo AGENT_RAN'
for plugin_root in "$TEST_TMP_DIR/missing" "$WRONG_PLUGIN"; do
    wp="WP-BAD-PLUGIN-${plugin_root##*/}"
    CODEX_PLUGIN_ROOT="$plugin_root" run_package "$wp" "octo/$wp"
    dir="$TEST_TMP_DIR/$wp"
    if [[ "$(cat "$dir/exit-code" 2>/dev/null)" == 1 && -e "$dir/.done" && ! -e "$dir/output.md" ]] &&
       ! git -C "$FIXTURE" show-ref --verify --quiet "refs/heads/octo/$wp"; then
        test_pass
    else
        test_fail "invalid plugin allowed a worker or branch to start: $plugin_root"
    fi
done

test_case "workers refuse a mutable base before starting an agent"
make_stub 'echo AGENT_RAN'
for skill in "${SKILL_FILES[@]}"; do
    dir="$TEST_TMP_DIR/mutable-base"
    mkdir -p "$dir"
    printf 'inert instructions\n' > "$dir/instructions.md"
    render_launch "$skill" "$FIXTURE" WP-MUTABLE octo/wp-mutable main "$dir/launch.sh"
    frozen="$(git -C "$FIXTURE" rev-parse main)"
    sed "s/$frozen/main/g" "$dir/launch.sh" > "$dir/mutable.sh"
    code=0
    ( HOME="$TEST_TMP_DIR/home" PATH="$STUB_BIN:$PATH" bash "$dir/mutable.sh" ) > "$dir/result" 2>&1 || code=$?
    if [[ "$code" == 1 && "$(cat "$dir/exit-code" 2>/dev/null)" == 1 && -e "$dir/.done" ]] &&
       ! grep -q AGENT_RAN "$dir/result" && ! git -C "$FIXTURE" show-ref --verify --quiet refs/heads/octo/wp-mutable; then
        test_pass
    else
        test_fail "mutable base ran an agent or created a worker branch: $skill"
    fi
done

test_case "one frozen base survives ref advancement between worker launches"
for index in "${!SKILL_FILES[@]}"; do
    skill="${SKILL_FILES[$index]}"
    freeze="$(awk '/^# Freeze the selected base once/ {grab=1} grab && /^```$/ {exit} grab {print}' $(skill_bundle_files "$skill"))"
    frozen="$(cd "$FIXTURE" && BASE_REF=main bash -eu -c "$freeze")"
    frozen="${frozen#BASE_COMMIT=}"
    if [[ "$frozen" != "$(git -C "$FIXTURE" rev-parse main)" ]]; then
        test_fail "setup did not resolve the selected ref: $skill"
        continue
    fi
    make_stub 'git rev-parse HEAD'
    run_package "WP-FROZEN-$index-A" "octo/frozen-$index-a" "$FIXTURE" "$frozen" "$skill"
    git -C "$FIXTURE" commit --quiet --allow-empty -m "advance selected base"
    git -C "$FIXTURE" update-ref refs/heads/main HEAD
    run_package "WP-FROZEN-$index-B" "octo/frozen-$index-b" "$FIXTURE" "$frozen" "$skill"
    if [[ "$(cat "$TEST_TMP_DIR/WP-FROZEN-$index-A/output.md")" == "$frozen" &&
          "$(cat "$TEST_TMP_DIR/WP-FROZEN-$index-B/output.md")" == "$frozen" ]]; then
        test_pass
    else
        test_fail "workers started from different commits: $skill"
    fi
    git -C "$FIXTURE" update-ref refs/heads/main "$frozen"
done

test_case "a retry refuses a worktree that predates its frozen base"
stale_dir="$TEST_TMP_DIR/.octo-worktree-repo-WP-STALEBASE"
git -C "$FIXTURE" worktree add --quiet -b octo/stale-base "$stale_dir" main
make_stub 'echo AGENT_RAN'
run_package WP-STALEBASE octo/stale-base "$FIXTURE" session/in-progress
if [[ "$(cat "$TEST_TMP_DIR/WP-STALEBASE/exit-code")" == 1 &&
      -e "$TEST_TMP_DIR/WP-STALEBASE/.done" && ! -e "$TEST_TMP_DIR/WP-STALEBASE/output.md" ]] &&
   [[ "$(git -C "$stale_dir" rev-parse HEAD)" == "$(git -C "$FIXTURE" rev-parse main)" ]]; then
    test_pass
else
    test_fail "an incompatible retry ran an agent or changed the retained worktree"
fi

test_case "two packages each get their own worktree and branch"
make_stub 'printf "committed\n" > wp.txt; git add wp.txt; git commit --quiet -m "wp work"; echo done'
run_package WP-1 octo/wp-1
run_package WP-2 octo/wp-2
both_done=1
for wp in WP-1 WP-2; do
    [[ -f "$TEST_TMP_DIR/$wp/.done" ]] || both_done=0
    [[ "$(cat "$TEST_TMP_DIR/$wp/exit-code" 2>/dev/null)" == "0" ]] || both_done=0
done
branches="$(git -C "$FIXTURE" branch --list 'octo/wp-*' --format '%(refname:short)' | sort | tr '\n' ' ')"
if [[ "$both_done" -eq 1 && "$branches" == "octo/wp-1 octo/wp-2 " ]]; then
    test_pass
else
    test_fail "done=$both_done branches='$branches' (second package used to fail on the shared branch)"
fi

test_case "a committed package lands its commit and its worktree is reclaimed"
run_package WP-CLEAN octo/wp-clean
commits="$(git -C "$FIXTURE" rev-list --count main..octo/wp-clean 2>/dev/null || echo 0)"
registered="$(git -C "$FIXTURE" worktree list --porcelain)"
if [[ "$commits" == "1" && ! -d "$FIXTURE/../.octo-worktree-repo-WP-CLEAN" ]] &&
    ! grep -q '^branch refs/heads/octo/wp-clean$' <<< "$registered"; then
    test_pass
else
    test_fail "commits=$commits; committed package worktree or registration was not reclaimed"
fi

test_case "a retry retains an existing descendant branch instead of resetting it"
descendant="$(git -C "$FIXTURE" rev-parse octo/wp-clean)"
make_stub 'git rev-parse HEAD'
run_package WP-CLEAN octo/wp-clean
if [[ "$(cat "$TEST_TMP_DIR/WP-CLEAN/output.md")" == "$descendant" &&
      "$(git -C "$FIXTURE" rev-parse octo/wp-clean)" == "$descendant" &&
      "$(cat "$TEST_TMP_DIR/WP-CLEAN/exit-code")" == 0 ]]; then
    test_pass
else
    test_fail "retry discarded or rejected existing work after the shared base"
fi

mkdir -p "$PLUGIN_DIR/scripts"
cat > "$PLUGIN_DIR/scripts/agent-registry.sh" <<'REGISTRY_STUB'
#!/bin/bash
printf '%s\n' "$*" >> "$REGISTRY_LOG"
REGISTRY_STUB
chmod +x "$PLUGIN_DIR/scripts/agent-registry.sh"
for skill in "${SKILL_FILES[@]}" "$PROJECT_ROOT/portable-skills/flow-parallel/SKILL.md" \
    "$PROJECT_ROOT/adapters/factory/skills/flow-parallel/SKILL.md"; do
    for scenario in commit-count exit-code .done existing-marker failed-worker-commit-count failed-worker-exit-code failed-worker-marker wave-failed-worker-commit-count wave-failed-worker-exit-code wave-successful-worker-commit-count wave-worker-exit-code wave-failed-worker-invocation-exit-code; do
        worker_status=0
        blocked_file="$scenario"
        case "$scenario" in
            failed-worker-commit-count) worker_status=42; blocked_file=commit-count ;;
            failed-worker-exit-code) worker_status=42; blocked_file=exit-code ;;
            failed-worker-marker) worker_status=42; blocked_file=existing-marker ;;
            wave-failed-worker-commit-count) worker_status=42; blocked_file=commit-count ;;
            wave-failed-worker-exit-code) worker_status=42; blocked_file=exit-code ;;
            wave-successful-worker-commit-count) blocked_file=commit-count ;;
            wave-worker-exit-code) blocked_file=worker-exit-code ;;
            wave-failed-worker-invocation-exit-code) worker_status=42; blocked_file=worker-exit-code ;;
        esac
        expected_status=${worker_status}
        if [[ "$expected_status" == 0 ]]; then expected_status=1; fi
        test_case "${skill#"$PROJECT_ROOT"/} keeps committed work and status for $scenario"
        dir=$(mktemp -d "$TEST_TMP_DIR/completion.XXXXXX")
        wp="WP-${dir##*.}"
        printf 'do the thing\n' > "$dir/instructions.md"
        render_launch "$skill" "$FIXTURE" "$wp" "octo/$wp" main "$dir/launch.sh"
        expected_path="$dir/$blocked_file"
        obstruct="mkdir -- '$expected_path'"
        if [[ "$blocked_file" == existing-marker ]]; then
            expected_path="$dir/.done"
            obstruct="printf 'preserve me\\n' > '$expected_path'"
        fi
        launch_args=()
        if [[ "$scenario" == wave-* ]]; then
            invocation="${dir##*/}"
            mkdir -p "$FIXTURE/.octo/parallel/$invocation/.pending-$wp"
            launch_args=(--defer-cleanup "$invocation" "$(git -C "$FIXTURE" rev-parse main)")
        fi
        failure_message="cannot write ${expected_path##*/}"
        if [[ "$blocked_file" == worker-exit-code ]]; then
            expected_path="$FIXTURE/.octo/parallel/$invocation/.pending-$wp/worker-exit-code"
            obstruct="mkdir -- '$expected_path'"
            failure_message="cannot record the invocation exit code"
        fi
        make_stub "printf 'committed\\n' > wp.txt && git add wp.txt && git commit --quiet -m 'worker commit' && $obstruct || exit 97
exit $worker_status"
        rc=0
        PATH="$STUB_BIN:$PATH" HOME="$TEST_TMP_DIR/home" OCTO_ROOT="$PLUGIN_DIR" \
            REGISTRY_LOG="$dir/registry.log" \
            bash "$dir/launch.sh" ${launch_args[@]+"${launch_args[@]}"} > "$dir/stdout" 2> "$dir/stderr" || rc=$?
        retained="$TEST_TMP_DIR/.octo-worktree-repo-$wp"
        if [[ "$rc" == "$expected_status" && -f "$retained/wp.txt" ]] &&
            { [[ -d "$expected_path" ]] || [[ "$(cat "$expected_path")" == 'preserve me' ]]; } &&
            { [[ "$blocked_file" == exit-code ]] || [[ "$(cat "$dir/exit-code")" == "$expected_status" ]]; } &&
            [[ "$(git -C "$retained" rev-list --count main..HEAD)" == 1 ]] &&
            { [[ "$blocked_file" != worker-exit-code ]] || [[ -f "$dir/.done" && ! -s "$dir/.done" ]]; } &&
            grep -Fq "$failure_message" "$dir/stderr" &&
            grep -Fq "update $wp --status failed" "$dir/registry.log" &&
            ! grep -Fq -- '--status done' "$dir/registry.log"; then
            test_pass
        else
            test_fail "completion write failure returned $rc or lost its worktree or failure status"
        fi
    done
done
rm "$PLUGIN_DIR/scripts/agent-registry.sh"

# Observe the launcher evidence while Git cleanup is still running.
TEST_REAL_GIT="$(command -v git)"
export TEST_REAL_GIT
cat > "$STUB_BIN/git" <<'GITSTUB'
#!/usr/bin/env bash
if [[ "$*" == "worktree remove "* ]]; then
    if [[ -f .octo/parallel/WP-1/.done ]]; then : > "$EARLY_MARKER"; fi
    if [[ "$CLEANUP_RESULT" == fail ]]; then exit 77; fi
    if [[ "$CLEANUP_RESULT" == block-* ]]; then
        "$TEST_REAL_GIT" "$@" &&
            rm -- .octo/parallel/WP-1/agent.log &&
            mkdir -- .octo/parallel/WP-1/.done .octo/parallel/WP-1/agent.log
        exit $?
    fi
fi
if [[ "$*" == "worktree add "* && "$CLEANUP_RESULT" == block-reattachment && -d .octo/parallel/WP-1/.done ]]; then
    exit 77
fi
exec "$TEST_REAL_GIT" "$@"
GITSTUB
chmod +x "$STUB_BIN/git"
TEST_REAL_MKTEMP="$(command -v mktemp)"
export TEST_REAL_MKTEMP
cat > "$STUB_BIN/mktemp" <<'MKTEMPSTUB'
#!/usr/bin/env bash
if [[ "${CLEANUP_RESULT:-}" == worker-failed-publication && "${1:-}" == */.done.XXXXXX ]]; then
    marker=$("$TEST_REAL_MKTEMP" "$@") || exit 1
    mkdir -- "${1%.XXXXXX}" || exit 1
    printf '%s\n' "$marker"
else
    exec "$TEST_REAL_MKTEMP" "$@"
fi
MKTEMPSTUB
chmod +x "$STUB_BIN/mktemp"
for skill in "${SKILL_FILES[@]}" "$PROJECT_ROOT/portable-skills/flow-parallel/SKILL.md" \
    "$PROJECT_ROOT/adapters/factory/skills/flow-parallel/SKILL.md"; do
    for cleanup_result in success fail block-publication block-reattachment worker-failed worker-failed-publication; do
        test_case "${skill#"$PROJECT_ROOT"/} waits for $cleanup_result cleanup before reporting completion"
        dir="$FIXTURE/.octo/parallel/WP-1"
        mkdir -p "$dir"
        printf '{"work_packages":[{"id":"WP-1"}]}\n' > "$dir/../wbs.json"
        printf 'do the thing\n' > "$dir/instructions.md"
        run_dir=$(mktemp -d "$TEST_TMP_DIR/cleanup.XXXXXX")
        branch="octo/${run_dir##*/}"
        render_launch "$skill" "$FIXTURE" WP-1 "$branch" main "$dir/launch.sh"
        make_stub 'printf "committed\n" > wp.txt && git add wp.txt && git commit --quiet -m "worker commit" || exit 1
if [[ "$CLEANUP_RESULT" == worker-failed* ]]; then exit 42; fi'
        rc=0
        PATH="$STUB_BIN:$PATH" HOME="$TEST_TMP_DIR/home" OCTO_ROOT="$PLUGIN_DIR" \
            EARLY_MARKER="$run_dir/early-marker" CLEANUP_RESULT="$cleanup_result" \
            bash "$dir/launch.sh" > "$dir/stdout" 2> "$dir/stderr" || rc=$?
        retained="$TEST_TMP_DIR/.octo-worktree-repo-WP-1"
        case "$cleanup_result" in
            success) [[ "$rc" == 0 && ! -d "$retained" && -f "$dir/.done" ]] ;;
            fail) [[ "$rc" == 1 && -f "$retained/wp.txt" && -f "$dir/.done" ]] ;;
            block-publication) [[ "$rc" == 1 && -f "$retained/wp.txt" && -d "$dir/.done" ]] ;;
            block-reattachment) [[ "$rc" == 1 && ! -d "$retained" && -d "$dir/.done" ]] &&
                git -C "$FIXTURE" show "$branch:wp.txt" >/dev/null &&
                grep -Fq "recover commits from $branch" "$dir/stderr" ;;
            worker-failed) [[ "$rc" == 42 && -f "$retained/wp.txt" && -f "$dir/.done" ]] ;;
            worker-failed-publication) [[ "$rc" == 42 && -f "$retained/wp.txt" && -d "$dir/.done" ]] &&
                grep -Fq 'cannot publish .done' "$dir/stderr" ;;
        esac && state_matches=1 || state_matches=0
        case "$cleanup_result" in
            success) expected_rc=0 ;;
            worker-failed*) expected_rc=42 ;;
            *) expected_rc=1 ;;
        esac
        if [[ "$state_matches" == 1 && ! -e "$run_dir/early-marker" && "$(cat "$dir/exit-code")" == "$expected_rc" ]]; then
            test_pass
        else
            test_fail "cleanup $cleanup_result (exit $rc): $(cat "$dir/stderr")"
        fi
        if [[ -d "$retained" ]]; then
            "$TEST_REAL_GIT" -C "$FIXTURE" worktree remove "$retained"
        fi
        if [[ -d "$dir/.done" ]]; then rmdir -- "$dir/.done"; fi
        if [[ -d "$dir/agent.log" ]]; then rmdir -- "$dir/agent.log"; fi
    done
done
rm "$STUB_BIN/git" "$STUB_BIN/mktemp"

test_case "uncommitted work is kept, not force-removed"
make_stub 'printf "unsaved\n" > stranded.txt; echo done'
run_package WP-3 octo/wp-3
kept_dir="$FIXTURE/../.octo-worktree-repo-WP-3"
if [[ -f "$kept_dir/stranded.txt" ]]; then
    test_pass
else
    test_fail "the worktree was discarded with uncommitted work in it"
fi
git -C "$FIXTURE" worktree remove "$kept_dir" --force 2>/dev/null || true

for index in "${!SKILL_FILES[@]}"; do
    for ignored_path in worker-notes.txt 'worker output/result.txt'; do
        test_case "cleanup retains ignored $ignored_path in host $index"
        wp="WP-IGNORED-$index-${ignored_path##*/}"
        make_stub 'printf "worker-notes.txt\nworker output/\n" > .gitignore
git add .gitignore && git commit --quiet -m "worker commit" || exit 1
mkdir -p "worker output"
printf "fixture bytes\n" > "'"$ignored_path"'"'
        run_package "$wp" "octo/$wp" "$FIXTURE" main "${SKILL_FILES[$index]}"
        retained="$TEST_TMP_DIR/.octo-worktree-repo-$wp"
        commits="$(git -C "$FIXTURE" rev-list --count "main..octo/$wp")"
        code="$(cat "$TEST_TMP_DIR/$wp/exit-code")"
        if [[ "$commits" == 1 && "$code" == 0 && -f "$TEST_TMP_DIR/$wp/.done" &&
              -f "$retained/$ignored_path" &&
              "$(cat "$retained/$ignored_path")" == 'fixture bytes' ]] &&
           git -C "$retained" check-ignore -q -- "$ignored_path" &&
           grep -Fq 'ignored files present' "$TEST_TMP_DIR/$wp/agent.log"; then
            test_pass
        else
            test_fail "commits=$commits, exit-code=$code; ignored file or retention evidence missing"
        fi
    done
done

test_case "a failing agent still records exit-code and .done"
make_stub 'exit 42'
run_package WP-4 octo/wp-4
code="$(cat "$TEST_TMP_DIR/WP-4/exit-code" 2>/dev/null || echo missing)"
if [[ -f "$TEST_TMP_DIR/WP-4/.done" && "$code" == "42" ]]; then
    test_pass
else
    test_fail "exit-code=$code done=$([[ -f "$TEST_TMP_DIR/WP-4/.done" ]] && echo yes || echo no)"
fi
git -C "$FIXTURE" worktree remove "$FIXTURE/../.octo-worktree-repo-WP-4" --force 2>/dev/null || true

test_case "sibling projects keep separate worktrees for the same package ID"
OTHER_FIXTURE="$TEST_TMP_DIR/other-repo"
git clone --quiet "$FIXTURE" "$OTHER_FIXTURE"
git -C "$OTHER_FIXTURE" checkout --quiet main
make_stub 'printf "retained\n" > retained.txt; echo done'
run_package WP-SIB octo/wp-sibling
run_package WP-SIB octo/wp-sibling "$OTHER_FIXTURE"
if [[ -f "$TEST_TMP_DIR/.octo-worktree-repo-WP-SIB/retained.txt" &&
      -f "$TEST_TMP_DIR/.octo-worktree-other-repo-WP-SIB/retained.txt" ]]; then
    test_pass
else
    test_fail "sibling projects shared or lost their worktree"
fi

test_case "an existing worktree from another repository is rejected"
foreign_dir="$TEST_TMP_DIR/.octo-worktree-repo-WP-FOREIGN"
git -C "$OTHER_FIXTURE" worktree add --quiet -b octo/wp-foreign "$foreign_dir" main
run_package WP-FOREIGN octo/wp-foreign
if [[ "$(cat "$TEST_TMP_DIR/WP-FOREIGN/exit-code")" == "1" &&
      -f "$TEST_TMP_DIR/WP-FOREIGN/.done" && ! -e "$foreign_dir/retained.txt" &&
      ! -e "$TEST_TMP_DIR/WP-FOREIGN/output.md" ]]; then
    test_pass
else
    test_fail "the agent ran in another repository's worktree"
fi

test_case "an existing worktree on the wrong branch is rejected"
wrong_dir="$TEST_TMP_DIR/.octo-worktree-repo-WP-WRONG"
git -C "$FIXTURE" worktree add --quiet -b octo/wrong-branch "$wrong_dir" main
run_package WP-WRONG octo/expected-branch
if [[ "$(cat "$TEST_TMP_DIR/WP-WRONG/exit-code")" == "1" &&
      -f "$TEST_TMP_DIR/WP-WRONG/.done" && ! -e "$wrong_dir/retained.txt" &&
      "$(git -C "$wrong_dir" branch --show-current)" == "octo/wrong-branch" ]]; then
    test_pass
else
    test_fail "the agent ran on or changed an unrelated branch"
fi

test_case "a retry clears old completion markers before calling the agent"
make_stub 'echo first run'
run_package WP-RETRY octo/wp-retry
MARKER_DIR="$TEST_TMP_DIR/WP-RETRY"
export MARKER_DIR
# The generated stub expands MARKER_DIR when the package invokes it.
# shellcheck disable=SC2016
make_stub '[[ ! -e "$MARKER_DIR/.done" && ! -e "$MARKER_DIR/exit-code" ]] || exit 91; echo fresh retry'
run_package WP-RETRY octo/wp-retry
if [[ "$(cat "$MARKER_DIR/exit-code")" == "0" && -f "$MARKER_DIR/.done" ]] &&
    grep -q 'fresh retry' "$MARKER_DIR/output.md"; then
    test_pass
else
    test_fail "the retry's agent observed old completion markers"
fi

test_case "a clean worktree with no commits reports its actual retention reason"
if grep -q "no commits beyond $(git -C "$FIXTURE" rev-parse main)" "$MARKER_DIR/agent.log" &&
    ! grep -q 'uncommitted changes or ignored files present' "$MARKER_DIR/agent.log"; then
    test_pass
else
    test_fail "the clean retry was described as containing uncommitted work"
fi

# Execute the actual cleanup after a worker commits, then hides a local change.
for index in "${!SKILL_FILES[@]}"; do
    for flag in assume-unchanged skip-worktree; do
        for change in edit delete; do
            test_case "cleanup retains $flag $change in host $index"
            wp="WP-HIDDEN-$index-$flag-$change"
            action='printf "hidden local work\n" > wp.txt'
            [[ "$change" != delete ]] || action='rm wp.txt'
            make_stub "printf 'committed\\n' > wp.txt; git add wp.txt; git commit --quiet -m 'worker commit'; git update-index --$flag wp.txt; $action"
            run_package "$wp" "octo/$wp" "$FIXTURE" main "${SKILL_FILES[$index]}"
            retained="$TEST_TMP_DIR/.octo-worktree-repo-$wp"
            if [[ -d "$retained" ]] &&
               [[ "$(git -C "$retained" rev-list --count main..HEAD)" == 1 ]] &&
               [[ "$(cat "$TEST_TMP_DIR/$wp/exit-code")" == 0 && -f "$TEST_TMP_DIR/$wp/.done" ]] &&
               { [[ "$change" == delete && ! -e "$retained/wp.txt" ]] ||
                 [[ "$change" == edit && "$(cat "$retained/wp.txt")" == 'hidden local work' ]]; }; then
                test_pass
            else
                test_fail "retained=$([[ -d $retained ]] && echo yes || echo no) code=$(cat "$TEST_TMP_DIR/$wp/exit-code" 2>/dev/null) hidden $change"
            fi
        done
    done
done

TEST_REAL_GIT="$(command -v git)"
export TEST_REAL_GIT
cat > "$STUB_BIN/git" <<'GITSTUB'
#!/usr/bin/env bash
if [[ "${3:-}" == ls-files ]]; then exit 77; fi
exec "$TEST_REAL_GIT" "$@"
GITSTUB
chmod +x "$STUB_BIN/git"
for skill in "${SKILL_FILES[@]}" "$PROJECT_ROOT/portable-skills/flow-parallel/SKILL.md" \
    "$PROJECT_ROOT/adapters/factory/skills/flow-parallel/SKILL.md"; do
    for worker_status in 0 42; do
        test_case "${skill#"$PROJECT_ROOT"/} retains committed work after index inspection fails (worker $worker_status)"
        dir=$(mktemp -d "$TEST_TMP_DIR/index-failure.XXXXXX")
        wp="WP-${dir##*.}"
        printf 'do the thing\n' > "$dir/instructions.md"
        render_launch "$skill" "$FIXTURE" "$wp" "octo/$wp" main "$dir/launch.sh"
        make_stub "printf 'committed\\n' > wp.txt && git add wp.txt && git commit --quiet -m 'worker commit' || exit 97
exit $worker_status"
        expected_status=$worker_status
        if [[ "$expected_status" == 0 ]]; then expected_status=1; fi
        rc=0
        PATH="$STUB_BIN:$PATH" HOME="$TEST_TMP_DIR/home" OCTO_ROOT="$PLUGIN_DIR" \
            bash "$dir/launch.sh" > "$dir/stdout" 2> "$dir/stderr" || rc=$?
        retained="$TEST_TMP_DIR/.octo-worktree-repo-$wp"
        if [[ "$rc" == "$expected_status" && -f "$retained/wp.txt" &&
              "$(cat "$dir/exit-code")" == "$expected_status" && -f "$dir/.done" ]] &&
           [[ "$(git -C "$retained" rev-list --count main..HEAD)" == 1 ]] &&
           grep -Fq 'cannot inspect worktree index flags' "$dir/stderr"; then
            test_pass
        else
            test_fail "index inspection failure returned $rc, expected $expected_status and retained work"
        fi
    done
done
rm "$STUB_BIN/git"

test_case "a failed Git status check retains committed and uncommitted work"
TEST_REAL_GIT="$(command -v git)"
export TEST_REAL_GIT
cat > "$STUB_BIN/git" <<'GITSTUB'
#!/usr/bin/env bash
if [[ "${3:-}" == "status" ]]; then exit 77; fi
exec "$TEST_REAL_GIT" "$@"
GITSTUB
chmod +x "$STUB_BIN/git"
make_stub 'printf "committed\n" > wp.txt; git add wp.txt; git commit --quiet -m "committed work"; printf "retained\n" >> wp.txt; echo done'
run_package WP-STATUSFAIL octo/wp-statusfail
failed_dir="$TEST_TMP_DIR/.octo-worktree-repo-WP-STATUSFAIL"
if [[ "$(cat "$TEST_TMP_DIR/WP-STATUSFAIL/exit-code")" == "1" &&
      -f "$TEST_TMP_DIR/WP-STATUSFAIL/.done" && -f "$failed_dir/wp.txt" ]] &&
    grep -q 'retained' "$failed_dir/wp.txt"; then
    test_pass
else
    test_fail "a failed status check was treated as a clean worktree"
fi
rm "$STUB_BIN/git"

for index in "${!SKILL_FILES[@]}"; do
    for change in branch detached ancestry repository; do
        test_case "completion retains and rejects changed $change in host $index"
        wp="WP-IDENTITY-$index-$change"
        branch="octo/$wp"
        action="git checkout --quiet -b octo/escaped-$index"
        case "$change" in
            detached) action='git checkout --quiet --detach HEAD' ;;
            ancestry) action="git checkout --quiet --orphan octo/orphan-$index; git rm -q -rf .; git commit --quiet --allow-empty -m 'unrelated root'; git branch -M '$branch'" ;;
            repository) action="rm .git; git init --quiet .; git config user.email octo@example.com; git config user.name 'Octo Test'; git fetch --quiet '$FIXTURE' main; git reset --quiet --mixed FETCH_HEAD; git add .; git commit --quiet -m 'nested replacement'; git branch -M '$branch'" ;;
        esac
        make_stub "printf 'package work\\n' > wp.txt; git add wp.txt; git commit --quiet -m 'worker commit'; $action"
        run_package "$wp" "$branch" "$FIXTURE" main "${SKILL_FILES[$index]}"
        retained="$TEST_TMP_DIR/.octo-worktree-repo-$wp"
        if [[ -f "$retained/wp.txt" || "$change" == ancestry && -d "$retained" ]] &&
           [[ "$(cat "$TEST_TMP_DIR/$wp/exit-code")" == 1 && -f "$TEST_TMP_DIR/$wp/.done" ]] &&
           [[ ! -e "$TEST_TMP_DIR/$wp/commit-count" ]] &&
           git -C "$FIXTURE" show-ref --verify --quiet "refs/heads/$branch"; then
            test_pass
        else
            test_fail "changed $change was accepted or discarded: host $index"
        fi
    done
done

test_summary
;;
flow-parallel-wave-gates)
# Execute the shipped wave monitor with inert workers, never live providers.
set -euo pipefail
SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
while IFS= read -r git_var; do unset "$git_var"; done < <(git rev-parse --local-env-vars)
unset "${!GIT_CONFIG_KEY_@}" "${!GIT_CONFIG_VALUE_@}"
test_suite "Parallel wave success gates"
test_case "invalid plans stop launch and unsuccessful prerequisites stop dependent waves"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time

root = Path(sys.argv[1])
failures = []
checks = 0
conflicting_outputs = ('same-wave shared output', 'unordered shared output', 'symlinked shared output')
file_directory_conflicts = ('file before nested output', 'nested output before file')
bad_plans = ('missing WBS', 'malformed WBS', 'empty WBS', 'invalid wave',
             'duplicate package', 'same-wave dependency', 'invalid dependency list',
             'unknown dependency', *conflicting_outputs, *file_directory_conflicts)
successful_plans = ('success', 'late success', 'legacy wave default', 'plan replaced after admission',
                    'ordered shared output', 'transitively ordered shared output',
                    'ordered file replacement', 'similar output names',
                    'missing live dependency marker', 'changed live dependency status')
worker_exit_cases = ('worker exits without marker', 'worker fails after marker')
sibling_cases = ('launcher failure cancels sibling', 'reported failure cancels sibling')
for tree in ('.claude/skills', 'skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills'):
    skill_dir = root / tree / 'flow-parallel'
    ref_file = skill_dir / 'references/reference.md'
    text = (ref_file if ref_file.is_file() else skill_dir / 'SKILL.md').read_text()
    section = text.split('**Wave-based launch sequence:**', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    summary = re.search(r'```bash\n(.*?)\n```', text.split('### STEP 7: Aggregate & Present', 1)[1], re.S)[1]
    launcher = re.search(r"<< 'LAUNCHEOF'\n(.*?)\nLAUNCHEOF", text, re.S)[1]
    for scenario in ('write failure', 'success', 'private launch lock', 'concurrent retry', 'retry pending cleanup',
                     'stale diagnostics', 'dirty deferred cleanup', 'unreadable cleanup marker',
                     'marker lost before monitoring', 'stalled deferred cleanup', 'isolated deferred cleanup',
                     'failed reused copy', 'changed retry base', 'missing retry base',
                     'launcher base mismatch', 'foreign Git directory'):
        write_fails = scenario == 'write failure'
        concurrent = scenario == 'concurrent retry'
        pending = scenario == 'retry pending cleanup'
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            project = Path(temporary) / 'repo'
            project.mkdir()
            home = Path(temporary) / 'home'
            home.mkdir()
            env = dict(os.environ, HOME=str(home), XDG_CONFIG_HOME=str(home / '.config'),
                       GIT_CONFIG_GLOBAL=str(home / '.gitconfig'), GIT_CONFIG_NOSYSTEM='1')
            for args in (('init', '-q'), ('config', 'user.name', 'Fixture'),
                         ('config', 'user.email', 'fixture@example.invalid'),
                         ('commit', '-qm', 'base', '--allow-empty')):
                subprocess.run(['git', *args], cwd=project, env=env, check=True)
            base = subprocess.check_output(['git', 'rev-parse', 'HEAD'], cwd=project, env=env, text=True).strip()
            worker = project / '.octo/parallel/WP-1'
            worker.mkdir(parents=True)
            (worker.parent / 'wbs.json').write_text(json.dumps({'work_packages': [{'id': 'WP-1', 'branch': 'octo/wp-1'}]}))
            (worker / 'instructions.md').touch()
            (worker / 'launch.sh').write_text(launcher.replace('<absolute-project-root-path>', str(project))
                                            .replace('WP-N', 'WP-1').replace('<wp-branch-name>', 'octo/wp-1')
                                            .replace('<base-ref>', base))
            binary = Path(temporary) / 'bin'
            binary.mkdir()
            provider = """#!/bin/bash
if [[ -n "${RETRY_SIGNAL_DIR:-}" ]]; then
    : > "$RETRY_SIGNAL_DIR/retry-ready"
    for ((i=0; i<500; i++)); do
        if [[ -e "$RETRY_SIGNAL_DIR/release-retry" ]]; then
            [[ -d "$PWD" ]] || exit 71
            exit 7
        fi
        /bin/sleep 0.01
    done
    exit 70
fi
git commit -qm worker --allow-empty
"""
            for cli in ('claude', 'codex', 'droid'):
                path = binary / cli
                path.write_text(provider)
                path.chmod(0o755)
            sleep = binary / 'sleep'
            sleep.write_text('#!/bin/bash\nexec /bin/sleep 0.05\n')
            sleep.chmod(0o755)
            plugin = Path(temporary) / 'plugin'
            manifest = plugin / '.claude-plugin/plugin.json'
            manifest.parent.mkdir(parents=True)
            manifest.write_text('{"name":"octo"}')
            helper = plugin / 'scripts/helpers/parallel-worktree-cleanup.py'
            helper.parent.mkdir(parents=True)
            cleanup_source = (root / 'scripts/helpers' / helper.name).read_text()
            helper.write_text(cleanup_source)
            env.update(PATH=str(binary) + ':' + os.environ['PATH'],
                       CLAUDE_PLUGIN_ROOT=str(plugin), CODEX_PLUGIN_ROOT=str(plugin), OCTO_ROOT=str(plugin),
                       BASE_COMMIT=base)
            env.pop('PARALLEL_RETRY_FROM', None)
            if scenario == 'private launch lock':
                lock_probe = binary / 'lock-probe'
                lock_probe.write_text('''#!/usr/bin/env python3
import fcntl
import os
import sys

try:
    os.fstat(9)
except OSError:
    inherited = False
else:
    inherited = True
with open(os.environ['LAUNCH_LOCK'], 'r+b') as lock:
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        held = True
    else:
        held = False
with open(os.environ['LOCK_OBSERVATIONS'], 'a') as observations:
    print(sys.argv[1], inherited, held, file=observations)
''')
                lock_probe.chmod(0o755)
                real_git = shlex.quote(shutil.which('git'))
                git = binary / 'git'
                git.write_text(f'''#!/bin/bash
if [[ "$3" == status ]]; then lock-probe git; fi
exec {real_git} "$@"
''')
                git.chmod(0o755)
                for cli in ('claude', 'codex', 'droid'):
                    (binary / cli).write_text(provider.replace('git commit', 'lock-probe provider\ngit commit'))
                registry = plugin / 'scripts/agent-registry.sh'
                registry.parent.mkdir(exist_ok=True)
                registry.write_text('#!/bin/bash\nexec lock-probe registry\n')
                registry.chmod(0o755)
                observations = project / 'lock-observations'
                env.update(LAUNCH_LOCK=str(worker / '.launch.lock'), LOCK_OBSERVATIONS=str(observations))
            if scenario == 'foreign Git directory':
                foreign = Path(temporary) / 'foreign.git'
                subprocess.run(['git', 'init', '-q', '--bare', str(foreign)], env=env, check=True)
                env['GIT_DIR'] = str(foreign)
            if scenario == 'launcher base mismatch':
                subprocess.run(['git', 'commit', '-qm', 'new base', '--allow-empty'],
                               cwd=project, env=env, check=True)
                env['BASE_COMMIT'] = subprocess.check_output(
                    ['git', 'rev-parse', 'HEAD'], cwd=project, env=env, text=True).strip()
            wave_recipe = recipe
            if scenario == 'stale diagnostics':
                (worker / 'output.md').write_text('previous output\n')
                (worker / 'agent.log').write_text('previous log\n')
                bad_plugin = str(Path(temporary) / 'missing-plugin')
                env.update(CLAUDE_PLUGIN_ROOT=bad_plugin, CODEX_PLUGIN_ROOT=bad_plugin, OCTO_ROOT=bad_plugin)
            if scenario == 'stalled deferred cleanup':
                wave_recipe = recipe.replace('CLEANUP_TIMEOUT=10', 'CLEANUP_TIMEOUT=1')
                sibling = worker.parent / 'WP-2'
                sibling.mkdir()
                (sibling / 'instructions.md').touch()
                (sibling / 'launch.sh').write_text((worker / 'launch.sh').read_text()
                                                   .replace('WP-1', 'WP-2')
                                                   .replace('octo/wp-1', 'octo/wp-2'))
                (worker.parent / 'wbs.json').write_text(json.dumps({
                    'work_packages': [
                        {'id': 'WP-1', 'branch': 'octo/wp-1', 'wave': 1},
                        {'id': 'WP-2', 'branch': 'octo/wp-2', 'wave': 2, 'dependencies': ['WP-1']},
                    ],
                }))
            if scenario == 'isolated deferred cleanup':
                env['OCTO_FIXTURE_AMBIENT'] = 'fixture-only'
            if scenario in ('stalled deferred cleanup', 'isolated deferred cleanup',
                            'unreadable cleanup marker', 'dirty deferred cleanup',
                            'concurrent retry', 'retry pending cleanup'):
                helper.write_text(f'''import os
from pathlib import Path
import runpy
import subprocess
import sys
import time

source = {str(root / 'scripts/helpers' / helper.name)!r}
project = Path(sys.argv[2])
package = sys.argv[3]
mode = {scenario!r}
worktree = project.parent / f".octo-worktree-repo-{{package}}"
if mode == 'stalled deferred cleanup' and package == 'WP-1':
    if not list(project.glob('.octo/parallel/run-results.*/WP-2/exit-code')):
        (project / 'cleaned-before-sibling').touch()
    (project / 'stall-started').touch()
    time.sleep(10)
elif mode == 'isolated deferred cleanup':
    assert 'OCTO_FIXTURE_AMBIENT' not in os.environ
    (project / 'trusted-cleanup-started').touch()
elif mode == 'unreadable cleanup marker':
    marker = project / '.octo/parallel/WP-1/.done'
    marker.rename(marker.with_name('.done.saved'))
elif mode == 'dirty deferred cleanup':
    (worktree / 'retain-during-cleanup').touch()
elif mode == 'retry pending cleanup':
    sys.exit(73)
elif mode == 'concurrent retry':
    launcher = project / '.octo/parallel/WP-1/launch.sh'
    env = {dict(PATH=env['PATH'], HOME=env['HOME'],
                GIT_CONFIG_GLOBAL=env['GIT_CONFIG_GLOBAL'], GIT_CONFIG_NOSYSTEM='1',
                CLAUDE_PLUGIN_ROOT=str(plugin), RETRY_SIGNAL_DIR=str(project))!r}
    retry = subprocess.Popen(['/bin/bash', launcher], cwd=project, env=env,
                             stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    try:
        for _ in range(300):
            if (project / 'retry-ready').is_file():
                break
            time.sleep(0.01)
        else:
            sys.exit(72)
        try:
            runpy.run_path(source, run_name='__main__')
        finally:
            if worktree.is_dir():
                (project / 'checkout-retained').touch()
    finally:
        (project / 'release-retry').touch()
        retry.wait(timeout=5)
else:
    pass
if mode != 'concurrent retry':
    runpy.run_path(source, run_name='__main__')
''')
            if scenario == 'marker lost before monitoring':
                wave_recipe = '''cat() {
  if [[ "$1" == */.pending-WP-1/worker-exit-code ]]; then
    mv .octo/parallel/WP-1/.done .octo/parallel/WP-1/.done.saved || return 74
  fi
  command cat "$@"
}
''' + recipe
            if write_fails:
                wave_recipe = '''python3() {
  if [[ "$3" == */.pending-WP-1 && "$4" == */WP-1 ]]; then return 1; fi
  command python3 "$@"
}
''' + recipe
            result = subprocess.run(['bash', '-c', wave_recipe], cwd=project, env=env,
                                    capture_output=True, text=True, timeout=15)
            helper.write_text(cleanup_source)
            worktree = project.parent / '.octo-worktree-repo-WP-1'
            if scenario == 'foreign Git directory':
                checks += 1
                run_dir = next(worker.parent.glob('run-results.*'), None)
                if (result.returncode or run_dir is None
                        or (run_dir / 'WP-1/exit-code').read_text().strip() != '0'):
                    failures.append(f'{tree}: inherited Git directory prevented a valid wave\n'
                                    f'{result.stdout}{result.stderr}')
                continue
            run_dir = next(worker.parent.glob('run-results.*'))
            if scenario == 'private launch lock':
                checks += 1
                seen = set(observations.read_text().splitlines()) if observations.is_file() else set()
                if result.returncode or seen != {'git False True', 'provider False True', 'registry False True'}:
                    failures.append(f'{tree}: launch children saw the wrong lock state: {sorted(seen)}\n'
                                    f'{result.stdout}{result.stderr}')
                continue
            if scenario == 'launcher base mismatch':
                checks += 1
                if (result.returncode == 0 or worktree.exists()
                        or 'launcher base does not match the wave base' not in result.stderr):
                    failures.append(f'{tree}: worker ran with a different base than its wave\n'
                                    f'{result.stdout}{result.stderr}')
                continue
            if scenario == 'isolated deferred cleanup':
                checks += 1
                if (result.returncode or worktree.exists()
                        or not (project / 'trusted-cleanup-started').is_file()
                        or (run_dir / 'WP-1/cleanup-request').exists()):
                    failures.append(f'{tree}: deferred cleanup did not use the isolated installed helper\n'
                                    f'{result.stdout}{result.stderr}')
                continue
            if scenario == 'stalled deferred cleanup':
                checks += 1
                request = run_dir / 'WP-1/cleanup-request'
                sibling_status = run_dir / 'WP-2/exit-code'
                if (result.returncode or not (project / 'stall-started').is_file()
                        or (project / 'cleaned-before-sibling').exists()
                        or not request.is_file() or not worktree.is_dir()
                        or not sibling_status.is_file() or sibling_status.read_text().strip() != '0'
                        or 'did not finish' not in result.stderr):
                    failures.append(f'{tree}: stalled cleanup lost its request or blocked another worker\n'
                                    f'{result.stdout}{result.stderr}')
                    continue
                retry = subprocess.run(['bash', '-c', recipe], cwd=project,
                                       env=dict(env, PARALLEL_RETRY_FROM=str(run_dir)),
                                       capture_output=True, text=True, timeout=15)
                retry_dir = next(path for path in worker.parent.glob('run-results.*') if path != run_dir)
                if retry.returncode or worktree.exists() or (retry_dir / 'WP-1/cleanup-request').exists():
                    failures.append(f'{tree}: retry did not finish timed-out cleanup\n'
                                    f'{retry.stdout}{retry.stderr}')
                continue
            if scenario == 'stale diagnostics':
                checks += 1
                record = run_dir / 'WP-1'
                if (result.returncode == 0 or not (record / 'exit-code').is_file()
                        or (record / 'exit-code').read_text().strip() != '1'
                        or (record / 'output.md').exists() or (record / 'agent.log').exists()
                        or (worker / 'agent.log').read_text() != 'previous log\n'):
                    failures.append(f'{tree}: failed launch did not isolate earlier diagnostics\n'
                                    f'{result.stdout}{result.stderr}')
                continue
            branch_commit = subprocess.check_output(['git', 'rev-parse', 'octo/wp-1'], cwd=project, env=env, text=True).strip()
            if scenario in ('changed retry base', 'missing retry base'):
                checks += 1
                retry_env = dict(env, PARALLEL_RETRY_FROM=str(run_dir))
                if scenario == 'changed retry base':
                    subprocess.run(['git', 'commit', '-qm', 'new base', '--allow-empty'],
                                   cwd=project, env=env, check=True)
                    new_base = subprocess.check_output(
                        ['git', 'rev-parse', 'HEAD'], cwd=project, env=env, text=True).strip()
                    retry_env['BASE_COMMIT'] = new_base
                    launch = worker / 'launch.sh'
                    launch.write_text(launch.read_text().replace(base, new_base))
                else:
                    (run_dir / 'base-commit').unlink(missing_ok=True)
                retry = subprocess.run(['bash', '-c', recipe], cwd=project, env=retry_env,
                                       capture_output=True, text=True, timeout=15)
                new_runs = [path for path in worker.parent.glob('run-results.*') if path != run_dir]
                if (result.returncode or retry.returncode == 0
                        or any((path / 'WP-1').exists() for path in new_runs)
                        or 'same saved base commit' not in retry.stderr):
                    failures.append(f'{tree}: {scenario} reused an unbound successful result\n'
                                    f'{retry.stdout}{retry.stderr}')
                continue
            if scenario == 'failed reused copy':
                checks += 1
                interrupted_copy = '''cp() {
  if [[ "$1" == -R && "$3" == */WP-1 ]]; then
    mkdir -- "$4" || return 74
    printf '0\\n' > "$4/exit-code"
    printf 'partial output\\n' > "$4/output.md"
    return 74
  fi
  command cp "$@"
}
''' + recipe
                retry_env = dict(env, PARALLEL_RETRY_FROM=str(run_dir))
                failed_retry = subprocess.run(['bash', '-c', interrupted_copy], cwd=project,
                                              env=retry_env, capture_output=True, text=True, timeout=15)
                failed_dir = next(path for path in worker.parent.glob('run-results.*') if path != run_dir)
                failed_summary = subprocess.run(['bash', '-c', summary], cwd=project,
                                                env=dict(env, PARALLEL_RESULTS_DIR=str(failed_dir)),
                                                capture_output=True, text=True, timeout=15)
                retry = subprocess.run(['bash', '-c', recipe], cwd=project, env=retry_env,
                                       capture_output=True, text=True, timeout=15)
                recovered_dir = next(path for path in worker.parent.glob('run-results.*')
                                     if path not in (run_dir, failed_dir))
                if (result.returncode or not failed_retry.returncode or (failed_dir / 'WP-1').exists()
                        or 'INCOMPLETE' not in failed_summary.stdout
                        or retry.returncode or not (recovered_dir / 'WP-1/.reused').is_file()
                        or (recovered_dir / 'WP-1/output.md').read_bytes() != (run_dir / 'WP-1/output.md').read_bytes()):
                    failures.append(f'{tree}: a failed copy published incomplete reused evidence or prevented retry\n'
                                    f'{failed_retry.stdout}{failed_retry.stderr}{retry.stdout}{retry.stderr}')
                continue
            if scenario in ('dirty deferred cleanup', 'unreadable cleanup marker', 'marker lost before monitoring'):
                checks += 1
                request = run_dir / 'WP-1/cleanup-request'
                if result.returncode or not worktree.exists() or not request.is_file():
                    failures.append(f'{tree}: skipped cleanup did not preserve the request\n'
                                    f'{result.stdout}{result.stderr}')
                    continue
                if scenario == 'dirty deferred cleanup':
                    (worktree / 'retain-during-cleanup').unlink()
                elif scenario in ('unreadable cleanup marker', 'marker lost before monitoring'):
                    (worker / '.done.saved').rename(worker / '.done')
                retry = subprocess.run(['bash', '-c', recipe], cwd=project,
                                       env=dict(env, PARALLEL_RETRY_FROM=str(run_dir)),
                                       capture_output=True, text=True, timeout=15)
                if retry.returncode or worktree.exists():
                    failures.append(f'{tree}: clean retry did not finish deferred cleanup\n'
                                    f'{retry.stdout}{retry.stderr}')
                continue
            if pending:
                request_retained = (run_dir / 'WP-1/cleanup-request').is_file() and worktree.is_dir()
                retry = subprocess.run(['bash', '-c', recipe], cwd=project,
                                       env=dict(env, PARALLEL_RETRY_FROM=str(run_dir)),
                                       capture_output=True, text=True, timeout=15)
                checks += 1
                if (result.returncode or 'did not finish' not in result.stderr or not request_retained
                        or retry.returncode or worktree.exists() or branch_commit == base):
                    failures.append(f'{tree}: retry did not reconcile deferred cleanup\n'
                                    f'{result.stdout}{result.stderr}{retry.stdout}{retry.stderr}')
                continue
            if concurrent:
                checks += 1
                retry_status = worker / 'exit-code'
                if (result.returncode or not (project / 'checkout-retained').exists()
                        or not retry_status.is_file() or retry_status.read_text().strip() != '7'
                        or branch_commit == base):
                    failures.append(f'{tree}: previous monitor removed the concurrent retry worktree\n'
                                    f'{result.stdout}{result.stderr}')
                continue
            checks += 1
            evidence_dir = run_dir / ('.pending-WP-1' if write_fails else 'WP-1')
            if (not (evidence_dir / 'output.md').is_file() or not (evidence_dir / 'agent.log').is_file()
                    or branch_commit == base or worktree.exists() != write_fails
                    or (run_dir / 'WP-1/exit-code').exists() == write_fails
                    or (result.returncode == 0) == write_fails):
                failures.append(f'{tree}: monitor evidence write failure={write_fails}: '
                                f'worktree={worktree.exists()}\n{result.stdout}{result.stderr}')
    for scenario in ('success', 'failed', 'missing status', 'invalid status',
                     'timeout', 'missing invocation dependency status',
                     'failed invocation dependency status', 'instruction write failure',
                     'unclearable stale evidence', 'partial result write', 'partial status read',
                     'truncated status', 'extra status line',
                     'final failed', 'final missing status', 'final invalid status',
                     *worker_exit_cases, *sibling_cases, *successful_plans[1:], *bad_plans):
        with tempfile.TemporaryDirectory(dir=sys.argv[2]) as temporary:
            project = Path(temporary)
            parallel = project / '.octo/parallel'
            binary = project / 'bin'
            binary.mkdir()
            # Preserve the real timeout recipe while advancing only its clock.
            date = binary / 'date'
            date.write_text('''#!/bin/bash
if [[ "${WAVE_SCENARIO:-}" == "plan replaced after admission" && "$1" == +%H:%M:%S ]]; then
  printf '{' > .octo/parallel/wbs.json
fi
if [[ "$1" == +%s && ( "$WAVE_SCENARIO" == timeout || "$WAVE_SCENARIO" == "late success" ||
                       "$WAVE_SCENARIO" == "worker exits without marker" ) ]]; then
  tick=$(cat "$WAVE_CLOCK" 2>/dev/null || echo 0)
  if [[ "$WAVE_SCENARIO" == timeout && "$tick" == 0 ]]; then
    # Permit the launcher to run before the monitor begins scanning.
    /bin/sleep 0.35
  fi
  if [[ "$WAVE_SCENARIO" != timeout ]]; then
    # A marker alone does not prove the launcher exited. Hold the fake clock
    # until the launcher exits, including a launcher that leaves no marker.
    for pid_file in .octo/parallel/WP-*/pid; do
      [[ -f "$pid_file" ]] || continue
      read -r pid < "$pid_file" || exit 1
      for ((attempt=0; attempt<400; attempt++)); do
        kill -0 "$pid" 2>/dev/null || break
        /bin/sleep 0.01
      done
      if kill -0 "$pid" 2>/dev/null; then
        : > "$WAVE_CLOCK.launcher-unsettled"
        exit 1
      fi
    done
  fi
  echo "$tick"
  echo "$((tick + 1000))" > "$WAVE_CLOCK"
else
  exec /bin/date "$@"
fi
''')
            date.chmod(0o755)
            sleep = binary / 'sleep'
            sleep.write_text('''#!/bin/bash
if [[ "$1" == 1 && "$WAVE_SCENARIO" == *"cancels sibling" ]]; then
  exec /bin/sleep 0.25
fi
exec /bin/sleep 0.01
''')
            sleep.chmod(0o755)
            cat = binary / 'cat'
            cat.write_text('''#!/bin/bash
if [[ "$1" == */.pending-WP-1/worker-exit-code && ! -e "$WAVE_CLOCK.prerequisite-changed" ]]; then
  # Return the terminal code to Wave 1, then mutate the shared evidence.
  case "${WAVE_SCENARIO:-}" in
    "partial status read")
      /bin/cat "$@" || exit $?
      exit 74
      ;;
    "missing live dependency marker"|"changed live dependency status")
      /bin/cat "$@" || exit $?
      if [[ "$WAVE_SCENARIO" == "missing live dependency marker" ]]; then
        rm -f .octo/parallel/WP-1/.done || exit $?
      else
        printf '9\n' > .octo/parallel/WP-1/exit-code || exit $?
      fi
      printf 'later attempt output\n' > .octo/parallel/WP-1/output.md || exit $?
      : > "$WAVE_CLOCK.prerequisite-changed"
      exit
      ;;
  esac
fi
exec /bin/cat "$@"
''')
            cat.chmod(0o755)
            if scenario == 'unclearable stale evidence':
                remove = binary / 'rm'
                remove.write_text('#!/bin/bash\nif [[ "$*" == *WP-1/.done* ]]; then exit 1; fi\nexec /bin/rm "$@"\n')
                remove.chmod(0o755)
            dependency = 'WP-0' if scenario == 'unknown dependency' else 'WP-1'
            packages = [dict(id='WP-1', wave=1, dependencies=[]),
                        dict(id='WP-2', wave=2, dependencies=[dependency])]
            if scenario in sibling_cases:
                packages.append(dict(id='WP-3', wave=1, dependencies=[]))
            if scenario.endswith('shared output'):
                packages[0]['expected_outputs'] = ['./src/shared.py']
                packages[1]['expected_outputs'] = ['src/shared.py']
                if scenario in conflicting_outputs:
                    packages[1]['dependencies'] = []
                if scenario == 'same-wave shared output':
                    packages[1]['wave'] = 1
                if scenario == 'symlinked shared output':
                    (project / 'src').mkdir()
                    (project / 'alias').symlink_to('src', target_is_directory=True)
                    packages[1]['expected_outputs'] = ['alias/shared.py']
                if scenario == 'transitively ordered shared output':
                    packages[1]['expected_outputs'] = ['src/bridge.py']
                    packages.append(dict(id='WP-3', wave=3, dependencies=['WP-2'],
                                         expected_outputs=['src/shared.py']))
            if scenario in (*file_directory_conflicts, 'ordered file replacement', 'similar output names'):
                paths = ['src/shared.py', 'src/shared.py/nested.py']
                if scenario == 'nested output before file':
                    paths.reverse()
                if scenario == 'similar output names':
                    paths[1] = 'src/shared.py.bak/nested.py'
                for package, path in zip(packages, paths):
                    package['expected_outputs'] = [path]
                if scenario != 'ordered file replacement':
                    packages[1]['dependencies'] = []
            for number in range(1, len(packages) + 1):
                directory = parallel / f'WP-{number}'
                directory.mkdir(parents=True)
                (directory / 'instructions.md').write_text('original instructions\n')
                status_case = scenario.removeprefix('final ')
                affected = number == (2 if scenario.startswith('final ') else 1)
                code = '7' if status_case == 'failed' else 'invalid' if status_case == 'invalid status' else '0'
                script = 'cd "$(dirname "$0")" || exit 1\n'
                if scenario == 'unclearable stale evidence':
                    script += 'rm -f -- "$PWD/.done" "$PWD/exit-code" || exit 1\n'
                script += 'printf "launched\\n" >> launched\n'
                if scenario == 'late success':
                    script += '/bin/sleep 0.05\n'
                script += ('printf "retained worker evidence\\n" '
                           '> "../$2/.pending-WP-' + str(number) + '/output.md"\n')
                if number == 3 and scenario in sibling_cases:
                    # Run an actual descendant and close its capture pipes so
                    # an early monitor exit remains visible to the fixture.
                    (directory / 'provider.sh').write_text("""trap 'touch provider-stopped; exit 0' TERM
touch provider-ready
# Keep the sibling alive beyond the coordinator's ten-second test timeout.
for ((attempt=0; attempt<1500; attempt++)); do
    [[ -e release-worker ]] && exit 0
    /bin/sleep 0.01
done
exit 70
""")
                    script += 'bash provider.sh >/dev/null 2>&1\necho 0 > exit-code\ntouch .done\n'
                elif number == 1 and scenario in sibling_cases:
                    script += """for ((attempt=0; attempt<300; attempt++)); do
    [[ -e ../WP-3/provider-ready ]] && break
    /bin/sleep 0.01
done
[[ -e ../WP-3/provider-ready ]] || exit 70
"""
                    if scenario == 'launcher failure cancels sibling':
                        script += 'exit 19\n'
                    else:
                        script += 'echo 7 > exit-code\ntouch .done\n'
                elif number == 1 and scenario == 'timeout':
                    # Close the capture pipes so Python can observe the monitor's
                    # exit while the launcher remains alive for the timeout check.
                    script += """exec >/dev/null 2>&1
for ((attempt=0; attempt<1500; attempt++)); do
    if [[ -f release-worker ]]; then
        touch worker-released
        exit 0
    fi
    /bin/sleep 0.01
done
exit 70
"""
                elif affected and scenario == 'worker exits without marker':
                    script += 'exit 19\n'
                else:
                    if affected and scenario == 'truncated status':
                        script += 'printf "0" > exit-code\n'
                    elif affected and scenario == 'extra status line':
                        script += 'printf "0\\n\\n" > exit-code\n'
                    elif not affected or status_case != 'missing status':
                        script += f'printf "%s\\n" "{code if affected else "0"}" > exit-code\n'
                    script += 'touch .done\n'
                    if affected and scenario == 'worker fails after marker':
                        script += 'exit 19\n'
                script = script.replace('touch .done\n', (
                    'touch .done\n'
                    'if [[ -f exit-code ]]; then cat exit-code > "../$2/.pending-WP-'
                    + str(number) + '/worker-exit-code"; fi\n'
                ))
                (directory / 'launch.sh').write_text(script)
            if scenario == 'unclearable stale evidence':
                (parallel / 'WP-1/.done').touch()
                (parallel / 'WP-1/exit-code').write_text('0\n')
            if scenario == 'instruction write failure':
                instructions = parallel / 'WP-2/instructions.md'
                instructions.unlink()
                instructions.mkdir()
            wbs = parallel / 'wbs.json'
            if scenario == 'legacy wave default':
                for package in packages:
                    package.pop('wave')
                    package.pop('dependencies')
            elif scenario == 'invalid wave':
                packages[1]['wave'] = 0
            elif scenario == 'duplicate package':
                packages[1]['id'] = packages[0]['id']
            elif scenario == 'same-wave dependency':
                packages[1]['wave'] = packages[0]['wave']
            elif scenario == 'invalid dependency list':
                packages[1]['dependencies'] = 'WP-1'

            if scenario == 'malformed WBS':
                wbs.write_text('{')
            elif scenario == 'empty WBS':
                wbs.write_text(json.dumps(dict(work_packages=[])))
            elif scenario != 'missing WBS':
                wbs.write_text(json.dumps(dict(work_packages=packages)))
            fixture_home = project / 'home'
            fixture_home.mkdir()
            plugin_root = str(project / 'inert-plugin')
            env = dict(os.environ, PATH=str(binary) + ':' + os.environ['PATH'],
                       HOME=str(fixture_home), OCTO_ROOT=plugin_root,
                       WAVE_SCENARIO=scenario, WAVE_CLOCK=str(project / 'clock'),
                       CLAUDE_PLUGIN_ROOT=plugin_root, CODEX_PLUGIN_ROOT=plugin_root,
                       GIT_CONFIG_GLOBAL=str(fixture_home / '.gitconfig'), GIT_CONFIG_NOSYSTEM='1')
            env.pop('PARALLEL_RETRY_FROM', None)
            subprocess.run(['git', 'init', '-q'], cwd=project, env=env, check=True)
            subprocess.run(['git', '-c', 'user.name=Fixture', '-c', 'user.email=fixture@example.invalid',
                            'commit', '-qm', 'base', '--allow-empty'], cwd=project, env=env, check=True)
            env['BASE_COMMIT'] = subprocess.check_output(
                ['git', 'rev-parse', 'HEAD'], cwd=project, env=env, text=True).strip()
            try:
                wave_recipe = recipe
                if scenario in ('missing invocation dependency status', 'failed invocation dependency status'):
                    wave_recipe = '''echo() {
  if [[ "$1" == "Wave 1 complete:"* ]]; then
    local status="$PARALLEL_RESULTS_DIR/WP-1/exit-code"
    if [[ "$WAVE_SCENARIO" == "missing invocation dependency status" ]]; then
      rm -- "$status" || exit 74
    else
      printf '9\\n' > "$status" || exit 74
    fi
    : > "$WAVE_CLOCK.invocation-prerequisite-changed"
  fi
  builtin echo "$@"
}
''' + recipe
                if scenario == 'partial result write':
                    wave_recipe = '''printf() {
  if [[ "$#" == 2 && "$1" == '%s\\n' && "$2" == 0 ]]; then
    builtin printf '%s' "$2"
    return 1
  fi
  builtin printf "$@"
}
''' + recipe
                result = subprocess.run(['bash', '-c', wave_recipe], cwd=project, env=env,
                                        capture_output=True, text=True, timeout=10)
            finally:
                if scenario in sibling_cases:
                    sibling = parallel / 'WP-3'
                    if not (sibling / 'provider-stopped').exists():
                        (sibling / 'release-worker').touch()
                        deadline = time.monotonic() + 2
                        while not (sibling / '.done').exists() and time.monotonic() < deadline:
                            time.sleep(0.01)
                if scenario == 'timeout':
                    worker = parallel / 'WP-1'
                    (worker / 'release-worker').touch()
                    deadline = time.monotonic() + 2
                    while not (worker / 'worker-released').exists() and time.monotonic() < deadline:
                        time.sleep(0.01)
                    assert (worker / 'worker-released').exists(), 'timeout fixture did not acknowledge cleanup'
            second = parallel / 'WP-2'
            valid = result.returncode == 0 and (second / 'launched').exists()
            if scenario == 'transitively ordered shared output':
                valid = valid and (parallel / 'WP-3/launched').exists()
            if scenario.startswith('final '):
                valid = (result.returncode != 0 and (second / 'launched').exists()
                         and 'All waves executed.' not in result.stdout)
                if scenario == 'final failed':
                    prior = next(parallel.glob('run-results.*'))
                    launcher = second / 'launch.sh'
                    launcher.write_text(launcher.read_text().replace('"7" > exit-code', '"0" > exit-code'))
                    retry = subprocess.run(['bash', '-c', recipe], cwd=project,
                                           env=dict(env, PARALLEL_RETRY_FROM=str(prior)),
                                           capture_output=True, text=True, timeout=10)
                    new_run = next(path for path in parallel.glob('run-results.*') if path != prior)
                    report = subprocess.run(['bash', '-c', summary], cwd=project,
                                            env=dict(env, PARALLEL_RESULTS_DIR=str(new_run)),
                                            capture_output=True, text=True, timeout=5)
                    valid = (valid and retry.returncode == report.returncode == 0
                             and (parallel / 'WP-1/launched').read_text() == 'launched\n'
                             and (second / 'launched').read_text() == 'launched\nlaunched\n'
                             and 'Total: 2 | Succeeded: 2 | Failed: 0 | Incomplete: 0' in report.stdout)
                    if not valid:
                        failures.append(f'{tree}: selective retry: {retry.stdout}{retry.stderr}{report.stdout}{report.stderr}')
            elif scenario == 'instruction write failure':
                valid = (result.returncode != 0 and not (second / 'launched').exists()
                         and (second / 'instructions.md').is_dir()
                         and 'could not prepare dependency instructions for WP-2' in result.stderr
                         and 'All waves executed.' not in result.stdout)
            elif scenario not in successful_plans:
                valid = (result.returncode != 0 and not (second / 'launched').exists()
                         and (second / 'instructions.md').read_text() == 'original instructions\n'
                         and 'All waves executed.' not in result.stdout)
            if scenario in ('late success', 'worker exits without marker'):
                valid = valid and not (project / 'clock.launcher-unsettled').exists()
            if scenario in worker_exit_cases:
                valid = (valid and 'WP-1 launcher exited with status 19' in result.stderr
                         and 'TIMEOUT' not in result.stderr)
            if scenario in sibling_cases:
                valid = (valid and (sibling / 'provider-ready').exists()
                         and (sibling / 'provider-stopped').exists()
                         and (sibling / 'pid').exists()
                         and any(parallel.glob('run-results.*/.pending-WP-3/output.md'))
                         and 'TIMEOUT' not in result.stderr)
            if scenario == 'timeout':
                valid = valid and 'TIMEOUT: Wave 1' in result.stderr
            if scenario in ('success', 'plan replaced after admission', 'unclearable stale evidence',
                            'partial result write', 'partial status read', 'truncated status',
                            'extra status line', 'worker fails after marker'):
                run_dirs = list(parallel.glob('run-results.*'))
                summary_env = dict(env, PARALLEL_RESULTS_DIR=str(run_dirs[0]) if run_dirs else '')
                report_checkout = project
                if scenario == 'success':
                    (parallel / 'WP-1/output.md').write_text('overwritten by a later attempt\n')
                    # A new shell may re-enter the checkout through a logical path.
                    report_checkout = project / 'linked-checkout'
                    report_checkout.symlink_to(project, target_is_directory=True)
                    summary_env['PWD'] = str(report_checkout)
                report = subprocess.run(['bash', '-c', summary], cwd=report_checkout, env=summary_env,
                                        capture_output=True, text=True, timeout=5)
                expected = ('WP-1: SUCCESS' if scenario in successful_plans else
                            'WP-1: FAILED (exit code: 19)' if scenario == 'worker fails after marker' else
                            'WP-1: FAILED (exit code: 1)' if scenario == 'unclearable stale evidence' else
                            'WP-1: INCOMPLETE')
                valid = valid and report.returncode == 0 and expected in report.stdout
                if scenario == 'success':
                    valid = (valid and 'Output: 25 bytes' in report.stdout
                             and 'Output: 31 bytes' not in report.stdout)
                if not valid:
                    failures.append(f'{tree}: {scenario} summary: {report.stdout}{report.stderr}')
            if scenario in bad_plans:
                valid = (valid and not (parallel / 'WP-1/launched').exists()
                         and not (parallel / 'WP-1/pid').exists())
            if scenario in ('missing invocation dependency status', 'failed invocation dependency status'):
                valid = (valid and (project / 'clock.invocation-prerequisite-changed').exists()
                         and 'Wave 1 complete' in result.stdout
                         and 'Wave 2 blocked: dependency WP-1 of WP-2' in result.stderr)
            if scenario in ('missing live dependency marker', 'changed live dependency status'):
                dependent_instructions = (second / 'instructions.md').read_text()
                valid = (valid and (project / 'clock.prerequisite-changed').exists()
                         and 'retained worker evidence' in dependent_instructions
                         and 'later attempt output' not in dependent_instructions)
            if scenario in conflicting_outputs:
                valid = valid and 'src/shared.py' in result.stderr and 'WP-1' in result.stderr and 'WP-2' in result.stderr
            if scenario in file_directory_conflicts:
                valid = (valid and all(value in result.stderr for value in
                         ('src/shared.py', 'src/shared.py/nested.py', 'WP-1', 'WP-2')))
            if scenario == 'same-wave dependency':
                valid = valid and 'WP-2 needs all dependencies in earlier waves' in result.stderr
            if not valid:
                failures.append(f'{tree}: {scenario}: rc={result.returncode}, '
                                f'dependent launched={(second / "launched").exists()}\n'
                                + result.stdout + result.stderr)
            checks += 1
if failures:
    raise SystemExit('\n'.join(failures))
print(f'{checks} production wave controls passed')
PY
then test_pass; else test_fail "wave monitor accepted an invalid plan or advanced without successful prerequisites"; fi
test_summary
;;
worktree-bg-isolation)
# Tests for native Claude Code worktree ownership.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Native worktree lifecycle"

HOOKS_JSON="$PROJECT_ROOT/hooks/claude-hooks.json"

test_case "plugin does not replace Claude Code native WorktreeCreate"
if ! jq -e '.hooks.WorktreeCreate // empty' "$HOOKS_JSON" >/dev/null; then
    test_pass
else
    test_fail "WorktreeCreate command hooks replace native Git creation and must return a created path"
fi

test_case "plugin does not replace Claude Code native WorktreeRemove"
if ! jq -e '.hooks.WorktreeRemove // empty' "$HOOKS_JSON" >/dev/null; then
    test_pass
else
    test_fail "WorktreeRemove is paired only with custom non-Git worktree creation"
fi

test_case "plugin does not ship dormant worktree credential writers"
if [[ ! -e "$PROJECT_ROOT/hooks/worktree-setup.sh" && ! -e "$PROJECT_ROOT/hooks/worktree-teardown.sh" ]]; then
    test_pass
else
    test_fail "obsolete worktree hook can persist provider credentials in a repository"
fi

test_case "providers.sh downgrades SUPPORTS_WORKTREE_ISOLATION when flag is false"
if grep -q 'OCTOPUS_WORKTREE_BG_ISOLATION' "$PROJECT_ROOT/scripts/lib/providers.sh"; then
    test_pass
else
    test_fail "providers.sh does not honor OCTOPUS_WORKTREE_BG_ISOLATION"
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

_c6_orig_pwd="$(pwd -P)"
_c6_dir_arg="${BASH_SOURCE[0]%/*}"
[[ "$_c6_dir_arg" == "${BASH_SOURCE[0]}" ]] && _c6_dir_arg="."
case "$_c6_dir_arg" in
    /*) ;;
    *) _c6_dir_arg="${_c6_orig_pwd%/}/$_c6_dir_arg" ;;
esac
_C6_SUITE_DIR="$(CDPATH='' cd -P -- "$_c6_dir_arg" && pwd -P)"
unset _c6_orig_pwd _c6_dir_arg

# shellcheck source=tests/helpers/c6-group-supervisor.sh
source "$_C6_SUITE_DIR/../helpers/c6-group-supervisor.sh"
c6_run_suite_groups "${BASH_SOURCE[0]}" "${octo_groups[@]}"
