#!/usr/bin/env bash
# Council evidence collection and claim verification.
set -euo pipefail

# Serial suites keep the caller's HOME, so ignore personal Git signing and hooks.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

council_boilerplate_exclusion_cases() {
    # Content-match excludes agent-instruction / governing-law boilerplate.
    #
    # These files (CLAUDE.md, AGENTS.md, their -OCTO.md twins, etc.) are injected
    # into every seat's prompt context, so a seat can echo their verbatim prose
    # without reading any source. The hidden-name prune already drops `.claude/…`;
    # this pins that the VISIBLE repo-root twins (e.g. AGENTS-OCTO.md) are excluded
    # too, so an echo cannot forge a content-match grounding signal (sail-cruisey
    # #2970). Real source quotes must still ground.

    source "$PROJECT_ROOT/scripts/lib/council.sh"

    test_suite "Council content-match boilerplate exclusion"

    ROOT="$(mktemp -d "${TEST_TMP_DIR:-/tmp}/boiler.XXXXXX")"
    mkdir -p "$ROOT/functions-v2"
    # Real source: the only legitimate grounding target.
    cat > "$ROOT/functions-v2/sailing-compare.ts" <<'TS'
export async function compareSailings(r, shipId, sailDate) {
  const shipCode = r.rc_ship_code ?? r.class_code;
  return shipCode;
}
TS
    # Governing-law prose, duplicated across the visible instruction twins a repo
    # using this tooling typically carries at its root.
    LAW='Robots vote twice (autonomous, no human stop). **You approve once** - after testing the feature actually works.'
    for f in AGENTS-OCTO.md AGENTS.md CLAUDE.md CLAUDE-OCTO.md GEMINI.md; do
        printf '%s\n' "$LAW" > "$ROOT/$f"
    done

    _score() { council_response_content_match_count "$1" "$ROOT"; }

    test_case "a response that only echoes governing-law prose grounds nothing"
    echo_only="$(mktemp "$TEST_TMP_DIR/echo.XXXXXX")"
    printf 'Per the governing doc: `%s` VERDICT: APPROVE\n' "$LAW" > "$echo_only"
    if [[ "$(_score "$echo_only")" == "0" ]]; then test_pass; else test_fail "echo of injected boilerplate forged a content match"; fi

    test_case "a real source quote still grounds (exclusion did not over-prune)"
    real="$(mktemp "$TEST_TMP_DIR/real.XXXXXX")"
    printf 'In functions-v2/sailing-compare.ts: `const shipCode = r.rc_ship_code ?? r.class_code;` VERDICT: APPROVE\n' > "$real"
    if [[ "$(_score "$real")" -gt 0 ]]; then test_pass; else test_fail "a verbatim source quote stopped grounding"; fi

    test_case "a quote that resolves BOTH in source and in boilerplate still grounds via source"
    # The LAW prose is not code; use a code line present in source — confirms the
    # scan still reaches real source after skipping the boilerplate twins.
    both="$(mktemp "$TEST_TMP_DIR/both.XXXXXX")"
    printf 'Reviewed sailing-compare.ts — `export async function compareSailings(r, shipId, sailDate) {` is the entry. VERDICT: APPROVE\n' > "$both"
    if [[ "$(_score "$both")" -gt 0 ]]; then test_pass; else test_fail "source quote lost after boilerplate skip"; fi

    test_case "each excluded basename is individually inert (incl. nested path + mixed case)"
    fails=""
    # Cursorrules.md keeps mixed case to prove the match is case-insensitive; each
    # twin lives one directory deep to prove the exclusion is not root-only.
    for f in AGENTS-OCTO.md AGENTS.md CLAUDE.md CLAUDE-OCTO.md GEMINI.md cursor.md copilot-instructions.md Cursorrules.md; do
        solo="$(mktemp -d "$TEST_TMP_DIR/solo.XXXXXX")"
        mkdir -p "$solo/docs"
        printf '%s\n' "$LAW" > "$solo/docs/$f"
        r="$(mktemp "$TEST_TMP_DIR/soloresp.XXXXXX")"
        printf 'Quote: `%s` VERDICT: APPROVE\n' "$LAW" > "$r"
        [[ "$(council_response_content_match_count "$r" "$solo")" == "0" ]] || fails="$fails $f"
    done
    if [[ -z "$fails" ]]; then test_pass; else test_fail "grounded via:$fails"; fi

    test_summary
}

# Fixture assignments are read by the sourced production functions.
# shellcheck disable=SC2034
council_bounded_reading_cases() {
    # Council seats are told to read only what the review needs.

    test_suite "Council bounded seat reading"

    # shellcheck source=/dev/null
    source "$PROJECT_ROOT/scripts/lib/council.sh"
    unset OCTOPUS_COUNCIL_BOUNDED_READING
    COUNCIL_GOAL=review COUNCIL_DOMAIN=code COUNCIL_STYLE=balanced COUNCIL_DEPTH=quick
    COUNCIL_RUN_DIR="$TEST_TMP_DIR/bounded"
    mkdir -p "$COUNCIL_RUN_DIR"/{responses,critiques,revisions}
    printf '%s\n' 'Research fixture' > "$COUNCIL_RUN_DIR/research.md"
    printf '%s\n' 'Attached context fixture' > "$COUNCIL_RUN_DIR/attachment.md"
    printf '%s\n' 'Peer response fixture' > "$COUNCIL_RUN_DIR/responses/01-code-reviewer.md"
    printf '%s\n' 'Peer critique fixture' > "$COUNCIL_RUN_DIR/critiques/01-code-reviewer.md"
    printf '%s\n' 'Peer revision fixture' > "$COUNCIL_RUN_DIR/revisions/01-code-reviewer.md"
    COUNCIL_CONTEXT_FILES=("$COUNCIL_RUN_DIR/attachment.md")
    LINE='Do not list, search or explore the rest of the repository.'

    prompt_for() { COUNCIL_TASK="$1" council_prompt_for_member "$2" "$3" 2>/dev/null; }

    test_case "every phase's seat prompt limits reading to supplied and cited files"
    missing=""
    for phase in independent-advice cross-critique revision-after-critique chair-synthesis; do
        p="$(prompt_for "Review chunk 1" backend-architect "$phase")"
        grep -qF "$LINE" <<< "$p" || missing+="$phase "
    done
    if [[ -z "$missing" ]]; then test_pass; else test_fail "missing in: $missing"; fi

    test_case "the instruction follows the task and precedes research, attached files, peer responses and critiques"
    p="$(prompt_for "Review chunk 1" backend-architect revision-after-critique)"
    if awk -v rule="$LINE" '
    $0 == "COUNCIL_TASK" { task = NR }
    index($0, rule) { reading = NR }
    $0 == "Research fixture" { research = NR }
    $0 == "Attached context fixture" { attachment = NR }
    $0 == "Peer response fixture" { response = NR }
    $0 == "Peer critique fixture" { critique = NR }
    END {
        exit !(task && task < reading && reading < research && reading < attachment &&
               reading < response && reading < critique)
    }
' <<< "$p"; then
        test_pass
    else
        test_fail "the reading instruction or a populated context block was missing or out of order"
    fi

    test_case "the instruction text is identical across chunks and personas"
    a="$(prompt_for "Review chunk 1" backend-architect independent-advice | grep -F "$LINE" || true)"
    b="$(prompt_for "Review chunk 17 of something else" security-auditor cross-critique | grep -F "$LINE" || true)"
    if [[ -n "$a" && "$a" == "$b" ]]; then test_pass; else test_fail "a=[$a] b=[$b]"; fi

    test_case "OCTOPUS_COUNCIL_BOUNDED_READING=0 drops the instruction"
    p="$(OCTOPUS_COUNCIL_BOUNDED_READING=0 prompt_for "Review" backend-architect independent-advice)"
    if grep -qFx 'Attached context fixture' <<< "$p" && ! grep -qF "$LINE" <<< "$p"; then
        test_pass
    else
        test_fail "instruction still present"
    fi

    test_summary
}

