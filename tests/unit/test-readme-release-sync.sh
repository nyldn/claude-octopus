#!/usr/bin/env bash
set -euo pipefail

# Keep fixture state, shell options and framework counters local to each group.
suite_tmp_base="${TEST_TMP_DIR:-${TMPDIR:-/tmp}}"
mkdir -p -- "$suite_tmp_base" || exit 1
suite_tmp_base="$(CDPATH='' cd -P -- "$suite_tmp_base" && pwd -P)" || exit 1
suite_tmp="$(mktemp -d "$suite_tmp_base/octo-suite.XXXXXX")" || exit 1

_group_signal_tree() {
    local mode="$1" root="${2:-0}" tag="${3:-}"
    python3 -I - "$mode" "$root" "$tag" "$$" <<'PY_TREE'
import ctypes
import os
import signal
import struct
import subprocess
import sys
import time

mode, root_s, tag, self_s = sys.argv[1:5]
root = int(root_s) if root_s.isdigit() else 0
self_pid = int(self_s)
my_pgid = os.getpgrp()
entry = f"OCTO_C9_GROUP_TAG={tag}".encode() if tag else b""
_DARWIN_LIBC = None
_DARWIN_ARGMAX = None


def procargs2_env(buf):
    argc = int.from_bytes(buf[:4], sys.byteorder)
    rest = buf[4:]
    end = rest.find(b"\0")
    if end < 0:
        return []
    end += 1
    pos = end + (-end) % struct.calcsize("P")
    if rest[end:pos].strip(b"\0"):
        pos = end
    fields = rest[pos:].split(b"\0")
    env = []
    for field in fields[argc:]:
        if not field:
            break
        env.append(field)
    return env


def darwin_env(pid):
    global _DARWIN_LIBC, _DARWIN_ARGMAX
    if _DARWIN_LIBC is None:
        _DARWIN_LIBC = ctypes.CDLL(None, use_errno=True)
        size = ctypes.c_size_t(ctypes.sizeof(ctypes.c_int))
        argmax = ctypes.c_int(0)
        mib = (ctypes.c_int * 3)(1, 8, 0)
        if _DARWIN_LIBC.sysctl(mib, 2, ctypes.byref(argmax), ctypes.byref(size), None, 0) != 0:
            _DARWIN_ARGMAX = 0
        else:
            _DARWIN_ARGMAX = argmax.value
    if not _DARWIN_ARGMAX:
        return []
    buf = ctypes.create_string_buffer(_DARWIN_ARGMAX)
    size = ctypes.c_size_t(_DARWIN_ARGMAX)
    mib = (ctypes.c_int * 3)(1, 49, pid)
    if _DARWIN_LIBC.sysctl(mib, 3, buf, ctypes.byref(size), None, 0) != 0:
        return []
    return procargs2_env(buf.raw[: size.value])


def has_tag(pid):
    if not entry:
        return False
    try:
        if sys.platform.startswith("linux"):
            with open(f"/proc/{pid}/environ", "rb") as handle:
                return entry in handle.read().split(b"\0")
        return entry in darwin_env(pid)
    except OSError:
        return False


def scan_procs():
    procs = {}
    if sys.platform.startswith("linux"):
        try:
            names = os.listdir("/proc")
        except OSError:
            return procs
        for name in names:
            if not name.isdecimal():
                continue
            pid = int(name)
            try:
                with open(f"/proc/{pid}/stat", "rb") as handle:
                    fields = handle.read().rsplit(b")", 1)[1].split()
                if fields[0] == b"Z":
                    continue
                procs[pid] = (int(fields[1]), int(fields[2]))
            except (OSError, IndexError, ValueError):
                continue
        return procs
    try:
        out = subprocess.check_output(
            ["/bin/ps", "-ax", "-o", "pid=", "-o", "ppid=", "-o", "pgid=", "-o", "stat="],
            text=True,
            stderr=subprocess.DEVNULL,
        )
    except (OSError, subprocess.SubprocessError):
        return procs
    for line in out.splitlines():
        parts = line.split()
        if len(parts) < 4 or not (parts[0].isdecimal() and parts[1].isdecimal() and parts[2].isdecimal()):
            continue
        if parts[3].startswith("Z"):
            continue
        procs[int(parts[0])] = (int(parts[1]), int(parts[2]))
    return procs


def scan_owned():
    procs = scan_procs()
    owned = {}
    if root > 1 and root != self_pid and root in procs:
        owned[root] = procs[root][1]
    elif root > 1 and root != self_pid and not procs:
        try:
            os.kill(root, 0)
            owned[root] = os.getpgid(root)
        except OSError:
            pass
    for pid, (ppid, pgid) in procs.items():
        if pid == self_pid or pid == os.getpid():
            continue
        matched = False
        if root > 1:
            cur = pid
            seen = set()
            while cur > 1 and cur not in seen:
                if cur == root:
                    matched = True
                    break
                seen.add(cur)
                info = procs.get(cur)
                if info is None:
                    break
                cur = info[0]
        if not matched and has_tag(pid):
            matched = True
        if matched:
            owned[pid] = pgid
    return owned


if mode == "term":
    for pid, pgid in scan_owned().items():
        try:
            os.kill(pid, signal.SIGTERM)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGTERM)
            except (ProcessLookupError, PermissionError):
                pass
    sys.exit(0)

stopped = set()
groups = set()
for _ in range(30):
    found_new = False
    for pid, pgid in scan_owned().items():
        if pid not in stopped:
            found_new = True
            stopped.add(pid)
            try:
                os.kill(pid, signal.SIGSTOP)
            except (ProcessLookupError, PermissionError):
                pass
            if pid == pgid and pid != self_pid and pgid != my_pgid:
                groups.add(pgid)
                try:
                    os.killpg(pgid, signal.SIGSTOP)
                except (ProcessLookupError, PermissionError):
                    pass
    if not found_new:
        break
    time.sleep(0.005)

