---
description: "Full Double Diamond workflow - Research → Define → Develop → Deliver"
disable-model-invocation: true
---

# Embrace - Complete Double Diamond Workflow

**Your first output line MUST be:** `🐙 Octopus Embrace`

## MANDATORY COMPLIANCE — DO NOT SKIP

**When the user invokes `/octo-embrace`, you MUST execute the full multi-LLM workflow below. You are PROHIBITED from:**
- Deciding the task is "too simple" for the workflow
- Doing the task directly instead of running the phases
- Skipping phases because you judge them unnecessary
- Substituting your own approach for the structured workflow

**The user chose `/octo-embrace` deliberately.** Respect that choice.

## EXECUTION MECHANISM — NON-NEGOTIABLE

**Each phase MUST be executed through the `orchestrate.sh` entrypoint. Direct Skill calls for the workflow phases are not permitted because they can recursively reload command instructions. You are PROHIBITED from:**
- Using the Agent tool to do research yourself instead of running the discovery phase
- Using WebFetch/Read/Grep as a substitute for multi-provider research
- Implementing code directly instead of running the develop phase
- Using a single code-reviewer agent instead of running the deliver phase
- Skipping `orchestrate.sh` calls because "I can do this faster directly"

**The ENTIRE POINT of `/octo-embrace` is multi-LLM orchestration.** If you execute phases using only Claude-native tools (Agent, WebFetch, Write, Edit), you have violated the command's purpose even if you followed the phase structure.

**Self-check after completion:** You should be able to list the `orchestrate.sh` commands you ran. If you used only Claude-native tools, you executed incorrectly.

---

## Step 1: Ask Clarifying Questions

```javascript
AskUserQuestion({
  questions: [
    {
      question: "What's the scope of this project?",
      header: "Scope",
      multiSelect: false,
      options: [
        {label: "Small feature", description: "Single component or small addition"},
        {label: "Medium feature", description: "Multiple components or moderate complexity"},
        {label: "Large feature", description: "System-wide changes or new subsystem"},
        {label: "Full system", description: "Complete application or major architecture"}
      ]
    },
    {
      question: "What areas require the most attention?",
      header: "Focus Areas",
      multiSelect: true,
      options: [
        {label: "Architecture design", description: "System structure and design patterns"},
        {label: "Security", description: "Authentication, authorization, data protection"},
        {label: "Performance", description: "Speed, scalability, optimization"},
        {label: "User experience", description: "UI/UX and usability"}
      ]
    },
    {
      question: "What's your preferred level of autonomy?",
      header: "Autonomy",
      multiSelect: false,
      options: [
        {label: "Supervised (default)", description: "Review and approve after each phase"},
        {label: "Semi-autonomous", description: "Only intervene if quality gates fail"},
        {label: "Autonomous", description: "Run all 4 phases automatically"},
        {label: "Manual", description: "I'll guide each step explicitly"}
      ]
    },
    {
      question: "Should critical decisions be stress-tested with a Multi-LLM debate?",
      header: "Multi-LLM Debate Gates",
      multiSelect: false,
      options: [
        {label: "Yes — debate at Define→Develop gate", description: "Recommended for Large/Full scope"},
        {label: "Yes — debate at both gates", description: "Maximum rigor, uses external API credits"},
        {label: "No — skip debates", description: "Standard workflow without debate checkpoints"},
        {label: "Only if disagreement detected", description: "Auto-trigger when providers diverge"}
      ]
    }
  ]
})
```

After receiving answers, incorporate them into all subsequent phase invocations — use the scope to calibrate research depth, focus areas to weight provider perspectives, autonomy level to control phase transitions, and debate preference to gate handoffs.

Normalize the debate preference immediately:
- `DEBATE_GATES=define` for "Yes — debate at Define→Develop gate"
- `DEBATE_GATES=both` for "Yes — debate at both gates"
- `DEBATE_GATES=none` for "No — skip debates"
- `DEBATE_GATES=auto` for "Only if disagreement detected"

**Gate ledger invariant:** if `DEBATE_GATES=define`, a `embrace-gate-define-develop-*.md` artifact from the current run MUST exist before Phase 3 starts. If `DEBATE_GATES=both`, both `embrace-gate-define-develop-*.md` and `embrace-gate-develop-deliver-*.md` artifacts from the current run MUST exist before their next phases. Autonomy mode does not waive requested gates. If a requested gate command fails or produces no artifact, STOP and report the failed gate instead of continuing.

### Remote/Cloud Defaults

If `CLAUDE_CODE_REMOTE=true` or `OCTOPUS_REMOTE_SESSION=true`, do not block on clarifying questions. Use these defaults unless the user's prompt says otherwise:

