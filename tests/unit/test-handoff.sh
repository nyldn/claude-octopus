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

# Handoff
set +e
(
prepare_group 1 || exit 1
set +uo pipefail
# Tests for session handoff — write-handoff.sh and integration with hooks
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "session handoff — write-handoff.sh and integration with hooks"

HANDOFF="$PROJECT_ROOT/scripts/write-handoff.sh"
PRE_COMPACT="$PROJECT_ROOT/hooks/pre-compact.sh"
SESSION_END="$PROJECT_ROOT/hooks/session-end.sh"
RESUME_SKILL="$(resolve_claude_skill_path "skill-resume")"
GENERATED_RESUME_SKILL="$PROJECT_ROOT/skills/skill-resume/SKILL.md"
CODEX_RESUME_SKILL="$PROJECT_ROOT/codex-skills/skill-resume/SKILL.md"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

run_as_hook() {
    local project="$1" home="$2" plugin_data="$3"
    shift 3
    (cd "$project" && env -u CLAUDE_OCTOPUS_WORKSPACE -u OCTOPUS_WORKFLOW_STATE_DIR \
        -u OCTOPUS_STATE_PROJECT_ROOT \
        -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
        "HOME=$home" "CLAUDE_PLUGIN_ROOT=$PROJECT_ROOT" "CLAUDE_PLUGIN_DATA=$plugin_data" \
        "CLAUDE_PROJECT_DIR=$project" "CLAUDE_SESSION_ID=test-session" \
        "$@" </dev/null)
}

run_as_session_shell() {
    local project="$1" home="$2"
    shift 2
    (cd "$project" && env -u CLAUDE_PLUGIN_DATA -u CLAUDE_OCTOPUS_WORKSPACE \
        -u OCTOPUS_WORKFLOW_STATE_DIR -u OCTOPUS_STATE_PROJECT_ROOT \
        -u GIT_DIR -u GIT_WORK_TREE -u GIT_COMMON_DIR -u GIT_INDEX_FILE \
        "HOME=$home" "PATH=$PROJECT_ROOT/bin:$PATH" \
        "$@" </dev/null)
}

resume_handoff_path() {
    local state_file
    state_file="$(run_as_session_shell "$1" "$2" octopus state-path)"
    printf '%s/continue.md\n' "$(dirname "$state_file")"
}

extract_first_bash_block() {
    awk -v heading="${2:-}" '
        heading != "" && index($0, heading) == 1 { in_section = 1; next }
        /^```bash$/ && (heading == "" || in_section) { capture = 1; next }
        capture && /^```$/ { exit }
        capture { print }
    ' "$1"
}

# ── write-handoff.sh exists and is executable ────────────────────────

if [[ -f "$HANDOFF" ]]; then
    pass "write-handoff.sh exists"
else
    fail "write-handoff.sh exists" "file not found"
fi

if [[ -x "$HANDOFF" ]]; then
    pass "write-handoff.sh is executable"
else
    fail "write-handoff.sh is executable" "not executable"
fi

# ── Reads session.json ──────────────────────────────────────────────

if grep -q 'session.json' "$HANDOFF" 2>/dev/null; then
    pass "write-handoff.sh reads session.json"
else
    fail "write-handoff.sh reads session.json" "missing session.json reference"
fi

# ── Reads STATE.md ──────────────────────────────────────────────────

if grep -q 'STATE.md' "$HANDOFF" 2>/dev/null; then
    pass "write-handoff.sh reads STATE.md"
else
    fail "write-handoff.sh reads STATE.md" "missing STATE.md reference"
fi

# ── Has octopus branding ────────────────────────────────────────────

if grep -q '🐙' "$HANDOFF" 2>/dev/null; then
    pass "write-handoff.sh uses 🐙 branding"
else
    fail "write-handoff.sh uses 🐙 branding" "missing octopus emoji"
fi

# ── Includes resume instructions ────────────────────────────────────

if grep -q '/octo:resume' "$HANDOFF" 2>/dev/null; then
    pass "write-handoff.sh includes /octo:resume instructions"
else
    fail "write-handoff.sh includes /octo:resume instructions" "missing resume"
fi

# ── Pre-compact calls write-handoff.sh ──────────────────────────────

if grep -q 'write-handoff.sh' "$PRE_COMPACT" 2>/dev/null; then
    pass "pre-compact.sh calls write-handoff.sh"
else
    fail "pre-compact.sh calls write-handoff.sh" "not wired in pre-compact"
fi

# ── Session-end calls write-handoff.sh ──────────────────────────────

if grep -q 'write-handoff.sh' "$SESSION_END" 2>/dev/null; then
    pass "session-end.sh calls write-handoff.sh"
else
    fail "session-end.sh calls write-handoff.sh" "not wired in session-end"
fi

# ── Extracts decisions and blockers ─────────────────────────────────

if grep -q 'decisions' "$HANDOFF" 2>/dev/null; then
    pass "write-handoff.sh extracts decisions"
else
    fail "write-handoff.sh extracts decisions" "missing decisions extraction"
fi

if grep -q 'blockers' "$HANDOFF" 2>/dev/null; then
    pass "write-handoff.sh extracts blockers"
else
    fail "write-handoff.sh extracts blockers" "missing blockers extraction"
fi

# ── Reads the canonical progress.json array shape ───────────────────

test_case "write-handoff skips Octopus provider child sessions"
CHILD_ROOT="$TEST_TMP_DIR/handoff-provider-child"
mkdir -p "$CHILD_ROOT/home/.claude-octopus" "$CHILD_ROOT/work"
cat > "$CHILD_ROOT/home/.claude-octopus/session.json" <<'EOF'
{"current_phase":"develop","workflow":"embrace","status":"running"}
EOF
if run_as_hook "$CHILD_ROOT/work" "$CHILD_ROOT/home" "$CHILD_ROOT/plugin-data" \
    env OCTOPUS_PROVIDER_CHILD=true "$HANDOFF" &&
   [[ ! -e "$(resume_handoff_path "$CHILD_ROOT/work" "$CHILD_ROOT/home")" ]]; then
    test_pass
else
    test_fail "a provider child session wrote a handoff"
fi

test_case "write-handoff reads active agent from canonical progress.json"
TEST_ROOT="$TEST_TMP_DIR/handoff-fixture"
PLUGIN_DATA="$TEST_ROOT/plugin-data"
mkdir -p "$TEST_ROOT/home/.claude-octopus" "$PLUGIN_DATA" "$TEST_ROOT/work/.octo"
cat > "$TEST_ROOT/home/.claude-octopus/session.json" <<'EOF'
{"current_phase":"develop","workflow":"embrace","status":"running"}
EOF
cat > "$PLUGIN_DATA/progress.json" <<'EOF'
{"agents":[{"name":"codex","task_id":"task-1","status":"running"}]}
EOF
if run_as_hook "$TEST_ROOT/work" "$TEST_ROOT/home" "$PLUGIN_DATA" "$HANDOFF" && \
   grep -q '\*\*Active Agent:\*\* codex' "$(resume_handoff_path "$TEST_ROOT/work" "$TEST_ROOT/home")"; then
    test_pass
else
    test_fail "handoff did not read the active agent from progress.json's agents array"
fi

test_case "write-handoff lists pending work without completed history"
cat > "$TEST_ROOT/work/.octo/STATE.md" <<'EOF'
## Pending Work
- Save the draft

## History
- Published last week's report
EOF
fixture_handoff="$(resume_handoff_path "$TEST_ROOT/work" "$TEST_ROOT/home")"
if run_as_hook "$TEST_ROOT/work" "$TEST_ROOT/home" "$PLUGIN_DATA" "$HANDOFF" &&
   grep -Fxq -- '- Save the draft' "$fixture_handoff" &&
   ! grep -Fq -- "Published last week's report" "$fixture_handoff"; then
    test_pass
else
    test_fail "the pending summary omitted the draft or included completed history"
fi

test_case "write-handoff keeps the first five tasks across pending sections"
cat > "$TEST_ROOT/work/.octo/STATE.md" <<'EOF'
## Pending Tasks
- First task

## History
- Completed task

## Remaining Work
  - Second task
- Third task
- Fourth task
- Fifth task
- Sixth task
EOF
if run_as_hook "$TEST_ROOT/work" "$TEST_ROOT/home" "$PLUGIN_DATA" "$HANDOFF" &&
   pending_items=$(awk '/^## Pending Work$/ { pending = 1; next } /^## / { pending = 0 } pending && /^[[:blank:]]*-/ { print }' "$fixture_handoff") &&
   [[ "$pending_items" == $'- First task\n  - Second task\n- Third task\n- Fourth task\n- Fifth task' ]]; then
    test_pass
else
    test_fail "pending work did not contain exactly the first five tasks"
fi

test_case "write-handoff omits the pending section when there are no pending bullets"
cat > "$TEST_ROOT/work/.octo/STATE.md" <<'EOF'
## Tasks
No open work.

## History
- Completed task
EOF
if run_as_hook "$TEST_ROOT/work" "$TEST_ROOT/home" "$PLUGIN_DATA" "$HANDOFF" &&
   ! grep -Fxq -- '## Pending Work' "$fixture_handoff"; then
    test_pass
else
    test_fail "an empty task section was filled with completed history"
fi

test_case "pre-compact hook writes the relocated handoff"
HOOK_ROOT="$TEST_TMP_DIR/hook-fixture"
mkdir -p "$HOOK_ROOT/home/.claude-octopus" "$HOOK_ROOT/plugin-data" "$HOOK_ROOT/project"
ln -s "$PROJECT_ROOT" "$HOOK_ROOT/home/.claude-octopus/plugin"
git -C "$HOOK_ROOT/project" init -q
cat > "$HOOK_ROOT/home/.claude-octopus/session.json" <<'EOF'
{"current_phase":"init","workflow":"embrace","status":"running"}
EOF
run_as_hook "$HOOK_ROOT/project" "$HOOK_ROOT/home" "$HOOK_ROOT/plugin-data" \
    bash "$PRE_COMPACT" >/dev/null 2>&1 || true
hook_handoff="$(resume_handoff_path "$HOOK_ROOT/project" "$HOOK_ROOT/home")"
if grep -q 'Octopus Session Handoff' "$hook_handoff" 2>/dev/null; then
    test_pass
else
    test_fail "pre-compact hook did not write $hook_handoff"
fi
rm -f "$hook_handoff"

test_case "session-end hook writes the relocated handoff"
run_as_hook "$HOOK_ROOT/project" "$HOOK_ROOT/home" "$HOOK_ROOT/plugin-data" \
    bash "$SESSION_END" >/dev/null 2>&1 || true
if grep -q 'Octopus Session Handoff' "$hook_handoff" 2>/dev/null; then
    test_pass
else
    test_fail "session-end hook did not write $hook_handoff"
fi

test_case "session hooks leave the project checkout clean"
project_status="$(git -C "$HOOK_ROOT/project" status --porcelain --untracked-files=all)"
if [[ -z "$project_status" ]]; then
    test_pass
else
    test_fail "hooks dirtied the project checkout: $project_status"
fi

test_case "handoff lands beside the workflow state path that resume resolves"
if grep -q 'Octopus Session Handoff' "$hook_handoff" 2>/dev/null; then
    test_pass
else
    test_fail "no handoff at $hook_handoff"
fi

NESTED_HOOK_DIR="$HOOK_ROOT/project/src"
mkdir -p "$HOOK_ROOT/project/.octo" "$NESTED_HOOK_DIR/.octo"
printf '%s\n' '## Pending' '- Root pending task' > "$HOOK_ROOT/project/.octo/STATE.md"
printf '%s\n' '## Pending' '- Nested decoy task' > "$NESTED_HOOK_DIR/.octo/STATE.md"
nested_handoff="$(resume_handoff_path "$NESTED_HOOK_DIR" "$HOOK_ROOT/home")"
for hook in "$PRE_COMPACT" "$SESSION_END"; do
    test_case "${hook##*/} writes checkout-root handoff and pending tasks from a subdirectory"
    rm -f "$hook_handoff" "$nested_handoff"
    if run_as_hook "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" "$HOOK_ROOT/plugin-data" \
           bash "$hook" >/dev/null 2>&1 &&
       grep -q 'Root pending task' "$hook_handoff" &&
       ! grep -q 'Nested decoy task' "$hook_handoff" && [[ ! -e "$nested_handoff" ]]; then
        test_pass
    else
        test_fail "nested hook did not write the checkout-root handoff"
    fi
done
# Keep the direct writer checks independent of the nested-hook assertions.
run_as_hook "$HOOK_ROOT/project" "$HOOK_ROOT/home" "$HOOK_ROOT/plugin-data" "$HANDOFF"

test_case "handoff file permissions are private"
chmod 644 "$hook_handoff"
run_as_hook "$HOOK_ROOT/project" "$HOOK_ROOT/home" "$HOOK_ROOT/plugin-data" "$HANDOFF"
handoff_mode="$(stat -c '%a' "$hook_handoff" 2>/dev/null || stat -f '%Lp' "$hook_handoff")"
if [[ "$handoff_mode" == "600" ]]; then
    test_pass
else
    test_fail "handoff mode was $handoff_mode, expected 600"
fi

test_case "handoff refuses a symlink destination"
symlink_target="$HOOK_ROOT/symlink-target"
printf '%s\n' 'sentinel' > "$symlink_target"
rm -f "$hook_handoff"
ln -s "$symlink_target" "$hook_handoff"
run_as_hook "$HOOK_ROOT/project" "$HOOK_ROOT/home" "$HOOK_ROOT/plugin-data" "$HANDOFF"
if [[ -L "$hook_handoff" ]] && [[ "$(cat "$symlink_target")" == "sentinel" ]]; then
    test_pass
else
    test_fail "handoff followed or replaced a symlink destination"
fi
rm -f "$hook_handoff"

test_case "handoff refuses a symlinked state-path component"
symlink_state="$HOOK_ROOT/home/symlink-state"
outside_state="$HOOK_ROOT/outside-state"
mkdir -p "$symlink_state" "$outside_state"
ln -s "$outside_state" "$symlink_state/link"
run_as_hook "$HOOK_ROOT/project" "$HOOK_ROOT/home" "$HOOK_ROOT/plugin-data" \
    env "OCTOPUS_WORKFLOW_STATE_DIR=$symlink_state/link/nested" "$HANDOFF"
if [[ ! -e "$outside_state/nested/continue.md" ]]; then
    test_pass
else
    test_fail "handoff wrote through a symlinked state-path component"
fi

test_case "handoff refuses a shared writable state-path ancestor"
unsafe_state="$HOOK_ROOT/home/shared-state"
mkdir -p "$unsafe_state"
chmod 777 "$unsafe_state"
run_as_hook "$HOOK_ROOT/project" "$HOOK_ROOT/home" "$HOOK_ROOT/plugin-data" \
    env "OCTOPUS_WORKFLOW_STATE_DIR=$unsafe_state/nested" "$HANDOFF"
if [[ ! -e "$unsafe_state/nested/continue.md" ]]; then
    test_pass
else
    test_fail "handoff wrote beneath a shared writable ancestor"
fi
chmod 700 "$unsafe_state"

run_as_hook "$HOOK_ROOT/project" "$HOOK_ROOT/home" "$HOOK_ROOT/plugin-data" "$HANDOFF"

for skill_file in "$RESUME_SKILL" "$GENERATED_RESUME_SKILL" "$CODEX_RESUME_SKILL"; do
    label="${skill_file#"$PROJECT_ROOT"/}"
    handoff_step="$(extract_first_bash_block "$skill_file" '#### Step 0: Check for the session handoff file')"

    test_case "$label shows the relocated handoff ahead of a legacy project copy"
    printf '%s\n' 'legacy handoff from an older release' > "$HOOK_ROOT/project/.octo-continue.md"
    mkdir -p "$HOOK_ROOT/project/src"
    resume_output="$(run_as_session_shell "$HOOK_ROOT/project/src" "$HOOK_ROOT/home" \
        bash -c "$handoff_step" 2>&1 || true)"
    rm -f "$HOOK_ROOT/project/.octo-continue.md"
    if [[ "$resume_output" == *"Octopus Session Handoff"* && "$resume_output" != *"legacy handoff"* ]]; then
        test_pass
    else
        test_fail "resume handoff step printed: $resume_output"
    fi

    test_case "$label reads a legacy project handoff without changing the project"
    legacy_root="$TEST_TMP_DIR/legacy-${label//\//-}"
    mkdir -p "$legacy_root/home/.claude-octopus" "$legacy_root/project"
    ln -s "$PROJECT_ROOT" "$legacy_root/home/.claude-octopus/plugin"
    printf '%s\n' 'legacy handoff from an older release' > "$legacy_root/project/.octo-continue.md"
    legacy_checksum="$(cksum < "$legacy_root/project/.octo-continue.md")"
    resume_output="$(run_as_session_shell "$legacy_root/project" "$legacy_root/home" \
        bash -c "$handoff_step" 2>&1 || true)"
    if [[ "$resume_output" == *"legacy handoff from an older release"* ]] &&
       [[ "$(cksum < "$legacy_root/project/.octo-continue.md")" == "$legacy_checksum" ]] &&
       [[ "$(ls -A "$legacy_root/project")" == ".octo-continue.md" ]]; then
        test_pass
    else
        test_fail "legacy fallback printed: $resume_output"
    fi
    project_check="$(extract_first_bash_block "$skill_file" '#### Step 1: Verify saved project state')"

    test_case "$label can use handoff-only recovery in a fresh shell"
    if project_output="$(run_as_session_shell "$legacy_root/project" "$legacy_root/home" \
        bash -e -c "$project_check")" &&
       [[ "$project_output" == "Project state unavailable" ]]; then
        test_pass
    else
        test_fail "missing project state ended recovery or produced: $project_output"
    fi

    test_case "$label does not mistake an empty .octo directory for saved state"
    mkdir -p "$legacy_root/project/.octo"
    if project_output="$(run_as_session_shell "$legacy_root/project" "$legacy_root/home" \
        bash -e -c "$project_check")" &&
       [[ "$project_output" == "Project state unavailable" ]]; then
        test_pass
    else
        test_fail "empty project state produced: $project_output"
    fi

    test_case "$label detects an initialized project"
    printf '%s\n' '# Octo State' > "$legacy_root/project/.octo/STATE.md"
    if project_output="$(run_as_session_shell "$legacy_root/project" "$legacy_root/home" \
        bash -e -c "$project_check")" &&
       [[ "$project_output" == "Project state available" ]]; then
        test_pass
    else
        test_fail "initialized project state produced: $project_output"
    fi

    case "$skill_file" in
        "$CODEX_RESUME_SKILL") plugin_root_var=CODEX_PLUGIN_ROOT ;;
        *) plugin_root_var=CLAUDE_PLUGIN_ROOT ;;
    esac
    cat > "$legacy_root/project/.octo/STATE.md" <<'EOF'
