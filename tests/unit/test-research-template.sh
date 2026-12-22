#!/usr/bin/env bash
# Unit tests for Research Report Template standardization across
# commands/research.md, .claude/skills/skill-deep-research/SKILL.md,
# flow-discover SKILL.md, and skills/flow-discover/references/synthesize.md.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Research Report Template Standardization"

RESEARCH_CMD="$PROJECT_ROOT/commands/research.md"
DEEP_RESEARCH_SKILL="$PROJECT_ROOT/.claude/skills/skill-deep-research/SKILL.md"
DISCOVER_SKILL_CLAUDE="$PROJECT_ROOT/.claude/skills/flow-discover/SKILL.md"
DISCOVER_SKILL_SHARED="$PROJECT_ROOT/skills/flow-discover/SKILL.md"
DISCOVER_SYNTHESIZE="$PROJECT_ROOT/skills/flow-discover/references/synthesize.md"

test_case "commands/research.md exists and has valid YAML frontmatter"
if assert_file_exists "$RESEARCH_CMD" "commands/research.md must exist" &&
   python3 - "$RESEARCH_CMD" <<'PY'
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
lines = text.splitlines()
assert lines and lines[0] == "---", "missing opening YAML frontmatter delimiter"
closing = next((i for i in range(1, len(lines)) if lines[i] == "---"), None)
assert closing is not None, "missing closing YAML frontmatter delimiter"
fm = "\n".join(lines[1:closing])
assert "command: research" in fm, "frontmatter must declare 'command: research'"
assert "disable-model-invocation: true" in fm, "frontmatter must preserve disable-model-invocation: true"
assert "description:" in fm, "frontmatter must include description"
assert not any(line.startswith("name:") for line in lines[1:closing]), "command frontmatter must not use name:"
PY
then
    test_pass
else
    test_fail "commands/research.md must exist and declare valid YAML frontmatter with 'command: research'"
fi

test_case "commands/research.md defines all 5 mandatory report sections in exact order"
if python3 - "$RESEARCH_CMD" <<'PY'
import sys
from pathlib import Path

lines = Path(sys.argv[1]).read_text(encoding="utf-8").splitlines()
expected = [
    "## Executive Summary",
    "## Themes",
    "## Key Takeaways",
    "## Sources",
    "## Methodology",
]
positions = {}
for idx, line in enumerate(lines, start=1):
    stripped = line.strip()
    if stripped in expected and stripped not in positions:
        positions[stripped] = idx

missing = [heading for heading in expected if heading not in positions]
assert not missing, f"missing canonical template sections: {missing}"

ordered = [positions[heading] for heading in expected]
assert ordered == sorted(ordered), (
    "sections are out of order: "
    + ", ".join(f"{h}@L{positions[h]}" for h in expected)
)
PY
then
    test_pass
else
    test_fail "commands/research.md must contain all 5 canonical headings in exact order"
fi

test_case "commands/research.md documents expected details for all 5 template sections"
if python3 - "$RESEARCH_CMD" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
checks = [
    (r"confidence level", "Executive Summary must mention confidence level"),
    (r"agreement.*dissent|dissent.*agreement", "Themes must mention cross-provider agreement and dissent"),
    (r"independent corroboration.*two independent sources", "Themes must require two independent sources for corroboration claims"),
    (r"dissent", "Themes must mention dissent markers"),
    (r"subsections inside `## Themes`", "Themes must state alternate views render as subsections inside ## Themes"),
    (r"actionable,\s*prioritized|prioritized\s+actionable", "Key Takeaways must require actionable prioritized conclusions"),
    (r"publication/access context", "Sources must require publication/access context"),
    (r"provider attribution", "Sources must require provider attribution"),
    (r"providers queried", "Methodology must list providers queried"),
    (r"scope bounds", "Methodology must document scope bounds"),
    (r"blind spots.*limitations|limitations.*blind spots", "Methodology must document blind spots and limitations"),
]
for pattern, message in checks:
    assert re.search(pattern, text, re.IGNORECASE), message
PY
then
    test_pass
else
    test_fail "commands/research.md is missing required guidance for one or more template sections"
fi

test_case "commands/research.md documents the Citation & Attribution Quality Rule"
if python3 - "$RESEARCH_CMD" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
assert "Citation & Attribution Quality Rule" in text, "missing Citation & Attribution Quality Rule heading"
assert "[Source 1]" in text, "must show numbered source citation example [Source 1]"
assert "[Source N]" in text, "must document [Source N] citation notation"
assert "[Inference]" in text, "must document explicit [Inference] tag"
assert re.search(r"## Sources", text), "rule must reference ## Sources"
assert re.search(r"fail the research quality gate", text, re.IGNORECASE), (
    "must explicitly state that unsupported claims fail the research quality gate"
)
PY
then
    test_pass
else
    test_fail "commands/research.md must explicitly document the source-or-inference attribution quality rule"
fi

test_case "skill-deep-research SKILL.md enforces the canonical 5-section contract and attribution rule"
if assert_file_exists "$DEEP_RESEARCH_SKILL" ".claude/skills/skill-deep-research/SKILL.md must exist" &&
   python3 - "$DEEP_RESEARCH_SKILL" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
lines = text.splitlines()
assert len(lines) <= 500, f"skill-deep-research SKILL.md exceeded line budget: {len(lines)}"
assert "<HARD-GATE>" in text and "</HARD-GATE>" in text, "must preserve HARD-GATE tags"
assert "orchestrate.sh" in text, "must preserve orchestrate.sh execution contract"
assert "🧭 Antigravity CLI: ${agy_status}" in text, "must preserve Antigravity CLI availability row"

expected = [
    "## Executive Summary",
    "## Themes",
    "## Key Takeaways",
    "## Sources",
    "## Methodology",
]
positions = [text.find(h) for h in expected]
missing = [h for h, pos in zip(expected, positions) if pos == -1]
assert not missing, f"skill-deep-research SKILL.md missing canonical headings: {missing}"
assert positions == sorted(positions), f"skill-deep-research SKILL.md headings out of order: {positions}"

