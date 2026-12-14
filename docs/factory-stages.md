# Supervised Factory stages

An external supervisor can use Factory to prepare scenarios, implement in its own
worktree, run its tests, then evaluate that exact checkout. Neither stage invokes
Embrace, starts an implementation, commits or retries. The existing `factory`
command still owns a complete autonomous workflow.

## Choose providers and models

Use `OCTOPUS_FACTORY_AGENT` for the four Factory decisions or override one
operation. These settings also apply to autonomous Factory. Implementation
keeps its own routing.

```sh
export OCTOPUS_FACTORY_AGENT=codex
export OCTOPUS_FACTORY_HOLDOUT_AGENT=ollama:llama3.2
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

### What each provider receives

Supervised Factory uses the same capability check for the first choice and
each fallback. Any registered provider can participate when its adapter
supports one of these modes.

| Registry capability | How Factory evaluates the implementation |
| --- | --- |
| `read-only` | Inspect the checkout through the adapter's restricted mode. |
| `text-only` | Evaluate the supplied Git patch without checkout access. |
| `no-tools` | Disable the adapter's tools and evaluate the same patch. |

An adapter without a restricted mode is skipped in supervised runs.
New adapters declare their mode in the [provider registry](../scripts/lib/provider-registry.sh).
Use a restricted checkout when filesystem isolation is required. CLI plan
modes rely on the provider's own permission controls.

The patch includes the Git diff from the supplied base (from the pre-implementation
HEAD in autonomous Factory). Review what will be sent before selecting a
remote evaluator. Stage new files first. An empty, binary or non-UTF-8 diff,
a diff of 64 KiB or more, or non-ignored untracked files prevent that dispatch.
Use a checkout-capable evaluator for those cases.

## Prepare once

Run at a Git checkout root. Use absolute paths and a private parent directory
outside all source and implementation worktrees. Both stages require explicit
`--ci` approval for non-interactive provider use. The directories given to
`--out` must be new. Provider allowlists still apply. A stage stops if its
eligible providers cannot complete the requested analysis.

```sh
set -e
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
base=$(git rev-parse HEAD)
private=$(mktemp -d)
"$octopus/scripts/orchestrate.sh" factory-prepare --ci \
  --spec "$PWD/feature.md" --out "$private/prepared" --holdout-ratio 0.20
digest=$(python3 -I -c 'import hashlib,sys; print(hashlib.sha256(open(sys.argv[1],"rb").read()).hexdigest())' \
  "$private/prepared/preparation.json")
```

The normal maturity, quality and scenario gates apply. An unusable specification
(Skeleton or a complete quality score below 75) returns 65. Provider or evidence
failures return a nonzero status. A successful stage writes `preparation.json`
with schema version 1, the target, quality verdict, requested ratio, visible and
held-out IDs and SHA-256 digests of the five input files. Keep the digest of
this manifest in the supervisor's trusted state. Preparation refuses a
visible and withheld copy of the same scenario after normalizing scenario
numbers, whitespace and case. Semantic variations still require review.

Pass the approved specification and `scenarios-visible.md` to the implementer.
Keep the rest private. Separate directories prevent accidental inclusion in
prompts and commits. Supervisors that need enforced isolation must also restrict
the implementer's filesystem access.

## Evaluate the delivered checkout

Stop implementation writers before testing and keep the output worktree
exclusive through evaluation. Run the approved project checks between two
inspections. Stop on any test failure or identity change. Use the same base
and preparation digest for an evaluation retry with a fresh output directory.

Both stages use the current directory or an explicit `--dir`, even when
`OCTOPUS_PROJECT_DIR` is set. Use the normal Git index throughout.
Replace `npm test` with the project's trusted command.

```sh
set -e
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE
cd "$output_worktree"
head=$(git rev-parse HEAD)
inspect_factory_checkout() { python3 -I "$octopus/scripts/lib/factory-stage.py" inspect "$base" "$head"; }
inspect_factory_checkout > "$private/before.json"
npm test
inspect_factory_checkout > "$private/tested.json"
cmp "$private/before.json" "$private/tested.json"
"$octopus/scripts/orchestrate.sh" factory-evaluate --ci \
  --prepared "$private/prepared" --digest "$digest" \
  --base "$base" --head "$head" --out "$private/evaluation-1"
jq -e --slurpfile tested "$private/tested.json" '.checkout == $tested[0]' "$private/evaluation-1/evaluation.json"
jq '{checkout, holdouts, scores}' "$private/evaluation-1/evaluation.json"
```

`inspect` returns the same checkout identity without calling a provider.
The evaluator verifies the split, copies its inputs into a new directory,
requests read-only provider access and checks the checkout before and after
each evaluation phase. The context includes the
base, head, changed paths since the base and non-ignored untracked paths.
The fingerprint covers HEAD, the Git index and the paths, modes and raw bytes
of tracked and non-ignored untracked files. A symlink contributes its link
text. Keep any external files reached through links and any ignored inputs
fixed separately throughout testing and evaluation.
Submodules and index flags that hide tracked files are rejected
before provider use, as is a checkout context over 64 KiB. Every withheld scenario needs its original
numeric ID, a verdict and an evidence line. For specifications with numbered
criteria such as `- [AC-1] MUST …`, evidence for a failed or partial case can
start with `[AC-1]`. A supervisor can use that ID to point back to the
approved requirement while keeping the evidence private. The Markdown report identifies the
external implementation.

Consume `evaluation.json` only after exit zero. The version 1 result binds
`preparationSha256` to `checkout`, `holdouts` and `scores`. The weighted verdict
may be `PASS`, `WARN` or `FAIL` on a successful evaluation. Supervisors should
check the verdict, individual required cases, independent test results and
checkout identity before deciding whether to deliver. Provider assessments
are qualitative evidence. They cannot establish that a test command passed.
Retain failed attempts for diagnostics and never select a run by modification
time.