# Octo State
**Status:** ready

## History
- Latest saved action
  Keep the attached note
- Continued work
- Previous action
- Oldest action

## Blockers
- Awaiting fixture input

## Next phase
Later work
EOF
    printf '%s\n' '# Saved resume project' > "$legacy_root/project/.octo/PROJECT.md"
    for phase in 'Read Current State' 'Load Adaptive Context'; do
        case "$phase" in
            'Read Current State') phase_number=2; expected='status=ready' ;;
            'Load Adaptive Context') phase_number=3; expected='Saved resume project' ;;
        esac
        recipe="$(extract_first_bash_block "$skill_file" "### Phase $phase_number: $phase")"
        for root_mode in host fallback; do
            plugin_env=(env -u CLAUDE_PLUGIN_ROOT -u CODEX_PLUGIN_ROOT)
            if [[ "$root_mode" == host ]]; then
                plugin_env+=("$plugin_root_var=$PROJECT_ROOT")
            fi
            test_case "$label runs $phase from the installed helper using the $root_mode root"
            if project_output="$(run_as_session_shell "$legacy_root/project" "$legacy_root/home" \
                "${plugin_env[@]}" bash -e -c "$recipe" 2>&1)" &&
               [[ "$project_output" == *"$expected"* ]]; then
                test_pass
            else
                test_fail "saved project recovery produced: $project_output"
            fi
        done
    done

    nested="$legacy_root/project/src/nested directory"
    mkdir -p "$nested"
    run_as_session_shell "$legacy_root/project" "$legacy_root/home" git init -q
    resume_output=
    project_output=

    test_case "$label finds the legacy handoff and saved state from a subdirectory"
    if resume_output="$(run_as_session_shell "$nested" "$legacy_root/home" \
           bash -e -c "$handoff_step")" &&
       [[ "$resume_output" == 'legacy handoff from an older release' ]] &&
       project_output="$(run_as_session_shell "$nested" "$legacy_root/home" \
           bash -e -c "$project_check")" &&
       [[ "$project_output" == 'Project state available' ]]; then
        test_pass
    else
        test_fail "nested project recovery produced: $resume_output / $project_output"
    fi

    mkdir -p "$nested/.octo"
    printf '%s\n' '# Decoy state' '**Status:** blocked' > "$nested/.octo/STATE.md"
    printf '%s\n' '# Decoy project' > "$nested/.octo/PROJECT.md"
    for phase in 'Read Current State' 'Load Adaptive Context' 'Extract History and Blockers'; do
        case "$phase" in
            'Read Current State') phase_number=2; expected='status=ready' ;;
            'Load Adaptive Context') phase_number=3; expected='Saved resume project' ;;
            'Extract History and Blockers') phase_number=4; expected='Saved resume project' ;;
        esac
        recipe="$(extract_first_bash_block "$skill_file" "### Phase $phase_number: $phase")"
        test_case "$label runs $phase against the checkout rather than nested state"
        if project_output="$(run_as_session_shell "$nested" "$legacy_root/home" \
               bash -e -c "$recipe" 2>&1)" &&
           [[ "$project_output" == *"$expected"* && "$project_output" != *Decoy* ]] &&
           { [[ "$phase" != 'Extract History and Blockers' ]] ||
             [[ "$project_output" == *'Latest saved action'* &&
                "$project_output" == *'Keep the attached note'* &&
                "$project_output" == *'Awaiting fixture input'* &&
                "$project_output" != *'Oldest action'* &&
                "$project_output" != *'Later work'* ]]; }; then
            test_pass
        else
            test_fail "nested $phase produced: $project_output"
        fi
    done

    feature=specs/001-resume
    physical_project="$(cd "$legacy_root/project" && pwd -P)"
    mkdir -p "$legacy_root/project/$feature"
    printf '%s\n' '# Saved checkout feature' > "$legacy_root/project/$feature/spec.md"
    for resume_entry in "$skill_file" "$PROJECT_ROOT/commands/resume.md"; do
        if [[ "$resume_entry" != "$skill_file" && "$skill_file" != "$RESUME_SKILL" ]]; then
            continue
        fi
        feature_step="$(extract_first_bash_block "$resume_entry" '## Repository feature recovery')"
        for explicit in "" "$feature/spec.md" "$physical_project/$feature"; do
            recipe="${feature_step/<feature directory or spec path, empty when omitted>/$explicit}"
            test_case "${resume_entry#"$PROJECT_ROOT"/} recovers the checkout feature from a subdirectory (explicit: ${explicit:-none})"
            if project_output="$(run_as_session_shell "$nested" "$legacy_root/home" \
                   bash -e -c "$recipe" 2>&1)" &&
               jq -e --arg feature "$feature" --arg root "$physical_project" \
                   '.project_root == $root and .feature == $feature
                    and .artifacts.spec.path == ($feature + "/spec.md")
                    and .artifacts.spec.text == "# Saved checkout feature\n"' \
                   <<< "$project_output" >/dev/null; then
                test_pass
            else
                test_fail "nested feature recovery produced: $project_output"
            fi
        done
    done
