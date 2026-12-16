#!/usr/bin/env bash
# Real Git checkouts and Factory parsers, with only provider output stubbed.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
source "$HERE/../helpers/test-framework.sh"
source "$ROOT/scripts/lib/factory-spec.sh"
source "$ROOT/scripts/lib/factory.sh"
source "$ROOT/scripts/lib/factory-stages.sh"
test_suite "Supervised Factory stages"

PROJECT_ROOT="$TEST_TMP_DIR/source"
OCTOPUS_FACTORY_SATISFACTION_TARGET=0.90
mkdir -p "$PROJECT_ROOT/config"
# Fixture Git commands must use the new repository, even when the caller
# selected a different repository or index through the environment.
unset GIT_DIR GIT_COMMON_DIR GIT_WORK_TREE GIT_INDEX_FILE \
    GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_PREFIX
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git -C "$PROJECT_ROOT" init -q
printf 'tracked settings\n' > "$PROJECT_ROOT/config/settings.json"
printf 'tracked leaf\n' > "$PROJECT_ROOT/leaf"
git -C "$PROJECT_ROOT" add config/settings.json leaf
git -C "$PROJECT_ROOT" -c user.name=Tester -c user.email=test@example.invalid commit -qm initial
base=$(git -C "$PROJECT_ROOT" rev-parse HEAD)
spec="$TEST_TMP_DIR/spec.md"
printf '## Purpose\nMake a greeting.\n## Behaviors\n### Greet\nAccept a name.\n## Acceptance\n- [AC-1] MUST handle blanks.\n' > "$spec"
log() { printf '%s\n' "$*" >&2; }
OCTOPUS_PROJECT_DIR="$PROJECT_ROOT"
run_agent_sync() {
    [[ "$OCTOPUS_CODEX_SANDBOX" == read-only && "$OCTOPUS_AGY_RESEARCH_ONLY" == 1 &&
       "$OCTOPUS_REFINEMENT_JUDGE" == false ]] || return 1
    if [[ "${reject_role:-}" == "$4" ]]; then
        [[ "$1" == claude* ]] || return 1
        printf '%s\n' "$1" > "$TEST_TMP_DIR/claude-$4"
    fi
    if [[ "${fixture:-}" == codex-only && "$1" != codex ]]; then
        if [[ "$1" == agy ]]; then echo "[Provider agy unavailable: agy: disabled by provider allowlist]"; fi
        return 1
    fi
    echo "$4" >> "$TEST_TMP_DIR/calls"
    case "$4" in
        spec-quality-analyst)
            printf '%s\n' '{"completeness":1,"clarity":1,"testability":1,"feasibility":1,"specificity":1,"structure":1,"consistency":1,"behavioral_coverage":1,"constraint_clarity":1,"dependency_completeness":1,"acceptance_criteria":1,"complexity_match":1}' ;;
        qa-engineer)
            [[ "$1" == codex || "${fixture:-}" == overlap ]] || return 1
            if [[ "${fixture:-}" == case-sensitive ]]; then
                printf '### Scenario 1: greet\nSend USER as the input.\n### Scenario 2: greet\nSend user as the input.\n'
                return
            fi
            printf '### Scenario 1: named greeting\nAccept a name.\n### Scenario 2: empty name\nUse a default name.\n'
            if [[ "${fixture:-}" == fenced-scenario ]]; then
                printf '%s\n' '  ~~~~markdown' '### Scenario 99: example' '~~~' '  ~~~~'
            fi ;;
        qa-reviewer|evaluator)
            [[ "$PWD" == "$TEST_TMP_DIR/output" && "$2" == *greeting.txt* && "$2" == *test.txt* ]] || return 1
            [[ "$OCTOPUS_PROJECT_DIR" == "$PWD" ]] || return 1
            [[ "$7" == require-complete ]] || return 1
            if [[ "$4" == qa-reviewer ]]; then
                [[ "$2" == *"[AC-1] MUST handle blanks."* ]] || return 1
            fi
            if [[ "$4" == evaluator ]]; then
                printf 'behavior_coverage: 1\nconstraint_adherence: 1\nquality: 1\n'
            elif [[ "${fixture:-}" == truncated ]]; then
                printf '### Scenario 2: empty name\n**Verdict:** PASS\n**Evidence:** Partial result.\n'
                return 65
            elif [[ "${fixture:-}" == changed-spec && "$1" == agy ]]; then
                echo changed >> "$TEST_TMP_DIR/changed-spec/spec.md"
                return 1
            elif [[ "${fixture:-}" == summary ]]; then
                printf 'Score: 1\n'
            elif [[ "${fixture:-}" == crlf ]]; then
                printf '### Scenario 2: empty name\r\n**Verdict:** PASS\r\n**Evidence:** The greeting covers this case.\r\nScore: 1\r\n'
            else
                if [[ "${fixture:-}" == mutate ]]; then echo changed >> test.txt; fi
                if [[ "${fixture:-}" == eol ]]; then printf 'greeting\r\n' > greeting.txt; fi
                printf '### Scenario 2: empty name\n**Verdict:** %s\n' "${verdict:-PASS}"
                case "${fixture:-}" in
                    missing) ;;
                    fenced-evidence)
                        printf '%s\n' '````markdown' '**Evidence:** Just an example.' '````' ;;
                    summary-evidence)
                        printf '%s\n' '## Summary' '**Evidence:** General notes.' ;;
                    real-and-example-evidence)
                        printf '%s\n' '~~~markdown' '**Evidence:** Just an example.' '~~~' \
                            '**Evidence:** The greeting covers this case.' ;;
                    blank-unicode) printf '**Evidence:** \302\240\n' ;;
                    blank-markdown) printf '**Evidence:** \302\240* \t*\302\240\n' ;;
                    *) echo '**Evidence:** The greeting in greeting.txt covers this case.' ;;
                esac
            fi ;;
        *) return 1 ;;
    esac
}

