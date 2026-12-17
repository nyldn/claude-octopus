#!/usr/bin/env bash

# Factory evidence parsers share Markdown fence boundaries.
_factory_scenario_lines() {
    LC_ALL=C awk -v mode="$1" '
        function expand_tabs(line,    column, tab) {
            # Markdown tab stops are four columns wide, including list prefixes.
            while ((tab = index(line, "\t")) != 0) {
                column = tab - 1
                line = substr(line, 1, column) sprintf("%*s", 4 - column % 4, "") substr(line, tab + 1)
            }
            return line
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
        function open_list_items(line, indent,    marker, width, padding) {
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
                if (length(line) == padding) {
                    # An empty marker cannot interrupt a paragraph in this container.
                    if (indent == paragraph_indent) break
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
        BEGIN { paragraph_indent = -1 }
        {
            # Only the fence parser sees expanded tabs. Emit the original line.
            line = expand_tabs($0)
            sub(/\r$/, "", line)
            match(line, /^ */)
            indent = RLENGTH
            blank = (line ~ /^[[:space:]]*$/)
            next_paragraph_indent = -1
            if (fence != "" && !blank && indent < fence_indent) fence = ""
            example = 0
            if (fence != "") {
                if (index(fence_marker(substr(line, fence_indent + 1), 1), fence) == 1) fence = ""
                example = 1
            } else if (blank) {
                if (pending_empty_item) list_depth--
                pending_empty_item = 0
            } else {
                # A blank line can separate blocks within the same list item.
                # On an outdent, keep any enclosing items that still match.
                while (list_depth > 0 && indent < list_indents[list_depth]) list_depth--
                list_indent = list_indents[list_depth] + 0
                fence_indent = open_list_items(substr(line, list_indent + 1), list_indent)
                content = substr(line, fence_indent + 1)
                fence = fence_marker(content, 0)
                example = (fence != "")
                if (!example && !pending_empty_item && !thematic_break(content) &&
                    content ~ /^ ? ? ?[^ ]/ && content !~ /^ ? ? ?(##?#?#?#?#?( |$)|[<>]|[-=]+ *$)/)
                    next_paragraph_indent = fence_indent
            }
            paragraph_indent = next_paragraph_indent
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
            if (mode == "close" && fence != "") printf "%*s%s\n", fence_indent, "", fence
        }'
}
