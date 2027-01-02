#!/usr/bin/env bash

set -euo pipefail

_suite_dir_arg="${BASH_SOURCE[0]%/*}"
[[ "$_suite_dir_arg" == "${BASH_SOURCE[0]}" ]] && _suite_dir_arg="."
[[ "$_suite_dir_arg" == /* ]] || _suite_dir_arg="$PWD/$_suite_dir_arg"
SUITE_DIR="$(CDPATH='' cd -P -- "$_suite_dir_arg" && pwd -P)"
SUITE_FILE="$SUITE_DIR/${BASH_SOURCE[0]##*/}"
unset _suite_dir_arg
# shellcheck source=tests/helpers/section-supervisor.sh
source "$SUITE_DIR/../helpers/section-supervisor.sh"

if [[ "${1:-}" != --section ]]; then
    section_supervisor_run "research evidence pipeline" \
        research-evidence \
        scope-drift-research
fi

section_worker_init "$@"
shift 3

case "$SECTION_NAME" in
research-evidence)
# Focused regression tests for durable, evidence-backed research runs.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$PROJECT_ROOT/scripts/lib/research-evidence.sh"


tmp_root="$TEST_TMP_DIR/research-evidence"
mkdir -p "$tmp_root"
RESULTS_DIR="$tmp_root/results"
mkdir -p "$RESULTS_DIR"

probe_result_file_is_usable() { return 0; }
research_resolve_ipv4() {
    case "$1" in
        127.0.0.1|localhost) printf '127.0.0.1\n' ;;
        *) printf '%s\n' "${MOCK_RESOLVED_IP:-93.184.216.34}" ;;
    esac
}

test_case "research CLI options normalize legacy breadth and resume state"
OCTOPUS_RESEARCH_INTENSITY=standard
OCTOPUS_RESEARCH_RUN_ID=""
OCTOPUS_RESEARCH_RESUME=false
research_parse_global_option --intensity=quick
equals_shift="$RESEARCH_OPTION_SHIFT"
research_parse_global_option --breadth exhaustive
breadth_shift="$RESEARCH_OPTION_SHIFT"
research_parse_global_option --resume-research saved-run
resume_shift="$RESEARCH_OPTION_SHIFT"
missing_status=0
research_parse_global_option --research-run || missing_status=$?
if [[ "$OCTOPUS_RESEARCH_INTENSITY" == "deep" ]] \
   && [[ "$OCTOPUS_RESEARCH_RUN_ID" == "saved-run" ]] \
   && [[ "$OCTOPUS_RESEARCH_RESUME" == "true" ]] \
   && [[ "$equals_shift" -eq 1 && "$breadth_shift" -eq 2 && "$resume_shift" -eq 2 ]] \
   && [[ "$missing_status" -eq 2 ]]; then
    test_pass
else
    test_fail "research option parser did not preserve its CLI contract"
fi

test_case "invalid research intensity is rejected before command dispatch"
OCTOPUS_RESEARCH_INTENSITY=standard
invalid_equals_status=0
research_parse_global_option --intensity=turbo || invalid_equals_status=$?
invalid_separate_status=0
research_parse_global_option --breadth --dry-run || invalid_separate_status=$?
late_error="$tmp_root/invalid-intensity.log"
late_status=0
"$PROJECT_ROOT/scripts/orchestrate.sh" probe "fixture" --intensity --dry-run \
    >"$late_error" 2>&1 || late_status=$?
if [[ "$invalid_equals_status" -eq 2 ]] \
   && [[ "$invalid_separate_status" -eq 2 ]] \
   && [[ "$late_status" -eq 2 ]] \
   && [[ "$OCTOPUS_RESEARCH_INTENSITY" == "standard" ]] \
   && grep -q 'Invalid or missing value for --intensity' "$late_error"; then
    test_pass
else
    test_fail "invalid research intensity reached dispatch or changed parser state"
fi

test_case "disabling research evidence skips durable run initialization"
evidence_disabled_result=$(
    (
        # shellcheck source=/dev/null
        source "$PROJECT_ROOT/scripts/lib/workflows.sh"
        log() { :; }
        octopus_phase_banner() { :; }
        preflight_check() { return 0; }
        display_workflow_cost_estimate() { return 1; }
        research_run_begin() {
            durable_begin_called=true
            RESEARCH_TASK_GROUP="$1"
            RESEARCH_PROMPT="$2"
            # shellcheck disable=SC2034
            RESEARCH_INTENSITY="$3"
        }
        research_run_update() { :; }
        durable_begin_called=false
        OCTOPUS_RESEARCH_EVIDENCE=false
        OCTOPUS_RESEARCH_RESUME=false
        # shellcheck disable=SC2034
        DRY_RUN=false
        # shellcheck disable=SC2034
        MAGENTA=""
        probe_status=0
        probe_discover "fixture" >/dev/null 2>&1 || probe_status=$?
        printf '%s:%s\n' "$durable_begin_called" "$probe_status"
    )
)
if [[ "$evidence_disabled_result" == "false:1" ]]; then
    test_pass
else
    test_fail "evidence opt-out still initialized a durable research run"
fi

test_case "manifest and append-only events survive resume"
OCTOPUS_RESEARCH_RUN_ID="run-1"
OCTOPUS_RESEARCH_RESUME=false
research_run_begin "1700000000" $'quoted "prompt"\nsecond line' "quick"
research_run_update "providers_complete" "running" "usable=2"
run_dir="$RESEARCH_RUN_DIR"
before_events=$(wc -l < "$run_dir/events.jsonl" | tr -d ' ')
unset RESEARCH_RUN_DIR RESEARCH_RUN_ID RESEARCH_TASK_GROUP RESEARCH_PROMPT RESEARCH_INTENSITY
OCTOPUS_RESEARCH_RESUME=true
research_run_begin "ignored" "ignored" "standard"
after_events=$(wc -l < "$run_dir/events.jsonl" | tr -d ' ')
if [[ "$RESEARCH_PROMPT" == $'quoted "prompt"\nsecond line' ]] \
   && [[ "$RESEARCH_TASK_GROUP" == "1700000000" ]] \
   && [[ "$after_events" -eq $((before_events + 1)) ]] \
   && jq -e '.schema_version == 1 and .stage == "providers_complete"' "$run_dir/manifest.json" >/dev/null; then
    test_pass
else
    test_fail "resume did not preserve prompt, task group, manifest state, and event history"
fi

test_case "manifest JSON escapes control bytes without changing caller umask"
saved_umask=$(umask)
umask 0022
expected_umask=$(umask)
OCTOPUS_RESEARCH_RUN_ID="control-json"
OCTOPUS_RESEARCH_RESUME=false
research_run_begin "1700000004" $'control\001byte' "quick"
actual_umask=$(umask)
manifest_mode=""
if manifest_mode=$(stat -c '%a' "$RESEARCH_RUN_DIR/manifest.json" 2>/dev/null) \
   && [[ "$manifest_mode" =~ ^[0-7]{3,4}$ ]]; then
    : # GNU stat
else
    manifest_mode=$(stat -f '%Lp' "$RESEARCH_RUN_DIR/manifest.json" 2>/dev/null)
fi
umask "$saved_umask"
if [[ "$actual_umask" == "$expected_umask" && "$manifest_mode" == "600" ]] \
   && jq -e '.prompt == "control\u0001byte"' "$RESEARCH_RUN_DIR/manifest.json" >/dev/null; then
    test_pass
else
    test_fail "manifest serialization leaked umask state or emitted invalid JSON"
fi

test_case "stale lock recovery cannot remove a successor's lock"
lock_path="$tmp_root/ownership.lock"
lock_token=$(research_lock_acquire "$lock_path")
mv "$lock_path" "$lock_path.previous"
mkdir "$lock_path"
printf '%s\n' "replacement-owner" > "$lock_path/owner"
research_lock_release "$lock_path" "$lock_token"
successor_owner=""
IFS= read -r successor_owner < "$lock_path/owner"
rm -f "$lock_path/owner" "$lock_path.previous/owner"
rmdir "$lock_path" "$lock_path.previous"

stale_lock="$tmp_root/stale.lock"
mkdir "$stale_lock"
printf '%s\n' "abandoned-owner" > "$stale_lock/owner"
touch -t 200001010000 "$stale_lock"
recovered_token=$(research_lock_acquire "$stale_lock")
recovered_owner=""
IFS= read -r recovered_owner < "$stale_lock/owner"
research_lock_release "$stale_lock" "$recovered_token"
if [[ "$successor_owner" == "replacement-owner" ]] \
   && [[ "$recovered_owner" == "$recovered_token" ]] \
   && [[ ! -e "$stale_lock" ]]; then
    test_pass
else
    test_fail "lock recovery deleted a successor or failed to reclaim a stale lock"
fi

test_case "probe-single state is stable across session result directories"
WORKSPACE_DIR="$tmp_root/stable-workspace"
RESULTS_DIR="$tmp_root/session-results"
mkdir -p "$RESULTS_DIR"
OCTOPUS_RESEARCH_RUN_ID="flow-1700000002-0123456789abcdef0123456789abcdef"
OCTOPUS_RESEARCH_RESUME=false
OCTOPUS_RESEARCH_EVIDENCE=true OCTOPUS_RESEARCH_INTENSITY=standard
research_probe_single_begin "probe-1700000002-0123456789abcdef0123456789abcdef-0" "persistent topic"
stable_dir="$RESEARCH_RUN_DIR"
research_probe_single_record "probe-1700000002-0123456789abcdef0123456789abcdef-0" "codex" "completed"
if [[ "$stable_dir" == "$WORKSPACE_DIR/research-runs/$OCTOPUS_RESEARCH_RUN_ID" ]] \
   && jq -e '.task_group == "1700000002-0123456789abcdef0123456789abcdef"' "$stable_dir/manifest.json" >/dev/null \
   && jq -e --arg path "$RESULTS_DIR" '.provider_results_dir == $path' "$stable_dir/manifest.json" >/dev/null \
   && grep -q 'provider.completed' "$stable_dir/events.jsonl"; then
    test_pass
else
    test_fail "probe-single did not persist state independently of session result paths"
fi
unset RESEARCH_RUN_DIR RESEARCH_RUN_ID RESEARCH_TASK_GROUP RESEARCH_PROMPT RESEARCH_INTENSITY RESEARCH_PROVIDER_RESULTS_DIR

test_case "standalone synthesis preparation does not manufacture a durable run"
WORKSPACE_DIR="$tmp_root/standalone-workspace"
RESULTS_DIR="$tmp_root/standalone-results"
mkdir -p "$RESULTS_DIR"
unset RESEARCH_RUN_DIR RESEARCH_RUN_ID RESEARCH_TASK_GROUP RESEARCH_PROMPT RESEARCH_INTENSITY RESEARCH_PROVIDER_RESULTS_DIR
OCTOPUS_RESEARCH_RUN_ID=""
OCTOPUS_RESEARCH_RESUME=false
research_synthesis_prepare "1700000005" "legacy recovery"
if [[ -z "${RESEARCH_RUN_DIR:-}" ]] \
   && [[ ! -e "$WORKSPACE_DIR/research-runs/1700000005/manifest.json" ]]; then
    test_pass
else
    test_fail "standalone recovery unexpectedly created a fail-closed durable run"
fi

test_case "parallel probe children share one run manifest"
parallel_workspace="$tmp_root/parallel-workspace"
parallel_results="$tmp_root/parallel-results"
mkdir -p "$parallel_workspace" "$parallel_results"
parallel_status=0
for parallel_index in 0 1 2; do
    (
        source "$PROJECT_ROOT/scripts/lib/research-evidence.sh"
        WORKSPACE_DIR="$parallel_workspace" RESULTS_DIR="$parallel_results"
        # shellcheck disable=SC2034
        OCTOPUS_RESEARCH_EVIDENCE=true OCTOPUS_RESEARCH_INTENSITY=standard
        research_probe_single_begin "probe-1700000003-$parallel_index" "parallel topic"
        research_probe_single_record "probe-1700000003-$parallel_index" "codex" "completed"
    ) &
done
for parallel_pid in $(jobs -p); do
    wait "$parallel_pid" || parallel_status=1
done
parallel_run="$parallel_workspace/research-runs/flow-1700000003"
parallel_events=$(wc -l < "$parallel_run/events.jsonl" | tr -d ' ')
if [[ "$parallel_status" -eq 0 ]] \
   && [[ -r "$parallel_run/manifest.json" ]] \
   && [[ "$parallel_events" -ge 4 ]]; then
    test_pass
else
    test_fail "parallel probe children did not converge on one durable run"
fi

test_case "source collection deduplicates URLs and records independence"
OCTOPUS_RESEARCH_RUN_ID="run-2" OCTOPUS_RESEARCH_RESUME=false OCTOPUS_RESEARCH_FETCH_MAX=0
research_run_begin "1700000001" "topic" "standard"
cat > "$RESULTS_DIR/codex-probe-1700000001-0.md" <<'EOF'
## Output
See https://example.com/report and https://example.com/report plus https://news.example.net/story.
## Status: SUCCESS
EOF
research_collect_sources "1700000001"
source_count=$(wc -l < "$RESEARCH_RUN_DIR/sources.jsonl" | tr -d ' ')
if [[ "$source_count" -eq 2 ]] \
   && grep -q '"independence_key":"host:example.com"' "$RESEARCH_RUN_DIR/sources.jsonl" \
   && grep -q '"source_id":"S002"' "$RESEARCH_RUN_DIR/sources.jsonl"; then
    test_pass
else
    test_fail "source ledger did not deduplicate and group sources as expected"
fi

test_case "recollected unfetched sources do not inherit snapshots from recycled IDs"
if (
    RESEARCH_RUN_DIR="$tmp_root/recollected"
    RESEARCH_RUN_ID=recollected RESEARCH_TASK_GROUP=fixture RESEARCH_PROMPT=fixture RESEARCH_INTENSITY=standard
    RESEARCH_PROVIDER_RESULTS_DIR="$RESEARCH_RUN_DIR/providers"
    mkdir -p "$RESEARCH_RUN_DIR/snapshots" "$RESEARCH_PROVIDER_RESULTS_DIR" || exit 1
    result="$RESEARCH_PROVIDER_RESULTS_DIR/codex-probe-fixture-0.md"
    research_fetch_url() { printf '%s\n' '<p>Adoption reached 42%. The rollout was gradual.</p>' > "$2"; }
    printf '%s\n' 'https://old.example/report' > "$result"
    OCTOPUS_RESEARCH_FETCH=true OCTOPUS_RESEARCH_FETCH_MAX=1 research_collect_sources fixture || exit 1
    draft="$RESEARCH_RUN_DIR/draft.md"
    printf '%s\n' 'Adoption reached 42% and "the rollout was gradual" [source:S001].' > "$draft"
    research_verify_synthesis "$draft" || exit 1
    jq -e '.status == "passed" and .warnings == 0' "$RESEARCH_RUN_DIR/verification.json" >/dev/null || exit 1

    printf '%s\n' 'https://new.example/report' > "$result"
    research_fetch_url() { return 1; }
    for fetch_max in 0 1; do
        OCTOPUS_RESEARCH_FETCH=true OCTOPUS_RESEARCH_FETCH_MAX="$fetch_max" research_collect_sources fixture || exit 1
        [[ -s "$RESEARCH_RUN_DIR/snapshots/S001.body" ]] || exit 1
        jq -e '.source_id == "S001" and .url == "https://new.example/report" and .fetch_status != "fetched"' \
            "$RESEARCH_RUN_DIR/sources.jsonl" >/dev/null || exit 1
        research_verify_synthesis "$draft" || exit 1
        jq -e '.status == "passed" and ([.checks[].kind] | sort) == ["number_unverified","quote_unverified"]' \
            "$RESEARCH_RUN_DIR/verification.json" >/dev/null || exit 1
    done
); then test_pass; else test_fail "an unfetched source inherited an earlier snapshot"; fi

cp "$RESEARCH_RUN_DIR/sources.jsonl" "$RESEARCH_RUN_DIR/sources.unfetched"
jq -c 'if .source_id == "S001" then .fetch_status = "fetched" else . end' \
    "$RESEARCH_RUN_DIR/sources.unfetched" > "$RESEARCH_RUN_DIR/sources.jsonl"
test_case "snapshot verification accepts cited numbers that are present"
mkdir -p "$RESEARCH_RUN_DIR/snapshots"
printf '%s\n' '<p>Adoption reached 42% across 1,200 teams.</p>' > "$RESEARCH_RUN_DIR/snapshots/S001.body"
draft="$RESEARCH_RUN_DIR/number-pass.md"
printf '%s\n' 'Adoption reached 42% across 1,200 teams [source:S001].' > "$draft"
number_verify_status=0
research_verify_synthesis "$draft" || number_verify_status=$?
rm -f "$RESEARCH_RUN_DIR/snapshots/S001.body"
if [[ "$number_verify_status" -eq 0 ]] \
   && jq -e '.status == "passed" and .warnings == 0 and .failures == 0' \
        "$RESEARCH_RUN_DIR/verification.json" >/dev/null; then
    test_pass
else
    test_fail "a number present in the cited snapshot was rejected"
fi

