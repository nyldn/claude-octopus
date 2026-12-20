---
description: "Enhanced multi-LLM review with inline PR comments — escalation path beyond Claude-native /review"
disable-model-invocation: true
---

# /octo-review

Load `skills/blocks/engineering-method-selection.md` from the installed plugin
and apply only the methods relevant to this task. Preserve this entry point's
execution contract and output format. Read referenced skills as instructions;
do not invoke the current command recursively or add provider calls from a seat.

## MANDATORY COMPLIANCE — DO NOT SKIP

**When the user explicitly invokes `/octo-review`, you MUST execute the enhanced multi-provider review workflow below.** You are PROHIBITED from substituting Claude-native `/review`, direct reading, or a single-model review unless the user changes commands.

## Positioning

Three review entry points coexist in Claude Code v2.1.111+ — pick the right one per context:

| Command | Scope | Providers | When |
|---|---|---|---|
| Claude-native `/review` | Single-turn, current diff | Claude only | Ordinary review, one perspective suffices |
| `/ultrareview` (CC v2.1.111+) | Cloud, parallel multi-agent | Claude parallelism | Pre-merge PR review without leaving CC |
| `/octo:review` (`/octo-review` in Droid) | Multi-LLM, inline PR comments | Claude + available providers | Provider diversity, adversarial cross-check, stricter escalation |

Use `/octo-review` when the user explicitly wants enhanced multi-LLM review, multiple model opinions, provider diversity, or stricter escalation workflows. If CC v2.1.111+ and the user just says "review this", prefer `/ultrareview` unless provider diversity is specifically requested.

When the user invokes this command (e.g., `/octo-review <arguments>`):

**MANDATORY: Before displaying the banner or starting the review, use the Bash tool to check provider availability:**

```bash
echo "PROVIDER_CHECK_START"
printf "codex:%s\n" "$(command -v codex >/dev/null 2>&1 && echo available || echo missing)"
printf "agy:%s\n" "$(command -v agy >/dev/null 2>&1 && echo available || echo missing)"
printf "perplexity:%s\n" "$([ -n "${PERPLEXITY_API_KEY:-}" ] && echo available || echo missing)"
printf "opencode:%s\n" "$(command -v opencode >/dev/null 2>&1 && echo available || echo missing)"
printf "copilot:%s\n" "$(command -v copilot >/dev/null 2>&1 && echo available || echo missing)"
printf "qwen:%s\n" "$(command -v qwen >/dev/null 2>&1 && echo available || echo missing)"
printf "ollama:%s\n" "$(command -v ollama >/dev/null 2>&1 && curl -sf http://localhost:11434/api/tags >/dev/null 2>&1 && echo available || echo missing)"
printf "openrouter:%s\n" "$([ -n "${OPENROUTER_API_KEY:-}" ] && echo available || echo missing)"
echo "PROVIDER_CHECK_END"
```

Then render the banner from actual provider checks. Do not hand-write or summarize this banner; run this block and display its output exactly. The output MUST include the Antigravity line even when `agy` is missing.

```bash
status_cli() {
  command -v "${1}" >/dev/null 2>&1 && echo "Available ✓" || echo "Not installed ✗"
}

status_env() {
  [[ -n "${1:-}" ]] && echo "Configured ✓" || echo "Not configured ✗"
}

codex_status="$(status_cli codex)"
agy_status="$(status_cli agy)"
opencode_status="$(status_cli opencode)"
copilot_status="$(status_cli copilot)"
qwen_status="$(status_cli qwen)"
if command -v ollama >/dev/null 2>&1 && curl -sf http://localhost:11434/api/tags >/dev/null 2>&1; then
  ollama_status="Available ✓"
else
  ollama_status="Not installed ✗"
fi
perplexity_status="$(status_env "${PERPLEXITY_API_KEY:-}")"

cat <<BANNER
🐙 **CLAUDE OCTOPUS ACTIVATED** — Multi-LLM Code Review

Providers:
🔴 Codex CLI: ${codex_status}
🧭 Antigravity CLI: ${agy_status}
🟤 OpenCode: ${opencode_status}
🟢 Copilot CLI: ${copilot_status}
🟠 Qwen CLI: ${qwen_status}
⚫ Ollama: ${ollama_status}
🔵 Claude: Available ✓ — architecture and synthesis
🟣 Perplexity: ${perplexity_status}
BANNER
```

