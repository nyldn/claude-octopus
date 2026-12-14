---
description: "[advanced] Resume a previous agent by ID — continue an interrupted task where it left off"
disable-model-invocation: true
---

# /octo-resume — Agent Resume

**Your first output line MUST be:** `🐙 Octopus Agent Resume`

Resume a previously-running Claude agent by ID. Picks up the agent's transcript and continues where it left off.

## MANDATORY COMPLIANCE — DO NOT SKIP

**When the user explicitly invokes `/octo-resume`, you MUST call the `agent-resume` orchestrator path below.** You are PROHIBITED from pretending to resume an agent from memory or starting unrelated fresh work without telling the user.

## Repository feature recovery

For an explicit Claude agent ID, go directly to transcript continuation.
Otherwise, inspect portable feature artifacts before looking for saved state
or a transcript:

```bash
OCTO_ROOT="$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")"
PROJECT_ROOT="$(bash "$OCTO_ROOT/scripts/octo-state.sh" project_root)" || exit 1
python3 "$OCTO_ROOT/scripts/helpers/feature-contract.py" resume \
    --root "$PROJECT_ROOT" --explicit "<feature directory or spec path, empty when omitted>" || exit 1
```

An unambiguous feature recovers intent, decisions, open markers and stable completed/pending task IDs from the repository. Historical completion is context and needs fresh verification. Missing raw runtime files are expected. If several unrelated features exist, ask the user to select one; never choose by recency. Explicit Claude agent IDs retain transcript continuation.

Use a project-relative or physical absolute path to look up a feature.
Use `.project_root` and `.artifacts.spec.path` from the response to resume the
saved spec. If an explicit lookup fails or returns no readable spec, report the
failure and stop.

A feature with a spec only resumes planning. A feature with plan/tasks resumes pending implementation through the same policy, clarification, analysis and wave-validation gates. Run the returned decision batch once through the host's native question tool before the next plan/develop boundary. Keep skipped decisions open.

## Step 1: Get the Agent ID

For transcript continuation, if you don't have the agent ID:
- Check `/octo-sentinel` output for running agent IDs
- Look in `~/.claude-octopus/results/` for recent result files (filename prefix contains agent type + task ID)
- The agent ID was shown when the agent was originally spawned

## Step 2: Resume

Use the Bash tool for the selected continuation. The portable mode uses the
project root and spec path returned by feature recovery. The transcript mode
uses the explicit Claude agent ID and requires no Git lookup.

**Preflight check — Ensure plugin root is resolvable (run via Bash tool FIRST):**

```bash
set -euo pipefail

OCTO_ROOT="$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")"
if [[ ! -f "$OCTO_ROOT/scripts/orchestrate.sh" || ! -x "$OCTO_ROOT/scripts/orchestrate.sh" ]]; then
  helper="$OCTO_ROOT/scripts/helpers/ensure-plugin-root.sh"
  if [[ ! -x "$helper" ]]; then
    helper="$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/helpers/ensure-plugin-root.sh" -print -quit 2>/dev/null)"
  fi
  [[ -x "$helper" ]] && bash "$helper" >/dev/null 2>&1 || true
fi
test -f "$OCTO_ROOT/scripts/orchestrate.sh" && test -x "$OCTO_ROOT/scripts/orchestrate.sh" && echo "plugin-root:ok" || echo "plugin-root:missing"
```

If the output is `plugin-root:missing`, stop and ask the user to run `/octo-setup`.


For a feature, set `RESUME_PROJECT_ROOT` and `RESUME_SPEC_PATH` in this shell
from the recovery response. Set `RESUME_FOLLOWUP` if the user gave a follow-up
prompt.

```bash
OCTO_ROOT="$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")"
resume_args=(agent-resume "${RESUME_PROJECT_ROOT:?Resolve the project root first}/${RESUME_SPEC_PATH:?Resolve the spec path first}")
if [[ -n "${RESUME_FOLLOWUP:-}" ]]; then
    resume_args+=("$RESUME_FOLLOWUP")
fi
(cd -- "${RESUME_PROJECT_ROOT:?Resolve the project root first}" &&
    OCTOPUS_PROJECT_DIR="$RESUME_PROJECT_ROOT" "$OCTO_ROOT/scripts/orchestrate.sh" "${resume_args[@]}")
```

For transcript continuation, set `RESUME_AGENT_ID` to the supplied ID and
`RESUME_FOLLOWUP` if the user gave a follow-up prompt. Native continuation
requires `SendMessage` and cannot enforce a time limit. Use this recipe when the
user has selected `--timeout 0` and the host offers `SendMessage`. If either
requirement is missing, report why continuation stopped.

```bash
OCTO_ROOT="$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")"
resume_args=(--timeout 0 agent-resume "${RESUME_AGENT_ID:?Supply the Claude agent ID}")
if [[ -n "${RESUME_FOLLOWUP:-}" ]]; then
    resume_args+=("$RESUME_FOLLOWUP")
fi
"$OCTO_ROOT/scripts/orchestrate.sh" "${resume_args[@]}"
```

When the command emits `AGENT_TEAMS_RESUME`, read the corresponding
`agent-teams/<task-id>.json` instruction in the Octopus workspace. Use
`SendMessage` with the instruction's `agent_id` and `prompt`. Report whether
the host accepted the message or returned an error.

## Requirements

- Claude Code v2.1.34+ (`SUPPORTS_CONTINUATION=true`, `SUPPORTS_STABLE_AGENT_TEAMS=true`)
- Agent Teams enabled (required for agent transcript access)
- Agent must have been a Claude agent (not an external CLI agent — those don't support transcripts)
- CC v2.1.77+: Resume uses `SendMessage` (auto-resumes stopped agents). The `Agent(resume:)` parameter was removed in v2.1.77.

Run `/octo-doctor` to verify that the required flags are active.

## Fallback

If continuation is not supported, spawn a fresh agent with `/octo-develop` and describe what was in progress.
