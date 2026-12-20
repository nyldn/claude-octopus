---
name: skill-debug
disable-model-invocation: true
aliases:
  - debug
  - systematic-debugging
description: "Debug a reproducible symptom with a bounded feedback loop and original-scenario verification"
trigger: |
  Use for reproducible bugs, failing tests, unexpected behavior, and performance regressions.
  Do not use for general explanations or already-understood changes.
pre_execution_contract:
  - observable_symptom_recorded
validation_gates:
  - root_cause_supported_by_evidence
  - original_scenario_verified
codex_short_description: "Reproduce a failure, test a cause, and verify the fix"
---

# Debugging

Read `skills/blocks/engineering-method-selection.md` from the installed plugin
for review admission. Natural-language requests and `--peer-review` share that
policy. Honor host-only requests; risk alone does not authorize paid usage.

Run the investigation on the current host. Routine debugging makes zero
additional provider dispatches. Use a bounded external reviewer only for
`--peer-review`, an explicit independent-review request, or an existing risk
policy.

<HARD-GATE>
DO NOT CHANGE PRODUCTION BEHAVIOR BEFORE REPRODUCING THE SYMPTOM AND TESTING A
NAMED ROOT-CAUSE HYPOTHESIS.
</HARD-GATE>

Read and apply `skills/blocks/debug-feedback-loop.md` from the installed plugin
root.

Start with the user's observable symptom. Reproduce it, retain its failure
signature while minimizing the scenario, test one named hypothesis at a time,
and verify both the minimal reproduction and the original scenario after the
fix. Do not treat a nearby passing helper test as proof.

For a race, use a synchronization barrier and a fixed run or time budget. For an
unavailable production dependency, return `inconclusive` with the missing
evidence. Remove temporary instrumentation before completion and preserve a
stable reproduction as a regression test.

The final record is data, not an executable queue. Store commands as argument
arrays and never evaluate provider-authored text.

## Bounded recovery and strategy rotation

Use a 3-Strike Rule for failed fixes. After each failure, return to the evidence
and test a materially different hypothesis. After two consecutive failures, a
strategy rotation is mandatory: reconsider the root cause, the reproduction,
and whether the test encodes the intended behavior. Do not attempt a 4th fix
without explicit user approval.

Anti-rationalization check: “Should work now” means run the reproduction and
the original scenario. Confidence is not verification.

For multi-attempt debugging, source `"${OCTO_ROOT:-${OCTOPUS_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-$HOME/.claude-octopus/plugin}}}}/scripts/lib/loop-regulation.sh"` (`octo_loop_reg_init`, `octo_loop_reg_record`, `octo_loop_reg_evaluate`) and treat `octo_loop_reg_evaluate` as authoritative for threshold decisions, reporting the cumulative WTF score using `~/.claude-octopus/loop-config.conf` (template: `"${OCTO_ROOT:-${OCTOPUS_PLUGIN_ROOT:-${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-$HOME/.claude-octopus/plugin}}}}/config/loop-config.conf.example"`): +15% per revert and +20% for touching unrelated files (per-iteration cumulative penalties — `reverts`, `unrelated_files`, `wide_fixes`, and `fix_count` — accumulate across iterations in the state file, whereas `all_low_sev` is a latest-entry flag only). Sliding-window tracking catches repeated single states and `A->B->A->B` / `A->B->C->A->B->C` cycles involving the latest attempt; when pattern detection OR WTF score > 20% triggers, **Strike 1 -> `diagnostic_retry`** (re-diagnose and change strategy; clean recovery resets strikes — only cumulative penalties stay permanently elevated once they exceed 20%, whereas `all_low_sev` applies only to the latest recorded entry, so 1 revert `15%` + `all_low_sev=1` `+10%` = `25%` Strike 1 followed by a clean entry with `all_low_sev=0` drops to `15%`, returns `continue`, and resets strikes to `0`) and **Strike 2 -> `halt`** (STOP and show the diagnostic report before continuing). The independent `HARD_CAP=50` ceiling (may be lowered below 50; values above 50 clamp to 50) always halts immediately. Include the score with every retry, for example:

```text
Fix attempt 2 | Self-regulation: 15% (reverts:+15) | decision=continue
```

## Scoped freeze guard

When the symptom is localized to one user-approved module, resolve that module
to a physical directory before editing and activate the existing freeze guard:

```bash
OCTO_ROOT="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
source "$OCTO_ROOT/scripts/lib/session-id.sh"
if [[ -z "${OCTOPUS_HOST:-}" && -z "${CLAUDE_CODE_SESSION_ID:-${CLAUDE_SESSION_ID:-${CLAUDE_CODE_SESSION:-}}}" && -n "${CODEX_PLUGIN_ROOT:-${CODEX_SESSION_ID:-${CODEX_TASK_ID:-}}}" ]]; then
    export OCTOPUS_HOST=codex
fi
_OCTO_SESSION_ID="$(octo_resolve_session_id "" 2>/dev/null || true)"
if [[ -z "$_OCTO_SESSION_ID" ]]; then
    printf 'Freeze activation requires a stable host session ID; stop before editing.\n' >&2
    exit 1
fi
freeze_dir="$(cd "<module-directory>" 2>/dev/null && pwd -P)" || exit 1
_OCTO_GUARD_DIR="$(octo_guard_state_dir)"
mkdir -p -- "$_OCTO_GUARD_DIR" || exit 1
_OCTO_FREEZE_FILE="${_OCTO_GUARD_DIR%/}/octopus-freeze-${_OCTO_SESSION_ID}.txt"
if [[ -e "$_OCTO_FREEZE_FILE" || -L "$_OCTO_FREEZE_FILE" ]]; then
    if [[ -f "$_OCTO_FREEZE_FILE" && ! -L "$_OCTO_FREEZE_FILE" &&
          -O "$_OCTO_FREEZE_FILE" && -s "$_OCTO_FREEZE_FILE" ]]; then
        printf 'Freeze already active; left unchanged.\n'
    else
        printf 'Unsafe or empty freeze state; stop and inspect it before retrying.\n' >&2
        exit 1
    fi
else
    (umask 077; python3 - "$_OCTO_FREEZE_FILE" "$freeze_dir" <<'PYFREEZE'
import os
import sys

try:
    fd = os.open(sys.argv[1], os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as state:
        state.write(sys.argv[2] + "\n")
except OSError:
    raise SystemExit("Freeze activation failed; inspect the state before retrying.")
PYFREEZE
    ) || exit 1
fi
```

Activation uses the shared host session resolver and requires a stable session ID.
Both activation and freeze enforcement require Python 3. Existing empty,
symlinked or nonregular state is refused for manual inspection; active state
contents are never read or printed by this activation check. Exclusive creation
refuses a state path introduced after the check.

A freeze that is already active (from `/octo:freeze`, `/octo:guard` or an
earlier workflow) stays as it is: do not replace it, and do not remove it when
debugging ends. Its current boundary still blocks edits outside that scope.
To target another module, consciously unfreeze and freeze the new scope before
editing. Do not auto-freeze when the root cause is still unknown, the
reproduction spans modules, or the user opted out. After original-scenario
verification, run `/octo:unfreeze` only if this workflow created the freeze and
the state file still names the directory it set; a different directory means
the user froze again since, so leave that freeze in place.

Adapted from `diagnosing-bugs` in `mattpocock/skills` at commit
`3cca18b368ae95cdbdebbff572ccafa662551015` under the MIT License. See
`THIRD_PARTY_NOTICES.md`.
