#!/usr/bin/env bash
# Wave 3A Bash 3.2 test suite for scripts/lib/consensus.sh, scripts/lib/repo-map.sh,
# and minimal wiring in scripts/lib/review.sh & scripts/lib/council.sh.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd "${SCRIPT_DIR}/../.." && pwd -P)"

PASS_COUNT=0
FAIL_COUNT=0

assert_eq() {
    local label="$1"
    local expected="$2"
    local actual="$3"
    if [[ "$expected" == "$actual" ]]; then
        PASS_COUNT=$((PASS_COUNT + 1))
        printf 'PASS: %s\n' "$label"
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        printf 'FAIL: %s (expected=%s actual=%s)\n' "$label" "$expected" "$actual" >&2
    fi
}

assert_rc() {
    local label="$1"
    local expected_rc="$2"
    shift 2
    local actual_rc=0
    "$@" >/dev/null 2>&1 || actual_rc=$?
    assert_eq "$label" "$expected_rc" "$actual_rc"
}

# ── 1. Source consensus.sh and verify formal scoring rules ──────────────────
# shellcheck source=../../scripts/lib/consensus.sh
source "${PROJECT_ROOT}/scripts/lib/consensus.sh"

assert_eq "agreement_ratio 3/4" "0.7500" "$(octo_consensus_agreement_ratio 3 4)"
assert_eq "agreement_ratio 2/3" "0.6667" "$(octo_consensus_agreement_ratio 2 3)"
assert_eq "agreement_ratio 0/0 safe" "0.0000" "$(octo_consensus_agreement_ratio 0 0)"
assert_eq "agreement_ratio clamps agreeing > total" "1.0000" "$(octo_consensus_agreement_ratio 9 4)"
assert_eq "agreement_ratio octal-safe 08/10" "0.8000" "$(octo_consensus_agreement_ratio 08 10)"
assert_eq "agreement_ratio non-numeric safe" "0.0000" "$(octo_consensus_agreement_ratio abc xyz)"

assert_eq "level 1/1 is unverified" "unverified" "$(octo_consensus_level 1 1)"
assert_eq "level 0/0 is unverified" "unverified" "$(octo_consensus_level 0 0)"
assert_eq "level 1/2 is confirmed (1*2 >= 2)" "confirmed" "$(octo_consensus_level 1 2)"
assert_eq "level 2/3 is confirmed" "confirmed" "$(octo_consensus_level 2 3)"
assert_eq "level 1/3 is needs-verification" "needs-verification" "$(octo_consensus_level 1 3)"
assert_eq "level 2/5 is needs-verification" "needs-verification" "$(octo_consensus_level 2 5)"
assert_eq "level 3/5 is confirmed" "confirmed" "$(octo_consensus_level 3 5)"

assert_eq "score 3/4 * 0.8 = 0.6000" "0.6000" "$(octo_consensus_score 3 4 0.8)"
assert_eq "score 2/3 * 0.9 = 0.6000" "0.6000" "$(octo_consensus_score 2 3 0.9)"
assert_eq "score 1/3 * 0.8 = 0.2667 (matches Node parity)" "0.2667" "$(octo_consensus_score 1 3 0.8)"
assert_eq "score clamps confidence > 1.0" "0.7500" "$(octo_consensus_score 3 4 1.8)"
assert_eq "score handles total=0" "0.0000" "$(octo_consensus_score 2 0 0.9)"
assert_eq "score handles non-numeric conf" "0.0000" "$(octo_consensus_score 3 4 nope)"

assert_rc "gate default 75% passes at 3/4" 0 octo_consensus_gate_pass 3 4
assert_rc "gate default 75% fails at 2/3" 1 octo_consensus_gate_pass 2 3
assert_rc "gate custom 66% passes at 2/3" 0 octo_consensus_gate_pass 2 3 66
assert_rc "gate exact 66.66% passes at 2/3" 0 octo_consensus_gate_pass 2 3 66.66
assert_rc "gate exact 66.67% fails at 2/3 (no rounding)" 1 octo_consensus_gate_pass 2 3 66.67
assert_rc "gate exact 67% fails at 2/3" 1 octo_consensus_gate_pass 2 3 67
assert_rc "gate fails at 0/0" 1 octo_consensus_gate_pass 0 0
assert_rc "gate default 75% passes at 4/4" 0 octo_consensus_gate_pass 4 4

