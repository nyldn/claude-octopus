#!/usr/bin/env bash
# factory-spec.sh — NLSpec factory pipeline: spec scoring, parsing, scenarios, satisfaction
# Functions: assess_spec_maturity, parse_factory_spec, generate_factory_scenarios, score_nlspec_quality, score_satisfaction, generate_factory_report
# Extracted from orchestrate.sh (v9.7.8)
# Source-safe: no main execution block.

# ═══════════════════════════════════════════════════════════════════════════
# DARK FACTORY MODE — Spec-in, software-out autonomous pipeline (v8.25.0)
# Issue #37: E19 (Scenario Holdout) + E21 (Satisfaction Scoring) + E22 (Factory)
# ═══════════════════════════════════════════════════════════════════════════

assess_spec_maturity() {
    local spec_path="$1"

    if [[ ! -f "$spec_path" ]]; then
        echo "Skeleton|0|{}"
        return 0
    fi

    local spec_content
    spec_content=$(<"$spec_path")

    # Count NLSpec template sections
    local has_purpose=0 has_actors=0 has_behaviors=0
    local has_constraints=0 has_dependencies=0 has_acceptance=0

    shopt -s nocasematch
    [[ "$spec_content" == *"## Purpose"* ]] && has_purpose=1
    [[ "$spec_content" == *"## Actors"* ]] && has_actors=1
    [[ "$spec_content" == *"## Behaviors"* ]] && has_behaviors=1
    [[ "$spec_content" == *"## Constraints"* ]] && has_constraints=1
    [[ "$spec_content" == *"## Dependencies"* ]] && has_dependencies=1
    [[ "$spec_content" == *"## Acceptance"* ]] && has_acceptance=1

    local sections=$((has_purpose + has_actors + has_behaviors + has_constraints + has_dependencies + has_acceptance))

    # Quality markers (edge cases, preconditions, postconditions)
    local has_edge_cases=0 has_preconditions=0 has_postconditions=0
    local _re_edge='edge.case|exception|error.handling'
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

_factory_archive_spec() {
    local spec_path="$1" archived_spec="$2" spec_tmp

    # Publish the full copy only if the destination is still vacant.
    if [[ -e "$archived_spec" || -L "$archived_spec" ]] ||
       ! (
           trap '' XFSZ
           spec_tmp=$(mktemp "${archived_spec%/*}/.spec.XXXXXX") || exit 1
           # Expand before EXIT so Bash 3.2 can clean up after function locals unwind.
           # shellcheck disable=SC2064
           trap "rm -f -- $(builtin printf '%q' "$spec_tmp")" EXIT
           cp -- "$spec_path" "$spec_tmp" || exit 1
           python3 -I -c 'import os, sys; os.link(sys.argv[1], sys.argv[2], follow_symlinks=False)' \
               "$spec_tmp" "$archived_spec"
       ); then
        log ERROR "Could not save Factory spec to $archived_spec"
        return 1
    fi

    # Bash command substitution drops NUL bytes from an otherwise readable file.
    if ! LC_ALL=C tr -d '\000' < "$archived_spec" | cmp -s -- "$archived_spec" -; then
        log ERROR "Cannot validate Factory spec as text without NUL bytes: $archived_spec"
        return 1
    fi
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
    local archive_ready="${6:-}"
    [[ -n "$maturity_json_in" ]] || maturity_json_in='{}'

    if [[ "$archive_ready" != --use-saved-spec && ! -f "$spec_path" ]]; then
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
    # Keep the Bash loop and numeric session metadata in the same exact range,
    # including on jq builds that store JSON numbers as doubles.
    max_retries=${max_retries#"${max_retries%%[!0]*}"}
    max_retries=${max_retries:-0}
    if (( ${#max_retries} > 16 || 10#$max_retries > 9007199254740991 )); then
        log ERROR "Factory max retries must be at most 9007199254740991"
        return 1
    fi

    local archived_spec="$run_dir/spec.md"
    if [[ "$archive_ready" != --use-saved-spec ]] &&
       ! _factory_archive_spec "$spec_path" "$archived_spec"; then
        return 1
    fi

    local spec_content
    if [[ ! -f "$archived_spec" ]] || ! spec_content=$(<"$archived_spec"); then
        return 1
    fi
    if ! _factory_spec_dispatch_is_lossless "$spec_content"; then
        log ERROR "Cannot run Factory with reserved dispatch markers in the saved specification"
        return 1
    fi

    # Extract satisfaction target from spec (format: "Satisfaction Target: 0.90" or similar)
    local satisfaction_target
    satisfaction_target=$(echo "$spec_content" | grep -oi 'satisfaction.*target[: ]*[0-9]*\.[0-9]*' | head -1 | grep -o '[0-9]*\.[0-9]*' || echo "")
    # Prefer the Meta section. Older specs can declare the class above their
    # first section. Skip commented and fenced examples in either location.
    local complexity
    complexity=$(LC_ALL=C awk '
        function expand_tabs(line,    prefix, tab) {
            # Markdown indentation uses four-column tab stops. Expand only
            # this parsing copy so list padding and fences use the same columns.
            while ((tab = index(line, "\t")) != 0) {
                prefix = prefix substr(line, 1, tab - 1)
                prefix = prefix substr("    ", 1, 4 - length(prefix) % 4)
                line = substr(line, tab + 1)
            }
            return prefix line
        }
        function fence_marker(line, closing,    marker, tail) {
            if (!match(line, /^ ? ? ?(```+|~~~+)/)) return ""
            marker = substr(line, 1, RLENGTH)
            tail = substr(line, RLENGTH + 1)
            sub(/^ +/, "", marker)
            if (closing) return (tail ~ /^[[:blank:]]*$/ ? marker : "")
            return (marker ~ /^~/ || !index(tail, "`") ? marker : "")
        }
        function list_indent(line,    padding_end, marker) {
            if (!match(line, /^ ? ? ?([-+*]|[0-9]+[.)]) +/)) return 0
            padding_end = RLENGTH
            marker = substr(line, 1, padding_end)
            sub(/ +$/, "", marker)
            # Five or more spaces start indented code after one padding space.
            return (padding_end - length(marker) > 4 ? length(marker) + 1 : padding_end)
        }
        function thematic_break(line) {
            return line ~ /^ ? ? ?(- *- *-[- ]*|\* *\* *\*[* ]*|_ *_ *_[_ ]*)[[:blank:]]*$/
        }
        function atx_heading(line) {
            return line ~ /^ ? ? ?##?#?#?#?#?([[:blank:]]|$)/
        }
        function opens_preformatted_block(line) {
            return line ~ /^ ? ? ?<pre([[:blank:]>]|$)/
        }
        function has_list_padding(line, padding) {
            return line ~ /^ *$/ || substr(line, 1, padding) !~ /[^ ]/
        }
        function quoted_body(line, inherit,    inherited_depth, next_level, padding, marker_indent) {
            inherited_depth = inherit ? quote_depth : 0
            opened_quote_container = 0
            quote_depth = 0
            while (1) {
                next_level = quote_depth + 1
                if (next_level <= inherited_depth) {
                    padding = quote_path[next_level]
                    if (padding && has_list_padding(line, padding)) {
                        line = substr(line, padding + 1)
                        quote_depth++
                        continue
                    }
                    if (!padding && sub(/^ ? ? ?>[[:blank:]]?/, "", line)) {
                        quote_depth++
                        continue
                    }
                    inherited_depth = 0
                }
                if (sub(/^ ? ? ?>[[:blank:]]?/, "", line)) {
                    opened_quote_container = 1
                    quote_path[++quote_depth] = 0
                    continue
                }
                marker_indent = thematic_break(line) ? 0 : list_indent(line)
                if (!marker_indent) return line
                opened_quote_container = 1
                quote_path[++quote_depth] = marker_indent
                line = substr(line, marker_indent + 1)
            }
        }
        function quoted_block_body(line,    level, padding) {
            quote_container_matches = 0
            for (level = 1; level <= quote_depth; level++) {
                padding = quote_path[level]
                if (!padding) {
                    if (!sub(/^ ? ? ?>[[:blank:]]?/, "", line)) return ""
                } else {
                    if (!has_list_padding(line, padding)) return ""
                    line = substr(line, padding + 1)
                }
            }
            quote_container_matches = 1
            return line
        }
        function ends_quoted_block(line) {
            if (quote_block == "pre") return index(line, "</pre>") != 0
            if (quote_block == "comment") return index(line, "-->") != 0
            return index(fence_marker(line, 1), quote_block) == 1
        }
        function continues_paragraph(line) {
            return (line !~ /^[[:blank:]]*$/ &&
                    !atx_heading(line) && line !~ /^ ? ? ?(>|<!--)/ &&
                    !opens_preformatted_block(line) &&
                    line !~ /^ ? ? ?(=+|-+)[[:blank:]]*$/ && !thematic_break(line) &&
                    line !~ /^ ? ? ?([-+*]|1[.)])[[:blank:]]+[^[:blank:]]/ &&
                    fence_marker(line, 0) == "")
        }
        function code_span_end(rest, width,    line_number, scanned, continuation) {
            line_number = row
            while (1) {
                scanned = 0
                while (match(rest, /`+/)) {
                    scanned += RSTART + RLENGTH - 1
                    if (RLENGTH == width) {
                        if (line_number == row) return scanned
                        span_end_row = line_number
                        span_end_column = scanned + 1
                        return -1
                    }
                    rest = substr(rest, RSTART + RLENGTH)
                }
                # Look ahead only within the paragraph. Unmatched runs are
                # literal and cannot suppress a following comment or field.
                if (atx_heading(substr(lines[row], item_indent + 1)) ||
                    ++line_number > NR) return 0
                rest = lines[line_number]
                continuation = rest
                if (has_list_padding(continuation, item_indent))
                    continuation = substr(continuation, item_indent + 1)
                if (!continues_paragraph(continuation)) return 0
            }
        }
        function comment_start(line,    offset, token, end) {
            while (match(line, /<!--|`+|\\[\\<`]/)) {
                token = substr(line, RSTART, RLENGTH)
                if (token == "<!--") return offset + RSTART
                offset += RSTART + RLENGTH - 1
                line = substr(line, RSTART + RLENGTH)
                if (token !~ /^`/) continue
                # A code span ends with a backtick run of the same length.
                end = code_span_end(line, length(token))
                if (end < 0) return 0
                offset += end
                line = substr(line, end + 1)
            }
            return 0
        }
        function inline_comment_closes(    next_row, continuation) {
            if (atx_heading(substr(lines[row], item_indent + 1))) return 0
            # Later openers in the same paragraph share the failed search.
            if (row <= unmatched_comment_through[item_indent]) return 0
            for (next_row = row + 1; next_row <= NR; next_row++) {
                continuation = lines[next_row]
                if (has_list_padding(continuation, item_indent))
                    continuation = substr(continuation, item_indent + 1)
                if (!continues_paragraph(continuation)) break
                if (index(continuation, "-->")) return 1
            }
            unmatched_comment_through[item_indent] = next_row - 1
            return 0
        }
        function without_trailing_comments(line,    start, suffix, comment_end, inline_comment) {
            inline_comment = in_comment && !comment_is_block
            if (!in_comment) {
                start = comment_start(line)
                if (!start) return line
                before_comment = substr(line, 1, start - 1)
                inline_comment = substr(before_comment, item_indent + 1) ~ /[^[:blank:]]/
                line = substr(line, start + 4)
            }
            while (1) {
                comment_end = index(line, "-->")
                if (!comment_end) {
                    if (inline_comment && !in_comment && !inline_comment_closes())
                        return before_comment " <!--" line
                    in_comment = 1
                    comment_is_block = !inline_comment
                    return ""
                }
                in_comment = 0
                line = substr(line, comment_end + 3)
                start = comment_start(line)
                suffix = (start ? substr(line, 1, start - 1) : line)
                # Only strip trailing annotations. Visible suffix text must
                # not turn a partial field into a complete declaration.
                if (suffix ~ /[^[:blank:]]/) before_comment = before_comment " <!-- --> " suffix
                if (!start) return before_comment
                inline_comment = substr(before_comment, item_indent + 1) ~ /[^[:blank:]]/
                line = substr(line, start + 4)
            }
        }
        {
            sub(/\r$/, "")
            lines[NR] = tolower(expand_tabs($0))
        }
        END {
            preamble = 1
            for (row = 1; row <= NR; row++) {
                field = lines[row]
                if (row < span_end_row) continue
                if (row == span_end_row) {
                    # The closing line still has visible code before any suffix.
                    field = "." substr(field, span_end_column)
                }
                if (in_comment && comment_is_block && !has_list_padding(field, item_indent))
                    in_comment = 0
                if (!in_comment) {
                    if (in_preformatted) {
                        if (pre_indent && match(field, /[^[:blank:]]/) && RSTART <= pre_indent) {
                            in_preformatted = 0
                        } else {
                            if (index(field, "</pre>")) in_preformatted = 0
                            continue
                        }
                    }
                    if (fence != "" && fence_indent &&
                        match(field, /[^[:blank:]]/) && RSTART <= fence_indent) fence = ""
                    if (fence != "") {
                        marker = fence_marker(substr(field, fence_indent + 1), 1)
                        if (index(marker, fence) == 1) fence = ""
                        continue
                    }
                    if (match(field, /[^[:blank:]]/)) {
                        indent = RSTART - 1
                        # An unindented paragraph continuation remains in the
                        # list. Blank lines and new blocks end that paragraph.
                        if (indent < item_indent && (paragraph || quote_paragraph) &&
                            continues_paragraph(field)) continue
                        while (list_depth && indent < item_indent) {
                            item_indent = parent_indents[list_depth--]
                        }
                    }
                    parent_indent = item_indent
                    content = substr(field, item_indent + 1)
                    while ((marker_indent = thematic_break(content) ? 0 : list_indent(content))) {
                        parent_indents[++list_depth] = item_indent
                        item_indent += marker_indent
                        content = substr(field, item_indent + 1)
                        paragraph = 0
                    }
                    # A quoted paragraph can continue without another > marker.
                    if (content ~ /^ ? ? ?>/) {
                        if (quote_block != "" && quote_owner_indent == item_indent &&
                            parent_indent == item_indent) {
                            quote_content = quoted_block_body(content)
                            if (quote_container_matches) {
                                if (ends_quoted_block(quote_content)) quote_block = ""
                                continue
                            }
                        }
                        quote_block = ""
                        quote_content = quoted_body(content, quote_owner_indent == item_indent &&
                                                    parent_indent == item_indent)
                        quote_owner_indent = item_indent
                        if (opens_preformatted_block(quote_content)) {
                            if (!index(quote_content, "</pre>")) quote_block = "pre"
                        } else if (quote_content ~ /^ ? ? ?<!--/) {
                            if (!index(quote_content, "-->")) quote_block = "comment"
                        } else {
                            quote_block = fence_marker(quote_content, 0)
                            # Indentation can continue an open paragraph, but
                            # it cannot start one inside an indented code block.
                            if (quote_block == "" && continues_paragraph(quote_content) &&
                                ((quote_paragraph && !opened_quote_container) || quote_content !~ /^    /)) {
                                paragraph = 0
                                quote_paragraph = 1
                                continue
                            }
                        }
                        paragraph = 0
                        quote_paragraph = 0
                        continue
                    }
                    quote_block = ""
                    if (quote_paragraph && continues_paragraph(field)) continue
                    quote_paragraph = 0
                    quote_depth = 0
                    if (opens_preformatted_block(content)) {
                        in_preformatted = !index(content, "</pre>")
                        pre_indent = item_indent
                        paragraph = 0
                        continue
                    }
                    fence = fence_marker(content, 0)
                    if (fence != "") {
                        fence_indent = item_indent
                        paragraph = 0
                        continue
                    }
                    if (!paragraph && content ~ /^    /) continue
                }
                field = without_trailing_comments(field)
                paragraph = continues_paragraph(substr(field, item_indent + 1))
                if (!item_indent && field ~ /^ ? ? ?##?([[:blank:]]|$)/ && in_meta) break
                if (!item_indent && field ~ /^ ? ? ?##([[:blank:]]|$)/) {
                    preamble = 0
                    in_meta = field ~ /^ ? ? ?##[[:blank:]]+meta([[:blank:]]+#+)?[[:blank:]]*$/
                    continue
                }
                if (parent_indent || !(in_meta || preamble)) continue
                if (field ~ /^ ? ? ?([-+*][[:blank:]]+)?complexity:[[:blank:]]*(clear|complicated|complex)[[:blank:]]*$/) {
                    sub(/^[^:]*:[[:blank:]]*/, "", field)
                    sub(/[[:blank:]]+$/, "", field)
                    if (in_meta) {
                        declared = field
                        break
                    }
                    if (legacy == "") legacy = field
                }
            }
            print (declared != "" ? declared : legacy)
        }
    ' <<< "$spec_content") || return 1
    complexity="${complexity:-complex}"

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

    # Publish only complete session metadata, even if the JSON write is interrupted.
    local started_at="${7:-}" session_tmp session_snapshot
    if ! (
        trap '' XFSZ
        if [[ -z "$started_at" ]]; then
            started_at=$(date -u +%Y-%m-%dT%H:%M:%SZ) || exit 1
        fi
        session_tmp=$(mktemp "$run_dir/.session.XXXXXX") || exit 1
        # Bash 3.2 can drop function locals before running the EXIT trap.
        # shellcheck disable=SC2064
        trap "rm -f -- $(builtin printf '%q' "$session_tmp")" EXIT
        jq -n \
            --arg run_id "${run_dir##*/}" --arg spec_path "$spec_path" \
            --arg satisfaction_target "$satisfaction_target" --arg complexity "$complexity" \
            --argjson behavior_count "$behavior_count" --arg holdout_ratio "$holdout_ratio" \
            --arg max_retries "$max_retries" --argjson maturity "$maturity_json_in" \
            --arg started_at "$started_at" \
            '{
                $run_id, $spec_path, satisfaction_target: ($satisfaction_target | tonumber),
                $complexity, $behavior_count, holdout_ratio: ($holdout_ratio | tonumber),
                max_retries: ($max_retries | tonumber), $maturity, status: "initialized", $started_at
            }' > "$session_tmp" || exit 1
        # Capture the staged record before publishing it to the shared run directory.
        if [[ "${8:-}" == --include-session ]]; then
            session_snapshot=$(cat -- "$session_tmp" && printf '.') || exit 1
        fi
        _factory_replace_session "$session_tmp" "$run_dir/session.json" || exit 1
        printf '%s\n' "$satisfaction_target" || exit 1
        if [[ "${8:-}" == --include-session ]]; then
            printf '%s' "${session_snapshot%.}"
        fi
    ); then
        log ERROR "Could not save Factory session metadata to $run_dir/session.json"
        return 1
    fi
}

generate_factory_scenarios() {
    local spec_path="$1"
    local run_dir="$2"
    local spec_content

    if [[ $# -ge 3 ]]; then
        if ! _factory_saved_spec_matches "$spec_path" "$3"; then
            log ERROR "Cannot generate scenarios without the saved Factory specification matching the original snapshot: $spec_path"
            return 1
        fi
        spec_content="$3"
    elif [[ ! -f "$spec_path" ]] || ! spec_content=$(<"$spec_path"); then
        log ERROR "Could not read the specification for scenario generation: $spec_path"
        return 1
    fi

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

    # Admit only complete scenario sets from providers that can fit the full spec.
    local provider_scenarios
    provider_scenarios=$(OCTOPUS_OVERSIZE_STRATEGY=fail run_agent_sync \
        "codex" "$scenario_prompt" 120 "qa-engineer" "factory" "" require-complete 2>/dev/null) || provider_scenarios=""

    if [[ "$provider_scenarios" == *[![:space:]]* ]]; then
        scenarios="$provider_scenarios"
    fi

    # Fallback/supplement with second provider
    local supplemental
    supplemental=$(OCTOPUS_OVERSIZE_STRATEGY=fail run_agent_sync \
        "agy" "$scenario_prompt" 120 "qa-engineer" "factory" "" require-complete 2>/dev/null) || supplemental=""

    if [[ "$supplemental" == *[![:space:]]* && -n "$scenarios" ]]; then
        # Keep an open fence in the primary reply from consuming the next reply.
        scenarios=$(_factory_scenario_lines close <<< "$scenarios") || return 1
        scenarios="${scenarios}

## Additional Scenarios (Cross-Provider)

${supplemental}"
    elif [[ "$supplemental" == *[![:space:]]* ]]; then
        scenarios="$supplemental"
    fi

    # Fallback to Claude if both external providers failed
    if [[ -z "$scenarios" ]]; then
        log WARN "External providers unavailable for scenario generation, using Claude"
        scenarios=$(OCTOPUS_OVERSIZE_STRATEGY=fail run_agent_sync \
            "claude" "$scenario_prompt" "${TIMEOUT:-300}" "qa-engineer" "factory" "" require-complete 2>/dev/null) || scenarios=""
    fi

    if [[ "$scenarios" != *[![:space:]]* ]]; then
        log ERROR "Failed to generate scenarios from any provider"
        return 1
    fi

    # Providers number their lists independently. Assign one stable identity
    # across the combined list before either partition is persisted.
    scenarios=$(_factory_scenario_lines renumber <<< "$scenarios") || return 1

    if ! (
        local temporary
        trap '' XFSZ
        temporary=$(mktemp "$run_dir/.scenarios-all.XXXXXX") || exit 1
        # Bash 3.2 can drop function locals before running the EXIT trap.
        # shellcheck disable=SC2064
        trap "rm -f -- $(builtin printf '%q' "$temporary")" EXIT
        printf '%s\n' "$scenarios" > "$temporary" || exit 1
        python3 -I -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' \
            "$temporary" "$run_dir/scenarios-all.md"
    ); then
        log ERROR "Could not save generated Factory scenarios in $run_dir"
        return 1
    fi
    log INFO "Scenarios generated and saved to $run_dir/scenarios-all.md"

    printf '%s\n' "$scenarios"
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
    if [[ $# -ge 3 ]]; then
        if ! _factory_saved_spec_matches "$spec_path" "$3"; then
            log ERROR "Cannot score quality without the saved Factory specification matching the original snapshot: $spec_path"
            return 1
        fi
        spec_content="$3"
    elif ! spec_content=$(cat -- "$spec_path"); then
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
        if [[ $# -ge 3 ]] && ! _factory_saved_spec_matches "$spec_path" "$spec_content"; then
            log ERROR "Cannot finish quality scoring without the saved Factory specification matching the original snapshot: $spec_path"
            return 1
        fi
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
    if ! _factory_publish_json "$output_dir/nqs-scores.json" "$scorecard"; then
        log ERROR "Could not save NQS scorecard in $output_dir"
        return 1
    fi

    log INFO "NQS score: $score_summary"
    printf '%s\n' "$score_summary" || return 1
    if [[ "${4:-}" == --include-scorecard ]]; then
        printf '%s\n' "$scorecard"
    fi
}

_factory_replace_session() {
    # Both Factory session writers hold the same run-directory lock. Keep
    # the optional evidence checks and replacement within that critical section.
    python3 -I -c '
import fcntl
import hashlib
import os
import stat
import sys

source, destination, *compare = sys.argv[1:]

def open_record(name, flags):
    return os.open(name, flags | os.O_NONBLOCK, dir_fd=directory)

try:
    directory = os.open(os.path.dirname(destination), os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
        name = os.path.basename(destination)
        if compare:
            with open(name, "rb", opener=open_record) as record:
                if not stat.S_ISREG(os.fstat(record.fileno()).st_mode):
                    sys.exit("Factory session metadata must be a regular file")
                if record.read() != sys.stdin.buffer.read():
                    sys.exit("Factory session metadata changed before replacement")
            with open("factory-report.md", "rb", opener=open_record) as report:
                if not stat.S_ISREG(os.fstat(report.fileno()).st_mode):
                    sys.exit("Factory report must be a regular file")
                digest = hashlib.sha256()
                for chunk in iter(lambda: report.read(65536), b""):
                    digest.update(chunk)
                if digest.hexdigest() != compare[0]:
                    sys.exit("Factory report changed before session completion")
        os.replace(os.path.basename(source), name, src_dir_fd=directory, dst_dir_fd=directory)
    finally:
        os.close(directory)
except OSError as error:
    sys.exit(f"Could not replace Factory session metadata: {error.strerror}")
' "$1" "$2" "${@:3}"
}

_factory_publish_json() (
    local destination="$1" filename="${1##*/}" payload="$2" temporary
    # Turn the file-size signal into a write error only in this subshell.
    trap '' XFSZ
    temporary=$(mktemp "${destination%/*}/.${filename%.json}.XXXXXX") || exit 1
    # Bash 3.2 can drop function locals before running the EXIT trap.
    # shellcheck disable=SC2064
    trap "rm -f -- $(builtin printf '%q' "$temporary")" EXIT
    printf '%s\n' "$payload" > "$temporary" || exit 1
    if [[ $# -ge 3 ]]; then
        _factory_replace_session "$temporary" "$destination" "${4:?missing Factory report digest}" < <(printf '%s' "$3")
    else
        # Refuse a directory at the destination instead of moving into it.
        python3 -I -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' "$temporary" "$destination"
    fi
)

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

_factory_normalize_holdout_score() {
    awk -v score="$1" 'BEGIN { printf "%.15g", score }'
}

score_satisfaction() {
    local include_scorecard=false
    if [[ "${1:-}" == --include-scorecard ]]; then
        include_scorecard=true
        shift
    fi
    local run_dir="$1"
    local satisfaction_target="$2"
    local session_file="$run_dir/session.json"
    local expected_session="${5-}"
    local quality_file="$run_dir/nqs-scores.json"
    local expected_scorecard="${6-}"

    log INFO "Scoring satisfaction against target: $satisfaction_target"

    # Consume the score already validated by run_holdout_tests; raw provider
    # formatting must not change the value used by the weighted consumer.
    local holdout_score="${3:-}"
    if [[ -z "$holdout_score" ]]; then
        log ERROR "score_satisfaction requires a validated holdout score"
        return 1
    fi
    holdout_score=$(_factory_normalize_holdout_score "$holdout_score") || return 1

    local archived_spec="$run_dir/spec.md"
    local spec_content
    if [[ $# -ge 4 ]]; then
        # Grade the original snapshot after confirming the saved file still matches it.
        if ! _factory_saved_spec_matches "$archived_spec" "$4"; then
            log ERROR "Cannot evaluate satisfaction without the saved Factory specification matching the original snapshot: $archived_spec"
            return 1
        fi
        spec_content="$4"
    elif [[ ! -f "$archived_spec" ]] || ! spec_content=$(<"$archived_spec"); then
        spec_content=''
    fi
    if [[ "$spec_content" != *[![:space:]]* ]]; then
        log ERROR "Cannot evaluate satisfaction without the saved Factory specification: $archived_spec"
        return 1
    fi
    if ! _factory_spec_dispatch_is_lossless "$spec_content"; then
        log ERROR "Cannot evaluate satisfaction with reserved dispatch markers in the saved Factory specification"
        return 1
    fi

    if [[ $# -ge 5 ]] && ! _factory_initialized_session_matches "$session_file" "$expected_session"; then
        log ERROR "Cannot start Factory satisfaction scoring without the original initialized session: $session_file"
        return 1
    fi

    if [[ $# -ge 6 ]] && ! _factory_quality_scorecard_matches "$quality_file" "$expected_scorecard"; then
        log ERROR "Cannot start Factory satisfaction scoring without the original specification quality scorecard: $quality_file"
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

    local scoring_result="" evaluator evaluator_status
    for evaluator in claude-sonnet claude; do
        evaluator_status=0
        scoring_result=$(OCTOPUS_OVERSIZE_STRATEGY=fail run_agent_sync \
            "$evaluator" "$scoring_prompt" 120 "evaluator" "factory" "" require-complete 2>/dev/null) ||
            evaluator_status=$?
        if [[ $# -ge 4 ]] && ! _factory_saved_spec_matches "$archived_spec" "$spec_content"; then
            log ERROR "Cannot finish satisfaction evaluation without the saved Factory specification matching the original snapshot: $archived_spec"
            return 1
        fi
        if [[ $# -ge 5 ]] && ! _factory_initialized_session_matches "$session_file" "$expected_session"; then
            log ERROR "Factory initialized session changed during satisfaction scoring: $session_file"
            return 1
        fi
        if [[ $# -ge 6 ]] && ! _factory_quality_scorecard_matches "$quality_file" "$expected_scorecard"; then
            log ERROR "Factory specification quality scorecard changed during satisfaction scoring: $quality_file"
            return 1
        fi
        if [[ "$evaluator_status" -eq 65 ]]; then
            log ERROR "Satisfaction evaluation output was truncated"
            return 1
        fi
        if [[ "$evaluator_status" -eq 0 && "$scoring_result" == *[![:space:]]* ]]; then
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
    local scored_at scorecard
    scored_at=$(date -u +%Y-%m-%dT%H:%M:%SZ) || return 1
    scorecard="{
  \"behavior_coverage\": $behavior_score,
  \"constraint_adherence\": $constraint_score,
  \"holdout_pass_rate\": $holdout_score,
  \"quality\": $quality_score,
  \"composite\": $composite,
  \"satisfaction_target\": $satisfaction_target,
  \"verdict\": \"$verdict\",
  \"weights\": {
    \"behavior_coverage\": 0.40,
    \"constraint_adherence\": 0.20,
    \"holdout_pass_rate\": 0.25,
    \"quality\": 0.15
  },
  \"scored_at\": \"$scored_at\"
}"
    if [[ $# -ge 5 ]] && ! _factory_initialized_session_matches "$session_file" "$expected_session"; then
        log ERROR "Factory initialized session changed before satisfaction scorecard publication: $session_file"
        return 1
    fi
    if [[ $# -ge 6 ]] && ! _factory_quality_scorecard_matches "$quality_file" "$expected_scorecard"; then
        log ERROR "Factory specification quality scorecard changed before satisfaction scorecard publication: $quality_file"
        return 1
    fi
    if ! _factory_publish_json "$run_dir/satisfaction-scores.json" "$scorecard"; then
        log ERROR "Could not save satisfaction scorecard in $run_dir"
        return 1
    fi

    printf '%s|%s\n' "$composite" "$verdict" || return 1
    if [[ "$include_scorecard" == true ]]; then
        printf '%s\n' "$scorecard"
    fi
}

generate_factory_report() {
    local run_dir="$1"
    local satisfaction_target="$2"
    local expected_composite="${3:-null}"
    local expected_verdict="${4:-}"
    local expected_holdout=null
    if [[ $# -ge 5 ]]; then
        expected_holdout=$(_factory_normalize_holdout_score "$5") || return 1
    fi

    log INFO "Generating factory report..."

    local run_id
    run_id=$(basename "$run_dir")

    local score_file="$run_dir/satisfaction-scores.json"
    local score_snapshot scorecard composite verdict behavior_score constraint_score holdout_score quality_score
    # Preserve trailing whitespace so publication can compare the exact bytes parsed here.
    if [[ ! -f "$score_file" ]] ||
       ! score_snapshot=$(cat -- "$score_file" && printf '.') ||
       ! scorecard=$(printf '%s' "${score_snapshot%.}" | jq -ers --argjson target "$satisfaction_target" \
           --argjson expected_composite "$expected_composite" --arg expected_verdict "$expected_verdict" \
           --argjson expected_holdout "$expected_holdout" '
           def valid_score: type == "number" and . >= 0 and . <= 1;
           def weighted_composite:
               .behavior_coverage * 0.40 + .constraint_adherence * 0.20
               + .holdout_pass_rate * 0.25 + .quality * 0.15;
           if length == 1 and (.[0] | type == "object" and .satisfaction_target == $target
               and ([.composite, .behavior_coverage, .constraint_adherence, .holdout_pass_rate, .quality]
                    | all(valid_score))
               # Allow floating-point noise after the producer rounds to 15 significant digits.
               and ((.composite - weighted_composite) | fabs <= 1e-14)
               and (.verdict == "PASS" or .verdict == "WARN" or .verdict == "FAIL")
               and ($expected_composite == null or
                    (.composite == $expected_composite and .verdict == $expected_verdict))
               and ($expected_holdout == null or .holdout_pass_rate == $expected_holdout))
           then .[0] | [.composite, .verdict, .behavior_coverage, .constraint_adherence,
                       .holdout_pass_rate, .quality] | @tsv
           else error("expected one complete Factory scorecard")
           end
       '); then
        log ERROR "Cannot publish a Factory report without valid satisfaction scores for $run_id"
        return 1
    fi
    if [[ $# -ge 13 && "$score_snapshot" != "${13}"$'\n.' ]]; then
        log ERROR "Cannot publish a Factory report without the original satisfaction scorecard: $score_file"
        return 1
    fi
    IFS=$'\t' read -r composite verdict behavior_score constraint_score holdout_score quality_score <<< "$scorecard"

    local verdict_emoji="❌"
    if [[ "$verdict" == "PASS" ]]; then verdict_emoji="✅"
    elif [[ "$verdict" == "WARN" ]]; then verdict_emoji="⚠️"; fi

    local session_file="$run_dir/session.json"
    local session_snapshot completed_session started_at completed_at
    # The report helper also accepts older direct calls without a startup snapshot.
    if [[ ! -f "$session_file" ]] ||
       ! session_snapshot=$(cat -- "$session_file" && printf '.') ||
       { [[ $# -ge 18 ]] && [[ "$session_snapshot" != "${18}"$'\n.' ]]; } ||
       ! completed_session=$(printf '%s' "${session_snapshot%.}" |
           jq -es --arg id "$run_id" --arg v "$verdict" --arg c "$composite" \
           --argjson target "$satisfaction_target" --arg ratio "${10:-}" --arg retries "${11:-}" \
           --arg spec_path "${14:-}" --arg expected_started_at "${15:-}" \
           --argjson expected_maturity "${16:-null}" '
           if length == 1 and (.[0] |
               type == "object" and .run_id == $id and .status == "initialized"
               and (.started_at | type == "string" and length > 0)
               and ($expected_started_at == "" or .started_at == $expected_started_at)
               and ($spec_path == "" or .spec_path == $spec_path)
               and ($expected_maturity == null or .maturity == $expected_maturity)
               and ($ratio == "" or (.satisfaction_target == $target
                   and .holdout_ratio == ($ratio | tonumber)
                   and .max_retries == ($retries | tonumber))))
           then .[0] | .status = "completed" | .verdict = $v
               | .composite_score = ($c | tonumber) | .completed_at = (now | todate)
           else error("expected the initialized Factory session for this run")
           end
       ') ||
       ! started_at=$(jq -er '.started_at' <<< "$completed_session") ||
       ! completed_at=$(jq -er '.completed_at' <<< "$completed_session"); then
        log ERROR "Cannot publish a Factory report without valid session metadata for $run_id"
        return 1
    fi

    local requested_ratio holdout_note=""
    requested_ratio=$(jq -r '.holdout_ratio | select(type == "number" and . >= 0 and . <= 1)' \
        <<< "$completed_session") || return 1
    if [[ -n "$requested_ratio" ]]; then
        holdout_note=$'\n'"**Requested holdout ratio:** $requested_ratio"
    fi

    local report_tmp report_digest
    if ! report_digest=$(
        # Treat a short write as a failure and leave the published report intact.
        trap '' XFSZ
        report_tmp=$(mktemp "$run_dir/.factory-report.XXXXXX") || exit 1
        # Bash 3.2 can drop function locals before running the EXIT trap.
        # shellcheck disable=SC2064
        trap "rm -f -- $(builtin printf '%q' "$report_tmp")" EXIT
        cat > "$report_tmp" << REPORTEOF || exit 1
# Dark Factory Report

**Run ID:** $run_id
**Started:** $started_at
**Completed:** $completed_at${holdout_note}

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
| scenarios-holdout.md | Blind holdout scenarios |
| holdout-results.md | Holdout evaluation results |
| satisfaction-scores.json | Structured score data |
| session.json | Run metadata |

## Pipeline Phases

1. **Parse Spec** — Extracted behaviors, constraints, satisfaction target
2. **Generate Scenarios** — Multi-provider scenario generation from spec
3. **Split Holdout** — Rounded the requested ratio, keeping at least one scenario in each group
4. **Embrace Workflow** — Full 4-phase implementation (discover → define → develop → deliver)
5. **Holdout Tests** — Blind evaluation against withheld scenarios
6. **Satisfaction Scoring** — Weighted multi-dimension assessment
7. **Report** — This document

---
*Generated by Claude Octopus Dark Factory Mode v8.25.0*
REPORTEOF
        if [[ ! -f "$session_file" ]] ||
           ! cmp -s -- "$session_file" <(printf '%s' "${session_snapshot%.}"); then
            log ERROR "Cannot publish a Factory report without the validated session metadata: $session_file"
            exit 1
        fi
        if [[ $# -ge 6 ]] && ! _factory_saved_spec_matches "$run_dir/spec.md" "$6"; then
            log ERROR "Cannot publish a Factory report without the saved specification matching the original snapshot: $run_dir/spec.md"
            exit 1
        fi
        if [[ $# -ge 7 ]] &&
           { [[ ! -f "$run_dir/scenarios-holdout.md" ]] ||
             ! cmp -s -- "$run_dir/scenarios-holdout.md" <(printf '%s' "$7"); }; then
            log ERROR "Cannot publish a Factory report without the original holdout scenarios: $run_dir/scenarios-holdout.md"
            exit 1
        fi
        if [[ $# -ge 8 ]] &&
           { [[ ! -f "$run_dir/scenarios-visible.md" ]] ||
             ! cmp -s -- "$run_dir/scenarios-visible.md" <(printf '%s' "$8"); }; then
            log ERROR "Cannot publish a Factory report without the original visible scenarios: $run_dir/scenarios-visible.md"
            exit 1
        fi
        if [[ $# -ge 9 ]] &&
           { [[ ! -f "$run_dir/scenarios-all.md" ]] ||
             ! cmp -s -- "$run_dir/scenarios-all.md" <(printf '%s\n' "$9"); }; then
            log ERROR "Cannot publish a Factory report without the original generated scenarios: $run_dir/scenarios-all.md"
            exit 1
        fi
        # Compare the saved results to the latest validated evaluator reply.
        local results_path="$run_dir/holdout-results.md"
        if [[ $# -ge 12 ]] &&
           { [[ ! -f "$results_path" ]] || ! cmp -s -- "$results_path" <(printf '%s\n' "${12}"); }; then
            log ERROR "Cannot publish a Factory report without the validated holdout results: $results_path"
            exit 1
        fi
        if [[ ! -f "$score_file" ]] || ! cmp -s -- "$score_file" <(printf '%s' "${score_snapshot%.}"); then
            log ERROR "Cannot publish a Factory report without the validated satisfaction scorecard: $score_file"
            exit 1
        fi
        local quality_file="$run_dir/nqs-scores.json"
        if [[ $# -ge 17 ]] &&
           { [[ -z "${17}" || ! -f "$quality_file" ]] ||
             ! cmp -s -- "$quality_file" <(printf '%s\n' "${17}"); }; then
            log ERROR "Cannot publish a Factory report without the original specification quality scorecard: $quality_file"
            exit 1
        fi
        # Publish to the exact path, including when a directory occupies it.
        python3 -I -c '
import hashlib
import os
import sys

source, destination = sys.argv[1:]
with open(source, "rb") as report:
    digest = hashlib.sha256(report.read()).hexdigest()
os.replace(source, destination)
print(digest)
' "$report_tmp" "$run_dir/factory-report.md"
    ); then
        log ERROR "Could not publish the Factory report in $run_dir"
        return 1
    fi

    if ! _factory_publish_json "$session_file" "$completed_session" "${session_snapshot%.}" "$report_digest"; then
        log ERROR "Could not publish the Factory completion session in $run_dir"
        return 1
    fi

    log INFO "Factory report generated: $run_dir/factory-report.md"
}
