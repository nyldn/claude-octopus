### STEP 4: Launch Parallel Agent Subagents (MANDATORY - Use Agent Tool)

Restore the literal `OCTO_ROOT`, `RUN_ID`, `RUN_TIMESTAMP`, `RUN_NONCE` and
`DISCOVER_REQUIRE_ALL` and `OCTOPUS_RESEARCH_EVIDENCE` printed by the bootstrap.
Set `OCTO_RESEARCH_ROOT` to that same root. Carry these values through every
separate shell and child prompt, including after compaction. Do not generate
or look up a newer run ID to replace this invocation’s identity.


**Launch each perspective as a background Agent subagent.** Each agent calls `orchestrate.sh probe-single` which handles persona application, credential isolation, result file writing, and durable evidence-run recording. Pass the nonce-bearing `$RUN_ID` to every child and include `$RUN_NONCE` in every task ID so parallel runs cannot share result filenames.

Use the host's supported background-delegation interface for each perspective.
On Claude Code, use `Agent` with `run_in_background: true`. On Codex or another
host, use the exposed equivalent and follow that host's tool rules. Do not invent
an `Agent` tool or unsupported arguments. Launch providers strictly in the runtime
`FLEET_OUTPUT` sequence.

Create a private temporary directory outside the checkout for this run's input
files. Save its absolute path as `DISCOVER_INPUT_DIR` and restore it in each
shell that uses it. Use the host's file-writing tool to write the full original
question to one UTF-8 file and each perspective to its own UTF-8 file. Keep the
directory through the Step 5 result check. Stop dispatch for a seat if its input
files could not be written.
Keep the complete planned task ID roster from `FLEET_OUTPUT`, including seats
that could not launch, as the Bash array `DISCOVER_TASK_IDS` for Step 5.

Give each agent the resolved `OCTO_RESEARCH_ROOT`, the original `RUN_ID`,
`OCTOPUS_RESEARCH_EVIDENCE`, its
`AGENT_TYPE` and `TASK_ID`, and the absolute `DISCOVER_INPUT_DIR`,
`PERSPECTIVE_FILE` and `ORIGINAL_PROMPT_FILE` paths. Restore these as shell-escaped literal assignments
before running this command. Pass the question and perspective through the files.

```bash
probe_rc=0
OCTOPUS_RUN_ID="${RUN_ID:?}" \
OCTOPUS_RESEARCH_EVIDENCE="${OCTOPUS_RESEARCH_EVIDENCE:-true}" \
  bash "${OCTO_RESEARCH_ROOT:?}/scripts/orchestrate.sh" \
  --research-run "${RUN_ID:?}" probe-single "${AGENT_TYPE:?}" \
  --perspective-file "${PERSPECTIVE_FILE:?}" "${TASK_ID:?}" \
  --original-prompt-file "${ORIGINAL_PROMPT_FILE:?}" || probe_rc=$?
printf '%s\n' "$probe_rc" > "${DISCOVER_INPUT_DIR:?}/${TASK_ID:?}.status" || exit 1
exit "$probe_rc"
```

Each agent returns the complete stdout and reads the result file printed on
success. Reuse the same installation for evidence verification.

**Launch order:** Iterate the parsed `FLEET_OUTPUT` order from `build-fleet.sh`. Launch all entries from that runtime fleet in parallel when possible; do not reorder by hardcoded provider names.

**CRITICAL: You are PROHIBITED from:**
- ❌ Researching directly without calling orchestrate.sh probe-single — single-model research misses perspectives that Codex (implementation depth) and Antigravity (ecosystem breadth) bring
- ❌ Using a single `Bash(orchestrate.sh probe)` call — this causes the 120s Bash timeout that this refactor fixes
- ❌ Using web search instead of orchestrate.sh
- ❌ Claiming you're "simulating" the workflow


### STEP 5: Collect Results (MANDATORY - Wait for Background Agents)

**Wait for all background agents to complete.** You will be automatically notified as each finishes.

Collect each completed agent’s output. Restore the recorded `DISCOVER_REQUIRE_ALL`
and original `RUN_ID`. In strict mode, also restore `DISCOVER_INPUT_DIR` and the
planned `DISCOVER_TASK_IDS` array from Step 4.
If the recorded strict policy is enabled,
stop before synthesis if any planned seat failed, timed out, was cancelled, or
has no recorded successful exit. A seat that fails before recording provider
status still counts, because the child shell records `probe-single`'s exit code.

Run the current invocation check before synthesis:

```bash
if [[ "${DISCOVER_REQUIRE_ALL:-}" != true && "${DISCOVER_REQUIRE_ALL:-}" != false ]]; then
  printf '%s\n' 'Restore the Discover policy recorded by the bootstrap before synthesis.' >&2
  exit 78
fi
if [[ "$DISCOVER_REQUIRE_ALL" == true ]]; then
  if [[ ! -d "${DISCOVER_INPUT_DIR:-}" || ! -x "$DISCOVER_INPUT_DIR" ]]; then
    printf '%s\n' 'Restore the private Discover input directory from Step 4 before synthesis.' >&2
    exit 78
  fi
  if [[ -z "${DISCOVER_TASK_IDS[0]:-}" ]]; then
    printf '%s\n' 'Cannot verify strict Discover results without the planned seat roster.' >&2
    exit 78
  fi
  for task_id in "${DISCOVER_TASK_IDS[@]}"; do
    status_file="$DISCOVER_INPUT_DIR/${task_id}.status"
    if [[ ! -f "$status_file" ]] || ! IFS= read -r probe_rc < "$status_file" || [[ "$probe_rc" != 0 ]]; then
      printf 'Strict Discover policy could not verify a successful exit for %s.\n' "$task_id" >&2
      exit 78
    fi
  done
fi
```

For diagnostics scoped to this invocation, run:

```bash
OCTOPUS_RUN_ID="${RUN_ID:?}" OCTOPUS_REQUIRE_ALL=false \
  bash "${OCTO_ROOT:?}/scripts/orchestrate.sh" agent-summary --require-readable || {
  summary_rc=$?
  printf '%s\n' 'Discover could not read the provider summary. See the relevant logs.' >&2
  exit "$summary_rc"
}
```

After the checks finish, remove this invocation's private `DISCOVER_INPUT_DIR`
and its contents. Perform this cleanup even when either check exits nonzero.
On a nonzero exit, stop before synthesis and show the relevant logs, even if the
summary printed some results. Keep the probe results and logs for diagnosis.
In optional-seat mode, once the original ledger is readable and valid again,
repeat the checks with the original run ID and recorded policy. Reuse that
invocation’s probe results without relaunching providers or restoring the
deleted prompt inputs. Apply the same usable-results rule before synthesis.

Base the synthesis decision on this invocation's recorded exits and usable outputs.

**Two usable results are recommended**, as in `synthesize_probe_results()`.

- 0 usable results: Stop before synthesis and show the relevant logs.
- 1 usable result: Warn the user and proceed with reduced coverage. Identify the
  sole contribution and report the missing perspectives.
- 2 or more usable results: Proceed and report any missing perspectives.

Use eligible `ok` and `degraded` results. Timeouts from this run's
`probe-single` calls and execution-contract timeouts are coverage gaps even
with partial output. For legacy artifacts, follow the runtime classification. Failed provider output, context-limit errors, and empty
outputs are evidence of coverage gaps only.