for pgid in groups:
    try:
        os.killpg(pgid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass
for pid in stopped:
    try:
        os.kill(pid, signal.SIGKILL)
    except (ProcessLookupError, PermissionError):
        pass

deadline = time.monotonic() + 2.0
while time.monotonic() < deadline:
    rem = scan_owned()
    if not rem:
        break
    for pid, pgid in rem.items():
        try:
            os.kill(pid, signal.SIGKILL)
        except (ProcessLookupError, PermissionError):
            pass
        if pid == pgid and pid != self_pid and pgid != my_pgid:
            try:
                os.killpg(pgid, signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                pass
    time.sleep(0.01)
PY_TREE
}

group_pid=
group_tag=
stop_group() {
    local target="${group_pid:-}" tag="${group_tag:-}" tries=0 stat="" ps_rc=0
    if [[ -z "$target" && -z "$tag" ]]; then
        return 0
    fi
    if [[ -n "$target" ]]; then
        kill -TERM "$target" 2>/dev/null || :
        _group_signal_tree term "$target" "$tag" || :
        while [[ "$tries" -lt 40 ]]; do
            ps_rc=0
            stat="$(ps -o stat= -p "$target" 2>/dev/null | tr -d '[:space:]')" || ps_rc=$?
            if [[ "$ps_rc" -ne 0 ]]; then
                if ! kill -0 "$target" 2>/dev/null; then
                    break
                fi
            elif [[ -z "$stat" || "$stat" == Z* ]]; then
                break
            fi
            sleep 0.02
            tries=$((tries + 1))
        done
    fi
    _group_signal_tree kill "${target:-0}" "$tag" || :
    if [[ -n "$target" ]]; then
        kill -KILL "$target" 2>/dev/null || :
        wait "$target" 2>/dev/null || :
    fi
    group_pid=
    group_tag=
}

cleanup_suite() {
    trap '' INT TERM HUP
    stop_group
    chmod -R u+rwx -- "$suite_tmp" 2>/dev/null || true
    rm -rf -- "$suite_tmp"
}
interrupt_suite() {
    local signal="$1"
    trap '' INT TERM HUP
    if [[ -z "${group_pid:-}" ]]; then
        group_pid="$(jobs -p 2>/dev/null | head -n 1 || true)"
    fi
    cleanup_suite
    trap - EXIT "$signal"
    kill -s "$signal" "$$"
}
trap cleanup_suite EXIT
trap 'interrupt_suite INT' INT
trap 'interrupt_suite TERM' TERM
trap 'interrupt_suite HUP' HUP

export PYTHONDONTWRITEBYTECODE=1 OCTOPUS_SKIP_PROVIDER_PROBES=true
unset CLAUDE_CODE_SESSION_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR CODEX_SESSION_ID CODEX_THREAD_ID
unset OPENAI_API_KEY ANTHROPIC_API_KEY GEMINI_API_KEY GOOGLE_API_KEY

prepare_group() {
    local group="$suite_tmp/$1"
    export HOME="$group/home" TMPDIR="$group/tmp" TEST_TMP_DIR="$group/test"
    export WORKSPACE_DIR="$HOME/.claude-octopus" CLAUDE_OCTOPUS_WORKSPACE="$HOME/.claude-octopus"
    export CLAUDE_PLUGIN_DATA="$group/plugin-data" CODEX_HOME="$group/codex"
    export OCTOPUS_WORKFLOW_STATE_DIR="$group/workflow-state" XDG_CONFIG_HOME="$HOME/.config"
    export XDG_CACHE_HOME="$HOME/.cache" XDG_DATA_HOME="$HOME/.local/share"
    mkdir -p "$HOME" "$TMPDIR"
}
group_failures=0
record_group() {
    local name=$1 status=$2
    if (( status == 130 )); then
        cleanup_suite || printf 'warning: cleanup_suite failed\n' >&2
        exit 130
    fi
    if (( status != 0 )); then
        printf 'Test group %s failed (status %d)\n' "$name" "$status" >&2
        group_failures=$((group_failures + 1))
    fi
}

# Readme release sync
group_tag="$$.readme-release-sync.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group readme-release-sync || exit 1
set +uo pipefail
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "README Release Sync"

SYNC_SCRIPT="$PROJECT_ROOT/scripts/sync-readme.py"
TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/octo-readme-sync-test.XXXXXX")"
CURRENT_VERSION="$(jq -r '.version' "$PROJECT_ROOT/.claude-plugin/plugin.json")"
CURRENT_COMMAND_COUNT="$(jq '.commands | length' "$PROJECT_ROOT/.claude-plugin/plugin.json")"
CURRENT_SKILL_COUNT="$(jq '.skills | length' "$PROJECT_ROOT/.claude-plugin/plugin.json")"
CURRENT_PERSONA_COUNT="$(find "$PROJECT_ROOT/agents/personas" -maxdepth 1 -type f -name '*.md' | wc -l | tr -d ' ')"
CURRENT_DROID_COUNT="$(find "$PROJECT_ROOT/agents/droids" -maxdepth 1 -type f -name '*.md' | wc -l | tr -d ' ')"
CURRENT_AGENT_COUNT="$((CURRENT_PERSONA_COUNT + CURRENT_DROID_COUNT))"
CURRENT_RELEASE_DATE="$(awk -v version="$CURRENT_VERSION" '
    $1 == "##" && $2 == "[" version "]" && $3 == "-" { print $4; exit }
' "$PROJECT_ROOT/CHANGELOG.md")"

cleanup() {
    rm -rf "$TMP_DIR"
}
trap cleanup EXIT

make_fixture() {
    local root="$1"

    mkdir -p \
        "$root/.claude-plugin" \
        "$root/.codex-plugin" \
        "$root/.factory-plugin" \
        "$root/docs" \
        "$root/agents/droids" \
        "$root/agents/personas" \
        "$root/scripts/lib" \
        "$root/tests/smoke" \
        "$root/tests/unit" \
        "$root/tests/integration"

    cp "$PROJECT_ROOT/README.md" "$root/README.md"
    cp "$PROJECT_ROOT/PRODUCT.md" "$root/PRODUCT.md"
    cp "$PROJECT_ROOT/CHANGELOG.md" "$root/CHANGELOG.md"
    cp "$PROJECT_ROOT/.claude-plugin/plugin.json" "$root/.claude-plugin/plugin.json"
    cp "$PROJECT_ROOT/.claude-plugin/plugin-manifest.json" "$root/.claude-plugin/plugin-manifest.json"
    cp "$PROJECT_ROOT/.claude-plugin/README.md" "$root/.claude-plugin/README.md"
    cp "$PROJECT_ROOT/.codex-plugin/plugin.json" "$root/.codex-plugin/plugin.json"
    cp "$PROJECT_ROOT/.factory-plugin/plugin.json" "$root/.factory-plugin/plugin.json"
    cp "$PROJECT_ROOT/.factory-plugin/marketplace.json" "$root/.factory-plugin/marketplace.json"
    cp "$PROJECT_ROOT/docs/AGENTS.md" "$root/docs/AGENTS.md"
    cp "$PROJECT_ROOT/docs/COMMAND-REFERENCE.md" "$root/docs/COMMAND-REFERENCE.md"
    cp "$PROJECT_ROOT/docs/README.md" "$root/docs/README.md"
    cp "$PROJECT_ROOT/scripts/orchestrate.sh" "$root/scripts/orchestrate.sh"
    cp "$PROJECT_ROOT/scripts/lib/model-resolver.sh" "$root/scripts/lib/model-resolver.sh"
    cp "$PROJECT_ROOT/scripts/lib/providers.sh" "$root/scripts/lib/providers.sh"
    cp "$PROJECT_ROOT/agents/personas/"*.md "$root/agents/personas/"
    cp "$PROJECT_ROOT/agents/droids/"*.md "$root/agents/droids/"
    local category test_file
    for category in smoke unit integration; do
        for test_file in "$PROJECT_ROOT/tests/$category"/test-*.sh; do
            : > "$root/tests/$category/$(basename "$test_file")"
        done
    done
}

if [[ -x "$SYNC_SCRIPT" ]]; then
    test_case "sync-readme.py exists and is executable"
    test_pass
else
    test_case "sync-readme.py exists and is executable"
    test_fail "missing executable README sync helper"
fi

test_case "tracked README surfaces are synchronized"
if "$SYNC_SCRIPT" --check >"$TEST_TMP_DIR/octo-readme-sync-check.out" 2>&1; then
    test_pass
else
    test_fail "README sync check failed: $(cat "$TEST_TMP_DIR/octo-readme-sync-check.out" 2>/dev/null)"
fi

fixture="$TMP_DIR/fixture"
make_fixture "$fixture"

python3 - "$fixture" <<'PY'
from pathlib import Path
import re
import sys

root = Path(sys.argv[1])
readme = root / "README.md"
text = readme.read_text()
text = re.sub(r"Version-\d+\.\d+\.\d+-blue", "Version-0.0.0-blue", text)
text = re.sub(r"Version \d+\.\d+\.\d+", "Version 0.0.0", text)
text = text.replace(
    "supports twelve external provider integrations",
    "supports eight external provider integrations",
    1,
)
text = text.replace(
    "<!-- BEGIN CURRENT RELEASE -->",
    "<!-- BEGIN CURRENT RELEASE -->\n> stale release copy",
    1,
)
text = re.sub(
    r"current plugin tracks \d+ Claude Code capability flags through "
    r"\*\*Claude Code v\d+\.\d+\.\d+\*\*",
    "current plugin tracks feature flags through **Claude Code v2.1.157**",
    text,
)
readme.write_text(text)

plugin_readme = root / ".claude-plugin/README.md"
plugin_text = plugin_readme.read_text()
plugin_text = re.sub(
    r"^- Optional: .*$",
    "- Optional: Codex CLI and Gemini CLI",
    plugin_text,
    count=1,
    flags=re.MULTILINE,
)
plugin_readme.write_text(plugin_text)

product = root / "PRODUCT.md"
product_text = product.read_text()
product_text = product_text.replace(
    "up to 12 external AI integrations",
    "up to 8 AI CLIs",
)
# Any historical count line must normalise back to the stable phrase, so an
# existing checkout converges on sync instead of carrying a stale number.
product_text = re.sub(
    r"Local CI parity: .*",
    "Local CI parity: 3 smoke, 7 unit, and 2 integration suites",
    product_text,
)
product_text = re.sub(
    r"\*\*Traction \(as of [0-9-]+\):\*\*",
    "**Traction (as of 1999-01-01):**",
    product_text,
)
product_text = re.sub(
    r"\d+ slash commands, \d+ skills, and \d+ specialized personas",
    "999 slash commands, 999 skills, and 999 specialized personas",
    product_text,
)
product.write_text(product_text)

for relative_path in (
    "docs/AGENTS.md",
    "docs/COMMAND-REFERENCE.md",
    "docs/README.md",
    ".codex-plugin/plugin.json",
    ".factory-plugin/plugin.json",
    ".factory-plugin/marketplace.json",
):
    path = root / relative_path
    surface_text = path.read_text()
    surface_text = re.sub(
        r"\b\d+ (expert )?personas, \d+ commands, \d+ skills\b",
        lambda match: f"999 {'expert ' if match.group(1) else ''}personas, 999 commands, 999 skills",
        surface_text,
    )
    surface_text = re.sub(
        r"\b\d+ specialized personas\b",
        "999 specialized personas",
        surface_text,
        count=1,
    )
    surface_text = re.sub(
        r"Complete reference for all \d+ Claude Octopus slash commands",
        "Complete reference for all 999 Claude Octopus slash commands",
        surface_text,
        count=1,
    )
    surface_text = re.sub(
        r"All \d+ slash commands",
        "All 999 slash commands",
        surface_text,
        count=1,
    )
    surface_text = re.sub(
        r"\d+ persona agents and \d+ native agents",
        "999 persona agents and 999 native agents",
        surface_text,
        count=1,
    )
    path.write_text(surface_text)

manifest = root / ".claude-plugin/plugin-manifest.json"
manifest_text = manifest.read_text()
manifest_text = re.sub(r'("count": )\d+', r'\g<1>999', manifest_text)
manifest_text = re.sub(r'("personas": )\d+', r'\g<1>999', manifest_text)
manifest_text = re.sub(r'("droids": )\d+', r'\g<1>999', manifest_text)
manifest.write_text(manifest_text)

plugin_text = plugin_readme.read_text()
plugin_text = re.sub(
    r"\b\d+ specialized agents\b",
    "999 specialized agents",
    plugin_text,
)
plugin_readme.write_text(plugin_text)

readme_text = readme.read_text()
readme_text = re.sub(
    r"^### \d+ Specialist Personas$",
    "### 999 Specialist Personas",
    readme_text,
    flags=re.MULTILINE,
)
readme_text = re.sub(r"\ball \d+ personas\b", "all 999 personas", readme_text)
readme_text = re.sub(r"\bAll \d+ personas\b", "All 999 personas", readme_text)
readme.write_text(readme_text)
PY

test_case "--check rejects deliberately stale README facts"
if "$SYNC_SCRIPT" --root "$fixture" --check >"$TEST_TMP_DIR/octo-readme-sync-stale.out" 2>&1; then
    test_fail "stale fixture unexpectedly passed"
else
    test_pass
fi

test_case "sync rejects missing or duplicate PRODUCT traction headings"
traction_validation_ok=true
for variant in missing duplicate; do
    traction_fixture="$TMP_DIR/traction-$variant"
    make_fixture "$traction_fixture"
    python3 - "$traction_fixture/PRODUCT.md" "$variant" <<'PY'
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
variant = sys.argv[2]
text = path.read_text()
pattern = r"^\*\*Traction \(as of [0-9-]+\):\*\*$"
match = re.search(pattern, text, flags=re.MULTILINE)
if match is None:
    raise SystemExit("fixture has no traction heading")
if variant == "missing":
    text = text[:match.start()] + text[match.end():]
else:
    text = text[:match.end()] + "\n" + match.group(0) + text[match.end():]
path.write_text(text)
PY
    traction_output="$TMP_DIR/traction-$variant.out"
    if "$SYNC_SCRIPT" --root "$traction_fixture" >"$traction_output" 2>&1 ||
       ! grep -qF 'PRODUCT traction evidence heading is missing or duplicated' "$traction_output"; then
        traction_validation_ok=false
    fi
done
if $traction_validation_ok; then
    test_pass
else
    test_fail "sync accepted a missing or duplicate PRODUCT traction heading"
fi

test_case "sync rejects duplicate singleton count surfaces"
duplicate_validation_ok=true
for variant in agent-catalog component-metadata; do
    duplicate_fixture="$TMP_DIR/duplicate-$variant"
    make_fixture "$duplicate_fixture"
    if [[ "$variant" == "agent-catalog" ]]; then
        line="$(grep -m1 'specialized personas' "$duplicate_fixture/docs/AGENTS.md")"
        printf '%s\n' "$line" >>"$duplicate_fixture/docs/AGENTS.md"
    else
        phrase="$(grep -oE '[0-9]+ personas, [0-9]+ commands, [0-9]+ skills' "$duplicate_fixture/.factory-plugin/marketplace.json")"
        python3 - "$duplicate_fixture/.factory-plugin/marketplace.json" "$phrase" <<'PY'
from pathlib import Path
import sys

path = Path(sys.argv[1])
phrase = sys.argv[2]
text = path.read_text()
path.write_text(text.replace(phrase, f"{phrase}; {phrase}", 1))
PY
    fi
    duplicate_output="$TMP_DIR/duplicate-$variant.out"
    if "$SYNC_SCRIPT" --root "$duplicate_fixture" >"$duplicate_output" 2>&1; then
        duplicate_validation_ok=false
    fi
done
if $duplicate_validation_ok; then
    test_pass
else
    test_fail "sync accepted a duplicated singleton count surface"
fi

test_case "sync repairs release, model, count, and capability facts"
if "$SYNC_SCRIPT" --root "$fixture" >"$TEST_TMP_DIR/octo-readme-sync-update.out" 2>&1 &&
   "$SYNC_SCRIPT" --root "$fixture" --check >"$TEST_TMP_DIR/octo-readme-sync-recheck.out" 2>&1 &&
   grep -q "Version-${CURRENT_VERSION}-blue" "$fixture/README.md" &&
   grep -q "v${CURRENT_VERSION}.*(new)" "$fixture/README.md" &&
   grep -q 'supports twelve external provider integrations.*Cursor CLI.*Kimi Code' "$fixture/README.md" &&
   grep -qF '| **v9** | Up to 10 external provider integrations (Codex, Antigravity CLI, Copilot, Qwen, Ollama, Perplexity, OpenRouter, OrcaRouter, OpenCode, and Grok)' "$fixture/README.md" &&
   grep -q 'OrcaRouter' "$fixture/README.md" &&
   grep -q 'GPT-5.6 Sol' "$fixture/README.md" &&
   grep -q 'Claude Opus 5' "$fixture/README.md" &&
   grep -q 'Claude Sonnet 5' "$fixture/README.md" &&
   grep -qE '[0-9]+ Claude Code capability flags through.*v[0-9]+\.[0-9]+\.[0-9]+' "$fixture/README.md" &&
   grep -q 'OpenCode CLI, Cursor CLI (`agent`), xAI API key (Grok), and Kimi Code CLI' "$fixture/.claude-plugin/README.md" &&
   grep -q 'OrcaRouter' "$fixture/.claude-plugin/README.md" &&
   grep -q "all ${CURRENT_COMMAND_COUNT} commands" "$fixture/.claude-plugin/README.md" &&
   grep -q "${CURRENT_PERSONA_COUNT} specialized agents" "$fixture/.claude-plugin/README.md" &&
   grep -q 'up to 12 external AI integrations' "$fixture/PRODUCT.md" &&
   grep -q "${CURRENT_COMMAND_COUNT} slash commands, ${CURRENT_SKILL_COUNT} skills, and ${CURRENT_PERSONA_COUNT} specialized personas" "$fixture/PRODUCT.md" &&
   grep -q "Complete reference for all ${CURRENT_COMMAND_COUNT} Claude Octopus slash commands" "$fixture/docs/COMMAND-REFERENCE.md" &&
   grep -q "All ${CURRENT_COMMAND_COUNT} slash commands" "$fixture/docs/README.md" &&
   grep -q "${CURRENT_PERSONA_COUNT} persona agents and ${CURRENT_DROID_COUNT} native agents" "$fixture/docs/README.md" &&
   grep -q "${CURRENT_PERSONA_COUNT} specialized personas" "$fixture/docs/AGENTS.md" &&
   grep -q "### ${CURRENT_PERSONA_COUNT} Specialist Personas" "$fixture/README.md" &&
   grep -q "all ${CURRENT_PERSONA_COUNT} personas" "$fixture/README.md" &&
   grep -q "All ${CURRENT_PERSONA_COUNT} personas" "$fixture/README.md" &&
   grep -q 'Categories span Software Engineering, Specialized Development, Documentation & Communication, Research & Strategy, Business & Compliance, and Creative & Design\.' "$fixture/README.md" &&
   ! grep -qE '^Categories: .*\([0-9]+\)' "$fixture/README.md" &&
   jq -e --argjson commands "$CURRENT_COMMAND_COUNT" \
      --argjson agents "$CURRENT_AGENT_COUNT" \
      --argjson personas "$CURRENT_PERSONA_COUNT" \
      --argjson droids "$CURRENT_DROID_COUNT" \
      --argjson skills "$CURRENT_SKILL_COUNT" \
      '.components.commands.count == $commands and
       .components.agents.count == $agents and
       .components.agents.breakdown.personas == $personas and
       .components.agents.breakdown.droids == $droids and
       .components.skills.count == $skills' \
      "$fixture/.claude-plugin/plugin-manifest.json" >/dev/null &&
   cmp -s "$PROJECT_ROOT/.codex-plugin/plugin.json" "$fixture/.codex-plugin/plugin.json" &&
   grep -q "${CURRENT_PERSONA_COUNT} expert personas, ${CURRENT_COMMAND_COUNT} commands, ${CURRENT_SKILL_COUNT} skills" "$fixture/.factory-plugin/plugin.json" &&
   grep -q "${CURRENT_PERSONA_COUNT} personas, ${CURRENT_COMMAND_COUNT} commands, ${CURRENT_SKILL_COUNT} skills" "$fixture/.factory-plugin/marketplace.json" &&
   grep -qF "**Traction (as of ${CURRENT_RELEASE_DATE}):**" "$fixture/PRODUCT.md" &&
   grep -qF 'Local CI parity: `make ci-local` runs the same smoke, unit, and integration suites as CI' "$fixture/PRODUCT.md" &&
   ! grep -qE 'Local CI parity: [0-9]+ smoke' "$fixture/PRODUCT.md" &&
   ! grep -qE 'Version-0\.0\.0-blue|stale release copy|v2\.1\.157' "$fixture/README.md"; then
    test_pass
else
    test_fail "sync did not restore the expected README facts"
fi

test_case "repeat sync refreshes generated PRODUCT capabilities when runtime facts change"
capability_fixture="$TMP_DIR/capability-refresh"
make_fixture "$capability_fixture"
if python3 - "$SYNC_SCRIPT" "$capability_fixture" <<'PYTEST'
from pathlib import Path
import re
import subprocess
import sys

script = sys.argv[1]
root = Path(sys.argv[2])
product = root / "PRODUCT.md"
pattern = r"^- \d+\+? Claude Code (?:feature|capability) flags tracked through v[0-9.]+$"
text, count = re.subn(
    pattern,
    "- 1+ Claude Code feature flags tracked through v0.0.1",
    product.read_text(),
    flags=re.MULTILINE,
)
assert count == 1, "missing PRODUCT capability fixture line"
product.write_text(text)
subprocess.run([script, "--root", str(root)], check=True, capture_output=True)
capability_pattern = r"^- (\d+) Claude Code capability flags tracked through v([0-9.]+)$"
first = re.search(capability_pattern, product.read_text(), flags=re.MULTILINE)
assert first is not None, "initial sync did not write its capability line"
first_version = tuple(int(part) for part in first.group(2).split("."))
injected_version = (first_version[0] + 1, 0, 0)
injected_gate = ".".join(str(part) for part in injected_version)
orchestrate = root / "scripts/orchestrate.sh"
orchestrate.write_text(orchestrate.read_text() + "\nSUPPORTS_README_SYNC_NEXT=false\n")
providers = root / "scripts/lib/providers.sh"
providers.write_text(
    providers.read_text() + f'\nversion_compare "$CLAUDE_CODE_VERSION" "{injected_gate}"\n'
)
subprocess.run([script, "--root", str(root)], check=True, capture_output=True)
second = re.search(capability_pattern, product.read_text(), flags=re.MULTILINE)
assert second is not None, "repeat sync did not write its capability line"
assert int(second.group(1)) == int(first.group(1)) + 1, "repeat sync retained a stale capability count"
second_version = tuple(int(part) for part in second.group(2).split("."))
assert second_version >= injected_version, "repeat sync retained a stale capability ceiling"
subprocess.run([script, "--root", str(root), "--check"], check=True, capture_output=True)
PYTEST
then
    test_pass
else
    test_fail "repeat sync did not update generated PRODUCT capability facts"
fi

test_case "release workflow regenerates and stages synchronized docs"
release_commit_block="$(sed -n '/^echo "2\/8 Committing\.\.\."/,/^git commit /p' "$PROJECT_ROOT/scripts/release.sh")"
changelog_line="$(grep -n '^octo_release_update_changelog ' "$PROJECT_ROOT/scripts/release.sh" | cut -d: -f1)"
sync_line="$(grep -n '^make sync$' "$PROJECT_ROOT/scripts/release.sh" | cut -d: -f1)"
if grep -q 'scripts/sync-readme.py' "$PROJECT_ROOT/Makefile" &&
   grep -q 'scripts/sync-readme.py --check' "$PROJECT_ROOT/Makefile" &&
   grep -q 'PRODUCT.md' <<<"$release_commit_block" &&
   grep -q 'README.md' <<<"$release_commit_block" &&
   grep -q 'docs/AGENTS.md' <<<"$release_commit_block" &&
   grep -q 'docs/COMMAND-REFERENCE.md' <<<"$release_commit_block" &&
   grep -q 'docs/README.md' <<<"$release_commit_block" &&
   grep -q '\.claude-plugin/README.md' <<<"$release_commit_block" &&
   grep -q '\.claude-plugin/plugin-manifest.json' <<<"$release_commit_block" &&
   grep -q '\.codex-plugin/plugin.json' <<<"$release_commit_block" &&
   grep -q '\.factory-plugin/plugin.json' <<<"$release_commit_block" &&
   grep -q '\.factory-plugin/marketplace.json' <<<"$release_commit_block" &&
   [[ -n "$changelog_line" && -n "$sync_line" && "$changelog_line" -lt "$sync_line" ]]; then
    test_pass
else
    test_fail "release workflow does not regenerate and stage every synchronized doc surface"
fi

test_case "release guide documents every synchronized count surface"
release_guide_ok=true
for surface in \
    README.md \
    .claude-plugin/README.md \
    PRODUCT.md \
    docs/AGENTS.md \
    docs/COMMAND-REFERENCE.md \
    docs/README.md \
    .claude-plugin/plugin-manifest.json \
    .codex-plugin/plugin.json \
    .factory-plugin/plugin.json \
    .factory-plugin/marketplace.json; do
    if ! grep -qF "$surface" "$PROJECT_ROOT/RELEASING.md"; then
        release_guide_ok=false
    fi
done
if $release_guide_ok &&
   ! grep -qE '"[0-9]+ personas, N commands, N skills"' "$PROJECT_ROOT/RELEASING.md"; then
    test_pass
else
    test_fail "RELEASING.md omits a synchronized surface or hard-codes a persona count"
fi

test_case "public agent guidance omits private handoff files"
if [[ ! -e "$PROJECT_ROOT/AI_AGENT_HANDOFF.md" &&
      ! -e "$PROJECT_ROOT/RTK.md" &&
      ! -e "$PROJECT_ROOT/GOALS.md" ]] &&
   grep -q 'scripts/sync-readme.py.*owns' "$PROJECT_ROOT/AGENTS.md" &&
   grep -q 'scripts/sync-readme.py' "$PROJECT_ROOT/CLAUDE.md" &&
   grep -Eq 'make[[:space:]]+sync([^[:alnum:]_-]|$)' "$PROJECT_ROOT/AGENTS.md" &&
   grep -Eq 'make[[:space:]]+sync([^[:alnum:]_-]|$)' "$PROJECT_ROOT/CLAUDE.md"; then
    test_pass
else
    test_fail "private handoff files remain or public agent guidance lost the README contract"
fi

test_case "current model configuration guidance uses the frontier roster"
if grep -q 'gpt-6.2-sol' "$PROJECT_ROOT/commands/model-config.md" &&
   grep -q 'gpt-6.1-terra' "$PROJECT_ROOT/commands/model-config.md" &&
   grep -q 'gpt-5.6-luna' "$PROJECT_ROOT/commands/model-config.md" &&
   ! grep -qE 'GPT-5\.4|gpt-5\.4' "$PROJECT_ROOT/commands/model-config.md"; then
    test_pass
else
    test_fail "model-config command still presents defaults older than GPT-6.2 Sol"
fi

test_case "public documentation names all twelve external integrations"
if grep -q 'twelve external provider integrations' "$PROJECT_ROOT/README.md" &&
   grep -q '| .*OrcaRouter' "$PROJECT_ROOT/README.md" &&
   grep -q '| .*Kimi Code' "$PROJECT_ROOT/README.md" &&
   grep -q '| .*Cursor CLI' "$PROJECT_ROOT/README.md" &&
   grep -q 'Up to twelve external AI integrations' "$PROJECT_ROOT/.claude-plugin/README.md" &&
   grep -q 'OrcaRouter' "$PROJECT_ROOT/.claude-plugin/README.md" &&
   grep -q 'Cursor CLI' "$PROJECT_ROOT/.claude-plugin/README.md" &&
   grep -q 'Grok' "$PROJECT_ROOT/.claude-plugin/README.md" &&
   grep -q 'Kimi Code' "$PROJECT_ROOT/.claude-plugin/README.md" &&
   grep -q 'twelve external AI integrations' "$PROJECT_ROOT/docs/ARCHITECTURE.md" &&
   grep -q '| .*OrcaRouter' "$PROJECT_ROOT/docs/ARCHITECTURE.md" &&
   grep -q '| .*Cursor CLI' "$PROJECT_ROOT/docs/ARCHITECTURE.md" &&
   grep -q '| .*Kimi Code' "$PROJECT_ROOT/docs/ARCHITECTURE.md"; then
    test_pass
else
    test_fail "provider count/list differs across public documentation"
fi

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group readme-release-sync "$group_status"

# Shared marketplace sync
group_tag="$$.shared-marketplace-sync.${RANDOM}.$(date +%s)"
set +e
(
export OCTO_C9_GROUP_TAG="$group_tag"
prepare_group shared-marketplace-sync || exit 1
set +uo pipefail
set -euo pipefail

# Regression coverage for the shared nyldn/plugins marketplace release sync.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"

test_suite "Shared Marketplace Sync"

SYNC_SCRIPT="$PROJECT_ROOT/scripts/sync-shared-marketplace.sh"
LOCAL_SYNC_SCRIPT="$PROJECT_ROOT/scripts/sync-marketplace.sh"
RELEASE_SCRIPT="$PROJECT_ROOT/scripts/release.sh"
CHANGELOG_LIB="$PROJECT_ROOT/scripts/lib/release-changelog.sh"
CI_LIB="$PROJECT_ROOT/scripts/lib/release-ci.sh"
LOCAL_MARKETPLACE="$PROJECT_ROOT/.claude-plugin/marketplace.json"

pass() { test_case "$1"; test_pass; }
fail() { test_case "$1"; test_fail "${2:-$1}"; }

local_octo_version() {
    jq -r '.plugins[] | select(.name == "octo") | .version' "$LOCAL_MARKETPLACE"
}

local_octo_description() {
    jq -r '.plugins[] | select(.name == "octo") | .description' "$LOCAL_MARKETPLACE"
}

create_shared_marketplace_remote() {
    local remote="$1"
    local seed="$2"

    git init -q --bare "$remote"
    git init -q -b main "$seed"
    git -C "$seed" config user.name "Octopus Test"
    git -C "$seed" config user.email "octopus-test@example.com"

    mkdir -p "$seed/.claude-plugin" "$seed/.agents/plugins"
    cat > "$seed/.claude-plugin/marketplace.json" <<'JSON'
{
  "name": "nyldn-plugins",
  "owner": {
    "name": "nyldn",
    "url": "https://github.com/nyldn"
  },
  "metadata": {
    "description": "nyldn plugins for Claude Code workflows.",
    "version": "1.0.0"
  },
  "plugins": [
    {
      "name": "octo",
      "source": {
        "source": "url",
        "url": "https://github.com/nyldn/claude-octopus.git"
      },
      "description": "v9.41.0 - stale octopus marketplace entry",
      "version": "9.41.0",
      "author": {
        "name": "nyldn",
        "url": "https://github.com/nyldn"
      },
      "repository": "https://github.com/nyldn/claude-octopus",
      "homepage": "https://github.com/nyldn/claude-octopus",
      "license": "MIT",
      "keywords": [
        "multi-llm"
      ],
      "category": "orchestration"
    },
    {
      "name": "img",
      "source": {
        "source": "url",
        "url": "https://github.com/nyldn/img.git"
      },
      "description": "Generate and edit images.",
      "version": "0.1.18",
      "author": {
        "name": "nyldn",
        "url": "https://github.com/nyldn"
      },
      "repository": "https://github.com/nyldn/img",
      "homepage": "https://github.com/nyldn/img",
      "license": "MIT",
      "keywords": [
        "image-generation"
      ],
      "category": "creative"
    }
  ]
}
JSON

    cat > "$seed/.agents/plugins/marketplace.json" <<'JSON'
{
  "name": "nyldn-plugins",
  "plugins": [
    {
      "name": "claude-octopus",
      "source": {
        "source": "url",
        "url": "https://github.com/nyldn/claude-octopus.git"
      },
      "policy": {
        "installation": "AVAILABLE",
        "authentication": "ON_INSTALL"
      },
      "category": "Orchestration"
    }
  ]
}
JSON

    git -C "$seed" add .claude-plugin/marketplace.json .agents/plugins/marketplace.json
    git -C "$seed" commit -q -m "seed shared marketplace"
    git -C "$seed" remote add origin "$remote"
    git -C "$seed" push -q origin main
}

test_sync_script_exists() {
    test_case "sync-shared-marketplace.sh exists and is executable"
    if [[ -x "$SYNC_SCRIPT" ]]; then
        test_pass
    else
        test_fail "missing executable script at $SYNC_SCRIPT"
    fi
}

test_release_script_invokes_shared_marketplace_sync() {
    test_case "release.sh syncs shared marketplace after creating the GitHub release"
    if grep -q "sync-shared-marketplace.sh" "$RELEASE_SCRIPT"; then
        test_pass
    else
        test_fail "release.sh does not invoke scripts/sync-shared-marketplace.sh"
    fi
}

test_release_stages_routines_manifest() {
    test_case "release.sh stages the routines manifest after bumping it"

    local commit_block
    commit_block="$(sed -n '/^echo "2\/8 Committing\.\.\."/,/^git commit /p' "$RELEASE_SCRIPT")"
    if grep -q '\.claude-plugin/routines\.json' <<<"$commit_block"; then
        test_pass
    else
        test_fail "release.sh updates routines.json but omits it from the release commit"
    fi
}

test_release_updates_and_stages_browse_manifest() {
    test_case "release.sh updates and stages the plugin browse manifest"

    local commit_block
    commit_block="$(sed -n '/^echo "2\/8 Committing\.\.\."/,/^git commit /p' "$RELEASE_SCRIPT")"
    if grep -q "plugin_manifest_path = pathlib.Path('.claude-plugin/plugin-manifest.json')" "$RELEASE_SCRIPT" &&
       grep -q '\.claude-plugin/plugin-manifest\.json' <<<"$commit_block"; then
        test_pass
    else
        test_fail "release.sh does not version/count and stage plugin-manifest.json"
    fi
}

test_release_file_updates_are_portable() {
    test_case "release.sh avoids platform-specific sed -i syntax"
    if ! grep -q "sed -i ''" "$RELEASE_SCRIPT"; then
        test_pass
    else
        test_fail "release.sh still contains BSD-only sed -i syntax"
    fi
}

test_release_description_uses_current_summary() {
    test_case "release.sh replaces stale plugin summary and regenerates derived artifacts"

    if grep -q "version, summary = sys.argv\\[1:\\]" "$RELEASE_SCRIPT" &&
       grep -q "p\\['description'\\] = f'v{version}" "$RELEASE_SCRIPT" &&
       grep -q '^make sync$' "$RELEASE_SCRIPT"; then
        test_pass
    else
        test_fail "release.sh does not derive plugin metadata from the current release summary"
    fi
}

test_readme_provider_and_cost_contract() {
    test_case "README defines provider counting and auditable cost assumptions"

    if grep -q 'twelve external provider integrations' "$PROJECT_ROOT/README.md" &&
       ! grep -q 'Up to 9 providers' "$PROJECT_ROOT/README.md" &&
       grep -q 'developers.openai.com/api/docs/models/gpt-6.2-sol' "$PROJECT_ROOT/README.md" &&
       grep -q 'docs.perplexity.ai/docs/getting-started/pricing' "$PROJECT_ROOT/README.md" &&
       grep -q 'Antigravity.*bill nothing extra' "$PROJECT_ROOT/README.md" &&
       grep -q 'Long-context and provider-specific rate rules' "$PROJECT_ROOT/README.md" &&
       grep -q 'request fee' "$PROJECT_ROOT/README.md"; then
        test_pass
    else
        test_fail "README provider count or pricing assumptions remain ambiguous"
    fi
}

test_marketplace_description_error_uses_logger() {
    test_case "sync-marketplace routes missing descriptions through the logger"
    if grep -q 'log ERROR "description missing in \$PLUGIN_JSON"' "$PROJECT_ROOT/scripts/sync-marketplace.sh"; then
        test_pass
    else
        test_fail "sync-marketplace uses raw output for the missing-description error"
    fi
}

test_local_marketplace_sync_aligns_all_versions() {
    test_case "sync-marketplace rejects and repairs stale marketplace version fields"

    local fixture="$TEST_TMP_DIR/local-sync"
    local check_before_rc=0
    local check_after_rc=0
    local check_entry_rc=0
    local check_entry_repaired_rc=0
    local plugin_version metadata_version stale_entry_version
    local repaired_metadata_version repaired_entry_version

    mkdir -p "$fixture/scripts" "$fixture/.claude-plugin" "$fixture/agents/personas"
    cp "$LOCAL_SYNC_SCRIPT" "$fixture/scripts/sync-marketplace.sh"

    cat > "$fixture/.claude-plugin/plugin.json" <<'JSON'
{
  "version": "9.99.0",
  "description": "v9.99.0 — Fixture release. Run /octo:setup.",
  "keywords": ["fixture"],
  "skills": ["./skills/fixture"],
  "commands": ["./commands/fixture"]
}
JSON

    cat > "$fixture/.claude-plugin/marketplace.json" <<'JSON'
{
  "metadata": {"version": "1.0.0"},
  "plugins": [
    {
      "name": "octo",
      "description": "v9.99.0 - Fixture release. 0 personas, 1 commands, 1 skills. Run /octo:setup.",
      "version": "9.99.0",
      "keywords": ["fixture"]
    }
  ]
}
JSON

    bash "$fixture/scripts/sync-marketplace.sh" --check > "$TEST_TMP_DIR/local-sync-check-before.out" 2>&1 || check_before_rc=$?
    bash "$fixture/scripts/sync-marketplace.sh" > "$TEST_TMP_DIR/local-sync-update.out" 2>&1
    bash "$fixture/scripts/sync-marketplace.sh" --check > "$TEST_TMP_DIR/local-sync-check-after.out" 2>&1 || check_after_rc=$?

    jq '(.plugins[] | select(.name == "octo") | .version) = "1.0.0"' \
        "$fixture/.claude-plugin/marketplace.json" > "$TEST_TMP_DIR/local-sync-entry-stale.json"
    mv "$TEST_TMP_DIR/local-sync-entry-stale.json" "$fixture/.claude-plugin/marketplace.json"
    bash "$fixture/scripts/sync-marketplace.sh" --check > "$TEST_TMP_DIR/local-sync-check-entry.out" 2>&1 || check_entry_rc=$?

    plugin_version="$(jq -r '.version' "$fixture/.claude-plugin/plugin.json")"
    metadata_version="$(jq -r '.metadata.version' "$fixture/.claude-plugin/marketplace.json")"
    stale_entry_version="$(jq -r '.plugins[] | select(.name == "octo") | .version' "$fixture/.claude-plugin/marketplace.json")"

    bash "$fixture/scripts/sync-marketplace.sh" > "$TEST_TMP_DIR/local-sync-entry-repair.out" 2>&1
    bash "$fixture/scripts/sync-marketplace.sh" --check > "$TEST_TMP_DIR/local-sync-check-entry-repaired.out" 2>&1 || check_entry_repaired_rc=$?
    repaired_metadata_version="$(jq -r '.metadata.version' "$fixture/.claude-plugin/marketplace.json")"
    repaired_entry_version="$(jq -r '.plugins[] | select(.name == "octo") | .version' "$fixture/.claude-plugin/marketplace.json")"

    if [[ "$check_before_rc" -ne 0 &&
          "$check_after_rc" -eq 0 &&
          "$check_entry_rc" -ne 0 &&
          "$check_entry_repaired_rc" -eq 0 &&
          "$metadata_version" == "$plugin_version" &&
          "$stale_entry_version" != "$plugin_version" &&
          "$repaired_metadata_version" == "$plugin_version" &&
          "$repaired_entry_version" == "$plugin_version" ]] &&
       grep -Fqx "[WARN] Plugin version: $stale_entry_version (expected $plugin_version)" \
           "$TEST_TMP_DIR/local-sync-check-entry.out"; then
        test_pass
    else
        test_fail "expected independent entry-version rejection and repair; before=$check_before_rc after=$check_after_rc entry_check=$check_entry_rc entry_repaired=$check_entry_repaired_rc plugin=$plugin_version metadata=$metadata_version stale_entry=$stale_entry_version repaired_metadata=$repaired_metadata_version repaired_entry=$repaired_entry_version"
    fi
}

test_release_promotes_unreleased_changelog_notes() {
    test_case "release changelog helper promotes Unreleased notes into version entry"

    local changelog="$TEST_TMP_DIR/CHANGELOG.md"
    local release_version="9.42.0"
    local release_date="2026-06-02"
    local expected_header="## [${release_version}] - ${release_date}"
    local unreleased_block version_block

    cat > "$changelog" <<'MD'
# Changelog

## [Unreleased]

### Added

- Add Opus 4.8 routing.

### Changed

- Make council runner-backed by default.

      preserve this indented example

## [9.41.2] - 2026-05-28

### Fixed

- Previous patch release.
MD

    # shellcheck disable=SC1090
    source "$CHANGELOG_LIB"
    octo_release_update_changelog "$changelog" "$release_version" "$release_date" "Release summary" >"$TEST_TMP_DIR/octo-release-changelog.out"

    unreleased_block="$(awk '$0 == "## [Unreleased]" {flag=1; next} /^## \[/ && flag {flag=0} flag {print}' "$changelog")"
    version_block="$(awk -v heading="$expected_header" '$0 == heading {flag=1; next} /^## \[/ && flag {flag=0} flag {print}' "$changelog")"

    local boundary_blank_lines
    boundary_blank_lines="$(awk -v heading="$expected_header" '
        $0 == heading { in_version = 1; next }
        in_version && /^## \[/ { print blank_lines; exit }
        in_version && $0 == "" { blank_lines++; next }
        in_version { blank_lines = 0 }
    ' "$changelog")"

    if ! grep -Fqx -- "- Add Opus 4.8 routing." <<<"$unreleased_block" &&
       grep -Fqx -- "## [Unreleased]" "$changelog" &&
       ! grep -q '[^[:space:]]' <<<"$unreleased_block" &&
       grep -Fqx -- "- Add Opus 4.8 routing." <<<"$version_block" &&
       grep -Fqx -- "- Make council runner-backed by default." <<<"$version_block" &&
       ! grep -Fqx -- "      preserve this indented example" <<<"$unreleased_block" &&
       grep -Fqx -- "      preserve this indented example" <<<"$version_block" &&
       [[ "$boundary_blank_lines" == "1" ]] &&
       python3 -c 'from pathlib import Path; import sys; text = Path(sys.argv[1]).read_text(); header = sys.argv[2]; raise SystemExit(0 if f"{header}\n\n### Added" in text and f"{header}\n\n\n" not in text else 1)' "$changelog" "$expected_header" &&
       grep -q "Previous patch release" "$changelog"; then
        test_pass
    else
        test_fail "unreleased notes were not moved into the 9.42.0 entry"
    fi
}

test_release_ci_parser_matches_exact_aggregate_checks() {
    test_case "release CI parser matches exact aggregate check names"

    local checks_json smoke unit integ smoke_matrix missing
    checks_json='[
        {"name":"Smoke Tests (${{ matrix.os }})","state":"SKIPPED"},
        {"name":"Smoke Tests","state":"SUCCESS"},
        {"name":"Unit Tests (${{ matrix.os }})","state":"SKIPPED"},
        {"name":"Unit Tests","state":"SUCCESS"},
        {"name":"Integration Tests (full)","state":"SKIPPED"},
        {"name":"Integration Tests","state":"SUCCESS"},
        {"name":"CodeRabbit","state":"PENDING"}
    ]'

    # shellcheck disable=SC1090
    source "$CI_LIB"
    smoke="$(octo_pr_check_state "$checks_json" "Smoke Tests")"
    unit="$(octo_pr_check_state "$checks_json" "Unit Tests")"
    integ="$(octo_pr_check_state "$checks_json" "Integration Tests")"
    smoke_matrix="$(octo_pr_check_state "$checks_json" 'Smoke Tests (${{ matrix.os }})')"
    missing="$(octo_pr_check_state "$checks_json" "Required Future Check")"

    if [[ "$smoke" == "pass" &&
          "$unit" == "pass" &&
          "$integ" == "pass" &&
          "$smoke_matrix" == "skip" &&
          "$missing" == "pending" ]]; then
        test_pass
    else
        test_fail "expected exact aggregate checks to pass without matching matrix checks"
    fi
}

test_shared_marketplace_sync_updates_only_octo() {
    local remote="$TEST_TMP_DIR/plugins.git"
    local seed="$TEST_TMP_DIR/seed"
    local work="$TEST_TMP_DIR/work"
    local stale_output="$TEST_TMP_DIR/octo-shared-marketplace-check.out"
    local sync_output="$TEST_TMP_DIR/octo-shared-marketplace-sync.out"
    local check_output="$TEST_TMP_DIR/octo-shared-marketplace-check2.out"
    local drift_output="$TEST_TMP_DIR/octo-shared-marketplace-codex-drift.out"
    local duplicate_output="$TEST_TMP_DIR/octo-shared-marketplace-codex-duplicate.out"
    local source_output="$TEST_TMP_DIR/octo-shared-marketplace-codex-source.out"
    create_shared_marketplace_remote "$remote" "$seed"

    test_case "--check fails when shared octo entry is stale"
    if "$SYNC_SCRIPT" --repo "$remote" --workdir "$work" --check >"$stale_output" 2>&1; then
        test_fail "expected stale shared marketplace check to fail"
    else
        test_pass
    fi

    test_case "sync updates octo entry and pushes it to the shared marketplace"
    if "$SYNC_SCRIPT" --repo "$remote" --workdir "$work" >"$sync_output" 2>&1; then
        local expected_version expected_desc got_version got_desc img_version metadata_version
        expected_version="$(local_octo_version)"
        expected_desc="$(local_octo_description)"
        got_version="$(jq -r '.plugins[] | select(.name == "octo") | .version' "$work/.claude-plugin/marketplace.json")"
        got_desc="$(jq -r '.plugins[] | select(.name == "octo") | .description' "$work/.claude-plugin/marketplace.json")"
        img_version="$(jq -r '.plugins[] | select(.name == "img") | .version' "$work/.claude-plugin/marketplace.json")"
        metadata_version="$(jq -r '.metadata.version' "$work/.claude-plugin/marketplace.json")"
        if [[ "$got_version" == "$expected_version" && "$got_desc" == "$expected_desc" && "$img_version" == "0.1.18" && "$metadata_version" == "1.0.0" ]]; then
            test_pass
        else
            test_fail "expected octo=$expected_version and img=0.1.18/metadata=1.0.0, got octo=$got_version img=$img_version metadata=$metadata_version"
        fi
    else
        test_fail "sync command failed; output: $(cat "$sync_output" 2>/dev/null)"
    fi

    test_case "--check passes after sync"
    if "$SYNC_SCRIPT" --repo "$remote" --workdir "$work" --check >"$check_output" 2>&1 &&
       grep -q 'shared Codex marketplace selector is compatible (claude-octopus)' "$check_output"; then
        test_pass
    else
        test_fail "expected synced Claude entry and stable Codex selector to pass; output: $(cat "$check_output" 2>/dev/null)"
    fi

    test_case "--check rejects a renamed Codex marketplace selector"
    jq '(.plugins[] | select(.name == "claude-octopus")).name = "octo"' \
        "$work/.agents/plugins/marketplace.json" > "$work/.agents/plugins/marketplace.json.tmp"
    mv "$work/.agents/plugins/marketplace.json.tmp" "$work/.agents/plugins/marketplace.json"
    if "$SYNC_SCRIPT" --repo "$remote" --workdir "$work" --check >"$drift_output" 2>&1; then
        test_fail "expected renamed Codex selector to fail compatibility validation"
    elif grep -q "shared Codex marketplace must have exactly one 'claude-octopus' plugin entry" "$drift_output"; then
        test_pass
    else
        test_fail "expected Codex selector mismatch diagnostic; output: $(cat "$drift_output" 2>/dev/null)"
    fi

    test_case "--check rejects duplicate Codex marketplace selectors"
    git -C "$work" show HEAD:.agents/plugins/marketplace.json > "$work/.agents/plugins/marketplace.json"
    jq '.plugins += [.plugins[] | select(.name == "claude-octopus")]' \
        "$work/.agents/plugins/marketplace.json" > "$work/.agents/plugins/marketplace.json.tmp"
    mv "$work/.agents/plugins/marketplace.json.tmp" "$work/.agents/plugins/marketplace.json"
    if "$SYNC_SCRIPT" --repo "$remote" --workdir "$work" --check >"$duplicate_output" 2>&1; then
        test_fail "expected duplicate Codex selectors to fail compatibility validation"
    elif grep -q "shared Codex marketplace must have exactly one 'claude-octopus' plugin entry" "$duplicate_output"; then
        test_pass
    else
        test_fail "expected duplicate Codex selector diagnostic; output: $(cat "$duplicate_output" 2>/dev/null)"
    fi

    test_case "--check rejects an invalid Codex marketplace source URL"
    git -C "$work" show HEAD:.agents/plugins/marketplace.json > "$work/.agents/plugins/marketplace.json"
    jq '(.plugins[] | select(.name == "claude-octopus").source.url) = "https://example.com/not-octopus.git"' \
        "$work/.agents/plugins/marketplace.json" > "$work/.agents/plugins/marketplace.json.tmp"
    mv "$work/.agents/plugins/marketplace.json.tmp" "$work/.agents/plugins/marketplace.json"
    if "$SYNC_SCRIPT" --repo "$remote" --workdir "$work" --check >"$source_output" 2>&1; then
        test_fail "expected invalid Codex source URL to fail compatibility validation"
    elif grep -q "shared Codex marketplace 'claude-octopus' source is invalid: https://example.com/not-octopus.git" "$source_output"; then
        test_pass
    else
        test_fail "expected invalid Codex source diagnostic; output: $(cat "$source_output" 2>/dev/null)"
    fi
}

test_sync_script_exists
test_release_script_invokes_shared_marketplace_sync
test_release_stages_routines_manifest
test_release_updates_and_stages_browse_manifest
test_release_file_updates_are_portable
test_release_description_uses_current_summary
test_readme_provider_and_cost_contract
test_marketplace_description_error_uses_logger
test_local_marketplace_sync_aligns_all_versions
test_release_promotes_unreleased_changelog_notes
test_release_ci_parser_matches_exact_aggregate_checks
test_shared_marketplace_sync_updates_only_octo

test_summary
) &
group_pid=$!
wait "$group_pid"
group_status=$?
group_pid=
stop_group
set -e
record_group shared-marketplace-sync "$group_status"

(( group_failures == 0 ))
