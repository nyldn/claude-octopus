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
assert_eq "score clamps confidence > 1.0" "0.7500" "$(octo_consensus_score 3 4 1.8)"
assert_eq "score handles total=0" "0.0000" "$(octo_consensus_score 2 0 0.9)"
assert_eq "score handles non-numeric conf" "0.0000" "$(octo_consensus_score 3 4 nope)"

assert_rc "gate default 75% passes at 3/4" 0 octo_consensus_gate_pass 3 4
assert_rc "gate default 75% fails at 2/3" 1 octo_consensus_gate_pass 2 3
assert_rc "gate custom 66% passes at 2/3" 0 octo_consensus_gate_pass 2 3 66
assert_rc "gate fails at 0/0" 1 octo_consensus_gate_pass 0 0
assert_rc "gate default 75% passes at 4/4" 0 octo_consensus_gate_pass 4 4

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

printf '\nSummary: %d passed, %d failed\n' "$PASS_COUNT" "$FAIL_COUNT"
[[ "$FAIL_COUNT" -eq 0 ]]
