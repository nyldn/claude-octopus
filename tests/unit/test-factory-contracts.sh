#!/usr/bin/env bash
# Factory command generation, cost approval, and metadata.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

factory_command_generation_cases() {
    # Regression coverage for Factory/Cursor command generation and portable roots.



    test_suite "Factory command generation"

    GENERATOR="$PROJECT_ROOT/scripts/build-factory-skills.sh"

    test_case "check-mode temporary output is cleaned on exit and termination"
    if grep -Eq "trap 'rm -rf \"\\\$CHECK_ROOT\"' EXIT INT TERM" "$GENERATOR"; then
        test_pass
    else
        test_fail "Factory check root is not trapped for EXIT, INT, and TERM"
    fi

    test_case "commands without descriptions reach the explicit skip path"
    fixture="$TEST_TMP_DIR/factory-fixture"
    mkdir -p "$fixture/scripts" "$fixture/commands" "$fixture/.claude/agents" \
        "$fixture/.claude/skills/skill-doctor" "$fixture/.cursor-plugin/commands"
    cp "$GENERATOR" "$fixture/scripts/build-factory-skills.sh"
    cat > "$fixture/scripts/build-codex-skills.sh" <<'STUB'
#!/usr/bin/env bash
exit 0
STUB
    chmod +x "$fixture/scripts/build-codex-skills.sh"
    cat > "$fixture/commands/valid.md" <<'COMMAND'
---
description: "[advanced] A valid command"
argument-hint: "[--format json]"
---

# Valid
COMMAND
    cat > "$fixture/commands/missing.md" <<'COMMAND'
---
allowed-tools: Bash
---

# Missing description
COMMAND
    cat > "$fixture/commands/escaped.md" <<'COMMAND'
---
description: "Path C:\\temp\\octo; line\nnext; tab\tstop; snowman \u2603"
argument-hint: "quote: \"yes\"; slash: \\"
---

# Escaped metadata
COMMAND
    cat > "$fixture/.claude/skills/skill-doctor/SKILL.md" <<'SKILL'
---
name: skill-doctor
description: Fixture Doctor
---

# Doctor
SKILL
    cat > "$fixture/.claude/agents/reviewer.md" <<'AGENT'
---
description: "Review fixture changes"
model: inherit
---

# Reviewer
AGENT
    if output="$(bash "$fixture/scripts/build-factory-skills.sh" 2>&1)" &&
       [[ "$output" == *"SKIP (no description): missing.md"* ]] &&
       [[ -f "$fixture/.cursor-plugin/commands/octo-valid.md" ]] &&
       [[ -f "$fixture/.cursor-plugin/commands/octo-escaped.md" ]] &&
       [[ -f "$fixture/.cursor-plugin/commands/octo-doctor.md" ]] &&
       [[ ! -e "$fixture/.cursor-plugin/commands/octo-missing.md" ]] &&
       grep -Fq 'description: "[advanced] A valid command"' \
           "$fixture/.cursor-plugin/commands/octo-valid.md" &&
       grep -Fq 'argument-hint: "[--format json]"' \
           "$fixture/.cursor-plugin/commands/octo-valid.md" &&
       grep -Fq 'description: "Path C:\\temp\\octo; line next; tab stop; snowman ☃"' \
           "$fixture/.cursor-plugin/commands/octo-escaped.md" &&
       grep -Fq 'argument-hint: "quote: \"yes\"; slash: \\"' \
           "$fixture/.cursor-plugin/commands/octo-escaped.md" &&
       grep -Fq 'allowed-tools: Bash, Read, Glob, Grep, AskUserQuestion' \
           "$fixture/.cursor-plugin/commands/octo-doctor.md" &&
       grep -Fq 'description: "Review fixture changes"' \
           "$fixture/agents/droids/octo-reviewer.md"; then
        test_pass
    else
        test_fail "generation skipped a valid command or complete Doctor adapter: $output"
    fi

    test_case "unsupported YAML escapes fail explicitly"
    cat > "$fixture/commands/invalid-escape.md" <<'COMMAND'
---
description: "invalid \q escape"
---

# Invalid escape
COMMAND
    if invalid_output="$(bash "$fixture/scripts/build-factory-skills.sh" 2>&1)"; then
        test_fail "Factory generation accepted an unsupported YAML escape"
    elif [[ "$invalid_output" == *'unsupported YAML escape \q'* ]]; then
        test_pass
    else
        test_fail "Factory generation failed without an actionable YAML escape error: $invalid_output"
    fi
    rm -f "$fixture/commands/invalid-escape.md"
    if ! bash "$fixture/scripts/build-factory-skills.sh" >/dev/null 2>&1; then
        test_fail "Factory fixture did not recover after removing invalid metadata"
    fi

    test_case "generated command descriptions do not retain source quote characters"
    if grep -R -E '^(description|argument-hint): "\\".*\\""$' \
        "$PROJECT_ROOT/.cursor-plugin/commands" >/dev/null 2>&1; then
        test_fail "generated command metadata contains literal leading and trailing quotes"
    else
        test_pass
    fi

    test_case "check mode accepts generated output without modifying it"
    before_check="$(find "$fixture/.cursor-plugin/commands" -type f -exec cksum {} \; | sort)"
    if check_output="$(bash "$fixture/scripts/build-factory-skills.sh" --check 2>&1)" &&
       [[ "$(find "$fixture/.cursor-plugin/commands" -type f -exec cksum {} \; | sort)" == "$before_check" ]]; then
        test_pass
    else
        test_fail "Factory --check failed or modified generated output: ${check_output:-<empty>}"
    fi

    test_case "portable commands resolve the installed plugin root"
    portable_failures=""
    for command_file in usage whats-new; do
        if ! grep -Fq '${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}' \
            "$PROJECT_ROOT/commands/${command_file}.md"; then
            portable_failures+="${command_file} has no installed-root fallback"$'\n'
        fi
    done
    if [[ -z "$portable_failures" ]]; then
        test_pass
    else
        test_fail "$portable_failures"
    fi

    test_case "whats-new describes only outstanding unrecorded choices"
    if grep -Eqi 'revisit(s|ed|ing)? (a )?choice|revisit a settled choice' \
        "$PROJECT_ROOT/commands/whats-new.md"; then
        test_fail "whats-new promises a revisit path that the ledger excludes"
    else
        test_pass
    fi

    test_summary
}

