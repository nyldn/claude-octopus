### STEP 6: Synthesize In-Conversation (MANDATORY)

Synthesize the collected results in the current conversation.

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

**Write the synthesis to a private draft:**

```bash
draft_dir=$(mktemp -d "${TMPDIR:-/tmp}/octopus-discover-draft.XXXXXXXX") || exit 1
SYNTHESIS_DRAFT="$draft_dir/synthesis.md"
SYNTHESIS_FILE="${HOME}/.claude-octopus/results/probe-synthesis-${RUN_ID:?}.md"
printf 'SYNTHESIS_DRAFT=%q\nSYNTHESIS_FILE=%q\n' "$SYNTHESIS_DRAFT" "$SYNTHESIS_FILE"
```

Save both literal assignments with the run ID in the task handoff. Restore them
in each shell that needs them. Write and revise the draft at `$SYNTHESIS_DRAFT`.
Keep the draft for correction if verification fails.

Before presenting the synthesis, restore `OCTOPUS_RESEARCH_EVIDENCE` from the
bootstrap alongside the run ID. Verify the draft and use the returned result.
If the saved setting is `false`, publish the draft
without mechanical evidence verification and tell the user that it was disabled.
A missing durable run or failed verification otherwise stops publication.
The verifier restores the saved execution identity for new runs. For an older
run without a saved identity, verify in the original host session when possible
so the verifier can read that session's execution ledger.

```bash
if [[ ! -f "${SYNTHESIS_DRAFT:?}" || ! -s "$SYNTHESIS_DRAFT" ]]; then
  echo "VALIDATION FAILED: Synthesis draft is missing or empty" >&2
  exit 1
fi

if [[ "${OCTOPUS_RESEARCH_EVIDENCE:-true}" == false ]]; then
  publication_source="${SYNTHESIS_DRAFT:?}"
  printf '%s\n' 'Discover evidence verification was explicitly disabled for this run.' >&2
else
  if ! verification_output=$("${OCTO_RESEARCH_ROOT:?}/scripts/orchestrate.sh" research-verify \
      "${RUN_ID:?}" "${SYNTHESIS_DRAFT:?}"); then
    echo "VALIDATION FAILED: Research evidence verification failed" >&2
    exit 1
  fi

  # The CLI can print startup diagnostics before the published path.
  publication_source=${verification_output##*$'\n'}
  if [[ "$publication_source" != /*/"${SYNTHESIS_FILE##*/}" ]]; then
    echo "VALIDATION FAILED: Research verifier did not return this run's published synthesis" >&2
    exit 1
  fi
fi

if [[ ! -f "$publication_source" || ! -s "$publication_source" ]]; then
  echo "VALIDATION FAILED: Research synthesis is missing or empty" >&2
  exit 1
fi

if [[ "$publication_source" != "${SYNTHESIS_FILE:?}" ]]; then
  (
    destination=$(dirname "$SYNTHESIS_FILE") || exit 1
    mkdir -p "$destination" || exit 1
    staged_dir=$(mktemp -d "$destination/.discovery-handoff.XXXXXXXX") || exit 1
    staged_file="$staged_dir/${SYNTHESIS_FILE##*/}"
    trap 'rm -f -- "$staged_file"; rmdir -- "$staged_dir"' EXIT
    (umask 077; cat < "$publication_source" > "$staged_file") || exit 1
    if [[ ! -s "$staged_file" ]]; then
      echo "VALIDATION FAILED: Staged research synthesis is empty" >&2
      exit 1
    fi
    mv -f -- "$staged_file" "$destination/"
  ) || exit 1
fi
```