council_confined_preview_cases() {
    # Exercise previews without starting a council or contacting providers.
    # shellcheck source=/dev/null
    # shellcheck source=/dev/null
    source "$SCRIPT_DIR/../../scripts/lib/council.sh"
    test_suite "Council confined previews"
    COUNCIL_CORPUS_ROOT=$(cd -P "$TEST_TMP_DIR" && pwd)
    base="$COUNCIL_CORPUS_ROOT/graphify-out"
    mkdir "$base"
    report="$base/GRAPH_REPORT.md"
    secret="$COUNCIL_CORPUS_ROOT/secret"
    printf 'external-secret-marker\n' > "$secret"
    printf 'regular report\n' > "$report"
    test_case "regular corpus report is previewed"
    if [[ "$(council_research_preview_file "$report" Report "$base")" == *'regular report'* ]]; then
        test_pass
    else test_fail "regular corpus report missing"
    fi

    test_case "replacement after path validation cannot disclose a secret"
    # Preserve the original validation, then swap the leaf before the preview read.
    eval "$(declare -f council_research_path_is_safe | sed '1s/council_research_path_is_safe/original_path_is_safe/')"
    council_research_path_is_safe() {
        original_path_is_safe "$@" || return 1
        rm "$report"
        ln -s "$secret" "$report"
    }
    preview=$(council_research_preview_file "$report" Report "$base")
    if [[ "$preview" != *'external-secret-marker'* ]]; then test_pass
    else test_fail "preview reopened the replaced pathname"
    fi
    test_summary
}

