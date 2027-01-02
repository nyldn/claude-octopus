---
name: skill-verify
description: "Use when a nontrivial change needs end-to-end verification before committing or shipping"
metadata:
  short-description: "Verify changed behavior with tests and execution evidence"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$skill-verify` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


# Verification Gate

## Portable feature evidence

Load the selected feature's policy provenance and open-marker count through the existing boundary adapter. Cite the exact policy passage and conflicting plan action for any verified policy violation. Report unresolved decisions and which tasks depend on them. Stable task completion needs parent verification tied to the current task-contract digest; a checkbox, model claim or historical manifest alone cannot prove completion. Retain result-to-task mappings through correction, cancellation and resume.

## The Iron Law

<HARD-GATE>
NO COMPLETION CLAIMS WITHOUT FRESH VERIFICATION EVIDENCE
</HARD-GATE>

If you haven't run the verification command in this turn, you cannot claim it passes.

## The Gate

Before claiming any success or expressing satisfaction:

1. **IDENTIFY** — What command proves this claim?
2. **RUN** — Execute the full command (fresh, not cached)
3. **READ** — Full output, check exit code, count failures
4. **VERIFY** — Does output actually confirm the claim?
5. **ONLY THEN** — State the claim WITH evidence

Skip any step = the claim is unverified.

## Rationalization Table

| Excuse | Reality |
|--------|---------|
| "I ran the tests earlier this session" | Earlier is not fresh. Code changed since. Run again. |
| "The edit was trivial, it can't break anything" | Trivial edits break builds daily. The gate has no size exemption. |
| "The subagent reported success" | Agent reports are claims, not evidence. Verify independently. |
| "CI will catch it anyway" | CI is the safety net, not the verification. Verify before push. |
| "I'm confident this works" | Confidence is not evidence. Run the command. |
| "Running the full suite is slow" | Then run the targeted suite — but run something, fresh. |

## What Counts as Evidence

| Claim | Requires | NOT Sufficient |
|-------|----------|----------------|
| Tests pass | Test command output showing 0 failures | Previous run, "should pass" |
| Build succeeds | Build command exit 0 | Linter passing |
| Bug fixed | Reproduce original symptom: now passes | "Code changed, should work" |
| Regression test works | Red (fail without fix) → Green (pass with fix) | Test passes once |
| Subagent completed task | `git diff` shows expected changes | Subagent says "done" |
| Requirements met | Line-by-line checklist against spec | Tests passing |
| Provider dispatch worked | Output contains expected content | No error ≠ success |

## Red Flags — STOP and Verify

If you catch yourself thinking any of these, STOP:

| Thought | What to do instead |
|---------|-------------------|
| "Should work now" | Run the verification |
| "I'm confident" | Confidence ≠ evidence |
| "Just this once" | No exceptions |
| "The linter passed" | Linter ≠ tests ≠ build |
| "The agent said it worked" | Verify independently |
| "It's a small change" | Small changes cause big bugs |

## Multi-Provider Context

In Claude Octopus workflows, verification is especially critical because:

- **Provider outputs can be hallucinated** — Codex, Antigravity, Copilot, and other providers may claim success without evidence
- **Consensus ≠ correctness** — three models agreeing doesn't mean they're right
- **Synthesis files may belong to earlier runs** — use the path from this invocation
- **orchestrate.sh exit code 0 ≠ quality** — the script ran, but did it produce good output?

For fresh completion of a workflow that produces a synthesis, set
`SYNTHESIS_FILE` to the exact path after confirming this invocation wrote a new synthesis.
Stop the fresh completion check if no new synthesis was written or the path is unknown.

Treat `Synthesis already exists`, a completed resume, and a cache hit as reuse.
For an explicit resume or cache reuse, review the saved evidence for the
identified run and report the result as reused evidence.

```bash
synthesis_file="${SYNTHESIS_FILE:-}"
if [[ ! -f "$synthesis_file" || ! -r "$synthesis_file" ]]; then
  printf '%s\n' 'Verification failed. The current run has no readable synthesis file.' >&2
  exit 1
fi

