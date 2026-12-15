---
description: "[advanced] Remove freeze mode edit restriction"
disable-model-invocation: true
---

> **Factory Droid Host Notice (Hook-Free Package):** This command depends on
> Claude Code `PreToolUse` hooks, which are not bundled in `adapters/factory/`.
> In Factory Droid, stop and tell the user that hook-enforced careful, freeze,
> and guard protection requires Claude Code. Do not write guard state and do
> not claim that any protection is active.

# Unfreeze - Remove Edit Boundary

## Instructions

When the user invokes `/octo-unfreeze`, remove the freeze mode restriction.

### Deactivation

Resolve the active installation and use its session-state helper.
`freeze-off` takes no directory argument.

```bash
OCTO_ROOT="$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")"
bash "$OCTO_ROOT/scripts/helpers/guard-state.sh" freeze-off
```

A nonzero result means the freeze was not removed. Do not announce success.
The helper requires a stable host session ID; a shell PID is not a session
identity.

### What It Does

Removes the edit boundary set by `/octo-freeze` or `/octo-guard`. After unfreezing, Edit and Write operations are unrestricted again.

**Note:** This does NOT deactivate careful mode. If careful mode was activated (via `/octo-careful` or `/octo-guard`), destructive command warnings remain active.

### Usage

```
/octo-unfreeze
```

After deactivation, confirm to the user:

```
🔓 Freeze mode deactivated. Edits are no longer restricted to a specific directory.
```

## When to Use

- Finished debugging a specific module
- Need to edit files outside the current freeze boundary
- Switching focus to a different part of the codebase

## See Also

- `/octo-freeze` — Activate edit boundary enforcement
- `/octo-guard` — Activate both careful + freeze together
- `/octo-careful` — Destructive command warnings (independent of freeze)
