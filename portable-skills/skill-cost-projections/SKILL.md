---
name: skill-cost-projections
description: "Project remaining workflow cost from per-phase averages — warns on budget ceiling overruns"
disable-model-invocation: true
---

> **Host: Portable Agent Skill:** This skill is adapted from Claude Octopus for host-neutral Agent Skills runtimes.
> Before the first helper call or any read of an `${OCTO_ROOT}` path, resolve the absolute Octopus root by checking these candidates in order and selecting the first directory whose `scripts/orchestrate.sh` is a regular executable file, whose `.claude-plugin/plugin.json` declares `"name": "octo"`, and that also contains every helper script, required library, template, phase or rubric reference document, or vendored asset required by this skill (for example `scripts/helpers/check-providers.sh`, `scripts/helpers/setup-state.py`, `scripts/helpers/readiness-contract.py`, `scripts/safe-gh-comment.sh`, `scripts/refinement-pair.py`, `config/templates/ISSUES.md.template`, `portable-skills/skill-refine/references/phase-2.md`, or `vendors/ui-ux-pro-max-skill/src/ui-ux-pro-max/scripts/search.py`), with executable permission on any helper script this skill invokes directly: `OCTOPUS_PLUGIN_ROOT`; an existing `OCTO_ROOT`; `CLAUDE_PLUGIN_ROOT`; this loaded skill's ancestor directory containing `config/adapters.json`; `CODEX_PLUGIN_ROOT`; the output of `octopus root` when `octopus` is on `PATH` and the command exits 0 (discard its output when it fails); `~/.claude-octopus/plugin`; then Claude Code's plugin cache (`~/.claude/plugins/cache/nyldn-plugins/octo/<version>`, `~/Library/Application Support/Claude/.../nyldn-plugins/octo/<version>` on macOS, `${XDG_DATA_HOME:-$HOME/.local/share}/Claude/.../nyldn-plugins/octo/<version>` on Linux, and `${LOCALAPPDATA}/Claude/.../nyldn-plugins/octo/<version>` on Windows). Skip any candidate that is unset or missing a required file, manifest, or executable permission and continue to the next; if no candidate satisfies all requirements, stop, report the missing required file or asset and its remediation (reinstall Claude Octopus or set `OCTOPUS_PLUGIN_ROOT`), and do not use an incomplete runtime. Canonicalize the verified path to an absolute path, `export OCTO_ROOT` (or pass `OCTO_ROOT` explicitly to child shells), and invoke workflows via `"${OCTO_ROOT}/scripts/orchestrate.sh"` or direct helpers under `"${OCTO_ROOT}/scripts/"` as instructed below. Do not infer the root from the user's project, and re-bind/export `OCTO_ROOT` for every independent tool call.
> Hook-free hosts do not run Claude Code `PostToolUse` quality gates automatically; run required verification checks explicitly and report which checks ran.
> Use the active host's shell, file, and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool examples in skill prose are prompt templates to adapt, not literal call signatures. If a required check or tool is unavailable or unauthorized, report that it did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents and portable CLI entrypoints, see `../blocks/portable-host-adapter.md` and `../../portable/OCTOPUS.md` (both relative to this skill directory; `portable/OCTOPUS.md` at the package root).

> Portable skill identifier: `skill-cost-projections`. Code-fenced Claude command examples are reference text, not literal host shell commands.


# Cost Projections Skill

## Overview

Projects remaining workflow cost based on per-phase averages from completed work. Displays cost data in the HUD/statusline and warns when projected totals exceed a configured budget ceiling.

**Minimum data requirement:** Needs **2+ completed steps** before projecting. With fewer than 2 data points, the average is unreliable — display actual spend only and skip projection.


## Step 1: Collect Completed Phase Costs

Set `total_steps` for the workflow in Step 3 and run the following blocks in
the same shell. Use the JSONL file only when its entries are known to describe
the current workflow. Each completed step should have one cost entry in USD.
The recipe requires this file. For a legacy session with only tracker or HUD
data, report separately any spend you can attribute to the current workflow.
A session total alone cannot establish the number of completed steps.