assert "[Source N]" in text, "skill-deep-research SKILL.md missing [Source N] attribution rule"
assert "[Inference]" in text, "skill-deep-research SKILL.md missing [Inference] attribution rule"
assert re.search(r"subsections inside `## Themes`", text, re.IGNORECASE), (
    "skill-deep-research SKILL.md must state that alternate formats render as subsections inside ## Themes"
)
assert re.search(r"fail the research quality gate", text, re.IGNORECASE), (
    "skill-deep-research SKILL.md must enforce fail-closed quality gate on unsupported claims"
)
PY
then
    test_pass
else
    test_fail ".claude/skills/skill-deep-research/SKILL.md must enforce the 5-section contract and [Source N]/[Inference] rule"
fi

test_case "flow-discover skill aligns with the 5-section research report template and attribution rule"
if assert_file_exists "$DISCOVER_SKILL_CLAUDE" ".claude/skills/flow-discover/SKILL.md must exist" &&
   assert_file_exists "$DISCOVER_SKILL_SHARED" "skills/flow-discover/SKILL.md must exist" &&
   cmp -s "$DISCOVER_SKILL_CLAUDE" "$DISCOVER_SKILL_SHARED" &&
   python3 - "$DISCOVER_SKILL_SHARED" <<'PY'
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
lines = text.splitlines()
assert len(lines) <= 200, f"flow-discover SKILL.md exceeded concise line budget: {len(lines)}"
for token in ("Executive Summary", "Themes", "Key Takeaways", "Sources", "Methodology", "[Source N]", "[Inference]"):
    assert token in text, f"flow-discover SKILL.md missing alignment token: {token}"
PY
then
    test_pass
else
    test_fail "flow-discover SKILL.md must align cleanly with the 5-section template and stay in sync with .claude/skills"
fi

test_case "flow-discover synthesize reference enforces the canonical 5-section contract and preserves evidence markers"
if assert_file_exists "$DISCOVER_SYNTHESIZE" "skills/flow-discover/references/synthesize.md must exist" &&
   python3 - "$DISCOVER_SYNTHESIZE" <<'PY'
import re
import sys
from pathlib import Path

text = Path(sys.argv[1]).read_text(encoding="utf-8")
step6 = text.split("### STEP 7:", 1)[0]

expected = [
    "## Executive Summary",
    "## Themes",
    "## Key Takeaways",
    "## Sources",
    "## Methodology",
]
positions = [step6.find(h) for h in expected]
missing = [h for h, pos in zip(expected, positions) if pos == -1]
assert not missing, f"synthesize.md STEP 6 missing canonical headings: {missing}"
assert positions == sorted(positions), f"synthesize.md STEP 6 headings out of order: {positions}"

assert "[Source N]" in step6, "synthesize.md missing [Source N] attribution rule"
assert "[Inference]" in step6, "synthesize.md missing [Inference] attribution rule"
assert "[inference]" in step6, "synthesize.md must preserve lowercase [inference] evidence-gate marker"
assert re.search(r"subsections inside `## Themes`", step6, re.IGNORECASE), (
    "synthesize.md must state that alternate formats render as subsections inside ## Themes"
)
assert "probe-synthesis-${RUN_ID:?}.md" in text, "synthesize.md must require the current run ID in its result path"
assert "research-verify" in text, "synthesize.md must preserve research-verify gate"
assert "Perplexity" in text, "synthesize.md must preserve Perplexity attribution indicator"
assert "Key Takeaways" in text and "Key Findings" in text, "synthesize.md STEP 7 must extract Key Takeaways alongside legacy Key Findings"
PY
then
    test_pass
else
    test_fail "skills/flow-discover/references/synthesize.md must enforce the 5-section contract and preserve evidence markers"
fi

test_case "research template surfaces contain zero external URLs or local host path leaks"
if python3 - "$RESEARCH_CMD" "$DEEP_RESEARCH_SKILL" "$DISCOVER_SKILL_CLAUDE" "$DISCOVER_SKILL_SHARED" "$DISCOVER_SYNTHESIZE" <<'PY'
import re
import sys
from pathlib import Path

disallowed_patterns = [
    r"https?://",
    r"/Users/[A-Za-z0-9_.-]+",
    r"/home/[A-Za-z0-9_.-]+",
]
for raw_path in sys.argv[1:]:
    path = Path(raw_path)
    text = path.read_text(encoding="utf-8")
    for pattern in disallowed_patterns:
        match = re.search(pattern, text)
        assert match is None, f"{path}: disallowed URL or host path match {match.group(0)!r}"
PY
then
    test_pass
else
    test_fail "found disallowed external URL or local host path in research template files"
fi

test_case "research template surfaces align on [Source 1]/[S001] and [Inference]/[inference] markers"
if python3 - "$RESEARCH_CMD" "$DEEP_RESEARCH_SKILL" "$DISCOVER_SYNTHESIZE" <<'PY'
import sys
from pathlib import Path

for raw_path in sys.argv[1:]:
    path = Path(raw_path)
    text = path.read_text(encoding="utf-8")
    for token in ("[Source 1]", "[S001]", "[Inference]", "[inference]"):
        assert token in text, f"{path}: missing aligned marker documentation {token!r}"
PY
then
    test_pass
else
    test_fail "commands/research.md, skill-deep-research/SKILL.md, and synthesize.md must stay aligned on [Source 1]/[S001] and [Inference]/[inference]"
fi

