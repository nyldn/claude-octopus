#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Installed command discovery"

test_case "guide lists only commands declared by the installed manifest"
output="$(HOME="$TEST_TMP_DIR" "$PROJECT_ROOT/bin/octopus" guide --json 2>/dev/null || true)"
if jq -e --slurpfile manifest "$PROJECT_ROOT/.claude-plugin/plugin.json" '
    .commands | length == ($manifest[0].commands | length)' <<<"$output" >/dev/null 2>&1 &&
    [[ ! -d "$TEST_TMP_DIR/.claude-octopus" ]]; then test_pass; else test_fail "guide missing, incomplete, or initialized state"; fi

test_case "automatic help uses the same provider-free catalog"
auto_output="$(HOME="$TEST_TMP_DIR" "$PROJECT_ROOT/scripts/orchestrate.sh" auto help 2>/dev/null || true)"
if [[ "$auto_output" == *"/octo:setup"* && "$auto_output" == *"/octo:auto"* && ! -d "$TEST_TMP_DIR/.claude-octopus" ]]; then
    test_pass
else test_fail "auto help did not return the installed catalog without workflow state"; fi

test_case "public explain command reaches its runtime parser"
output="$(HOME="$TEST_TMP_DIR" "$PROJECT_ROOT/bin/octopus" explain --help 2>&1 || true)"
if [[ "$output" != *"Unknown octopus command"* && "$output" == *"explain"* ]]; then test_pass; else test_fail "explain is not dispatched"; fi

test_case "legacy setup alias reaches setup"
output="$(HOME="$TEST_TMP_DIR" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$PROJECT_ROOT/hooks/user-prompt-submit.sh" <<< '{"prompt":"/octo:sys-setup"}' 2>/dev/null || true)"
if [[ "$output" == *"Alias resolved: /octo:sys-setup -> /octo:setup"* ]]; then test_pass; else test_fail "sys-setup does not resolve to setup"; fi
test_case "guide preserves readable entries when one command is damaged"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY'
import json
from pathlib import Path
import shutil
import subprocess
import sys
root = Path(sys.argv[2]) / "guide-fixture"
(root / "scripts").mkdir(parents=True)
(root / ".claude-plugin").mkdir()
(root / "commands").mkdir()
shutil.copyfile(Path(sys.argv[1]) / "scripts/guide.py", root / "scripts/guide.py")
(root / ".claude-plugin/plugin.json").write_text(json.dumps({"version": "test", "commands": ["commands/good.md", "commands/bad.md"]}))
(root / "commands/good.md").write_text('---\ndescription: "Valid entry"\n---\n')
(root / "commands/bad.md").write_text("Missing frontmatter\n")
result = subprocess.run([sys.executable, str(root / "scripts/guide.py"), "--json"], capture_output=True, text=True)
assert result.returncode == 0, result.stderr
assert json.loads(result.stdout)["commands"] == [{"command": "/octo:good", "description": "Valid entry"}]
assert "bad.md" in result.stderr, result.stderr
PY
then test_pass; else test_fail "one damaged entry disabled the guide"; fi

test_case "guide --skills lists only public skills without initializing state"
skills_home="$TEST_TMP_DIR/skills-home"
mkdir -p "$skills_home"
output="$(HOME="$skills_home" "$PROJECT_ROOT/bin/octopus" guide --skills --json 2>/dev/null || true)"
if jq -e --slurpfile tiers "$PROJECT_ROOT/config/skill-tiers.json" '
    .scope == "public" and (.skills | length) == 12 and all(.skills[]; .tier == "public") and
    ([.skills[].skill] | sort) == ($tiers[0].tiers.public | sort) and
    ([.skills[].skill] - $tiers[0].tiers.internal - $tiers[0].tiers.backing | length) == 12' <<<"$output" >/dev/null 2>&1 &&
    [[ ! -d "$skills_home/.claude-octopus" ]]; then test_pass; else test_fail "public skill catalog leaked hidden skills or initialized state"; fi

