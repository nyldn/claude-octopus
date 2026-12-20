---
description: "Improve an artifact through rubric scoring, cross-model critique, edits, and bounded rescoring"
disable-model-invocation: true
---

# Refine

## MANDATORY COMPLIANCE

Execute the host-managed `skill-refine` workflow with real independent judge
calls through `scripts/refinement-judge.sh`. PROHIBITED: role-playing other
models, inventing scores, bypassing the read-only adapter, or declaring success
without the score validator's passing result for the delivered artifact.

Read and follow
`${DROID_PLUGIN_ROOT:-$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/adapters/factory}/skills/skill-refine/SKILL.md`.
Do not invoke this command recursively.

Input: $ARGUMENTS

Examples:

```text
/octo-refine plans/migration.md until 95+, using Claude Opus and Codex
/octo-refine this proposal for a technical buyer --max-rounds 3
/octo-refine src/parser.py --rubric review-rubric.json --target 90
/octo-refine draft.md --review-only
```

These options are instructions to the host workflow, not flags for
`orchestrate.sh`: `--rubric <file>`, `--target <0..100>`,
`--max-rounds <1..50>`, `--max-minutes <positive integer>`,
`--max-calls <positive integer>`, `--max-stalls <0..20>`, and `--review-only`.

Defaults: target 95/100, eight improvement rounds, 60 minutes, 30 external model
calls, and three stalled rounds (`--max-stalls 0` disables stall-halting until
another budget or target is reached). Stop when any limit is reached unless the
user explicitly authorizes extending the existing run through
`scripts/refinement-run.py extend`. An explicit user budget overrides the
defaults. Validate options before edits or provider calls. (Replaces the retired
`ladder` alias.)
