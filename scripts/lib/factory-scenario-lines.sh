#!/usr/bin/env bash

# Factory evidence parsers share Markdown fence boundaries.
_factory_scenario_lines() {
    LC_ALL=C awk -v mode="$1" '
        function expand_tabs(line,    parts, count, part, expanded) {
            # Markdown tab stops are four columns wide, including list prefixes.
            if (!index(line, "\t")) return line
            count = split(line, parts, "\t")
            for (part = 1; part < count; part++) {
                # Each chunk starts at a tab stop.
                expanded = expanded parts[part] substr("    ", 1, 4 - length(parts[part]) % 4)
            }
            return expanded parts[count]
        }
        function fence_marker(line, closing,    indentation, marker, tail) {
            sub(/\r$/, "", line)
            if (!match(line, /^ ? ? ?(```+|~~~+)/)) return ""
            indentation = RLENGTH
            marker = substr(line, 1, indentation)
            tail = substr(line, indentation + 1)
            sub(/^ +/, "", marker)
            if (closing) return (tail ~ /^[[:blank:]]*$/ ? marker : "")
            return (marker ~ /^~/ || !index(tail, "`") ? marker : "")
        }
        function thematic_break(line) {
            return (line ~ /^ ? ? ?- *- *-[- ]*$/ ||
                    line ~ /^ ? ? ?[*] *[*] *[*][* ]*$/ ||
                    line ~ /^ ? ? ?_ *_ *_[ _]*$/)
        }
        function html_terminator(line, allow_standalone,    tag, lower) {
            if (!match(line, /^ ? ? ?</)) return ""
            sub(/^ */, "", line)
            lower = tolower(line)
            if (match(lower, /^<(script|pre|style|textarea)([ >]|$)/)) {
                tag = substr(lower, 2, RLENGTH - 1)
                sub(/[ >]$/, "", tag)
                return "</" tag ">"
            }
            if (line ~ /^<!--/) return "-->"
            if (line ~ /^<[?]/) return "?>"
            if (line ~ /^<!\[CDATA\[/) return "]]>"
            if (line ~ /^<![A-Za-z]/) return ">"
            if (lower ~ /^<\/?[a-z][a-z0-9]*([ >]|\/>|$)/) {
                tag = lower
                sub(/^<\/?/, "", tag)
                sub(/[ >\/].*$/, "", tag)
                if (index(html_block_tags, " " tag " ")) return "^$"
            }
            # A raw-text opening tag can only start a type 1 block.
            if (lower ~ /^<(script|pre|style|textarea)([^a-z0-9-]|$)/) return ""
            if (allow_standalone && (line ~ html_open_tag || line ~ /^<\/[a-zA-Z][a-zA-Z0-9-]* *> *$/))
                return "^$"
            return ""
        }
        function html_ended(line, terminator) {
            if (terminator == "^$") return line ~ /^ *$/
            if (terminator ~ /^<\//) return tolower(line) ~ /<\/(script|pre|style|textarea)>/
            return index(line, terminator) != 0
        }
        function reference_part(line,    label, tail) {
            if (!match(line, /^ ? ? ?\[([^][\\]|\\[[:punct:]])+\]:/)) return 0
            label = substr(line, 1, RLENGTH)
            sub(/^ *\[/, "", label)
            sub(/\]:$/, "", label)
            if (length(label) > 999 || label !~ /[^ ]/) return 0
            tail = substr(line, RLENGTH + 1)
            if (tail ~ /^ *$/) return 1
            if (tail ~ reference_destination_only) return 2
            return (tail ~ reference_tail ? 3 : 0)
        }
        function paragraph_text(line, continuing, same_container) {
            # Indented code cannot interrupt an open paragraph.
            if (line ~ /^    /) return continuing
            if (line !~ /^ ? ? ?[^ ]/ || thematic_break(line) ||
                line ~ /^ ? ? ?(##?#?#?#?#?( |$)|>)/ ||
                fence_marker(line, 0) != "") return 0
            # A Setext underline can only finish a paragraph in its own container.
            if (same_container && line ~ /^ ? ? ?(-+|=+) *$/) return 0
            return html_terminator(line) == "" && (continuing || reference_part(line) < 2)
        }
        function quoted_list_prefix(line, interrupting,    width, marker, padding) {
            if (thematic_break(line) || !match(line, /^ ? ? ?([-+*]|[0-9]+[.)])( |$)/)) return 0
            width = RLENGTH
            marker = substr(line, 1, width)
            sub(/^ +/, "", marker)
            sub(/ $/, "", marker)
            if (length(marker) > 10) return 0
            match(substr(line, width + 1), /^ */)
            padding = RLENGTH
            if (interrupting &&
                (length(line) == width + padding || marker ~ /^[0-9]/ && marker !~ /^0*1[.)]$/)) return 0
            # An empty marker uses one padding column, even with trailing spaces.
            if (length(line) == width + padding) return width + (line !~ / $/)
            return width + (padding < 4 ? padding : 0)
        }
        function quoted_paragraph(line, owner, same_item,    matched, padding, continuing, prefix) {
            if (!same_item || owner != quote_owner) quote_depth = 0
            quote_owner = owner
            if (!quote_depth) quote_fence = quote_html_end = ""

            # Quotes and list items can alternate. Match the previous path
            # in order so a dedent ends only the blocks in the removed suffix.
            for (matched = 0; matched < quote_depth; matched++) {
                padding = quote_path[matched + 1]
                if (!padding) {
                    if (!sub(/^ ? ? ?> ?/, "", line)) break
                } else {
                    if (line ~ /[^ ]/ && (length(line) < padding || substr(line, 1, padding) ~ /[^ ]/)) break
                    line = substr(line, padding + 1)
                }
            }
            continuing = quote_depth && in_quoted_paragraph
            if (matched < quote_depth) {
                # An ordered sibling ends the item even if its number would
                # not interrupt a paragraph at the enclosing level.
                if (continuing && paragraph_text(line, 1, 0) && !quoted_list_prefix(line, !padding))
                    return 1
                quote_depth = matched
                quote_fence = quote_html_end = ""
                continuing = 0
            }
            if (!quote_depth && !sub(/^ ? ? ?> ?/, "", line)) return 0
            if (!quote_depth) quote_path[++quote_depth] = 0

            if (quote_fence != "") {
                if (index(fence_marker(line, 1), quote_fence) == 1) quote_fence = ""
                return 0
            }
            if (quote_html_end != "") {
                if (html_ended(line, quote_html_end)) quote_html_end = ""
                return 0
            }
            while (1) {
                if (sub(/^ ? ? ?> ?/, "", line)) {
                    quote_path[++quote_depth] = 0
                } else if ((prefix = quoted_list_prefix(line, continuing)) != 0) {
                    quote_path[++quote_depth] = prefix
                    line = substr(line, prefix + 1)
                } else break
                continuing = 0
            }
            quote_fence = fence_marker(line, 0)
            quote_html_end = html_terminator(line, !continuing)
            if (quote_html_end != "") {
                if (html_ended(line, quote_html_end)) quote_html_end = ""
                return 0
            }
            return quote_fence == "" && paragraph_text(line, continuing, continuing)
        }
        function starts_list_sibling(line, indent,    marker, level) {
            if (!match(line, /^ *([-+*]|[0-9]+[.)])( |$)/)) return 0
            marker = substr(line, indent + 1, RLENGTH - indent)
            sub(/ $/, "", marker)
            if (length(marker) > 10) return 0
            for (level = list_depth; level > 0; level--) {
                # A sibling marker can use up to three columns of indentation
                # relative to the parent, before reaching the item content.
                if (indent >= list_starts[level] && indent <= list_starts[level] + 3 &&
                    indent < list_indents[level]) return 1
            }
            return 0
        }
        function open_list_items(line, indent, interrupting,    marker, width, padding) {
            # A thematic break takes precedence over a new list item.
            pending_empty_item = 0
            while (!thematic_break(line) && match(line, /^ ? ? ?([-+*]|[0-9]+[.)])( |$)/)) {
                width = RLENGTH
                marker = substr(line, 1, width)
                sub(/^ +/, "", marker)
                sub(/ $/, "", marker)
                if (length(marker) > 10) break
                if (substr(line, width, 1) != " ") width++
                line = substr(line, width + 1)
                match(line, /^ */)
                padding = RLENGTH
                if (interrupting &&
                    (length(line) == padding || marker ~ /^[0-9]/ && marker !~ /^0*1[.)]$/)) break
                interrupting = 0
                list_starts[list_depth + 1] = indent
                if (length(line) == padding) {
                    # A marker alone permits content only on the next line.
                    list_indents[++list_depth] = indent + width
                    pending_empty_item = 1
                    return indent + width
                }
                # Four more spaces are part of indented code, not list padding.
                if (padding < 4) {
                    width += padding
                    line = substr(line, padding + 1)
                }
                indent += width
                list_indents[++list_depth] = indent
            }
            return indent + 0
        }
        BEGIN {
            paragraph_indent = -1
            html_block_tags = " address article aside base basefont blockquote body caption center col colgroup dd details dialog dir div dl dt"
            html_block_tags = html_block_tags " fieldset figcaption figure footer form frame frameset h1 h2 h3 h4 h5 h6 head header hr html iframe"
            html_block_tags = html_block_tags " legend li link main menu menuitem nav noframes ol optgroup option p param search section"
            html_block_tags = html_block_tags " summary table tbody td tfoot th thead title tr track ul "
            # A complete tag can open an HTML block at a block boundary. Keep
            # quoted attribute values distinct from the closing angle bracket.
            quote = sprintf("%c", 39)
            # Leave ambiguous destinations and incomplete titles as prose.
            reference_destination = "(<([^<>\\\\]|\\\\[[:punct:]])*>|[^ <>[:cntrl:]()]+)"
            reference_title = "(\042([^\042\\\\]|\\\\[[:punct:]])*\042|" quote "([^" quote "\\\\]|\\\\[[:punct:]])*" quote "|[(]([^()\\\\]|\\\\[[:punct:]])*[)])"
            reference_destination_only = "^ *" reference_destination " *$"
            reference_tail = "^ *" reference_destination "( +" reference_title ")? *$"
            reference_title_only = "^ ? ? ?" reference_title " *$"
            html_value = "([^ \042" quote "=<>`]+|\042[^\042]*\042|" quote "[^" quote "]*" quote ")"
            html_attribute = "[a-zA-Z_:][a-zA-Z0-9_.:-]*( *= *" html_value ")?"
            html_open_tag = "^<[a-zA-Z][a-zA-Z0-9-]*( +" html_attribute ")* */?> *$"
        }
        {
            # Only the fence parser sees expanded tabs. Emit the original line.
            line = expand_tabs($0)
            sub(/\r$/, "", line)
            match(line, /^ */)
            indent = RLENGTH
            blank = (line ~ /^ *$/)
            next_paragraph_indent = -1
            next_quoted_paragraph = 0
            next_reference_part = 0
            if (fence != "" && !blank && indent < fence_indent) fence = ""
            if (html_end != "" && (!blank && indent < html_indent || blank && html_end == "^$")) html_end = ""
            example = 0
            if (fence != "") {
                if (index(fence_marker(substr(line, fence_indent + 1), 1), fence) == 1) fence = ""
                example = 1
            } else if (html_end != "") {
                example = 1
                if (html_ended(line, html_end)) html_end = ""
            } else if (blank || line ~ /^<external-cli-output( [^>]*)? trust="untrusted">$/ ||
                       line == "</external-cli-output>") {
                # Preserve the trust envelope in the output without treating it as provider Markdown.
                if (pending_empty_item) list_depth--
                pending_empty_item = 0
                quote_depth = 0
            } else {
                enclosing_depth = list_depth
                while (enclosing_depth > 0 && indent < list_indents[enclosing_depth]) enclosing_depth--
                list_indent = list_indents[enclosing_depth] + 0
                content = substr(line, list_indent + 1)
                if (reference_state && enclosing_depth == list_depth &&
                    content ~ /^ ? ? ?[^ ]/ &&
                    (reference_state == 1 && content ~ reference_tail &&
                     !thematic_break(content) && fence_marker(content, 0) == "" ||
                     reference_state == 2 && content ~ reference_title_only)) {
                    # A destination or title on the following line does not open a paragraph.
                    if (reference_state == 1 && content ~ reference_destination_only) next_reference_part = 2
                } else if (paragraph_indent > indent && paragraph_text(content, 1, 0) &&
                    content !~ /^ ? ? ?([-+*]|0{0,8}1[.)]) +[^ ]/ && !starts_list_sibling(line, indent)) {
                    # A lazy continuation keeps its original owner even on outdent.
                    next_paragraph_indent = paragraph_indent
                    next_quoted_paragraph = in_quoted_paragraph
                } else {
                    # For a new block, retire any list items the outdent ended.
                    list_depth = enclosing_depth
                    fence_indent = open_list_items(content, list_indent, list_indent == paragraph_indent)
                    content = substr(line, fence_indent + 1)
                    fence = fence_marker(content, 0)
                    same_item = (paragraph_indent == fence_indent && list_depth == enclosing_depth)
                    same_paragraph = same_item && !in_quoted_paragraph
                    example = (fence != "")
                    if (!example && !pending_empty_item) {
                        lazy_quote = same_item && in_quoted_paragraph && paragraph_text(content, 1, 0) &&
                                     !quoted_list_prefix(content, 1)
                        html_end = html_terminator(content, !(same_paragraph || lazy_quote))
                        html_indent = fence_indent
                        if (html_end == "") {
                            if (quoted_paragraph(content, fence_indent, list_depth == enclosing_depth)) {
                                # An unmarked continuation can still belong to
                                # a quoted paragraph in the current container.
                                next_paragraph_indent = fence_indent
                                next_quoted_paragraph = 1
                            } else if (!same_paragraph && content ~ /^    /) {
                                example = 1
                            } else {
                                if (!same_paragraph && !lazy_quote) next_reference_part = reference_part(content)
                                if (paragraph_text(content, same_paragraph, same_paragraph))
                                    next_paragraph_indent = fence_indent
                            }
                        } else {
                            example = 1
                            quote_depth = 0
                            if (html_ended(content, html_end)) html_end = ""
                        }
                    }
                    if (example || pending_empty_item) quote_depth = 0
                }
            }
            paragraph_indent = next_paragraph_indent
            in_quoted_paragraph = next_quoted_paragraph
            reference_state = next_reference_part
            if (mode == "tag") {
                printf "%d\t%s\n", example, $0
            } else if (mode == "headings") {
                if (!example && $0 ~ /^### Scenario/) print
            } else {
                if (mode == "renumber" && !example && $0 ~ /^### Scenario[[:space:]]+[0-9]+([[:space:]:]|$)/)
                    sub(/^### Scenario[[:space:]]+[0-9]+/, "### Scenario " ++scenario_id)
                print
            }
        }
        END {
            if (mode == "close") {
                if (fence != "") printf "%*s%s\n", fence_indent, "", fence
                # A blank separator closes the other HTML block types.
                if (html_end != "" && html_end != "^$") printf "%*s%s\n", html_indent, "", html_end
            }
        }'
}
