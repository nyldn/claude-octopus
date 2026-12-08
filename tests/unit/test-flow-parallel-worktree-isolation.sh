#!/usr/bin/env bash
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

FIXTURE_RUN_ID=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

# Run the shipped validation block in a fresh shell for each artifact.
for skill in "${SKILL_FILES[@]}"; do
    gate="$TEST_TMP_DIR/wbs-gate.sh"
    awk '/^# Validate WBS was created$/{grab=1} grab && /^```$/{exit} grab' "$skill" | sed "s/<run-id>/$FIXTURE_RUN_ID/g" > "$gate"
    fixture="$TEST_TMP_DIR/wbs"
    mkdir -p "$fixture/.octo/parallel/$FIXTURE_RUN_ID"
    wbs="$fixture/.octo/parallel/$FIXTURE_RUN_ID/wbs.json"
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
    awk '/^# Read the declared IDs so gaps in numbering do not change which workers are checked\.$/{grab=1} grab && /^```$/{exit} grab' "$skill" | sed "s/<run-id>/$FIXTURE_RUN_ID/g" > "$gate"
    for state in missing-wbs malformed-wbs empty-packages missing-instructions missing-launch complete sparse-complete sparse-missing-launch; do
        test_case "${skill#"$PROJECT_ROOT"/} instruction validation with $state"
        fixture="$TEST_TMP_DIR/instructions-$state"
        parallel="$fixture/.octo/parallel/$FIXTURE_RUN_ID"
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

