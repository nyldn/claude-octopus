#!/usr/bin/env bash
# Fixture variables are consumed by sourced runtime code.
# shellcheck disable=SC2034
set -euo pipefail

SCRIPT_DIR="$(CDPATH='' cd -P -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/test-flow-state-api.sh"

if [[ "${1:-}" != --c4-group ]]; then
    run_groups 'feature-disclosure
        intent-contract-allocation
        intent-contract-skill' "$@"
fi

group_name=$2
prepare_group "$3"
shift 3
set +uo pipefail

case "$group_name" in
feature-disclosure)
# Unit tests for progressive feature disclosure (manifest + consent ledger).

set -euo pipefail

# features.sh resolves paths with `cd -P && pwd` (physical, symlinks resolved).
# Matching that here, not `cd && pwd` (logical), avoids a false mismatch on a
# symlinked checkout (e.g. macOS /tmp -> /private/tmp).
SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Feature disclosure"

FEATURES_LIB="$PROJECT_ROOT/scripts/lib/features.sh"
MANIFEST="$PROJECT_ROOT/config/features.json"

# Isolate the ledger. Without this every assertion below reads the developer's
# real ~/.claude-octopus/state.json and the suite passes or fails according to
# which features they happen to have enabled.
export OCTOPUS_STATE_DIR="$TEST_TMP_DIR/feature-state"
mkdir -p "$OCTOPUS_STATE_DIR"

# Provider CLIs the manifest prereqs probe. The runner has neither claude nor
# codex, so without stubs every feature is prereq-blocked, actionable_count is 0,
# and the advisory emits no directive at all — which passed locally and failed on
# CI. Stub them for the whole suite so offers exist regardless of host. The one
# case that asserts prereq-blocking sets its own PATH and so is unaffected.
PREREQ_BIN="$TEST_TMP_DIR/prereq-bin"
mkdir -p "$PREREQ_BIN"
for _cli in claude codex agy; do
    printf '#!/usr/bin/env bash\nexit 0\n' > "$PREREQ_BIN/$_cli"
    chmod +x "$PREREQ_BIN/$_cli"
done
export PATH="$PREREQ_BIN:$PATH"

reset_ledger() {
    rm -rf "$OCTOPUS_STATE_DIR"
    mkdir -p "$OCTOPUS_STATE_DIR"
    printf '%s\n' "${1:-\{\}}" > "$OCTOPUS_STATE_DIR/state.json"
}

test_case "features.sh has valid bash syntax"
if bash -n "$FEATURES_LIB"; then
    test_pass
else
    test_fail "features.sh has syntax errors"
fi

test_case "manifest is valid JSON with a features array"
if jq -e '.features | type == "array" and length > 0' "$MANIFEST" >/dev/null; then
    test_pass
else
    test_fail "config/features.json is not a non-empty features array"
fi

