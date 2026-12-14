---
description: "[deprecated -> /octo-refine] Improve an artifact using a rubric and bounded cross-model iterations"
disable-model-invocation: true
---

# Ladder

Read `skills/skill-refine/SKILL.md` from `${OCTOPUS_PLUGIN_ROOT:-$(_r=; command -v octopus >/dev/null 2>&1 && _r=$(octopus root 2>/dev/null) || _r=; printf %s "${_r:-${HOME}/.claude-octopus/plugin}")}`, or
`${OCTOPUS_PLUGIN_ROOT:-$(_r=; command -v octopus >/dev/null 2>&1 && _r=$(octopus root 2>/dev/null) || _r=; printf %s "${_r:-${HOME}/.claude-octopus/plugin}")}` when unset, and execute it with $ARGUMENTS.
This is the same workflow as `/octo-refine` (deprecated alias, scheduled for
removal in v11.36.0 or later). Do not call either slash command
again. Preserve the user's artifact, rubric, model choices, target, and budgets.
