#!/usr/bin/env bash
# Contracts for the four skills adapted from mattpocock/skills (MIT).
#
# Names are ours, deliberately: skill-pressure-test, skill-authoring,
# skill-work-slicing, skill-intake. The upstream names (grilling,
# writing-great-skills, to-tickets, triage) are not surfaced anywhere a user or
# the router sees. Attribution lives in each skill body, which is a licence
# obligation and a different thing from borrowing an identifier.
#
# These cases pin the load-bearing ideas — the parts that would be easy to
# smooth away in a later edit and that were the reason for adopting at all.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

test_suite "Workflow skills and agent UX contracts"

PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"
SKILLS="skill-pressure-test skill-authoring skill-work-slicing skill-intake"

# ── shared structural contract ───────────────────────────────────────────────
for s in $SKILLS; do
    f="$PROJECT_ROOT/.claude/skills/$s/SKILL.md"

    test_case "$s: source exists under .claude/skills"
    if [[ -f "$f" ]]; then test_pass; else test_fail "missing $f"; continue; fi

    test_case "$s: name is the first frontmatter line and matches the directory"
    if [[ "$(sed -n '2p' "$f")" == "name: $s" ]]; then
        test_pass
    else
        test_fail "line 2 must be 'name: $s', got: $(sed -n '2p' "$f")"
    fi

    test_case "$s: description is a single quoted line"
    n=$(grep -c '^description:' "$f" || true)
    d=$(sed -n 's/^description: *"\(.*\)"$/\1/p' "$f")
    if [[ "$n" == "1" && -n "$d" ]]; then test_pass; else test_fail "need one double-quoted single-line description; got $n line(s): '$d'"; fi

    test_case "$s: registered in plugin.json"
    if jq -e --arg p "./skills/$s" '.skills[] | select(. == $p)' "$PLUGIN_JSON" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "add \"./skills/$s\" to the skills array"
    fi

    test_case "$s: credits the MIT source"
    if grep -qi "mattpocock/skills" "$f" && grep -qi "MIT" "$f"; then
        test_pass
    else
        test_fail "adapted work must name its source and licence"
    fi

    # The identifier is what gets surfaced and invoked, so that is what must be
    # ours. Ordinary English in a description is not a borrowed identifier —
    # "triage states" is the plain word for the thing, and stripping it would
    # cost discoverability to no benefit. Checked on the name line only.
    test_case "$s: the invocable name is ours, not the upstream one"
    if grep -qE '^name: *(grilling|writing-great-skills|to-tickets|triage)$' "$f"; then
        test_fail "upstream identifier used as this skill's name"
    else
        test_pass
    fi

    test_case "$s: stays advisory (no orchestrate.sh compliance contract needed)"
    if grep -q "orchestrate\.sh" "$f"; then
        test_fail "mentioning orchestrate.sh triggers the MANDATORY COMPLIANCE + PROHIBITED contract"
    else
        test_pass
    fi
done

PT="$PROJECT_ROOT/.claude/skills/skill-pressure-test/SKILL.md"
AU="$PROJECT_ROOT/.claude/skills/skill-authoring/SKILL.md"
WS="$PROJECT_ROOT/.claude/skills/skill-work-slicing/SKILL.md"
IN="$PROJECT_ROOT/.claude/skills/skill-intake/SKILL.md"

# ── skill-pressure-test ──────────────────────────────────────────────────────
# One question at a time is the whole method; batching makes it a questionnaire.
test_case "pressure-test: asks one question at a time"
if [[ -f "$PT" ]] && grep -qiE "one at a time|one question" "$PT"; then test_pass; else test_fail "must require one question at a time"; fi

# The load-bearing line: facts are the agent's job, decisions are the user's.
# This is the same split the intent contract's agency triad encodes.
test_case "pressure-test: looks up facts, puts decisions to the user"
if [[ -f "$PT" ]] && grep -qi "fact" "$PT" && grep -qiE "decision.*your|decisions are|yours" "$PT"; then
    test_pass
else
    test_fail "must distinguish facts it should look up from decisions only the user can make"
fi

test_case "pressure-test: offers a recommended answer with each question"
if [[ -f "$PT" ]] && grep -qiE "recommend" "$PT"; then test_pass; else test_fail "each question should carry a recommended answer"; fi

test_case "pressure-test: does not act before shared understanding is confirmed"
if [[ -f "$PT" ]] && grep -qiE "do not act|don't act|before .*confirm" "$PT"; then test_pass; else test_fail "must not start work until the user confirms"; fi

# ── skill-authoring ──────────────────────────────────────────────────────────
test_case "authoring: names predictability as the goal"
if [[ -f "$AU" ]] && grep -qi "predictab" "$AU"; then test_pass; else test_fail "the root virtue is predictability of process"; fi

test_case "authoring: requires checkable completion criteria"
if [[ -f "$AU" ]] && grep -qi "completion criteri" "$AU" && grep -qiE "checkable|can the agent tell" "$AU"; then
    test_pass
else
    test_fail "must require completion criteria the agent can actually evaluate"
fi

test_case "authoring: records the native explicit-invocation contract"
if [[ -f "$AU" ]] \
    && grep -q "disable-model-invocation: true" "$AU" \
    && grep -q '\.claude/skills/<name>/SKILL\.md' "$AU"; then
    test_pass
else
    test_fail "must require the native invocation gate and direct source loading for explicit command composition"
fi

test_case "authoring: points at the repo's own structural standard"
if [[ -f "$AU" ]] && grep -q "PLUGIN-ASSEMBLY-STANDARD" "$AU"; then test_pass; else test_fail "must reference docs/PLUGIN-ASSEMBLY-STANDARD.md rather than restating it"; fi

# ── skill-work-slicing ───────────────────────────────────────────────────────
test_case "work-slicing: slices vertically, not by layer"
if [[ -f "$WS" ]] && grep -qi "vertical" "$WS" && grep -qiE "not .*horizontal|NOT a horizontal" "$WS"; then
    test_pass
else
    test_fail "a slice must cut through every layer, not be one layer's worth of work"
fi

test_case "work-slicing: each slice declares what blocks it"
if [[ -f "$WS" ]] && grep -qi "block" "$WS"; then test_pass; else test_fail "slices must declare blocking edges"; fi

# bd is write-blocked on pending Dolt migrations, and the repo rule forbids
# migrating from a non-designated clone. The skill must degrade honestly rather
# than appear to file work it cannot file.
test_case "work-slicing: handles the bd write block without pretending to file"
if [[ -f "$WS" ]] && grep -q 'bd create' "$WS" && grep -q 'bd dep add' "$WS" && grep -qi 'migration blocks writes' "$WS"; then
    test_pass
else
    test_fail "must state what happens when bd writes are unavailable and emit ready-to-run commands instead"
fi

test_case "work-slicing: does not tell anyone to run the bd migration"
if [[ -f "$WS" ]] && grep -qiE "do not run the migration|single.designated migrator|not migrate" "$WS"; then
    test_pass
else
    test_fail "the repo rule is that only the designated migrator migrates; the skill must not invite a second clone to do it"
fi