test_case "snapshot verification decodes ampersand entities in cited quotes"
mkdir -p "$RESEARCH_RUN_DIR/snapshots"
printf '%s\n' '<p>Foo &amp; Bar</p>' > "$RESEARCH_RUN_DIR/snapshots/S001.body"
draft="$RESEARCH_RUN_DIR/quote-pass.md"
printf '%s\n' 'The report says "Foo & Bar" [source:S001].' > "$draft"
quote_verify_status=0
research_verify_synthesis "$draft" || quote_verify_status=$?
rm -f "$RESEARCH_RUN_DIR/snapshots/S001.body"
if [[ "$quote_verify_status" -eq 0 ]] \
   && jq -e '.status == "passed" and .failures == 0' \
        "$RESEARCH_RUN_DIR/verification.json" >/dev/null; then
    test_pass
else
    test_fail "a rendered ampersand in a cited quote was rejected"
fi

mv "$RESEARCH_RUN_DIR/sources.unfetched" "$RESEARCH_RUN_DIR/sources.jsonl"

test_case "research evidence library has no quiet grep checks"
quiet_grep_sites=$(grep -nE 'grep[[:space:]]+-[^[:space:]]*q' \
    "$PROJECT_ROOT/scripts/lib/research-evidence.sh" || true)
if [[ -z "$quiet_grep_sites" ]]; then
    test_pass
else
    test_fail "quiet grep can fail early under inherited pipefail: $quiet_grep_sites"
fi

test_case "flow discovery keeps one run ID and stops when verification fails"
skill_gate_status=0
read_claude_skill_contract flow-discover > "$TEST_TMP_DIR/discover-contract.md"
# shellcheck disable=SC2066
for skill_file in "$TEST_TMP_DIR/discover-contract.md"; do
    skill_content=$(<"$skill_file")
    skill_gate_block=$(sed -n '/Before presenting the synthesis/,/If verification reports/p' "$skill_file")
    if [[ "$skill_content" != *'RUN_TIMESTAMP="$(date +%s)"'* \
       || "$skill_content" != *'RUN_NONCE="$(od -An -N16 -tx1 /dev/urandom | tr -d '\''[:space:]'\'')"'* \
       || "$skill_content" != *'RUN_ID="flow-${RUN_TIMESTAMP}-${RUN_NONCE}"'* \
       || "$skill_content" != *'probe-${RUN_TIMESTAMP}-${RUN_NONCE}-<index>'* \
       || "$skill_content" != *"--research-run \"\${RUN_ID:?}\" probe-single"* \
       || "$skill_content" == *"RUN_ID='<run_id>'"* \
       || "$skill_content" != *'probe-synthesis-${RUN_ID:?}.md'* \
       || "$skill_gate_block" != *'"${RUN_ID:?}" "${SYNTHESIS_DRAFT:?}"'* \
       || "$skill_gate_block" != *'if ! '* \
       || "$skill_gate_block" != *'exit 1'* ]]; then
        skill_gate_status=1
    fi
done
if [[ "$skill_gate_status" -eq 0 ]]; then
    test_pass
else
    test_fail "flow discovery does not preserve one executable run ID through verification"
fi

test_case "Discover only replaces its handoff synthesis after verification"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_DISCOVER_DRAFT'
import os
from pathlib import Path
import subprocess
import sys

root, temp = map(Path, sys.argv[1:])
for index, tree in enumerate(('skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills')):
    fixture = temp / f'discover synthesis {index}'
    plugin = fixture / 'plugin'
    tool = plugin / 'scripts/orchestrate.sh'
    tool.parent.mkdir(parents=True)
    tool.write_text("""#!/usr/bin/env bash
[[ "$1" == research-verify && "$2" == "$RUN_ID" && -s "$3" ]] || exit 2
[[ "$VERIFY_FAIL" == false ]] || exit 1
printf '%s\n' 'Exact verified output' > "$VERIFIED_PATH" || exit 2
printf '%s\n' 'State file already exists and is valid' "$VERIFIED_PATH"
""")
    tool.chmod(0o755)
    recipe = (root / tree / 'flow-discover/references/synthesize.md').read_text()
    allocate, verify = [part.split('```', 1)[0] for part in recipe.split('```bash\n')[1:3]]
    output = fixture / 'runtime results/probe-synthesis-fixture.md'
    output.parent.mkdir()
    handoff = fixture / '.claude-octopus/results' / output.name
    handoff.parent.mkdir(parents=True)
    handoff.write_text('Previous verified result\n')
    env = dict(os.environ, HOME=str(fixture), TMPDIR=str(fixture), RUN_ID='fixture',
               OCTO_RESEARCH_ROOT=str(plugin), VERIFIED_PATH=str(output))
    allocate_result = subprocess.run(['bash', '-eu', '-c', allocate], env=env,
                                     capture_output=True, text=True, check=True)
    assignments = allocate_result.stdout
    for evidence in ('true', 'false'):
        result = subprocess.run(['bash', '-eu', '-c', assignments + ': > "$SYNTHESIS_DRAFT"\n' + verify],
                                env=dict(env, VERIFY_FAIL='false', OCTOPUS_RESEARCH_EVIDENCE=evidence),
                                capture_output=True, text=True)
        assert result.returncode != 0 and 'Synthesis draft is missing or empty' in result.stderr, (tree, result)
        assert handoff.read_text() == 'Previous verified result\n' and not output.exists(), (tree, result)
    for fail, evidence in (('true', 'true'), ('false', 'true'), ('true', 'false')):
        commands = assignments + """
printf '%s\n' 'Unverified draft' > "${SYNTHESIS_DRAFT:-$SYNTHESIS_FILE}"
""" + verify + '\nprintf "CONTINUED:%s\n" "$SYNTHESIS_FILE"'
        result = subprocess.run(['bash', '-eu', '-c', commands],
                                env=dict(env, VERIFY_FAIL=fail, OCTOPUS_RESEARCH_EVIDENCE=evidence),
                                capture_output=True, text=True)
        if evidence == 'false':
            assert result.returncode == 0 and f'CONTINUED:{handoff}' in result.stdout, (tree, result)
            assert handoff.read_text() == 'Unverified draft\n', (tree, result)
            assert output.read_text() == 'Exact verified output\n', (tree, result)
            assert 'evidence verification was explicitly disabled' in result.stderr, (tree, result)
        elif fail == 'true':
            assert result.returncode != 0 and 'CONTINUED:' not in result.stdout, (tree, result)
            assert handoff.read_text() == 'Previous verified result\n', (tree, result)
            assert not output.exists(), tree
        else:
            assert result.returncode == 0, (tree, result)
            assert f'CONTINUED:{handoff}' in result.stdout, (tree, result)
            assert handoff.read_bytes() == output.read_bytes() == b'Exact verified output\n', tree


    handoff.write_text('Previous verified result\n')
    # Model the verified path becoming empty after the recipe checks it.
    commands = assignments + '''
printf '%s\n' 'Unverified draft' > "$SYNTHESIS_DRAFT"
cat() { : > "$publication_source"; command cat; }
''' + verify + '\nprintf "CONTINUED:%s\n" "$SYNTHESIS_FILE"'
    result = subprocess.run(['bash', '-eu', '-c', commands],
                            env=dict(env, VERIFY_FAIL='false', OCTOPUS_RESEARCH_EVIDENCE='true'),
                            capture_output=True, text=True)
    assert result.returncode != 0 and 'CONTINUED:' not in result.stdout, (tree, result)
    assert handoff.read_text() == 'Previous verified result\n', tree
    assert 'Staged research synthesis is empty' in result.stderr, (tree, result)
    assert not list(handoff.parent.glob('.discovery-handoff.*')), tree

PY_DISCOVER_DRAFT
then
    test_pass
else
    test_fail "Discover exposed a draft or did not consume the verified synthesis"
fi

test_case "Discover carries its evidence setting into fresh probe shells"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_DISCOVER_SETTING'
import os
from pathlib import Path
import subprocess
import sys

root, temp = map(Path, sys.argv[1:])
for index, tree in enumerate(('skills', 'codex-skills', 'portable-skills', 'adapters/factory/skills')):
    fixture = temp / f'discover setting {index}'
    recipe = root / tree / 'flow-discover'
    bootstrap = (recipe / 'SKILL.md').read_text().split('```bash\n')[2].split('```', 1)[0]
    dispatch = (recipe / 'references/dispatch.md').read_text().split('```bash\n')[1].split('```', 1)[0]
    fake_root = fixture / 'plugin'
    tool = fake_root / 'scripts/orchestrate.sh'
    tool.parent.mkdir(parents=True)
    tool.write_text('printf "%s\\n" "${OCTOPUS_RESEARCH_EVIDENCE:-true}"\n')
    env = dict(os.environ, HOME=str(fixture), TMPDIR=str(fixture), OCTO_ROOT=str(root),
               CLAUDE_PLUGIN_DATA=str(fixture / 'workspace'))
    env.pop('OCTOPUS_RESEARCH_EVIDENCE', None)
    for selection in ('false', None):
        bootstrap_env = env if selection is None else dict(env, OCTOPUS_RESEARCH_EVIDENCE=selection)
        assignments = subprocess.check_output(['bash', '-eu', '-c', bootstrap],
                                              env=bootstrap_env, text=True)
        result = subprocess.run(['bash', '-eu', '-c', assignments + dispatch], text=True,
                                env=dict(env, OCTO_RESEARCH_ROOT=str(fake_root), AGENT_TYPE='fixture',
                                         TASK_ID='fixture', PERSPECTIVE_FILE='fixture',
                                         ORIGINAL_PROMPT_FILE='fixture'),
                                capture_output=True, check=True)
        assert result.stdout.strip() == (selection or 'true'), (tree, selection, result)
PY_DISCOVER_SETTING
then
    test_pass
else
    test_fail "Discover lost the invocation's evidence setting before probe dispatch"
fi

test_case "Discover and the real verifier preserve the prior handoff on draft rejection"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_DISCOVER_VERIFIER'
import json
import os
from pathlib import Path
import subprocess
import sys

root, temp = map(Path, sys.argv[1:])
home = temp / 'discover verifier'
workspace = home / 'runtime workspace'
handoff = home / '.claude-octopus/results/probe-synthesis-control.md'
handoff.parent.mkdir(parents=True)
previous = '# Previous verified result\n'
handoff.write_text(previous)
env = dict(os.environ, HOME=str(home), TMPDIR=str(home), CLAUDE_PLUGIN_DATA=str(workspace),
           WORKSPACE_DIR=str(workspace), RESULTS_DIR=str(workspace / 'results'), OCTO_RESEARCH_ROOT=str(root),
           OCTOPUS_RESEARCH_RUN_ID='control', RUN_ID='control', OCTOPUS_RESEARCH_FETCH='false',
           OCTOPUS_RESEARCH_EVIDENCE='true', OCTOPUS_RESEARCH_RESUME='false')
for session_var in ('CLAUDE_CODE_SESSION_ID', 'CLAUDE_SESSION_ID', 'CODEX_SESSION_ID', 'CODEX_TASK_ID'):
    env.pop(session_var, None)
subprocess.run(['bash', '-eu', '-c', '''
source "$OCTO_RESEARCH_ROOT/scripts/lib/research-evidence.sh"
mkdir -p "$RESULTS_DIR"
research_run_begin "$RUN_ID" 'Offline handoff test' quick
'''], env=env, cwd=home, check=True)

recipe = (root / 'skills/flow-discover/references/synthesize.md').read_text()
allocate, verify = [part.split('```', 1)[0] for part in recipe.split('```bash\n')[1:3]]
assignments = subprocess.check_output(['bash', '-eu', '-c', allocate], env=env, text=True)
commands = assignments + 'printf "%s\\n" "$DRAFT_CONTENT" > "$SYNTHESIS_DRAFT"\n' + verify
report = workspace / 'research-runs/control/verification.json'
rejected = subprocess.run(['bash', '-eu', '-c', commands], env=dict(env, DRAFT_CONTENT='Adoption reached 42%.'),
                          cwd=home, capture_output=True, text=True)
assert rejected.returncode != 0 and handoff.read_text() == previous, rejected
assert any(check['kind'] == 'missing_citation' for check in json.loads(report.read_text())['checks'])

valid = 'Adoption may be rising [inference].'
subprocess.run(['bash', '-eu', '-c', commands], env=dict(env, DRAFT_CONTENT=valid), cwd=home, check=True)
published = workspace / 'results' / handoff.name
assert handoff.read_bytes() == published.read_bytes() == (valid + '\n').encode()

# The default workspace can put the verifier's destination at the handoff path.
shared_workspace = home / '.claude-octopus'
shared_env = dict(env, CLAUDE_PLUGIN_DATA=str(shared_workspace), WORKSPACE_DIR=str(shared_workspace),
                  RESULTS_DIR=str(handoff.parent))
subprocess.run(['bash', '-eu', '-c', '''
source "$OCTO_RESEARCH_ROOT/scripts/lib/research-evidence.sh"
research_run_begin "$RUN_ID" 'Offline shared handoff test' quick
'''], env=shared_env, cwd=home, check=True)
handoff.write_text(previous)
empty_draft = home / 'empty.md'
empty_draft.touch()
empty = subprocess.run([str(root / 'scripts/orchestrate.sh'), 'research-verify', 'control', str(empty_draft)],
                       env=shared_env, cwd=home, capture_output=True, text=True)
assert empty.returncode != 0 and handoff.read_text() == previous, (empty, handoff.read_bytes())
PY_DISCOVER_VERIFIER
then
    test_pass
else
    test_fail "Discover handoff did not match the real verification result"
fi

test_case "generated synthesis footer is explicitly non-evidentiary"
heuristics_content=$(<"$PROJECT_ROOT/scripts/lib/heuristics.sh")
if [[ "$heuristics_content" == *'*Synthesized from $result_count research threads (task group: $task_group)* [inference]'* ]]; then
    test_pass
else
    test_fail "generated synthesis footer can be rejected as an uncited numeric claim"
fi

test_case "fenced examples are excluded from claim verification"
draft="$RESEARCH_RUN_DIR/fenced-example.md"
cat > "$draft" <<'EOF'
# Example
```text
Uncited example output includes 64 files and "sample text".
```
The example above is illustrative. [inference]
EOF
if research_verify_synthesis "$draft" \
   && jq -e '.status == "passed" and .failures == 0' \
        "$RESEARCH_RUN_DIR/verification.json" >/dev/null; then
    test_pass
else
    test_fail "non-claim fenced content was treated as a factual claim"
fi

test_case "valid citations pass while unfetched numbers remain explicit warnings"
draft="$RESEARCH_RUN_DIR/pass.md"
printf '%s\n' '# Draft' '- Adoption reached 42% [source:S001].' > "$draft"
if research_verify_synthesis "$draft" \
   && jq -e '.status == "passed" and .warnings == 1 and .failures == 0' "$RESEARCH_RUN_DIR/verification.json" >/dev/null \
   && jq -e '.source_ids == ["S001"]' "$RESEARCH_RUN_DIR/claims.jsonl" >/dev/null; then
    test_pass
else
    test_fail "valid source IDs should pass with an explicit no-snapshot warning"
fi

test_case "duplicate sources cannot manufacture consensus"
cp "$RESEARCH_RUN_DIR/sources.jsonl" "$RESEARCH_RUN_DIR/sources.saved"
cat > "$RESEARCH_RUN_DIR/sources.jsonl" <<'EOF'
{"source_id":"S001","url":"https://a.example/report","canonical_url":"https://a.example/report","publisher":"a.example","provider_artifact":"one.md","retrieved_at":"now","fetch_status":"not_fetched","reason":"budget","content_sha256":"same","independence_key":"content:same"}
{"source_id":"S002","url":"https://b.example/report","canonical_url":"https://b.example/report","publisher":"b.example","provider_artifact":"two.md","retrieved_at":"now","fetch_status":"not_fetched","reason":"budget","content_sha256":"same","independence_key":"content:same"}
EOF
printf '%s\n' 'Multiple independent sources agree [source:S001] [source:S002].' > "$draft"
verify_status=0
research_verify_synthesis "$draft" || verify_status=$?
if [[ "$verify_status" -ne 0 ]] && jq -e '.status == "failed" and (.checks[] | select(.kind == "false_consensus"))' "$RESEARCH_RUN_DIR/verification.json" >/dev/null; then
    test_pass
else
    test_fail "same-content sources were incorrectly counted as independent consensus"
fi

test_case "quote and number verification rejects snapshot mismatches"
jq -c 'if .source_id == "S001" then .fetch_status = "fetched" else . end' \
    "$RESEARCH_RUN_DIR/sources.jsonl" > "$RESEARCH_RUN_DIR/sources.fetched"
mv "$RESEARCH_RUN_DIR/sources.fetched" "$RESEARCH_RUN_DIR/sources.jsonl"
mkdir -p "$RESEARCH_RUN_DIR/snapshots"
printf '%s\n' '<p>Adoption reached 41 percent. The measured result was stable.</p>' > "$RESEARCH_RUN_DIR/snapshots/S001.body"
printf '%s\n' 'Adoption reached 42% and was "dramatically higher" [source:S001].' > "$draft"
verify_status=0
research_verify_synthesis "$draft" || verify_status=$?
if [[ "$verify_status" -ne 0 ]] \
   && jq -e '[.checks[].kind] | index("number_mismatch") and index("quote_mismatch")' "$RESEARCH_RUN_DIR/verification.json" >/dev/null; then
    test_pass
