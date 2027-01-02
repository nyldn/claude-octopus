---
name: skill-intent-contract
description: "Use when starting a complex or ambiguous task that risks scope drift"
metadata:
  short-description: "Agree on outcomes and boundaries before starting a task"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$skill-intent-contract` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


# Intent Contract System

## Purpose

The intent contract creates a **persistent record of user intent** that:
- Captures what the user is trying to accomplish
- Defines success criteria upfront
- Establishes boundaries and constraints
- Travels through the entire workflow
- Validates final outputs against original intent

This closes the loop between intention and delivery.


## Intent Contract Structure

The intent contract is stored in the current resolved plan run directory as `session-intent.md`. Use `scripts/plan-storage.sh` to create or recover that directory; never write a loose intent file into `.claude/`.

```markdown
# Intent Contract

**Created**: [ISO timestamp]
**Workflow**: [discover/embrace/review/etc.]
**Status**: [active/validating/completed]

## Job Statement
What the user is trying to accomplish (JTBD framework).

[User's goal in plain language]

## Success Criteria

### Good Enough
- [Minimum viable success criterion 1]
- [Minimum viable success criterion 2]

### Exceptional
- [Excellence criterion 1]
- [Excellence criterion 2]

## Boundaries
What this should NOT be:
- [Boundary 1: What to avoid]
- [Boundary 2: What's out of scope]

## Context & Constraints

**Stakeholders**: [Who needs this to work for them]
**Existing Assets**: [What to build on]
**Timeline**: [Time constraints if any]
**Technical Constraints**: [Platform, language, dependencies]

## Clarifying Context
[Any answers from the 3-question pattern]

## Task Allocation
**Risk**: [low | intermediate | high]
**Initiative**: [human | AI | shared] — who starts and proposes
**Control**: [human | AI | shared] — who oversees execution as it runs
**Decision rights**: [human | AI] — who has final say on the outcome
**AI role**: [none | executor | collaborator | challenger]
**Execution disposition**: [AI-assisted | human-only | pending-user-decision]
**Escalation decision**: [not-needed | pending | user's recorded resolution]
**Resolved AUTONOMY_MODE**: [supervised | semi-autonomous | loop-until-approved | autonomous | not-applicable (contract-only sentinel)]

## Validation Checklist
- [ ] Meets "good enough" criteria
- [ ] Respects all boundaries
- [ ] Works for all stakeholders
- [ ] Builds on existing assets appropriately
- [ ] Allocation still fits what the task turned out to be
```


## Implementation Instructions

### When to Create Intent Contract

Create an intent contract when:
- User invokes a major workflow (`/octo:embrace`, `$flow-discover`, `/octo:plan`)
- User explicitly asks to "plan" or "set goals" for a task
- A workflow requires multiple phases and validation

**Do NOT create for:**
- Quick, single-action commands
- Simple file reads or searches
- Conversational questions

### Step 0: Allocate the work before scoping it

Run this before capturing intent. The question is not how to run the task across
agents but whether it should be delegated at all, and if so, which parts of the
authority go where. Framework: Afroogh, Varshney & D'Cruz (2025), *A Task-Driven
Human-AI Collaboration* ([arXiv:2505.18422](https://arxiv.org/abs/2505.18422)).

**Classify risk.** Complexity is already scored elsewhere — defer to
`estimate_complexity` and `classify_cynefin` in `scripts/lib/routing.sh` rather
than re-deriving it. Risk is a separate axis that nothing in the codebase
measures, so judge it here on three questions:

- **Irreversibility** — can the effect be undone, and at what cost?
- **Consequence** — is anything material at stake: safety, money, data, users?
- **Accountability** — is a specific person expected to answer for the outcome?

| Risk | Reading |
|------|---------|
| **Low** | Reversible, no material consequence, no named accountability. |
| **Intermediate** | Reversible only at real cost, or consequence is unclear. |
| **High** | Irreversible, materially consequential, or someone must answer for it. |

**Allocate the three dimensions separately.** They are independent, and treating
them as one axis is the mistake this step exists to prevent. People readily hand
AI the *initiative* on unfamiliar work while keeping control and decision rights
— an allocation a single autonomy slider cannot express.

- **Initiative** — who starts, proposes, drafts.
- **Control** — who oversees execution while it runs.
- **Decision rights** — who has final say on the result.

Record every outcome explicitly:

| Risk / complexity | Initiative | Control | Decision rights | AI role | Execution disposition | Escalation decision | Mode |
|---|---|---|---|---|---|---|---|
| Low / low | AI | AI | AI | executor | AI-assisted | not-needed | `autonomous` |
| Low / high | shared | human | human | collaborator | AI-assisted | not-needed | `loop-until-approved` |
| High / low | human | human | human | executor | AI-assisted | not-needed | `supervised` |
| High / high | human | human | human | challenger | AI-assisted | not-needed | `supervised` |

The High / high allocation is adversarial: the human leads while AI attacks the
proposed decision as a deliberate counterweight to the human's own bias. In High /
low work, AI may execute only the bounded actions the human directly approves.

**The rule that inverts.** For **intermediate-risk** work where uncertainty is
highest, the cited evidence says avoid AI entirely — "neither as a gatekeeper nor
as a second opinion". This contradicts the smooth intuition that middling risk
implies middling involvement, and it also sits in tension with the same paper's
broader claim that complete human autonomy is rarely justified. That tension is
real and unresolved; surface it to the user and let them decide rather than
quietly picking a side.

**Resolve to a setting.** The workflow engine reads one variable,
`AUTONOMY_MODE`, with four values:

| Allocation | `AUTONOMY_MODE` |
|---|---|
| Human holds control and decision rights, approving each phase | `supervised` |
| AI runs; human is pulled in on failures and quality gates | `semi-autonomous` |
| AI runs and iterates; human holds final decision rights | `loop-until-approved` |
| AI holds all three | `autonomous` |

Record the three dimensions *and* the resolved mode. The mapping is lossy: one
axis cannot represent three independent allocations, so a contract that stores
only the mode loses the reason it was chosen. That record is what a later
reviewer needs when the allocation turns out to have been wrong.

`not-applicable` is a persisted, contract-only sentinel for human-only work; it
is not a fifth runtime value and must not be passed to the workflow engine.

For intermediate risk, record `Execution disposition: pending-user-decision`.
Record `Escalation decision: pending`, then stop before execution.
In the current plan run, edit only the Task Allocation section of an existing
contract. If there is no contract yet, create one with the pending allocation.
Record `pending` for any allocation fields the user has yet to decide.
Ask the user to choose human-only handling or a specific documented AI allocation.
Record their answer, rewrite the Task Allocation fields to match it, and change
`Escalation decision` to the user's resolution before continuing. For a human-only
resolution, record `AI role: none` and `Resolved AUTONOMY_MODE: not-applicable`;
human-only `not-applicable` must not be passed to the workflow engine. Resolve to the
supported human-only behavior and do not execute AI work in that state.

For a documented AI-assisted resolution, record every Task Allocation field:

- `Initiative`, `Control`, `Decision rights`, and `AI role` from the chosen allocation
- `Execution disposition: AI-assisted`
- `Escalation decision: user's recorded resolution`
- `Resolved AUTONOMY_MODE`: exactly one of `supervised`, `semi-autonomous`,
  `loop-until-approved`, or `autonomous`, mapped using the table above

Validate the selected runtime mode and only then execute. The runtime must reject
`not-applicable` and every unknown or unsupported mode before workflow execution rather
than defaulting to autonomous behavior.

### Step 1: Capture Intent

After asking the 3 clarifying questions in a workflow, prompt the user to define:

```javascript
AskUserQuestion({
  questions: [
    {
      question: "What are you ultimately trying to accomplish?",
      header: "Goal",
      multiSelect: false,
      options: [
        {label: "Let me describe it", description: "I'll write my own goal statement"},
        {label: "Make a decision", description: "Choose between options"},
        {label: "Create deliverable", description: "Build something specific"},
        {label: "Understand a problem", description: "Research and learn"}
      ]
    },
    {
      question: "What defines success for this?",
      header: "Success",
      multiSelect: true,
      options: [
        {label: "Clear recommendation", description: "Know what to do next"},
        {label: "Working implementation", description: "Code that functions"},
        {label: "Team alignment", description: "Everyone understands"},
        {label: "Problem solved", description: "Issue is resolved"}
      ]
    },
    {
      question: "What should this NOT be or do?",
      header: "Boundaries",
      multiSelect: true,
      options: [
        {label: "Over-engineered", description: "Keep it simple"},
        {label: "Incomplete", description: "Must be production-ready"},
        {label: "Disconnected", description: "Must fit our architecture"},
        {label: "Risky", description: "Avoid experimental approaches"}
      ]
    }
  ]
})
```

If user selects "Let me describe it", follow up with a text prompt for their custom goal.

### Step 2: Write Intent Contract File

After capturing intent in Step 1, populate the `TASK_*` values from Step 0 and
save them in the current plan run's `session-intent.md`. For allocation-only
updates, edit the Task Allocation section. `TASK_ALLOCATION_MODE` records the
decision in the contract.
The writer preserves the saved contract’s mode, ownership and access control list and replaces it
only after the complete draft is written.
If the saved contract is read-only, is a symbolic link, or has multiple hard links, preserve it and report the failed save.
The caller must be able to preserve the existing owner and group. After an interruption, check the
saved contract before retrying because the writer may have finished publishing the complete draft.
The writer checks for changes before publishing. Coordinate saves if another process can edit the
same contract, since the file can still change between that check and publication.
Pass a mode to the workflow engine only after validating an AI-assisted allocation.

```bash
: "${TASK_RISK:?Record the task risk}" "${TASK_INITIATIVE:?Record the initiative}"
: "${TASK_CONTROL:?Record the control}" "${TASK_DECISION_RIGHTS:?Record the decision rights}"
: "${TASK_AI_ROLE:?Record the AI role}" "${TASK_EXECUTION_DISPOSITION:?Record the execution disposition}"
: "${TASK_ESCALATION_DECISION:?Record the escalation decision}" "${TASK_ALLOCATION_MODE:?Record the allocation mode}"
if [[ "$TASK_EXECUTION_DISPOSITION" == pending-user-decision ]]; then
    printf '%s\n' 'Update only the Task Allocation section while the decision is pending.' >&2
    exit 1
fi
if ! contract_created_at=$(date -u +"%Y-%m-%dT%H:%M:%SZ") || [[ -z "$contract_created_at" ]]; then
    printf '%s\n' 'Could not generate the intent contract timestamp.' >&2
    exit 1
fi
PLAN_STORAGE="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/plan-storage.sh"
OCTO_PLAN_DIR="$("$PLAN_STORAGE" current "$PWD" 2>/dev/null || "$PLAN_STORAGE" create "$PWD")" || exit 1
(
    umask 077
    contract_stage=''
    trap 'if [[ -n "$contract_stage" ]]; then
        if [[ "$OSTYPE" == darwin* && -f "$contract_stage/session-intent.md" &&
              ! -L "$contract_stage/session-intent.md" ]]; then
            chmod -N "$contract_stage/session-intent.md" || true
        fi
        rm -f -- "$contract_stage/session-intent.md"
        rmdir -- "$contract_stage"
    fi' EXIT
    trap 'exit 129' HUP
    trap 'exit 130' INT
    trap 'exit 143' TERM
    contract_stage=$(mktemp -d "${OCTO_PLAN_DIR}/.session-intent.md.tmp.XXXXXX") || exit 1
    [[ -d "$contract_stage" && ! -L "$contract_stage" && -O "$contract_stage" ]] || exit 1
    if [[ "$OSTYPE" == darwin* ]]; then
        # Inherited ACL entries can grant directory access despite mode 0700.
        chmod -N "$contract_stage" || exit 1
    fi
    contract_tmp="$contract_stage/session-intent.md"
    contract_path="${OCTO_PLAN_DIR}/session-intent.md"
    check_contract_destination() {
        contract_metadata=''
        contract_acl=''
        if [[ -L "$contract_path" ]]; then
            printf '%s\n' 'The saved intent contract is a symbolic link.' >&2
            exit 1
        fi
        if [[ -e "$contract_path" && ! -f "$contract_path" ]]; then
            printf '%s\n' 'The saved intent contract must be a regular file.' >&2
            exit 1
        fi
        if [[ -f "$contract_path" ]]; then
            if [[ "$OSTYPE" == darwin* ]]; then
                # Keep the full mode and subsecond change time for the comparison.
                contract_metadata=$(stat -f '%p %u %g %l %d:%i %.9Fc' "$contract_path") || exit 1
                # Long listings print the ACL. chmod expects inheritance as a flag.
                contract_acl=$(set -o pipefail; LC_ALL=C ls -bdel "$contract_path" |
                    sed -En '/^ *[0-9]+: / {
                        s/^ *[0-9]+: //
                        s/ inherited (allow|deny) (.*)$/ \1 \2,inherited/
                        s/^(.*) (allow|deny) (.*)$/\1:\2:\3/p
                    }') || exit 1
            else
                # GNU stat's ctime includes subsecond ACL and other metadata changes.
                contract_metadata=$(stat -c '%a %u %g %h %d:%i %z' "$contract_path") || exit 1
            fi
            local contract_links
            read -r contract_mode contract_uid contract_gid contract_links _ <<< "$contract_metadata" || exit 1
            if [[ "$contract_links" != 1 ]]; then
                printf '%s\n' 'The saved intent contract has multiple hard links.' >&2
                exit 1
            fi
            if [[ ! -w "$contract_path" ]] || (( (8#$contract_mode & 0222) == 0 )); then
                printf '%s\n' 'The saved intent contract is read-only.' >&2
                exit 1
            fi
        fi
    }
    check_contract_destination
    contract_saved_metadata="$contract_metadata"
    contract_saved_acl="$contract_acl"
    # The staging directory is private. Refuse to overwrite a pre-existing draft.
    [[ ! -e "$contract_tmp" && ! -L "$contract_tmp" ]] || exit 1
    set -o noclobber
    cat > "$contract_tmp" <<EOF || exit 1
# Intent Contract

**Created**: ${contract_created_at}
**Workflow**: ${WORKFLOW_NAME}
**Status**: active

## Job Statement
${USER_GOAL}

## Success Criteria

### Good Enough
${MIN_SUCCESS_CRITERIA}

### Exceptional
${EXCEPTIONAL_CRITERIA}

## Boundaries
What this should NOT be:
${BOUNDARIES}

## Context & Constraints

**Stakeholders**: ${STAKEHOLDERS}
**Timeline**: ${TIMELINE}

## Clarifying Context
${THREE_QUESTION_ANSWERS}

## Task Allocation
**Risk**: ${TASK_RISK}
**Initiative**: ${TASK_INITIATIVE}
**Control**: ${TASK_CONTROL}
**Decision rights**: ${TASK_DECISION_RIGHTS}
**AI role**: ${TASK_AI_ROLE}
**Execution disposition**: ${TASK_EXECUTION_DISPOSITION}
**Escalation decision**: ${TASK_ESCALATION_DECISION}
**Resolved AUTONOMY_MODE**: ${TASK_ALLOCATION_MODE}

## Validation Checklist
- [ ] Meets "good enough" criteria
- [ ] Respects all boundaries
- [ ] Works for all stakeholders
EOF
    [[ -f "$contract_tmp" && ! -L "$contract_tmp" && -O "$contract_tmp" ]] || exit 1
    if [[ -n "$contract_saved_metadata" ]]; then
        chown "$contract_uid:$contract_gid" "$contract_tmp" || exit 1
        if [[ "$OSTYPE" == darwin* ]]; then
            # Strip the file type bits from the full mode returned by BSD stat.
            printf -v contract_mode '%04o' "$((8#$contract_mode & 07777))" || exit 1
            chmod "$contract_mode" "$contract_tmp" || exit 1
            if [[ -n "$contract_saved_acl" ]]; then
                chmod -E "$contract_tmp" <<< "$contract_saved_acl" || exit 1
            else
                chmod -N "$contract_tmp" || exit 1
            fi
        elif [[ -r "$contract_path" ]]; then
            cp --attributes-only --preserve=mode -- "$contract_path" "$contract_tmp" || exit 1
        else
            # GNU cp opens its source for reading even when copying only metadata.
            chmod "$contract_mode" "$contract_tmp" || exit 1
            (set -o pipefail; getfacl -cnp -- "$contract_path" | setfacl --set-file=- -- "$contract_tmp") || exit 1
        fi
    fi
    check_contract_destination
    if [[ "$contract_metadata" != "$contract_saved_metadata" || "$contract_acl" != "$contract_saved_acl" ]]; then
        printf '%s\n' 'The saved intent contract changed during staging.' >&2
        exit 1
    fi
    [[ -f "$contract_tmp" && ! -L "$contract_tmp" ]] || exit 1
    mv -f -- "$contract_tmp" "${OCTO_PLAN_DIR}/"
) || exit 1
```

### Step 3: Reference During Execution

Throughout the workflow, recover the current plan directory with `plan-storage.sh current "$PWD"` and periodically read its `session-intent.md` to:
- Stay aligned with user goals
- Make decisions consistent with boundaries
- Keep stakeholders in mind

At key decision points, explicitly say:
```
Checking against intent contract: [reference specific criterion]
```

### Step 4: Validate at End

When the workflow completes, read the resolved plan directory's `session-intent.md` and validate:

**Validation Process:**

1. **Read the intent contract**
2. **Check each success criterion:**
   - ✓ Met - explain how
   - ✗ Not met - explain why and what's needed
   - ~ Partially met - explain gaps

3. **Check boundaries:**
   - ✓ Respected - confirm
   - ✗ Violated - explain what happened

4. **Generate validation report:**

```markdown
# Validation Report

## Success Criteria Check

### Good Enough Criteria
- [✓] Criterion 1: [How it was met]
- [✗] Criterion 2: [Why not met, what's needed]

### Exceptional Criteria
- [~] Criterion 1: [Partial progress explanation]

## Boundary Check
All boundaries respected: [Yes/No]
- Boundary 1: [✓/✗] [Explanation]

## Gaps & Next Steps
[If any criteria not met, list concrete next steps]

## Overall Assessment
[Summary: Does this fulfill the original intent?]
```

5. **Present to user:**
   - Show the validation report
   - Ask if they want to address any gaps
   - Update intent contract status to "completed" or "validating"

### Step 5: Update Intent Contract Status

Update the `Status` field in the resolved plan directory's `session-intent.md`:
- `active` → workflow in progress
- `validating` → checking against criteria
- `completed` → all criteria met, boundaries respected
- `incomplete` → some criteria not met, gaps identified


## Integration with Workflows

### Embrace Workflow

```
1. Ask 3 clarifying questions (scope, focus, autonomy)
2. Create intent contract
3. DISCOVER phase (reference intent)
4. DEFINE phase (reference intent)
5. DEVELOP phase (reference intent)
6. DELIVER phase (reference intent)
7. Validate against intent contract
8. Present validation report
```

### Discover Workflow

```
1. Ask 3 clarifying questions (depth, focus, output)
2. Create intent contract
3. Execute multi-provider research
4. Synthesize findings
5. Validate against intent contract
6. Present validation report
```

### Plan Workflow (Future)

```
1. Capture comprehensive intent
2. Create intent contract
3. Route to appropriate workflows
4. Execute custom sequence
5. Validate against intent contract
6. Present validation report
```


## Example Intent Contract

```markdown
# Intent Contract

**Created**: 2026-01-21T15:30:00Z
**Workflow**: embrace
**Status**: active

## Job Statement
Build a user authentication system that our team can implement and maintain.

## Success Criteria

### Good Enough
- Team understands what to build
- Clear technical approach selected
- Security considerations documented
- Implementation plan with steps

### Exceptional
- Multiple authentication methods evaluated
- Security audit performed
- Code examples provided
- Integration tests included

## Boundaries
What this should NOT be:
- Over-engineered with unnecessary features
- Disconnected from our existing Node.js/Express stack
- Experimental or unproven technologies

## Context & Constraints

**Stakeholders**: Development team (5 engineers), Product manager
**Existing Assets**: Express.js API, PostgreSQL database
**Timeline**: Need to start implementation next sprint
**Technical Constraints**: Must work with Express.js, PostgreSQL

## Clarifying Context

**Scope**: Medium feature (multiple components)
**Focus Areas**: Security, Architecture design
**Autonomy**: Supervised (review after each phase)

## Validation Checklist
- [ ] Meets "good enough" criteria
- [ ] Respects all boundaries
- [ ] Works for all stakeholders
- [ ] Builds on existing assets appropriately
```


## Benefits

**For Users:**
- Clear expectations set upfront
- No forgotten requirements
- Validation against original goals
- Closed-loop accountability

**For Workflows:**
- Clear success criteria to optimize for
- Boundaries to constrain solutions
- Context for better decisions
- Validation framework built-in


**Ready to use!** Workflows can now create and validate against persistent intent contracts.
