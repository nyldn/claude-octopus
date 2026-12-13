---
command: usage
disable-model-invocation: true
description: "[advanced] Per-provider, per-skill, and per-MCP-server cost and token breakdown (Claude Code /usage schema)"
allowed-tools: Bash, Read, Glob
---

# Usage Report (/octo:usage)

For table output, **Your first output line MUST be:** `🐙 Octopus Usage Report`
For JSON (`--format json`) or CSV (`--format csv`), emit only the helper output with no banner, markdown fences, or commentary.

Produce a per-provider, per-skill, and per-MCP-server cost and token breakdown from recorded Octopus usage artifacts. Output schema matches Claude Code's native `/usage` report (`claude-code/usage-v1`), so results can be compared or merged with the host session's own usage pane.

## EXECUTION CONTRACT (Mandatory)

### STEP 1: Run the report helper

Choose the view (`usage` by default, or `costs` when `--view costs` / `--view=costs` is passed for the cost-focused compatibility view formerly at `/octo:costs`) and format (`table` by default, `json` when the user asks for machine-readable output or passes `--format json` / `--format=json`, or `csv` for `--format csv` / `--format=csv`), then invoke the helper once:

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
helper="$OCTO_ROOT/scripts/helpers/usage-report.sh"
if [[ ! -x "$helper" ]]; then
  echo "ERROR: Claude Octopus usage report helper is unavailable. Run /octo:setup." >&2
  exit 1
fi
view="usage"
format="table"
args_raw="$ARGUMENTS"
expect=""
set -f
for tok in $args_raw; do
  case "$expect:$tok" in
    view:costs) view="costs"; expect=""; continue ;;
    view:usage) view="usage"; expect=""; continue ;;
    format:json) format="json"; expect=""; continue ;;
    format:csv) format="csv"; expect=""; continue ;;
    format:table) format="table"; expect=""; continue ;;
  esac
  expect=""
  case "$tok" in
    --view) expect="view" ;;
    --view=costs) view="costs" ;;
    --view=usage) view="usage" ;;
    --format) expect="format" ;;
    --format=json) format="json" ;;
    --format=csv) format="csv" ;;
    --format=table) format="table" ;;
  esac
done
set +f
"$helper" --view "$view" --format "$format"
```

The helper reads:
- `~/.claude-octopus/usage/*.jsonl` - JSONL records written by `hooks/subagent-stop-gate.sh` and provider adapters
- `~/.claude-octopus/results/**/summary.json` - council and workflow roster artifacts (query counts)

### STEP 2: Present the breakdown

For JSON (`--format json`) or CSV (`--format csv`), emit only the helper's raw output with no banner, markdown fences, or interpretation commentary.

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