factory_cost_approval_cases() {
    test_suite "Factory workflow cost approval"

    mkdir -p "$TEST_TMP_DIR/plugin/scripts" "$TEST_TMP_DIR/bin"
    cat > "$TEST_TMP_DIR/plugin/scripts/orchestrate.sh" <<'STUB'
#!/usr/bin/env bash
printf '%s\n' invoked >> "$FACTORY_TEST_DISPATCH.count"
printf '%s\n' "$@" > "$FACTORY_TEST_DISPATCH"
printf '%s\n' "${OCTOPUS_FACTORY_SHOW_EVIDENCE:-}" > "$FACTORY_TEST_DISPATCH.evidence"
STUB
    printf '#!/usr/bin/env bash\nexit 0\n' > "$TEST_TMP_DIR/bin/codex"
    chmod +x "$TEST_TMP_DIR/plugin/scripts/orchestrate.sh" "$TEST_TMP_DIR/bin/codex"

    # Exercise the published Bash recipes using a spec and an inert dispatcher.
    cd "$TEST_TMP_DIR"
    printf '# Factory spec\n' > '<spec_path>'
    export CLAUDE_PLUGIN_ROOT="$TEST_TMP_DIR/plugin"
    export FACTORY_TEST_DISPATCH="$TEST_TMP_DIR/dispatched"
    export PATH="$TEST_TMP_DIR/bin:$PATH"
    for surface in .claude/skills/skill-factory/SKILL.md skills/skill-factory/SKILL.md \
        codex-skills/skill-factory/SKILL.md commands/factory.md .cursor-plugin/commands/octo-factory.md; do
        operations=(factory)
        [[ "$surface" == *SKILL.md ]] && operations+=(spawn)
        for operation in "${operations[@]}"; do
            recipe="$TEST_TMP_DIR/$operation.sh"
            awk -v operation="$operation" '
            /^\140\140\140bash$/ { body = ""; found = 0; in_block = 1; next }
            /^\140\140\140$/ && in_block { if (found) print body; in_block = 0; next }
            in_block {
                body = body $0 "\n"
                if (operation == "spawn" && /orchestrate\.sh.* spawn /) found = 1
                if (operation == "factory" && /factory --spec /) found = 1
            }
        ' "$PROJECT_ROOT/$surface" > "$recipe"
            for approval in decline '' skip approve approve-ci; do
                test_case "$surface $operation with approval '${approval:-missing}'"
                rm -f "$FACTORY_TEST_DISPATCH" "$FACTORY_TEST_DISPATCH.count" "$FACTORY_TEST_DISPATCH.evidence"
                rc=0
                FACTORY_COST_APPROVAL="$approval" bash -e "$recipe" > output 2>&1 || rc=$?
                case "$approval" in
                    approve|approve-ci)
                        expected_ci=false
                        actual_ci=false
                        [[ "$operation:$approval" == factory:approve-ci ]] && expected_ci=true
                        grep -qx -- --ci "$FACTORY_TEST_DISPATCH" 2>/dev/null && actual_ci=true
                        expected_evidence=false
                        actual_evidence=false
                        [[ "$operation" == factory ]] && expected_evidence=true
                        grep -qx true "$FACTORY_TEST_DISPATCH.evidence" 2>/dev/null && actual_evidence=true
                        if [[ "$rc" == 0 && -s "$FACTORY_TEST_DISPATCH" &&
                              -s "$FACTORY_TEST_DISPATCH.count" &&
                              "$(cat "$FACTORY_TEST_DISPATCH.count")" == invoked &&
                              "$(head -n 1 "$FACTORY_TEST_DISPATCH")" == "$operation" &&
                              "$actual_ci" == "$expected_ci" &&
                              "$actual_evidence" == "$expected_evidence" ]]; then
                            test_pass
                        else
                            test_fail "expected one approved $operation dispatch and the matching CI flag and evidence setting"
                        fi
                        ;;
                    *)
                        if [[ "$rc" != 0 && ! -e "$FACTORY_TEST_DISPATCH" &&
                              ! -e "$FACTORY_TEST_DISPATCH.count" ]]; then
                            test_pass
                        else
                            test_fail "expected the recipe to stop before dispatch"
                        fi
                        ;;
                esac
            done
        done
    done
    test_summary
}

