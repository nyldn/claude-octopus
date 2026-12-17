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
        function list_content_indent(line,    prefix, marker, width, indent) {
            while (match(line, /^ ? ? ?([-+*]|[0-9]+[.)]) +/)) {
                width = RLENGTH
                prefix = substr(line, 1, width)
                marker = prefix
                sub(/^ +/, "", marker)
                sub(/ +$/, "", marker)
                if (length(marker) > 10 || prefix ~ /     $/) break
                indent += width
                line = substr(line, width + 1)
            }
            return indent + 0
        }
        {
            # Only the fence parser sees expanded tabs. Emit the original line.
            line = expand_tabs($0)
            if (fence != "" && list_indent > 0) {
                match(line, /^ */)
                if (RLENGTH >= list_indent) line = substr(line, list_indent + 1)
                else if (line !~ /^[[:space:]]*$/) fence = ""
            }
            example = 0
            if (fence != "") {
                if (index(fence_marker(line, 1), fence) == 1) fence = ""
                example = 1
            } else {
                list_indent = list_content_indent(line)
                fence = fence_marker(substr(line, list_indent + 1), 0)
                example = (fence != "")
            }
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
            if (mode == "close" && fence != "") printf "%*s%s\n", list_indent, "", fence
        }'
}