council_content_match_proximity_cases() {
    # Opt-in named-file proximity for content-match grounding (sail-cruisey #2970 C2).
    #
    # Default (env unset) is quote-sufficiency, the shipped contract: a verbatim
    # quote that resolves in source grounds, named file or not. Setting
    # OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=N requires a quoted fragment to
    # sit within N chars of a RESOLVING named-file mention (a basename the scan
    # actually reached). This pins both the unchanged default and the opt-in.

    source "$PROJECT_ROOT/scripts/lib/council.sh"

    test_suite "Council content-match proximity (opt-in)"

    ROOT="$(mktemp -d "${TEST_TMP_DIR:-/tmp}/prox.XXXXXX")"
    mkdir -p "$ROOT/functions-v2"
    cat > "$ROOT/functions-v2/sailing-compare.ts" <<'TS'
export async function compareSailings(r, shipId, sailDate) {
  const shipCode = r.rc_ship_code ?? r.class_code;
  return shipCode;
}
TS
    QUOTE='const shipCode = r.rc_ship_code ?? r.class_code;'

    _score() { council_response_content_match_count "$1" "$ROOT"; }

    test_case "DEFAULT (off): a bare quote with no named file still grounds (contract unchanged)"
    bare="$(mktemp "$TEST_TMP_DIR/bare.XXXXXX")"
    printf 'Generally the derivation `%s` is a standard fallback. VERDICT: APPROVE\n' "$QUOTE" > "$bare"
    if [[ "$(_score "$bare")" -gt 0 ]]; then test_pass; else test_fail "default changed — bare quote stopped grounding"; fi

    test_case "ON: a bare quote with no named file is blind"
    if [[ "$(OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=1500 _score "$bare")" == "0" ]]; then test_pass; else test_fail "proximity did not blind the unnamed quote"; fi

    test_case "ON: a quote with a resolving named file nearby grounds"
    named="$(mktemp "$TEST_TMP_DIR/named.XXXXXX")"
    printf 'In functions-v2/sailing-compare.ts the derivation `%s` is correct. VERDICT: APPROVE\n' "$QUOTE" > "$named"
    if [[ "$(OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=1500 _score "$named")" -gt 0 ]]; then test_pass; else test_fail "resolving named file nearby did not ground"; fi

    test_case "ON: a named file that does NOT resolve under root does not ground"
    ghost="$(mktemp "$TEST_TMP_DIR/ghost.XXXXXX")"
    printf 'In totally-made-up-nowhere.ts the derivation `%s` is correct. VERDICT: APPROVE\n' "$QUOTE" > "$ghost"
    if [[ "$(OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=1500 _score "$ghost")" == "0" ]]; then test_pass; else test_fail "a non-resolving filename anchored the quote"; fi

    test_case "ON: a resolving named file beyond the window does not ground (distance enforced)"
    far="$(mktemp "$TEST_TMP_DIR/far.XXXXXX")"
    pad="$(head -c 200 /dev/zero | tr '\0' 'x')"
    printf 'functions-v2/sailing-compare.ts %s the derivation `%s` is correct. VERDICT: APPROVE\n' "$pad" "$QUOTE" > "$far"
    # window 40 chars < the 200-char pad between the filename and the quote
    if [[ "$(OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=40 _score "$far")" == "0" ]]; then test_pass; else test_fail "quote grounded despite the named file being out of window"; fi

    test_case "ON: same file within a generous window grounds (distance is the only difference)"
    if [[ "$(OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=1500 _score "$far")" -gt 0 ]]; then test_pass; else test_fail "widening the window did not admit the same response"; fi

    # Fenced block: the filename is on the first line, the matching quote many lines
    # below. Per-line offsets must measure the real distance — with a block-start
    # offset the two would collapse together and wrongly ground under a small window.
    test_case "ON: fenced-block lines carry real offsets (filename far above the quote → blind)"
    fenced="$(mktemp "$TEST_TMP_DIR/fenced.XXXXXX")"
    { printf 'Reviewed:\n```ts\n// functions-v2/sailing-compare.ts\n'
      for _ in $(seq 1 6); do printf '// padding line to push the quote well past a small window\n'; done
      printf '%s\n```\nVERDICT: APPROVE\n' "$QUOTE"; } > "$fenced"
    if [[ "$(OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=40 _score "$fenced")" == "0" ]]; then test_pass; else test_fail "fenced quote grounded despite the filename being far above it (offsets collapsed)"; fi

    test_case "ON: that same fenced block grounds under a window spanning the gap"
    if [[ "$(OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=1500 _score "$fenced")" -gt 0 ]]; then test_pass; else test_fail "fenced quote did not ground even within a generous window"; fi

    test_case "ON: the window includes its left boundary but not one character beyond"
    boundary="$(mktemp "$TEST_TMP_DIR/boundary.XXXXXX")"
    prefix='sailing-compare.ts `'
    printf '%s%s`\n' "$prefix" "$QUOTE" > "$boundary"
    distance=${#prefix}
    if [[ "$(OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=$distance _score "$boundary")" -gt 0 &&
          "$(OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=$((distance - 1)) _score "$boundary")" == "0" ]]; then test_pass; else test_fail "left window boundary changed"; fi

    test_case "ON: the window includes a following filename at its right boundary"
    printf '`%s` sailing-compare.ts\n' "$QUOTE" > "$boundary"
    distance=$((${#QUOTE} + 2))
    if [[ "$(OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=$distance _score "$boundary")" -gt 0 &&
          "$(OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=$((distance - 1)) _score "$boundary")" == "0" ]]; then test_pass; else test_fail "right window boundary changed"; fi

    test_case "ON: large repeated evidence and long non-filename tokens stay within the time budget"
    many="$(mktemp "$TEST_TMP_DIR/many.XXXXXX")"
    if bounded_score=$(python3 - "$PROJECT_ROOT/scripts/lib/council.sh" "$many" "$ROOT" "$QUOTE" <<'PY'
import os
import signal
import subprocess
import sys
from pathlib import Path

library, response, root, quote = sys.argv[1:]
command = ['bash', '-c', 'source "$1"; OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=1 council_response_content_match_count "$2" "$3"', '_', library, response, root]
for label, payload in [
    ('repeated evidence', (f"`{quote}`\n" * 8000) + ("sailing-compare.ts " * 20000)),
    ('long non-filename token', f"`{quote}`\n" + ('x' * 100000)),
]:
    assert len(payload.encode()) < 1_048_576
    Path(response).write_text(payload)
    process = subprocess.Popen(command, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                               text=True, start_new_session=True)
    try:
        stdout, stderr = process.communicate(timeout=5)
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.communicate()
        raise SystemExit(f"matching {label} exceeded five seconds")
    if process.returncode or stdout.strip() != '0':
        raise SystemExit(stderr or f"matching {label} returned an unexpected score")
print('0')
PY
    ); then
        if [[ "$bounded_score" == "0" ]]; then test_pass; else test_fail "distant repeated quotes unexpectedly grounded: $bounded_score"; fi
    else
        test_fail "matching repeated evidence did not finish within its time budget"
    fi

    test_case "project modules cannot shadow the matcher's standard-library imports"
    cat > "$ROOT/bisect.py" <<'PYTHON'
raise RuntimeError("project module imported by matcher")
PYTHON
    if isolated_score=$(cd "$ROOT" && OCTOPUS_COUNCIL_CONTENT_MATCH_PROXIMITY_CHARS=1500 _score "$named") &&
       [[ "$isolated_score" =~ ^[0-9]+$ && "$isolated_score" -gt 0 ]]; then
        test_pass
    else
        test_fail "matcher imported a project module or stopped grounding valid evidence"
    fi

    test_summary
}

# Fixture assignments are read by the sourced production functions.
# shellcheck disable=SC2034
council_diff_short_circuit_cases() {
    # Report-only diff refinement must not exhaust an already verified quote's budget.

    source "$PROJECT_ROOT/scripts/lib/council.sh"

    test_suite "Council diff-side short circuit"

    evidence="$TEST_TMP_DIR/evidence"
    mkdir -p "$evidence/src"
    printf 'export const currentValue = 1;\n' > "$evidence/src/pricing.ts"
    # Keep source lookup independent of any ancestor repository on the test host.
    git -C "$evidence" init -q
    git -C "$evidence" add src/pricing.ts
    git -C "$evidence" -c core.hooksPath=/dev/null -c user.name=Fixture -c user.email=fixture@example.invalid commit -qm baseline

    python3 - "$TEST_TMP_DIR" <<'PY'
import sys
from pathlib import Path

root = Path(sys.argv[1])
lines = [f"const quotedValue{i:05d} = 1;" for i in range(30000)]
header = "diff --git a/src/pricing.ts b/src/pricing.ts\n--- a/src/pricing.ts\n+++ b/src/pricing.ts\n"
(root / "large.diff").write_text(header + "@@ -1,30000 +1 @@\n" +
    "".join("-" + line + "\n" for line in lines) + "+" + "unrelated " * 140000 + "\n")
(root / "large.md").write_text("src/pricing.ts:1 reads:\n```ts\n" + "\n".join(lines) + "\n```\nVERDICT: REVISE\n")
controls = ["const firstValue = computeFirstValue(input);",
            "const secondValue = computeSecondValue(input);",
            "const thirdValue = computeThirdValue(input);"]
(root / "control.md").write_text("src/pricing.ts:1 reads:\n```ts\n" + "\n".join(controls) + "\n```\nVERDICT: REVISE\n")
for name, removed in [("added-only", []), ("partial-removed", controls[:2])]:
    (root / (name + ".diff")).write_text(header + "@@ -1,2 +1,3 @@\n" +
        "".join("-" + line + "\n" for line in removed) +
        "".join("+" + line + "\n" for line in controls))
PY

    # Count production diff-side calls as well as exercising the real deadline.
    # Fast hosts can finish the unnecessary scan before the deadline expires.
    mkdir -p "$TEST_TMP_DIR/profile-bin"
    real_python="$(command -v python3)"
    cat > "$TEST_TMP_DIR/profile-bin/python3" <<'SH'
#!/usr/bin/env bash
if [[ "${1:-}" == -I && "${2:-}" == - ]]; then
    exec "$OCTO_TEST_PYTHON" -I "$OCTO_TEST_PROFILE" "${@:3}"
fi
exec "$OCTO_TEST_PYTHON" "$@"
SH
    chmod +x "$TEST_TMP_DIR/profile-bin/python3"
    cat > "$TEST_TMP_DIR/profile.py" <<'PY'
import ast
import os
import sys

def count_sides(frame, event, arg):
    if event == "call" and frame.f_code.co_name == "in_diff_side":
        with open(os.environ["OCTO_TEST_TRACE"], "a") as trace:
            trace.write("side\n")

def trace_match_unit(verified, partial, path, bound_lines, *args, **kwargs):
    trace_path = os.environ.get("OCTO_TEST_REFINEMENT_TRACE")
    if trace_path and verified and partial and path not in bound_lines:
        with open(trace_path, "a") as trace:
            trace.write(str(len(args[2][0].encode("utf-8"))) + "\n")
    return match_unit(*args, **kwargs)


class TraceRefinement(ast.NodeTransformer):
    """Pass loop state explicitly instead of inspecting another frame's locals."""

    replacements = 0

    def visit_FunctionDef(self, node):
        return node

    def visit_Call(self, node):
        self.generic_visit(node)
        if isinstance(node.func, ast.Name) and node.func.id == "match_unit":
            self.replacements += 1
            node.func.id = "trace_match_unit"
            node.args[:0] = [ast.Name(id=name, ctx=ast.Load())
                            for name in ("verified", "partial", "path", "bound_lines")]
        return node

sys.argv[0] = "-"
tree = ast.parse(sys.stdin.read(), "<stdin>")
instrument = TraceRefinement()
tree = instrument.visit(tree)
if instrument.replacements != 1:
    raise RuntimeError("expected one source-file matching call to instrument")
sys.setprofile(count_sides)
exec(compile(ast.fix_missing_locations(tree), "<stdin>", "exec"))
PY

    test_case "a complete large removed-side quote verifies within the production deadline"
    report="$(export OCTO_TEST_PYTHON="$real_python" OCTO_TEST_PROFILE="$TEST_TMP_DIR/profile.py"
    export OCTO_TEST_TRACE="$TEST_TMP_DIR/sides.log"
    PATH="$TEST_TMP_DIR/profile-bin:$PATH"
    COUNCIL_CONTEXT_FILES=("$TEST_TMP_DIR/large.diff")
    council_response_quote_verification_json "$TEST_TMP_DIR/large.md" "$evidence")"
    if jq -e '.verification_failed == false and .quotes_checked == 1 and .quotes_verified == 1
    and .quotes_verified_in_diff_removed == 1 and .quotes_verified_in_diff_added == 0
    and .quotes_partial == 0 and .fabricated == false' <<< "$report" >/dev/null &&
        [[ "$(wc -l < "$TEST_TMP_DIR/sides.log" | tr -d '[:space:]')" == 1 ]]; then
        test_pass
    else
        test_fail "complete removed-side quote lost verification: $report"
    fi

    for control in added-only partial-removed; do
        test_case "$control still checks the added side and preserves removed precedence"
        report="$(COUNCIL_CONTEXT_FILES=("$TEST_TMP_DIR/$control.diff");
        council_response_quote_verification_json "$TEST_TMP_DIR/control.md" "$evidence")"
        expected=added
        [[ "$control" != partial-removed ]] || expected=removed
        if jq -e --arg field "quotes_verified_in_diff_$expected" '.verification_failed == false
        and .quotes_verified == 1 and .[$field] == 1 and .quotes_partial == 0
        and .fabricated == false' <<< "$report" >/dev/null; then
            test_pass
        else
            test_fail "added-side control changed verification or partial reporting: $report"
        fi
    done

    # A mixed fence has real kept lines in the source and a separate removal.
    # Instrument the actual wrapper so fast hosts still detect redundant scans.
    python3 - "$TEST_TMP_DIR" "$evidence/src/kept.ts" <<'PY_MIXED'
import sys
from pathlib import Path
root = Path(sys.argv[1])
kept = [f"const keptValue{i:05d} = 1;" for i in range(30000)]
old = "const oldValue = loadPreviousValue(input);"
Path(sys.argv[2]).write_text("\n".join(kept) + "\n")
header = "diff --git a/src/kept.ts b/src/kept.ts\n--- a/src/kept.ts\n+++ b/src/kept.ts\n"
(root / "mixed.diff").write_text(header + "@@ -1 +1 @@\n-" + old + "\n+" + "unrelated " * 140000 + "\n")
(root / "mixed.md").write_text("src/kept.ts:1 reads:\n```diff\n-" + old + "\n" +
    "\n".join(" " + line for line in kept) + "\n```\nVERDICT: REVISE\n")
PY_MIXED

    test_case "complete kept code in a mixed fence skips added-side refinement"
    rm -f "$TEST_TMP_DIR/sides.log"
    report="$(export OCTO_TEST_PYTHON="$real_python" OCTO_TEST_PROFILE="$TEST_TMP_DIR/profile.py"
    export OCTO_TEST_TRACE="$TEST_TMP_DIR/sides.log"
    PATH="$TEST_TMP_DIR/profile-bin:$PATH"
    COUNCIL_CONTEXT_FILES=("$TEST_TMP_DIR/mixed.diff")
    council_response_quote_verification_json "$TEST_TMP_DIR/mixed.md" "$evidence")"
    if jq -e '.verification_failed == false and .quotes_verified == 1
    and .quotes_verified_in_diff_removed == 1 and .quotes_partial == 0
    and .fabricated == false' <<< "$report" >/dev/null &&
        [[ "$(wc -l < "$TEST_TMP_DIR/sides.log" | tr -d '[:space:]')" == 1 ]]; then
        test_pass
    else
        test_fail "complete kept code triggered redundant diff matching: $report"
    fi

    # A partial fence already verifies. Searching unrelated large cited files only
    # refines its report and must leave time for the remaining quotes.
    test_case "partial fences keep later unbound-file refinement bounded"
    python3 - "$TEST_TMP_DIR" <<'PY_PARTIAL_FILES'
import sys
from pathlib import Path

root = Path(sys.argv[1])
evidence = root / "evidence"
first = "const actualPrice = calculateActualPrice(input);"
last = "return applyActualTaxes(price, sailing);"
quotes = []
for index in range(100):
    padding = "x" * 1400000 if index else ""
    (evidence / f"file{index}.ts").write_text(first + "\n" + last + "\n" + padding)
    quotes.append(f"file{index}.ts:1 reads:\n```ts\n{first}\nreturn missing_{index};\n{last}\n```\n")
(root / "partial-files.md").write_text("\n".join(quotes) + "\nVERDICT: APPROVE\n")
PY_PARTIAL_FILES
    report="$(export OCTO_TEST_PYTHON="$real_python" OCTO_TEST_PROFILE="$TEST_TMP_DIR/profile.py"
    export OCTO_TEST_TRACE="$TEST_TMP_DIR/sides.log" OCTO_TEST_REFINEMENT_TRACE="$TEST_TMP_DIR/refinement.log"
    PATH="$TEST_TMP_DIR/profile-bin:$PATH"
    council_response_quote_verification_json "$TEST_TMP_DIR/partial-files.md" "$evidence")"
    refinement_bytes="$(awk '{total += $1} END {print total+0}' "$TEST_TMP_DIR/refinement.log" 2>/dev/null || printf 0)"
    if jq -e '.verification_failed == false and .quotes_verified == 100
    and .quotes_partial == 100 and .fabricated == false' <<< "$report" >/dev/null &&
        [[ -s "$TEST_TMP_DIR/refinement.log" ]] &&
        (( refinement_bytes <= 100 * 65536 )); then
        test_pass
    else
        test_fail "unbound partial refinement scanned $refinement_bytes bytes: $report"
    fi

    test_case "a complete small unbound file still refines a partial fence"
    first='const actualPrice = calculateActualPrice(input);'
    last='return applyActualTaxes(price, sailing);'
    printf '%s\n' "$first" "$last" > "$evidence/src/partial.ts"
    printf '%s\n' "$first" 'return actual;' "$last" 'const marker = loadMarker(input);' > "$evidence/src/complete.ts"
    printf 'src/partial.ts:1 reads:\n```ts\n%s\nreturn actual;\n%s\n```\n\nsrc/complete.ts:4 reads `const marker = loadMarker(input);`.\n' \
        "$first" "$last" > "$TEST_TMP_DIR/partial-small.md"
    rm -f "$TEST_TMP_DIR/refinement.log"
    report="$(export OCTO_TEST_PYTHON="$real_python" OCTO_TEST_PROFILE="$TEST_TMP_DIR/profile.py"
    export OCTO_TEST_TRACE="$TEST_TMP_DIR/sides.log" OCTO_TEST_REFINEMENT_TRACE="$TEST_TMP_DIR/refinement.log"
    PATH="$TEST_TMP_DIR/profile-bin:$PATH"
    council_response_quote_verification_json "$TEST_TMP_DIR/partial-small.md" "$evidence")"
    if jq -e '.verification_failed == false and .quotes_verified == 2
    and .quotes_partial == 0 and .fabricated == false' <<< "$report" >/dev/null &&
        [[ -s "$TEST_TMP_DIR/refinement.log" ]]; then
        test_pass
    else
        test_fail "bounded refinement lost a small complete source match: $report"
    fi

    test_case "large optional diff scans preserve an already verified partial fence"
    python3 - "$TEST_TMP_DIR" "$evidence" <<'PY_OPTIONAL_DIFF'
