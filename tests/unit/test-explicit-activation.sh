#!/usr/bin/env bash
# Explicit workflow activation and prompt routing.
set -euo pipefail

SCRIPT_DIR="$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PROJECT_ROOT="$(cd -P "$SCRIPT_DIR/../.." && pwd)"
# shellcheck source=tests/helpers/test-framework.sh
source "$SCRIPT_DIR/../helpers/test-framework.sh"

explicit_activation_cases() {
    # Regression coverage for issue #898: Octopus stays dormant until explicitly used.


    test_suite "Explicit-only Octopus activation"

    pass() { test_case "$1"; test_pass; }
    fail() { test_case "$1"; test_fail "${2:-$1}"; }

    frontmatter_value() {
        local file="$1" key="$2"
        awk -v key="$key" '
        BEGIN { in_frontmatter = 0 }
        /^---$/ { if (in_frontmatter) exit; in_frontmatter = 1; next }
        in_frontmatter && index($0, key ":") == 1 {
            sub("^" key ":[[:space:]]*", "")
            print
            exit
        }
    ' "$file"
    }

    test_case "every shipped command is manual-only"
    bad=""
    for file in "$PROJECT_ROOT"/commands/*.md; do
        [[ "$(frontmatter_value "$file" disable-model-invocation)" == "true" ]] || bad="$bad ${file##*/}"
    done
    if [[ -z "$bad" ]]; then
        test_pass
    else
        test_fail "commands missing disable-model-invocation: true:$bad"
    fi

    test_case "every source and generated skill is manual-only"
    bad=""
    while IFS= read -r file; do
        [[ "$(frontmatter_value "$file" disable-model-invocation)" == "true" ]] || bad="$bad ${file#$PROJECT_ROOT/}"
    done < <(find "$PROJECT_ROOT/.claude/skills" "$PROJECT_ROOT/skills" -name SKILL.md -type f | sort)
    if [[ -z "$bad" ]]; then
        test_pass
    else
        test_fail "skills missing disable-model-invocation: true:$bad"
    fi

    test_case "ordinary prompts are silent when router mode is unset"
    home_dir="$TEST_TMP_DIR/default-router-home"
    mkdir -p "$home_dir/.claude-octopus"
    output="$(printf '%s' '{"hook_event_name":"UserPromptSubmit","session_id":"plain","prompt":"research options for OAuth"}' \
    | env -u OCTOPUS_AUTO_ROUTER_MODE -u OCTOPUS_AUTO_INVOKE \
        HOME="$home_dir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
        "$PROJECT_ROOT/hooks/user-prompt-submit.sh")"
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "default router injected context: $output"
    fi

    test_case "explicit commands still receive alias handling when router is off"
    output="$(printf '%s' '{"hook_event_name":"UserPromptSubmit","session_id":"explicit","prompt":"/octo:configure providers"}' \
    | HOME="$home_dir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" OCTOPUS_AUTO_ROUTER_MODE=off \
        "$PROJECT_ROOT/hooks/user-prompt-submit.sh")"
    if [[ "$output" == *"Alias resolved: /octo:configure -> /octo:setup"* ]]; then
        test_pass
    else
        test_fail "explicit alias handling was lost: ${output:-<empty>}"
    fi

    test_case "router remains available as an explicit opt-in"
    output="$(printf '%s' '{"hook_event_name":"UserPromptSubmit","session_id":"opt-in","prompt":"research options for OAuth"}' \
    | HOME="$home_dir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" OCTOPUS_AUTO_ROUTER_MODE=invoke \
        "$PROJECT_ROOT/hooks/user-prompt-submit.sh")"
    if [[ "$output" == *"Opt-in auto-route: discover"* ]] \
       && [[ "$output" == *"commands/discover.md"* ]]; then
        test_pass
    else
        test_fail "opt-in router did not route: ${output:-<empty>}"
    fi

    test_case "explicit router constrains command paths to a closed allowlist"
    if python3 - "$PROJECT_ROOT/commands/auto.md" <<'PY'
