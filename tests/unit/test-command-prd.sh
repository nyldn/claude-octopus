#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "/octo:prd research dispatch"

fixture="$TEST_TMP_DIR/prd"
mkdir -p "$fixture/scripts" "$fixture/tmp"
fixture=$(cd -- "$fixture" && pwd -P)
cat > "$fixture/scripts/orchestrate.sh" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
if [[ "$*" == "capabilities --prd-research" ]]; then
    [[ "${PRD_RUNTIME_SUPPORTED:-true}" == true ]]
    exit
fi
[[ "$TMPDIR" == "$OCTO_ROOT/tmp" && "$OCTOPUS_AGENT_TIMEOUT" == 60 ]] || exit 95
[[ $# == 9 && "$1" == --timeout && "$2" == 60 && "$3" == --dir && "$4" == "$PWD" &&
   "$5" == spawn && "$6" == --response-file && "${OCTOPUS_SPAWN_ROLE:-}" == advisor &&
   "${OCTOPUS_CODEX_SANDBOX:-}" == read-only && "${OCTOPUS_AGY_RESEARCH_ONLY:-}" == 1 ]] || exit 97
[[ "$PWD" == "$OCTO_ROOT/tmp/"* && "${PWD##*/}" == "$8" && -z "$(ls -A)" ]] || exit 96
shift 2
[[ "$7" == *"$PRD_FEATURE"* ]] || exit 98
case "$6" in
    codex) [[ "$7" == *"architecture precedents"* ]] || exit 99; response="$CODEX_RESPONSE" ;;
    agy) [[ "$7" == *"market context"* ]] || exit 99; response="$AGY_RESPONSE" ;;
    *) exit 99 ;;
esac
printf '%s\n' "$6" > "$OCTO_ROOT/called-$6"
case "$response" in
    success) printf '%s evidence\n' "$6" > "$5" ;;
    failure) printf '%s partial output\n' "$6" > "$5"; exit 1 ;;
    empty) : > "$5" ;;
    *) exit 99 ;;
esac
MOCK
chmod +x "$fixture/scripts/orchestrate.sh"

cat > "$fixture/availability.sh" <<'MOCK'
command() {
    case "$*" in
        '-v codex') [[ "$CODEX_AVAILABLE" == true ]] ;;
        '-v agy') [[ "$AGY_AVAILABLE" == true ]] ;;
        *) builtin command "$@" ;;
    esac
}
MOCK

for command in commands/prd.md .cursor-plugin/commands/octo-prd.md; do
    awk '
        /^## PHASE 1:/ { phase = 1; next }
        /^## PHASE 2:/ { exit }
        phase && /^```bash$/ { block++; next }
        phase && block == 1 && /^```$/ { exit }
        phase && block == 1 { print }
    ' "$PROJECT_ROOT/$command" > "$fixture/research.sh"

    for scenario in both codex-only partial failed empty unavailable; do
        test_case "$command handles $scenario research"
        codex_available=true agy_available=true codex_response=success agy_response=success
        case "$scenario" in
            codex-only) agy_available=false ;;
            partial) codex_response=failure ;;
            failed) codex_response=failure; agy_response=failure ;;
            empty) codex_response=empty; agy_available=false ;;
            unavailable) codex_available=false; agy_available=false ;;
        esac
        rm -f "$fixture/called-codex" "$fixture/called-agy"
        status=0
        output=$(cd "$fixture" && env "CLAUDE_PLUGIN_ROOT=$fixture" "OCTO_ROOT=$fixture" TMPDIR=./tmp OCTOPUS_AGENT_TIMEOUT=0 \
            OCTOPUS_CODEX_SANDBOX=workspace-write OCTOPUS_AGY_SANDBOX=off \
            'PRD_FEATURE=Support $10 plans and "quoted" export labels' \
            "CODEX_AVAILABLE=$codex_available" "AGY_AVAILABLE=$agy_available" \
            "CODEX_RESPONSE=$codex_response" "AGY_RESPONSE=$agy_response" \
            "BASH_ENV=$fixture/availability.sh" \
            bash -eu "$fixture/research.sh" 2> "$fixture/errors") || status=$?
        errors=$(<"$fixture/errors")
        case "$scenario" in
            both) expected=$'\n--- codex research ---\ncodex evidence\n\n--- agy research ---\nagy evidence' ;;
            codex-only) expected=$'\n--- codex research ---\ncodex evidence' ;;
            partial) expected=$'\n--- agy research ---\nagy evidence' ;;
            *) expected='' ;;
        esac
        if [[ "$output" == "$expected" && -z "$(ls -A "$fixture/tmp")" ]] &&
           ( [[ "$codex_available" == true && -f "$fixture/called-codex" ]] ||
             [[ "$codex_available" == false && ! -e "$fixture/called-codex" ]] ) &&
           ( [[ "$agy_available" == true && -f "$fixture/called-agy" ]] ||
             [[ "$agy_available" == false && ! -e "$fixture/called-agy" ]] ) &&
           ( [[ -n "$expected" && "$status" == 0 ]] || [[ -z "$expected" && "$status" == 1 ]] ) &&
           ( [[ "$codex_available" == false || "$codex_response" == success ]] ||
             [[ "$errors" == *'returned no evidence for codex.'* ]] ); then
            test_pass
        else
            test_fail "Unexpected research result (exit $status): $output $errors"
        fi
    done

    test_case "$command skips external dispatch on an incompatible Octopus runtime"
    status=0
    output=$(env "CLAUDE_PLUGIN_ROOT=$fixture" "TMPDIR=$fixture/tmp" \
        OCTOPUS_AGENT_TIMEOUT=0 PRD_RUNTIME_SUPPORTED=false PRD_FEATURE=Example \
        CODEX_AVAILABLE=true AGY_AVAILABLE=true "BASH_ENV=$fixture/availability.sh" \
        bash -eu "$fixture/research.sh" 2> "$fixture/errors") || status=$?
    if [[ "$status" == 1 && -z "$output" && -z "$(ls -A "$fixture/tmp")" &&
          ! -e "$fixture/called-codex" && ! -e "$fixture/called-agy" ]] &&
       grep -Fq 'requires a compatible Octopus installation' "$fixture/errors"; then
        test_pass
    else
        test_fail "incompatible runtime reached provider dispatch"
    fi