# Cross-implementation parity: consensus.sh vs octo-pr-gate.mjs vs octobench/runner.mjs
node_parity="$(node --input-type=module -e '
import { computeConsensusScore } from "./scripts/helpers/octo-pr-gate.mjs";
import { computeConsensus } from "./benchmarks/octobench/runner.mjs";
const cases = [[1,3,0.8,75],[2,3,0.9,75],[3,4,0.85,75],[1,3,0.85,75],[2,3,0.8,66.67]];
for (const [a,t,c,p] of cases) {
  const g = computeConsensusScore(a,t,c,p);
  const b = computeConsensus(a,t,c,p);
  if (g.consensus_score !== b.consensus_score || g.gate_passed !== b.gate_passed) process.exit(1);
}
console.log(computeConsensusScore(1,3,0.8,75).consensus_score.toFixed(4));
' -- "$PROJECT_ROOT" 2>/dev/null || (cd "$PROJECT_ROOT" && node --input-type=module -e '
import { computeConsensusScore } from "./scripts/helpers/octo-pr-gate.mjs";
import { computeConsensus } from "./benchmarks/octobench/runner.mjs";
const cases = [[1,3,0.8,75],[2,3,0.9,75],[3,4,0.85,75],[1,3,0.85,75],[2,3,0.8,66.67]];
for (const [a,t,c,p] of cases) {
  const g = computeConsensusScore(a,t,c,p);
  const b = computeConsensus(a,t,c,p);
  if (g.consensus_score !== b.consensus_score || g.gate_passed !== b.gate_passed) process.exit(1);
}
console.log(computeConsensusScore(1,3,0.8,75).consensus_score.toFixed(4));
'))"
assert_eq "consensus.sh vs Node parity (1/3 * 0.8)" "$node_parity" "$(octo_consensus_score 1 3 0.8)"

# Verify every awk call in consensus.sh forces LC_ALL=C
if grep -v '^[[:space:]]*#' "${PROJECT_ROOT}/scripts/lib/consensus.sh" | grep -E '(^|[[:space:]])awk[[:space:]]' | grep -qv 'LC_ALL=C awk'; then
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: found awk call without LC_ALL=C in consensus.sh\n' >&2
else
    PASS_COUNT=$((PASS_COUNT + 1))
    printf 'PASS: all awk calls in consensus.sh force LC_ALL=C\n'
fi

json_out="$(octo_consensus_format_json 3 4 0.9 75)"
assert_eq "format_json exact structure" \
    '{"agreeing":3,"total":4,"agreement_ratio":0.7500,"consensus_level":"confirmed","max_confidence":0.9000,"consensus_score":0.6750,"threshold_pct":75,"gate_passed":true}' \
    "$json_out"

json_fail="$(octo_consensus_format_json 1 3 0.85)"
assert_eq "format_json failing needs-verification" \
    '{"agreeing":1,"total":3,"agreement_ratio":0.3333,"consensus_level":"needs-verification","max_confidence":0.8500,"consensus_score":0.2833,"threshold_pct":75,"gate_passed":false}' \
    "$json_fail"

# Validate JSON parses cleanly with node
if node -e 'const d = JSON.parse(process.argv[1]); if (d.consensus_level !== "confirmed" || d.gate_passed !== true) process.exit(1);' "$json_out"; then
    PASS_COUNT=$((PASS_COUNT + 1))
    printf 'PASS: format_json parses as valid JSON\n'
else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: format_json failed JSON.parse\n' >&2
fi

# ── 2. Bash 3.2 portability hygiene checks ──────────────────────────────────
for lib_file in "${PROJECT_ROOT}/scripts/lib/consensus.sh" "${PROJECT_ROOT}/scripts/lib/repo-map.sh"; do
    if grep -v '^[[:space:]]*#' "$lib_file" | grep -Eq '\bdeclare[[:space:]]+-[A-Za-z]*A\b|\b(mapfile|readarray)\b|\bbc\b'; then
        FAIL_COUNT=$((FAIL_COUNT + 1))
        printf 'FAIL: Bash 3.2 / no-bc hygiene violated in %s\n' "$lib_file" >&2
    else
        PASS_COUNT=$((PASS_COUNT + 1))
        printf 'PASS: Bash 3.2 / no-bc hygiene clean in %s\n' "$(basename "$lib_file")"
    fi