test_case "canonical 5-section report with [Source 1] and [Inference] passes research_verify_synthesis"
if (
    # shellcheck source=../../scripts/lib/research-evidence.sh
    source "$PROJECT_ROOT/scripts/lib/research-evidence.sh"
    run_dir="$TEST_TMP_DIR/canonical-template-verify"
    mkdir -p "$run_dir/snapshots"
    printf '%s\n' '{"source_id":"S001","url":"https://example.test/telemetry","canonical_url":"https://example.test/telemetry","publisher":"example.test","provider_artifact":"codex-probe.md","retrieved_at":"2026-01-01T00:00:00Z","fetch_status":"fetched","reason":"","content_sha256":"abc123","independence_key":"content:abc123"}' > "$run_dir/sources.jsonl"
    printf '%s\n' '<p>Usage reached 42% across surveyed production deployments.</p>' > "$run_dir/snapshots/S001.body"

    draft="$run_dir/canonical-report.md"
    cat > "$draft" <<'EOF'
## Executive Summary
Adoption is growing steadily across production teams with High confidence based on verified telemetry [Source 1].

## Themes
### Theme 1: Adoption Trajectory
Usage reached 42% [Source 1].
Shorthand ledger references also confirm 42% adoption [S001].
We expect 55% [Inference].
Forecast growth remains plausible at 60% [Inference: linear projection].

## Key Takeaways
1. **Prioritize rollout** — anchored by 42% observed adoption [Source 1].
2. **Plan capacity** — prepare for 55% target utilization next cycle [Inference].

## Sources
1. `https://example.test/telemetry` — Production Telemetry Report, accessed via Codex ([Source 1])

## Methodology
- **Providers queried:** Codex, Antigravity, Claude (standard intensity)
- **Search & synthesis approach:** Multi-provider probe with mechanical evidence verification
- **Scope bounds:** Production deployments only; excludes local dev sandboxes
- **Known blind spots & limitations:** Single primary telemetry snapshot; forward estimates are tagged as inference
EOF

    RESEARCH_RUN_DIR="$run_dir" research_verify_synthesis "$draft" || exit 1
    python3 - "$run_dir/verification.json" "$run_dir/claims.jsonl" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "passed", f"expected passed status, got {report}"
assert report["failures"] == 0, f"expected 0 failures, got {report}"
assert report["warnings"] == 0, f"expected 0 warnings, got {report}"
assert report["claims_checked"] > 0, f"expected claims_checked > 0, got {report}"

claims = [json.loads(line) for line in Path(sys.argv[2]).read_text(encoding="utf-8").splitlines() if line.strip()]
assert claims, "expected recorded claims in claims.jsonl"
assert any("S001" in claim.get("source_ids", []) for claim in claims), f"expected S001 in claims: {claims}"
PY
)
then
    test_pass
else
    test_fail "canonical 5-section report with [Source 1] and [Inference] failed research_verify_synthesis"
fi

test_case "research_verify_synthesis supports non-padded S1 ledger IDs when ## Sources is absent"
if (
    # shellcheck source=../../scripts/lib/research-evidence.sh
    source "$PROJECT_ROOT/scripts/lib/research-evidence.sh"

    s1_dir="$TEST_TMP_DIR/canonical-s1-verify"
    mkdir -p "$s1_dir/snapshots"
    printf '%s\n' '{"source_id":"S1","fetch_status":"fetched","independence_key":"content:s1"}' > "$s1_dir/sources.jsonl"
    printf '%s\n' '<p>Usage reached 42%.</p>' > "$s1_dir/snapshots/S1.body"
    printf '%s\n' 'Usage reached 42% [Source 1].' > "$s1_dir/draft.md"
    RESEARCH_RUN_DIR="$s1_dir" research_verify_synthesis "$s1_dir/draft.md" || exit 1
    python3 - "$s1_dir/verification.json" "$s1_dir/claims.jsonl" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "passed" and report["failures"] == 0 and report["claims_checked"] == 1, report
claim = json.loads(Path(sys.argv[2]).read_text(encoding="utf-8").splitlines()[0])
assert claim["source_ids"] == ["S1"], claim
PY
)
then
    test_pass
else
    test_fail "research_verify_synthesis failed non-padded S1 compatibility check"
fi

test_case "research_verify_synthesis enforces fail-closed boundaries for [Source N] and [Inference]"
if (
    # shellcheck source=../../scripts/lib/research-evidence.sh
    source "$PROJECT_ROOT/scripts/lib/research-evidence.sh"

    neg_dir="$TEST_TMP_DIR/canonical-negative-verify"
    mkdir -p "$neg_dir/snapshots"
    printf '%s\n' '{"source_id":"S001","fetch_status":"fetched","independence_key":"content:s001"}' > "$neg_dir/sources.jsonl"
    printf '%s\n' '<p>Usage reached 42%.</p>' > "$neg_dir/snapshots/S001.body"
    cat > "$neg_dir/draft.md" <<'EOF'
We expect 55% containing "[Inference]" as a literal.
We expect 55% containing '[Inference]' as a literal.
We expect 55% containing `[Inference]` as a literal.
We expect 55% by Inference alone.
We expect 55% [Inferences are cheap].
Usage reached 42% [Source 999].
Usage reached 99% [Source 1].
EOF
    neg_rc=0
    RESEARCH_RUN_DIR="$neg_dir" research_verify_synthesis "$neg_dir/draft.md" || neg_rc=$?
    [[ "$neg_rc" -ne 0 ]] || exit 1
    python3 - "$neg_dir/verification.json" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "failed", report
expected = [
    (1, "missing_citation"),
    (2, "missing_citation"),
    (3, "missing_citation"),
    (4, "missing_citation"),
    (5, "missing_citation"),
    (6, "unknown_source"),
    (7, "number_mismatch"),
]
actual = [(c["line"], c["kind"]) for c in report["checks"]]
assert actual == expected, f"expected {expected}, got {actual}"
PY
)
then
    test_pass
else
    test_fail "research_verify_synthesis failed fail-closed boundary checks for [Source N] and [Inference]"
fi

