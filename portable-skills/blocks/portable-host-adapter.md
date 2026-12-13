# Portable Host Adapter

Claude Octopus portable skills are generated from the canonical source skills for Agent Skills compatible hosts without bundled hooks.

When a generated skill references a host tool, use the active host equivalent:

| Skill wording | Portable host equivalent |
| --- | --- |
| host shell tool | use the active host's shell command execution tool |
| host subagent tool | use the active host's delegation/subagent tool only when available and authorized |
| task plan tool | use the active host's task list or planning tool when present |
| `AskUserQuestion` | use the active host's user-question tool, or ask in conversation and wait for the answer |
| `TaskCreate`, `TaskUpdate`, `background_task`, `SendMessage` | use only session-exposed planning or delegation tools with their documented arguments |
| `WebFetch`, `Read`, `read_file` | use an exposed fetch or local file reader; report inputs that could not be read |
| `EnterPlanMode` and `/security-review` | Claude-only examples; use a verified host equivalent or report that the action is unavailable |
| `/octo:*` command examples | invoke the installed portable skill or run `"${OCTO_ROOT}/scripts/orchestrate.sh"` directly |

Provider and model availability must be checked at runtime. If `OCTO_ALLOWED_PROVIDERS` is set, treat providers outside that list as unavailable even when installed. If a skill names a provider that is missing or disallowed in the current session, mark it unavailable and continue only with available providers.

Portable hosts do not run Claude Code `PostToolUse` hooks; invoke explicit CLI checks (for example `"${OCTO_ROOT}/scripts/orchestrate.sh"` or `bash "${OCTO_ROOT}/scripts/security-audit.sh"`) directly instead of assuming automatic hook gates. On hosts without a background subagent tool, execute required verification steps sequentially in the current session and report any check that could not run.