done

# ── 3. scripts/lib/repo-map.sh opt-out and output ───────────────────────────
# shellcheck source=../../scripts/lib/repo-map.sh
source "${PROJECT_ROOT}/scripts/lib/repo-map.sh"

TMP_REPO="$(mktemp -d "${TMPDIR:-/tmp}/octo-repomap-sh.XXXXXX")"
trap 'rm -rf "$TMP_REPO"' EXIT
cat > "${TMP_REPO}/sample.mjs" <<'EOF'
export function computeWave3() {
  return 42;
}
EOF

assert_rc "repo_map enabled by default" 0 octo_repo_map_enabled
assert_rc "repo_map disabled with OCTOPUS_REPO_MAP=0" 1 env OCTOPUS_REPO_MAP=0 bash -c "source '${PROJECT_ROOT}/scripts/lib/repo-map.sh' && octo_repo_map_enabled"

map_out="$(octo_repo_map_generate "$TMP_REPO" 300 "sample.mjs" 0)"
if [[ "$map_out" == *"<<<OCTO_REPO_MAP_UNTRUSTED_DATA>>>"* && "$map_out" == *"computeWave3"* && "$map_out" == *"<<<END_OCTO_REPO_MAP_UNTRUSTED_DATA>>>"* ]]; then
    PASS_COUNT=$((PASS_COUNT + 1))
    printf 'PASS: octo_repo_map_generate outputs delimited repo map\n'
else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: octo_repo_map_generate output malformed\n' >&2
fi

prompt_ctx="$(octo_repo_map_context_for_prompt "$TMP_REPO" 300 "" 0)"
if [[ "$prompt_ctx" == *"Repository structural map"* && "$prompt_ctx" == *"computeWave3"* ]]; then
    PASS_COUNT=$((PASS_COUNT + 1))
    printf 'PASS: octo_repo_map_context_for_prompt returns framed map\n'
else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: octo_repo_map_context_for_prompt empty or malformed\n' >&2
fi

disabled_ctx="$(OCTOPUS_REPO_MAP=0 octo_repo_map_context_for_prompt "$TMP_REPO" 300 "" 0)"
assert_eq "octo_repo_map_context_for_prompt silent when OCTOPUS_REPO_MAP=0" "" "$disabled_ctx"

# ── 4. review.sh & council.sh minimal wiring & line-count guardrails ────────
review_lines="$(wc -l < "${PROJECT_ROOT}/scripts/lib/review.sh" | tr -d ' ')"
council_lines="$(wc -l < "${PROJECT_ROOT}/scripts/lib/council.sh" | tr -d ' ')"
if [[ "$review_lines" -le 3200 ]]; then
    PASS_COUNT=$((PASS_COUNT + 1))
    printf 'PASS: review.sh line count (%s <= 3200)\n' "$review_lines"
else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: review.sh line count exceeded (%s > 3200)\n' "$review_lines" >&2
fi
if [[ "$council_lines" -le 7100 ]]; then
    PASS_COUNT=$((PASS_COUNT + 1))
    printf 'PASS: council.sh line count (%s <= 7100)\n' "$council_lines"
else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: council.sh line count exceeded (%s > 7100)\n' "$council_lines" >&2
fi