import sys
from pathlib import Path
root, evidence = map(Path, sys.argv[1:])
lines = [f"const actualValue{i:05d} = 1;" for i in range(18000)]
(evidence / "src/optional.ts").write_text("\n".join(lines) + "\n")
(root / "optional.md").write_text("src/optional.ts:1 reads:\n```ts\n" +
    "\n".join(lines) + "\nreturn fake;\n```\nVERDICT: APPROVE\n")
(root / "optional.diff").write_text(
    "diff --git a/src/optional.ts b/src/optional.ts\n--- a/src/optional.ts\n"
    "+++ b/src/optional.ts\n@@ -1,2 +1 @@\n-" + "unrelated " * 700000 +
    "\n-const previousPrice = loadPreviousPrice(input);\n+changed\n")
for name, quote in [("removed", "const previousPrice = loadPreviousPrice(input);"),
                    ("invented", "const inventedPrice = fetchInventedPrice(input);")]:
    prefix = (root / "optional.md").read_text().replace("VERDICT: APPROVE\n", "")
    (root / f"required-{name}.md").write_text(prefix +
        f"\nsrc/optional.ts:1 reads `{quote}`.\nVERDICT: APPROVE\n")
PY_OPTIONAL_DIFF
    report="$(COUNCIL_CONTEXT_FILES=("$TEST_TMP_DIR/optional.diff");
    council_response_quote_verification_json "$TEST_TMP_DIR/optional.md" "$evidence")"
    if jq -e '.verification_failed == false and .quotes_verified == 1
    and .quotes_partial == 1 and .fabricated == false' <<< "$report" >/dev/null; then
        test_pass
    else
        test_fail "optional diff matching discarded verified evidence: $report"
    fi

    for claim in removed invented; do
        test_case "exhausted optional work preserves required $claim matching"
        report="$(COUNCIL_CONTEXT_FILES=("$TEST_TMP_DIR/optional.diff");
        council_response_quote_verification_json "$TEST_TMP_DIR/required-$claim.md" "$evidence")"
        if jq -e --arg claim "$claim" '.verification_failed == false and .diff_unavailable == false
        and .quotes_partial == 1
        and (if $claim == "removed" then .quotes_verified == 2
            and .quotes_verified_in_diff_removed == 1 and .fabricated == false
            else .quotes_verified == 1 and .quotes_attributed_unverified == 1
            and .fabricated == true end)' <<< "$report" >/dev/null; then
            test_pass
        else
            test_fail "optional budget changed required evidence matching: $report"
        fi
    done

    test_case "distinct short elisions cannot exhaust source verification"
    python3 - "$TEST_TMP_DIR" "$evidence" <<'PY_SHORT_ELISIONS'