# This guidance is consumed as a prompt by both hosts. Check the published
# entries as well as the authored contract.
for entry in "$WS" "$PROJECT_ROOT/skills/skill-work-slicing/SKILL.md" \
    "$PROJECT_ROOT/codex-skills/skill-work-slicing/SKILL.md"; do
    test_case "work-slicing selects and verifies the target project's tracker (${entry#"$PROJECT_ROOT"/})"
    if grep -q '^### 3[.] Select the project tracker$' "$entry" \
        && grep -q '^### 4[.] File the slices$' "$entry" \
        && grep -qi 'confirm the target repository' "$entry" \
        && grep -q '^- If Beads is the selected tracker,' "$entry" \
        && ! grep -qi '^This repo has two trackers' "$entry"; then
        test_pass
    else
        test_fail "the installed skill must establish the current project's tracker before filing"
    fi

    test_case "work-slicing preserves an unfiled proposal without guessing a tracker (${entry#"$PROJECT_ROOT"/})"
    if grep -qi 'no tracker was confirmed' "$entry" \
        && grep -qi 'explicitly unfiled' "$entry" \
        && grep -qi 'same confirmed tracker for filing and recovery' "$entry"; then
        test_pass
    else
        test_fail "missing or unavailable tracking must preserve work without guessing a write destination"
    fi

    test_case "work-slicing recovers unfinished dependencies without refiling tickets (${entry#"$PROJECT_ROOT"/})"
    if grep -qi 'missing dependency edges' "$entry" \
        && grep -qi 'read back filed tickets' "$entry" \
        && grep -qi 'manual recovery steps with both ticket IDs' "$entry" \
        && grep -Fq 'Relationships → Mark as blocked by' "$entry" \
        && grep -qi 'no plan location, include' "$entry"; then
        test_pass
    else
        test_fail "partially filed slices must preserve ticket IDs and recover missing edges"
    fi

    test_case "work-slicing retries missing blocker text in place (${entry#"$PROJECT_ROOT"/})"
    if grep -qi 'retry only missing tickets, links, or blocker-body' "$entry" \
        && grep -qi 'read back existing ticket bodies or' "$entry" \
        && grep -qi 'with the missing blockers and preserve its other content' "$entry"; then
        test_pass
    else
        test_fail "trackers without dependency links must recover missing blocker text without refiling tickets"
    fi

    test_case "work-slicing reconciles a create with no ticket ID (${entry#"$PROJECT_ROOT"/})"
    if grep -qi 'create returned no ticket ID, look up the slice' "$entry" \
        && grep -qi 'record a unique reference for each slice' "$entry" \
        && grep -qi 'open ticket from this filing attempt' "$entry" \
        && grep -qi 'idempotency key while the tracker guarantees deduplication' "$entry" \
        && grep -qi 'original request did not create a ticket' "$entry" \
        && grep -qi 'including when search returns no match' "$entry"; then
        test_pass
    else
        test_fail "an ambiguous create must be reconciled in the confirmed tracker before retrying"
    fi
done

# ── skill-intake ─────────────────────────────────────────────────────────────
test_case "intake: treats a PR as an issue with attached code"
if [[ -f "$IN" ]] && grep -qiE "pull request|PR" "$IN" && grep -qi "issue" "$IN"; then test_pass; else test_fail "must cover PRs on the same state machine as issues"; fi

test_case "intake: defines states and the moves between them"
if [[ -f "$IN" ]] && grep -qiE "needs-info|needs-triage|state" "$IN"; then test_pass; else test_fail "must define the triage states"; fi

test_case "intake: routes to this repo's own trackers, not an invented one"
if [[ -f "$IN" ]] && grep -qE "gh issue|\bbd\b" "$IN"; then test_pass; else test_fail "must use gh and/or bd, the trackers this repo actually has"; fi

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }
info() { printf "%s\n" "$1"; }


assert_output_matches() {
  local output="$1" pattern="$2" label="$3"
  grep -qE "$pattern" <<< "$output" && pass "$label" || fail "$label" "missing: $pattern"
}


agent_ergonomics() {
    local ARCHITECT

    # ── readonly frontmatter ─────────────────────────────────────────────────────

    assert_output_matches "$(grep -c 'get_agent_readonly' "$ALL_SRC" 2>/dev/null || echo 0)" \
      "[1-9]" "get_agent_readonly: function exists"

    # apply_tool_policy must accept a 3rd arg and check is_readonly
    assert_output_matches "$(grep -A15 'apply_tool_policy()' "$ALL_SRC" | head -20)" \
      "agent_name" "apply_tool_policy: accepts agent_name 3rd param"

    # apply_persona must accept a 4th arg and pass it through
    assert_output_matches "$(grep -A8 'apply_persona()' "$ALL_SRC" | head -12)" \
      "agent_name" "apply_persona: accepts agent_name 4th param"

    # readonly: true triggers a TOOL POLICY restriction message
    assert_output_matches "$(grep -E 'readonly.*true|is_readonly' "$ALL_SRC" | head -5)" \
      "is_readonly|readonly" "readonly: is_readonly guard exists in apply_tool_policy"

    # get_agent_readonly parses within frontmatter delimiters (not just head -20)
    assert_output_matches "$(grep -A15 'get_agent_readonly()' "$ALL_SRC")" \
      "awk|BEGIN.*in_fm|frontmatter" "get_agent_readonly: parses within frontmatter delimiters"

    # ── readonly example persona ──────────────────────────────────────────────────
    ARCHITECT="$PROJECT_ROOT/agents/personas/backend-architect.md"
    assert_output_matches "$(grep 'readonly' "$ARCHITECT" 2>/dev/null)" \
      "readonly.*true" "backend-architect: has readonly: true frontmatter"

    # ── user-scope agents ─────────────────────────────────────────────────────────
    assert_output_matches "$(grep -c 'USER_AGENTS_DIR' "$ALL_SRC" 2>/dev/null || echo 0)" \
      "[1-9]" "USER_AGENTS_DIR: constant defined"

    assert_output_matches "$(grep 'USER_AGENTS_DIR' "$ALL_SRC" | grep 'claude/agents' | head -3)" \
      "claude/agents" "USER_AGENTS_DIR: points to ~/.claude/agents"

    assert_output_matches "$(grep -A15 'get_agent_description()' "$ALL_SRC" | head -20)" \
      "USER_AGENTS_DIR" "get_agent_description: checks USER_AGENTS_DIR fallback"

    # ── agent-resume dispatch ────────────────────────────────────────────────────
    assert_output_matches "$(grep -c 'agent-resume' "$ORCHESTRATE" 2>/dev/null || echo 0)" \
      "[1-9]" "agent-resume: dispatch case exists in orchestrate.sh"

    assert_output_matches "$(grep -A5 'agent-resume' "$ORCHESTRATE" | head -10)" \
      "resume_agent" "agent-resume: calls resume_agent() function"

    # ── /octo:resume command file ─────────────────────────────────────────────────
    RESUME_CMD="$PROJECT_ROOT/commands/resume.md"
    assert_output_matches "$(cat "$RESUME_CMD" 2>/dev/null)" \
      "agent-resume" "resume command: references agent-resume backend"
    assert_output_matches "$(cat "$RESUME_CMD" 2>/dev/null)" \
      "Agent Teams" "resume command: mentions Agent Teams requirement"
    assert_output_matches "$(grep 'resume' "$PROJECT_ROOT/.claude-plugin/plugin.json" 2>/dev/null)" \
      "resume" "resume command: registered in plugin.json"
}