if ! LC_ALL=C awk '
  # Container steps are a quote marker (0) or a list indentation width.
  # Strip them in opening order so a nested block ends with its container.
  function strip_containers(line, scope,    steps, depth, i, width, column, char) {
    depth = split(scope, steps)
    for (i = 1; i <= depth; i++) {
      width = steps[i] + 0
      if (!width) {
        if (!sub(/^ ? ? ?>[ \t]?/, "", line)) return 0
      } else if (line ~ /[^[:space:]]/) {
        for (column = 0; column < width;) {
          char = substr(line, 1, 1)
          if (char == " ") column++
          else if (char == "\t") column += 4 - column % 4
          else return 0
          line = substr(line, 2)
        }
        if (column > width) line = substr("   ", 1, column - width) line
      }
    }
    scoped_line = line
    return 1
  }
  # Only HTML blocks that can interrupt a paragraph affect setext lookback.
  function interrupts_paragraph(line,    tag) {
    if (line ~ /^ ? ? ?<(\?|![A-Za-z]|!\[CDATA\[|!--)/) return 1
    if (tolower(line) ~ /^ ? ? ?<(pre|script|style|textarea)([ \t>]|$)/) return 1
    if (!match(tolower(line), /^ ? ? ?<\/?[a-z][a-z0-9]*([ \t]|\/?>|$)/)) return 0
    tag = tolower(substr(line, 1, RLENGTH))
    sub(/^ *<\/?/, "", tag)
    sub(/[^a-z0-9].*$/, "", tag)
    return tag ~ /^(address|article|aside|base|basefont|blockquote|body|caption|center|col|colgroup|dd|details|dialog|dir|div|dl|dt|fieldset|figcaption|figure|footer|form|frame|frameset|h[1-6]|head|header|hr|html|iframe|legend|li|link|main|menu|menuitem|nav|noframes|ol|optgroup|option|p|param|search|section|summary|table|tbody|td|tfoot|th|thead|title|tr|track|ul)$/
  }
  # Check rendered whitespace after identifying literal Markdown code.
  function whitespace_references_only(line, html) {
    if (index(line, "&") == 0) return 0
    if (html) gsub(/<\/[A-Za-z][A-Za-z0-9-]*[[:space:]]*>/, " ", line)
    sub(/^[[:space:]]*/, "", line)
    while (line != "") {
      if (match(line, /^&(Tab|NewLine|nbsp|NonBreakingSpace|ensp|emsp|emsp13|emsp14|numsp|puncsp|thinsp|ThinSpace|hairsp|VeryThinSpace|MediumSpace|ThickSpace);/)) {
        line = substr(line, RLENGTH + 1)
      } else if (match(line, /^&#(0*(9|10|12|13|32|160|5760|819[2-9]|820[01]|823[29]|8287|12288)|[xX]0*([9aAcCdD]|20|[aA]0|1680|200[0-9aA]|202[89fF]|205[fF]|3000));/) && RLENGTH <= 10) {
        line = substr(line, RLENGTH + 1)
      } else return 0
      sub(/^[[:space:]]*/, "", line)
    }
    return 1
  }
  { record = $(0) }
  # Fence delimiters are structural. Nonblank lines inside them are literal.
  fence {
    if (!strip_containers(record, fence_scope)) {
      fence = ""
    } else {
      fenced_record = scoped_line
      if (match(fenced_record, /^ ? ? ?(```+|~~~+)/) &&
          substr(fenced_record, RLENGTH + 1) ~ /^[[:space:]]*$/) {
        closing = substr(fenced_record, 1, RLENGTH)
        sub(/^ +/, "", closing)
        if (substr(closing, 1, 1) == substr(fence, 1, 1) && length(closing) >= length(fence)) {
          fence = ""
          next
        }
      }
      if (fenced_record ~ /[^[:space:]]/) { found = 1; exit }
      next
    }
  }
  {
    visible = record
    scope = ""
    if (html_block) {
      if (strip_containers(record, html_scope) && scoped_line ~ /[^[:space:]]/) {
        visible = scoped_line
        scope = html_scope
      } else html_block = 0
    }
    if (in_comment) {
      if (strip_containers(record, comment_scope)) {
        visible = scoped_line
        scope = comment_scope
      } else in_comment = 0
    } else if (!html_block && pending_list_scope != "") {
      if (strip_containers(record, pending_list_scope)) {
        visible = scoped_line
        scope = pending_list_scope
      }
      if (scope == "" || visible ~ /[^[:space:]]/) pending_list_scope = ""
    }
  }
  # An underline turns the preceding paragraph into a setext heading.
  paragraph && /^ ? ? ?(-+|=+)[[:space:]]*$/ { paragraph = 0; next }
  paragraph && interrupts_paragraph(record) { exit }
  # Indented code cannot interrupt a paragraph. Keep its continuation pending
  # so a subsequent setext underline can classify the whole heading.
  !html_block && !in_comment && scope == "" && /^(    | *\t)/ && /[^[:space:]]/ {
    if (paragraph) next
    found = 1
    exit
  }
  {
    in_list = 0
    for (;;) {
      if (!html_block && !in_comment && scope != "" && visible ~ /^(    | *\t)/ && visible ~ /[^[:space:]]/) {
        found = 1
        exit
      }
      leading_markup = 0
      if (paragraph && visible ~ /^[[:space:]]*<!--/) exit
      for (;;) {
        if (in_comment || sub(/^[[:space:]]*<!--/, "", visible)) {
          close_at = index(visible, "-->")
          in_comment = !close_at
          if (in_comment) {
            comment_scope = scope
            next
          }
          visible = substr(visible, close_at + 3)
        } else if (match(visible, /^[[:space:]]*<\/[A-Za-z][A-Za-z0-9-]*[[:space:]]*>/) ||
                   match(visible, /^[[:space:]]*<[A-Za-z][A-Za-z0-9-]*([[:space:]]+[A-Za-z_:][A-Za-z0-9_.:-]*([[:space:]]*=[[:space:]]*("[^"]*"|\047[^\047]*\047|[^[:space:]"<>=\047`]+))?)*[[:space:]]*\/?>/)) {
          tag_end = RLENGTH
          if (interrupts_paragraph(substr(visible, 1, tag_end))) {
            html_block = 1
            html_scope = scope
          }
          visible = substr(visible, tag_end + 1)
        } else {
          break
        }
        leading_markup = 1
      }
      if (whitespace_references_only(visible, leading_markup || html_block)) {
        if (in_list) pending_list_scope = scope
        next
      }
      # Inside an HTML block, Markdown-looking text still renders as text.
      if ((leading_markup || html_block) && visible ~ /[^[:space:]]/) { found = 1; exit }
      if (visible !~ /[^[:space:]]/) {
        # An empty list marker can be followed by an indented block.
        if (in_list) pending_list_scope = scope
        if (paragraph) exit
        next
      }
      if (visible ~ /^[[:space:]]*##?#?#?#?#?([[:space:]]|$)/) {
        if (paragraph) exit
        next
      }
      # Common single-line link definitions do not render finding text.
      if (!paragraph && match(visible, /^ ? ? ?\[([^][\\]|\\.)+\]:[ \t]*/)) {
        label = substr(visible, 1, RLENGTH)
        destination = substr(visible, RLENGTH + 1)
        sub(/^ *\[/, "", label)
        sub(/\]:[ \t]*$/, "", label)
        # In the C locale, omit UTF-8 continuation bytes to count characters.
        label_length = length(label)
        label_length -= gsub(/[\200-\277]/, "", label)
        if (label_length <= 999 && label ~ /[^[:space:]]/ &&
            match(destination, /^(<([^<>\\]|\\.)*>|[^[:space:]<>()]+)/)) {
          title = substr(destination, RLENGTH + 1)
          if (title ~ /^[[:space:]]*$/ ||
              title ~ /^[ \t]+("([^"\\]|\\.)*"|\047([^\047\\]|\\.)*\047|\(([^()\\]|\\.)*\))[[:space:]]*$/) next
        }
      }
      if (match(visible, /^ ? ? ?(```+|~~~+)/)) {
        opener = substr(visible, 1, RLENGTH)
        info = substr(visible, RLENGTH + 1)
        sub(/^ +/, "", opener)
        if (substr(opener, 1, 1) == "~" || index(info, "`") == 0) {
          if (paragraph) exit
          fence = opener
          fence_scope = scope
          next
        }
      }
      # Check the rule before any trailing comments without joining markers.
      open_at = index(visible, "<!--")
      compact = open_at ? substr(visible, 1, open_at - 1) : visible
      gsub(/[[:space:]]/, "", compact)
      if (compact ~ /^(---+|[*][*][*]+|___+)$/) {
        tail = open_at ? substr(visible, open_at) : ""
        while (sub(/^[[:space:]]*<!--/, "", tail)) {
          close_at = index(tail, "-->")
          if (!close_at) {
            in_comment = 1
            comment_scope = scope
            tail = ""
            break
          }
          tail = substr(tail, close_at + 3)
        }
        if (tail !~ /[^[:space:]]/) {
          if (paragraph) exit
          next
        }
      }
      if (sub(/^ ? ? ?>[ \t]?/, "", visible)) {
        scope = scope " 0"
      } else if (match(visible, /^ ? ? ?([*+-]|[0-9]+[.)])([ \t]|$)/)) {
        # One to four padding columns belong to the list marker. More than
        # four leave an indented code block after one column of padding.
        marker = substr(visible, 1, RLENGTH)
        sub(/[ \t]$/, "", marker)
        digits = marker
        gsub(/[^0-9]/, "", digits)
        if (length(digits) > 9) break
        content = substr(visible, length(marker) + 1)
        column = length(marker)
        while (content ~ /^[ \t]/) {
          column += substr(content, 1, 1) == "\t" ? 4 - column % 4 : 1
          content = substr(content, 2)
        }
        if (column - length(marker) > 4 && content != "") {
          # The actual indentation is immaterial after the code threshold.
          content = "    " content
          column = length(marker) + 1
        }
        if (content == "" || column == length(marker)) column = length(marker) + 1
        # Route a checkbox followed by a comment through the same comment
        # parser as other list content. Any visible text after it still counts.
        if (content ~ /^\[[[:blank:]xX]\][ \t]+<!--/) {
          sub(/^\[[[:blank:]xX]\][ \t]+/, "", content)
        }
        visible = content
        scope = scope " " column
        in_list = 1
      } else break
      if (paragraph) exit
    }
    # A checkbox without task text does not supply a finding.
    if (in_list && visible ~ /^\[[[:blank:]xX]\][[:space:]]*$/) next
    if (in_list && match(visible, /^\[[[:blank:]xX]\][[:blank:]]+/) &&
        whitespace_references_only(substr(visible, RLENGTH + 1), 0)) next
    if (scope != "") { found = 1; exit }
    paragraph = 1
  }
  END { exit !(found || paragraph) }