test_case "guide --all-skills lists every registered skill with its tier"
output="$(HOME="$skills_home" "$PROJECT_ROOT/bin/octopus" guide --all-skills --json 2>/dev/null || true)"
if jq -e --slurpfile tiers "$PROJECT_ROOT/config/skill-tiers.json" '
    .scope == "all" and (.skills | length) == 64 and
    ([.skills[] | select(.tier == "public")] | length) == 12 and
    ([.skills[] | select(.tier == "internal")] | length) == 25 and
    all(.skills[] | select(.tier == "backing"); .backing_command == "/octo:" + $tiers[0].backing_commands[.skill]) and
    ([.skills[] | select(.tier == "backing")] | length) == 27 and
    all(.skills[] | select(.tier != "backing"); has("backing_command") | not)' <<<"$output" >/dev/null 2>&1 &&
    [[ ! -d "$skills_home/.claude-octopus" ]]; then test_pass; else test_fail "full skill catalog is incomplete or mislabeled"; fi

test_case "guide --skills filters by topic and rejects --all-skills together"
output="$(HOME="$skills_home" "$PROJECT_ROOT/bin/octopus" guide --skills rollback --json 2>/dev/null || true)"
rc=0
HOME="$skills_home" "$PROJECT_ROOT/bin/octopus" guide --skills --all-skills >/dev/null 2>&1 || rc=$?
if jq -e '[.skills[].skill] == ["skill-rollback"]' <<<"$output" >/dev/null 2>&1 && [[ "$rc" == 2 ]]; then
    test_pass
else test_fail "topic filter or conflicting-option usage error is wrong (rc=$rc)"; fi

test_case "guide skill modes fail closed without a valid tier table"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_SKILL_GUIDE'
import json
from pathlib import Path
import shutil
import subprocess
import sys
root = Path(sys.argv[2]) / "skill-guide-fixture"
(root / "scripts").mkdir(parents=True)
(root / ".claude-plugin").mkdir()
(root / "config").mkdir()
for name in ("one", "two", "bad"):
    (root / "skills" / name).mkdir(parents=True)
shutil.copyfile(Path(sys.argv[1]) / "scripts/guide.py", root / "scripts/guide.py")
(root / ".claude-plugin/plugin.json").write_text(json.dumps({"version": "test", "commands": [],
    "skills": ["./skills/one", "./skills/two", "./skills/bad"]}))
(root / "skills/one/SKILL.md").write_text('---\nname: one\ndescription: "Public entry"\n---\n')
(root / "skills/two/SKILL.md").write_text('---\nname: two\ndescription: Internal entry\n---\n')
(root / "skills/bad/SKILL.md").write_text("Missing frontmatter\n")
guide = [sys.executable, str(root / "scripts/guide.py")]
result = subprocess.run(guide + ["--skills", "--json"], capture_output=True, text=True)
assert result.returncode == 1 and "skill-tiers.json" in result.stderr, result
tiers = {"schema_version": 1, "tiers": {"public": ["one", "bad"], "backing": [], "internal": ["two"]}, "backing_commands": {}}
(root / "config/skill-tiers.json").write_text(json.dumps(tiers))
result = subprocess.run(guide + ["--skills", "--json"], capture_output=True, text=True)
assert result.returncode == 0, result.stderr
assert json.loads(result.stdout)["skills"] == [{"skill": "one", "tier": "public", "description": "Public entry"}]
assert "bad" in result.stderr, result.stderr
tiers["tiers"]["internal"] = []
(root / "config/skill-tiers.json").write_text(json.dumps(tiers))
result = subprocess.run(guide + ["--all-skills", "--json"], capture_output=True, text=True)
assert result.returncode == 1 and "no tier" in result.stderr, result
(root / "config/skill-tiers.json").write_text("[]")
result = subprocess.run(guide + ["--skills"], capture_output=True, text=True)
assert result.returncode == 1 and "skill-tiers.json" in result.stderr, result

