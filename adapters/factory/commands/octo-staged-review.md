---
description: "[advanced] Two-stage review: spec compliance then code quality"
disable-model-invocation: true
---

# Staged Review — Two-Stage Pipeline

## 🤖 INSTRUCTIONS FOR CLAUDE

### MANDATORY COMPLIANCE — DO NOT SKIP

**When the user explicitly invokes `/octo-staged-review`, you MUST execute the structured workflow below.** You are PROHIBITED from doing the task directly, skipping the review phases, or deciding the task is "too simple" for this workflow. The user chose this command deliberately — respect that choice.

### EXECUTION MECHANISM — NON-NEGOTIABLE

**You MUST dispatch work to external providers (Codex, Antigravity, etc.) for this command. You are PROHIBITED from:**
- ❌ Executing the entire task using only Claude-native tools
- ❌ Using a single Agent subagent instead of multi-provider dispatch
- ❌ Skipping provider dispatch because "I can handle this alone"

**Multi-LLM orchestration is the purpose of this command.** Single-model execution defeats its purpose.

---

🐙 **CLAUDE OCTOPUS ACTIVATED** — Two-Stage Review Pipeline

---

When the user invokes this command (e.g., `/octo-staged-review` or `/octo-staged-review src/auth/`):

## Step 0: Detect non-interactive invocation (skip interactive prompts)

Check whether this run should execute non-interactively or with an explicit scope:
- **Non-interactive mode** is active when `--non-interactive` (or `--yes`) is passed, **or** when `.todo/claude-octopus/` exists in the workspace (unless an explicit `--interactive` argument overrides it).
- **Explicit scope or path arguments** (`--staged`, `--working-tree`, `--commit`, or a specific `<path>` such as `src/auth/`) always take precedence over default scope selection.

When non-interactive mode is active or an explicit scope flag/path argument is passed:

- **Validate and pass the selected scope to the delegated skill** via `OCTOPUS_STAGED_REVIEW_SCOPE` (`staged`, `working-tree`, or `commit`) and, when a path argument is given, `OCTOPUS_STAGED_REVIEW_PATH=<path>`:
  - `--staged` → `OCTOPUS_STAGED_REVIEW_SCOPE=staged`
  - `--working-tree` (or non-interactive mode with no explicit scope flag, including when `.todo/claude-octopus/` exists and no arguments were passed) → `OCTOPUS_STAGED_REVIEW_SCOPE=working-tree`
  - `--commit` → `OCTOPUS_STAGED_REVIEW_SCOPE=commit`
  - `<path>` (e.g., `src/auth/`) → `OCTOPUS_STAGED_REVIEW_SCOPE=working-tree` (unless `--staged` or `--commit` was also passed) and `OCTOPUS_STAGED_REVIEW_PATH=<path>`
  - Any unrecognized scope flag (e.g., `--branch`, `--pr`, `--range`) → **reject explicitly before dispatch** with a clear error listing the supported scopes (`--staged`, `--working-tree`, `--commit`, or a `<path>`).
- **Skip the Step 1 "Review Scope" prompt** once the scope is resolved from flags, path arguments, or non-interactive pipeline detection.
- **When non-interactive mode is active (`--non-interactive` / `--yes`, or `.todo/claude-octopus/` workspace without `--interactive`), set `OCTOPUS_NON_INTERACTIVE=true` for the delegated skill, and do NOT call `AskUserQuestion` at the Stage 1 gate or post-completion next-steps prompt:**
  - At the **Stage 1 gate**: if any success criterion is `[FAIL]` or any boundary is `[VIOLATED]`, **do NOT ask "fix now or proceed anyway?" and do NOT auto-override to Stage 2**. Stop before Stage 2, report the failed criteria and/or violated boundaries, and return the combined report with verdict **INCOMPLETE**.
  - After completion: skip the "Post-Completion — Interactive Next Steps" prompt and return the combined report directly so callers can continue cleanly.