agent_return_contracts() {
    local AGENTS_DIR agent_file name

    AGENTS_DIR="$PROJECT_ROOT/.claude/agents"


    # ── All 10 agents have Output Contract section ──────────────────────────────

    for agent_file in "$AGENTS_DIR"/*.md; do
        name=$(basename "$agent_file" .md)
        if grep -q '## Output Contract' "$agent_file" 2>/dev/null; then
            pass "$name has Output Contract section"
        else
            fail "$name has Output Contract section" "missing '## Output Contract'"
        fi
    done

    # ── All agents have COMPLETE/BLOCKED/PARTIAL status markers ─────────────────

    for agent_file in "$AGENTS_DIR"/*.md; do
        name=$(basename "$agent_file" .md)
        if grep -q 'COMPLETE' "$agent_file" && grep -q 'BLOCKED' "$agent_file" && grep -q 'PARTIAL' "$agent_file"; then
            pass "$name has COMPLETE/BLOCKED/PARTIAL statuses"
        else
            fail "$name has COMPLETE/BLOCKED/PARTIAL statuses" "missing one or more status markers"
        fi
    done

    # ── All agents have Confidence field in PARTIAL section ─────────────────────

    for agent_file in "$AGENTS_DIR"/*.md; do
        name=$(basename "$agent_file" .md)
        if grep -q 'Confidence:' "$agent_file" 2>/dev/null; then
            pass "$name has Confidence field"
        else
            fail "$name has Confidence field" "missing Confidence:"
        fi
    done

    # ── score_result_file has contract compliance factor ────────────────────────

    SCORE_FN=$(grep -A60 'score_result_file()' "$ALL_SRC" | head -65)
    if echo "$SCORE_FN" | grep -q 'Factor 5.*[Cc]ontract' 2>/dev/null; then
        pass "score_result_file has Factor 5: contract compliance"
    else
        fail "score_result_file has Factor 5: contract compliance" "missing Factor 5 comment"
    fi

    if echo "$SCORE_FN" | grep -q 'COMPLETE\|BLOCKED\|PARTIAL' 2>/dev/null; then
        pass "score_result_file checks for contract status markers"
    else
        fail "score_result_file checks for contract status markers" "no status marker check"
    fi
}


agent_topology_skill() {
    local SKILL desc_lines desc missing section

    SKILL="$PROJECT_ROOT/.claude/skills/skill-agent-topology/SKILL.md"

    test_case "the skill source exists under .claude/skills"
    if [[ -f "$SKILL" ]]; then
        test_pass
    else
        test_fail "missing $SKILL — skills/ is generated, author the source here"
    fi

    # Everything below needs the file; bail out coherently rather than emitting a
    # cascade of identical failures.
    if [[ ! -f "$SKILL" ]]; then
        return 0
    fi

    # validate-release.sh:413 reads the name with `sed -n '2p'`, so it must be the
    # first frontmatter line or release validation reads an empty name.
    test_case "name is the first frontmatter line and matches the directory"
    if [[ "$(sed -n '2p' "$SKILL")" == "name: skill-agent-topology" ]]; then
        test_pass
    else
        test_fail "line 2 must be exactly 'name: skill-agent-topology', got: $(sed -n '2p' "$SKILL")"
    fi

    test_case "description is a single quoted line"
    desc_lines=$(grep -c '^description:' "$SKILL" || true)
    desc=$(sed -n 's/^description: *"\(.*\)"$/\1/p' "$SKILL")
    if [[ "$desc_lines" == "1" && -n "$desc" ]]; then
        test_pass
    else
        test_fail "need exactly one double-quoted single-line description; found $desc_lines line(s), parsed '$desc'"
    fi

    test_case "the skill is registered in plugin.json"
    if jq -e '.skills[] | select(. == "./skills/skill-agent-topology")' "$PLUGIN_JSON" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "add \"./skills/skill-agent-topology\" to the skills array, or test-docs-sync.sh will fail"
    fi

    test_case "body carries the assembly-standard sections"
    missing=""
    for section in "When To Use" "When Not To Use" "Inputs" "Workflow" \
                   "Stop Or Checkpoint Rules" "Output Contract" "Verification"; do
        grep -qi "^#\+ .*${section}" "$SKILL" || missing="$missing; $section"
    done
    if [[ -z "$missing" ]]; then
        test_pass
    else
        test_fail "missing sections per docs/PLUGIN-ASSEMBLY-STANDARD.md${missing}"
    fi

    # The whole point of the diagnostic. Without collapse as a real outcome it is a
    # rubber stamp that can only ever recommend keeping or adding agents.
    test_case "collapsing to a single agent is a first-class recommendation"
    if grep -qi "single.expert" "$SKILL" && grep -qi "collapse" "$SKILL"; then
        test_pass
    else
        test_fail "the single-expert null must appear as a candidate outcome, and 'collapse' must be a recommendation the skill can return"
    fi

    # There is already a working "is this agent adding anything" gate. Inventing a
    # second, disagreeing metric would be worse than reusing it.
    test_case "cites the existing overlap gate rather than inventing a metric"
    if grep -q "council_persona_overlap_score" "$SKILL"; then
        test_pass
    else
        test_fail "must cite council_persona_overlap_score (scripts/lib/council.sh) as the existing precedent"
    fi

    # #699's own caveat 1. The studied committee deliberated in free text with no
    # independent evidence; Octo's providers bring different models and real search.
    # Without this stated, the skill's first honest run indicts /octo:debate and
    # /octo:council, which is precisely the misreading the issue warned against.
    test_case "states that cross-provider debate is not the studied committee"
    if grep -qi "independent evidence" "$SKILL" && grep -qiE "debate|council" "$SKILL"; then
        test_pass
    else
        test_fail "must state that providers bringing independent evidence are not the free-text committee the study penalised"
    fi

    # Decided in review: cite the framing, ship no coefficients. #701 documents two
    # providers fabricating an "85% confidence threshold" attributed to named
    # authors; hardcoding one simulation's numbers invites the same failure and
    # reads as authority over the user's situation.
    test_case "ships no numeric effect sizes from the cited study"
    if grep -qE '(-|−|\+)[0-9]+\.[0-9]+\*|[0-9]+% more efficient|p < \.[0-9]+' "$SKILL"; then
        test_fail "numeric coefficients must not be shipped; cite the direction, not the numbers"
    else
        test_pass
    fi

    # ...but the direction must survive, or the diagnostic has no tiebreaker and
    # degrades into a worksheet.
    test_case "keeps the ordinal direction that sets the burden of proof"
    if grep -qiE "burden of proof|default is (to )?not|start(s)? from one" "$SKILL"; then
        test_pass
    else
        test_fail "must state that the burden of proof falls on adding a boundary"
    fi

    test_case "names what carries context across a boundary it recommends keeping"
    if grep -qi "carries.*context\|context.*across" "$SKILL"; then
        test_pass
    else
        test_fail "when the diagnostic keeps a boundary it must name what carries context across it"
    fi

    # test-mandatory-compliance.sh requires MANDATORY COMPLIANCE + PROHIBITED in any
    # skill body mentioning orchestrate.sh. This skill is advisory, so the cheaper
    # and more honest route is not to mention it.
    test_case "stays advisory: no orchestrate.sh mention, so no compliance contract needed"
    if grep -q "orchestrate\.sh" "$SKILL"; then
        test_fail "mentioning orchestrate.sh triggers the MANDATORY COMPLIANCE + PROHIBITED contract; refer to /octo: commands instead"
    else
        test_pass
    fi
}


intent_questions() {
    local COMMANDS_DIR COMMANDS_WITH_QUESTIONS MISSING_FILES cmd_file full_path
    local question_count has_question_field has_header_field has_options_field discover_path review_path security_path tdd_path

    COMMANDS_DIR="$PROJECT_ROOT/commands"



    echo -e "${BLUE}🧪 Testing Intent Mode 3-Question Pattern${NC}"
    echo ""

    # Helper functions



    # Commands that should have 3-question pattern directly in the command file
    # Note: debate.md is a skill wrapper and doesn't have questions directly
    COMMANDS_WITH_QUESTIONS=("discover.md" "review.md" "security.md" "tdd.md" "embrace.md")

    # Test 1: Verify all command files exist
    echo "Test 1: Checking if command files exist..."
    MISSING_FILES=0
    for cmd_file in "${COMMANDS_WITH_QUESTIONS[@]}"; do
        if [[ -f "$COMMANDS_DIR/$cmd_file" ]]; then
            pass "Command file exists: $cmd_file"
        else
            fail "Missing command file" "File not found: $COMMANDS_DIR/$cmd_file"
            MISSING_FILES=$((MISSING_FILES + 1))
        fi
    done

    if [[ $MISSING_FILES -gt 0 ]]; then
        echo ""
        echo -e "${RED}❌ Cannot continue - missing command files${NC}"
        return 0
    fi

    # Test 2: Check for "Step 1: Ask Clarifying Questions" section
    echo ""
    echo "Test 2: Checking for clarifying questions section..."
    for cmd_file in "${COMMANDS_WITH_QUESTIONS[@]}"; do
        full_path="$COMMANDS_DIR/$cmd_file"
        if grep -q "Step 1: Ask Clarifying Questions" "$full_path" || \
           grep -q "Ask Clarifying Questions" "$full_path" || \
           grep -q "Clarifying Questions" "$full_path"; then
            pass "$cmd_file has clarifying questions section"
        else
            fail "$cmd_file missing clarifying questions section" "Should have 'Ask Clarifying Questions' section"
        fi
    done

    # Test 3: Check for AskUserQuestion tool usage
    echo ""
    echo "Test 3: Checking for AskUserQuestion tool usage..."
    for cmd_file in "${COMMANDS_WITH_QUESTIONS[@]}"; do
        full_path="$COMMANDS_DIR/$cmd_file"
        if grep -q "AskUserQuestion" "$full_path"; then
            pass "$cmd_file uses AskUserQuestion tool"
        else
            fail "$cmd_file missing AskUserQuestion" "Should use AskUserQuestion tool for questions"
        fi
    done

    # Test 4: Check for 3 questions (questions array)
    echo ""
    echo "Test 4: Checking for 3 questions in each command..."
    for cmd_file in "${COMMANDS_WITH_QUESTIONS[@]}"; do
        full_path="$COMMANDS_DIR/$cmd_file"
        # Count question objects in AskUserQuestion block (both JSON and JS notation)
        question_count=$(grep -E -o '("|'"'"')?question("|'"'"')?\s*:' "$full_path" | wc -l | tr -d ' ')

        if [[ $question_count -ge 3 ]]; then
            pass "$cmd_file has $question_count questions"
        else
            fail "$cmd_file has insufficient questions" "Found $question_count questions, expected at least 3"
        fi
    done

    # Test 5: Check for required question fields (question, header, options)
    echo ""
    echo "Test 5: Checking question structure (question, header, options)..."
    for cmd_file in "${COMMANDS_WITH_QUESTIONS[@]}"; do
        full_path="$COMMANDS_DIR/$cmd_file"
        has_question_field=$(grep -E -c '("|'"'"')?question("|'"'"')?\s*:' "$full_path" || echo 0)
        has_header_field=$(grep -E -c '("|'"'"')?header("|'"'"')?\s*:' "$full_path" || echo 0)
        has_options_field=$(grep -E -c '("|'"'"')?options("|'"'"')?\s*:' "$full_path" || echo 0)

        if [[ $has_question_field -ge 3 ]] && [[ $has_header_field -ge 3 ]] && [[ $has_options_field -ge 3 ]]; then
            pass "$cmd_file has proper question structure"
        else
            fail "$cmd_file has incomplete question structure" \
                "question fields: $has_question_field, header fields: $has_header_field, options fields: $has_options_field"
        fi
    done

    # Test 6: Check for multiSelect field
    echo ""
    echo "Test 6: Checking for multiSelect field..."
    for cmd_file in "${COMMANDS_WITH_QUESTIONS[@]}"; do
        full_path="$COMMANDS_DIR/$cmd_file"
        if grep -E -q '("|'"'"')?multiSelect("|'"'"')?\s*:' "$full_path"; then
            pass "$cmd_file has multiSelect field"
        else
            fail "$cmd_file missing multiSelect field" "Should specify multiSelect for each question"
        fi
    done

    # Test 7: Check for incorporation instructions
    echo ""
    echo "Test 7: Checking for answer incorporation instructions..."
    for cmd_file in "${COMMANDS_WITH_QUESTIONS[@]}"; do
        full_path="$COMMANDS_DIR/$cmd_file"
        if grep -qi "after receiving answers" "$full_path" || \
           grep -qi "incorporate.*answers" "$full_path" || \
           grep -qi "use.*answers" "$full_path"; then
            pass "$cmd_file has incorporation instructions"
        else
            fail "$cmd_file missing incorporation instructions" "Should instruct how to use answers"
        fi
    done

    # Test 8: Verify discover.md has specific questions
    echo ""
    echo "Test 8: Checking discover.md specific questions..."
    discover_path="$COMMANDS_DIR/discover.md"
    if (grep -qi "depth\|intensity" "$discover_path") && \
       grep -q "focus" "$discover_path" && \
       (grep -q "output" "$discover_path" || grep -q "format" "$discover_path"); then
        pass "discover.md has appropriate question topics (intensity/depth, focus, output)"
    else
        fail "discover.md missing expected question topics" "Should ask about intensity/depth, focus, and output format"
    fi

    # Test 9: Verify review.md has specific questions
    echo ""
    echo "Test 9: Checking review.md specific questions..."
    review_path="$COMMANDS_DIR/review.md"
    if grep -q "Target\|target\|staged\|provenance\|Provenance" "$review_path" && \
       grep -q "Focus\|focus\|correctness\|security" "$review_path" && \
       grep -q "Publish\|publish\|inline\|PR" "$review_path"; then
        pass "review.md has appropriate question topics (target, focus, publish)"
    else
        fail "review.md missing expected question topics" "Should ask about target, focus, and publish"
    fi

    # Test 10: Verify security.md has specific questions
    echo ""
    echo "Test 10: Checking security.md specific questions..."
    security_path="$COMMANDS_DIR/security.md"
    if (grep -q "threat" "$security_path" || grep -q "attack" "$security_path") && \
       grep -q "compliance" "$security_path" && \
       grep -q "risk" "$security_path"; then
        pass "security.md has appropriate question topics (threat model, compliance, risk)"
    else
        fail "security.md missing expected question topics" "Should ask about threat model, compliance, and risk tolerance"
    fi

    # Test 11: Verify tdd.md has specific questions
    echo ""
    echo "Test 11: Checking tdd.md specific questions..."
    tdd_path="$COMMANDS_DIR/tdd.md"
    if grep -q "coverage" "$tdd_path" && \
       (grep -q "style" "$tdd_path" || grep -q "approach" "$tdd_path") && \
       grep -q "complexity" "$tdd_path"; then
        pass "tdd.md has appropriate question topics (coverage, style, complexity)"
    else
        fail "tdd.md missing expected question topics" "Should ask about coverage, style, and complexity"
    fi

    # Test 12: Verify all core workflow commands have been checked
    echo ""
    echo "Test 12: Summary of core workflow commands with questions..."
    info "Commands with 3-question pattern: discover, review, security, tdd, embrace"
    info "Note: debate.md is a skill wrapper and loads skill-debate.md"
    pass "All applicable workflow commands have been validated"

    # Summary
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "${BLUE}Test Summary${NC}"
}


interactive_commands() {
    local INTERACTIVE_CC_COMMANDS GUARDRAIL_PATTERNS GUARDRAIL_COMMANDS cmd cc f name bypass_found has_interactive has_cli

    # ── Interactive commands MUST have AskUserQuestion ─────────────────────────────
    # These commands are interactive by design and must ALWAYS present UI

    # CC-facing files (commands/) are what the agent actually reads.
    # These are the authoritative versions that must have interactive UX.
    # v9.44: doctor removed — /octo:doctor was retired in v9.41.0 to preserve
    # Claude Code's native /doctor (diagnostics live in skills/skill-doctor).
    INTERACTIVE_CC_COMMANDS="setup model-config"

    echo "=== Interactive Command Requirements ==="

    for cmd in $INTERACTIVE_CC_COMMANDS; do
        cc="$PROJECT_ROOT/commands/${cmd}.md"

        if [[ -f "$cc" ]]; then
            if grep -q 'AskUserQuestion' "$cc" 2>/dev/null; then
                pass "$cmd.md has AskUserQuestion"
            else
                fail "$cmd.md missing AskUserQuestion" "Interactive commands must use AskUserQuestion"
            fi
        else
            fail "$cmd.md file missing" "$cc not found"
        fi
    done

    # ── Interactive commands MUST have "never dismiss" guardrails ─────────────────
    # These phrases prevent the agent from silently skipping the interactive flow

    echo ""
    echo "=== Never-Dismiss Guardrails ==="

    GUARDRAIL_PATTERNS="MUST always run|Never silently dismiss|CRITICAL.*always.*flow|ALWAYS show"

    # Only check setup and model-config — doctor is a diagnostic tool that
    # shows results and offers fixes, its interactive UX is different
    GUARDRAIL_COMMANDS="setup model-config"

    for cmd in $GUARDRAIL_COMMANDS; do
        cc="$PROJECT_ROOT/commands/${cmd}.md"
        if [[ -f "$cc" ]]; then
            if grep -qEi "$GUARDRAIL_PATTERNS" "$cc" 2>/dev/null; then
                pass "$cmd.md has never-dismiss guardrail"
            else
                fail "$cmd.md missing never-dismiss guardrail" "Must contain one of: $GUARDRAIL_PATTERNS"
            fi
        fi
    done

    # ── Interactive commands MUST have "Your first output line MUST be" ────────────
    # This ensures the command always produces visible output (can't be silently dismissed)

    echo ""
    echo "=== Mandatory First Output Line ==="

    for cmd in $INTERACTIVE_CC_COMMANDS; do
        cc="$PROJECT_ROOT/commands/${cmd}.md"
        if [[ -f "$cc" ]]; then
            if grep -q 'Your first output line MUST be' "$cc" 2>/dev/null; then
                pass "$cmd.md has mandatory first output line"
            else
                fail "$cmd.md missing mandatory first output line" "Must contain 'Your first output line MUST be'"
            fi
        fi
    done

    # ── Setup command must NOT have "skip the detailed setup" or "returning user" bypass ──
    # These phrases historically caused agents to dismiss returning users

    echo ""
    echo "=== Anti-Bypass Phrases ==="

    # These phrases historically caused agents to dismiss returning users.
    # We search for them as INSTRUCTIONS (not as part of "Never say X" guardrails).
    # Pattern: lines that instruct to skip, not lines that forbid skipping.

    f="$PROJECT_ROOT/commands/setup.md"
    if [[ -f "$f" ]]; then
        name="$(basename "$f")"
        # Look for lines that INSTRUCT skipping (not lines that say "Never skip")
        # grep -v filters out guardrail lines first, then checks for bypass
        bypass_found=$(grep -Ei "skip the detailed setup sections|this is a returning user.*Skip" "$f" 2>/dev/null \
            | grep -viE "Never|MUST NOT|CRITICAL|MUST always" || true)
        if [[ -n "$bypass_found" ]]; then
            fail "$name contains bypass phrase" "Remove phrases that allow agent to skip interactive flow: $bypass_found"
        else
            pass "$name free of bypass phrases"
        fi
    fi

    # ── model-config must support both interactive (no args) and CLI (with args) ──

    echo ""
    echo "=== Dual-Mode Support ==="

    f="$PROJECT_ROOT/commands/model-config.md"
    if [[ -f "$f" ]]; then
        name="$(basename "$f")"
        has_interactive=$(grep -c 'Interactive Menu\|Interactive.*AskUserQuestion\|no arguments.*interactive' "$f" 2>/dev/null || true)
        has_cli=$(grep -c 'CLI.*EXECUTION CONTRACT\|direct arguments\|WITH arguments.*skip' "$f" 2>/dev/null || true)

        if [[ "$has_interactive" -gt 0 && "$has_cli" -gt 0 ]]; then
            pass "$name has both interactive and CLI modes"
        elif [[ "$has_interactive" -eq 0 ]]; then
            fail "$name missing interactive mode" "Must support no-args interactive flow"
        else
            fail "$name missing CLI mode" "Must support direct argument execution"
        fi
    fi
}


lifecycle_commands() {
    local LIFECYCLE_SKILLS skill skill_file skill_path STATUS_SKILL ISSUES_SKILL ROLLBACK_SKILL RESUME_SKILL SHIP_SKILL
    local cmd cmd_file

    echo -e "${BLUE}🧪 Testing v7.22.0 Lifecycle Commands${NC}"
    echo ""




    LIFECYCLE_SKILLS=(
        "skill-status"
        "skill-issues"
        "skill-rollback"
        "skill-resume"
        "skill-ship"
    )

    echo "Test 1: Checking lifecycle skill files exist..."
    for skill in "${LIFECYCLE_SKILLS[@]}"; do
        skill_file="$(resolve_claude_skill_path "$skill")"
        if [[ -f "$skill_file" ]]; then
            pass "$skill exists"
        else
            fail "$skill not found" "Expected: $skill_file"
        fi
    done

    echo ""
    echo "Test 2: Checking skill files have proper frontmatter..."
    for skill in "${LIFECYCLE_SKILLS[@]}"; do
        skill_file="$(resolve_claude_skill_path "$skill")"
        if [[ -f "$skill_file" ]]; then
            if head -1 "$skill_file" | grep -q "^---$"; then
                pass "$skill has frontmatter delimiter"
            else
                fail "$skill missing frontmatter" "Should start with ---"
            fi
        fi
    done

    echo ""
    echo "Test 3: Checking skills reference octo-state.sh..."
    for skill in "${LIFECYCLE_SKILLS[@]}"; do
        skill_file="$(resolve_claude_skill_path "$skill")"
        if [[ -f "$skill_file" ]]; then
            if grep -q "octo-state.sh" "$skill_file"; then
                pass "$skill references octo-state.sh"
            else
                info "$skill does not reference octo-state.sh (may be intentional)"
            fi
        fi
    done

    echo ""
    echo "Test 4: Checking skills are registered in plugin.json..."
    for skill in "${LIFECYCLE_SKILLS[@]}"; do
        skill_path="./skills/$skill"
        if grep -q "\"$skill_path\"" "$PLUGIN_JSON"; then
            pass "$skill registered in plugin.json"
        else
            fail "$skill not registered" "Should be in plugin.json skills array"
        fi
    done

    echo ""
    echo "Test 5: Checking skill-status.md content..."
    STATUS_SKILL="$(resolve_claude_skill_path "skill-status")"
    if [[ -f "$STATUS_SKILL" ]]; then
        if grep -qi "status\|dashboard\|progress" "$STATUS_SKILL"; then
            pass "skill-status.md mentions status/dashboard/progress"
        else
            fail "skill-status.md missing key content" "Should mention status, dashboard, or progress"
        fi
    fi

    echo ""
    echo "Test 6: Checking skill-issues.md content..."
    ISSUES_SKILL="$(resolve_claude_skill_path "skill-issues")"
    if [[ -f "$ISSUES_SKILL" ]]; then
        if grep -qi "issue\|track\|CRUD\|add\|resolve" "$ISSUES_SKILL"; then
            pass "skill-issues.md mentions issue tracking"
        else
            fail "skill-issues.md missing key content" "Should mention issue tracking operations"
        fi
    fi

    echo ""
    echo "Test 7: Checking skill-rollback.md content..."
    ROLLBACK_SKILL="$(resolve_claude_skill_path "skill-rollback")"
    if [[ -f "$ROLLBACK_SKILL" ]]; then
        if grep -qi "rollback\|checkpoint\|restore\|git.*tag" "$ROLLBACK_SKILL"; then
            pass "skill-rollback.md mentions rollback/checkpoint"
        else
            fail "skill-rollback.md missing key content" "Should mention rollback or checkpoint"
        fi
    fi

    echo ""
    echo "Test 8: Checking skill-resume.md content..."
    RESUME_SKILL="$(resolve_claude_skill_path "skill-resume")"
    if [[ -f "$RESUME_SKILL" ]]; then
        if grep -qi "resume\|restore\|session\|context" "$RESUME_SKILL"; then
            pass "skill-resume.md mentions resume/session"
        else
            fail "skill-resume.md missing key content" "Should mention resume or session restoration"
        fi
    fi

    echo ""
    echo "Test 9: Checking skill-ship.md content..."
    SHIP_SKILL="$(resolve_claude_skill_path "skill-ship")"
    if [[ -f "$SHIP_SKILL" ]]; then
        if grep -qi "ship\|deliver\|multi-ai\|validation" "$SHIP_SKILL"; then
            pass "skill-ship.md mentions ship/deliver"
        else
            fail "skill-ship.md missing key content" "Should mention ship or delivery validation"
        fi
    fi

    echo ""
    echo "Test 10: Checking templates directory..."
    TEMPLATES_DIR="$PROJECT_ROOT/config/templates"
    EXPECTED_TEMPLATES=(
        "PROJECT.md.template"
        "ROADMAP.md.template"
        "STATE.md.template"
        "config.json.template"
        "ISSUES.md.template"
        "LESSONS.md.template"
    )

    for template in "${EXPECTED_TEMPLATES[@]}"; do
        if [[ -f "$TEMPLATES_DIR/$template" ]]; then
            pass "$template exists"
        else
            fail "$template not found" "Expected: $TEMPLATES_DIR/$template"
        fi
    done

    echo ""
    echo "Test 11: Checking CHANGELOG.md has version entries..."
    CHANGELOG="$PROJECT_ROOT/CHANGELOG.md"
    if [[ -f "$CHANGELOG" ]]; then
        if grep -qE '^## \[[0-9]+\.[0-9]+\.[0-9]+\]' "$CHANGELOG"; then
            pass "CHANGELOG.md has version entries"
        else
            fail "CHANGELOG.md missing version entries" "Should have at least one version"
        fi
    fi

    echo ""
    echo "Test 12: Checking COMMAND-REFERENCE.md updated..."
    CMD_REF="$PROJECT_ROOT/docs/COMMAND-REFERENCE.md"
    if [[ -f "$CMD_REF" ]]; then
        lifecycle_features=("Status" "Issues" "Rollback" "Resume" "Ship")
        if grep -q "These are manual-only plugin skills, not standalone.*commands" "$CMD_REF"; then
            pass "COMMAND-REFERENCE.md marks lifecycle features as explicit-only skills"
        else
            fail "COMMAND-REFERENCE.md missing lifecycle note" "Should explain these are explicit-only skills"
        fi
        for feature in "${lifecycle_features[@]}"; do
            if grep -q "### \`$feature\`" "$CMD_REF"; then
                pass "COMMAND-REFERENCE.md documents $feature lifecycle feature"
            else
                fail "COMMAND-REFERENCE.md missing $feature section" "Should document the lifecycle feature"
            fi
        done
    fi

    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "${BLUE}Test Summary${NC}"
}


multi_command() {
    local COMMAND_FILE OLD_FILE COMMAND_NAME SKILL_FILE REFERENCE_DOC

    echo -e "${BLUE}🧪 Testing /octo:multi command implementation${NC}"
    echo ""

    # Helper functions



    # Test 1: Command file exists
    echo "Test 1: Checking if multi.md exists..."
    COMMAND_FILE="$PROJECT_ROOT/commands/multi.md"
    if [[ -f "$COMMAND_FILE" ]]; then
        pass "Command file exists at commands/multi.md"
    else
        fail "Command file not found" "Expected: $COMMAND_FILE"
    fi

    # Test 2: Old parallel-agents.md should NOT exist
    echo ""
    echo "Test 2: Checking old parallel-agents.md is removed..."
    OLD_FILE="$PROJECT_ROOT/commands/parallel-agents.md"
    if [[ ! -f "$OLD_FILE" ]]; then
        pass "Old parallel-agents.md file is removed"
    else
        fail "Old file still exists" "File should be removed: $OLD_FILE"
    fi

    # Test 3: Command frontmatter has correct name
    echo ""
    echo "Test 3: Validating command frontmatter..."
    if [[ -f "$COMMAND_FILE" ]]; then
        COMMAND_NAME=$(grep '^command:' "$COMMAND_FILE" | sed 's/command:[[:space:]]*//')
        if [[ "$COMMAND_NAME" == "multi" ]]; then
            pass "Command name is 'multi' in frontmatter"
        else
            fail "Incorrect command name" "Expected: 'multi', Got: '$COMMAND_NAME'"
        fi
    fi

    # Test 4: No aliases in frontmatter
    echo ""
    echo "Test 4: Checking for aliases..."
    if [[ -f "$COMMAND_FILE" ]]; then
        if grep -q '^aliases:' "$COMMAND_FILE"; then
            fail "Aliases found in frontmatter" "Command should have no aliases"
        else
            pass "No aliases in frontmatter (as expected)"
        fi
    fi

    # Test 5: Command registered in plugin.json
    echo ""
    echo "Test 5: Checking plugin.json registration..."
    if grep -q '"\./commands/multi\.md"' "$PLUGIN_JSON"; then
        pass "Command registered in plugin.json"
    else
        fail "Command not registered" "plugin.json should contain multi.md"
    fi

    # Test 6: Old parallel-agents.md NOT in plugin.json commands array
    echo ""
    echo "Test 6: Checking old command removed from plugin.json..."
    if grep -q '"\./commands/parallel-agents\.md"' "$PLUGIN_JSON"; then
        fail "Old command still registered" "plugin.json commands should not contain parallel-agents.md"
    else
        pass "Old command removed from plugin.json"
    fi

    # Test 7: Skill file has priority triggers
    echo ""
    echo "Test 7: Validating skill priority triggers..."
    SKILL_FILE="$(resolve_claude_skill_path "skill-parallel-agents")"
    if grep -q 'PRIORITY TRIGGERS' "$SKILL_FILE"; then
        pass "PRIORITY TRIGGERS section exists in skill file"
    else
        fail "Missing PRIORITY TRIGGERS" "skill-parallel-agents.md should have priority triggers"
    fi

    # Test 8: Priority triggers include /octo:multi
    echo ""
    echo "Test 8: Checking /octo:multi in priority triggers..."
    if grep -A 5 'PRIORITY TRIGGERS' "$SKILL_FILE" | grep -q '/octo:multi'; then
        pass "/octo:multi found in priority triggers"
    else
        fail "/octo:multi not in triggers" "Priority triggers should include /octo:multi"
    fi

    # Test 9: Old command aliases removed from triggers
    echo ""
    echo "Test 9: Checking old aliases removed from triggers..."
    if grep -A 5 'PRIORITY TRIGGERS' "$SKILL_FILE" | grep -qE '(parallel-agents|all-providers)'; then
        fail "Old aliases still in triggers" "parallel-agents and all-providers should be removed"
    else
        pass "Old command aliases removed from triggers"
    fi

    # Test 10: Force Multi-Provider Mode section exists
    echo ""
    echo "Test 10: Checking Force Multi-Provider Mode section..."
    if grep -q '## Force Multi-Provider Mode' "$SKILL_FILE"; then
        pass "Force Multi-Provider Mode section exists"
    else
        fail "Missing section" "Skill should have Force Multi-Provider Mode section"
    fi

    # Test 11: Natural language triggers preserved
    echo ""
    echo "Test 11: Checking natural language triggers..."
    if grep -A 5 'PRIORITY TRIGGERS' "$SKILL_FILE" | grep -q 'run this with all providers'; then
        pass "Natural language triggers preserved"
    else
        fail "Natural language triggers missing" "Triggers should include 'run this with all providers'"
    fi

    # Test 12: COMMAND-REFERENCE.md documentation updated
    echo ""
    echo "Test 12: Validating COMMAND-REFERENCE.md documentation..."
    REFERENCE_DOC="$PROJECT_ROOT/docs/COMMAND-REFERENCE.md"
    if grep -q '### `/octo:multi`' "$REFERENCE_DOC"; then
        pass "COMMAND-REFERENCE.md has /octo:multi section"
    else
        fail "Missing documentation section" "COMMAND-REFERENCE.md should have a /octo:multi section"
    fi

    # Test 13: COMMAND-REFERENCE.md shows only /octo:multi
    echo ""
    echo "Test 13: Checking COMMAND-REFERENCE.md command syntax..."
    if grep -A 8 '### `/octo:multi`' "$REFERENCE_DOC" | grep -q '/octo:multi'; then
        pass "COMMAND-REFERENCE.md shows /octo:multi command"
    else
        fail "Documentation missing command" "COMMAND-REFERENCE.md should document /octo:multi"
    fi

    # Test 14: No parallel-agents references in COMMAND-REFERENCE.md
    echo ""
    echo "Test 14: Checking for old command references in docs..."
    if grep -q 'parallel-agents' "$REFERENCE_DOC"; then
        fail "Old command name in docs" "COMMAND-REFERENCE.md should not reference parallel-agents"
    else
        pass "No references to old command name in docs"
    fi

    # Test 15: Command file has no references to old command names
    echo ""
    echo "Test 15: Checking command file content..."
    if [[ -f "$COMMAND_FILE" ]]; then
        if grep -qi 'parallel-agents' "$COMMAND_FILE"; then
            fail "Old command name in file" "multi.md should not reference parallel-agents"
        else
            pass "Command file contains no old command references"
        fi
    fi

    # Test 16: Provider readiness comes from the shared helper
    echo ""
    echo "Test 16: Checking shared provider readiness wiring..."
    if grep -Fq 'scripts/helpers/check-providers.sh' "$COMMAND_FILE" &&
       ! grep -Fq 'checkCommandAvailable' "$COMMAND_FILE"; then
        pass "Provider readiness uses check-providers.sh"
    else
        fail "Provider readiness is fictional or duplicated" "multi.md must call check-providers.sh and remove checkCommandAvailable"
    fi

    # Summary
    echo ""
    echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
    echo -e "${BLUE}Test Summary${NC}"
}


