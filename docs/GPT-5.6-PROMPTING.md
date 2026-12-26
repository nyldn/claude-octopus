# Codex Prompting (GPT-6.2 Sol, GPT-6.1 Terra, GPT-5.6 Luna)

GPT-6.2 Sol is Claude Octopus's default independent implementation and review
seat. GPT-6.1 Terra and GPT-5.6 Luna are the balanced and budget alternatives.
The file name dates from GPT-5.6 and is kept so existing links work.

## Model choice

- `gpt-6.2-sol`: difficult implementation, terminal-heavy work, edge-case
  review, and independent frontier judgment.
- `gpt-6.1-terra`: routine coding where balanced cost and capability matter.
- `gpt-5.6-luna`: mechanical changes, bulk edits, and high-volume checks.

GPT-6.2 Sol needs Codex CLI v0.171.0 or later. Existing `OCTOPUS_CODEX_MODEL` and
`providers.json` pins override these defaults.

## Prompt shape

Give Codex:

1. the concrete outcome;
2. repository constraints and files in scope;
3. acceptance tests or observable evidence;
4. explicit non-goals;
5. the required verification and handoff.

Prefer one coherent implementation owner. Use GPT-6.2 Sol as a peer to Opus when
it has a distinct role—usually implementation or independent review—not as a
duplicate voice. Keep permissions and destructive-action policy in the
harness; model choice does not authorize broader changes.

## Cross-model handoff

When Opus plans and GPT-6.2 Sol implements, pass the accepted decision, affected
paths, interfaces that must not change, and exact tests. When GPT-6.2 Sol reviews
Opus work, ask for concrete findings with file/line evidence and omit generic
style commentary.

Source: https://developers.openai.com/api/docs/guides/latest-model