else
    test_fail "snapshot mismatches were not rejected"
fi
mv "$RESEARCH_RUN_DIR/sources.saved" "$RESEARCH_RUN_DIR/sources.jsonl"

test_case "fetch boundary rejects HTTP, private targets, and non-443 ports"
leading_zero_status=0
/bin/bash -c 'source "$1"; research_resolve_ipv4 "$2" >/dev/null' \
    _ "$PROJECT_ROOT/scripts/lib/research-evidence.sh" "0177.0.0.1" || leading_zero_status=$?
MOCK_RESOLVED_IP="127.0.0.1"
private_status=0; research_validate_fetch_target "https://example.com/private" || private_status=$?
MOCK_RESOLVED_IP="93.184.216.34"
http_status=0; research_validate_fetch_target "http://example.com" || http_status=$?
port_status=0; research_validate_fetch_target "https://example.com:8443/path" || port_status=$?
if [[ "$private_status" -ne 0 && "$leading_zero_status" -ne 0 ]] \
   && [[ "$http_status" -ne 0 && "$port_status" -ne 0 ]] \
   && research_validate_fetch_target "https://example.com/path"; then
    test_pass
else
    test_fail "URL policy did not fail closed"
fi

test_case "fetch boundary enforces response-size cap without following curl redirects"
mock_bin="$tmp_root/mock-bin"
mkdir -p "$mock_bin"
cat > "$mock_bin/curl" <<'EOF'
#!/usr/bin/env bash
out="" headers=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --output) out="$2"; shift 2 ;;
    --dump-header) headers="$2"; shift 2 ;;
    --write-out|--proto|--proto-redir|--max-redirs|--connect-timeout|--max-time|--max-filesize|--noproxy|--resolve|--request) shift 2 ;;
    --silent|--show-error) shift ;;
    *) shift ;;
  esac
done
: > "$headers"
printf 'HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n' > "$headers"
if [[ "$out" == "-" ]]; then
  printf '0123456789ABCDEF'
else
  printf '0123456789ABCDEF' > "$out"
fi
EOF
chmod +x "$mock_bin/curl"
fetch_status=0
PATH="$mock_bin:$PATH" research_fetch_url "https://example.com/data" "$tmp_root/body" 8 || fetch_status=$?
if [[ "$fetch_status" -eq 63 && ! -e "$tmp_root/body" ]]; then
    test_pass
else
    test_fail "oversized response was not removed and rejected"
fi

test_case "redirects are revalidated before fetching"
cat > "$mock_bin/curl" <<'EOF'
#!/usr/bin/env bash
out="" headers=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --output) out="$2"; shift 2 ;;
    --dump-header) headers="$2"; shift 2 ;;
    --write-out|--proto|--proto-redir|--max-redirs|--connect-timeout|--max-time|--max-filesize|--noproxy|--resolve|--request) shift 2 ;;
    --silent|--show-error) shift ;;
    *) shift ;;
  esac
done
: > "$headers"
printf 'HTTP/1.1 302 Found\r\nLocation: https://127.0.0.1/private\r\n\r\n' > "$headers"
[[ "$out" == "-" ]] || : > "$out"
EOF
chmod +x "$mock_bin/curl"
redirect_status=0
PATH="$mock_bin:$PATH" research_fetch_url "https://example.com/start" "$tmp_root/redirect-body" 64 || redirect_status=$?
if [[ "$redirect_status" -ne 0 && ! -e "$tmp_root/redirect-body" ]]; then
    test_pass
else
    test_fail "redirect target was fetched without a fresh network-boundary check"
fi

test_case "in-cap response is accepted when wc pads its byte count (BSD/macOS)"
cat > "$mock_bin/curl" <<'EOF'
#!/usr/bin/env bash
out="" headers=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --output) out="$2"; shift 2 ;;
    --dump-header) headers="$2"; shift 2 ;;
    --write-out|--proto|--proto-redir|--max-redirs|--connect-timeout|--max-time|--max-filesize|--noproxy|--resolve|--request) shift 2 ;;
    --silent|--show-error) shift ;;
    *) shift ;;
  esac
done
printf 'HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\n\r\n' > "$headers"
if [[ "$out" == "-" ]]; then
  printf '0123456789ABCDEF'
else
  printf '0123456789ABCDEF' > "$out"
fi
EOF
cat > "$mock_bin/wc" <<'EOF'
#!/usr/bin/env bash
count=$(/usr/bin/env -i PATH=/usr/bin:/bin wc "$@" | tr -d '[:space:]')
printf '%8s\n' "$count"
EOF
chmod +x "$mock_bin/curl" "$mock_bin/wc"
padded_status=0
PATH="$mock_bin:$PATH" research_fetch_url "https://example.com/ok" "$tmp_root/padded-body" 64 || padded_status=$?
rm -f "$mock_bin/wc"
if [[ "$padded_status" -eq 0 && "$(cat "$tmp_root/padded-body" 2>/dev/null)" == "0123456789ABCDEF" ]]; then
    test_pass
else
    test_fail "in-cap response rejected with status $padded_status when wc output is space-padded"
fi

test_case "verification publishes to the nonce-bearing run path"
WORKSPACE_DIR="$tmp_root/verify-workspace"
RESULTS_DIR="$tmp_root/verify-results"
mkdir -p "$RESULTS_DIR"
verify_run_id="flow-1700000006-fedcba9876543210fedcba9876543210"
OCTOPUS_RESEARCH_RUN_ID="$verify_run_id"
OCTOPUS_RESEARCH_RESUME=false
OCTOPUS_RESEARCH_FETCH_MAX=0
research_run_begin "1700000006" "verification topic" "quick"
verify_draft="$tmp_root/verification-draft.md"
printf '%s\n' '# Verified synthesis' 'No external claims.' > "$verify_draft"
verify_output=$(research_verify_run "$verify_run_id" "$verify_draft")
if [[ "$verify_output" == "$RESULTS_DIR/probe-synthesis-${verify_run_id}.md" ]] \
   && [[ -r "$verify_output" ]]; then
    test_pass
else
    test_fail "verification published outside the unique run path: $verify_output"
fi

for dispatch_mode in foreground background; do
    test_case "research-verify preserves a piped draft ($dispatch_mode)"
    if (
        fixture="$tmp_root/piped-draft-$dispatch_mode"
        WORKSPACE_DIR="$fixture/workspace"
        RESULTS_DIR="$fixture/results"
        OCTOPUS_RESEARCH_ROOT="$fixture/research"
        OCTOPUS_RESEARCH_RUN_ID=piped-draft
        OCTOPUS_RESEARCH_RESUME=false
        OCTOPUS_RESEARCH_FETCH=false
        mkdir -p "$RESULTS_DIR" || exit 1
        research_run_begin piped-draft 'Verify a piped draft' quick || exit 1
        export WORKSPACE_DIR RESULTS_DIR OCTOPUS_RESEARCH_ROOT OCTOPUS_RESEARCH_FETCH
        unset OCTOPUS_ACTIVE_PROBE_TASK_GROUP OCTOPUS_ORCHESTRATOR_PID
        if [[ "$dispatch_mode" == background ]]; then
            export OCTOPUS_ORCHESTRATOR_PID=$$
        fi
        output=$(printf '%s\n' '# Draft supplied through a pipe' |
            bash -euo pipefail -c '
                source "$1"
                research_dispatch_command research-verify piped-draft /dev/stdin
            ' bash "$PROJECT_ROOT/scripts/lib/research-evidence.sh") || exit 1
        [[ "$output" == "$RESULTS_DIR/probe-synthesis-piped-draft.md" ]] &&
            grep -qxF '# Draft supplied through a pipe' "$output" &&
            cmp -s "$output" "$RESEARCH_RUN_DIR/synthesis-draft.md"
    ); then test_pass; else test_fail "research-verify lost the piped draft"; fi
done

for saved_draft_case in same-file literal-dash destination-directory read-error empty-input replaced-after-save; do
    test_case "research-verify preserves the saved draft contract ($saved_draft_case)"
    if (
        fixture="$tmp_root/saved-draft-$saved_draft_case"
        WORKSPACE_DIR="$fixture/workspace"
        RESULTS_DIR="$fixture/results"
        mkdir -p "$RESULTS_DIR" || exit 1
        OCTOPUS_RESEARCH_RUN_ID=saved-draft
        research_run_begin 1700000007 'Verify a saved draft' quick || exit 1
        saved="$RESEARCH_RUN_DIR/synthesis-draft.md"
        final="$RESULTS_DIR/probe-synthesis-saved-draft.md"
        input="$fixture/input.md"
        printf '%s\n' '# Verified synthesis' > "$input" || exit 1
        case "$saved_draft_case" in
            same-file) command cp -- "$input" "$saved" || exit 1; input="$saved" ;;
            literal-dash) cd "$fixture" && mv -- "$input" ./- || exit 1; input=- ;;
            destination-directory) mkdir -- "$saved" || exit 1 ;;
            empty-input)
                research_dispatch_command research-verify saved-draft "$input" >/dev/null || exit 1
                cp -- "$input" "$fixture/expected.md" || exit 1
                cp -- "$RESEARCH_RUN_DIR/manifest.json" "$fixture/expected.json" || exit 1
                : > "$input" || exit 1
                ;;
            read-error)
                printf '%s\n' 'Previous draft' > "$saved" || exit 1
                cat() {
                    if [[ $# == 0 ]]; then
                        printf '%s\n' 'Partial draft'
                        return 73
                    fi
                    command cat "$@"
                }
                cp() {
                    if [[ "$1" == "$input" ]]; then
                        printf '%s\n' 'Partial draft' > "$2"
                        return 73
                    fi
                    command cp "$@"
                }
                ;;
            replaced-after-save)
                mv() {
                    command mv "$@" || return
                    if [[ "${*: -1}" == "$RESEARCH_RUN_DIR/" ]]; then
                        printf '%s\n' '# Later draft' 'Adoption reached 42%.' > "$saved"
                    fi
                }
                cp() {
                    command cp "$@" || return
                    if [[ "${*: -1}" == "$saved" ]]; then
                        printf '%s\n' '# Later draft' 'Adoption reached 42%.' > "$saved"
                    fi
                }
                ;;
        esac
        status=0
        output=$(research_dispatch_command research-verify saved-draft "$input" </dev/null) || status=$?
        case "$saved_draft_case" in
            literal-dash)
                [[ "$status" == 0 && "$output" == "$final" ]] &&
                    cmp -s -- ./- "$final" && cmp -s -- ./- "$saved"
                ;;
            same-file)
                [[ "$status" == 0 && "$output" == "$final" ]] && cmp -s -- "$saved" "$final"
                ;;
            destination-directory)
                [[ "$status" != 0 && ! -e "$final" && -z "$(ls -A "$saved")" ]]
                ;;
            empty-input)
                [[ "$status" != 0 && -z "$output" ]] &&
                    cmp -s "$fixture/expected.md" "$saved" &&
                    cmp -s "$fixture/expected.md" "$final" &&
                    cmp -s "$fixture/expected.json" "$RESEARCH_RUN_DIR/manifest.json" &&
                    ! compgen -G "$RESEARCH_RUN_DIR/.synthesis.*" >/dev/null
                ;;
            read-error)
                [[ "$status" != 0 && ! -e "$final" ]] && grep -qxF 'Previous draft' "$saved" &&
                    ! compgen -G "$RESEARCH_RUN_DIR/.synthesis.*" >/dev/null &&
                    ! compgen -G "$RESULTS_DIR/.synthesis.*" >/dev/null
                ;;
            replaced-after-save)
                [[ "$status" == 0 && "$output" == "$final" ]] && cmp -s -- "$input" "$final" &&
                    grep -qxF '# Later draft' "$saved"
                ;;
        esac
    ); then test_pass; else test_fail "research-verify did not preserve the saved draft"; fi
done

for publication_lock_backend in default perl; do
    test_case "research-resume cannot publish concurrently with verification ($publication_lock_backend lock)"
    if (
        fixture="$tmp_root/publication-overlap-$publication_lock_backend"
        WORKSPACE_DIR="$fixture/workspace"
        RESULTS_DIR="$fixture/results"
        mkdir -p "$RESULTS_DIR" || exit 1
        OCTOPUS_RESEARCH_RUN_ID=publication-overlap
        OCTOPUS_RESEARCH_RESUME=false
        research_run_begin 1700000006 'Verify a publication fixture' quick || exit 1
        saved="$RESEARCH_RUN_DIR/synthesis-draft.md"
        final="$RESULTS_DIR/probe-synthesis-publication-overlap.md"
        printf '%s\n' '# Original draft' > "$saved" || exit 1
        if [[ "$publication_lock_backend" == perl ]]; then
            command -v perl >/dev/null || exit 1
            command() {
                if [[ "${1:-}" == -v && "${2:-}" == flock ]]; then return 1; fi
                builtin command "$@"
            }
        fi
        mv() {
            if [[ "${*: -1}" == "$RESULTS_DIR/" ]]; then
                (
                    unset -f mv
                    research_dispatch_command research-resume publication-overlap
                ) > "$fixture/overlap.log" 2>&1 || overlap_status=$?
                printf '%s\n' "${overlap_status:-0}" > "$fixture/overlap.status" || return 1
            fi
            command mv "$@"
        }
        output=$(research_dispatch_command research-verify publication-overlap "$saved") || exit 1
        [[ "$output" == "$final" ]] && cmp -s "$saved" "$final" &&
            [[ -s "$fixture/overlap.status" && $(< "$fixture/overlap.status") != 0 ]] &&
            grep -Fq 'publication already in progress' "$fixture/overlap.log" &&
            [[ ! -e "$RESEARCH_RUN_DIR/.publication.lock" ]]
    ); then test_pass; else test_fail "overlapping research publication was not refused"; fi

done

test_case "research publication remains locked while a publishing child outlives its wrapper"
if (
    fixture="$tmp_root/publication-child"
    WORKSPACE_DIR="$fixture/workspace"
    RESULTS_DIR="$fixture/results"
    mkdir -p "$RESULTS_DIR" || exit 1
    OCTOPUS_RESEARCH_RUN_ID=publication-child
    OCTOPUS_RESEARCH_RESUME=false
    research_run_begin 1700000006 'Verify a publication fixture' quick || exit 1
    hold_publication() {
        local wrapper
        wrapper="${BASHPID:-$(exec /bin/sh -c 'printf "%s\n" "$PPID"')}"
        (
            for ((attempt=0; attempt<250; attempt++)); do
                [[ ! -f "$fixture/release" ]] || exit 0
                sleep 0.02
            done
        ) &
        printf '%s\n' "$wrapper" > "$fixture/ready"
        wait "$!"
    }
    (research_dispatch_publication hold_publication publication-child) &
    launcher=$!
    for ((attempt=0; attempt<100; attempt++)); do
        [[ ! -s "$fixture/ready" ]] || break
        sleep 0.02
    done
    read -r wrapper < "$fixture/ready" || exit 1
    [[ "$wrapper" =~ ^[1-9][0-9]*$ && "$wrapper" != "$$" ]] || exit 1
    if [[ -d "$RESEARCH_RUN_DIR/.publication.lock" ]]; then
        touch -t 200001010000 "$RESEARCH_RUN_DIR/.publication.lock" || exit 1
    fi
    kill -KILL "$wrapper" || exit 1
    wait "$launcher" 2>/dev/null || true
    status=0
    research_dispatch_publication true publication-child 2> "$fixture/overlap.log" || status=$?
    touch "$fixture/release" || exit 1
    [[ "$status" != 0 ]] && grep -Fq 'publication already in progress' "$fixture/overlap.log" || exit 1
    for ((attempt=0; attempt<100; attempt++)); do
        if research_dispatch_publication true publication-child 2>/dev/null; then exit 0; fi
        sleep 0.02
    done
    exit 1
); then test_pass; else test_fail "publication lock did not follow the surviving child"; fi

test_case "research-verify ignores stale PID metadata from an earlier publication"
if (
    fixture="$tmp_root/publication-abandoned"
    WORKSPACE_DIR="$fixture/workspace"
    RESULTS_DIR="$fixture/results"
    mkdir -p "$RESULTS_DIR" || exit 1
    OCTOPUS_RESEARCH_RUN_ID=publication-abandoned
    OCTOPUS_RESEARCH_RESUME=false
    research_run_begin 1700000006 'Verify a publication fixture' quick || exit 1
    draft="$fixture/draft.md"
    printf '%s\n' '# Draft for verification' > "$draft" || exit 1
    lock="$RESEARCH_RUN_DIR/.publication.lock"
    mkdir "$lock" || exit 1
    # A live but unrelated PID is indistinguishable from a recycled PID to
    # a contender that only checks whether the recorded number exists.
    printf '%s.1.1\n' "$$" > "$lock/owner" || exit 1
    touch -t 200001010000 "$lock" || exit 1
    output=$(research_dispatch_command research-verify publication-abandoned "$draft") || exit 1
    [[ "$output" == "$RESULTS_DIR/probe-synthesis-publication-abandoned.md" ]] &&
        cmp -s "$draft" "$output"
); then test_pass; else test_fail "unrelated PID prevented research publication"; fi