import re, sys
text = open(sys.argv[1], encoding="utf-8").read()
route_section = text.split("### STEP 3:", 1)[1].split("### STEP 4:", 1)[0]
emitted = set(re.findall(r"\| `octo:([^`]+)` \|", route_section))
allow_section = text.split("closed allowlist:", 1)[1].split("The token is control data", 1)[0]
allowed = set(re.findall(r"`([^`]+)`", allow_section))
raise SystemExit(0 if emitted and emitted == allowed else 1)
PY
    then
        if grep -q 'Reject `\.\.`, `/`, `\\\\`, or non-allowlisted values' "$PROJECT_ROOT/commands/auto.md" \
            && grep -q 'confirmed medium-confidence execution' "$PROJECT_ROOT/commands/auto.md" \
            && ! grep -q 'commands/<validated-token>\.md' "$PROJECT_ROOT/commands/auto.md"; then
            test_pass
        else
            test_fail "smart router does not reject unsafe command paths"
        fi
    else
        test_fail "smart router allowlist differs from the routes it can emit"
    fi

    test_case "manual composition contract separates model and hook roots"
    if grep -q 'Manual composition contract' "$PROJECT_ROOT/docs/PLUGIN-ASSEMBLY-STANDARD.md" \
        && grep -q 'second plugin trust boundary' "$PROJECT_ROOT/docs/PLUGIN-ASSEMBLY-STANDARD.md" \
        && grep -q '`CLAUDE_PLUGIN_ROOT` for hooks and runtime scripts' "$PROJECT_ROOT/docs/PLUGIN-ASSEMBLY-STANDARD.md" \
        && ! grep -E '^[^#]*Skill\(' "$PROJECT_ROOT"/commands/*.md \
            | grep -vE '❌|Wrong|wrong|PROHIBITED|DO NOT|not resolvable|loops|INSTEAD' >/dev/null; then
        test_pass
    else
        test_fail "manual composition contract is missing or a positive Skill() caller remains"
    fi

    test_case "SessionStart router reinforcement is silent by default"
    output="$(printf '%s' '{"hook_event_name":"SessionStart","session_id":"plain"}' \
    | env -u OCTOPUS_AUTO_ROUTER_MODE -u OCTOPUS_AUTO_INVOKE \
        HOME="$home_dir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
        "$PROJECT_ROOT/hooks/auto-router-inject.sh")"
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "default SessionStart injected router context: $output"
    fi

    test_case "compound-task coaching is opt-in outside a workflow"
    compound='{"hook_event_name":"UserPromptSubmit","session_id":"plain","prompt":"fix the parser and then update the tests"}'
    output="$(printf '%s' "$compound" | HOME="$home_dir" "$PROJECT_ROOT/hooks/done-criteria.sh")"
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "default done-criteria hook engaged: $output"
    fi

    test_case "compound-task coaching remains available by explicit opt-in"
    output="$(printf '%s' "$compound" | HOME="$home_dir" OCTO_DONE_CRITERIA=on "$PROJECT_ROOT/hooks/done-criteria.sh")"
    if [[ "$output" == *"Compound task detected"* ]]; then
        test_pass
    else
        test_fail "opt-in done criteria did not engage: ${output:-<empty>}"
    fi

    test_case "compound-task coaching detects numbered lists on separate lines"
    numbered_failures=()
    for numbered_prompt in \
        'Please do these:\n1. Update the README\n2. Bump the version number' \
        'Two things for the release:\n1) README wording\n2) version number in package.json'; do
        numbered_input="{\"hook_event_name\":\"UserPromptSubmit\",\"session_id\":\"plain\",\"prompt\":\"${numbered_prompt}\"}"
        output="$(printf '%s' "$numbered_input" | HOME="$home_dir" OCTO_DONE_CRITERIA=on "$PROJECT_ROOT/hooks/done-criteria.sh")"
        [[ "$output" == *"Compound task detected"* ]] || numbered_failures+=("$numbered_prompt")
    done
    single_input='{"hook_event_name":"UserPromptSubmit","session_id":"plain","prompt":"Please look into this one:\n1. The README wording is out of date"}'
    output="$(printf '%s' "$single_input" | HOME="$home_dir" OCTO_DONE_CRITERIA=on "$PROJECT_ROOT/hooks/done-criteria.sh")"
    [[ -z "$output" ]] || numbered_failures+=("single item: $output")
    if [[ ${#numbered_failures[@]} -eq 0 ]]; then
        test_pass
    else
        test_fail "numbered list detection failed for: ${numbered_failures[*]}"
    fi

    test_case "numbered list coaching works without Python and preserves literal escapes"
    fallback_bin="$TEST_TMP_DIR/done-criteria-no-python"
    mkdir -p "$fallback_bin"
    for fallback_tool in uname cat grep sed head awk; do
        ln -s "$(command -v "$fallback_tool")" "$fallback_bin/$fallback_tool"
    done
    fallback_list='{"prompt":"Please handle \"both\" items:\n\t1. README wording\n\t2. Version number"}'
    fallback_literal='{"prompt":"Please leave this literal example alone:\\n1. README wording\\n2. Version number"}'
    fallback_detected="$(printf '%s' "$fallback_list" | PATH="$fallback_bin" OCTO_DONE_CRITERIA=on "$BASH" "$PROJECT_ROOT/hooks/done-criteria.sh")"
    fallback_quiet="$(printf '%s' "$fallback_literal" | PATH="$fallback_bin" OCTO_DONE_CRITERIA=on "$BASH" "$PROJECT_ROOT/hooks/done-criteria.sh")"
    if [[ "$fallback_detected" == *"Compound task detected"* && -z "$fallback_quiet" ]]; then
        test_pass
    else
        test_fail "Python-free hook did not distinguish a real list from literal newline escapes"
    fi

    test_case "Python-free hook handles long multiline prompts within the dispatch limit"
    if python3 - "$BASH" "$PROJECT_ROOT" "$fallback_bin" <<'PY'
import json
import os
import subprocess
import sys

bash, root, fallback_bin = sys.argv[1:]
payload = json.dumps({"prompt": "Review these items:\n1. README wording\n2. Version number\n"
                      + "line of pasted log detail\n" * 4000})
result = subprocess.run(
    [bash, root + "/hooks/done-criteria.sh"],
    input=payload, env=dict(os.environ, PATH=fallback_bin, OCTO_DONE_CRITERIA="on"),
    capture_output=True, text=True, check=True, timeout=2,
)
assert "Compound task detected" in result.stdout
PY
    then
        test_pass
    else
        test_fail "Python-free hook did not report a long numbered list within two seconds"
    fi

    test_case "global context reinforcement is silent without an active matching workflow"
    output="$(printf '%s' '{"hook_event_name":"SessionStart","session_id":"plain"}' \
    | HOME="$home_dir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" "$PROJECT_ROOT/hooks/context-reinforcement.sh")"
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "inactive session received workflow enforcement: $output"
    fi

    test_case "first-run message offers setup but never auto-invokes it"
    first_home="$TEST_TMP_DIR/first-run-home"
    mkdir -p "$first_home"
    output="$(printf '%s' '{"hook_event_name":"SessionStart","session_id":"first"}' \
    | HOME="$first_home" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" "$PROJECT_ROOT/hooks/session-start-memory.sh")"
    if [[ "$output" == *"/octo:setup"* ]] \
       && [[ "$output" != *"Invoke the octo:setup skill now"* ]] \
       && [[ "$output" != *"auto-runs"* ]]; then
        test_pass
    else
        test_fail "first-run setup was not a manual offer: ${output:-<empty>}"
    fi

    test_case "PreToolUse safety guard is consolidated into guard.sh and fast-exits on unrelated Bash and Read calls"
    if python3 - "$PROJECT_ROOT/hooks/claude-hooks.json" <<'PY'
import json, shlex, sys
d = json.load(open(sys.argv[1]))["hooks"]["PreToolUse"]
matches = [
    (group.get("matcher", ""), h)
    for group in d
    for h in group.get("hooks", [])
    if h.get("command") and shlex.split(h["command"])[0].endswith("guard.sh")
]
raise SystemExit(
    0
    if len(matches) == 1
    and matches[0][0] == ".*"
    and matches[0][1].get("onFailure") == "block"
    else 1
)
PY
    then
        test_pass
    else
        test_fail "PreToolUse safety guard is not registered once as guard.sh on .* with onFailure=block"
    fi

    test_case "provider validator and guard.sh fast-exit silently on unrelated commands"
    output="$(printf '%s' '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"pwd"}}' \
    | "$PROJECT_ROOT/hooks/provider-routing-validator.sh" 2>&1)"
    guard_output="$(printf '%s' '{"hook_event_name":"PreToolUse","tool_name":"Bash","tool_input":{"command":"pwd"}}' \
    | "$PROJECT_ROOT/hooks/guard.sh" 2>&1)"
    guard_read_output="$(printf '%s' '{"hook_event_name":"PreToolUse","tool_name":"Read","tool_input":{"file_path":"README.md"}}' \
    | "$PROJECT_ROOT/hooks/guard.sh" 2>&1)"
    if [[ -z "$output" && -z "$guard_output" && -z "$guard_read_output" ]]; then
        test_pass
    else
        test_fail "unrelated Bash/Read call triggered safety/provider output: validator='$output' guard='$guard_output' guard_read='$guard_read_output'"
    fi

    test_case "quality gate runs through consolidated post-tool-dispatch.sh and stays silent on unrelated Bash calls"
    if jq -e '
    (.hooks.PostToolUse | length == 1)
    and (.hooks.PostToolUse[0].hooks | length == 1)
    and (.hooks.PostToolUse[0].hooks[0].command == "\"${CLAUDE_PLUGIN_ROOT}/hooks/post-tool-dispatch.sh\"")
' "$PROJECT_ROOT/hooks/claude-hooks.json" >/dev/null 2>&1 \
        && [[ -z "$(printf '%s\n' '{"tool_name":"Bash","tool_input":{"command":"pwd"}}' \
        | HOME="$home_dir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$PROJECT_ROOT/hooks/post-tool-dispatch.sh" 2>/dev/null)" ]] \
        && [[ -z "$(printf '%s\n' '{"tool_name":"Bash","tool_input":{"command":"pwd"}}' \
        | HOME="$home_dir" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" bash "$PROJECT_ROOT/hooks/quality-gate.sh" 2>/dev/null)" ]]; then
        test_pass
    else
        test_fail "quality gate is not consolidated into post-tool-dispatch.sh or still runs for unrelated Bash calls"
    fi

    test_case "direct-provider guard runs through consolidated guard.sh without separate per-provider entries"
    if python3 - "$PROJECT_ROOT/hooks/claude-hooks.json" <<'PY'
import json, shlex, sys
d = json.load(open(sys.argv[1]))["hooks"]["PreToolUse"]
names = [shlex.split(h["command"])[0].rsplit("/", 1)[-1]
         for group in d for h in group.get("hooks", []) if h.get("command")]
raise SystemExit(0 if "guard.sh" in names and "codex-exec-guard.sh" not in names else 1)
PY
    then
        test_pass
    else
        test_fail "direct-provider guard is not consolidated under guard.sh"
    fi

    test_case "plugin subagents require an explicit Octopus workflow"
    bad=""
    for file in "$PROJECT_ROOT"/.claude/agents/*.md; do
        grep -q 'Delegate only when the user explicitly starts an Octopus workflow' "$file" || bad="$bad ${file##*/}"
    done
    if [[ -z "$bad" ]]; then
        test_pass
    else
        test_fail "subagents still advertise automatic delegation:$bad"
    fi

    test_case "Copilot agent adapters also require explicit selection"
    bad=""
    for file in "$PROJECT_ROOT"/.github/agents/*.agent.md; do
        grep -q 'Use only when the user explicitly selects this agent or starts an Octopus workflow' "$file" || bad="$bad ${file##*/}"
    done
    if [[ -z "$bad" ]]; then
        test_pass
    else
        test_fail "Copilot adapters still advertise automatic delegation:$bad"
    fi

    test_case "SessionStart does not install a statusline for ordinary users"
    status_home="$TEST_TMP_DIR/statusline-default-off"
    mkdir -p "$status_home/.claude"
    printf '{}\n' > "$status_home/.claude/settings.json"
    printf '{"session_id":"statusline-default-off"}\n' | \
        HOME="$status_home" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" "$PROJECT_ROOT/hooks/session-start-dispatch.sh" >/dev/null
    if [[ ! -e "$PROJECT_ROOT/hooks/statusline-auto-repair.sh" && ! -e "$status_home/.claude-octopus/statusline.sh" ]]; then
        test_pass
    else
        test_fail "SessionStart installed an unrequested Octopus statusline or orphan auto-repair hook remains"
    fi

    test_case "inactive hook defense paths stay below the latency ceiling"
    if python3 - "$PROJECT_ROOT" "$home_dir" <<'PY'