# Same-tier duplicate, unknown skill, missing/invalid backing_commands, and bool schema_version all fail closed.
(root / "commands").mkdir(exist_ok=True)
(root / "commands/review.md").write_text('---\ndescription: "Review command"\n---\n')
(root / ".claude-plugin/plugin.json").write_text(json.dumps({
    "version": "test",
    "commands": ["./commands/review.md"],
    "skills": ["./skills/one", "./skills/two", "./skills/bad"],
}))
bad_cases = [
    {"schema_version": True, "tiers": {"public": ["one", "bad"], "backing": [], "internal": ["two"]}, "backing_commands": {}},
    {"schema_version": 1, "tiers": {"public": ["one", "one", "bad"], "backing": [], "internal": ["two"]}, "backing_commands": {}},
    {"schema_version": 1, "tiers": {"public": ["one", "bad", "ghost"], "backing": [], "internal": ["two"]}, "backing_commands": {}},
    {"schema_version": 1, "tiers": {"public": ["bad"], "backing": ["one"], "internal": ["two"]}, "backing_commands": {}},
    {"schema_version": 1, "tiers": {"public": ["bad"], "backing": ["one"], "internal": ["two"]}, "backing_commands": {"one": "missing"}},
    {"schema_version": 1, "tiers": {"public": ["one", "bad"], "backing": [], "internal": ["two"]}, "backing_commands": {"one": "review"}},
]
for idx, case in enumerate(bad_cases):
    (root / "config/skill-tiers.json").write_text(json.dumps(case))
    res = subprocess.run(guide + ["--all-skills", "--json"], capture_output=True, text=True)
    assert res.returncode == 1, (idx, res.stdout, res.stderr)
    assert "/octo:" not in res.stdout, (idx, res.stdout)

# Explicit collection outside ./skills plus ./skills covers:
# - explicit non-default collection discovery (./extra-skills)
# - indented multiline description and folded name scalar parity with validate-plugin-assembly.py
# - inline "---" inside quoted descriptions
# - skipping missing description, symlink loops, and directory SKILL.md without disabling the catalog
# - not leaking directory basenames when frontmatter name is declared, and not consuming the next key on empty description
(root / "skills/nodesc-dir").mkdir(parents=True)
(root / "skills/nodesc-dir/SKILL.md").write_text('---\nname: nodesc\ndescription:\ndisable-model-invocation: true\n---\n')
(root / "skills/dashed").mkdir(parents=True)
(root / "skills/dashed/SKILL.md").write_text('---\ndescription: "Use --- for a separator"\nname: declared\ndisable-model-invocation: true\n---\n')
(root / "skills/indented").mkdir(parents=True)
(root / "skills/indented/SKILL.md").write_text('---\nname: >\n  folded\ndescription:\n  Indented description line\ndisable-model-invocation: true\n---\n')
(root / "skills/loopy").mkdir(parents=True)
(root / "skills/loopy/SKILL.md").symlink_to(root / "skills/loopy/SKILL.md")
(root / "skills/dirskill/SKILL.md").mkdir(parents=True)
(root / "extra-skills/ext").mkdir(parents=True)
(root / "extra-skills/ext/SKILL.md").write_text('---\nname: ext\ndescription: "External collection entry"\ndisable-model-invocation: true\n---\n')
(root / ".claude-plugin/plugin.json").write_text(json.dumps({
    "version": "test",
    "commands": ["./commands/review.md"],
    "skills": ["./extra-skills"],
}))
(root / "config/skill-tiers.json").write_text(json.dumps({
    "schema_version": 1,
    "tiers": {"public": ["ext", "one", "bad", "nodesc", "declared", "folded", "loopy", "dirskill"], "backing": [], "internal": ["two"]},
    "backing_commands": {},
}))
# Explicit collection with a directory named SKILL.md at the collection root still discovers healthy siblings
# without leaking the collection directory name into registered_names.
(root / "extra-skills/SKILL.md").mkdir(parents=True)
coll_res = subprocess.run(guide + ["--skills", "--json"], capture_output=True, text=True)
assert coll_res.returncode == 0, coll_res.stderr
coll_skills = json.loads(coll_res.stdout)["skills"]
assert coll_skills == [
    {"skill": "ext", "tier": "public", "description": "External collection entry"},
    {"skill": "declared", "tier": "public", "description": "Use --- for a separator"},
    {"skill": "folded", "tier": "public", "description": "Indented description line"},
    {"skill": "one", "tier": "public", "description": "Public entry"},
], coll_skills
assert "nodesc" in coll_res.stderr and "loopy" in coll_res.stderr and "dirskill" in coll_res.stderr, coll_res.stderr
assert "disable-model-invocation" not in coll_res.stdout, coll_res.stdout
(root / "extra-skills/SKILL.md").rmdir()

