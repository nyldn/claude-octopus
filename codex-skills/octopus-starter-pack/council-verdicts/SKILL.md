---
name: council-verdicts
description: "Starter: interpret a council run's verdict artifacts — quorum, dissent, cross-lab validity, and what to do next"
metadata:
  short-description: "Starter: interpret a council run's verdict artifacts"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$council-verdicts` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


# Council Verdict Interpretation (Starter Pack)

Read a completed council run's artifacts and explain what the verdicts actually mean before anyone acts on them.

## When to use

A `$skill-council` run has finished and the user asks "so what did the council decide?" or pastes a summary.json path.

## Steps

1. **Locate artifacts.** Use the `summary.json` path supplied by the user, even if another run is newer. Otherwise, use the path reported by the council invocation that the user is asking about. If that path is unavailable, ask the user to identify the run. Stop if the selected summary cannot be read or validated. Resolve per-seat artifacts relative to the selected summary's directory.
2. **Check roster validity.** From `summary.json`, confirm each seat's real provider and model (the agy seat records its resolved model, not `default`). Flag same-lineage panels: two seats backed by the same model family weaken the verdict's independence.
3. **Tally the verdicts.** Report the raw count (APPROVE / REJECT / ABSTAIN / REVISE) and whether quorum was met. A malformed or missing verdict from a seat counts as ABSTAIN, and the SubagentStop gate (`hooks/subagent-stop-gate.sh`) may have flagged it; check the gate's usage log for quality scores.
4. **Surface dissent.** Quote the strongest dissenting argument verbatim. A 2-1 split with a substantive dissent is a weaker mandate than 3-0; say which one this is.
5. **Recommend the action.** Map the tally to a next step: unanimous APPROVE means proceed; majority with dissent means proceed with the dissent's concern as a follow-up item; majority REJECT means do not proceed and list what would change the outcome.

## Read the selected summary

Set `COUNCIL_SUMMARY_PATH` to the selected path as data, then run the check below.
Use the returned run ID and status when reporting the verdict.

```bash
if [ ! -f "${COUNCIL_SUMMARY_PATH:-}" ] || [ ! -r "$COUNCIL_SUMMARY_PATH" ]; then
    printf 'Council summary is missing or unreadable: %s\n' "${COUNCIL_SUMMARY_PATH:-}" >&2
    exit 1
fi

jq -es '
    if length == 1 and (.[0] |
        .command == "council"
        and (.run_id | type == "string" and length > 0)
        and (.status | type == "string" and length > 0)
        and (.quorum.met | type == "boolean")
        and (.seats | type == "array"))
    then .[0]
    else error("Invalid council summary")
    end
' < "$COUNCIL_SUMMARY_PATH" || exit 1
```

## Guardrails

- Verdicts gate decisions; they do not execute them. Never auto-apply a council outcome to code.
- If seats disagree on facts (not judgment), the run is inconclusive; recommend a re-run with the factual dispute resolved first.
