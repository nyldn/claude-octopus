---
name: provider-health
description: "Starter: one-screen provider health summary — availability, auth method, version drift, and cost posture for every seatable provider"
disable-model-invocation: true
---

> **Host: Portable Agent Skill** — Follow `../../../portable/OCTOPUS.md` (package root `portable/OCTOPUS.md`) and `../../blocks/portable-host-adapter.md` for full runtime root discovery, host tool mappings, and hook-free safety rules.
> Resolve and `export OCTO_ROOT` to a verified Octopus runtime containing executable `scripts/orchestrate.sh` and required helpers (such as `scripts/helpers/check-providers.sh`) before calling any `${OCTO_ROOT}` path; do not infer the root from the project directory or claim unavailable providers/checks ran.

> Portable skill identifier: `provider-health`. Code-fenced Claude command examples are reference text, not literal host shell commands.


# Provider Health Check Summary (Starter Pack)

Produce a one-screen health summary of every provider Octopus can seat, so the user knows what a workflow will actually dispatch to before spending money.

## When to use

The user asks "what providers do I have?", a workflow banner showed `(unavailable - skipping)`, or a session is starting on a new machine.

## Steps

1. **Detect.** Run `${OCTO_ROOT:-${HOME}/.claude-octopus/plugin}/scripts/helpers/check-providers.sh` and `bash "${OCTO_ROOT:-${HOME}/.claude-octopus/plugin}/scripts/helpers/check-versions.sh"`. Neither reports the Claude version, so also run `bash -c 'source "${1}" && octo_claude_installed_version' _ "${OCTO_ROOT:-${HOME}/.claude-octopus/plugin}/scripts/lib/provider-versions.sh"`, which checks the configured worker.
2. **Summarize per provider.** For each seat report: available or not, auth method (env key, oauth session, subscription), and the model it would resolve to today. Include the claude-sdk seat when `CLAUDE_SDK_API_KEY` is set (Agent SDK, Opus 5 by default, 1M context). Flag Claude Code older than v2.1.354 for Opus 5.6 and Sonnet 5.6, older than v2.1.280 for Opus 5.5, older than v2.1.219 for Opus 5, and Codex CLI older than v0.144.0 for GPT-5.6.
3. **Flag problems, ranked.** Expired auth first (breaks dispatch), then version drift (behavior skew), then missing optional providers (reduced diversity). One line each with the exact fix command (`grok login`, `opencode auth login`, key export).
4. **State the cost posture.** Split the roster into included (Claude, agy, copilot, ollama, cursor-agent) versus billed (codex, perplexity, grok, openrouter, atlascloud, claude-sdk) so the user can predict what a multi-provider workflow costs before running it.

## Output shape

A single table, one row per provider, columns: Provider, Status, Auth, Model, Cost. Below it, at most three ranked fix-it lines. No prose beyond that.

## Guardrails

- Report only what the detection scripts return this session. A provider that worked yesterday but fails detection now is DOWN; do not soften it.
