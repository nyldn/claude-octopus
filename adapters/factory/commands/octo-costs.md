---
description: "[deprecated -> /octo-usage --view costs] Compatibility view of the deterministic Octopus usage report"
disable-model-invocation: true
allowed-tools: Bash
---

# Cost Dashboard (/octo-costs)

For table output, your first output line MUST be `🐙 Octopus Cost Dashboard`.
For JSON, emit only the helper output—no banner or commentary.

This compatibility command shows the cost-focused view of `/octo-usage`.
It is scheduled for removal in v11.36.0 or later.

## EXECUTION CONTRACT (Mandatory)

When the user invokes `/octo-costs`, run the helper once with the Bash tool:

```bash
OCTO_ROOT="$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")"
helper="$OCTO_ROOT/scripts/helpers/usage-report.sh"
if [[ ! -x "$helper" ]]; then
  echo "ERROR: Claude Octopus usage report helper is unavailable. Run /octo-setup." >&2
  exit 1
fi
format="table"
case " $ARGUMENTS " in
  *" --format json "*|*" --format=json "*) format="json" ;;
esac
"$helper" --view costs --format "$format"
```

Choose the format before invoking the helper and invoke it exactly once. For
JSON, emit only the helper output. The helper owns pricing, session aggregation,
provider rows, and the workflow cost breakdown. Do not inspect usage files or
calculate rates inside the model response.