# Run the complete launcher-writing block, including its outer-shell setup.
for index in "${!SKILL_FILES[@]}"; do
    skill="${SKILL_FILES[$index]}"
    writer="$TEST_TMP_DIR/launch-writer.sh"
    fixture="$TEST_TMP_DIR/launch-writer-$index"
    package="$fixture/.octo/parallel/$FIXTURE_RUN_ID/WP-1"
    mkdir -p "$package"
    awk '/^#### `launch[.]sh`$/{section=1}
         code && /^```$/{exit}
         code {print}
         section && /^```bash$/{code=1}' "$skill" > "$writer"

    test_case "${skill#"$PROJECT_ROOT"/} writes the launcher from a fresh shell"
    sed -e "s/<run-id>/$FIXTURE_RUN_ID/g" -e 's/WP-N/WP-1/g' "$writer" > "$fixture/render.sh"
    if (cd "$fixture" && unset RUN_ID PARALLEL_DIR && bash "$fixture/render.sh") &&
       [[ -x "$package/launch.sh" ]] && bash -n "$package/launch.sh"; then
        test_pass
    else
        test_fail "expected an executable launcher inside the selected run"
    fi

    test_case "${skill#"$PROJECT_ROOT"/} rejects an invalid launcher run ID"
    rm -f "$package/launch.sh"
    sed -e 's/<run-id>/invalid/g' -e 's/WP-N/WP-1/g' "$writer" > "$fixture/render.sh"
    rc=0
    output="$(cd "$fixture" && PARALLEL_DIR="${package%/*}" bash "$fixture/render.sh" 2>&1)" || rc=$?
    if [[ "$rc" == 1 && "$output" == 'ERROR: select the saved Parallel run ID' &&
          ! -e "$package/launch.sh" ]]; then
        test_pass
    else
        test_fail "expected invalid run ID to stop before writing a launcher"
    fi
done

# The launch template lives in a fenced heredoc inside the skill. Render it the
# way the orchestrator does rather than re-stating it here, so the test tracks
# the shipped text.
extract_launch_template() {
    # Read the authored heredoc so the test exercises the shipped launcher.
    awk '/^cat > "[^"]+\/WP-N\/launch\.sh" << .LAUNCHEOF.$/ {grab=1; next}
         grab && /^LAUNCHEOF$/ {exit}
         grab {print}' "$1"
}

render_launch() {
    # Substitute the package's explicit project, branch, and base ref.
    local skill="$1" root="$2" wp_id="$3" branch="$4" base="$5" out="$6"
    local run_id="${7:-$FIXTURE_RUN_ID}"
    base="$(git -C "$root" rev-parse --verify "$base^{commit}")" || return 1
    extract_launch_template "$skill" \
        | sed -e "s|<absolute-project-root-path>|$root|g" \
              -e "s|WP_ID=\"WP-N\"|WP_ID=\"$wp_id\"|" \
              -e "s|<wp-branch-name>|$branch|g" \
              -e "s|<run-id>|$run_id|g" \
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
    PACKAGE_LAUNCH_STATUS=0
    ( PATH="$STUB_BIN:$PATH" HOME="$TEST_TMP_DIR/home" bash "$dir/launch.sh" ) >/dev/null 2>&1 || PACKAGE_LAUNCH_STATUS=$?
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
stale_dir="$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-WP-STALEBASE"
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

test_case "a committed package keeps its commit and checkout for review"
run_package WP-CLEAN octo/wp-clean
commits="$(git -C "$FIXTURE" rev-list --count main..octo/wp-clean 2>/dev/null || echo 0)"
registered="$(git -C "$FIXTURE" worktree list --porcelain)"
if [[ "$commits" == "1" && -f "$FIXTURE/../.octo-worktree-repo-$FIXTURE_RUN_ID-WP-CLEAN/wp.txt" ]] &&
    grep -q '^branch refs/heads/octo/wp-clean$' <<< "$registered"; then
    test_pass
else
    test_fail "commits=$commits; committed package worktree or registration was lost"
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
kept_dir="$FIXTURE/../.octo-worktree-repo-$FIXTURE_RUN_ID-WP-3"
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
        retained="$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-$wp"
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
git -C "$FIXTURE" worktree remove "$FIXTURE/../.octo-worktree-repo-$FIXTURE_RUN_ID-WP-4" --force 2>/dev/null || true

test_case "sibling projects keep separate worktrees for the same package ID"
OTHER_FIXTURE="$TEST_TMP_DIR/other-repo"
git clone --quiet "$FIXTURE" "$OTHER_FIXTURE"
git -C "$OTHER_FIXTURE" checkout --quiet main
make_stub 'printf "retained\n" > retained.txt; echo done'
run_package WP-SIB octo/wp-sibling
run_package WP-SIB octo/wp-sibling "$OTHER_FIXTURE"
if [[ -f "$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-WP-SIB/retained.txt" &&
      -f "$TEST_TMP_DIR/.octo-worktree-other-repo-$FIXTURE_RUN_ID-WP-SIB/retained.txt" ]]; then
    test_pass
else
    test_fail "sibling projects shared or lost their worktree"
fi

test_case "an existing worktree from another repository is rejected"
foreign_dir="$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-WP-FOREIGN"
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
wrong_dir="$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-WP-WRONG"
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

# A worker can hide a local change after committing.
for index in "${!SKILL_FILES[@]}"; do
    for flag in assume-unchanged skip-worktree; do
        for change in edit delete; do
            test_case "cleanup retains $flag $change in host $index"
            wp="WP-HIDDEN-$index-$flag-$change"
            action='printf "hidden local work\n" > wp.txt'
            [[ "$change" != delete ]] || action='rm wp.txt'
            make_stub "printf 'committed\\n' > wp.txt; git add wp.txt; git commit --quiet -m 'worker commit'; git update-index --$flag wp.txt; $action"
            run_package "$wp" "octo/$wp" "$FIXTURE" main "${SKILL_FILES[$index]}"
            retained="$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-$wp"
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
if [[ -f "$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-WP-INDEXFAIL/wp.txt" &&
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
failed_dir="$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-WP-STATUSFAIL"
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
        retained="$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-$wp"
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

# An otherwise successful worker must not report success when final evidence
# cannot be written. The fixture obstructs each path only after launch.
mkdir -p "$PLUGIN_DIR/scripts"
cat > "$PLUGIN_DIR/scripts/agent-registry.sh" <<'REGISTRYSTUB'
#!/usr/bin/env bash
if [[ "$1" == update ]]; then
    printf '%s\n' "$4" >> "$MARKER_DIR/registry-status"
    if [[ "$4" == done ]]; then
        if [[ ! -f "$MARKER_DIR/.done" || "$(cat "$MARKER_DIR/exit-code")" != 0 ]]; then
            : > "$MARKER_DIR/premature-completion"
        fi
        if [[ -n "${LATE_WORKTREE_WRITE:-}" ]]; then
            printf 'late worker output\n' > "$LATE_WORKTREE_WRITE"
        fi
    fi
fi
REGISTRYSTUB
chmod +x "$PLUGIN_DIR/scripts/agent-registry.sh"

make_stub 'printf "late.txt\n" > .gitignore; git add .gitignore; git commit --quiet -m "ignore worker output"'
for index in "${!SKILL_FILES[@]}"; do
    wp="WP-LATE-WRITE-$index"
    marker_dir="$TEST_TMP_DIR/$wp"
    retained="$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-$wp"
    test_case "${SKILL_FILES[$index]#"$PROJECT_ROOT"/} retains ignored output written during finalization"
    MARKER_DIR="$marker_dir" LATE_WORKTREE_WRITE="$retained/late.txt" \
        run_package "$wp" "octo/$wp" "$FIXTURE" main "${SKILL_FILES[$index]}"
    if [[ "$PACKAGE_LAUNCH_STATUS" == 0 && -f "$marker_dir/.done" && -f "$retained/late.txt" ]] &&
       [[ "$(cat "$retained/late.txt")" == 'late worker output' ]] &&
       git -C "$retained" check-ignore -q -- late.txt; then
        test_pass
    else
        test_fail "successful finalization lost ignored worker output"
    fi
done

make_stub 'printf "committed\n" > wp.txt; git add wp.txt; git commit --quiet -m "worker commit"; mkdir "$MARKER_DIR/$OBSTRUCTED_EVIDENCE"'
for index in "${!SKILL_FILES[@]}"; do
    for evidence in commit-count exit-code .done; do
        wp="WP-EVIDENCE-$index-${evidence#.}"
        test_case "${SKILL_FILES[$index]#"$PROJECT_ROOT"/} fails safely when $evidence cannot be written"
        marker_dir="$TEST_TMP_DIR/$wp"
        MARKER_DIR="$marker_dir" OBSTRUCTED_EVIDENCE="$evidence" \
            run_package "$wp" "octo/$wp" "$FIXTURE" main "${SKILL_FILES[$index]}"
        retained="$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-$wp"
        evidence_ok=false
        case "$evidence" in
            commit-count)
                [[ -f "$marker_dir/.done" && "$(cat "$marker_dir/exit-code")" == 1 ]] && evidence_ok=true
                ;;
            exit-code)
                [[ ! -e "$marker_dir/.done" ]] && evidence_ok=true
                ;;
            .done)
                [[ ! -f "$marker_dir/.done" && "$(cat "$marker_dir/exit-code")" == 1 ]] && evidence_ok=true
                ;;
        esac
        if [[ "$PACKAGE_LAUNCH_STATUS" == 1 && "$evidence_ok" == true &&
              -d "$marker_dir/$evidence" && -f "$retained/wp.txt" &&
              "$(cat "$marker_dir/registry-status")" == failed ]] &&
           grep -Fq 'retained ' "$marker_dir/agent.log"; then
            test_pass
        else
            test_fail "worker reported success or discarded its worktree after a failed $evidence write"
        fi
    done
done

# Bound the real launcher and its children so an evidence FIFO fails the test
# promptly even when the broken launcher waits indefinitely for a reader.
run_bounded_launcher() (
    local launch="$1"
    PATH="$STUB_BIN:$PATH" HOME="$TEST_TMP_DIR/home" exec python3 - "$launch" <<'PYTHON'
import os
import signal
import subprocess
import sys

launcher = None
cancelled = None
timed_out = False


def cancel(signum, _frame):
    global cancelled
    cancelled = signum
    if launcher is not None:
        raise SystemExit(128 + signum)


signals = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
for signum in signals:
    signal.signal(signum, cancel)
try:
    launcher = subprocess.Popen(
        ["bash", sys.argv[1]], start_new_session=True,
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    )
    if cancelled is not None:
        sys.exit(128 + cancelled)
    sys.exit(launcher.wait(timeout=5))
except subprocess.TimeoutExpired:
    timed_out = True
    sys.exit(124)
finally:
    for signum in signals:
        signal.signal(signum, signal.SIG_IGN)
    if launcher is not None and (timed_out or cancelled is not None or launcher.poll() is None):
        try:
            os.killpg(launcher.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        launcher.wait()
PYTHON
)

test_case "cancelling the bounded fixture reaps its detached launcher"
if (
    cancel_dir="$TEST_TMP_DIR/cancel-launcher"
    mkdir -p "$cancel_dir"
    cat > "$cancel_dir/blocked.sh" <<'CANCELSTUB'
printf '%s %s\n' "$PPID" "$$" > "$0.tmp"
mv "$0.tmp" "$0.pids"
exec sleep 30
CANCELSTUB
    STUB_BIN="$STUB_BIN" TEST_TMP_DIR="$TEST_TMP_DIR" python3 - \
        "$(declare -f run_bounded_launcher)" "$cancel_dir/blocked.sh" <<'PYTHON'
import os
from pathlib import Path
import signal
import subprocess
import sys
import time

definition, script = sys.argv[1:]
pid_file = Path(script + '.pids')
launcher_pid = None
with subprocess.Popen(['bash', '-c', definition + '\nrun_bounded_launcher "$1"', 'test', script]) as driver:
    try:
        deadline = time.monotonic() + 3
        while not pid_file.is_file() and time.monotonic() < deadline:
            time.sleep(0.02)
        supervisor_pid, launcher_pid = map(int, pid_file.read_text().split())
        os.kill(supervisor_pid, signal.SIGTERM)
        assert driver.wait(timeout=3) == 143
        try:
            os.kill(launcher_pid, 0)
        except ProcessLookupError:
            launcher_pid = None
        else:
            raise AssertionError('detached launcher survived cancellation')
    finally:
        if launcher_pid is not None:
            try:
                os.killpg(launcher_pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        if driver.poll() is None:
            driver.kill()
PYTHON
); then
    test_pass
else
    test_fail "bounded fixture left its detached child running"
fi

make_stub 'printf "committed\n" > wp.txt; git add wp.txt; git commit --quiet -m "worker commit"; mkfifo "$MARKER_DIR/$OBSTRUCTED_EVIDENCE"'
for index in "${!SKILL_FILES[@]}"; do
    for evidence in .done exit-code commit-count; do
        wp="WP-FIFO-$index-${evidence#.}"
        marker_dir="$TEST_TMP_DIR/$wp"
        mkdir -p "$marker_dir"
        printf 'do the thing\n' > "$marker_dir/instructions.md"
        render_launch "${SKILL_FILES[$index]}" "$FIXTURE" "$wp" "octo/$wp" main "$marker_dir/launch.sh"
        test_case "${SKILL_FILES[$index]#"$PROJECT_ROOT"/} does not block on a FIFO at $evidence"
        rc=0
        MARKER_DIR="$marker_dir" OBSTRUCTED_EVIDENCE="$evidence" \
            run_bounded_launcher "$marker_dir/launch.sh" || rc=$?
        if [[ "$rc" == 1 && -p "$marker_dir/$evidence" &&
              -f "$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-$wp/wp.txt" &&
              -f "$marker_dir/registry-status" && "$(cat "$marker_dir/registry-status")" == failed ]]; then
            test_pass
        else
            test_fail "expected a recorded failure and retained worktree, got launcher status $rc"
        fi
    done
done

test_case "interrupted marker writes cannot publish completion evidence"
if python3 -I - "$TEST_TMP_DIR" "${SKILL_FILES[@]}" <<'PYTHON'
from pathlib import Path
import subprocess
import sys
import tempfile

interrupt = """
import os
from pathlib import Path

original_open = Path.open

def interrupt_write(path, mode="r", *args, **kwargs):
    handle = original_open(path, mode, *args, **kwargs)
    if path.name == ".done" and mode in ("w", "x"):
        os._exit(79)
    return handle

Path.open = interrupt_write
"""
for skill in sys.argv[2:]:
    recipe = Path(skill).read_text().split("write_evidence() {", 1)[1]
    code = recipe.split("<<'PYTHON'\n", 1)[1].split("\nPYTHON", 1)[0]
    with tempfile.TemporaryDirectory(dir=sys.argv[1]) as directory:
        marker = Path(directory) / ".done"
        attempt = "a" * 32
        result = subprocess.run([sys.executable, "-I", "-c", interrupt + code, str(marker), attempt],
                                timeout=2, check=False)
        assert result.returncode == 79, (skill, result.returncode)
        assert not marker.exists(), f"{skill}: interrupted write published the completion marker"
        subprocess.run([sys.executable, "-I", "-c", code, str(marker), attempt], timeout=2, check=True)
        assert marker.read_text() == attempt + "\n", skill
PYTHON
then test_pass; else test_fail "marker was published before the full attempt ID was written"; fi

make_stub 'printf "committed\n" > wp.txt; git add wp.txt; git commit --quiet -m "worker commit"'
real_python="$(command -v python3)"
mkdir -p "$TEST_TMP_DIR/marker-bin"
cat > "$TEST_TMP_DIR/marker-bin/python3" <<'PYTHONSTUB'
#!/bin/bash
if [[ "$#" == 4 && "$3" == "$MARKER_DIR/.done" && ! -e "$3" ]]; then
    mkdir "$3" || exit 1
fi
exec "$PARALLEL_TEST_PYTHON" "$@"
PYTHONSTUB
chmod +x "$TEST_TMP_DIR/marker-bin/python3"
for index in "${!SKILL_FILES[@]}"; do
    wp="WP-LATE-MARKER-$index"
    marker_dir="$TEST_TMP_DIR/$wp"
    test_case "${SKILL_FILES[$index]#"$PROJECT_ROOT"/} retains the worktree if the final marker cannot publish"
    MARKER_DIR="$marker_dir" PARALLEL_TEST_PYTHON="$real_python" PATH="$TEST_TMP_DIR/marker-bin:$PATH" \
        run_package "$wp" "octo/$wp" "$FIXTURE" main "${SKILL_FILES[$index]}"
    if [[ "$PACKAGE_LAUNCH_STATUS" == 1 && -d "$marker_dir/.done" &&
          "$(cat "$marker_dir/exit-code")" == 1 &&
          "$(cat "$marker_dir/registry-status")" == failed &&
          -f "$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-$wp/wp.txt" ]]; then
        test_pass
    else
        test_fail "late marker failure lost its checkout or failed to record failure"
    fi
done

make_stub 'printf "committed\n" > wp.txt; git add wp.txt; git commit --quiet -m "worker commit"'
for index in "${!SKILL_FILES[@]}"; do
    wp="WP-FINALIZE-$index"
    marker_dir="$TEST_TMP_DIR/$wp"
    test_case "${SKILL_FILES[$index]#"$PROJECT_ROOT"/} publishes completion evidence before recording registry success"
    MARKER_DIR="$marker_dir" run_package "$wp" "octo/$wp" "$FIXTURE" main "${SKILL_FILES[$index]}"
    if [[ "$PACKAGE_LAUNCH_STATUS" == 0 && -f "$marker_dir/.done" &&
          "$(cat "$marker_dir/exit-code")" == 0 && "$(cat "$marker_dir/registry-status")" == done &&
          ! -e "$marker_dir/premature-completion" ]]; then
        test_pass
    else
        test_fail "worker recorded registry success before publishing its success marker"
    fi
done

make_stub 'printf "committed\n" > wp.txt; git add wp.txt; git commit --quiet -m "worker commit"; git worktree lock "$PWD"'
for index in "${!SKILL_FILES[@]}"; do
    wp="WP-CLEANUP-$index"
    marker_dir="$TEST_TMP_DIR/$wp"
    test_case "${SKILL_FILES[$index]#"$PROJECT_ROOT"/} publishes success and retains a locked worktree"
    MARKER_DIR="$marker_dir" run_package "$wp" "octo/$wp" "$FIXTURE" main "${SKILL_FILES[$index]}"
    if [[ "$PACKAGE_LAUNCH_STATUS" == 0 && -f "$marker_dir/.done" &&
          "$(cat "$marker_dir/exit-code")" == 0 && "$(cat "$marker_dir/registry-status")" == done &&
          -f "$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-$wp/wp.txt" ]] &&
       grep -q 'review the checkout before removing it' "$marker_dir/agent.log"; then
        test_pass
    else
        test_fail "cleanup failure changed the worker result or lost the checkout"
    fi
done

make_stub '[[ -f "$MARKER_DIR/agent.log" ]] || exit 81; printf "uncommitted\n" > wp.txt; rm "$MARKER_DIR/agent.log"; mkfifo "$MARKER_DIR/agent.log"; printf "worker stderr\n" >&2'
for index in "${!SKILL_FILES[@]}"; do
    wp="WP-LOG-FIFO-$index"
    marker_dir="$TEST_TMP_DIR/$wp"
    mkdir -p "$marker_dir"
    printf 'do the thing\n' > "$marker_dir/instructions.md"
    render_launch "${SKILL_FILES[$index]}" "$FIXTURE" "$wp" "octo/$wp" main "$marker_dir/launch.sh"
    test_case "${SKILL_FILES[$index]#"$PROJECT_ROOT"/} preserves diagnostics when the agent log path is replaced"
    rc=0
    MARKER_DIR="$marker_dir" run_bounded_launcher "$marker_dir/launch.sh" || rc=$?
    if [[ "$rc" == 0 && -f "$marker_dir/agent.log" && -f "$marker_dir/.done" &&
          "$(cat "$marker_dir/exit-code")" == 0 &&
          -f "$TEST_TMP_DIR/.octo-worktree-repo-$FIXTURE_RUN_ID-$wp/wp.txt" ]] &&
       grep -Fxq 'worker stderr' "$marker_dir/agent.log" &&
       grep -Fq 'uncommitted changes or ignored files present' "$marker_dir/agent.log"; then
        test_pass
    else
        test_fail "expected a completed launcher with a retained checkout, got status $rc"
    fi
done

make_stub 'rm "$MARKER_DIR/agent.log" && mkdir "$MARKER_DIR/agent.log" || exit 82; printf "worker stderr\n" >&2'
for index in "${!SKILL_FILES[@]}"; do
    wp="WP-LOG-DIR-$index"
    marker_dir="$TEST_TMP_DIR/$wp"
    test_case "${SKILL_FILES[$index]#"$PROJECT_ROOT"/} retains the private log if agent.log is a directory"
    MARKER_DIR="$marker_dir" run_package "$wp" "octo/$wp" "$FIXTURE" main "${SKILL_FILES[$index]}"
    retained_logs=("$marker_dir"/.worker-log.*/agent.log)
    if [[ "$PACKAGE_LAUNCH_STATUS" == 0 && -d "$marker_dir/agent.log" &&
          -f "$marker_dir/.done" && -f "${retained_logs[0]}" ]] &&
       grep -Fxq 'worker stderr' "${retained_logs[0]}" &&
       grep -Fq 'no commits beyond' "${retained_logs[0]}"; then
        test_pass
    else
        test_fail "could not find preserved worker and launcher diagnostics"
    fi
