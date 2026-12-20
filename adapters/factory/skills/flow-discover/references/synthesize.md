### STEP 6: Synthesize In-Conversation (MANDATORY - Host Synthesizes)

**You (the host model) synthesize the collected results directly in conversation.** This replaces the previous direct-provider synthesis call that frequently timed out.

**Use this exact canonical 5-section structure** (aligned with `commands/research.md`) in exact top-level order:

1. **`## Executive Summary`** — 2-4 sentence synthesis directly answering the original question, paired with an explicit confidence level (`High`, `Medium`, or `Low`) and rationale
2. **`## Themes`** — Grouped findings across key themes showing cross-provider agreement and explicit dissent/conflicts with reasoned resolution (any claim of independent corroboration requires at least two independent sources). Render alternate analytical formats (such as comparison matrices, impact/effort priority tables, or deep-dive tables) as `###` subsections inside `## Themes` rather than adding extra top-level sections
3. **`## Key Takeaways`** — Prioritized, actionable conclusions and recommended next steps tied directly to the themes above
4. **`## Sources`** — Numbered source list (`[Source 1]`, `[Source 2]`, ...) recording each external source's ledger ID (`[S001]` / `[source:S001]`) and/or canonical source URL (so `[Source N]` resolves unambiguously against `sources.jsonl`), or a verifiable workspace `path:line` citation (e.g., `scripts/lib/review.sh:42`) for local repository files, along with publication/access context, provider attribution, and what each source contributed. `research-verify` treats `## Sources` as bibliographic metadata and skips claim-number/quotation checks inside that section so access dates do not trigger false mismatches
5. **`## Methodology`** — Providers queried, intensity/breadth tier, search and synthesis approach, scope bounds, and known blind spots, gaps, or limitations