- scope: infer from the prompt
- focus: all relevant areas
- autonomy: autonomous
- debate gates: only if provider disagreement is detected

Plan locally first, then run the approved `/octo-embrace` prompt in the hosted or remote-control session with `OCTOPUS_REMOTE_SESSION=true` set in that environment.

## Step 2: Check Provider Availability & Display Banner

**MANDATORY: Run this bash command BEFORE the banner.**

```bash
set -euo pipefail

echo "PROVIDER_CHECK_START"
printf "codex:%s\n" "$(command -v codex >/dev/null 2>&1 && echo available || echo missing)"
printf "perplexity:%s\n" "$([ -n "${PERPLEXITY_API_KEY:-}" ] && echo available || echo missing)"
printf "opencode:%s\n" "$(command -v opencode >/dev/null 2>&1 && echo available || echo missing)"
printf "copilot:%s\n" "$(command -v copilot >/dev/null 2>&1 && echo available || echo missing)"
printf "qwen:%s\n" "$(command -v qwen >/dev/null 2>&1 && echo available || echo missing)"
printf "ollama:%s\n" "$(command -v ollama >/dev/null 2>&1 && curl -sf http://localhost:11434/api/tags >/dev/null 2>&1 && echo available || echo missing)"
printf "openrouter:%s\n" "$([ -n "${OPENROUTER_API_KEY:-}" ] && echo available || echo missing)"
printf "agy:%s\n" "$(command -v agy >/dev/null 2>&1 && echo available || echo missing)"
echo "PROVIDER_CHECK_END"
```

Render the provider banner from actual provider checks. Do not hand-write or summarize this banner; run this block and display its output exactly. The output MUST include the Antigravity line even when `agy` is missing.

```bash
status_cli() { command -v "${1}" >/dev/null 2>&1 && echo "Available ✓" || echo "Not installed ✗"; }
status_env() { [[ -n "${1:-}" ]] && echo "Configured ✓" || echo "Not configured ✗"; }
codex_status="$(status_cli codex)"
agy_status="$(status_cli agy)"
opencode_status="$(status_cli opencode)"
copilot_status="$(status_cli copilot)"
qwen_status="$(status_cli qwen)"
if command -v ollama >/dev/null 2>&1 && curl -sf http://localhost:11434/api/tags >/dev/null 2>&1; then ollama_status="Available ✓"; else ollama_status="Not installed ✗"; fi
perplexity_status="$(status_env "${PERPLEXITY_API_KEY:-}")"
cat <<BANNER
🐙 **CLAUDE OCTOPUS ACTIVATED** - Full Double Diamond Workflow
🐙 Embrace: [Brief description]

Phases: 🔍 Discover → 🎯 Define → 🛠️ Develop → ✅ Deliver

Provider Availability:
🔴 Codex CLI: ${codex_status}
🧭 Antigravity CLI: ${agy_status}
🟤 OpenCode: ${opencode_status}
🟢 Copilot CLI: ${copilot_status}
🟠 Qwen CLI: ${qwen_status}
⚫ Ollama: ${ollama_status}
🔵 Claude: Available ✓
🟣 Perplexity: ${perplexity_status}
BANNER
```

The rendered banner must look like this shape, with ACTUAL statuses:

```
🐙 **CLAUDE OCTOPUS ACTIVATED** - Full Double Diamond Workflow
🐙 Embrace: [Brief description]

Phases: 🔍 Discover → 🎯 Define → 🛠️ Develop → ✅ Deliver

Provider Availability:
🔴 Codex CLI: [Available ✓ / Not installed ✗]
🧭 Antigravity CLI: [Available ✓ / Not installed ✗]
🟤 OpenCode: [Available ✓ / Not installed ✗]
🟢 Copilot CLI: [Available ✓ / Not installed ✗]
🟠 Qwen CLI: [Available ✓ / Not installed ✗]
⚫ Ollama: [Available ✓ / Not installed ✗]
🔵 Claude: Available ✓
🟣 Perplexity: [Configured ✓ / Not configured ✗]

Scope: [answer]  Focus: [answer]  Autonomy: [answer]
```

## Step 3: Execute Phases via orchestrate.sh

**CRITICAL: Each phase MUST run through `orchestrate.sh`. Do not invoke `/octo-discover`, `/octo-define`, `/octo-develop`, or `/octo-deliver` via Skill calls inside this command; direct phase dispatch prevents recursive command loading.**

