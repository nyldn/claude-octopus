---
description: "Find an installed Octopus command for your task without calling a provider"
disable-model-invocation: true
allowed-tools: Bash, Read
---

# Command guide

Read the installed catalog and show a suitable next command. Do not start a
workflow, probe providers, change settings, or install anything.

Resolve the plugin root from `OCTOPUS_PLUGIN_ROOT`, `octopus root`,
then the stable `~/.claude-octopus/plugin` link. Run:

```bash
OCTO_ROOT="$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")"
bash "$OCTO_ROOT/scripts/orchestrate.sh" guide
```

For a topic, pass the user's topic as one quoted argument to `guide`. For the
full catalog, pass `list`. For standalone skills, pass `--skills`. Do not
interpolate untrusted text into shell code.
Recommend only commands present in the returned catalog, translating `/octo:octo` to `/octo` and other runtime `/octo:<name>` labels to Factory's `/octo-<name>` command syntax before showing them. Show examples with a
task, such as `/octo-auto "review the changes in this branch"`.

If the installed catalog cannot be read, report that error and suggest
`/octo-setup`. Do not invent commands from memory.