done

mkdir -p "$(dirname "$nested_handoff")"
printf '%s\n' 'relocated handoff from an older nested session' > "$nested_handoff"
printf '%s\n' 'legacy handoff in the checkout' > "$HOOK_ROOT/project/.octo-continue.md"
mv "$hook_handoff" "$HOOK_ROOT/canonical-handoff"
for skill_file in "$RESUME_SKILL" "$GENERATED_RESUME_SKILL" "$CODEX_RESUME_SKILL"; do
    label="${skill_file#"$PROJECT_ROOT"/}"
    handoff_step="$(extract_first_bash_block "$skill_file" '#### Step 0: Check for the session handoff file')"
    test_case "$label recovers an older nested handoff before using the checkout's legacy copy"
    if resume_output="$(run_as_session_shell "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" \
           bash -e -c "$handoff_step")" &&
       [[ "$resume_output" == 'relocated handoff from an older nested session' ]]; then
        test_pass
    else
        test_fail "historical nested handoff produced: $resume_output"
    fi
    test_case "$label prefers the checkout-root handoff when both relocated copies exist"
    cp "$HOOK_ROOT/canonical-handoff" "$hook_handoff"
    if resume_output="$(run_as_session_shell "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" \
           env "CLAUDE_PLUGIN_DATA=$HOOK_ROOT/plugin-data" bash -e -c "$handoff_step")" &&
       [[ "$resume_output" == *'Octopus Session Handoff'* ]]; then
        test_pass
    else
        test_fail "canonical handoff produced: $resume_output"
    fi
    rm -f "$hook_handoff"