done

make_stub 'printf "started\n" >> visits.txt; printf "attempt %s\n" "$(wc -l < visits.txt | tr -d " ")" >&2'
for index in "${!SKILL_FILES[@]}"; do
    wp="WP-RUN-$index"
    first_run=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
    second_run=cccccccccccccccccccccccccccccccc
    first_branch="octo/parallel/$first_run/$wp"
    second_branch="octo/parallel/$second_run/$wp"
    marker_dir="$TEST_TMP_DIR/$wp"
    mkdir -p "$marker_dir"
    printf 'do the thing\n' > "$marker_dir/instructions.md"
    render_launch "${SKILL_FILES[$index]}" "$FIXTURE" "$wp" "$first_branch" main "$marker_dir/launch.sh" "$first_run"
    first_rc=0
    run_bounded_launcher "$marker_dir/launch.sh" &&
        chmod 600 "$marker_dir/agent.log" &&
        run_bounded_launcher "$marker_dir/launch.sh" || first_rc=$?
    test_case "${SKILL_FILES[$index]#"$PROJECT_ROOT"/} preserves earlier retry diagnostics"
    previous_logs=("$marker_dir"/.previous-worker-log.*/agent.log)
    if [[ -f "${previous_logs[0]}" ]] &&
       grep -Fxq 'attempt 1' "${previous_logs[0]}" &&
       grep -Fxq 'attempt 2' "$marker_dir/agent.log"; then
        test_pass
    else
        test_fail "the second attempt replaced the first attempt's diagnostics"
    fi
    test_case "${SKILL_FILES[$index]#"$PROJECT_ROOT"/} preserves same-run retries and isolates a new run with the same package ID"
    render_launch "${SKILL_FILES[$index]}" "$FIXTURE" "$wp" "$second_branch" main "$marker_dir/launch.sh" "$second_run"
    second_rc=0
    run_bounded_launcher "$marker_dir/launch.sh" || second_rc=$?
    first_tree="$(git -C "$FIXTURE" worktree list --porcelain | awk -v branch="refs/heads/$first_branch" '$1 == "worktree" {path = substr($0, 10)} $1 == "branch" && $2 == branch {print path}')"
    second_tree="$(git -C "$FIXTURE" worktree list --porcelain | awk -v branch="refs/heads/$second_branch" '$1 == "worktree" {path = substr($0, 10)} $1 == "branch" && $2 == branch {print path}')"
    if [[ "$first_rc" == 0 && "$second_rc" == 0 && -n "$first_tree" && -n "$second_tree" &&
          "$first_tree" != "$second_tree" && "$(cat "$first_tree/visits.txt")" == $'started\nstarted' &&
          "$(cat "$second_tree/visits.txt")" == started ]]; then
        test_pass
    else
        test_fail "first run/retry status $first_rc, new run status $second_rc or checkout reused"
    fi
