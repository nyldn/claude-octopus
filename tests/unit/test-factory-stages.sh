#!/usr/bin/env bash
# Real Git checkouts and Factory parsers, with only provider output stubbed.
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
ROOT="$(cd "$HERE/../.." && pwd -P)"
source "$HERE/../helpers/test-framework.sh"
source "$ROOT/scripts/lib/model-resolver.sh"
source "$ROOT/scripts/lib/dispatch.sh"
source "$ROOT/scripts/lib/factory-spec.sh"
source "$ROOT/scripts/lib/factory.sh"
source "$ROOT/scripts/lib/factory-stages.sh"
test_suite "Supervised Factory stages"
PLUGIN_DIR="$ROOT"
OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/providers.json"

PROJECT_ROOT="$TEST_TMP_DIR/source"
OCTOPUS_FACTORY_SATISFACTION_TARGET=0.90
mkdir -p "$PROJECT_ROOT"
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
git -C "$PROJECT_ROOT" init -q
git -C "$PROJECT_ROOT" -c user.name=Tester -c user.email=test@example.invalid commit --allow-empty -qm initial
base=$(git -C "$PROJECT_ROOT" rev-parse HEAD)
spec="$TEST_TMP_DIR/spec.md"
printf '## Purpose\nMake a greeting.\n## Behaviors\n### Greet\nAccept a name.\n## Acceptance\n- [AC-1] MUST handle blanks.\n' > "$spec"
log() { printf '%s\n' "$*" >&2; }
OCTOPUS_PROJECT_DIR="$PROJECT_ROOT"
run_agent_sync() {
    [[ "$OCTOPUS_CODEX_SANDBOX" == read-only && "$OCTOPUS_AGY_RESEARCH_ONLY" == 1 &&
       "$OCTOPUS_REFINEMENT_JUDGE" == false ]] || return 1
    if [[ "${fixture:-}" == routing ]]; then
        printf '%s %s\n' "$4" "$1" >> "$TEST_TMP_DIR/routes"
        [[ "$1" != commandcode* || "$OCTOPUS_COMMANDCODE_PERMISSION_MODE" == plan ]] || return 1
        local cmd
        case "$1" in
            openrouter:*|lab:*|litellm:*)
                if [[ "$4" == qa-reviewer || "$4" == evaluator ]]; then
                    [[ "$2" == *"+greeting"* && "$2" == *"+draft"* ]] || return 1
                fi ;;
        esac
        case "$1" in
            grok:*)
                cmd=$(get_agent_command "$1" "$5" "$4") || return 1
                [[ "$cmd" == *"OCTOPUS_GROK_SANDBOX=read-only"* ]] || return 1 ;;
            litellm:*)
                cmd=$(get_agent_command "$1" "$5" "$4") || return 1
                [[ "$cmd" == *"--model team/reviewer"* && "$cmd" == *"--tool-policy none"* ]] || return 1 ;;
        esac
    fi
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
            [[ "$1" == codex || "${fixture:-}" == overlap || "${fixture:-}" == routing ]] || return 1
            printf '### Scenario 1: named greeting\nAccept a name.\n### Scenario 2: empty name\nUse a default name.\n' ;;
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
            else
                if [[ "${fixture:-}" == mutate ]]; then echo changed >> test.txt; fi
                if [[ "${fixture:-}" == eol ]]; then printf 'greeting\r\n' > greeting.txt; fi
                printf '### Scenario 2: empty name\n**Verdict:** %s\n' "${verdict:-PASS}"
                if [[ "${fixture:-}" != missing ]]; then echo '**Evidence:** The greeting in greeting.txt covers this case.'; fi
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

