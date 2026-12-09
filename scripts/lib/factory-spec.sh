#!/usr/bin/env bash
# factory-spec.sh — NLSpec factory pipeline: spec scoring, parsing, scenarios, satisfaction
# Functions: assess_spec_maturity, parse_factory_spec, generate_factory_scenarios, score_nlspec_quality, score_satisfaction, generate_factory_report
# Extracted from orchestrate.sh (v9.7.8)
# Source-safe: no main execution block.

# ═══════════════════════════════════════════════════════════════════════════
# DARK FACTORY MODE — Spec-in, software-out autonomous pipeline (v8.25.0)
# Issue #37: E19 (Scenario Holdout) + E21 (Satisfaction Scoring) + E22 (Factory)
# ═══════════════════════════════════════════════════════════════════════════

_factory_maturity_section_flags() {
    LC_ALL=C awk '
        function indentation_columns(text, start, end, column,    i) {
            for (i = start; i < end; i++) {
                column += substr(text, i, 1) == "\t" ? 4 - column % 4 : 1
            }
            return column
        }
        function list_marker_end(text, start,    pos, char) {
            pos = start
            char = substr(text, pos, 1)
            if (char ~ /[-+*]/) {
                pos++
            } else {
                while (pos - start < 10 && substr(text, pos, 1) ~ /[0-9]/) pos++
                if (pos == start || pos - start > 9 || substr(text, pos, 1) !~ /[.)]/) return 0
                pos++
            }
            return substr(text, pos, 1) ~ /^([[:blank:]]|)$/ ? pos : 0
        }
        # Locate a thematic break at the end of a possibly nested list line.
        # Scan the suffix once even when the line contains many list markers.
        function thematic_start(text, size,    pos, char, mark, count) {
            pos = size
            while (pos > 0 && substr(text, pos, 1) ~ /[[:blank:]]/) pos--
            mark = substr(text, pos, 1)
            if (mark !~ /[-*_]/) return size + 1
            for (; pos > 0; pos--) {
                char = substr(text, pos, 1)
                if (char == mark) count++
                else if (char !~ /[[:blank:]]/) break
            }
            return count >= 3 ? pos + 1 : size + 1
        }
        function fence_marker(text,    marker) {
            if (!match(text, /^(```+|~~~+)/)) return ""
            marker = substr(text, 1, RLENGTH)
            if (substr(marker, 1, 1) == "`" && index(substr(text, RLENGTH + 1), "`")) return ""
            return marker
        }
        function atx_heading(text) {
            return match(text, /^#+/) && RLENGTH <= 6 && substr(text, RLENGTH + 1, 1) ~ /^([[:blank:]]|)$/
        }
        function html_block_end(text, in_paragraph,    lower, tag) {
            if (substr(text, 1, 1) != "<") return ""
            lower = tolower(text)
            if (lower ~ /^<(pre|script|style|textarea)([[:blank:]>]|$)/) return "</(pre|script|style|textarea)>"
            if (text ~ /^<!--/) return "-->"
            if (text ~ /^<[?]/) return "[?]>"
            if (text ~ /^<![A-Za-z]/) return ">"
            if (index(text, "<![CDATA[") == 1) return "]]>"
            if (match(lower, /^<\/?[a-z][a-z0-9-]*/) && substr(lower, RLENGTH + 1) ~ /^([[:blank:]>]|\/>|$)/) {
                tag = substr(lower, 1, RLENGTH)
                sub(/^<\/?/, "", tag)
                if (index(html_block_tags, " " tag " ")) return "blank"
            }
            if (!in_paragraph && (text ~ html_open_tag || text ~ /^<\/[a-zA-Z][a-zA-Z0-9-]*[[:blank:]]*>[[:blank:]]*$/)) return "blank"
            return ""
        }
        function link_reference(text,    rest, destination, pos, char, depth) {
            if (substr(text, 1, 1) != "[" || !match(text, /^\[([^][\\]|\\.)+\]:[[:blank:]]*/)) return 0
            rest = substr(text, RLENGTH + 1)
            if (substr(rest, 1, 1) == "<") {
                if (!match(rest, /^<([^<>\\]|\\.)*>/)) return 0
                return substr(rest, RLENGTH + 1) ~ link_reference_end
            }
            if (!match(rest, /^[^[:space:][:cntrl:]]+/)) return 0
            destination = substr(rest, 1, RLENGTH)
            rest = substr(rest, RLENGTH + 1)
            for (pos = 1; pos <= length(destination); pos++) {
                char = substr(destination, pos, 1)
                if (char == "\\" && substr(destination, pos + 1, 1) ~ /[[:punct:]]/) pos++
                else if (char == "(") depth++
                else if (char == ")" && --depth < 0) return 0
            }
            return depth == 0 && rest ~ link_reference_end
        }
        BEGIN {
            html_block_tags = " address article aside base basefont blockquote body caption center col colgroup " \
                "dd details dialog dir div dl dt fieldset figcaption figure footer form frame frameset " \
                "h1 h2 h3 h4 h5 h6 head header hr html iframe legend li link main menu menuitem nav noframes " \
                "ol optgroup option p param search section summary table tbody td tfoot th thead title tr track ul "
            quote = sprintf("%c", 39)
            html_value = "([^[:space:]\"=" quote "<>`]+|\"[^\"]*\"|" quote "[^" quote "]*" quote ")"
            html_attr = "[[:blank:]]+[a-zA-Z_:][a-zA-Z0-9_.:-]*([[:blank:]]*=[[:blank:]]*" html_value ")?"
            html_open_tag = "^<[a-zA-Z][a-zA-Z0-9-]*(" html_attr ")*[[:blank:]]*/?>[[:blank:]]*$"
            title = "(\"([^\"\\\\]|\\\\.)*\"|" quote "([^" quote "\\\\]|\\\\.)*" quote "|\\(([^()\\\\]|\\\\.)*\\))"
            link_reference_end = "^([[:blank:]]+" title ")?[[:blank:]]*$"
        }
        {
            match($0, /^[[:blank:]]*/)
            indent = indentation_columns($0, 1, RLENGTH + 1, 0)
            line = substr($0, RLENGTH + 1)
            if (line == "") {
                if (blank_item) list_depth--
                if (html_end == "blank") html_end = ""
                blank_item = paragraph = 0
                next
            }
            blank_item = 0
            enclosing_depth = list_depth
            while (enclosing_depth && indent < list_indents[enclosing_depth]) enclosing_depth--
            list_indent = enclosing_depth ? list_indents[enclosing_depth] : 0
            # Outdenting from a list item also ends its open fence or comment.
            if (indent < block_indent) fence = html_end = ""
            if (fence != "") {
                if (indent - block_indent <= 3 && match(line, /^(```+|~~~+)/) &&
                    index(substr(line, 1, RLENGTH), fence) == 1 &&
                    substr(line, RLENGTH + 1) ~ /^[[:blank:]]*$/) fence = ""
                next
            }
            if (html_end != "") {
                if (html_end != "blank" && tolower(line) ~ html_end) html_end = ""
                next
            }
            if (indent - list_indent >= 4) next

            line_length = length(line)
            thematic = thematic_start(line, line_length)
            first_marker_end = list_marker_end(line, 1)
            first_marker = first_marker_end ? substr(line, first_marker_end - 1, 1) : ""
            first_content = first_marker_end
            while (first_content && substr(line, first_content, 1) ~ /[[:blank:]]/) first_content++
            sibling = enclosing_depth < list_depth && first_marker != "" &&
                first_marker == list_markers[enclosing_depth + 1]
            # A new list cannot interrupt a paragraph with an empty item or an ordered start other than one.
            can_interrupt = first_marker_end && first_content <= line_length &&
                (first_marker ~ /[-+*]/ || substr(line, 1, first_marker_end - 2) + 0 == 1)
            # An outdented paragraph continuation can still belong to its list item.
            if (paragraph && enclosing_depth < list_depth && !sibling && !can_interrupt &&
                thematic > 1 && !atx_heading(line) && fence_marker(line) == "" &&
                line !~ /^>/ && html_block_end(line, paragraph) == "") next

            if (paragraph && enclosing_depth == list_depth && line ~ /^(-+|=+)[[:blank:]]*$/) {
                paragraph = 0
                next
            }
            if (enclosing_depth < list_depth) paragraph = 0
            list_depth = enclosing_depth
            position = 1
            content_indent = indent
            while (position <= line_length) {
                if (position >= thematic) { paragraph = 0; next }
                marker_end = list_marker_end(line, position)
                if (!marker_end || (position == 1 && paragraph && !can_interrupt)) break
                content_start = marker_end
                while (substr(line, content_start, 1) ~ /[[:blank:]]/) content_start++
                marker_column = content_indent + marker_end - position
                content_indent = indentation_columns(line, marker_end, content_start, marker_column)
                list_markers[++list_depth] = substr(line, marker_end - 1, 1)
                paragraph = 0
                if (content_start > line_length || content_indent - marker_column > 4) {
                    list_indents[list_depth] = marker_column + 1
                    blank_item = content_start > line_length
                    next
                }
                list_indents[list_depth] = content_indent
                position = content_start
            }
            item = substr(line, position)
            fence = fence_marker(item)
            html_end = html_block_end(item, paragraph)
            if (fence != "" || html_end != "") {
                block_indent = list_depth ? list_indents[list_depth] : 0
                if (html_end != "" && html_end != "blank" && tolower(item) ~ html_end) html_end = ""
                paragraph = 0
                next
            }
            if (!paragraph && link_reference(item)) next
            if (!list_depth && sub(/^##[[:blank:]]+/, "", line)) {
                split(tolower(line), heading, /[[:blank:]:]+/)
                sections[heading[1]] = 1
            }
            paragraph = !atx_heading(item) && item !~ /^>/
        }
        END {
            printf "%d %d %d %d %d %d\n", sections["purpose"], sections["actors"], sections["behaviors"],
                sections["constraints"], sections["dependencies"], sections["acceptance"]
        }'
}

assess_spec_maturity() {
    local spec_path="$1"

    if [[ ! -f "$spec_path" ]]; then
        echo "Skeleton|0|{}"
        return 0
    fi

    local spec_content section_flags
    spec_content=$(<"$spec_path") || return 1

    # Normalize Markdown line breaks for assessment only. The saved spec is unchanged.
    local section_content="${spec_content//$'\r\n'/$'\n'}"
    section_flags=$(_factory_maturity_section_flags <<< "${section_content//$'\r'/$'\n'}") || return 1
    local has_purpose has_actors has_behaviors has_constraints has_dependencies has_acceptance
    read -r has_purpose has_actors has_behaviors has_constraints has_dependencies has_acceptance <<< "$section_flags"

    local sections=$((has_purpose + has_actors + has_behaviors + has_constraints + has_dependencies + has_acceptance))

    # Quality markers (edge cases, preconditions, postconditions)
    local has_edge_cases=0 has_preconditions=0 has_postconditions=0
    local _re_edge='edge.case|exception|error.handling'
    shopt -s nocasematch
    [[ "$spec_content" =~ $_re_edge ]] && has_edge_cases=1
    [[ "$spec_content" == *"precondition"* ]] && has_preconditions=1
    [[ "$spec_content" == *"postcondition"* ]] && has_postconditions=1
    shopt -u nocasematch

    local quality_markers=$((has_edge_cases + has_preconditions + has_postconditions))

    # Determine maturity level
    local level
    if [[ $sections -lt 2 ]]; then
        level="Skeleton"
    elif [[ $sections -lt 4 ]]; then
        level="Draft"
    elif [[ $sections -lt 5 ]]; then
        level="Structured"
    elif [[ $sections -lt 6 || $quality_markers -lt 2 ]]; then
        level="Validated"
    else
        level="Mature"
    fi

    # Build JSON
    local json
    json=$(cat <<MATEOF
{"level":"$level","sections":$sections,"quality_markers":$quality_markers,"detail":{"purpose":$has_purpose,"actors":$has_actors,"behaviors":$has_behaviors,"constraints":$has_constraints,"dependencies":$has_dependencies,"acceptance":$has_acceptance,"edge_cases":$has_edge_cases,"preconditions":$has_preconditions,"postconditions":$has_postconditions},"assessed_at":"$(date -u +%Y-%m-%dT%H:%M:%SZ)"}
MATEOF
)

    echo "${level}|${sections}|${json}"
}

_factory_spec_dispatch_is_lossless() {
    local spec_content="$1" provider_spec
    [[ "$spec_content" == *'[[OCTOPUS_TRUSTED_JSON_CONTRACT_'* ]] || return 0
    provider_spec=$(octo_strip_json_contract_markers "$spec_content") || return 1
    [[ "$provider_spec" == "$spec_content" ]]
}

parse_factory_spec() {
    local spec_path="$1"
    local run_dir="$2"
    # Maturity JSON and the effective run parameters come from factory_run.
    # Keep them explicit so Bash dynamic scoping and environment defaults cannot
    # make session.json disagree with the run that produced it.
    local maturity_json_in="${3:-}"
    local holdout_ratio="${4:-${OCTOPUS_FACTORY_HOLDOUT_RATIO:-0.20}}"
    local max_retries="${5:-${OCTOPUS_FACTORY_MAX_RETRIES:-1}}"
    [[ -n "$maturity_json_in" ]] || maturity_json_in='{}'

    if [[ ! -f "$spec_path" ]]; then
        log ERROR "Factory spec not found: $spec_path"
        return 1
    fi

    if ! command -v jq >/dev/null 2>&1; then
        log ERROR "jq is required to validate factory session metadata"
        return 1
    fi
    if ! printf '%s' "$maturity_json_in" | jq -e -s 'length == 1' >/dev/null 2>&1; then
        log ERROR "Factory maturity metadata is not valid JSON"
        return 1
    fi
    if [[ ! "$holdout_ratio" =~ ^(0([.][0-9]+)?|1([.]0+)?)$ ]]; then
        log ERROR "Factory holdout ratio must be numeric and between 0 and 1: $holdout_ratio"
        return 1
    fi
    if [[ ! "$max_retries" =~ ^[0-9]+$ ]]; then
        log ERROR "Factory max retries must be a non-negative integer: $max_retries"
        return 1
    fi

    # The run directory is private and newly allocated. Refuse an occupied
    # destination so cp cannot put the archived spec inside another directory.
    local archived_spec="$run_dir/spec.md"
    if [[ -e "$archived_spec" || -L "$archived_spec" ]] ||
       ! cp -- "$spec_path" "$archived_spec"; then
        log ERROR "Could not save Factory spec to $archived_spec"
        return 1
    fi

    local spec_content
    spec_content=$(<"$archived_spec") || return 1
    if ! _factory_spec_dispatch_is_lossless "$spec_content"; then
        log ERROR "Cannot run Factory with reserved dispatch markers in the saved specification"
        return 1
    fi

    # Extract satisfaction target from spec (format: "Satisfaction Target: 0.90" or similar)
    local satisfaction_target
    satisfaction_target=$(echo "$spec_content" | grep -oi 'satisfaction.*target[: ]*[0-9]*\.[0-9]*' | head -1 | grep -o '[0-9]*\.[0-9]*' || echo "")
    # Extract complexity class (single nocasematch block for both satisfaction + complexity)
    local complexity="complex"
    shopt -s nocasematch
    if [[ "$spec_content" == *complexity*clear* ]]; then
        complexity="clear"
    elif [[ "$spec_content" == *complexity*complicated* ]]; then
        complexity="complicated"
    fi
    shopt -u nocasematch

    if [[ -z "$satisfaction_target" ]]; then
        # Infer from complexity class
        case "$complexity" in
            clear)       satisfaction_target="0.95" ;;
            complicated) satisfaction_target="0.90" ;;
            *)           satisfaction_target="0.85" ;;
        esac
        log INFO "No explicit satisfaction target in spec, inferred: $satisfaction_target"
    fi

    # Override with env var if set
    if [[ -n "$OCTOPUS_FACTORY_SATISFACTION_TARGET" ]]; then
        satisfaction_target="$OCTOPUS_FACTORY_SATISFACTION_TARGET"
        log INFO "Satisfaction target overridden by env: $satisfaction_target"
    fi
    if [[ ! "$satisfaction_target" =~ ^(0([.][0-9]+)?|1([.]0+)?)$ ]]; then
        log ERROR "Factory satisfaction target must be numeric and between 0 and 1: $satisfaction_target"
        return 1
    fi

    # Extract behaviors (lines starting with "### " under Behaviors section, or numbered items)
    local behavior_count
    behavior_count=$(echo "$spec_content" | grep -c '^\(### \|[0-9]\+\.\s\+\*\*\)') || behavior_count=0
    if [[ "$behavior_count" -eq 0 ]]; then
        behavior_count=$(echo "$spec_content" | grep -c '^- \*\*') || behavior_count=3
    fi

    log INFO "Factory spec parsed: complexity=$complexity, satisfaction_target=$satisfaction_target, behaviors=$behavior_count"

    # Encode paths and numbers as JSON before reporting the session ready.
    local started_at
    if ! started_at=$(date -u +%Y-%m-%dT%H:%M:%SZ) ||
       ! jq -n \
           --arg run_id "${run_dir##*/}" --arg spec_path "$spec_path" \
           --arg satisfaction_target "$satisfaction_target" --arg complexity "$complexity" \
           --argjson behavior_count "$behavior_count" --arg holdout_ratio "$holdout_ratio" \
           --arg max_retries "$max_retries" --argjson maturity "$maturity_json_in" \
           --arg started_at "$started_at" \
           '{
               $run_id, $spec_path, satisfaction_target: ($satisfaction_target | tonumber),
               $complexity, $behavior_count, holdout_ratio: ($holdout_ratio | tonumber),
               max_retries: ($max_retries | tonumber), $maturity, status: "initialized", $started_at
           }' > "$run_dir/session.json"; then
        log ERROR "Could not save Factory session metadata to $run_dir/session.json"
        return 1
    fi

    echo "$satisfaction_target"
}

generate_factory_scenarios() {
    local spec_path="$1"
    local run_dir="$2"

    [[ -f "$spec_path" ]] || { log ERROR "Spec not found: $spec_path"; return 1; }
    local spec_content
    spec_content=$(<"$spec_path")

    log INFO "Generating test scenarios from spec..."

    local scenario_prompt="You are a QA engineer generating test scenarios from a product specification.

Given this NLSpec:
---
${spec_content}
---

Generate 10-20 test scenarios that cover:
1. Happy-path behaviors (each behavior from the spec gets at least one scenario)
2. Edge cases and boundary conditions
3. Error handling scenarios
4. Integration points between behaviors
5. Non-functional requirements (performance, security constraints)

For each scenario, output:
### Scenario N: <title>
**Behavior:** <which spec behavior this tests>
**Type:** happy-path | edge-case | error-handling | integration | non-functional
**Given:** <preconditions>
**When:** <action/trigger>
**Then:** <expected outcome>
**Verification:** <how to verify PASS/FAIL>

Generate scenarios that are specific enough to evaluate against an implementation."

    local scenarios=""

    # Generate scenarios from the complete spec or skip providers that cannot fit it.
    local provider_scenarios
    provider_scenarios=$(OCTOPUS_OVERSIZE_STRATEGY=fail run_agent_sync "codex" "$scenario_prompt" 120 "qa-engineer" "factory" 2>/dev/null) || provider_scenarios=""

    if [[ "$provider_scenarios" == *[![:space:]]* ]]; then
        scenarios="$provider_scenarios"
    fi

    # Fallback/supplement with second provider
    local supplemental
    supplemental=$(OCTOPUS_OVERSIZE_STRATEGY=fail run_agent_sync "agy" "$scenario_prompt" 120 "qa-engineer" "factory" 2>/dev/null) || supplemental=""

    if [[ "$supplemental" == *[![:space:]]* && -n "$scenarios" ]]; then
        # Merge unique scenarios from supplemental
        scenarios="${scenarios}

## Additional Scenarios (Cross-Provider)

${supplemental}"
    elif [[ "$supplemental" == *[![:space:]]* ]]; then
        scenarios="$supplemental"
    fi

    # Fallback to Claude if both external providers failed
    if [[ -z "$scenarios" ]]; then
        log WARN "External providers unavailable for scenario generation, using Claude"
        scenarios=$(OCTOPUS_OVERSIZE_STRATEGY=fail run_agent_sync "claude" "$scenario_prompt" "${TIMEOUT:-300}" "qa-engineer" "factory" 2>/dev/null) || scenarios=""
    fi

    if [[ "$scenarios" != *[![:space:]]* ]]; then
        log ERROR "Failed to generate scenarios from any provider"
        return 1
    fi

    # Providers number their lists independently. Assign one stable identity
    # across the combined list before either partition is persisted.
    scenarios=$(printf '%s\n' "$scenarios" | awk '
        /^### Scenario[[:space:]]+[0-9]+([[:space:]:]|$)/ {
            sub(/^### Scenario[[:space:]]+[0-9]+/, "### Scenario " ++scenario_id)
        }
        { print }') || return 1

    echo "$scenarios" > "$run_dir/scenarios-all.md" || return 1
    log INFO "Scenarios generated and saved to $run_dir/scenarios-all.md"

    echo "$scenarios"
}

# [EXTRACTED to lib/factory.sh]

# [EXTRACTED to lib/factory.sh]

# Admit one complete scorecard from a successful provider before calculating NQS.
_factory_nqs_scorecard() {
    python3 -I -c '
from datetime import datetime, timezone
from decimal import Decimal
from fractions import Fraction
import json
import re
import sys

dimensions = {
    "completeness", "clarity", "testability", "feasibility", "specificity",
    "structure", "consistency", "behavioral_coverage", "constraint_clarity",
    "dependency_completeness", "acceptance_criteria", "complexity_match",
}


def unique_keys(pairs):
    result = dict(pairs)
    if len(result) != len(pairs):
        raise ValueError("duplicate NQS dimension")
    return result


try:
    raw = sys.stdin.read().replace("\r\n", "\n").strip()
    first, _, remainder = raw.partition("\n")
    payload, _, last = remainder.rpartition("\n")
    # External CLI output carries an untrusted envelope. Remove only its
    # outer boundary, then validate the complete payload as a scorecard.
    if (last == "</external-cli-output>"
            and re.fullmatch(r"<external-cli-output(?: [^>]*)?>", first)):
        raw = payload.strip()
    if raw.startswith(("```json\n", "```\n")) and raw.endswith("\n```"):
        raw = raw.split("\n", 1)[1][:-4]
    scores = json.loads(raw, object_pairs_hook=unique_keys, parse_float=Decimal, parse_int=Decimal)
    if not isinstance(scores, dict) or scores.keys() != dimensions:
        raise ValueError("expected all 12 NQS dimensions")
    if any(not isinstance(score, Decimal) or not score.is_finite() or not 0 <= score <= 1
           for score in scores.values()):
        raise ValueError("each NQS dimension must be a number between zero and one")
    # A short token with an extreme exponent can expand into an enormous
    # denominator. Bound that expansion before converting to exact fractions.
    if any(abs(score.as_tuple().exponent) > 4096 for score in scores.values()):
        raise ValueError("NQS score exponent exceeds the supported range")
    composite = sum(map(Fraction, scores.values())) * 100 // len(dimensions)
except (ValueError, ArithmeticError, RecursionError) as error:
    print(error, file=sys.stderr)
    sys.exit(65)  # Invalid scorecard data, distinct from local execution failure.

verdict = "PASS" if composite >= 85 else "WARN" if composite >= 75 else "FAIL"
scored_at = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
# Preserve the validated numeric tokens so saved dimensions explain the gate.
print("{\"composite\":%d,\"verdict\":%s,\"scored_at\":%s,\"dimensions\":%s}"
      % (composite, json.dumps(verdict), json.dumps(scored_at), raw))
'
}

score_nlspec_quality() {
    local spec_path="$1"
    local output_dir="${2:-.}"

    if [[ ! -f "$spec_path" ]]; then
        log ERROR "Spec not found for NQS scoring: $spec_path"
        echo "0|FAIL"
        return 0
    fi

    if ! command -v python3 >/dev/null || ! command -v jq >/dev/null; then
        log ERROR "NQS scoring requires Python 3 and jq"
        return 1
    fi

    local spec_content
    if ! spec_content=$(<"$spec_path"); then
        log ERROR "Could not read the specification for NQS scoring: $spec_path"
        return 1
    fi

    local nqs_prompt="You are a specification quality analyst. Score this NLSpec on 12 dimensions (0.0-1.0 each).

## Specification
${spec_content}

## Scoring Dimensions (score each 0.0-1.0)
1. completeness — All required sections present and substantive
2. clarity — Clear, unambiguous language; no vague terms like 'should handle appropriately'
3. testability — Behaviors specific enough to write automated tests against
4. feasibility — Requirements are technically realistic and achievable
5. specificity — Concrete details, not generic descriptions
6. structure — Logical organization, clear hierarchy, consistent formatting
7. consistency — No contradictions or conflicting requirements
8. behavioral_coverage — All major use cases and user flows addressed
9. constraint_clarity — Performance, security, scale targets are quantified
10. dependency_completeness — External services, libraries, APIs identified
11. acceptance_criteria — Clear satisfaction targets with measurable metrics
12. complexity_match — Complexity classification matches actual content scope

## Output Format (STRICT — output ONLY this JSON, no other text)
{\"completeness\":0.0,\"clarity\":0.0,\"testability\":0.0,\"feasibility\":0.0,\"specificity\":0.0,\"structure\":0.0,\"consistency\":0.0,\"behavioral_coverage\":0.0,\"constraint_clarity\":0.0,\"dependency_completeness\":0.0,\"acceptance_criteria\":0.0,\"complexity_match\":0.0}"

    # Fall back only when the primary produces no output. Rejecting a
    # scorecard must not send the specification to an additional provider.
    local nqs_result provider dispatch_status
    for provider in claude-sonnet agy; do
        dispatch_status=0
        nqs_result=$(OCTOPUS_OVERSIZE_STRATEGY=fail run_agent_sync "$provider" "$nqs_prompt" 120 "spec-quality-analyst" "factory" 2>/dev/null) || dispatch_status=$?
        [[ -z "$nqs_result" ]] || break
    done

    local scorecard="" validation_status=0
    if [[ "$dispatch_status" == 0 && -n "$nqs_result" ]]; then
        scorecard=$(_factory_nqs_scorecard <<< "$nqs_result" 2>/dev/null) || validation_status=$?
        case "$validation_status" in
            0|65) ;;
            *)
                log ERROR "Could not validate the NQS scorecard (exit $validation_status)"
                return 1
                ;;
        esac
    fi
    if [[ -z "$scorecard" ]]; then
        log WARN "NQS scoring returned no complete scorecard from a successful provider"
        echo "0|FAIL"
        return 0
    fi

    local score_summary
    score_summary=$(jq -er '[.composite, .verdict] | join("|")' <<< "$scorecard") || return 1
    if ! printf '%s\n' "$scorecard" > "$output_dir/nqs-scores.json"; then
        log ERROR "Could not save NQS scorecard in $output_dir"
        return 1
    fi

    log INFO "NQS score: $score_summary"
    printf '%s\n' "$score_summary"
}

_factory_satisfaction_dimensions() {
    awk '
        function unmark(value) {
            if (value ~ /^[*][*][^*]*[*][*]$/) return substr(value, 3, length(value) - 4)
            if (value ~ /^[*][^*]*[*]$/) return substr(value, 2, length(value) - 2)
            return value
        }
        {
            line = tolower($0)
            sub(/^[[:space:]-]+/, "", line)
            sub(/[[:space:]]+$/, "", line)
            line = unmark(line)
            sub(/^[*]+/, "", line)
            if (match(line, /^(behavior_coverage|constraint_adherence|quality)[*]*(:[[:space:]]*|[[:space:]]+|$)/)) {
                field = substr(line, 1, RLENGTH)
                sub(/[:[:space:]*].*$/, "", field)
                value = substr(line, RLENGTH + 1)
                sub(/[[:space:]]+$/, "", value)
                value = unmark(value)
                if (++seen[field] != 1 || value !~ /^[+]?([0-9]+([.][0-9]*)?|[.][0-9]+)$/ || value + 0 > 1) bad = 1
                scores[field] = value + 0
            }
        }
        END {
            if (bad || seen["behavior_coverage"] != 1 || seen["constraint_adherence"] != 1 || seen["quality"] != 1) exit 1
            printf "%.15g %.15g %.15g\n", scores["behavior_coverage"], scores["constraint_adherence"], scores["quality"]
        }
    '
}

score_satisfaction() {
    local run_dir="$1"
    local satisfaction_target="$2"

    log INFO "Scoring satisfaction against target: $satisfaction_target"

    # Consume the score already validated by run_holdout_tests; raw provider
    # formatting must not change the value used by the weighted consumer.
    local holdout_score="${3:-}"
    if [[ -z "$holdout_score" ]]; then
        log ERROR "score_satisfaction requires a validated holdout score"
        return 1
    fi
    holdout_score=$(awk -v score="$holdout_score" 'BEGIN { printf "%.15g", score }') || return 1

    local archived_spec="$run_dir/spec.md"
    local spec_content
    if [[ ! -f "$archived_spec" ]] || ! spec_content=$(<"$archived_spec") ||
       [[ "$spec_content" != *[![:space:]]* ]]; then
        log ERROR "Cannot evaluate satisfaction without the saved Factory specification: $archived_spec"
        return 1
    fi
    if ! _factory_spec_dispatch_is_lossless "$spec_content"; then
        log ERROR "Cannot evaluate satisfaction with reserved dispatch markers in the saved Factory specification"
        return 1
    fi

    # Multi-provider satisfaction scoring
    local scoring_prompt="You are evaluating whether an implementation satisfies its original specification.

## Original Specification
${spec_content}

## Scoring Dimensions (rate each 0.00-1.00)

1. **Behavior Coverage** (weight: 40%): How many specified behaviors are fully implemented?
2. **Constraint Adherence** (weight: 20%): Are performance, security, and other constraints met?
3. **Quality** (weight: 15%): Code quality, test coverage, documentation completeness?

Rate each dimension and provide a brief justification.

Output format:
behavior_coverage: X.XX
constraint_adherence: X.XX
quality: X.XX
justification: <2-3 sentences>"

    local scoring_result="" evaluator
    for evaluator in claude-sonnet claude; do
        if scoring_result=$(OCTOPUS_OVERSIZE_STRATEGY=fail run_agent_sync "$evaluator" "$scoring_prompt" 120 "evaluator" "factory" 2>/dev/null) &&
           [[ "$scoring_result" == *[![:space:]]* ]]; then
            break
        fi
        scoring_result=""
    done
    if [[ -z "$scoring_result" ]]; then
        log ERROR "Satisfaction evaluation failed from all providers"
        return 1
    fi

    # Require one complete, bounded value per dimension. Missing or malformed
    # evidence cannot be replaced with invented defaults or a later valid score.
    local behavior_score constraint_score quality_score parsed_scores
    parsed_scores=$(printf '%s\n' "$scoring_result" | _factory_satisfaction_dimensions) || {
        log ERROR "Satisfaction evaluation has missing, duplicate or invalid dimension scores"
        return 1
    }
    read -r behavior_score constraint_score quality_score <<< "$parsed_scores"

    # Score and classify at the same precision so display rounding cannot
    # move an implementation across the pass or warning threshold.
    local scored composite verdict
    scored=$(awk -v behavior="$behavior_score" -v constraints="$constraint_score" \
        -v holdout="$holdout_score" -v quality="$quality_score" -v target="$satisfaction_target" '
        BEGIN {
            composite = sprintf("%.15g", behavior * 0.40 + constraints * 0.20 + holdout * 0.25 + quality * 0.15) + 0
            warning_floor = sprintf("%.15g", target - 0.05) + 0
            verdict = "FAIL"
            if (composite >= target)
                verdict = "PASS"
            else if (composite >= warning_floor)
                verdict = "WARN"
            printf "%.15g|%s\n", composite, verdict
        }') || return 1
    composite="${scored%|*}"
    verdict="${scored#*|}"

    log INFO "Satisfaction score: $composite (target: $satisfaction_target) -> $verdict"

    # Write scores JSON
    cat > "$run_dir/satisfaction-scores.json" << SCOREEOF || return 1
{
  "behavior_coverage": $behavior_score,
  "constraint_adherence": $constraint_score,
  "holdout_pass_rate": $holdout_score,
  "quality": $quality_score,
  "composite": $composite,
  "satisfaction_target": $satisfaction_target,
  "verdict": "$verdict",
  "weights": {
    "behavior_coverage": 0.40,
    "constraint_adherence": 0.20,
    "holdout_pass_rate": 0.25,
    "quality": 0.15
  },
  "scored_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
}
SCOREEOF

    echo "$composite|$verdict"
}

generate_factory_report() {
    local run_dir="$1"
    local satisfaction_target="$2"

    log INFO "Generating factory report..."

    local run_id
    run_id=$(basename "$run_dir")

    local composite="N/A"
    local verdict="UNKNOWN"
    local behavior_score="N/A"
    local constraint_score="N/A"
    local holdout_score="N/A"
    local quality_score="N/A"

    if [[ -f "$run_dir/satisfaction-scores.json" ]] && command -v jq &>/dev/null; then
        composite=$(jq -r '.composite' "$run_dir/satisfaction-scores.json" 2>/dev/null || echo "N/A")
        verdict=$(jq -r '.verdict' "$run_dir/satisfaction-scores.json" 2>/dev/null || echo "UNKNOWN")
        behavior_score=$(jq -r '.behavior_coverage' "$run_dir/satisfaction-scores.json" 2>/dev/null || echo "N/A")
        constraint_score=$(jq -r '.constraint_adherence' "$run_dir/satisfaction-scores.json" 2>/dev/null || echo "N/A")
        holdout_score=$(jq -r '.holdout_pass_rate' "$run_dir/satisfaction-scores.json" 2>/dev/null || echo "N/A")
        quality_score=$(jq -r '.quality' "$run_dir/satisfaction-scores.json" 2>/dev/null || echo "N/A")
    fi

    local verdict_emoji="❌"
    if [[ "$verdict" == "PASS" ]]; then verdict_emoji="✅"
    elif [[ "$verdict" == "WARN" ]]; then verdict_emoji="⚠️"; fi

    local session_file="$run_dir/session.json"
    local completed_session started_at
    if [[ ! -f "$session_file" ]] ||
       ! completed_session=$(jq -es --arg id "$run_id" --arg v "$verdict" --arg c "$composite" '
           if length == 1 and (.[0] |
               type == "object" and .run_id == $id and .status == "initialized"
               and (.started_at | type == "string" and length > 0))
           then .[0] | .status = "completed" | .verdict = $v
               | .composite_score = ($c | tonumber) | .completed_at = (now | todate)
           else error("expected the initialized Factory session for this run")
           end
       ' "$session_file") ||
       ! started_at=$(jq -er '.started_at' <<< "$completed_session"); then
        log ERROR "Cannot publish a Factory report without valid session metadata for $run_id"
        return 1
    fi

    cat > "$run_dir/factory-report.md" << REPORTEOF || return 1
# Dark Factory Report

**Run ID:** $run_id
**Started:** $started_at
**Completed:** $(date -u +%Y-%m-%dT%H:%M:%SZ)

## Verdict: $verdict_emoji $verdict

**Composite Score:** $composite / $satisfaction_target target

## Score Breakdown

| Dimension            | Weight | Score |
|----------------------|--------|-------|
| Behavior Coverage    | 40%    | $behavior_score |
| Constraint Adherence | 20%    | $constraint_score |
| Holdout Pass Rate    | 25%    | $holdout_score |
| Quality              | 15%    | $quality_score |
| **Composite**        | 100%   | **$composite** |

## Artifacts

| File | Description |
|------|-------------|
| spec.md | Original NLSpec |
| scenarios-all.md | All generated test scenarios |
| scenarios-visible.md | Scenarios visible during implementation |
| scenarios-holdout.md | Blind holdout scenarios (20%) |
| holdout-results.md | Holdout evaluation results |
| satisfaction-scores.json | Structured score data |
| session.json | Run metadata |

## Pipeline Phases

1. **Parse Spec** — Extracted behaviors, constraints, satisfaction target
2. **Generate Scenarios** — Multi-provider scenario generation from spec
3. **Split Holdout** — 80/20 split with behavior-diverse holdout selection
4. **Embrace Workflow** — Full 4-phase implementation (discover → define → develop → deliver)
5. **Holdout Tests** — Blind evaluation against withheld scenarios
6. **Satisfaction Scoring** — Weighted multi-dimension assessment
7. **Report** — This document

---
*Generated by Claude Octopus Dark Factory Mode v8.25.0*
REPORTEOF

    printf '%s\n' "$completed_session" > "$session_file.tmp" || return 1
    mv "$session_file.tmp" "$session_file" || return 1

    log INFO "Factory report generated: $run_dir/factory-report.md"
}