# Verify council_write_summary_json uses distinct responding model families, real confidence, and writes council-latest.json
COUNCIL_TEST_OUT="$(
    set -euo pipefail
    source "${PROJECT_ROOT}/scripts/lib/council.sh"
    WORKSPACE_DIR="${TMP_REPO}/ws"
    COUNCIL_RUN_DIR="${TMP_REPO}/council-run"
    mkdir -p "$WORKSPACE_DIR" "$COUNCIL_RUN_DIR"
    COUNCIL_RUN_ID="council-test-1"
    COUNCIL_SESSION_ID="sess-wave3"
    COUNCIL_GOAL="decision"
    COUNCIL_DOMAIN="engineering"
    COUNCIL_STYLE="collaborative"
    COUNCIL_DEPTH="standard"
    COUNCIL_RESOLVED_MEMBERS="4"
    COUNCIL_BENCHMARK="off"
    COUNCIL_BENCHMARK_USED="false"
    COUNCIL_BENCHMARK_SNAPSHOT=""
    COUNCIL_BENCHMARK_FRESHNESS=""
    COUNCIL_MAX_COST="5.00"
    COUNCIL_ESTIMATED_COST="0.10"
    COUNCIL_PROVIDERS="codex,agy,claude"
    COUNCIL_EXECUTION_MODE="real"
    COUNCIL_SIMULATION_EXPLICIT="false"
    COUNCIL_RESEARCH_FIRST="false"
    COUNCIL_RESEARCH_ARTIFACT=""
    COUNCIL_CORPUS_MODE="off"
    COUNCIL_CORPUS_ROOT=""
    COUNCIL_CORPUS_ENTRY=""
    COUNCIL_PROVIDER_STATUS_JSON='{}'
    COUNCIL_IMPLEMENT="off"
    COUNCIL_WORKTREE="off"
    COUNCIL_FIXTURE=""
    COUNCIL_MEMBER_OVERRIDE_WARNING="false"
    COUNCIL_DIVERSITY_REPLACED="false"
    COUNCIL_DIVERSITY_WARNING=""
    COUNCIL_TASK="Verify consensus denominator"
    COUNCIL_PERSONAS="backend-architect,security-auditor,qa-engineer,strategy-analyst"
    COUNCIL_ROSTER_JSON='[{"persona":"p1","seat":"member","model_family":"gpt"},{"persona":"p2","seat":"member","model_family":"gpt"},{"persona":"p3","seat":"member","model_family":"gemini"},{"persona":"chair","seat":"chair","model_family":"claude"}]'
    COUNCIL_SEAT_RECORDS_JSON='[{"persona":"p1","seat":"member","status":"responded","model_family":"gpt","contribution":{"validation_result":"valid-unverified"}},{"persona":"p2","seat":"member","status":"responded","model_family":"gpt","contribution":{"validation_result":"valid-unverified"}},{"persona":"p3","seat":"member","status":"responded","model_family":"gemini","contribution":{"validation_result":"valid-unverified"}}]'
    COUNCIL_DISTINCT_MODEL_FAMILIES=2
    COUNCIL_DISTINCT_APPROVING_MODEL_FAMILIES=2
    COUNCIL_RESPONDING_MODEL_FAMILIES=" gpt gemini"
    COUNCIL_APPROVING_MODEL_FAMILIES="gpt gemini"
    COUNCIL_QUORUM_MET="true"
    COUNCIL_CHAIR_RESPONSE_RECEIVED="true"
    COUNCIL_CHAIR_FALLBACK_USED="false"
    COUNCIL_CHAIR_FALLBACK_PERSONA=""
    COUNCIL_IMPLEMENTATION_PLAN_WRITTEN="false"
    COUNCIL_GATE_A_APPROVED="false"
    COUNCIL_GATE_B_APPROVED="false"
    COUNCIL_IMPLEMENTATION_HANDOFF_JSON='null'
    COUNCIL_ABORTED_FOR_COST="false"
    COUNCIL_VETO_TRIGGERED="false"
    COUNCIL_VETO_SEVERITY=""
    COUNCIL_VETO_CONFIDENCE=""
    COUNCIL_VETO_REASON=""
    COUNCIL_VETO_SOURCE=""
    council_estimate_cost() { :; }
    council_scan_veto_artifacts() { :; }
    council_received_non_chair() { echo 3; }
    council_usage_summary_json() { echo null; }
    council_write_run_status() { :; }
    council_write_summary_json "completed"
    jq -r '[.consensus.agreeing, .consensus.total, (.consensus.max_confidence == 0.85)] | @tsv' "${COUNCIL_RUN_DIR}/summary.json"
)"
assert_eq "council summary uses distinct model families (2 not 3 seats) and computed confidence (0.85)" $'2\t2\ttrue' "$COUNCIL_TEST_OUT"

