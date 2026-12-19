#!/usr/bin/env bash
set -euo pipefail

_c9_orig_pwd="$(pwd -P)"
_c9_suite_dir_arg="${BASH_SOURCE[0]%/*}"
[[ "$_c9_suite_dir_arg" == "${BASH_SOURCE[0]}" ]] && _c9_suite_dir_arg="."
case "$_c9_suite_dir_arg" in
    /*) ;;
    *) _c9_suite_dir_arg="${_c9_orig_pwd%/}/$_c9_suite_dir_arg" ;;
esac
_C9_SUITE_DIR="$(CDPATH='' cd -P -- "$_c9_suite_dir_arg" && pwd -P)"
unset _c9_orig_pwd _c9_suite_dir_arg

# shellcheck source=tests/helpers/c9-group-supervisor.sh
source "$_C9_SUITE_DIR/../helpers/c9-group-supervisor.sh"
c9_supervisor_init

# Command registration
c9_begin_group command-registration
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group command-registration || exit 1
set +uo pipefail
# Test command registration and file integrity
# Validates that all command files exist and are registered

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "command registration and file integrity"

PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"
COMMANDS_DIR="$PROJECT_ROOT/commands"

echo -e "${BLUE}🧪 Testing command registration${NC}"
echo ""

# Helper functions
pass() { test_case "$1"; test_pass; }

fail() { test_case "$1"; test_fail "${2:-$1}"; }

info() { echo "$1"; }

# Test 1: plugin.json exists
echo "Test 1: Checking plugin.json exists..."
if [[ -f "$PLUGIN_JSON" ]]; then
    pass "plugin.json found"
else
    fail "plugin.json not found" "Expected: $PLUGIN_JSON"
    exit 1
fi

# Test 2: plugin.json has commands array
echo ""
echo "Test 2: Checking commands array in plugin.json..."
if grep -q '"commands"' "$PLUGIN_JSON"; then
    pass "Commands array exists in plugin.json"
else
    fail "Commands array missing" "plugin.json should have commands array"
fi

# Test 3: Extract all registered commands
echo ""
echo "Test 3: Extracting registered commands..."
REGISTERED_COMMANDS=$(grep -o '"\./commands/[^"]*"' "$PLUGIN_JSON" || true)
COMMAND_COUNT=$(echo "$REGISTERED_COMMANDS" | grep -c '.md' || echo 0)

if [[ $COMMAND_COUNT -gt 0 ]]; then
    pass "Found $COMMAND_COUNT registered commands"
    info "Registered commands:"
    echo "$REGISTERED_COMMANDS" | sed 's/^/     /'
else
    fail "No commands registered" "plugin.json should register command files"
fi

# Test 4: Verify each registered command file exists
echo ""
echo "Test 4: Checking if all registered command files exist..."
MISSING_FILES=0
while IFS= read -r cmd_path; do
    # Extract filename from path
    cmd_file=$(echo "$cmd_path" | sed 's/.*\/\([^"]*\)".*/\1/')
    full_path="$COMMANDS_DIR/$cmd_file"

    if [[ -f "$full_path" ]]; then
        pass "Command file exists: $cmd_file"
    else
        fail "Missing command file" "File not found: $full_path"
        MISSING_FILES=$((MISSING_FILES + 1))
    fi
done <<< "$REGISTERED_COMMANDS"

# Test 5: Verify multi.md is registered
echo ""
echo "Test 5: Checking multi.md registration..."
if grep -q 'multi\.md' <<< "$REGISTERED_COMMANDS"; then
    pass "multi.md is registered"
else
    fail "multi.md not registered" "plugin.json should include multi.md"
fi

