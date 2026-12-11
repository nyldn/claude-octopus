#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════════════════════
# factory.sh — Dark Factory functions extracted from orchestrate.sh
# Functions: factory_run, split_holdout_scenarios, run_holdout_tests
# ═══════════════════════════════════════════════════════════════════════════════

split_holdout_scenarios() {
    local scenarios_file="$1"
    local run_dir="$2"
    local holdout_ratio="${3:-$OCTOPUS_FACTORY_HOLDOUT_RATIO}"

    local all_scenarios
    if [[ $# -ge 4 ]]; then
        # Partition the generator's output after verifying it was saved unchanged.
        all_scenarios="$4"
        if [[ ! -f "$scenarios_file" ]] ||
           ! cmp -s -- "$scenarios_file" <(printf '%s\n' "$all_scenarios"); then
            log ERROR "Saved Factory scenarios are missing or changed: $scenarios_file"
            return 1
        fi
    elif [[ ! -f "$scenarios_file" ]] || ! all_scenarios=$(<"$scenarios_file"); then
        log ERROR "Could not read Factory scenarios: $scenarios_file"
        return 1
    fi

    # Extract individual scenarios (split on "### Scenario")
    local scenario_blocks=()
    local current_block=""
    local in_scenario=false
    local scenario_heading='^### Scenario[[:space:]]+[0-9]+([[:space:]:]|$)'
    local scenario_candidate='^[[:blank:]]{0,3}###?[[:blank:]]+Scenario([[:blank:]:]|$)'

    while IFS= read -r line; do
        if [[ "$line" =~ $scenario_candidate && "$line" != "### Scenario"* ]]; then
            log ERROR "Factory scenario headings must use ### Scenario N: title"
            return 1
        elif [[ "$line" =~ ^###\ Scenario ]]; then
            if [[ ! "$line" =~ $scenario_heading ]]; then
                log ERROR "Factory scenario heading has no valid numeric ID; split is incomplete"
                return 1
            fi
            if [[ -n "$current_block" ]]; then
                scenario_blocks+=("$current_block")
            fi
            current_block="$line"
            in_scenario=true
        elif [[ "$in_scenario" == true ]]; then
            current_block="${current_block}
${line}"
        fi
    done <<< "$all_scenarios"
    # Capture last block
    if [[ -n "$current_block" ]]; then
        scenario_blocks+=("$current_block")
    fi

    local total=${#scenario_blocks[@]}
    if [[ $total -lt 2 ]]; then
        log ERROR "Factory requires at least two structured scenarios for visible and holdout evidence"
        cp "$scenarios_file" "$run_dir/scenarios-visible.md"
        echo "# No structured scenarios to holdout" > "$run_dir/scenarios-holdout.md"
        return 1
    fi

    # Every case must contain test content before either partition is used.
    local scenario_block
    for scenario_block in "${scenario_blocks[@]}"; do
        if ! printf '%s\n' "$scenario_block" | grep -Ev '^[[:space:]]*</?external-cli-output([[:space:]][^>]*)?>[[:space:]]*$' | grep -Ec '^[[:space:]]*[^#[:space:]]' >/dev/null; then
            log ERROR "Factory scenario has no body content; split is incomplete"
            return 1
        fi
    done

    # Round the requested ratio while keeping at least one scenario in each partition.
    local holdout_count
    holdout_count=$(echo "$total $holdout_ratio" | awk '{printf "%d", $1 * $2 + 0.5}')
    if [[ $holdout_count -lt 1 ]]; then
        holdout_count=1
    elif [[ $holdout_count -ge $total ]]; then
        holdout_count=$(( total - 1 ))
    fi

    local visible_count=$(( total - holdout_count ))

    log INFO "Splitting scenarios: $total total, $visible_count visible, $holdout_count holdout (ratio=$holdout_ratio)"

    # Deterministic shuffle using scenario index modulo for reproducibility
    # Holdout picks scenarios spread across types for coverage diversity
    local holdout_indices=()
    local step=$(( total / (holdout_count > 0 ? holdout_count : 1) ))
    if [[ $step -lt 1 ]]; then step=1; fi

    local idx=0
    for (( i=0; i<holdout_count; i++ )); do
        idx=$(( (i * step + step / 2) % total ))
        holdout_indices+=("$idx")
    done

    # Write visible and holdout files
    local visible_content="# Factory Visible Scenarios ($visible_count of $total)
"
    local holdout_content="# Factory Holdout Scenarios ($holdout_count of $total)
"

    for (( i=0; i<total; i++ )); do
        local is_holdout=false
        for hi in "${holdout_indices[@]}"; do
            if [[ $i -eq $hi ]]; then
                is_holdout=true
                break
            fi
        done

        if [[ "$is_holdout" == true ]]; then
            holdout_content="${holdout_content}
${scenario_blocks[$i]}
"
        else
            visible_content="${visible_content}
${scenario_blocks[$i]}
"
        fi
    done

    echo "$visible_content" > "$run_dir/scenarios-visible.md" || return 1
    echo "$holdout_content" > "$run_dir/scenarios-holdout.md" || return 1

    log INFO "Split complete: $run_dir/scenarios-visible.md ($visible_count), $run_dir/scenarios-holdout.md ($holdout_count)"
}

# Blank fenced code and raw HTML before reading headings, verdicts or scores.
_factory_filter_holdout_fences() {
    awk '
        function column_after(line, start, end, column,    i) {
            for (i = start; i < end; i++) {
                column += substr(line, i, 1) == "\t" ? 4 - column % 4 : 1
            }
            return column
        }
        {
            line = $0
            sub(/\r$/, "", line)
            match(line, /^[[:blank:]]*/)
            indent = column_after(line, 1, RLENGTH + 1, 0)
            text = substr(line, RLENGTH + 1)
            if (text == "" && blank_item) depth--
            blank_item = 0

            # An outdent ends an open list item and its fenced or HTML content.
            if (text != "" && indent < block_container) {
                fence = ""
                html_end = ""
            }
            if (html_end != "") {
                if (index(tolower(text), html_end)) html_end = ""
                print ""
                next
            }
            was_fenced = fence != ""
            if (!was_fenced && text != "") {
                previous_depth = depth
                while (depth && indent < list_columns[depth]) depth--
                container = depth ? list_columns[depth] : 0
                if (indent - container <= 3 && text ~ /^(-+|=+)[[:blank:]]*$/) {
                    # Only a root Setext heading can end the current scenario.
                    if (paragraph && paragraph_container == container) {
                        paragraph = 0
                        if (container == 0) print
                        else print ""
                        next
                    }
                    if (text ~ /^---+[[:blank:]]*$/) {
                        paragraph = 0
                        print ""
                        next
                    }
                }
                sub(/[[:blank:]]+$/, "", text)
                size = length(text)
                # A thematic break takes precedence over nested list markers.
                thematic = match(text, /(-[[:blank:]]*){3,}$|([*][[:blank:]]*){3,}$|(_[[:blank:]]*){3,}$/)
                if (!thematic) thematic = size + 1
                pos = 1
                while (indent - container <= 3 && pos < thematic &&
                    match(substr(text, pos, 11), /^([-+*]|[0-9]{1,9}[.)])([[:blank:]]|$)/)) {
                    marker = substr(text, pos, RLENGTH)
                    sub(/[[:blank:]]$/, "", marker)
                    marker_type = substr(marker, length(marker))
                    end = pos + length(marker)
                    start = end
                    while (substr(text, start, 1) ~ /[[:blank:]]/) start++
                    empty = start > size
                    sibling = depth < previous_depth && marker_type == list_markers[depth + 1]
                    interrupts = !empty && (marker !~ /^[0-9]/ || marker + 0 == 1)
                    if (pos == 1 && paragraph && !sibling && !interrupts) break
                    marker_column = indent + length(marker)
                    content_column = column_after(text, end, start, marker_column)
                    list_markers[++depth] = marker_type
                    # An empty item owns its next indented line. Excess padding starts code.
                    if (empty || content_column - marker_column > 4) {
                        list_columns[depth] = marker_column + 1
                        blank_item = empty
                        pos = size + 1
                        break
                    }
                    list_columns[depth] = content_column
                    container = indent = content_column
                    pos = start
                }
                text = pos < thematic ? substr(text, pos) : ""
            }

            if (was_fenced) container = block_container
            if (!was_fenced && indent - container <= 3) {
                html = tolower(text)
                if (html ~ /^<!--/) html_end = "-->"
                else if (match(html, /^<(pre|script|style|textarea)([[:blank:]>]|$)/)) {
                    tag = substr(html, 2, RLENGTH - 1)
                    sub(/[[:blank:]>].*$/, "", tag)
                    html_end = "</" tag ">"
                }
                if (html_end != "") {
                    if (index(html, html_end)) html_end = ""
                    block_container = container
                    paragraph = 0
                    print ""
                    next
                }
            }
            if (indent - container <= 3 && match(text, /^(```+|~~~+)/)) {
                marker = substr(text, 1, RLENGTH)
                rest = substr(text, RLENGTH + 1)
                if (was_fenced) {
                    if (index(marker, fence) == 1 && rest ~ /^[[:blank:]]*$/) fence = ""
                } else if (substr(marker, 1, 1) == "~" || !index(rest, "`")) {
                    fence = marker
                    block_container = container
                }
            }
            paragraph = !was_fenced && fence == "" && text != "" &&
                (indent - container <= 3 || (paragraph && paragraph_container == container)) &&
                text !~ /^(#{1,6}([[:blank:]]|$)|>)/
            paragraph_container = container
            if (was_fenced || fence != "") print ""
            else print
        }'
}

# Validate named scenarios and the verdicts that contribute to the score.
_factory_validate_holdout_coverage() {
    printf '%s\n' "$2" | awk '
            function evidence_field(line) {
                sub(/^[[:space:]*-]+/, "", line)
                return line ~ /^(score|verdict)([*[:space:]]|:|$)/
            }
            function read_line(line, setext,    heading, id, ends_section) {
                heading = line
                if (setext || line ~ /^ ? ? ?#{1,6}([[:blank:]]|$)/) {
                    ends_section = setext || line ~ /^ ? ? ?#{1,3}([[:blank:]]|$)/
                    if (!setext) sub(/^ ? ? ?#+/, "", heading)
                    # Recognize decorated candidates but validate the original heading.
                    sub(/^([[:blank:]*_`]|\[|<[a-z][a-z0-9-]*([[:blank:]][^<>]*)?>)+/, "", heading)
                    if (heading ~ /^scenarios([^[:alnum:]_]|$)/) {
                        if (heading ~ /^scenarios([[:blank:]:#*_`-]|\[)*[0-9]/) invalid = 1
                        if (ends_section) {
                            ended_scenario = 1
                            current = ""
                        }
                    } else if (!setext && line ~ /^### scenario[[:space:]]+[0-9]+([[:space:]:]|$)/) {
                        ended_scenario = 0
                        current = line
                        sub(/^### scenario[[:space:]]+/, "", current)
                        sub(/[^0-9].*$/, "", current)
                        if (!(current in expected) || headings[current]++ || seen[current]) invalid = 1
                    } else if (heading ~ /^scenario/) {
                        invalid = 1
                    } else if (current != "" && ends_section) {
                        # A peer or parent heading ends the named scenario.
                        ended_scenario = 1
                        current = ""
                    }
                    return
                }
                sub(/^[[:space:]*-]+/, "", line)
                if (line !~ /^verdict([*[:space:]]|:|$)/) return
                id = current
                if (id == "" && !ended_scenario && expected_count == 1) id = sole_id
                if (!(id in expected) || seen[id]++) invalid = 1
                observed++
            }
            function html_block_start(line, in_paragraph,    tag) {
                if (line ~ /^<([!?]|(pre|script|style|textarea)([[:blank:]>]|$))/) return 1
                if (!match(line, /^<\/?[a-z][a-z0-9-]*/)) return 0
                tag = substr(line, 1, RLENGTH)
                sub(/^<\/?/, "", tag)
                if (substr(line, RLENGTH + 1) ~ /^([[:blank:]>]|\/>|$)/ && index(html_block_tags, " " tag " ")) return 1
                return !in_paragraph && (line ~ html_open_tag || line ~ /^<\/[a-z][a-z0-9-]*[[:blank:]]*>[[:blank:]]*$/)
            }
            function setext_text(line, in_paragraph,    compact) {
                # Indentation can continue a paragraph but cannot start a heading.
                if (line ~ /^(    | *\t)/) return in_paragraph && line ~ /[^[:blank:]]/
                sub(/^ */, "", line)
                if (line ~ /^($|#{1,6}([[:blank:]]|$)|>|\[[^]]+\]:)/ ||
                    html_block_start(line, in_paragraph)) return 0
                # An empty item cannot interrupt prose. An ordered list must also start at 1.
                if (line ~ /^[-+*]([[:blank:]]|$)/ &&
                    (!in_paragraph || line ~ /^[-+*][[:blank:]]+[^[:blank:]]/)) return 0
                if (line ~ /^[0-9]{1,9}[.)]([[:blank:]]|$)/ &&
                    (!in_paragraph || line ~ /^0{0,8}1[.)][[:blank:]]+[^[:blank:]]/)) return 0
                compact = line
                gsub(/[[:blank:]]/, "", compact)
                return compact !~ /^(---+|[*][*][*]+|___+)$/
            }
            BEGIN {
                html_block_tags = " address article aside base basefont blockquote body caption center col colgroup " \
                    "dd details dialog dir div dl dt fieldset figcaption figure footer form frame frameset " \
                    "h1 h2 h3 h4 h5 h6 head header hr html iframe legend li link main menu menuitem nav noframes " \
                    "ol optgroup option p param search section summary table tbody td tfoot th thead title tr track ul "
                quote = sprintf("%c", 39)
                value = "([^[:space:]\"=" quote "<>`]+|\"[^\"]*\"|" quote "[^" quote "]*" quote ")"
                attribute = "[[:blank:]]+[a-z_:][a-z0-9_.:-]*([[:blank:]]*=[[:blank:]]*" value ")?"
                html_open_tag = "^<[a-z][a-z0-9-]*(" attribute ")*[[:blank:]]*/?>[[:blank:]]*$"
            }
            FNR == NR {
                if ($0 !~ /^### Scenario/) next
                if ($0 !~ /^### Scenario[[:space:]]+[0-9]+([[:space:]:]|$)/) { invalid = 1; next }
                id = $0
                sub(/^### Scenario[[:space:]]+/, "", id)
                sub(/[^0-9].*$/, "", id)
                if (expected[id]++) invalid = 1
                expected_count++
                sole_id = id
                next
            }
            {
                line = tolower($0)
                sub(/\r$/, "", line)
                # Keep the previous paragraph line until an underline can be ruled out.
                if (paragraph != "" && line ~ /^ ? ? ?(-+|=+)[[:blank:]]*$/) {
                    if (paragraph_has_evidence || evidence_field(previous)) invalid = 1
                    read_line(paragraph, 1)
                    paragraph = previous = ""
                    paragraph_has_evidence = 0
                    next
                }
                read_line(previous, 0)
                if (setext_text(line, paragraph != "")) {
                    if (paragraph == "") paragraph = line
                    else if (evidence_field(previous)) paragraph_has_evidence = 1
                } else {
                    paragraph = ""
                }
                if (paragraph == "") paragraph_has_evidence = 0
                previous = line
            }
            END {
                read_line(previous, 0)
                if (!expected_count || invalid) exit 1
                # A numeric score is sufficient for a single scenario, but
                # any heading it names must identify that scenario.
                if (!observed && expected_count == 1) exit 0
                if (observed != expected_count) exit 1
                for (id in expected) if (seen[id] != 1) exit 1
            }' "$1" -
}

run_holdout_tests() {
    local run_dir="$1"
    local holdout_file="$run_dir/scenarios-holdout.md"

    if [[ ! -f "$holdout_file" ]]; then
        log ERROR "No holdout file found; evaluation is incomplete"
        return 1
    fi

    local holdout_content
    holdout_content=$(<"$holdout_file")

    # Check the structure. Scenario bodies may quote the empty-set diagnostic.
    local holdout_count
    if ! holdout_count=$(grep -c '^### Scenario' "$holdout_file"); then
        log ERROR "Holdout set has no scenarios to evaluate"
        return 1
    fi

    if ! grep -Ev '^[[:space:]]*</?external-cli-output([[:space:]][^>]*)?>[[:space:]]*$' "$holdout_file" | grep -Ec '^[[:space:]]*[^#[:space:]]' >/dev/null; then
        log ERROR "Holdout scenarios have no body content to evaluate"
        return 1
    fi

    log INFO "Running holdout tests against implementation..."

    # Gather implementation context (recent files modified)
    local impl_context=""
    local recent_files
    recent_files=$(git diff --name-only HEAD~5 HEAD 2>/dev/null | head -20) || true
    if [[ -n "$recent_files" ]]; then
        impl_context="Recently modified files:
$recent_files"
    fi

    local holdout_prompt="You are a QA reviewer evaluating whether an implementation satisfies test scenarios.

## Holdout Test Scenarios (these were NOT visible during implementation)
${holdout_content}

## Implementation Context
${impl_context:0:3000}

For EACH scenario, evaluate:
- **PASS**: Implementation clearly satisfies the scenario
- **PARTIAL**: Implementation partially addresses the scenario
- **FAIL**: Implementation does not address the scenario

Output format:
### Scenario N: <title>
**Verdict:** PASS | PARTIAL | FAIL
**Evidence:** <brief explanation>

After all scenarios, output:
## Summary
- Total: N
- Pass: N
- Partial: N
- Fail: N
- Score: X.XX (PASS=1.0, PARTIAL=0.5, FAIL=0.0, averaged)"

    # A failed provider may emit a diagnostic on stdout. Only keep successful,
    # nonempty output, and try the next provider after failures or empty results.
    # Mandatory holdout evidence must never be summarized or truncated to fit.
    local eval_result="" evaluator
    for evaluator in agy codex claude; do
        if eval_result=$(OCTOPUS_OVERSIZE_STRATEGY=fail run_agent_sync "$evaluator" "$holdout_prompt" "${TIMEOUT:-300}" "qa-reviewer" "factory" 2>/dev/null) && [[ "$eval_result" == *[![:space:]]* ]]; then
            break
        fi
        eval_result=""
    done
    if [[ -z "$eval_result" ]]; then
        log ERROR "Holdout evaluation failed from all providers"
        return 1
    fi

    echo "$eval_result" > "$run_dir/holdout-results.md" || return 1

    # Parse one view of the response so example headings, verdicts and scores
    # are ignored consistently. Blank lines preserve paragraph boundaries.
    local evidence
    evidence=$(printf '%s\n' "$eval_result" | _factory_filter_holdout_fences) || return 1

    # Extract score from evaluation
    local holdout_score
    holdout_score=$(printf '%s\n' "$evidence" | awk '
        {
            line = tolower($0)
            sub(/^[[:space:]*-]+/, "", line)
            if (match(line, /^score[*]*[[:space:]]*(:[[:space:]*]*|[[:space:]]+)/)) {
                value = substr(line, RSTART + RLENGTH)
                sub(/[[:space:]*]+$/, "", value)
                sub(/[[:space:]]+\(pass=1[.]0, partial=0[.]5, fail=0[.]0, averaged\)$/, "", value)
                found++
                score = value
            }
        }
        END {
            if (!found) exit 0
            if (found != 1 || score !~ /^[+-]?([0-9]+([.][0-9]*)?|[.][0-9]+)$/) exit 1
            print score
        }') || {
        log ERROR "Holdout evaluation contains an invalid explicit score"
        return 1
    }

    # Validate every declared verdict even when a numeric summary is present.
    # A summary alone cannot establish coverage of a multi-scenario holdout.
    local verdict_score
    verdict_score=$(printf '%s\n' "$evidence" | awk '
        {
            line = tolower($0)
            sub(/^[[:space:]*-]+/, "", line)
            if (line !~ /^verdict([*[:space:]]|:|$)/) next
            sub(/^verdict[*]*[[:space:]]*:[[:space:]*]*/, "", line)
            sub(/[[:space:]*]+$/, "", line)
            if (line == "pass") points += 1
            else if (line == "partial") points += 0.5
            else if (line != "fail") invalid = 1
            total++
        }
        END {
            if (invalid) exit 1
            if (total) printf "%.2f\n", points / total
        }') || {
        log ERROR "Holdout evaluation contains an invalid verdict"
        return 1
    }
    if [[ -z "$verdict_score" && "$holdout_count" -gt 1 ]]; then
        log ERROR "Multiple holdout scenarios require one verdict per scenario"
        return 1
    fi
    if ! _factory_validate_holdout_coverage "$holdout_file" "$evidence"; then
        log ERROR "Holdout scenario coverage is incomplete or ambiguous"
        return 1
    fi
    # Allow one percentage point for the evaluator/average rounding boundary.
    if [[ -n "$verdict_score" && -n "$holdout_score" ]] && ! awk -v score="$holdout_score" -v average="$verdict_score" '
        BEGIN { difference = score - average; if (difference < 0) difference = -difference; exit (difference > 0.010000001) }'; then
        log ERROR "Holdout summary score contradicts scenario verdicts"
        return 1
    fi
    if [[ -z "$holdout_score" ]]; then
        if [[ -z "$verdict_score" ]]; then
            log ERROR "Holdout evaluation contains no score or verdicts"
            return 1
        fi
        holdout_score="$verdict_score"
    fi

    if ! awk -v score="$holdout_score" 'BEGIN { exit !(score >= 0 && score <= 1) }'; then
        log ERROR "Holdout evaluation score is outside the 0 to 1 range"
        return 1
    fi

    log INFO "Holdout test score: $holdout_score"
    echo "$holdout_score"
}

_factory_saved_spec_matches() {
    local archive="$1" expected="$2"
    [[ -f "$archive" && -s "$archive" ]] &&
        cmp -s -- "$archive" <(printf '%s' "$expected")
}

factory_run() {
    local spec_path="$1"
    local holdout_ratio="${2:-$OCTOPUS_FACTORY_HOLDOUT_RATIO}"
    local max_retries="${3:-$OCTOPUS_FACTORY_MAX_RETRIES}"
    local ci_mode="${4:-false}"

    # Validate spec exists
    if [[ ! -f "$spec_path" ]]; then
        log ERROR "Spec file not found: $spec_path"
        echo "Usage: $(basename "$0") factory --spec <path-to-spec.md>"
        return 1
    fi

    # Allocate an exclusive directory so runs started together keep separate evidence.
    local run_id run_dir timestamp project_dir
    if ! project_dir=$(pwd -P) ||
       ! timestamp=$(date +%Y%m%d-%H%M%S) ||
       ! mkdir -p .octo/factory ||
       ! run_dir=$(mktemp -d ".octo/factory/factory-$timestamp.XXXXXXXX"); then
        log ERROR "Could not create Factory run directory under .octo/factory"
        return 1
    fi
    run_id="${run_dir##*/}"

    # Assess the saved copy so an edit to the original cannot invalidate admission.
    local archived_spec="$run_dir/spec.md"
    _factory_archive_spec "$spec_path" "$archived_spec" || return 1

    local maturity_result maturity_level maturity_sections maturity_json
    maturity_result=$(assess_spec_maturity "$archived_spec") || return 1
    maturity_level="${maturity_result%%|*}"
    local _mr_rest="${maturity_result#*|}"; maturity_sections="${_mr_rest%%|*}"
    local _mr_rest2="${maturity_result#*|}"; maturity_json="${_mr_rest2#*|}"

    if [[ "$maturity_level" == "Skeleton" ]]; then
        log ERROR "Spec maturity too low: $maturity_level ($maturity_sections/6 sections)"
        echo -e "${RED}  ✗ Maturity: $maturity_level ($maturity_sections/6 sections)${NC}"
        echo "  Factory requires at least Draft level. Use /octo:spec to develop the specification."
        return 1
    fi

    if [[ "$maturity_level" == "Draft" ]]; then
        log WARN "Spec maturity is Draft ($maturity_sections/6 sections) — results may be limited"
    fi

    echo ""
    echo -e "${MAGENTA}${_BOX_TOP}${NC}"
    echo -e "${MAGENTA}║  ${GREEN}DARK FACTORY${MAGENTA} — Spec-In, Software-Out Pipeline            ║${NC}"
    echo -e "${MAGENTA}║  Parse → Scenarios → Embrace → Holdout → Score → Report  ║${NC}"
    echo -e "${MAGENTA}${_BOX_BOT}${NC}"
    echo ""
    echo -e "${CYAN}  Run ID:    ${NC}$run_id"
    echo -e "${CYAN}  Spec:      ${NC}$spec_path"
    echo -e "${CYAN}  Maturity:  ${NC}$maturity_level ($maturity_sections/6 sections)"
    echo -e "${CYAN}  Holdout:   ${NC}${holdout_ratio} ($(echo "$holdout_ratio" | awk '{printf "%d", $1 * 100}')%)"
    echo -e "${CYAN}  Retries:   ${NC}$max_retries"
    echo ""

    # ── Phase 1: Parse spec ──────────────────────────────────────────────
    echo -e "${YELLOW}[1/7]${NC} Parsing factory spec..."
    local satisfaction_target
    if ! satisfaction_target=$(parse_factory_spec "$spec_path" "$run_dir" "$maturity_json" "$holdout_ratio" "$max_retries" --use-saved-spec); then
        log ERROR "Failed to parse factory spec"
        return 1
    fi
    if [[ -z "$satisfaction_target" ]]; then
        log ERROR "Failed to parse factory spec"
        return 1
    fi
    echo -e "${GREEN}  ✓${NC} Satisfaction target: $satisfaction_target"

    local spec_content
    # Keep trailing newlines in the snapshot used to validate retries.
    if [[ ! -f "$archived_spec" ]] || ! spec_content=$(cat -- "$archived_spec" && printf '.'); then
        log ERROR "Could not read the saved Factory specification in $run_dir"
        return 1
    fi
    spec_content=${spec_content%.}

    # Specification quality scoring can make the first provider request.
    if [[ "$ci_mode" != "true" ]] &&
        ! OCTOPUS_MODEL_READ_ONLY=true display_workflow_cost_estimate "factory" 8 6 4000; then
        log WARN "Factory cancelled at the cost approval prompt"
        return 1
    fi

    if ! _factory_saved_spec_matches "$archived_spec" "$spec_content"; then
        log ERROR "Factory has a missing or changed saved specification in $run_dir before scoring specification quality"
        return 1
    fi

    # ── Phase 1b: NQS Quality Score (E25) ────────────────────────────────
    echo -e "${YELLOW}[1b/7]${NC} Scoring spec quality (NQS)..."
    local nqs_result nqs_score nqs_verdict
    if ! nqs_result=$(score_nlspec_quality "$archived_spec" "$run_dir"); then
        log ERROR "Could not complete Factory specification quality scoring"
        return 1
    fi
    nqs_score="${nqs_result%%|*}"
    nqs_verdict="${nqs_result#*|}"

    if [[ "$nqs_verdict" == "FAIL" ]]; then
        echo -e "${RED}  ✗ NQS Score: ${nqs_score}/100 (minimum 85 required)${NC}"
        echo "  Spec quality too low for autonomous execution. Use /octo:spec to improve."
        log ERROR "NQS gate failed: $nqs_score/100"
        return 1
    elif [[ "$nqs_verdict" == "WARN" ]]; then
        echo -e "${YELLOW}  ⚠ NQS Score: ${nqs_score}/100 (proceeding with caution)${NC}"
    else
        echo -e "${GREEN}  ✓${NC} NQS Score: ${nqs_score}/100"
    fi

    if ! _factory_saved_spec_matches "$archived_spec" "$spec_content"; then
        log ERROR "Factory has a missing or changed saved specification in $run_dir before generating scenarios"
        return 1
    fi

    # ── Phase 2: Generate scenarios ──────────────────────────────────────
    echo ""
    echo -e "${YELLOW}[2/7]${NC} Generating test scenarios from spec..."
    local scenarios
    scenarios=$(generate_factory_scenarios "$archived_spec" "$run_dir")
    if [[ $? -ne 0 || -z "$scenarios" ]]; then
        log ERROR "Scenario generation failed"
        return 1
    fi
    local scenario_count
    scenario_count=$(printf '%s\n' "$scenarios" | grep -c '### Scenario') || scenario_count=0
    echo -e "${GREEN}  ✓${NC} Generated $scenario_count scenarios"

    # ── Phase 3: Split holdout ───────────────────────────────────────────
    echo ""
    echo -e "${YELLOW}[3/7]${NC} Splitting holdout scenarios (${holdout_ratio})..."
    split_holdout_scenarios "$run_dir/scenarios-all.md" "$run_dir" "$holdout_ratio" "$scenarios" || return $?
    local visible_count holdout_count
    visible_count=$(grep -c '### Scenario' "$run_dir/scenarios-visible.md" 2>/dev/null) || visible_count=0
    holdout_count=$(grep -c '### Scenario' "$run_dir/scenarios-holdout.md" 2>/dev/null) || holdout_count=0
    echo -e "${GREEN}  ✓${NC} Visible: $visible_count, Holdout: $holdout_count"

    if ! _factory_saved_spec_matches "$archived_spec" "$spec_content"; then
        log ERROR "Factory has a missing or changed saved specification in $run_dir before starting implementation"
        return 1
    fi

    # ── Phase 4: Embrace workflow ────────────────────────────────────────
    echo ""
    echo -e "${YELLOW}[4/7]${NC} Running embrace workflow (4-phase implementation)..."

    # Build augmented prompt with visible scenarios
    local visible_scenarios
    if [[ ! -f "$run_dir/scenarios-visible.md" ]] ||
       ! visible_scenarios=$(<"$run_dir/scenarios-visible.md") || [[ -z "$visible_scenarios" ]]; then
        log ERROR "Could not read visible Factory scenarios in $run_dir"
        return 1
    fi

    local visible_scenario_limit=8000
    if [[ ${#visible_scenarios} -gt "$visible_scenario_limit" ]]; then
        log ERROR "Visible Factory scenarios exceed the ${visible_scenario_limit}-character limit. Shorten the scenarios and rerun Factory."
        return 1
    fi

    local embrace_prompt="## Factory Mode: Implement from NLSpec

${spec_content}

## Test Scenarios to Satisfy

${visible_scenarios}

Implement the specification above. Ensure all visible test scenarios pass."

    # Set factory environment flags
    export OCTOPUS_FACTORY_MODE=true
    export AUTONOMY_MODE=autonomous
    export OCTOPUS_SKIP_PHASE_COST_PROMPT=true

    embrace_full_workflow "$embrace_prompt" || {
        local implementation_status=$?
        unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
        return "$implementation_status"
    }

    # ── Phase 5: Holdout tests ───────────────────────────────────────────
    echo ""
    echo -e "${YELLOW}[5/7]${NC} Running holdout tests (blind evaluation)..."
    local holdout_score
    holdout_score=$(run_holdout_tests "$run_dir") || {
        local holdout_status=$?
        unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
        return "$holdout_status"
    }
    echo -e "${GREEN}  ✓${NC} Holdout score: $holdout_score"

    # ── Phase 6: Satisfaction scoring ────────────────────────────────────
    echo ""
    echo -e "${YELLOW}[6/7]${NC} Scoring satisfaction..."
    local score_result
    score_result=$(score_satisfaction "$run_dir" "$satisfaction_target" "$holdout_score") || {
        local scoring_status=$?
        unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
        return "$scoring_status"
    }
    local composite verdict
    composite="${score_result%%|*}"
    verdict="${score_result#*|}"
    echo -e "${GREEN}  ✓${NC} Score: $composite -> $verdict"

    # ── Retry logic ──────────────────────────────────────────────────────
    local retry_count=0
    while [[ "$verdict" == "FAIL" && $retry_count -lt $max_retries ]]; do
        # Verify the archived input before retiring the previous attempt's evidence.
        if ! _factory_saved_spec_matches "$archived_spec" "$spec_content"; then
            log ERROR "Cannot retry Factory with a missing or changed saved specification in $run_dir"
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        fi

        retry_count=$((retry_count + 1))
        local holdout_path="$run_dir/holdout-results.md"
        local holdout_results
        if [[ ! -f "$holdout_path" ]] || ! holdout_results=$(<"$holdout_path") ||
           [[ "$holdout_results" != *[![:space:]]* ]]; then
            log ERROR "Cannot retry Factory without saved holdout results in $run_dir"
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        fi

        local remediation_prompt="## Factory Mode: Remediation Pass ($retry_count/$max_retries)

The initial implementation did not meet the satisfaction target ($satisfaction_target).
Current score: $composite

## Failing Holdout Scenarios
${holdout_results:0:4000}

## Original Spec
${spec_content}

Focus on fixing the failing scenarios. Do NOT restart from scratch — improve the existing implementation."

        # Keep the prior evaluation for inspection outside the current attempt's path.
        local prior_holdout="$run_dir/holdout-results-before-retry-$retry_count.md"
        if [[ -e "$prior_holdout" || -L "$prior_holdout" ]] || ! mv -- "$holdout_path" "$prior_holdout"; then
            log ERROR "Could not archive the previous holdout results in $run_dir"
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        fi

        # Retire the score only after archival succeeds and before remediation changes source.
        rm -f -- "$run_dir/satisfaction-scores.json" || {
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        }
        echo ""
        echo -e "${YELLOW}[RETRY $retry_count/$max_retries]${NC} Re-running phases 3-4 with remediation context..."

        export OCTOPUS_FACTORY_MODE=true
        export AUTONOMY_MODE=autonomous
        export OCTOPUS_SKIP_PHASE_COST_PROMPT=true

        # Keep the specification and holdout evidence out of lossy preflight.
        OCTOPUS_OVERSIZE_STRATEGY=fail embrace_full_workflow "$remediation_prompt" || {
            local implementation_status=$?
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return "$implementation_status"
        }

        # Re-evaluate
        holdout_score=$(run_holdout_tests "$run_dir") || {
            local holdout_status=$?
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return "$holdout_status"
        }
        score_result=$(score_satisfaction "$run_dir" "$satisfaction_target" "$holdout_score") || {
            local scoring_status=$?
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return "$scoring_status"
        }
        composite="${score_result%%|*}"
        verdict="${score_result#*|}"
        echo -e "${GREEN}  ✓${NC} Retry score: $composite -> $verdict"
    done

    # ── Phase 7: Generate report ─────────────────────────────────────────
    echo ""
    echo -e "${YELLOW}[7/7]${NC} Generating factory report..."
    # Provider dispatch is complete even if report publication fails.
    unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
    generate_factory_report "$run_dir" "$satisfaction_target" || {
        log ERROR "Failed to publish the Factory report and completion state in $run_dir"
        return 1
    }
    if [[ "${OCTOPUS_FACTORY_SHOW_EVIDENCE:-}" == true ]]; then
        local evidence
        if [[ ! -s "$run_dir/factory-report.md" || ! -s "$run_dir/satisfaction-scores.json" ]] ||
           ! evidence=$(cat -- "$run_dir/factory-report.md" "$run_dir/satisfaction-scores.json"); then
            log ERROR "Could not read the Factory report and scores for $run_dir"
            return 1
        fi
        printf '\n%s\n' "$evidence"
    fi
    echo -e "${GREEN}  ✓${NC} Report: $run_dir/factory-report.md"

    # ── Final summary ────────────────────────────────────────────────────
    echo ""
    local verdict_color="$RED"
    if [[ "$verdict" == "PASS" ]]; then verdict_color="$GREEN"
    elif [[ "$verdict" == "WARN" ]]; then verdict_color="$YELLOW"; fi

    echo -e "${MAGENTA}${_BOX_TOP}${NC}"
    echo -e "${MAGENTA}║  FACTORY COMPLETE                                         ║${NC}"
    echo -e "${MAGENTA}${_BOX_MID}${NC}"
    echo -e "${MAGENTA}║${NC}  Verdict:    ${verdict_color}${verdict}${NC} ($composite / $satisfaction_target target)"
    echo -e "${MAGENTA}║${NC}  Scenarios:  $scenario_count generated, $holdout_count holdout"
    echo -e "${MAGENTA}║${NC}  Retries:    $retry_count / $max_retries"
    echo -e "${MAGENTA}║${NC}  Report:     $run_dir/factory-report.md"
    echo -e "${MAGENTA}${_BOX_BOT}${NC}"
    echo ""
    printf 'FACTORY_RUN_DIR=%s/%s\n' "${project_dir%/}" "$run_dir"
}