# A damaged regular file skills/SKILL.md at the default collection root still keeps its fallback name ("skills")
# so healthy siblings stay listed when "skills" is tiered.
(root / "skills/SKILL.md").write_text("Missing frontmatter\n")
(root / "config/skill-tiers.json").write_text(json.dumps({
    "schema_version": 1,
    "tiers": {"public": ["ext", "skills", "one", "bad", "nodesc", "declared", "folded", "loopy", "dirskill"], "backing": [], "internal": ["two"]},
    "backing_commands": {},
}))
root_file_res = subprocess.run(guide + ["--skills", "--json"], capture_output=True, text=True)
assert root_file_res.returncode == 0, root_file_res.stderr
assert json.loads(root_file_res.stdout)["skills"] == coll_skills, root_file_res.stdout
(root / "skills/SKILL.md").unlink()

# A symlink skills/SKILL.md pointing into an unreadable directory must not crash Python 3.9 is_dir() or hide siblings.
locked_dir = root / "locked-dir"
locked_dir.mkdir()
(locked_dir / "target.md").write_text("Missing frontmatter\n")
(root / "skills/SKILL.md").symlink_to(locked_dir / "target.md")
try:
    locked_dir.chmod(0)
    locked_res = subprocess.run(guide + ["--skills", "--json"], capture_output=True, text=True)
    assert locked_res.returncode == 0, locked_res.stderr
    assert json.loads(locked_res.stdout)["skills"] == coll_skills, locked_res.stdout
finally:
    locked_dir.chmod(0o700)
    (root / "skills/SKILL.md").unlink()
    shutil.rmtree(locked_dir)

# Command symlink inside root preserves the manifest filename as the advertised command name (not the target basename).
(root / "templates").mkdir(exist_ok=True)
(root / "templates/implementation.md").write_text('---\ndescription: "Symlinked review command"\n---\n')
(root / "commands/review.md").unlink()
(root / "commands/review.md").symlink_to(root / "templates/implementation.md")
(root / "config/skill-tiers.json").write_text(json.dumps({
    "schema_version": 1,
    "tiers": {"public": ["one", "bad", "nodesc", "declared", "folded", "loopy", "dirskill"], "backing": ["ext"], "internal": ["two"]},
    "backing_commands": {"ext": "review"},
}))
sym_cmd_ok = subprocess.run(guide + ["--all-skills", "--json"], capture_output=True, text=True)
assert sym_cmd_ok.returncode == 0, sym_cmd_ok.stderr
assert any(item.get("backing_command") == "/octo:review" for item in json.loads(sym_cmd_ok.stdout)["skills"]), sym_cmd_ok.stdout
sym_guide_ok = subprocess.run(guide + ["--json"], capture_output=True, text=True)
assert sym_guide_ok.returncode == 0, sym_guide_ok.stderr
assert json.loads(sym_guide_ok.stdout)["commands"] == [{"command": "/octo:review", "description": "Symlinked review command"}], sym_guide_ok.stdout
(root / "config/skill-tiers.json").write_text(json.dumps({
    "schema_version": 1,
    "tiers": {"public": ["one", "bad", "nodesc", "declared", "folded", "loopy", "dirskill"], "backing": ["ext"], "internal": ["two"]},
    "backing_commands": {"ext": "implementation"},
}))
sym_cmd_bad = subprocess.run(guide + ["--all-skills", "--json"], capture_output=True, text=True)
assert sym_cmd_bad.returncode == 1 and "unregistered command" in sym_cmd_bad.stderr, sym_cmd_bad