' < "$synthesis_file"; then
  printf 'Verification failed. The synthesis has no findings to review in %s.\n' "$synthesis_file" >&2
  exit 1
fi
printf 'Synthesis has content in %s.\n' "$synthesis_file"
```

Headings, horizontal rules, empty task-list items, whitespace-only character
references, HTML tags without visible text, leading HTML comments, and ordinary
single-line link definitions do not count as findings.
Read the checked file and verify its findings against the workflow's evidence
before reporting success.

## When to Apply

**ALWAYS before:**
- Committing code
- Creating PRs
- Marking tasks complete
- Moving to next workflow phase
- Reporting results to user
- Claiming a bug is fixed

**In orchestrate.sh workflows:**
- After `probe` (discover) — verify synthesis file exists
- After `grasp` (define) — verify consensus score meets threshold
- After `tangle` (develop) — verify tests pass, not just that code was written
- After `ink` (deliver) — verify review actually ran, not just that it was dispatched

## Examples

### Correct: Evidence-Based Claim
```
$ npm test
  ✓ user.create() saves to database (45ms)
  ✓ user.create() validates email (12ms)
  Tests: 2 passed, 2 total

All 2 tests pass. ← Claim backed by output.
```

### Incorrect: Claim Without Evidence
```
I've implemented the feature. It should work now. The tests should pass.
← No test was run. "Should" is not evidence.
```

### Correct: Regression Test Red-Green
```
1. Write test → run → FAIL (expected, proves test detects the bug)
2. Implement fix → run → PASS (proves fix works)
3. Revert fix → run → FAIL (proves test isn't false-positive)
4. Restore fix → run → PASS (final confirmation)
```

## Integration with Other Skills

This skill is referenced by:
- `flow-develop.md` — verification gate after implementation
- `flow-deliver.md` — verification gate before delivery
- `skill-code-review.md` — verify review findings before reporting
- `skill-tdd.md` — red-green cycle requires evidence at each step
- `skill-factory.md` — autonomous pipeline must verify at every phase
