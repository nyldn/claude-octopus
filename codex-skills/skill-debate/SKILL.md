---
name: skill-debate
description: "Structured multi-provider AI debates between Claude and available advisors — use for critical decisions"
metadata:
  short-description: "Compare competing approaches through a provider debate"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$skill-debate` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


# AI Debate Hub Skill v4.8

For full flag precedence, invocation examples, clarifying-question templates, synthesis templates, worked examples, and export options, see [`references/reference.md`](references/reference.md).

## MANDATORY COMPLIANCE — DO NOT SKIP

**When this skill is invoked, you MUST dispatch the debate advisors through `orchestrate.sh` and synthesize their positions. You are PROHIBITED from:**
- Simulating advisor responses yourself instead of dispatching real providers via `orchestrate.sh`
- Deciding the question is "too simple" and answering single-model, skipping provider checks, or dropping an available advisor (including `agy`) silently

## ⚠️ MANDATORY: Visual Indicators Protocol

**Before starting a debate, run Step 1 and display the banner** (include Sonnet only when `SONNET_STATUS=available`):

```
🐙 **CLAUDE OCTOPUS ACTIVATED** - AI Debate Hub
🐙 Debate: [Topic/question being debated]
Participants: 🔴 Codex CLI | 🟡 Antigravity CLI | 🟠 Sonnet (if available) | 🐙 current host model - Moderator and synthesis | 🟢 Copilot CLI / 🟤 Qwen CLI (if available)
```

## CRITICAL: External CLI Syntax (v0.101.0+)

Dispatch every external advisor through Octopus routing in the advisor role (never call provider CLIs directly or use removed flags like `--skip-git-repo-check`, `-q`, `-y`, `--approval-mode`):

```bash
OCTOPUS_SPAWN_ROLE=advisor "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/orchestrate.sh" spawn "$advisor" "$prompt"
```

You are current host model, a **participant and moderator** consulting external advisors (Codex, Antigravity, and other available providers) plus an allowed Sonnet analyst through the native Claude Code Agent route (non-Claude hosts require two external advisor results instead of relabeling a subagent as Sonnet). For interface-design debates, load `codex-skills/blocks/architecture-simplification.md`, give each advisor the same revision, and preserve evidence-backed minority findings.

**Flags summary:** `-r/--rounds N` (1-10, default 1; explicit `--rounds` overrides style), `-d/--debate-style` (`quick`|`thorough`|`adversarial`|`collaborative`), `--mode` (`cross-critique`|`blinded`), `-m/--moderator-style`, `-a/--advisors`, `-o/--out-dir`, `-p/--path`, `-c/--context-file`, `-w/--max-words` (300), `-t/--topic`, `-s/--synthesize`. Details in [`references/reference.md`](references/reference.md).

## Implementation Steps

When the user invokes `$skill-debate`:

### Step 1: Check Provider Availability & Display Banner

**MANDATORY: You MUST use the native shell command tool to run this provider check BEFORE displaying the banner. Do NOT skip it. Do NOT assume availability.**
For provider checks, never use `grep -P`; use portable `grep -E`/`case` checks and capture the exit code so missing optional CLIs do not fail open or abort the command.

```bash
OCTO_ALLOWED_PROVIDERS="${OCTO_ALLOWED_PROVIDERS:-}" bash <<'OCTO_BASH'
plugin_root="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}"
bash "$plugin_root/scripts/helpers/check-providers.sh" || exit "$?"
if source "$plugin_root/scripts/lib/consultative-advisors.sh" && octo_consultative_host_allowed; then
    printf 'SONNET_STATUS=available\n'
else
    printf 'SONNET_STATUS=unavailable\n'
fi
OCTO_BASH
```

**Use the ACTUAL results below. PROHIBITED: Showing only "🔵 Claude: Available ✓" without listing all providers.**

Then display the banner with real provider status:
```
🐙 **CLAUDE OCTOPUS ACTIVATED** - AI Debate Hub
🐙 Debate: [Topic/question being debated]

