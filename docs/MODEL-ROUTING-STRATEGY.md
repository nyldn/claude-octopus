# Frontier Model Routing Strategy

Status: accepted and implemented
Decision date: 2026-07-27
Last reviewed: 2026-11-10

## Reasoning effort by cost tier

In `providers.json`, a tier target can remain a string or use an object with a
`capability` target and optional `reasoning` value. For example:

```json
"tiers": {
  "budget": {
    "codex": {"capability": "default", "reasoning": "low"},
    "claude": {"capability": "budget", "reasoning": "medium"}
  }
}
```

The target accepts the same capability or model references as the string form.
Tier effort overrides `providers.<provider>.reasoning_effort` only when the
model resolver actually selects that tier. Environment effort and role or phase
effort take precedence. Model pins, role or phase model routes, capability seats,
eval routing, frontier replacements and allowlist fallbacks keep their existing
effort behavior.
`reasoning: "auto"` leaves effort to the provider. Omitting `reasoning` keeps the
provider default. Invalid effort values or objects without a capability fail
before dispatch. Other tier value types, such as booleans, numbers and arrays,
also fail validation. Missing or null entries retain default fallback behavior.
The supported effort values and CLI compatibility checks remain
provider specific, and explicit-only model restrictions still apply.

For the text-only `anthropic-api` seat, explicit automatic effort omits
`output_config.effort` from the Messages request and uses adaptive thinking.
An omitted effort retains the seat's existing `high` fallback. Explicit
`between_tools` thinking still requires low, medium or high effort on Sonnet 5.5.

This affects seats that use the unified model and reasoning resolver, including
Codex and the generic Claude seat. Dedicated Opus seats retain their separate
phase effort policy. No default models or effort settings change until an
operator configures an object tier.

## Decision

Claude Octopus uses Opus 5.6 as its premium lead model, GPT-6.2 Sol as the
independent coding/review peer, and Sonnet 5.6 as the standard Claude seat.
Both Claude defaults need Claude Code v2.1.354 or newer in the CLI that runs the
seat. On older clients, or when Octopus detects Amazon Bedrock, the defaults are
the newest earlier Opus and Sonnet that the client supports. Octopus checks the CLI version,
not whether the account can use a model. It sees Bedrock from the environment and
Claude Code's settings files; if a wrapper script, a macOS or Windows device
policy, or another source turns it on, Octopus can select 5.6. If Bedrock cannot
use it, pin an Opus and Sonnet model that your Claude CLI and Bedrock both support.
A `claude` that runs through a version manager's shim or a relative path can change
version between folders, so it does not get the 5.6 defaults. Pin the 5.6 models or set
`OCTOPUS_CLAUDE_BIN` to the full path of the binary to use 5.6.
A Codex host does not check the Claude version and uses older defaults.
Fable 5.1 and GPT-6 Astra are cataloged but remain explicit capability
escalations. Neither is an automatic default, premium-tier target, or generic
fallback.

Fresh configurations adopt the new roster. Existing environment pins, session
overrides, and `providers.json` settings retain precedence and are not silently
rewritten.

## OpenAI GPT-5.4 and GPT-5.5 API catalog, 2026-11-29

GPT-5.4, GPT-5.4 Pro, GPT-5.5 and GPT-5.5 Pro accept text and images and
support reasoning. Each has a 1,050,000-token API context window and a
128,000-token output limit. Octopus starts with the lowest of the configured
budget, the transport ceiling and the model context, then subtracts the
output and overhead reserves.

The published dated IDs for these models share their base model's capability
and price metadata. Use a dated ID as an explicit pin to dispatch that exact
snapshot. Automatic routes use the existing base IDs.

GPT-5.5 Pro costs $30 per million input tokens and $180 per million
output tokens through 272,000 input tokens. Above that threshold, the
whole request uses $60 and $270 per million tokens, respectively. Its
Responses API route has no cached-input discount. These are standard API
estimates in USD. Codex seat access and subscription allowances depend on
the account.

Capability filters and same-provider fallback comparisons use the corrected
metadata. Default models, fallback order and explicit model and effort
selection keep their existing policy.

