---
command: ladder
disable-model-invocation: true
description: "[deprecated -> /octo:refine] Improve an artifact using a rubric and bounded cross-model iterations"
---

# Ladder

Read `skills/skill-refine/SKILL.md` from `${CLAUDE_PLUGIN_ROOT}`, or
`${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}` when unset, and execute it with $ARGUMENTS.
This is the same workflow as `/octo:refine` (deprecated alias, scheduled for
removal in v11.36.0 or later). Do not call either slash command
again. Preserve the user's artifact, rubric, model choices, target, and budgets.