Provider Availability:
🔴 Codex CLI: [Available ✓ / Not installed ✗]
🟡 Antigravity CLI: [Available ✓ / Not installed ✗]
🧭 Antigravity CLI: [Available ✓ / Not installed ✗]
🤖 Grok CLI (xAI): [Available ✓ / Not installed ✗]
🟠 Sonnet: [status from SONNET_STATUS]
🐙 current host model: Available ✓ (Moderator and participant)
```

For Sonnet, show `Available via the native host subagent tool` only when the check
prints `SONNET_STATUS=available`. Otherwise show `Unavailable for this host or
provider allowlist` and omit Sonnet from the participant roster.

> **🧭 Antigravity availability:** Antigravity CLI = the `agy` binary; judge availability only via `command -v agy` (as `check-providers.sh` does), never from the `antigravity` desktop shortcut.

**If providers are missing:**
- If all external providers are unavailable: Inform user that debate requires at least one external provider and suggest running `$sys-configure` to configure them
- If one or more providers are unavailable: Note which providers are missing and proceed with available provider(s) and Claude

### Step 2: Ask Clarifying Questions

Use `AskUserQuestion` to confirm Goal, Evaluation mode (`cross-critique` vs `blinded` independent evaluation), Priority (Performance / Security / Maintainability / Cost), and Context/Constraints (full JSON prompt in [`references/reference.md`](references/reference.md)). Set `DEBATE_MODE` from explicit `--mode`, or `blinded` for Independent evaluation, else `cross-critique`.

### Step 3: Parse Arguments & Build Debate Fleet

The blocks that load `consultative-advisors.sh` run under bash even when the host
shell is zsh, where each one runs as a separate bash process. No block sees the
variables an earlier block set, so set each block's inputs first: before the
heredoc as exported assignments for a wrapped block, before the block otherwise.
Take them from the user's request and from the values earlier blocks print. Insert every carried
value as a single-quoted shell literal, escaping each embedded single quote as
`'\''`, or generate the complete value with Python's `shlex.quote`. This keeps
quotes, dollar signs, backticks and newlines literal instead of executing them.
Keep user values outside the fixed heredoc, so a request line equal to
`OCTO_BASH` cannot terminate it.

```bash
# Runs under bash even when the host shell is zsh.
export QUESTION='Should we use Redis or in-memory cache?'
if [ -n "${BASH_VERSION:-}" ]; then eval "$(cat)"; else env "OCTO_ALLOWED_PROVIDERS=${OCTO_ALLOWED_PROVIDERS:-}" bash -c "$(cat)"; fi <<'OCTO_BASH'
# Extract question and flags
ROUNDS=3
STYLE="thorough"

# Dynamic advisor selection — the fleet builder remains the admission authority.
CONSULTATIVE_LIB="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/lib/consultative-advisors.sh"
ADVISOR_SELECTOR="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/helpers/select-fleet-advisors.sh"
source "$CONSULTATIVE_LIB" || exit 1
HOST_CLAUDE_ALLOWED=false
HOST_ADVISOR_SUCCESS=0
if octo_consultative_host_allowed; then
  HOST_CLAUDE_ALLOWED=true
fi
REQUIRED_EXTERNAL_ADVISORS=$(octo_consultative_required_external_count)
if ! ADVISORS=$("$ADVISOR_SELECTOR" debate standard "$QUESTION"); then
  echo "No eligible external debate advisors are available." >&2
  exit 1
fi
printf 'HOST_CLAUDE_ALLOWED=%s\nREQUIRED_EXTERNAL_ADVISORS=%s\nADVISORS=%s\nROUNDS=%s\nSTYLE=%s\n' \
  "$HOST_CLAUDE_ALLOWED" "$REQUIRED_EXTERNAL_ADVISORS" "$ADVISORS" "$ROUNDS" "$STYLE"
