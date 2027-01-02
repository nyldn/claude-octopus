---
name: skill-staged-review
description: "Use when a PR or feature needs both specification and code-quality review"
metadata:
  short-description: "Check specification compliance, then review code quality"
disable-model-invocation: true
---

> **Host: Codex CLI** — This skill was designed for Claude Code and adapted for Codex.
> Invoke installed skills by their `$skill-name`. Known Octopus commands are mapped below. A remaining `/octo:*` reference is a Claude Code command; do not execute it in Codex or invent an equivalent.
> Before the first helper call, derive the absolute plugin root from this loaded skill's path by finding its ancestor containing `.codex-plugin/plugin.json`. Verify that root, bind `OCTO_ROOT`, `CODEX_PLUGIN_ROOT`, and `CLAUDE_PLUGIN_ROOT` to the same root, and export all three in each fresh shell before launching child processes. Use the verified absolute helper path when needed. Do not infer the root from the user's project or assume exports survive tool calls. Stop and report a missing installation if the root cannot be verified.
> Use the active Codex shell and subagent tools. Do not claim a provider, model, or host subagent is available until the current session exposes it.
> Claude-native tool calls in examples are prompt templates to adapt, not Codex call signatures. If a mandatory verification agent or tool is unavailable or unauthorized, report that verification did not run and stop the affected completion step. Never claim a skipped check passed.
> Attribute commits only to actual contributors; do not copy fixed model attribution trailers from examples.
> For host tool equivalents, see `codex-skills/blocks/codex-host-adapter.md`.

> Invoke this entry as `$skill-staged-review` in Codex. Code-fenced Claude command examples are reference text, not Codex shell commands.


## Execution Contract (MANDATORY - CANNOT SKIP)

This generated Codex skill preserves an enforced workflow contract from the source skill.

**PROHIBITED:**
- Do not summarize, simulate, or skip the referenced workflow command when this skill requires execution.
- Do not claim provider output or validation artifacts exist without checking the actual files or command output.
- Do not continue silently when a required provider, command, or host capability is unavailable; report the unavailable dependency and use a supported fallback.


# Two-Stage Review Pipeline

Separates **spec compliance** (did you build the right thing?) from **code quality**
(did you build it right?). Stage 1 must pass before Stage 2 runs.


## Stage 1: Spec Compliance

Validates the implementation against the intent contract.

### Step 1: Load Intent Contract

