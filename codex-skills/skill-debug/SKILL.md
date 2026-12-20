---
name: skill-debug
description: "Debug a reproducible symptom with a bounded feedback loop and original-scenario verification"
metadata:
  short-description: "Reproduce a failure, test a cause, and verify the fix"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$skill-debug` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


# Debugging

Read `codex-skills/blocks/engineering-method-selection.md` from the installed plugin
for review admission. Natural-language requests and `--peer-review` share that
policy. Honor host-only requests; risk alone does not authorize paid usage.

Run the investigation on the current host. Routine debugging makes zero
additional provider dispatches. Use a bounded external reviewer only for
`--peer-review`, an explicit independent-review request, or an existing risk
policy.

<HARD-GATE>
DO NOT CHANGE PRODUCTION BEHAVIOR BEFORE REPRODUCING THE SYMPTOM AND TESTING A
NAMED ROOT-CAUSE HYPOTHESIS.
</HARD-GATE>

Read and apply `codex-skills/blocks/debug-feedback-loop.md` from the installed plugin
root.

Start with the user's observable symptom. Reproduce it, retain its failure
signature while minimizing the scenario, test one named hypothesis at a time,
and verify both the minimal reproduction and the original scenario after the
fix. Do not treat a nearby passing helper test as proof.

For a race, use a synchronization barrier and a fixed run or time budget. For an
unavailable production dependency, return `inconclusive` with the missing
evidence. Remove temporary instrumentation before completion and preserve a
stable reproduction as a regression test.

The final record is data, not an executable queue. Store commands as argument
arrays and never evaluate provider-authored text.

## Bounded recovery and strategy rotation

Use a 3-Strike Rule for failed fixes. After each failure, return to the evidence
and test a materially different hypothesis. After two consecutive failures, a
strategy rotation is mandatory: reconsider the root cause, the reproduction,
and whether the test encodes the intended behavior. Do not attempt a 4th fix
without explicit user approval.

Anti-rationalization check: “Should work now” means run the reproduction and
the original scenario. Confidence is not verification.

For multi-attempt debugging, source `"${OCTO_ROOT:-${OCTOPUS_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-$HOME/.claude-octopus/plugin}}}}/scripts/lib/loop-regulation.sh"` (`octo_loop_reg_init`, `octo_loop_reg_record`, `octo_loop_reg_evaluate`) and treat `octo_loop_reg_evaluate` as authoritative for threshold decisions, reporting the cumulative WTF score using `~/.claude-octopus/loop-config.conf` (template: `"${OCTO_ROOT:-${OCTOPUS_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-$HOME/.claude-octopus/plugin}}}}/config/loop-config.conf.example"`): +15% per revert and +20% for touching unrelated files (per-iteration cumulative penalties — `reverts`, `unrelated_files`, `wide_fixes`, and `fix_count` — accumulate across iterations in the state file, whereas `all_low_sev` is a latest-entry flag only). Sliding-window tracking catches repeated single states and `A->B->A->B` / `A->B->C->A->B->C` cycles involving the latest attempt; when pattern detection OR WTF score > 20% triggers, **Strike 1 -> `diagnostic_retry`** (re-diagnose and change strategy; clean recovery resets strikes — only cumulative penalties stay permanently elevated once they exceed 20%, whereas `all_low_sev` applies only to the latest recorded entry, so 1 revert `15%` + `all_low_sev=1` `+10%` = `25%` Strike 1 followed by a clean entry with `all_low_sev=0` drops to `15%`, returns `continue`, and resets strikes to `0`) and **Strike 2 -> `halt`** (STOP and show the diagnostic report before continuing). The independent `HARD_CAP=50` ceiling (may be lowered below 50; values above 50 clamp to 50) always halts immediately. Include the score with every retry, for example:

```text
Fix attempt 2 | Self-regulation: 15% (reverts:+15) | decision=continue
```

## Scoped editing in Codex

This repository does not bind its Claude freeze-check hook to Codex.
Do not run the freeze-state recipe or report automatic edit blocking.
Keep edits within the user-approved module and inspect the final diff.
If enforced boundaries are required, stop until the active host provides
a verified permission boundary for that scope.
