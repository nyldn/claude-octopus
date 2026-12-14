---
description: "Debug a symptom through reproducible, bounded evidence"
disable-model-invocation: true
---

# Octopus debug

For long Claude investigations, follow the subagent context and effort guidance
in `docs/CLAUDE-NATIVE-INTEGRATION.md`. An advisor requires explicit activation
and adds usage beyond the current worker. Preserve host-only and budget limits.

Load `skills/blocks/engineering-method-selection.md` from the installed plugin
and apply only the methods relevant to this task. Preserve this entry point's
execution contract and output format. Read referenced skills as instructions;
do not invoke the current command recursively or add provider calls from a seat.

Load and follow
`${DROID_PLUGIN_ROOT:-$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/adapters/factory}/skills/skill-debug/SKILL.md` and its
literal `skills/blocks/debug-feedback-loop.md` reference.

Treat `--peer-review` as an instruction to request one bounded independent review
through existing Octopus routing. Never interpolate the flag or user text into a
shell command. Natural-language independent-review requests have the same meaning.
Otherwise run on the current host with zero additional provider dispatches unless
an existing escalation policy both requires and permits review under the effective
preferences and billing limits. Risk alone does not authorize a paid call;
honor explicit host-only requests.

Finish with the structured reproduction record. `complete` requires the original
scenario to pass and temporary instrumentation to be removed. Use `inconclusive`
when the required environment was unavailable.