done


test_case "overlapping Parallel runs preserve separate WBS, worker evidence, and registry entries"
cp "$PROJECT_ROOT/scripts/agent-registry.sh" "$PLUGIN_DIR/scripts/agent-registry.sh"
if python3 -I - "$PROJECT_ROOT" "$TEST_TMP_DIR" "$PLUGIN_FIXTURE" <<'PYTHON'
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time

root, fixture, plugin = map(Path, sys.argv[1:])
first = None
cancelled = None


def cancel(signum, _frame):
    global cancelled
    cancelled = signum
    if first is not None:
        raise SystemExit(128 + signum)


signals = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
for signum in signals:
    signal.signal(signum, cancel)

for host in ('.claude/skills', 'skills', 'codex-skills'):
    skill = (root / host / 'flow-parallel/SKILL.md').read_text()
    setup = re.search(r'^# Create parallel coordination directory\n.*?^WBSEOF$', skill, re.M | re.S)[0]
    template = re.search(r'^cat > "[^"\n]+/WP-N/launch.sh" << \'LAUNCHEOF\'\n(.*?)^LAUNCHEOF$',
                         skill, re.M | re.S)[1]
    with tempfile.TemporaryDirectory(dir=fixture) as scratch:
        top = Path(scratch)
        project = top / 'project'
        project.mkdir()
        env = dict(os.environ, CLAUDE_PLUGIN_ROOT=str(plugin), CODEX_PLUGIN_ROOT=str(plugin),
                   PATH=f"{top}:{os.environ['PATH']}", HOME=str(top / 'operator'))
        subprocess.run(['git', 'init', '-qb', 'main', str(project)], check=True)
        subprocess.run(['git', '-C', str(project), '-c', 'user.name=test', '-c', 'user.email=test@example.com',
                        'commit', '--allow-empty', '-qm', 'seed'], check=True)
        base = subprocess.check_output(['git', '-C', str(project), 'rev-parse', 'HEAD'], text=True).strip()
        stub = top / 'claude'
        stub.write_text("""#!/bin/bash
read -r label
printf '%s\n' "$label"
if [[ "$label" == first ]]; then
  touch "$FIXTURE_GATE"
  while [[ ! -e "$FIXTURE_GATE.release" ]]; do sleep .03; done
fi
""")
        stub.chmod(0o755)
        gate = top / 'ready'
        env['FIXTURE_GATE'] = str(gate)

        runs = []
        for label in ('first', 'second'):
            output = subprocess.check_output(['bash', '-c', setup], env=env, cwd=project, text=True)
            run_id = re.search(r'^RUN_ID=([0-9a-f]{32})$', output, re.M)[1]
            directory = project / '.octo/parallel' / run_id
            wbs = directory / 'wbs.json'
            plan = json.loads(wbs.read_text().replace('<run-id>', run_id))
            plan['task'] = label
            wbs.write_text(json.dumps(plan))
            package = directory / 'WP-1'
            package.mkdir()
            (package / 'instructions.md').write_text(label + '\n')
            launch = template.replace('<absolute-project-root-path>', str(project))
            launch = launch.replace('<wp-branch-name>', f'octo/parallel/{run_id}/WP-1')
            launch = launch.replace('<run-id>', run_id).replace('<base-ref>', base)
            launch = launch.replace('WP_ID="WP-N"', 'WP_ID="WP-1"')
            (package / 'launch.sh').write_text(launch)
            runs.append((run_id, wbs, package))

        first_id, first_plan, first_package = runs[0]
        second_id, second_plan, second_package = runs[1]
        first_launch = ['bash', str(first_package / 'launch.sh')]
        try:
            first = subprocess.Popen(first_launch, env=env, start_new_session=True,
                                     stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
            if cancelled is not None:
                sys.exit(128 + cancelled)
            deadline = time.monotonic() + 5
            while not gate.exists() and first.poll() is None and time.monotonic() < deadline:
                time.sleep(.03)
            assert gate.exists(), (host, first.poll())
            duplicate = subprocess.run(first_launch, env=env, capture_output=True, text=True, timeout=5)
            assert duplicate.returncode and 'already has an active launcher' in duplicate.stderr, duplicate
            second = subprocess.run(['bash', str(second_package / 'launch.sh')], env=env,
                                    capture_output=True, text=True, timeout=5)
            assert second.returncode == 0, second.stderr
            assert not (first_package / '.done').exists()
            assert (first_package / 'output.md').read_text() == 'first\n'
            assert (second_package / 'output.md').read_text() == 'second\n'
            Path(str(gate) + '.release').touch()
            assert first.wait(timeout=5) == 0
        finally:
            for signum in signals:
                signal.signal(signum, signal.SIG_IGN)
            if first is not None and first.poll() is None:
                try:
                    os.killpg(first.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                first.wait()
            first = None
            for signum in signals:
                signal.signal(signum, cancel)

        assert json.loads(first_plan.read_text())['task'] == 'first'
        assert json.loads(second_plan.read_text())['task'] == 'second'
        for _, _, package in runs:
            assert (package / '.done').is_file() and (package / 'exit-code').read_text() == '0\n'
        registry = subprocess.check_output(['bash', str(plugin / 'scripts/agent-registry.sh'), 'list', '--json'],
                                           cwd=project, env=env, text=True)
        assert {row['id']: row['status'] for row in json.loads(registry)} == {
            f'parallel-{first_id}-WP-1': 'done', f'parallel-{second_id}-WP-1': 'done',
        }

# The registry can initialize and read without Python. A failed temporary
# initialization write must leave the live path absent and report failure.
with tempfile.TemporaryDirectory(dir=fixture) as scratch:
    top = Path(scratch)
    commands = top / 'bin'
    commands.mkdir()
    for command in ('dirname', 'jq', 'ln', 'mkdir', 'mktemp', 'rm'):
        (commands / command).symlink_to(shutil.which(command))
    registry = ['/bin/bash', str(plugin / 'scripts/agent-registry.sh'), 'list', '--json']
    env = dict(os.environ, PATH=str(commands), HOME=str(top / 'operator'))
    assert json.loads(subprocess.check_output(registry, env=env, text=True)) == []
    record = top / 'operator/.claude-octopus/agents/registry.json'
    assert json.loads(record.read_text())['agents'] == []

    broken = top / 'unwritable-file'
    broken.mkdir()
    (commands / 'mktemp').unlink()
    replacement = commands / 'mktemp'
    replacement.write_text('#!/bin/bash\nprintf "%s\\n" "$FIXTURE_OBSTRUCTION"\n')
    replacement.chmod(0o755)
    env.update(HOME=str(top / 'broken-operator'), FIXTURE_OBSTRUCTION=str(broken))
    failed = subprocess.run(registry, env=env, capture_output=True, text=True)
    assert failed.returncode and 'could not initialize' in failed.stderr, failed
    assert not (top / 'broken-operator/.claude-octopus/agents/registry.json').exists()
PYTHON
then test_pass; else test_fail "Parallel runs shared a coordination path or registry entry"; fi

test_case "registry retry guards preserve terminal rows and allow active retries"
if (
    export HOME="$TEST_TMP_DIR/retry-home"
    registry="$PROJECT_ROOT/scripts/agent-registry.sh"
    "$registry" register retry-fixture fixture-branch >/dev/null &&
    "$registry" update retry-fixture --status done >/dev/null &&
    "$registry" update retry-fixture --if-status failed --retry >/dev/null &&
    "$registry" update retry-fixture --retry --if-status failed >/dev/null &&
    "$registry" update retry-fixture --if-active --status retrying >/dev/null &&
    "$registry" get retry-fixture | jq -e '.status == "done" and .retries == 0' >/dev/null &&
    "$registry" update retry-fixture --retry --if-status done >/dev/null &&
    "$registry" update retry-fixture --retry >/dev/null &&
    "$registry" get retry-fixture | jq -e '.status == "retrying" and .retries == 2' >/dev/null
); then
    test_pass
else
    test_fail "guarded or unconditional retry changed the wrong status"
fi

reaction_bin="$TEST_TMP_DIR/reaction-bin"
mkdir -p "$reaction_bin"
cat > "$reaction_bin/gh" <<'INERTGH'
#!/bin/bash
finish_agent() {
    "$FIXTURE_AGENT_REGISTRY" update reaction-fixture --status done >/dev/null || exit 1
}
replace_agent() {
    OCTOPUS_REGISTRY_ATTEMPT_ID=new-attempt \
        "$FIXTURE_AGENT_REGISTRY" register reaction-fixture replacement-branch >/dev/null || exit 1
}
case "$1:$2:$5" in
  pr:list:*)
    printf '%s\n' 42
    ;;
  pr:view:state)
    if [[ "$REACTION_CASE" == replace-merge ]]; then
        replace_agent
        printf '%s\n' MERGED
    else
        printf '%s\n' OPEN
    fi
    ;;
  pr:view:reviewDecision)
    if [[ "$REACTION_CASE" == review-state ]]; then finish_agent; fi
    if [[ "$REACTION_CASE" == replace-review ]]; then replace_agent; fi
    printf '%s\n' CHANGES_REQUESTED
    ;;
  pr:checks:*)
    if [[ "$REACTION_CASE" == ci-fetch ]]; then finish_agent; fi
    if [[ "$REACTION_CASE" == replace-ci-fetch ]]; then replace_agent; fi
    printf '%s\n' 'test failure'
    ;;
  api:*/reviews:*)
    if [[ "$REACTION_CASE" == review-fetch ]]; then finish_agent; fi
    printf '%s\n' 'test review request'
    ;;
  api:*/comments:*) ;;
  *) exit 1 ;;