proactive_suggestions() {
    local SKILL CMD_COUNT

    SKILL="$(resolve_claude_skill_path "skill-context-detection")"


    # ── Section header present ────────────────────────────────────────────

    if grep -q 'Proactive.*Suggestions' "$SKILL" 2>/dev/null; then
        pass "skill-context-detection.md mentions Proactive Suggestions"
    else
        fail "skill-context-detection.md mentions Proactive Suggestions" "missing section header"
    fi

    # ── Suggestion mapping table ──────────────────────────────────────────

    if grep -q 'Detected Context.*Suggestion' "$SKILL" 2>/dev/null; then
        pass "Contains suggestion mapping table header"
    else
        fail "Contains suggestion mapping table header" "missing table header row"
    fi

    # ── At least 5 commands in suggestions ────────────────────────────────

    CMD_COUNT=$(grep -cE '/octo:(brainstorm|plan|debug|tdd|review|deliver|research|security)' "$SKILL" 2>/dev/null || echo 0)
    if [[ "$CMD_COUNT" -ge 5 ]]; then
        pass "Mentions at least 5 commands in suggestions ($CMD_COUNT found)"
    else
        fail "Mentions at least 5 commands in suggestions" "only $CMD_COUNT found"
    fi

    # ── Opt-out mechanism ─────────────────────────────────────────────────

    if grep -q 'OCTO_PROACTIVE_SUGGESTIONS' "$SKILL" 2>/dev/null; then
        pass "Mentions opt-out mechanism (OCTO_PROACTIVE_SUGGESTIONS)"
    else
        fail "Mentions opt-out mechanism (OCTO_PROACTIVE_SUGGESTIONS)" "missing preference variable"
    fi

    # ── Persistent preferences ────────────────────────────────────────────

    if grep -q 'preferences.json' "$SKILL" 2>/dev/null; then
        pass "Mentions persistent preferences file"
    else
        fail "Mentions persistent preferences file" "missing preferences.json"
    fi

    # ── Re-enable mechanism ───────────────────────────────────────────────

    if grep -qi 're-enable\|turn on tips\|be proactive' "$SKILL" 2>/dev/null; then
        pass "Mentions re-enable mechanism"
    else
        fail "Mentions re-enable mechanism" "missing re-enable instructions"
    fi

    # ── Detection signals ─────────────────────────────────────────────────

    if grep -q 'Detection Signals' "$SKILL" 2>/dev/null; then
        pass "Mentions detection signals section"
    else
        fail "Mentions detection signals section" "missing Detection Signals"
    fi

    # ── Non-intrusive format ──────────────────────────────────────────────

    if grep -qi 'non-intrusive' "$SKILL" 2>/dev/null; then
        pass "Mentions non-intrusive format"
    else
        fail "Mentions non-intrusive format" "missing non-intrusive reference"
    fi

    # ── Dev mode vs knowledge work ────────────────────────────────────────

    if grep -qi 'dev mode.*knowledge\|knowledge work' "$SKILL" 2>/dev/null; then
        pass "Mentions dev mode vs knowledge work distinction"
    else
        fail "Mentions dev mode vs knowledge work distinction" "missing mode distinction"
    fi

    # ── Tool usage signal ─────────────────────────────────────────────────

    if grep -q 'tool usage\|Bash calls' "$SKILL" 2>/dev/null; then
        pass "Detects work stage from tool usage patterns"
    else
        fail "Detects work stage from tool usage patterns" "missing tool usage signal"
    fi

    # ── Git state signal ──────────────────────────────────────────────────

    if grep -q 'Git state\|uncommitted' "$SKILL" 2>/dev/null; then
        pass "Detects work stage from git state"
    else
        fail "Detects work stage from git state" "missing git state signal"
    fi

    # ── No attribution to gstack ─────────────────────────────────────────

    if grep -qi 'gstack' "$SKILL" 2>/dev/null; then
        fail "No attribution references to gstack" "found gstack reference"
    else
        pass "No attribution references to gstack"
    fi
}