import sys
from pathlib import Path
root, evidence = map(Path, sys.argv[1:])
first = "const firstValue = loadActualPrice(input);"
last = "return applyActualTaxes(price, sailing);"
source = first + "\n" + "".join(f"r{i:05d} retained;\n" for i in range(60000)) + last + "\n"
(evidence / "src/elisions.ts").write_text(source + "x" * (1350085 - len(source)))
(root / "elisions.md").write_text("src/elisions.ts:1 reads:\n```ts\n" + first + "\n" +
    "".join(f"r{i:05d}...;\n" for i in reversed(range(60000))) + last + "\n```\nVERDICT: APPROVE\n")
PY_SHORT_ELISIONS
    report="$(council_response_quote_verification_json "$TEST_TMP_DIR/elisions.md" "$evidence")"
    if jq -e '.verification_failed == false and .quotes_verified == 1
    and .quotes_partial == 1 and .fabricated == false' <<< "$report" >/dev/null; then
        test_pass
    else
        test_fail "report-only elision matching discarded verified evidence: $report"
    fi

    test_summary
}

council_source_claim_modifiers_cases() {
    # Later source claims retain ownership even when the subject says "itself".
    source "${COUNCIL_LIB_ROOT:-$PROJECT_ROOT}/scripts/lib/council.sh"
    test_suite "Council source claim modifiers"

    evidence="$TEST_TMP_DIR/evidence"
    mkdir -p "$evidence/src"
    real='const actualPrice = calculateActualPrice(input);'
    fake='const inventedPrice = calculateInventedPrice(input);'
    printf '%s\n' "$real" > "$evidence/src/pricing.ts"
    git -C "$evidence" init -q
    git -C "$evidence" add src/pricing.ts
    git -C "$evidence" -c user.name=Test -c user.email=test@example.invalid \
        -c core.hooksPath=/dev/null commit -qm fixture
    for conjunction in but however whereas and; do
        for subject in file source code; do
            for ownership in source-real source-invented reviewer-input; do
                test_case "$conjunction the $subject itself retains $ownership ownership"
                introduction="a fixture I built as a test, $conjunction the $subject itself reads"
                quote="$fake"
                assertion='.quotes_attributed_unverified == 1 and .quotes_unverifiable_proposed == 0 and .fabricated == true'
                if [[ "$ownership" == source-real ]]; then
                    quote="$real"
                    assertion='.quotes_verified == 2 and .quotes_unverifiable_proposed == 0 and .fabricated == false'
                elif [[ "$ownership" == reviewer-input ]]; then
                    introduction="$introduction a row I carefully built as"
                    assertion='.quotes_unverifiable_proposed == 1 and .quotes_attributed_unverified == 0 and .fabricated == false'
                fi
                response="$TEST_TMP_DIR/response.md"
                printf 'src/pricing.ts:1 contains %s `%s`.\nsrc/pricing.ts:1 reads `%s`.\nVERDICT: REVISE\n' \
                    "$introduction" "$quote" "$real" > "$response"
                report="$(council_response_quote_verification_json "$response" "$evidence")"
                if jq -e ".verification_failed == false and ($assertion)" <<< "$report" >/dev/null; then
                    test_pass
                else
                    test_fail "source-claim ownership changed: $report"
                fi
            done
        done
    done
    test_summary
}