After successful publication, remove the private draft and its temporary
directory. Restore the literal `SYNTHESIS_FILE` for state updates and completion.
Use its contents for the final response.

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
if ! key_findings=$(LC_ALL=C awk '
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
    function join_buf(arr, n,    i, j, m) {
        if (n <= 0) return ""
        m = n
        while (m > 1) {
            j = 0
            for (i = 1; i <= m; i += 2) {
                if (i + 1 <= m) arr[++j] = arr[i] arr[i + 1]
                else arr[++j] = arr[i]
            }
            m = j
        }
        return arr[1]
    }
    function expand_tabs(s,    out, buf, bn, pre, i, n, col, c, pad) {
        if (index(s, "\t") == 0) return s
        if (s ~ /^[[:blank:]]*$/) return ""
        match(s, /^[ \t>0-9.*+)-]*/)
        if (RLENGTH == 0) return s
        pre = substr(s, 1, RLENGTH)
        if (index(pre, "\t") == 0) return s
        out = ""; bn = 0; col = 0; n = length(pre)
        for (i = 1; i <= n; i++) {
            if (length(out) >= 1024) { buf[++bn] = out; out = "" }
            c = substr(pre, i, 1)
            if (c == "\t") {
                pad = 4 - (col % 4)
                out = out substr("    ", 1, pad)
                col += pad
            } else {
                out = out c
                col++
            }
        }
        if (out != "") buf[++bn] = out
        return join_buf(buf, bn) substr(s, RLENGTH + 1)
    }
    function lead_cols(s) {
        match(s, /^ */)
        return RLENGTH
    }
    function is_thematic_break(s,    m) {
        m = s; sub(/^ +/, "", m)
        return (m ~ /^(\*[ \t]*\*[ \t]*\*[\* \t]*|-[ \t]*-[ \t]*-[- \t]*|_[ \t]*_[ \t]*_[_ \t]*)$/)
    }
    function is_fence_open(s, max_ind,    m, ch, len, rest) {
        if (lead_cols(s) > max_ind) return 0
        m = s; sub(/^ +/, "", m)
        if (m !~ /^(```|~~~)/) return 0
        ch = substr(m, 1, 1)
        len = 0
        while (substr(m, len + 1, 1) == ch) len++
        rest = substr(m, len + 1)
        return (ch == "~" || index(rest, "`") == 0)
    }
    function peel_fence_containers(s,    cur, i, op, need) {
        fence_ok = 1
        cur = s
        for (i = 1; i <= fence_op_count; i++) {
            op = fence_ops[i]
            if (op == "bq") {
                if (cur !~ /^ ? ? ?>/) { fence_ok = 0; return "" }
                sub(/^ ? ? ?> ?/, "", cur)
            } else {
                need = op + 0
                if (cur ~ /^[[:blank:]]*$/) { cur = ""; continue }
                if (lead_cols(cur) < need) { fence_ok = 0; return "" }
                cur = substr(cur, need + 1)
            }
        }
        return cur
    }
    function list_content_col(s, ind,    rest, mlen, sp, p) {
        if (is_thematic_break(s)) return 0
        rest = s; sub(/^ +/, "", rest)
        if (rest ~ /^[-*+]( |$)/) {
            mlen = 1
        } else if (rest ~ /^[0-9]+[.)]( |$)/) {
            mlen = 1
            while (substr(rest, mlen, 1) ~ /[0-9]/) mlen++
            if (mlen - 1 > 9) return 0
        } else {
            return 0
        }
        p = mlen + 1
        sp = 0
        while (p <= length(rest) && substr(rest, p, 1) == " ") { sp++; p++ }
        if (p > length(rest) || sp > 4) return ind + mlen + 1
        return ind + mlen + sp
    }
    function bq_prefix(s, base_ind,    cur, d) {
        cur = s
        if (base_ind > 0 && lead_cols(cur) >= base_ind) cur = substr(cur, base_ind + 1)
        d = 0
        while (cur ~ /^ ? ? ?>/) {
            sub(/^ ? ? ?> ?/, "", cur)
            d++
        }
        bq_rest = cur
        return d
    }
    function sr_bq_depth(s,    cur, best, i, cind, lc, d) {
        best = 0
        for (i = 1; i <= list_depth; i++) {
            if (list_cols[i] <= lead_cols(s)) best = list_cols[i]
        }
        cur = (best > 0 ? substr(s, best + 1) : s)
        d = 0
        while (1) {
            cind = lead_cols(cur)
            if (cind > 3) break
            if (cur ~ /^ ? ? ?>/) {
                sub(/^ ? ? ?> ?/, "", cur)
                d++
                continue
            }
            lc = list_content_col(cur, cind)
            if (lc > 0) {
                cur = substr(cur, lc + 1)
                continue
            }
            break
        }
        return d
    }
    function is_para_list_break(s,    m, mlen) {
        if (is_thematic_break(s)) return 0
        m = s; sub(/^ +/, "", m)
        if (m ~ /^[-*+] [[:blank:]]*[^[:blank:]]/) return 1
        if (m ~ /^0*1[.)] [[:blank:]]*[^[:blank:]]/) {
            mlen = 1
            while (substr(m, mlen, 1) ~ /[0-9]/) mlen++
            return (mlen - 1 <= 9)
        }
        return 0
    }
    function is_para_break_line(sln, base_ind, pbq,    ln_bq, trim) {
        if (sln ~ /^[[:blank:]]*$/) return 1
        ln_bq = bq_prefix(sln, base_ind)
        if (ln_bq > pbq) return 1
        if (bq_rest ~ /^[[:blank:]]*$/) return 1
        if (lead_cols(bq_rest) <= 3) {
            trim = bq_rest; sub(/^ +/, "", trim)
            if (trim ~ /^(#|##|###|####|#####|######)([[:blank:]]|$)/) return 1
            if (trim ~ /^<!--/) return 1
            if (is_thematic_break(bq_rest)) return 1
            if (is_fence_open(bq_rest, 3)) return 1
            if (is_para_list_break(bq_rest)) return 1
        }
        return 0
    }
    function scan_para_ticks(sr, max_ind, pbq, key,    rr, ln, sln, base_ind, n, i, w, p, mlen, stop_r) {
        base_ind = max_ind - 3
        stop_r = total + 1
        for (rr = sr; rr <= total; rr++) {
            ln = lines[rr]
            sln = slines[rr]
            if (rr > sr && is_para_break_line(sln, base_ind, pbq)) { stop_r = rr; break }
            if (index(ln, "`") == 0) continue
            n = length(ln)
            i = 1
            while (i <= n) {
                if (substr(ln, i, 1) == "`") {
                    mlen = 0
                    while (i + mlen <= n && substr(ln, i + mlen, 1) == "`") mlen++
                    last_tick_r[key, mlen] = rr
                    last_tick_p[key, mlen] = i
                    i += mlen
                } else {
                    w = substr(ln, i, 256)
                    p = index(w, "`")
                    if (p == 0) i += 256
                    else i += p - 1
                }
            }
        }
        tick_stop[key] = stop_r
    }
    function has_closing_ticks(r, sp, k, max_ind,    key) {
        key = para_id ":" max_ind
        if (!(key in tick_stop) || r >= tick_stop[key]) scan_para_ticks(r, max_ind, para_bq, key)
        if (!((key, k) in last_tick_r)) return 0
        return (last_tick_r[key, k] > r || (last_tick_r[key, k] == r && last_tick_p[key, k] >= sp))
    }
    function strip_comments_line(r, max_ind,    s, i, n, ch, k, p, mlen, win, wlen, cur, buf, bn) {
        s = lines[r]
        if (!in_comment && code_ticks == 0 && index(s, "<!--") == 0 && index(s, "`") == 0) return s
        cur = ""; bn = 0
        i = 1
        n = length(s)
        while (i <= n) {
            if (length(cur) >= 1024) { buf[++bn] = cur; cur = "" }
            if (in_comment) {
                win = substr(s, i, 256)
                p = index(win, "-->")
                if (p == 0) {
                    if (i + 256 > n) break
                    i += 253
                } else {
                    i += p + 2
                    in_comment = 0
                }
                continue
            }
            if (code_ticks > 0) {
                if (substr(s, i, 1) == "`") {
                    mlen = 0
                    while (i + mlen <= n && substr(s, i + mlen, 1) == "`") mlen++
                    cur = cur substr(s, i, mlen)
                    i += mlen
                    if (mlen == code_ticks) code_ticks = 0
                    continue
                }
                win = substr(s, i, 256)
                p = index(win, "`")
                if (p == 0) {
                    cur = cur win
                    i += length(win)
                } else {
                    cur = cur substr(win, 1, p - 1)
                    i += p - 1
                }
                continue
            }
            ch = substr(s, i, 1)
            if (ch == "\\" && i < n) {
                cur = cur substr(s, i, 2)
                i += 2
                continue
            }
            if (ch == "`") {
                k = 0
                while (i + k <= n && substr(s, i + k, 1) == "`") k++
                cur = cur substr(s, i, k)
                if (has_closing_ticks(r, i + k, k, max_ind)) code_ticks = k
                i += k
                continue
            }
            if (ch == "<" && substr(s, i, 4) == "<!--") {
                if (substr(s, i, 5) == "<!-->") { i += 5; continue }
                if (substr(s, i, 6) == "<!--->") { i += 6; continue }
                in_comment = 1
                i += 4
                continue
            }
            win = substr(s, i, 256)
            wlen = length(win)
            if (match(win, /\\[`<\\]|`|<!--/) == 0) {
                if (i + wlen > n) {
                    cur = cur win
                    break
                }
                cur = cur substr(win, 1, wlen - 3)
                i += wlen - 3
            } else if (RSTART > 1) {
                cur = cur substr(win, 1, RSTART - 1)
                i += RSTART - 1
            } else {
                cur = cur ch
                i++
            }
        }
        if (cur != "") buf[++bn] = cur
        return join_buf(buf, bn)
    }
    {
        sub(/\r$/, "")
        lines[++total] = $0
        slines[total] = expand_tabs($0)
    }
    END {
        para_id = 1
        for (r = 1; r <= total; r++) {
            line = lines[r]
            sline = slines[r]
            if (in_fence) {
                fline = peel_fence_containers(sline)
                if (!fence_ok) {
                    in_fence = 0
                } else {
                    if (lead_cols(fline) <= 3) {
                        m = fline; sub(/^ +/, "", m)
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
            if (in_indented) {
                if (sline ~ /^[[:blank:]]*$/ || lead_cols(sline) >= indent_min) continue
                in_indented = 0
            }
            if (!in_comment && code_ticks == 0 && sline ~ /^[[:blank:]]*$/) {
                in_para = 0
                para_id++
                continue
            }
            ind = lead_cols(sline)
            para_reset = 0
            if (!in_comment && code_ticks == 0) {
                while (list_depth > 0 && ind < list_cols[list_depth]) list_depth--
                base_col = (list_depth > 0 ? list_cols[list_depth] : 0)
                prev_base_col = base_col
                if (!in_para && ind >= base_col + 4) {
                    in_indented = 1
                    indent_min = base_col + 4
                    para_id++
                    continue
                }
                cur = sline; cur_n = 0
                if (base_col > 0) {
                    cur_ops[++cur_n] = base_col
                    cur = substr(cur, base_col + 1)
                }
                while (1) {
                    cind = lead_cols(cur)
                    if (cind > 3) break
                    if (cur ~ /^ ? ? ?>/) {
                        sub(/^ ? ? ?> ?/, "", cur)
                        cur_ops[++cur_n] = "bq"
                        continue
                    }
                    cl = list_content_col(cur, cind)
                    if (cl > 0) {
                        cur = substr(cur, cl + 1)
                        cur_ops[++cur_n] = cl
                        continue
                    }
                    break
                }
                if (is_fence_open(cur, 3)) {
                    m = cur; sub(/^ +/, "", m)
                    fch = substr(m, 1, 1)
                    flen = 0
                    while (substr(m, flen + 1, 1) == fch) flen++
                    lcol = list_content_col(sline, ind)
                    if (lcol > 0) list_cols[++list_depth] = lcol
                    in_fence = 1
                    fence_op_count = cur_n
                    for (fi = 1; fi <= cur_n; fi++) fence_ops[fi] = cur_ops[fi]
                    in_para = 0
                    para_id++
                    continue
                }
                lcur = sline; ltot = 0
                if (base_col > 0 && lead_cols(lcur) >= base_col) {
                    ltot = base_col
                    lcur = substr(lcur, base_col + 1)
                }
                while (lead_cols(lcur) <= 3) {
                    lcol = list_content_col(lcur, lead_cols(lcur))
                    if (lcol <= 0) break
                    ltot += lcol
                    list_cols[++list_depth] = ltot
                    base_col = ltot
                    lcur = substr(lcur, lcol + 1)
                }
                if (!in_para) {
                    para_bq = sr_bq_depth(sline)
                } else if (is_para_break_line(sline, prev_base_col, para_bq)) {
                    para_id++
                    para_bq = sr_bq_depth(sline)
                }
                if (bq_prefix(lcur, 0) > 0 && bq_rest ~ /^[[:blank:]]*$/) para_reset = 1
                else if (lead_cols(bq_rest) <= 3 && is_thematic_break(bq_rest)) para_reset = 1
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
            if (line ~ /^[[:blank:]]*$/ || (had_stripped && line ~ /^([[:blank:]]*>)*[[:blank:]]*([-*+]|[0-9]+[.)])?[[:blank:]]*$/)) {
                if (orig ~ /^ ? ? ?<!--/) { in_para = 0; para_id++ }
                continue
            }
            if (!had_comment && !had_code && orig ~ /^##?[[:blank:]]/) {
                flush_heading()
                section = ""
                in_para = 0
                para_id++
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
                para_id++
                list_depth = 0
                continue
            }
            if (para_reset) {
                in_para = 0
                para_id++
            } else {
                in_para = 1
            }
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

**Include attribution:** List only external providers whose results you used.
Name the model that wrote the synthesis, or the host if the model is unknown.
Use the matching indicator when applicable.
```
*Multi-AI Research powered by Claude Octopus*
*Providers: <external providers whose results were used>*
*Synthesis: <model or host that wrote the synthesis>*
*Full synthesis: $SYNTHESIS_FILE*
```
