# Emit flags for the six top-level Factory specification sections.
# Input has normalized line endings and no UTF-8 BOM.

function indentation_columns(text, start, end, column,    i) {
    for (i = start; i < end; i++) {
        column += substr(text, i, 1) == "\t" ? 4 - column % 4 : 1
    }
    return column
}
function list_marker_end(text, start,    pos, char) {
    pos = start
    char = substr(text, pos, 1)
    if (char ~ /[-+*]/) {
        pos++
    } else {
        while (pos - start < 10 && substr(text, pos, 1) ~ /[0-9]/) pos++
        if (pos == start || pos - start > 9 || substr(text, pos, 1) !~ /[.)]/) return 0
        pos++
    }
    return substr(text, pos, 1) ~ /^[[:blank:]]?$/ ? pos : 0
}
# Locate a thematic break at the end of a possibly nested list line.
# Scan the suffix once even when the line contains many list markers.
function thematic_start(text, size,    pos, char, mark, count) {
    pos = size
    while (pos > 0 && substr(text, pos, 1) ~ /[[:blank:]]/) pos--
    mark = substr(text, pos, 1)
    if (mark !~ /[-*_]/) return size + 1
    for (; pos > 0; pos--) {
        char = substr(text, pos, 1)
        if (char == mark) count++
        else if (char !~ /[[:blank:]]/) break
    }
    return count >= 3 ? pos + 1 : size + 1
}
function fence_marker(text,    marker) {
    if (!match(text, /^(```+|~~~+)/)) return ""
    marker = substr(text, 1, RLENGTH)
    if (substr(marker, 1, 1) == "`" && index(substr(text, RLENGTH + 1), "`")) return ""
    return marker
}
function closes_fence(text, marker) {
    return match(text, /^(```+|~~~+)/) && index(substr(text, 1, RLENGTH), marker) == 1 &&
        substr(text, RLENGTH + 1) ~ /^[[:blank:]]*$/
}
function atx_heading(text) {
    return match(text, /^#+/) && RLENGTH <= 6 && substr(text, RLENGTH + 1, 1) ~ /^[[:blank:]]?$/
}
function html_block_end(text, in_paragraph,    lower, tag) {
    if (substr(text, 1, 1) != "<") return ""
    lower = tolower(text)
    if (lower ~ /^<(pre|script|style|textarea)([[:blank:]>]|$)/) return "</(pre|script|style|textarea)>"
    if (text ~ /^<!--/) return "-->"
    if (text ~ /^<[?]/) return "[?]>"
    if (text ~ /^<![A-Za-z]/) return ">"
    if (index(text, "<![CDATA[") == 1) return "]]>"
    if (match(lower, /^<\/?[a-z][a-z0-9-]*/) && substr(lower, RLENGTH + 1) ~ /^([[:blank:]>]|\/>|$)/) {
        tag = substr(lower, 1, RLENGTH)
        sub(/^<\/?/, "", tag)
        if (index(html_block_tags, " " tag " ")) return "blank"
    }
    # Literal-content openers belong to type 1 only. A slash immediately
    # after the tag name does not start type 1 or a type 7 HTML block.
    if (!in_paragraph && (text ~ /^<\/[a-zA-Z][a-zA-Z0-9-]*[[:blank:]]*>[[:blank:]]*$/ ||
        (lower !~ /^<(pre|script|style|textarea)\/>/ && text ~ html_open_tag))) return "blank"
    return ""
}
function lazy_quote_text(text,    marker_end, marker) {
    if (text == "" || text ~ /^>/ || atx_heading(text) || thematic_start(text, length(text)) <= 1 ||
        fence_marker(text) != "" || html_block_end(text, 1) != "") return 0
    marker_end = list_marker_end(text, 1)
    if (!marker_end || substr(text, marker_end) ~ /^[[:blank:]]*$/) return 1
    marker = substr(text, marker_end - 1, 1)
    return marker !~ /[-+*]/ && substr(text, 1, marker_end - 2) + 0 != 1
}
function clear_quote() {
    quote_containers = quote_paragraph = 0
    quote_fence = quote_html_end = ""
}
function enclosing_list_depth(indent, depth,    low, mid) {
    # Indentation grows at each level. Keep the stack for lazy continuations.
    low = 0
    while (low < depth) {
        mid = int((low + depth + 1) / 2)
        if (indent >= list_indents[mid]) low = mid
        else depth = mid - 1
    }
    return low
}
# Remove indentation by columns, leaving any unused portion of a tab.
function skip_columns(text, width, column,    target, pos) {
    target = column + width
    for (pos = 1; column < target && pos <= length(text); pos++) {
        column += substr(text, pos, 1) == "\t" ? 4 - column % 4 : 1
    }
    return substr("   ", 1, column - target) substr(text, pos)
}
# Walk the quote and list containers in source order. An open literal block
# owns the rest of the line after the last matching container.
function quoted_paragraph(text, column,    matched, marker_pos, indent, width, padding,
                           position, marker_end, content_start, marker_column, ending,
                           thematic, text_length, opening, in_paragraph, sibling, quote_run) {
    matched = 0
    if (quote_containers && match(text, /^>>+/)) {
        quote_run = RLENGTH
        # Consume consecutive markers by index. Let the normal loop handle
        # the final marker, which can have space or tab padding after it.
        while (matched + 1 < quote_run && matched < quote_containers &&
            !quote_indents[matched + 1]) matched++
        text = substr(text, matched + 1)
        column += matched
    }
    for (; matched < quote_containers; matched++) {
        match(text, /^[[:blank:]]*/)
        marker_pos = RLENGTH + 1
        indent = indentation_columns(text, 1, marker_pos, column) - column
        width = quote_indents[matched + 1]
        if (width) {
            # A blank can continue an item only after the item has content.
            if (marker_pos > length(text)) {
                if (quote_empty_items[matched + 1]) break
            } else {
                if (indent < width) break
                quote_empty_items[matched + 1] = 0
            }
            text = skip_columns(text, width, column)
            column += width
        } else {
            if (indent > 3 || substr(text, marker_pos, 1) != ">") break
            column += indent + 1
            text = substr(text, marker_pos + 1)
            if (substr(text, 1, 1) ~ /[[:blank:]]/) {
                text = skip_columns(text, 1, column)
                column++
            }
        }
    }
    match(text, /^[[:blank:]]*/)
    indent = indentation_columns(text, 1, RLENGTH + 1, column) - column
    column += indent
    text = substr(text, RLENGTH + 1)
    in_paragraph = quote_paragraph && matched == quote_containers
    if (matched < quote_containers) {
        marker_end = list_marker_end(text, 1)
        sibling = indent <= 3 && marker_end && quote_indents[matched + 1] &&
            substr(text, marker_end - 1, 1) == quote_list_markers[matched + 1]
        # A noninterrupting marker can continue a paragraph when an inner
        # quote marker is omitted. Keep list dedents in their matched parent.
        if (quote_paragraph && matched && !quote_indents[matched] && !quote_indents[matched + 1] &&
            marker_end && lazy_quote_text(text)) return 1
        if (quote_paragraph && text != "" && !sibling &&
            (indent >= 4 || (!marker_end && lazy_quote_text(text)))) return 1
        quote_containers = matched
        quote_fence = quote_html_end = ""
    }
    if (quote_fence != "") {
        if (indent <= 3 && closes_fence(text, quote_fence)) quote_fence = ""
        return 0
    }
    if (quote_html_end != "") {
        if (quote_html_end == "blank" ? text == "" : tolower(text) ~ quote_html_end)
            quote_html_end = ""
        return 0
    }
    if (indent >= 4) return text != "" && in_paragraph
    if (in_paragraph && text ~ /^(-+|=+)[[:blank:]]*$/) return 0

    position = 1
    text_length = length(text)
    thematic = thematic_start(text, text_length)
    while (position < thematic) {
        if (substr(text, position, 1) == ">") {
            position++
            column++
            # Consume whitespace in place. The first column is quote padding;
            # any remaining columns still count toward the content indent.
            content_start = position
            while (substr(text, position, 1) ~ /[[:blank:]]/) position++
            marker_column = indentation_columns(text, content_start, position, column)
            padding = marker_column - column
            indent = padding ? padding - 1 : 0
            quote_indents[++quote_containers] = 0
            in_paragraph = 0
            if (indent >= 4) return 0
            column = marker_column
            continue
        }

        marker_end = list_marker_end(text, position)
        if (!marker_end || (in_paragraph && lazy_quote_text(substr(text, position)))) break
        content_start = marker_end
        while (substr(text, content_start, 1) ~ /[[:blank:]]/) content_start++
        marker_column = column + marker_end - position
        column = indentation_columns(text, marker_end, content_start, marker_column)
        padding = column - marker_column
        width = indent + marker_end - position
        quote_list_markers[++quote_containers] = substr(text, marker_end - 1, 1)
        quote_empty_items[quote_containers] = content_start > length(text)
        if (quote_empty_items[quote_containers] || padding > 4) {
            quote_indents[quote_containers] = width + 1
            return 0
        }
        quote_indents[quote_containers] = width + padding
        position = content_start
        indent = in_paragraph = 0
    }
    if (position >= thematic) return 0
    text = substr(text, position)
    opening = fence_marker(text)
    ending = html_block_end(text, in_paragraph)
    if (opening != "" || ending != "") {
        quote_fence = opening
        if (ending == "blank" || (ending != "" && tolower(text) !~ ending)) quote_html_end = ending
        return 0
    }
    return text != "" && !atx_heading(text)
}
BEGIN {
    html_block_tags = " address article aside base basefont blockquote body caption center col colgroup " \
        "dd details dialog dir div dl dt fieldset figcaption figure footer form frame frameset " \
        "h1 h2 h3 h4 h5 h6 head header hr html iframe legend li link main menu menuitem nav noframes " \
        "ol optgroup option p param search section summary table tbody td tfoot th thead title tr track ul "
    quote = sprintf("%c", 39)
    # CommonMark excludes spaces, tabs and line endings from unquoted values.
    html_value = "([^ \t\r\n\"=" quote "<>`]+|\"[^\"]*\"|" quote "[^" quote "]*" quote ")"
    html_attr = "[[:blank:]]+[a-zA-Z_:][a-zA-Z0-9_.:-]*([[:blank:]]*=[[:blank:]]*" html_value ")?"
    html_open_tag = "^<[a-zA-Z][a-zA-Z0-9-]*(" html_attr ")*[[:blank:]]*/?>[[:blank:]]*$"
}
{
    match($0, /^[[:blank:]]*/)
    indent = indentation_columns($0, 1, RLENGTH + 1, 0)
    line = substr($0, RLENGTH + 1)
    if (line == "") {
        if (blank_item) list_depth--
        if (html_end == "blank") html_end = ""
        blank_item = paragraph = 0
        clear_quote()
        next
    }
    blank_item = 0
    enclosing_depth = enclosing_list_depth(indent, list_depth)
    list_indent = enclosing_depth ? list_indents[enclosing_depth] : 0
    # Outdenting from a list item also ends its open fence or comment.
    if (indent < block_indent) fence = html_end = ""
    if (fence != "") {
        if (indent - block_indent <= 3 && closes_fence(line, fence)) fence = ""
        next
    }
    if (html_end != "") {
        if (html_end != "blank" && tolower(line) ~ html_end) html_end = ""
        next
    }
    if (indent - list_indent >= 4) {
        if (!quote_paragraph) {
            clear_quote()
            # Indented code outside an ended list must not inherit its depth.
            # An open paragraph can still take an indented continuation.
            if (!paragraph) list_depth = enclosing_depth
        }
        next
    }

    line_length = length(line)
    thematic = thematic_start(line, line_length)
    first_marker_end = list_marker_end(line, 1)
    first_marker = first_marker_end ? substr(line, first_marker_end - 1, 1) : ""
    first_content = first_marker_end
    while (first_content && substr(line, first_content, 1) ~ /[[:blank:]]/) first_content++
    # A new list cannot interrupt a paragraph with an empty item or an ordered start other than one.
    can_interrupt = first_marker_end && first_content <= line_length &&
        (first_marker ~ /[-+*]/ || substr(line, 1, first_marker_end - 2) + 0 == 1)
    # A list marker without the quote prefix starts a block in the enclosing
    # container. Only apply list interruption rules within the same paragraph.
    if (quote_paragraph && line !~ /^>/ &&
        !first_marker_end && thematic > 1 &&
        !atx_heading(line) && fence_marker(line) == "" && html_block_end(line, 1) == "") next
    if (line !~ /^>/) clear_quote()
    # A list marker after an outdent belongs to the matched container, even
    # when its start number or empty content could not interrupt a paragraph.
    if (paragraph && enclosing_depth < list_depth && !first_marker_end &&
        thematic > 1 && !atx_heading(line) && fence_marker(line) == "" &&
        line !~ /^>/ && html_block_end(line, paragraph) == "") next

    if (paragraph && enclosing_depth == list_depth && line ~ /^(-+|=+)[[:blank:]]*$/) {
        paragraph = 0
        next
    }
    if (enclosing_depth < list_depth) {
        paragraph = 0
        clear_quote()
    }
    list_depth = enclosing_depth
    position = 1
    content_indent = indent
    while (position <= line_length) {
        if (position >= thematic) { paragraph = 0; next }
        marker_end = list_marker_end(line, position)
        if (!marker_end || (position == 1 && paragraph && !can_interrupt)) break
        content_start = marker_end
        while (substr(line, content_start, 1) ~ /[[:blank:]]/) content_start++
        marker_column = content_indent + marker_end - position
        content_indent = indentation_columns(line, marker_end, content_start, marker_column)
        list_depth++
        paragraph = 0
        if (content_start > line_length || content_indent - marker_column > 4) {
            list_indents[list_depth] = marker_column + 1
            blank_item = content_start > line_length
            next
        }
        list_indents[list_depth] = content_indent
        position = content_start
    }
    item = substr(line, position)
    if (item ~ /^>/) {
        if (position > 1) clear_quote()
        quote_paragraph = quoted_paragraph(item, content_indent)
        paragraph = 0
        next
    }
    clear_quote()
    fence = fence_marker(item)
    html_end = html_block_end(item, paragraph)
    if (fence != "" || html_end != "") {
        block_indent = list_depth ? list_indents[list_depth] : 0
        if (html_end != "" && html_end != "blank" && tolower(item) ~ html_end) html_end = ""
        paragraph = 0
        next
    }
    if (!list_depth && sub(/^##[[:blank:]]+/, "", line)) {
        split(tolower(line), heading, /[[:blank:]:]+/)
        sections[heading[1]] = 1
    }
    # Reference definitions are extracted after block parsing. Keep their
    # paragraph state for list interruption and fence detection.
    paragraph = !atx_heading(item)
}
END {
    printf "%d %d %d %d %d %d\n", sections["purpose"], sections["actors"], sections["behaviors"],
        sections["constraints"], sections["dependencies"], sections["acceptance"]
}
