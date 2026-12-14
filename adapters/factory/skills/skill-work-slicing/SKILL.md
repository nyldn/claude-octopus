---
name: skill-work-slicing
description: "Break a plan or spec into vertical slices that each declare what blocks them — use when work is agreed but not yet cut into fileable pieces"
disable-model-invocation: true
---

> **Host: Portable Agent Skill:** This skill is adapted from Claude Octopus for host-neutral Agent Skills runtimes.
> Before the first helper call or any read of an `${OCTO_ROOT}` path, resolve the absolute Octopus root by checking these candidates in order and selecting the first directory whose `scripts/orchestrate.sh` is a regular executable file, whose `.claude-plugin/plugin.json` declares `"name": "octo"`, and that also contains every helper script, required library, template, phase or rubric reference document, or vendored asset required by this skill (for example `scripts/helpers/check-providers.sh`, `scripts/helpers/setup-state.py`, `scripts/helpers/readiness-contract.py`, `scripts/safe-gh-comment.sh`, `scripts/refinement-pair.py`, `config/templates/ISSUES.md.template`, `portable-skills/skill-refine/references/phase-2.md`, or `vendors/ui-ux-pro-max-skill/src/ui-ux-pro-max/scripts/search.py`), with executable permission on any helper script this skill invokes directly: `OCTOPUS_PLUGIN_ROOT`; an existing `OCTO_ROOT`; `CLAUDE_PLUGIN_ROOT`; this loaded skill's ancestor directory containing `config/adapters.json`; `CODEX_PLUGIN_ROOT`; the output of `octopus root` when `octopus` is on `PATH` and the command exits 0 (discard its output when it fails); `~/.claude-octopus/plugin`; then Claude Code's plugin cache (`~/.claude/plugins/cache/nyldn-plugins/octo/<version>`, `~/Library/Application Support/Claude/.../nyldn-plugins/octo/<version>` on macOS, `${XDG_DATA_HOME:-$HOME/.local/share}/Claude/.../nyldn-plugins/octo/<version>` on Linux, and `${LOCALAPPDATA}/Claude/.../nyldn-plugins/octo/<version>` on Windows). Skip any candidate that is unset or missing a required file, manifest, or executable permission and continue to the next; if no candidate satisfies all requirements, stop, report the missing required file or asset and its remediation (reinstall Claude Octopus or set `OCTOPUS_PLUGIN_ROOT`), and do not use an incomplete runtime. Canonicalize the verified path to an absolute path, `export OCTO_ROOT` (or pass `OCTO_ROOT` explicitly to child shells), and invoke workflows via `"${OCTO_ROOT}/scripts/orchestrate.sh"` or direct helpers under `"${OCTO_ROOT}/scripts/"` as instructed below. Do not infer the root from the user's project, and re-bind/export `OCTO_ROOT` for every independent tool call.
> Hook-free hosts do not run Claude Code `PostToolUse` quality gates automatically; run required verification checks explicitly and report which checks ran.
> Use the active host's shell, file, and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool examples in skill prose are prompt templates to adapt, not literal call signatures. If a required check or tool is unavailable or unauthorized, report that it did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents and portable CLI entrypoints, see `../blocks/portable-host-adapter.md` and `../../portable/OCTOPUS.md` (both relative to this skill directory; `portable/OCTOPUS.md` at the package root).

> Portable skill identifier: `skill-work-slicing`. Code-fenced Claude command examples are reference text, not literal host shell commands.


# Work Slicing

Turn a plan, spec, or the conversation so far into a set of tickets. Each one is
a **vertical slice** — a narrow but complete path through every layer — and each
declares the tickets that block it.

This is the step between "we know what we are building" and "someone can pick up
a piece of it". It does not decide anything: if decisions are still open, run
`skill-pressure-test` first.

Before slicing, map unresolved decision records and their dependencies. Each
record names its question, required evidence, owner, resolution, and unblocked
implementation. A dependency cycle withholds ready status until it is recut.
Invalidated decisions reopen affected work rather than leaving stale completion.

