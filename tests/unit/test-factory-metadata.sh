#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"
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
            mkdir -- "$run/$obstruction" || return
            printf '%s\n' "$run"
        }
        score_nlspec_quality() {
            touch scoring-started
            printf '0|FAIL\n'
        }
        MAGENTA= GREEN= NC= CYAN= YELLOW= RED= _BOX_TOP= _BOX_BOT=
        rc=0
        factory_run "$quoted_spec" 0.20 1 true > output 2>&1 || rc=$?
        [[ "$rc" != 0 && ! -e scoring-started ]] &&
            ! compgen -G '.octo/factory/*/spec.md/spec*' >/dev/null
    ); then
        test_pass
    else
        test_fail "Factory entered scoring or wrote a nested copy after $obstruction failed"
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