esac
INERTGH
chmod +x "$reaction_bin/gh"
for reaction_case in ci-fetch review-state review-fetch active-ci active-review replace-merge replace-review replace-ci-fetch legacy-replace-ci-fetch; do
    test_case "Reactions updates only the originating active attempt ($reaction_case)"
    if (
        export HOME="$TEST_TMP_DIR/reaction-home-$reaction_case"
        export FIXTURE_AGENT_REGISTRY="$PROJECT_ROOT/scripts/agent-registry.sh"
        workspace="$TEST_TMP_DIR/reaction-workspace-$reaction_case"
        git init -q "$workspace" && cd "$workspace" || exit 1
        ci=pass
        expected_status=done
        expected_retries=0
        expected_attempt=first-attempt
        attempt=first-attempt
        stub_case="$reaction_case"
        if [[ "$reaction_case" == ci-fetch || "$reaction_case" == active-ci ||
              "$reaction_case" == *replace-ci-fetch ]]; then ci=fail; fi
        if [[ "$reaction_case" == active-* ]]; then
            expected_status=retrying
            expected_retries=1
        fi
        if [[ "$reaction_case" == *replace-* ]]; then
            expected_status=running
            expected_attempt=new-attempt
        fi
        if [[ "$reaction_case" == legacy-replace-ci-fetch ]]; then
            attempt=
            stub_case=replace-ci-fetch
        fi
        OCTOPUS_REGISTRY_ATTEMPT_ID="$attempt" "$FIXTURE_AGENT_REGISTRY" register reaction-fixture fixture-branch >/dev/null &&
        "$FIXTURE_AGENT_REGISTRY" update reaction-fixture --pr 42 --ci "$ci" >/dev/null &&
        REACTION_CASE="$stub_case" PATH="$reaction_bin:$PATH" \
            bash "$PROJECT_ROOT/scripts/reactions.sh" check reaction-fixture >/dev/null &&
        "$FIXTURE_AGENT_REGISTRY" get reaction-fixture |
            jq -e --arg status "$expected_status" --argjson retries "$expected_retries" --arg attempt "$expected_attempt" \
                '.status == $status and .retries == $retries and .attempt_id == $attempt' >/dev/null
    ); then
        test_pass
    else
        test_fail "Reactions changed the wrong status or retry count"
    fi