council_source_subjects_cases() {
    # Later sentences need their own source subject before a quote is attributed.
    source "${COUNCIL_LIB_ROOT:-$PROJECT_ROOT}/scripts/lib/council.sh"
    test_suite "Council later source subjects"
    evidence="$TEST_TMP_DIR/evidence"
    mkdir -p "$evidence/src"
    real='const actualPrice = calculateActualPrice(input);'
    fake='const inventedPrice = calculateInventedPrice(input);'
    printf '%s\n' "$real" > "$evidence/src/pricing.ts"
    git -C "$evidence" init -q
    git -C "$evidence" add src/pricing.ts
    git -C "$evidence" -c user.name=Test -c user.email=test@example.invalid -c core.hooksPath=/dev/null commit -qm fixture
    for boundary in '.' ';' '?'; do
        for owner in 'My calculated estimate is' 'My repro has' 'The file contains' 'The source itself computes'; do
            for content in arithmetic code; do
                test_case "$boundary $owner preserves $content ownership"
                quote="$fake"
                [[ "$content" == arithmetic ]] && quote='1_000 * 2_000 = 2_000_000'
                response="$TEST_TMP_DIR/response.md"
                printf 'src/pricing.ts:1%s %s `%s`.\nsrc/pricing.ts:1 reads `%s`.\nVERDICT: REVISE\n' \
                    "$boundary" "$owner" "$quote" "$real" > "$response"
                report="$(council_response_quote_verification_json "$response" "$evidence")"
                assertion='.quotes_attributed_unverified == 0 and .fabricated == false'
                [[ "$owner" == The* ]] && assertion='.quotes_attributed_unverified == 1 and .fabricated == true'
                if jq -e ".verification_failed == false and ($assertion)" <<< "$report" >/dev/null; then
                    test_pass
                else
                    test_fail "later subject misattributed: $report"
                fi
            done
        done
    done
    # A patch-introduction sentence continues the preceding recommendation, while
    # a later current-source assertion must still verify its own quoted code.
    for lead in 'I recommend this patch. Apply it as follows:' 'We should fix this. Here is the patch:'; do
        for continuation in proposal source-claim; do
            test_case "$lead retains $continuation ownership"
            response="$TEST_TMP_DIR/response.md"
            introduction="$lead"
            assertion='.quotes_unverifiable_proposed == 1 and .quotes_unverified == 0 and .fabricated == false'
            if [[ "$continuation" == source-claim ]]; then
                introduction="$lead The file contains:"
                assertion='.quotes_attributed_unverified == 1 and .quotes_unverifiable_proposed == 0 and .fabricated == true'
            fi
            printf 'src/pricing.ts:1: %s\n```ts\n%s\n```\nsrc/pricing.ts:1 reads `%s`.\nVERDICT: REVISE\n' \
                "$introduction" "$fake" "$real" > "$response"
            report="$(council_response_quote_verification_json "$response" "$evidence")"
            if jq -e ".verification_failed == false and ($assertion)" <<< "$report" >/dev/null; then
                test_pass
            else
                test_fail "patch lead-in ownership changed: $report"
            fi
        done
    done
    # Clause punctuation and ownership words inside an earlier code span are data.
    # Use the production parser, including equal-width Markdown delimiters.
    for snippet in '`old(); old();`' '`a! b? c. d; e`' '``old(); `old`; next``'; do
        for continuation in proposal source-claim; do
            test_case "$snippet preserves $continuation after quoted punctuation"
            lead="I recommend replacing $snippet with"
            assertion='.quotes_unverifiable_proposed == 1 and .quotes_unverified == 0 and .fabricated == false'
            if [[ "$continuation" == source-claim ]]; then
                lead="$lead a replacement. The file contains"
                assertion='.quotes_unverified == 1 and .quotes_unverifiable_proposed == 0 and .fabricated == true'
            fi
            printf 'src/pricing.ts:1: %s `%s`.\nVERDICT: REVISE\n' \
                "$lead" "$fake" > "$response"
            report="$(council_response_quote_verification_json "$response" "$evidence")"
            if jq -e ".verification_failed == false and ($assertion)" <<< "$report" >/dev/null; then
                test_pass
            else
                test_fail "quoted punctuation changed ownership: $report"
            fi
        done
    done
    test_case "a proposal word only inside code cannot excuse a later invented quote"
    printf 'src/pricing.ts:1: `recommend();` followed by `%s`.\nsrc/pricing.ts:1 reads `%s`.\n' \
        "$fake" "$real" > "$response"
    report="$(council_response_quote_verification_json "$response" "$evidence")"
    if jq -e '.verification_failed == false and .quotes_unverifiable_proposed == 0
    and .quotes_unverified == 1' <<< "$report" >/dev/null; then
        test_pass
    else
        test_fail "code-only proposal word escaped verification: $report"
    fi
    # A previous first-person calculation cannot excuse a new explicit source claim.
    for estimator in 'I estimate' 'we compute' 'I calculate'; do
        for boundary in '.' ';' '!' '?'; do
            test_case "#1304: an earlier $estimator clause cannot hide a later source claim after $boundary"
            response="$TEST_TMP_DIR/estimate-source.md"
            printf 'src/pricing.ts:1 reads `%s`.\nsrc/pricing.ts:1 %s the cost%s The file contains `8 + 10 + 0.5 = 18.5 KB`.\nVERDICT: APPROVE\n' \
                "$real" "$estimator" "$boundary" > "$response"
            report="$(council_response_quote_verification_json "$response" "$evidence")"
            if jq -e '.quotes_checked == 2 and .quotes_verified == 1 and .quotes_attributed == 2
                and .quotes_unverified == 1 and .fabricated == true' <<< "$report" >/dev/null; then
                test_pass
            else
                test_fail "earlier estimate suppressed source verification: $report"
            fi
        done
        test_case "#1304: $estimator in the current clause remains the seat's arithmetic"
        printf 'src/pricing.ts:1 contains the baseline and %s `8 + 10 + 0.5 = 18.5 KB`.\nVERDICT: APPROVE\n' \
            "$estimator" > "$response"
        report="$(council_response_quote_verification_json "$response" "$evidence")"
        if jq -e '.quotes_checked == 0 and .quotes_attributed == 0 and .fabricated == false' <<< "$report" >/dev/null; then
            test_pass
        else
            test_fail "current-clause estimate misclassified as source: $report"
        fi
    done

    # A first-person introduction cannot take ownership back from a later source
    # subject. Search offsets must retain the original start-of-gap anchor.
    for estimator in 'I estimate' 'we compute' 'I calculate'; do
        for boundary in '.' ';' '!' '?'; do
            test_case "a source subject after $boundary $estimator still owns its invented arithmetic"
            printf 'src/pricing.ts:1 reads `%s`.\nsrc/pricing.ts:1%s %s the cost, but the file contains `8 + 10 + 0.5 = 18.5 KB`.\nVERDICT: APPROVE\n' \
                "$real" "$boundary" "$estimator" > "$response"
            report="$(council_response_quote_verification_json "$response" "$evidence")"
            if jq -e '.quotes_checked == 2 and .quotes_verified == 1 and .quotes_attributed == 2
                and .quotes_unverified == 1 and .fabricated == true' <<< "$report" >/dev/null; then
                test_pass
            else
                test_fail "sentence boundary rebased the estimate anchor: $report"
            fi
        done
    done

    test_summary
}