# Backing command pointing to a missing command file fails closed instead of advertising /octo:<missing>.
(root / ".claude-plugin/plugin.json").write_text(json.dumps({
    "version": "test",
    "commands": ["./commands/review.md", "./commands/missing-file.md"],
    "skills": ["./extra-skills"],
}))
(root / "config/skill-tiers.json").write_text(json.dumps({
    "schema_version": 1,
    "tiers": {"public": ["one", "bad", "nodesc", "declared", "folded", "loopy", "dirskill"], "backing": ["ext"], "internal": ["two"]},
    "backing_commands": {"ext": "missing-file"},
}))
missing_cmd_res = subprocess.run(guide + ["--all-skills", "--json"], capture_output=True, text=True)
assert missing_cmd_res.returncode == 1 and "unregistered command" in missing_cmd_res.stderr, missing_cmd_res
assert "/octo:missing-file" not in missing_cmd_res.stdout, missing_cmd_res.stdout

# Distinct registered skill files declaring the same skill name fail closed.
(root / "extra-skills/dup").mkdir(parents=True)
(root / "extra-skills/dup/SKILL.md").write_text('---\nname: one\ndescription: "Duplicate name"\ndisable-model-invocation: true\n---\n')
(root / ".claude-plugin/plugin.json").write_text(json.dumps({
    "version": "test",
    "commands": ["./commands/review.md"],
    "skills": ["./extra-skills"],
}))
(root / "config/skill-tiers.json").write_text(json.dumps({
    "schema_version": 1,
    "tiers": {"public": ["ext", "one", "bad", "nodesc", "declared", "folded", "loopy", "dirskill"], "backing": [], "internal": ["two"]},
    "backing_commands": {},
}))
dup_res = subprocess.run(guide + ["--skills", "--json"], capture_output=True, text=True)
assert dup_res.returncode == 1 and "duplicate registered skill name" in dup_res.stderr, dup_res
PY_SKILL_GUIDE
then test_pass; else test_fail "skill guide accepted a missing or invalid tier table"; fi

test_case "guide, doctor and refine preserve explicit host root precedence"
if python3 - "$PROJECT_ROOT" <<'PY'
from pathlib import Path
import os
import re
import subprocess
import sys
import tempfile
root = Path(sys.argv[1])
for relative in ("commands/guide.md", "skills/skill-doctor/SKILL.md", "skills/skill-refine/SKILL.md"):
    match = re.search(r'^OCTO_(?:PLUGIN_)?ROOT=(.+)$', (root / relative).read_text(), re.MULTILINE)
    assert match, relative
    clean = {k: v for k, v in os.environ.items() if k not in ("CLAUDE_PLUGIN_ROOT", "CODEX_PLUGIN_ROOT", "OCTO_ROOT", "OCTO_SKILL_FILE")}
    cases = [({"CLAUDE_PLUGIN_ROOT": "/claude", "CODEX_PLUGIN_ROOT": "/codex"}, "/claude"),
             ({"CODEX_PLUGIN_ROOT": "/codex"}, "/codex")]
    if relative == "skills/skill-refine/SKILL.md":
        cases.extend([({"OCTO_ROOT": "/explicit"}, "/explicit"), ({}, "")])
    for pins, expected in cases:
        result = subprocess.run(["bash", "-c", 'selected=' + match.group(1) + '; printf "%s" "$selected"'], env={**clean, **pins}, capture_output=True, text=True, check=True)
        assert result.stdout == expected, (relative, pins, result.stdout)
    if relative == "skills/skill-refine/SKILL.md":
        block = re.search(r'```bash\n(.*?)\n```', (root / relative).read_text(), re.S)
        assert block, f"{relative}: no root-resolution block"
        with tempfile.TemporaryDirectory() as home:
            unresolved = subprocess.run(["bash", "-eu", "-c", block.group(1)],
                env={**clean, "HOME": home}, capture_output=True, text=True)
            assert unresolved.returncode != 0, "unresolved refinement used another installation"
            assert "Cannot resolve this installed Octopus skill" in unresolved.stderr, unresolved.stderr