import json, os, subprocess, sys, time
root, home = sys.argv[1:]
env = os.environ.copy()
env.update(HOME=home, CLAUDE_PLUGIN_ROOT=root)
cases = [
    (root + "/hooks/user-prompt-submit.sh", {"session_id":"bench","prompt":"explain this function"}),
    (root + "/hooks/provider-routing-validator.sh", {"tool_name":"Bash","tool_input":{"command":"pwd"}}),
]
start = time.monotonic()
for path, payload in cases:
    data = json.dumps(payload).encode()
    for _ in range(25):
        result = subprocess.run([path], input=data, stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, env=env, timeout=1)
        if result.returncode or result.stdout or result.stderr:
            raise SystemExit(1)
raise SystemExit(0 if time.monotonic() - start < 5 else 1)
PY
    then
        test_pass
    else
        test_fail "50 inactive hook calls exceeded five seconds or emitted output"
    fi

    test_summary
}

auto_router_hooks_cases() {
    # Tests for Octopus auto-router hook behavior.


    test_suite "Octopus auto-router hooks"

    HOOK="$PROJECT_ROOT/hooks/user-prompt-submit.sh"
    SESSION_HOOK="$PROJECT_ROOT/hooks/auto-router-inject.sh"

    run_prompt_hook() {
        local prompt="$1"
        local mode="${2:-invoke}"
        local home_dir
        home_dir="$(mktemp -d "$TEST_TMP_DIR/home-XXXXXX")"
        mkdir -p "$home_dir/.claude-octopus"
        printf '{"hook_event_name":"UserPromptSubmit","session_id":"test-session","cwd":"/tmp","prompt":%s}\n' \
            "$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$prompt")" |
            HOME="$home_dir" \
            CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" \
            OCTOPUS_AUTO_ROUTER_MODE="$mode" \
            "$HOOK"
    }

    run_cursor_prompt_hook() {
        local prompt="$1"
        local home_dir
        home_dir="$(mktemp -d "$TEST_TMP_DIR/home-cursor-XXXXXX")"
        mkdir -p "$home_dir/.claude-octopus"
        printf '{"hook_event_name":"UserPromptSubmit","session_id":"test-session","cwd":"/tmp","prompt":%s}\n' \
            "$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1]))' "$prompt")" |
            HOME="$home_dir" \
            CURSOR_PLUGIN_ROOT="$PROJECT_ROOT" \
            OCTOPUS_AUTO_ROUTER_MODE="invoke" \
            "$HOOK"
    }

    pass() { test_case "$1"; test_pass; }
    fail() { test_case "$1"; test_fail "${2:-$1}"; }

    test_case "routes decision prompts to debate"
    output="$(run_prompt_hook "should we use Redis or Memcached for session state?")"
    if [[ "$output" == *'Opt-in auto-route: debate'* ]] && [[ "$output" == *'/commands/debate.md'* ]]; then
        test_pass
    else
        test_fail "expected opt-in debate command route, got: ${output:-<empty>}"
    fi

    test_case "routes research prompts to discover command"
    output="$(run_prompt_hook "research options for OAuth authentication patterns")"
    if [[ "$output" == *'Opt-in auto-route: discover'* ]] && [[ "$output" == *'/commands/discover.md'* ]] && [[ "$output" != *'/commands/research.md'* ]]; then
        test_pass
    else
        test_fail "expected discover command and no research command, got: ${output:-<empty>}"
    fi

    test_case "resolves setup aliases before session title"
    output="$(run_prompt_hook "/octo:configure providers")"
    if [[ "$output" == *'Alias resolved: /octo:configure -> /octo:setup'* ]] && [[ "$output" == *'/commands/setup.md'* ]]; then
        test_pass
    else
        test_fail "expected configure alias to setup, got: ${output:-<empty>}"
    fi

    test_case "resolves /octo:cost to canonical /octo:usage rather than deprecated costs"
    output="$(run_prompt_hook "/octo:cost --format json" "off")"
    if [[ "$output" == *'Alias resolved: /octo:cost -> /octo:usage'* ]] && [[ "$output" == *'/commands/usage.md'* ]] && [[ "$output" != *'/commands/costs.md'* ]] && [[ "$output" == *'with arguments \"--format json\"'* ]]; then
        test_pass
    else
        test_fail "expected cost alias to resolve to usage with forwarded arguments, got: ${output:-<empty>}"
    fi

    test_case "treats /octo:usage directly as a registered command"
    output="$(run_prompt_hook "/octo:usage" "off")"
    if [[ "$output" == *'"sessionTitle":"Octopus: /octo:usage"'* ]] && [[ "$output" != *'Alias resolved'* ]] && [[ "$output" != *'Deprecation notice'* ]]; then
        test_pass
    else
        test_fail "expected /octo:usage to resolve directly as a known command, got: ${output:-<empty>}"
    fi

    test_case "resolves update aliases to registered skill-doctor skill"
    upd_ok=true
    for upd_alias in update update-clis sys-update; do
        output="$(run_prompt_hook "/octo:${upd_alias} providers" "off")"
        if [[ "$output" != *"Alias resolved: /octo:${upd_alias} -> /octo:skill-doctor"* ]] || [[ "$output" != *'/skills/skill-doctor/SKILL.md'* ]]; then
            upd_ok=false
            test_fail "expected ${upd_alias} alias to resolve to skill-doctor, got: ${output:-<empty>}"
            break
        fi
    done
    if [[ "$upd_ok" == "true" ]]; then
        test_pass
    fi

    test_case "deprecated commands emit title and deprecation notice while continuing execution"
    dep_root="$(mktemp -d "$TEST_TMP_DIR/dep-fixture-XXXXXX")"
    dep_home="$(mktemp -d "$TEST_TMP_DIR/home-dep-XXXXXX")"
    mkdir -p "$dep_root/commands" "$dep_root/config" "$dep_root/hooks" "$dep_home/.claude-octopus"
    ln -s "$PROJECT_ROOT/hooks/user-prompt-submit.sh" "$dep_root/hooks/user-prompt-submit.sh"
    printf -- '---\ndescription: "Legacy budget"\n---\n' > "$dep_root/commands/budget-mode.md"
    printf -- '---\ndescription: "Legacy ladder"\n---\n' > "$dep_root/commands/ladder.md"
    printf -- '---\ndescription: "Legacy dev"\n---\n' > "$dep_root/commands/dev.md"
    printf -- '---\ndescription: "Legacy costs"\n---\n' > "$dep_root/commands/costs.md"
    printf -- '---\ndescription: "Model config"\n---\n' > "$dep_root/commands/model-config.md"
    printf -- '---\ndescription: "Refine"\n---\n' > "$dep_root/commands/refine.md"
    printf -- '---\ndescription: "KM"\n---\n' > "$dep_root/commands/km.md"
    printf -- '---\ndescription: "Usage"\n---\n' > "$dep_root/commands/usage.md"
    cat > "$dep_root/config/command-compatibility.json" <<'JSON'
{
  "schema_version": 2,
  "minimum_removal_version": "12.2.0",
  "entries": [
    {"command": "budget-mode", "destination": "model-config", "replacement": "/octo:model-config cost-mode budget", "arguments": {"cost_mode": "budget"}, "removal_version": "12.2.0"},
    {"command": "ladder", "destination": "refine", "replacement": "/octo:refine", "arguments": {}, "removal_version": "12.2.0"},
    {"command": "dev", "destination": "km", "replacement": "/octo:km off", "arguments": {"mode": "off"}, "removal_version": "12.2.0"},
    {"command": "costs", "destination": "usage", "replacement": "/octo:usage --view costs", "arguments": {"view": "costs"}, "removal_version": "12.2.0"}
  ],
  "aliases": {}
}
JSON
    first_dep="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dep-sess","cwd":"/tmp","prompt":"/octo:budget-mode"}' \
        | HOME="$dep_home" CLAUDE_PLUGIN_ROOT="$dep_root" OCTOPUS_AUTO_ROUTER_MODE=off "$HOOK")"
    second_dep="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dep-sess","cwd":"/tmp","prompt":"/octo:ladder plan.md"}' \
        | HOME="$dep_home" CLAUDE_PLUGIN_ROOT="$dep_root" OCTOPUS_AUTO_ROUTER_MODE=off "$HOOK")"
    notitle_dep="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dep-sess-notitle","cwd":"/tmp","prompt":"/octo:dev"}' \
        | HOME="$dep_home" CLAUDE_PLUGIN_ROOT="$dep_root" OCTOPUS_AUTO_ROUTER_MODE=off OCTOPUS_AUTO_TITLE=false "$HOOK")"
    mixed_dep="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dep-sess-mixed","cwd":"/tmp","prompt":"/octo:BUDGET-MODE"}' \
        | HOME="$dep_home" CLAUDE_PLUGIN_ROOT="$dep_root" OCTOPUS_AUTO_ROUTER_MODE=off "$HOOK")"
    dispatch_dep="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dep-sess-2","cwd":"/tmp","prompt":"/octo:costs"}' \
        | HOME="$dep_home" CLAUDE_PLUGIN_ROOT="$dep_root" OCTOPUS_AUTO_ROUTER_MODE=off "$PROJECT_ROOT/hooks/user-prompt-dispatch.sh")"
    if jq -e '
        .hookSpecificOutput.sessionTitle == "Octopus: /octo:budget-mode"
        and (.hookSpecificOutput.additionalContext | contains("/octo:budget-mode is deprecated in favor of /octo:model-config cost-mode budget"))
        and (.hookSpecificOutput.additionalContext | contains("v12.2.0"))
    ' <<<"$first_dep" >/dev/null 2>&1 \
        && jq -e '
        (.hookSpecificOutput.sessionTitle == null)
        and (.hookSpecificOutput.additionalContext | contains("/octo:ladder is deprecated in favor of /octo:refine ("))
    ' <<<"$second_dep" >/dev/null 2>&1 \
        && jq -e '
        (.hookSpecificOutput.sessionTitle == null)
        and (.hookSpecificOutput.additionalContext | contains("/octo:dev is deprecated in favor of /octo:km off ("))
    ' <<<"$notitle_dep" >/dev/null 2>&1 \
        && jq -e '
        (.hookSpecificOutput.additionalContext | contains("Command canonicalized: /octo:BUDGET-MODE -> /octo:budget-mode"))
        and (.hookSpecificOutput.additionalContext | contains("/octo:budget-mode is deprecated in favor of /octo:model-config cost-mode budget"))
    ' <<<"$mixed_dep" >/dev/null 2>&1 \
        && jq -e '
        .hookSpecificOutput.sessionTitle == "Octopus: /octo:costs"
        and (.hookSpecificOutput.additionalContext | contains("/octo:costs is deprecated in favor of /octo:usage --view costs ("))
    ' <<<"$dispatch_dep" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "unexpected deprecated output: first=${first_dep:-<empty>} second=${second_dep:-<empty>} notitle=${notitle_dep:-<empty>} mixed=${mixed_dep:-<empty>} dispatch=${dispatch_dep:-<empty>}"
    fi

    test_case "alias and deprecation lookups are data-driven under python3 and jq fallback and fail closed"
    custom_root="$(mktemp -d "$TEST_TMP_DIR/custom-compat-XXXXXX")"
    mkdir -p "$custom_root/commands" "$custom_root/skills/custom-skill" "$custom_root/config" "$custom_root/home/.claude-octopus"
    printf -- '---\ndescription: "Custom target"\n---\n' > "$custom_root/commands/custom-target.md"
    printf -- '---\ndescription: "Custom old"\n---\n' > "$custom_root/commands/custom-old.md"
    printf -- '---\nname: custom-skill\ndescription: "Custom skill"\n---\n' > "$custom_root/skills/custom-skill/SKILL.md"
    cat > "$custom_root/config/command-compatibility.json" <<'JSON'
{
  "schema_version": 2,
  "minimum_removal_version": "11.36.0",
  "entries": [
    {"command": "custom-old", "destination": "custom-target", "arguments": {}, "removal_version": 123},
    {"command": "custom-old", "destination": "custom-target", "arguments": {"mode": "off"}, "removal_version": "11.36.0"}
  ],
  "aliases": {
    "my-cmd-alias": {"target": "custom-target", "kind": "command"},
    "my-skill-alias": {"target": "custom-skill", "kind": "skill"},
    "null-kind-alias": {"target": "custom-target", "kind": null}
  }
}
JSON
    py_cmd="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dd-1","cwd":"/tmp","prompt":"/octo:my-cmd-alias arg1"}' \
        | HOME="$custom_root/home" CLAUDE_PLUGIN_ROOT="$custom_root" OCTOPUS_AUTO_ROUTER_MODE=off "$HOOK")"
    py_skill="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dd-2","cwd":"/tmp","prompt":"/octo:my-skill-alias arg2"}' \
        | HOME="$custom_root/home" CLAUDE_PLUGIN_ROOT="$custom_root" OCTOPUS_AUTO_ROUTER_MODE=off "$HOOK")"
    py_null_kind="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dd-nk1","cwd":"/tmp","prompt":"/octo:null-kind-alias"}' \
        | HOME="$custom_root/home" CLAUDE_PLUGIN_ROOT="$custom_root" OCTOPUS_AUTO_ROUTER_MODE=off "$HOOK")"
    py_dep="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dd-dep1","cwd":"/tmp","prompt":"/octo:custom-old"}' \
        | HOME="$custom_root/home" CLAUDE_PLUGIN_ROOT="$custom_root" OCTOPUS_AUTO_ROUTER_MODE=off OCTOPUS_AUTO_TITLE=false "$HOOK")"
    # Build a PATH without python3 to force jq fallback.
    no_py_bin="$(mktemp -d "$TEST_TMP_DIR/no-py-bin-XXXXXX")"
    for tool in bash jq tr sed grep awk cat uname date mkdir touch cut head dirname; do
        tool_path="$(command -v "$tool" 2>/dev/null || true)"
        [[ -n "$tool_path" ]] && ln -sf "$tool_path" "$no_py_bin/$tool"
    done
    jq_cmd="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dd-3","cwd":"/tmp","prompt":"/octo:my-cmd-alias arg1"}' \
        | PATH="$no_py_bin" HOME="$custom_root/home" CLAUDE_PLUGIN_ROOT="$custom_root" OCTOPUS_AUTO_ROUTER_MODE=off "$HOOK")"
    jq_skill="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dd-4","cwd":"/tmp","prompt":"/octo:my-skill-alias arg2"}' \
        | PATH="$no_py_bin" HOME="$custom_root/home" CLAUDE_PLUGIN_ROOT="$custom_root" OCTOPUS_AUTO_ROUTER_MODE=off "$HOOK")"
    jq_null_kind="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dd-nk2","cwd":"/tmp","prompt":"/octo:null-kind-alias"}' \
        | PATH="$no_py_bin" HOME="$custom_root/home" CLAUDE_PLUGIN_ROOT="$custom_root" OCTOPUS_AUTO_ROUTER_MODE=off "$HOOK")"
    jq_dep="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dd-dep2","cwd":"/tmp","prompt":"/octo:custom-old"}' \
        | PATH="$no_py_bin" HOME="$custom_root/home" CLAUDE_PLUGIN_ROOT="$custom_root" OCTOPUS_AUTO_ROUTER_MODE=off OCTOPUS_AUTO_TITLE=false "$HOOK")"
    # Malformed compatibility table must fail closed cleanly on both alias and deprecation paths.
    printf '{not valid json\n' > "$custom_root/config/command-compatibility.json"
    bad_json="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dd-5","cwd":"/tmp","prompt":"/octo:my-cmd-alias arg1"}' \
        | HOME="$custom_root/home" CLAUDE_PLUGIN_ROOT="$custom_root" OCTOPUS_AUTO_ROUTER_MODE=off "$HOOK")"
    bad_dep="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"dd-6","cwd":"/tmp","prompt":"/octo:custom-old"}' \
        | HOME="$custom_root/home" CLAUDE_PLUGIN_ROOT="$custom_root" OCTOPUS_AUTO_ROUTER_MODE=off OCTOPUS_AUTO_TITLE=false "$HOOK")"
    if [[ "$py_cmd" == *'Alias resolved: /octo:my-cmd-alias -> /octo:custom-target'* ]] \
        && [[ "$py_skill" == *'Alias resolved: /octo:my-skill-alias -> /octo:custom-skill'* ]] \
        && [[ "$py_skill" == *'/skills/custom-skill/SKILL.md'* ]] \
        && [[ "$py_null_kind" == *'Unknown command /octo:null-kind-alias'* ]] \
        && [[ "$py_dep" == *'/octo:custom-old is deprecated in favor of /octo:custom-target off (scheduled for removal in v11.36.0)'* ]] \
        && [[ "$jq_cmd" == *'Alias resolved: /octo:my-cmd-alias -> /octo:custom-target'* ]] \
        && [[ "$jq_skill" == *'Alias resolved: /octo:my-skill-alias -> /octo:custom-skill'* ]] \
        && [[ "$jq_null_kind" == *'Unknown command /octo:null-kind-alias'* ]] \
        && [[ "$jq_dep" == *'/octo:custom-old is deprecated in favor of /octo:custom-target off (scheduled for removal in v11.36.0)'* ]] \
        && [[ "$bad_json" == *'Unknown command /octo:my-cmd-alias'* ]] \
        && [[ -z "$bad_dep" ]]; then
        test_pass
    else
        test_fail "data-driven lookup failed: py_cmd=${py_cmd:-<empty>} py_nk=${py_null_kind:-<empty>} py_dep=${py_dep:-<empty>} jq_nk=${jq_null_kind:-<empty>} jq_dep=${jq_dep:-<empty>} bad_json=${bad_json:-<empty>} bad_dep=${bad_dep:-<empty>}"
    fi

    test_case "non-deprecated explicit commands skip extra python3 spawn for deprecation lookup"
    spawn_dir="$(mktemp -d "$TEST_TMP_DIR/spawn-check-XXXXXX")"
    mkdir -p "$spawn_dir/bin" "$spawn_dir/home/.claude-octopus"
    real_py="$(command -v python3)"
    cat > "$spawn_dir/bin/python3" <<PYWRAP
