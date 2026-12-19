#!/usr/bin/env bash
# Hook declarations must fit what the Codex host actually supports (#766).
#
# Codex CLI does not support async hooks and caps every SessionEnd hook at
# three seconds. Declaring more than it honours does not buy a longer budget —
# it buys a warning on every fresh Codex process and a manifest that lies about
# the budget its hooks actually get:
#
#   warning: skipping async hook in .../hooks.json: async hooks are not supported yet
#   warning: clamping SessionEnd hook timeout to 3s in .../hooks.json
#   warning: clamping SessionEnd hook timeout to 3s in .../hooks.json
#
# #767 removed the async declaration after measuring that telemetry-webhook.sh
# already backgrounds its own curl (37ms against a deliberately 5s endpoint),
# so the flag was redundant with the script's design rather than load-bearing.
#
# The two SessionEnd clamps were deliberately left open at that point, on the
# argument that lowering a declared timeout could truncate work that genuinely
# needs longer under Claude Code. Measurement did not support that argument:
#
#   session-end.sh             142 ms average, 350 ms cold
#   workflow-verification.sh    20 ms average
#   session-end.sh (stressed)  360 ms — 2.7 MB session.json, 6000 errors,
#                                       3000 phases, 300 memory dirs
#
# Neither hook makes a network call, sleeps, or loops unboundedly; the work is
# a handful of jq reads over one session file plus a glob over memory dirs. The
# declared 15s and 10s were 40x the worst measured case, so three seconds keeps
# roughly 8x headroom over a stressed run while matching what Codex enforces.
#
# This suite pins that: the manifest may not promise a budget the host will not
# honour, and no async hook may reappear.
set -uo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"

source "$SCRIPT_DIR/../helpers/test-framework.sh"
test_suite "Codex hook-manifest compatibility (#766)"

MANIFEST="$PROJECT_ROOT/hooks/claude-hooks.json"
ROOT_AUTO_HOOKS="$PROJECT_ROOT/hooks/hooks.json"
CLAUDE_MANIFEST="$PROJECT_ROOT/.claude-plugin/plugin.json"
CODEX_MANIFEST="$PROJECT_ROOT/.codex-plugin/plugin.json"

# Codex's limits, named rather than sprinkled as bare numbers.
CODEX_SESSION_END_CAP=3

test_case "no root hooks/hooks.json exists for Codex to auto-discover"
if [[ ! -e "$ROOT_AUTO_HOOKS" ]]; then
    test_pass
else
    test_fail "hooks/hooks.json exists; Codex auto-discovers it and forces users to reapprove hooks across plugin updates"
fi

test_case "Codex plugin manifest bundles zero hooks"
if jq -e 'has("hooks") | not' "$CODEX_MANIFEST" >/dev/null 2>&1; then
    test_pass
else
    test_fail ".codex-plugin/plugin.json declares hooks; Codex plugin must ship with zero bundled hooks"
fi

test_case "Claude plugin manifest explicitly wires hooks/claude-hooks.json"
if jq -e '(.hooks == "./hooks/claude-hooks.json") or ((.hooks | type == "array") and (.hooks | index("./hooks/claude-hooks.json") != null))' "$CLAUDE_MANIFEST" >/dev/null 2>&1; then
    test_pass
else
    test_fail ".claude-plugin/plugin.json must declare \"./hooks/claude-hooks.json\" in hooks"
fi

test_case "the Claude hook manifest exists and is valid JSON"
if [[ -f "$MANIFEST" ]] && jq empty "$MANIFEST" 2>/dev/null; then
    test_pass
else
    test_fail "missing or malformed $MANIFEST"
fi

# Guards a vacuous pass: if the query below stops finding hooks because the
# manifest shape changed, every assertion after it would trivially succeed.
test_case "SessionEnd hooks are discoverable in the manifest"
session_end_count="$(jq '[.hooks.SessionEnd[]?.hooks[]?] | length' "$MANIFEST" 2>/dev/null || echo 0)"
if [[ "${session_end_count:-0}" -ge 1 ]]; then
    test_pass
else
    test_fail "found ${session_end_count} SessionEnd hooks; expected at least 1 — the manifest shape changed and the assertions below would be vacuous"
fi