done

rm -f "$nested_handoff"
printf '%s\n' 'legacy handoff in the invocation directory' > "$NESTED_HOOK_DIR/.octo-continue.md"
for skill_file in "$RESUME_SKILL" "$GENERATED_RESUME_SKILL" "$CODEX_RESUME_SKILL"; do
    label="${skill_file#"$PROJECT_ROOT"/}"
    handoff_step="$(extract_first_bash_block "$skill_file" '#### Step 0: Check for the session handoff file')"

    printf '%s\n' 'legacy handoff in the checkout' > "$HOOK_ROOT/project/.octo-continue.md"
    test_case "$label prefers the checkout legacy handoff over the invocation directory"
    if resume_output="$(run_as_session_shell "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" \
           bash -e -c "$handoff_step")" &&
       [[ "$resume_output" == 'legacy handoff in the checkout' ]]; then
        test_pass
    else
        test_fail "checkout legacy handoff produced: $resume_output"
    fi

    rm -f "$HOOK_ROOT/project/.octo-continue.md"
    test_case "$label recovers a legacy handoff saved only in the invocation directory"
    if resume_output="$(run_as_session_shell "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" \
           bash -e -c "$handoff_step")" &&
       [[ "$resume_output" == 'legacy handoff in the invocation directory' ]] &&
       [[ "$(cat "$NESTED_HOOK_DIR/.octo-continue.md")" == "$resume_output" ]]; then
        test_pass
    else
        test_fail "invocation directory legacy handoff produced: $resume_output"
    fi
