#!/usr/bin/env bash
# ═══════════════════════════════════════════════════════════════════════════════
# factory.sh — Dark Factory functions extracted from orchestrate.sh
# Functions: factory_run, split_holdout_scenarios, run_holdout_tests
# ═══════════════════════════════════════════════════════════════════════════════

# The generator, splitter and holdout scorer need the same scenario boundaries.
# A heading inside a Markdown fence belongs to its surrounding scenario body.
_factory_scenario_lines() {
    LC_ALL=C awk -v mode="$1" '
        function fence_marker(line, closing,    indentation, marker, tail) {
            sub(/\r$/, "", line)
            if (!match(line, /^ ? ? ?(```+|~~~+)/)) return ""
            indentation = RLENGTH
            marker = substr(line, 1, indentation)
            tail = substr(line, indentation + 1)
            sub(/^ +/, "", marker)
            if (closing) return (tail ~ /^[[:blank:]]*$/ ? marker : "")
            return (marker ~ /^~/ || !index(tail, "`") ? marker : "")
        }
        {
            example = 0
            if (fence != "") {
                if (index(fence_marker($0, 1), fence) == 1) fence = ""
                example = 1
            } else {
                fence = fence_marker($0, 0)
                example = (fence != "")
            }
            if (mode == "tag") {
                printf "%d\t%s\n", example, $0
            } else if (mode == "headings") {
                if (!example && $0 ~ /^### Scenario/) print
            } else {
                if (mode == "renumber" && !example && $0 ~ /^### Scenario[[:space:]]+[0-9]+([[:space:]:]|$)/)
                    sub(/^### Scenario[[:space:]]+[0-9]+/, "### Scenario " ++scenario_id)
                print
            }
        }
        END {
            if (mode == "close" && fence != "") print fence
        }'
}

_factory_publish_scenario_partitions() {
    local run_dir="$1" visible_content="$2" holdout_content="$3" visible_source="${4:-}"
    # Finish both writes before replacing either saved partition.
    if ! (
        trap '' XFSZ
        stage_dir=$(mktemp -d "$run_dir/.scenarios-split.XXXXXX") || exit 1
        # Bash 3.2 may unwind locals before running the EXIT trap.
        # shellcheck disable=SC2064
        trap "rm -rf -- $(builtin printf '%q' "$stage_dir")" EXIT
        if [[ -n "$visible_source" ]]; then
            cp -- "$visible_source" "$stage_dir/scenarios-visible.md" || exit 1
        else
            printf '%s\n' "$visible_content" > "$stage_dir/scenarios-visible.md" || exit 1
        fi
        printf '%s\n' "$holdout_content" > "$stage_dir/scenarios-holdout.md" || exit 1
        python3 -I -c '
import os
import sys

stage, destination = sys.argv[1:]
partitions = ("scenarios-visible.md", "scenarios-holdout.md")
for name in partitions:
    target = os.path.join(destination, name)
    # A directory cannot be replaced by a file. Check both paths before
    # replacing either partition, while still allowing replacement of symlinks.
    if not os.path.islink(target) and os.path.isdir(target):
        sys.exit(f"Scenario partition destination is a directory: {target}")
for name in partitions:
    os.replace(os.path.join(stage, name), os.path.join(destination, name))
' "$stage_dir" "$run_dir"
    ); then
        log ERROR "Could not save Factory scenario partitions in $run_dir"
        return 1
    fi
}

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
    local scenario_heading='^### Scenario[[:space:]]+[0-9]+([[:blank:]]*:[[:space:]]*|[[:space:]]+|$)'
    local scenario_candidate='^[[:blank:]]{0,3}###?[[:blank:]]+Scenario([[:blank:]:]|$)'

    local tagged_lines tagged_line line
    tagged_lines=$(_factory_scenario_lines tag <<< "$all_scenarios") || return 1
    while IFS= read -r tagged_line; do
        line=${tagged_line#*$'\t'}
        if [[ "$tagged_line" == 0$'\t'* && "$line" =~ $scenario_candidate && "$line" != "### Scenario"* ]]; then
            log ERROR "Factory scenario headings must use ### Scenario N: title"
            return 1
        elif [[ "$tagged_line" == 0$'\t'* && "$line" == "### Scenario"* ]]; then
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
    done <<< "$tagged_lines"
    # Capture last block
    if [[ -n "$current_block" ]]; then
        scenario_blocks+=("$current_block")
    fi

    local total=${#scenario_blocks[@]}
    if [[ $total -lt 2 ]]; then
        log ERROR "Factory requires at least two structured scenarios for visible and holdout evidence"
        # Preserve the original scenario file byte for byte in the diagnostic copy.
        _factory_publish_scenario_partitions "$run_dir" '' '# No structured scenarios to holdout' "$scenarios_file"
        return 1
    fi

    # Reject repeated cases before a visible copy can invalidate a blind check.
    local -a scenario_keys=()
    local scenario_pos=0 earlier key title body
    local scaffold='^[[:space:]]*</?external-cli-output([[:space:]][^>]*)?>[[:space:]]*$|^## Additional Scenarios \(Cross-Provider\)$'
    local scenario_block
    for scenario_block in "${scenario_blocks[@]}"; do
        # Normalize provider line endings only in the duplicate-check key.
        key=${scenario_block//$'\r\n'/$'\n'}
        key=${key%$'\r'}
        if ! key=$(grep -Ev "$scaffold" <<< "$key") ||
           ! grep -Eq '^[[:space:]]*[^#[:space:]]' <<< "$key"; then
            log ERROR "Factory scenario has no body content; split is incomplete"
            return 1
        fi
        # Ignore provider numbering and blank lines before the first body line.
        title=${key%%$'\n'*}
        [[ "$title" =~ $scenario_heading ]] || return 1
        title=${title#"${BASH_REMATCH[0]}"}
        title=${title%"${title##*[![:space:]]}"}
        body=${key#*$'\n'}
        while [[ "$body" == *$'\n'* && "${body%%$'\n'*}" != *[![:blank:]]* ]]; do
            body=${body#*$'\n'}
        done
        body=${body%"${body##*[![:space:]]}"}
        key="$title"$'\n'"$body"
        for (( earlier=0; earlier<scenario_pos; earlier++ )); do
            if [ "$key" = "${scenario_keys[earlier]}" ]; then
                log ERROR "Factory scenario repeats an earlier case; review $scenarios_file and generate distinct cases"
                return 1
            fi
        done
        scenario_keys[scenario_pos]=$key
        scenario_pos=$((scenario_pos + 1))
    done

    # Round the requested ratio while keeping at least one scenario in each partition.
    local holdout_count
    if ! holdout_count=$(awk -v total="$total" -v ratio="$holdout_ratio" 'BEGIN { printf "%d", total * ratio + 0.5 }') ||
       [[ ! "$holdout_count" =~ ^(0|[1-9][0-9]*)$ || ${#holdout_count} -gt ${#total} ]]; then
        log ERROR "Could not calculate the Factory holdout count"
        return 1
    fi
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

    _factory_publish_scenario_partitions "$run_dir" "$visible_content" "$holdout_content" || return 1

    # The optional output variable names receive the exact bytes written above.
    if [[ -n "${5:-}" && -n "${6:-}" ]]; then
        printf -v "$5" '%s\n' "$visible_content"
        printf -v "$6" '%s\n' "$holdout_content"
    fi
    # The optional count output follows the order total, visible, holdout.
    if [[ -n "${7:-}" ]]; then
        printf -v "$7" '%s %s %s' "$total" "$visible_count" "$holdout_count"
    fi
    log INFO "Split complete: $run_dir/scenarios-visible.md ($visible_count), $run_dir/scenarios-holdout.md ($holdout_count)"
}

# Require one verdict per held-out scenario before deriving a score.
_factory_validate_verdict_coverage() {
    local scenario_newlines="${1//[!$'\n']/}"
    local scenario_lines=$((${#scenario_newlines} + 1))
    # One stream keeps both inputs on stdin without reopening a shell FD.
    printf '%s\n' "$1" "$2" | awk -v scenario_lines="$scenario_lines" '
            NR <= scenario_lines {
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
                if (line ~ /^### scenario/) {
                    if (line !~ /^### scenario[[:space:]]+[0-9]+([[:space:]:]|$)/) invalid = 1
                    current = line
                    sub(/^### scenario[[:space:]]+/, "", current)
                    sub(/[^0-9].*$/, "", current)
                }
                sub(/^[[:space:]*-]+/, "", line)
                if (line !~ /^verdict([*[:space:]]|:|$)/) next
                id = current
                if (id == "" && expected_count == 1) id = sole_id
                if (!(id in expected) || seen[id]++) invalid = 1
                observed++
            }
            END {
                if (!expected_count || invalid || observed != expected_count) exit 1
                for (id in expected) if (seen[id] != 1) exit 1
            }'
}

run_holdout_tests() {
    local run_dir="$1"
    local holdout_file="$run_dir/scenarios-holdout.md"
    local expected_spec="${3-}"
    local expected_session="${5-}"
    local expected_scorecard="${6-}"

    if [[ ! -f "$holdout_file" ]]; then
        log ERROR "No holdout file found; evaluation is incomplete"
        return 1
    fi

    local holdout_content
    if [[ $# -ge 2 ]]; then
        holdout_content="$2"
        if ! cmp -s -- "$holdout_file" <(printf '%s' "$holdout_content"); then
            log ERROR "Factory holdout scenarios changed before evaluation: $holdout_file"
            return 1
        fi
    elif holdout_content=$(cat -- "$holdout_file" && printf '.'); then
        # Preserve trailing newlines for the later byte-for-byte check.
        holdout_content=${holdout_content%.}
    else
        log ERROR "Could not read the saved Factory holdout scenarios: $holdout_file"
        return 1
    fi

    # Check the structure. Scenario bodies may quote the empty-set diagnostic.
    local holdout_headings holdout_count
    if ! holdout_headings=$(_factory_scenario_lines headings <<< "$holdout_content") ||
       [[ -z "$holdout_headings" ]]; then
        log ERROR "Holdout set has no scenarios to evaluate"
        return 1
    fi
    local heading_newlines="${holdout_headings//[!$'\n']/}"
    holdout_count=$((${#heading_newlines} + 1))

    if ! grep -Ev '^[[:space:]]*</?external-cli-output([[:space:]][^>]*)?>[[:space:]]*$' <<< "$holdout_content" | grep -Ec '^[[:space:]]*[^#[:space:]]' >/dev/null; then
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
    # Both the holdout prompt and the evaluator reply must be complete.
    local quality_file="$run_dir/nqs-scores.json"
    if [[ $# -ge 6 ]] && ! _factory_quality_scorecard_matches "$quality_file" "$expected_scorecard"; then
        log ERROR "Cannot run Factory holdout tests without the original specification quality scorecard: $quality_file"
        return 1
    fi
    local eval_result="" evaluator
    local -a factory_agents
    # Standalone holdout callers can source factory.sh without the orchestrator.
    if ! declare -F _factory_routes >/dev/null; then
        source "$(dirname "${BASH_SOURCE[0]}")/factory-spec.sh" || return 1
    fi
    _factory_routes holdout qa-reviewer agy codex claude || return 1
    for evaluator in "${factory_agents[@]}"; do
        eval_result=$(_factory_dispatch "$evaluator" "$holdout_prompt" "${TIMEOUT:-300}" qa-reviewer) || {
            [[ $? != 74 ]] || return 1
            eval_result=""
        }
        if [[ ! -f "$holdout_file" ]] || ! cmp -s -- "$holdout_file" <(printf '%s' "$holdout_content"); then
            log ERROR "Factory holdout scenarios changed during evaluation: $holdout_file"
            return 1
        fi
        if [[ $# -ge 3 ]] && ! _factory_saved_spec_matches "$run_dir/spec.md" "$expected_spec"; then
            log ERROR "Cannot continue holdout evaluation without the saved Factory specification matching the original snapshot: $run_dir/spec.md"
            return 1
        fi
        if [[ $# -ge 5 ]] && ! _factory_initialized_session_matches "$run_dir/session.json" "$expected_session"; then
            log ERROR "Factory initialized session changed during holdout evaluation: $run_dir/session.json"
            return 1
        fi
        if [[ $# -ge 6 ]] && ! _factory_quality_scorecard_matches "$quality_file" "$expected_scorecard"; then
            log ERROR "Cannot continue Factory holdout evaluation without the original specification quality scorecard: $quality_file"
            return 1
        fi
        if [[ "$eval_result" == *[![:space:]]* ]]; then
            break
        fi
        eval_result=""
    done
    if [[ -z "$eval_result" ]]; then
        log ERROR "Holdout evaluation failed from all providers"
        return 1
    fi

    local holdout_score
    if ! holdout_score=$(_factory_score_holdout_evaluation "$eval_result" "$holdout_headings" "$holdout_count"); then
        # Keep the rejected reply for diagnosis without overwriting accepted evidence.
        if ! _factory_publish_holdout_reply "$run_dir/holdout-rejected.md" "$eval_result"; then
            log ERROR "Could not save the rejected Factory holdout evaluation in $run_dir"
        fi
        return 1
    fi
    if ! _factory_publish_holdout_reply "$run_dir/holdout-results.md" "$eval_result"; then
        log ERROR "Could not save Factory holdout results in $run_dir"
        return 1
    fi
    log INFO "Holdout test score: $holdout_score"
    printf '%s\n' "$holdout_score" || return 1
    if [[ "${4:-}" == --include-reply ]]; then
        printf '%s\n' "$eval_result"
    fi
}

_factory_publish_holdout_reply() (
    local destination="$1" reply="$2" temporary
    trap '' XFSZ
    temporary=$(mktemp "${destination%/*}/.${destination##*/}.tmp.XXXXXX") || exit 1
    # Bash 3.2 can drop function locals before running the EXIT trap.
    # shellcheck disable=SC2064
    trap "rm -f -- $(builtin printf '%q' "$temporary")" EXIT
    printf '%s\n' "$reply" > "$temporary" || exit 1
    if [[ "${3:-}" == --exclusive ]]; then
        python3 -I -c 'import os, sys; os.link(sys.argv[1], sys.argv[2], follow_symlinks=False)' \
            "$temporary" "$destination"
    elif [[ "${destination##*/}" == holdout-results.md ]]; then
        python3 -I -c '
import fcntl
import os
import sys

source, destination = sys.argv[1:]
try:
    directory = os.open(os.path.dirname(destination), os.O_RDONLY | os.O_DIRECTORY)
    try:
        # Share the scorecard publisher lock. A scored holdout is retired by
        # the retry path before another evaluation can replace it.
        fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
        try:
            os.lstat(".holdout-retirement", dir_fd=directory)
        except FileNotFoundError:
            pass
        else:
            sys.exit("Cannot publish holdout results with unfinished Factory evidence retirement; inspect the run and its numbered archives")
        try:
            os.stat("satisfaction-scores.json", dir_fd=directory, follow_symlinks=False)
        except FileNotFoundError:
            os.replace(os.path.basename(source), os.path.basename(destination),
                       src_dir_fd=directory, dst_dir_fd=directory)
        else:
            sys.exit("Cannot replace Factory holdout results while their scorecard exists")
    finally:
        os.close(directory)
except OSError as error:
    sys.exit(f"Could not publish Factory holdout results: {error}")
' "$temporary" "$destination"
    else
        python3 -I -c 'import os, sys; os.replace(sys.argv[1], sys.argv[2])' "$temporary" "$destination"
    fi
)

_factory_score_holdout_evaluation() {
    local eval_result="$1" holdout_headings="$2" holdout_count="$3"
    local holdout_score
    holdout_score=$(printf '%s\n' "$eval_result" | awk '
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
    if [[ -n "$holdout_score" ]] && ! awk -v score="$holdout_score" 'BEGIN { exit !(score >= 0 && score <= 1) }'; then
        log ERROR "Holdout evaluation score is outside the 0 to 1 range"
        return 1
    fi

    # Validate every declared verdict even when a numeric summary is present.
    # A summary alone cannot establish coverage of a multi-scenario holdout.
    local verdict_score
    verdict_score=$(printf '%s\n' "$eval_result" | awk '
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
            if (total) printf "%.15g\n", points / total
        }') || {
        log ERROR "Holdout evaluation contains an invalid verdict"
        return 1
    }
    # The verdicts determine the score. Allow one percentage point of
    # rounding in the evaluator's summary when checking it for consistency.
    if [[ -n "$verdict_score" ]]; then
        if ! _factory_validate_verdict_coverage "$holdout_headings" "$eval_result"; then
            log ERROR "Holdout verdict coverage is incomplete or ambiguous"
            return 1
        fi
        if [[ -n "$holdout_score" ]] && ! awk -v score="$holdout_score" -v average="$verdict_score" '
            BEGIN { difference = score - average; if (difference < 0) difference = -difference; exit (difference > 0.010000001) }'; then
            log ERROR "Holdout summary score contradicts scenario verdicts"
            return 1
        fi
        holdout_score="$verdict_score"
    elif [[ "$holdout_count" -gt 1 ]]; then
        log ERROR "Multiple holdout scenarios require one verdict per scenario"
        return 1
    fi
    if [[ -z "$holdout_score" ]]; then
        log ERROR "Holdout evaluation contains no score or verdicts"
        return 1
    fi

    printf '%s\n' "$holdout_score"
}

_factory_saved_spec_matches() {
    local archive="$1" expected="$2"
    [[ -f "$archive" && -s "$archive" ]] &&
        cmp -s -- "$archive" <(printf '%s' "$expected")
}

_factory_initialized_session_matches() {
    local session_file="$1" expected="$2"
    [[ -f "$session_file" ]] && cmp -s -- "$session_file" <(printf '%s\n' "$expected")
}

_factory_holdout_reply_matches() {
    local reply_path="$1" expected_reply="$2"
    python3 -I -c '
import os
import stat
import sys

try:
    expected = sys.stdin.buffer.read()
    descriptor = os.open(sys.argv[1], os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    with os.fdopen(descriptor, "rb") as reply:
        matches = (stat.S_ISREG(os.fstat(reply.fileno()).st_mode)
                   and reply.read(len(expected) + 1) == expected)
except OSError:
    sys.exit(1)
sys.exit(0 if matches else 1)
' "$reply_path" < <(printf '%s\n' "$expected_reply")
}

_factory_retire_holdout_evidence() {
    local run_dir="$1" retry="$2" expected_reply="$3" expected_scorecard="$4"
    python3 -I -c '
import fcntl
import os
import stat
import sys

run_dir, retry = sys.argv[1:]
expected_reply, expected_scorecard = sys.stdin.buffer.read().split(b"\0", 1)
holdout = "holdout-results.md"
scorecard = "satisfaction-scores.json"
retirement = ".holdout-retirement"

def matches(directory, name, expected):
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW, dir_fd=directory)
        with os.fdopen(fd, "rb") as artifact:
            return (stat.S_ISREG(os.fstat(artifact.fileno()).st_mode)
                    and artifact.read(len(expected) + 1) == expected)
    except OSError:
        return False

try:
    directory = os.open(run_dir, os.O_RDONLY | os.O_DIRECTORY)
    try:
        fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if not matches(directory, holdout, expected_reply):
            sys.exit(f"Cannot retry Factory with changed holdout results in {run_dir}")
        if not matches(directory, scorecard, expected_scorecard):
            sys.exit(f"Cannot retry Factory with a missing or changed satisfaction scorecard in {run_dir}")
        # The lock disappears on process exit. Keep a marker until both files
        # have been retired or the previous pair is confirmed intact.
        os.close(os.open(retirement, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=directory))
        try:
            # Keep the weighted score with the archived holdout even if retirement fails.
            archived_scorecard = f"satisfaction-scores-before-retry-{retry}.json"
            os.link(scorecard, archived_scorecard, src_dir_fd=directory, dst_dir_fd=directory,
                    follow_symlinks=False)
            # A failed score removal must keep the evidence that supports it.
            os.unlink(scorecard, dir_fd=directory)
            try:
                os.unlink(holdout, dir_fd=directory)
            except OSError:
                if matches(directory, holdout, expected_reply):
                    try:
                        os.link(archived_scorecard, scorecard, src_dir_fd=directory,
                                dst_dir_fd=directory, follow_symlinks=False)
                    except OSError as error:
                        print(f"Could not restore Factory scorecard; retained {archived_scorecard}: {error}",
                              file=sys.stderr)
                raise
        except OSError:
            if matches(directory, holdout, expected_reply) and matches(directory, scorecard, expected_scorecard):
                os.unlink(retirement, dir_fd=directory)
            raise
        os.unlink(retirement, dir_fd=directory)
    finally:
        os.close(directory)
except OSError as error:
    sys.exit(f"Could not retire Factory holdout evidence in {run_dir}: {error}")
' "$run_dir" "$retry" < <(printf '%s\n\0%s\n' "$expected_reply" "$expected_scorecard")
}

_factory_quality_scorecard_matches() {
    local scorecard_path="$1" expected_scorecard="$2"
    [[ -n "$expected_scorecard" && -f "$scorecard_path" ]] &&
        cmp -s -- "$scorecard_path" <(printf '%s\n' "$expected_scorecard")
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
    # Preserve newlines in the physical path for the completion marker.
    if ! project_dir=$(pwd -P && printf '.') ||
       ! timestamp=$(date +%Y%m%d-%H%M%S) ||
       ! mkdir -p .octo/factory ||
       ! run_dir=$(mktemp -d ".octo/factory/factory-$timestamp.XXXXXXXX"); then
        log ERROR "Could not create Factory run directory under .octo/factory"
        return 1
    fi
    project_dir=${project_dir%$'\n.'}
    run_id="${run_dir##*/}"

    # Assess the saved copy so an edit to the original cannot invalidate admission.
    local archived_spec="$run_dir/spec.md"
    _factory_archive_spec "$spec_path" "$archived_spec" || return 1

    local spec_content
    # Keep trailing newlines in the snapshot used to validate later phases.
    if [[ ! -f "$archived_spec" ]] || ! spec_content=$(cat -- "$archived_spec" && printf '.'); then
        log ERROR "Could not read the saved Factory specification in $run_dir"
        return 1
    fi
    spec_content=${spec_content%.}

    local maturity_result maturity_level maturity_sections maturity_json
    maturity_result=$(assess_spec_maturity "$archived_spec") || return 1
    if ! _factory_saved_spec_matches "$archived_spec" "$spec_content"; then
        log ERROR "Factory has a missing or changed saved specification in $run_dir after assessing maturity"
        return 1
    fi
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
    local satisfaction_target started_at parsed_session initial_session
    if ! started_at=$(date -u +%Y-%m-%dT%H:%M:%SZ) || [[ -z "$started_at" ]]; then
        log ERROR "Could not determine the Factory session start time"
        return 1
    fi
    if ! parsed_session=$(parse_factory_spec "$spec_path" "$run_dir" "$maturity_json" \
        "$holdout_ratio" "$max_retries" --use-saved-spec "$started_at" --include-session); then
        log ERROR "Failed to parse factory spec"
        return 1
    fi
    satisfaction_target=${parsed_session%%$'\n'*}
    initial_session=${parsed_session#*$'\n'}
    if [[ -z "$satisfaction_target" || "$parsed_session" != *$'\n'* || -z "$initial_session" ]]; then
        log ERROR "Failed to parse factory spec"
        return 1
    fi
    if ! _factory_saved_spec_matches "$archived_spec" "$spec_content"; then
        log ERROR "Factory has a missing or changed saved specification in $run_dir after saving metadata"
        return 1
    fi
    echo -e "${GREEN}  ✓${NC} Satisfaction target: $satisfaction_target"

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
    local nqs_result nqs_summary nqs_score nqs_verdict quality_snapshot
    if ! nqs_result=$(score_nlspec_quality "$archived_spec" "$run_dir" "$spec_content" --include-scorecard); then
        log ERROR "Could not complete Factory specification quality scoring"
        return 1
    fi
    nqs_summary="${nqs_result%%$'\n'*}"
    quality_snapshot="${nqs_result#*$'\n'}"
    nqs_score="${nqs_summary%%|*}"
    nqs_verdict="${nqs_summary#*|}"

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
    scenarios=$(generate_factory_scenarios "$archived_spec" "$run_dir" "$spec_content")
    if [[ $? -ne 0 || -z "$scenarios" ]]; then
        log ERROR "Scenario generation failed"
        return 1
    fi

    # ── Phase 3: Split holdout ───────────────────────────────────────────
    echo ""
    echo -e "${YELLOW}[3/7]${NC} Splitting holdout scenarios (${holdout_ratio})..."
    local visible_snapshot holdout_snapshot split_counts
    split_holdout_scenarios "$run_dir/scenarios-all.md" "$run_dir" "$holdout_ratio" "$scenarios" \
        visible_snapshot holdout_snapshot split_counts || return $?
    local scenario_count visible_count holdout_count
    IFS=' ' read -r scenario_count visible_count holdout_count <<< "$split_counts"
    echo -e "${GREEN}  ✓${NC} Generated $scenario_count scenarios"
    echo -e "${GREEN}  ✓${NC} Visible: $visible_count, Holdout: $holdout_count"

    if ! _factory_saved_spec_matches "$archived_spec" "$spec_content"; then
        log ERROR "Factory has a missing or changed saved specification in $run_dir before starting implementation"
        return 1
    fi

    # ── Phase 4: Embrace workflow ────────────────────────────────────────
    echo ""
    echo -e "${YELLOW}[4/7]${NC} Running embrace workflow (4-phase implementation)..."

    local visible_path="$run_dir/scenarios-visible.md"
    local holdout_scenarios_path="$run_dir/scenarios-holdout.md"
    if [[ ! -f "$visible_path" ]] ||
       ! cmp -s -- "$visible_path" <(printf '%s' "$visible_snapshot"); then
        log ERROR "Saved visible Factory scenarios are missing or changed: $visible_path"
        return 1
    fi
    if [[ ! -f "$holdout_scenarios_path" ]] ||
       ! cmp -s -- "$holdout_scenarios_path" <(printf '%s' "$holdout_snapshot"); then
        log ERROR "Saved Factory holdout scenarios are missing or changed: $holdout_scenarios_path"
        return 1
    fi
    local quality_file="$run_dir/nqs-scores.json"
    if [[ "$nqs_result" != *$'\n'* ]] || ! _factory_quality_scorecard_matches "$quality_file" "$quality_snapshot"; then
        log ERROR "Cannot start Factory implementation without the original specification quality scorecard: $quality_file"
        return 1
    fi
    # Keep the same prompt formatting and limit as the previous file read.
    local visible_scenarios
    visible_scenarios=$(printf '%s' "$visible_snapshot")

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

    local session_file="$run_dir/session.json"
    if ! _factory_initialized_session_matches "$session_file" "$initial_session"; then
        log ERROR "Cannot start Factory implementation without the original initialized session: $session_file"
        return 1
    fi

    # Export dispatch settings for this run without changing the caller.
    local -x OCTOPUS_FACTORY_MODE=true AUTONOMY_MODE=autonomous OCTOPUS_SKIP_PHASE_COST_PROMPT=true

    # Embrace unsets its phase-cost flag from a nested cleanup function.
    # Give that call its own binding so cleanup cannot remove this run's local.
    OCTOPUS_SKIP_PHASE_COST_PROMPT=true embrace_full_workflow "$embrace_prompt" || {
        local implementation_status=$?
        unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
        return "$implementation_status"
    }
    if ! _factory_saved_spec_matches "$archived_spec" "$spec_content"; then
        log ERROR "Factory has a missing or changed saved specification in $run_dir before running holdout tests"
        unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
        return 1
    fi

    if ! _factory_initialized_session_matches "$session_file" "$initial_session"; then
        log ERROR "Cannot run Factory holdout tests without the original initialized session: $session_file"
        unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
        return 1
    fi

    if [[ ! -f "$visible_path" ]] || ! cmp -s -- "$visible_path" <(printf '%s' "$visible_snapshot"); then
        log ERROR "Cannot run Factory holdout tests without the original visible scenarios: $visible_path"
        unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
        return 1
    fi

    # ── Phase 5: Holdout tests ───────────────────────────────────────────
    echo ""
    echo -e "${YELLOW}[5/7]${NC} Running holdout tests (blind evaluation)..."
    local holdout_evaluation holdout_score
    holdout_evaluation=$(run_holdout_tests "$run_dir" "$holdout_snapshot" "$spec_content" --include-reply "$initial_session" "$quality_snapshot") || {
        local holdout_status=$?
        unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
        return "$holdout_status"
    }
    holdout_score="${holdout_evaluation%%$'\n'*}"
    echo -e "${GREEN}  ✓${NC} Holdout score: $holdout_score"

    # ── Phase 6: Satisfaction scoring ────────────────────────────────────
    echo ""
    echo -e "${YELLOW}[6/7]${NC} Scoring satisfaction..."
    local score_result
    score_result=$(score_satisfaction --include-scorecard "$run_dir" "$satisfaction_target" \
        "$holdout_score" "$spec_content" "$initial_session" "$quality_snapshot" \
        "${holdout_evaluation#*$'\n'}") || {
        local scoring_status=$?
        unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
        return "$scoring_status"
    }
    local score_summary composite verdict
    score_summary="${score_result%%$'\n'*}"
    composite="${score_summary%%|*}"
    verdict="${score_summary#*|}"
    echo -e "${GREEN}  ✓${NC} Score: $composite -> $verdict"

    # ── Retry logic ──────────────────────────────────────────────────────
    local retry_count=0
    # The session parser accepts decimal integers, including leading zeros.
    while [[ "$verdict" == "FAIL" ]] && (( retry_count < 10#$max_retries )); do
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

        # The prompt and archive must come from the reply that produced the score.
        local evaluated_reply="${holdout_evaluation#*$'\n'}"
        if ! _factory_holdout_reply_matches "$holdout_path" "$evaluated_reply"; then
            log ERROR "Cannot retry Factory with changed holdout results in $run_dir"
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        fi

        local remediation_prompt="## Factory Mode: Remediation Pass ($retry_count/$max_retries)

The initial implementation did not meet the satisfaction target ($satisfaction_target).
Current score: $composite

## Failing Holdout Scenarios
${evaluated_reply:0:4000}

## Original Spec
${spec_content}

Focus on fixing the failing scenarios. Do NOT restart from scratch — improve the existing implementation."

        # Archive the evaluated bytes independently of the current result file.
        local prior_holdout="$run_dir/holdout-results-before-retry-$retry_count.md"
        if ! _factory_publish_holdout_reply "$prior_holdout" "$evaluated_reply" --exclusive; then
            log ERROR "Could not archive the previous holdout results in $run_dir"
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        fi
        if [[ ! -f "$visible_path" ]] || ! cmp -s -- "$visible_path" <(printf '%s' "$visible_snapshot"); then
            log ERROR "Cannot retry Factory with missing or changed saved visible scenarios: $visible_path"
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        fi
        if [[ ! -f "$holdout_scenarios_path" ]] ||
           ! cmp -s -- "$holdout_scenarios_path" <(printf '%s' "$holdout_snapshot"); then
            log ERROR "Cannot retry Factory with missing or changed saved holdout scenarios: $holdout_scenarios_path"
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        fi
        if ! _factory_saved_spec_matches "$archived_spec" "$spec_content"; then
            log ERROR "Cannot retry Factory with a missing or changed saved specification in $run_dir"
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        fi
        if ! _factory_quality_scorecard_matches "$quality_file" "$quality_snapshot"; then
            log ERROR "Cannot retry Factory without the original specification quality scorecard: $quality_file"
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        fi
        if ! _factory_initialized_session_matches "$session_file" "$initial_session"; then
            log ERROR "Cannot retry Factory without the original initialized session: $session_file"
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        fi
        if ! _factory_retire_holdout_evidence "$run_dir" "$retry_count" "$evaluated_reply" "${score_result#*$'\n'}"; then
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        fi
        echo ""
        echo -e "${YELLOW}[RETRY $retry_count/$max_retries]${NC} Re-running phases 3-4 with remediation context..."

        export OCTOPUS_FACTORY_MODE=true
        export AUTONOMY_MODE=autonomous
        export OCTOPUS_SKIP_PHASE_COST_PROMPT=true

        # Keep the specification and holdout evidence out of lossy preflight.
        OCTOPUS_SKIP_PHASE_COST_PROMPT=true OCTOPUS_OVERSIZE_STRATEGY=fail \
            embrace_full_workflow "$remediation_prompt" || {
            local implementation_status=$?
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return "$implementation_status"
        }
        if ! _factory_saved_spec_matches "$archived_spec" "$spec_content"; then
            log ERROR "Factory has a missing or changed saved specification in $run_dir before running retry holdout tests"
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        fi

        if ! _factory_initialized_session_matches "$session_file" "$initial_session"; then
            log ERROR "Cannot run Factory holdout tests without the original initialized session: $session_file"
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        fi

        if [[ ! -f "$visible_path" ]] || ! cmp -s -- "$visible_path" <(printf '%s' "$visible_snapshot"); then
            log ERROR "Cannot run Factory holdout tests without the original visible scenarios: $visible_path"
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return 1
        fi

        # Re-evaluate
        holdout_evaluation=$(run_holdout_tests "$run_dir" "$holdout_snapshot" "$spec_content" --include-reply "$initial_session" "$quality_snapshot") || {
            local holdout_status=$?
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return "$holdout_status"
        }
        holdout_score="${holdout_evaluation%%$'\n'*}"
        score_result=$(score_satisfaction --include-scorecard "$run_dir" "$satisfaction_target" \
            "$holdout_score" "$spec_content" "$initial_session" "$quality_snapshot" \
            "${holdout_evaluation#*$'\n'}") || {
            local scoring_status=$?
            unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
            return "$scoring_status"
        }
        score_summary="${score_result%%$'\n'*}"
        composite="${score_summary%%|*}"
        verdict="${score_summary#*|}"
        echo -e "${GREEN}  ✓${NC} Retry score: $composite -> $verdict"
    done

    # ── Phase 7: Generate report ─────────────────────────────────────────
    echo ""
    echo -e "${YELLOW}[7/7]${NC} Generating factory report..."
    # Provider dispatch is complete even if report publication fails.
    unset OCTOPUS_FACTORY_MODE OCTOPUS_SKIP_PHASE_COST_PROMPT
    generate_factory_report "$run_dir" "$satisfaction_target" "$composite" "$verdict" \
        "$holdout_score" "$spec_content" "$holdout_snapshot" "$visible_snapshot" "$scenarios" \
        "$holdout_ratio" "$max_retries" "${holdout_evaluation#*$'\n'}" "${score_result#*$'\n'}" \
        "$spec_path" "$started_at" "$maturity_json" "$quality_snapshot" "$initial_session" || {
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