assert_file_matches() {
  local file="$1" pattern="$2" label="$3"
  [[ $(grep -cE "$pattern" "$file") -gt 0 ]] && pass "$label" || fail "$label" "missing: $pattern"
}


smart_router() {
    local OCTO_MD LEGACY_MD COMMANDS_DIR SKILLS_DIR SKILL_TARGETS target cmd_name cmd_file skill_pattern
    local UNIQUE_WORKFLOWS

    OCTO_MD="$PROJECT_ROOT/commands/auto.md"
    LEGACY_MD="$PROJECT_ROOT/commands/octo.md"
    COMMANDS_DIR="$PROJECT_ROOT/commands"
    SKILLS_DIR="$PROJECT_ROOT/.claude/skills"


    # ── auto.md exists and has v3.0+ metadata ─────────────────────────────────────

    [[ -f "$OCTO_MD" ]] && pass "auto.md exists" || fail "auto.md exists" "file not found"
    local router_version router_updated router_major router_minor router_patch
    router_version="$(awk '/^---$/{c++; next} c==1 && /^version:/{print $2; exit}' "$OCTO_MD")"
    if [[ "$router_version" =~ ^([0-9]+)\.([0-9]+)\.([0-9]+)$ ]]; then
        router_major="${BASH_REMATCH[1]}"
        router_minor="${BASH_REMATCH[2]}"
        router_patch="${BASH_REMATCH[3]}"
        if (( router_major > 3 || (router_major == 3 && (router_minor > 0 || router_patch >= 0)) )); then
            pass "version is >= 3.0.0 ($router_version)"
        else
            fail "version is >= 3.0.0" "found $router_version"
        fi
    else
        fail "version is >= 3.0.0" "invalid or missing frontmatter version: '$router_version'"
    fi
    router_updated="$(awk '/^---$/{c++; next} c==1 && /^updated:/{print $2; exit}' "$OCTO_MD")"
    if [[ "$router_updated" =~ ^([0-9]{4})-([0-9]{2})-([0-9]{2})$ ]] && (( 10#${BASH_REMATCH[1]} >= 2026 )); then
        pass "updated date is valid ISO date ($router_updated)"
    else
        fail "updated date is valid ISO date" "invalid or missing frontmatter updated: '$router_updated'"
    fi

    # ── legacy octo.md retired in v12.0.0 in favor of /octo:auto ─────────────────

    [[ ! -e "$LEGACY_MD" ]] && pass "legacy octo.md retired in v12" || fail "legacy octo.md retired in v12" "file still exists"
    if jq -e '.removed_in_v12.octo.destination == "auto" and .removed_in_v12.octo.replacement == "/octo:auto"' "$PROJECT_ROOT/config/command-compatibility.json" >/dev/null; then
        pass "retired octo mapping points to /octo:auto"
    else
        fail "retired octo mapping points to /octo:auto" "missing removed_in_v12.octo entry"
    fi

    # ── EXECUTION CONTRACT structure ──────────────────────────────────────────────

    assert_file_matches "$OCTO_MD" "EXECUTION CONTRACT" "has EXECUTION CONTRACT section"
    assert_file_matches "$OCTO_MD" "STEP 1.*Input Validation" "STEP 1: Input Validation"
    assert_file_matches "$OCTO_MD" "STEP 2.*Meta Command" "STEP 2: Meta Command Check"
    assert_file_matches "$OCTO_MD" "STEP 3.*Analyze Intent" "STEP 3: Analyze Intent"
    assert_file_matches "$OCTO_MD" "STEP 4.*Determine Confidence" "STEP 4: Determine Confidence"
    assert_file_matches "$OCTO_MD" "STEP 5.*Route" "STEP 5: Route Based on Confidence"
    assert_file_matches "$OCTO_MD" "STEP 6.*Visual Indicators" "STEP 6: Display Visual Indicators"
    assert_file_matches "$OCTO_MD" "STEP 7.*Routing" "STEP 7: Record Routing Decision"

    # ── Priority ordering exists ──────────────────────────────────────────────────

    assert_file_matches "$OCTO_MD" "Priority 1.*Specialized" "Priority 1 — Specialized section"
    assert_file_matches "$OCTO_MD" "Priority 2.*Core" "Priority 2 — Core section"
    assert_file_matches "$OCTO_MD" "Priority 3.*Build" "Priority 3 — Build section"

    # ── All 17 routable workflows have valid skill targets ────────────────────────

    # Extract skill targets from routing table (octo:xxx patterns)
    SKILL_TARGETS=(
      "octo:embrace"
      "octo:parallel"
      "octo:spec"
      "octo:security"
      "octo:tdd"
      "octo:debug"
      "octo:design-ui-ux"
      "octo:prd"
      "octo:brainstorm"
      "octo:deck"
      "octo:docs"
      "octo:discover"
      "octo:review"
      "octo:debate"
      "octo:develop"
      "octo:plan"
      "octo:quick"
    )

    local ROUTED_TARGETS
    ROUTED_TARGETS="$(awk '
        /^### STEP 3:/ { in_step3 = 1; next }
        /^### STEP 4:/ { in_step3 = 0 }
        in_step3 && /^\|/ {
            n = split($0, cols, "|")
            if (n >= 4) {
                tok = cols[4]
                gsub(/[`[:space:]]/, "", tok)
                if (tok ~ /^octo:[a-z-]+$/) print tok
            }
        }
    ' "$OCTO_MD")"

    for target in "${SKILL_TARGETS[@]}"; do
      # Verify target appears in the Routes To column of the STEP 3 routing tables
      if printf '%s\n' "$ROUTED_TARGETS" | grep -Fxq "$target"; then
        pass "routes to $target"
      else
        fail "routes to $target" "not found in STEP 3 routing tables Routes To column"
      fi
    done

    # ── Verify each routed skill has a matching command or skill file ──────────────

    for target in "${SKILL_TARGETS[@]}"; do
      # Strip "octo:" prefix to get command name
      cmd_name="${target#octo:}"
      cmd_file="$COMMANDS_DIR/${cmd_name}.md"
      skill_pattern="$SKILLS_DIR/*${cmd_name}*"

      if [[ -f "$cmd_file" ]] || ls $skill_pattern >/dev/null 2>&1; then
        pass "$target has backing file"
      else
        fail "$target has backing file" "no command or skill file found for $cmd_name"
      fi
    done

    # ── Bug fix: no reference to non-existent "validate" skill ────────────────────

    if [[ $(grep -c 'Skill.*"validate"' "$OCTO_MD") -eq 0 ]]; then
      pass "no reference to non-existent 'validate' skill (P0 fix)"
    else
      fail "no reference to non-existent 'validate' skill" "found Skill: validate — should be review"
    fi

    # ── Decision tree (not percentage-based) confidence scoring ───────────────────

    assert_file_matches "$OCTO_MD" "decision tree" "uses decision tree for confidence"
    if [[ $(grep -c "matching keywords.*total keywords.*100" "$OCTO_MD") -eq 0 ]]; then
      pass "no percentage-based scoring formula"
    else
      fail "no percentage-based scoring formula" "found old percentage formula"
    fi

    # ── Input length guard ────────────────────────────────────────────────────────

    assert_file_matches "$OCTO_MD" "500 characters" "has input length guard (500 chars)"

    # ── Meta command handler ──────────────────────────────────────────────────────

    assert_file_matches "$OCTO_MD" "help.*list.*commands" "meta command check includes help/list/commands"

    # ── Complete fallback menu lists all expected workflows ───────────────────────

    local MENU_WORKFLOWS missing_menu_targets=""
    MENU_WORKFLOWS="$(awk '
        /^\*\*STEP 5c/ { in_menu = 1; next }
        /^### STEP 6:/ { in_menu = 0 }
        in_menu { print }
    ' "$OCTO_MD" | grep -oE 'octo:[a-z-]+' | sort -u)"
    UNIQUE_WORKFLOWS="$(printf '%s\n' "$MENU_WORKFLOWS" | grep -c '^octo:' || true)"
    for target in "${SKILL_TARGETS[@]}"; do
        if ! printf '%s\n' "$MENU_WORKFLOWS" | grep -Fxq "$target"; then
            missing_menu_targets="$missing_menu_targets $target"
        fi
    done
    if [[ $UNIQUE_WORKFLOWS -ge 17 && -z "$missing_menu_targets" ]]; then
      pass "fallback menu lists all expected workflows ($UNIQUE_WORKFLOWS found)"
    else
      fail "fallback menu lists all expected workflows" "found=$UNIQUE_WORKFLOWS missing=[${missing_menu_targets# }]"
    fi

    # ── Fallback menu has category groupings ──────────────────────────────────────

    assert_file_matches "$OCTO_MD" "Core Workflows:" "fallback menu has Core Workflows category"
    assert_file_matches "$OCTO_MD" "Engineering:" "fallback menu has Engineering category"
    assert_file_matches "$OCTO_MD" "Creative.*Documentation:" "fallback menu has Creative & Documentation category"

    # ── Routing memory / learning ─────────────────────────────────────────────────

    assert_file_matches "$OCTO_MD" "auto-memory" "references auto-memory for routing corrections"
    assert_file_matches "$OCTO_MD" "routing.log" "references routing.log for analytics"

    # ── Visual indicators section ─────────────────────────────────────────────────

    assert_file_matches "$OCTO_MD" "CLAUDE OCTOPUS ACTIVATED" "has visual indicator banner template"

    # ── Prohibited actions ────────────────────────────────────────────────────────

    assert_file_matches "$OCTO_MD" "Prohibited" "has Prohibited Actions section"
    assert_file_matches "$OCTO_MD" "following the selected command file" "prohibits simulating workflow execution"

    # ── No chain workflows documentation (removed — not implemented) ──────────────

    if [[ $(grep -ci "chain workflow" "$OCTO_MD") -eq 0 ]]; then
      pass "no chain workflows documentation (removed unimplemented feature)"
    else
      fail "no chain workflows documentation" "found 'chain workflow' — was supposed to be removed"
    fi

    # ── No model override example (security concern removed) ──────────────────────

    if [[ $(grep -c "OCTOPUS_CODEX_MODEL" "$OCTO_MD") -eq 0 ]]; then
      pass "no model override example (security concern removed)"
    else
      fail "no model override example" "found OCTOPUS_CODEX_MODEL — should be removed"
    fi
}


# The agent source checks share one read-only snapshot.
agent_contracts() {
    local group_tmp="$TEST_TMP_DIR/agent-contracts" ALL_SRC
    local ORCHESTRATE="$PROJECT_ROOT/scripts/orchestrate.sh"
    mkdir -p "$group_tmp"
    ALL_SRC="$group_tmp/orchestrate-sources.sh"
    cat "$ORCHESTRATE" "$PROJECT_ROOT/scripts/lib/"*.sh > "$ALL_SRC"
    agent_ergonomics
    agent_return_contracts
}

agent_contracts
agent_topology_skill
intent_questions
interactive_commands
lifecycle_commands
multi_command
proactive_suggestions
smart_router

test_summary