#!/usr/bin/env bash
printf 'py\n' >> "$spawn_dir/py.count"
exec "$real_py" "\$@"
PYWRAP
    chmod +x "$spawn_dir/bin/python3"
    printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"sp-1","cwd":"/tmp","prompt":"/octo:auto test"}' \
        | PATH="$spawn_dir/bin:$PATH" HOME="$spawn_dir/home" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" OCTOPUS_AUTO_ROUTER_MODE=off "$HOOK" >/dev/null
    py_calls="$(wc -l < "$spawn_dir/py.count" 2>/dev/null | tr -d ' ')"
    if [[ "$py_calls" -eq 1 ]]; then
        test_pass
    else
        test_fail "expected exactly 1 python3 call (prompt JSON parse) for non-deprecated /octo:auto, got ${py_calls:-0}"
    fi

    test_case "deprecation pre-filter fails open on wide whitespace gaps between command key and value"
    ws_root="$(mktemp -d "$TEST_TMP_DIR/wide-ws-compat-XXXXXX")"
    mkdir -p "$ws_root/commands" "$ws_root/config" "$ws_root/home/.claude-octopus"
    printf -- '---\ndescription: "Target"\n---\n' > "$ws_root/commands/custom-target.md"
    printf -- '---\ndescription: "Old"\n---\n' > "$ws_root/commands/custom-old.md"
    ws_pad="$(printf '%140s' '')"
    printf '{"schema_version":2,"minimum_removal_version":"11.36.0","entries":[{"command"%s:%s"custom-old","destination":"custom-target","arguments":{},"removal_version":"11.36.0"}],"aliases":{}}\n' "$ws_pad" "$ws_pad" \
        > "$ws_root/config/command-compatibility.json"
    ws_out="$(printf '%s\n' '{"hook_event_name":"UserPromptSubmit","session_id":"ws-1","cwd":"/tmp","prompt":"/octo:custom-old"}' \
        | HOME="$ws_root/home" CLAUDE_PLUGIN_ROOT="$ws_root" OCTOPUS_AUTO_ROUTER_MODE=off "$HOOK")"
    if jq -e '.hookSpecificOutput.additionalContext | contains("/octo:custom-old is deprecated in favor of /octo:custom-target (")' <<<"$ws_out" >/dev/null 2>&1; then
        test_pass
    else
        test_fail "expected deprecation notice across wide whitespace gap, got: ${ws_out:-<empty>}"
    fi

    test_case "suggests fuzzy matches for mistyped explicit commands"
    output="$(run_prompt_hook "/octo:reseach agent routing")"
    if [[ "$output" == *'Unknown command /octo:reseach'* ]] && [[ "$output" == *'/octo:research'* ]]; then
        test_pass
    else
        test_fail "expected research fuzzy suggestion, got: ${output:-<empty>}"
    fi

    test_case "recognises explicit skill invocations as known commands"
    output="$(run_prompt_hook "/octo:flow-parallel migrate the logging calls")"
    if [[ "$output" != *'Unknown command'* ]] && [[ "$output" == *'Octopus: /octo:flow-parallel'* ]]; then
        test_pass
    else
        test_fail "expected flow-parallel skill to be treated as known, got: ${output:-<empty>}"
    fi

    test_case "reads the command name from the first line of a multi-line prompt"
    output="$(run_prompt_hook $'/octo:flow-parallel\nmigrate the logging calls')"
    if [[ "$output" != *'Unknown command'* ]] && [[ "$output" == *'"sessionTitle":"Octopus: /octo:flow-parallel"'* ]]; then
        test_pass
    else
        test_fail "expected multi-line flow-parallel invocation to be treated as known, got: ${output:-<empty>}"
    fi

    test_case "recognises skills nested in a skill pack"
    output="$(run_prompt_hook "/octo:debate-kickoff Redis or Memcached")"
    if [[ "$output" != *'Unknown command'* ]] && [[ "$output" == *'Octopus: /octo:debate-kickoff'* ]]; then
        test_pass
    else
        test_fail "expected nested debate-kickoff skill to be treated as known, got: ${output:-<empty>}"
    fi

    test_case "still rejects unknown names that resemble skills"
    output="$(run_prompt_hook "/octo:flow-nonexistent do things")"
    if [[ "$output" == *'Unknown command /octo:flow-nonexistent'* ]]; then
        test_pass
    else
        test_fail "expected flow-nonexistent to be reported unknown, got: ${output:-<empty>}"
    fi

    test_case "rejects unknown names with no close match instead of titling the session"
    output="$(run_prompt_hook "/octo:zzqqxx do things")"
    if [[ "$output" == *'Unknown command /octo:zzqqxx'* ]] && [[ "$output" != *'sessionTitle'* ]]; then
        test_pass
    else
        test_fail "expected zzqqxx to be reported unknown, got: ${output:-<empty>}"
    fi

    test_case "does not treat a skill pack directory as a command"
    output="$(run_prompt_hook "/octo:octopus-starter-pack")"
    if [[ "$output" == *'Unknown command /octo:octopus-starter-pack'* ]]; then
        test_pass
    else
        test_fail "expected skill pack directory to be reported unknown, got: ${output:-<empty>}"
    fi

    test_case "suggests skills for mistyped skill invocations"
    output="$(run_prompt_hook "/octo:flow-paralel migrate the logging calls")"
    if [[ "$output" == *'Unknown command /octo:flow-paralel'* ]] && [[ "$output" == *'/octo:flow-parallel'* ]]; then
        test_pass
    else
        test_fail "expected flow-parallel fuzzy suggestion, got: ${output:-<empty>}"
    fi

    test_case "promotes named option prompts to debate"
    output="$(run_prompt_hook "Redis or Memcached for session state?")"
    if [[ "$output" == *'Opt-in auto-route: debate'* ]] && [[ "$output" == *'/commands/debate.md'* ]]; then
        test_pass
    else
        test_fail "expected proper-noun option prompt to route to debate, got: ${output:-<empty>}"
    fi

    test_case "suggest mode does not inject a command route"
    output="$(run_prompt_hook "review this PR for regressions" "suggest")"
    if [[ "$output" == *"Detected intent: review"* ]] && [[ "$output" != *"Opt-in auto-route"* ]]; then
        test_pass
    else
        test_fail "expected suggest-only context, got: ${output:-<empty>}"
    fi

    test_case "opt-in routing wording is advisory, never mandatory"
    output="$(run_prompt_hook "should we use Redis or Memcached for session state?")"
    if [[ "$output" == *"Opt-in auto-route: debate"* ]] && [[ "$output" != *"MANDATORY"* ]]; then
        test_pass
    else
        test_fail "expected advisory auto-route without MANDATORY, got: ${output:-<empty>}"
    fi

    test_case "system notification prompts are never routed"
    output="$(run_prompt_hook "[SYSTEM NOTIFICATION - NOT USER INPUT] should we use Redis or Memcached?")"
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "expected no routing for system notification, got: $output"
    fi

    test_case "task-notification prompts are never routed"
    output="$(run_prompt_hook "<task-notification>research OAuth options for the deploy task</task-notification>")"
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "expected no routing for task-notification, got: $output"
    fi

    test_case "system-reminder prompts are never routed"
    output="$(run_prompt_hook "<system-reminder>review this PR for regressions</system-reminder>")"
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "expected no routing for system-reminder, got: $output"
    fi

    test_case "off mode leaves prompt untouched"
    output="$(run_prompt_hook "review this PR for regressions" "off")"
    if [[ -z "$output" ]]; then
        test_pass
    else
        test_fail "expected empty output when off, got: $output"
    fi

    test_case "Claude hook output uses hookSpecificOutput even when CURSOR_PLUGIN_ROOT is set"
    output="$(run_cursor_prompt_hook "review this PR for regressions")"
    if [[ "$output" == *'"hookSpecificOutput"'* ]] && [[ "$output" == *'"additionalContext"'* ]] && [[ "$output" != *'"additional_context"'* ]]; then
        test_pass
    else
        test_fail "expected Claude hookSpecificOutput.additionalContext, got: ${output:-<empty>}"
    fi

    test_case "SessionStart auto-router is silent by default"
    if [[ -x "$SESSION_HOOK" ]]; then
        output="$(HOME="$TEST_TMP_DIR/home-session" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" "$SESSION_HOOK" <<< '{"hook_event_name":"SessionStart"}')"
        if [[ -z "$output" ]]; then
            test_pass
        else
            test_fail "expected no default routing contract, got: ${output:-<empty>}"
        fi
    else
        test_fail "missing executable hook: $SESSION_HOOK"
    fi

    test_case "SessionStart auto-router emits a contract after explicit opt-in"
    output="$(HOME="$TEST_TMP_DIR/home-session-opt-in" CLAUDE_PLUGIN_ROOT="$PROJECT_ROOT" OCTOPUS_AUTO_ROUTER_MODE=invoke "$SESSION_HOOK" <<< '{"hook_event_name":"SessionStart"}')"
    if [[ "$output" == *"OCTOPUS-AUTO-ROUTER"* ]] && [[ "$output" == *"commands/debate.md"* ]]; then
        test_pass
    else
        test_fail "expected opt-in routing contract output, got: ${output:-<empty>}"
    fi

    test_summary
}

