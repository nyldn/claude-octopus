---
description: "[deprecated -> /octo-auto] Redirects to /octo-auto, the smart router"
disable-model-invocation: true
---

# /octo:octo → /octo-auto (Legacy Redirect)

This compatibility command delegates to `/octo-auto`. It is scheduled for
removal in v11.36.0 or later.

## EXECUTION CONTRACT (Mandatory)

When the user invokes `/octo:octo <query>`, you MUST:

1. Inform the user: "Note: `/octo:octo` has been renamed to `/octo-auto`. Routing your request now."
2. Immediately read `${OCTOPUS_PLUGIN_ROOT:-$(_r=; command -v octopus >/dev/null 2>&1 && _r=$(octopus root 2>/dev/null) || _r=; printf %s "${_r:-${HOME}/.claude-octopus/plugin}")}/commands/auto.md` and
   execute it with the full user query. Do not use the Skill tool; Octopus
   commands are explicit-only and hidden from model invocation.
3. If the routed workflow dispatches multiple providers, surface `"${OCTOPUS_PLUGIN_ROOT:-$(_r=; command -v octopus >/dev/null 2>&1 && _r=$(octopus root 2>/dev/null) || _r=; printf %s "${_r:-${HOME}/.claude-octopus/plugin}")}/scripts/orchestrate.sh" agent-summary` before final synthesis when available.

Do NOT duplicate the routing logic here — delegate entirely to `/octo-auto`.