Adapted from `to-tickets` in
[mattpocock/skills](https://github.com/mattpocock/skills) (MIT).

## When To Use

- A plan or spec exists and needs cutting into fileable work.
- A tracking epic is too big to claim and needs children.
- Several people or sessions will work in parallel and need boundaries.

## When Not To Use

- Decisions are still open. Slicing unresolved work produces tickets that get
  reopened. Use `skill-pressure-test`.
- The work fits one session. File one ticket, or none.
- You want parallel *execution* across agents right now, with worktrees and
  waves. That is `flow-parallel`, which decomposes into work packages it then
  runs. This produces tracker state for humans and future sessions.

## Inputs

The plan, spec, or conversation. Optionally a parent epic id to hang the slices
under.

## Workflow

### 1. Slice vertically

Each slice cuts a narrow but complete path through every layer it touches —
schema, API, UI, tests. It is **not a horizontal** slice of one layer.

- A completed slice is demoable or verifiable on its own.
- Each is sized to fit one fresh context window.
- "Add the database columns" is horizontal and untestable alone. "Store and
  display the user's timezone, end to end" is vertical.

The first slice through a new area is the tracer bullet: thin, complete, and
proves the path exists before anything is built out along it.

### 2. Declare what blocks what

For every slice, name the slices that must close first. Only real ordering
constraints — not preference, not tidiness. Two slices that merely touch the same
file are not blocked on each other; two where one cannot be verified until the
other exists are.

Cycles mean the slicing is wrong, not that the tracker needs a workaround. Recut.

### 3. Select the project tracker

Use the user's explicit tracker choice if given. Otherwise use the current
project's documented tracker for this kind of work. Check the project root and
its configuration with read-only commands. If the destination is ambiguous, ask
before filing. Use the same confirmed tracker for filing and recovery.

- If Beads is the selected tracker, confirm the exact workspace `bd` will
  target before writing.
- For GitHub Issues, confirm the target repository and that issues are enabled.
  Pass `--repo OWNER/REPO` to `gh issue` so a fork or CLI default cannot choose
  the destination.
- For any other selected tracker, confirm the write destination and use the
  tracker's supported ticket and dependency operations. If it has no dependency
  links, list blockers in the ticket body.

### 4. File the slices

Put the detail in the ticket body, not in the parent. The parent indexes; the
ticket holds.

Before creating tickets, record a unique reference for each slice in the
approved proposal. Keep that reference across retries. If the tracker supports
idempotent creates, save the key for each slice before sending the request.
Include the slice reference in the ticket body so it can be found later.

Use the tracker's atomic claim operation and read ownership back before editing a
slice. If the tracker cannot claim atomically, use one integrator and do not treat
an assignee read followed by a write as a lock. Never overwrite another owner's
claim.

### 5. Preserve work when filing is blocked

If no tracker was confirmed, or a ticket, dependency link, or blocker-body
update fails in the confirmed tracker, preserve an explicitly unfiled proposal
for the remaining work. Use the project's existing plan location. If there is
no plan location, include the proposal in your response.

Before retrying, read back filed tickets. Read back existing ticket bodies or
dependency links according to how the confirmed tracker records blockers.
Keep the slice order, existing ticket IDs, and missing dependency edges.
Report the specific blocker. Retry only missing tickets, links, or blocker-body
updates in the confirmed tracker. Verify each update before reporting dependent
slices as ready.

If a create returned no ticket ID, look up the slice by its unique reference in
the confirmed tracker. Reuse the ID only after verifying that it identifies an
open ticket from this filing attempt. Retry the same request with the same
idempotency key while the tracker guarantees deduplication, or after the tracker
confirms that the original request did not create a ticket. Otherwise leave the
retry pending, including when search returns no match.

For a missing link, use the confirmed tracker's dependency operation on the
existing tickets. If the operation needs to happen in the tracker's UI,
provide manual recovery steps with both ticket IDs and the direction of the
link. If the tracker lacks dependency links, update the existing ticket body
with the missing blockers and preserve its other content.

On GitHub, open the dependent issue in the confirmed repository, use
**Relationships → Mark as blocked by**, and select the blocker issue.
See [GitHub's issue dependency instructions](https://docs.github.com/en/issues/tracking-your-work-with-issues/using-issues/creating-issue-dependencies).

If Beads is selected and its workspace confirmed, retry commands can use
`bd create --parent=<id>` and `bd dep add <issue> <depends-on>` in dependency
order. If a Dolt migration blocks writes, do not run the migration. Leave it
to the project's designated migrator.

## Provider Or Data Priority

1. The plan or spec as written.
2. The repository, to check whether a slice is already partly built.
3. The user, for sizing and priority. Do not invent priorities.

## Stop Or Checkpoint Rules

- Stop and recut if any slice cannot be verified on its own.
- Stop if the blocking graph has a cycle.
- Stop before filing if more than about ten slices come out of one plan — that
  usually means the plan is really several, and filing them all buries the first.
- Confirm the slice list with the user before filing anything. Filing is visible
  to others and awkward to undo.

## Output Contract

1. **Slice list** — title, one-line scope, and what it blocks on.
2. **Order** — which slices are takeable now, and which wait.
3. **Filing status** — IDs and links for filed slices, plus the remaining
   proposal or its path and the reason filing stopped.
4. **Left unsliced** — anything in the plan too vague to cut, stated as such
   rather than forced into a ticket.

## Verification

- Every slice is demoable or verifiable alone.
- No slice is a single layer's worth of work.
- The blocking graph is acyclic and every edge is a real constraint.
- Any retry commands target the confirmed project and preserve the parent IDs
  and dependency order.