test_case "research_verify_synthesis resolves [Source N] through ## Sources ledger IDs and URLs without misattribution"
if (
    # shellcheck source=../../scripts/lib/research-evidence.sh
    source "$PROJECT_ROOT/scripts/lib/research-evidence.sh"

    map_dir="$TEST_TMP_DIR/sources-mapping-verify"
    mkdir -p "$map_dir/snapshots"
    cat > "$map_dir/sources.jsonl" <<'EOF'
{"source_id":"S001","url":"https://example.test/first","canonical_url":"https://example.test/first","publisher":"example.test","fetch_status":"fetched","independence_key":"content:s001"}
{"source_id":"S002","url":"https://example.test/second","canonical_url":"https://example.test/second","publisher":"example.test","fetch_status":"fetched","independence_key":"content:s002"}
EOF
    printf '%s\n' '<p>Baseline adoption reached 42%.</p>' > "$map_dir/snapshots/S001.body"
    printf '%s\n' '<p>Peak reliability reached 99%.</p>' > "$map_dir/snapshots/S002.body"

    # 1. Explicit [S002] mapped as Source 1 in ## Sources validates 99% against S002 (not S001's 42%)
    cat > "$map_dir/by-id.md" <<'EOF'
## Executive Summary
Peak reliability reached 99% [Source 1].

## Themes
### Theme 1: Reliability
Direct ledger citations still check 42% against the first ledger entry [S001] and [source:S001].
Mapped numbered citation checks 99% against the second ledger entry [Source 1].

## Key Takeaways
1. **Maintain 99% reliability** [Source 1].

## Sources
1. [S002] `https://example.test/second` — Reliability Benchmark (accessed 2026-12-19, Codex)
2. [S001] `https://example.test/first` — Baseline Telemetry (accessed 2026-12-19, Claude)

## Methodology
- **Providers queried:** Codex, Claude (standard intensity)
EOF
    RESEARCH_RUN_DIR="$map_dir" research_verify_synthesis "$map_dir/by-id.md" || exit 1
    python3 - "$map_dir/verification.json" "$map_dir/claims.jsonl" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "passed" and report["failures"] == 0, report
claims = [json.loads(line) for line in Path(sys.argv[2]).read_text(encoding="utf-8").splitlines() if line.strip()]
source1_claims = [c for c in claims if "[Source 1]" in c["text"]]
assert source1_claims and all(c["source_ids"] == ["S002"] for c in source1_claims), source1_claims
PY

    # 2. URL-only, bullet '- [Source 2] [S002] ...', and bare 'S002' entries all map cleanly to S002
    cat > "$map_dir/by-url.md" <<'EOF'
## Themes
Peak reliability reached 99% [Source 1].
Bullet mapping also confirms 99% [Source 2].
Bare ledger ID mapping also confirms 99% [Source 3].

## Sources
1. `https://example.test/second` — Reliability Benchmark (accessed 2026-12-19)
- [Source 2] [S002] Secondary reference to reliability benchmark (accessed 2026-12-19)
3. Reliability Benchmark S002 (accessed 2026-12-19)

## Methodology
- **Providers queried:** Codex, Claude (standard intensity)
EOF
    RESEARCH_RUN_DIR="$map_dir" research_verify_synthesis "$map_dir/by-url.md" || exit 1
    python3 - "$map_dir/verification.json" "$map_dir/claims.jsonl" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "passed" and report["failures"] == 0, report
claims = [json.loads(line) for line in Path(sys.argv[2]).read_text(encoding="utf-8").splitlines() if line.strip()]
assert [c["source_ids"] for c in claims] == [["S002"], ["S002"], ["S002"]], claims
PY

    # 3. Wrong number against mapped S002 (42% is in S001, NOT S002) must fail with number_mismatch
    cat > "$map_dir/wrong-num.md" <<'EOF'
## Themes
Adoption reached 42% [Source 1].

## Sources
1. [S002] `https://example.test/second` — Reliability Benchmark (accessed 2026-12-19)
EOF
    wrong_rc=0
    RESEARCH_RUN_DIR="$map_dir" research_verify_synthesis "$map_dir/wrong-num.md" || wrong_rc=$?
    [[ "$wrong_rc" -ne 0 ]] || exit 1
    python3 - "$map_dir/verification.json" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "failed", report
assert [(c["kind"], c["detail"]) for c in report["checks"]] == [("number_mismatch", "42%")], report
PY

    # 4. ## Sources defines Source 1 & 2 without valid ledger matches -> must fail closed (never fall back to S001/S002)
    cat > "$map_dir/unmapped.md" <<'EOF'
## Themes
Adoption reached 42% [Source 1].
Reliability reached 99% [Source 2].

## Sources
1. `https://untracked.test/not-in-ledger` — Untracked Page (accessed 2026-12-19)
2. Offline memo with no ledger ID or URL (accessed 2026-12-19)
EOF
    unmapped_rc=0
    RESEARCH_RUN_DIR="$map_dir" research_verify_synthesis "$map_dir/unmapped.md" || unmapped_rc=$?
    [[ "$unmapped_rc" -ne 0 ]] || exit 1
    python3 - "$map_dir/verification.json" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "failed", report
assert [(c["line"], c["kind"]) for c in report["checks"]] == [
    (2, "unknown_source"),
    (3, "unknown_source"),
], report
PY
)
then
    test_pass
else
    test_fail "research_verify_synthesis did not accurately resolve [Source N] through ## Sources"
fi

test_case "research_verify_synthesis skips ## Sources metadata dates while still verifying claims in other sections"
if (
    # shellcheck source=../../scripts/lib/research-evidence.sh
    source "$PROJECT_ROOT/scripts/lib/research-evidence.sh"

    meta_dir="$TEST_TMP_DIR/sources-metadata-skip"
    mkdir -p "$meta_dir/snapshots"
    printf '%s\n' '{"source_id":"S001","url":"https://example.test/docs","canonical_url":"https://example.test/docs","publisher":"example.test","fetch_status":"fetched","independence_key":"content:docs"}' > "$meta_dir/sources.jsonl"
    printf '%s\n' '<p>Adoption reached 42% across surveyed teams.</p>' > "$meta_dir/snapshots/S001.body"

    # 1. Access date 2026-12-19 in ## Sources must NOT trigger number_mismatch on 2026
    cat > "$meta_dir/pass.md" <<'EOF'
## Executive Summary
Adoption reached 42% [Source 1].

## Themes
### Theme 1: Telemetry
Surveyed teams reached 42% [Source 1].

## Key Takeaways
1. **Track 42% adoption** [Source 1].

## Sources
[Source 1] Example Docs — https://example.test/docs (accessed 2026-12-19)

## Methodology
- **Providers queried:** Codex, Claude (standard intensity)
EOF
    RESEARCH_RUN_DIR="$meta_dir" research_verify_synthesis "$meta_dir/pass.md" || exit 1
    python3 - "$meta_dir/verification.json" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "passed" and report["failures"] == 0 and report["checks"] == [], report
PY

    # 2. Numeric claims in ## Themes and ## Methodology are STILL verified after skipping ## Sources
    cat > "$meta_dir/fail-other-sections.md" <<'EOF'
## Executive Summary
Adoption reached 42% [Source 1].

## Themes
### Theme 1: Telemetry
Surveyed teams reached 88% [Source 1].

## Key Takeaways
1. **Track 42% adoption** [Source 1].

## Sources
[Source 1] Example Docs — https://example.test/docs (accessed 2026-12-19)

## Methodology
- Queried 4 providers without a citation or inference tag.
EOF
    fail_rc=0
    RESEARCH_RUN_DIR="$meta_dir" research_verify_synthesis "$meta_dir/fail-other-sections.md" || fail_rc=$?
    [[ "$fail_rc" -ne 0 ]] || exit 1
    python3 - "$meta_dir/verification.json" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "failed", report
expected = [
    (6, "number_mismatch", "88%"),
    (15, "missing_citation"),
]
actual = [
    (c["line"], c["kind"], c["detail"]) if c["kind"] == "number_mismatch" else (c["line"], c["kind"])
    for c in report["checks"]
]
assert actual == expected, f"expected {expected}, got {actual}"
PY
)
then
    test_pass
