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

In strict mode, set `DISCOVER_TASK_IDS` to the complete planned task ID roster
from `FLEET_OUTPUT`, including seats that could not launch.

Before creating any prompt files, run the seat receipt setup below using the
recorded policy. Only strict runs create receipts.
If setup fails, stop before writing prompts or launching workers.

Create a private temporary directory outside the checkout for this run's input
files. Save its absolute path as `DISCOVER_INPUT_DIR` and restore it in each
shell that uses it. Use the host's file-writing tool to write the full original
question to one UTF-8 file and each perspective to its own UTF-8 file. Keep the
directory through the Step 5 result check. Stop dispatch for a seat if its input
files could not be written.
Give each agent the resolved `OCTO_RESEARCH_ROOT`, the original `RUN_ID`,
the recorded `DISCOVER_REQUIRE_ALL` and `OCTOPUS_RESEARCH_EVIDENCE`, its
`AGENT_TYPE` and `TASK_ID`, and the absolute `PERSPECTIVE_FILE` and
`ORIGINAL_PROMPT_FILE` paths. Strict seats also need `DISCOVER_STATUS_DIR`.
Restore these as shell-escaped literal assignments. Pass the question and
perspective through the files.

```bash
if [[ "${DISCOVER_REQUIRE_ALL:-}" != true && "${DISCOVER_REQUIRE_ALL:-}" != false ]]; then
  printf '%s\n' 'Restore the Discover policy recorded by the bootstrap before dispatch.' >&2
  exit 78
fi
if [[ "$DISCOVER_REQUIRE_ALL" == true ]]; then
  if [[ ! "${TASK_ID:-}" =~ ^[[:alnum:]_-]+$ ]]; then
    printf '%s\n' 'The Discover seat has an invalid task ID.' >&2
    exit 78
  fi
  if [[ ! -d "${DISCOVER_STATUS_DIR:-}" || -L "${DISCOVER_STATUS_DIR:-}" ]]; then
    printf '%s\n' 'Restore the private Discover seat receipt directory before dispatch.' >&2
    exit 78
  fi
fi
probe_rc=0
OCTOPUS_RUN_ID="${RUN_ID:?}" \
OCTOPUS_RESEARCH_EVIDENCE="${OCTOPUS_RESEARCH_EVIDENCE:-true}" \
  bash "${OCTO_RESEARCH_ROOT:?}/scripts/orchestrate.sh" \
  --research-run "${RUN_ID:?}" probe-single "${AGENT_TYPE:?}" \
  --perspective-file "${PERSPECTIVE_FILE:?}" "${TASK_ID:?}" \
  --original-prompt-file "${ORIGINAL_PROMPT_FILE:?}" || probe_rc=$?
if [[ "$DISCOVER_REQUIRE_ALL" == true ]]; then
  printf '%s\n' "$probe_rc" |
    python3 -I "${OCTO_RESEARCH_ROOT:?}/scripts/helpers/private-atomic-write.py" \
      "$DISCOVER_STATUS_DIR/$TASK_ID.status" || exit 1
fi
exit "$probe_rc"
```

Set up strict seat receipts before dispatch:

```bash
case "${DISCOVER_REQUIRE_ALL:-}" in
  false) ;;
  true)
    if [[ -z "${RUN_ID:-}" || -z "${DISCOVER_TASK_IDS[@]+set}" || -z "${DISCOVER_TASK_IDS[@]:0:1}" ]]; then
      printf '%s\n' 'Restore the Discover run ID and record the planned Discover seat roster before dispatch.' >&2
      exit 78
    fi
    for task_id in "${DISCOVER_TASK_IDS[@]}"; do
      if [[ ! "$task_id" =~ ^[[:alnum:]_-]+$ ]]; then
        printf '%s\n' 'The planned Discover seat roster contains an invalid task ID.' >&2
        exit 78
      fi
    done
    DISCOVER_STATUS_DIR=$(mktemp -d "${TMPDIR:-/tmp}/octo-discover-status.XXXXXX") || exit 78
    if ! printf '%s\n' "$RUN_ID" "${#DISCOVER_TASK_IDS[@]}" "${DISCOVER_TASK_IDS[@]}" > "$DISCOVER_STATUS_DIR/roster"; then
      rm -f -- "$DISCOVER_STATUS_DIR/roster"
      rmdir -- "$DISCOVER_STATUS_DIR"
      printf '%s\n' 'Cannot save the planned Discover seat roster.' >&2
      exit 78
    fi
    printf 'DISCOVER_STATUS_DIR=%q\n' "$DISCOVER_STATUS_DIR"
    ;;
  *)
    printf '%s\n' 'Restore the Discover policy recorded by the bootstrap before dispatch.' >&2
    exit 78
    ;;
esac
```

Save that literal assignment with the original run ID and policy. The roster
and exit receipts live outside the disposable prompt directory.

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
and original `RUN_ID`. In strict mode, also restore `DISCOVER_STATUS_DIR` from
Step 4. The directory holds the original planned roster.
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
  if [[ -z "${DISCOVER_STATUS_DIR:-}" ]]; then
    printf '%s\n' 'Restore the private Discover seat receipt directory before synthesis.' >&2
    exit 78
  fi
  roster="$DISCOVER_STATUS_DIR/roster"
  if [[ ! -f "$roster" || ! -r "$roster" ]]; then
    printf '%s\n' 'Cannot read the planned Discover seat roster.' >&2
    exit 78
  fi
  {
    if ! IFS= read -r receipt_run_id || [[ "$receipt_run_id" != "${RUN_ID:?}" ]]; then
      printf '%s\n' 'The planned Discover seat roster belongs to a different invocation.' >&2
      exit 78
    fi
    if ! IFS= read -r planned_seats || [[ ! "$planned_seats" =~ ^[1-9][0-9]*$ ]]; then
      printf '%s\n' 'Cannot verify strict Discover results without the planned seat count.' >&2
      exit 78
    fi
    checked_seats=0
    seen_tasks=' '
    while IFS= read -r task_id; do
      if [[ ! "$task_id" =~ ^[[:alnum:]_-]+$ || "$seen_tasks" == *" $task_id "* ]]; then
        printf '%s\n' 'The planned Discover seat roster contains an invalid or duplicate task ID.' >&2
        exit 78
      fi
      seen_tasks+="$task_id "
      status_file="$DISCOVER_STATUS_DIR/${task_id}.status"
      if [[ ! -f "$status_file" ]] || ! cmp -s -- "$status_file" <(printf '0\n'); then
        printf 'Strict Discover policy could not verify a successful exit for %s.\n' "$task_id" >&2
        exit 78
      fi
      checked_seats=$((checked_seats + 1))
    done
    if [[ -n "$task_id" ]]; then
      printf '%s\n' 'The planned Discover seat roster contains an unterminated task ID.' >&2
      exit 78
    fi
    if [[ "$checked_seats" != "$planned_seats" ]]; then
      printf '%s\n' 'The planned Discover seat roster is incomplete.' >&2
      exit 78
    fi
  } < "$roster"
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
Keep the strict seat receipt directory through synthesis and handoff publication.
Carry its literal path with the original run ID and recorded policy. If the
ledger check fails, retry once the original ledger is readable and valid. If
synthesis or publication is interrupted, restore the same values and repeat
both checks. Reuse the invocation’s probe results without relaunching providers
or restoring deleted prompts. Apply the same usable-results rule before synthesis.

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