done

for health_case in replace-merge legacy-replace-merge review-state active-review; do
    test_case "Registry health updates only the observed active attempt ($health_case)"
    if (
        export HOME="$TEST_TMP_DIR/health-home-$health_case"
        export FIXTURE_AGENT_REGISTRY="$PROJECT_ROOT/scripts/agent-registry.sh"
        workspace="$TEST_TMP_DIR/health-workspace-$health_case"
        git init -q "$workspace" && cd "$workspace" || exit 1
        attempt=first-attempt
        stub_case="$health_case"
        if [[ "$health_case" == legacy-replace-merge ]]; then
            attempt=
            stub_case=replace-merge
        fi
        OCTOPUS_REGISTRY_ATTEMPT_ID="$attempt" \
            "$FIXTURE_AGENT_REGISTRY" register reaction-fixture fixture-branch >/dev/null || exit 1
        REACTION_CASE="$stub_case" PATH="$reaction_bin:$PATH" \
            "$FIXTURE_AGENT_REGISTRY" health --auto-update >/dev/null || exit 1
        case "$health_case" in
            *replace-merge) expectation='.attempt_id == "new-attempt" and .status == "running" and .pr == null' ;;
            review-state) expectation='.attempt_id == "first-attempt" and .status == "done" and .pr == null' ;;
            active-review) expectation='.attempt_id == "first-attempt" and .status == "ci_failed" and .pr == 42' ;;
        esac
        "$FIXTURE_AGENT_REGISTRY" get reaction-fixture | jq -e "$expectation" >/dev/null
    ); then
        test_pass
    else
        test_fail "Registry health changed the wrong attempt or suppressed an active update"
    fi