else
    test_fail "research_verify_synthesis failed ## Sources metadata skip or active claim verification in other sections"
fi

test_case "local-only workspace path:line citations verify cleanly inline and through ## Sources"
if (
    # shellcheck source=../../scripts/lib/research-evidence.sh
    source "$PROJECT_ROOT/scripts/lib/research-evidence.sh"

    local_run="$TEST_TMP_DIR/local-only-template"
    local_ws="$TEST_TMP_DIR/local-only-ws"
    mkdir -p "$local_run/snapshots" "$local_ws/scripts/lib"
    : > "$local_run/sources.jsonl"
    cat > "$local_ws/scripts/lib/review.sh" <<'EOF'
#!/usr/bin/env bash
REVIEW_TIMEOUT_SECONDS=42
# "fail-closed review gate"
EOF

    cat > "$local_run/pass.md" <<'EOF'
## Executive Summary
The review timeout defaults to 42 seconds (`scripts/lib/review.sh:2`).

## Themes
### Theme 1: Local Gate Behavior
The script enforces a "fail-closed review gate" [Source 1].

## Key Takeaways
1. **Keep the 42 second default** (`scripts/lib/review.sh:2`).

## Sources
1. `scripts/lib/review.sh:2-3` — Local review gate definition (accessed 2026-12-19, Claude)

## Methodology
- **Providers queried:** Claude, Codex (standard intensity)
EOF
    RESEARCH_RUN_DIR="$local_run" RESEARCH_PROJECT_ROOT="$local_ws" \
        research_verify_synthesis "$local_run/pass.md" || exit 1
    python3 - "$local_run/verification.json" "$local_run/claims.jsonl" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "passed" and report["failures"] == 0 and report["claims_checked"] == 3, report
claims = [json.loads(line) for line in Path(sys.argv[2]).read_text(encoding="utf-8").splitlines() if line.strip()]
assert claims[0]["local_citations"] == ["scripts/lib/review.sh:2"], claims
assert claims[1]["local_citations"] == ["scripts/lib/review.sh:2-3"], claims
PY

    cat > "$local_run/fail.md" <<'EOF'
## Themes
The timeout defaults to 99 seconds [Source 1].
Missing file check (`scripts/lib/missing.sh:2`).

## Sources
1. `scripts/lib/review.sh:2-3` — Local review gate definition (accessed 2026-12-19, Claude)
EOF
    local_fail_rc=0
    RESEARCH_RUN_DIR="$local_run" RESEARCH_PROJECT_ROOT="$local_ws" \
        research_verify_synthesis "$local_run/fail.md" || local_fail_rc=$?
    [[ "$local_fail_rc" -ne 0 ]] || exit 1
    python3 - "$local_run/verification.json" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "failed", report
assert [(c["line"], c["kind"]) for c in report["checks"]] == [
    (2, "number_mismatch"),
    (3, "unresolved_local_citation"),
], report
PY
)
then
    test_pass
else
    test_fail "local-only workspace path:line citations did not verify cleanly inline and through ## Sources"
fi

test_case "research_verify_synthesis rejects [Source N] absent from ## Sources while keeping ledger fallback when ## Sources is absent"
if (
    # shellcheck source=../../scripts/lib/research-evidence.sh
    source "$PROJECT_ROOT/scripts/lib/research-evidence.sh"

    miss_dir="$TEST_TMP_DIR/missing-source-entry"
    mkdir -p "$miss_dir/snapshots"
    cat > "$miss_dir/sources.jsonl" <<'EOF'
{"source_id":"S001","url":"https://example.test/one","canonical_url":"https://example.test/one","publisher":"example.test","fetch_status":"fetched","independence_key":"content:s001"}
{"source_id":"S002","url":"https://example.test/two","canonical_url":"https://example.test/two","publisher":"example.test","fetch_status":"fetched","independence_key":"content:s002"}
EOF
    printf '%s\n' '<p>Baseline adoption reached 42%.</p>' > "$miss_dir/snapshots/S001.body"
    printf '%s\n' '<p>Peak reliability reached 99%.</p>' > "$miss_dir/snapshots/S002.body"

    # 1. ## Sources lists ONLY Source 1; citing [Source 2] MUST fail with unknown_source (never fall back to ledger S002)
    cat > "$miss_dir/only-one.md" <<'EOF'
## Themes
Baseline adoption reached 42% [Source 1].
Peak reliability reached 99% [Source 2].

## Sources
1. [S001] `https://example.test/one` — Baseline Telemetry (accessed 2026-12-20, Codex)
EOF
    miss_rc=0
    RESEARCH_RUN_DIR="$miss_dir" research_verify_synthesis "$miss_dir/only-one.md" || miss_rc=$?
    [[ "$miss_rc" -ne 0 ]] || exit 1
    python3 - "$miss_dir/verification.json" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "failed", report
assert [(c["line"], c["kind"], c["detail"]) for c in report["checks"]] == [
    (3, "unknown_source", "Source 2"),
], report
PY

    # 2. Empty ## Sources section still rejects [Source 1] with unknown_source
    cat > "$miss_dir/empty-sources.md" <<'EOF'
## Themes
Baseline adoption reached 42% [Source 1].

## Sources

## Methodology
- Standard run
EOF
    empty_rc=0
    RESEARCH_RUN_DIR="$miss_dir" research_verify_synthesis "$miss_dir/empty-sources.md" || empty_rc=$?
    [[ "$empty_rc" -ne 0 ]] || exit 1
    python3 - "$miss_dir/verification.json" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "failed", report
assert [(c["line"], c["kind"], c["detail"]) for c in report["checks"]] == [
    (2, "unknown_source", "Source 1"),
], report
PY

    # 3. Without a ## Sources section, [Source 1] and [Source 2] still resolve via ledger fallback (and S1 compatibility remains)
    cat > "$miss_dir/no-sources-section.md" <<'EOF'
Baseline adoption reached 42% [Source 1].
Peak reliability reached 99% [Source 2].
EOF
    RESEARCH_RUN_DIR="$miss_dir" research_verify_synthesis "$miss_dir/no-sources-section.md" || exit 1
    python3 - "$miss_dir/verification.json" "$miss_dir/claims.jsonl" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "passed" and report["failures"] == 0 and report["claims_checked"] == 2, report
claims = [json.loads(line) for line in Path(sys.argv[2]).read_text(encoding="utf-8").splitlines() if line.strip()]
assert [c["source_ids"] for c in claims] == [["S001"], ["S002"]], claims
PY
)
then
    test_pass