if [[ -f "${TMP_REPO}/ws/council-latest.json" ]]; then
    if (cd "$PROJECT_ROOT" && node --input-type=module -e '
        import fs from "node:fs";
        import { collectBandState, validateBandState } from "./scripts/band-state.mjs";
        const schema = JSON.parse(fs.readFileSync("./schemas/band-state.schema.json", "utf8"));
        const st = collectBandState({ env: {}, home: process.argv[1], stateDir: process.argv[1], sessionId: "sess-wave3" });
        const errs = validateBandState(st, schema);
        if (errs.length !== 0 || !st.consensus || st.consensus.source !== "council" || st.consensus.total !== 2) {
            console.error({ errs, consensus: st.consensus });
            process.exit(1);
        }
    ' "${TMP_REPO}/ws"); then
        PASS_COUNT=$((PASS_COUNT + 1))
        printf 'PASS: council-latest.json discovered by band-state.mjs and passes closed schema\n'
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        printf 'FAIL: council-latest.json failed band-state discovery/schema check\n' >&2
    fi
else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: council-latest.json was not written\n' >&2
fi

# Verify review_compute_consensus_json computes real consensus across normal/empty/degraded,
# separates categories in the same 5-line bucket, averages unrounded ratios, and fails closed on malformed input
REVIEW_CONSENSUS_TEST="$(
    set -euo pipefail
    source "${PROJECT_ROOT}/scripts/lib/review.sh"
    c_empty="$(review_compute_consensus_json '{"findings":[]}' '[]' 2 2)"
    c_normal="$(review_compute_consensus_json '{"findings":[{"file":"a.js","line":10,"confidence":0.9}]}' '[{"provider":"codex","findings":[{"file":"a.js","line":11}]},{"provider":"agy","findings":[{"file":"a.js","line":12}]}]' 2 2)"
    c_degraded="$(review_compute_consensus_json '{"findings":[{"file":"a.js","line":10,"confidence":0.8}]}' '[{"provider":"codex","findings":[{"file":"a.js","line":10}]}]' 3 1)"
    c_catsep="$(review_compute_consensus_json '{"findings":[{"file":"a.js","line":10,"category":"security","confidence":0.8},{"file":"a.js","line":12,"category":"performance","confidence":0.8}]}' '[{"provider":"codex","findings":[{"file":"a.js","line":11,"category":"security"}]},{"provider":"agy","findings":[{"file":"a.js","line":12,"category":"performance"}]}]' 2 2)"
    c_unrounded="$(review_compute_consensus_json '{"findings":[{"file":"a.js","line":10,"category":"security","confidence":0.8},{"file":"b.js","line":20,"category":"bug","confidence":0.8}]}' '[{"provider":"codex","findings":[{"file":"a.js","line":10,"category":"security"},{"file":"b.js","line":20,"category":"bug"}]},{"provider":"claude","findings":[{"file":"a.js","line":11,"category":"security"}]}]' 3 3)"
    c_badline="$(review_compute_consensus_json '{"findings":[{"file":"a.js","line":"not-a-line"}]}' '[]' 3 3)"
    c_badjson="$(review_compute_consensus_json '{not valid json' '[]' 3 3)"
    printf '%s|%s|%s|%s|%s|%s|%s\n' \
        "$(printf '%s' "$c_empty" | jq -r '"\(.consensus_level):\(.agreeing)/\(.total)"')" \
        "$(printf '%s' "$c_normal" | jq -r '"\(.consensus_level):\(.agreeing)/\(.total):\(.consensus_score == 0.9)"')" \
        "$(printf '%s' "$c_degraded" | jq -r '"\(.consensus_level):\(.agreeing)/\(.total):\(.consensus_score == 0.2667)"')" \
        "$(printf '%s' "$c_catsep" | jq -r '"\(.agreement_ratio == 0.5)"')" \
        "$(printf '%s' "$c_unrounded" | jq -r '"\(.agreement_ratio == 0.5):\(.consensus_score == 0.4)"')" \
        "$(printf '%s' "$c_badline" | jq -r '"\(.level):\(.agreement_ratio):\(.consensus_score):\(.agreeing)/\(.total):\(.gate_passed)"')" \
        "$(printf '%s' "$c_badjson" | jq -r '"\(.level):\(.agreement_ratio):\(.consensus_score):\(.agreeing)/\(.total):\(.gate_passed)"')"
)"
assert_eq "review_compute_consensus_json across empty/normal/degraded/category-sep/unrounded/malformed" \
    "confirmed:2/2|confirmed:2/2:true|needs-verification:1/3:true|true|true:true|unverified:0:0:0/0:false|unverified:0:0:0/0:false" \
    "$REVIEW_CONSENSUS_TEST"