done

if [[ "$EUID" -ne 0 ]]; then
    root_legacy="$HOOK_ROOT/project/.octo-continue.md"
    nested_legacy="$NESTED_HOOK_DIR/.octo-continue.md"
    for skill_file in "$RESUME_SKILL" "$GENERATED_RESUME_SKILL" "$CODEX_RESUME_SKILL" \
        "$PROJECT_ROOT/portable-skills/skill-resume/SKILL.md" \
        "$PROJECT_ROOT/adapters/factory/skills/skill-resume/SKILL.md"; do
        label="${skill_file#"$PROJECT_ROOT"/}"
        handoff_step="$(extract_first_bash_block "$skill_file" '#### Step 0: Check for the session handoff file')"
        cp "$HOOK_ROOT/canonical-handoff" "$hook_handoff"
        printf '%s\n' 'readable older nested handoff' > "$nested_handoff"
        printf '%s\n' 'readable checkout legacy handoff' > "$root_legacy"
        chmod 000 "$hook_handoff"

        test_case "$label skips an unreadable canonical handoff"
        if resume_output="$(run_as_session_shell "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" \
               bash -e -c "$handoff_step" 2>&1)" &&
           [[ "$resume_output" == 'readable older nested handoff' ]]; then
            test_pass
        else
            test_fail "nested fallback produced: $resume_output"
        fi

        rm -f "$hook_handoff"
        chmod 000 "$nested_handoff"
        test_case "$label skips an unreadable nested handoff"
        if resume_output="$(run_as_session_shell "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" \
               bash -e -c "$handoff_step" 2>&1)" &&
           [[ "$resume_output" == 'readable checkout legacy handoff' ]]; then
            test_pass
        else
            test_fail "checkout legacy fallback produced: $resume_output"
        fi

        rm -f "$nested_handoff"
        chmod 000 "$root_legacy"
        test_case "$label skips an unreadable checkout legacy handoff"
        if resume_output="$(run_as_session_shell "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" \
               bash -e -c "$handoff_step" 2>&1)" &&
           [[ "$resume_output" == 'legacy handoff in the invocation directory' ]]; then
            test_pass
        else
            test_fail "invocation legacy fallback produced: $resume_output"
        fi

        rm -f "$hook_handoff" "$nested_handoff" "$root_legacy"
    done
fi

handoff_candidates=("$hook_handoff" "$nested_handoff"
    "$HOOK_ROOT/project/.octo-continue.md" "$NESTED_HOOK_DIR/.octo-continue.md")
for skill_file in "$RESUME_SKILL" "$GENERATED_RESUME_SKILL" "$CODEX_RESUME_SKILL" \
    "$PROJECT_ROOT/portable-skills/skill-resume/SKILL.md" \
    "$PROJECT_ROOT/adapters/factory/skills/skill-resume/SKILL.md"; do
    label="${skill_file#"$PROJECT_ROOT"/}"
    handoff_step="$(extract_first_bash_block "$skill_file" '#### Step 0: Check for the session handoff file')"
    recipe='
cat() {
    if [[ "${!#}" == "$FIXTURE_FAILED_HANDOFF" ]]; then
        printf "%s\n" "incomplete handoff"
        return 1
    fi
    command cat "$@"
}
'"$handoff_step"
    for index in "${!handoff_candidates[@]}"; do
        printf 'Complete handoff %s\n\n' "$index" > "${handoff_candidates[index]}"
    done
    for index in "${!handoff_candidates[@]}"; do
        failed="${handoff_candidates[index]}"
        expected="${handoff_candidates[index+1]:-/dev/null}"
        test_case "$label discards partial output from handoff candidate $((index + 1))"
        if run_as_session_shell "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" \
               env "FIXTURE_FAILED_HANDOFF=$failed" bash -eu -c "$recipe" > "$HOOK_ROOT/selected-handoff" &&
           cmp -s -- "$expected" "$HOOK_ROOT/selected-handoff"; then
            test_pass
        else
            test_fail "incorrect fallback after a handoff read error"
        fi
        rm -f -- "$failed"
    done
