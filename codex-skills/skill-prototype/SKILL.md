---
name: skill-prototype
description: "Prototype one risky assumption within a fixed budget, then keep or discard the result"
metadata:
  short-description: "Test one risky assumption within an agreed budget"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$skill-prototype` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


# Bounded prototype

Use a prototype to answer one named question, not to start implementation by a
different name.

## Contract

Agree on the question, hypothesis, deadline, artifact path, and success signal
before writing. Record the source revision. Store artifacts through
`scripts/plan-storage.sh`, outside the installed plugin cache.

Native read-only plan mode permits a proposal only. Wait for an explicit
execution handoff before creating files. Choosing prototype mode does not
authorize deployment, provider calls, browser login, repository rewrites, or
new permissions.

Stop at the deadline. Return observations, a `keep`, `discard`, or `inconclusive`
verdict, and the disposition of each artifact. Automatic cleanup may remove
only artifacts created by this run after ownership checks. Retain anything the
user changed.

The completion record contains `question`, `hypothesis`, `deadline`,
`artifact_path`, `source_revision`, `observations`, `verdict`, and
`disposition`.

Adapted from `prototype` in `mattpocock/skills` at commit
`3cca18b368ae95cdbdebbff572ccafa662551015` under the MIT License. See
`THIRD_PARTY_NOTICES.md`.