else
    test_fail "research_verify_synthesis did not enforce ## Sources membership vs no-section ledger fallback"
fi

test_case "local workspace citations verify numbers and quotations strictly within cited line ranges"
if (
    # shellcheck source=../../scripts/lib/research-evidence.sh
    source "$PROJECT_ROOT/scripts/lib/research-evidence.sh"

    range_run="$TEST_TMP_DIR/local-range-run"
    range_ws="$TEST_TMP_DIR/local-range-ws"
    mkdir -p "$range_run/snapshots" "$range_ws/scripts/lib"
    : > "$range_run/sources.jsonl"
    cat > "$range_ws/scripts/lib/review.sh" <<'EOF'
TIMEOUT=42 # "timeout guard"
RETRIES=99 # "retry budget"
# "fail-closed review gate"
EOF

    # (a) Number on line 1 passes when citing file:1 (mapped & inline) and (d) number/quote in range file:2-3 passes
    cat > "$range_run/pass.md" <<'EOF'
## Themes
Default timeout is 42 seconds with "timeout guard" [Source 1].
Inline first-line timeout is 42 seconds (`scripts/lib/review.sh:1`).
Retries reach 99 with "retry budget" and "fail-closed review gate" [Source 2].
Inline later-lines range confirms 99 retries and "fail-closed review gate" (`scripts/lib/review.sh:2-3`).
Non-contiguous selection confirms 42 seconds and "fail-closed review gate" (`scripts/lib/review.sh:1,3`).

## Sources
1. `scripts/lib/review.sh:1` — Timeout line only (Claude)
2. `scripts/lib/review.sh:2-3` — Retry and review gate lines (Claude)
EOF
    RESEARCH_RUN_DIR="$range_run" RESEARCH_PROJECT_ROOT="$range_ws" \
        research_verify_synthesis "$range_run/pass.md" || exit 1
    python3 - "$range_run/verification.json" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "passed" and report["failures"] == 0 and report["claims_checked"] == 5, report
PY

    # (b) Number only on line 2 FAILS when citing file:1, (c) quote only on line 2 FAILS when citing file:1,
    # and cached file:1 / file:2-3 excerpts never bleed across ranges
    cat > "$range_run/fail.md" <<'EOF'
## Themes
Default timeout is 42 seconds [Source 1].
Mapped first-line claim with second-line number 99 [Source 1].
Inline first-line claim with second-line number 99 (`scripts/lib/review.sh:1`).
Mapped first-line claim with second-line quote "retry budget" [Source 1].
Inline first-line claim with second-line quote "retry budget" (`scripts/lib/review.sh:1`).
Mapped later-lines claim with first-line number 42 and first-line quote "timeout guard" [Source 2].
Non-contiguous selection with skipped middle number 99 (`scripts/lib/review.sh:1,3`).

## Sources
1. `scripts/lib/review.sh:1` — Timeout line only (Claude)
2. `scripts/lib/review.sh:2-3` — Retry and review gate lines (Claude)
EOF
    range_fail_rc=0
    RESEARCH_RUN_DIR="$range_run" RESEARCH_PROJECT_ROOT="$range_ws" \
        research_verify_synthesis "$range_run/fail.md" || range_fail_rc=$?
    [[ "$range_fail_rc" -ne 0 ]] || exit 1
    python3 - "$range_run/verification.json" <<'PY' || exit 1
import json
import sys
from pathlib import Path

report = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
assert report["status"] == "failed", report
expected = [
    (3, "number_mismatch", "99"),
    (4, "number_mismatch", "99"),
    (5, "quote_mismatch", "retry budget"),
    (6, "quote_mismatch", "retry budget"),
    (7, "number_mismatch", "42"),
    (7, "quote_mismatch", "timeout guard"),
    (8, "number_mismatch", "99"),
]
actual = [(c["line"], c["kind"], c["detail"]) for c in report["checks"]]
assert actual == expected, f"expected {expected}, got {actual}"
PY
)
then
    test_pass
else
    test_fail "local workspace citations did not enforce line-range boundaries for numbers and quotations"
fi

test_case "research template surfaces accurately document research-verify scope and workspace path:line citations"
if python3 - "$RESEARCH_CMD" "$DEEP_RESEARCH_SKILL" "$PROJECT_ROOT/skills/octopus-research/SKILL.md" "$DISCOVER_SKILL_CLAUDE" "$DISCOVER_SKILL_SHARED" "$DISCOVER_SYNTHESIZE" <<'PY'
import re
import sys
from pathlib import Path

for raw_path in sys.argv[1:]:
    path = Path(raw_path)
    text = path.read_text(encoding="utf-8")
    assert "path:line" in text, f"{path}: must document verifiable workspace path:line citations"
    assert re.search(r"manual/reviewer\s+attribution\s+review", text, re.IGNORECASE), (
        f"{path}: must document manual/reviewer attribution review for uncited qualitative/non-numeric claims"
    )
    assert re.search(r"numbers,\s*straight\s+double-quoted\s+quotations\s+of\s+at\s+least\s+4\s+characters", text, re.IGNORECASE | re.DOTALL), (
        f"{path}: must accurately state straight double-quoted >=4 char quotation audit limit"
    )
    assert re.search(r"curly\s+or\s+shorter\s+\(<4-character\)\s+quotations", text, re.IGNORECASE | re.DOTALL), (
        f"{path}: must state that curly or shorter (<4-character) quotations require manual attribution review"
    )
    assert re.search(r"## Sources", text), (
        f"{path}: must state the ## Sources section exclusion"
    )
    assert re.search(r"skipping\s+(?:`?## Sources`?\s+body\s+lines,\s*)?column-zero\s+Markdown\s+headings.*column-zero\s+triple-backtick.*fenced\s+code\s+blocks", text, re.IGNORECASE | re.DOTALL), (
        f"{path}: must document that research-verify skips column-zero Markdown headings and column-zero triple-backtick fenced code blocks"
    )
    assert re.search(r"headings,?\s+or\s+(?:skipped\s+|triple-backtick\s+)?fenced(?:\s+code)?\s+blocks", text, re.IGNORECASE | re.DOTALL), (
        f"{path}: must require manual attribution review for claims or citations in headings or fenced blocks"
    )

