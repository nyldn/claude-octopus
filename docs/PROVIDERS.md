# Provider Wiring Map

Named OpenAI-compatible presets use their own endpoint and credential name.
The generic slot's `OPENAI_COMPAT_BASE_URL` and `OPENAI_COMPAT_API_KEY_ENV`
do not override them, including when the helper is invoked directly. Explicit
`--base-url` and `--api-key-env` arguments still override a preset.

Provider Registry 2.0 owns shared identity and runtime policy. Adding or
modifying a provider starts with two parity-enforced rows in
`scripts/lib/provider-registry.sh`; provider-specific command, model, auth, and
environment adapters remain explicit. Line numbers below are anchors, not
contracts; re-grep before editing.

## Terms used in routing and review

| Term | Meaning |
|---|---|
| provider | Executable or API transport; it does not prove model family |
| model | Requested or resolved model identity, with its source stated |
| installed | A binary was found; login and access remain unproven |
| authenticated | Credential or session evidence; model entitlement remains separate |
| entitlement | Account access to a service or model, when established |
| readiness | Timestamped local check with reason and remediation |
| billing mode | `subscription`, `api`, `local`, `mixed`, or `unknown`; installation does not establish it |
| quota | Remaining allowance from an authoritative source |
| seat | Requested reviewer job, not a completed contribution |
| contribution | Received artifact with provenance and grounding status |
| vote | Admissible judgment after contribution validation |

Registry `cost_class=bundled` is routing metadata, not proof of the user's account
billing. Two provider transports can expose the same model family, so transport
count is not independence evidence. Keep an unknown model family unknown.

The original five-column row is a public compatibility contract:

```text
id|aliases|command|organization|capabilities
```

The keyed runtime row must use the same canonical ID and supplies auth mode,
health and detection handlers, model environment, default resolver, safe
context budget, cost class, sandbox class, and independence organization. The
registry governance test fails when the two inventories differ or a required
field is invalid.

After resolution, synchronous and background runners consume the same immutable
dispatch plan. The plan records canonical provider and model identity, selection
source, canonical project and plugin roots, argv, credential names, tool policy,
input and reserve budgets, deadline, and billing mode. It never records
credential values. Add provider-specific command and authentication logic before
the plan boundary instead of rebuilding policy in a runner.

Context admission uses the smallest configured, catalogued-model, and effective
transport limit, then deducts output and system/tool reserves. A broad provider
limit must not raise a smaller exact-model limit.

MCP loads provider environment names from `config/provider-env-allowlist.json`.
Add a provider's credential and transport names there, then test the adapter.
The host adapter passes the approved
names to the orchestrator; the dispatch plan still narrows each provider child
to the credential selected for that seat. A custom OpenAI-compatible key named
by `OPENAI_COMPAT_API_KEY_ENV` is forwarded automatically. Other custom
provider keys require a comma-separated `OCTOPUS_CREDENTIAL_ENV_NAMES` list;
names must end in `API_KEY`, `TOKEN`, `CREDENTIAL`, or `CREDENTIALS`.

## Explicit custom presets in the tool-loop helper