done

test_case "Reactions scans only active rows registered to the current project"
if (
    export HOME="$TEST_TMP_DIR/project-reactions-home"
    export FIXTURE_AGENT_REGISTRY="$PROJECT_ROOT/scripts/agent-registry.sh"
    current="$TEST_TMP_DIR/reaction-current"
    other="$TEST_TMP_DIR/reaction-other"
    git init -q "$current" && git init -q "$other" || exit 1
    (cd "$current" && "$FIXTURE_AGENT_REGISTRY" register local-row work-local >/dev/null) || exit 1
    (cd "$other" && "$FIXTURE_AGENT_REGISTRY" register other-row work-other >/dev/null) || exit 1
    "$FIXTURE_AGENT_REGISTRY" update local-row --pr 42 --ci pass >/dev/null || exit 1
    "$FIXTURE_AGENT_REGISTRY" update other-row --pr 42 --ci pass >/dev/null || exit 1
    mkdir "$current/subdir" || exit 1
    (
        cd "$current/subdir" &&
        REACTION_CASE=active-review PATH="$reaction_bin:$PATH" \
            bash "$PROJECT_ROOT/scripts/reactions.sh" check-all >/dev/null
    ) || exit 1
    "$FIXTURE_AGENT_REGISTRY" list --json |
        jq -e 'any(.[]; .id == "local-row" and .status == "retrying" and .retries == 1)
           and any(.[]; .id == "other-row" and .status == "running" and .retries == 0)' >/dev/null
); then
    test_pass
else
    test_fail "Reactions did not limit the scan to the current project"
fi

for replacement_case in modern-attempt legacy-project; do
    test_case "Reactions skips a registration replaced after the project scan ($replacement_case)"
    if (
        fixture="$TEST_TMP_DIR/reaction-snapshot-$replacement_case"
        export HOME="$fixture/home"
        export FIXTURE_AGENT_REGISTRY="$PROJECT_ROOT/scripts/agent-registry.sh"
        export REPLACEMENT_MARKER="$fixture/replaced"
        current="$fixture/current"
        export REPLACEMENT_ROOT="$fixture/other"
        export REPLACEMENT_ATTEMPT=""
        attempt=""
        if [[ "$replacement_case" == modern-attempt ]]; then
            attempt=first-attempt
            REPLACEMENT_ATTEMPT=second-attempt
            REPLACEMENT_ROOT="$current"
        fi
        mkdir -p "$fixture/bin" && git init -q "$current" && git init -q "$REPLACEMENT_ROOT" || exit 1
        cp "$PROJECT_ROOT/scripts/reactions.sh" "$fixture/bin/reactions.sh" || exit 1
        cat > "$fixture/bin/agent-registry.sh" <<'REGISTRY'
#!/bin/bash
set -e
if [[ "$1" == get && "$2" == reaction-fixture && ! -e "$REPLACEMENT_MARKER" ]]; then
    (
        cd "$REPLACEMENT_ROOT"
        OCTOPUS_REGISTRY_ATTEMPT_ID="$REPLACEMENT_ATTEMPT" \
            "$FIXTURE_AGENT_REGISTRY" register reaction-fixture replacement-branch >/dev/null
        "$FIXTURE_AGENT_REGISTRY" update reaction-fixture --pr 42 --ci pass >/dev/null
    )
    touch "$REPLACEMENT_MARKER"
fi
exec "$FIXTURE_AGENT_REGISTRY" "$@"
REGISTRY
        chmod +x "$fixture/bin/agent-registry.sh" || exit 1
        cd "$current" || exit 1
        OCTOPUS_REGISTRY_ATTEMPT_ID="$attempt" \
            "$FIXTURE_AGENT_REGISTRY" register reaction-fixture original-branch >/dev/null || exit 1
        REACTION_CASE=active-review PATH="$reaction_bin:$PATH" \
            bash "$fixture/bin/reactions.sh" check-all >/dev/null || exit 1
        [[ -f "$REPLACEMENT_MARKER" ]] &&
            "$FIXTURE_AGENT_REGISTRY" get reaction-fixture | jq -e \
                '.branch == "replacement-branch" and .status == "running" and .retries == 0' >/dev/null
    ); then
        test_pass
    else
        test_fail "the project scan acted on a replacement registration"
    fi
