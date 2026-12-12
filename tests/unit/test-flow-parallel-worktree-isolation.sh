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

# Run the shipped validation block in a fresh shell for each artifact.
for skill in "${SKILL_FILES[@]}"; do
    gate="$TEST_TMP_DIR/wbs-gate.sh"
    awk '/^# Validate WBS was created$/{grab=1} grab && /^```$/{exit} grab' "$skill" > "$gate"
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

# Step 5 must fail in a plain shell before the workflow launches workers.
for skill in "${SKILL_FILES[@]}"; do
    gate="$TEST_TMP_DIR/instructions-gate.sh"
    awk '/^# Read the declared IDs so gaps in numbering do not change which workers are checked\.$/{grab=1} grab && /^```$/{exit} grab' "$skill" > "$gate"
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
         grab {print}' "$1"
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
    freeze="$(awk '/^# Freeze the selected base once/ {grab=1} grab && /^```$/ {exit} grab {print}' "$skill")"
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

test_case "a failed Git index check retains the worktree and reports failure"
TEST_REAL_GIT="$(command -v git)"
export TEST_REAL_GIT
cat > "$STUB_BIN/git" <<'GITSTUB'
#!/usr/bin/env bash
if [[ "${3:-}" == ls-files ]]; then exit 77; fi
exec "$TEST_REAL_GIT" "$@"
GITSTUB
chmod +x "$STUB_BIN/git"
make_stub 'printf "committed\n" > wp.txt; git add wp.txt; git commit --quiet -m "worker commit"'
run_package WP-INDEXFAIL octo/wp-indexfail
if [[ -f "$TEST_TMP_DIR/.octo-worktree-repo-WP-INDEXFAIL/wp.txt" &&
      "$(cat "$TEST_TMP_DIR/WP-INDEXFAIL/exit-code")" == 1 &&
      -f "$TEST_TMP_DIR/WP-INDEXFAIL/.done" ]]; then
    test_pass
else
    test_fail "failed index inspection discarded work or reported success"
fi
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
test_suite "Parallel wave success gates"
test_case "invalid plans stop launch and unsuccessful prerequisites stop dependent waves"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import json
import os
from pathlib import Path
import re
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
                    'ordered file replacement', 'similar output names')
worker_exit_cases = ('worker exits without marker', 'worker fails after marker')
sibling_cases = ('launcher failure cancels sibling', 'reported failure cancels sibling')
for tree in ('.claude/skills', 'skills', 'codex-skills'):
    text = (root / tree / 'flow-parallel/SKILL.md').read_text()
    section = text.split('**Wave-based launch sequence:**', 1)[1]
    recipe = re.search(r'```bash\n(.*?)\n```', section, re.S)[1]
    for scenario in ('success', 'failed', 'missing status', 'invalid status',
                     'timeout', 'missing dependency', 'failed dependency',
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
if [[ "$1" == .octo/parallel/WP-1/exit-code && ! -e "$WAVE_CLOCK.prerequisite-changed" ]]; then
  # Return the real terminal code to Wave 1, then change its retained evidence.
  case "${WAVE_SCENARIO:-}" in
    "missing dependency")
      /bin/cat "$@" || exit $?
      rm -f .octo/parallel/WP-1/.done || exit $?
      : > "$WAVE_CLOCK.prerequisite-changed"
      exit
      ;;
    "failed dependency")
      /bin/cat "$@" || exit $?
      printf '9\n' > "$1" || exit $?
      : > "$WAVE_CLOCK.prerequisite-changed"
      exit
      ;;
  esac
fi
exec /bin/cat "$@"
''')
            cat.chmod(0o755)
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
                script = 'cd "$(dirname "$0")" || exit 1\nprintf "launched\\n" > launched\n'
                if scenario == 'late success':
                    script += '/bin/sleep 0.05\n'
                script += 'printf "retained worker evidence\\n" > output.md\n'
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
                    if not affected or status_case != 'missing status':
                        script += f'printf "%s\\n" "{code if affected else "0"}" > exit-code\n'
                    script += 'touch .done\n'
                    if affected and scenario == 'worker fails after marker':
                        script += 'exit 19\n'
                (directory / 'launch.sh').write_text(script)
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
            env = dict(os.environ, PATH=str(binary) + ':' + os.environ['PATH'],
                       WAVE_SCENARIO=scenario, WAVE_CLOCK=str(project / 'clock'),
                       CLAUDE_PLUGIN_ROOT=str(project / 'inert-plugin'),
                       CODEX_PLUGIN_ROOT=str(project / 'inert-plugin'))
            try:
                result = subprocess.run(['bash', '-c', recipe], cwd=project, env=env,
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
                         and (sibling / 'pid').exists() and (sibling / 'output.md').exists()
                         and 'TIMEOUT' not in result.stderr)
            if scenario == 'timeout':
                valid = valid and 'TIMEOUT: Wave 1' in result.stderr
            if scenario in bad_plans:
                valid = (valid and not (parallel / 'WP-1/launched').exists()
                         and not (parallel / 'WP-1/pid').exists())
            if scenario in ('missing dependency', 'failed dependency'):
                valid = (valid and (parallel / 'WP-1/launched').exists()
                         and 'Wave 1 complete' in result.stdout
                         and 'Wave 2 blocked: dependency WP-1 of WP-2' in result.stderr)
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