preparation_digest() { python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' "$prepared/preparation.json"; }
digest=$(preparation_digest)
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

test_case "a Codex-only installation can prepare and evaluate the same checkout"
if (
    prepared="$TEST_TMP_DIR/codex-prepared"
    fixture=codex-only
    prepare --ci || exit 1
    digest=$(preparation_digest) || exit 1
    GIT_INDEX_FILE="$TEST_TMP_DIR/unused-index" evaluate codex-only &&
        jq -e '.scores.verdict=="PASS"' "$TEST_TMP_DIR/codex-only/evaluation.json" >/dev/null
); then test_pass
else test_fail "Codex could not complete supervised scoring"; fi

test_case "Factory honors model pins, skips excluded fallbacks and supplies the patch to text judges"
if (
    fixture=routing
    prepared="$TEST_TMP_DIR/routed"
    OCTOPUS_COMMANDCODE_PERMISSION_MODE=yolo
    cat > "$OCTOPUS_PROVIDERS_CONFIG" <<'JSON'
{"providers":{"commandcode":{"research":"deepseek/deepseek-v4-pro"}},
 "routing":{"phases":{"factory":"commandcode:research"},
            "roles":{"spec-quality-analyst":{"provider":"openrouter","model":"openai/gpt-5.3"}},
            "fallbackChains":{"factory":[{"provider":"openai-compatible","model":"fixture-model"},
                                         {"provider":"claude"},{"provider":"codex"}]}}}
JSON
    OCTOPUS_OPENROUTER_MODEL=openai/gpt-5.4 prepare --ci || exit 1
    digest=$(preparation_digest) || exit 1
    git -C "$PROJECT_ROOT" add test.txt
    OCTOPUS_FACTORY_AGENT=commandcode OCTOPUS_FACTORY_HOLDOUT_AGENT=openrouter:openai/gpt-5.4 \
        OCTOPUS_FACTORY_SATISFACTION_AGENT=claude OCTO_ALLOWED_PROVIDERS=openrouter,claude,codex \
        evaluate routed-eval || exit 1
    [[ "$OCTOPUS_COMMANDCODE_PERMISSION_MODE" == yolo ]] || exit 1
    diff -u - "$TEST_TMP_DIR/routes" <<'EXPECTED'
spec-quality-analyst openrouter:openai/gpt-5.4
qa-engineer commandcode:deepseek/deepseek-v4-pro
qa-reviewer openrouter:openai/gpt-5.4
evaluator codex
EXPECTED
); then test_pass
else test_fail "incorrect Factory routing or missing implementation evidence"; fi

test_case "a newly registered text provider receives the patch and a tool-loop evaluator runs without tools"
if (
    fixture=routing
    OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/no-routes.json"
    registry=$(octo_provider_registry_rows)
    octo_provider_registry_rows() {
        printf '%s\n' "$registry" 'lab||lab|example|model-config,dispatch,env,text-only'
    }
    : > "$TEST_TMP_DIR/routes"
    OCTOPUS_FACTORY_HOLDOUT_AGENT=lab:local OCTOPUS_FACTORY_SATISFACTION_AGENT=litellm:team/reviewer \
        evaluate registry-eval || exit 1
    [[ "$(<"$TEST_TMP_DIR/routes")" == $'qa-reviewer lab:local\nevaluator litellm:team/reviewer' ]]
); then test_pass
else test_fail "registry routing dropped evidence or enabled tools"; fi

git -C "$PROJECT_ROOT" restore --staged test.txt
OCTOPUS_PROVIDERS_CONFIG="$TEST_TMP_DIR/no-routes.json"

test_case "operation and Factory overrides replace the stock preparation providers"
if (
    fixture=routing
    prepared="$TEST_TMP_DIR/pinned"
    : > "$TEST_TMP_DIR/routes"
    OCTOPUS_FACTORY_AGENT=commandcode OCTOPUS_FACTORY_QUALITY_AGENT=codex \
        OCTOPUS_FACTORY_SCENARIOS_AGENT=openrouter:openai/gpt-5.4 prepare --ci || exit 1
    digest=$(preparation_digest) || exit 1
    OCTOPUS_GROK_SANDBOX=workspace OCTOPUS_FACTORY_AGENT=grok:grok-4 evaluate pinned-eval || exit 1
    diff -u - "$TEST_TMP_DIR/routes" <<'EXPECTED'
spec-quality-analyst codex
qa-engineer openrouter:openai/gpt-5.4
qa-reviewer grok:grok-4
evaluator grok:grok-4
EXPECTED
); then test_pass
else test_fail "Factory overrides were ignored or triggered extra providers"; fi

: > "$TEST_TMP_DIR/routes"
test_case "text-only evaluation stops before sending an incomplete patch"
if ! fixture=routing OCTOPUS_FACTORY_HOLDOUT_AGENT=openrouter:openai/gpt-5.4 evaluate untracked &&
    [[ ! -e "$TEST_TMP_DIR/untracked/evaluation.json" && ! -s "$TEST_TMP_DIR/routes" ]]; then
    test_pass
else test_fail "sent an incomplete checkout to the evaluator"; fi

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

for problem in summary missing truncated changed-spec mutate; do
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

test_case "stale commits, digests and changed files stop before provider use"
count=$(wc -l < "$TEST_TMP_DIR/calls")
if ! evaluate wrong-head "$base" && ! digest=invalid evaluate wrong-digest &&
    echo tampered >> "$prepared/scenarios-holdout.md" && ! evaluate wrong-split &&
    [[ $(wc -l < "$TEST_TMP_DIR/calls") == "$count" ]]; then
    test_pass
else test_fail "invalidated context reached evaluation"; fi

test_case "copies across providers cannot put the same scenario into both partitions"
if ! fixture=overlap prepared="$TEST_TMP_DIR/duplicate" prepare --ci &&
    [[ -s "$TEST_TMP_DIR/duplicate/scenarios-holdout.md" && ! -e "$TEST_TMP_DIR/duplicate/preparation.json" ]]; then
    test_pass
else test_fail "sealed duplicate examples across visible and private sets"; fi

test_summary