for raw_path in (sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[6]):
    path = Path(raw_path)
    text = path.read_text(encoding="utf-8")
    assert "scripts/lib/review.sh:42" in text, f"{path}: missing concrete workspace path:line example"
PY
then
    test_pass
else
    test_fail "research template surfaces must accurately document research-verify scope, heading/fence exclusions, and workspace path:line citations"
fi

test_case "synthesize.md STEP 7 extractor handles inline/multiline comments, code spans, fences, and alias deduplication across awks"
if python3 - "$PROJECT_ROOT" <<'PY'
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

root = Path(sys.argv[1])
canonical = root / "skills/flow-discover/references/synthesize.md"
copies = [
    canonical,
    root / "codex-skills/flow-discover/references/synthesize.md",
    root / "portable-skills/flow-discover/references/synthesize.md",
    root / "adapters/factory/skills/flow-discover/references/synthesize.md",
]
def extract_awk(path: Path) -> str:
    step7 = path.read_text(encoding="utf-8").split("### STEP 7:", 1)[1]
    match = re.search(r"key_findings=\$\(LC_ALL=C awk '([^']+)' < \"\$SYNTHESIS_FILE\"\)", step7, re.S)
    assert match, f"Could not locate STEP 7 awk extractor in {path}"
    return match.group(1)

awk_prog = extract_awk(canonical)
for copy in copies[1:]:
    assert extract_awk(copy) == awk_prog, f"STEP 7 awk extractor in {copy} drifted from {canonical}"

awks = []
for candidate in ("awk", "mawk", "gawk"):
    resolved = shutil.which(candidate)
    if resolved and resolved not in awks:
        awks.append(resolved)
assert awks, "No awk binary found"