done


# Run the real launcher and fail hashing in one or both lookup directories.
hash_fixture="$TEST_TMP_DIR/failing-handoff-hash"
mkdir -p "$hash_fixture"
cat > "$hash_fixture/sha256sum" <<'SH'
#!/usr/bin/env bash
if [[ "$FIXTURE_HASH_FAILURE" == "both" || "$PWD" -ef "$FIXTURE_HASH_FAILURE" ]]; then
    exit 1
fi
if [[ -n "$FIXTURE_SHA256SUM" ]]; then
    exec "$FIXTURE_SHA256SUM"
fi
exec shasum -a 256
SH
chmod +x "$hash_fixture/sha256sum"
real_sha256sum="$(command -v sha256sum || true)"
root_legacy="$HOOK_ROOT/project/.octo-continue.md"
nested_legacy="$NESTED_HOOK_DIR/.octo-continue.md"
relative_state_dir=".relative-workflow-state"
mkdir -p "$HOOK_ROOT/project/$relative_state_dir"
printf 'Checkout-relative handoff\n' > "$HOOK_ROOT/project/$relative_state_dir/continue.md"

for skill_file in "$RESUME_SKILL" "$GENERATED_RESUME_SKILL" "$CODEX_RESUME_SKILL" \
    "$PROJECT_ROOT/portable-skills/skill-resume/SKILL.md" \
    "$PROJECT_ROOT/adapters/factory/skills/skill-resume/SKILL.md"; do
    label="${skill_file#"$PROJECT_ROOT"/}"
    handoff_step="$(extract_first_bash_block "$skill_file" '#### Step 0: Check for the session handoff file')"
    for scenario in nested-host root-legacy nested-legacy no-handoff; do
        case "$scenario" in
            nested-host) expected="$nested_handoff"; failure="$HOOK_ROOT/project" ;;
            root-legacy) expected="$root_legacy"; failure="$NESTED_HOOK_DIR" ;;
            nested-legacy) expected="$nested_legacy"; failure=both ;;
            no-handoff) expected=/dev/null; failure=both ;;
        esac
        if [[ "$expected" != /dev/null ]]; then
            printf 'Complete %s handoff\n\n' "$scenario" > "$expected"
        fi
        test_case "$label continues to $scenario after a host state-path error"
        if run_as_session_shell "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" \
               env "PATH=$hash_fixture:$PATH" "OCTOPUS_RUNTIME=bash" \
               "FIXTURE_HASH_FAILURE=$failure" "FIXTURE_SHA256SUM=$real_sha256sum" \
               bash -eu -c "$handoff_step" > "$HOOK_ROOT/selected-handoff" 2> "$HOOK_ROOT/handoff-diagnostic" &&
           cmp -s -- "$expected" "$HOOK_ROOT/selected-handoff" &&
           grep -q 'Cannot identify the project for workflow state' "$HOOK_ROOT/handoff-diagnostic"; then
            test_pass
        else
            test_fail "incorrect fallback after host state-path resolution failed"
        fi
        [[ "$expected" == /dev/null ]] || rm -f -- "$expected"
    done

    test_case "$label keeps relative host handoffs scoped to the invocation directory"
    if run_as_session_shell "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" \
           env "OCTOPUS_WORKFLOW_STATE_DIR=$relative_state_dir" \
           bash -eu -c "$handoff_step" > "$HOOK_ROOT/selected-handoff" &&
       [[ ! -s "$HOOK_ROOT/selected-handoff" ]]; then
        test_pass
    else
        test_fail "Resume read a handoff outside the configured relative state directory"
    fi

    written_handoff="$NESTED_HOOK_DIR/$relative_state_dir/continue.md"
    test_case "$label prefers the handoff the writer saved with a relative override"
    if run_as_session_shell "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" \
           env "OCTOPUS_WORKFLOW_STATE_DIR=$relative_state_dir" "$HANDOFF" &&
       [[ -s "$written_handoff" ]] &&
       run_as_session_shell "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" \
           env "OCTOPUS_WORKFLOW_STATE_DIR=$relative_state_dir" \
           bash -eu -c "$handoff_step" > "$HOOK_ROOT/selected-handoff" &&
       cmp -s -- "$written_handoff" "$HOOK_ROOT/selected-handoff"; then
        test_pass
    else
        test_fail "the writer's handoff lost precedence to the checkout-relative copy"
    fi
    rm -f -- "$written_handoff"
done

NO_JQ_BIN="$TEST_TMP_DIR/no-jq-bin"
mkdir -p "$NO_JQ_BIN"
for tool in bash git mktemp rm python3; do
    ln -s "$(command -v "$tool")" "$NO_JQ_BIN/$tool"
done
saved_state_step="$(extract_first_bash_block "$RESUME_SKILL" '#### Step 1: Verify saved project state')"
for resume_entry in "$RESUME_SKILL" "$GENERATED_RESUME_SKILL" "$CODEX_RESUME_SKILL" \
    "$PROJECT_ROOT/commands/resume.md" "$PROJECT_ROOT/.cursor-plugin/commands/octo-resume.md"; do
    label="${resume_entry#"$PROJECT_ROOT"/}"
    feature_step="$(extract_first_bash_block "$resume_entry" '## Repository feature recovery')"
    recipe="${feature_step/<feature directory or spec path, empty when omitted>/}"
    test_case "$label can check saved state when jq is unavailable"
    if project_output="$(run_as_session_shell "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" \
           env "PATH=$NO_JQ_BIN" "CLAUDE_PLUGIN_ROOT=$PROJECT_ROOT" \
           /bin/bash -e -c "$recipe"$'\n'"$saved_state_step" 2>&1)" &&
       [[ "${project_output##*$'\n'}" == 'Project state available' ]] &&
       jq -e --arg root "$(cd "$HOOK_ROOT/project" && pwd -P)" \
           '.project_root == $root and .feature == null' \
           <<< "${project_output%$'\n'Project state available}" >/dev/null; then
        test_pass
    else
        test_fail "saved state recovery without jq produced: $project_output"
    fi
done