The helper accepts `--custom-provider NAME` for an entry in
`~/.claude-octopus/config/providers.json`, or the file selected by
`OCTOPUS_PROVIDERS_CONFIG`. This is an explicit helper interface. Entries do
not yet register `<name>-agent` executors, automatic routing, readiness,
council seats, MCP credential forwarding or cost-report rows. The remaining
seat integration is tracked in [#1299](https://github.com/nyldn/claude-octopus/issues/1299).

For example, a local OpenAI-compatible proxy can have its own configuration:

```json
{
  "custom_providers": {
    "local-proxy": {
      "type": "openai-compatible",
      "base_url": "http://localhost:4000/v1",
      "api_key_env": "LOCAL_PROXY_API_KEY",
      "default_model": "my-model",
      "allowed_models": ["my-model"],
      "council": false
    }
  }
}
```

With that key already exported, invoke the helper from the plugin checkout:

```bash
printf '%s\n' 'Review the supplied change summary' |
  python3 scripts/helpers/openai-compatible-agent.py \
    --custom-provider local-proxy --cwd "$PWD" --tool-policy none
```

Names use lowercase letters, digits and hyphens, starting with a letter, with
at most 63 characters. URLs require HTTPS, except literal `localhost` and
`127.0.0.1` may use HTTP, matching the existing request transport. Userinfo,
query strings and fragments are rejected.
Key names must be uppercase environment identifiers ending in `_KEY`;
the search-only `KEENABLE_API_KEY` is rejected. Store the key in the environment,
never in this JSON. Missing or blank keys fail before a request.

The default and any explicit `--model` must belong to the nonempty
`allowed_models` list. Model IDs must be single tokens. The generic slot's
endpoint, key selector and model are ignored. `--base-url` and `--api-key-env`
cannot override a custom preset. Only its selected credential, basic process
environment and the helper's runtime controls remain in the tool subprocess
environment. The existing tool loop is a command guardrail, not an OS sandbox;
use `--tool-policy none` when the task only needs supplied text.

Optional `pricing` accepts finite nonnegative `input` and `output` numbers in
USD per million tokens. These are user-supplied estimates, validated for future
seat integration. They currently do not affect accounting or routing, and do
not establish a vendor tariff, a free quota or account entitlement. Omit pricing
when costs are unknown. `council` must be absent or `false` in this interface.

## Availability and host detection

As of v11.13.2, automatic research, design, copywriting, and image tasks can
fall back to authenticated Codex or installed Claude seats when Antigravity is
unavailable. Existing provider configuration and explicit model pins still apply.

Availability checks load provider state before evaluating fallback candidates,
including when the initial Codex installed flag is `false`. Successful loading
is tracked separately from installation, so a Claude-only host does not repeat
discovery for every candidate. File-open and discovery failures remain retryable
until loading succeeds. Standalone resolver users can supply provider
flags without loading the smoke module. A configured Codex
seat still requires an authentication method; loading state does not grant
access to an unauthenticated provider.

The plugin directory argument is a fallback host hint. Claude Code runtime
markers identify a Claude host even when a shared plugin points into a Codex
cache. Active Codex runtime markers take precedence. Hooks also use
`CLAUDE_PLUGIN_ROOT`; a hook root inside a Codex plugin cache identifies Codex.

## The seven wiring points

| # | Concern | File | Anchor | What to add |
|---|---------|------|--------|-------------|
| 1 | Canonical identity and capabilities | `scripts/lib/provider-registry.sh` | `octo_provider_registry_rows` | Five-column row; use explicit `*` only for intended prefix aliases |
| 2 | Runtime policy | `scripts/lib/provider-registry.sh` | `octo_provider_runtime_rows` | Matching row with all Provider Registry 2.0 fields |
| 3 | Command builder | `scripts/lib/dispatch.sh` | main dispatch `case` | Arm that emits the exec command or shim path |
| 4 | Model fallback and restrictions | `scripts/lib/model-resolver.sh`, `scripts/lib/dispatch.sh` | Priority-7 fallback and allowlist selection | Safe provider default or explicit fail-closed requirement; allowlist env when supported |
| 5 | Environment isolation | `scripts/lib/provider-routing.sh` | `_octo_build_provider_env_impl` | Minimal `env -i` allowlist or explicit inherited-environment policy |
| 6 | Detection and health implementations | `scripts/lib/providers.sh` | `detect_providers`, `check_provider_health` | Provider-specific implementation matching the registry handlers and capabilities |
| 7 | Dispatch and parity tests | `tests/unit/` | provider, registry, availability, health, and round-trip suites | Auth failure, valid dispatch, unsafe input, no-config model, and registry parity oracles |

Plus, usually:
- `scripts/helpers/<provider>-exec.sh` shim (stdin prompt contract; see `grok-exec.sh` as the minimal template)
- Context budget arm in `scripts/lib/dispatch.sh` (~line 345) if the provider has a non-default window
- `config/providers/<provider>/CLAUDE.md` if unit tests expect one (agy and ollama do)
- Unit test in `tests/unit/test-<provider>-provider.sh`
- `docs/DEVELOPER.md` / README provider tables

Named presets use their own model variables and configured defaults.
`OPENAI_COMPAT_MODEL` configures only the generic OpenAI-compatible slot.
If you previously used that variable for a preset, set the preset's model
variable or its `providers.json` default instead. Explicit model pins keep
their existing precedence.

## Cheaper Inference setup

`cheaperinference-agent` uses the OpenAI-compatible tool-loop helper at
`https://api.cheaperinference.com/v1`. Set `CHEAPER_INFERENCE_API_KEY` and
choose a model supported by that gateway. No model is selected by default.

Model selection uses `CHEAPER_INFERENCE_MODEL`, then
`OCTOPUS_CHEAPERINFERENCE_MODEL`, then the string
`providers.cheaperinference.default` in
`~/.claude-octopus/config/providers.json`. `OCTOPUS_PROVIDERS_CONFIG` can select
another file. Native model resolution, dispatch, health, detection and
readiness use the same selection. Qualified seats use their exact model pin
without requiring another default. Invalid pins and allowlist fallbacks fail
closed.
Use `CHEAPER_INFERENCE_ALLOWED_MODELS` to restrict dispatch models.

Read-only roles disable local tools. The child receives only its selected
credential and the shared helper's approved runtime settings. This provider
is excluded from Council. Local readiness does not prove model entitlement,
tool support, quota or billed cost. See the [gateway API documentation](https://api.cheaperinference.com/docs)
for its current model capabilities.

## API Route setup

`api-route-agent` uses the same OpenAI-compatible tool-loop helper at
`https://global.api-route.com/v1`. Get a key from
[API Route](https://www.api-route.com), set `API_ROUTE_API_KEY`, and choose a
model available to your account (for example `deepseek-v4.1-flash`). No model
is selected automatically.

Model selection uses `API_ROUTE_MODEL`, then `OCTOPUS_API_ROUTE_MODEL`, then
the string `providers["api-route"].default` in
`~/.claude-octopus/config/providers.json`. `OCTOPUS_PROVIDERS_CONFIG` can select
another file. Detection, health, readiness and dispatch share this resolution.
An exact seat such as `api-route-agent:deepseek-v4.1-flash` uses its model pin
without requiring a default. `API_ROUTE_ALLOWED_MODELS` restricts dispatch
models; missing models, unsafe pins and invalid fallbacks fail closed.

Read-only roles disable local tools. The isolated child receives only
`API_ROUTE_API_KEY` and the helper's approved runtime settings. This provider
is excluded from Council, and gateway identity does not establish independent
model-family diversity. Local readiness does not prove entitlement, quota,
tool support or billed cost.

## LiteLLM setup

`litellm-agent` uses the same OpenAI-compatible tool-loop helper against a
self-hosted [LiteLLM](https://docs.litellm.ai/docs/simple_proxy) proxy, which
routes one OpenAI-format endpoint to 100+ providers (Bedrock, Vertex AI, Azure,
Anthropic, local Ollama, and so on) under the operator's own keys, budgets and
fallbacks. Set `LITELLM_BASE_URL` to the proxy (default `http://localhost:4000`;
a trailing `/v1` is optional and a path prefix such as `https://host/litellm` is
kept), set `LITELLM_API_KEY` to a virtual key or the master key, and choose a
model name the proxy serves. No model is selected automatically.

Model selection uses `LITELLM_MODEL`, then `OCTOPUS_LITELLM_MODEL`, then the
string `providers.litellm.default` in `~/.claude-octopus/config/providers.json`.
`OPENAI_COMPAT_MODEL` is not read, so another gateway's setting cannot make
LiteLLM look configured. `OCTOPUS_PROVIDERS_CONFIG` can select
another file. Detection, health, readiness and dispatch share this resolution.
An exact seat such as `litellm-agent:claude-sonnet-4-6` uses its model pin
without requiring a default. `LITELLM_ALLOWED_MODELS` restricts dispatch
models; missing models, unsafe pins and invalid fallbacks fail closed.

Export `LITELLM_BASE_URL` in the operator's environment; without it, Octopus
uses `http://localhost:4000`. Project `.env` files and shell fallbacks cannot
select the endpoint that receives an independently supplied key.
`LITELLM_API_KEY` retains the usual non-interactive shell fallbacks. The URL
must use HTTPS unless its host is `localhost` or `127.0.0.1`. Hosts may contain
letters, digits, `.`, `-` or `_` (for example `https://litellm_proxy:4000`), an optional numeric
port and a path of letters, digits, `.`, `_`, `/`, `:` or `-`. Embedded
credentials are rejected. This is the same grammar dispatch enforces on
`--base-url`, so detection, health and readiness never report a URL ready that
dispatch would refuse; dispatch passes the normalized `/v1` root to the helper.
The helper follows a redirect only within the same scheme, host and port and
refuses a cross-origin redirect, so the key is never sent to another origin.

With `OCTOPUS_PREFLIGHT_PROBE=1`, live readiness calls `GET /v1/models` on the
proxy. HTTP 401 reports `auth-invalid`. HTTP 402 or 429 reports `quota`.
A 403 leaves chat dispatch eligible because the proxy can restrict model
listing separately from chat completions. An unreachable proxy also leaves
dispatch eligible.

Read-only roles disable local tools. The isolated child receives only
`LITELLM_API_KEY` and the helper's approved runtime settings. This provider is
excluded from Council, and gateway identity does not establish independent
model-family diversity: a proxy model name can resolve to any upstream. Local
readiness does not prove entitlement, quota, tool support or billed cost.

## MartLLM setup (formerly UberLLM)

`uberllm-agent` uses the same OpenAI-compatible tool-loop helper at
`https://api.martllm.com/v1`. Get a key from
[MartLLM](https://martllm.com/signup), set `UBERLLM_API_KEY`, and choose a
`vendor/model` id from `GET https://api.martllm.com/v1/models` (for example
`deepseek/deepseek-v4-flash`). No model is selected automatically. Per-model
prices are listed at [martllm.com/models](https://martllm.com/models).

If you already have an UberLLM API key, keep it in `UBERLLM_API_KEY`.
MartLLM still accepts keys issued under the previous name.
[MartLLM authentication](https://martllm.com/docs/authentication)

Model selection uses `UBERLLM_MODEL`, then `OCTOPUS_UBERLLM_MODEL`, then
the string `providers.uberllm.default` in
`~/.claude-octopus/config/providers.json`. `OCTOPUS_PROVIDERS_CONFIG` can select
another file. Detection, health, readiness and dispatch share this resolution.
An exact seat such as `uberllm-agent:deepseek/deepseek-v4-flash` uses its model
pin without requiring a default. `UBERLLM_ALLOWED_MODELS` restricts dispatch
models; missing models, unsafe pins and invalid fallbacks fail closed.
Bare selections may use the first allowed model when their configured model is
excluded. Exact seat pins are never replaced. Fleet diversity uses the family
of the model that will run, including any permitted fallback.
Configured defaults and automatic fallbacks reject explicit-only models. Select
those models with an environment override or a qualified seat pin.

Read-only roles disable local tools. The isolated child receives only
`UBERLLM_API_KEY` and the helper's approved runtime settings. This provider is
excluded from Council, and gateway identity does not establish independent
model-family diversity. Local readiness does not prove entitlement, quota,
tool support or billed cost.

Cost reports use shared model estimates. DeepSeek Flash uses its published
[peak, uncached input and output rates](https://api-docs.deepseek.com/quick_start/pricing/)
as a fallback; UberLLM's live price can differ.

## TrustedRouter setup

`trustedrouter-agent` uses the same OpenAI-compatible tool-loop helper at
`https://api.trustedrouter.com/v1`. Get a key from
[TrustedRouter](https://trustedrouter.com/console/api-keys?utm_source=claude-octopus), set
`TRUSTEDROUTER_API_KEY`, and choose a `vendor/model` id from
`GET https://api.trustedrouter.com/v1/models` (no key needed), for example
`deepseek/deepseek-v4-flash`, `anthropic/claude-sonnet-5.6` or
`google/gemini-4-neon`. No model is selected automatically. The same list
carries per-model prices. See the [API documentation](https://trustedrouter.com/docs?utm_source=claude-octopus).

Model selection uses `TRUSTEDROUTER_MODEL`, then `OCTOPUS_TRUSTEDROUTER_MODEL`,
then `overrides.trustedrouter`, then `providers.trustedrouter.default`.
Use `/octo:model-config trustedrouter MODEL --session` to save the override in
`~/.claude-octopus/config/providers.json`. The override persists until it is
changed or removed. When `OCTOPUS_PROVIDERS_CONFIG` selects another file, set
`overrides.trustedrouter` in that file. Detection, health, readiness and
dispatch read the selected file.
An exact seat such as `trustedrouter-agent:deepseek/deepseek-v4-flash` uses its
model pin without requiring a default. `TRUSTEDROUTER_ALLOWED_MODELS` restricts
dispatch models; missing models, unsafe pins and invalid fallbacks fail closed.
Bare selections may use the first allowed model when their configured model is
excluded. Exact seat pins are never replaced. Configured defaults, automatic
fallbacks and session overrides reject explicit-only models. Select those with
an environment override or a qualified seat pin.

Set `OCTOPUS_TRUSTEDROUTER_REASONING` for a model that accepts reasoning effort.
The tool loop requires an explicit `none` for `openai/gpt-6-sol` and
`openai/gpt-6-luna` when local tools are enabled.

Read-only roles disable local tools. The isolated child receives only
`TRUSTEDROUTER_API_KEY` and the helper's approved runtime settings. This provider
is excluded from Council, and gateway identity does not establish independent
model-family diversity. Local readiness does not prove entitlement, quota, tool
support or billed cost. Cost reports use shared model estimates, so the billed
price can differ.

Octopus sends prompts and tool results over HTTPS and verifies the TLS
connection. Confidential-computing attestation is a TrustedRouter assurance
that Octopus does not verify.

## Perplexity Agent API

Perplexity requests use `POST /v1/agent`. Legacy Sonar model names map to
Perplexity's recommended presets; explicit `provider/model` names enable the
`web_search` tool. Bare `fast`, `low`, `medium`, `high`, and `xhigh` values
select a preset and inherit its tools. Selecting `xhigh` enables Perplexity's
remote code sandbox, web search, and finance search. Preset tools merge with
request tools, so an empty `tools` array does not disable them. See
[Perplexity's preset configuration](https://docs.perplexity.ai/docs/agent-api/presets).

## Grok headless tool approval

The Grok stdin shim uses `--always-approve --sandbox read-only` by default.
Advisory seats receive only `read_file`, `grep`, and `list_dir` through `--tools`,
plus a deny rule for MCP tools and disabled subagents. They can inspect source
without granting shell or file mutation authority. The CLI must advertise these
controls in `--help`; missing controls reject the call before prompt execution.
`OCTOPUS_GROK_APPROVE=0` omits the approval and sandbox flags and retains the
tool ceiling.
`OCTOPUS_GROK_SANDBOX` overrides the profile: `off`, `workspace`, `read-only`, or
`strict`. Invalid values produce one stderr warning and use the call's default.
The shim's standalone default is `read-only`.

Dispatch defaults to `workspace` only for write-capable implementation roles in
`tangle`/`develop` when `OCTOPUS_CODEX_SANDBOX` permits writes. Codex's default
is `workspace-write`; `danger-full-access` also maps to Grok `workspace`, while
Codex `read-only` keeps Grok read-only. Review, consult, council, and unknown
contexts default to `read-only`, including consultative calls that grant Codex
`danger-full-access` inside a disposable workspace. Explicit Grok overrides
take precedence for the sandbox profile. They cannot raise an advisory role's
tool ceiling. Only eligible implementation calls receive full tools, and an
explicit Grok `read-only` override narrows those calls too. Approval, sandbox,
and tool policy travel with `OCTOPUS_GROK_MODEL` in the shim's env prefix so they
survive provider environment isolation. Standalone calls default to the same
read-tool ceiling. A trusted operator can request full tools for standalone
implementation with `OCTOPUS_GROK_TOOL_POLICY=full`; dispatch derives that value
from the role and phase and overrides inherited values.

Grok's [sandbox guide](https://github.com/xai-org/grok-build/blob/main/crates/codegen/xai-grok-pager/docs/user-guide/18-sandbox.md)
permits temporary-directory writes under `read-only`. Its child-network block
is Linux-only. The tool ceiling avoids relying on that profile for advisory
write protection. Grok's [CLI reference](https://github.com/xai-org/grok-build/blob/main/crates/codegen/xai-grok-shell/README.md#tool-filtering-tools--disallowed-tools)
documents the read-tool allowlist. These flags are present in locally checked
Grok 1.0.3 help; no provider call is needed for that compatibility check.

Prompts above 100000 bytes use a private temporary file, preserving the stdin
bytes. `OCTOPUS_GROK_ARGV_MAX` can lower the inline threshold; `0` forces file
transport. Invalid values and values above 100000 retain the safe ceiling.
File transport cancellation sends TERM to the direct child, waits up to two
seconds, then escalates to KILL and reaps it before removing the prompt. It
does not claim ownership of unregistered descendants.

## Provider rejection handling

A provider result longer than 4096 bytes is retained when its own text mentions
an oversized-prompt rejection phrase, such as `context limit`. Short stdout-only
rejections remain detectable. Rejection signatures on stderr still fail the seat
regardless of result length, and a recorded rejection stays a terminal failure.
This size check is a heuristic rather than a semantic assessment of the response.

Set `OCTO_PROVIDER_REJECTION_MAX_OUTPUT_BYTES` to a non-negative integer to adjust
the byte threshold. Invalid values or values exceeding the supported integer
bound use 4096. A result must be longer than the threshold to count as substantial.

## Codex in bounded Tangle runs

The Linux execution boundary projects an existing canonical `CODEX_HOME` with
read-only configuration, instructions, profiles, skills, plugins and other
entries. Its root cannot create or replace entries. Runtime directories `tmp`,
`.tmp`, `thread-writer-locks`, `sessions`, `archived_sessions`, `log` and
`shell_snapshots` use private temporary
filesystems, so worker changes there disappear after each dispatch. The required
`installation_id` file points into private `tmp` storage instead of host state.
An existing
regular single-link `auth.json` supports in-place authentication refresh without
a writable parent. Symlinked or hard-linked auth files remain read-only.

Codex state must not contain `HOME` or overlap the worktree, results or Git
metadata. Configured `CODEX_HOME` aliases, relative paths and dot components
abort the dispatch. Configuration inspection also aborts for unresolved links,
linked regular files, or backing paths inside the writable worktree or auth
file. Host runtime caches are inspected too, because a writable alternate link
could poison a script used by a later native run despite private replacement.
Inspection allows at most 100,000 backing entries and 64 nested directories;
exceeding either bound aborts dispatch. Safe external read-only extension links
remain supported. Inspection
requires Python 3.10 or newer and fails closed when unavailable.

An absolute canonical `TMPDIR` configured under
`[shell_environment_policy].set` gets private temporary storage when disjoint
from protected paths outside `HOME`. Inside accepted `CODEX_HOME`, only its
already-private `tmp` subtree is allowed. Configuration subtrees cannot be
reopened by a later TMPDIR mount. Reading this setting requires Python 3.11 or
newer; without `tomllib`, a config containing TMPDIR aborts dispatch. Unsafe configured
TMPDIR layouts also abort, including paths inside the writable worktree.
If your configuration places TMPDIR under another HOME directory, such as
`~/.cache`, choose a canonical absolute path outside HOME or the accepted
`CODEX_HOME/tmp` subtree before running a Codex Tangle seat.
Other providers receive no Codex state mounts.

For Codex 0.160, `CODEX_SQLITE_HOME` redirects the default state database to
private `CODEX_HOME/tmp/sqlite`. An explicit `sqlite_home` configuration takes
precedence and remains subject to the read-only boundary, so startup can fail
when it points outside writable runtime storage. Initial login that must create
`auth.json`, auth storage requiring file replacement, and writes to other
persistent caches are also unavailable inside this boundary. Codex 0.160 default
exec uses paginated thread metadata, whose optional session-index write failures
are nonfatal; legacy non-paginated metadata updates can fail. TUI history and
model-cache persistence also remain read-only. A full native provider task has
not been validated inside this boundary. There is no
unconfined fallback. Existing configuration and credentials are not copied or
rewritten. These mounts protect persistent configuration; they do not prevent a
worker from damaging an auth file it can refresh, or hide readable credentials.

Implementer seats in pnpm 10 projects can install already cached packages
with `pnpm install --offline`. Tangle gives the sandboxed process private
temporary mounts over the default store's existing `v10/projects` and
`v10/tmp` directories, and pins that store inside the sandbox. Package files
remain read-only. Tangle derives the Linux default from `PNPM_HOME`,
`XDG_DATA_HOME`, or `HOME` without running pnpm before confinement. The
worktree root must have `pnpm-lock.yaml`, and Node and `pnpm` must be on
`PATH`. Tangle leaves store selection to pnpm when the home store is on a
different filesystem from the worktree. Custom store settings, configuration
redirects, and stores in `/tmp` or overlapping the worktree or result channel
also skip these mounts. For Codex with the workspace-write sandbox, only the
two private bookkeeping directories are added to its writable roots.

Codex also needs permission to start its own sandbox inside Bubblewrap. An
outer Bubblewrap probe can pass while host AppArmor policy denies the nested
namespace. This inert command checks that separate requirement:

```bash
bwrap --ro-bind / / --tmpfs /tmp --proc /proc --dev /dev -- \
  bwrap --ro-bind / / --tmpfs /tmp --proc /proc --dev /dev -- true
```

On such a host, an operator can use another Linux host whose policy permits
nested sandboxes or review the host's AppArmor policy. Octopus keeps its
execution boundary and provider sandbox settings in place.

## Kimi Code integration

Kimi Code exercises all seven wiring points: `kimi` identity/runtime rows in
`provider-registry.sh`; the `kimi` command arm and `kimi-exec.sh` stdin shim;
model alias resolution through `OCTOPUS_KIMI_MODEL`; an isolated environment
that preserves `KIMI_CODE_HOME` and the documented `KIMI_MODEL_*` override
family; config-aware detection and health checks; and
real sync/background dispatch regressions. Its readiness contract uses the
explicit `OCTOPUS_KIMI_MODEL` alias when set, or `default_model` from
`$KIMI_CODE_HOME/config.toml` (default `~/.kimi-code/config.toml`) otherwise.
The selected name must resolve to a complete model alias in Kimi's model table.
It resolves that model's provider in Kimi's order: the model's `provider_id`,
the model's `provider`, then top-level `default_provider`. Models without a
provider can instead define a flat `base_url` and `protocol`. Model-level
`api_key` or OAuth takes precedence over provider-level `api_key`,
provider-local `env` credentials, or OAuth. A complete `KIMI_MODEL_NAME` plus
`KIMI_MODEL_API_KEY` override is also accepted. Bare `KIMI_API_KEY` in the
parent shell is not Kimi Code authentication.

Current Kimi Code print mode is non-interactive and auto-approves tool calls;
the CLI does not expose a tool permission allowlist. Octopus therefore admits
Kimi only for write-capable implementation roles and rejects it for research,
review, and other read-only roles. Use a provider with an enforceable sandbox
for those seats. Direct `kimi_execute` calls use the same environment allowlist
as normal dispatch unless `OCTOPUS_ALLOW_FULL_KIMI_ENV=true` is explicitly set.
The integration uses the current `-p` non-interactive contract; update Kimi
Code if that option is unavailable.

Readiness validates the complete TOML document with Kimi Code's own runtime and
built-in `doctor` command, then uses `provider list --json` for provider and
model records. Because that JSON omits top-level defaults, the bundled helper
reads only `default_model` and `default_provider` from the already validated
document. This works with both the native executable and the Node launcher
without requiring a separate Python installation. If validation cannot run,
the provider fails closed and asks the user to reinstall or update Kimi Code.
Legacy keyring-only OAuth is not reported as ready; run `kimi` with the same
`KIMI_CODE_HOME` and enter `/login` again.

Kimi Code 0.40.1 documents Vertex ADC, but its shipped default headless runtime
rejects an ADC-only provider before dispatch. Octopus therefore fails that
configuration closed and does not forward `GOOGLE_APPLICATION_CREDENTIALS`.
Use `VERTEXAI_API_KEY` or `GOOGLE_API_KEY` inside the selected provider's
`env` table until the Kimi runtime contract supports ADC consistently.

## Traps (each has bitten a real PR)

1. **Case glob ordering.** More-specific aliases must precede broader globs (for example, `claude-sdk*` before `claude*`). A late arm behind an earlier glob is silently unreachable; there is no error.
2. **Registry parity is mandatory.** A provider in only the identity table or
   only the runtime table fails `octo_provider_validate_contracts`. Do not add a
   fallback case to make an incomplete registration appear valid.
3. **Exec bits.** New shims and any rewritten script must be `100755`. `git diff origin/main...HEAD --summary | grep "mode change"` must come back empty (see RELEASING.md step 5).
4. **Stdin contract.** spawn.sh pipes the prompt on stdin. CLIs that want argv prompts need a shim that reads stdin and re-passes it (`grok-exec.sh`, `vibe-exec.sh` pattern). Model selection reaches shims via an `env OCTOPUS_X_MODEL=... shim.sh` prefix emitted by the command builder, not via shell export.
5. **Secret-scanner quoting.** In shims, write `"SOME_API_KEY=${VAR}"` (quote the whole env argument). `SOME_API_KEY="${VAR}"` false-positives the expert-review secret scan.
6. **Nested-session markers.** Anything that execs a headless `claude` must strip `CLAUDECODE`, `CLAUDE_CODE_SESSION_ID`, `CLAUDE_CODE_CHILD_SESSION`, `CLAUDE_CODE_ENTRYPOINT`, `CLAUDE_CODE_EXECPATH`, or the child hangs believing it is nested.

## Current providers

codex, commandcode, claude, claude-sdk (Agent SDK seat), anthropic-api (text-only Messages seat), agy (Antigravity,
Google seat), perplexity, opencode, openrouter, orcarouter, atlascloud,
cheaperinference, api-route, litellm, uberllm, trustedrouter, openai-compatible, openai-tools, openai-compatible-agent, cursor-agent, grok,
qwen, ollama, copilot, vibe, and kimi.

An explicit `vibe` readiness or health check accepts `MISTRAL_API_KEY`,
`~/.vibe/.env`, the existing `api_key` config field, or a key saved by
`vibe --setup` in the OS keyring.
The keyring presence check uses Vibe's Python environment and native backend,
never prints the key, and does not migrate credentials or call a model. It
stops within three seconds, including process cleanup. The selected package
receives only basic runtime paths and local keyring session variables, with
other provider keys, proxy settings and language-loader controls removed.
Automatic provider discovery does not load Vibe's Python package. A general
static readiness scan reports that a keyring-only login needs an explicit
provider check; run `/octo:setup` and select Vibe to permit that check, or set
`MISTRAL_API_KEY`. Vibe is not a supported
council seat, so it cannot be selected through the council roster.
The explicit `probe-single vibe` workflow also carries that selection into
preflight. It checks Vibe itself and does not reuse or grant a general cached
readiness pass. A successful selected check preserves any existing general cache. A configured council roster retains its existing validation.
A locked or unreadable keyring remains unavailable.
A keyring-only login can complete the one-provider setup flow and is checked
again when that setup is resumed. Automatic scans continue to report
`live-check-required` for keyring-only logins.
`OCTOPUS_SKIP_PROVIDER_PROBES=true` skips this
check. Direct Python entrypoints and simple `#!/usr/bin/env python` or
`python3` entrypoints (including versioned Python 3 names) are supported.
The latter resolve Python through the selected command search path, without
executing the wrapper. Shebang options, non-Python wrappers and installations
whose Python environment cannot import Vibe remain unverified; use an existing environment or file credential
route for those installations.
For a non-virtualenv interpreter, the keyring check also supports its standard
user-site directory for `pip install --user`, after standard-library paths and
before global packages. It does not process
user-site `.pth` files or startup customizations, project modules or `PYTHONPATH`.

This follows Mistral's documented [credential search order](https://docs.mistral.ai/vibe/code/cli/api-keys-profiles)
and its [read-only keyring probe](https://github.com/mistralai/mistral-vibe/blob/main/vibe/utils/keyring.py).

`commandcode` reports progress to stderr while its event stream grows. Set
`OCTOPUS_COMMANDCODE_HEARTBEAT_SECS` to a positive number of seconds (default
60) to control the interval; invalid values use the default. The setting is
forwarded through the provider environment. Progress lines indicate incoming
events, not task completion. Cancellation stops the CLI and attempts to stop
its descendants using an isolated process group or a process-tree fallback.
TERM, INT and HUP also remove private temporary files.

`cursor-agent` is the Cursor CLI (`agent` binary, `cursor` alias). Its auth
probe lives in `scripts/lib/cursor-agent.sh` (`cursor_agent_is_available`):
`CURSOR_API_KEY`, else an `authInfo` block in `~/.cursor/cli-config.json`
(cheap but not always present), else a bounded (`OCTOPUS_CURSOR_AGENT_STATUS_TIMEOUT`, 15s) `agent status
--format json` probe whose yes/no verdict is cached per process and on disk.
The cache path resolves to `OCTOPUS_CURSOR_AGENT_AUTH_CACHE_FILE` when set,
otherwise `${XDG_CACHE_HOME:-$HOME/.cache}/claude-octopus/cursor-agent-auth-verdict`
(TTL 600s; never in the workspace, symlinks refused, atomic replace). Do not re-implement that check in
consumers. Dispatch is read-only by default
(`--mode ask`; `--mode plan` for planner roles; `--force` only for implementer
roles or `OCTOPUS_CURSOR_AGENT_MODE=agent`).

Retired `gemini` and `gemini-*` IDs are accepted only as compatibility aliases and canonicalize to `agy`. They are not executable providers, are never probed, and are not written to new configuration.

## Remaining adapter work

Registry 2.0 removes shared provider identity, model-environment, context,
cost, health-selection, and independence lists from consumers. Command syntax,
credential validation, model fallbacks, and environment isolation stay explicit
because their provider contracts differ and deserve direct tests. The dispatch
plan is the handoff between those adapters and the common execution lifecycle.

## Anthropic Messages text seat

`anthropic-api` sends one request with no tools using Python's standard library.
Only an explicit `ANTHROPIC_API_KEY` enters its isolated child environment.
`config/provider-env-allowlist.json` already includes that key for MCP. The
adapter ignores CLI authentication, `CLAUDE_SDK_API_KEY`, OAuth tokens,
`ANTHROPIC_BASE_URL`, and shell credential files. Its endpoint is fixed to the
Anthropic Messages API, redirects are blocked, and errors report status codes
without response bodies or credential values.

Select `anthropic-api` explicitly for `planner`, `strategist`, `architect`,
`researcher`, `synthesizer`, `reviewer`, `code-reviewer`, or `security-reviewer`.
Supply all evidence in the prompt. Local readiness checks prove only Python
and key presence; they do not verify authentication or model entitlement.
The provider does not enter automatic defaults or council selection. To route
only synthesis through it, run `/octo:model-config route-role synthesizer
anthropic-api`. Set `ANTHROPIC_API_KEY` in the caller environment before use.

Its default model is `claude-sonnet-5-5` with high effort. API `auto` thinking
selects `between_tools` at low, medium, or high effort, and adaptive thinking
at xhigh or max. Explicit automatic effort uses adaptive thinking and omits the
API effort parameter; omitting effort retains the high fallback.
`claude-opus-5-5`, `claude-opus-5-6` and `claude-sonnet-5-6` use adaptive thinking. Explicit model and
effort pins reach the request unchanged. Unsupported models and incompatible
thinking modes fail before transport. Set `OCTOPUS_ANTHROPIC_API_TIMEOUT` to
change the 120-second request timeout, up to 600 seconds, and
`OCTOPUS_ANTHROPIC_API_MAX_TOKENS` to change the 8,192-token output allowance,
up to the model's 128,000-token limit. Context admission reserves that output
allowance. Set `OCTOPUS_ANTHROPIC_API_CONTEXT_BUDGET` to raise the conservative
12,000-token default budget, up to the native 1M context limit. A larger output
allowance can require a larger configured context budget.

See the [thinking migration](MODEL-ROUTING-STRATEGY.md#sonnet-55-api-thinking-2026-10-01)
for the current CLI and Agent SDK limitation and the API compatibility rules.

### OpenCode CLI generations

Octopus uses a bounded version check at real dispatch. OpenCode 1.x runs
`env OPENCODE_PURE=1 opencode run -m <provider/model>`, preserving its
plugin-hang protection without the removed `--pure` flag. OpenCode 2.x adds
`--standalone` to keep tool execution in a private server inside the selected
process boundary. Unknown versions and disabled probes refuse real dispatch;
dry-run previews launch no CLI. No equivalent 2.x plugin-disable guarantee is
claimed. Authenticated tool execution and cancellation still require live
acceptance on the target host.
Automatic routing displays the resolved model without constructing a dispatch
command or probing the CLI. Actual dispatch still performs its version and
login checks. Lazy compatibility helpers resolve from their library directory,
including when a library was sourced by bare filename before changing directory.

Static discovery recognizes `auth.json`, `opencode.db` and channel-specific
`opencode-*.db` files under `${XDG_DATA_HOME:-~/.local/share}/opencode`, plus
`OPENCODE_DB` overrides. A relative override resolves under that data directory.
The MCP adapter preserves `OPENCODE_DB` and `XDG_DATA_HOME` so its OpenCode
child discovers the same login store. It also preserves `OPENCODE_CONFIG_DIR`
so the login check and private server use the caller's custom configuration.
The explicit `OPENCODE_CONFIG` file selector is forwarded as well. This preserves
custom provider files supported by the [upstream configuration loader](https://github.com/anomalyco/opencode/blob/v1.18.34/packages/opencode/src/config/config.ts).
Isolated Codex children do not receive these OpenCode settings.

The live check runs OpenCode's login listing and requires a listed credential or
environment connection. Provider acceptance is established when OpenCode
dispatches a task; a listed revoked credential can pass this listing check.

Store presence is configuration evidence only. A SQLite-only installation
needs explicit live confirmation. Broad preflight scans, roster inspection and
readiness dashboards remain static. Selecting an OpenCode seat for dispatch
performs bounded login confirmation, including SQLite-only and environment-only
logins. A running workflow also confirms OpenCode when the user pins it in the
council roster. A broad discovery cache cannot replace those checks, and dispatch
confirmation does not populate the broad cache or replace it on failure. Explicit live readiness checks
remain available without dispatching a model task.
Automatic research supplies a separate dispatch context before it selects a
fleet. Without a pinned roster, that entrypoint also confirms an OpenCode
candidate's SQLite or environment connection listing. Empty or failed listings
and explicit probe skips remain rejected; quota exclusions and provider allowlists still apply. This
confirmation cannot consume or overwrite broad discovery cache evidence.
Standalone preflight and unrelated workflow inspection remain static.

Single-agent probes also supply dispatch context, so a pinned OpenCode roster
confirms SQLite or environment logins even when the selected seat uses another
provider. Standalone roster inspection remains static. Fixed-panel dispatch
confirms its selected OpenCode login after static panel inspection, before deciding panel
readiness. An explicitly selected OpenCode seat is checked even when it is absent
from the panel, and a failed login blocks admission. Static discovery reports
supported environment credentials as configured, matching static readiness;
this remains configuration evidence rather than a confirmed login.
Other panel providers retain their static readiness results; a static
panel receipt cannot replace OpenCode login confirmation at dispatch.
Existing quota and run-local health exclusions also apply when an OpenCode
login needs live confirmation, including SQLite-only and environment-only
logins. An excluded seat cannot clear its stop mark through a login check.
The MCP adapter forwards `MISTRAL_API_KEY` for environment-only OpenCode
connections as well. A configured key still needs a successful private-server
connection-listing check; forwarding it alone does not establish account or model access.
Unrelated provider children exclude this Mistral credential while retaining
their own authentication, including CLI and shell-function routes. OpenCode
and Vibe retain access to it. CommandCode's login health probe also excludes the
ambient Mistral key before dispatch filtering. Claude host version, status and
capability-help and authentication probes also exclude it while preserving the
parent environment. Cursor version and session-status probes also exclude the
forwarded Mistral key, preserving Cursor authentication and the parent shell.
Copilot capability checks and its GitHub authentication fallback exclude that
key as well, including authentication-method reporting.
OpenCode version probes omit forwarded API keys, tokens, passwords and secrets.
Login probes retain credentials for environment-only login and omit the unrelated
search credential. Both probes require the selected executable and helper Python
to resolve outside the project and disable project configuration. Login probes
enter a private directory after resolving the executable. A project-owned
executable, including a symlink target, or a project-owned configuration selector
refuses admission. An external `OCTOPUS_PYTHON` pin remains effective.
Custom configuration and saved-login paths outside the project remain effective.
Inline configuration is omitted during admission because it can name project
plugins. These restrictions apply to admission, not the eventual model task.
OpenCode dispatch admission also confirms statically available seats.
Both admission checks select OpenCode from the worker's project directory.
Synchronous, background and direct `probe-single` dispatch check health before
launching a model task. Direct probes include the standard, fast and research
OpenCode seats.
`empathize` and `synthesize` choose their own seats and ignore the council roster
during admission. An explicit preflight panel still applies to those workflows.
Debates with OpenCode admit their resolved participants through a separate panel,
alongside any explicit preflight panel. They do not use the council roster.

Version detection for command construction runs in the worker's project directory.
Login checks resolve that executable there, then run outside project configuration.
Relative paths to an installed executable outside the project remain supported.
Bounded Tangle applies its filesystem boundary before running either probe and
refuses admission if that boundary is unavailable. OpenCode 1.x retains bounded
dispatch. OpenCode 2.x bounded Tangle dispatch is
unavailable: its private server needs writable session state in the same SQLite
store as saved credentials, outside the writable worktree. Command construction
refuses this path before starting a private login server or model task, including
adaptive write scope. Refusals retain exit 125 and the launcher diagnostic in
background execution records; direct probes also retain the failure status.
Other workflows retain standalone dispatch. Supporting bounded Tangle still
requires a saved-login-preserving state design and session-creation acceptance
on a capable host. Do not switch to the shared server or broaden writable host
mounts to work around that limitation.

Live checks use bounded version and login commands. OpenCode 1.x must report a
positive credential or environment-variable count. OpenCode 2.x checks
`auth list --standalone --format json` for `credential` or `environment` connections,
using the same private-server environment as dispatch. Empty, failed and
unrecognized listings fail closed. Both listing formats use Python 3's standard
library through an interpreter vetted to be outside the project. Parsing clears
forwarded credentials after the login probe. Account metadata is never printed. Checks
neither prove model entitlement nor make a model request. Octopus does not open
or modify credential databases itself; OpenCode manages its own storage.

Compatibility sources checked on 2026-11-03:
[1.18.34 flag implementation](https://github.com/anomalyco/opencode/blob/v1.18.34/packages/opencode/src/index.ts),
[2.0.23 login listing](https://github.com/anomalyco/opencode/blob/v2.0.23/packages/cli/src/commands/handlers/auth/list.ts),
[private-server commands](https://dev.opencode.ai/v2/docs/cli/commands/),
and [provider storage](https://github.com/anomalyco/opencode/blob/v2.0.23/services/www/src/docs/content/cli/providers.mdx).

MCP also preserves `XDG_CONFIG_HOME`, `XDG_CACHE_HOME` and `XDG_STATE_HOME`,
matching the [OpenCode 2.0.23 global roots](https://github.com/anomalyco/opencode/blob/v2.0.23/packages/util/src/global-roots.ts)
(checked 2026-11-11). Login checks and workers keep these custom roots; isolated
Codex workers exclude them. GitHub authentication discovery excludes the ambient
Mistral key. OpenCode workers explicitly using OpenAI, Anthropic, Google,
OpenCode or OpenRouter model namespaces exclude it. Mistral workers, default
models and custom provider aliases retain it. This does not isolate
credential-bearing login probes from project plugins or establish the safety
of bounded OpenCode execution.
