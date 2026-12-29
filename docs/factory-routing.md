# Factory provider and model selection

Use `OCTOPUS_FACTORY_AGENT` for the four Factory decisions or override one
operation. Implementation keeps its own routing.

```sh
export OCTOPUS_FACTORY_AGENT=codex
export OCTOPUS_FACTORY_HOLDOUT_AGENT=codex:gpt-5.4
export OCTOPUS_FACTORY_SATISFACTION_AGENT=cursor-agent
```

| Operation | Override | Role in `routing.roles` |
| --- | --- | --- |
| Check specification quality | `OCTOPUS_FACTORY_QUALITY_AGENT` | `spec-quality-analyst` |
| Generate scenarios | `OCTOPUS_FACTORY_SCENARIOS_AGENT` | `qa-engineer` |
| Assess withheld scenarios | `OCTOPUS_FACTORY_HOLDOUT_AGENT` | `qa-reviewer` |
| Score satisfaction | `OCTOPUS_FACTORY_SATISFACTION_AGENT` | `evaluator` |

Operation overrides take precedence over the Factory override. The standard
execution profile then checks the role before `routing.phases.factory` in
`providers.json`. Use a provider, `provider:model` or a profile object such
as `{"provider":"openrouter","model":"openai/gpt-5.4"}`.

A selection replaces the stock list, including the second scenario generator.
Only configured alternatives from `routing.fallbackChains.factory` (or the
configured `default` chain) can follow it. For example, use
`[{"provider":"codex"}]` to retry with Codex. Without a selection the
existing order and cross-provider scenario generation stay in effect.
With the stock quality route, a capped reply or provider health refusal ends
scoring. A configured quality route can retry either through its fallback
chain. Codex quality scoring uses a read-only checkout sandbox. This setting
applies to the scoring attempt and leaves implementation permissions separate.

Factory checks `OCTO_ALLOWED_PROVIDERS` before each attempt, including
fallbacks. Choose evaluators that can inspect the checkout. Factory does
not attach a Git patch to text-only requests.