```bash
# Read metrics from the session metrics directory
METRICS_DIR="$HOME/.claude-octopus/metrics"
SESSION_METRICS="$METRICS_DIR/session-$(date +%Y%m%d).jsonl"

format_usd() (
    export LC_ALL=C
    printf '%.2f' "${1}"
)

# Parse each line separately so damaged rows do not discard valid costs.
if [[ ! -f "$SESSION_METRICS" || ! -r "$SESSION_METRICS" ]] ||
   ! summary=$(jq -nRer '
      reduce (inputs | fromjson? | objects | .cost | numbers | select(isfinite and . >= 0))
        as $cost ([0, 0]; [.[0] + 1, .[1] + $cost])
      | select(.[0] > 0 and (.[1] | isfinite)) | @tsv
    ' "$SESSION_METRICS"); then
    printf '%s\n' 'Cost projection unavailable: no usable metrics data found.'
    exit 0
fi
IFS=$'\t' read -r completed_count total_spent <<< "$summary"
if (( completed_count < 2 )); then
    printf 'Spent: %s USD (need 2+ steps for projection)\n' "$(format_usd "$total_spent")"
    exit 0
fi
```

If fewer than 2 completed steps are available, display only actual spend:
```
💰 Spent: 0.42 USD (1 step complete — need 2+ for projection)
```


## Step 2: Compute Average Cost Per Step

Calculate the mean cost across all completed steps.

```bash
avg_cost=$(jq -nr --argjson spent "$total_spent" --argjson count "$completed_count" '$spent / $count')
```

**Formula:**
```
avg_cost = total_cost / completed_steps
```

**Example:** If 3 steps cost 0.30 USD, 0.50 USD, 0.40 USD → avg = 1.20 USD / 3 = 0.40 USD/step


## Step 3: Project Remaining Cost

Multiply the average cost per step by the number of remaining steps.

```bash
if ! projection=$(jq -ner --arg planned "${total_steps:-}" \
    --argjson count "$completed_count" --argjson average "$avg_cost" \
    --argjson spent "$total_spent" '
    ($planned | select(test("^[0-9]+$")) | tonumber) as $planned
    | ([$planned - $count, 0] | max) as $remaining
    | ($average * $remaining) as $estimate
    | [$remaining, $estimate, $spent + $estimate]
    | select(all(.[]; isfinite)) | @tsv
'); then
    printf 'Spent: %s USD (remaining cost unavailable)\n' "$(format_usd "$total_spent")"
    exit 0
fi
IFS=$'\t' read -r remaining_steps projected_remaining projected_total <<< "$projection"
display_projected_total=$(format_usd "$projected_total")
```

**Formula:**
```
projected_remaining = avg_cost × remaining_steps
projected_total     = total_spent + projected_remaining
```

**Step counts by workflow type:**
| Workflow | Total Steps | Example Phases |
|----------|-------------|----------------|
| embrace  | 4           | Discover, Define, Develop, Deliver |
| research | 3-7         | Per-agent probe count |
| review   | 3           | Fleet, Verifier, Synthesis |
| debate   | 3           | Opening, Rebuttal, Synthesis |


## Step 4: Display in HUD

Format the cost projection for the HUD/statusline display.

```bash
printf '💰 Spent: %s USD | Est. remaining: %s USD | Total: ~%s USD\n' \
    "$(format_usd "$total_spent")" "$(format_usd "$projected_remaining")" "$display_projected_total"
```

**Standard display:**
```
💰 Spent: 2.40 USD | Est. remaining: 3.60 USD | Total: ~6.00 USD
```

**Format rules:**
- All dollar amounts to 2 decimal places
- Projected total prefixed with `~` to indicate estimate
- Use `💰` prefix for the cost line
- Show in a single compact line for statusline integration

**When insufficient data (< 2 steps):**
```
💰 Spent: 0.42 USD (need 2+ steps for projection)
```

**Integration:** This display line is emitted by the octopus-hud hook and rendered in the statusline alongside phase progress and provider status.