PY
then test_pass; else test_fail "host root precedence or unresolved-root handling differs"; fi

test_case "unknown CLI commands return a usage error"
rc=0
output="$(HOME="$TEST_TMP_DIR" "$PROJECT_ROOT/bin/octopus" not-a-command 2>&1)" || rc=$?
if [[ "$rc" == 2 && "$output" == *"Unknown octopus command"* ]]; then test_pass; else test_fail "unknown command did not return exit 2"; fi

test_case "every installed command path honors both host pins ahead of the shared alias"
if python3 - "$PROJECT_ROOT" <<'ROOTS'
from pathlib import Path
import os, subprocess, sys, tempfile
root = Path(sys.argv[1])
expression = '${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}'
prd_expression = '${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${OCTO_ROOT:-${HOME}/.claude-octopus/plugin}}}'
checked = 0
for path in (root/'commands').glob('*.md'):
    text = path.read_text()
    if '${HOME}/.claude-octopus/plugin' not in text:
        continue
    if path.name == 'setup.md':
        # setup.md resolves verified roots in priority order (CLAUDE_PLUGIN_ROOT
        # and CODEX_PLUGIN_ROOT ahead of ${HOME}/.claude-octopus/plugin) so a
        # host root without scripts/ falls through cleanly.
        block = text.split('### 1. Resolve the installed plugin\n', 1)[1].split('```bash\n', 1)[1].split('\n```', 1)[0]
        with tempfile.TemporaryDirectory() as tmp:
            def mkroot(rel):
                d = Path(tmp) / rel
                (d / 'scripts' / 'helpers').mkdir(parents=True)
                (d / 'scripts' / 'helpers' / 'preflight.sh').write_text('')
                return str(d)
            claude_r = mkroot('selected-claude')
            codex_r = mkroot('selected-codex')
            home_dir = Path(tmp) / 'fixture-home'
            home_r = mkroot('fixture-home/.claude-octopus/plugin')
            for pins, expected in [
                ({'CLAUDE_PLUGIN_ROOT': claude_r, 'CODEX_PLUGIN_ROOT': codex_r}, claude_r),
                ({'CODEX_PLUGIN_ROOT': codex_r}, codex_r),
                ({}, home_r),
            ]:
                env = {'PATH': '/usr/bin:/bin', 'HOME': str(home_dir), **pins}
                result = subprocess.run(['bash', '-c', block + '\nprintf "%s" "$OCTO_ROOT"'], env=env, capture_output=True, text=True, check=True)
                assert result.stdout == expected, (path, pins, result.stdout, expected)
        checked += 1
        continue
    allowed = prd_expression if path.name == 'prd.md' else expression
    assert '${HOME}/.claude-octopus/plugin' not in text.replace(allowed, ''), path
    for pins, expected in [({'CLAUDE_PLUGIN_ROOT':'/selected-claude','CODEX_PLUGIN_ROOT':'/other-codex'}, '/selected-claude'), ({'CODEX_PLUGIN_ROOT':'/selected-codex'}, '/selected-codex'), ({}, '/fixture-home/.claude-octopus/plugin')]:
        env = dict(os.environ, HOME='/fixture-home')
        env.pop('CLAUDE_PLUGIN_ROOT',None);env.pop('CODEX_PLUGIN_ROOT',None);env.update(pins)
        result = subprocess.run(['bash','-c','printf "%s" "'+expression+'"'], env=env, capture_output=True,text=True,check=True)
        assert result.stdout == expected, (path, result.stdout)
    checked += 1
