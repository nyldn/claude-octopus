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


for target_case in generated-markdown bold-label-colon integer invalid-negative invalid-tail empty overridden fenced-example indented-code nested-fence stacked-list-fence stacked-list-target bare-list-target bare-ordered-list-target ordered-paragraph-continuation ordered-paragraph-start ordered-start-after-blank empty-marker-in-paragraph empty-marker-after-blank empty-list-then-code padded-list-code thematic-break-code nested-thematic-break-code inline-backticks multiline-inline-code different-tick-length unmatched-tick escaped-tick blank-breaks-span heading-breaks-span parent-list-target crlf-parent-list-target tab-list-target tab-indented-code paragraph-target list-paragraph-target code-after-paragraph code-after-heading heading-target nested-heading-target text-with-hashes acceptance-field list-inline-peer list-continued-peer closed-section setext-peer setext-level-one list-setext-peer setext-peer-target setext-parent-target setext-subordinate-target setext-acceptance-one setext-acceptance-two setext-acceptance-empty nested-setext-acceptance unmatched-value-marker unmatched-opening-label unmatched-closing-label legacy-field legacy-no-colon legacy-malformed-number legacy-prose \
    comment-peer comment-target comment-example-fence list-comment-outdent single-line-comment fenced-comment \
    comment-annotation comment-annotations comment-trailing-text unterminated-annotation \
    inline-comment-backtick inline-comment-target code-span-comment-marker \
    lazy-list-paragraph lazy-nested-list-paragraph lazy-list-blank-boundary lazy-list-heading-boundary lazy-list-empty-ordered-marker lazy-list-ordered-continuation lazy-list-empty-bullet lazy-list-thematic-boundary \
    ten-digit-list-marker nine-digit-list-marker annotated-heading annotated-setext-heading annotated-heading-with-text short-html-comments multiline-annotation multiline-annotations multiline-annotation-with-text; do
    test_case "Factory parses the specification's satisfaction target ($target_case)"
    if (
        spec="$TEST_TMP_DIR/target-$target_case.md"
        run_dir="$TEST_TMP_DIR/target-$target_case"
        mkdir -p "$run_dir"
        expected=0.97
        before='' after='' acceptance='## Acceptance Definition'
        case "$target_case" in
            generated-markdown) field='- **Satisfaction Target**: 0.97' ;;
            bold-label-colon) field='- **Satisfaction Target:** 0.97' ;;
            integer) field='Satisfaction Target: 1'; expected=1 ;;
            invalid-negative) field='Satisfaction Target: -0.5'; expected=invalid ;;
            invalid-tail) field='Satisfaction Target: 0.90.5'; expected=invalid ;;
            empty) field='Satisfaction Target:'; expected=invalid ;;
            fenced-example)
                before=$'~~~markdown\n- **Satisfaction Target**: 0.20\n~~~'
                field=$'```markdown\nSatisfaction Target: invalid\n```\n- **Satisfaction Target**: 0.97'
                ;;
            indented-code)
                before=$'    ``` markdown example without a closing delimiter'
                field='Satisfaction Target: 0.97'
                ;;
            nested-fence)
                field=$'- Example:\n    ```markdown\n    Satisfaction Target: 0.20\n    ```\n- **Satisfaction Target**: 0.97'
                ;;
            stacked-list-fence)
                field=$'- - ```markdown\n    Satisfaction Target: 0.20\n    ```\n\nSatisfaction Target: 0.97'
                ;;
            stacked-list-target)
                field='- - Satisfaction Target: 0.97'
                ;;
            bare-list-target)
                field=$'-\n    Satisfaction Target: 0.97'
                ;;
            bare-ordered-list-target)
                field=$'1.\n    Satisfaction Target: 0.97'
                ;;
            ordered-paragraph-continuation)
                field=$'A note.\n2. Policy example\n\n    Satisfaction Target: example\n\nSatisfaction Target: 0.97'
                ;;
            ordered-paragraph-start)
                field=$'A note.\n1. Policy\n\n    Satisfaction Target: 0.97\n\nSatisfaction Target: 0.20'
                ;;
            ordered-start-after-blank)
                field=$'A note.\n\n2. Policy\n\n    Satisfaction Target: 0.97\n\nSatisfaction Target: 0.20'
                ;;
            empty-marker-in-paragraph)
                field=$'A note.\n+\n      Satisfaction Target: 0.97'
                ;;
            empty-marker-after-blank)
                field=$'A note.\n\n+\n  Satisfaction Target: 0.97\n\nSatisfaction Target: 0.20'
                ;;
            empty-list-then-code)
                field=$'-   \n\n    Satisfaction Target: 0.20\n\nSatisfaction Target: 0.97'
                ;;
            padded-list-code)
                field=$'-     example code\n\n      Satisfaction Target: 0.20\n\nSatisfaction Target: 0.97'
                ;;
            thematic-break-code)
                field=$'- - -\n\n    Satisfaction Target: example\n\nSatisfaction Target: 0.97'
                ;;
            nested-thematic-break-code)
                field=$'- * * *\n\n      Satisfaction Target: 0.20\n\nSatisfaction Target: 0.97'
                ;;
            inline-backticks)
                before='```example```'
                field='Satisfaction Target: 0.97'
                ;;
            multiline-inline-code)
                field=$'An example is `\nSatisfaction Target: 0.20\n` in this paragraph.\n\nSatisfaction Target: 0.97'
                ;;
            different-tick-length)
                field=$'An example is ``with ` inside\nSatisfaction Target: 0.20\n`` in this paragraph.\nSatisfaction Target: 0.97'
                ;;
            unmatched-tick)
                field=$'An unmatched ` is text.\nSatisfaction Target: 0.97'
                ;;
            escaped-tick)
                field=$'An escaped \\` is text.\nSatisfaction Target: 0.97\n` is unmatched.'
                ;;
            blank-breaks-span)
                field=$'An unmatched ` is text.\n\nSatisfaction Target: 0.97\n` is unmatched.'
                ;;
            heading-breaks-span)
                field=$'An unmatched ` is text.\n### Thresholds\nSatisfaction Target: 0.97\n` is unmatched.'
                ;;
            parent-list-target|crlf-parent-list-target)
                field=$'- Acceptance criteria:\n  - Record the audit log.\n\n  Target policy\n\n    Satisfaction Target: 0.97'
                ;;
            tab-list-target)
                field=$'- Acceptance criteria:\n\t- Satisfaction Target: 0.97'
                ;;
            tab-indented-code)
                field=$'\tSatisfaction Target: 0.20\nSatisfaction Target: 0.97'
                ;;
            paragraph-target)
                field=$'Target policy\n    Satisfaction Target: 0.97'
                ;;
            list-paragraph-target)
                field=$'- Target policy\n      Satisfaction Target: 0.97'
                ;;
            code-after-paragraph)
                field=$'Target policy\n\n    Satisfaction Target: 0.20\nSatisfaction Target: 0.97'
                ;;
            code-after-heading)
                field=$'### Thresholds\n    Satisfaction Target: 0.20\nSatisfaction Target: 0.97'
                ;;
            heading-target)
                field='### Satisfaction Target: 0.97 ###'
                ;;
            nested-heading-target)
                field='- ### Satisfaction Target 0.97 ###'
                ;;
            text-with-hashes)
                field='Satisfaction Target: 0.97 ###'; expected=invalid
                ;;
            acceptance-field)
                before='- **Satisfaction Target**: 0.20'
                field=$'### Thresholds\n- **Satisfaction Target**: 0.97'
                ;;
            list-inline-peer)
                field=$'- ## Notes\n- Satisfaction Target: 0.97'
                ;;
            list-continued-peer)
                field=$'-\n  ## Notes\n- Satisfaction Target: 0.97'
                ;;
            closed-section)
                field='A working result is required.'
                after=$'## Example\nSatisfaction Target: 0.20'
                expected=0.85
                ;;
            comment-peer)
                field=$'<!--\n## Examples\n-->\nSatisfaction Target: 0.97'
                ;;
            comment-target)
                field=$'<!--\n\nSatisfaction Target: 0.20\n-->\nSatisfaction Target: 0.97'
                ;;
            comment-example-fence)
                field=$'<!--\n~~~markdown\n-->\nSatisfaction Target: 0.97'
                ;;
            list-comment-outdent)
                field=$'- <!--\n  Satisfaction Target: 0.20\nSatisfaction Target: 0.97'
                ;;
            single-line-comment)
                field=$'<!-- example -->\nSatisfaction Target: 0.97'
                ;;
            fenced-comment)
                field=$'~~~markdown\n<!--\n~~~\nSatisfaction Target: 0.97'
                ;;
            comment-annotation)
                field='Satisfaction Target: 0.97 <!-- chosen threshold -->'
                ;;
            comment-annotations)
                field='- **Satisfaction Target:** 0.97<!-- example --> <!-- second note -->'
                ;;
            comment-trailing-text)
                field='Satisfaction Target: 0.97 <!-- example --> invalid'; expected=invalid
                ;;
            unterminated-annotation)
                field='Satisfaction Target: 0.97 <!-- missing end'; expected=invalid
                ;;
            annotated-heading|annotated-setext-heading|annotated-heading-with-text)
                before='Satisfaction Target: 0.20'
                field='Satisfaction Target: 0.97'
                acceptance='## Acceptance Definition <!-- policy --> <!-- context -->'
                if [[ "$target_case" == annotated-setext-heading ]]; then
                    acceptance=$'Acceptance Definition <!-- policy -->\n-----'
                elif [[ "$target_case" == annotated-heading-with-text ]]; then
                    acceptance='## Acceptance Definition <!-- policy --> examples'
                    expected=0.20
                fi
                ;;
            short-html-comments)
                field=$'A note <!--> and <!--->\nSatisfaction Target: 0.97\nLoose -->'
                ;;
            multiline-annotation)
                field=$'Satisfaction Target: 0.97 <!-- note\ncontinued -->'
                ;;
            multiline-annotations)
                field=$'Satisfaction Target: 0.97 <!-- note\ncontinued --> <!-- another\ncontinued -->'
                ;;
            multiline-annotation-with-text)
                field=$'Satisfaction Target: 0.97 <!-- note\ncontinued --> unexpected text'
                expected=invalid
                ;;
            inline-comment-backtick)
                field=$'A note <!-- ` -->\nSatisfaction Target: 0.97\n` is unmatched.'
                ;;
            inline-comment-target)
                field=$'A note <!--\nSatisfaction Target: 0.20\nEnd of comment. -->\nSatisfaction Target: 0.97'
                ;;
            code-span-comment-marker)
                field=$'An example is `<!-- ` followed by prose.\nSatisfaction Target: 0.97\nThe loose marker --> is text.'
                ;;
            lazy-list-paragraph)
                field=$'- Target policy\ncontinued here\n\n    Satisfaction Target: 0.97'
                ;;
            lazy-nested-list-paragraph)
                field=$'- Policy\n  - Target policy\n  continued here\n\n      Satisfaction Target: 0.97'
                ;;
            lazy-list-blank-boundary)
                field=$'- Target policy\n\nSeparate paragraph.\n\n    Satisfaction Target: 0.20\n\nSatisfaction Target: 0.97'
                ;;
            lazy-list-heading-boundary)
                field=$'- Target policy\n## Separate section\nSatisfaction Target: 0.20'
                expected=0.85
                ;;
            lazy-list-empty-ordered-marker|lazy-list-ordered-continuation|lazy-list-empty-bullet)
                marker='2.'
                case "$target_case" in
                    lazy-list-ordered-continuation) marker='2. Policy example' ;;
                    lazy-list-empty-bullet) marker='+' ;;
                esac
                printf -v field -- '- Target policy\n%s\n\n    Satisfaction Target: 0.20\n\nSatisfaction Target: 0.97' "$marker"
                expected=0.20
                ;;
            lazy-list-thematic-boundary)
                field=$'- Target policy\n---\n\n    Satisfaction Target: 0.20\n\nSatisfaction Target: 0.97'
                ;;
            ten-digit-list-marker)
                field=$'\n1234567890. Example\n\n              Satisfaction Target: example\n\nSatisfaction Target: 0.97'
                ;;
            nine-digit-list-marker)
                field=$'\n123456789. Threshold\n\n           Satisfaction Target: 0.97\n\nSatisfaction Target: 0.20'
                ;;
            setext-peer|setext-level-one)
                field='No explicit target.'
                after=$'\nNotes\n-----\nSatisfaction Target: 0.20'
                if [[ "$target_case" == setext-level-one ]]; then
                    after=${after/-----/=====}
                fi
                expected=0.85
                ;;
            list-setext-peer)
                field=$'- Notes\n  -----\n- Satisfaction Target: 0.97'
                ;;
            setext-peer-target)
                field=$'No explicit target.\nSatisfaction Target: 0.20\n-------------------------'
                expected=0.85
                ;;
            setext-parent-target)
                field=$'Satisfaction Target: 0.20\n========================='
                expected=0.85
                ;;
            setext-subordinate-target)
                acceptance='# Acceptance Definition'
                field=$'Satisfaction Target: 0.97\n-------------------------'
                ;;
            setext-acceptance-one|setext-acceptance-two)
                before='Satisfaction Target: 0.20'
                acceptance=$'  Acceptance Definition  \n-----'
                if [[ "$target_case" == setext-acceptance-one ]]; then
                    acceptance=${acceptance/-----/=====}
                fi
                field='Satisfaction Target: 0.97'
                ;;
            setext-acceptance-empty)
                before='Satisfaction Target: 0.20'
                acceptance=$'Acceptance Definition\n-----'
                field='A working result is required.'
                after=$'## Examples\nSatisfaction Target: 0.30'
                expected=0.85
                ;;
            nested-setext-acceptance)
                before='Satisfaction Target: 0.97'
                acceptance=$'- Acceptance Definition\n  -----'
                field='Satisfaction Target: 0.20'
                ;;
            unmatched-value-marker)
                field='Satisfaction Target:** 0.20'; expected=invalid
                ;;
            unmatched-opening-label)
                field='**Satisfaction Target: 0.97'; expected=invalid
                ;;
            unmatched-closing-label)
                field='Satisfaction Target**: 0.97'; expected=invalid
                ;;
            legacy-field)
                acceptance=''
                field='Satisfaction Target: 0.97'
                ;;
            legacy-no-colon)
                acceptance=''
                field='Satisfaction Target 0.97'
                ;;
            legacy-malformed-number)
                acceptance=''
                field='Satisfaction Target 0.97 pending'; expected=invalid
                ;;
            legacy-prose)
                acceptance=''
                field='Satisfaction Target depends on deployment'; expected=0.85
                ;;
            overridden)
                field='Satisfaction Target: unknown'
                OCTOPUS_FACTORY_SATISFACTION_TARGET=0.97
                ;;
        esac
        printf '## Purpose\nBuild the fixture.\n%s\n## Behaviors\n### Produce output\n%s\n%s\n%s\n' \
            "$before" "$acceptance" "$field" "$after" > "$spec"
        if [[ "$target_case" == crlf-parent-list-target ]]; then
            awk '{printf "%s\r\n", $0}' "$spec" > "$spec.crlf" && mv -- "$spec.crlf" "$spec" || exit 1
        fi
        if [[ "$expected" == invalid ]]; then
            ! parse_factory_spec "$spec" "$run_dir" >/dev/null && [[ ! -e "$run_dir/session.json" ]]
        else
            actual=$(parse_factory_spec "$spec" "$run_dir") &&
                [[ "$actual" == "$expected" ]] &&
                jq -e --arg expected "$expected" '.satisfaction_target == ($expected | tonumber)' \
                    "$run_dir/session.json" >/dev/null
        fi
    ); then
        test_pass
    else
        test_fail "Factory started with the wrong target or rejected a valid target"
    fi