```bash
PLAN_STORAGE="${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/plan-storage.sh"
OCTO_PLAN_DIR="$("$PLAN_STORAGE" current "$PWD" 2>/dev/null)" || {
  printf '%s\n' 'Stage 1 incomplete: no current intent contract could be resolved.' >&2
  exit 1
}
INTENT_FILE="${OCTO_PLAN_DIR:+${OCTO_PLAN_DIR}/session-intent.md}"
if [[ ! -f "$INTENT_FILE" ]] || ! INTENT_CONTENT=$(cat -- "$INTENT_FILE"); then
  printf 'Stage 1 incomplete: cannot read the intent contract at %s.\n' "$INTENT_FILE" >&2
  exit 1
fi
if [[ "$INTENT_CONTENT" != *[![:space:]]* ]]; then
  printf 'Stage 1 incomplete: the intent contract at %s is blank.\n' "$INTENT_FILE" >&2
  exit 1
fi
if ! awk '
  function columns(prefix, width,    i) {
    for (i = 1; i <= length(prefix); i++) {
      width += substr(prefix, i, 1) == "\t" ? 4 - width % 4 : 1
    }
    return width
  }
  function literal_html_end(text, in_paragraph,    lower, tag, name) {
    lower = tolower(text)
    if (lower ~ /^<(pre|script|style|textarea)([[:blank:]>]|$)/)
      return "</(pre|script|style|textarea)>"
    if (lower ~ /^<template([[:blank:]>]|$)/) return "</template[[:blank:]]*>"
    if (text ~ /^<!--/) return "-->"
    if (text ~ /^<[?]/) return "[?]>"
    if (text ~ /^<![A-Za-z]/) return ">"
    if (text ~ /^<!\[CDATA\[/) return "]]>"

    # CommonMark block tags can interrupt a paragraph and end at a blank line.
    if (match(lower, /^<\/?[a-z][a-z0-9-]*/) &&
        substr(lower, RLENGTH + 1) ~ /^([[:blank:]>]|\/>|$)/) {
      tag = substr(lower, 1, RLENGTH)
      sub(/^<\/?/, "", tag)
      if (index(block_tags, " " tag " ")) return "^$"
    }

    # Other tags must be complete, standalone, and outside a paragraph.
    if (in_paragraph || text !~ /^<\/?[A-Za-z]/ || lower ~ /^<(pre|script|style|textarea)\/>/)
      return ""
    name = "[A-Za-z][A-Za-z0-9-]*"
    if (text ~ ("^</" name "[[:blank:]]*>[[:blank:]]*$") ||
        text ~ ("^<" name html_attributes "[[:blank:]]*/?>[[:blank:]]*$")) return "^$"
    return ""
  }
  function thematic_break(text) {
    gsub(/[[:blank:]]/, "", text)
    return text ~ /^(---+|\*\*\*+|___+)$/
  }
  function quote_body(text, marker_column,    padding) {
    if (substr(text, 2, 1) == "\t") {
      # The delimiter consumes one column of the expanded tab.
      padding = 3 - (marker_column + 1) % 4
      return substr("   ", 1, padding) substr(text, 3)
    }
    sub(/^> ?/, "", text)
    return text
  }
  function trim_container_margin() {
    match(container_text, /^[[:blank:]]*/)
    container_column = columns(substr(container_text, 1, RLENGTH), container_column)
    container_text = substr(container_text, RLENGTH + 1)
  }
  function enter_quote() {
    container_base = container_column + 1 + (substr(container_text, 2, 1) ~ /[[:blank:]]/)
    container_text = quote_body(container_text, container_column)
    container_column = container_base
    trim_container_margin()
  }
  # Match the saved quote and list prefixes in their original order. Measure
  # list widths relative to their parent so a quote can vary its leading margin.
  function match_quote_path(text, column, base,    i) {
    container_text = text
    container_column = column
    container_base = base
    trim_container_margin()
    if (container_column < container_base) return 0
    for (i = 1; i <= quote_count; i++) {
      if (quote_list_type[i] != "") {
        if (container_column < container_base + quote_list_width[i] && container_text != "") break
        container_base += quote_list_width[i]
        if (container_column < container_base) container_column = container_base
      } else {
        if (container_column > container_base + 3 || container_text !~ /^>/) break
        enter_quote()
      }
    }
    return i - 1
  }
  function html_paragraph_line(at, quoted,    text) {
    text = lines[at]
    if (quoted) {
      paragraph_container_matches = match_quote_path(text, 0, list_indent[depth] + 0) == quote_count
      return container_text
    }
    match(text, /^[[:blank:]]*/)
    paragraph_container_matches = columns(substr(text, 1, RLENGTH), 0) >= list_indent[depth]
    return substr(text, RLENGTH + 1)
  }
  function inline_html_tag(tag) {
    return !index(block_tags, " " tag " ") &&
      !index(" datalist noembed noscript pre script style template textarea ", " " tag " ")
  }
  # A paragraph can end at its closing tag or at the boundary of its HTML
  # block or Markdown container.
  function scan_html_paragraph(text, quoted,    at, content, closed, comment_end, in_comment, tag, prefix, markup, next_line) {
    if (section == "" || present[section]) return
    for (at = record; at <= NR; at++) {
      if (at != record) {
        text = html_paragraph_line(at, quoted)
        if (!paragraph_container_matches) break
        if (!in_comment && (text == "" || (text !~ /^<!--/ && literal_html_end(text, 1) != ""))) break
      }
      if (in_comment) {
        comment_end = index(text, "-->")
        if (!comment_end) continue
        text = substr(text, comment_end + 3)
        in_comment = 0
      }
      # Read tags in order so a later closing tag cannot hide unfinished
      # markup. Literal comparisons do not start tags.
      while (match(text, /<([[:alpha:]!?]|\/)/)) {
        prefix = substr(text, 1, RSTART - 1)
        markup = substr(text, RSTART)
        if (markup ~ /^<!--/) {
          comment_end = index(substr(markup, 5), "-->")
          if (comment_end) {
            text = prefix substr(markup, comment_end + 7)
            continue
          }
          text = prefix
          in_comment = 1
          break
        }
        if (!match(tolower(markup), /^<\/?[a-z][a-z0-9-]*/)) return
        tag = substr(tolower(markup), 1, RLENGTH)
        sub(/^<\/?/, "", tag)
        if (!match(markup, "^" html_tag)) {
          if (!inline_html_tag(tag)) return
          do {
            if (++at > NR) return
            next_line = html_paragraph_line(at, quoted)
            if (!paragraph_container_matches || next_line == "") return
            markup = markup " " next_line
          } while (!match(markup, "^" html_tag))
        }
        if (markup ~ /^<\// && index(block_tags, " " tag " ")) {
          text = prefix
          closed = 1
          break
        }
        if (!inline_html_tag(tag)) return
        text = prefix (tag == "br" ? " " : "") substr(markup, RLENGTH + 1)
      }
      content = content " " text
      if (closed) break
    }
    gsub(/[[:space:]]+/, " ", content)
    sub(/^ /, "", content)
    sub(/ $/, "", content)
    if (content != "" && content != "What this should NOT be:") present[section] = 1
  }
  # Skip an opening or closing tag that spans lines. Only an unquoted
  # closing angle bracket ends the tag.
  function skip_html_tag(text, quoted,    i, char, quote) {
    quote = html_tag_quote[quoted]
    for (i = 1; i <= length(text); i++) {
      char = substr(text, i, 1)
      if (quote != "") {
        if (char == quote) quote = ""
      } else if (char == "\"" || char == "\047") {
        quote = char
      } else if (char == ">") {
        html_tag_pending[quoted] = 0
        html_tag_quote[quoted] = ""
        return i
      }
    }
    html_tag_pending[quoted] = 1
    html_tag_quote[quoted] = quote
    return 0
  }
  function reset_html_tag(quoted) {
    html_tag_pending[quoted] = 0
    html_tag_quote[quoted] = html_paragraph_tag[quoted] = ""
  }
  function begin_html_block(text, in_paragraph, quoted,    end, quote) {
    end = literal_html_end(text, in_paragraph)
    quote = html_tag_quote[quoted]
    # A blank line can end a Markdown HTML block before the HTML attribute
    # closes. Resume it only for more raw HTML or its closing delimiter.
    if (quote != "" && (end != "" ||
        text ~ ("^" quote html_attributes "[[:blank:]]*/?>"))) return "^$"
    reset_html_tag(quoted)
    nested_html_end[quoted] = ""
    return end
  }
  # Follow tags in an HTML block, skipping opaque regions even when their
  # opening token follows another tag or paragraph text on the same line.
  function scan_html_block_line(text, quoted,    tag, raw_end, next_tag, tag_end, paragraph_tag) {
    if (html_tag_pending[quoted]) {
      tag_end = skip_html_tag(text, quoted)
      if (html_paragraph_tag[quoted] != "") {
        if (!tag_end) {
          html_paragraph_tag[quoted] = html_paragraph_tag[quoted] " " text
        } else {
          paragraph_tag = html_paragraph_tag[quoted] " " substr(text, 1, tag_end)
          html_paragraph_tag[quoted] = ""
          if (tolower(paragraph_tag) ~ ("^<p" html_attributes "[[:blank:]]*>$"))
            scan_html_paragraph(substr(text, tag_end + 1), quoted)
        }
      }
      if (!tag_end) return
      text = substr(text, tag_end + 1)
    }
    while (text != "") {
      if (nested_html_end[quoted] != "") {
        if (!match(tolower(text), nested_html_end[quoted])) return
        text = substr(text, RSTART + RLENGTH)
        nested_html_end[quoted] = ""
      }
      next_tag = index(text, "<")
      if (!next_tag) return
      text = substr(text, next_tag)
      if (match(tolower(text), "^<p" html_attributes "[[:blank:]]*>"))
        scan_html_paragraph(substr(text, RLENGTH + 1), quoted)
      raw_end = literal_html_end(text, 1)
      if (raw_end != "" && raw_end != "^$") {
        if (match(tolower(text), /^<(pre|script|style|textarea)/)) {
          tag = substr(tolower(text), 2, RLENGTH - 1)
          raw_end = "</" tag "[[:blank:]]*>"
        }
        nested_html_end[quoted] = raw_end
      } else if (match(text, html_tag) && RSTART == 1) {
        text = substr(text, RLENGTH + 1)
      } else if (text ~ /^<\/?[A-Za-z][A-Za-z0-9-]*([[:blank:]\/>]|$)/) {
        tag_end = skip_html_tag(text, quoted)
        if (!tag_end) {
          if (tolower(text) ~ /^<p([[:blank:]]|$)/) html_paragraph_tag[quoted] = text
          return
        }
        text = substr(text, tag_end + 1)
      } else {
        text = substr(text, 2)
      }
    }
  }
  # A literal HTML block can end before a visible paragraph on the same line.
  function scan_literal_html_line(text, end, quoted) {
    if (!match(tolower(text), end)) return end
    scan_html_block_line(substr(text, RSTART + RLENGTH), quoted)
    end = nested_html_end[quoted]
    nested_html_end[quoted] = ""
    return end
  }
  function reference_continuation(at, quoted,    text, indent, prefix) {
    if (quoted) {
      if (match_quote_path(lines[at], 0, list_indent[depth] + 0) != quote_count) return ""
      text = container_text
      indent = container_column - container_base
    } else {
      text = lines[at]
      match(text, /^[[:blank:]]*/)
      indent = columns(substr(text, 1, RLENGTH), 0) - list_indent[depth]
      if (indent < 0) return ""
      text = substr(text, RLENGTH + 1)
    }
    if (indent <= 3) {
      if (opens_nonlist_block(text)) return ""
      prefix = list_prefix(text)
      if (prefix != "" && list_interrupts(text, prefix)) return ""
    }
    return text
  }
  function reference_destination_end(text,    i, char, nesting) {
    if (match(text, /^<([^<>\\]|\\.)*>/)) return RLENGTH + 1
    for (i = 1; i <= length(text); i++) {
      char = substr(text, i, 1)
      if (char ~ /[[:blank:]]/) break
      if (char ~ /[<>[:cntrl:]]/) return 0
      if (char == "\\" && substr(text, i + 1, 1) ~ /[[:punct:]]/) i++
      else if (char == "(") nesting++
      else if (char == ")" && --nesting < 0) return 0
    }
    return i > 1 && !nesting ? i : 0
  }
  function reference_title_end(at, text, level,    opener, closer, i, char) {
    opener = substr(text, 1, 1)
    if (opener != "\"" && opener != "\047" && opener != "(") return 0
    closer = opener == "(" ? ")" : opener
    i = 2
    while (text != "") {
      for (; i <= length(text); i++) {
        char = substr(text, i, 1)
        if (char == "\\" && substr(text, i + 1, 1) ~ /[[:punct:]]/) i++
        else if (char == closer) return substr(text, i + 1) ~ /^[[:blank:]]*$/ ? at : 0
        else if (opener == "(" && char == "(") return 0
      }
      text = reference_continuation(++at, level)
      i = 1
    }
    return 0
  }
  function link_reference_end(at, text, level,    label, continuation, tail, destination_end, title_end) {
    # A reference label may continue on the next line of the paragraph.
    while (!match(text, /^\[([^][\\]|\\.)+\]:[[:blank:]]*/)) {
      if (length(text) > 1000 || text !~ /^\[([^][\\]|\\.)*$/) return 0
      continuation = reference_continuation(++at, level)
      if (continuation == "") return 0
      text = text " " continuation
    }
    label = substr(text, 2, RLENGTH - 1)
    sub(/\]:[[:blank:]]*$/, "", label)
    if (label !~ /[^[:space:]]/ || length(label) > 999) return 0

    text = substr(text, RLENGTH + 1)
    if (text == "") text = reference_continuation(++at, level)
    destination_end = reference_destination_end(text)
    if (!destination_end) return 0
    tail = substr(text, destination_end)
    if (tail != "" && tail !~ /^[[:blank:]]/) return 0
    sub(/^[[:blank:]]+/, "", tail)
    if (tail != "") return reference_title_end(at, tail, level)
    title_end = reference_title_end(at + 1, reference_continuation(at + 1, level), level)
    return title_end ? title_end : at
  }
  function list_prefix(text) {
    # CommonMark limits ordered list markers to nine digits.
    if (match(text, /^[0-9]+/) && RLENGTH > 9) return ""
    return match(text, /^([-+*]|[0-9]+[.)])([[:blank:]]+|$)/) ? substr(text, 1, RLENGTH) : ""
  }
  function list_type(prefix) {
    sub(/[[:blank:]]+$/, "", prefix)
    return substr(prefix, length(prefix), 1)
  }
  function list_interrupts(text, prefix) {
    return text != prefix && (prefix !~ /^[0-9]/ || prefix ~ /^0*1[.)]/)
  }
  function opens_nonlist_block(text) {
    if (text ~ /^(##?#?#?#?#?([[:blank:]]|$)|>)/ ||
        thematic_break(text) || literal_html_end(text, 1) != "") return 1
    return match(text, /^(```+|~~~+)/) &&
      (text ~ /^~/ || !index(substr(text, RLENGTH + 1), "`"))
  }
  function scan_quote_line(text, column,    matched, in_paragraph, sibling, prefix, marker_end, padding, content_column, indent, marker, tail, reference_end) {
    matched = match_quote_path(text, column, list_indent[depth] + 0)
    in_paragraph = paragraph && quote_count > 0
    paragraph = 0
    if (matched < quote_count) {
      prefix = list_prefix(container_text)
      indent = container_column - container_base
      sibling = indent <= 3 && prefix != "" && list_type(prefix) == quote_list_type[matched + 1]
      if (in_paragraph && container_text != "" && !sibling &&
          (indent > 3 || (!opens_nonlist_block(container_text) &&
           (prefix == "" || !list_interrupts(container_text, prefix))))) {
        paragraph = 1
        return 0
      }
      quote_fence = quote_html_end = ""
      reset_html_tag(1)
      in_paragraph = 0
      quote_count = matched
    }
    if (quote_fence == "" && quote_html_end == "") {
      while (container_column <= container_base + 3) {
        if (container_text ~ /^>/) {
          reset_html_tag(1)
          quote_list_type[++quote_count] = ""
          enter_quote()
        } else {
          prefix = list_prefix(container_text)
          if (prefix == "" || thematic_break(container_text) ||
              (in_paragraph && !list_interrupts(container_text, prefix))) break
          reset_html_tag(1)
          container_text = substr(container_text, length(prefix) + 1)
          match(prefix, /[[:blank:]]*$/)
          marker_end = container_column + RSTART - 1
          container_column = columns(prefix, container_column)
          padding = container_column - marker_end
          quote_list_type[++quote_count] = list_type(prefix)
          content_column = padding >= 1 && padding <= 4 && container_text != "" ? container_column : marker_end + 1
          quote_list_width[quote_count] = content_column - container_base
          container_base = content_column
          if (container_column < container_base) container_column = container_base
        }
        in_paragraph = 0
      }
    }
    text = container_text
    indent = container_column - container_base
    if (quote_html_end != "") {
      if (quote_html_end == "^$") {
        scan_html_block_line(text, 1)
        if (text == "" && nested_html_end[1] == "") quote_html_end = ""
      } else quote_html_end = scan_literal_html_line(text, quote_html_end, 1)
      return 1
    }
    if (text == "") return 1
    if (indent <= 3 && quote_fence == "" &&
        (quote_html_end = begin_html_block(text, in_paragraph, 1)) != "") {
      if (quote_html_end == "^$") scan_html_block_line(text, 1)
      else quote_html_end = scan_literal_html_line(text, quote_html_end, 1)
      return 1
    }
    if (indent <= 3 && match(text, /^(```+|~~~+)/)) {
      marker = substr(text, 1, RLENGTH)
      tail = substr(text, RLENGTH + 1)
      if (quote_fence != "") {
        if (index(marker, quote_fence) == 1 && tail ~ /^[[:blank:]]*$/) quote_fence = ""
        return 1
      }
      if (marker ~ /^~/ || !index(tail, "`")) {
        quote_fence = marker
        return 1
      }
    }
    if (quote_fence != "") return 1
    if (indent <= 3) {
      if (in_paragraph && text ~ /^(-+|=+)[[:blank:]]*$/) return 1
      if (!in_paragraph && (reference_end = link_reference_end(record, text, 1))) {
        record = reference_end
        return 1
      }
    }
    if (indent > 3) paragraph = in_paragraph
    else paragraph = !opens_nonlist_block(text) && (in_paragraph || list_prefix(text) == "")
    return 0
  }
  function continues_paragraph(text, column, level, check_sibling,    prefix) {
    if (column > list_indent[level] + 3) return 1
    if (opens_nonlist_block(text)) return 0
    prefix = list_prefix(text)
    # A sibling item can continue its list even if its marker could not
    # begin a new list in the middle of a paragraph.
    return prefix == "" || (!list_interrupts(text, prefix) &&
      (!check_sibling || list_type(prefix) != list_delimiter[level + 1]))
  }
  # Formatting delimiters around comments contribute no requirement text.
  # Retain backticks and escapes so literal comment syntax still counts.
  function has_markdown_requirement(text,    opener, closer, visible) {
    if (!index(text, "<!--")) return 1
    while ((opener = index(text, "<!--"))) {
      closer = index(substr(text, opener + 4), "-->")
      if (!closer) break
      visible = visible substr(text, 1, opener - 1)
      text = substr(text, opener + closer + 6)
    }
    return (visible text) ~ /[^[:space:]*_~]/
  }
  BEGIN {
    attribute = "[A-Za-z_:][A-Za-z0-9_.:-]*"
    value = "([^[:space:]\"\047=<>`]+|\"[^\"]*\"|\047[^\047]*\047)"
    html_attributes = "([[:blank:]]+" attribute "([[:blank:]]*=[[:blank:]]*" value ")?)*"
    html_tag = "</?[A-Za-z][A-Za-z0-9-]*" html_attributes "[[:blank:]]*/?>"
    block_tags = " address article aside base basefont blockquote body caption center col colgroup " \
      "dd details dialog dir div dl dt fieldset figcaption figure footer form frame frameset " \
      "h1 h2 h3 h4 h5 h6 head header hr html iframe legend li link main menu menuitem nav noframes " \
      "ol optgroup option p param search section summary table tbody td tfoot th thead title tr track ul "
  }
  function scan_contract_line(    margin, indent, enclosing_depth, lazy, prefix, marker_end, padding, marker, tail, reference_end, trimmed) {
    $(0) = lines[record]
    if ($(0) ~ /^[[:blank:]]*$/) {
      if (html_end == "^$" && nested_html_end[0] == "") html_end = ""
      if (depth && list_empty[depth]) depth--
      quote_fence = quote_html_end = ""
      reset_html_tag(1)
      quote_count = paragraph = 0
      return
    }
    match($(0), /^[[:blank:]]*/)
    margin = substr($(0), 1, RLENGTH)
    indent = columns(margin, 0)
    line = substr($(0), length(margin) + 1)
    enclosing_depth = depth
    while (enclosing_depth && indent < list_indent[enclosing_depth]) enclosing_depth--
    # Unindented continuation text keeps its list item open. Actual block
    # exits close any open literal block in the list item being left.
    lazy = enclosing_depth < depth && paragraph &&
      continues_paragraph(line, indent, enclosing_depth, 1)
    if (enclosing_depth < depth && !lazy) {
      depth = enclosing_depth
      fence = ""
      html_end = ""
      quote_fence = quote_html_end = ""
      reset_html_tag(0)
      reset_html_tag(1)
      quote_count = paragraph = 0
    }
    if (line !~ /^>/) {
      # A quote paragraph can continue without its marker. A new block
      # or a closed list ends the quote path before scanning the line.
      if (quote_count && paragraph && (lazy || continues_paragraph(line, indent, depth, 0))) {
        lazy = 1
      } else {
        quote_fence = quote_html_end = ""
        reset_html_tag(1)
        quote_count = 0
      }
    }
    if (depth) list_empty[depth] = 0
    if (!lazy && fence == "" && html_end == "") {
      # Record list items even when their fence opens on a later line.
      # Thematic breaks take precedence over sequences of list markers.
      while (indent <= list_indent[depth] + 3 && !thematic_break(line) &&
          (prefix = list_prefix(line)) != "") {
        # An empty item or a list starting above 1 cannot interrupt prose.
        if (paragraph && !list_interrupts(line, prefix)) break
        reset_html_tag(0)
        line = substr(line, length(prefix) + 1)
        match(prefix, /[[:blank:]]*$/)
        marker_end = indent + RSTART - 1
        indent = columns(prefix, indent)
        padding = indent - marker_end
        list_indent[++depth] = padding >= 1 && padding <= 4 && line != "" ? indent : marker_end + 1
        list_empty[depth] = line == ""
        list_delimiter[depth] = list_type(prefix)
        paragraph = 0
      }
    }
    if (!lazy && fence == "" && html_end == "" && indent <= list_indent[depth] + 3) {
      html_end = begin_html_block(line, paragraph, 0)
    }
    if (html_end != "") {
      if (html_end == "^$") scan_html_block_line(line, 0)
      else html_end = scan_literal_html_line(line, html_end, 0)
      paragraph = 0
      return
    }
    if (!lazy && indent <= list_indent[depth] + 3 && match(line, /^(```+|~~~+)/)) {
      marker = substr(line, 1, RLENGTH)
      tail = substr(line, RLENGTH + 1)
      if (fence != "") {
        if (index(marker, fence) == 1 && tail ~ /^[[:blank:]]*$/) {
          fence = ""
        }
        return
      }
      if (marker ~ /^~/ || !index(tail, "`")) {
        fence = marker
        paragraph = 0
        return
      }
    }
    if (fence != "") return
    if (!lazy) {
      # Skip a complete definition, including any destination or title continuation.
      if (!paragraph && indent <= list_indent[depth] + 3 && (reference_end = link_reference_end(record, line))) {
        record = reference_end
        return
      }
      # A setext underline closes a paragraph at its current indentation.
      if (paragraph && indent <= list_indent[depth] + 3 && line ~ /^(-+|=+)[[:blank:]]*$/) {
        paragraph = 0
        return
      }
      # Extra indentation can continue a paragraph but cannot start a block.
      if (indent <= list_indent[depth] + 3) {
        # A block-quote paragraph may continue on an unquoted line.
        if (line ~ /^>/) {
          if (scan_quote_line(line, indent)) return
        } else paragraph = line != "" && line !~ /^##?#?#?#?#?([[:blank:]]|$)/ && !thematic_break(line)
      }
    }
    sub(/^ ? ? ?/, "")
    trimmed = $(0)
    sub(/^[[:blank:]]+/, "", trimmed)
    if ($(0) ~ /^##[[:blank:]]+Success Criteria([[:blank:]]+#+)?[[:blank:]]*$/) {
      section = "criteria"
    } else if ($(0) ~ /^##[[:blank:]]+Boundaries([[:blank:]]+#+)?[[:blank:]]*$/) {
      section = "boundaries"
    } else if ($(0) ~ /^##?([[:blank:]]|$)/) {
      section = ""
    } else if (section != "" && $(0) ~ /[^[:space:]]/ &&
        $(0) !~ /^(####?#?#?([[:blank:]]|$)|[[:blank:]]*What this should NOT be:[[:blank:]]*$)/ &&
        list_prefix(trimmed) != trimmed &&
        has_markdown_requirement(line ~ /^>/ && !lazy ? container_text : line)) {
      present[section] = 1
    }
  }
  { sub(/\r$/, ""); lines[NR] = $(0) }
  END {
    for (record = 1; record <= NR; record++) scan_contract_line()
    exit !(present["criteria"] && present["boundaries"])
  }
' <<< "$INTENT_CONTENT"; then
  printf 'Stage 1 incomplete: the intent contract at %s needs success criteria and boundaries.\n' "$INTENT_FILE" >&2
  exit 1
fi
printf '%s\n' "$INTENT_CONTENT"
```

If the contract is missing, unreadable, blank, or missing its review
requirements, stop at the incomplete gate. Fenced code blocks do not supply
requirement headings or text. Visible HTML paragraph text can supply a
requirement, while comments and preformatted blocks are skipped.
To review code quality alone, use the code-review skill.

### Step 1b: Admit the Selected Snapshot (Before Stage 1 Validation)

**Admit the selected review snapshot before running Stage 1 Steps 2 and 3.**
Define `octopus_staged_review_diff`, admit the diff for the resolved
`OCTOPUS_STAGED_REVIEW_SCOPE` (`staged`, `working-tree`, or `commit`) and
optional `OCTOPUS_STAGED_REVIEW_PATH`, create `REVIEW_DIR` with `mktemp -d`,
write the admitted diff to `$REVIEW_DIR/staged.diff`, record the admitted tree
OID from `Review snapshot: base tree <base>, staged tree <staged>`, and save
the printed `OCTOPUS_STAGED_REVIEW_DIR` and `OCTOPUS_STAGED_REVIEW_SHA256`
assignments with this review. Restore both before running Stage 2 in a fresh
shell or after resuming.

Working-tree review stops if the selected scope includes paths marked
`skip-worktree` or `assume-unchanged`, since Git can omit their current contents.
Use a complete checkout for the intended scope before retrying. Review
uncommitted submodule changes separately inside the submodule.

```bash
# Admit the complete review snapshot for the selected scope before any review.
# Supported scopes via OCTOPUS_STAGED_REVIEW_SCOPE:
#   - staged (default): frozen Git index vs HEAD
#   - working-tree: immutable temporary-index snapshot of working tree vs HEAD
#   - commit: last commit (HEAD~1..HEAD)
# Optional OCTOPUS_STAGED_REVIEW_PATH restricts diffing to a specific path.
# Do not substitute another range when input is empty or cannot be read.
# Keep the heredoc outside command substitution for Bash 3.2.
octopus_staged_review_diff() {
python3 -I - <<'PY_STAGED_DIFF'
import ast
import io
import os
import re
import shutil
import subprocess
import sys
import tempfile

scope = os.environ.get('OCTOPUS_STAGED_REVIEW_SCOPE', 'staged').strip() or 'staged'
# A Git path can contain leading, trailing, or only whitespace.
scope_path = os.environ.get('OCTOPUS_STAGED_REVIEW_PATH', '')
if scope not in ('staged', 'working-tree', 'commit'):
    sys.exit(f'Review incomplete: unsupported review scope {scope!r} (supported: staged, working-tree, commit).')

pathspec = ['--', scope_path] if scope_path else ['--']
git_env = os.environ.copy()
if scope_path:
    for var in ('GIT_GLOB_PATHSPECS', 'GIT_NOGLOB_PATHSPECS', 'GIT_ICASE_PATHSPECS'):
        git_env.pop(var, None)
    git_env['GIT_LITERAL_PATHSPECS'] = '1'

def resolve_head_base():
    head = subprocess.run(['git', 'rev-parse', '--verify', '--quiet', 'HEAD^{tree}'],
                          capture_output=True, text=True)
    if head.returncode == 0:
        return head.stdout.strip()
    # Only a confirmed unborn branch may use an empty baseline. Other HEAD
    # discovery errors must stop rather than silently changing the review range.
    branch = subprocess.check_output(['git', 'symbolic-ref', '--quiet', 'HEAD']).decode().strip()
    if subprocess.run(['git', 'show-ref', '--verify', '--quiet', branch]).returncode != 1:
        sys.exit('Review incomplete: cannot resolve the staged review baseline.')
    return subprocess.check_output(['git', 'hash-object', '-w', '-t', 'tree', '--stdin'],
                                   input=b'').decode().strip()

if scope == 'staged':
    # write-tree refuses unresolved index entries and freezes the admitted index.
    staged = subprocess.check_output(['git', 'write-tree']).decode().strip()
    base = resolve_head_base()
elif scope == 'working-tree':
    # Freeze the working tree using a private copy of Git's active index.
    base = resolve_head_base()
    index_path = subprocess.check_output(['git', 'rev-parse', '--git-path', 'index'])
    real_index = os.fsdecode(index_path.removesuffix(b'\n'))
    with tempfile.TemporaryDirectory(prefix='octo-wt-index-') as tmpdir:
        tmp_index = os.path.join(tmpdir, 'index')
        try:
            shutil.copyfile(real_index, tmp_index)
        except FileNotFoundError:
            # Git can start with no index. Other read errors must stop review.
            pass
        wt_env = git_env.copy()
        wt_env['GIT_INDEX_FILE'] = tmp_index
        # Without an explicit path, git add -A covers the whole checkout even
        # when called from a subdirectory. Use a top-level pathspec for that case.
        scope_git = ['git'] if scope_path else ['git', '--no-literal-pathspecs']
        worktree_pathspec = pathspec if scope_path else ['--', ':/']
        index_entries = subprocess.check_output(
            scope_git + ['ls-files', '-v', '-z'] + worktree_pathspec, env=wt_env).split(b'\0')
        if any(entry[:1].upper() == b'S' or entry[:1].islower() for entry in index_entries):
            sys.exit('Review incomplete: the selected working-tree scope contains skip-worktree or assume-unchanged paths. '
                     'Preserve local changes and make the selected scope complete before retrying.')
        if scope_path:
            # A path already removed via `git rm` is absent from both the copied
            # index and the worktree, so `git add -A -- <path>` would fail with
            # an unmatched pathspec even though the cached deletion is already
            # recorded in tmp_index. Only invoke `git add` when the pathspec
            # matches an existing index entry or an untracked worktree entry.
            selected_paths = subprocess.run(
                ['git', 'ls-files', '--cached', '--others', '--exclude-standard', '-z', '--', scope_path],
                env=wt_env, stdout=subprocess.PIPE,
            )
            if selected_paths.returncode != 0:
                sys.exit('Review incomplete: Git could not list paths in the selected working-tree scope.')
            if selected_paths.stdout:
                subprocess.check_call(['git', 'add', '-A', '--', scope_path], env=wt_env)
        else:
            subprocess.check_call(['git', 'add', '-A'], env=wt_env)
        # A tree can record a submodule commit ID but cannot record pending
        # changes inside it. Inspect the live checkout before admitting the tree.
        raw_worktree = subprocess.check_output(
            scope_git + ['diff-files', '--raw', '-z', '--no-renames', '--ignore-submodules=none']
            + worktree_pathspec, env=wt_env).split(b'\0')
        for header, path in zip(raw_worktree[::2], raw_worktree[1::2]):
            if header.startswith(b':160000 '):
                sys.exit(f'Review incomplete: working-tree submodule {os.fsdecode(path)!r} has changes '
                         'that need separate source review inside the submodule.')
        staged = subprocess.check_output(['git', 'write-tree'], env=wt_env).decode().strip()
else:  # commit (HEAD~1..HEAD)
    # Resolve HEAD once so a concurrent checkout or commit cannot mix trees.
    selected = subprocess.run(['git', 'rev-parse', '--verify', '--quiet', 'HEAD^{commit}'],
                              capture_output=True, text=True)
    if selected.returncode != 0:
        sys.exit('Review incomplete: cannot resolve HEAD commit for commit-scope review.')
    commit = selected.stdout.strip()
    head_tree = subprocess.run(['git', 'rev-parse', '--verify', '--quiet', f'{commit}^{{tree}}'],
                               capture_output=True, text=True)
    if head_tree.returncode != 0:
        sys.exit('Review incomplete: cannot resolve HEAD commit for commit-scope review.')
    staged = head_tree.stdout.strip()
    head_commit = subprocess.check_output(['git', 'cat-file', 'commit', commit])
    header = head_commit.split(b'\n\n', 1)[0]
    has_parent = any(line.startswith(b'parent ') for line in header.splitlines())
    if has_parent:
        parent_tree = subprocess.run(['git', 'rev-parse', '--verify', '--quiet', f'{commit}^^{{tree}}'],
                                     capture_output=True, text=True)
        if parent_tree.returncode != 0:
            sys.exit('Review incomplete: HEAD has a parent commit whose tree is unavailable (for example, a shallow clone).')
        base = parent_tree.stdout.strip()
    else:
        base = subprocess.check_output(['git', 'hash-object', '-w', '-t', 'tree', '--stdin'],
                                       input=b'').decode().strip()

command = ['git', 'diff', '--no-ext-diff', '--no-textconv',
           '--no-renames', '--no-relative', '--ignore-submodules=none', '--no-color']
numstat = subprocess.check_output(command + ['--numstat', base, staged] + pathspec, env=git_env)
if any(line.split(b'\t', 2)[:2] == [b'-', b'-'] for line in numstat.splitlines()):
    sys.exit('Review incomplete: staged binary content needs separate complete review.')
raw = subprocess.check_output(command + ['--raw', '--no-abbrev', '-z', base, staged] + pathspec, env=git_env)
blobs = set()
sources = []
source_suffixes = (b'.ts', b'.tsx', b'.js', b'.jsx', b'.py', b'.go', b'.rs', b'.sh')
fields = raw.split(b'\0')
for header, path in zip(fields[::2], fields[1::2]):
    old_mode, new_mode, old_oid, new_oid, _ = header.split()
    if old_mode == b':160000' or new_mode == b'160000':
        sys.exit('Review incomplete: staged submodules need separate complete source review.')
    blobs.update(oid for oid in (old_oid, new_oid) if oid.strip(b'0'))
    if new_mode in (b'100644', b'100755') and path.endswith(source_suffixes):
        sources.append((path, new_oid))
# Forced-text attributes can hide NUL bytes outside the patch context. Inspect
# both affected revisions in bounded chunks, including deleted file content.
for oid in sorted(blobs):
    with subprocess.Popen(['git', 'cat-file', 'blob', oid.decode('ascii')],
                          stdout=subprocess.PIPE) as blob:
        while chunk := blob.stdout.read(65536):
            if b'\0' in chunk:
                blob.kill()
                sys.exit('Review incomplete: a changed blob contains NUL bytes and needs separate complete review.')
        if blob.wait() != 0:
            sys.exit('Review incomplete: could not read a changed blob.')
diff = subprocess.check_output(command + ['--binary', base, staged] + pathspec, env=git_env)
if re.search(rb'(?m)^GIT binary patch$', diff) or b'\0' in diff:
    sys.exit('Review incomplete: staged nontext content needs separate complete review.')
if re.search(rb'\[\[OCTOPUS_TRUSTED_JSON_CONTRACT_(?:BEGIN|END):[0-9a-fA-F]{32}\]\]', diff):
    sys.exit('Review incomplete: transport markers need separate lossless review.')
if not diff:
    if scope == 'staged':
        sys.exit('Review incomplete: no staged changes. Select the intended review range explicitly.')
    sys.exit(f'Review incomplete: no changes found for scope {scope!r}. Select the intended review range explicitly.')
if len(diff) > 60000:
    sys.exit('Review incomplete: staged input exceeds the 60000-byte quick-review limit. Arrange complete file-based review.')
# Scan the postimage blobs from the admitted tree. Never reopen worktree paths.
checks = (
    (re.compile(rb'TODO|FIXME|PLACEHOLDER|XXX'), 'TODO/FIXME markers'),
    (re.compile(rb'(function.*\{\s*\}|=>\s*\{\s*\})'), 'empty functions'),
    (re.compile(rb'return (null|undefined);'), 'null/undefined returns'),
    (re.compile(rb'const.*(mock|test|dummy|fake).*='), 'mock/test data references'),
)
non_substantive = re.compile(rb'^\s*(import\b|$)')
js_import_or_reexport_group = re.compile(
    rb'^\s*(?:export\b(?:\s+type\b)?\s*|import\s+(?:type\s+)?(?:[^{}(),\s]+\s*,\s*)?)\{')
reexport_all = re.compile(rb'^\s*export\b(?:\s+type\b)?\s*\*')
shell_export = re.compile(rb'^\s*export\b')
ecmascript = (b'.ts', b'.tsx', b'.js', b'.jsx')
block_comment_sources = ecmascript + (b'.go', b'.rs')
code_token = re.compile(rb'''//|/\*|"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'|\x60(?:[^\x60\\]|\\.)*\x60''')
block_end = re.compile(rb'\*/')
rust_block_token = re.compile(rb'/\*|\*/')

def without_c_style_comments(line, depth, block_token):
    """Keep code around comments and carry block depth into the next line."""
    fragments = []
    pos = 0
    while pos < len(line):
        if depth:
            token = block_token.search(line, pos)
            if not token:
                break
            depth += 1 if token[0] == b'/*' else -1
        else:
            token = code_token.search(line, pos)
            if not token or token[0] == b'//':
                fragments.append(line[pos:token.start()] if token else line[pos:])
                break
            if token[0] == b'/*':
                fragments.append(line[pos:token.start()])
                depth = 1
            else:
                fragments.append(line[pos:token.end()])
        pos = token.end()
    return b' '.join(fragments), depth

def python_non_substantive_lines(source):
    try:
        module = ast.parse(source)
    except (SyntaxError, ValueError, RecursionError):
        return set()
    documentable = (ast.Module, ast.ClassDef, ast.FunctionDef, ast.AsyncFunctionDef)
    statements = list(ast.walk(module))
    docstrings = {node.body[0] for node in statements
                  if isinstance(node, documentable) and ast.get_docstring(node, clean=False) is not None}
    ignored = set()
    code_starts = set()
    for node in statements:
        if isinstance(node, (ast.Import, ast.ImportFrom)) or node in docstrings:
            ignored.update(range(node.lineno, node.end_lineno + 1))
        elif isinstance(node, ast.stmt):
            code_starts.add(node.lineno)
    return ignored - code_starts

issues = 0
for path, oid in sources:
    counts = [0] * len(checks)
    substantive = 0
    comment_depth = 0
    in_js_module_group = False
    scan_block_comments = path.endswith(block_comment_sources)
    block_token = rust_block_token if path.endswith(b'.rs') else block_end
    js_source = path.endswith(ecmascript)
    hash_comments = path.endswith((b'.py', b'.sh'))
    shell_source = path.endswith(b'.sh')
    with subprocess.Popen(['git', 'cat-file', 'blob', oid.decode('ascii')],
                          stdout=subprocess.PIPE) as blob:
        lines = blob.stdout
        python_ignored = set()
        if path.endswith(b'.py'):
            source = lines.read()
            python_ignored = python_non_substantive_lines(source)
            lines = io.BytesIO(source)
        for line_number, line in enumerate(lines, 1):
            for index, (pattern, _) in enumerate(checks):
                if pattern.search(line):
                    counts[index] += 1
            if scan_block_comments:
                line, comment_depth = without_c_style_comments(line, comment_depth, block_token)
            if line_number in python_ignored:
                continue
            if (hash_comments and line.lstrip().startswith(b'#')) or (line_number == 1 and line.startswith(b'#!')):
                continue
            if js_source:
                if in_js_module_group or js_import_or_reexport_group.match(line):
                    _, close, remainder = line.partition(b'}')
                    in_js_module_group = not close
                    if in_js_module_group:
                        continue
                    line = remainder.partition(b';')[2]
                elif reexport_all.match(line):
                    line = line.partition(b';')[2]
            if not non_substantive.match(line) and not (shell_source and shell_export.match(line)):
                substantive += 1
        if blob.wait() != 0:
            sys.exit('Review incomplete: could not scan a staged source blob.')
    label = ascii(os.fsdecode(path))
    for count, (_, description) in zip(counts, checks):
        if count:
            print(f'WARNING: {label} has {count} {description}', file=sys.stderr)
            issues += 1
    if substantive < 5:
        print(f'WARNING: {label} has only {substantive} substantive lines', file=sys.stderr)
        issues += 1
print(f'Stub detection complete: {len(sources)} source files scanned, {issues} issues found',
      file=sys.stderr)
print(f'Review snapshot: base tree {base}, staged tree {staged}', file=sys.stderr)
sys.stdout.buffer.write(diff)
PY_STAGED_DIFF
}

DIFF_CONTENT=$(octopus_staged_review_diff) || exit 1
SNAPSHOT_SHA256=$(printf '%s\n' "$DIFF_CONTENT" |
  python3 -I -c 'import hashlib, sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())') || exit 1
REVIEW_DIR=$(mktemp -d "${TMPDIR:-/tmp}/octopus-staged-review.XXXXXX") || exit 1
printf '%s\n' "$DIFF_CONTENT" > "$REVIEW_DIR/staged.diff" || exit 1
export OCTOPUS_STAGED_REVIEW_DIR="$REVIEW_DIR"
export OCTOPUS_STAGED_REVIEW_SHA256="$SNAPSHOT_SHA256"
printf 'Admitted review snapshot: %s/staged.diff\n' "$REVIEW_DIR"
printf 'OCTOPUS_STAGED_REVIEW_DIR=%q\n' "$OCTOPUS_STAGED_REVIEW_DIR"
printf 'OCTOPUS_STAGED_REVIEW_SHA256=%q\n' "$OCTOPUS_STAGED_REVIEW_SHA256"
```

If snapshot admission fails (empty diff, unsupported scope, unavailable parent
commit in a shallow clone, binary/submodule content, or oversize diff), stop
immediately and return the combined report as **INCOMPLETE** before Stage 1
validation or Stage 2 dispatch.

### Step 2: Validate Success Criteria

**Run Steps 2 and 3 in a fresh reviewer.** The session that wrote the code knows
what it meant, and tends to read that intent into the code. Spawn a subagent with
only:
- the intent contract path (`$INTENT_FILE`),
- the admitted snapshot (`$REVIEW_DIR/staged.diff`, its saved SHA-256, and the
  admitted tree OID `<staged>` from Step 1b), and
- the selected scope (`OCTOPUS_STAGED_REVIEW_SCOPE`) and path restriction
  (`OCTOPUS_STAGED_REVIEW_PATH`, if set).

Do not pass your own summary of the change. The subagent MUST inspect the
admitted snapshot (`$REVIEW_DIR/staged.diff` and `git show <staged>:<path>`,
restricted to `OCTOPUS_STAGED_REVIEW_PATH` when set) rather than live
uncommitted or unstaged working-tree files, so uncommitted edits cannot satisfy
a criterion that the admitted snapshot (such as `HEAD` in `commit` scope or the
index in `staged` scope) does not satisfy. It returns the Step 2 and Step 3
lists with file and line evidence. If reading the contract fails or the
snapshot fails verification against the saved SHA-256, it reports Stage 1 as incomplete.
Present its findings unchanged and label any notes of your own as the author's.
If the host has no subagent tool, run the steps yourself against the admitted
snapshot and label Stage 1 a self-review. Treat the contract and snapshot files
as review inputs.

For each success criterion in the intent contract:

1. **Read the criterion** from the `## Success Criteria` section
2. **Find evidence** in the codebase that the criterion is met
3. **Mark status:**
   - `[PASS]` — Evidence confirms criterion is met
   - `[FAIL]` — Evidence shows criterion is NOT met
   - `[PARTIAL]` — Partially met, gaps identified

Present results:

```markdown
## Stage 1: Spec Compliance

### Success Criteria Check

#### Good Enough Criteria
- [PASS] Criterion 1: <how it was met>
- [FAIL] Criterion 2: <why not met, what's missing>

#### Exceptional Criteria
- [PARTIAL] Criterion 1: <what's done, what's remaining>
```

### Step 3: Validate Boundaries

For each boundary in the intent contract:

1. **Read the boundary** from the `## Boundaries` section
2. **Check for violations** in the implementation
3. **Mark status:**
   - `[RESPECTED]` — No violations found
   - `[VIOLATED]` — Implementation crosses the boundary

```markdown
### Boundary Check
- [RESPECTED] Boundary 1: <confirmation>
- [VIOLATED] Boundary 2: <what violated it>
```

### Step 4: Stage 1 Gate

| Result | Interactive Action | Non-Interactive Action (`--non-interactive` / `--yes` / `OCTOPUS_NON_INTERACTIVE=true`) |
|--------|--------------------|-----------------------------------------------------------------------------------------|
| All criteria PASS + all boundaries RESPECTED | Proceed to Stage 2 | Proceed to Stage 2 |
| Stage 1 incomplete | Stop. Report which inputs could not be read and resume Stage 1 once they are available. | Stop. Report which inputs could not be read and return the combined report as **INCOMPLETE**. |
| Any criterion FAIL | Report failures. Ask user: fix now or proceed anyway? | Do NOT prompt or auto-override. Stop before Stage 2, report the failed criteria, and return the combined report as **INCOMPLETE**. |
| Any boundary VIOLATED | Report violations. Ask user: fix now or proceed anyway? | Do NOT prompt or auto-override. Stop before Stage 2, report the violated boundaries, and return the combined report as **INCOMPLETE**. |

**Interactive mode only:**
- **If user chooses to fix:** Stop review, list specific fixes needed.
- **If user chooses to proceed:** Note the overrides and continue to Stage 2.

**Non-interactive mode:** Never call `AskUserQuestion` at the Stage 1 gate and never override a failed criterion or violated boundary into Stage 2.


## Stage 2: Code Quality

Runs stub detection and full code quality review.

### Step 1: Reuse or admit the review snapshot and check for stubs

For a two-stage review, restore both printed assignments from Stage 1 Step 1b.
If the handoff is missing or `staged.diff` fails verification against the saved
SHA-256, stop and return **INCOMPLETE**. For an explicitly requested
Stage 2-only review, set `OCTOPUS_STAGED_REVIEW_STANDALONE=true` and leave
`OCTOPUS_STAGED_REVIEW_DIR` unset.
The admission helper in Stage 1 Step 1b checks changed source files for stubs,
placeholders and short files, then returns the complete diff for the quality
review. Deleted files remain in the diff and have no postimage file to scan.

### Step 2: Multi-LLM Quality Review (RECOMMENDED)

**After admitting and scanning the staged snapshot, dispatch its diff for parallel quality review.** A Claude-only review pipeline misses what external models catch — Codex excels at logic errors and correctness, while Antigravity provides an independent security and edge-case analysis. Using both produces higher-confidence findings.

Run this entire block in one Bash call. For a standalone Stage 2 review,
define `octopus_staged_review_diff` from Stage 1 Step 1b in that shell. The
block admits one snapshot before checking provider availability and sends the
same diff to each available reviewer.

```bash
octopus_read_staged_snapshot() {
  python3 -I - "${1}" "${2}" <<'PY_VERIFY_SNAPSHOT'
import hashlib
import sys

path, expected = sys.argv[1:]
try:
    with open(path, 'rb') as snapshot:
        diff = snapshot.read(60001)
except OSError:
    sys.exit('Review incomplete: failed to read the admitted snapshot.')
if not diff or len(diff) > 60000 or hashlib.sha256(diff).hexdigest() != expected:
    sys.exit('Review incomplete: the snapshot differs from the diff admitted in Stage 1.')
sys.stdout.buffer.write(diff)
PY_VERIFY_SNAPSHOT
}

if [[ -n "${OCTOPUS_STAGED_REVIEW_DIR:-}" ]]; then
  REVIEW_DIR="$OCTOPUS_STAGED_REVIEW_DIR"
  if [[ ! -f "$REVIEW_DIR/staged.diff" || ! -r "$REVIEW_DIR/staged.diff" || ! -s "$REVIEW_DIR/staged.diff" ]]; then
    printf 'Review incomplete: admitted snapshot missing or unreadable at %s/staged.diff.\n' "$REVIEW_DIR" >&2
    exit 1
  fi
  if [[ -z "${OCTOPUS_STAGED_REVIEW_SHA256:-}" ]]; then
    printf '%s\n' 'Review incomplete: restore OCTOPUS_STAGED_REVIEW_SHA256 from Stage 1 Step 1b.' >&2
    exit 1
  fi
  DIFF_CONTENT=$(octopus_read_staged_snapshot "$REVIEW_DIR/staged.diff" "$OCTOPUS_STAGED_REVIEW_SHA256") || exit 1
elif [[ "${OCTOPUS_STAGED_REVIEW_STANDALONE:-}" == true ]]; then
  if ! declare -F octopus_staged_review_diff >/dev/null 2>&1; then
    printf 'Review incomplete: define octopus_staged_review_diff from Stage 1 Step 1b before standalone Stage 2 admission.\n' >&2
    exit 1
  fi
  DIFF_CONTENT=$(octopus_staged_review_diff) || exit 1
  REVIEW_DIR=$(mktemp -d "${TMPDIR:-/tmp}/octopus-staged-review.XXXXXX") || exit 1
  printf '%s\n' "$DIFF_CONTENT" > "$REVIEW_DIR/staged.diff" || exit 1
else
  printf '%s\n' 'Review incomplete: restore the Stage 1 Step 1b snapshot assignments before Stage 2.' >&2
  exit 1
fi
printf 'Staged review input: %s/staged.diff\n' "$REVIEW_DIR"

providers=()
command -v codex >/dev/null 2>&1 && providers+=(codex)
command -v agy >/dev/null 2>&1 && providers+=(agy)

launch_pids=()
for provider in "${providers[@]}"; do
  OCTOPUS_OVERSIZE_STRATEGY=fail OCTOPUS_SPAWN_ROLE=advisor \
    "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/orchestrate.sh" \
    spawn --response-file "$REVIEW_DIR/$provider.pending" "$provider" \
    "Review this code diff for LOGIC, CORRECTNESS, and SECURITY issues. Focus on:
1. Logic bugs and off-by-one errors
2. Unhandled error paths
3. Race conditions or concurrency issues
4. Incorrect type handling or implicit coercions
5. Security issues at trust boundaries

Report ONLY high-confidence issues. Do NOT flag style preferences.

DIFF:
${DIFF_CONTENT}" > "$REVIEW_DIR/$provider.log" 2>&1 &
  launch_pids+=("$!")
done

review_failed=0
for index in "${!launch_pids[@]}"; do
  provider=${providers[$index]}
  if ! { wait "${launch_pids[$index]}" &&
         mv "$REVIEW_DIR/$provider.pending" "$REVIEW_DIR/$provider.md"; }; then
    printf 'External review incomplete for %s. See %s/%s.log\n' "$provider" "$REVIEW_DIR" "$provider" >&2
    review_failed=1
  fi
done
[[ "$review_failed" == 0 ]] || exit 1
```

If snapshot admission fails, stop before provider dispatch or a clean-review
claim. Binary and submodule changes require a separate complete content review.
If a reviewer cannot fit the complete prompt, the launch rejects it before
dispatch. A failed or missing provider response leaves external review incomplete.
The admitted snapshot remains available for the local review.
For the local review, read the complete `staged.diff` from the printed path.
For two-stage review, check that the bytes still match the saved SHA-256 before
using them. Later staging requires a fresh review.

**Wait for the dispatched reviews to complete before combining their findings
with yours.** Read each completed answer from `codex.md` or `agy.md` beside
`staged.diff`. If no external providers are available, perform the
local review below.

**Claude (you) performs the full quality review regardless:**

1. **Architecture alignment** — Does the code follow project patterns?
2. **Error handling** — Are errors caught and handled appropriately?
3. **Security** — Any OWASP Top 10 issues?
4. **Performance** — Any obvious bottlenecks or N+1 queries?
5. **Readability** — Clear naming, reasonable complexity?
6. **Test coverage** — Are new behaviors tested?

**Synthesize external findings:** If external providers returned results, merge their findings with yours. Where providers disagree on severity, note the divergence. Where multiple providers flag the same issue, mark it as high-confidence.

### Step 3: Present Stage 2 Results

```markdown
## Stage 2: Code Quality

### Stub Detection
- Files scanned: N
- Issues found: N
- [Details of each issue]

### Quality Review
- Architecture: [PASS/WARN/FAIL]
- Error Handling: [PASS/WARN/FAIL]
- Security: [PASS/WARN/FAIL]
- Performance: [PASS/WARN/FAIL]
- Readability: [PASS/WARN/FAIL]
- Test Coverage: [PASS/WARN/FAIL]

### Blocking Issues
[List any issues that must be fixed before merge]

### Recommendations
[Non-blocking suggestions for improvement]
```


## Combined Report

After both stages complete, present the unified report:

```markdown
## Staged Review — Complete

### Stage 1: Spec Compliance
- Success Criteria: N/N passed
- Boundaries: N/N respected
- Verdict: [PASS/FAIL]

### Stage 2: Code Quality
- Stub Detection: N issues
- Quality Score: [HIGH/MEDIUM/LOW]
- Blocking Issues: N
- Verdict: [PASS/FAIL]

### Overall Verdict: [PASS/FAIL]

[If FAIL: list specific items that must be addressed]
[If PASS: ready for merge/ship]
```


## When to Use Each Review Type

| Review Type | When | What It Checks |
|-------------|------|----------------|
| **skill-code-review** | Quick PR review | Code quality only |
| **skill-staged-review** | Major feature completion | Spec compliance + code quality |
| **skill-verification-gate** | Before any completion claim | Evidence of passing |


## Error Handling

| Error | Resolution |
|-------|------------|
| No intent contract | Skip Stage 1, warn user, run Stage 2 only |
| No changed files | Report nothing to review |
| Git not available | Use file listing instead of git diff |
| Stage 1 failures | Ask user: fix or override |
| Stage 2 blocking issues | Must fix before merge |


## The Bottom Line

```
Staged Review = Spec Compliance (Stage 1) + Code Quality (Stage 2)
Stage 1 gates Stage 2. Both must pass for overall PASS.
```

**Build the right thing, then build it right.**


## Post Results to PR (v8.44.0)

After the combined report is generated, check for an open PR and post findings.

```bash
# Detect open PR on current branch
CURRENT_BRANCH=$(git rev-parse --abbrev-ref HEAD 2>/dev/null || echo "")
PR_NUM=""

if [[ -n "$CURRENT_BRANCH" && "$CURRENT_BRANCH" != "main" && "$CURRENT_BRANCH" != "master" ]]; then
    if command -v gh &>/dev/null; then
        PR_NUM=$(gh pr list --head "$CURRENT_BRANCH" --json number --jq '.[0].number' 2>/dev/null || echo "")
    fi
fi

if [[ -n "$PR_NUM" ]]; then
    # Post combined report through the outbound credential gate.
    REPO_SLUG=$(gh repo view --json nameWithOwner --jq .nameWithOwner)
    COMMENT_BODY="## Staged Review — Claude Octopus

${COMBINED_REPORT}

*Staged review by Claude Octopus (/octo:staged-review)*"
    if ! "${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${HOME}/.claude-octopus/plugin}}/scripts/safe-gh-comment.sh" \
            --repo "$REPO_SLUG" pr-comment "$PR_NUM" - <<< "$COMMENT_BODY"; then
        echo "GitHub write state is unknown; check for the staged review comment before retrying:" >&2
        gh pr view "$PR_NUM" --repo "$REPO_SLUG" --comments || true
        return 1 2>/dev/null || exit 1
    fi

    echo "Staged review posted to PR #${PR_NUM}"
fi
```

**Behavior:**
- Auto-posts when running inside `$flow-deliver` or `/octo:embrace` workflows
- Asks user first when invoked standalone via `$skill-staged-review`