# Verify review_write_latest_pointer writes atomic $WORKSPACE/review-latest.json discovered by band-state.mjs
REVIEW_WS="${TMP_REPO}/review-ws"
mkdir -p "$REVIEW_WS"
(
    set -euo pipefail
    source "${PROJECT_ROOT}/scripts/lib/review.sh"
    WORKSPACE_DIR="$REVIEW_WS"
    CLAUDE_CODE_SESSION_ID="sess-review-w3"
    c_json="$(review_compute_consensus_json '{"findings":[{"file":"a.js","line":10,"category":"security","confidence":0.9}]}' '[{"provider":"codex","findings":[{"file":"a.js","line":11,"category":"security"}]},{"provider":"agy","findings":[{"file":"a.js","line":12,"category":"security"}]}]' 2 2)"
    review_write_latest_pointer "$c_json" "review-run-42" "${REVIEW_WS}/review-findings-42.json"
)
if [[ -f "${REVIEW_WS}/review-latest.json" ]]; then
    if (cd "$PROJECT_ROOT" && node --input-type=module -e '
        import fs from "node:fs";
        import { collectBandState, validateBandState } from "./scripts/band-state.mjs";
        const schema = JSON.parse(fs.readFileSync("./schemas/band-state.schema.json", "utf8"));
        const raw = JSON.parse(fs.readFileSync(process.argv[1] + "/review-latest.json", "utf8"));
        if (raw.session_id !== "sess-review-w3" || raw.run_id !== "review-run-42" || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$/.test(raw.generated_at)) {
            console.error("bad pointer metadata", raw);
            process.exit(1);
        }
        const st = collectBandState({ env: {}, home: process.argv[1], stateDir: process.argv[1], sessionId: "sess-review-w3" });
        const errs = validateBandState(st, schema);
        if (errs.length !== 0 || !st.consensus || st.consensus.source !== "review" || st.consensus.agreement_ratio !== 1) {
            console.error({ errs, consensus: st.consensus });
            process.exit(1);
        }
    ' "$REVIEW_WS"); then
        PASS_COUNT=$((PASS_COUNT + 1))
        printf 'PASS: review-latest.json discovered by band-state.mjs and passes closed schema\n'
    else
        FAIL_COUNT=$((FAIL_COUNT + 1))
        printf 'FAIL: review-latest.json failed band-state discovery/schema check\n' >&2
    fi
else
    FAIL_COUNT=$((FAIL_COUNT + 1))
    printf 'FAIL: review-latest.json was not written\n' >&2
fi

# Verify review_extract_diff_focus_paths handles Git-quoted paths, renames, /dev/null, and skip patterns
DIFF_FOCUS_OUT="$(
    set -euo pipefail
    source "${PROJECT_ROOT}/scripts/lib/review.sh"
    printf '%s\n' \
        'diff --git "a/src/caf\303\251.js" "b/src/caf\303\251.js"' \
        '--- "a/src/caf\303\251.js"' \
        '+++ "b/src/caf\303\251.js"' \
        '@@ -1 +1 @@' \
        '-old' \
        '+new' \
        'diff --git a/vendor/skip.js b/vendor/skip.js' \
        '--- a/vendor/skip.js' \
        '+++ b/vendor/skip.js' \
        '@@ -1 +1 @@' \
        '+skip' \
        'diff --git a/src/removed.js b/src/removed.js' \
        'deleted file mode 100644' \
        '--- a/src/removed.js' \
        '+++ /dev/null' \
        'diff --git a/old name.js b/new name.js' \
        'similarity index 100%' \
        'rename from old name.js' \
        'rename to new name.js' \
        | review_extract_diff_focus_paths $'vendor/\n*.lock'
)"
assert_eq "review_extract_diff_focus_paths decodes Git-quoted UTF-8, renames, skips /dev/null and skip patterns" \
    "src/café.js,new name.js" \
    "$DIFF_FOCUS_OUT"

printf '\nSummary: %d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
[[ "$FAIL_COUNT" -eq 0 ]]