Sources checked November 29, 2026.
[GPT-5.4](https://developers.openai.com/api/docs/models/gpt-5.4),
[GPT-5.4 Pro](https://developers.openai.com/api/docs/models/gpt-5.4-pro),
[GPT-5.5](https://developers.openai.com/api/docs/models/gpt-5.5),
[GPT-5.5 Pro](https://developers.openai.com/api/docs/models/gpt-5.5-pro),
[OpenAI API pricing table](https://developers.openai.com/api/docs/pricing.md).

## OpenCode and OpenRouter catalog refresh, 2026-11-24

The [November 24 catalog review](MODEL-CATALOG-20261124.md) documents the
updated gateway defaults, OpenCode model limits and token prices, and how the
resolver preserves saved model choices.

## Catalog refresh, 2026-11-10

| Model ID | API context limit | Standard USD per MTok, input/output |
|---|---:|---:|
| `gpt-6.1-terra` | 1,050,000 | $1 / $5 |
| `claude-fable-5-2` | 1,000,000 | $8 / $40 |

Both models accept images and text, produce text, and support up to 128,000
output tokens. Catalog limits describe the API; each client has its own
context ceiling and account access requirements.

GPT-6.1 Terra supports `none`, `low`, `medium`, `high`, `xhigh`, and `max`
reasoning. Tool calls require Responses even at `none` effort. The Chat
Completions adapter therefore requires `--tool-policy none`. Above 272,000
input tokens, its whole-request prices become $2 input and $7.50 output per
MTok. At the threshold, standard prices apply.

Fable 5.2 is explicit-only: use a model-qualified `claude` or `claude-sdk`
seat, or an environment pin such as `OCTOPUS_OPUS_MODEL=claude-fable-5-2`.
Claude Code added this model in v2.1.321. Always-on adaptive thinking, forced
tool-choice restrictions and 30-day provider retention apply. The existing
Fable security reroute, exact-seat rejection, input ceiling, effort cap and
SDK refusal recovery also apply to 5.2. Exact SDK seats keep retries disabled.
Fable 5.1 remains the opt-in escalation target; 5.2 is not admitted to tier
escalation by this refresh.

This refresh adds choices and cost estimates. It does not rewrite saved pins,
change release defaults, or assert access to a model through a gateway. Cursor,
Copilot, OpenCode and Antigravity retain their provider-owned model lists.

Sources checked on 2026-11-10: [GPT-6.1 Terra](https://developers.openai.com/api/docs/models/gpt-6.1-terra),
[OpenAI pricing](https://developers.openai.com/api/docs/pricing),
[GPT-6 compatibility](https://developers.openai.com/api/docs/guides/latest-model),
[Fable 5.2](https://platform.claude.com/docs/en/models/fable-5-2/overview),
[Fable migration constraints](https://platform.claude.com/docs/en/models/fable-5-2/migration-guide),
and [Claude Code v2.1.321](https://github.com/anthropics/claude-code/releases/tag/v2.1.321).

## Antigravity model discovery

Set `OCTOPUS_AGY_MODEL` to an exact ID or label from `agy models`. For
`OCTOPUS_AGY_FALLBACK_MODELS`, choose only Gemini entries from that list.
Google lists Gemini Helium and Gemini Hydrogen in its
[Antigravity plan documentation](https://antigravity.google/docs/plans/).
Your plan and available capacity determine what the CLI can run. On the
separate Gemini API, [Gemini Helium](https://aistudio.google.com/docs/models/gemini-helium)
succeeds Hydrogen, and [Argon requests from existing projects](https://aistudio.google.com/docs/deprecations)
route to Carbon at Carbon rates. Use Antigravity's own catalog for CLI pins and
fallbacks.

## Catalog refresh, 2026-12-22

| Model ID | API context limit | Standard USD per MTok, input/output |
|---|---:|---:|
| `claude-opus-5-6` | 1,000,000 | $4 / $20 |
| `claude-sonnet-5-6` | 1,000,000 | $2 / $10 |

Both models are available through the Claude CLI, `claude-sdk` and
`anthropic-api` seats. The CLI needs Claude Code v2.1.354 or newer. They always
use adaptive thinking and reject `between_tools`.

They are the defaults for unpinned Claude CLI seats on supported clients. The
`anthropic-api` seat stays on Sonnet 5.5 because `between_tools` needs it, and
the `claude-sdk` default does not change. Opus 5.6 requires 30-day data
retention unless the organization is approved to use Opus 5.6 with zero data
retention; an existing agreement may not cover it. Both models are off on Enterprise plans until an administrator enables them. On
Google Cloud, Microsoft Foundry, Amazon Bedrock or a gateway, access, quota,
deployment names, data sharing, data region and fast-mode price can also differ; see
the [Claude Code 2.1.354 notes](https://code.claude.com/docs/en/changelog#2-1-354) and,
for Opus 5.6 on Google Cloud, the [data-sharing rules](https://platform.claude.com/docs/en/build-with-claude/claude-models-on-google-cloud/google-managed#data-sharing).
Octopus does not check any of this, so confirm it first or pin models you already use.
Both models have [wider safety screening](https://www.anthropic.com/claude-opus-5-6-and-sonnet-5-6#safeguards):
depending on the platform, an earlier model answers a flagged request, or it is refused.
Sonnet 5.6 returns an error if
`CLAUDE_CODE_EXTRA_BODY` sets thinking to `disabled` or `between_tools`. The 12.2.0
section of `CHANGELOG.md` lists the steps to stay on 5.5.

This refresh also corrects OpenRouter's GLM-5 and Kimi K2.5 prices and adds the
published cached-input rates for 22 Claude and OpenAI models. Earlier estimates
used one rate per provider and overstated cached-input cost for some of them.

Sources checked on 2026-12-22:
[Claude models](https://platform.claude.com/docs/en/about-claude/models/overview),
[Claude pricing](https://platform.claude.com/docs/en/about-claude/pricing),
[Opus 5.6](https://platform.claude.com/docs/en/models/opus-5-6/overview),
[Sonnet 5.6](https://platform.claude.com/docs/en/models/sonnet-5-6/overview),
[Claude Code changelog](https://code.claude.com/docs/en/changelog),
[OpenAI pricing](https://developers.openai.com/api/docs/pricing),
and [OpenRouter models](https://openrouter.ai/api/v1/models).

## Catalog refresh, 2026-09-30

The catalog includes these additional models. This refresh changes available
choices and cost estimates. The OpenAI release defaults remain in place until the separate default
migration is delivered. The October 1 Claude update selects Sonnet 5.5 only
on supported clients.

| Model ID | API context limit | Standard USD per MTok, input/output |
|---|---:|---:|
| `gpt-6.1-sol` | 1,050,000 | $2 / $10 |
| `gpt-6-sol` | 1,050,000 | $2 / $10 |
| `gpt-6-luna` | 1,050,000 | $0.10 / $0.50 |
| `claude-sonnet-5-5` | 1,000,000 | $2 / $10 |

The three OpenAI models apply 2x input and 1.5x output prices to the whole
request when input exceeds 272,000 tokens. At exactly 272,000, standard prices
apply. These are API model limits, not a promise of the same effective context
in Codex. Dispatch also applies the configured transport context ceiling.
Use the client's model list to confirm account access before pinning a model.

GPT-6.1 Sol accepts `low`, `medium`, `high`, `xhigh`, and `max` reasoning.
It rejects `none` and `minimal`. Tool calling requires Responses. The
Chat Completions adapter therefore allows GPT-6.1 Sol only with
`--tool-policy none`. GPT-6 Sol and GPT-6 Luna can use that adapter's tools
only with explicit `--reasoning-effort none`; use Codex for reasoning with
tools. Claude Code added Sonnet 5.5 in v2.1.284. Older clients can keep
their existing Sonnet pin.

Octopus accepts `ultra` through `OCTOPUS_CODEX_REASONING` or the shared
`OCTOPUS_REASONING_LEVEL` setting and passes it unchanged to Codex. Select a
model that supports that effort in the installed client's model list.
Claude seats map `ultra` to `max`. OpenAI-compatible seats map `xhigh`, `max`,
and `ultra` to `high` for compatibility with gateways.
OpenRouter `:nitro` and `:floor` routing suffixes retain the base model's
capability and standard-price estimates. Actual gateway prices can differ.

Sources checked on 2026-09-30: [GPT-6.1 Sol](https://developers.openai.com/api/docs/models/gpt-6.1-sol),
[GPT-6 Sol](https://developers.openai.com/api/docs/models/gpt-6-sol),
[GPT-6 Luna](https://developers.openai.com/api/docs/models/gpt-6-luna),
[GPT-6 migration rules](https://developers.openai.com/api/docs/guides/latest-model),
[Sonnet 5.5](https://platform.claude.com/docs/en/models/sonnet-5-5/overview), and
[Claude Code release history](https://github.com/anthropics/claude-code/blob/main/CHANGELOG.md).

## Sonnet 5.5 API thinking, 2026-10-01

The explicit `anthropic-api` text seat uses the Messages API at
`https://api.anthropic.com/v1/messages`. Its Sonnet 5.5 default is high effort
and `thinking: {"type": "between_tools"}`. It has no tools, so this mode
returns text without up-front thinking. Automatic mode uses adaptive thinking
for `xhigh` and `max`, and for every other supported model. An explicit `between_tools` setting
with either effort or a different model fails before HTTP. Existing Claude
CLI and `claude-sdk` seats keep their execution behavior and credentials.

The seat requires an explicit `ANTHROPIC_API_KEY` and Python 3. It accepts
planning, research synthesis, and review of supplied text. It rejects
implementation, debugger, verifier, release, and unspecified roles. It cannot
inspect a checkout, browse, execute tests, or run coding tools. Requests are
single-turn; there is no tool loop or stored conversation to rewrite.

`OCTOPUS_ANTHROPIC_API_MODEL` or `providers.json` can select Sonnet 5.6, Sonnet
5.5, Opus 5.6, or Opus 5.5. Effort uses the existing role, phase, and provider reasoning precedence,
including `OCTOPUS_ANTHROPIC_API_REASONING`. Thinking accepts `auto`,
`adaptive`, or `between_tools` through `OCTOPUS_ANTHROPIC_API_THINKING`.
The request has no sampling overrides, beta headers, or forced tool choice.
Response parsing selects text blocks by type and leaves thinking blocks out
of the answer. Refusal, truncation, empty output, and unexpected tool calls
fail without switching models or retrying. The timeout defaults to 120 seconds
and output allowance to 8,192 tokens, including thinking; both are bounded.

Claude Code 2.1.286 does not expose `between_tools`. Its saved thinking toggle
and `MAX_THINKING_TOKENS=0` have no effect on Sonnet 5.5. The documented Agent
SDK thinking type also lacks `between_tools`. This API option applies only to
`anthropic-api`; passing API JSON as a CLI flag would not enable it.

Sources checked on 2026-10-01: [migration guide](https://platform.claude.com/docs/en/models/sonnet-5-5/migration-guide#turn-off-up-front-thinking),
[Claude Code model settings](https://code.claude.com/docs/en/model-config#extended-thinking),
and [Agent SDK thinking types](https://code.claude.com/docs/en/agent-sdk/python#thinkingconfig).

## Roster

| Model | Default job | Standard price per MTok (input/output) |
|---|---|---:|
| Claude Opus 5.6 | architecture, planning, security reasoning, final judgment | $4 / $20 |
| Claude Opus 5.5 | premium lead on Claude Code v2.1.280+ when Octopus does not select 5.6, or when pinned | $4 / $20 |
| Claude Opus 5 | premium lead when Opus 5.5 is unavailable; Fable security and refusal fallback | $5 / $25 |
| GPT-6.2 Sol | implementation, terminal work, independent code review (Codex CLI v0.171.0+) | $2 / $10 |
| GPT-6.1 Terra | balanced Codex alternative | $1 / $5 |
| GPT-5.6 Luna | budget Codex alternative | $0.20 / $1.20 |
| Claude Sonnet 5.6 | standard Claude orchestration and synthesis on supported clients | $2 / $10 |
| Claude Sonnet 5.5 | standard Claude seat on Claude Code v2.1.284+ when Octopus does not select 5.6, or when pinned | $2 / $10 |
| Claude Sonnet 5 | standard Claude seat on clients older than v2.1.284 | $2 / $10 |
| Claude Haiku 4.5 | budget Claude work | $1 / $5 |
| Claude Haiku 5.5 | opt-in budget pin for classification, extraction and short tool tasks | $0.10 / $0.50 through 100K input; $0.50 / $2.50 above 100K |
| Claude Fable 5.1 | opt-in judgment-class escalation, at most one automatic escalation per run | $10 / $50 |
| GPT-6 Astra | opt-in OpenAI-family escalation after Sol fails a hard acceptance test | $10 / $50 |

Opus 5 and Fable 5.1 are both Anthropic-family models. GPT-6.2 Sol and Astra are
both OpenAI-family models. Agreement within either pair does not count as
independent provider diversity.

### Haiku 5.5 saved pins

`/octo:model-config set claude.budget claude-haiku-5-5` selects Haiku 5.5 for
the existing budget capability. The shipped budget default stays on Haiku 4.5.
Select budget routing with `/octo:model-config cost-mode budget` to use that
capability. New configurations use the `standard` cost mode.
An explicit `OCTOPUS_CLAUDE_MODEL` or native `CLAUDE_MODEL` session choice takes
precedence over the saved budget pin. Removing that override restores the pin.
Use Claude Code v2.1.293 or later and confirm account access separately. This
catalog addition does not extend the `anthropic-api` adapter's model allowlist.

Haiku 5.5 accepts text and images, tools and structured output with 1M context
and 128K maximum output. It supports adaptive thinking and `low`, `medium`,
`high`, `xhigh` and `max` effort. Its API and Claude Code default is `medium`;
an explicit Octopus effort still applies. Disabled thinking is accepted at low,
medium or high effort; xhigh and max require adaptive thinking. Changing effort
mid-conversation also requires adaptive thinking. Start with medium for bounded agent
tasks. Use low for short tasks whose results can be checked; the provider warns
that low effort can skip searches or verification in long agent prompts. Raise
effort or use the existing stronger-model route when acceptance checks fail,
with a bounded retry. No local capability or latency benchmark is claimed.

Prices are USD per million tokens. Above 100,000 input tokens, both input and
output use the higher tariff for the whole request. Cache reads are $0.01/$0.05,
five-minute writes $0.125/$0.625 and one-hour writes $0.20/$1 for the two prompt
sizes. Batch input/output has a 50% discount. The standard estimates do not
model cache or batch discounts, gateway surcharges or subscription allowances.
Thinking counts toward output. The newer tokenizer can increase token counts,
so compare total task cost, including retries, rather than price alone.

Sources rechecked 2026-11-08: [model specifications and tariff](https://platform.claude.com/docs/en/models/haiku-5-5/overview),
[effort guidance](https://platform.claude.com/docs/en/build-with-claude/effort),
[migration constraints](https://platform.claude.com/docs/en/models/haiku-5-5/migration-guide),
and [Claude Code version and model selection](https://code.claude.com/docs/en/model-config).

### Expensive-model admission

Fable 5.1 earns a seat for ambiguous architecture, difficult product or API
tradeoffs, long-horizon planning, and final arbitration when the current Opus lead has not met
the acceptance criteria. The `escalate` policies can admit one such dispatch
per run; direct pins remain the user's responsibility.

Astra is for a bounded, high-value OpenAI-family escalation after GPT-6.2 Sol
has failed a difficult acceptance test or a checked-in eval demonstrates a
material gain. Use an exact `codex:gpt-6-astra` seat, a provider-wide
`OCTOPUS_CODEX_MODEL=gpt-6-astra` pin, or configure the Premium tier's bounded
judgment escalation with `/octo:model-config tier premium codex gpt-6-astra`.
The bounded path keeps Sol as the normal seat and requires an
`OCTOPUS_MAX_COST_USD` ceiling that covers the projected list-price usage for
the prompt. Do not add Astra to routine implementation,
review fleets, councils, security passes, literal tier defaults, or fallback
chains. Its rollout is limited, and inputs above 272K tokens trigger OpenAI's
long-context multipliers for the whole request.

GPT-6.2 Sol is the Codex default and needs Codex CLI 0.171.0 or later. An
older CLI fails closed with an upgrade message. Codex replaced GPT-5.6 Sol
and Terra with GPT-6.2 Sol and GPT-6.1 Terra and retires the old models on
2026-12-23. Saved GPT-5.6 Sol and Terra defaults migrate to the replacements.
`codex:gpt-6.2-astra` remains an explicit seat for a difficult decision or a
failed acceptance check that merits a second pass. The bundled Codex catalog
starts both at `low` effort when the caller leaves effort unset. Octopus
continues to honor applicable explicit effort and model settings. Astra stays
out of automatic routes, fallback chains, and bounded escalation targets.

The OpenAI standard API input, cached-input and output rates per million
tokens are $2/$0.10/$10 for Sol and $8/$0.40/$40 for Astra. Above 272K input
tokens, input and cache rates double and output costs 1.5 times as much for
the whole request. Octopus estimates standard uncached input and output.
Codex subscription allowances and other processing tiers use separate billing.
Sources checked 2026-11-26 include the
[Codex CLI release](https://github.com/openai/codex/releases/tag/rust-v0.171.0),
[Sol API reference](https://developers.openai.com/api/docs/models/gpt-6.2-sol)
and [Astra API reference](https://developers.openai.com/api/docs/models/gpt-6.2-astra).

`codex:gpt-6.3-astra` is a second explicit Astra seat. It needs Codex CLI
0.177.3 or later and costs $8/$0.40/$40 per million input, cached-input and
output tokens, with the same 272K whole-request rule. Codex 0.177.3 made it
the bundled Codex default, but Octopus keeps GPT-6.2 Sol as its default and
leaves GPT-6.3 Astra out of automatic routes, fallback chains, and bounded
escalation targets. OpenAI shut down `o3` and `o3-pro` on 2026-12-11; they,
`o3-mini`, `gpt-5.2-codex` and `gpt-5.1-codex-max` remain only as explicit
legacy pins with historical cost estimates. Claude Opus 4.6 and Sonnet 4.6
have a 1M-token context at standard pricing on the native transport.
Sources checked 2026-12-14 include the
[Codex CLI release](https://github.com/openai/codex/releases/tag/rust-v0.177.3),
[GPT-6.3 Astra API reference](https://developers.openai.com/api/docs/models/gpt-6.3-astra)
and [OpenAI deprecations](https://developers.openai.com/api/docs/deprecations).

## Routing rules

1. Start generic, mergeable work with one capable owner.
2. Add another model only for a distinct job: research, implementation,
   adversarial review, security review, or final verification.
3. Explicit debate, council, squeeze, and multi-model commands still fan out
   because disagreement is their intended output.
4. Model choice never changes permissions, repository rules, or quality gates.
5. User and project configuration always beats release defaults.

### Native Claude model overrides

For Claude seats, `OCTOPUS_CLAUDE_MODEL` takes precedence over the inherited
`CLAUDE_MODEL`. Both environment pins bypass the process-local and shared
session model caches. Removing a pin restores the configured route or default.

The native `CLAUDE_MODEL` pin intentionally precedes session configuration,
`routing.roles`, and phase routes. A verifier explicitly routed to Opus still
uses Sonnet if the host exports `CLAUDE_MODEL=claude-sonnet-5`. Unset
`CLAUDE_MODEL` when per-role Claude model routing must determine the seat.
The native pin does not affect Codex or other providers.

### Automatic Premium peer check

Premium single-owner routes automatically add one independent peer check after
the owner has produced a result. The root workflow owns this decision, so
nested provider seats do not start more peer calls. Budget and Standard routes
keep the single-owner path unless the user explicitly chooses an existing
multi-model workflow.

The automatic check normally pairs an OpenAI-family owner with an Anthropic
peer, or an Anthropic owner with GPT-6.2 Sol. It requires different canonical
providers and known model families before it reports independent coverage.
Unknown, gateway-only, same-family, or unavailable peers are reported as
incomplete coverage. Fable 5.1 and GPT-6 Astra remain explicit escalations and
are not added automatically.

The check is skipped for quick/direct work, setup/status, image and research
routes, and workflows that already own review, council, debate, crossfire,
parallel, or full-review behavior. Use
`OCTOPUS_PREMIUM_PEER_CHECK=off` to disable this automatic addition. A peer
response is advisory, and only a captured terminal result can be
reported as reviewed.

### Contextual review seat overrides

The contextual code-review pipeline supports explicit model-qualified seat identities
using the same `provider:model` convention as the design-review ceremony. These
overrides are useful when a curated lineup must preserve semantic roles across
providers instead of inheriting the review fleet's provider defaults:

| Review seat | Environment override |
|---|---|
| Logic | `OCTOPUS_REVIEW_LOGIC_AGENT` |
| Security | `OCTOPUS_REVIEW_SECURITY_AGENT` |
| Architecture | `OCTOPUS_REVIEW_ARCHITECTURE_AGENT` |
| CVE research | `OCTOPUS_REVIEW_CVE_AGENT` |
| Diversity / independent perspective | `OCTOPUS_REVIEW_DIVERSITY_AGENT` |
| Verifier | `OCTOPUS_REVIEW_VERIFIER_AGENT` |
| Debater | `OCTOPUS_REVIEW_DEBATER_AGENT` |
| Synthesizer | `OCTOPUS_REVIEW_SYNTHESIZER_AGENT` |

For example, `OCTOPUS_REVIEW_SYNTHESIZER_AGENT=commandcode:thinkingmachines/inkling-small`
keeps the synthesis seat on that exact provider and model. Registered aliases
such as `command-code` and `anthropic` are accepted at the configuration boundary
and normalized to executable provider names.

Each seat override must contain both a provider and a model. Blank values,
provider-only values, unsafe whitespace, unknown providers, and models blocked by
the provider's model restriction are rejected. Exact seat overrides never use a
restriction-service fallback because that would run a different model than the
one requested. Update the seat or its model allowlist instead. The Fable 5
security guard follows the same rule: an exact Fable pin on a security seat is
rejected rather than rerouted to another model.

Review lifecycle records and the final provider report keep the canonical
provider and exact model as separate fields, so two models served by one
provider remain distinct. Legacy provider-only status records are still read.

Provider admission still applies independently. A seat fails closed when its
provider is not admitted by the active provider allowlist.
`OCTOPUS_REVIEW_SINGLE_PROVIDER` remains the global compatibility override and
takes precedence over individual seat overrides. Run `octopus fleet review` to
inspect the effective logic, security, architecture, CVE, diversity, verifier,
debater, and synthesizer seats before starting a review.

Round-1 seat overrides are additive when their semantic role is absent from the
configured review fleet; unconfigured seats retain the existing fleet behavior.

## Eval-backed routing in v10

V10 exposes deterministic routing decisions through
`octo_route_task_class` and `octo_route_decision`. These functions do not call
providers or inspect host authentication. Their checked-in oracle is
`data/routing/v10-eval-cases.json`, so policy changes require a reviewable test
case rather than an opaque runtime heuristic.

Set `routing.policy` to `"eval"` in `providers.json`, or use the
`OCTOPUS_ROUTING_POLICY=eval` session override, to apply the evaluated task
class when no higher-precedence model route exists. The model resolver
considers the task class only after environment pins, session overrides, role
and phase routes, and provider role defaults; it is more specific than generic
capability, cost-tier, and release defaults:

| Task class | Codex seat | Claude seat |
|---|---|---|
| Mechanical | GPT-5.6 Luna | Haiku 4.5 |
| Balanced | GPT-6.1 Terra | current supported Sonnet |
| Premium | GPT-6.2 Sol | Opus 5.6, with Opus 5.5 and Opus 5 fallbacks |
| Review or security | GPT-6.2 Sol | Opus 5.6, with Opus 5.5 and Opus 5 fallbacks |

The policy and task class are part of the model-cache key. A mechanical result
therefore cannot be reused for a later premium seat. Routing decisions report a
reason such as `eval-mechanical`, `user-pin`, `project-route`, or
`cross-vendor-verifier`.

Independent verification is a vendor-family property, not a model-name
comparison. Opus and Fable are both Anthropic-family models. If Fable or Opus
authored a result that requires independent verification, the evaluated route
selects a non-Anthropic verifier. An explicit same-family verifier pin is still
honored, but coverage is marked `degraded-same-family`.

Role defaults:

- `architect`, `strategist`, `security-reviewer`, `implementer-heavy`: current
  Opus, preferring Opus 5.6 on Claude Code v2.1.354+, Opus 5.5 on v2.1.280+ and
  Opus 5 on v2.1.219+.
- `implementer`, `code-reviewer`: GPT-6.2 Sol.
- `synthesizer`: current Sonnet, preferring Sonnet 5.6 on Claude Code v2.1.354+, Sonnet 5.5 on v2.1.284+ and Sonnet 5 on v2.1.197+.
- `researcher`: Antigravity, retaining an independent research role.

## Fallbacks

Dispatch fallback policy is configuration-driven. The built-in `default` chain
tries these routing roles after the workflow's preferred agent fails:

1. `code-reviewer`
2. `implementer-heavy`
3. `architect`

Each role resolves through the existing `routing.roles` table, so the fallback
chain does not hard-code a provider or model. A user can replace the chain in
`~/.claude-octopus/config/providers.json`:

```json
{
  "routing": {
    "fallbackChains": {
      "default": [
        { "role": "code-reviewer" },
        { "role": "implementer-heavy" },
        { "role": "architect" }
      ]
    }
  }
}
```

Candidates may also use explicit `{ "provider": "...", "model": "..." }`
objects when pinning is required, but role-based candidates are preferred.
`run_agent_sync_fallback_chain` applies the same ordered chain to process
failures, empty output, and caller-defined semantic/protocol validation
failures. The task's semantic role and phase remain unchanged while the routing
candidate changes. Exhausting the chain fails closed.

Invalid JSON, unknown roles, malformed candidates, and incorrect chain types
stop fallback dispatch. Provider aliases are canonicalized, equivalent attempts
are deduplicated, and session model overrides retain precedence over role
defaults.

The existing model-version fallbacks below are separate: they resolve a model
within a provider family rather than selecting a different dispatch candidate.

- Opus: Opus 5.6 → Opus 5.5 → Opus 5 → Opus 4.8 → Opus 4.7 → Opus 4.6.
- Sonnet: Sonnet 5.6 → Sonnet 5.5 → Sonnet 5 → Sonnet 4.6.
- Fable 5/5.1 refusal and security fallback: Opus 5, overridable with
  `OCTOPUS_FABLE5_FALLBACK_MODEL`.
- Fable input gate: 524,288 bytes by default, overridable with
  `OCTOPUS_FABLE5_MAX_INPUT_BYTES`. An oversized prompt falls back before any
  Fable provider command is invoked and does not consume the run's single
  Fable escalation seat.
- Fable 5.1 effort is capped at `high` by default. A bounded high-value run can
  raise the cap with `OCTOPUS_FABLE5_MAX_EFFORT=xhigh|max` without disabling
  the security, input, or refusal guards.
- GPT-5.6 requires Codex CLI v0.144.0 or newer.
- GPT-6 Astra requires Codex CLI v0.153.1 or newer. Unknown versions fail
  closed. The generic OpenAI-compatible adapter blocks Astra tool use because
  that adapter uses Chat Completions; use Codex CLI for tool-enabled work.

Every Fable dispatch decision is written to the v10 run event ledger with the
requested model, resolved model, prompt bytes, phase, role, and reason. The
single escalation claim is atomic in the durable run directory, so sibling
subprocesses cannot each spend a premium seat.

## Bounded orchestration experiments

The checked-in audit corpus replays known failures without calling a provider:

```bash
./scripts/helpers/replay-contract-evals.sh
```

New corpus entries must be sanitized, deterministic, and tied to the production
contract that owns the failure. Keep a held-out set when comparing review
strategies. Do not tune a strategy against every case used to score it.

The first supported comparison is one owner plus one known-family independent
verifier against a larger council. The input names the held-out
`ground_truth_finding_ids` once, then records each run with its validated
findings, whether each finding reached the result, reviewer identities, elapsed
time, tokens, and cost. Score the run offline:

```bash
./scripts/helpers/score-review-fleet.py experiment-runs.json
```

The scorer reports unique validated findings, validated-finding recall,
unresolved single-reviewer findings, latency, tokens, and cost. Agreement count
is deliberately absent. Keep the experiment opt-in until held-out results show
that the extra seats find enough additional defects to justify their time and
cost.

An Astra trial has stricter admission. Before the run, name the acceptance
criterion that Sol failed and retain that result as evidence. Use an exact
`codex:gpt-6-astra` seat for a one-off trial, or configure the Premium tier's
bounded judgment escalation after a repeatable gain is established. Both paths
need a per-run `OCTOPUS_MAX_COST_USD` ceiling that covers the projected
list-price usage for the prompt. Do not persist Astra as a provider
default, literal tier route, council seat, review-fleet seat, or fallback.

## API cost estimates

Standard API estimates apply OpenAI's whole-request long-context tariff above
272,000 input tokens: 2x input and 1.5x output. This applies to GPT-5.6 and its
Sol, Terra and Luna IDs, GPT-5.5, GPT-5.4 and GPT-5.4 Pro, as well as the
catalogued GPT-6 models. Exactly 272,000 input tokens retains the base tariff.
The shared pricing table drives reservation, completion and standalone metrics.
Cached-token costs remain unknown when the ledger lacks a verified cache tariff.
Provider billing overrides take precedence over model rates and request-size rules.

These are list-price estimates. Subscription allowances, account entitlement,
batch discounts, fast modes, regional premiums and gateway-selected tariffs
need their own billing evidence. A zero per-call subscription accounting estimate
does not mean that the service or selected model is free. In particular,
[Cursor's X Subscription](https://cursor.com/docs/models-and-pricing) charges
third-party models against prepaid credit at API list prices; its included pool
covers Cursor models. [Legacy Pro, Pro+, Ultra and Teams plans](https://cursor.com/docs/account/pricing/legacy-cursor-plans)
include an Other Models pool for third-party usage. When enabled, on-demand
usage beyond that pool is billed in arrears. Octopus's existing zero Cursor estimate cannot
establish a remaining allowance or the price of a paid third-party run.

Tariff sources checked on 2026-11-15:
[Sol](https://developers.openai.com/api/docs/models/gpt-5.6-sol),
[Terra](https://developers.openai.com/api/docs/models/gpt-5.6-terra),
[Luna](https://developers.openai.com/api/docs/models/gpt-5.6-luna),
[GPT-5.5](https://developers.openai.com/api/docs/models/gpt-5.5),
[GPT-5.4](https://developers.openai.com/api/docs/models/gpt-5.4), and
[GPT-5.4 Pro](https://developers.openai.com/api/docs/models/gpt-5.4-pro).

## Prompt policy

For current Opus and Sonnet models, prompts should state the goal, relevant context,
boundaries, reasons for unusual constraints, and checkable acceptance criteria.
Avoid duplicated reminders, all-caps emphasis without a real compliance need,
token countdowns, and requests to reveal hidden reasoning. The runtime policy
block is `skills/blocks/frontier-model-routing.md`; Fable-specific constraints
remain in `skills/blocks/fable5-prompting.md`.

## Sources

- Claude Fable 5.1 overview:
  https://platform.claude.com/docs/en/models/fable-5-1/overview
- Anthropic model selection:
  https://platform.claude.com/docs/en/about-claude/models/choosing-a-model
- Opus 5 prompting:
  https://platform.claude.com/docs/en/build-with-claude/prompt-engineering/prompting-claude-opus-5
- Claude Code v2.1.219:
  https://github.com/anthropics/claude-code/releases/tag/v2.1.219
- GPT-5.6 model guide:
  https://developers.openai.com/api/docs/guides/latest-model
- GPT-6 Astra model reference:
  https://developers.openai.com/api/docs/models/gpt-6-astra