## Step 5: Budget Ceiling Warning

If `OCTO_BUDGET_CEILING` is set, compare it with the projected total and warn
on overrun. Use the displayed precision of whole cents for both threshold
checks. Keep the unrounded values for the projection itself.

```bash
cost_overage() {
  local limit
  limit=$(jq -ner --arg limit "${1}" '$limit | tonumber? | select(isfinite and . >= 0)') || return 1
  limit=$(format_usd "$limit") || return 1
  jq -ner --argjson total "$display_projected_total" --arg limit "$limit" '
    def cents: (. * 100) | select(isfinite) | round;
    (($total | cents) - ($limit | tonumber | cents)) as $overage
    | select($overage > 0) | [$limit, $overage / 100] | @tsv
  '
}

ceiling="${OCTO_BUDGET_CEILING:-}"
if [[ -n "$ceiling" ]] && overage=$(cost_overage "$ceiling"); then
  IFS=$'\t' read -r display_ceiling excess <<< "$overage"
  printf '⚠️ Budget ceiling: %s USD — projected to exceed by %s USD\n' \
    "$display_ceiling" "$(format_usd "$excess")"
fi
```

**Display when over budget:**
```
💰 Spent: 2.40 USD | Est. remaining: 3.60 USD | Total: ~6.00 USD
⚠️ Budget ceiling: 5.00 USD — projected to exceed by 1.00 USD
```

**Display when within budget:**
```
💰 Spent: 2.40 USD | Est. remaining: 3.60 USD | Total: ~6.00 USD
✅ Within budget ceiling: 10.00 USD
```

**Note:** `OCTO_BUDGET_CEILING` is optional. When unset, no ceiling check is performed.


## Step 6: Profile Suggestion

If the projected total is high relative to the task, suggest switching to the budget profile to reduce costs.

```bash
# Suggest budget profile when projected total exceeds 5.00 USD (configurable)
COST_THRESHOLD="${OCTO_COST_THRESHOLD:-5.00}"
if cost_overage "$COST_THRESHOLD" >/dev/null; then
  echo "💡 Tip: Switch to OCTO_PROFILE=budget to reduce costs"
fi
```

**Display:**
```
💰 Spent: 2.40 USD | Est. remaining: 3.60 USD | Total: ~6.00 USD
💡 Tip: Switch to OCTO_PROFILE=budget to reduce costs
```

The budget profile (`OCTO_PROFILE=budget`) routes to cheaper models and reduces agent count to minimize spend.


## Complete Display Examples

**Normal — within budget, moderate cost:**
```
💰 Spent: 2.40 USD | Est. remaining: 3.60 USD | Total: ~6.00 USD
```

**Over budget ceiling:**
```
💰 Spent: 2.40 USD | Est. remaining: 3.60 USD | Total: ~6.00 USD
⚠️ Budget ceiling: 5.00 USD — projected to exceed by 1.00 USD
💡 Tip: Switch to OCTO_PROFILE=budget to reduce costs
```

**Early in workflow (insufficient data):**
```
💰 Spent: 0.42 USD (need 2+ steps for projection)
```

**Low cost — no warnings:**
```
💰 Spent: 0.80 USD | Est. remaining: 0.80 USD | Total: ~1.60 USD
```


## Integration

### With octopus-hud hook
The cost projection line is rendered as part of the HUD statusline output, updated after each phase completes.

### With metrics-tracker.sh
Reads per-phase cost data written by the metrics tracker. Each completed phase logs cost, token counts, and provider details.

### With OCTO_PROFILE
When `OCTO_PROFILE=budget` is active, the projection accounts for reduced per-step costs from cheaper model routing.


## Error Handling

**No metrics directory:**
```
💰 Cost projection unavailable — no metrics data found
```

**Corrupted metrics data:**
Skip malformed entries and project from valid data only. If no valid entries remain, show unavailable message.

**Zero remaining steps:**
When all steps are complete, show final total only:
```
💰 Final cost: 4.80 USD (4 steps)
```