BROKEN_PROJECT="$TEST_TMP_DIR/broken-checkout"
TRANSCRIPT_PLUGIN="$TEST_TMP_DIR/transcript-plugin"
mkdir -p "$BROKEN_PROJECT" "$TRANSCRIPT_PLUGIN/scripts"
printf 'gitdir: %s\n' "$BROKEN_PROJECT/missing-git-directory" > "$BROKEN_PROJECT/.git"
cat > "$TRANSCRIPT_PLUGIN/scripts/orchestrate.sh" <<'EOF'
#!/usr/bin/env bash
exec python3 -c 'import json, sys; print(json.dumps(sys.argv[1:]))' "$@"
EOF
chmod +x "$TRANSCRIPT_PLUGIN/scripts/orchestrate.sh"

for resume_entry in "$RESUME_SKILL" "$GENERATED_RESUME_SKILL" "$CODEX_RESUME_SKILL" \
    "$PROJECT_ROOT/commands/resume.md" "$PROJECT_ROOT/.cursor-plugin/commands/octo-resume.md"; do
    label="${resume_entry#"$PROJECT_ROOT"/}"
    feature_step="$(extract_first_bash_block "$resume_entry" 'For a feature, set')"
    for followup in "" $'Keep the "quoted" scope.\nCheck the pending task.'; do
        test_case "$label preserves the optional portable feature follow-up (supplied: ${followup:+yes})"
        expected=(agent-resume "$HOOK_ROOT/project/specs/001-resume/design notes.txt")
        if [[ -n "$followup" ]]; then
            expected+=("$followup")
        fi
        expected_json="$(python3 -c 'import json, sys; print(json.dumps(sys.argv[1:]))' "${expected[@]}")"
        if resume_output="$(run_as_session_shell "$NESTED_HOOK_DIR" "$HOOK_ROOT/home" \
               env "CLAUDE_PLUGIN_ROOT=$TRANSCRIPT_PLUGIN" "RESUME_PROJECT_ROOT=$HOOK_ROOT/project" \
               'RESUME_SPEC_PATH=specs/001-resume/design notes.txt' "RESUME_FOLLOWUP=$followup" \
               bash -e -c "$feature_step")" &&
           [[ "$resume_output" == "$expected_json" ]]; then
            test_pass
        else
            test_fail "portable feature dispatch produced: $resume_output"
        fi
    done
done

test_case 'the broken checkout cannot resolve a project root'
if run_as_session_shell "$BROKEN_PROJECT" "$HOOK_ROOT/home" \
       bash "$PROJECT_ROOT/scripts/octo-state.sh" project_root >/dev/null 2>&1; then
    test_fail 'the broken checkout fixture unexpectedly resolved a project root'
else
    test_pass
fi

for resume_entry in "$RESUME_SKILL" "$GENERATED_RESUME_SKILL" "$CODEX_RESUME_SKILL" \
    "$PROJECT_ROOT/commands/resume.md" "$PROJECT_ROOT/.cursor-plugin/commands/octo-resume.md"; do
    label="${resume_entry#"$PROJECT_ROOT"/}"
    case "$resume_entry" in
        */SKILL.md) transcript_heading='### Continue an explicit Claude agent ID' ;;
        *) transcript_heading='For transcript continuation, set' ;;
    esac
    transcript_step="$(extract_first_bash_block "$resume_entry" "$transcript_heading")"
    test_case "$label continues an explicit transcript without a working Git checkout"
    if resume_output="$(run_as_session_shell "$BROKEN_PROJECT" "$HOOK_ROOT/home" \
           env "CLAUDE_PLUGIN_ROOT=$TRANSCRIPT_PLUGIN" RESUME_AGENT_ID=abc123 \
           bash -e -c "$transcript_step")" &&
       [[ "$resume_output" == '["--timeout", "0", "agent-resume", "abc123"]' ]]; then
        test_pass
    else
        test_fail "explicit transcript produced: $resume_output"
    fi
    test_case "$label passes a transcript follow-up as one argument"
    if resume_output="$(run_as_session_shell "$BROKEN_PROJECT" "$HOOK_ROOT/home" \
           env "CLAUDE_PLUGIN_ROOT=$TRANSCRIPT_PLUGIN" RESUME_AGENT_ID=abc123 \
           'RESUME_FOLLOWUP=Continue the saved task.' bash -e -c "$transcript_step")" &&
       [[ "$resume_output" == '["--timeout", "0", "agent-resume", "abc123", "Continue the saved task."]' ]]; then
        test_pass
    else
        test_fail "explicit follow-up produced: $resume_output"
    fi
done
test_summary
)
group_status=$?
set -e
record_group handoff "$group_status"

