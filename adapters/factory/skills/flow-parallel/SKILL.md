---
name: flow-parallel
description: "Decompose and execute large changes, migrations, or multi-issue fixes in parallel with quality gates"
disable-model-invocation: true
---

> **Host: Portable Agent Skill** — Follow `../../portable/OCTOPUS.md` (package root `portable/OCTOPUS.md`) and `../blocks/portable-host-adapter.md` for full runtime root discovery, host tool mappings, and hook-free safety rules.
> Resolve and `export OCTO_ROOT` to a verified Octopus runtime containing executable `scripts/orchestrate.sh` and required helpers (such as `scripts/helpers/check-providers.sh`) before calling any `${OCTO_ROOT}` path; do not infer the root from the project directory or claim unavailable providers/checks ran.

> Portable skill identifier: `flow-parallel`. Code-fenced Claude command examples are reference text, not literal host shell commands.


# STOP - SKILL ALREADY LOADED

**DO NOT call Skill() again. DO NOT load any more skills. Execute directly.**

For full executable WBS validation, dependency/wave assignment, `instructions.md` and `launch.sh` templates, wave-based launcher/monitor, aggregation script, and worked examples, read [`references/reference.md`](references/reference.md) before executing Steps 4–7.


## EXECUTION CONTRACT (MANDATORY - CANNOT SKIP)

This skill uses **ENFORCED execution mode**. You MUST follow this exact 7-step sequence.

**Architectural Principle:** Each work package runs in an independent `claude -p` process in its own git worktree, explicitly loading the verified Octopus plugin directory so every worker has its agents, workflow skills, and quality gates.


### STEP 1: Clarifying Questions (MANDATORY)

Ask via `AskUserQuestion` BEFORE any other action:
1. **Compound task**: What compound task should be decomposed? (Use inline args if provided.)
2. **Work package count**: How many work packages? (`3 (Recommended)`, `4`, `5`, `Custom (up to 10)`).
3. **Dependencies**: Fully independent (recommended), some shared interfaces, or sequential?

If the user skips, default to 3 fully independent work packages. Do not proceed to Step 2 until answered.


### STEP 2: Display Visual Indicators (MANDATORY - BLOCKING)

Run the provider readiness check BEFORE displaying the banner:

```bash
bash "${OCTO_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}}/scripts/helpers/check-providers.sh"
```

Display the banner with real provider status before decomposing:

```
🐙 CLAUDE OCTOPUS ACTIVATED - Team of Teams Mode
Parallel Phase: Decomposing compound task into N independent work packages
Architecture: Main (Orchestrator) -> WP-1..WP-N (independent claude -p workers in isolated git worktrees)
```


### STEP 3: Read Prior State (MANDATORY - State Management)

Inspect `.octo/STATE.md` and `.octo/PROJECT.md` (if present) so prior discover/spec decisions inform the WBS decomposition.


### STEP 4: Decompose into WBS (MANDATORY)

Break the compound task into 3–5 non-overlapping, self-contained work packages (`WP-1`..`WP-N`, max 10) and write `.octo/parallel/wbs.json` (`task`, `created`, `work_packages[]` with `id`, `name`, `scope`, `expected_outputs`, `dependencies`, `wave`, `integration_contract`). Validate `wbs.json` using the `# Validate WBS was created` script in [`references/reference.md`](references/reference.md).

### STEP 4.5: Adversarial WBS Cross-Check (RECOMMENDED)

Before finalizing `wbs.json`, cross-check scopes for overlapping files, hidden shared-schema dependencies, missing integration contracts, or under-specified acceptance criteria.

### STEP 4.6: Dependency Validation & Wave Assignment (MANDATORY)

Validate that every `dependencies[]` entry references an existing `WP-N`, run cycle detection (DFS), and topologically assign each package a `wave` number (`Wave 1`, `Wave 2`, ...). Use the full Python validator in [`references/reference.md`](references/reference.md).


### STEP 5: Generate Instruction Files (MANDATORY)

Freeze the base commit ref once, then generate `.octo/parallel/WP-N/instructions.md` and `.octo/parallel/WP-N/launch.sh` for every work package using the exact templates in [`references/reference.md`](references/reference.md).

Key launcher invariants enforced by `launch.sh`:
- Creates an isolated git worktree on a dedicated branch per work package (rejecting stale/foreign directories).
- Isolates credentials before invoking `claude -p`: `unset OPENAI_API_KEY GEMINI_API_KEY AGY_AUTH_TOKEN ANTIGRAVITY_API_KEY PERPLEXITY_API_KEY OPENROUTER_API_KEY GROQ_API_KEY XAI_API_KEY`.
- Records `exit-code`, `.done`, and agent registry status even when a worker fails, and only removes clean worktrees that have commits on the package branch.
- Run the Step 5 instruction-completeness gate in [`references/reference.md`](references/reference.md) before launching any worker.


### STEP 6: Launch & Monitor — Wave-Based Execution (MANDATORY)

Execute waves sequentially (`Wave 1`, then `Wave 2`, ...). Use the **Wave-based launch sequence** in [`references/reference.md`](references/reference.md) to stagger workers by 12 seconds, monitor the launcher PIDs, and save the observed results for this invocation. Start a dependent wave only after its prerequisites have successful invocation results. Cancel sibling workers on failure.


### STEP 7: Aggregate & Present (MANDATORY)

Restore the `PARALLEL_RESULTS_DIR` printed by Step 6 and run **Step 7: Aggregate & Present** in [`references/reference.md`](references/reference.md). Use the observed launcher results to summarize succeeded, failed and incomplete packages, then review `output.md` and present next steps.


## Prohibitions (MANDATORY - CANNOT VIOLATE)

- CANNOT substitute Task subagents without plugin access, skip WBS decomposition, launch without validated instruction files, or skip the 12-second stagger
- CANNOT declare success without verifying the saved results for this invocation, launch >10 work packages, skip monitoring, or launch a wave before its dependencies succeed

## Error Handling

- **Worker failed (non-zero exit code):** Read the captured `WP-N/agent.log` in the invocation results directory and report the error. Use the Step 6 retry procedure to keep successful packages and rerun failed or incomplete packages.
- **Monitoring timeout:** Report completed vs running PIDs and ask whether to wait longer or stop remaining workers.
- **`claude` CLI unavailable:** Check `command -v claude` and stop immediately.

## Example Usage

### Example: Migration (batch-style)

```
User: flow-parallel migrate all components in src/components/ from class components to functional React with hooks

Decomposition: WP-1 Form components, WP-2 Layout components, WP-3 Data display, WP-4 Navigation (Wave 1, no file overlaps).
```

Additional examples (Authentication System, Fix multiple issues, Build independent tools) and directory layout live in [`references/reference.md`](references/reference.md).