OCTO_BASH
```

**The `build-fleet.sh debate` command** selects up to 3 debaters from different model families (for example, codex/OpenAI, agy/Google Antigravity, and copilot/Microsoft) to maximize training-bias diversity. Do not hardcode provider pairs; use the runtime `ADVISORS` list.

### Step 4: Setup Debate Folder

Run this block in a fresh shell. Restore the printed fleet settings, the mode
from Step 2, and the original question and clarifying answers using the literal
quoting rule above.

```bash
QUESTION='[Original question from Step 3]'
ROUNDS='[ROUNDS printed by Step 3]'
STYLE='[STYLE printed by Step 3]'
DEBATE_MODE='[DEBATE_MODE from Step 2]'
ADVISORS='[ADVISORS printed by Step 3]'
USER_GOAL='[Primary goal from Step 2]'
USER_PRIORITY='[Priority factor from Step 2]'
USER_CONSTRAINTS='[Constraints from Step 2]'
# Allocate a new directory even when several debates share a session.
DEBATE_BASE_DIR="${HOME}/.claude-octopus/debates/${CLAUDE_CODE_SESSION:-./debates}"
mkdir -p "$DEBATE_BASE_DIR" || exit 1
DEBATE_DIR=$(mktemp -d "${DEBATE_BASE_DIR}/debate-XXXXXXXX") || exit 1
DEBATE_ID=${DEBATE_DIR##*/}
mkdir "$DEBATE_DIR/rounds" || exit 1

# Write context.md
cat > "${DEBATE_DIR}/context.md" <<EOF || exit 1
# Debate: ${QUESTION}

**Debate ID**: ${DEBATE_ID}
**Rounds**: ${ROUNDS}
**Style**: ${STYLE}
**Mode**: ${DEBATE_MODE}
**Advisors**: ${ADVISORS}
**Started**: $(date -u +"%Y-%m-%dT%H:%M:%SZ")

## Question
${QUESTION}

## Clarifying Context

**Primary Goal**: ${USER_GOAL}
**Priority Factor**: ${USER_PRIORITY}
**Constraints**: ${USER_CONSTRAINTS}

## Additional Context
[Any relevant context from user's message or files]
[If claude-mem is installed, search for past debates or decisions on this topic using its MCP tools]
EOF

# Encode user text as JSON data rather than shell-generated JSON syntax.
python3 -I - "$DEBATE_DIR/state.json" "$DEBATE_ID" "$QUESTION" "$ROUNDS" \
  "$DEBATE_MODE" "$ADVISORS" "$USER_GOAL" "$USER_PRIORITY" "$USER_CONSTRAINTS" <<'PY_DEBATE_STATE' || exit 1
from datetime import datetime, timezone
from pathlib import Path
import json
import sys
path, run_id, question, rounds, mode, advisors, goal, priority, constraints = sys.argv[1:]
rounds = int(rounds)
if not 1 <= rounds <= 10:
    raise SystemExit('Debate rounds must be between 1 and 10')
if mode not in ('blinded', 'cross-critique'):
    raise SystemExit('Debate mode must be blinded or cross-critique')
state = {
    'debate_id': run_id, 'question': question,
    'rounds_total': rounds, 'rounds_completed': 0, 'mode': mode,
    'advisors': [seat.strip() for seat in advisors.split(',') if seat.strip()],
    'user_context': {'goal': goal, 'priority': priority, 'constraints': constraints},
    'status': 'active',
    'created_at': datetime.now(timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ'),
}
with Path(path).open('w', encoding='utf-8') as stream:
    json.dump(state, stream, ensure_ascii=False, indent=2)
    stream.write('\n')
PY_DEBATE_STATE
printf 'DEBATE_DIR=%s\n' "$DEBATE_DIR"
```

### Step 5: Conduct Rounds

Read the mode from this run's `state.json`. If resuming an older run without a
saved mode, recover the original choice from the conversation and record it in
the `mode` field before continuing. If you already read any advisor responses
in a blinded run, tell the user that independence was lost before proceeding.

#### 5.1: Save Blinded Analysis and Launch External Advisors

In blinded mode, save your analysis for every round before launching any advisors.
Use only the question and source material. Save the first note as
`rounds/r001_claude.md` and use the corresponding round number for each later
note. Confirm all notes are saved before launching external advisors or Sonnet.
Keep the notes for final synthesis even if a background completion includes
response text. During the rounds, check completion status and artifact
presence. Keep advisor responses separate until final synthesis.

In cross-critique mode, write the moderator's analysis after reading the
current round's responses, as described in Step 5.3.

For each round, iterate the runtime advisor list and dispatch through Octopus.
The examples use round one. Use the current round number and its `rNNN` prefix
in the prompts, paths, and calls for later rounds. The launch waits for every advisor to finish, often several minutes, so run the block with
`run_in_background: true`; a foreground 600000 ms timeout stops it after 10 minutes, while
the launcher waits up to `OCTOPUS_ADVISOR_WAIT_SECONDS` (default 3600 s). Each answer lands in
`${DEBATE_DIR}/rounds/r001_<advisor>.md`, with any character other than a letter, digit,
`_` or `-` in the advisor name replaced by `_` (`codex:model` gives `r001_codex_model.md`).
An advisor that fails leaves no file:

```bash
# Runs under bash even when the host shell is zsh.
export QUESTION='[QUESTION from Step 3]'
export CONTEXT='[Clarifying context from Step 2]'
export MAX_WORDS='[--max-words value, default 300]'
export DEBATE_DIR='[DEBATE_DIR printed by Step 4]'
export ADVISORS='[ADVISORS printed by Step 3]'
export REQUIRED_EXTERNAL_ADVISORS='[REQUIRED_EXTERNAL_ADVISORS printed by Step 3]'
if [ -n "${BASH_VERSION:-}" ]; then eval "$(cat)"; else env "OCTO_ALLOWED_PROVIDERS=${OCTO_ALLOWED_PROVIDERS:-}" bash -c "$(cat)"; fi <<'OCTO_BASH'
ORCH="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/orchestrate.sh"
source "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/lib/consultative-advisors.sh" || exit 1
DEBATE_PROMPT="You are {{advisor}} participating in debate round 1.

DEBATE QUESTION: ${QUESTION}

${CONTEXT}

Write a concise, independent analysis (${MAX_WORDS} words). Address implementation tradeoffs, risks, and where other likely perspectives may be wrong."
if ! SUCCESSFUL_EXTERNAL_ADVISORS=$(octo_launch_advisors "$ORCH" "$ADVISORS" \
    "${DEBATE_DIR}/rounds" r001_ "$DEBATE_PROMPT" "$REQUIRED_EXTERNAL_ADVISORS"); then
  echo "The required external debate advisors did not complete successfully." >&2
  exit 1
fi
printf 'SUCCESSFUL_EXTERNAL_ADVISORS=%s\n' "$SUCCESSFUL_EXTERNAL_ADVISORS"
OCTO_BASH
```

#### 5.2: Launch optional host subagent (Pragmatic Implementer)

Dispatch Sonnet via the host subagent tool only when `HOST_CLAUDE_ALLOWED=true` and the
native Claude Code host enforces `model: "sonnet"`. Codex and other hosts require
two successful external providers. A subagent role, requested model name or
Sonnet-style perspective does not establish a distinct Sonnet provider. If
Claude is disallowed or that native route is unavailable, skip this step. Set
`HOST_ADVISOR_SUCCESS=1` only after the allowed Sonnet task completes with usable
output in this round's `r001_sonnet.md`; otherwise set it to `0`. Remove a stale
Sonnet artifact before launching a new round task. Never count a failed task's
partial output or relabel a Codex result as Sonnet. Sonnet can run in parallel
with the external advisor calls.

```
Agent(
  model: "sonnet",
  run_in_background: true,
  description: "Sonnet: debate round 1",
  prompt: "You are a PRAGMATIC IMPLEMENTER participating in a structured AI debate.
YOUR ROLE: You are the person who would actually have to BUILD this. You care about what ships, what works, and what you'll be debugging at 2am. Ground your analysis in the actual code and real implementation constraints.

DEBATE QUESTION: ${QUESTION}

${CONTEXT}

Write your analysis (${MAX_WORDS} words) to: ${DEBATE_DIR}/rounds/r001_sonnet.md

Your final reply must contain only a completion status and the artifact path.
Do not include any analysis, verdict, or summary in the final reply.

Cover: implementation feasibility, hidden gotchas, concrete effort estimates, and what the other approaches miss from a builder's perspective."
)
```

After all allowed advisors finish, enforce the two-provider minimum. Fill in the
block's export lines:

```bash
# Runs under bash even when the host shell is zsh.
export SUCCESSFUL_EXTERNAL_ADVISORS='[SUCCESSFUL_EXTERNAL_ADVISORS printed by the round'"'"'s launch block]'
export HOST_ADVISOR_SUCCESS='[1 if the allowed Sonnet task completed with usable output, else 0]'
export DEBATE_DIR='[DEBATE_DIR printed by Step 4]'
if [ -n "${BASH_VERSION:-}" ]; then eval "$(cat)"; else env "OCTO_ALLOWED_PROVIDERS=${OCTO_ALLOWED_PROVIDERS:-}" bash -c "$(cat)"; fi <<'OCTO_BASH'
source "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/lib/consultative-advisors.sh" || exit 1
if ! octo_consultative_provider_count_is_sufficient \
    "$SUCCESSFUL_EXTERNAL_ADVISORS" "$HOST_ADVISOR_SUCCESS" "${DEBATE_DIR}/rounds/r001_sonnet.md"; then
  echo "A debate requires two successful, allowlisted providers." >&2
  exit 1
fi
OCTO_BASH
```

**WHY Sonnet and not just more Opus?** Sonnet is a distinct model with different strengths — faster, more concise, catches implementation details that Opus's broader reasoning sometimes overlooks. Using a different model prevents groupthink within the Claude model family.

**Timing**: Launch optional host subagent BEFORE or IN PARALLEL with the external advisor calls. By the time the CLI calls return, Sonnet is usually done too. Check for completion before proceeding to 5.3.

#### 5.3: Read Advisor Responses and Record the Moderator Analysis

For cross-critique, run the response-reading block after the provider minimum
passes and the quality follow-ups in Step 5.4 are complete. Then write your own
analysis to `rounds/r001_claude.md` based on the accepted advisor perspectives.
For blinded mode, skip this step during the rounds.
During final synthesis, keep the saved moderator notes as written.
This block displays the answers that passed Step 5.4, including accepted
elaborations. Use its output for analysis and synthesis.

Restore the run directory and use the appropriate round prefix in the block.

```bash
export DEBATE_DIR='[DEBATE_DIR printed by Step 4]'
export ROUND_PREFIX=r001
OCTO_ALLOWED_PROVIDERS="${OCTO_ALLOWED_PROVIDERS:-}" bash <<'OCTO_BASH'
state_file="${DEBATE_DIR}/state.json"
if ! mode=$(jq -er '.mode | select(. == "blinded" or . == "cross-critique")' "$state_file"); then
    printf '%s\n' 'Recover the saved debate mode before reading advisor responses.' >&2
    exit 1
fi
if [ "$mode" = blinded ]; then
    rounds=$(jq -er '.rounds_total | select(type == "number" and . == floor and . >= 1 and . <= 10)' "$state_file") || exit 1
    for ((round=1; round <= rounds; round++)); do
        moderator_file="${DEBATE_DIR}/rounds/$(printf 'r%03d_claude.md' "$round")"
        if [ ! -f "$moderator_file" ] || ! grep -q '[^[:space:]]' "$moderator_file"; then
            printf 'Save a nonblank blinded moderator analysis for round %s before reading advisor responses.\n' "$round" >&2
            exit 1
        fi
    done
fi
source "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/lib/consultative-advisors.sh" || exit 1
for response_file in "${DEBATE_DIR}/rounds/${ROUND_PREFIX}_"*.md; do
    [ -f "$response_file" ] || continue
    response_name=$(basename "$response_file" .md)
    [ "$response_name" = "${ROUND_PREFIX}_claude" ] && continue
    score=$(octo_debate_response_quality "$response_file") || exit 1
    if (( score < 50 )); then
        response_file="${DEBATE_DIR}/retries/${response_name}/response.md"
        [ -f "$response_file" ] && [ -s "$response_file" ] || continue
        score=$(octo_debate_response_quality "$response_file") || exit 1
        (( score >= 50 )) || continue
    fi
    printf '\n## %s\n' "$response_name"
    cat "$response_file" || exit 1
done
OCTO_BASH
```

#### 5.4: Quality Gates (Claude-Octopus Enhancement)
In cross-critique mode, run this step before writing the moderator's analysis.
In blinded mode, wait until Step 6, after all moderator notes are saved. Set
`ROUND_PREFIX` to the current round's prefix for each invocation.

For each response marked “Needs elaboration,” create
`${DEBATE_DIR}/retries/<round>_<advisor>/` before dispatch. Use `mkdir -p`
for the parent and plain `mkdir` for the attempt directory. Dispatch only
after creating that directory successfully. A resumed run can score an
existing reply or report an incomplete retry. Request one elaboration
using the same advisor, model, and authorized route from Step 5.1 or 5.2. Give
the original question and ask for the missing evidence or concrete tradeoffs.
Keep the original answer in `rounds/`. After a successful completion, write
the new answer to a temporary sibling and rename it to `response.md` in the
retry directory. Keep unavailable or failed retries without a response file.

Run this block again after the follow-ups. Use the elaboration in synthesis
when the block accepts it. Flag scores from 50 through 74 in synthesis. Report
failed or unavailable follow-ups as quality-gate failures and exclude those
answers. If fewer than two providers have accepted answers, report an
incomplete round.

```bash
export DEBATE_DIR='[DEBATE_DIR printed by Step 4]'
export ROUND_PREFIX=r001
OCTO_ALLOWED_PROVIDERS="${OCTO_ALLOWED_PROVIDERS:-}" bash <<'OCTO_BASH'
source "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/lib/consultative-advisors.sh" || exit 1

for response_file in "${DEBATE_DIR}/rounds/${ROUND_PREFIX}_"*.md; do
    [ -f "$response_file" ] || continue
    response_name=$(basename "$response_file" .md)
    advisor="${response_name#"${ROUND_PREFIX}_"}"
    [ "$advisor" = claude ] && continue
    quality_score=$(octo_debate_response_quality "$response_file") || exit 1
    if (( quality_score < 50 )); then
        retry_dir="${DEBATE_DIR}/retries/${response_name}"
        retry_file="${retry_dir}/response.md"
        if [ -s "$retry_file" ] && [ -f "$retry_file" ]; then
            retry_score=$(octo_debate_response_quality "$retry_file") || exit 1
            if (( retry_score >= 50 )); then
                printf '%s %s: retry scored %d/100. Use the elaboration.\n' "$ROUND_PREFIX" "$advisor" "$retry_score"
            else
                printf '%s %s: retry scored %d/100. Quality gate failed.\n' "$ROUND_PREFIX" "$advisor" "$retry_score"
            fi
        elif [ -d "$retry_dir" ]; then
            printf '%s %s: no completed elaboration. Quality gate failed.\n' "$ROUND_PREFIX" "$advisor"
        else
            printf '%s %s: score %d/100. Needs elaboration.\n' "$ROUND_PREFIX" "$advisor" "$quality_score"
        fi
    elif (( quality_score < 75 )); then
        printf '%s %s: score %d/100. Flag limitations in synthesis.\n' "$ROUND_PREFIX" "$advisor" "$quality_score"
    fi
done
OCTO_BASH
```

### Step 6: Final Synthesis & Step 7: Present Results

In blinded mode, complete Step 5.4 quality follow-ups before Step 5.3. Write `${DEBATE_DIR}/synthesis.md`:

```bash
DEBATE_DIR='[DEBATE_DIR printed by Step 4]'
QUESTION='[Original question from Step 3]'
cat > "${DEBATE_DIR}/synthesis.md" <<EOF
# Final Synthesis: ${QUESTION}

## Summary of Perspectives
### External Advisor Perspectives
[Key points from each advisor in ADVISORS]
### 🟠 Sonnet's Perspective
[Key points from Sonnet across all rounds]
### 🐙 current host model Perspective
[Your key points across all rounds]

## Areas of Agreement / Disagreement
[Convergence and contention]

## Recommended Path Forward & Next Steps
[Final recommendation and concrete action items]
EOF
```

Present key findings and `${DEBATE_DIR}` in chat (full template and export options in [`references/reference.md`](references/reference.md)). If `--synthesize` (`-s`) is set, write a proposal to `${DEBATE_DIR}/deliverable.md` and ask for approval before applying.

## Quality Gates for Responses & Cost Tracking

Responses are scored on Length (25), Citations (25), Code Examples (25), and Engagement (25); scores `<50` require one elaboration retry, `50-74` are flagged in synthesis, and `>=75` pass (see Step 5.4). Typical cost tracking (`~/.claude-octopus/analytics/`): quick 0.02-0.05 USD, thorough 0.10-0.20 USD, adversarial 0.25-0.50 USD. Export to PPTX/DOCX/PDF via `skill-doc-delivery`.

## Attribution

Original Skill: AI Debate Hub v4.8 by wolverin0 (https://github.com/wolverin0/claude-skills, MIT), enhanced for Claude Octopus (session-aware storage, quality gates, cost tracking, document export, provider debate with Sonnet).