The rendered banner must look like this shape, with ACTUAL statuses:

```
🐙 **CLAUDE OCTOPUS ACTIVATED** — Multi-LLM Code Review

Providers:
🔴 Codex CLI: [Available ✓ / Not installed ✗]
🧭 Antigravity CLI: [Available ✓ / Not installed ✗]
🟤 OpenCode: [Available ✓ / Not installed ✗]
🟢 Copilot CLI: [Available ✓ / Not installed ✗]
🟠 Qwen CLI: [Available ✓ / Not installed ✗]
⚫ Ollama: [Available ✓ / Not installed ✗]
🔵 Claude: Available ✓ — architecture and synthesis
🟣 Perplexity: [Configured ✓ / Not configured ✗]
```

**PROHIBITED: Displaying only "🔵 Claude: Available ✓" without checking and listing other providers.**

### EXECUTION MECHANISM — NON-NEGOTIABLE

**You MUST execute this command by calling `orchestrate.sh` as documented below. You are PROHIBITED from:**
- ❌ Doing the work yourself using only Claude-native tools (Agent, Read, Grep, Write)
- ❌ Using a single Claude subagent instead of multi-provider dispatch via orchestrate.sh
- ❌ Skipping orchestrate.sh because "I can do this faster directly"

**Multi-LLM orchestration is the purpose of this command.** If you execute using only Claude, you've violated the command's contract.

---

## Step 1: Ask Clarifying Questions / Context Acquisition

**Determine mode based on session autonomy:**

If `AUTONOMY_MODE` env var is `autonomous`, or session is running headlessly, or `OCTOPUS_WORKFLOW_PHASE` is set (indicating a pipeline context like `/octo-develop` or `/octo-embrace`), skip Q&A and auto-infer with ALL focus areas:
1. Run `git diff --cached` — if non-empty, `target=staged`
2. Run `gh pr view --json number` — if open PR exists, set `target=<pr_number>`
3. Otherwise `target=working-tree`
4. Set `provenance=unknown`, `autonomy=autonomous`, `publish=ask`, `debate=auto`, `history=auto`, `focus=["correctness","security","architecture","tdd"]`

**Otherwise (supervised mode), you MUST use AskUserQuestion to ask these questions:**

```javascript
AskUserQuestion({
  questions: [
    {
      question: "What should be reviewed?",
      header: "Target",
      multiSelect: false,
      options: [
        {label: "Staged changes", description: "git diff --cached — what you're about to commit"},
        {label: "Open PR", description: "Review the current branch's open pull request"},
        {label: "Working tree", description: "All uncommitted changes"},
        {label: "Specific path", description: "A file or directory"}
      ]
    },
    {
      question: "What should the fleet focus on?",
      header: "Focus",
      multiSelect: true,
      options: [
        {label: "Correctness", description: "Logic bugs, edge cases, regressions"},
        {label: "Security & Edge Cases", description: "OWASP, race conditions, partial failures"},
        {label: "Architecture", description: "API contracts, integration, breaking changes"},
        {label: "TDD discipline", description: "Verify failing-test-first evidence and minimal implementation"},
        {label: "All areas (Recommended)", description: "Correctness + Security + Architecture + TDD"}
      ]
    },
    {
      question: "How was this code produced?",
      header: "Provenance",
      multiSelect: false,
      options: [
        {label: "Human-authored", description: "Standard review"},
        {label: "AI-assisted", description: "Review for over-abstraction and weak tests"},
        {label: "Autonomous / Dark Factory", description: "Elevated rigor: verify tests, wiring, operational safety"},
        {label: "Unknown", description: "Assume less context, verify from code and tests"}
      ]
    },
    {
      question: "Should findings be posted to the open PR?",
      header: "Publish",
      multiSelect: false,
      options: [
        {label: "Ask me after review", description: "Show findings first, then decide"},
        {label: "Auto-post if confident", description: "Post inline comments when confidence ≥ 85%"},
        {label: "Never — terminal only", description: "Always show in terminal, never post to PR"}
      ]
    }
  ]
})
```

**WAIT for the user's answers before proceeding.**

## Step 2: Build Review Profile

After receiving answers, map them to a JSON profile:

