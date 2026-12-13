# Installing Claude Octopus for OpenCode and Kilo

Claude Octopus integrates with OpenCode through `opencode.json`. It adds the
host-neutral instructions (`portable/OCTOPUS.md`) and skills (`portable-skills`)
and bundles no hooks or plugins.

## Prerequisites

- Claude Octopus cloned or installed, for example `git clone --depth 1 https://github.com/nyldn/claude-octopus.git ~/.opencode/claude-octopus`; run its `bin/octopus` (shown below as `octopus`)
- OpenCode CLI or Kilo installed
- Node.js 20 or newer

## Installation

Preview the change first. A dry run writes nothing:

```bash
octopus adapt opencode --project --dry-run
```

Then apply it to the current project (`<project>/opencode.json`):

```bash
octopus adapt opencode --project
```

Or apply it for your user account (`~/.config/opencode/opencode.json`):

```bash
octopus adapt opencode --user
```

Use `--target-dir <dir>` to adapt a project other than the current directory,
and `--json` for machine-readable output.

The command merges into an existing `opencode.json` without removing your
settings. It adds the absolute paths of `portable/OCTOPUS.md` to `instructions`
and `portable-skills` to `skills`, and skips entries that are already present.
A second run reports `unchanged` and leaves the file untouched. If the file is
not strict JSON (for example JSONC comments or trailing commas), or if
`instructions` or `skills` has an unexpected type, the command stops without
writing anything.

Restart OpenCode or Kilo afterwards to load the instructions and skills.

## Verify

```bash
octopus doctor --host opencode
```

The `host-adapter-config` check passes once the project or user
`opencode.json` loads Octopus.

## Kilo

Kilo reads legacy `opencode.json` from `~/.config/kilo/` at user scope (it does
not fall back to `~/.config/opencode/`) and blocks project-scoped skill paths
that point outside the project root. Use `--user` when Claude Octopus is
installed outside your project:

```bash
octopus adapt kilo --user
octopus doctor --host kilo
```

`octopus adapt kilo --project` is supported only when the Octopus installation
lives inside the target project directory.

## Updating

Update Claude Octopus as usual. If its install location changes, re-run your
original adapt command with the same host and scope (for example
`octopus adapt opencode --project`, `octopus adapt opencode --user`, or
`octopus adapt kilo --user`) to add the new paths, then remove the old entries
from `opencode.json`.

## Uninstalling

Remove the Claude Octopus `portable/OCTOPUS.md` entry from `instructions` and the
`portable-skills` entry from `skills` in your `opencode.json`.
