#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Council verdict starter summary selection"

fixture="$TEST_TMP_DIR"
selected="$fixture/requested run/summary.json"
newer="$fixture/newer run/summary.json"
mkdir -p "$(dirname "$selected")" "$(dirname "$newer")"
printf '%s\n' '{"command":"council","run_id":"requested","status":"partial","quorum":{"met":false},"seats":[]}' > "$selected"
printf '%s\n' '{"command":"council","run_id":"newer","status":"completed","quorum":{"met":true},"seats":[]}' > "$newer"
touch -t 202001010000 "$selected"
printf '%s\n' '{"command":"debate","run_id":"wrong","status":"completed","quorum":{"met":true},"seats":[]}' > "$fixture/wrong.json"
printf '%s\n' '{"command":"council"' > "$fixture/malformed.json"
cat "$selected" "$newer" > "$fixture/multiple.json"

for host in skills codex-skills; do
    skill="$PROJECT_ROOT/$host/octopus-starter-pack/council-verdicts/SKILL.md"
    recipe="$fixture/read-$host.sh"

    test_case "$host gives an explicit summary priority over a newer run"
    awk '/^## Read the selected summary$/ { section = 1 }
         section && /^```bash$/ { code = 1; next }
         code && /^```$/ { exit }
         code { print }' "$skill" > "$recipe"
    if grep -Fq 'Use the `summary.json` path supplied by the user, even if another run is newer.' "$skill" &&
       [[ -s "$recipe" ]] &&
       summary="$(COUNCIL_SUMMARY_PATH="$selected" bash "$recipe")" &&
       jq -e '.run_id == "requested" and .quorum.met == false' <<< "$summary" >/dev/null; then
        test_pass
    else
        test_fail "the supplied run did not control the verdict"
    fi

    for unavailable in missing wrong malformed multiple; do
        test_case "$host rejects $unavailable evidence without selecting a different run"
        if [[ -s "$recipe" ]] &&
           ! COUNCIL_SUMMARY_PATH="$fixture/$unavailable.json" bash "$recipe" > "$fixture/output" 2> "$fixture/error" &&
           [[ ! -s "$fixture/output" && -s "$fixture/error" ]]; then
            test_pass
        else
            test_fail "an invalid selection did not stop the workflow"
        fi
    done
done

test_summary