```javascript
const profile = {
  target: <from answer or inference>,  // "staged" | "working-tree" | PR# | path
  focus: <multi-select answers as array>,
  provenance: <answer>,                // "human" | "ai-assisted" | "autonomous" | "unknown"
  autonomy: <detected mode>,           // "supervised" | "autonomous"
  publish: <answer>,                   // "ask" | "auto" | "never"
  debate: "auto",                      // always default to auto debate
  history: "auto",                     // "auto" | "fresh"
  // Optional review-mode fields (omit unless the user passed mode flags):
  divide: "files" | "dimensions" | "auto",     // from --divide <mode> (mutually exclusive with chain/chainChallenge)
  chain: true,                                 // boolean; from --chain
  chainChallenge: true,                        // boolean; from --chain-challenge
  chainOrder: "claude,codex,agy"               // CSV string or string array (e.g. ["codex","claude"]); from --chain-order
}
```

When the user passes CLI review-mode flags (`--divide <files|dimensions|auto>`, `--chain`, `--chain-challenge`, `--chain-order <csv>`), map them into the optional `divide`, `chain` (boolean), `chainChallenge` (boolean), and `chainOrder` (CSV string or string array) fields in `profile` — or forward them as CLI flags to `orchestrate.sh code-review '<profile-json>' ...`. Do not combine `divide` with `chain` or `chainChallenge`.

If the user includes `fresh` in the command text, do not treat it as a file path. Keep the normal target inference and set `history: "fresh"` so this run ignores prior PR review rounds.

## Review Modes: Divide (`--divide`) & Sequential Chain (`--chain` / `--chain-challenge`)

By default (no mode flag), `/octo-review` runs full-scope parallel review across the available provider fleet. Optional mode flags control how work is distributed across resolved seats:

| Flag | Behavior |
|---|---|
| `--divide files` | Partition non-binary changed files across code-reviewing seats by byte size (largest-first greedy balancing, excluding CVE-only seats from primary file ownership). Binary files are skipped; falls back to full-scope parallel review when fewer than 2 non-binary files or fewer than 2 code-reviewing seats are available. |
| `--divide dimensions` | Assign complementary review dimensions per seat respecting specialist roles (security → `security`, architecture → `architecture,maintainability`, logic → `correctness,edge-cases`, CVE → `dependencies,cves`; fallback provider defaults/round-robin). Override via `OCTOPUS_REVIEW_DIMENSIONS` (e.g., `codex:security,claude:performance`). |
| `--divide auto` | Automatically selects `files` when `>= 4` non-binary changed files and `>= 2` code-reviewing seats are present, `dimensions` when `>= 2` seats and `< 4` non-binary files, or full-scope (`none`) when `< 2` seats. |
| `--chain` | Run all resolved seats sequentially ordered by `--chain-order` / `OCTOPUS_REVIEW_CHAIN_ORDER` (default `claude,codex,agy`, appending any remaining seats in fleet order without dropping seats). Each stage receives bounded, untrusted-data-fenced prior findings (capped at `OCTOPUS_REVIEW_CHAIN_MAX_CHARS`, default `8000` chars) and records truthful per-stage execution provenance (`consensus_basis: sequential-chain`, distinct from `parallel-independent`). |
| `--chain-challenge` | Adversarial sequential chain: instructs each subsequent stage to explicitly verify, refute, or escalate prior findings with code evidence rather than merely agreeing. |

**Mutual exclusion & type safety:** `--divide` cannot be combined with `--chain` or `--chain-challenge`, and non-boolean `chain` / `chainChallenge` values in profile JSON fail cleanly with exit status 2. Map CLI flags to `divide`, `chain`, `chainChallenge`, and `chainOrder` in the profile JSON (or pass them directly as CLI flags / `OCTOPUS_REVIEW_*` environment variables).

## Step 2.5: Ensure plugin root is resolvable (run via Bash tool)

```bash
OCTO_ROOT="$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")"
if [[ ! -f "$OCTO_ROOT/scripts/orchestrate.sh" || ! -x "$OCTO_ROOT/scripts/orchestrate.sh" ]]; then
  helper="$OCTO_ROOT/scripts/helpers/ensure-plugin-root.sh"
  if [[ ! -x "$helper" ]]; then
    helper="$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/helpers/ensure-plugin-root.sh" -print -quit 2>/dev/null)"
  fi
  [[ -x "$helper" ]] && bash "$helper" >/dev/null 2>&1 || true
fi
test -f "$OCTO_ROOT/scripts/orchestrate.sh" && test -x "$OCTO_ROOT/scripts/orchestrate.sh" && echo "plugin-root:ok" || echo "plugin-root:missing"
```