Otherwise (interactive invocation with no explicit scope flag or path argument — either without `.todo/claude-octopus/`, or with `--interactive` overriding non-interactive detection), run the Step 1 "Review Scope" prompt below as normal and export the chosen `OCTOPUS_STAGED_REVIEW_SCOPE` (and `OCTOPUS_STAGED_REVIEW_PATH` if applicable) before Step 2. When `--interactive` is combined with an explicit scope flag or path argument (for example, `--interactive --staged`), `--interactive` only overrides non-interactive detection (re-enabling interactive Stage 1 gate and post-completion prompts) while preserving the explicit scope and skipping the Step 1 scope prompt.

## Step 1: Determine Review Scope

**(Non-interactive or explicit argument: skip this prompt.)** Interactive only:

```javascript
AskUserQuestion({
  questions: [
    {
      question: "What should be reviewed?",
      header: "Review Scope",
      multiSelect: false,
      options: [
        {label: "Staged changes", description: "git diff --cached — what you're about to commit"},
        {label: "Recent commit", description: "Changes in the last commit (HEAD~1..HEAD)"},
        {label: "Working tree", description: "All uncommitted changes"},
        {label: "Specific path", description: "A file or directory (provide path as argument)"}
      ]
    }
  ]
})
```

If invoked with arguments (e.g., `/octo-staged-review src/auth/`), use that path directly and skip the question.

## Step 2: Execute Staged Review

Read and follow the full skill instructions from:
`${DROID_PLUGIN_ROOT:-$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/adapters/factory}/skills/skill-staged-review/SKILL.md`

Pass the resolved `OCTOPUS_STAGED_REVIEW_SCOPE` (default `staged`; `working-tree` or `commit` when selected), `OCTOPUS_STAGED_REVIEW_PATH` (if a path was provided), and `OCTOPUS_NON_INTERACTIVE=true` (when `--non-interactive` / `--yes` was passed or `.todo/claude-octopus/` triggered non-interactive mode) into the skill's snapshot admission, Stage 1 gate, and Stage 2 dispatch.

The skill runs two stages over one admitted snapshot:
1. **Snapshot admission + Stage 1** (Spec Compliance) — Admit the immutable snapshot for the selected scope and path before Stage 1 validation, then validate that exact snapshot against the intent contract
2. **Gate check** — Stage 1 must pass before Stage 2 (in non-interactive mode, any `[FAIL]` or `[VIOLATED]` stops immediately with an **INCOMPLETE** report without prompting)
3. **Stage 2** (Code Quality) — Stub detection + multi-LLM quality review over the same admitted snapshot for the selected scope (Codex for logic, Antigravity for security, Claude for architecture — synthesized into unified findings). Stage 2 also supports review distribution flags forwarded to the review pipeline: `--divide files|dimensions|auto` (partition by file size, complementary dimensions, or auto threshold) and `--chain` / `--chain-challenge` (sequential review chain with `confirmed-by` provenance and optional adversarial verification/refutation; mutually exclusive with `--divide`).
4. **Combined report** — Unified verdict

### Post-Completion — Interactive Next Steps

**Non-interactive mode (`--non-interactive` / `--yes`, or `.todo/claude-octopus/` workspace without `--interactive`): do NOT call `AskUserQuestion` — emit the combined report and finish cleanly.**

**CRITICAL (interactive mode): After the skill completes, you MUST ask the user what to do next.**

```javascript
AskUserQuestion({
  questions: [
    {
      question: "Review complete. What would you like to do?",
      header: "Next Steps",
      multiSelect: false,
      options: [
        {label: "Fix blocking issues", description: "Address the issues flagged in the review"},
        {label: "Run /octo-review", description: "Follow up with full multi-LLM review"},
        {label: "Post to PR", description: "Post the review findings to the open PR"},
        {label: "Done", description: "No further action needed"}
      ]
    }
  ]
})
```

## Related Commands

- `/octo-review` — Expert multi-LLM code review with inline PR comments
- `/octo-deliver` — Full delivery phase with validation and testing
- `/octo-develop` — Development phase with quality gates

## Validation Gates

- Review scope determined (from arguments or user input)
- Skill loaded and executed (not simulated)
- Combined report presented to user
- Next steps offered

### Prohibited Actions

- Simulating the review without running the skill
- Skipping Stage 1 when an intent contract exists
- Ending without presenting next steps **(interactive mode only — in non-interactive mode via `--non-interactive` / `--yes` or `.todo/claude-octopus/`, the next-steps prompt is intentionally skipped)**