done

for target_source in spec environment; do
    test_case "Factory rejects an invalid $target_source target without logging its contents"
    if (
        spec="$TEST_TMP_DIR/invalid-target-$target_source.md"
        run_dir="$TEST_TMP_DIR/invalid-target-$target_source"
        mkdir -p "$run_dir"
        invalid_target='invalid-target-fixture'
        log() { printf '%s\n' "$*" >&2; }
        if [[ "$target_source" == spec ]]; then
            printf '## Acceptance Definition\nSatisfaction Target: %s\n' "$invalid_target" > "$spec"
        else
            printf '## Acceptance Definition\nSatisfaction Target: 0.97\n' > "$spec"
            OCTOPUS_FACTORY_SATISFACTION_TARGET="$invalid_target"
        fi
        if parse_factory_spec "$spec" "$run_dir" > /dev/null 2> "$run_dir/diagnostic"; then
            exit 1
        fi
        [[ ! -e "$run_dir/session.json" ]] &&
            grep -Fq 'Factory satisfaction target must be numeric and between 0 and 1' "$run_dir/diagnostic" &&
            ! grep -Fq "$invalid_target" "$run_dir/diagnostic"
    ); then
        test_pass
    else
        test_fail "Factory must reject the target without including its contents in the diagnostic"
    fi
done

test_summary