**CRITICAL: Run every orchestrate.sh command from the user's project directory. Do NOT `cd` into the plugin first — dispatched providers sandbox themselves to the invoking directory, and a plugin cwd makes every provider unable to read the user's project files. If the prompt references files outside the project (e.g. /tmp), pass `-d <dir>`.**

**Result files:** orchestrate.sh writes every phase document into the current session's results directory (`~/.claude-octopus/results/<session-id>/`) and logs its path, for example `Consensus document: …` or `Debate gate completed: …`. Use those logged paths. Never select a file by globbing the shared `~/.claude-octopus/results/` root: it also holds documents from other sessions and projects, so its newest match can belong to a different run.

### Phase 1 — Discover

Run the Discover phase via orchestrate.sh:

```bash
bash "$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/orchestrate.sh" probe <user's prompt>
```

This will dispatch to Codex, Antigravity, and other available providers. Results saved to `probe-synthesis-*.md` in the session results directory.

**Supervised mode:** After Discover completes, present key findings and ask to proceed.
**Semi-autonomous/Autonomous:** Proceed automatically.

### Phase 2 — Define

Run the define phase via orchestrate.sh:

```bash
bash "$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/orchestrate.sh" grasp <user's prompt>
```

This builds consensus across providers. Results saved to `grasp-consensus-*.md` in the session results directory.

**Supervised mode:** Present consensus and ask to proceed.

### Debate Gate (if enabled)

If user selected debate gates at Define→Develop transition:
1. Read the consensus document that the Define phase logged.
2. Run the explicit Embrace gate via orchestrate.sh. Pass no context file: the gate reads the newest `grasp-consensus-*.md` from the session results directory the Define phase wrote to.

```bash
bash "$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/orchestrate.sh" embrace-gate define-develop "<user's prompt>"
```

3. Verify the gate logged `Debate gate completed:` with an `embrace-gate-define-develop-*.md` file that exists, before Phase 3. If the command fails or no artifact exists, STOP.

4. If risks surface and autonomy is supervised/manual, present via AskUserQuestion:
```javascript
AskUserQuestion({
  questions: [{
    question: "The debate gate surfaced concerns. How should we proceed?",
    header: "Debate Gate",
    multiSelect: false,
    options: [
      {label: "Proceed anyway", description: "Accept risks and continue to Develop"},
      {label: "Revise approach", description: "Adjust plan based on debate findings"},
      {label: "Run deeper debate", description: "Thorough 3-round debate before deciding"},
      {label: "Stop and review", description: "Pause for manual review"}
    ]
  }]
})
```

### Phase 3 — Develop

Run the develop phase via orchestrate.sh:

```bash
TANGLE_STATUS=0
bash "$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/orchestrate.sh" tangle "<user's prompt>" || TANGLE_STATUS=$?
if [[ "$TANGLE_STATUS" != 0 ]]; then
  printf '%s\n' 'Develop failed. Review its output before retrying.' >&2
  exit "$TANGLE_STATUS"
fi
```

This dispatches implementation with quality gates. Results saved to `tangle-validation-*.md` in the session results directory.

### Second Debate Gate (if "both gates" selected)

If `DEBATE_GATES=both`, run this before Phase 4. Pass the file that the Develop phase last logged as `Validation complete:`, so the gate reviews this run and not a newer one. If it logged no such line, STOP: Develop did not finish its validation.

```bash
bash "$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/orchestrate.sh" embrace-gate develop-deliver "<user's prompt>" "<tangle-validation file>"
```

Verify the gate logged `Debate gate completed:` with an `embrace-gate-develop-deliver-*.md` file that exists, before Phase 4. If the command fails or no artifact exists, STOP. In autonomous mode, continue only after the gate artifact exists; do not silently skip this gate.

### Phase 4 — Deliver

Continue only when Develop exited successfully and logged `Validation complete:`.
Pass the report from that line. If either condition failed, stop and report
Develop as incomplete.

