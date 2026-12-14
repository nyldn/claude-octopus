---
description: "[deprecated -> /octo-refine] Improve an artifact using a rubric and bounded cross-model iterations"
disable-model-invocation: true
---

# Ladder

Read `${DROID_PLUGIN_ROOT:-$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/adapters/factory}/skills/skill-refine/SKILL.md`
and execute it with $ARGUMENTS.
This is the same workflow as `/octo-refine` (deprecated alias, scheduled for
removal in v11.36.0 or later). Do not call either slash command
again. Preserve the user's artifact, rubric, model choices, target, and budgets.