for research_command in research-resume research-verify; do
    for publication_case in directory missing-parent manifest-failure restore-previous restore-link restore-failure success no-python linked-directory changed-draft; do
        test_case "$research_command reports the actual publication result ($publication_case)"
        if (
            fixture="$tmp_root/publication-$research_command-$publication_case"
            WORKSPACE_DIR="$fixture/workspace"
            RESULTS_DIR="$fixture/results"
            mkdir -p "$RESULTS_DIR" || exit 1
            OCTOPUS_RESEARCH_RUN_ID=publication
            OCTOPUS_RESEARCH_RESUME=false
            OCTOPUS_RESEARCH_FETCH_MAX=0
            research_run_begin 1700000006 'Verify a publication fixture' quick || exit 1
            draft="$fixture/input.md"
            manifest="$RESEARCH_RUN_DIR/manifest.json"
            final="$RESULTS_DIR/probe-synthesis-publication.md"
            printf '%s\n' '# Verified synthesis' 'No external claims.' > "$draft" || exit 1
            args=(publication "$draft")
            if [[ "$research_command" == research-resume ]]; then
                cp "$draft" "$RESEARCH_RUN_DIR/synthesis-draft.md" || exit 1
                args=(publication)
            fi

            case "$publication_case" in
                directory) mkdir "$final" || exit 1 ;;
                missing-parent) rmdir "$RESULTS_DIR" || exit 1 ;;
                no-python)
                    printf '%s\n' 'Previous synthesis' > "$final" || exit 1
                    python3() { return 127; }
                    ;;
                linked-directory)
                    mkdir "$fixture/linked" || exit 1
                    ln -s "$fixture/linked" "$final" || exit 1
                    ;;
                changed-draft)
                    research_run_event() {
                        if [[ "$2" == verification.completed ]]; then
                            printf '%s\n' 'An unverified replacement.' > "$1/synthesis-draft.md"
                        fi
                    }
                    ;;
                manifest-failure|restore-previous|restore-link|restore-failure)
                    if [[ "$publication_case" != manifest-failure ]]; then
                        printf '%s\n' 'Previous synthesis' > "$fixture/previous.md" || exit 1
                        if [[ "$publication_case" == restore-link ]]; then
                            ln -s "$fixture/previous.md" "$final" || exit 1
                        else
                            cp "$fixture/previous.md" "$final" || exit 1
                        fi
                        previous_digest=$(research_sha256 "$final") || exit 1
                        research_run_update complete completed "synthesis=$final" "${final##*/}" "$previous_digest" || exit 1
                        research_run_update drafting running || exit 1
                    fi
                    mv() {
                        # Allow the earlier manifest updates and fail only at completion.
                        if [[ "${*: -1}" == "$manifest" ]] &&
                           jq -e '.stage == "complete"' "$RESEARCH_RUN_DIR/.manifest.$$" >/dev/null; then
                            return 73
                        fi
                        if [[ "$publication_case" == restore-failure && "${3:-}" == */previous/* ]]; then
                            return 74
                        fi
                        command mv "$@"
                    }
                    ;;
            esac

            status=0
            output=$(research_dispatch_command "$research_command" "${args[@]}") || status=$?
            case "$publication_case" in
                success|no-python|linked-directory|changed-draft)
                    [[ "$status" == 0 && "$output" == "$final" && ! -L "$final" ]] &&
                        cmp -s "$draft" "$final" &&
                        { [[ "$publication_case" != linked-directory ]] ||
                          [[ -z "$(ls -A "$fixture/linked")" ]]; } &&
                        { [[ "$publication_case" != changed-draft ]] ||
                          grep -qxF 'An unverified replacement.' "$RESEARCH_RUN_DIR/synthesis-draft.md"; } &&
                        ! compgen -G "$RESULTS_DIR/.synthesis.*" >/dev/null &&
                        jq -e '.stage == "complete" and .status == "completed"' "$manifest" >/dev/null
                    ;;
                manifest-failure)
                    [[ "$status" != 0 && -z "$output" && ! -e "$final" ]] &&
                        ! compgen -G "$RESULTS_DIR/.synthesis.*" >/dev/null &&
                        jq -e '.status == "running" and .synthesis_sha256 == null' "$manifest" >/dev/null
                    ;;
                restore-previous|restore-link|restore-failure)
                    [[ "$status" != 0 && -z "$output" ]] &&
                        jq -e --arg sha "$previous_digest" '.synthesis_sha256 == $sha' "$manifest" >/dev/null || exit 1
                    if [[ "$publication_case" == restore-failure ]]; then
                        backups=("$RESULTS_DIR"/.synthesis.*/previous/"${final##*/}")
                        [[ ${#backups[@]} == 1 ]] && cmp -s "$fixture/previous.md" "${backups[0]}"
                    else
                        cmp -s "$fixture/previous.md" "$final" &&
                            { [[ "$publication_case" != restore-link ]] || [[ -L "$final" ]]; } &&
                            ! compgen -G "$RESULTS_DIR/.synthesis.*" >/dev/null || exit 1
                        unset -f mv
                        if [[ "$research_command" == research-resume ]]; then
                            cp "$draft" "$RESEARCH_RUN_DIR/synthesis-draft.md" || exit 1
                        fi
                        output=$(research_dispatch_command "$research_command" "${args[@]}") &&
                            [[ "$output" == "$final" && ! -L "$final" ]] &&
                            cmp -s "$draft" "$final" &&
                            jq -e --arg sha "$(research_sha256 "$final")" \
                                '.status == "completed" and .synthesis_sha256 == $sha' "$manifest" >/dev/null
                    fi
                    ;;
                *)
                    [[ "$status" != 0 && -z "$output" ]] &&
                        jq -e '.stage != "complete" and .status == "running"' "$manifest" >/dev/null &&
                        { [[ "$research_command:$publication_case" != research-verify:missing-parent ]] ||
                          cmp -s "$draft" "$RESEARCH_RUN_DIR/synthesis-draft.md"; } &&
                        { [[ "$publication_case" != directory ]] ||
                          [[ -d "$final" && -z "$(ls -A "$final")" ]]; }
                    ;;
            esac
        ) > "$tmp_root/publication.log" 2>&1; then
            test_pass
        else
            cat "$tmp_root/publication.log"
            test_fail "Research reported completion without publishing the exact result and run state"
        fi
    done
done

for research_command in research-resume research-verify; do
    for evidence_name in claims.jsonl verification.json; do
        test_case "$research_command requires writable verification evidence ($evidence_name)"
        if (
            fixture="$tmp_root/evidence-write-$research_command-$evidence_name"
            WORKSPACE_DIR="$fixture/workspace"
            RESULTS_DIR="$fixture/results"
            mkdir -p "$RESULTS_DIR" || exit 1
            OCTOPUS_RESEARCH_RUN_ID=evidence-write
            OCTOPUS_RESEARCH_RESUME=false
            OCTOPUS_RESEARCH_FETCH_MAX=0
            research_run_begin 1700000006 'Verify a publication fixture' quick || exit 1
            draft="$fixture/input.md"
            saved_draft="$RESEARCH_RUN_DIR/synthesis-draft.md"
            evidence="$RESEARCH_RUN_DIR/$evidence_name"
            final="$RESULTS_DIR/probe-synthesis-evidence-write.md"
            printf '%s\n' '# Verified synthesis' 'No external claims.' > "$draft" || exit 1
            args=(evidence-write "$draft")
            if [[ "$research_command" == research-resume ]]; then
                cp "$draft" "$saved_draft" || exit 1
                args=(evidence-write)
            fi
            mkdir "$evidence" || exit 1

            status=0
            output=$(research_dispatch_command "$research_command" "${args[@]}") || status=$?
            [[ "$status" != 0 && -z "$output" && ! -e "$final" ]] || exit 1
            cmp -s "$draft" "$saved_draft" || exit 1
            jq -e '.status != "completed"' "$RESEARCH_RUN_DIR/manifest.json" >/dev/null || exit 1

            rmdir "$evidence" || exit 1
            output=$(research_dispatch_command "$research_command" "${args[@]}") || exit 1
            [[ "$output" == "$final" && -f "$evidence" ]] && cmp -s "$draft" "$final" &&
                jq -e '.status == "passed"' "$RESEARCH_RUN_DIR/verification.json" >/dev/null &&
                jq -e '.status == "completed"' "$RESEARCH_RUN_DIR/manifest.json" >/dev/null
        ) > "$tmp_root/evidence-write.log" 2>&1; then
            test_pass
        else
            cat "$tmp_root/evidence-write.log"
            test_fail "Research accepted missing verification evidence or did not recover on retry"
        fi
    done
done

for retained_snapshot in unchanged replaced missing; do
    test_case "research-resume checks its saved draft's source ledger ($retained_snapshot snapshot)"
    if (
        log() { :; }
        fixture="$tmp_root/resume-ledger-$retained_snapshot"
        WORKSPACE_DIR="$fixture/workspace"
        RESULTS_DIR="$fixture/results"
        mkdir -p "$RESULTS_DIR" || exit 1
        OCTOPUS_RESEARCH_RUN_ID=resume-ledger
        OCTOPUS_RESEARCH_RESUME=false
        OCTOPUS_RESEARCH_FETCH=true
        OCTOPUS_RESEARCH_FETCH_MAX=1
        research_run_begin 1700000001 'Resume a previously drafted synthesis' standard || exit 1
        printf '%s\n' 'See https://example.com/evidence' > "$RESULTS_DIR/codex-probe-1700000001-0.md"
        research_fetch_url() { printf '%s\n' 'Adoption reached 41%.' > "$2"; }
        research_collect_sources 1700000001 || exit 1
        snapshot="$RESEARCH_RUN_DIR/snapshots/S001.body"
        [[ -s "$snapshot" ]] || exit 1
        draft="$RESEARCH_RUN_DIR/synthesis-draft.md"
        printf '%s\n' 'The sources discuss adoption [source:S001].' > "$draft" || exit 1
        research_run_update drafting running || exit 1
        final="$RESULTS_DIR/probe-synthesis-resume-ledger.md"
        cp "$RESEARCH_RUN_DIR/manifest.json" "$fixture/before.json" || exit 1
        case "$retained_snapshot" in
            replaced) printf '%s\n' 'Other evidence.' > "$snapshot" || exit 1 ;;
            missing) rm "$snapshot" || exit 1 ;;
        esac
        status=0
        output=$(research_dispatch_command research-resume resume-ledger) || status=$?
        if [[ "$retained_snapshot" == unchanged ]]; then
            [[ "$status" == 0 && "$output" == "$final" ]] && cmp -s "$draft" "$final"
        else
            [[ "$status" == 1 && -z "$output" && ! -e "$final" && -s "$draft" ]] &&
                cmp -s "$RESEARCH_RUN_DIR/manifest.json" "$fixture/before.json"
        fi
    ) > "$tmp_root/resume-ledger.log" 2>&1; then
        test_pass
    else
        cat "$tmp_root/resume-ledger.log"
        test_fail "resume published with inconsistent evidence or rejected an intact snapshot"
    fi
done

test_case "completed recovery requires the published path and the verified bytes"
if (
    log() { printf '%s\n' "$2" >&2; }
    fixture="$tmp_root/completion-identity"
    WORKSPACE_DIR="$fixture/workspace"
    RESULTS_DIR="$fixture/results\\historical"
    command() {
        if [[ "$*" == '-v shasum' ]]; then return 1; fi
        builtin command "$@"
    }
    mkdir -p "$RESULTS_DIR" || exit 1
    OCTOPUS_RESEARCH_RUN_ID=1700000002
    OCTOPUS_RESEARCH_RESUME=false
    research_run_begin 1700000001 'Bind verified publication' quick || exit 1
    draft="$fixture/draft.md"
    native="$RESULTS_DIR/probe-synthesis-1700000001.md"
    unrelated="$RESULTS_DIR/probe-synthesis-1700000002.md"
    printf '%s\n' '# Verified synthesis' > "$draft" || exit 1
    printf '%s\n' '# Unrelated synthesis' > "$unrelated" || exit 1
    research_synthesis_publish "$draft" "$native" || exit 1
    recovery=$(research_synthesis_already_complete 1700000001 2>&1) || exit 1
    if [[ "$recovery" != *"$native"* || "$recovery" == *"$unrelated"* ]]; then
        printf '%s\n' "$recovery" >&2
        exit 1
    fi
    printf '%s\n' '# Edited after verification' > "$native" || exit 1
    if research_synthesis_already_complete 1700000001; then exit 1; fi
    cp "$draft" "$native" || exit 1
    research_run_update verification_failed blocked 'New attempt failed' || exit 1
    if research_synthesis_already_complete 1700000001; then exit 1; fi
    research_synthesis_already_complete 1700000001 true || exit 1
    # Simulate a pre-upgrade manifest while retaining the real completion event.
    manifest="$RESEARCH_RUN_DIR/manifest.json"
    jq 'del(.synthesis_name,.synthesis_sha256,.synthesis_path_hex) | .status="completed" | .stage="complete"' "$manifest" > "$fixture/legacy.json" || exit 1
    mv "$fixture/legacy.json" "$manifest" || exit 1
    cp "$draft" "$RESEARCH_RUN_DIR/synthesis-draft.md" || exit 1
    research_synthesis_already_complete 1700000001 || exit 1
    printf '%s\n' '# Later synthesis' > "$native" || exit 1
    if research_synthesis_already_complete 1700000001; then exit 1; fi
    rm -- "$native" || exit 1
    ! research_synthesis_already_complete 1700000001
) > "$tmp_root/completion-identity.log" 2>&1; then
    test_pass
else
    cat "$tmp_root/completion-identity.log"
    test_fail "recovery accepted a different or missing publication"
fi

for completion_format in recorded legacy digest-only later-session rejected-replacement; do
    test_case "research-resume reuses a verified $completion_format publication"
    if (
        log() { printf '%s\n' "$2" >&2; }
        fixture="$tmp_root/resume-$completion_format"
        WORKSPACE_DIR="$fixture/workspace"
        RESULTS_DIR="$fixture/provider results"
        mkdir -p "$RESULTS_DIR" || exit 1
        OCTOPUS_RESEARCH_RUN_ID=1700000002
        OCTOPUS_RESEARCH_RESUME=false
        research_run_begin 1700000001 'Resume the verified publication' quick || exit 1
        RESULTS_DIR="$fixture/original results"$'\n"\\session'
        mkdir -p "$RESULTS_DIR" || exit 1
        saved="$RESEARCH_RUN_DIR/synthesis-draft.md"
        manifest="$RESEARCH_RUN_DIR/manifest.json"
        verified="$RESULTS_DIR/probe-synthesis-1700000001.md"
        unrelated="$RESULTS_DIR/probe-synthesis-1700000002.md"
        if [[ "$completion_format" == legacy ]]; then
            verified="$RESULTS_DIR/probe-synthesis-1700000002.md"
            unrelated="$RESULTS_DIR/probe-synthesis-1700000001.md"
        fi
        printf '%s\n' '# Verified synthesis' > "$saved" || exit 1
        printf '%s\n' '# Unrelated synthesis' > "$unrelated" || exit 1
        research_synthesis_publish "$saved" "$verified" || exit 1
        if [[ "$completion_format" == legacy ]]; then
            jq 'del(.synthesis_name, .synthesis_sha256, .synthesis_path_hex)' "$manifest" > "$fixture/legacy.json" || exit 1
            mv "$fixture/legacy.json" "$manifest" || exit 1
        elif [[ "$completion_format" == digest-only ]]; then
            jq 'del(.synthesis_path_hex)' "$manifest" > "$fixture/legacy.json" || exit 1
            mv "$fixture/legacy.json" "$manifest" || exit 1
        elif [[ "$completion_format" == rejected-replacement ]]; then
            rejected="$fixture/rejected.md"
            printf '%s\n' '# Rejected replacement' '- The cost was 27 dollars.' > "$rejected" || exit 1
            if research_dispatch_command research-verify "$OCTOPUS_RESEARCH_RUN_ID" "$rejected"; then
                exit 1
            fi
            jq -e '.stage == "verification_failed" and .status == "blocked"' "$manifest" >/dev/null || exit 1
            cmp -s "$rejected" "$saved" || exit 1
        else
            printf '%s\n' '# New, unpublished draft' > "$saved" || exit 1
        fi
        if [[ "$completion_format" == later-session || "$completion_format" == rejected-replacement ]]; then
            RESULTS_DIR="$fixture/later results"
            mkdir -p "$RESULTS_DIR" || exit 1
            if [[ "$completion_format" == later-session ]]; then
                # Even an exact copy in the new session is not the recorded publication.
                cp "$verified" "$RESULTS_DIR/${verified##*/}" || exit 1
            fi
        fi
        cp "$manifest" "$fixture/before.json" || exit 1
        output=$(research_dispatch_command research-resume "$OCTOPUS_RESEARCH_RUN_ID") || exit 1
        [[ "$output" == "$verified" ]] &&
            grep -Fxq '# Verified synthesis' "$verified" &&
            grep -Fxq '# Unrelated synthesis' "$unrelated" &&
            cmp -s "$manifest" "$fixture/before.json" || exit 1
        if [[ "$completion_format" == rejected-replacement ]]; then
            cmp -s "$rejected" "$saved" || exit 1
            printf '%s\n' '# Unverified edit' > "$verified" || exit 1
            if research_dispatch_command research-resume "$OCTOPUS_RESEARCH_RUN_ID"; then exit 1; fi
            [[ ! -e "$RESULTS_DIR/probe-synthesis-$OCTOPUS_RESEARCH_RUN_ID.md" ]] || exit 1
        fi
    ) > "$tmp_root/completed-resume.log" 2>&1; then
        test_pass
    else
        cat "$tmp_root/completed-resume.log"
        test_fail "resume published a different path or changed completed run state"
    fi
done

test_case "a named Discover resume returns the verified run-ID artifact without provider dispatch"
if (
    source "$PROJECT_ROOT/scripts/lib/workflows.sh"
    log() { :; }
    octopus_phase_banner() { :; }
    preflight_check() { return 73; }
    fixture="$tmp_root/named-discover-result"
    WORKSPACE_DIR="$fixture/workspace"
    RESULTS_DIR="$fixture/results with spaces"
    mkdir -p "$RESULTS_DIR" || exit 1
    OCTOPUS_RESEARCH_RUN_ID=named-discover
    OCTOPUS_RESEARCH_RESUME=false
    OCTOPUS_RESEARCH_EVIDENCE=true
    DRY_RUN=false
    MAGENTA=""
    research_run_begin 1700000001 'Resume the saved Discover run' quick || exit 1
    draft="$fixture/draft.md"
    verified="$RESULTS_DIR/probe-synthesis-named-discover.md"
    unrelated="$RESULTS_DIR/probe-synthesis-1700000001.md"
    printf '%s\n' '# Verified synthesis' > "$draft" || exit 1
    research_synthesis_publish "$draft" "$verified" || exit 1
    printf '%s\n' '# Unrelated synthesis' > "$unrelated" || exit 1
    touch -t 209912310000 "$unrelated" || exit 1
    OCTOPUS_RESEARCH_RESUME=true
    selected=""
    probe_discover 'Resume Discover' selected || exit 1
    [[ "$selected" == "$verified" ]] && cmp -s "$draft" "$selected" || exit 1
    rejected="$fixture/rejected.md"
    printf '%s\n' '# Rejected replacement' '- The cost was 27 dollars.' > "$rejected" || exit 1
    if research_dispatch_command research-verify "$OCTOPUS_RESEARCH_RUN_ID" "$rejected"; then exit 1; fi
    selected=""
    probe_discover 'Resume Discover after rejection' selected || exit 1
    [[ "$selected" == "$verified" ]] && cmp -s "$draft" "$selected"
) > "$tmp_root/named-discover-result.log" 2>&1; then
    test_pass
else
    cat "$tmp_root/named-discover-result.log"
    test_fail "Discover failed to return its verified named result"
fi

test_case "source extraction drops JSON-escaped whitespace from URLs"
WORKSPACE_DIR="$tmp_root/escaped-workspace"
RESULTS_DIR="$tmp_root/escaped-results"
mkdir -p "$RESULTS_DIR"
unset RESEARCH_RUN_DIR RESEARCH_RUN_ID RESEARCH_TASK_GROUP RESEARCH_PROMPT RESEARCH_INTENSITY RESEARCH_PROVIDER_RESULTS_DIR
OCTOPUS_RESEARCH_RUN_ID="escaped-urls"
OCTOPUS_RESEARCH_RESUME=false
OCTOPUS_RESEARCH_FETCH_MAX=0
research_run_begin "1700000007" "escaped URL topic" "standard"
cat > "$RESULTS_DIR/codex-probe-1700000007-0.md" <<'EOF'
## Output
{"message":"alert\nRunbook: https://example.com/runbook.md#error-tracking\n","next":"https://example.org/page\tTabbed"}
{"escaped":"https://example.net/doc\\nNext","quoted":"https://example.net/quoted\""}
Runbook: https://example.com/runbook.md#error-tracking
## Status: SUCCESS
EOF
research_collect_sources "1700000007"
escaped_urls=$(jq -r '.url, .canonical_url' "$RESEARCH_RUN_DIR/sources.jsonl")
escaped_canonical=$(jq -r '.canonical_url' "$RESEARCH_RUN_DIR/sources.jsonl" | sort | tr '\n' ' ')
if [[ "$escaped_urls" != *'\'* ]] \
   && [[ "$escaped_canonical" == "https://example.com/runbook.md https://example.net/doc https://example.net/quoted https://example.org/page " ]]; then
    test_pass
else
    test_fail "escaped whitespace leaked into extracted URLs: $(tr '\n' ' ' <<< "$escaped_urls")"
fi

test_case "workspace file:line citations verify as local evidence"
local_root="$tmp_root/local-project"
elsewhere_root="$tmp_root/elsewhere-project"
mkdir -p "$local_root/src" "$elsewhere_root/src"
printf '%s\n' \
    'import { log } from "./log.js";' \
    'export function handle(err) {' \
    '  log.error("unhandled error", { err });' \
    '  return { status: 500 };' \
    '}' > "$local_root/src/handler.ts"
WORKSPACE_DIR="$tmp_root/local-workspace"
RESULTS_DIR="$tmp_root/local-results"
mkdir -p "$RESULTS_DIR"
unset RESEARCH_RUN_DIR RESEARCH_RUN_ID RESEARCH_TASK_GROUP RESEARCH_PROMPT RESEARCH_INTENSITY RESEARCH_PROVIDER_RESULTS_DIR RESEARCH_PROJECT_ROOT
OCTOPUS_RESEARCH_RUN_ID="local-citations"
OCTOPUS_RESEARCH_RESUME=false
# shellcheck disable=SC2034
OCTOPUS_RESEARCH_FETCH_MAX=0
PROJECT_ROOT="$local_root" research_run_begin "1700000008" "Audit the handler" "standard"
unset RESEARCH_RUN_DIR RESEARCH_RUN_ID RESEARCH_TASK_GROUP RESEARCH_PROMPT RESEARCH_INTENSITY RESEARCH_PROVIDER_RESULTS_DIR RESEARCH_PROJECT_ROOT
OCTOPUS_RESEARCH_RESUME=true
PROJECT_ROOT="$elsewhere_root" research_run_begin "1700000008" "" "standard"
OCTOPUS_RESEARCH_RESUME=false
local_draft="$RESEARCH_RUN_DIR/local-pass.md"
{
    printf '%s\n' '# Findings'
    printf '%s\n' '- Unexpected errors return 500 (`src/handler.ts:4`).'
    printf '%s\n' '- The handler logs "unhandled error" with the error attached (src/handler.ts:2-4).'
    printf -- '- The same handler, cited by absolute path, returns 500 (`%s/src/handler.ts:4`).\n' "$local_root"
} > "$local_draft"
local_status=0
(cd "$elsewhere_root" && research_verify_synthesis "$local_draft") || local_status=$?
if [[ "$local_status" -eq 0 ]] \
   && jq -e '.status == "passed" and .failures == 0 and .claims_checked == 3' \
        "$RESEARCH_RUN_DIR/verification.json" >/dev/null \
   && jq -se '.[0].local_citations == ["src/handler.ts:4"]
              and .[0].independence_groups == ["local:src/handler.ts"]
              and .[1].local_citations == ["src/handler.ts:2-4"]
              and .[2].local_citations == ["src/handler.ts:4"]' \
        "$RESEARCH_RUN_DIR/claims.jsonl" >/dev/null; then
    test_pass
else
    test_fail "resolvable workspace citations were rejected: $(jq -c '.checks' "$RESEARCH_RUN_DIR/verification.json" 2>/dev/null)"
fi

test_case "workspace citations fail closed outside the root, past EOF, or on mismatched numbers"
printf '%s\n' 'outside the workspace' > "$tmp_root/outside.ts"
ln -sf "../../outside.ts" "$local_root/src/escape.ts"
local_bad_draft="$RESEARCH_RUN_DIR/local-fail.md"
{
    printf '%s\n' '- Unexpected errors return 503 (`src/handler.ts:4`).'
    printf '%s\n' '- A line past the end of the file (`src/handler.ts:40`).'
    printf '%s\n' '- A relative path that leaves the workspace (`../outside.ts:1`).'
    printf '%s\n' '- A symlink that leaves the workspace (`src/escape.ts:1`).'
    printf '%s\n' '- A file that does not exist (`src/missing.ts:1`).'
    printf -- '- An absolute path outside the workspace (`%s/outside.ts:1`).\n' "$tmp_root"
    printf '%s\n' '- A basename that is not a workspace path (`handler.ts:4`).'
} > "$local_bad_draft"
local_bad_status=0
research_verify_synthesis "$local_bad_draft" || local_bad_status=$?
local_bad_kinds=$(jq -r '.checks[] | "\(.line):\(.kind)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$local_bad_status" -ne 0 ]] \
   && [[ "$local_bad_kinds" == "1:number_mismatch 2:unresolved_local_citation 3:unresolved_local_citation 4:unresolved_local_citation 5:unresolved_local_citation 6:unresolved_local_citation 7:unresolved_local_citation " ]]; then
    test_pass
else
    test_fail "unresolvable workspace citations were accepted: $local_bad_kinds"
fi

test_case "emphasized ordered-list markers are not checked as cited numbers"
marker_draft="$RESEARCH_RUN_DIR/local-markers.md"
{
    printf '%s\n' '**4. Unexpected errors return 500** (`src/handler.ts:4`).'
    printf '%s\n' '__2. Unexpected errors return 500__ (`src/handler.ts:4`).'
    printf '%s\n' '- **3.** Unexpected errors return 500 (`src/handler.ts:4`).'
    printf '%s\n' '- Unexpected errors return **503** (`src/handler.ts:4`).'
} > "$marker_draft"
marker_status=0
research_verify_synthesis "$marker_draft" || marker_status=$?
marker_kinds=$(jq -r '.checks[] | "\(.line):\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$marker_status" -ne 0 && "$marker_kinds" == "4:number_mismatch:503 " ]]; then
    test_pass
else
    test_fail "emphasized list markers were checked as numbers, or an emphasized value escaped: $marker_kinds"
fi

test_case "an emphasized decimal remains a complete numeric claim"
printf 'Availability is 5%%.\n' > "$local_root/src/availability.txt"
printf '%s\n' '**503.5%** availability (`src/availability.txt:1`).' > "$marker_draft"
marker_status=0
research_verify_synthesis "$marker_draft" || marker_status=$?
if [[ "$marker_status" -ne 0 ]] \
   && jq -e '.checks | any(.kind == "number_mismatch" and .detail == "503.5%")' \
       "$RESEARCH_RUN_DIR/verification.json" >/dev/null; then
    test_pass
else
    test_fail "an emphasized decimal escaped evidence verification"
fi

test_case "workspace citations to files over the size cap fail closed"
big_line='  return { status: 500 };'
{ printf '%s\n' "$big_line"; head -c 400 /dev/zero | tr '\0' 'x'; printf '\n'; } > "$local_root/src/big.ts"
printf '%s\n' "$big_line" > "$local_root/src/small.ts"
cap_draft="$RESEARCH_RUN_DIR/local-cap.md"
{
    printf '%s\n' '- The oversized file returns 500 (`src/big.ts:1`).'
    printf '%s\n' '- The small file returns 500 (`src/small.ts:1`).'
} > "$cap_draft"
cap_status=0
OCTOPUS_RESEARCH_MAX_RESPONSE_BYTES=256 research_verify_synthesis "$cap_draft" || cap_status=$?
cap_kinds=$(jq -r '.checks[] | "\(.line):\(.kind)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$cap_status" -ne 0 ]] && [[ "$cap_kinds" == "1:unresolved_local_citation " ]]; then
    test_pass
else
    test_fail "size cap not enforced: status=$cap_status checks=[$cap_kinds]"
fi

test_case "each cited workspace file is normalized once per verification"
cache_draft="$RESEARCH_RUN_DIR/local-cache.md"
printf '%s\n' \
    '- The handler logs "unhandled error" and returns "status: 500" (`src/handler.ts:2-4`).' \
    '- The handler returns "status: 500" (`src/handler.ts:4`).' > "$cache_draft"
normalization_calls="$RESEARCH_RUN_DIR/normalization-calls"
: > "$normalization_calls"
cache_status=0
(
    original_normalizer=$(declare -f research_normalize_local_file)
    eval "${original_normalizer/research_normalize_local_file/research_normalize_local_file_original}"
    research_normalize_local_file() {
        printf 'called\n' >> "$normalization_calls"
        research_normalize_local_file_original "$1"
    }
    research_verify_synthesis "$cache_draft"
) || cache_status=$?
call_count=$(wc -l < "$normalization_calls" | tr -d '[:space:]')
if [[ "$cache_status" -eq 0 && "$call_count" -eq 1 ]]; then
    test_pass
else
    test_fail "workspace file normalized $call_count times; verification status=$cache_status"
fi

test_case "workspace cache budget fails verification and cleans normalized files"
printf 'alpha evidence %0170d\n' 0 > "$local_root/src/cache-a.ts"
printf 'beta evidence %0170d\n' 0 > "$local_root/src/cache-b.ts"
budget_draft="$RESEARCH_RUN_DIR/local-budget.md"
printf '%s\n' \
    '- The first file has "alpha evidence" (`src/cache-a.ts:1`).' \
    '- The second file has "beta evidence" (`src/cache-b.ts:1`).' > "$budget_draft"
budget_status=0
OCTOPUS_RESEARCH_MAX_LOCAL_CACHE_BYTES=256 research_verify_synthesis "$budget_draft" || budget_status=$?
budget_kind=$(jq -r '.checks[].kind' "$RESEARCH_RUN_DIR/verification.json")
if [[ "$budget_status" -ne 0 && "$budget_kind" == "local_cache_limit" ]] \
   && ! ls "$RESEARCH_RUN_DIR"/.normalized-local.* >/dev/null 2>&1; then
    test_pass
else
    test_fail "cache budget did not fail cleanly: status=$budget_status checks=[$budget_kind]"
fi

test_case "zero-padded cache budget is read as decimal"
padded_status=0
OCTOPUS_RESEARCH_MAX_LOCAL_CACHE_BYTES=000512 research_verify_synthesis "$budget_draft" || padded_status=$?
if [[ "$padded_status" -eq 0 ]] \
   && jq -e '.status == "passed"' "$RESEARCH_RUN_DIR/verification.json" >/dev/null; then
    test_pass
else
    test_fail "zero-padded 512-byte cache budget rejected two in-budget files"
fi

test_case "local response cap handles padded and overlong values without arithmetic errors"
cap_error="$RESEARCH_RUN_DIR/local-cap-error.log"
physical_local_root=$(cd "$local_root" && pwd -P)
local_cap_status=0
OCTOPUS_RESEARCH_MAX_RESPONSE_BYTES=999999999999999999999 \
    research_resolve_local_citation "$physical_local_root" 'src/small.ts:1' \
    >/dev/null 2> "$cap_error" || local_cap_status=$?
padded_local_status=0
OCTOPUS_RESEARCH_MAX_RESPONSE_BYTES=000256 \
    research_resolve_local_citation "$physical_local_root" 'src/small.ts:1' \
    >/dev/null 2>> "$cap_error" || padded_local_status=$?
if [[ "$local_cap_status" -eq 0 && "$padded_local_status" -eq 0 && ! -s "$cap_error" ]]; then
    test_pass
else
    test_fail "overlong response cap caused a local citation error"
fi

test_case "normalization failure removes earlier cache files"
normalization_status=0
(
    original_normalizer=$(declare -f research_normalize_local_file)
    eval "${original_normalizer/research_normalize_local_file/research_normalize_local_file_original}"
    research_normalize_local_file() {
        [[ "$1" == */cache-b.ts ]] && return 1
        research_normalize_local_file_original "$1"
    }
    research_verify_synthesis "$budget_draft"
) || normalization_status=$?
normalization_kind=$(jq -r '.checks[].kind' "$RESEARCH_RUN_DIR/verification.json")
if [[ "$normalization_status" -ne 0 && "$normalization_kind" == "local_cache_error" ]] \
   && ! ls "$RESEARCH_RUN_DIR"/.normalized-local.* >/dev/null 2>&1; then
    test_pass
else
    test_fail "normalization failure left cache files: status=$normalization_status checks=[$normalization_kind]"
fi

test_case "digits inside identifiers and git SHAs are not extracted as numbers"
identifier_numbers=""
while IFS= read -r identifier_line; do
    identifier_numbers="${identifier_numbers}$(research_extract_numbers "$identifier_line")"
done <<'EOF'
| **T-1 (ALR-R1, R2; DoD-1)** | | | |
- **The groundwork is on `main` at `89a941fda`.** That covers:
  - p50/p95 latency pages;
- Both `a6538e52e` pins contain `d34478150`; PLAT-1181, #1728 and DoD-2 track them.
- abc123-456-789 is an identifier.
- ALR-R4(c) and §4.2-4.3 cover the k8s c3po_fleet monitors in us-east-1 on claude-opus-5-5 (v11.9.6).
EOF
claim_numbers=$(research_extract_numbers \
    '1. Pages fire after 15m or 30s on 5xx, 5 s apart, on 10-13 routes, 20m-45m and 7s-9s windows, 42% and 3.5 per 1,024 at 2026-09-28 across 1234567 rows.' \
    | LC_ALL=C sort | tr '\n' ' ')
if [[ -z "$identifier_numbers" \
      && "$claim_numbers" == "09 1,024 10 1234567 13 15 20 2026 28 3.5 30 42% 45 5 7 9 " ]]; then
    test_pass
else
    test_fail "identifiers leaked [$identifier_numbers] or claims were lost [$claim_numbers]"
fi

test_case "identifier-only lines need no citation while numbers beside identifiers still do"
identifier_draft="$RESEARCH_RUN_DIR/local-identifiers.md"
{
    printf '%s\n' '| **T-1 (ALR-R1, R2; DoD-1)** | | | |'
    printf '%s\n' '- **The groundwork is on `main` at `89a941fda`.** That covers:'
    printf '%s\n' '  - p50/p95 latency pages;'
    printf '%s\n' '- PLAT-1181 tracks #1728 and DoD-2.'
    printf '%s\n' '- Commit `d34478150` makes unexpected errors return 500 (`src/handler.ts:4`).'
    printf '%s\n' '- T-5 pages after 15m on 5xx.'
    printf '%s\n' '- DoD-3 leaves 16 routes without a probe.'
    printf '%s\n' '- Commit `0e03ef56a` makes unexpected errors return 503 (`src/handler.ts:4`).'
    printf '%s\n' '- Unexpected errors return 500 after a 500ms-900ms backoff (`src/handler.ts:4`).'
} > "$identifier_draft"
identifier_status=0
research_verify_synthesis "$identifier_draft" || identifier_status=$?
identifier_kinds=$(jq -r '.checks[] | "\(.line):\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" \
    | sed -E 's/^([0-9]+:missing_citation):.*/\1/' | tr '\n' ' ')
if [[ "$identifier_status" -ne 0 \
      && "$identifier_kinds" == "6:missing_citation 7:missing_citation 8:number_mismatch:503 9:number_mismatch:900 " ]]; then
    test_pass
else
    test_fail "identifier digits were checked as claims, or real numbers escaped: $identifier_kinds"
fi

test_case "references to the synthesis's own numbered points are not extracted as numbers"
ordinal_numbers=""
while IFS= read -r ordinal_line; do
    ordinal_numbers="${ordinal_numbers}$(research_extract_numbers "$ordinal_line")"
done <<'EOF'
| Eligibility checks | Partial | Workspace evidence | See point 2. |
| The probe said eligibility uses the caller. | Corrected in point 2: entitlement uses the owner. |
- See points 2 and 3, items 4, 5 or 6, and Item 7.
EOF
ordinal_claims=$(research_extract_numbers \
    'Point 2 retries twice; see point 2 above; section 3 and points 4 and 5 MiB; at one point 40% and 16 MiB; 2 retries; 3 points.' \
    | LC_ALL=C sort | tr '\n' ' ')
point_quantity=$(research_extract_numbers 'Point 2 retries twice.')
standalone_quantity=$(research_extract_numbers '2 retries.')
if [[ -z "$ordinal_numbers" && "$ordinal_claims" == "16 2 3 40% 5 " \
      && "$point_quantity" == 2 && "$standalone_quantity" == 2 ]]; then
    test_pass
else
    test_fail "ordinal references leaked [$ordinal_numbers] or claims were lost [$ordinal_claims]"
fi

test_case "numeric ranges beside point labels retain both endpoints"
range_claims=$(research_extract_numbers 'points 2 and 5-10 MiB' | LC_ALL=C sort | tr '\n' ' ')
if [[ "$range_claims" == "10 5 " ]]; then test_pass; else test_fail "range endpoint was lost: $range_claims"; fi

for fraction_text in 'Items: 5/10 passed.' '- Items: **5**/**10** passed.' 'Items: 5 / 10 passed.'; do
    test_case "a fraction after a standalone label keeps its numerator: $fraction_text"
    fraction_claims=$(research_extract_numbers "$fraction_text" | LC_ALL=C sort | tr '\n' ' ')
    if [[ "$fraction_claims" == "10 5 " ]]; then test_pass; else test_fail "fraction numerator was lost: $fraction_claims"; fi
done

test_case "colon-separated reference labels do not create factual quantities"
colon_refs=$(research_extract_numbers 'See points: 2 and 3; items:4,5.' | tr '\n' ' ')
if [[ -z "$colon_refs" ]]; then test_pass; else test_fail "colon references became claims: $colon_refs"; fi

test_case "colon scores and item counts remain numeric claims"
colon_quantities=$(research_extract_numbers 'The mean score in points: 50; the number of items: 60.' | LC_ALL=C sort | tr '\n' ' ')
if [[ "$colon_quantities" == "50 60 " ]]; then test_pass; else test_fail "colon quantities were lost: $colon_quantities"; fi

test_case "Unicode numeric ranges beside point labels retain both endpoints"
range_claims=$(research_extract_numbers 'points 2 and 5–10 MiB' | LC_ALL=C sort | tr '\n' ' ')
if [[ "$range_claims" == "10 5 " ]]; then test_pass; else test_fail "Unicode range endpoint was lost: $range_claims"; fi

for range_text in 'See points 5 – 10 MiB' 'See points 2 and 5 – 10 MiB' 'See points 5 - 10 MiB'; do
    test_case "spaced range retains both endpoints: $range_text"
    range_claims=$(research_extract_numbers "$range_text" | LC_ALL=C sort | tr '\n' ' ')
    if [[ "$range_claims" == "10 5 " ]]; then test_pass; else test_fail "range endpoint was lost: $range_claims"; fi
done

for range_marker in '**' '*' '__' '_'; do
    for range_dash in '-' '–' ' - ' ' – '; do
        range_text="See points ${range_marker}5${range_marker}${range_dash}${range_marker}10${range_marker} MiB"
        test_case "emphasized range retains both endpoints: $range_text"
        range_claims=$(research_extract_numbers "$range_text" | LC_ALL=C sort | tr '\n' ' ')
        if [[ "$range_claims" == "10 5 " ]]; then test_pass; else test_fail "emphasized range endpoint was lost: $range_claims"; fi
    done
done

for range_dash in '—' '−' ' — ' ' − '; do
    for range_marker in '' '**'; do
        range_text="See points ${range_marker}5${range_marker}${range_dash}${range_marker}10${range_marker} MiB"
        test_case "dash range after a reference label keeps both endpoints: $range_text"
        range_claims=$(research_extract_numbers "$range_text" | LC_ALL=C sort | tr '\n' ' ')
        if [[ "$range_claims" == "10 5 " ]]; then test_pass; else test_fail "range endpoint was lost: $range_claims"; fi
    done
done

test_case "linked units retain quantities after reference labels"
linked_claims=$(research_extract_numbers 'See points 2 and 5 [MiB](https://example.com).' | tr '\n' ' ')
if [[ "$linked_claims" == "5 " ]]; then test_pass; else test_fail "linked quantity escaped: $linked_claims"; fi

for reference_text in 'Refer to point 2.' '**Points:** 2 and 3.' '- **Items**: 4' 'See **points**: 2 and 3.'; do
    test_case "explicit or emphasized self-reference: $reference_text"
    reference_claims=$(research_extract_numbers "$reference_text")
    if [[ -z "$reference_claims" ]]; then test_pass; else test_fail "self-reference became a claim: $reference_claims"; fi
done

for quantity_text in 'Score in **points**: 50' 'Total **items:** 50' '**Points:** 50 MiB' 'See **points:** 50 [MiB](https://example.com)'; do
    test_case "emphasized quantity requires evidence: $quantity_text"
    quantity_claims=$(research_extract_numbers "$quantity_text")
    if [[ "$quantity_claims" == 50 ]]; then test_pass; else test_fail "quantity escaped: $quantity_claims"; fi
done

for reference_text in '(Finding 4, as above)' '(Risk 3)' '(probe 3, under the unrelated-fixes rule)' 'See Finding 4.' 'See conflicts 1 and 2.' 'See risks 3 or 4.' 'See conflicts 1,2.' '(Risks 3,4)' 'See gap 3,4 or 5.' '(Findings 3 and 4)' '- **Decision** 7' 'Risk 3 and Risk 4' 'See risks 3 or Risk 4.' 'Finding: 4' 'See risks: 3' 'See Risk: 3 and Risk: 4'; do
    test_case "synthesis section label is a self-reference: $reference_text"
    reference_claims=$(research_extract_numbers "$reference_text")
    if [[ -z "$reference_claims" ]]; then test_pass; else test_fail "section label became a claim: $reference_claims"; fi
done

for quantity_text in 'Risk 3 of the services fail.' 'The top risk 3' '(Findings 3 in total)' '3 risks' 'Risk 3 or higher requires approval.' 'Risk 3 and above requires approval.' '(Finding 3 or more)' 'See gap 3 and higher.' 'Risk 3+ requires approval.' 'Risk 3 & above requires approval.'; do
    test_case "quantity beside a section label requires evidence: $quantity_text"
    quantity_claims=$(research_extract_numbers "$quantity_text")
    if [[ "$quantity_claims" == 3 ]]; then test_pass; else test_fail "quantity escaped: $quantity_claims"; fi
done

for threshold in 'Risk 3 and 4 or higher requires approval.' 'See gaps 3 or 4 and above.' 'See points 3 and 4 or higher.' 'See conflicts 2,3 and 4 or more.'; do
    test_case "threshold after a later reference-list member requires evidence: $threshold"
    threshold_claims=$(research_extract_numbers "$threshold")
    if [[ "$threshold_claims" == 4 ]]; then test_pass; else test_fail "threshold escaped: $threshold_claims"; fi
done

for quantity_text in 'Findings: 3 or 4 in total' '(Findings 3 and 4 in total)' '- **Findings:** **3** or **4** in total' 'Risks 3 & 4 in total' 'Findings 3 or Finding 4 in total'; do
    test_case "every number in a total remains a quantity: $quantity_text"
    quantity_claims=$(research_extract_numbers "$quantity_text" | LC_ALL=C sort | tr '\n' ' ')
    if [[ "$quantity_claims" == "3 4 " ]]; then test_pass; else test_fail "total list lost a quantity: $quantity_claims"; fi
done

for quantity_text in 'Findings: 3 or 4, in total' 'Risks 3 & 4, in total' '- **Findings:** **3** or **4**, in total'; do
    test_case "a comma before in total keeps every quantity: $quantity_text"
    quantity_claims=$(research_extract_numbers "$quantity_text" | LC_ALL=C sort | tr '\n' ' ')
    if [[ "$quantity_claims" == "3 4 " ]]; then test_pass; else test_fail "punctuated total lost a quantity: $quantity_claims"; fi
done

test_case "comma-separated total lists keep every member"
quantity_claims=$(research_extract_numbers 'Risks 3, 4 and 5 in total.' | LC_ALL=C sort | tr '\n' ' ')
if [[ "$quantity_claims" == "3 4 5 " ]]; then test_pass; else test_fail "total list lost a quantity: $quantity_claims"; fi

for reference_text in 'See risks 3 & 4.' 'See risks 3&4.' 'See risks 3 & Risk 4.' 'See risks 3,4 & 5.' '(Risks 3 & 4)'; do
    test_case "ampersands separate explicit references: $reference_text"
    reference_claims=$(research_extract_numbers "$reference_text")
    if [[ -z "$reference_claims" ]]; then test_pass; else test_fail "ampersand reference became a claim: $reference_claims"; fi
done

test_case "a threshold following ampersand references still needs evidence"
threshold_claims=$(research_extract_numbers 'See risks 3 & 4 or higher requires approval.')
if [[ "$threshold_claims" == 4 ]]; then test_pass; else test_fail "ampersand threshold was misclassified: $threshold_claims"; fi

for quantity in '1,000' '3.14' '1,000,000'; do
    test_case "section labels preserve decimal and thousands quantities: $quantity"
    quantity_claims=$(research_extract_numbers "See risks $quantity.")
    if [[ "$quantity_claims" == "$quantity" ]]; then test_pass; else test_fail "quantity escaped: $quantity_claims"; fi
done

test_case "a threshold after a reference-list member still needs cited numeric evidence"
threshold_draft="$RESEARCH_RUN_DIR/list-threshold.md"
printf '%s\n' '- Risk 3 and 4 or higher requires approval (`src/handler.ts:4`).' > "$threshold_draft"
threshold_status=0
research_verify_synthesis "$threshold_draft" || threshold_status=$?
threshold_kinds=$(jq -r '.checks[] | "\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$threshold_status" -ne 0 && "$threshold_kinds" == "number_mismatch:4 " ]]; then
    test_pass
else
    test_fail "threshold verification escaped: $threshold_status $threshold_kinds"
fi

test_case "both quantities in a total require cited evidence"
printf '%s\n' '- Findings: 3 or 4 in total (`src/handler.ts:4`).' > "$threshold_draft"
threshold_status=0
research_verify_synthesis "$threshold_draft" || threshold_status=$?
threshold_kinds=$(jq -r '.checks[] | "\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$threshold_status" -ne 0 && "$threshold_kinds" == "number_mismatch:3 number_mismatch:4 " ]]; then
    test_pass
else
    test_fail "total-list verification lost a quantity: $threshold_status $threshold_kinds"
fi

test_case "a comma before in total cannot bypass numeric evidence"
printf '%s\n' '- Findings: 3 or 4, in total (`src/handler.ts:4`).' > "$threshold_draft"
threshold_status=0
research_verify_synthesis "$threshold_draft" || threshold_status=$?
threshold_kinds=$(jq -r '.checks[] | "\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$threshold_status" -ne 0 && "$threshold_kinds" == "number_mismatch:3 number_mismatch:4 " ]]; then
    test_pass
else
    test_fail "punctuated total bypassed verification: $threshold_status $threshold_kinds"
fi

test_case "an ordinal self-reference needs no evidence while units beside it still do"
ordinal_draft="$RESEARCH_RUN_DIR/local-ordinals.md"
{
    printf '%s\n' '- Unexpected errors return 500 (`src/handler.ts:4`). See point 2.'
    printf '%s\n' '| The probe said errors return 503. | Corrected in point 2: they return 500 (`src/handler.ts:4`). |'
    printf '%s\n' '- Unexpected errors return 500 under the 16 MiB document limit (`src/handler.ts:4`).'
    printf '%s\n' '- Unexpected errors return 500 after 2 retries (`src/handler.ts:4`).'
    printf '%s\n' '- Section 2 requires that unexpected errors return 500 (`src/handler.ts:4`).'
} > "$ordinal_draft"
ordinal_status=0
research_verify_synthesis "$ordinal_draft" || ordinal_status=$?
ordinal_kinds=$(jq -r '.checks[] | "\(.line):\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$ordinal_status" -ne 0 \
      && "$ordinal_kinds" == "2:number_mismatch:503 3:number_mismatch:16 4:number_mismatch:2 5:number_mismatch:2 " ]]; then
    test_pass
else
    test_fail "ordinal self-references were checked as numbers, or unit-bearing numbers escaped: $ordinal_kinds"
fi

test_case "Markdown reference labels remain references while count labels remain claims"
list_refs=$(research_extract_numbers '- Points: 2 and 3; + Items: 4,5.' | tr '\n' ' ')
table_counts=$(research_extract_numbers '| Failed items 12 | Total items 30 | Score in points 50 |' | LC_ALL=C sort | tr '\n' ' ')
if [[ -z "$list_refs" && "$table_counts" == "12 30 50 " ]]; then
    test_pass
else
    test_fail "Markdown references leaked [$list_refs] or count labels escaped [$table_counts]"
fi

test_case "emphasized references are skipped while emphasized quantities remain claims"
emphasis_refs="" emphasis_claims=""
for marker in '**' '*' '__' '_'; do
    emphasis_refs="${emphasis_refs}$(research_extract_numbers "See points ${marker}2${marker},${marker}3${marker}.")"
    emphasis_claims="${emphasis_claims}$(research_extract_numbers "The mean score in points: ${marker}50${marker}; points 2 and ${marker}5${marker} **MiB**." | LC_ALL=C sort | tr '\n' ' ')"
done
if [[ -z "$emphasis_refs" && "$emphasis_claims" == "5 50 5 50 5 50 5 50 " ]]; then
    test_pass
else
    test_fail "emphasized references leaked [$emphasis_refs] or quantities escaped [$emphasis_claims]"
fi

test_case "paired underscores inside identifiers do not turn digit groups into claims"
identifier_claims=$(research_extract_numbers 'see backup_2024_01_15.tar and 1_000_000; a_5_b; 2024_01_15' | LC_ALL=C sort | tr '\n' ' ')
if [[ "$identifier_claims" == "1 2024 " ]]; then
    test_pass
else
    test_fail "identifier digit groups became claims: $identifier_claims"
fi

for count_text in 'Score in points: 50, items: 10' 'Score in points: 50, **items:** 10' 'Score in points: 50, __items__: 10' 'Score in points: 50, items: **10**'; do
    test_case "a comma-led count label remains a claim: $count_text"
    count_claims=$(research_extract_numbers "$count_text" | LC_ALL=C sort | tr '\n' ' ')
    if [[ "$count_claims" == "10 50 " ]]; then
        test_pass
    else
        test_fail "comma-led counts were lost: $count_claims"
    fi
done

for count_join in 'and' 'or' ', and' ', or'; do
    test_case "conjunction-led counts remain claims: $count_join"
    count_claims=$(research_extract_numbers "Score in points: 50 $count_join items: 10" | LC_ALL=C sort | tr '\n' ' ')
    if [[ "$count_claims" == "10 50 " ]]; then test_pass; else test_fail "conjunction-led count was lost: $count_claims"; fi
done

test_case "conjunction-led item counts require cited evidence"
printf '%s\n' '- Score in points: 500 and items: 10 (`src/handler.ts:4`).' > "$ordinal_draft"
ordinal_status=0
research_verify_synthesis "$ordinal_draft" || ordinal_status=$?
ordinal_kinds=$(jq -r '.checks[] | "\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$ordinal_status" -ne 0 && "$ordinal_kinds" == "number_mismatch:10 " ]]; then
    test_pass
else
    test_fail "conjunction-led count escaped verification: $ordinal_kinds"
fi

for count_text in 'Score in points: 50 and items: 10' 'Score in points 50 or items 10' 'Score in points: 50 and **items:** 10' 'Score in points: 50 or __items__: 10'; do
    test_case "a conjunction-led count label remains a claim: $count_text"
    count_claims=$(research_extract_numbers "$count_text" | LC_ALL=C sort | tr '\n' ' ')
    if [[ "$count_claims" == "10 50 " ]]; then
        test_pass
    else
        test_fail "conjunction-led counts were lost: $count_claims"
    fi
done

test_case "comma-led item labels continue an existing point-reference list"
list_claims=$(research_extract_numbers 'See point 2, item 3; see points 4 and item 5; see point 6 or item 7; see points 8, and items 9; see points 10, or items 11.')
if [[ -z "$list_claims" ]]; then test_pass; else test_fail "reference list became claims: $list_claims"; fi

test_case "a comma-led item count still requires cited evidence"
printf '%s\n' '- Score in points: 500, items: 10 (`src/handler.ts:4`).' > "$ordinal_draft"
ordinal_status=0
research_verify_synthesis "$ordinal_draft" || ordinal_status=$?
ordinal_kinds=$(jq -r '.checks[] | "\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$ordinal_status" -ne 0 && "$ordinal_kinds" == "number_mismatch:10 " ]]; then
    test_pass
else
    test_fail "comma-led count escaped verification: $ordinal_kinds"
fi

test_case "colon quantities and Unicode range endpoints require source evidence"
{
    printf '%s\n' '- The mean score in points: 50 (`src/handler.ts:4`).'
    printf '%s\n' '- See points 2 and 5–500 MiB (`src/handler.ts:4`).'
} > "$ordinal_draft"
ordinal_status=0
research_verify_synthesis "$ordinal_draft" || ordinal_status=$?
ordinal_kinds=$(jq -r '.checks[] | "\(.line):\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$ordinal_status" -ne 0 && "$ordinal_kinds" == "1:number_mismatch:50 2:number_mismatch:5 " ]]; then
    test_pass
else
    test_fail "colon quantity or Unicode range escaped verification: $ordinal_kinds"
fi

test_case "a fraction numerator after a standalone label still requires source evidence"
printf '%s\n' '- Items: 5/500 passed (`src/handler.ts:4`).' > "$ordinal_draft"
ordinal_status=0
research_verify_synthesis "$ordinal_draft" || ordinal_status=$?
ordinal_kinds=$(jq -r '.checks[] | "\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$ordinal_status" -ne 0 && "$ordinal_kinds" == "number_mismatch:5 " ]]; then
    test_pass
else
    test_fail "fraction numerator escaped verification: $ordinal_kinds"
fi

test_case "an emphasized range's first endpoint still requires source evidence"
printf '%s\n' '- See points **5**–**500** MiB (`src/handler.ts:4`).' > "$ordinal_draft"
ordinal_status=0
research_verify_synthesis "$ordinal_draft" || ordinal_status=$?
ordinal_kinds=$(jq -r '.checks[] | "\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$ordinal_status" -ne 0 && "$ordinal_kinds" == "number_mismatch:5 " ]]; then
    test_pass
else
    test_fail "emphasized range escaped verification: $ordinal_kinds"
fi

for range_dash in '—' '−'; do
    test_case "dash range first endpoint requires cited evidence: $range_dash"
    printf '%s\n' "- See points **5**${range_dash}**500** MiB (\`src/handler.ts:4\`)." > "$ordinal_draft"
    ordinal_status=0
    research_verify_synthesis "$ordinal_draft" || ordinal_status=$?
    ordinal_kinds=$(jq -r '.checks[] | "\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
    if [[ "$ordinal_status" -ne 0 && "$ordinal_kinds" == "number_mismatch:5 " ]]; then
        test_pass
    else
        test_fail "dash range escaped verification: $ordinal_kinds"
    fi
done

for nested_value in '_**16**_' '**_16_**' '__**16**__' '**__16__**' '___16___' '***16***'; do
    test_case "nested emphasis preserves substantive quantities: $nested_value"
    nested_claims=$(research_extract_numbers "The limit is $nested_value MiB.")
    if [[ "$nested_claims" == 16 ]]; then test_pass; else test_fail "nested quantity escaped: $nested_claims"; fi
done

test_case "emphasis across a range and a reference list preserves their different meanings"
nested_range=$(research_extract_numbers 'See points _**5**—**500**_ MiB' | LC_ALL=C sort | tr '\n' ' ')
nested_refs=$(research_extract_numbers 'See points _**2**,**3**_ and **_item 4_**.')
nested_ids=$(research_extract_numbers 'backup_**5**_b a_5_b backup_2024_01_15.tar')
if [[ "$nested_range" == "5 500 " && -z "$nested_refs" && -z "$nested_ids" ]]; then test_pass
else test_fail "nested range [$nested_range], references [$nested_refs], identifiers [$nested_ids]"; fi

for percent_space in ' ' $'\302\240' $'\342\200\257'; do
    test_case "spaced percentages after labels remain factual quantities"
    percent_claims=$(research_extract_numbers "Items: 5${percent_space}% passed.")
    if [[ "$percent_claims" == 5 ]]; then test_pass; else test_fail "percentage escaped: $percent_claims"; fi
done

test_case "nested quantities, formatted ranges and spaced percentages require cited evidence"
{
    printf '%s\n' '- The limit is _**16**_ MiB (`src/handler.ts:4`).'
    printf '%s\n' '- See points _**5**—**500**_ MiB (`src/handler.ts:4`).'
    printf '%s\n' '- Items: 5 % passed (`src/handler.ts:4`).'
} > "$ordinal_draft"
ordinal_status=0
research_verify_synthesis "$ordinal_draft" || ordinal_status=$?
ordinal_kinds=$(jq -r '.checks[] | "\(.line):\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$ordinal_status" -ne 0 && "$ordinal_kinds" == "1:number_mismatch:16 2:number_mismatch:5 3:number_mismatch:5 " ]]; then test_pass
else test_fail "formatted quantities escaped verification: $ordinal_kinds"; fi

test_case "compact point references are skipped while formatted units and numeric values remain claims"
compact_refs=$(research_extract_numbers 'See points 2,3 and items 4,5,6.' | tr '\n' ' ')
formatted_claims=""
for ordinal_unit in '**MiB**' '*MiB*' '__MiB__' '_MiB_' '`MiB`' '(MiB)' '(**MiB**)'; do
    formatted_claims="${formatted_claims}$(research_extract_numbers "See points 4 and 5 $ordinal_unit." | tr '\n' ' ')"
done
numeric_refs=$(research_extract_numbers 'See points 2.3, 1,000 and 12,345,678; items 3.14 and 4,000%.' | LC_ALL=C sort | tr '\n' ' ')
if [[ -z "$compact_refs" && "$formatted_claims" == "5 5 5 5 5 5 5 " \
      && "$numeric_refs" == "1,000 12,345,678 2.3 3.14 4,000% " ]]; then
    test_pass
else
    test_fail "compact references leaked [$compact_refs] or claims were lost [$formatted_claims] [$numeric_refs]"
fi

test_case "degree units and nonbreaking spaces preserve quantities and ordinal lists"
unicode_units=$(research_extract_numbers $'points 2 and 5 °C; points 3 and 6\302\240MB; items 4 and 7\342\200\257MiB' | LC_ALL=C sort | tr '\n' ' ')
unicode_refs=$(research_extract_numbers $'points\302\2402\302\240and\302\2403, items 4\342\200\257or\342\200\2575.' | tr '\n' ' ')
if [[ "$unicode_units" == "5 6 7 " && -z "$unicode_refs" ]]; then
    test_pass
else
    test_fail "Unicode quantities were lost [$unicode_units] or references leaked [$unicode_refs]"
fi

for micro_unit in 'μg' 'µg' '**μg**' '(µg)' $'\302\240μg' $'\342\200\257µg'; do
    test_case "micro-unit quantities remain claims beside point references: $micro_unit"
    micro_claims=$(research_extract_numbers "See points 2 and 5 $micro_unit.")
    if [[ "$micro_claims" == 5 ]]; then test_pass; else test_fail "micro-unit quantity escaped: $micro_claims"; fi
done

test_case "micro-unit quantities require cited evidence beside point references"
{
    printf '%s\n' '- See points 2 and 5 μg (`src/handler.ts:4`).'
    printf '%s\n' '- See points 2 and 5 µg (`src/handler.ts:4`).'
} > "$ordinal_draft"
ordinal_status=0
research_verify_synthesis "$ordinal_draft" || ordinal_status=$?
ordinal_kinds=$(jq -r '.checks[] | "\(.line):\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$ordinal_status" -ne 0 && "$ordinal_kinds" == "1:number_mismatch:5 2:number_mismatch:5 " ]]; then
    test_pass
else
    test_fail "micro-unit quantities escaped verification: $ordinal_kinds"
fi

test_case "formatted units still produce verification mismatches beside compact references"
printf '%s\n' '- Unexpected errors return 500 (`src/handler.ts:4`). See points 2,3; points 4 and 5 **MiB**.' > "$ordinal_draft"
ordinal_status=0
research_verify_synthesis "$ordinal_draft" || ordinal_status=$?
ordinal_kinds=$(jq -r '.checks[] | "\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$ordinal_status" -ne 0 && "$ordinal_kinds" == "number_mismatch:5 " ]]; then
    test_pass
else
    test_fail "compact reference or formatted unit verification regressed: $ordinal_kinds"
fi

for literal_text in '`_buffer`' '``literal `_buffer``' '[MiB](https://example.com/_unit)' '[MiB](./_unit_(name))' '[MiB][_unit]'; do
    test_case "literal Markdown markers do not consume outer emphasis: $literal_text"
    literal_claims=$(research_extract_numbers "The limit is _**16** ${literal_text}_ .")
    if [[ "$literal_claims" == 16 ]]; then test_pass; else test_fail "literal marker hid quantity: $literal_claims"; fi
done

test_case "an unterminated destination does not consume surrounding emphasis"
literal_claims=$(research_extract_numbers 'The limit is _**16** [MiB](unterminated_.')
if [[ "$literal_claims" == 16 ]]; then test_pass; else test_fail "invalid destination hid quantity: $literal_claims"; fi

test_case "many unterminated destinations have a bounded scan"
if python3 - "$PROJECT_ROOT" <<'PY'
import subprocess
import sys
import os
import signal
with subprocess.Popen(
    ['bash', '-c', 'source "$1/scripts/lib/research-evidence.sh"; research_numeric_claims', 'fixture', sys.argv[1]],
    stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, start_new_session=True,
) as process:
    try:
        output, _ = process.communicate('](oops ' * 8000 + '16 MiB\n', timeout=5)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.communicate()
        sys.exit(1)
sys.exit(0 if process.returncode == 0 and output == '16\n' else 1)
PY
then test_pass; else test_fail "malformed destinations exceeded five seconds or lost the quantity"; fi

for linked_unit in '[MiB](#units)' '[MiB](./units.md)' '[MiB][units]' '[MiB][]' '[MiB]'; do
    test_case "linked unit remains a quantity: $linked_unit"
    linked_claims=$(research_extract_numbers "Items: 5 $linked_unit.")
    if [[ "$linked_claims" == 5 ]]; then test_pass; else test_fail "linked unit hid quantity: $linked_claims"; fi
done

for list_label in '**_3._**' '_**3)**_' '___3.___'; do
    test_case "nested formatted list label is excluded: $list_label"
    list_claims=$(research_extract_numbers "- $list_label Unexpected errors return 500.")
    if [[ "$list_claims" == 500 ]]; then test_pass; else test_fail "list label became a claim: $list_claims"; fi
done

test_case "Markdown literals and linked units cannot hide citation mismatches"
{
    printf '%s\n' '- The limit is _**16** [MiB](https://example.com/_unit)_ (`src/handler.ts:4`).'
    printf '%s\n' '- The limit is _**16** with `_buffer`_ (`src/handler.ts:4`).'
    printf '%s\n' '- Items: 5 [MiB](#units) (`src/handler.ts:4`).'
    printf '%s\n' '- Items: 5 [MiB][units] (`src/handler.ts:4`).'
    printf '%s\n' '- **_3._** Unexpected errors return 500 (`src/handler.ts:4`).'
} > "$ordinal_draft"
ordinal_status=0
research_verify_synthesis "$ordinal_draft" || ordinal_status=$?
ordinal_kinds=$(jq -r '.checks[] | "\(.line):\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$ordinal_status" -ne 0 && "$ordinal_kinds" == "1:number_mismatch:16 2:number_mismatch:16 3:number_mismatch:5 4:number_mismatch:5 " ]]; then test_pass
else test_fail "Markdown literal verification regressed: $ordinal_kinds"; fi

for literal_destination in 'https://example.com/`unit' './`unit_(name)' '#`unit'; do
    test_case "destination backticks cannot pair with following prose code: $literal_destination"
    literal_claims=$(research_extract_numbers "The limit is _**16** [MiB](${literal_destination})_ and \`buffer\`.")
    if [[ "$literal_claims" == 16 ]]; then test_pass; else test_fail "destination backtick hid quantity: $literal_claims"; fi
done

for attached_quantity in '_**16**ms_' '_*16*ms_' '__**16**ms__' '_**16**%_'; do
    test_case "asterisk emphasis closes before an attached unit: $attached_quantity"
    attached_claims=$(research_extract_numbers "The delay is ${attached_quantity}.")
    if [[ "$attached_claims" == 16 || "$attached_claims" == 16% ]]; then test_pass; else test_fail "attached unit hid quantity: $attached_claims"; fi
done

test_case "destination backticks and attached units cannot hide citation mismatches"
{
    printf '%s\n' '- The limit is _**16** [MiB](https://example.com/`unit)_ and `buffer` (`src/handler.ts:4`).'
    printf '%s\n' '- The delay is _**16**ms_ (`src/handler.ts:4`).'
} > "$ordinal_draft"
ordinal_status=0
research_verify_synthesis "$ordinal_draft" || ordinal_status=$?
ordinal_kinds=$(jq -r '.checks[] | "\(.line):\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$ordinal_status" -ne 0 && "$ordinal_kinds" == "1:number_mismatch:16 2:number_mismatch:16 " ]]; then test_pass
else test_fail "Markdown boundary claims escaped verification: $ordinal_kinds"; fi

test_case "an unresolved workspace citation is reported by name and its line numbers are not claims"
unresolved_draft="$RESEARCH_RUN_DIR/local-unresolved.md"
{
    printf '%s\n' '- Unexpected errors return 500 (`src/handler.ts:4`; `main.tf:144-155`).'
    printf '%s\n' '- Unexpected errors return 503 (`handler.ts:4`).'
    printf '%s\n' '- A 4.5:1 contrast ratio is served from https://example.com:8443 [inference].'
    printf '%s\n' '- The job API at https://example.com:443/api/jobs:42 answers slowly [inference].'
} > "$unresolved_draft"
unresolved_status=0
research_verify_synthesis "$unresolved_draft" || unresolved_status=$?
unresolved_kinds=$(jq -r '.checks[] | "\(.line):\(.kind):\(.detail)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$unresolved_status" -ne 0 \
      && "$unresolved_kinds" == "1:unresolved_local_citation:main.tf:144-155 2:unresolved_local_citation:handler.ts:4 " ]]; then
    test_pass
else
    test_fail "unresolved citations were misreported: $unresolved_kinds"
fi

test_case "an annotated [inference ...] marker exempts a claim the way [opinion ...] does"
annotated_draft="$RESEARCH_RUN_DIR/annotated-inference.md"
{
    printf '%s\n' '- There are 21 templates to edit [inference — counted by glob].'
    printf '%s\n' '- Regeneration rewrites 60 deployments [inference: counted by glob].'
    printf '%s\n' '- 17 monitor files would need the filter [inference].'
    printf '%s\n' '- The 9 pods restart on every rollout [inferences are cheap].'
    printf '%s\n' '- Regeneration touches 5 more files.'
} > "$annotated_draft"
annotated_status=0
research_verify_synthesis "$annotated_draft" || annotated_status=$?
annotated_kinds=$(jq -r '.checks[] | "\(.line):\(.kind)"' "$RESEARCH_RUN_DIR/verification.json" | tr '\n' ' ')
if [[ "$annotated_status" -ne 0 && "$annotated_kinds" == "4:missing_citation 5:missing_citation " ]]; then
    test_pass
else
    test_fail "annotated inference markers were not honoured, or unmarked numbers escaped: $annotated_kinds"
fi

# Check the actual verifier, including the marker's effect on missing citations.
marker_fixture="$tmp_root/marker-boundaries"
mkdir -p "$marker_fixture/project/src"
printf '%s\n' 'There are 21 templates. "verified source fragment"' > "$marker_fixture/project/src/counts.txt"
_marker_verification_case() {
    local name="$1" text="$2" expected_status="$3" expected_kind="${4:-}"
    local case_dir="$marker_fixture/$name" status=0 kinds
    mkdir -p "$case_dir/snapshots"
    : > "$case_dir/sources.jsonl"
    printf '%s\n' "$text" > "$case_dir/draft.md"
    test_case "inference marker boundary: $name"
    ( RESEARCH_RUN_DIR="$case_dir" RESEARCH_PROJECT_ROOT="$marker_fixture/project"
      research_verify_synthesis "$case_dir/draft.md" ) || status=$?
    kinds=$(jq -r '.checks[].kind' "$case_dir/verification.json" | sort -u | tr '\n' ' ')
    if [[ "$status" == "$expected_status" && "$kinds" == "$expected_kind" ]]; then test_pass
    else test_fail "status=$status checks=$kinds expected=$expected_status/$expected_kind"; fi
}
_marker_verification_case comma '- There are 21 templates [inference, counted by glob].' 0
_marker_verification_case colon '- There are 21 templates [inference: counted by glob].' 0
_marker_verification_case unicode '- There are 21 templates [inference — comptées par glob].' 0
_marker_verification_case unicode-possessive "José's 21 templates [inference: counted by glob]." 0
_marker_verification_case unicode-annotation-possessive "There are 21 templates [inference: José's count by glob]." 0
_marker_verification_case quoted-unicode-possessive "There are 901 templates containing 'José's [inference: counted by glob]' as a literal value." 1 'missing_citation '
_marker_verification_case quoted-ascii-possessive "There are 901 templates containing 'Jose's [inference: counted by glob]' as a literal value." 1 'missing_citation '
_marker_verification_case ascii-adjacent-quote "There are 901 templates in value'[inference: estimated]' as a literal value." 1 'missing_citation '
_marker_verification_case numeric-adjacent-quote "There are 901 templates in 7'[inference: estimated]' as a literal value." 1 'missing_citation '
_marker_verification_case possessive-then-marker "The value's 21 templates [inference: estimated]." 0
_marker_verification_case adjacent-quote-then-marker "There are 21 templates in value'[inference: literal]' [inference: estimated]." 0
_marker_verification_case unicode-adjacent-quote "There are 901 templates containing é'[inference: counted by glob]' as a literal value." 1 'missing_citation '
_marker_verification_case unicode-punctuation-quote "There are 901 templates containing —'count [inference: counted by glob]' as a literal value." 1 'missing_citation '
_marker_verification_case plural-ascii "The users' 21 templates [inference: counted]." 0
_marker_verification_case name-possessive "James' 21 templates [inference: counted]." 0
_marker_verification_case plural-unicode "Les employés' 21 templates [inference: counted]." 0
_marker_verification_case multiple-trailing-possessives "The users' and James' 21 templates [inference: counted]." 0
_marker_verification_case plural-quoted-annotation "The users' 21 templates [inference: counted 'template' entries]." 0
_marker_verification_case plural-double-quoted-annotation "The users' 21 templates [inference: counted \"template\" entries]." 0
_marker_verification_case closed-plural-literal "There are 901 templates in users' counted [inference: estimated]' as a literal." 1 'missing_citation '
_marker_verification_case closed-plural-literal-then-marker "There are 21 templates in users' counted [inference: literal]' [inference: estimated]." 0
_marker_verification_case adjacent-spaced-quote "There are 901 templates in value' [inference: estimated]' as a literal." 1 'missing_citation '
_marker_verification_case adjacent-spaced-unclosed-quote "There are 901 templates in value' [inference: estimated] as a literal." 1 'missing_citation '
_marker_verification_case numeric-spaced-unclosed-quote "There are 901 templates in 7' [inference: estimated] as a literal." 1 'missing_citation '
_marker_verification_case plural-spaced-label-quote "There are 901 templates in users' [inference: estimated]' as a literal." 1 'missing_citation '
_marker_verification_case plural-spaced-label-unclosed-quote "There are 901 templates in users' [inference: estimated] as a literal." 1 'missing_citation '
_marker_verification_case multiple-trailing-possessives-three "The users' and James' and employés' 21 templates [inference: counted]." 0
_marker_verification_case closed-plural-literal-word-ending "There are 901 templates in users' counted [inference: estimated] files' as a literal." 1 'missing_citation '
_marker_verification_case closed-plural-literal-adjacent-suffix "There are 901 templates in users' counted [inference: estimated]'suffix as a literal." 1 'missing_citation '
_marker_verification_case ambiguous-paired-possessives "The users' 21 templates [inference: counted] and James' 21 templates." 1 'missing_citation '
_marker_verification_case unicode-following-word "Les employés' évaluations include 21 templates [inference: counted]." 0
_marker_verification_case unicode-following-inword-possessive "The users' José's 21 templates [inference: counted]." 0
_marker_verification_case unicode-following-punctuation "There are 901 templates in users' —literal [inference: estimated]." 1 'missing_citation '
_marker_verification_case unicode-following-emoji "There are 901 templates in users' 😀literal [inference: estimated]." 1 'missing_citation '
_marker_verification_case closed-plural-literal-slash "There are 901 templates in users' counted [inference: estimated] files'/suffix as a literal." 1 'missing_citation '
_marker_verification_case closed-plural-literal-dash "There are 901 templates in users' counted [inference: estimated] files'--suffix as a literal." 1 'missing_citation '
_marker_verification_case closed-plural-literal-paren "There are 901 templates in users' counted [inference: estimated] files'(suffix) as a literal." 1 'missing_citation '
_marker_verification_case closed-plural-literal-double-quote "There are 901 templates in users' counted [inference: estimated] files'\"suffix\" as a literal." 1 'missing_citation '
_marker_verification_case closed-plural-literal-spaced-close "There are 901 templates in users' counted [inference: estimated] '/suffix as a literal." 1 'missing_citation '
_marker_verification_case closed-plural-literal-escaped-interior "There are 901 templates in users' counted \\' [inference: estimated] files'/suffix as a literal." 1 'missing_citation '
_marker_verification_case escaped-apostrophe-after-marker "The users' 21 templates [inference: counted] contain an escaped \\' apostrophe." 0
_marker_verification_case closed-plural-literal-two-markers "There are 901 templates in users' counted [inference: one] and [inference: two] files'/suffix as a literal." 1 'missing_citation '
_marker_verification_case marker-before-closed-plural-literal "There are 21 templates [inference: counted] containing users' counted [inference: literal] files'/suffix." 0
_marker_verification_case marker-after-closed-plural-literal "There are 21 templates containing users' counted [inference: literal] files'/suffix [inference: counted]." 0
_marker_verification_case genuine-quote-in-annotation "The users' 21 templates [inference: 'quoted annotation' counted]." 0
_marker_verification_case annotation-s-quote-borrowed-close "There are 901 templates [inference: users' counted ]' text." 1 'missing_citation '
_marker_verification_case annotation-s-quote-real-close "There are 21 templates [inference: users' counted ]' text]." 0
_marker_verification_case adjacent-punctuation '- There are 21 templates [inference,counted by glob].' 0
_marker_verification_case nonletter-delimiter '- There are 21 templates [inference2 passes of glob].' 0
_marker_verification_case prefix '[inference: counted by glob] There are 21 templates.' 0
_marker_verification_case middle '- There are [inference: counted by glob] 21 templates.' 0
_marker_verification_case quoted-annotation '- There are 21 templates [inference: counted "template" entries].' 0
_marker_verification_case bare '- There are 21 templates [inference].' 0
_marker_verification_case legacy-bare-literal '- There are 21 templates containing "[inference]" as a literal value.' 0
_marker_verification_case unclosed '- There are 901 templates [inference' 1 'missing_citation '
_marker_verification_case unclosed-annotation '- There are 901 templates [inference, counted by glob.' 1 'missing_citation '
_marker_verification_case nested '- There are 901 templates [inference: unfinished [other note].' 1 'missing_citation '
_marker_verification_case nested-label '- There are 901 templates [label: [inference: counted by glob]].' 1 'missing_citation '
_marker_verification_case quote-is-not-a-close '- There are 901 templates [inference: the string "]" is not a close.' 1 'missing_citation '
_marker_verification_case double-quoted '- There are 901 templates containing "[inference: counted by glob]" as a literal value.' 1 'missing_citation '
_marker_verification_case single-quoted "- There are 901 templates containing '[inference: counted by glob]' as a literal value." 1 'missing_citation '
_marker_verification_case inline-code '- There are 901 templates containing `[inference: counted by glob]` as a literal value.' 1 'missing_citation '
_marker_verification_case double-tick-code '- There are 901 templates containing ``[inference: counted by glob]`` as a literal value.' 1 'missing_citation '
_marker_verification_case escaped '- There are 901 templates containing \[inference: counted by glob] as a literal value.' 1 'missing_citation '
_marker_verification_case unclosed-literal '- There are 901 templates containing "[inference: counted by glob] as a literal value.' 1 'missing_citation '
_marker_verification_case quoted-then-marker '- There are 21 templates containing "[inference: an example]" [inference, counted by glob].' 0
_marker_verification_case lookalike '- There are 901 templates [inferences are cheap].' 1 'missing_citation '
_marker_verification_case unmarked '- There are 901 templates.' 1 'missing_citation '
_marker_verification_case next-line $'[inference: counted by glob]\n- There are 901 templates.' 1 'missing_citation '
_marker_verification_case split-marker $'- There are 901 templates [inference:\ncounted by glob].' 1 'missing_citation '
_marker_verification_case citation-number '- There are 901 templates (`src/counts.txt:1`) [inference, counted by glob].' 1 'number_mismatch '
_marker_verification_case citation-quote '- The phrase "invented source fragment" appears (`src/counts.txt:1`) [inference, counted by glob].' 1 'quote_mismatch '
_marker_verification_case unresolved-local '- There are 21 templates (`src/missing.txt:1`) [inference, counted by glob].' 1 'unresolved_local_citation '
_marker_verification_case false-consensus '- Multiple independent sources confirm 21 templates (`src/counts.txt:1`) [inference, counted by glob].' 1 'false_consensus '

# Compare the existing unknown-source diagnostic without changing its status gate.
test_case "annotation does not suppress an unknown-source diagnostic"
unknown_case="$marker_fixture/unknown-source"
mkdir -p "$unknown_case/snapshots"
: > "$unknown_case/sources.jsonl"
printf '%s\n' '- There are 21 templates [source:S999].' > "$unknown_case/draft.md"
unknown_plain_status=0
( RESEARCH_RUN_DIR="$unknown_case" RESEARCH_PROJECT_ROOT="$marker_fixture/project"
  research_verify_synthesis "$unknown_case/draft.md" ) || unknown_plain_status=$?
unknown_plain_checks=$(jq -c '.checks | map(.kind)' "$unknown_case/verification.json")
printf '%s\n' '- There are 21 templates [source:S999] [inference, counted by glob].' > "$unknown_case/draft.md"
unknown_annotated_status=0
( RESEARCH_RUN_DIR="$unknown_case" RESEARCH_PROJECT_ROOT="$marker_fixture/project"
  research_verify_synthesis "$unknown_case/draft.md" ) || unknown_annotated_status=$?
if [[ "$unknown_plain_status" == "$unknown_annotated_status" && "$unknown_plain_checks" == '["unknown_source"]' ]] &&
   jq -e '.checks | map(.kind) == ["unknown_source"]' "$unknown_case/verification.json" >/dev/null; then test_pass
else test_fail "annotation changed the unknown-source citation gate"; fi

_source_verification_case() {
    local name="$1" catalog="$2" text="$3" expected_status="$4" expected_failures="$5" expected_kinds="$6"
    local case_dir="$marker_fixture/source-$name" status=0 kinds
    mkdir -p "$case_dir/snapshots"
    : > "$case_dir/sources.jsonl"
    if [[ "$catalog" != empty ]]; then
        local fetch_status=not_fetched
        if [[ "$catalog" != unfetched ]]; then
            fetch_status=fetched
            printf '%s\n' 'There are 21 templates.' > "$case_dir/snapshots/S001.body"
        fi
        printf '{"source_id":"S001","fetch_status":"%s","independence_key":"content:fixture"}\n' \
            "$fetch_status" > "$case_dir/sources.jsonl"
    fi
    printf '%s\n' "$text" > "$case_dir/draft.md"
    test_case "source identity verification: $name"
    (
        # shellcheck disable=SC2034
        RESEARCH_RUN_DIR="$case_dir" RESEARCH_PROJECT_ROOT="$marker_fixture/project"
      research_verify_synthesis "$case_dir/draft.md" ) || status=$?
    kinds=$(jq -r '.checks[].kind' "$case_dir/verification.json" | sort | tr '\n' ' ')
    if [[ "$status" == "$expected_status" && "$kinds" == "$expected_kinds" ]] &&
       jq -e --argjson failures "$expected_failures" --argjson status "$expected_status" \
           '.claims_checked == 1 and .failures == $failures and .status == (if $status == 0 then "passed" else "failed" end)' \
           "$case_dir/verification.json" >/dev/null; then test_pass
    else test_fail "status=$status checks=$kinds report=$(cat "$case_dir/verification.json")"; fi
}
_source_verification_case empty-number empty '- There are 21 templates [source:S999].' 1 1 'unknown_source '
_source_verification_case empty-annotated empty '- There are 21 templates [source:S999] [inference, counted by glob].' 1 1 'unknown_source '
_source_verification_case empty-prose empty '- A supported statement [source:S999].' 1 1 'unknown_source '
_source_verification_case populated-unknown populated '- There are 21 templates [source:S999].' 1 1 'unknown_source '
_source_verification_case populated-mixed populated '- There are 21 templates [source:S001] [source:S999].' 1 1 'unknown_source '
_source_verification_case two-unknown populated '- There are 21 templates [source:S998] [source:S999].' 1 2 'unknown_source unknown_source '
_source_verification_case known-match populated '- There are 21 templates [source:S001] [inference, counted by glob].' 0 0 ''
_source_verification_case known-mismatch populated '- There are 901 templates [source:S001] [inference, counted by glob].' 1 1 'number_mismatch '
_source_verification_case known-unfetched unfetched '- There are 21 templates [source:S001].' 0 0 'number_unverified '
    ;;

scope-drift-research)
# Tests for Scope Drift Detection (CONSOLIDATED-05) and Research Report Template (CONSOLIDATED-08)

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"



DELIVER="$(resolve_claude_skill_path "flow-deliver")"
RESEARCH="$PROJECT_ROOT/commands/research.md"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── Scope Drift Detection (removed from flow-deliver.md in v9.7+) ─────────────
# Scope drift detection was consolidated into the verification gate step.
# Tests below validate the remaining deliver verification gate.

if grep -qi 'Verify Execution\|Validation Gate' "$DELIVER" 2>/dev/null; then
    pass "Deliver has verification gate (scope drift consolidated)"
else
    fail "Deliver has verification gate" "missing verification step"
fi

# ── Research Report Template ──────────────────────────────────────────────────

if grep -qi 'Report Format' "$RESEARCH" 2>/dev/null; then
    pass "Research has Report Format section"
else
    fail "Research has Report Format section" "missing"
fi

if grep -qi 'Executive Summary' "$RESEARCH" 2>/dev/null; then
    pass "Template includes Executive Summary"
else
    fail "Template includes Executive Summary" "missing"
fi

if grep -qi 'Key Themes' "$RESEARCH" 2>/dev/null; then
    pass "Template includes Key Themes"
else
    fail "Template includes Key Themes" "missing"
fi

if grep -qi 'Key Takeaways' "$RESEARCH" 2>/dev/null; then
    pass "Template includes Key Takeaways"
else
    fail "Template includes Key Takeaways" "missing"
fi

if grep -qi 'Sources.*Attribution' "$RESEARCH" 2>/dev/null; then
    pass "Template includes Sources & Attribution"
else
    fail "Template includes Sources & Attribution" "missing"
fi

if grep -qi 'Methodology' "$RESEARCH" 2>/dev/null; then
    pass "Template includes Methodology"
else
    fail "Template includes Methodology" "missing"
fi

if grep -qi 'Inference\|unsourced' "$RESEARCH" 2>/dev/null; then
    pass "Requires source attribution (marks inferences)"
else
    fail "Requires source attribution" "missing inference tagging"
fi

if grep -qi 'gaps\|limitations' "$RESEARCH" 2>/dev/null; then
    pass "Acknowledges gaps and limitations"
else
    fail "Acknowledges gaps and limitations" "missing"
fi

# ── No attribution ────────────────────────────────────────────────────────────

if grep -qi 'gstack\|gsd-2\|strategic-audit' "$DELIVER" 2>/dev/null; then
    fail "Deliver has no attribution" "found reference"
else
    pass "Deliver has no attribution"
fi

if grep -qi 'strategic-audit\|autoresearch' "$RESEARCH" 2>/dev/null; then
    fail "Research has no attribution" "found reference"
else
    pass "Research has no attribution"
fi
    ;;

    *) exit 2 ;;
esac

section_worker_finish