test_case "every manifest entry declares the common required fields"
missing=$(jq -r '
    .features[]
    | select((.id? | not) or (.added_in? | not) or (.key? | not)
             or (.title? | not) or (.prereq? | not) or (.decision? | not))
    | .id // "<no id>"' "$MANIFEST")
if [[ -z "$missing" ]]; then
    test_pass
else
    test_fail "manifest entries missing common fields: $missing"
fi

# The two shapes are not interchangeable. A decision=required entry with no
# choices would raise a question the picker cannot answer; a decision=none entry
# with no description is undocumented.
test_case "decision=required entries carry a question and at least two choices"
bad=$(jq -r '
    .features[] | select(.decision == "required")
    | select((.question? | not) or ((.choices // []) | length) < 2)
    | .id' "$MANIFEST")
if [[ -z "$bad" ]]; then
    test_pass
else
    test_fail "decision=required entries lacking question/choices: $bad"
fi

test_case "decision=none entries carry a description and never a question"
bad=$(jq -r '
    .features[] | select(.decision == "none")
    | select((.description? | not) or (.question? != null))
    | .id' "$MANIFEST")
if [[ -z "$bad" ]]; then
    test_pass
else
    test_fail "decision=none entries malformed: $bad"
fi

test_case "decision is one of required or none"
bad=$(jq -r '.features[] | select(.decision != "required" and .decision != "none") | .id' "$MANIFEST")
if [[ -z "$bad" ]]; then
    test_pass
else
    test_fail "unknown decision value on: $bad"
fi

# Every choice must be reachable: AskUserQuestion allows at most 4 options.
test_case "no feature declares more than four choices"
bad=$(jq -r '.features[] | select(((.choices // []) | length) > 4) | .id' "$MANIFEST")
if [[ -z "$bad" ]]; then
    test_pass
else
    test_fail "AskUserQuestion caps options at 4; over-long: $bad"
fi

test_case "each feature default is one of its own declared choices"
bad=$(jq -r '
    .features[] | select(((.choices // []) | length) > 0)
    | . as $f
    | select(([$f.choices[].value] | index($f.default)) == null)
    | .id' "$MANIFEST")
if [[ -z "$bad" ]]; then
    test_pass
else
    test_fail "default not among choices for: $bad"
fi

# Manifest/reality drift guard: a feature whose env key was renamed would
# silently set a variable nothing reads. Every declared key must appear in the
# codebase outside the manifest itself.
test_case "every manifest env key appears in the codebase"
orphans=""
while IFS= read -r key; do
    [[ -n "$key" ]] || continue
    if ! grep -rq --include="*.sh" --include="*.md" -- "$key" \
        "$PROJECT_ROOT/scripts" "$PROJECT_ROOT/hooks" "$PROJECT_ROOT/commands" 2>/dev/null; then
        orphans="$orphans $key"
    fi
done < <(jq -r '.features[].key' "$MANIFEST")
if [[ -z "$orphans" ]]; then
    test_pass
else
    test_fail "manifest keys not referenced anywhere:$orphans"
fi

test_case "every manifest prereq resolves to a real check"
bad=""
while IFS= read -r prereq; do
    [[ -n "$prereq" ]] || continue
    if ! bash -c "source '$FEATURES_LIB'; octo_features_prereq_ok '$prereq'" >/dev/null 2>&1; then
        # A prereq can legitimately fail (CLI absent). Distinguish "unknown
        # check" from "check ran and said no" by probing the case arm directly.
        if ! grep -q "^        ${prereq})" "$FEATURES_LIB" \
           && ! grep -q "^        [a-z|-]*${prereq}[a-z|-]*)" "$FEATURES_LIB"; then
            bad="$bad $prereq"
        fi
    fi
done < <(jq -r '.features[].prereq' "$MANIFEST")
if [[ -z "$bad" ]]; then
    test_pass
else
    test_fail "manifest prereqs with no matching check:$bad"
fi

test_case "unknown prereq fails closed"
if bash -c "source '$FEATURES_LIB'; octo_features_prereq_ok 'no-such-check'" 2>/dev/null; then
    test_fail "unknown prereq should fail closed, not open"
else
    test_pass
fi

test_case "manifest resolves when sourced from an unrelated cwd"
resolved=$(cd / && bash -c "source '$FEATURES_LIB'; octo_features_manifest")
if [[ "$resolved" == "$MANIFEST" ]]; then
    test_pass
else
    test_fail "expected $MANIFEST, resolved $resolved"
fi

# CLAUDE_PLUGIN_ROOT frequently points at a stale plugin cache directory for an
# uninstalled version. Disclosure must fall back rather than go silently dead.
test_case "stale CLAUDE_PLUGIN_ROOT falls back to the repo manifest"
resolved=$(CLAUDE_PLUGIN_ROOT="$TEST_TMP_DIR/does-not-exist-9.0.0" \
    bash -c "source '$FEATURES_LIB'; octo_features_manifest")
if [[ "$resolved" == "$MANIFEST" ]]; then
    test_pass
else
    test_fail "stale plugin root should fall back; got $resolved"
fi

test_case "watermark seeds from the pre-existing last_seen_version"
reset_ledger '{"last_seen_version":"9.55.0","model_defaults_v2":"accepted"}'
w=$(bash -c "source '$FEATURES_LIB'; octo_features_seed_watermark; octo_features_watermark")
if [[ "$w" == "9.55.0" ]]; then
    test_pass
else
    test_fail "expected watermark 9.55.0, got '$w'"
fi

test_case "seeding preserves the model_defaults_v2 consent record"
if jq -e '.model_defaults_v2 == "accepted"' "$OCTOPUS_STATE_DIR/state.json" >/dev/null; then
    test_pass
else
    test_fail "seeding the watermark must not disturb existing consent records"
fi

# Backfill bounds the launch offer. Features that predate the watermark must not
# be offered, or every upgrading user is handed the entire history at once.
test_case "only backfill entries and post-watermark features are offered"
reset_ledger '{"last_seen_version":"9.55.0"}'
ids=$(bash -c "source '$FEATURES_LIB'; octo_features_seed_watermark; octo_features_offerable_ids" | sort | tr '\n' ' ')
expected=$(jq -r '.features[] | select(.backfill == true) | .id' "$MANIFEST" | sort | tr '\n' ' ')
if [[ "$ids" == "$expected" ]]; then
    test_pass
else
    test_fail "offered [$ids], expected backfill set [$expected]"
fi

# Tested against a synthetic manifest rather than a real feature id. Pinning this
# to a shipped feature made the test rot the moment that feature's backfill or
# decision classification changed, and it then failed for a reason unrelated to
# the watermark gate it exists to protect.
test_case "a pre-watermark feature is never offered"
reset_ledger '{"last_seen_version":"9.55.0"}'
watermark_fixture="$TEST_TMP_DIR/watermark-manifest.json"
cat > "$watermark_fixture" <<'FIXTURE'
{
  "schema": "features_v1",
  "features": [
    {
      "id": "below-watermark-probe",
      "added_in": "9.52.0",
      "backfill": false,
      "decision": "required",
      "title": "Below the watermark",
      "question": "Should this ever be asked?",
      "key": "OCTOPUS_BELOW_WATERMARK_PROBE",
      "default": "0",
      "prereq": "none",
      "choices": [
        { "value": "1", "label": "Yes", "description": "enabled" },
        { "value": "0", "label": "No", "description": "disabled" }
      ]
    },
    {
      "id": "above-watermark-probe",
      "added_in": "9.56.0",
      "backfill": false,
      "decision": "required",
      "title": "Above the watermark",
      "question": "Should this be asked?",
      "key": "OCTOPUS_ABOVE_WATERMARK_PROBE",
      "default": "0",
      "prereq": "none",
      "choices": [
        { "value": "1", "label": "Yes", "description": "enabled" },
        { "value": "0", "label": "No", "description": "disabled" }
      ]
    }
  ]
}
FIXTURE
ids=$(OCTOPUS_FEATURES_MANIFEST="$watermark_fixture" bash -c "source '$FEATURES_LIB'; octo_features_seed_watermark; octo_features_offerable_ids")
# The above-watermark twin proves the gate discriminates rather than suppressing
# everything, which a bare "not offered" assertion would not catch.
if ! grep -qx "below-watermark-probe" <<< "$ids" && grep -qx "above-watermark-probe" <<< "$ids"; then
    test_pass
else
    test_fail "watermark gate wrong: a non-backfill feature added at 9.52.0 must not be offered at watermark 9.55.0, and one added at 9.56.0 must be; got [$ids]"
fi

test_case "a recorded choice is sticky across repeated sessions"
reset_ledger '{"last_seen_version":"9.55.0"}'
out=$(bash -c "
    source '$FEATURES_LIB'
    octo_features_seed_watermark
    octo_features_record fable5-routing off 9.57.0
    for _ in 1 2 3; do octo_features_offerable_ids; done
")
if ! grep -qx "fable5-routing" <<< "$out"; then
    test_pass
else
    test_fail "choosing a policy, including the default, must stop the question"
fi

# Choosing "off" is a real answer, not an absence of one. If it did not stick,
# every upgrade would re-ask the user who already said no.
test_case "choosing the default value still records and still sticks"
if [[ "$(bash -c "source '$FEATURES_LIB'; octo_features_decision fable5-routing")" == "off" ]]; then
    test_pass
else
    test_fail "the default choice must be recorded like any other"
fi

test_case "a recorded policy reads back through octo_features_choice"
reset_ledger '{"last_seen_version":"9.55.0"}'
out=$(bash -c "
    source '$FEATURES_LIB'
    octo_features_record fable5-routing escalate-reviews 9.57.0
    octo_features_choice fable5-routing
")
if [[ "$out" == "escalate-reviews" ]]; then
    test_pass
else
    test_fail "expected escalate-reviews, got '$out'"
fi

test_case "an unanswered feature resolves to its manifest default"
reset_ledger '{"last_seen_version":"9.55.0"}'
out=$(bash -c "source '$FEATURES_LIB'; octo_features_choice fable5-routing")
if [[ "$out" == "off" ]]; then
    test_pass
else
    test_fail "expected the manifest default 'off', got '$out'"
fi

# Derived from the manifest rather than naming ids, so reclassifying a feature
# cannot silently narrow what this covers.
test_case "silent features are never raised however new they are"
reset_ledger '{"last_seen_version":"9.0.0"}'
out=$(bash -c "source '$FEATURES_LIB'; octo_features_seed_watermark; octo_features_offerable_ids")
silent_ids=$(jq -r '.features[] | select(.decision == "none") | .id' "$MANIFEST")
if [[ -z "$silent_ids" ]]; then
    test_fail "manifest has no decision=none feature, so this invariant is untested — add one or delete this case"
else
    leaked=""
    while IFS= read -r sid; do
        [[ -n "$sid" ]] || continue
        grep -qx "$sid" <<< "$out" && leaked="$leaked $sid"
    done <<< "$silent_ids"
    if [[ -z "$leaked" ]]; then
        test_pass
    else
        test_fail "decision=none features must never be prompted, but these were:$leaked"
    fi
fi

test_case "only decision=required features are ever offered"
required=$(jq -r '.features[] | select(.decision == "required") | .id' "$MANIFEST" | sort)
offered=$(bash -c "source '$FEATURES_LIB'; octo_features_seed_watermark; octo_features_offerable_ids" | sort)
if [[ "$offered" == "$required" ]]; then
    test_pass
else
    test_fail "offered [$offered] should equal the decision=required set [$required]"
fi

test_case "env key overrides a recorded policy"
reset_ledger '{"last_seen_version":"9.55.0"}'
out=$(bash -c "
    source '$FEATURES_LIB'
    octo_features_record fable5-routing off 9.57.0
    OCTOPUS_FABLE5_ROUTING=escalate octo_features_choice fable5-routing
")
if [[ "$out" == "escalate" ]]; then
    test_pass
else
    test_fail "env override should win, got '$out'"
fi

test_case "an invalid env value falls back to the recorded policy"
out=$(bash -c "
    source '$FEATURES_LIB'
    OCTOPUS_FABLE5_ROUTING=nonsense octo_features_choice fable5-routing
")
if [[ "$out" == "off" ]]; then
    test_pass
else
    test_fail "a bogus env value must not become the policy, got '$out'"
fi

test_case "recording a value outside the declared choices is rejected"
reset_ledger '{"last_seen_version":"9.55.0"}'
if bash -c "source '$FEATURES_LIB'; octo_features_record fable5-routing maybe 9.57.0" 2>/dev/null; then
    test_fail "record must validate against the feature's own choices"
else
    test_pass
fi

# Anti-nagware: a corrupt or unwritable ledger must make disclosure go quiet,
# never loop. A ledger read failure that returned "nothing decided" while writes
# also failed would re-offer every feature every session forever.
test_case "corrupt ledger yields zero actionable features rather than looping"
reset_ledger 'NOT VALID JSON {'
n=$(bash -c "source '$FEATURES_LIB'; octo_features_actionable_count")
if [[ "$n" == "0" ]]; then
    test_pass
else
    test_fail "corrupt ledger should report 0 actionable, got '$n'"
fi

test_case "missing jq reports unavailable instead of erroring"
fake_bin="$TEST_TMP_DIR/nojq"
mkdir -p "$fake_bin"
if PATH="$fake_bin" bash -c "source '$FEATURES_LIB'; octo_features_available" 2>/dev/null; then
    test_fail "without jq the library must report unavailable"
else
    test_pass
fi

test_case "reoffer_at above the chosen version re-opens the question"
reset_ledger '{"last_seen_version":"9.55.0"}'
tmp_manifest="$TEST_TMP_DIR/reoffer-manifest.json"
jq '(.features[] | select(.id == "fable5-routing")) |= (. + {reoffer_at: "9.60.0"})' \
    "$MANIFEST" > "$tmp_manifest"
out=$(OCTOPUS_FEATURES_MANIFEST="$tmp_manifest" bash -c "
    source '$FEATURES_LIB'
    octo_features_seed_watermark
    octo_features_record fable5-routing off 9.57.0
    octo_features_offerable_ids
")
if grep -qx "fable5-routing" <<< "$out"; then
    test_pass
else
    test_fail "reoffer_at 9.60.0 above a 9.57.0 choice should re-open the question"
fi

test_case "reoffer_at at or below the chosen version stays suppressed"
reset_ledger '{"last_seen_version":"9.55.0"}'
tmp_manifest2="$TEST_TMP_DIR/reoffer-equal-manifest.json"
jq '(.features[] | select(.id == "fable5-routing")) |= (. + {reoffer_at: "9.57.0"})' \
    "$MANIFEST" > "$tmp_manifest2"
out=$(OCTOPUS_FEATURES_MANIFEST="$tmp_manifest2" bash -c "
    source '$FEATURES_LIB'
    octo_features_seed_watermark
    octo_features_record fable5-routing off 9.57.0
    octo_features_offerable_ids
")
if ! grep -qx "fable5-routing" <<< "$out"; then
    test_pass
else
    test_fail "reoffer_at equal to the chosen version must not re-ask"
fi

test_case "actionable count excludes features whose prereq is missing"
reset_ledger '{"last_seen_version":"9.55.0"}'
empty_bin="$TEST_TMP_DIR/empty-bin"
mkdir -p "$empty_bin"
# Keep bash, jq and the coreutils the library calls reachable while hiding the
# provider CLIs the manifest prereqs look for. Those live in package-manager
# prefixes (/opt/homebrew/bin, ~/.local/bin), never in /bin or /usr/bin, so the
# system paths can stay on PATH without defeating the test.
jq_dir="$(dirname "$(command -v jq)")"
n=$(PATH="$empty_bin:/bin:/usr/bin:$jq_dir" bash -c "source '$FEATURES_LIB'; octo_features_seed_watermark; octo_features_actionable_count")
total=$(bash -c "source '$FEATURES_LIB'; octo_features_offerable_ids" | grep -c . || true)
if [[ "$n" -lt "$total" ]]; then
    test_pass
else
    test_fail "with provider CLIs hidden, actionable ($n) should be below offerable ($total)"
fi

# ── Non-invasive SessionStart disclosure ─────────────────────────────────────
# Upgrade and first-run notices are user-visible system messages. They must not
# inject model context, call AskUserQuestion, or take over an unrelated prompt.

ADVISORY_HOOK="$PROJECT_ROOT/hooks/version-advisory.sh"
MEMORY_HOOK="$PROJECT_ROOT/hooks/session-start-memory.sh"

# Run the advisory hook against an isolated state dir that looks like an upgrade.
advisory() {
    local state="$1"; shift
    # Reset only last_seen_version so the hook sees an upgrade again. Overwriting
    # the whole file would also wipe features_prompt_attempts, and the budget
    # cases below would then never accumulate a count.
    if [[ -f "$state/state.json" ]]; then
        jq '.last_seen_version = "9.55.0"' "$state/state.json" > "$state/state.tmp" \
            && mv "$state/state.tmp" "$state/state.json"
    else
        printf '{"last_seen_version":"9.55.0"}\n' > "$state/state.json"
    fi
    touch "$state/.setup-complete"
    env "$@" OCTOPUS_STATE_DIR="$state" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
        bash "$ADVISORY_HOOK" 2>/dev/null | jq -r '.systemMessage // .hookSpecificOutput.additionalContext // empty' 2>/dev/null
}

test_case "upgrade advisory is a user-visible system message"
adv_state="$TEST_TMP_DIR/adv-a"; mkdir -p "$adv_state"
printf '{"last_seen_version":"9.55.0"}\n' > "$adv_state/state.json"
touch "$adv_state/.setup-complete"
raw=$(env -u CI -u OCTOPUS_NON_INTERACTIVE -u CLAUDE_CODE_REMOTE \
    OCTOPUS_STATE_DIR="$adv_state" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
    bash "$ADVISORY_HOOK" 2>/dev/null)
out=$(jq -r '.systemMessage // empty' <<<"$raw")
if grep -q "Claude Octopus updated" <<<"$out" && jq -e 'has("systemMessage") and (has("hookSpecificOutput") | not)' <<<"$raw" >/dev/null; then
    test_pass
else
    test_fail "expected a systemMessage-only advisory, got: $(head -5 <<<"$raw")"
fi

test_case "upgrade advisory never directs the model to act"
if ! grep -qE "AskUserQuestion|Before doing anything else|OCTOPUS-NEW-FEATURES" <<<"$out" \
   && grep -q "/octo:whats-new" <<<"$out"; then
    test_pass
else
    test_fail "advisory should be a passive explicit-command pointer: $(head -5 <<<"$out")"
fi

test_case "upgrade advisory records the version after one notice"
if jq -e --arg v "$(jq -r .version "$PROJECT_ROOT/.claude-plugin/plugin.json")" '.last_seen_version == $v' "$adv_state/state.json" >/dev/null; then
    test_pass
else
    test_fail "last_seen_version was not advanced"
fi

test_case "second SessionStart is silent after the upgrade notice"
second=$(env OCTOPUS_STATE_DIR="$adv_state" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$ADVISORY_HOOK" 2>/dev/null)
if [[ -z "$second" ]]; then
    test_pass
else
    test_fail "upgrade advisory repeated: $second"
fi

test_case "non-interactive upgrades also avoid model directives"
adv_state="$TEST_TMP_DIR/adv-ci"; mkdir -p "$adv_state"
out=$(advisory "$adv_state" CI=1)
if ! grep -qE "AskUserQuestion|OCTOPUS-NEW-FEATURES" <<<"$out"; then
    test_pass
else
    test_fail "CI run received a model directive: $(head -5 <<<"$out")"
fi

test_case "remote upgrades also avoid model directives"
adv_state="$TEST_TMP_DIR/adv-remote"; mkdir -p "$adv_state"
out=$(advisory "$adv_state" -u CI CLAUDE_CODE_REMOTE=true)
if ! grep -qE "AskUserQuestion|OCTOPUS-NEW-FEATURES" <<<"$out"; then
    test_pass
else
    test_fail "remote run received a model directive"
fi

test_case "a newer plugin version resets the prompt budget"
reset_ledger '{"features_prompt_version":"9.0.0","features_prompt_attempts":99}'
if bash -c "source '$FEATURES_LIB'; octo_features_prompt_allowed 9.57.0"; then
    test_pass
else
    test_fail "a version bump should hand out a fresh budget"
fi

test_case "the budget is not reset by the same version"
reset_ledger '{"features_prompt_version":"9.57.0","features_prompt_attempts":99}'
if ! bash -c "source '$FEATURES_LIB'; octo_features_prompt_allowed 9.57.0"; then
    test_pass
else
    test_fail "an exhausted budget must stay exhausted within a version"
fi

test_case "prompt manifest is tab-separated id/title/description"
reset_ledger '{"last_seen_version":"9.55.0"}'
# sed -n 1p rather than head -1: head closes the pipe after one line, which
# SIGPIPEs the producer and, under pipefail, aborts the suite with 141.
line=$(bash -c "source '$FEATURES_LIB'; octo_features_seed_watermark; octo_features_prompt_manifest" | sed -n 1p)
if [[ "$(awk -F'\t' '{print NF}' <<<"$line")" == "3" ]]; then
    test_pass
else
    test_fail "expected 3 tab-separated fields, got: $line"
fi

# The first-run welcome claimed to trigger setup via additionalContext while only
# echoing bare text, which SessionStart does not accept as context.
test_case "first-run welcome is a user-visible system message"
fr_home="$TEST_TMP_DIR/firstrun-home"
rm -rf "$fr_home"; mkdir -p "$fr_home"
out=$(env "HOME=${fr_home}" "CLAUDE_PLUGIN_ROOT=${PROJECT_ROOT}" bash "$MEMORY_HOOK" </dev/null 2>/dev/null)
if printf '%s' "$out" | jq -e 'has("systemMessage") and (has("hookSpecificOutput") | not)' >/dev/null 2>&1; then
    test_pass
else
    test_fail "first-run must emit systemMessage only, got: $(printf '%s' "$out" | head -2)"
fi

test_case "first-run offers setup without directing model action"
message=$(printf '%s' "$out" | jq -r '.systemMessage // empty' 2>/dev/null)
if grep -qi "octo:setup" <<<"$message" && ! grep -qiE "invoke|before doing anything|auto-run" <<<"$message"; then
    test_pass
else
    test_fail "the welcome must passively offer setup: $message"
fi

test_case "first-run stays silent on the second session"
out2=$(env "HOME=${fr_home}" "CLAUDE_PLUGIN_ROOT=${PROJECT_ROOT}" bash "$MEMORY_HOOK" </dev/null 2>/dev/null)
if ! grep -qi "Welcome to Claude Octopus" <<<"$out2"; then
    test_pass
else
    test_fail "the welcome must not repeat once the setup marker exists"
fi

test_summary
;;

intent-contract-allocation)
# Contract tests for the agency-triad allocation folded into skill-intent-contract
# (issue #700).
#
# #700 asked for a standalone pre-workflow skill. After narrowing, what remained
# was a three-question elicitation plus one rule — which duplicates a question
# skill-intent-contract already asks, in the place #700 wanted it asked. It was
# folded in rather than shipped as a 59th skill competing for discovery.
#
# The risk rubric is in scope and not deferred: the repo classifies complexity
# (estimate_complexity) and uncertainty (classify_cynefin) but nothing anywhere
# classifies risk, so the intermediate-risk rule would have no input without it.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "intent-contract agency allocation (issue #700)"

CLAUDE_SKILL="$PROJECT_ROOT/.claude/skills/skill-intent-contract/SKILL.md"
CODEX_SKILL="$PROJECT_ROOT/skills/skill-intent-contract/SKILL.md"
INTENT_SKILLS=("$CLAUDE_SKILL" "$CODEX_SKILL")
SKILL="$CLAUDE_SKILL"
META_CONTRACTS="$PROJECT_ROOT/tests/unit/test-workflow-meta-contracts.sh"
ORCHESTRATE="$PROJECT_ROOT/scripts/orchestrate.sh"

test_case "both intent-contract skill sources exist"
if [[ -f "$CLAUDE_SKILL" && -f "$CODEX_SKILL" ]]; then
    test_pass
else
    test_fail "missing $SKILL"
    test_summary
    exit 1
fi

# The description is one of six strings locked verbatim by
# test-workflow-meta-contracts.sh. The fold is only cheap because the body is
# unpinned; changing the description breaks a pinned contract.
test_case "the pinned description is unchanged"
pinned=$(grep -o "skill-intent-contract|[^']*" "$META_CONTRACTS" | head -1 | cut -d'|' -f2-)
actual=$(sed -n 's/^description: *"\{0,1\}\(.*\)"\{0,1\}$/\1/p' "$SKILL" | head -1 | sed 's/"$//')
if [[ -n "$pinned" && "$actual" == "$pinned" ]]; then
    test_pass
else
    test_fail "description drifted from the pinned contract. pinned='$pinned' actual='$actual'"
fi

# The triad is the whole contribution. One axis cannot express "AI takes
# initiative, human keeps decision rights", which is the allocation the cited
# Lubars & Tan finding says people actually want.
test_case "all three agency dimensions are elicited separately"
missing=""
for dim in "initiative" "control" "decision rights"; do
    grep -qi "$dim" "$SKILL" || missing="$missing; $dim"
done
if [[ -z "$missing" ]]; then
    test_pass
else
    test_fail "agency triad incomplete, missing:${missing}"
fi

# An allocation that does not resolve to a real setting is prose. These four are
# the values orchestrate.sh actually branches on.
test_case "the triad resolves to the four real AUTONOMY_MODE values"
missing=""
for mode in "supervised" "semi-autonomous" "loop-until-approved" "autonomous"; do
    grep -q -- "$mode" "$SKILL" || missing="$missing; $mode"
done
if [[ -z "$missing" ]]; then
    test_pass
else
    test_fail "must map onto the real AUTONOMY_MODE values, missing:${missing}"
fi

# Guards against the mapping drifting away from the implementation.
test_case "those four values still match orchestrate.sh"
missing=""
for mode in "supervised" "semi-autonomous" "loop-until-approved" "autonomous"; do
    grep -q "\"$mode\"" "$ORCHESTRATE" || missing="$missing; $mode"
done
if [[ -z "$missing" ]]; then
    test_pass
else
    test_fail "AUTONOMY_MODE values drifted in orchestrate.sh, missing:${missing} — update the skill to match"
fi

test_case "runtime rejects contract-only and unsupported AUTONOMY_MODE values"
set +e
not_applicable_output=$("$ORCHESTRATE" --autonomy not-applicable status 2>&1)
not_applicable_rc=$?
unknown_output=$("$ORCHESTRATE" --autonomy unexpected-mode status 2>&1)
unknown_rc=$?
set -e
if [[ "$not_applicable_rc" -eq 64 && "$unknown_rc" -eq 64 ]] &&
   grep -q 'contract-only sentinel' "$CLAUDE_SKILL" &&
   grep -q 'contract-only sentinel' "$CODEX_SKILL" &&
   grep -q 'must not be passed to the workflow engine' "$CLAUDE_SKILL" &&
   grep -q 'must not be passed to the workflow engine' "$CODEX_SKILL" &&
   grep -q 'contract-only' <<< "$not_applicable_output" &&
   grep -q 'Unsupported AUTONOMY_MODE' <<< "$unknown_output" &&
   ! grep -q '"autonomous"|\*' "$ORCHESTRATE"; then
    test_pass
else
    test_fail "not-applicable and unknown modes must fail closed before workflow execution"
fi

test_case "states where collapsing the triad onto one mode loses information"
if grep -qiE "loses information|cannot express|collapse[sd]? .*(onto|into) one|does not distinguish" "$SKILL"; then
    test_pass
else
    test_fail "must say explicitly that AUTONOMY_MODE cannot represent the three dimensions independently"
fi

# Nothing in the repo classifies risk, so the rubric ships here.
test_case "carries a risk rubric defined by consequence, not by complexity"
hits=0
for term in "irreversib" "consequence" "accountab"; do
    grep -qi "$term" "$SKILL" && hits=$((hits + 1))
done
if [[ "$hits" -ge 2 ]]; then
    test_pass
else
    test_fail "risk must be defined by irreversibility / consequence / accountability, not reused from complexity scoring"
fi

# The rule that inverts. Easy to lose precisely because it is counter-intuitive.
test_case "encodes the intermediate-risk inversion"
if grep -qi "intermediate" "$SKILL" && grep -qiE "second opinion|avoid AI|gatekeeper" "$SKILL"; then
    test_pass
else
    test_fail "must encode that intermediate-risk high-uncertainty work avoids AI entirely, 'neither as a gatekeeper nor as a second opinion'"
fi

test_case "surfaces the tension rather than resolving it silently"
if grep -qi "tension" "$SKILL"; then
    test_pass
else
    test_fail "the inversion contradicts the paper's broader claim; the skill must say so rather than pick a side quietly"
fi

test_case "every allocation row records the complete ordered contract"
allocation_contract_ok=true
for intent_skill in "${INTENT_SKILLS[@]}"; do
    allocation_table=$(sed -n '/^| Risk \/ complexity |/,/^$/p' "$intent_skill")
    # Markdown mode values include literal backticks.
    # shellcheck disable=SC2016
    if ! grep -Fq '| Low / low | AI | AI | AI | executor | AI-assisted | not-needed | `autonomous` |' <<< "$allocation_table" ||
       ! grep -Fq '| Low / high | shared | human | human | collaborator | AI-assisted | not-needed | `loop-until-approved` |' <<< "$allocation_table" ||
       ! grep -Fq '| High / low | human | human | human | executor | AI-assisted | not-needed | `supervised` |' <<< "$allocation_table" ||
       ! grep -Fq '| High / high | human | human | human | challenger | AI-assisted | not-needed | `supervised` |' <<< "$allocation_table"; then
        allocation_contract_ok=false
        break
    fi
done
if [[ "$allocation_contract_ok" == true ]]; then
    test_pass
else
    test_fail "allocation rows must keep ordered roles, execution disposition, escalation, and runtime mode together"
fi

test_case "intermediate-risk escalation records an ordered resolution before execution"
escalation_contract_ok=true
for intent_skill in "${INTENT_SKILLS[@]}"; do
    escalation=$(sed -n '/^For intermediate risk/,/^### Step 1:/p' "$intent_skill")
    pending_disposition_line=$(grep -n 'Execution disposition.*pending-user-decision' <<< "$escalation" | head -1 | cut -d: -f1 || true)
    pending_decision_line=$(grep -n 'Escalation decision.*pending' <<< "$escalation" | head -1 | cut -d: -f1 || true)
    stop_line=$(grep -n 'stop before execution' <<< "$escalation" | head -1 | cut -d: -f1 || true)
    rewrite_line=$(grep -n 'rewrite the Task Allocation fields' <<< "$escalation" | head -1 | cut -d: -f1 || true)
    human_only_line=$(grep -n 'human-only.*must not be passed to the workflow engine' <<< "$escalation" | head -1 | cut -d: -f1 || true)
    ai_modes_ok=true
    for ai_mode in supervised semi-autonomous loop-until-approved autonomous; do
        grep -q "$ai_mode" <<< "$escalation" || ai_modes_ok=false
    done
    if [[ -z "$pending_disposition_line" || -z "$pending_decision_line" || -z "$stop_line" || -z "$rewrite_line" || -z "$human_only_line" ]] ||
       ! (( pending_disposition_line <= pending_decision_line && pending_decision_line <= stop_line && stop_line < rewrite_line && rewrite_line < human_only_line )) ||
       ! grep -q 'documented AI-assisted resolution' <<< "$escalation" ||
       ! grep -q 'Execution disposition: AI-assisted' <<< "$escalation" ||
       [[ "$ai_modes_ok" != true ]] ||
       ! grep -q "Escalation decision.*user's recorded resolution" <<< "$escalation"; then
        escalation_contract_ok=false
        break
    fi
done
if [[ "$escalation_contract_ok" == true ]]; then
    test_pass
else
    test_fail "intermediate-risk path must record pending state, stop, rewrite the contract, then resolve human-only handling"
fi

# Execute the shipped writer with a local plan directory and no provider calls.
mkdir -p "$TEST_TMP_DIR/plugin/scripts" "$TEST_TMP_DIR/plan"
cat > "$TEST_TMP_DIR/plugin/scripts/plan-storage.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' "$INTENT_TEST_PLAN_DIR"
STUB
chmod +x "$TEST_TMP_DIR/plugin/scripts/plan-storage.sh"
export CLAUDE_PLUGIN_ROOT="$TEST_TMP_DIR/plugin"
export OCTO_ROOT="$CLAUDE_PLUGIN_ROOT"
export INTENT_TEST_PLAN_DIR="$TEST_TMP_DIR/plan"
export TASK_RISK=intermediate TASK_INITIATIVE=human TASK_CONTROL=human
export TASK_DECISION_RIGHTS=human TASK_AI_ROLE=none
export TASK_EXECUTION_DISPOSITION=human-only TASK_ESCALATION_DECISION='User chose human-only handling'
export TASK_ALLOCATION_MODE=not-applicable

mkdir -p "$TEST_TMP_DIR/intent-bin"
for program in bash cat chmod chown cp date ls mktemp mv rm rmdir sed stat; do
    ln -s "$(command -v "$program")" "$TEST_TMP_DIR/intent-bin/$program"
done
mkdir -p "$TEST_TMP_DIR/intent-interrupt"
cat > "$TEST_TMP_DIR/intent-interrupt/cat" <<'STUB'
#!/usr/bin/env bash
kill -TERM "$PPID"
STUB
chmod +x "$TEST_TMP_DIR/intent-interrupt/cat"

mkdir -p "$TEST_TMP_DIR/intent-no-date"
cat > "$TEST_TMP_DIR/intent-no-date/date" <<'STUB'
#!/bin/sh
exit 23
STUB
chmod +x "$TEST_TMP_DIR/intent-no-date/date"

mkdir -p "$TEST_TMP_DIR/intent-no-private-stage"
cat > "$TEST_TMP_DIR/intent-no-private-stage/chmod" <<'STUB'
#!/bin/sh
if [ "$1" = -N ] && [ -d "$2" ]; then
    printf '%s\n' 'Injected failure clearing inherited staging permissions' >&2
    exit 23
fi
exit 24
STUB
chmod +x "$TEST_TMP_DIR/intent-no-private-stage/chmod"

mkdir -p "$TEST_TMP_DIR/intent-no-publish"
cat > "$TEST_TMP_DIR/intent-no-publish/mv" <<'STUB'
#!/bin/sh
if [ "$#" -eq 4 ] && grep -Fxq 'Unpublished replacement' "$3"; then
    printf '%s\n' 'Injected intent contract publication failure' >&2
fi
exit 23
STUB
chmod +x "$TEST_TMP_DIR/intent-no-publish/mv"

mkdir -p "$TEST_TMP_DIR/intent-permission-change"
export INTENT_TEST_CHOWN
INTENT_TEST_CHOWN=$(command -v chown)
cat > "$TEST_TMP_DIR/intent-permission-change/chown" <<'STUB'
#!/bin/sh
"$INTENT_TEST_CHOWN" "$@" || exit 1
chmod 400 "$INTENT_TEST_SAVED_CONTRACT"
STUB
chmod +x "$TEST_TMP_DIR/intent-permission-change/chown"

mkdir -p "$TEST_TMP_DIR/intent-acl-change"
export INTENT_TEST_CP
INTENT_TEST_CP=$(command -v cp)
cat > "$TEST_TMP_DIR/intent-acl-change/cp" <<'STUB'
#!/bin/sh
"$INTENT_TEST_CP" "$@" || exit 1
setfacl -n -m "u:$(id -u):---" "$INTENT_TEST_SAVED_CONTRACT" || exit 1
getfacl -cnp "$INTENT_TEST_SAVED_CONTRACT" > "$INTENT_TEST_UPDATED_ACL"
STUB
chmod +x "$TEST_TMP_DIR/intent-acl-change/cp"

for intent_skill in "${INTENT_SKILLS[@]}" \
        "$PROJECT_ROOT/codex-skills/skill-intent-contract/SKILL.md" \
        "$PROJECT_ROOT/portable-skills/skill-intent-contract/SKILL.md" \
        "$PROJECT_ROOT/adapters/factory/skills/skill-intent-contract/SKILL.md"; do
    test_case "${intent_skill#"$PROJECT_ROOT/"} writes the recorded human-only allocation"
    sed -n '/^### Step 2: Write Intent Contract File/,/^### Step 3:/p' "$intent_skill" |
        awk '/^\140\140\140bash$/ { active = 1; next } /^\140\140\140$/ { active = 0 } active' \
        > "$TEST_TMP_DIR/write-intent.sh"
    rm -f "$INTENT_TEST_PLAN_DIR/session-intent.md"
    if bash -e "$TEST_TMP_DIR/write-intent.sh" &&
        sed -n '/^## Task Allocation$/,/^$/p' "$INTENT_TEST_PLAN_DIR/session-intent.md" |
        diff -u - <(cat <<'EXPECTED'
## Task Allocation
**Risk**: intermediate
**Initiative**: human
**Control**: human
**Decision rights**: human
**AI role**: none
**Execution disposition**: human-only
**Escalation decision**: User chose human-only handling
**Resolved AUTONOMY_MODE**: not-applicable

EXPECTED
        ); then
        test_pass
    else
        test_fail "the writer must persist the chosen allocation and the contract-only mode"
    fi

    test_case "${intent_skill#"$PROJECT_ROOT/"} preserves the contract if a required field is missing"
    cp "$INTENT_TEST_PLAN_DIR/session-intent.md" "$TEST_TMP_DIR/previous-intent.md"
    if ! TASK_ALLOCATION_MODE='' bash -e "$TEST_TMP_DIR/write-intent.sh" 2> "$TEST_TMP_DIR/write-error" &&
        grep -Fq 'Record the allocation mode' "$TEST_TMP_DIR/write-error" &&
        cmp -s "$INTENT_TEST_PLAN_DIR/session-intent.md" "$TEST_TMP_DIR/previous-intent.md"; then
        test_pass
    else
        test_fail "a missing allocation mode must stop before rewriting the contract"
    fi

    test_case "${intent_skill#"$PROJECT_ROOT/"} preserves the contract after a partial write"
    oversized_goal=$(printf '%4096s' 'replacement')
    if ! (
            ulimit -f 1
            trap '' XFSZ
            USER_GOAL="$oversized_goal" bash -e "$TEST_TMP_DIR/write-intent.sh"
        ) 2> "$TEST_TMP_DIR/write-error" &&
        cmp -s "$INTENT_TEST_PLAN_DIR/session-intent.md" "$TEST_TMP_DIR/previous-intent.md" &&
        [[ -z "$(find "$INTENT_TEST_PLAN_DIR" -name '.session-intent.md.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "an interrupted replacement must leave the previous contract intact"
    fi

    test_case "${intent_skill#"$PROJECT_ROOT/"} publishes a small replacement under the same limit without Python"
    if (
            ulimit -f 1
            trap '' XFSZ
            PATH="$TEST_TMP_DIR/intent-bin" USER_GOAL='Small replacement' bash -e "$TEST_TMP_DIR/write-intent.sh"
        ) 2> "$TEST_TMP_DIR/write-error" &&
        grep -Fxq 'Small replacement' "$INTENT_TEST_PLAN_DIR/session-intent.md" &&
        [[ -z "$(find "$INTENT_TEST_PLAN_DIR" -name '.session-intent.md.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "a contract below the limit must publish with the shell tools alone"
    fi

    test_case "${intent_skill#"$PROJECT_ROOT/"} saves under a restrictive caller umask"
    private_plan=$(mktemp -d "$TEST_TMP_DIR/intent-private.XXXXXX")
    if (
        umask 0200
        INTENT_TEST_PLAN_DIR="$private_plan" USER_GOAL='Private test contract' bash -e "$TEST_TMP_DIR/write-intent.sh"
    ) 2> "$TEST_TMP_DIR/write-error" &&
        grep -Fxq 'Private test contract' "$private_plan/session-intent.md" &&
        [[ -n "$(find "$private_plan/session-intent.md" -perm 600 -print)" ]]; then
        test_pass
    else
        test_fail "the caller's umask must not prevent staging a private contract"
    fi

    test_case "${intent_skill#"$PROJECT_ROOT/"} aborts a macOS save when it cannot clear inherited staging permissions"
    private_plan=$(mktemp -d "$TEST_TMP_DIR/intent-private.XXXXXX")
    if ! OSTYPE=darwin PATH="$TEST_TMP_DIR/intent-no-private-stage:$PATH" \
        INTENT_TEST_PLAN_DIR="$private_plan" bash -e "$TEST_TMP_DIR/write-intent.sh" 2> "$TEST_TMP_DIR/write-error" &&
        grep -Fq 'Injected failure clearing inherited staging permissions' "$TEST_TMP_DIR/write-error" &&
        [[ -z "$(ls -A "$private_plan")" ]]; then
        test_pass
    else
        test_fail "an unverified staging directory must not receive a draft or publish a contract"
    fi

    test_case "${intent_skill#"$PROJECT_ROOT/"} preserves permissions when replacing a writable contract"
    contract="$INTENT_TEST_PLAN_DIR/session-intent.md"
    chmod 2640 "$contract" || exit 1
    if USER_GOAL='Shared contract replacement' bash -e "$TEST_TMP_DIR/write-intent.sh" &&
        grep -Fxq 'Shared contract replacement' "$contract" &&
        [[ -n "$(find "$contract" -perm 2640 -print)" ]]; then
        test_pass
    else
        test_fail "replacing a writable contract must keep its permissions, including special bits"
    fi
    chmod 640 "$contract" || exit 1

    test_case "${intent_skill#"$PROJECT_ROOT/"} creates and replaces a contract under noclobber"
    noclobber_plan=$(mktemp -d "$TEST_TMP_DIR/intent-noclobber.XXXXXX")
    if INTENT_TEST_PLAN_DIR="$noclobber_plan" USER_GOAL='First contract' bash -eC "$TEST_TMP_DIR/write-intent.sh" &&
        grep -Fxq 'First contract' "$noclobber_plan/session-intent.md" &&
        INTENT_TEST_PLAN_DIR="$noclobber_plan" USER_GOAL='Second contract' bash -eC "$TEST_TMP_DIR/write-intent.sh" &&
        grep -Fxq 'Second contract' "$noclobber_plan/session-intent.md" &&
        [[ -z "$(find "$noclobber_plan" -name '.session-intent.md.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "noclobber must permit writing the private stage on creation and replacement"
    fi
    rm -rf -- "$noclobber_plan"

    acl_plan=$(mktemp -d "$TEST_TMP_DIR/intent-acl.XXXXXX")
    acl_contract="$acl_plan/session-intent.md"
    printf '%s\n' 'Previous ACL contract' > "$acl_contract"
    if [[ "$OSTYPE" == darwin* ]] &&
        chmod +a "everyone deny execute" "$acl_contract" &&
        chmod +a "staff allow read,inherited" "$acl_contract"; then
        test_case "${intent_skill#"$PROJECT_ROOT/"} preserves the macOS access control list"
        prior_acl=$(LC_ALL=C ls -bdel "$acl_contract" | sed -n '2,$p')
        if INTENT_TEST_PLAN_DIR="$acl_plan" USER_GOAL='ACL replacement' bash -e "$TEST_TMP_DIR/write-intent.sh" &&
            grep -Fxq 'ACL replacement' "$acl_contract" &&
            [[ -n "$prior_acl" && "$prior_acl" == "$(LC_ALL=C ls -bdel "$acl_contract" | sed -n '2,$p')" ]]; then
            test_pass
        else
            printf 'Original ACL:\n%s\nSaved ACL:\n' "$prior_acl"
            LC_ALL=C ls -bdel "$acl_contract"
            test_fail "replacing a contract must preserve its macOS ACL"
        fi
        test_case "${intent_skill#"$PROJECT_ROOT/"} removes a staged draft whose copied ACL denies deletion"
        chmod +a "everyone deny delete" "$acl_contract" || exit 1
        if ! PATH="$TEST_TMP_DIR/intent-no-publish:$PATH" INTENT_TEST_PLAN_DIR="$acl_plan" \
            USER_GOAL='Unpublished replacement' bash -e "$TEST_TMP_DIR/write-intent.sh" 2> "$TEST_TMP_DIR/write-error" &&
            grep -Fq 'Injected intent contract publication failure' "$TEST_TMP_DIR/write-error" &&
            grep -Fxq 'ACL replacement' "$acl_contract" &&
            [[ -z "$(find "$acl_plan" -name '.session-intent.md.tmp.*' -print)" ]]; then
            test_pass
        else
            test_fail "a copied delete denial must not strand a failed draft"
        fi
        chmod -N "$acl_contract" || exit 1
    elif command -v setfacl >/dev/null && command -v getfacl >/dev/null &&
        setfacl -m "u:$(id -u):r--" "$acl_contract"; then
        test_case "${intent_skill#"$PROJECT_ROOT/"} preserves the POSIX access control list"
        prior_acl=$(getfacl -cnp "$acl_contract")
        if INTENT_TEST_PLAN_DIR="$acl_plan" USER_GOAL='ACL replacement' bash -e "$TEST_TMP_DIR/write-intent.sh" &&
            grep -Fxq 'ACL replacement' "$acl_contract" &&
            [[ "$prior_acl" == "$(getfacl -cnp "$acl_contract")" ]]; then
            test_pass
        else
            test_fail "replacing a contract must preserve its POSIX ACL"
        fi
        test_case "${intent_skill#"$PROJECT_ROOT/"} keeps an ACL-only change made during staging"
        mode_before_acl_update=$(stat -c '%a %u %g' "$acl_contract")
        updated_acl="$acl_plan/updated-acl"
        if ! PATH="$TEST_TMP_DIR/intent-acl-change:$PATH" INTENT_TEST_PLAN_DIR="$acl_plan" \
            INTENT_TEST_SAVED_CONTRACT="$acl_contract" INTENT_TEST_UPDATED_ACL="$updated_acl" \
            USER_GOAL='Staged replacement' bash -e "$TEST_TMP_DIR/write-intent.sh" 2> "$TEST_TMP_DIR/write-error" &&
            grep -Fq 'The saved intent contract changed during staging.' "$TEST_TMP_DIR/write-error" &&
            grep -Fxq 'ACL replacement' "$acl_contract" &&
            [[ -s "$updated_acl" && "$prior_acl" != "$(cat "$updated_acl")" &&
                "$(cat "$updated_acl")" == "$(getfacl -cnp "$acl_contract")" &&
                "$mode_before_acl_update" == "$(stat -c '%a %u %g' "$acl_contract")" &&
                -z "$(find "$acl_plan" -name '.session-intent.md.tmp.*' -print)" ]]; then
            test_pass
        else
            test_fail "an ACL-only change during staging must survive with the saved contract"
        fi
    fi
    rm -rf -- "$acl_plan"

    test_case "${intent_skill#"$PROJECT_ROOT/"} replaces a large contract under a smaller file-size limit"
    printf '%4096s\n' 'Previous contract' > "$contract"
    if (
            ulimit -f 1
            trap '' XFSZ
            PATH="$TEST_TMP_DIR/intent-bin" USER_GOAL='Short replacement' bash -e "$TEST_TMP_DIR/write-intent.sh"
        ) 2> "$TEST_TMP_DIR/write-error" &&
        grep -Fxq 'Short replacement' "$contract" &&
        [[ -n "$(find "$contract" -perm 640 -print)" ]] &&
        [[ -z "$(find "$INTENT_TEST_PLAN_DIR" -name '.session-intent.md.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "the size of the previous contract must not prevent publishing a smaller replacement"
        # Restore a small contract to keep later failure controls independent.
        bash -e "$TEST_TMP_DIR/write-intent.sh" || exit 1
    fi

    test_case "${intent_skill#"$PROJECT_ROOT/"} preserves the contract when publication fails"
    cp "$INTENT_TEST_PLAN_DIR/session-intent.md" "$TEST_TMP_DIR/previous-intent.md"
    if ! PATH="$TEST_TMP_DIR/intent-no-publish:$PATH" USER_GOAL='Unpublished replacement' \
        bash -e "$TEST_TMP_DIR/write-intent.sh" 2> "$TEST_TMP_DIR/write-error" &&
        grep -Fq 'Injected intent contract publication failure' "$TEST_TMP_DIR/write-error" &&
        cmp -s "$INTENT_TEST_PLAN_DIR/session-intent.md" "$TEST_TMP_DIR/previous-intent.md" &&
        [[ -z "$(find "$INTENT_TEST_PLAN_DIR" -name '.session-intent.md.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "a failed publication must return failure, remove the draft, and preserve the previous contract"
    fi

    test_case "${intent_skill#"$PROJECT_ROOT"/} preserves a read-only saved contract"
    contract="$INTENT_TEST_PLAN_DIR/session-intent.md"
    chmod 400 "$contract"
    if ! USER_GOAL='Replacement for a read-only contract' bash -e "$TEST_TMP_DIR/write-intent.sh" 2> "$TEST_TMP_DIR/write-error" &&
        grep -Fq 'The saved intent contract is read-only.' "$TEST_TMP_DIR/write-error" &&
        cmp -s "$contract" "$TEST_TMP_DIR/previous-intent.md" &&
        [[ -n "$(find "$contract" -perm 400 -print)" ]] &&
        [[ -z "$(find "$INTENT_TEST_PLAN_DIR" -name '.session-intent.md.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "the writer must preserve a read-only contract and return failure"
    fi
    chmod 600 "$contract"

    test_case "${intent_skill#"$PROJECT_ROOT/"} preserves a contract made read-only during staging"
    if ! PATH="$TEST_TMP_DIR/intent-permission-change:$PATH" INTENT_TEST_SAVED_CONTRACT="$contract" \
        USER_GOAL='Concurrent permission change' bash -e "$TEST_TMP_DIR/write-intent.sh" 2> "$TEST_TMP_DIR/write-error" &&
        grep -Fq 'The saved intent contract is read-only.' "$TEST_TMP_DIR/write-error" &&
        cmp -s "$contract" "$TEST_TMP_DIR/previous-intent.md" &&
        [[ -n "$(find "$contract" -perm 400 -print)" ]] &&
        [[ -z "$(find "$INTENT_TEST_PLAN_DIR" -name '.session-intent.md.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "a permission change during staging must survive with the original contract"
    fi
    chmod 600 "$contract"

    test_case "${intent_skill#"$PROJECT_ROOT/"} preserves a linked contract and its backing file"
    linked_plan=$(mktemp -d "$TEST_TMP_DIR/intent-linked.XXXXXX")
    printf '%s\n' 'Saved intent' > "$linked_plan/backing.md"
    ln -s backing.md "$linked_plan/session-intent.md"
    if ! INTENT_TEST_PLAN_DIR="$linked_plan" bash -e "$TEST_TMP_DIR/write-intent.sh" 2> "$TEST_TMP_DIR/write-error" &&
        grep -Fq 'The saved intent contract is a symbolic link.' "$TEST_TMP_DIR/write-error" &&
        [[ -L "$linked_plan/session-intent.md" ]] &&
        grep -Fxq 'Saved intent' "$linked_plan/session-intent.md" &&
        grep -Fxq 'Saved intent' "$linked_plan/backing.md" &&
        [[ -z "$(find "$linked_plan" -name '.session-intent.md.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "a save must preserve a linked contract and its backing file"
    fi

    test_case "${intent_skill#"$PROJECT_ROOT/"} preserves a dangling contract link"
    ln -s absent.md "$linked_plan/dangling.md"
    mv -f -- "$linked_plan/dangling.md" "$linked_plan/session-intent.md"
    if ! INTENT_TEST_PLAN_DIR="$linked_plan" bash -e "$TEST_TMP_DIR/write-intent.sh" 2> "$TEST_TMP_DIR/write-error" &&
        grep -Fq 'The saved intent contract is a symbolic link.' "$TEST_TMP_DIR/write-error" &&
        [[ -L "$linked_plan/session-intent.md" && ! -e "$linked_plan/absent.md" ]] &&
        [[ -z "$(find "$linked_plan" -name '.session-intent.md.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "a save must preserve a dangling contract link"
    fi

    test_case "${intent_skill#"$PROJECT_ROOT/"} preserves both names of a hard-linked contract"
    rm -- "$linked_plan/session-intent.md"
    ln "$linked_plan/backing.md" "$linked_plan/session-intent.md"
    if ! INTENT_TEST_PLAN_DIR="$linked_plan" USER_GOAL='Replacement must not split the links' \
        bash -e "$TEST_TMP_DIR/write-intent.sh" 2> "$TEST_TMP_DIR/write-error" &&
        grep -Fq 'The saved intent contract has multiple hard links.' "$TEST_TMP_DIR/write-error" &&
        [[ "$linked_plan/session-intent.md" -ef "$linked_plan/backing.md" ]] &&
        grep -Fxq 'Saved intent' "$linked_plan/backing.md" &&
        [[ -z "$(find "$linked_plan" -name '.session-intent.md.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "a save must keep linked names on the original, unchanged contract"
    fi

    test_case "${intent_skill#"$PROJECT_ROOT/"} preserves the contract if its timestamp cannot be generated"
    cp "$INTENT_TEST_PLAN_DIR/session-intent.md" "$TEST_TMP_DIR/previous-intent.md"
    if ! PATH="$TEST_TMP_DIR/intent-no-date:$PATH" USER_GOAL='Replacement missing a timestamp' \
        bash -e "$TEST_TMP_DIR/write-intent.sh" 2> "$TEST_TMP_DIR/write-error" &&
        grep -Fq 'Could not generate the intent contract timestamp' "$TEST_TMP_DIR/write-error" &&
        cmp -s "$INTENT_TEST_PLAN_DIR/session-intent.md" "$TEST_TMP_DIR/previous-intent.md" &&
        [[ -z "$(find "$INTENT_TEST_PLAN_DIR" -name '.session-intent.md.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "timestamp failure must stop before replacing the saved contract"
    fi

    test_case "${intent_skill#"$PROJECT_ROOT/"} removes the staged contract on termination"
    cp "$INTENT_TEST_PLAN_DIR/session-intent.md" "$TEST_TMP_DIR/previous-intent.md"
    if ! PATH="$TEST_TMP_DIR/intent-interrupt:$PATH" USER_GOAL='Interrupted replacement' \
        bash -e "$TEST_TMP_DIR/write-intent.sh" 2> "$TEST_TMP_DIR/write-error" &&
        cmp -s "$INTENT_TEST_PLAN_DIR/session-intent.md" "$TEST_TMP_DIR/previous-intent.md" &&
        [[ -z "$(find "$INTENT_TEST_PLAN_DIR" -name '.session-intent.md.tmp.*' -print)" ]]; then
        test_pass
    else
        test_fail "termination during rendering must remove the draft and preserve the contract"
    fi

    test_case "${intent_skill#"$PROJECT_ROOT/"} never replaces captured intent with a pending allocation"
    printf '# Intent Contract\n\n## Job Statement\nKeep the captured goal.\n' > "$TEST_TMP_DIR/saved-intent.md"
    cp "$TEST_TMP_DIR/saved-intent.md" "$INTENT_TEST_PLAN_DIR/session-intent.md"
    if ! TASK_EXECUTION_DISPOSITION=pending-user-decision TASK_ESCALATION_DECISION=pending \
        TASK_ALLOCATION_MODE=pending USER_GOAL='' bash -e "$TEST_TMP_DIR/write-intent.sh" \
        2> "$TEST_TMP_DIR/write-error" &&
        grep -Fq 'Update only the Task Allocation section' "$TEST_TMP_DIR/write-error" &&
        cmp -s "$INTENT_TEST_PLAN_DIR/session-intent.md" "$TEST_TMP_DIR/saved-intent.md"; then
        test_pass
    else
        test_fail "the full writer must refuse a pending allocation and preserve existing intent"
    fi
done

# Deferring the complexity axis is what keeps this a fold and not a second,
# disagreeing classifier.
test_case "defers complexity scoring to the existing classifiers"
if grep -q "estimate_complexity" "$SKILL" && grep -q "classify_cynefin" "$SKILL"; then
    test_pass
else
    test_fail "must defer to estimate_complexity and classify_cynefin (scripts/lib/routing.sh) rather than re-scoring complexity"
fi

test_summary
;;

intent-contract-skill)
# Test Intent Contract Skill Implementation
# Validates the skill-intent-contract.md skill structure and functionality

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Intent Contract Skill Implementation"

SKILL_FILE="$(resolve_claude_skill_path "skill-intent-contract")"
PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"


TEST_COUNT=0
PASS_COUNT=0
FAIL_COUNT=0

echo -e "${BLUE}🧪 Testing Intent Contract Skill${NC}"
echo ""

# Helper functions
pass() { test_case "$1"; test_pass; }

fail() { test_case "$1"; test_fail "${2:-$1}"; }

info() { echo "$1"; }

# Test 1: Check if skill file exists
echo "Test 1: Checking if skill-intent-contract.md exists..."
if [[ -f "$SKILL_FILE" ]]; then
    pass "skill-intent-contract.md file exists"
else
    fail "skill-intent-contract.md not found" "Expected: $SKILL_FILE"
    echo ""
    echo -e "${RED}❌ Cannot continue - skill file missing${NC}"
    exit 1
fi

# Test 2: Check frontmatter has correct skill name
echo ""
echo "Test 2: Checking skill name in frontmatter..."
if grep -q '^name: skill-intent-contract$' "$SKILL_FILE" || \
   grep -q '^name:skill-intent-contract$' "$SKILL_FILE"; then
    pass "Skill name is 'skill-intent-contract'"
else
    fail "Incorrect or missing skill name" "Should be 'name: skill-intent-contract' in frontmatter"
fi

# Test 3: Check registration in plugin.json
echo ""
echo "Test 3: Checking if skill is registered in plugin.json..."
if grep -q '"\./skills/skill-intent-contract"' "$PLUGIN_JSON"; then
    pass "skill-intent-contract.md is registered in plugin.json"
else
    fail "skill not registered" "Should be listed in plugin.json skills array"
fi

# Test 4: Check for Intent Contract Structure section
echo ""
echo "Test 4: Checking for Intent Contract Structure section..."
if grep -q "Intent Contract Structure" "$SKILL_FILE" || \
   grep -qi "contract structure\|contract template" "$SKILL_FILE"; then
    pass "Has Intent Contract Structure section"
else
    fail "Missing Contract Structure section" "Should document the intent contract structure"
fi

# Test 5: Check for required contract components
echo ""
echo "Test 5: Checking for required contract components..."
has_job_statement=false
has_success_criteria=false
has_boundaries=false
has_context=false
has_validation=false

grep -qi "job statement\|what to build" "$SKILL_FILE" && has_job_statement=true
grep -qi "success criteria\|done when" "$SKILL_FILE" && has_success_criteria=true
grep -qi "boundaries\|scope\|out of scope" "$SKILL_FILE" && has_boundaries=true
grep -qi "context.*constraint\|constraint.*context" "$SKILL_FILE" && has_context=true
grep -qi "validation checklist\|validation.*check" "$SKILL_FILE" && has_validation=true

passed_components=0
$has_job_statement && ((passed_components++)) || true
$has_success_criteria && ((passed_components++)) || true
$has_boundaries && ((passed_components++)) || true
$has_context && ((passed_components++)) || true
$has_validation && ((passed_components++)) || true

if [[ $passed_components -ge 4 ]]; then
    pass "Has $passed_components/5 key contract components"
else
    fail "Missing key contract components" \
        "Should have: Job Statement, Success Criteria, Boundaries, Context & Constraints, Validation Checklist"
fi

# Test 6: Check for Step 1 - Capture Intent
echo ""
echo "Test 6: Checking for Step 1: Capture Intent..."
if grep -q "Step 1: Capture Intent" "$SKILL_FILE" || \
   grep -q "Capture Intent" "$SKILL_FILE"; then
    pass "Has Step 1: Capture Intent section"
else
    fail "Missing Step 1 section" "Should have 'Capture Intent' step"
fi

# Test 7: Check for Step 2 - Write Intent Contract File
echo ""
echo "Test 7: Checking for Step 2: Write Intent Contract File..."
if grep -q "Step 2: Write Intent Contract" "$SKILL_FILE" || \
   grep -q "Write Intent Contract File" "$SKILL_FILE"; then
    pass "Has Step 2: Write Intent Contract File section"
else
    fail "Missing Step 2 section" "Should have 'Write Intent Contract File' step"
fi

# Test 8: Check for session-intent.md file path
echo ""
echo "Test 8: Checking for session-intent.md file path..."
if grep -q "session-intent\.md" "$SKILL_FILE" || \
   grep -q "\.claude/session-intent" "$SKILL_FILE"; then
    pass "References session-intent.md file path"
else
    fail "Missing session-intent.md reference" "Should specify .claude/session-intent.md as the contract file"
fi

# Test 9: Check for Step 3 - Reference During Execution
echo ""
echo "Test 9: Checking for Step 3: Reference During Execution..."
if grep -q "Step 3: Reference During Execution" "$SKILL_FILE" || \
   grep -qi "reference.*execution\|during execution" "$SKILL_FILE"; then
    pass "Has Step 3: Reference During Execution section"
else
    fail "Missing Step 3 section" "Should have 'Reference During Execution' step"
fi

# Test 10: Check for Step 4 - Validate at End
echo ""
echo "Test 10: Checking for Step 4: Validate at End..."
if grep -q "Step 4: Validate" "$SKILL_FILE" || \
   grep -qi "validate at end\|final validation" "$SKILL_FILE"; then
    pass "Has Step 4: Validate at End section"
else
    fail "Missing Step 4 section" "Should have 'Validate at End' step"
fi

# Test 11: Check for Step 5 - Update Intent Contract Status
echo ""
echo "Test 11: Checking for Step 5: Update Intent Contract Status..."
if grep -q "Step 5: Update" "$SKILL_FILE" || \
   grep -qi "update.*status\|update contract" "$SKILL_FILE"; then
    pass "Has Step 5: Update Intent Contract Status section"
else
    fail "Missing Step 5 section" "Should have 'Update Intent Contract Status' step"
fi

# Test 12: Check for workflow integration documentation
echo ""
echo "Test 12: Checking for workflow integration documentation..."
workflows_mentioned=0
grep -qi "embrace" "$SKILL_FILE" && ((workflows_mentioned++)) || true
grep -qi "discover\|probe" "$SKILL_FILE" && ((workflows_mentioned++)) || true
grep -qi "plan\|/plan" "$SKILL_FILE" && ((workflows_mentioned++)) || true

if [[ $workflows_mentioned -ge 2 ]]; then
    pass "Documents integration with $workflows_mentioned workflow(s)"
else
    fail "Missing workflow integration docs" "Should document integration with Embrace, Discover, and Plan"
fi

# Test 13: Check for example intent contract
echo ""
echo "Test 13: Checking for example intent contract..."
if grep -qi "example.*contract\|sample.*contract\|contract.*example" "$SKILL_FILE"; then
    pass "Provides example intent contract"
else
    fail "Missing example contract" "Should include an example intent contract"
fi

# Test 14: Check for validation report format
echo ""
echo "Test 14: Checking for validation report format..."
if grep -qi "validation report\|report.*format\|validation.*format" "$SKILL_FILE"; then
    pass "Specifies validation report format"
else
    fail "Missing validation report format" "Should specify how to format validation reports"
fi

# Test 15: Check for contract template structure
echo ""
echo "Test 15: Checking for contract template with markdown structure..."
if grep -q "##" "$SKILL_FILE" || grep -q "###" "$SKILL_FILE"; then
    pass "Uses markdown structure for contract template"
else
    fail "Missing markdown template structure" "Contract template should use markdown headers"
fi

# Test 16: Check for AskUserQuestion mention or usage
echo ""
echo "Test 16: Checking for question-asking guidance..."
if grep -qi "AskUserQuestion\|ask.*question\|clarifying question" "$SKILL_FILE"; then
    pass "References asking clarifying questions"
else
    fail "Missing question guidance" "Should mention AskUserQuestion or clarifying questions"
fi

# Test 17: Check for checkboxes in validation
echo ""
echo "Test 17: Checking for checkbox/checklist format..."
if grep -q "\[ \]\|\[x\]\|\- \[ \]" "$SKILL_FILE"; then
    pass "Uses checkbox format for validation checklist"
else
    fail "Missing checkbox format" "Validation checklist should use markdown checkboxes"
fi

# Summary
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo -e "${BLUE}Test Summary${NC}"
test_summary
;;
*)
    printf 'Unknown test group: %s\n' "$group_name" >&2
    exit 2
    ;;
esac