If the output is `plugin-root:missing`, stop and ask the user to run `/octo-setup`.

## Step 3: Execute Review Pipeline

Run via Bash tool:

```bash
"$(for _c in "${OCTOPUS_PLUGIN_ROOT:-}" "${OCTO_ROOT:-}" "$(_o=$(octopus root 2>/dev/null) && printf %s "$_o")" "${HOME}/.claude-octopus/plugin"; do if [ -f "$_c/scripts/orchestrate.sh" ] && [ -x "$_c/scripts/orchestrate.sh" ]; then printf %s "$_c"; exit 0; fi; done; _c=$(find "${HOME}/.claude/plugins/cache" "${HOME}/Library/Application Support/Claude" "${LOCALAPPDATA:-/dev/null}/Claude" "${XDG_DATA_HOME:-${HOME}/.local/share}/Claude" -maxdepth 8 -path "*/nyldn-plugins/octo/*/scripts/orchestrate.sh" -type f 2>/dev/null | while IFS= read -r _f; do if [ -x "$_f" ]; then printf %s "${_f%/scripts/orchestrate.sh}"; break; fi; done); printf %s "${_c:-${HOME}/.claude-octopus/plugin}")/scripts/orchestrate.sh" code-review '<profile-json>'
```

Where `<profile-json>` is the JSON profile built in Step 2.

The pipeline runs 3 rounds (parallel fleet → verification → synthesis) and outputs findings. If a PR is open and publish is not "never", it offers to post inline comments.

Round-aware PR history is enabled automatically for open PR reviews. Local state is stored at `~/.claude-octopus/pr-state/<host>/<owner>/<repo>/<pr>.json` and is used to show addressed, persistent, new, and regressed finding counts across repeated `/octo-review` runs. Set `OCTOPUS_PR_HISTORY=0` before invoking the command to disable all history reads and writes.

Each review also writes a local proof packet under `~/.claude-octopus/runs/<run-id>/`. Inside Claude Code the run id starts with the session id, followed by the workflow, a timestamp and the process id, so parallel or back-to-back reviews in one session keep separate packets. Set `OCTOPUS_PROOF_RUN_ID` to choose the run id yourself. The packet includes `state.json`, `proof.jsonl`, `summary.md`, findings artifacts, and provider substitution records so review claims can be checked after the chat scroll is gone. Set `OCTOPUS_PROOF_PACKET=0` to disable proof packet writes.

If a project already has `graphify-out/GRAPH_REPORT.md`, `/octo-review` also passes a compact Graphify companion context into the reviewer prompt as an orientation map. This is passive: Octopus does not build or refresh the graph during review, and `OCTOPUS_GRAPHIFY=0` disables the injection.

## What `/octo-review` checks

- Correctness: logic bugs, edge cases, regressions, unreachable code
- Security: OWASP Top 10, injection, auth flaws, data exposure (Antigravity specialist)
- Architecture: API contracts, integration issues, breaking changes (Claude specialist)
- CVE lookup: known vulnerabilities in dependencies (Perplexity → Antigravity → Claude WebSearch)
- TDD compliance and test-first evidence (when provenance is AI-assisted/autonomous)
- Autonomous codegen risk: placeholder logic, unwired code, speculative abstractions

## REVIEW.md support

Add a `REVIEW.md` file to your repository root to guide what `/octo-review` flags.
Drop-in compatible with Claude Code's managed Code Review service.

```markdown
# Code Review Guidelines

## Always check
- New API endpoints have corresponding integration tests

## Style
- Prefer early returns over nested conditionals

## Skip
- src/gen/
- *.lock
```

Skip entries are case-sensitive paths or globs relative to the repository root.
A trailing `/` skips that directory and its descendants. `*` matches any
characters, including `/`; `?` and `[abc]` are also supported. Entries may be
wrapped in backticks. Matching removes the whole file diff, including its
headers and hunks. Renames match the destination path; deletions match the
original path. Unrecognized diff formats are retained for review.
Standard Git `a/` and `b/` prefixes and `--no-prefix` are supported, including
quoted paths and binary or mode-only changes. Blocks with custom prefixes may
be retained even when their paths match.