cases = [
    (
        "inline_comment_after_text",
        "## Key Takeaways\nUse X <!-- TODO: remove -->\n- Keep Y <!-- note -->\n",
        "Use X - Keep Y",
    ),
    (
        "multiline_comment_after_text_hides_heading",
        "## Executive Summary\nSummary fallback\n## Themes\nNote <!--\n## Key Takeaways\nFake takeaway\n-->\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "list_marker_multiline_comment_hides_fence",
        "## Executive Summary\nSummary fallback\n## Themes\n- <!--\n  ~~~\n  -->\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "inline_code_span_comment_marker",
        "## Executive Summary\nSummary fallback\n## Themes\nUse `<!--` and `` `<!--` `` literally\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "multiline_code_span_comment_marker",
        "## Executive Summary\nSummary fallback\n## Themes\n`example\ntext <!-- marker\nend`\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "multiline_double_backtick_code_span_comment_marker",
        "## Executive Summary\nSummary fallback\n## Themes\n``example\n` <!-- marker `\nend``\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "unmatched_backtick_before_multiline_comment",
        "## Executive Summary\nSummary fallback\n## Themes\nA stray ` in text\n<!--\n## Key Takeaways\nFake takeaway\n-->\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "unmatched_backtick_stopped_by_block_html_comment_containing_backtick",
        "## Executive Summary\nSummary fallback\n## Themes\nA stray `\n<!-- `\n## Key Takeaways\nFake takeaway\n-->\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "nested_list_items_after_blank_line_preserved",
        "## Key Takeaways\n- Plan:\n\n    - Use A\n    - Use B\n",
        "- Plan:     - Use A     - Use B",
    ),
    (
        "indented_code_inside_list_at_list_col_plus_4",
        "## Executive Summary\nSummary fallback\n## Themes\n- Plan:\n\n      <!-- indented code inside list item\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "indented_code_comment_after_heading",
        "## Executive Summary\nSummary fallback\n## Themes\n    <!--\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "indented_code_comment_after_blank_line",
        "## Executive Summary\nSummary fallback\n## Themes\nIntro line\n\n    <!--\n    ## Key Takeaways\n    Fake indented takeaway\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "tab_indented_code_comment",
        "## Executive Summary\nSummary fallback\n## Themes\n\t<!--\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "fence_info_string_comment_marker",
        "## Executive Summary\nSummary fallback\n## Themes\n```html <!-- sample\n## Key Takeaways\nFake inside fence\n```\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "fence_after_list_marker_indented_close",
        "## Executive Summary\nSummary fallback\n## Themes\n- ```bash\n  echo hi\n  ```\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "fence_after_list_marker_unindented_close",
        "## Executive Summary\nSummary fallback\n## Themes\n- ```bash\n  echo hi\n```\n## Key Takeaways\nFake inside new unclosed fence\n",
        "Summary fallback",
    ),
    (
        "fence_after_list_marker_col0_new_fence_closed_before_real_takeaways",
        "## Executive Summary\nSummary fallback\n## Themes\n- ```bash\n  echo hi\n```\n## Key Takeaways\nFake inside new fence\n```\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "fence_after_nested_list_marker",
        "## Executive Summary\nSummary fallback\n## Themes\n- outer\n  - ```bash\n    echo hi\n    ```\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "fence_after_blockquote_marker",
        "## Executive Summary\nSummary fallback\n## Themes\n> ```bash\n> ## Key Takeaways\n> Fake inside quote fence\n> ```\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "unclosed_fence_inside_blockquote_ends_with_quote",
        "## Executive Summary\nSummary fallback\n## Themes\n> ```bash\n> echo hi\n\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "list_item_blockquote_fence_exits_on_col0_blockquote",
        "## Key Takeaways\n- > ```text\n  > inside fence\n> Real finding\n",
        "> Real finding",
    ),
    (
        "blockquote_list_fence_exits_on_col0_and_preserves_takeaways",
        "## Executive Summary\nSummary fallback\n## Themes\n> - ```text\n>   inside fence\n> ```\n> ## Key Takeaways\n> Fake inside quote fence\n> ```\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "blockquote_tab_fence_opener_and_closer",
        "## Key Takeaways\n>\t```bash\n>\tfenced line\n>\t```\n> Real takeaway\n",
        "> Real takeaway",
    ),
    (
        "ordered_list_over_nine_digits_not_list_marker",
        "## Key Takeaways\n1234567890. ```bash\nReal takeaway\n",
        "1234567890. ```bash Real takeaway",
    ),
    (
        "long_utf8_line_with_comment_and_code_span_linear_time",
        "## Key Takeaways\n" + ("Résumé 漢字 " * 16384) + "`code` <!-- drop --> tail\n",
        ("Résumé 漢字 " * 16384) + "`code`  tail",
    ),
    (
        "long_html_tags_line_with_comment_linear_time",
        "## Key Takeaways\n" + ("<span>x</span>" * 40000) + "<!-- drop -->\n",
        "<span>x</span>" * 40000,
    ),
    (
        "long_escaped_markers_line_linear_time",
        "## Key Takeaways\n" + ("\\<" * 40000) + "<!-- drop -->\n",
        "\\<" * 40000,
    ),
    (
        "long_alternating_backticks_line_linear_time",
        "## Key Takeaways\n" + ("`a``b`" * 20000) + "<!-- drop -->\n",
        "`a``b`" * 20000,
    ),
    (
        "stray_backtick_before_blockquote_code_span_with_comment",
        "## Key Takeaways\nA stray `\n> Use `code <!-- x` here\nReal takeaway\n",
        "A stray ` > Use `code <!-- x` here Real takeaway",
    ),
    (
        "blockquote_code_span_with_comment_control",
        "## Key Takeaways\n> Use `code <!-- x` here\nReal takeaway\n",
        "> Use `code <!-- x` here Real takeaway",
    ),
    (
        "multiline_code_span_across_blockquote_lines",
        "## Executive Summary\nSummary fallback\n## Themes\n> `example\n> text <!-- marker\n> end`\n## Key Findings\nReal finding\n",
        "Real finding",
    ),
    (
        "multiline_code_span_across_list_blockquote_lines",
        "## Executive Summary\nSummary fallback\n## Themes\n- > `example\n  > text <!-- marker\n  > end`\n## Key Findings\nReal finding\n",
        "Real finding",
    ),
    (
        "multiline_code_span_across_nested_list_blockquote_lines",
        "## Executive Summary\nSummary fallback\n## Themes\n- - > `example\n    > text <!-- marker\n    > end`\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "list_item_interrupts_blockquote_code_span_scan",
        "## Key Takeaways\n> A stray `\n> - <!-- hidden `\n>   secret -->\nReal recommendation\n",
        "> A stray ` Real recommendation",
    ),
    (
        "leading_zero_ordered_list_interrupts_blockquote_code_span",
        "## Key Takeaways\n> A stray `\n> 01. <!-- hidden `\n>     secret -->\nReal recommendation\n",
        "> A stray ` Real recommendation",
    ),
    (
        "ten_digit_leading_zero_marker_does_not_interrupt_code_span",
        "## Executive Summary\nSummary fallback\n## Themes\n> `example\n> 0000000001. <!-- marker\n> end`\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "lazy_blockquote_continuation_preserves_multiline_code_span",
        "## Executive Summary\nSummary fallback\n## Themes\n> `example\nlazy <!-- marker\n> end`\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "blank_blockquote_line_stops_multiline_code_span",
        "## Executive Summary\nSummary fallback\n## Themes\n> A stray `\n>\n> note <!-- `\n## Key Takeaways\nFake inside comment\n-->\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "decreasing_blockquote_depths_preserve_findings",
        "## Themes\n" + "".join(("> " * (200 - i)) + "`x\n" for i in range(200)) + "## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "alternating_list_indentation_tick_cache_linear_time",
        "## Themes\n" + ("- `a`\n  - `b`\n" * 1000) + "## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "list_tab_plus_two_spaces_not_closing_fence",
        "## Executive Summary\nSummary fallback\n## Themes\n- ```bash\n\t  ```\n  ## Key Takeaways\n  Fake still inside fence\n  ```\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "list_two_spaces_plus_tab_closes_fence",
        "## Executive Summary\nSummary fallback\n## Themes\n- ```bash\n  echo hi\n  \t```\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "four_space_indented_tildes_not_fence",
        "## Executive Summary\nSummary fallback\n## Themes\n    ~~~\n## Key Takeaways\nReal takeaway\n",
        "Real takeaway",
    ),
    (
        "both_takeaways_and_findings_no_mixing",
        "## Key Takeaways\nPrimary takeaway\n## Key Findings\nLegacy finding\n",
        "Primary takeaway",
    ),
    (
        "findings_before_takeaways_prefers_takeaways",
        "## Key Findings\nLegacy finding\n## Key Takeaways\nPrimary takeaway\n",
        "Primary takeaway",
    ),
    (
        "empty_takeaways_falls_back_to_findings",
        "## Key Takeaways\n\n## Key Findings\nLegacy finding\n",
        "Legacy finding",
    ),
    (
        "duplicate_takeaways_keeps_first_only",
        "## Key Takeaways\nFirst takeaway\n## Key Takeaways\nSecond takeaway\n",
        "First takeaway",
    ),
    (
        "both_exec_summary_and_summary_no_mixing",
        "## Executive Summary\nCanonical summary\n## Summary\nLegacy summary\n",
        "Canonical summary",
    ),
    (
        "empty_exec_summary_falls_back_to_summary",
        "## Executive Summary\n  \n## Summary\nLegacy summary\n",
        "Legacy summary",
    ),
]

awk_env = dict(os.environ, LC_ALL="C")
for awk_bin in awks:
    for name, doc, expected in cases:
        proc = subprocess.run(
            [awk_bin, awk_prog],
            input=doc,
            text=True,
            capture_output=True,
            env=awk_env,
            timeout=10,
            check=False,
        )
        assert proc.returncode == 0, f"{awk_bin} failed on {name}: rc={proc.returncode} stderr={proc.stderr!r}"
        got = proc.stdout.rstrip("\n")
        assert got == expected, f"{awk_bin} {name}: expected {expected!r}, got {got!r}"
PY
then
    test_pass
else
    test_fail "synthesize.md STEP 7 extractor failed comment/code/fence/alias regression checks"
fi

test_summary
