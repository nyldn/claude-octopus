---
description: "[advanced] Per-provider, per-skill, and per-MCP-server cost and token breakdown (Claude Code /usage schema)"
disable-model-invocation: true
allowed-tools: Bash, Read, Glob
---

# Usage Report (/octo-usage)

For table output, **Your first output line MUST be:** `🐙 Octopus Usage Report`
For JSON (`--format json`) or CSV (`--format csv`), emit only the helper output with no banner, markdown fences, or commentary.

Produce a per-provider, per-skill, and per-MCP-server cost and token breakdown from recorded Octopus usage artifacts. Output schema matches Claude Code's native `/usage` report (`claude-code/usage-v1`), so results can be compared or merged with the host session's own usage pane.

## EXECUTION CONTRACT (Mandatory)

### STEP 1: Run the report helper

Choose the view (`usage` by default, or `costs` when the user passes `--view costs` or wants the cost-focused compatibility view formerly at `/octo-costs`) and format (`table` by default, `json` when the user asks for machine-readable output or passes `--format json`, or `csv` when the user passes `--format csv`), then run the matching command once:

```bash
OCTO_ROOT="${OCTOPUS_PLUGIN_ROOT:-$(_r=; command -v octopus >/dev/null 2>&1 && _r=$(octopus root 2>/dev/null) || _r=; printf %s "${_r:-${HOME}/.claude-octopus/plugin}")}"
"$OCTO_ROOT/scripts/helpers/usage-report.sh" --view usage --format table
```

If the user asked for machine-readable output (or passed `--format json`):

```bash
OCTO_ROOT="${OCTOPUS_PLUGIN_ROOT:-$(_r=; command -v octopus >/dev/null 2>&1 && _r=$(octopus root 2>/dev/null) || _r=; printf %s "${_r:-${HOME}/.claude-octopus/plugin}")}"
"$OCTO_ROOT/scripts/helpers/usage-report.sh" --view usage --format json
```

For the cost-focused compatibility view (formerly `/octo-costs`), pass `--view costs` (and combine with `--format json` or `--format csv` when requested):

```bash
OCTO_ROOT="${OCTOPUS_PLUGIN_ROOT:-$(_r=; command -v octopus >/dev/null 2>&1 && _r=$(octopus root 2>/dev/null) || _r=; printf %s "${_r:-${HOME}/.claude-octopus/plugin}")}"
"$OCTO_ROOT/scripts/helpers/usage-report.sh" --view costs --format table
```

The helper reads:
- `~/.claude-octopus/usage/*.jsonl` - JSONL records written by `hooks/subagent-stop-gate.sh` and provider adapters
- `~/.claude-octopus/results/**/summary.json` - council and workflow roster artifacts (query counts)

### STEP 2: Present the breakdown

For JSON (`--format json` or machine-readable output) or CSV (`--format csv`), emit only the helper's raw output with no banner, markdown fences, or interpretation commentary.

For table output, show the helper's table output directly, then add a one-paragraph interpretation:
- Which provider drove the most estimated cost
- Whether any external CLI seat (🔴 Codex, 🧭 Antigravity) dominates and could be swapped for an included provider
- Whether MCP server usage is material

### STEP 3: Flag empty data honestly

For table output, if the helper prints `No usage records found`, say so and point the user at `OCTOPUS_SUBAGENT_GATE_STRICT` and the SubagentStop gate hook (`hooks/subagent-stop-gate.sh`), which populates the usage log as subagents complete. Do not fabricate numbers. For JSON or CSV, return the helper output verbatim.

## Cost reference

Rates come from `config/model-pricing.tsv`. The helper is the only calculator.
Providers with subscription or local backends such as agy, Copilot, Ollama,
Cursor Agent, and native OpenCode report 0.00 USD.