council_table_cells_cases() {
    # Table-only quote decoding must stay within a rendered GFM cell.
    source "$PROJECT_ROOT/scripts/lib/council.sh"
    test_suite "Council table cell quote boundaries"
    ROOT="$(mktemp -d "$TEST_TMP_DIR/table-cells.XXXXXX")"
    mkdir -p "$ROOT/src"
    printf 'export const pattern = /alpha|beta/;\n' > "$ROOT/src/regex-3125.ts"
    printf 'export const pattern = /alpha|beta|gamma/;\n' > "$ROOT/src/cell-boundary.ts"
    printf 'export const pattern = /alpha| beta/;\n' > "$ROOT/src/multiline-cell.ts"
    # Definitive negative grounding requires a readable complete diff.
    git -C "$ROOT" init -q
    git -C "$ROOT" add src
    git -C "$ROOT" -c user.name=Test -c user.email=test@example.invalid \
        -c core.hooksPath=/dev/null commit -qm fixture
    unset OCTOPUS_COUNCIL_DIFF_BASE
    _resp() { local f; f="$(mktemp "$TEST_TMP_DIR/response.XXXXXX")"; printf '%s\n' "$1" > "$f"; printf '%s\n' "$f"; }
    _report() { council_response_quote_verification_json "$1" "$ROOT"; }

    # Table escaping is valid only inside one rendered cell, not across cells,
    # across rows, or in excess cells discarded by the renderer.
    printf 'export const pattern = /alpha|beta|gamma/;\n' > "$ROOT/src/cell-boundary.ts"
    test_case "#1224: a code span crossing an unescaped table separator stays literal"
    cross_cell="$(_resp '| File | Code | Note |
|---|---|---|
| src/cell-boundary.ts:1 | `export const pattern = /alpha\|beta|gamma/;` |
VERDICT: APPROVE')"
    r="$(_report "$cross_cell")"
    if jq -e '.quotes_checked == 1 and .quotes_verified == 0 and .fabricated == true' <<< "$r" >/dev/null; then test_pass; else test_fail "report: $r"; fi

    test_case "#1224: an ignored excess table cell cannot enable pipe decoding"
    excess_cell="$(_resp '| File | Note |
|---|---|
| src/regex-3125.ts:1 | note | `export const pattern = /alpha\|beta/;` |
VERDICT: APPROVE')"
    r="$(_report "$excess_cell")"
    if jq -e '.quotes_checked == 1 and .quotes_verified == 0 and .fabricated == true' <<< "$r" >/dev/null; then test_pass; else test_fail "report: $r"; fi

    printf 'export const pattern = /alpha| beta/;\n' > "$ROOT/src/multiline-cell.ts"
    test_case "#1224: a code span crossing table rows cannot enable pipe decoding"
    cross_row="$(_resp '| File | Code |
|---|---|
src/multiline-cell.ts:1 | `export const pattern = /alpha\|
beta/;` | note
VERDICT: APPROVE')"
    r="$(_report "$cross_row")"
    if jq -e '.quotes_checked == 1 and .quotes_verified == 0 and .fabricated == true' <<< "$r" >/dev/null; then test_pass; else test_fail "report: $r"; fi

    test_case "#1224: all pipes escaped inside a single table cell still verify"
    single_cell="$(_resp '| File | Code |
|---|---|
| src/cell-boundary.ts:1 | `export const pattern = /alpha\|beta\|gamma/;` |
VERDICT: APPROVE')"
    r="$(_report "$single_cell")"
    if jq -e '.quotes_checked == 1 and .quotes_verified == 1 and .fabricated == false' <<< "$r" >/dev/null; then test_pass; else test_fail "report: $r"; fi

    for wrapper in comment div script cdata instruction declaration; do
        case "$wrapper" in
            comment) opening='<!--'; closing='-->' ;;
            div) opening='<div>'; closing='</div>' ;;
            script) opening='<script>'; closing='</script>' ;;
            cdata) opening='<![CDATA['; closing=']]>' ;;
            instruction) opening='<?target'; closing='?>' ;;
            declaration) opening='<!DOCTYPE'; closing='>' ;;
        esac
        test_case "#1224: table-shaped text in an HTML $wrapper block stays literal"
        html_table="$(_resp "$opening