prepared="$TEST_TMP_DIR/prepared"
prepare() { factory_stage factory-prepare --out "$prepared" --spec "$spec" "$@"; }
test_case "stages require explicit approval and an exclusive output outside the checkout"
if ! prepare && ! factory_stage factory-prepare --ci --spec "$spec" --out "$PROJECT_ROOT/private" &&
    DRY_RUN=true prepare --ci && [[ ! -e "$prepared" && ! -e "$TEST_TMP_DIR/calls" ]]; then
    test_pass
else test_fail "stages ran before admission"; fi

test_case "prepare freezes the split without invoking implementation"
if prepare --ci && ! prepare --ci &&
    jq -e '.stage=="prepared" and .visibleIds==["1"] and .holdoutIds==["2"] and .target==0.90' "$prepared/preparation.json" >/dev/null &&
    ! grep -q 'empty name' "$prepared/scenarios-visible.md" && ! grep -Eq 'qa-reviewer|evaluator' "$TEST_TMP_DIR/calls"; then
    test_pass
else test_fail "missing Factory preparation"; fi

digest=$(python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$prepared/preparation.json")
git -C "$PROJECT_ROOT" worktree add -q -b attempt "$TEST_TMP_DIR/output"
PROJECT_ROOT="$TEST_TMP_DIR/output"
echo greeting > "$PROJECT_ROOT/greeting.txt"
git -C "$PROJECT_ROOT" add greeting.txt
git -C "$PROJECT_ROOT" -c user.name=Tester -c user.email=test@example.invalid commit -qm greeting
head=$(git -C "$PROJECT_ROOT" rev-parse HEAD)
echo draft > "$PROJECT_ROOT/test.txt"
evaluate() {
    factory_stage factory-evaluate --ci --out "$TEST_TMP_DIR/$1" --prepared "$prepared" \
        --digest "$digest" --base "$base" --head "${2:-$head}"
}
test_case "the evaluator sees the supplied worktree, full delta and the sealed holdout"
if evaluate first &&
    jq -e '.scores.verdict=="PASS" and .holdouts[0].id=="2" and .checkout.changedFiles==["greeting.txt","test.txt"]' "$TEST_TMP_DIR/first/evaluation.json" >/dev/null &&
    grep -q 'External implementation' "$TEST_TMP_DIR/first/factory-report.md"; then
    test_pass
else test_fail "evaluation contract incomplete"; fi

test_case "a new evaluation reuses the split and reports failure independently of process exit"
if OCTOPUS_REFINEMENT_JUDGE=true verdict=FAIL evaluate retry && jq -e '.scores.verdict=="FAIL" and .scores.holdout_pass_rate==0' "$TEST_TMP_DIR/retry/evaluation.json" >/dev/null &&
    [[ $(grep -c '^spec-quality-analyst$' "$TEST_TMP_DIR/calls") == 1 ]]; then
    test_pass
else test_fail "evaluation replay re-prepared or hid a failing result"; fi

test_case "supervised evaluation accepts complete holdout replies with CRLF line endings"
if fixture=crlf evaluate crlf &&
    jq -e '.holdouts == [{"id":"2","verdict":"PASS","evidence":"The greeting covers this case."}]' \
        "$TEST_TMP_DIR/crlf/evaluation.json" >/dev/null; then
    test_pass
else test_fail "complete holdout evidence with CRLF line endings was rejected"; fi

test_case "a fenced scenario heading remains body text across supervised preparation and evaluation"
if (
    prepared="$TEST_TMP_DIR/fenced-prepared"
    fixture=fenced-scenario prepare --ci || exit 1
    jq -e '.visibleIds == ["1"] and .holdoutIds == ["2"]' "$prepared/preparation.json" >/dev/null || exit 1
    grep -Fxq '### Scenario 99: example' "$prepared/scenarios-holdout.md" || exit 1
    digest=$(python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$prepared/preparation.json")
    evaluate fenced-scenario &&
        jq -e '[.holdouts[].id] == ["2"]' "$TEST_TMP_DIR/fenced-scenario/evaluation.json" >/dev/null
); then test_pass
else test_fail "a fenced example was treated as another holdout"; fi

test_case "supervised preparation preserves distinctions between case-sensitive inputs"
if (
    prepared="$TEST_TMP_DIR/case-sensitive-prepared"
    fixture=case-sensitive prepare --ci &&
        jq -e '.visibleIds == ["1"] and .holdoutIds == ["2"]' "$prepared/preparation.json" >/dev/null
); then test_pass
else test_fail "supervised preparation conflated distinct inputs"; fi

test_case "supervised evaluation keeps real evidence alongside a fenced example"
if fixture=real-and-example-evidence evaluate real-evidence &&
    jq -e '.holdouts[0].evidence == "The greeting covers this case."' \
        "$TEST_TMP_DIR/real-evidence/evaluation.json" >/dev/null; then
    test_pass
else test_fail "the evaluator confused a fenced example with real evidence"; fi

test_case "a Codex-only installation can prepare and evaluate the same checkout"
if (
    prepared="$TEST_TMP_DIR/codex-prepared"
    fixture=codex-only
    prepare --ci || exit 1
    digest=$(python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$prepared/preparation.json")
    GIT_INDEX_FILE="$TEST_TMP_DIR/unused-index" evaluate codex-only &&
        jq -e '.scores.verdict=="PASS"' "$TEST_TMP_DIR/codex-only/evaluation.json" >/dev/null
); then test_pass
else test_fail "Codex could not complete supervised scoring"; fi

for role in spec-quality-analyst qa-engineer qa-reviewer evaluator; do
    test_case "supervised Factory stops when read-only providers cannot serve $role"
    failed_output="$TEST_TMP_DIR/no-read-only-$role"
    status=0
    case "$role" in
        spec-quality-analyst|qa-engineer)
            receipt="$failed_output/preparation.json"
            reject_role="$role" prepared="$failed_output" prepare --ci > "$failed_output.log" 2>&1 || status=$? ;;
        *)
            receipt="$failed_output/evaluation.json"
            reject_role="$role" evaluate "no-read-only-$role" > "$failed_output.log" 2>&1 || status=$? ;;
    esac
    if [[ "$status" == 1 && ! -e "$TEST_TMP_DIR/claude-$role" && ! -e "$receipt" ]]; then
        test_pass
    else
        cat "$failed_output.log" >&2
        test_fail "supervised Factory tried an unapproved provider or published a result"
    fi
done

checkout_identity() (
    cd "$PROJECT_ROOT"
    python3 -I "$ROOT/scripts/lib/factory-stage.py" inspect "$base" "$head" | jq -er .fingerprint
)

test_case "tracked changes remain visible with repository presentation settings"
printf 'greeting.txt diff=summary\n' > "$PROJECT_ROOT/.gitattributes"
git -C "$PROJECT_ROOT" config diff.summary.textconv 'head -n 1'
before=$(checkout_identity)
printf 'new second line\n' >> "$PROJECT_ROOT/greeting.txt"
after=$(checkout_identity)
if [[ "$before" != "$after" ]]; then
    test_pass
else test_fail "tracked change was absent from the identity"; fi
git -C "$PROJECT_ROOT" config --unset diff.summary.textconv
git -C "$PROJECT_ROOT" restore -- greeting.txt

test_case "evaluation rejects a tracked byte change hidden by Git normalization"
printf 'greeting.txt text eol=lf\n' > "$PROJECT_ROOT/.gitattributes"
if ! fixture=eol evaluate eol && git -C "$PROJECT_ROOT" diff --quiet -- greeting.txt &&
    [[ ! -e "$TEST_TMP_DIR/eol/evaluation.json" ]]; then
    test_pass
else test_fail "accepted a changed file because the Git diff was clean"; fi
git -C "$PROJECT_ROOT" restore -- greeting.txt
rm -- "$PROJECT_ROOT/.gitattributes"

for flag in assume-unchanged skip-worktree; do
    test_case "checkout identity rejects an index flag that hides local changes ($flag)"
    git -C "$PROJECT_ROOT" update-index "--$flag" greeting.txt
    if checkout_identity >/dev/null 2>&1; then
        test_fail "accepted a checkout with hidden local changes"
    else test_pass; fi
    git -C "$PROJECT_ROOT" update-index "--no-$flag" greeting.txt
done

test_case "checkout identity rejects submodule entries"
git -C "$PROJECT_ROOT" update-index --add --cacheinfo "160000,$head,nested"
if checkout_identity >/dev/null 2>&1; then
    test_fail "accepted a checkout containing an unevaluated submodule"
else test_pass; fi
git -C "$PROJECT_ROOT" update-index --force-remove nested

test_case "checkout identity includes nontext untracked content"
printf '\0\377' > "$PROJECT_ROOT/binary.dat"
before=$(checkout_identity)
printf '\377\0' > "$PROJECT_ROOT/binary.dat"
after=$(checkout_identity)
if [[ "$before" != "$after" ]]; then
    test_pass
else test_fail "untracked binary change was absent from the identity"; fi
rm -- "$PROJECT_ROOT/binary.dat"

# macOS filesystems may reject raw bytes that are not valid UTF-8.
if [[ "$(uname -s)" == Linux ]]; then
    for path_state in untracked staged; do
        test_case "checkout identity preserves non-UTF-8 filename bytes ($path_state)"
        unusual_name=$'data-\377.bin'
        printf 'original\n' > "$PROJECT_ROOT/$unusual_name"
        if [[ "$path_state" == staged ]]; then
            git -C "$PROJECT_ROOT" add -- "$unusual_name"
        fi
        if (
            before=$(checkout_identity) || exit 1
            evaluate "$path_state-filename" || exit 1
            python3 -I - "$TEST_TMP_DIR/$path_state-filename/evaluation.json" "$before" <<'CHECK_JSON' || exit 1
import json
import os
import sys

with open(sys.argv[1], encoding="utf-8") as result:
    checkout = json.load(result)["checkout"]
assert checkout["fingerprint"] == sys.argv[2]
assert b"data-\xff.bin" in [os.fsencode(name) for name in checkout["changedFiles"]]
CHECK_JSON
            printf 'changed\n' > "$PROJECT_ROOT/$unusual_name" &&
                after=$(checkout_identity) && [[ "$before" != "$after" ]]
        ); then
            test_pass
        else
            test_fail "a valid filename was refused or its bytes were missing from the checkout identity"
        fi
        if [[ "$path_state" == staged ]]; then
            git -C "$PROJECT_ROOT" rm --cached -f -- "$unusual_name"
        fi
        rm -- "$PROJECT_ROOT/$unusual_name"
    done
fi

test_case "score-only replies leave only rejected supervised holdout evidence"
if ! fixture=summary evaluate summary &&
    grep -Fxq 'Score: 1' "$TEST_TMP_DIR/summary/holdout-rejected.md" &&
    [[ ! -e "$TEST_TMP_DIR/summary/holdout-results.md" && ! -e "$TEST_TMP_DIR/summary/evaluation.json" ]]; then
    test_pass
else test_fail "published an accepted holdout result without scenario verdicts"; fi

for problem in missing blank-unicode blank-markdown fenced-evidence summary-evidence; do
    test_case "blank or missing evidence is retained only as a rejected reply ($problem)"
    if ! fixture="$problem" evaluate "$problem" &&
        [[ -s "$TEST_TMP_DIR/$problem/holdout-rejected.md" &&
           ! -e "$TEST_TMP_DIR/$problem/holdout-results.md" &&
           ! -e "$TEST_TMP_DIR/$problem/evaluation.json" ]]; then
        test_pass
    else
        test_fail "an incomplete reply was not quarantined"
    fi
done

for problem in truncated changed-spec mutate; do
    test_case "incomplete or changing evidence cannot produce a result ($problem)"
    if ! fixture="$problem" evaluate "$problem" && [[ ! -e "$TEST_TMP_DIR/$problem/evaluation.json" ]]; then
        test_pass
    else test_fail "published an unbound result"; fi
done

test_case "evaluation rejects a preparation inside the implementation checkout"
cp -R "$prepared" "$PROJECT_ROOT/inside"
if ! prepared="$PROJECT_ROOT/inside" evaluate inside; then
    test_pass
else test_fail "accepted private inputs inside the checkout"; fi

test_case "evaluation binds an unstaged file replacing a tracked directory"
if (
    cd "$PROJECT_ROOT" || exit 1
    rm -- config/settings.json && rmdir -- config &&
        printf 'replacement settings\n' > config || exit 1
    before=$(checkout_identity) || exit 1
    evaluate directory-replacement &&
        jq -e --arg fingerprint "$before" '
            .checkout.fingerprint == $fingerprint and
            (.checkout.changedFiles | index("config") != null and index("config/settings.json") != null)
        ' "$TEST_TMP_DIR/directory-replacement/evaluation.json" >/dev/null &&
        printf 'updated replacement\n' > config &&
        after=$(checkout_identity) && [[ "$before" != "$after" ]]
); then test_pass
else test_fail "an unstaged replacement was refused or missing from the checkout identity"; fi
rm -- "$PROJECT_ROOT/config"
git -C "$PROJECT_ROOT" restore -- config/settings.json

test_case "evaluation binds an unstaged directory replacing a tracked file"
if (
    cd "$PROJECT_ROOT" || exit 1
    rm -- leaf && mkdir -- leaf &&
        printf 'replacement child\n' > leaf/settings.json || exit 1
    before=$(checkout_identity) || exit 1
    evaluate file-replacement &&
        jq -e --arg fingerprint "$before" '
            .checkout.fingerprint == $fingerprint and
            (.checkout.changedFiles | index("leaf") != null and index("leaf/settings.json") != null)
        ' "$TEST_TMP_DIR/file-replacement/evaluation.json" >/dev/null &&
        printf 'updated child\n' > leaf/settings.json &&
        after=$(checkout_identity) && [[ "$before" != "$after" ]]
); then test_pass
else test_fail "an unstaged replacement was refused or missing from the checkout identity"; fi
rm -- "$PROJECT_ROOT/leaf/settings.json"
rmdir -- "$PROJECT_ROOT/leaf"
git -C "$PROJECT_ROOT" restore -- leaf

test_case "checkout identity distinguishes an empty replacement directory from a missing tracked file"
if (
    cd "$PROJECT_ROOT" || exit 1
    rm -- leaf || exit 1
    missing=$(checkout_identity) || exit 1
    mkdir -- leaf || exit 1
    directory=$(checkout_identity) || exit 1
    [[ "$missing" != "$directory" ]]
); then test_pass
else test_fail "an empty replacement directory was missing from the checkout identity"; fi
rmdir -- "$PROJECT_ROOT/leaf"
git -C "$PROJECT_ROOT" restore -- leaf

test_case "stale commits, digests and changed files stop before provider use"
count=$(wc -l < "$TEST_TMP_DIR/calls")
if ! evaluate wrong-head "$base" && ! digest=invalid evaluate wrong-digest &&
    echo tampered >> "$prepared/scenarios-holdout.md" && ! evaluate wrong-split &&
    [[ $(wc -l < "$TEST_TMP_DIR/calls") == "$count" ]]; then
    test_pass
else test_fail "invalidated context reached evaluation"; fi

test_case "copies across providers cannot put the same scenario into both partitions"
if ! fixture=overlap prepared="$TEST_TMP_DIR/duplicate" prepare --ci &&
    [[ -s "$TEST_TMP_DIR/duplicate/scenarios-all.md" &&
       ! -e "$TEST_TMP_DIR/duplicate/scenarios-holdout.md" &&
       ! -e "$TEST_TMP_DIR/duplicate/preparation.json" ]]; then
    test_pass
else test_fail "sealed duplicate examples across visible and private sets"; fi

test_summary