# Remote session
set +e
(
prepare_group 2 || exit 1
set +uo pipefail
# Tests for Claude Code web/remote session defaults.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Remote session defaults"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

ORCHESTRATE="$PROJECT_ROOT/scripts/orchestrate.sh"
SMOKE="$PROJECT_ROOT/scripts/lib/smoke.sh"
STATUSLINE="$PROJECT_ROOT/hooks/octopus-statusline.sh"
HUD="$PROJECT_ROOT/hooks/octopus-hud.mjs"
SESSION_START="$PROJECT_ROOT/hooks/session-start-memory.sh"

read_repo_file() {
    local file="$1"
    if [[ -f "$PROJECT_ROOT/$file" ]]; then
        cat "$PROJECT_ROOT/$file"
    elif git -C "$PROJECT_ROOT" cat-file -e "HEAD:$file" 2>/dev/null; then
        git -C "$PROJECT_ROOT" show "HEAD:$file"
    fi
    return 0
}

if grep -q 'CLAUDE_CODE_REMOTE' "$ORCHESTRATE" && grep -q 'OCTOPUS_REMOTE_SESSION' "$ORCHESTRATE"; then
    pass "orchestrate.sh detects Claude Code remote sessions"
else
    fail "orchestrate.sh detects Claude Code remote sessions" "remote env guard missing"
fi

remote_defaults="$TEST_TMP_DIR/remote-defaults.sh"
awk '/^# Claude Code web\/remote sessions/ { copying=1 }
     /^# Keep debug flag/ { copying=0 }
     copying { print }' "$ORCHESTRATE" > "$remote_defaults"
if (
    unset OCTOPUS_SKIP_PROVIDER_PROBES OCTOPUS_REMOTE_SESSION CLAUDE_CODE_WEB \
        CLAUDE_OCTOPUS_AUTONOMY OCTOPUS_AUTONOMY
    export CLAUDE_CODE_REMOTE=true
    # shellcheck source=/dev/null
    SCRIPT_DIR="$PROJECT_ROOT/scripts" source "$remote_defaults" || exit 1
    source "$PROJECT_ROOT/scripts/lib/auth.sh" || exit 1
    [[ "$CLAUDE_OCTOPUS_AUTONOMY" == autonomous && "$OCTOPUS_AUTONOMY" == autonomous ]] || exit 1
    [[ -z "${OCTOPUS_SKIP_PROVIDER_PROBES+x}" ]] || exit 1
    _octo_skip_discovery_probes
); then
    pass "remote sessions default to autonomous mode and skip discovery probes"
else
    fail "remote sessions default to autonomous mode and skip discovery probes" "remote defaults or discovery policy changed"
fi

for probe_setting in true false; do
    if (
        export CLAUDE_CODE_REMOTE=true OCTOPUS_SKIP_PROVIDER_PROBES="$probe_setting"
        # shellcheck source=/dev/null
        SCRIPT_DIR="$PROJECT_ROOT/scripts" source "$remote_defaults" || exit 1
        source "$PROJECT_ROOT/scripts/lib/auth.sh" || exit 1
        [[ "$OCTOPUS_SKIP_PROVIDER_PROBES" == "$probe_setting" ]] || exit 1
        if [[ "$probe_setting" == true ]]; then _octo_skip_discovery_probes; else ! _octo_skip_discovery_probes; fi
    ); then
        pass "remote sessions preserve explicit probe setting $probe_setting"
    else
        fail "remote sessions preserve explicit probe setting $probe_setting"
    fi
done

if grep -q 'OCTOPUS_SKIP_PROVIDER_PROBES' "$SMOKE" && grep -q 'Smoke test: skipped for remote session' "$SMOKE"; then
    pass "provider smoke tests are skipped in remote sessions"
else
    fail "provider smoke tests are skipped in remote sessions" "smoke skip guard missing"
fi

if grep -q 'Codex tier probe skipped for remote session' "$SMOKE"; then
    pass "Codex tier probe is skipped in remote sessions"
else
    fail "Codex tier probe is skipped in remote sessions" "tier probe guard missing"
fi

if grep -q 'OCTOPUS_REMOTE_STATUSLINE' "$STATUSLINE" && grep -q '\[Octopus\] remote' "$STATUSLINE"; then
    pass "bash statusline has lightweight remote mode"
else
    fail "bash statusline has lightweight remote mode" "remote statusline fallback missing"
fi

remote_output=$(printf '{"used_percentage":42.9}\n' | CLAUDE_CODE_REMOTE=true "$STATUSLINE")
if [[ "$remote_output" == "[Octopus] remote 42% context" ]]; then
    pass "bash statusline emits lightweight remote context percentage"
else
    fail "bash statusline emits lightweight remote context percentage" "unexpected output: $remote_output"
fi

off_output=$(printf '{"used_percentage":42.9}\n' | CLAUDE_CODE_REMOTE=true OCTOPUS_REMOTE_STATUSLINE=off "$STATUSLINE")
if [[ -z "$off_output" ]]; then
    pass "remote statusline can be disabled"
else
    fail "remote statusline can be disabled" "unexpected output: $off_output"
fi

if grep -q 'full)' "$STATUSLINE"; then
    pass "remote statusline full mode falls through to local HUD"
else
    fail "remote statusline full mode falls through to local HUD" "full opt-in missing"
fi

if grep -q 'OCTOPUS_REMOTE_STATUSLINE' "$HUD" && grep -q 'process.exit(0)' "$HUD"; then
    pass "Node HUD exits early in remote sessions"
else
    fail "Node HUD exits early in remote sessions" "HUD remote early exit missing"
fi

if grep -q 'OCTOPUS_REMOTE_SESSION.*true' "$SESSION_START" && grep -q 'setup-complete' "$SESSION_START"; then
    pass "SessionStart requires an explicit remote-workflow signal"
else
    fail "SessionStart requires an explicit remote-workflow signal" "explicit remote gate missing"
fi

tmp_home=$(mktemp -d)
session_output=$(HOME="$tmp_home" CLAUDE_CODE_REMOTE=true "$SESSION_START" 2>/dev/null || true)
session_file="$tmp_home/.claude-octopus/session.json"
if [[ -f "$tmp_home/.claude-octopus/.setup-complete" && ! -f "$session_file" ]] &&
   grep -q '/octo:setup' <<<"$session_output"; then
    pass "Claude hosting alone does not activate a remote Octopus workflow"
else
    fail "Claude hosting alone does not activate a remote Octopus workflow" "unexpected automatic remote state"
fi

tmp_home=$(mktemp -d)
HOME="$tmp_home" CLAUDE_CODE_REMOTE=true OCTOPUS_REMOTE_SESSION=true OCTOPUS_AUTONOMY=supervised "$SESSION_START" >/dev/null 2>&1 || true
if jq -e '.remote_session == true and .autonomy == "supervised"' "$tmp_home/.claude-octopus/session.json" >/dev/null 2>&1; then
    pass "explicit remote workflow preserves explicit autonomy"
else
    fail "explicit remote workflow preserves explicit autonomy" "explicit remote state was not recorded"
fi

readme_content=$(read_repo_file "README.md")
if grep -q '## Claude Code Web and Remote Sessions' <<<"$readme_content" &&
   grep -q 'OCTOPUS_REMOTE_SESSION=true' <<<"$readme_content"; then
    pass "README documents Claude Code web and remote workflow"
else
    fail "README documents Claude Code web and remote workflow" "remote docs missing"
fi

if ! {
    grep -q 'claude --remote\|claude --teleport' <<<"$readme_content" ||
    grep -R -q 'claude --remote\|claude --teleport' "$PROJECT_ROOT/.cursor-plugin/commands" "$PROJECT_ROOT/commands"
}; then
    pass "remote docs avoid unsupported Claude CLI flags"
else
    fail "remote docs avoid unsupported Claude CLI flags" "unsupported CLI flag documented"
fi

test_summary
)
group_status=$?
set -e
record_group remote-session "$group_status"

(( group_failures == 0 ))