```bash
OCTO_ROOT="$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")"
OCTO_ROOT=$(cd -- "$OCTO_ROOT" && pwd -P) || exit 1
DEVELOP_REPORT="<tangle-validation file>"
if [[ ! -f "$DEVELOP_REPORT" || ! -r "$DEVELOP_REPORT" || ! -s "$DEVELOP_REPORT" ]]; then
  printf '%s\n' 'Develop validation report is missing, unreadable, or empty. Retry Develop before delivering.' >&2
  exit 1
fi
RUN_MARKER=$(mktemp) || exit 1
[[ "$RUN_MARKER" == /* ]] || RUN_MARKER="$PWD/$RUN_MARKER"
RUN_STATUS=0
OCTOPUS_WORKFLOW_INVOCATION_ID="${RUN_MARKER##*/}" bash "$OCTO_ROOT/scripts/orchestrate.sh" ink "<user's prompt>" "$DEVELOP_REPORT" || RUN_STATUS=$?
if [[ "$RUN_STATUS" != 0 ]]; then
  rm -f -- "$RUN_MARKER"
  printf 'Deliver is incomplete (Ink exited %s). Earlier phase reports are available for review and retry.\n' "$RUN_STATUS" >&2
  exit "$RUN_STATUS"
fi
if ! REPORT_IDENTITY=$("$OCTO_ROOT/scripts/helpers/workflow-result.sh" ink "$RUN_MARKER" 0 --identity); then
  printf '%s\n' 'Deliver is incomplete. The invocation marker is available for retrying report verification.' >&2
  printf '\nRetry report verification and full readback in Bash:\n  %q --resume-verified-delivery %q\n' \
    "$OCTO_ROOT/scripts/helpers/workflow-result.sh" "$RUN_MARKER"
  exit 1
fi
DELIVERY_SHA256=${REPORT_IDENTITY%%$'\n'*}
DELIVERY_REPORT=${REPORT_IDENTITY#*$'\n'}
if ! "$OCTO_ROOT/scripts/helpers/workflow-result.sh" --read-verified "$DELIVERY_REPORT" "$DELIVERY_SHA256"; then
  if "$OCTO_ROOT/scripts/helpers/workflow-result.sh" --read-verified "$DELIVERY_REPORT" "$DELIVERY_SHA256" --preview; then
    printf '%s\n' 'Delivery report verified. Full readback is pending.' >&2
  else
    printf '%s\n' 'Deliver is incomplete. Restore access to the saved report and retry full readback.' >&2
  fi
  printf '\nRetry full readback in Bash:\n  %q --read-verified %q %q && rm -f -- %q\n' \
    "$OCTO_ROOT/scripts/helpers/workflow-result.sh" "$DELIVERY_REPORT" "$DELIVERY_SHA256" "$RUN_MARKER"
  exit 1
fi
rm -f -- "$RUN_MARKER"
printf 'Delivery complete: %s\n' "$DELIVERY_REPORT"
```

Continue only after a successful exit and a validated delivery report from this
invocation. If either is missing, report Deliver as incomplete and keep the
earlier phase outputs for retry. Skip the four-phase completion summary.
If Ink exited successfully but report verification failed, keep the invocation
marker. After addressing the validation error, run the printed verification
command in Bash in the same workflow session. Remove the saved marker after
successful full readback or when discarding the retry.

If full readback fails, save the printed retry command even if the preview
also fails. Restore access to the report or free temporary space, then run the
command in Bash. It verifies the saved report against the original digest and
removes the invocation marker after a successful read. Continue to review and
the completion summary only after reading the complete verified report.

### Auto Code Review (MANDATORY)

After Develop completes, launch two verification agents in background:

```
Agent(model: "sonnet", subagent_type: "octo-code-reviewer", run_in_background: true,
  description: "Code review: embrace deliver",
  prompt: "Review all code changes from this session. Check git diff. Focus on bugs, security, logic errors. Report only high-confidence issues.")

Agent(model: "sonnet", run_in_background: true,
  description: "E2E test: embrace deliver",
  prompt: "Run the project's test suite and verify no regressions. Report tests passed/failed.")
```

Include findings in final results.

## Step 4: Present Results & Next Steps

After all four phases finish successfully, read the earlier phase documents
from this run and use the verified Deliver report printed in Phase 4. Present
a concise synthesis and ask what to do next:

```javascript
AskUserQuestion({
  questions: [{
    question: "The embrace workflow has completed all 4 phases. What next?",
    header: "Next Steps",
    multiSelect: false,
    options: [
      {label: "Review phase outputs in detail", description: "Walk through each phase's findings"},
      {label: "Refine the implementation", description: "Make adjustments based on results"},
      {label: "Run another iteration", description: "Re-run specific phases with updated context"},
      {label: "Start a new task", description: "Move on to something else"},
      {label: "Export results", description: "Save a summary document"}
    ]
  }]
})
```

---

## Quick Reference

| Phase | Command | orchestrate.sh | Output |
|-------|---------|----------------|--------|
| Discover | `/octo-discover` | `probe-single` per provider | `probe-synthesis-*.md` |
| Define | `/octo-define` | `grasp` | `grasp-consensus-*.md` |
| Develop | `/octo-develop` | `tangle` | `tangle-validation-*.md` |
| Deliver | `/octo-deliver` | `ink` | `delivery-*.md` |