# Test 6: Verify all .md files in commands dir are registered
echo ""
echo "Test 6: Checking for unregistered command files..."
UNREGISTERED=0
if [[ -d "$COMMANDS_DIR" ]]; then
    for cmd_file in "$COMMANDS_DIR"/*.md; do
        if [[ -f "$cmd_file" ]]; then
            basename=$(basename "$cmd_file")
            if ! grep -Fxq "\"./commands/$basename\"" <<< "$REGISTERED_COMMANDS"; then
                fail "Unregistered command file" "File exists but not in plugin.json: $basename"
                UNREGISTERED=$((UNREGISTERED + 1))
            fi
        fi
    done

    if [[ $UNREGISTERED -eq 0 ]]; then
        pass "All command files are registered"
    fi
else
    fail "Commands directory not found" "Expected: $COMMANDS_DIR"
fi

# Test 7: Check each command file has valid frontmatter
echo ""
echo "Test 7: Validating command file frontmatter..."
INVALID_FRONTMATTER=0
if [[ -d "$COMMANDS_DIR" ]]; then
    for cmd_file in "$COMMANDS_DIR"/*.md; do
        if [[ -f "$cmd_file" ]]; then
            basename=$(basename "$cmd_file")

            # Check for opening ---
            if [[ "$(head -1 "$cmd_file")" != "---" ]]; then
                fail "Invalid frontmatter" "$basename missing opening ---"
                INVALID_FRONTMATTER=$((INVALID_FRONTMATTER + 1))
                continue
            fi

            # Check for closing --- within first 40 lines
            if ! awk 'NR >= 2 && NR <= 40 && $0 == "---" { found=1 } END { exit !found }' "$cmd_file"; then
                fail "Invalid frontmatter" "$basename missing closing ---"
                INVALID_FRONTMATTER=$((INVALID_FRONTMATTER + 1))
                continue
            fi

            # Check for description: field
            if ! grep -q '^description:' "$cmd_file"; then
                fail "Missing description field" "$basename has no description: field"
                INVALID_FRONTMATTER=$((INVALID_FRONTMATTER + 1))
                continue
            fi
        fi
    done

    if [[ $INVALID_FRONTMATTER -eq 0 ]]; then
        pass "All command files have valid frontmatter"
    fi
fi

# Test 8: Verify key commands exist
echo ""
echo "Test 8: Checking for essential commands..."
ESSENTIAL_COMMANDS=("multi.md" "review.md" "discover.md" "embrace.md" "setup.md")  # v8.41.0: debate/research/setup consolidated into skills
MISSING_ESSENTIAL=0

for essential in "${ESSENTIAL_COMMANDS[@]}"; do
    if [[ -f "$COMMANDS_DIR/$essential" ]]; then
        pass "Essential command exists: $essential"
    else
        fail "Missing essential command" "Expected: $essential"
        MISSING_ESSENTIAL=$((MISSING_ESSENTIAL + 1))
    fi
done

# Test 9: Check for duplicate command names in frontmatter (when present)
echo ""
echo "Test 9: Checking for duplicate command names..."
COMMAND_NAMES=()
DUPLICATES=0

if [[ -d "$COMMANDS_DIR" ]]; then
    for cmd_file in "$COMMANDS_DIR"/*.md; do
        if [[ -f "$cmd_file" ]]; then
            cmd_name=$(grep '^command:' "$cmd_file" 2>/dev/null | sed 's/command:[[:space:]]*//' | tr -d '\r' || true)

            # command frontmatter is optional; skip files without it
            [[ -z "$cmd_name" ]] && continue

            # Check if this command name already exists
            if [[ ${#COMMAND_NAMES[@]} -gt 0 ]] && [[ " ${COMMAND_NAMES[*]} " == *" ${cmd_name} "* ]]; then
                fail "Duplicate command name" "Command '$cmd_name' appears in multiple files"
                DUPLICATES=$((DUPLICATES + 1))
            else
                COMMAND_NAMES+=("$cmd_name")
            fi
        fi
    done

    if [[ $DUPLICATES -eq 0 ]]; then
        pass "No duplicate command names found"
        info "Unique commands: ${#COMMAND_NAMES[@]}"
    fi
fi

# Test 10: Codex compatibility scans the migrated command directory once
echo ""
echo "Test 10: Checking Codex compatibility command targets..."
CODEX_COMPAT_SCRIPT="$PROJECT_ROOT/scripts/test-codex-compat.sh"
ROOT_COMMAND_TARGET_COUNT=$(grep -Fc 'CODEX_INSTRUCTION_TARGETS="$CODEX_INSTRUCTION_TARGETS commands"' "$CODEX_COMPAT_SCRIPT" || true)

if [[ "$ROOT_COMMAND_TARGET_COUNT" -eq 1 ]] && ! grep -F '.claude/commands' "$CODEX_COMPAT_SCRIPT" >/dev/null; then
    pass "Codex compatibility scans commands/ exactly once"
else
    fail "Duplicate or stale Codex command target" "Expected one commands/ target and no .claude/commands target"
fi

# Summary
echo ""
echo "━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"
echo -e "${BLUE}Test Summary${NC}"
test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group command-registration "$group_pid"
set -e

# Command compatibility redirects
c9_begin_group command-compatibility-redirects
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group command-compatibility-redirects || exit 1
set +uo pipefail
# Test deterministic command compatibility redirects and their removal metadata.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "command compatibility redirects"

TABLE="$PROJECT_ROOT/config/command-compatibility.json"

semver_ge() {
  local current="$1" minimum="$2" current_part minimum_part index
  local old_ifs="$IFS" current_parts minimum_parts
  IFS='.' read -r -a current_parts <<< "$current"
  IFS='.' read -r -a minimum_parts <<< "$minimum"
  IFS="$old_ifs"
  for index in 0 1 2; do
    current_part="${current_parts[$index]:-0}"
    minimum_part="${minimum_parts[$index]:-0}"
    [[ "$current_part" =~ ^[0-9]+$ && "$minimum_part" =~ ^[0-9]+$ ]] || return 1
    (( current_part > minimum_part )) && return 0
    (( current_part < minimum_part )) && return 1
  done
  return 0
}

test_case "Compatibility table exists and parses as schema 2"
if [[ -f "$TABLE" ]] && jq -e '
    .schema_version == 2
    and (.tiers | type == "object")
    and (.entries | type == "array")
    and (.aliases | type == "object")
' "$TABLE" >/dev/null; then
  test_pass
else
  test_fail "config/command-compatibility.json must define schema version 2 with tiers, entries, and aliases"
fi

test_case "Minimum removal version enforces a 2-minor-release window (>= 11.36.0)"
minimum_removal="$(jq -r '.minimum_removal_version // empty' "$TABLE")"
if [[ -n "$minimum_removal" ]] && semver_ge "$minimum_removal" "11.36.0"; then
  test_pass
else
  test_fail "minimum_removal_version must be >= 11.36.0, got ${minimum_removal:-<empty>}"
fi

test_case "Command tiers partition all 49 registered commands (10 core, 19 supported, 20 advanced, 0 deprecated)"
if python3 - "$TABLE" "$PROJECT_ROOT/.claude-plugin/plugin.json" "$PROJECT_ROOT/commands" <<'PY'
import json
from pathlib import Path
import re
import sys

table = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
plugin = json.loads(Path(sys.argv[2]).read_text(encoding="utf-8"))
commands_dir = Path(sys.argv[3])

expected_counts = {"core": 10, "supported": 19, "advanced": 20, "deprecated": 0}
tiers = table.get("tiers")
assert isinstance(tiers, dict), "tiers must be an object"
assert set(tiers.keys()) == set(expected_counts.keys()), f"unexpected tier keys: {sorted(tiers.keys())}"

seen = []
for tier_name, expected_len in expected_counts.items():
    items = tiers[tier_name]
    assert isinstance(items, list), f"tier {tier_name} must be a list"
    assert len(items) == expected_len, f"tier {tier_name}: expected {expected_len}, got {len(items)}"
    assert len(set(items)) == len(items), f"tier {tier_name} has duplicates"
    seen.extend(items)

assert len(seen) == len(set(seen)) == 49, f"expected 49 unique tiered commands, got {len(seen)} ({len(set(seen))} unique)"

manifest_cmds = sorted(Path(p).stem for p in plugin.get("commands", []))
disk_cmds = sorted(p.stem for p in commands_dir.glob("*.md"))
assert sorted(seen) == manifest_cmds == disk_cmds, (
    f"tier mismatch vs manifest/disk: {set(seen) ^ set(manifest_cmds)} / {set(seen) ^ set(disk_cmds)}"
)

entries = table.get("entries", [])
assert entries == [], f"expected empty active deprecated entries after v12 retirement, got {entries}"

retired = table.get("removed_in_v12", {})
expected_retired = {"budget-mode", "standard-mode", "premium-mode", "octo", "costs", "ladder", "dev"}
assert isinstance(retired, dict) and set(retired.keys()) == expected_retired, (
    f"removed_in_v12 mismatch: {set(retired.keys()) ^ expected_retired}"
)

active_cmds = set(tiers["core"]) | set(tiers["supported"]) | set(tiers["advanced"])
for cmd, entry in retired.items():
    assert cmd not in active_cmds, f"retired command {cmd} still in active tiers"
    assert not (commands_dir / f"{cmd}.md").exists(), f"retired command file still exists: commands/{cmd}.md"
    dest = entry["destination"]
    assert dest in active_cmds, f"retired {cmd} targets non-active command {dest}"
    assert isinstance(entry.get("arguments"), dict), f"retired {cmd} arguments must be an object"
    assert isinstance(entry.get("deprecated_in"), str) and entry["deprecated_in"], f"missing deprecated_in on {cmd}"
    assert entry.get("removed_in") == "12.0.0", f"missing removed_in=12.0.0 on {cmd}"
    repl = entry.get("replacement")
    assert isinstance(repl, str) and (repl == f"/octo:{dest}" or repl.startswith(f"/octo:{dest} ")), (
        f"retired {cmd} replacement {repl!r} must start with /octo:{dest}"
    )
    dest_text = (commands_dir / f"{dest}.md").read_text(encoding="utf-8").lower()
    for arg_key, arg_val in entry["arguments"].items():
        val_str = str(arg_val).lower()
        assert val_str and re.search(rf"(?<![a-z0-9_-]){re.escape(val_str)}(?![a-z0-9_-])", dest_text), (
            f"retired {cmd} -> {dest} claims {arg_key}={arg_val!r}, "
            f"but commands/{dest}.md does not document whole token {val_str!r}"
        )
    for repl_tok in repl.split()[1:]:
        tok_l = repl_tok.lower()
        assert re.search(rf"(?<![a-z0-9_-]){re.escape(tok_l)}(?![a-z0-9_-])", dest_text), (
            f"retired {cmd} replacement {repl!r} uses token {tok_l!r} not documented in commands/{dest}.md"
        )
PY
then
  test_pass
else
  test_fail "command tier partition, retired entry metadata, or destination capability check failed"
fi

test_case "All 7 retired command files and generated Cursor/Factory counterparts are removed"
if python3 - "$TABLE" "$PROJECT_ROOT" <<'PY'
import json
from pathlib import Path
import sys

table = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
root = Path(sys.argv[2])

for cmd in table["removed_in_v12"]:
    assert not (root / "commands" / f"{cmd}.md").exists(), f"commands/{cmd}.md must be deleted"
    cursor_name = "octo.md" if cmd == "octo" else f"octo-{cmd}.md"
    assert not (root / ".cursor-plugin/commands" / cursor_name).exists(), f".cursor-plugin/commands/{cursor_name} must be deleted"
    assert not (root / "adapters/factory/commands" / cursor_name).exists(), f"adapters/factory/commands/{cursor_name} must be deleted"
PY
then
  test_pass
else
  test_fail "one or more retired command files or generated counterparts still exist"
fi

test_case "Data-driven aliases map exclusively to active registered commands or skills without collisions"
if python3 - "$TABLE" "$PROJECT_ROOT/.claude-plugin/plugin.json" "$PROJECT_ROOT/commands" "$PROJECT_ROOT/skills" <<'PY'
import json
from pathlib import Path
import re
import sys

table = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
plugin = json.loads(Path(sys.argv[2]).read_text(encoding="utf-8"))
commands_dir = Path(sys.argv[3])
skills_dir = Path(sys.argv[4])

token_re = re.compile(r"^[a-z0-9][a-z0-9_-]*$")
registered_cmds = {Path(p).stem for p in plugin.get("commands", [])}
registered_skills = {Path(p).name for p in plugin.get("skills", [])}
deprecated_cmds = set(table["tiers"]["deprecated"])
invocable = registered_cmds | registered_skills

aliases = table.get("aliases")
assert isinstance(aliases, dict) and aliases, "aliases must be a non-empty object"

for alias, spec in aliases.items():
    assert token_re.match(alias), f"invalid alias token: {alias!r}"
    assert alias not in invocable, f"alias {alias!r} collides with an existing command or skill"
    assert isinstance(spec, dict), f"alias {alias!r} must map to an object with target and kind"
    kind = spec.get("kind")
    target = spec.get("target")
    assert kind in ("command", "skill"), f"alias {alias!r} has invalid kind {kind!r}"
    assert isinstance(target, str) and token_re.match(target), f"alias {alias!r} has invalid target {target!r}"
    if kind == "command":
        assert target in registered_cmds, f"alias {alias!r} targets unregistered command {target!r}"
        assert target not in deprecated_cmds, f"alias {alias!r} targets deprecated command {target!r}"
        assert (commands_dir / f"{target}.md").is_file(), f"missing command file for alias {alias!r} -> {target!r}"
    else:
        assert target in registered_skills, f"alias {alias!r} targets unregistered skill {target!r}"
        direct = skills_dir / target / "SKILL.md"
        nested = list(skills_dir.glob(f"*/{target}/SKILL.md"))
        assert direct.is_file() or nested, f"missing skill file for alias {alias!r} -> {target!r}"

assert aliases["cost"] == {"target": "usage", "kind": "command"}, aliases["cost"]
assert "usage" not in aliases, "usage is a registered command and must not be an alias"
for upd in ("update", "update-clis", "sys-update"):
    assert aliases[upd] == {"target": "skill-doctor", "kind": "skill"}, (upd, aliases[upd])
PY
then
  test_pass
else
  test_fail "alias table contains invalid, colliding, deprecated, or unresolved targets"
fi

assert_retired_entry() {
  local command_name="$1" destination="$2" cost_mode="${3:-}"
  test_case "Retired command $command_name has a deterministic v12 removal record"
  if [[ ! -f "$TABLE" ]]; then
    test_fail "compatibility table is missing"
    return
  fi

  if ! jq -e --arg command "$command_name" --arg destination "$destination" '
      .removed_in_v12[$command].destination == $destination
      and .removed_in_v12[$command].removed_in == "12.0.0"
  ' "$TABLE" >/dev/null; then
    test_fail "$command_name must be recorded in removed_in_v12 targeting $destination"
  elif [[ -n "$cost_mode" ]] && ! jq -e --arg command "$command_name" --arg cost_mode "$cost_mode" '
      .removed_in_v12[$command].arguments.cost_mode == $cost_mode
  ' "$TABLE" >/dev/null; then
    test_fail "$command_name must preserve cost mode $cost_mode"
  else
    test_pass
  fi
}

assert_retired_entry "budget-mode" "model-config" "budget"
assert_retired_entry "standard-mode" "model-config" "standard"
assert_retired_entry "premium-mode" "model-config" "premium"
assert_retired_entry "octo" "auto"
assert_retired_entry "costs" "usage"
assert_retired_entry "ladder" "refine"
assert_retired_entry "dev" "km"

test_case "Retired costs record preserves the costs view argument"
if jq -e '.removed_in_v12.costs.arguments.view == "costs"' "$TABLE" >/dev/null; then
  test_pass
else
  test_fail "costs must map to the costs view of usage"
fi

test_case "/octo:usage preserves banner-free JSON output and supports --view costs"
usage_cmd="$PROJECT_ROOT/commands/usage.md"
usage_json_dir="$(mktemp -d "$TEST_TMP_DIR/usage-json.XXXXXX")"
mkdir -p "$usage_json_dir/usage" "$usage_json_dir/results"
usage_costs_json_out="$(bash "$PROJECT_ROOT/scripts/helpers/usage-report.sh" \
  --view costs --format json \
  --usage-dir "$usage_json_dir/usage" \
  --results-dir "$usage_json_dir/results")"
if jq -e '.schema == "claude-code/usage-v1" and .view == "costs"' <<<"$usage_costs_json_out" >/dev/null &&
   grep -Fq 'For table output, **Your first output line MUST be:**' "$usage_cmd" &&
   grep -Fq 'emit only the helper output with no banner' "$usage_cmd" &&
   grep -Fq 'For JSON (`--format json` or machine-readable output) or CSV (`--format csv`), emit only the helper'\''s raw output with no banner' "$usage_cmd" &&
   grep -Fq -- '--view costs' "$usage_cmd" &&
   grep -Fq -- '--format json' "$usage_cmd" &&
   ! grep -Fq '$ARGUMENTS' "$usage_cmd"; then
  test_pass
else
  test_fail "usage.md must preserve standalone JSON output for --view costs and machine-readable requests without relying on \$ARGUMENTS shell substitution"
fi

test_case "All 7 retired v12 commands are removed from plugin.json"
still_registered=0
while IFS= read -r command_name; do
  if jq -e --arg path "./commands/${command_name}.md" '.commands | index($path)' \
      "$PROJECT_ROOT/.claude-plugin/plugin.json" >/dev/null; then
    printf 'retired command still registered: %s\n' "$command_name"
    still_registered=$((still_registered + 1))
  fi
done < <(jq -r '.removed_in_v12 | keys[]' "$TABLE")

if [[ "$still_registered" -eq 0 ]]; then
  test_pass
else
  test_fail "$still_registered retired command(s) are still registered in plugin.json"
fi

test_case "user-prompt-submit hook emits migration notice for removed v12 commands (including /octo:budget-mode)"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_REMOVED_HOOK'
import json
import os
import subprocess
import sys
from pathlib import Path

root = Path(sys.argv[1])
tmp_home = Path(sys.argv[2]) / "removed-hook-home"
tmp_home.mkdir(parents=True, exist_ok=True)
hook = root / "hooks/user-prompt-submit.sh"
compat = json.loads((root / "config/command-compatibility.json").read_text(encoding="utf-8"))
env = dict(os.environ)
env["HOME"] = str(tmp_home)
env["CLAUDE_PLUGIN_ROOT"] = str(root)
env["OCTOPUS_AUTO_ROUTER_MODE"] = "off"

for cmd, entry in compat["removed_in_v12"].items():
    payload = json.dumps({"prompt": f"/octo:{cmd}", "session_id": f"test-removed-{cmd}"})
    proc = subprocess.run(
        ["bash", str(hook)],
        input=payload,
        text=True,
        capture_output=True,
        env=env,
        timeout=10,
    )
    assert proc.returncode == 0, (cmd, proc.returncode, proc.stderr)
    out = json.loads(proc.stdout)
    ctx = out["hookSpecificOutput"]["additionalContext"]
    assert f"/octo:{cmd}" in ctx, (cmd, ctx)
    assert f"removed in v{entry['removed_in']}" in ctx, (cmd, ctx)
    assert entry["replacement"] in ctx, (cmd, entry["replacement"], ctx)
    assert f"/octo:{entry['destination']}" in ctx, (cmd, entry["destination"], ctx)
PY_REMOVED_HOOK
then
  test_pass
else
  test_fail "hooks/user-prompt-submit.sh did not emit expected migration notice for removed v12 commands"
fi

test_case "Skill tiers partition all 64 registered skills (12 public, 27 backing, 25 internal)"
if python3 - "$PROJECT_ROOT" <<'PY_SKILL_TIERS'
import json
import sys
from pathlib import Path
root = Path(sys.argv[1])
data = json.loads((root / "config/skill-tiers.json").read_text())
manifest = json.loads((root / ".claude-plugin/plugin.json").read_text())
registered = {Path(path.rstrip("/")).name for path in manifest["skills"]}
commands = {Path(path).stem for path in manifest["commands"]}
assert data["schema_version"] == 1, data["schema_version"]
tiers = data["tiers"]
assert sorted(tiers) == ["backing", "internal", "public"], sorted(tiers)
assert [len(tiers[t]) for t in ("public", "backing", "internal")] == [12, 27, 25]
names = tiers["public"] + tiers["backing"] + tiers["internal"]
assert len(names) == len(set(names)) == 64 and set(names) == registered, set(names) ^ registered
assert set(data["backing_commands"]) == set(tiers["backing"])
missing = sorted(c for c in data["backing_commands"].values() if c not in commands)
assert not missing, missing
PY_SKILL_TIERS
then
  test_pass
else
  test_fail "config/skill-tiers.json does not partition the registered skills"
fi

test_case "Assembly validator fails closed on damaged skill tiers"
if python3 - "$PROJECT_ROOT" "$TEST_TMP_DIR" <<'PY_SKILL_TIER_VALIDATION'
import json
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path
root = Path(sys.argv[1])
with tempfile.TemporaryDirectory(prefix="skill-tiers-", dir=sys.argv[2]) as temporary:
    fixture = Path(temporary)
    (fixture / "scripts").mkdir()
    (fixture / "config").mkdir()
    shutil.copyfile(root / "scripts/validate-plugin-assembly.py", fixture / "scripts/validate-plugin-assembly.py")
    shutil.copytree(root / ".claude-plugin", fixture / ".claude-plugin")
    shutil.copytree(root / ".cursor-plugin", fixture / ".cursor-plugin")
    shutil.copytree(root / ".factory-plugin", fixture / ".factory-plugin")
    shutil.copytree(root / "adapters/factory", fixture / "adapters/factory")
    shutil.copytree(root / "portable-skills", fixture / "portable-skills")
    shutil.copytree(root / "agents/droids", fixture / "agents/droids")
    shutil.copytree(root / "skills", fixture / "skills")
    shutil.copytree(root / ".claude/skills", fixture / ".claude/skills")
    shutil.copytree(root / "commands", fixture / "commands")
    (fixture / "hooks").mkdir()
    shutil.copyfile(root / "hooks/claude-hooks.json", fixture / "hooks/claude-hooks.json")
    shutil.copyfile(root / "hooks/claude-band.json", fixture / "hooks/claude-band.json")
    shutil.copytree(root / "hooks/band", fixture / "hooks/band")
    shutil.copyfile(root / "config/command-compatibility.json", fixture / "config/command-compatibility.json")
    good = json.loads((root / "config/skill-tiers.json").read_text())
    target = fixture / "config/skill-tiers.json"

    def run():
        return subprocess.run([sys.executable, str(fixture / "scripts/validate-plugin-assembly.py"), "--root", str(fixture)],
                              capture_output=True, text=True)

    target.write_text(json.dumps(good))
    result = run()
    assert result.returncode == 0, result.stderr

    def mutated(change):
        data = json.loads(json.dumps(good))
        change(data)
        return data

    cases = {
        "has no tier": mutated(lambda d: d["tiers"]["internal"].remove("sys-configure")),
        "duplicate skill": mutated(lambda d: d["tiers"]["public"].append("sys-configure")),
        "unknown skill": mutated(lambda d: d["tiers"]["public"].append("not-a-skill")),
        "no backing_commands entry": mutated(lambda d: d["backing_commands"].pop("skill-debate")),
        "is not a backing skill": mutated(lambda d: d["backing_commands"].update({"skill-ship": "review"})),
        "unregistered command": mutated(lambda d: d["backing_commands"].update({"skill-debate": "not-a-command"})),
        "schema_version": mutated(lambda d: d.update({"schema_version": 2})),
        "schema_version must be 1": mutated(lambda d: d.update({"schema_version": True})),
        "list of skill names": mutated(lambda d: d["tiers"].update({"public": "skill-ship"})),
    }
    for message, data in cases.items():
        target.write_text(json.dumps(data))
        result = run()
        assert result.returncode == 1 and message in result.stderr, (message, result.stderr)
    target.unlink()
    result = run()
    assert result.returncode == 1 and "missing required skill tier table" in result.stderr, result.stderr
    # Deleting BOTH command-compatibility.json and skill-tiers.json from the Octopus package must still fail closed.
    compat_copy = fixture / "config/command-compatibility.json"
    compat_backup = compat_copy.read_text()
    compat_copy.unlink()
    result = run()
    assert result.returncode == 1 and "missing required skill tier table" in result.stderr, result.stderr
    compat_copy.write_text(compat_backup)
    # Explicit collection outside ./skills must be discovered: omitted tier fails, adding tier passes.
    manifest_copy = fixture / ".claude-plugin/plugin.json"
    orig_manifest = manifest_copy.read_text()
    extra_skill_dir = fixture / "extra-skills/ext-skill"
    extra_skill_dir.mkdir(parents=True)
    (extra_skill_dir / "SKILL.md").write_text(
        '---\nname: ext-skill\ndescription: "External collection skill"\ndisable-model-invocation: true\n---\n'
    )
    coll_manifest = json.loads(orig_manifest)
    coll_manifest["skills"] = ["./skills", "./extra-skills"]
    manifest_copy.write_text(json.dumps(coll_manifest))
    target.write_text(json.dumps(good))
    result = run()
    assert result.returncode == 1 and "registered skill ext-skill has no tier" in result.stderr, result.stderr
    with_extra = mutated(lambda d: d["tiers"]["public"].append("ext-skill"))
    target.write_text(json.dumps(with_extra))
    result = run()
    assert result.returncode == 0, result.stderr
    # Distinct registered SKILL.md files declaring the same skill name must be rejected.
    dup_dir = fixture / "extra-skills/dup-skill"
    dup_dir.mkdir(parents=True)
    (dup_dir / "SKILL.md").write_text(
        '---\nname: skill-ship\ndescription: "Duplicate skill name"\ndisable-model-invocation: true\n---\n'
    )
    result = run()
    assert result.returncode == 1 and "duplicate registered skill name skill-ship" in result.stderr, result.stderr
    shutil.rmtree(fixture / "extra-skills")
    manifest_copy.write_text(orig_manifest)
    # Missing backing command file must be rejected even if still listed in plugin.json commands[].
    debate_cmd = fixture / "commands/debate.md"
    debate_backup = debate_cmd.read_text()
    debate_cmd.unlink()
    target.write_text(json.dumps(good))
    result = run()
    assert result.returncode == 1 and "backing_commands.skill-debate names an unregistered command" in result.stderr, result.stderr
    # Command symlink inside root preserves the manifest filename stem ("debate"), not the symlink target basename.
    (fixture / "templates").mkdir(exist_ok=True)
    target_template = fixture / "templates/debate-target.md"
    target_template.write_text(debate_backup)
    debate_cmd.symlink_to(target_template)
    target.write_text(json.dumps(good))
    result = run()
    assert result.returncode == 0, result.stderr
    target.write_text(json.dumps(mutated(lambda d: d["backing_commands"].update({"skill-debate": "debate-target"}))))
    result = run()
    assert result.returncode == 1 and "unregistered command" in result.stderr, result.stderr
    debate_cmd.unlink()
    target_template.unlink()
    debate_cmd.write_text(debate_backup)
    # Invalid UTF-8 bytes in config/skill-tiers.json must report a clean assembly error instead of crashing.
    target.write_bytes(b"\xff\xfe{}")
    result = run()
    assert result.returncode == 1 and "unreadable UTF-8 JSON" in result.stderr and "Traceback" not in result.stderr, result.stderr
    target.unlink()
    target.symlink_to(root / "config/skill-tiers.json")
    result = run()
    assert result.returncode == 1 and "unsafe skill tier table" in result.stderr, result.stderr
PY_SKILL_TIER_VALIDATION
then
  test_pass
else
  test_fail "validate-plugin-assembly.py accepted damaged skill tiers"
fi

test_case "Phase 1 exit gate: at most 11 Claude hook entries across at most 10 events, and all 49 commands resolve"
if jq -e '(.hooks | length) <= 10 and ([.hooks[][] | (.hooks // []) | length] | add) <= 11' \
     "$PROJECT_ROOT/hooks/claude-hooks.json" >/dev/null &&
   python3 - "$PROJECT_ROOT" <<'PY_PHASE1_GATE'
import json
import sys
from pathlib import Path
root = Path(sys.argv[1])
manifest = json.loads((root / ".claude-plugin/plugin.json").read_text())
table = json.loads((root / "config/command-compatibility.json").read_text())
tiered = {name for names in table["tiers"].values() for name in names}
stems = set()
for relative in manifest["commands"]:
    path = (root / relative).resolve()
    assert path.is_relative_to(root) and path.is_file(), relative
    stems.add(Path(relative).stem)
assert len(stems) == 49 and stems == tiered, stems ^ tiered
PY_PHASE1_GATE
then
  test_pass
else
  test_fail "Phase 1 hook budget exceeded or a registered command no longer resolves"
fi

test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group command-compatibility-redirects "$group_pid"
set -e

# Command meta prompt
c9_begin_group command-meta-prompt
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group command-meta-prompt || exit 1
set +uo pipefail
# Tests for /octo:meta-prompt command file integrity
# Validates: file exists, frontmatter, skill reference, core techniques, registration
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "/octo:meta-prompt command file integrity"

CMD_FILE="$PROJECT_ROOT/commands/meta-prompt.md"
SKILL_FILE="$(resolve_claude_skill_path "skill-meta-prompt")"
PLUGIN_JSON="$PROJECT_ROOT/.claude-plugin/plugin.json"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

# ── 1. File exists ──────────────────────────────────────────────────
if [[ -f "$CMD_FILE" ]]; then
    pass "meta-prompt.md exists"
else
    fail "meta-prompt.md exists" "file not found at $CMD_FILE"
fi

# ── 2. YAML frontmatter uses 'command:' field ───────────────────────
if head -1 "$CMD_FILE" | grep -q "^---$"; then
    if grep -c "^command: meta-prompt" "$CMD_FILE" >/dev/null 2>&1; then
        pass "frontmatter has command: meta-prompt"
    else
        fail "frontmatter has command: meta-prompt" "missing or incorrect command field"
    fi
else
    fail "frontmatter has command: meta-prompt" "no YAML frontmatter found"
fi

# ── 3. Has description in frontmatter ────────────────────────────────
if grep -c "^description:" "$CMD_FILE" >/dev/null 2>&1; then
    pass "frontmatter has description"
else
    fail "frontmatter has description" "missing description field"
fi

# ── 4. References skill-meta-prompt ──────────────────────────────────
if grep -c "skill-meta-prompt" "$CMD_FILE" >/dev/null 2>&1; then
    pass "references skill-meta-prompt"
else
    fail "references skill-meta-prompt" "no reference to skill-meta-prompt found"
fi

# ── 5. Skill file exists ────────────────────────────────────────────
if [[ -f "$SKILL_FILE" ]]; then
    pass "skill-meta-prompt.md exists"
else
    fail "skill-meta-prompt.md exists" "referenced skill file not found"
fi

# ── 6. Contains core techniques ──────────────────────────────────────
if grep -c "Task Decomposition" "$CMD_FILE" >/dev/null 2>&1; then
    pass "core technique: Task Decomposition"
else
    fail "core technique: Task Decomposition" "missing from command file"
fi

if grep -c "Fresh Eyes" "$CMD_FILE" >/dev/null 2>&1; then
    pass "core technique: Fresh Eyes Review"
else
    fail "core technique: Fresh Eyes Review" "missing from command file"
fi

# ── 7. Registered in plugin.json ─────────────────────────────────────
if grep -c "meta-prompt.md" "$PLUGIN_JSON" >/dev/null 2>&1; then
    pass "registered in plugin.json"
else
    fail "registered in plugin.json" "meta-prompt.md not found in plugin.json"
fi
test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group command-meta-prompt "$group_pid"
set -e

# Command workflow efficiency
c9_begin_group command-workflow-efficiency
set +e
set -m
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group command-workflow-efficiency || exit 1
set +uo pipefail
# Inert fixtures for the workflow efficiency changes.
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Command and workflow efficiency"
test_case "completion, retries, metadata, usage, context, and convergence behavior"
if python3 -I - "$(cd "$SCRIPT_DIR/../.." && pwd)" <<'PY_EFFICIENCY'
"""Inert behavior regressions for workflow sampling, lookup, and waiting."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest

ROOT = Path(sys.argv.pop(1))
LIB = ROOT / "scripts/lib"


def shell(script, *args, cwd=ROOT, timeout=12):
    """Run an inert shell fixture with a bounded timeout."""
    return subprocess.check_output(["bash", "-c", script, "bash", *(str(arg) for arg in args)],
                                   cwd=cwd, stderr=subprocess.PIPE, timeout=timeout).decode()


class EfficiencyTests(unittest.TestCase):
    def test_correction_completion_and_failure(self):
        """Notice fast worker completion without waiting for the progress cadence."""
        for rc in (0, 9):
            with tempfile.TemporaryDirectory() as tmp:
                script = f'''source "$1/workflows.sh"
RESULTS_DIR="$2"
log() {{ :; }}
tangle_normal_findings_summary() {{ echo finding; }}
tangle_correction_strategy_prompt() {{ :; }}
tangle_worktree_fingerprint() {{ echo same; }}
tangle_scope_contamination_summary() {{ :; }}
tangle_correction_identity_message() {{ :; }}
get_agent_model() {{ echo inert; }}
run_agent_sync() {{ sleep 0.15; echo partial; return {rc}; }}
OCTOPUS_TANGLE_CORRECTION_POLL_SECS=30
OCTOPUS_TANGLE_CORRECTION_STALL_WINDOW=1
start=$SECONDS
tangle_apply_review_corrections task context findings 1 inert || :
printf '%s\n' "$((SECONDS-start))" "$TANGLE_CORRECTION_STATUS"
cat "$TANGLE_CORRECTION_FILE"
'''
                out = shell(script, LIB, tmp)
                self.assertLess(int(out.splitlines()[0]), 4)
                self.assertIn("completed" if rc == 0 else "failed-no-progress", out)
                self.assertIn("partial", out)

    def test_retry_policy_and_inert_probe_loop(self):
        # Exercise the actual probe retry loop with file-backed inert captures.
        """Retry recoverable failures while preserving terminal-error behavior."""
        src = (LIB / "workflows.sh").read_text()
        start = src.index('    local auth_deadline=0')
        loop = src[start:src.index('    # Process output', start)]
        cases = [("ERROR: invalid API key", 1),
                 ("ERROR: API key revoked\nERROR: ECONNRESET", 1),
                 ("See auth/credentials.md, issue 401", 1),
                 ("ERROR: not logged in", 1),
                 ("ERROR: sandbox permission denied\nERROR: ECONNRESET", 1),
                 ("ERROR: HTTP 503 Service unavailable", 3),
                 ("ERROR: token refresh failed: connection timeout", 3),
                 ("ERROR: QUOTA_EXHAUSTED\nERROR: ECONNRESET", 1)]
        for diagnostic, expected in cases:
            with tempfile.TemporaryDirectory() as tmp:
                Path(tmp, "diagnostic").write_text(diagnostic)
                script = f'''source "$1/provider-failure.sh"
FIXTURE_TMP="$2"
run() {{
local agent_type=codex seat_timeout=100 max_auth_retries=2 auth_attempt=0 exit_code=0
local temp_input="$FIXTURE_TMP/in" raw_output="$FIXTURE_TMP/out" temp_output="$FIXTURE_TMP/copy" temp_errors="$FIXTURE_TMP/err"
local enhanced_prompt=x
local cmd_array=(inert)
local calls=0
log() {{ :; }}
sleep() {{ :; }}
octopus_capture_provider_output() {{ calls=$((calls+1)); cp "$FIXTURE_TMP/diagnostic" "$temp_errors"; : > "$raw_output"; return 1; }}
{loop}
echo "$calls"
}}
run
'''
                self.assertEqual(int(shell(script, LIB, tmp).strip()), expected, diagnostic)

    def test_workflows_can_be_sourced_by_basename(self):
        """Resolve workflow imports independently of the source path spelling."""
        output = shell('source workflows.sh; declare -F octopus_provider_failure_classify', cwd=LIB)
        self.assertEqual(output.strip(), 'octopus_provider_failure_classify')

    def test_large_diagnostics_preserve_pipefail_classification(self):
        """Consume large diagnostics without losing their classification to SIGPIPE."""
        for first, expected in [('ERROR: invalid API key', 'terminal'),
                                ('ERROR: ECONNRESET', 'retryable'),
                                ('ERROR: sandbox permission denied', 'other'),
                                ('RATE_LIMIT', 'terminal')]:
            script = '''set -o pipefail
source "$1/provider-failure.sh"
OCTOPUS_QUOTA_PATTERN=RATE_LIMIT
diagnostic="$2"
for ((i=0; i<20000; i++)); do diagnostic+=$'\\ncontext line'; done
octopus_provider_failure_classify codex "$diagnostic"
'''
            self.assertEqual(shell(script, LIB, first).strip(), expected)

    def test_stat_fallback_remains_size_sensitive(self):
        """Retain size sensitivity when both stat variants fail."""
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp, 'artifact'); path.write_text('first')
            script = '''source "$1/heartbeat.sh"
stat() { return 1; }
_octo_capture_file_signature "$2"
printf 'longer content' > "$2"
_octo_capture_file_signature "$2"
'''
            self.assertEqual([line.strip() for line in shell(script, LIB, path).splitlines()], ['5:unknown', '14:unknown'])

    def test_metadata_framing_and_freshness(self):
        """Preserve path framing and observe renames without reading file contents."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            names = ["space name", "line\nname", "unicode-雪", "deleted", "link", "broken", ".octo/runtime"]
            for name in names[:3]:
                (root / name).write_text("data")
            (root / "link").symlink_to("space name")
            (root / "broken").symlink_to("absent")
            paths = names + [names[0]]  # staged/unstaged duplicates stay framed
            def sample():
                """Collect the real metadata sampler output for the current fixture paths."""
                return subprocess.check_output(["python3", str(LIB / "worktree-metadata.py"), tmp],
                    input=b"\0".join(os.fsencode(n) for n in paths) + b"\0")
            expected = b""
            for n in paths:
                if n.startswith(".octo/"):
                    continue
                sig = "missing"
                if (root / n).exists():
                    st = (root / n).lstat()
                    sig = f"{st.st_size}:{st.st_mtime_ns // 1_000_000_000}"
                expected += b"path=" + os.fsencode(n) + b";" + sig.encode() + b"\n"
            self.assertEqual(sample(), expected)
            (root / names[0]).write_text("longer data")
            self.assertNotEqual(sample(), expected)
            (root / names[0]).rename(root / "renamed")
            self.assertIn(b"path=space name;missing", sample())
            stop = threading.Event()
            def rename_repeatedly():
                """Move the fixture path while the sampler observes concurrent changes."""
                while not stop.is_set():
                    (root / "renamed").rename(root / names[0])
                    (root / names[0]).rename(root / "renamed")
            worker = threading.Thread(target=rename_repeatedly)
            worker.start()
            try:
                for _ in range(4):
                    self.assertIn(b"path=space name;", sample())
            finally:
                stop.set()
                worker.join()
            # Sampling failures produce metadata sentinels, never file reads.
            code = f'''import io, runpy, sys, unittest.mock as m
sys.argv = ["sampler", {tmp!r}]
sys.stdin = m.Mock(buffer=io.BytesIO(b"space name\\0"))
with m.patch("os.path.exists", return_value=True), m.patch("os.lstat", side_effect=PermissionError):
 runpy.run_path({str(LIB / "worktree-metadata.py")!r}, run_name="__main__")
'''
            self.assertIn(b"0:unknown", subprocess.check_output(["python3", "-I", "-c", code]))

    def test_worktree_digest_matches_original_framing(self):
        """Match the original digest for staged, changed and unusual paths."""
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp, "repo")
            repo.mkdir()
            subprocess.run(["git", "init", "-q", str(repo)], check=True)
            shell('''set -o pipefail
source "$1/heartbeat.sh"
python3() { echo unexpected-python >&2; return 97; }
_octo_capture_worktree_fingerprint "$2"
''', LIB, repo)
            for name in ("changed", "deleted", "renamed", "space 雪", "line\nname"):
                (repo / name).write_text("before")
            subprocess.run(["git", "-C", str(repo), "add", "."], check=True)
            (repo / "changed").write_text("after and longer")
            os.utime(repo / "changed", ns=(-500_000_000, -500_000_000))
            (repo / "deleted").unlink()
            (repo / "renamed").rename(repo / "destination")
            (repo / "untracked").write_text("new")
            (repo / ".octo").mkdir()
            (repo / ".octo/runtime").write_text("runtime")
            (repo / "broken").symlink_to("missing")
            baseline = Path(tmp, "old.sh")
            baseline.write_bytes((ROOT / "tests/fixtures/command-workflow-efficiency/metadata-reference.sh").read_bytes())
            before = shell('source "$1"; _octo_capture_worktree_fingerprint "$2"', baseline, repo)
            after = shell('source "$1/heartbeat.sh"; _octo_capture_worktree_fingerprint "$2"', LIB, repo)
            self.assertEqual(before, after)
            # Runtime-only writes must not change the digest.
            (repo / ".octo/runtime").write_text("runtime changed")
            self.assertEqual(after, shell('source "$1/heartbeat.sh"; _octo_capture_worktree_fingerprint "$2"', LIB, repo))

    def test_fractional_pre_epoch_metadata_matches_stat_and_shell_fallback(self):
        """Keep batch, original and no-Python digests equal across the epoch."""
        reference = ROOT / "tests/fixtures/command-workflow-efficiency/metadata-reference.sh"
        with tempfile.TemporaryDirectory() as tmp:
            repo = Path(tmp)
            subprocess.run(["git", "init", "-q", tmp], check=True)
            artifact = repo / "space 雪\nchanged"
            artifact.write_text("before")
            subprocess.run(["git", "-C", tmp, "add", "."], check=True)
            artifact.write_text("after and longer")
            (repo / "link").symlink_to(artifact.name)
            (repo / "broken").symlink_to("missing")
            (repo / ".octo").mkdir()
            (repo / ".octo/runtime").write_text("ignored")
            for ns in (-1_500_000_001, -1_000_000_000, -500_000_000, -1,
                       0, 500_000_000, 1_500_000_001):
                with self.subTest(mtime_ns=ns):
                    os.utime(artifact, ns=(ns, ns))
                    script = '''source "$1"
_octo_capture_worktree_fingerprint "$3"
source "$2/heartbeat.sh"
_octo_capture_worktree_fingerprint "$3"
command() {
    [[ "$*" != "-v python3" ]] || return 1
    builtin command "$@"
}
_octo_capture_worktree_fingerprint "$3"
'''
                    original, batch, fallback = shell(script, reference, LIB, repo).splitlines()
                    self.assertEqual(batch, original)
                    self.assertEqual(fallback, original)

    def test_ordinary_metadata_does_not_launch_stat(self):
        """Keep whole seconds and post-epoch fractions on the batch fast path."""
        with tempfile.TemporaryDirectory() as tmp:
            artifact = Path(tmp, "artifact")
            artifact.write_text("data")
            for ns in (-1_000_000_000, 0, 500_000_000):
                with self.subTest(mtime_ns=ns):
                    os.utime(artifact, ns=(ns, ns))
                    code = f'''import io, runpy, sys, unittest.mock as m
sys.argv = ["sampler", {tmp!r}]
sys.stdin = m.Mock(buffer=io.BytesIO(b"artifact\\0"))
with m.patch("subprocess.run", side_effect=AssertionError("unexpected stat subprocess")):
 runpy.run_path({str(LIB / "worktree-metadata.py")!r}, run_name="__main__")
'''
                    expected = f"path=artifact;4:{artifact.lstat().st_mtime_ns // 1_000_000_000}\n"
                    self.assertEqual(subprocess.check_output(["python3", "-I", "-c", code]).decode(), expected)

    def test_context_snapshot_is_per_call(self):
        """Reuse one tracked-file snapshot without hiding later index changes."""
        with tempfile.TemporaryDirectory() as tmp:
            subprocess.run(["git", "init", "-q", tmp], check=True)
            for i in range(6):
                p = Path(tmp, str(i), "target.sh")
                p.parent.mkdir()
                p.write_text("fixture")
            subprocess.run(["git", "-C", tmp, "add", "."], check=True)
            out = shell('''source "$1/workflows.sh"
PROJECT_ROOT="$2"
git() { echo "$*" >> "$PROJECT_ROOT/git-calls"; command git "$@"; }
tangle_build_repo_context_block "wrong/target.sh wrong/another.py"
''', LIB, tmp)
            self.assertIn("0/target.sh\n1/target.sh\n2/target.sh\n3/target.sh", out)
            calls = Path(tmp, "git-calls").read_text().splitlines()
            self.assertEqual(sum(line.endswith(" ls-files") for line in calls), 1)
            p = Path(tmp, "another.py")
            p.write_text("fixture")
            subprocess.run(["git", "-C", tmp, "add", "another.py"], check=True)
            out = shell('''source "$1/workflows.sh"; PROJECT_ROOT="$2"
tangle_resolve_repo_context_files "wrong/another.py"
''', LIB, tmp)
            self.assertEqual(out.strip(), "another.py")

    def test_usage_stream_matches_baseline(self):
        # Frozen v11.19.0 output fixtures also work without repository history.
        """Keep report bytes stable while streaming the synthetic usage log."""
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "usage").mkdir()
            (root / "results/run").mkdir(parents=True)
            records = [{"provider": "codex", "model": "gpt-6-astra", "tokens_in": 300000,
                        "tokens_out": 100, "skill": "test", "mcp_server": "fixture"},
                       {"provider": "agy", "tokens_in": 1}]
            (root / "usage/a.jsonl").write_text("\ninvalid\n" + "\n".join(json.dumps(r) for r in records * 1000))
            (root / "results/run/summary.json").write_text('{"workflow":"test","seats":[{"provider":"claude"}]}')
            env = dict(os.environ, OCTOPUS_MODEL_PRICING_FILE=str(ROOT / "config/model-pricing.tsv"))
            for fmt in ("json", "csv", "table"):
                for view in ("usage", "costs"):
                    args = ["--format", fmt, "--view", view, "--usage-dir", str(root / "usage"), "--results-dir", str(root / "results")]
                    old = (ROOT / "tests/fixtures/command-workflow-efficiency" / f"{view}.{fmt}").read_bytes()
                    new = subprocess.check_output(["bash", str(ROOT / "scripts/helpers/usage-report.sh"), *args], cwd=ROOT, env=env)
                    self.assertEqual(old, new)

    def test_usage_append_and_rotation_keep_open_file_semantics(self):
        """Read appended rows from the open file after its pathname rotates."""
        script = (ROOT / "scripts/helpers/usage-report.sh").read_text()
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            usage = root / "usage"
            usage.mkdir()
            path = usage / "a.jsonl"
            path.write_text('{"provider":"codex","tokens_in":1}\n')
            body = script.split("python3 - <<'PYEOF'\n", 1)[1].rsplit("\nPYEOF", 1)[0]
            hook = f'''import builtins, os
original_open = builtins.open
target = {str(path)!r}
class RotateOnRead:
 def __init__(self, f): self.f = f; self.changed = False
 def __enter__(self): return self
 def __exit__(self, *args): self.f.close()
 def __iter__(self): return self
 def __next__(self):
  line = next(self.f)
  if not self.changed:
   self.changed = True
   with original_open(target, 'a') as out: out.write('{{"provider":"codex","tokens_in":2}}\\n')
   os.rename(target, target + '.rotated')
   with original_open(target, 'w') as out: out.write('{{"provider":"codex","tokens_in":999}}\\n')
  return line
def hooked_open(path, *args, **kwargs):
 f = original_open(path, *args, **kwargs)
 return RotateOnRead(f) if str(path) == target else f
builtins.open = hooked_open
'''
            env = dict(os.environ, _OCTOPUS_USAGE_DIR=str(usage),
                _OCTOPUS_RESULTS_DIR=str(root / "results"), _OCTOPUS_FORMAT="json",
                _OCTOPUS_VIEW="usage", _OCTOPUS_MODEL_PRICING_FILE=str(ROOT / "config/model-pricing.tsv"))
            output = subprocess.check_output(["python3", "-I", "-c", hook + body], cwd=ROOT, env=env)
        totals = json.loads(output)["totals"]
        self.assertEqual(totals["queries"], 2)
        self.assertEqual(totals["tokens_in"], 3)

    def test_yaml_wait_has_one_budget_and_keeps_required_workers(self):
        """Wait for required workers within one shared phase budget."""
        src = (LIB / "yaml-workflow.sh").read_text()
        start = src.index('    # Wait for remaining parallel agents')
        block = src[start:src.index('    # Result files land', start)]
        for completes_at, remaining in [(100, 0), (4, 2)]:
            out = shell(f'''run() {{
local pids=(12 13) phase_name=fixture task_group=fixture
RESULTS_DIR=/nonexistent TIMEOUT=6 OCTOPUS_CONVERGENCE_ENABLED=true
SECONDS=0
log() {{ :; }}
kill() {{ [[ "$1" == -0 ]] || exit 90; (( SECONDS < {completes_at} )); }}
sleep() {{ SECONDS=$((SECONDS + $1)); }}
check_convergence() {{ echo observed; return 0; }}
_yaml_wait_for_pids() {{ echo "remaining=$1"; }}
{block}
}}
run
''')
            self.assertEqual(out.count("observed"), 1)
            self.assertIn(f"remaining={remaining}", out)

    def test_explicit_convergence_files_and_cache(self):
        """Invalidate cached convergence only when the explicit inputs change."""
        with tempfile.TemporaryDirectory() as tmp:
            a, b = Path(tmp, "a space.md"), Path(tmp, "b\n雪.md")
            a.write_text("# Same\n")
            b.write_text("# Same\n")
            out = shell('''source "$1/similarity.sh"
OCTOPUS_CONVERGENCE_ENABLED=true
check_convergence "$2" "$3" || exit 1
jaccard_similarity() { echo recomputed >&2; return 99; }
check_convergence "$2" "$3" || exit 2
printf '# Different\n' > "$3"
check_convergence "$2" "$3" && exit 3
printf ok
''', LIB, a, b)
            self.assertEqual(out, "ok")


if __name__ == "__main__":
    unittest.main()
PY_EFFICIENCY
then
    test_pass
else
    test_fail "workflow efficiency regressions failed"
fi
test_summary
) </dev/null &
group_pid=$!
group_pgid=$group_pid
set +m
c9_finish_group command-workflow-efficiency "$group_pid"
set -e

(( group_failures == 0 ))
