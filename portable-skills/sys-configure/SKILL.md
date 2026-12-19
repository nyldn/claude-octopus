---
name: sys-configure
description: "Configure Claude Octopus — redirects to /octo:setup interactive wizard"
disable-model-invocation: true
---

> **Host: Portable Agent Skill** — Follow `../../portable/OCTOPUS.md` (package root `portable/OCTOPUS.md`) and `../blocks/portable-host-adapter.md` for full runtime root discovery, host tool mappings, and hook-free safety rules.
> Resolve and `export OCTO_ROOT` to a verified Octopus runtime containing executable `scripts/orchestrate.sh` and required helpers (such as `scripts/helpers/check-providers.sh`) before calling any `${OCTO_ROOT}` path; do not infer the root from the project directory or claim unavailable providers/checks ran.

> Portable skill identifier: `sys-configure`. Code-fenced Claude command examples are reference text, not literal host shell commands.


# Configuration to setup redirect

This skill delegates configuration to `${DROID_PLUGIN_ROOT}/commands/octo-setup.md` when running in Factory Droid, or `commands/setup.md` otherwise. Read and follow that workflow; do not invoke this skill recursively.

Setup uses a separate, private resume receipt. It rechecks readiness before
trusting a recorded stage, leaves interrupted human login incomplete, and marks
the receipt complete only after strict configuration persistence and readback.
The user runs browser-opening authentication in their own terminal. Remote
sessions never open it automatically.

**Action:** Ensure the verified `OCTO_ROOT` contains `scripts/helpers/setup-state.py` and `scripts/helpers/readiness-contract.py`. When `DROID_PLUGIN_ROOT` is set, check Factory receipt support only in `scripts/helpers/setup-state.py` while selecting each candidate, and skip a candidate that lacks it. Then export `OCTOPUS_PLUGIN_ROOT="${OCTO_ROOT:?}"`, then if `DROID_PLUGIN_ROOT` is set, read `${DROID_PLUGIN_ROOT}/commands/octo-setup.md`; otherwise read `${OCTO_ROOT}/commands/setup.md`, and follow the interactive setup wizard for the requested configuration:
- Provider installation and auth
- RTK token optimization
- Work mode selection
- First-run onboarding

Do NOT duplicate setup logic here. Read
the selected setup command (`${DROID_PLUGIN_ROOT}/commands/octo-setup.md` when `DROID_PLUGIN_ROOT` is set, otherwise `${OCTO_ROOT}/commands/setup.md`) and follow it only because
the user explicitly invoked this configuration skill.
