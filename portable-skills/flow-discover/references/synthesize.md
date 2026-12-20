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
    function lead_cols(s,    i, n, cols, c) {
        cols = 0
        n = length(s)
        for (i = 1; i <= n; i++) {
            c = substr(s, i, 1)
            if (c == " ") cols++
            else if (c == "\t") cols += 4 - (cols % 4)
            else break
        }
        return cols
    }
    function peel_cols(s, target,    i, n, cols, c) {
        cols = 0
        n = length(s)
        for (i = 1; i <= n && cols < target; i++) {
            c = substr(s, i, 1)
            if (c == "\t") cols += 4 - (cols % 4)
            else cols++
        }
        return substr(s, i)
    }
    function is_thematic_break(s,    m) {
        m = s; sub(/^[ \t]+/, "", m)
        return (m ~ /^(\*[ \t]*\*[ \t]*\*[\* \t]*|-[ \t]*-[ \t]*-[- \t]*|_[ \t]*_[ \t]*_[_ \t]*)$/)
    }
    function is_fence_open(s, max_ind,    m, ch, len, rest) {
        if (lead_cols(s) > max_ind) return 0
        m = s; sub(/^[ \t]+/, "", m)
        if (m !~ /^(```|~~~)/) return 0
        ch = substr(m, 1, 1)
        len = 0
        while (substr(m, len + 1, 1) == ch) len++
        rest = substr(m, len + 1)
        return (ch == "~" || index(rest, "`") == 0)
    }
    function peel_bq(s, count,    cur, i) {
        bq_ok = 1
        cur = s
        for (i = 0; i < count; i++) {
            if (cur !~ /^ ? ? ?>/) { bq_ok = 0; return "" }
            sub(/^ ? ? ?> ?/, "", cur)
        }
        return cur
    }
    function list_content_col(s, ind,    rest, mlen, sp, p, c, cols) {
        if (is_thematic_break(s)) return 0
        rest = s; sub(/^[ \t]+/, "", rest)
        if (rest ~ /^[-*+]([ \t]|$)/) {
            mlen = 1
        } else if (rest ~ /^[0-9]+[.)]([ \t]|$)/) {
            mlen = 1
            while (substr(rest, mlen, 1) ~ /[0-9]/) mlen++
        } else {
            return 0
        }
        cols = ind + mlen
        p = mlen + 1
        sp = 0
        while (p <= length(rest)) {
            c = substr(rest, p, 1)
            if (c == " ") { cols++; sp++; p++ }
            else if (c == "\t") { sp += 4 - (cols % 4); cols += 4 - (cols % 4); p++ }
            else break
        }
        if (p > length(rest) || sp > 4) return ind + mlen + 1
        return cols
    }
    function has_closing_ticks(sr, sp, k, max_ind,    rr, ln, trim, n, i, mlen) {
        for (rr = sr; rr <= total; rr++) {
            ln = lines[rr]
            if (rr > sr) {
                if (ln ~ /^[[:blank:]]*$/) return 0
                if (lead_cols(ln) <= max_ind) {
                    trim = ln; sub(/^[ \t]+/, "", trim)
                    if (trim ~ /^(#|##|###|####|#####|######)([[:blank:]]|$)/) return 0
                    if (trim ~ /^<!--/) return 0
                    if (trim ~ /^>/) return 0
                    if (is_thematic_break(ln)) return 0
                    if (is_fence_open(ln, max_ind)) return 0
                    if (list_content_col(ln, lead_cols(ln)) > 0) {
                        if (is_fence_open(peel_cols(ln, list_content_col(ln, lead_cols(ln))), 3)) return 0
                    }
                }
                i = 1
            } else {
                i = sp
            }
            n = length(ln)
            while (i <= n) {
                if (substr(ln, i, 1) == "`") {
                    mlen = 0
                    while (i + mlen <= n && substr(ln, i + mlen, 1) == "`") mlen++
                    if (mlen == k) return 1
                    i += mlen
                } else {
                    i++
                }
            }
        }
        return 0
    }
    function strip_comments_line(r, max_ind,    s, out, i, n, ch, k, p, mlen) {
        s = lines[r]
        out = ""
        i = 1
        n = length(s)
        while (i <= n) {
            if (in_comment) {
                p = index(substr(s, i), "-->")
                if (p == 0) return out
                i += p + 2
                in_comment = 0
                continue
            }
            if (code_ticks > 0) {
                if (substr(s, i, 1) == "`") {
                    mlen = 0
                    while (i + mlen <= n && substr(s, i + mlen, 1) == "`") mlen++
                    out = out substr(s, i, mlen)
                    i += mlen
                    if (mlen == code_ticks) code_ticks = 0
                    continue
                }
                out = out substr(s, i, 1)
                i++
                continue
            }
            ch = substr(s, i, 1)
            if (ch == "\\" && i < n) {
                out = out substr(s, i, 2)
                i += 2
                continue
            }
            if (ch == "`") {
                k = 0
                while (i + k <= n && substr(s, i + k, 1) == "`") k++
                out = out substr(s, i, k)
                if (has_closing_ticks(r, i + k, k, max_ind)) code_ticks = k
                i += k
                continue
            }
            if (substr(s, i, 4) == "<!--") {
                if (substr(s, i, 5) == "<!-->") { i += 5; continue }
                if (substr(s, i, 6) == "<!--->") { i += 6; continue }
                p = index(substr(s, i + 4), "-->")
                if (p == 0) {
                    in_comment = 1
                    return out
                }
                i += 4 + p + 2
                continue
            }
            out = out ch
            i++
        }
        return out
    }
    {
        sub(/\r$/, "")
        lines[++total] = $0
    }
    END {
        for (r = 1; r <= total; r++) {
            line = lines[r]
            if (in_fence) {
                bq_ok = 1
                fline = (fence_bq > 0 ? peel_bq(line, fence_bq) : line)
                if (!bq_ok) {
                    in_fence = 0
                } else {
                    find = lead_cols(fline)
                    if (fence_list_col > 0 && fline !~ /^[[:blank:]]*$/ && find < fence_list_col) {
                        in_fence = 0
                    } else {
                        if (find <= fence_max_ind) {
                            m = fline; sub(/^[ \t]+/, "", m)
                            if (m ~ /^(```|~~~)/) {
                                ch = substr(m, 1, 1)
                                len = 0
                                while (substr(m, len + 1, 1) == ch) len++
                                rest = substr(m, len + 1)
                                if (ch == fch && len >= flen && rest ~ /^[[:blank:]]*$/) {
                                    in_fence = 0
                                    continue
                                }
                            }
                        }
                        continue
                    }
                }
            }
            if (in_indented) {
                if (line ~ /^[[:blank:]]*$/ || lead_cols(line) >= indent_min) continue
                in_indented = 0
            }
            if (!in_comment && code_ticks == 0 && line ~ /^[[:blank:]]*$/) {
                in_para = 0
                continue
            }
            ind = lead_cols(line)
            if (!in_comment && code_ticks == 0) {
                while (list_depth > 0 && ind < list_cols[list_depth]) list_depth--
                base_col = (list_depth > 0 ? list_cols[list_depth] : 0)
                if (!in_para && ind >= base_col + 4) {
                    in_indented = 1
                    indent_min = base_col + 4
                    continue
                }
                if (is_fence_open(line, base_col + 3)) {
                    m = line; sub(/^[ \t]+/, "", m)
                    fch = substr(m, 1, 1)
                    flen = 0
                    while (substr(m, flen + 1, 1) == fch) flen++
                    in_fence = 1
                    fence_bq = 0
                    fence_list_col = base_col
                    fence_max_ind = base_col + 3
                    in_para = 0
                    continue
                }
                # Check for fences opened after list markers and/or blockquote prefixes
                cur = line; cur_bq = 0; cur_lcol = 0; cur_base = base_col
                while (1) {
                    cind = lead_cols(cur)
                    if (cind > cur_base + 3) break
                    if (cur ~ /^ ? ? ?>/) {
                        sub(/^ ? ? ?> ?/, "", cur)
                        cur_bq++; cur_lcol = 0; cur_base = 0
                        continue
                    }
                    cl = list_content_col(cur, cind)
                    if (cl > 0) {
                        cur = peel_cols(cur, cl)
                        cur_lcol += cl; cur_base = 0
                        continue
                    }
                    break
                }
                if ((cur_bq > 0 || cur_lcol > 0) && is_fence_open(cur, 3)) {
                    m = cur; sub(/^[ \t]+/, "", m)
                    fch = substr(m, 1, 1)
                    flen = 0
                    while (substr(m, flen + 1, 1) == fch) flen++
                    lcol = list_content_col(line, ind)
                    if (cur_bq == 0 && lcol > 0) list_cols[++list_depth] = lcol
                    in_fence = 1
                    fence_bq = cur_bq
                    fence_list_col = cur_lcol
                    fence_max_ind = cur_lcol + 3
                    in_para = 0
                    continue
                }
                lcol = list_content_col(line, ind)
                if (lcol > 0) list_cols[++list_depth] = lcol
            } else {
                base_col = (list_depth > 0 ? list_cols[list_depth] : 0)
            }
            had_comment = in_comment
            had_code = (code_ticks > 0)
            orig = line
            line = strip_comments_line(r, base_col + 3)
            had_stripped = (line != orig)
            if (had_comment || orig ~ /^[[:blank:]]*<!--/) sub(/^[[:blank:]]+/, "", line)
            sub(/[[:blank:]]+$/, "", line)
            if (line ~ /^[[:blank:]]*$/ || (had_stripped && line ~ /^[[:blank:]]*([-*+]|[0-9]+[.)])[[:blank:]]*$/)) {
                if (orig ~ /^ ? ? ?<!--/) in_para = 0
                continue
            }
            if (!had_comment && !had_code && orig ~ /^##?[[:blank:]]/) {
                flush_heading()
                section = ""
                in_para = 0
                list_depth = 0
                if (line ~ /^##[[:blank:]]+Key Takeaways[[:blank:]]*$/ && counts["takeaways"] == 0) section = "takeaways"
                else if (line ~ /^##[[:blank:]]+Key Findings[[:blank:]]*$/ && counts["findings"] == 0) section = "findings"
                else if (line ~ /^##[[:blank:]]+Executive Summary[[:blank:]]*$/ && counts["exec_summary"] == 0) section = "exec_summary"
                else if (line ~ /^##[[:blank:]]+Summary[[:blank:]]*$/ && counts["summary"] == 0) section = "summary"
                continue
            }
            if (!had_comment && !had_code && orig ~ /^###+[[:blank:]]/) {
                flush_heading()
                pending_heading = line
                sub(/^###+[[:blank:]]*/, "", pending_heading)
                in_para = 0
                list_depth = 0
                continue
            }
            in_para = 1
            pending_heading = ""
            save(line)
        }
        flush_heading()
        if (counts["takeaways"]) print snippets["takeaways"]
        else if (counts["findings"]) print snippets["findings"]
        else if (counts["exec_summary"]) print snippets["exec_summary"]
        else print snippets["summary"]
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