| File | Code |
|---|---|
| src/regex-3125.ts:1 | \`export const pattern = /alpha\\|beta/;\` |
$closing
VERDICT: APPROVE")"
        r="$(_report "$html_table")"
        if jq -e '.quotes_checked == 1 and .quotes_verified == 0 and .fabricated == true' <<< "$r" >/dev/null; then test_pass; else test_fail "report: $r"; fi
    done

    test_case "#1224: a table after an HTML comment terminator still decodes"
    closed_html="$(_resp '<!-- comment -->
| File | Code |
|---|---|
| src/regex-3125.ts:1 | `export const pattern = /alpha\|beta/;` |
VERDICT: APPROVE')"
    r="$(_report "$closed_html")"
    if jq -e '.quotes_checked == 1 and .quotes_verified == 1 and .fabricated == false' <<< "$r" >/dev/null; then test_pass; else test_fail "report: $r"; fi

    test_case "#1224: a table after a blank-line-terminated HTML block still decodes"
    closed_html="$(_resp '<div>raw HTML</div>

| File | Code |
|---|---|
| src/regex-3125.ts:1 | `export const pattern = /alpha\|beta/;` |
VERDICT: APPROVE')"
    r="$(_report "$closed_html")"
    if jq -e '.quotes_checked == 1 and .quotes_verified == 1 and .fabricated == false' <<< "$r" >/dev/null; then test_pass; else test_fail "report: $r"; fi

    test_case "#1224: entity-encoded delimiters cannot create a table"
    entity_table="$(_resp '| File | Code |
&#124;---&#124;---&#124;
| src/regex-3125.ts:1 | `export const pattern = /alpha\|beta/;` |
VERDICT: APPROVE')"
    r="$(_report "$entity_table")"
    if jq -e '.quotes_checked == 1 and .quotes_verified == 0 and .fabricated == true' <<< "$r" >/dev/null; then test_pass; else test_fail "report: $r"; fi

    test_case "#1224: a pipe-free single-column table header is valid"
    single_column="$(_resp 'Code
|---|
| src/regex-3125.ts:1 reads `export const pattern = /alpha\|beta/;` |
VERDICT: APPROVE')"
    r="$(_report "$single_column")"
    if jq -e '.quotes_checked == 1 and .quotes_verified == 1 and .fabricated == false' <<< "$r" >/dev/null; then test_pass; else test_fail "report: $r"; fi

    test_case "#1224: a nonempty pipe-free body row does not end a table"
    pipe_free_body="$(_resp '| File | Code |
|---|---|
continued
| src/regex-3125.ts:1 | `export const pattern = /alpha\|beta/;` |
VERDICT: APPROVE')"
    r="$(_report "$pipe_free_body")"
    if jq -e '.quotes_checked == 1 and .quotes_verified == 1 and .fabricated == false' <<< "$r" >/dev/null; then test_pass; else test_fail "report: $r"; fi

    test_case "#1224: entity decoding preserves offsets before a real table quote"
    entity_offsets="$(_resp 'Pr\u00e9face &amp; &#x1F419;

| File | Code |
|---|---|
| &amp; src/regex-3125.ts:1 | `export const pattern = /alpha\|beta/;` |
VERDICT: APPROVE')"
    r="$(_report "$entity_offsets")"
    if jq -e '.quotes_checked == 1 and .quotes_verified == 1 and .fabricated == false' <<< "$r" >/dev/null; then test_pass; else test_fail "report: $r"; fi

    test_case "#1224: an entity pipe inside a real cell does not split it"
    entity_cell="$(_resp '| File | Code |
|---|---|
| src/regex-3125.ts:1 | &#124; `export const pattern = /alpha\|beta/;` |
VERDICT: APPROVE')"
    r="$(_report "$entity_cell")"
    if jq -e '.quotes_checked == 1 and .quotes_verified == 1 and .fabricated == false' <<< "$r" >/dev/null; then test_pass; else test_fail "report: $r"; fi

    test_summary
}

council_verdict_starter_cases() {
    test_suite "Council verdict starter summary selection"

    fixture="$TEST_TMP_DIR"
    selected="$fixture/requested run/summary.json"
    newer="$fixture/newer run/summary.json"
    mkdir -p "$(dirname "$selected")" "$(dirname "$newer")"
    printf '%s\n' '{"command":"council","run_id":"requested","status":"partial","quorum":{"met":false},"seats":[]}' > "$selected"
    printf '%s\n' '{"command":"council","run_id":"newer","status":"completed","quorum":{"met":true},"seats":[]}' > "$newer"
    touch -t 202001010000 "$selected"
    printf '%s\n' '{"command":"debate","run_id":"wrong","status":"completed","quorum":{"met":true},"seats":[]}' > "$fixture/wrong.json"
    printf '%s\n' '{"command":"council"' > "$fixture/malformed.json"
    cat "$selected" "$newer" > "$fixture/multiple.json"

    for host in skills codex-skills; do
        skill="$PROJECT_ROOT/$host/octopus-starter-pack/council-verdicts/SKILL.md"
        recipe="$fixture/read-$host.sh"

        test_case "$host gives an explicit summary priority over a newer run"
        awk '/^## Read the selected summary$/ { section = 1 }
         section && /^```bash$/ { code = 1; next }
         code && /^```$/ { exit }
         code { print }' "$skill" > "$recipe"
        if grep -Fq 'Use the `summary.json` path supplied by the user, even if another run is newer.' "$skill" &&
           [[ -s "$recipe" ]] &&
           summary="$(COUNCIL_SUMMARY_PATH="$selected" bash "$recipe")" &&
           jq -e '.run_id == "requested" and .quorum.met == false' <<< "$summary" >/dev/null; then
            test_pass
        else
            test_fail "the supplied run did not control the verdict"
        fi

        for unavailable in missing wrong malformed multiple; do
            test_case "$host rejects $unavailable evidence without selecting a different run"
            if [[ -s "$recipe" ]] &&
               ! COUNCIL_SUMMARY_PATH="$fixture/$unavailable.json" bash "$recipe" > "$fixture/output" 2> "$fixture/error" &&
               [[ ! -s "$fixture/output" && -s "$fixture/error" ]]; then
                test_pass
            else
                test_fail "an invalid selection did not stop the workflow"
            fi
        done
    done

    test_summary
}

run_isolated_test_groups --supervised \
    council_boilerplate_exclusion_cases \
    council_bounded_reading_cases \
    council_confined_preview_cases \
    council_content_match_proximity_cases \
    council_diff_short_circuit_cases \
    council_source_claim_modifiers_cases \
    council_source_subjects_cases \
    council_table_cells_cases \
    council_verdict_starter_cases
