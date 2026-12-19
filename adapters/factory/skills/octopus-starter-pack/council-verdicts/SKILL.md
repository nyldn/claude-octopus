---
name: council-verdicts
description: "Starter: interpret a council run's verdict artifacts — quorum, dissent, cross-lab validity, and what to do next"
disable-model-invocation: true
---

> **Host: Portable Agent Skill** — Follow `../../../portable/OCTOPUS.md` (package root `portable/OCTOPUS.md`) and `../../blocks/portable-host-adapter.md` for full runtime root discovery, host tool mappings, and hook-free safety rules.
> Resolve and `export OCTO_ROOT` to a verified Octopus runtime containing executable `scripts/orchestrate.sh` and required helpers (such as `scripts/helpers/check-providers.sh`) before calling any `${OCTO_ROOT}` path; do not infer the root from the project directory or claim unavailable providers/checks ran.

> Portable skill identifier: `council-verdicts`. Code-fenced Claude command examples are reference text, not literal host shell commands.


# Council Verdict Interpretation (Starter Pack)

Read a completed council run's artifacts and explain what the verdicts actually mean before anyone acts on them.

## When to use

A `skill-council` run has finished and the user asks "so what did the council decide?" or pastes a summary.json path.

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