# Fixture assignments are read by the sourced production functions.
# shellcheck disable=SC2034
factory_metadata_cases() {
    test_suite "Factory Session Metadata"

    log() { :; }
    OCTOPUS_FACTORY_HOLDOUT_RATIO=0.20
    OCTOPUS_FACTORY_MAX_RETRIES=1
    OCTOPUS_FACTORY_SATISFACTION_TARGET=""

    # shellcheck source=scripts/lib/factory-spec.sh
    source "$PROJECT_ROOT/scripts/lib/factory-spec.sh"

    SPEC="$TEST_TMP_DIR/factory-spec.md"
    cat > "$SPEC" <<'SPEC'
# Factory specification

Complexity: complicated
Satisfaction Target: 0.90

## Behaviors
### Produce the requested artifact
SPEC

    test_case "session metadata persists effective positional factory parameters"
    RUN_DIR="$TEST_TMP_DIR/effective"
    mkdir -p "$RUN_DIR"
    if target=$(parse_factory_spec "$SPEC" "$RUN_DIR" '{"level":"Mature"}' 0.35 3) &&
       [[ "$target" == "0.90" ]] &&
       jq -e '.holdout_ratio == 0.35 and .max_retries == 3 and .maturity.level == "Mature"' \
           "$RUN_DIR/session.json" >/dev/null; then
        test_pass
    else
        test_fail "session.json did not preserve the effective run parameters"
    fi

    for previous_session in absent present; do
        test_case "a short write preserves initial Factory session evidence ($previous_session)"
        if (
            cd "$TEST_TMP_DIR" || exit 1
            run_dir="short-write-$previous_session"
            mkdir -- "$run_dir" || exit 1
            cp -- "$SPEC" "$run_dir/spec.md" || exit 1
            if [[ "$previous_session" == present ]]; then
                parse_factory_spec "$SPEC" "$run_dir" '{}' 0.20 1 --use-saved-spec >/dev/null || exit 1
                cp -- "$run_dir/session.json" "$run_dir/previous.json" || exit 1
            fi
            jq() {
                if [[ "$1" == -n ]]; then
                    touch "$run_dir/write-attempted" || return 2
                    printf '%s' '{"status":' || return 2
                    return 42
                fi
                command jq "$@"
            }
            status=0
            target=$(parse_factory_spec "$SPEC" "$run_dir" '{}' 0.35 3 --use-saved-spec) || status=$?
            unset -f jq
            [[ "$status" == 1 && -z "$target" && -f "$run_dir/write-attempted" ]] || exit 1
            [[ -z "$(find "$run_dir" -maxdepth 1 -name '.session.*' -print -quit)" ]] || exit 1
            if [[ "$previous_session" == present ]]; then
                cmp -s "$run_dir/previous.json" "$run_dir/session.json" || exit 1
            else
                [[ ! -e "$run_dir/session.json" ]] || exit 1
            fi
            target=$(parse_factory_spec "$SPEC" "$run_dir" '{}' 0.35 3 --use-saved-spec) &&
                [[ "$target" == 0.90 ]] &&
                jq -e '.status == "initialized" and .max_retries == 3' "$run_dir/session.json" >/dev/null
        ); then
            test_pass
        else
            test_fail "partial metadata was published or a retry could not complete"
        fi
    done

    test_case "invalid maturity JSON is rejected before session metadata is written"
    RUN_DIR="$TEST_TMP_DIR/invalid-maturity"
    mkdir -p "$RUN_DIR"
    if parse_factory_spec "$SPEC" "$RUN_DIR" '{bad json' 0.20 1 >/dev/null 2>&1 ||
       [[ -e "$RUN_DIR/session.json" ]]; then
        test_fail "malformed maturity metadata should fail without writing session.json"
    else
        test_pass
    fi

    test_case "multiple top-level maturity JSON values are rejected"
    RUN_DIR="$TEST_TMP_DIR/multiple-maturity-values"
    mkdir -p "$RUN_DIR"
    if parse_factory_spec "$SPEC" "$RUN_DIR" '{} {}' 0.20 1 >/dev/null 2>&1 ||
       [[ -e "$RUN_DIR/session.json" ]]; then
        test_fail "multiple JSON documents should fail without writing session.json"
    else
        test_pass
    fi

    test_case "invalid ratios and retries are rejected before session metadata is written"
    invalid_values_rejected=true
    for values in '1.5 1' 'word 1' '0.20 -1' '0.20 1.5'; do
        read -r ratio retries <<<"$values"
        RUN_DIR="$TEST_TMP_DIR/invalid-${ratio//[^A-Za-z0-9]/_}-${retries//[^A-Za-z0-9]/_}"
        mkdir -p "$RUN_DIR"
        if parse_factory_spec "$SPEC" "$RUN_DIR" '{}' "$ratio" "$retries" >/dev/null 2>&1 ||
           [[ -e "$RUN_DIR/session.json" ]]; then
            invalid_values_rejected=false
        fi
    done
    if [[ "$invalid_values_rejected" == "true" ]]; then
        test_pass
    else
        test_fail "invalid holdout ratio or retry count reached session.json"
    fi

    test_case "omitted maturity data no longer reads a dynamically scoped caller variable"
    RUN_DIR="$TEST_TMP_DIR/no-dynamic-scope"
    mkdir -p "$RUN_DIR"
    call_without_maturity_argument() {
        local maturity_json='{bad json'
        parse_factory_spec "$SPEC" "$RUN_DIR"
    }
    if call_without_maturity_argument >/dev/null &&
       jq -e '.maturity == {}' "$RUN_DIR/session.json" >/dev/null; then
        test_pass
    else
        test_fail "parse_factory_spec still inherited maturity_json from its caller"
    fi

    test_case "session metadata round-trips paths and a spec without listed behaviors"
    RUN_DIR="$TEST_TMP_DIR/run with spaces"
    quoted_spec="$TEST_TMP_DIR/"$'spec "quoted" \\ path\nnext line.md'
    mkdir -p "$RUN_DIR"
    printf '## Purpose\nKeep the original specification.\n## Constraints\nKeep paths literal.\n' > "$quoted_spec"
    if parse_factory_spec "$quoted_spec" "$RUN_DIR" '{}' 0.20 1 >/dev/null &&
       jq -e --arg spec "$quoted_spec" '.spec_path == $spec and .behavior_count == 3' \
           "$RUN_DIR/session.json" >/dev/null &&
       cmp -s "$quoted_spec" "$RUN_DIR/spec.md"; then
        test_pass
    else
        test_fail "session metadata or archived spec lost the original input"
    fi

    for obstruction in spec.md session.json; do
        test_case "Factory stops before scoring when $obstruction cannot be saved"
        if (
            # shellcheck source=scripts/lib/factory.sh
            source "$PROJECT_ROOT/scripts/lib/factory.sh"
            project="$TEST_TMP_DIR/blocked-${obstruction%.md}"
            mkdir -p "$project"
            cd "$project"
            # Decorate only the run directory returned to the real Factory pipeline.
            mktemp() {
                local run
                run=$(command mktemp "$@") || return
                if [[ -d "$run" ]]; then
                    mkdir -- "$run/$obstruction" || return
                fi
                printf '%s\n' "$run"
            }
            jq() {
                command jq "$@" || return
                if [[ "$1" == -n ]]; then
                    touch session-encoded
                fi
            }
            score_nlspec_quality() {
                touch scoring-started
                printf '0|FAIL\n'
            }
            log() { printf '%s\n' "$*" >&2; }
            MAGENTA='' GREEN='' NC='' CYAN='' YELLOW='' RED='' _BOX_TOP='' _BOX_BOT=''
            rc=0
            factory_run "$quoted_spec" 0.20 1 true > output 2>&1 || rc=$?
            blocked=(.octo/factory/*/"$obstruction")
            [[ "$rc" == 1 && ! -e scoring-started && -d "${blocked[0]}" ]] || exit 1
            [[ -z "$(find "${blocked[0]}" -mindepth 1 -print -quit)" ]] || exit 1
            if [[ "$obstruction" == session.json ]]; then
                [[ -f session-encoded ]] &&
                    grep -Fq 'Could not save Factory session metadata' output &&
                    ! compgen -G '.octo/factory/*/.session.*' >/dev/null
            else
                [[ ! -e session-encoded ]] && grep -Fq 'Could not save Factory spec' output
            fi
        ); then
            test_pass
        else
            test_fail "Factory did not reach and reject the $obstruction obstruction before scoring"
        fi
    done

    for scorecard_case in complete missing malformed partial out-of-range invalid-verdict wrong-target multiple; do
        test_case "Factory report publication checks a $scorecard_case scorecard"
        if (
            run_dir="$TEST_TMP_DIR/scorecard-$scorecard_case"
            mkdir -p "$run_dir"
            target=$(parse_factory_spec "$SPEC" "$run_dir" '{}' 0.20 1) || exit 1
            scores="$run_dir/satisfaction-scores.json"
            valid_scorecard='{"behavior_coverage":1,"constraint_adherence":1,"holdout_pass_rate":0,"quality":1,"composite":0.75,"satisfaction_target":0.9,"verdict":"FAIL"}'
            case "$scorecard_case" in
                complete) printf '%s\n' "$valid_scorecard" > "$scores" ;;
                malformed) printf '%s\n' '{"composite":' > "$scores" ;;
                partial) jq 'del(.holdout_pass_rate)' <<< "$valid_scorecard" > "$scores" ;;
                out-of-range) jq '.quality = 1.5' <<< "$valid_scorecard" > "$scores" ;;
                invalid-verdict) jq '.verdict = "UNKNOWN"' <<< "$valid_scorecard" > "$scores" ;;
                wrong-target) jq '.satisfaction_target = 0.5' <<< "$valid_scorecard" > "$scores" ;;
                multiple) printf '%s\n%s\n' "$valid_scorecard" '{}' > "$scores" ;;
            esac
            if [[ "$scorecard_case" == complete ]]; then
                generate_factory_report "$run_dir" "$target" &&
                    jq -e '.status == "completed" and .verdict == "FAIL" and .composite_score == 0.75' \
                        "$run_dir/session.json" >/dev/null &&
                    grep -Fq '0.75 / 0.90 target' "$run_dir/factory-report.md"
            else
                ! generate_factory_report "$run_dir" "$target" &&
                    [[ ! -e "$run_dir/factory-report.md" ]] &&
                    jq -e '.status == "initialized"' "$run_dir/session.json" >/dev/null
            fi
        ); then
            test_pass
        else
            test_fail "Factory published inconsistent report or session state for a $scorecard_case scorecard"
        fi
    done

    test_case "Factory report identifies the configured ratio and points to the actual holdout"
    if (
        source "$PROJECT_ROOT/scripts/lib/factory.sh"
        run_dir="$TEST_TMP_DIR/custom-holdout-report"
        mkdir -p "$run_dir" || exit 1
        target=$(parse_factory_spec "$SPEC" "$run_dir" '{}' 0.95 1) || exit 1
        for scenario in {1..5}; do
            printf '### Scenario %s: Check\nGiven input %s\n' "$scenario" "$scenario"
        done > "$run_dir/scenarios-all.md"
        split_holdout_scenarios "$run_dir/scenarios-all.md" "$run_dir" 0.95 || exit 1
        printf '%s\n' '{"composite":1,"verdict":"PASS","satisfaction_target":0.90,"behavior_coverage":1,"constraint_adherence":1,"holdout_pass_rate":1,"quality":1}' \
            > "$run_dir/satisfaction-scores.json"
        generate_factory_report "$run_dir" "$target" || exit 1
        grep -Fq '# Factory Holdout Scenarios (4 of 5)' "$run_dir/scenarios-holdout.md" &&
            grep -Fxq '**Requested holdout ratio:** 0.95' "$run_dir/factory-report.md" &&
            grep -Fq '| scenarios-holdout.md | Blind holdout scenarios |' "$run_dir/factory-report.md" &&
            ! grep -Fq '80/20 split' "$run_dir/factory-report.md"
    ); then
        test_pass
    else
        test_fail "Factory report did not distinguish the configured ratio from the rounded split"
    fi

    test_summary
}

run_isolated_test_groups --supervised \
    factory_command_generation_cases \
    factory_cost_approval_cases \
    factory_metadata_cases