done

test_case "Antigravity research enforces plan mode and keeps approvals enabled"
mkdir -p "$fixture/bin"
cat > "$fixture/bin/agy" <<'MOCK'
#!/usr/bin/env bash
if [[ "${1:-}" == --version ]]; then
    printf 'Antigravity %s\n' "${AGY_VERSION_FIXTURE:-1.1.12}"
    exit 0
fi
printf '%s\n' "$@" > "$AGY_ARGS_FIXTURE"
printf '%s\n' 'Antigravity research evidence.'
MOCK
chmod +x "$fixture/bin/agy"
if env "PATH=$fixture/bin:$PATH" "AGY_ARGS_FIXTURE=$fixture/agy-args" \
    OCTOPUS_AGY_RESEARCH_ONLY=1 OCTOPUS_AGY_SANDBOX=off OCTOPUS_AGY_INCLUDE_DIRS=/example \
    bash "$PROJECT_ROOT/scripts/helpers/agy-exec.sh" <<< 'Research this example.' > "$fixture/agy-result" &&
   grep -Fxq -- '--sandbox' "$fixture/agy-args" &&
   grep -Fxq -- '--disable-slash-commands' "$fixture/agy-args" &&
   awk '/^--mode$/ { getline; found = ($0 == "plan") } END { exit !found }' "$fixture/agy-args" &&
   ! grep -Exq -- '--(add-dir|dangerously-skip-permissions)' "$fixture/agy-args" &&
   grep -Fxq 'Antigravity research evidence.' "$fixture/agy-result"; then
    test_pass
else
    test_fail "research mode did not enforce the restricted Antigravity arguments"
fi

for version in 1.0.6 1.1.11 unknown; do
    test_case "Antigravity research skips unsupported version $version"
    rm -f "$fixture/agy-args"
    status=0
    env "PATH=$fixture/bin:$PATH" "AGY_ARGS_FIXTURE=$fixture/agy-args" \
        "AGY_VERSION_FIXTURE=$version" OCTOPUS_AGY_RESEARCH_ONLY=1 \
        bash "$PROJECT_ROOT/scripts/helpers/agy-exec.sh" <<< 'Research this example.' \
        > "$fixture/agy-result" 2> "$fixture/errors" || status=$?
    if [[ "$status" == 2 && ! -e "$fixture/agy-args" ]] &&
       grep -Fq 'requires Antigravity CLI 1.1.12 or later' "$fixture/errors"; then
        test_pass
    else
        test_fail "unsupported Antigravity version reached the prompt"
    fi
done
test_summary
