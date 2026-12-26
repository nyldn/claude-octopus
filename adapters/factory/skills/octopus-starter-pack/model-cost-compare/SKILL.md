---
name: model-cost-compare
description: "Starter: compare model costs for a described task — maps task shape to the cheapest adequate seat and shows the price spread"
disable-model-invocation: true
---

> **Host: Portable Agent Skill** — Follow `../../../portable/OCTOPUS.md` (package root `portable/OCTOPUS.md`) and `../../blocks/portable-host-adapter.md` for full runtime root discovery, host tool mappings, and hook-free safety rules.
> Resolve and `export OCTO_ROOT` to a verified Octopus runtime containing executable `scripts/orchestrate.sh` and required helpers (such as `scripts/helpers/check-providers.sh`) before calling any `${OCTO_ROOT}` path; do not infer the root from the project directory or claim unavailable providers/checks ran.

> Portable skill identifier: `model-cost-compare`. Code-fenced Claude command examples are reference text, not literal host shell commands.


# Model Cost Comparison (Starter Pack)

Answer "which model should I use for this, and what will it cost?" with numbers instead of vibes.

## When to use

The user describes a task (bulk refactor, deep review, quick lookup, long-context analysis) and wants the cheapest seat that is still adequate.

## Steps

1. **Classify the task.** Bucket it: mechanical (rename, format), standard coding, hard reasoning (architecture, security review), long-context (>200K tokens input), or web research.
2. **Estimate volume.** Rough input/output token estimate from the described scope (files touched × average size; state the assumption).
3. **Price the roster.** Using the cost table in CLAUDE.md ($/MTok input/output), compute the estimated cost for each plausible seat: Claude Opus 5.6 or 5.5 (4/20 USD), Claude Opus 5, 4.8, 4.7 or 4.6 (5/25 USD), Claude Sonnet 5.6, 5.5 or 5 (2/10 USD), Fable 5.1 (10/50 USD, 1M context, explicit-only), Codex GPT-6.2 Sol (2/10 USD), GPT-6.1 Terra (1/5 USD), GPT-5.6 Luna (0.20/1.20 USD), GPT-6 Astra (10/50 USD, explicit-only), Perplexity Sonar Pro (3/15 USD), and the included-cost seats (agy, copilot, ollama, cursor-agent) at 0 USD. For requests to any GPT seat above 272K input tokens, apply 2x input and 1.5x output pricing to the full request.
4. **Recommend one seat.** Pick the cheapest adequate option and defend it in two sentences. Mechanical work goes to included or budget seats; hard reasoning justifies the current Opus default at `high` effort; only a bounded judgment-class call (ambiguous architecture, API design, product tradeoffs) justifies Fable 5.1 at 10/50 USD per MTok.
5. **Check risk surfaces.** Regardless of the classification, escalate specifically to the Opus seat that Octopus resolves—an `OCTOPUS_OPUS_MODEL` or saved Opus pin (`providers.claude.opus` set to `claude-opus-5` does not count, because setup wrote it; `opus_model` does), otherwise Opus 5.6 on Claude Code v2.1.354+ (except on detected Amazon Bedrock setups, including Mantle, when `claude` runs through a relative path or a version manager's shim, or when the version of `OCTOPUS_CLAUDE_BIN` cannot be read), Opus 5.5 on v2.1.280+, Opus 5 on v2.1.219+, Opus 4.8 on v2.1.154+, Opus 4.7 on v2.1.111+, otherwise Opus 4.6 (the version of `OCTOPUS_CLAUDE_BIN` counts when it names another executable)—when the task touches API or schema contracts, security-sensitive code or CI configuration, release artifacts, user-facing UI, a new module, or a breaking change. If the pin is a Fable model and `OCTOPUS_FABLE5_MODE` is not `off`, send security-sensitive work, with a security role, to `OCTOPUS_FABLE5_FALLBACK_MODEL` (default Opus 5). An `OCTOPUS_CLAUDE_ALLOWED_MODELS` list can still replace the model at dispatch; name the permitted one. If security work would still end up on Fable, say to turn rerouting on, change the list, or select a non-Fable model. Fable 5.1 remains limited to bounded judgment-class calls and is never the security-audit seat. Astra is also explicit-only and does not provide independence from GPT-5.6. Cheap-seat agreement never settles a judgment-class decision.
6. **Show the spread.** A three-row table: recommended seat, one cheaper-but-riskier option, one premium option, each with estimated dollars for this task.

## Guardrails

- Never recommend Fable 5.1, Astra, or fast-mode Opus by default; these premium seats are opt-in only.
- Never recommend Fable 5.1 for security audits; its safety classifiers can refuse offensive-security phrasing. When Fable is pinned and `OCTOPUS_FABLE5_MODE` is not `off`, a dispatch whose role, agent, or phase contains `security`, `squeeze`, `red-team`, or `redteam` goes to `OCTOPUS_FABLE5_FALLBACK_MODEL` (default Opus 5; see `../../blocks/fable5-prompting.md`). An exact seat such as `claude-opus:claude-fable-5-1` is rejected instead, so choose a non-Fable seat.
- If the estimate exceeds 1 USD, say so explicitly before any dispatch happens.