prompt_submit_v2_cases() {
    # Tests for v9.6.0 enhanced UserPromptSubmit hook


    test_suite "v9.6.0 enhanced UserPromptSubmit hook"

    HOOK="$PROJECT_ROOT/hooks/user-prompt-submit.sh"

    pass() { test_case "$1"; test_pass; }
    fail() { test_case "$1"; test_fail "${2:-$1}"; }

    # ── Confidence levels ───────────────────────────────────────────────

    if grep -q 'CONFIDENCE' "$HOOK" 2>/dev/null; then
        pass "Has CONFIDENCE variable"
    else
        fail "Has CONFIDENCE variable" "missing CONFIDENCE"
    fi

    if grep -q '"HIGH"' "$HOOK" 2>/dev/null; then
        pass "Has HIGH confidence level"
    else
        fail "Has HIGH confidence level" "missing HIGH"
    fi

    if grep -q '"LOW"' "$HOOK" 2>/dev/null; then
        pass "Has LOW confidence level"
    else
        fail "Has LOW confidence level" "missing LOW"
    fi

    # ── Multi-keyword detection for HIGH confidence ─────────────────────

    if grep -q 'KEYWORD_HITS' "$HOOK" 2>/dev/null; then
        pass "Tracks keyword hit count"
    else
        fail "Tracks keyword hit count" "missing KEYWORD_HITS"
    fi

    if grep -qE 'KEYWORD_HITS.*2|HITS -ge 2' "$HOOK" 2>/dev/null; then
        pass "HIGH confidence requires 2+ keyword hits"
    else
        fail "HIGH confidence requires 2+ keyword hits" "missing threshold"
    fi

    # ── Persona context injection on HIGH confidence ─────────────────────

    if grep -q 'PERSONA_HINT\|persona' "$HOOK" 2>/dev/null; then
        pass "Has persona context injection"
    else
        fail "Has persona context injection" "missing PERSONA_HINT"
    fi

    if grep -q 'Security auditor\|security-audit.*persona' "$HOOK" 2>/dev/null; then
        pass "Maps security-audit to security auditor persona"
    else
        fail "Maps security-audit to security auditor persona" "missing mapping"
    fi

    if grep -q 'Code reviewer\|code-review.*persona' "$HOOK" 2>/dev/null; then
        pass "Maps code-review to code reviewer persona"
    else
        fail "Maps code-review to code reviewer persona" "missing mapping"
    fi

    # ── Provider pre-warming ────────────────────────────────────────────

    if grep -q 'primed_providers' "$HOOK" 2>/dev/null; then
        pass "Writes primed_providers to session"
    else
        fail "Writes primed_providers to session" "missing provider priming"
    fi

    if grep -q 'OPENAI_API_KEY\|codex' "$HOOK" 2>/dev/null; then
        pass "Checks for Codex/OpenAI provider"
    else
        fail "Checks for Codex/OpenAI provider" "missing codex check"
    fi

    if grep -q 'AGY_AUTH_TOKEN\|command -v agy\|agy' "$HOOK" 2>/dev/null; then
        pass "Checks for Antigravity provider"
    else
        fail "Checks for Antigravity provider" "missing agy check"
    fi

    # ── Octopus branding ────────────────────────────────────────────────

    if grep -q '🐙' "$HOOK" 2>/dev/null; then
        pass "Uses 🐙 branding in output"
    else
        fail "Uses 🐙 branding in output" "missing octopus emoji"
    fi
    test_summary
}

run_isolated_test_groups --supervised \
    explicit_activation_cases \
    auto_router_hooks_cases \
    prompt_submit_v2_cases