assert checked >= 24, checked
ROOTS
then test_pass; else test_fail "a command can use another installation"; fi

test_case "PRD dispatch preserves the resolved installation below explicit host roots"
if python3 - "$PROJECT_ROOT" <<'PRD_ROOTS'
from pathlib import Path
import os
import re
import subprocess
import sys

root = Path(sys.argv[1])
clean = {key: value for key, value in os.environ.items()
         if key not in ('CLAUDE_PLUGIN_ROOT', 'CODEX_PLUGIN_ROOT', 'OCTO_ROOT')}
clean['HOME'] = '/fixture home'
cases = [({'CLAUDE_PLUGIN_ROOT': '/claude root', 'CODEX_PLUGIN_ROOT': '/codex root',
           'OCTO_ROOT': '/resolved root'}, '/claude root'),
         ({'CODEX_PLUGIN_ROOT': '/codex root', 'OCTO_ROOT': '/resolved root'}, '/codex root'),
         ({'OCTO_ROOT': '/resolved root'}, '/resolved root'),
         ({'CLAUDE_PLUGIN_ROOT': '', 'CODEX_PLUGIN_ROOT': '', 'OCTO_ROOT': '/resolved root'}, '/resolved root'),
         ({'OCTO_ROOT': ''}, '/fixture home/.claude-octopus/plugin'),
         ({}, '/fixture home/.claude-octopus/plugin')]
for relative in ('commands/prd.md', '.cursor-plugin/commands/octo-prd.md'):
    text = (root / relative).read_text()
    blocks = re.findall(r'^```bash\n(.*?)^```$', text, re.M | re.S)
    assignments = []
    for block in blocks:
        assignment = re.search(r'^[ \t]*(OCTO_ROOT=.+)$', block, re.M)
        if assignment:
            assignments.append(assignment.group(1))
    assert len(assignments) == 2, (relative, assignments)
    for assignment in assignments:
        for pins, expected in cases:
            result = subprocess.run(['bash', '-eu', '-c', assignment + '; printf "%s" "$OCTO_ROOT"'],
                env=dict(clean, **pins), capture_output=True, text=True, check=True)
            assert result.stdout == expected, (relative, assignment, pins, expected, result.stdout)
PRD_ROOTS
then test_pass; else test_fail "PRD replaced the resolved installation"; fi

test_case "workflow source templates preserve host-root precedence"
if python3 - "$PROJECT_ROOT" <<'TEMPLATE_ROOTS'
from pathlib import Path
import os
import re
import subprocess
import sys

root = Path(sys.argv[1])
old = '${CLAUDE_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}'
clean = {key: value for key, value in os.environ.items()
         if key not in ('CLAUDE_PLUGIN_ROOT', 'CODEX_PLUGIN_ROOT')}
clean['HOME'] = '/fixture home'
for template in (root / '.claude/skills').glob('*/*.tmpl'):
    text = template.read_text()
    assert old not in text, template
    assignments = re.findall(r'^OCTO_(?:RESEARCH_)?ROOT=(.+)$', text, re.M)
    assert assignments, template
    for expression in assignments:
        for pins, expected in [({'CLAUDE_PLUGIN_ROOT': '/claude root', 'CODEX_PLUGIN_ROOT': '/codex root'}, '/claude root'),
                               ({'CODEX_PLUGIN_ROOT': '/codex root'}, '/codex root'),
                               ({}, '/fixture home/.claude-octopus/plugin')]:
            result = subprocess.run(['bash', '-c', 'selected=' + expression + '; printf "%s" "$selected"'],
                env=dict(clean, **pins), capture_output=True, text=True, check=True)
            assert result.stdout == expected, (template, expression, expected, result.stdout)
TEMPLATE_ROOTS
then test_pass; else test_fail "source template lost the selected host root"; fi

test_summary
