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
    (r"consensus", "Themes must mention cross-provider consensus"),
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
assert "probe-synthesis-${RUN_ID}.md" in text, "synthesize.md must preserve probe-synthesis run path"
assert "research-verify" in text, "synthesize.md must preserve research-verify gate"
assert "Perplexity" in text, "synthesize.md must preserve Perplexity attribution indicator"
assert "Key Takeaways|Key Findings" in text, "synthesize.md STEP 7 must extract Key Takeaways alongside legacy Key Findings"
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

test_summary
