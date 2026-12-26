# Frontier Model Routing

Apply this policy whenever a workflow chooses models or authors prompts for
Opus 5.6, Opus 5.5, Fable 5.1, Sonnet 5.6, GPT-6.2 Sol and the other Codex
seats, or GPT-6 Astra.

## Default roster

- **Opus 5.6 is the premium lead** (Opus 5.5 or 5 on Claude Code before v2.1.354).
  Use it for ambiguous architecture, planning,
  security reasoning, product tradeoffs, and final judgment. Run at `high`
  effort by default. Raise effort only for a bounded step whose difficulty
  justifies the extra time and cost.
- **GPT-6.2 Sol is the independent coding peer** (Codex CLI v0.171.0+). Use it for
  implementation, terminal-heavy work, edge-case review, and a second opinion
  where vendor diversity matters. GPT-6.1 Terra and GPT-5.6 Luna are the balanced
  and budget alternatives.
- **Sonnet 5.6 is the standard Claude seat** (Sonnet 5.5 or 5 on older clients). Use it for synthesis, routine
  orchestration, and work that benefits from Claude behavior without premium
  Opus cost. Haiku 4.5 is the budget Claude seat.
- **Fable 5.1 is an opt-in escalation, not a default.** Use it for judgment-class
  work only when the expected gain justifies its $10/$50 per-MTok price. Apply
  `codex-skills/blocks/fable5-prompting.md` and never count Fable plus Opus as
  provider diversity.
- **GPT-6 Astra is an explicit-only OpenAI escalation.** Use it for one bounded,
  high-value pass after GPT-6.2 Sol fails a hard acceptance test. Do not use it
  for routine implementation, broad review fleets, councils, or fallbacks, and
  do not count Astra plus another GPT model as provider diversity.
- **Other providers need a distinct job.** Use Antigravity or Perplexity for
  research, local/included seats for mechanical work, and specialized models
  only when their capability changes the expected result.

## When a model falls short

Use these starting points only after a model has fallen short on the task, or
when a plan needs challenging. They come from public benchmarks reviewed
December 22 to 25, 2026, cover only the versions named, and have not been measured
in Octopus workflows. Explicit model and effort choices, configured limits, and results from
your own work come first. They do not change any automatic default.

- **Step up a model instead of maxing out the smaller one.** Prefer Sonnet 5.6 at
  `low` over Haiku 5.5 at `max`, Opus 5.6 at `low` over Sonnet 5.6 at `xhigh` or
  `max`, and GPT-6.2 Sol at `low` over GPT-6 Luna at `max`.
- **Raise Sol before moving to Astra.** Take GPT-6.2 Sol as far as `max` first. If
  that is not enough and the user has approved Astra, use GPT-6.3 Astra at `high`,
  not `low`. This evidence does not cover GPT-6 Astra.
- **Challenge a plan or premise with Gemini 4 Neon** at `xhigh`, when the
  Antigravity seat offers it. Otherwise use Opus 5.6 or Sonnet 5.6. GPT-6.2 Sol,
  and GPT-6.3 Astra at `low`, were among the weakest at this. Check each objection before
  acting on it, because the benchmark does not test sound plans.

Sources: [CursorBench 4.1](https://cursor.com/cursorbench),
[FrontierCode 2.0](https://cognition.com/frontiercode),
[Artificial Analysis](https://artificialanalysis.ai/agents/coding-agents), and
[BullshitBench V2](https://github.com/petergpt/bullshit-benchmark).

## One owner before a council

Start generic, mergeable work with one capable owner. Add another model when it
has a distinct responsibility: research, implementation, adversarial review,
security review, or final verification. Explicit debate, council, squeeze, and
multi-model commands still fan out because disagreement is their product.

Do not create multiple agents that will make the same edits or answer the same
question merely to increase model count. Anthropic-family agreement is not an
independent cross-provider check.

## Prompt shape

For current Opus and Sonnet models, state the goal, important context, boundaries, and
checkable acceptance criteria. Explain the reason behind unusual constraints.
Avoid duplicated reminders, performative all-caps emphasis, token countdowns,
and instructions to reveal hidden reasoning. Ask for a concise rationale,
evidence, or decision record instead.

Let the harness own permissions, tool access, context limits, and model
selection. A model upgrade must never broaden write authority, skip repository
quality gates, or override an explicit user/config pin.

## Resolution precedence

Existing configuration is authoritative:

1. explicit environment or session override;
2. role/phase route in `providers.json`;
3. cost tier;
4. current-model fallback.

Fresh configurations use the version-gated Opus and Sonnet defaults and the current GPT defaults. Fable 5.1 and
GPT-6 Astra remain outside every built-in default and fallback. Existing
configurations are not silently rewritten to those models.
