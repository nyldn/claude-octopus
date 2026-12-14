---
command: octo
disable-model-invocation: true
description: "[deprecated -> /octo:auto] Redirects to /octo:auto, the smart router"
version: 3.0.0
category: workflow
tags: [router, legacy, redirect]
created: 2025-02-03
updated: 2026-03-18
---

# /octo:octo → /octo:auto (Legacy Redirect)

This compatibility command delegates to `/octo:auto`. It is scheduled for
removal in v11.36.0 or later.

## EXECUTION CONTRACT (Mandatory)

When the user invokes `/octo:octo <query>`, you MUST:

1. Inform the user: "Note: `/octo:octo` has been renamed to `/octo:auto`. Routing your request now."
2. Immediately read `${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/commands/auto.md` and
   execute it with the full user query. Do not use the Skill tool; Octopus
   commands are explicit-only and hidden from model invocation.
3. If the routed workflow dispatches multiple providers, surface `"${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/orchestrate.sh" agent-summary` before final synthesis when available.

Do NOT duplicate the routing logic here — delegate entirely to `/octo:auto`.