**Quality rules:**
- Every factual claim MUST use one of three attribution forms: (1) a numbered source from `## Sources` (`[Source N]`, e.g., `[Source 1]`, resolved through `## Sources` via its ledger ID `[S00N]` or canonical source URL) or a direct ledger ID (`[S001]` / `[source:S001]`), (2) a verifiable workspace `path:line` citation (e.g., `scripts/lib/review.sh:42` or `scripts/lib/review.sh:40-48`) for claims supported solely by local repository files, OR (3) an explicit `[Inference]` (case-insensitive `[inference]`) tag when reasoned rather than directly observed
- Mechanical vs manual verification boundary: `research-verify` mechanically audits body-line claims containing numbers, straight double-quoted quotations of at least 4 characters, workspace `path:line` citations, or ledger citations (`[Source N]` / `[S001]` / `[source:S001]`) outside `## Sources`, skipping `## Sources` body lines, column-zero Markdown headings (`#...`), and column-zero triple-backtick (` ``` `) fenced code blocks (indented headings/fences and tilde fences are audited as body lines). Uncited qualitative/non-numeric claims, curly or shorter (<4-character) quotations, and any factual/numeric claims or citations inside `## Sources`, skipped headings, or skipped fenced code blocks are not automatically audited by `research-verify` and require explicit manual/reviewer attribution review before final delivery. Unsupported claims without a valid source citation (`[Source N]`, `[S001]`, or workspace `path:line`) or `[Inference]` / `[inference]` fail the research quality gate and MUST be verified or re-tagged before delivery
- Write tickets, issues and requirements by their full ID (`PLAT-1931`, not `1931`) and probe results as `probe-4` (not `probe 4`). The evidence gate checks numbers classified as numeric claims unless explicitly marked `[Inference]` / `[inference]`; standalone ordinal references are not quantities
- Short but specific findings may be MORE valuable than lengthy general analysis
- Minority opinions and dissenting views MUST be preserved — they often contain critical insights
- Concrete examples (code, file paths, commands) outweigh abstract discussion
- Attribute findings to their source provider (🔴 Codex, 🧭 Antigravity, 🔵 Claude Sonnet, 🟣 Perplexity)

**Write synthesis to file:**

```bash
SYNTHESIS_FILE="${HOME}/.claude-octopus/results/probe-synthesis-${RUN_ID}.md"
mkdir -p "$(dirname "$SYNTHESIS_FILE")" || exit 1
printf 'SYNTHESIS_FILE=%q\n' "$SYNTHESIS_FILE"
```

Save the printed assignment in the task handoff with the run ID. Restore it
at the start of each later shell call that uses the synthesis, including
completion and any resumed call. Write the synthesis content to
`$SYNTHESIS_FILE` before running the validation gate.

Before presenting the synthesis, run the mechanical evidence gate when the durable run is available:

```bash
if ! "$OCTO_RESEARCH_ROOT/scripts/orchestrate.sh" research-verify \
    "$RUN_ID" "$SYNTHESIS_FILE"; then
  echo "VALIDATION FAILED: Research evidence verification failed"
  exit 1
fi
```

If verification reports an unfetched source, retain the warning in the report; do not present that claim as independently verified.


### STEP 7: Verify, Update State & Present (Only After Steps 1-6 Complete)

**Verify synthesis file exists (probe-synthesis-*.md pattern):**

```bash
# Verify the synthesis file was written (matches probe-synthesis-*.md pattern)
if [[ ! -f "$SYNTHESIS_FILE" || ! -r "$SYNTHESIS_FILE" || ! -s "$SYNTHESIS_FILE" ]]; then
  echo "❌ VALIDATION FAILED: Synthesis must be a readable, non-empty regular file"
  exit 1
fi
echo "✅ VALIDATION PASSED: $SYNTHESIS_FILE"
```

**Update state:** Save up to three nonblank lines from Key Takeaways (or legacy
Key Findings). If that section is empty or missing, use Executive Summary or
the older Summary heading. If neither section has content, stop before updating
state and correct the synthesis. A subsection heading counts as a finding when
it has no body text.

```bash
if ! key_findings=$(awk '
    function save(line) {
        if (section != "" && counts[section] < 3) {
            snippets[section] = snippets[section] (counts[section] ? " " : "") line
            counts[section]++
        }
    }
    function flush_heading() {
        if (pending_heading != "") save(pending_heading)
        pending_heading = ""
    }
    {
        sub(/\r$/, "")
        if (!in_fence) {
            if (in_comment) {
                end_pos = index($0, "-->")
                if (end_pos > 0) {
                    $0 = substr($0, end_pos + 3)
                    in_comment = 0
                } else {
                    next
                }
            }
            while (match($0, /<!--/)) {
                pre = substr($0, 1, RSTART - 1)
                after = substr($0, RSTART + 4)
                end_pos = index(after, "-->")
                if (end_pos > 0) {
                    $0 = pre substr(after, end_pos + 3)
                } else {
                    $0 = pre
                    in_comment = 1
                    break
                }
            }
            if (in_comment && $0 ~ /^[[:blank:]]*$/) next
        }
    }
    /^ ? ? ?(```|~~~)/ {
        m = $0; sub(/^ */, "", m)
        ch = substr(m, 1, 1)
        len = 0
        while (substr(m, len + 1, 1) == ch) len++
        rest = substr(m, len + 1)
        if (!in_fence) {
            if (ch == "~" || index(rest, "`") == 0) {
                in_fence = 1; fch = ch; flen = len
                next
            }
        } else if (ch == fch && len >= flen && rest ~ /^[[:blank:]]*$/) {
            in_fence = 0
            next
        }
    }
    in_fence { next }
    /^##?[[:blank:]]/ {
        flush_heading()
        section = ""
        if ($0 ~ /^##[[:blank:]]+(Key Takeaways|Key Findings)[[:blank:]]*$/) section = "findings"
        if ($0 ~ /^##[[:blank:]]+(Executive Summary|Summary)[[:blank:]]*$/) section = "summary"
        next
    }
    /^###+[[:blank:]]/ {
        flush_heading()
        pending_heading = $0
        sub(/^###+[[:blank:]]+/, "", pending_heading)
        next
    }
    NF {
        pending_heading = ""
        save($0)
    }
    END {
        flush_heading()
        print counts["findings"] ? snippets["findings"] : snippets["summary"]
    }
' < "$SYNTHESIS_FILE"); then
  echo "VALIDATION FAILED: Could not read synthesis context" >&2
  exit 1
fi
if [[ -z "$key_findings" ]]; then
  echo "VALIDATION FAILED: Synthesis needs a non-empty Key Takeaways, Key Findings, or Summary section" >&2
  exit 1
fi

printf '%s' "$key_findings" | "${OCTO_ROOT:?}/scripts/state-manager.sh" update_context_stdin "discover" || exit 1
# Track actual providers used (dynamic — from fleet output, not hardcoded)
for _provider in $(echo "$FLEET_OUTPUT" | cut -d'|' -f1 | sort -u); do
  "${OCTO_ROOT:?}/scripts/state-manager.sh" update_metrics "provider" "$_provider" || exit 1
done
"${OCTO_ROOT:?}/scripts/state-manager.sh" update_metrics "phases_completed" "1" || exit 1
```

If any state operation fails, stop before presenting results, publishing the
handoff or marking the task complete. Preserve earlier successful writes for
inspection. On recovery, resume at the failed operation with the same synthesis
and provider list. Do not repeat successful provider counts or the completed-phase
increment. Do not rerun the entire state block after a partial success.

**Present results** using the canonical 5-section structure (`## Executive Summary`, `## Themes`, `## Key Takeaways`, `## Sources`, `## Methodology`), tailored to context (Dev vs Knowledge):

**For Dev Context:**
- `## Executive Summary`: Technical research summary and confidence level
- `## Themes`: Perspectives from all providers, with library/tool comparison matrices or deep-dive tables as `###` subsections inside `## Themes`
- `## Key Takeaways`: Recommended implementation approach and prioritized next steps

**For Knowledge Context:**
- `## Executive Summary`: Strategic research summary and confidence level
- `## Themes`: Perspectives from all providers, with framework analysis or comparison matrices as `###` subsections inside `## Themes`
- `## Key Takeaways`: Recommended approach with business rationale and prioritized next steps

**Include attribution:**
```
*Multi-AI Research powered by Claude Octopus*
*Providers: available external providers + 🔵 Claude*
*Full synthesis: $SYNTHESIS_FILE*
```
