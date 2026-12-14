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
OCTO_ROOT="${OCTOPUS_PLUGIN_ROOT:-$(_r=; command -v octopus >/dev/null 2>&1 && _r=$(octopus root 2>/dev/null) || _r=; printf %s "${_r:-${HOME}/.claude-octopus/plugin}")}"
bash "$OCTO_ROOT/scripts/orchestrate.sh" guide
```

For a topic, pass the user's topic as one quoted argument to `guide`. For the
full catalog, pass `list`. For standalone skills, pass `--skills`. Do not
interpolate untrusted text into shell code.
Recommend only commands present in the returned catalog. Show examples with a
task, such as `/octo-auto "review the changes in this branch"`.

If the installed catalog cannot be read, report that error and suggest
`/octo-setup`. Do not invent commands from memory.