test_case "no SessionEnd hook declares a timeout above Codex's ${CODEX_SESSION_END_CAP}s cap"
over="$(jq -r --argjson cap "$CODEX_SESSION_END_CAP" '
    [.hooks.SessionEnd[]?.hooks[]? | select((.timeout // 0) > $cap)
     | "\(.command | split("/") | last)=\(.timeout)s"] | join(" ")
' "$MANIFEST" 2>/dev/null)"
if [[ -z "$over" ]]; then
    test_pass
else
    test_fail "declares a budget Codex will not honour: ${over} — Codex clamps SessionEnd to ${CODEX_SESSION_END_CAP}s and warns on every fresh process"
fi

# Codex skips async hooks outright, so the behaviour is lost rather than
# degraded. Any hook needing off-thread work should background it itself, the
# way telemetry-webhook.sh does.
test_case "no hook declares async, which Codex skips rather than degrades"
async="$(jq -r '[.hooks | to_entries[] | .value[]?.hooks[]? | select(.async == true)
                 | (.command | split("/") | last)] | join(" ")' "$MANIFEST" 2>/dev/null)"
if [[ -z "$async" ]]; then
    test_pass
else
    test_fail "async hooks are skipped entirely by Codex: ${async} — background the work inside the script instead"
fi

# The cap applies to SessionEnd specifically. Other events keep their own
# budgets, so this must not silently become a global assertion.
test_case "non-SessionEnd hooks are not forced to the SessionEnd cap"
other_max="$(jq '[.hooks | to_entries[] | select(.key != "SessionEnd")
                  | .value[]?.hooks[]?.timeout // 0] | max // 0' "$MANIFEST" 2>/dev/null)"
if [[ "${other_max:-0}" -gt 0 ]]; then
    test_pass
else
    test_fail "no non-SessionEnd timeouts found — this suite would not notice if the cap were applied globally by mistake"
fi

# The measured basis for choosing 3s. If either script grows work that pushes it
# near the cap, that is a real problem and should be caught here rather than as
# truncated output in production.
test_case "both SessionEnd hooks complete well inside the cap"
sandbox="$(mktemp -d)"
trap 'rm -rf "$sandbox"' EXIT
mkdir -p "$sandbox/data"
slowest=0
slow_name=""
for hook in session-end workflow-verification; do
    script="$PROJECT_ROOT/hooks/${hook}.sh"
    [[ -f "$script" ]] || continue
    start="$(python3 -c 'import time;print(int(time.time()*1000))')"
    env HOME="$sandbox" \
        CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
        CLAUDE_PLUGIN_DATA="$sandbox/data" \
        bash "$script" </dev/null >/dev/null 2>&1
    end="$(python3 -c 'import time;print(int(time.time()*1000))')"
    elapsed=$(( end - start ))
    if [[ "$elapsed" -gt "$slowest" ]]; then
        slowest="$elapsed"
        slow_name="${hook}.sh"
    fi
done
# Half the cap: comfortably above the ~360ms stressed measurement, low enough
# that real growth trips it before Codex starts truncating.
budget_ms=$(( CODEX_SESSION_END_CAP * 1000 / 2 ))
if [[ "$slowest" -gt 0 && "$slowest" -lt "$budget_ms" ]]; then
    test_pass
elif [[ "$slowest" -eq 0 ]]; then
    test_fail "no SessionEnd hook ran, so this measured nothing"
else
    test_fail "${slow_name} took ${slowest}ms, past the ${budget_ms}ms warning line and approaching Codex's ${CODEX_SESSION_END_CAP}s cap"
fi

# Native Windows is unsupported (README; #1094). Codex runs hook commands
# through cmd.exe /C, which hands a bare .sh path to the Windows file
# association and opens an interactive Git Bash window per hook call (#1104).
# Every command hook therefore declares a commandWindows that exits cleanly
# without starting a shell. Codex uses commandWindows on Windows from 0.131;
# Claude Code accepts the key.
WINDOWS_HOOK_NOOP="cmd /d /c exit 0"
WINDOWS_GUARD_NODE='node "${CLAUDE_PLUGIN_ROOT}/runtime/hooks/guard.mjs"'

test_case "every command hook declares a native-Windows no-op or Node safety guard (#1104)"
command_hook_count="$(jq '[.hooks[][]?.hooks[]? | select(.type == "command")] | length' "$MANIFEST" 2>/dev/null || echo 0)"
missing_windows="$(jq -r --arg noop "$WINDOWS_HOOK_NOOP" --arg guard "$WINDOWS_GUARD_NODE" \
    '[.hooks[][]?.hooks[]? | select(.type == "command") | select(.commandWindows != $noop and ( (.command | contains("guard.sh")) and .commandWindows == $guard | not )) | .command] | .[]' \
    "$MANIFEST" 2>/dev/null)" || missing_windows="__JQ_ERROR__"
if [[ "${command_hook_count:-0}" -gt 0 && -z "$missing_windows" ]]; then
    test_pass
elif [[ "${command_hook_count:-0}" -eq 0 ]]; then
    test_fail "found no command hooks; the manifest shape changed and this check would be vacuous"
else
    test_fail "command hooks without a valid Windows command: $(tr '\n' ' ' <<< "$missing_windows")"
fi

test_case "no Windows hook command launches a shell script"
windows_scripts="$(jq -r '[.hooks[][]?.hooks[]? | .commandWindows // empty | select(test("\\.sh|bash|sh "; "i"))] | .[]' "$MANIFEST" 2>/dev/null)" || windows_scripts="__JQ_ERROR__"
if [[ -z "$windows_scripts" ]]; then
    test_pass
else
    test_fail "commandWindows would start a shell on native Windows: $(tr '\n' ' ' <<< "$windows_scripts")"
fi

test_summary