done

test_case "Reactions includes legacy Parallel worktrees belonging to the originating checkout"
if (
    export HOME="$TEST_TMP_DIR/legacy-reactions-home"
    export FIXTURE_AGENT_REGISTRY="$PROJECT_ROOT/scripts/agent-registry.sh"
    mkdir "$TEST_TMP_DIR/legacy-reactions" || exit 1
    parent=$(cd "$TEST_TMP_DIR/legacy-reactions" && pwd -P) || exit 1
    repo="$parent/repo"
    unrelated="$parent/unrelated"
    current="$parent/current"
    sibling="$parent/sibling"
    own_worker="$parent/.octo-worktree-current-WP-1"
    sibling_worker="$parent/.octo-worktree-sibling-WP-2"
    other_worker="$parent/.octo-worktree-current-WP-3"
    git init -q "$repo" &&
        git -C "$repo" -c user.name=test -c user.email=test@example.com commit -qm base --allow-empty &&
        git -C "$repo" worktree add -qb current "$current" &&
        git -C "$repo" worktree add -qb sibling "$sibling" &&
        git -C "$repo" worktree add -qb worker "$own_worker" &&
        git -C "$repo" worktree add -qb sibling-worker "$sibling_worker" &&
        git init -q "$unrelated" &&
        git -C "$unrelated" -c user.name=test -c user.email=test@example.com commit -qm base --allow-empty &&
        git -C "$unrelated" worktree add -qb unrelated-worker "$other_worker" || exit 1
    (cd "$own_worker" && "$FIXTURE_AGENT_REGISTRY" register WP-1 worker "$own_worker" >/dev/null) || exit 1
    (cd "$sibling_worker" && "$FIXTURE_AGENT_REGISTRY" register WP-2 sibling-worker "$sibling_worker" >/dev/null) || exit 1
    (cd "$other_worker" && "$FIXTURE_AGENT_REGISTRY" register WP-3 unrelated-worker "$other_worker" >/dev/null) || exit 1
    for id in WP-1 WP-2 WP-3; do
        "$FIXTURE_AGENT_REGISTRY" update "$id" --pr 42 --ci pass >/dev/null || exit 1
    done
    (
        cd "$current" &&
        REACTION_CASE=active-review PATH="$reaction_bin:$PATH" \
            bash "$PROJECT_ROOT/scripts/reactions.sh" check-all >/dev/null
    ) || exit 1
    "$FIXTURE_AGENT_REGISTRY" list --json |
        jq -e 'any(.[]; .id == "WP-1" and .status == "retrying" and .retries == 1)
          and ([.[] | select(.id == "WP-2" or .id == "WP-3")
                   | select(.status == "running" and .retries == 0)] | length == 2)' >/dev/null
); then
    test_pass
else
    test_fail "Reactions did not isolate legacy registrations by originating checkout"
fi

for index in "${!SKILL_FILES[@]}"; do
    skill="${SKILL_FILES[$index]}"
    wp="WP-REGISTRY-$index"
    branch="octo/registry-$index"
    make_stub 'echo completed'
    run_package "$wp" "$branch" "$FIXTURE" main "$skill"

    test_case "${skill#"$PROJECT_ROOT"/} records the parent project and worker worktree"
    fixture_root=$(cd "$FIXTURE" && pwd -P)
    worker_dir="${fixture_root%/*}/.octo-worktree-repo-$FIXTURE_RUN_ID-$wp"
    if [[ "$PACKAGE_LAUNCH_STATUS" == 0 ]] &&
        HOME="$TEST_TMP_DIR/home" "$PLUGIN_DIR/scripts/agent-registry.sh" get "parallel-$FIXTURE_RUN_ID-$wp" |
        jq -e --arg project "$fixture_root" --arg worker "$worker_dir" \
            '.project == $project and .worktree == $worker and .status == "done"' >/dev/null; then
        test_pass
    else
        test_fail "worker registry row does not belong to the originating project"
    fi

    test_case "${skill#"$PROJECT_ROOT"/} invalidates a prior success if log preservation fails"
    mkdir -p "$TEST_TMP_DIR/fail-log-archive"
    cat > "$TEST_TMP_DIR/fail-log-archive/mktemp" <<'INERTMKTEMP'
#!/bin/bash
case "$*" in
    */.previous-worker-log.*) exit 1 ;;
esac
exec /usr/bin/mktemp "$@"
INERTMKTEMP
    chmod +x "$TEST_TMP_DIR/fail-log-archive/mktemp"
    PATH="$TEST_TMP_DIR/fail-log-archive:$PATH" run_package "$wp" "$branch" "$FIXTURE" main "$skill"
    if [[ "$PACKAGE_LAUNCH_STATUS" != 0 && ! -e "$TEST_TMP_DIR/$wp/.done" &&
          ! -e "$TEST_TMP_DIR/$wp/exit-code" && -f "$TEST_TMP_DIR/$wp/agent.log" ]]; then
        test_pass
    else
        test_fail "failed retry can still be read as an earlier success"
    fi
done

test_summary
