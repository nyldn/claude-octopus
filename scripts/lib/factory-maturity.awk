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
# Track the paragraph in explicitly quoted lines. Only a paragraph
# permits a following line to continue the quote without a marker.
function quoted_paragraph(text, source_column,    depth, indent, opening, ending, marker_end, column,
                          position, content_start, size, thematic, list_indent, list_level, padding) {
    while (1) {
        match(text, /^[[:blank:]]*/)
        indent = indentation_columns(text, 1, RLENGTH + 1, source_column) - source_column
        if (depth == quote_depth && (quote_fence != "" || quote_html_end != "")) {
            # Inside the list's literal block, another quote marker is text.
            # An outdent can end that block and start a nested quote instead.
            if (RLENGTH == length(text) || indent >= quote_block_indent) break
            quote_fence = quote_html_end = ""
        }
        list_level = depth == quote_depth ? quote_list_depth : 0
        while (list_level && indent < quote_list_indents[list_level]) list_level--
        list_indent = list_level ? quote_list_indents[list_level] : 0
        if (indent - list_indent > 3 || substr(text, RLENGTH + 1, 1) != ">") break

        text = substr(text, RLENGTH + 2)
        source_column += indent + 1
        padding = substr(text, 1, 1)
        if (padding == "\t") {
            # A quote marker consumes one padding column, even inside a tab.
            text = substr("   ", 1, 3 - source_column % 4) substr(text, 2)
            source_column++
        } else if (padding == " ") {
            text = substr(text, 2)
            source_column++
        }
        depth++
    }
    text = substr(text, RLENGTH + 1)
    # A nested quote can omit some markers and keep its paragraph open.
    if (depth < quote_depth && quote_paragraph && text != "" &&
        (indent >= 4 || lazy_quote_text(text))) return 1
    if (depth != quote_depth) {
        quote_fence = quote_html_end = quote_paragraph = quote_list_depth = ""
    }
    quote_depth = depth
    if (text != "") {
        while (quote_list_depth && indent < quote_list_indents[quote_list_depth]) quote_list_depth--
    }

    if (quote_fence != "") {
        if (indent - quote_block_indent <= 3 && closes_fence(text, quote_fence)) quote_fence = ""
        return 0
    }
    if (quote_html_end != "") {
        if (quote_html_end == "blank" ? text == "" : tolower(text) ~ quote_html_end)
            quote_html_end = ""
        return 0
    }
    list_indent = quote_list_depth ? quote_list_indents[quote_list_depth] : 0
    if (indent - list_indent >= 4) return text != "" && quote_paragraph
    if (quote_paragraph && text ~ /^(-+|=+)[[:blank:]]*$/) return 0
    # Classify the content after all quoted list markers. A fenced or HTML
    # block in a nested item cannot start a lazy paragraph continuation.
    size = length(text)
    thematic = thematic_start(text, size)
    position = 1
    while ((marker_end = list_marker_end(text, position))) {
        if (position >= thematic) return 0
        if (position == 1 && quote_paragraph && lazy_quote_text(text)) break
        content_start = marker_end
        while (substr(text, content_start, 1) ~ /[[:blank:]]/) content_start++
        column = indent + marker_end - position
        indent = indentation_columns(text, marker_end, content_start, source_column + column) - source_column
        if (content_start > size || indent - column > 4) {
            quote_list_indents[++quote_list_depth] = column + 1
            return 0
        }
        quote_list_indents[++quote_list_depth] = indent
        position = content_start
    }
    if (position >= thematic) return 0
    text = substr(text, position)
    opening = fence_marker(text)
    ending = html_block_end(text, position == 1 && quote_paragraph)
    if (opening != "" || ending != "") {
        quote_fence = opening
        quote_block_indent = quote_list_depth ? quote_list_indents[quote_list_depth] : 0
        if (ending == "blank" || (ending != "" && tolower(text) !~ ending)) quote_html_end = ending
        return 0
    }
    return text != "" && text !~ /^>/ && !atx_heading(text)
}
BEGIN {
    html_block_tags = " address article aside base basefont blockquote body caption center col colgroup " \
        "dd details dialog dir div dl dt fieldset figcaption figure footer form frame frameset " \
        "h1 h2 h3 h4 h5 h6 head header hr html iframe legend li link main menu menuitem nav noframes " \
        "ol optgroup option p param search section summary table tbody td tfoot th thead title tr track ul "
    quote = sprintf("%c", 39)
    html_value = "([^[:space:]\"=" quote "<>`]+|\"[^\"]*\"|" quote "[^" quote "]*" quote ")"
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
        blank_item = paragraph = quote_depth = quote_paragraph = 0
        next
    }
    blank_item = 0
    enclosing_depth = list_depth
    while (enclosing_depth && indent < list_indents[enclosing_depth]) enclosing_depth--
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
    if (indent - list_indent >= 4) next

    line_length = length(line)
    thematic = thematic_start(line, line_length)
    first_marker_end = list_marker_end(line, 1)
    first_marker = first_marker_end ? substr(line, first_marker_end - 1, 1) : ""
    first_content = first_marker_end
    while (first_content && substr(line, first_content, 1) ~ /[[:blank:]]/) first_content++
    sibling = enclosing_depth < list_depth && first_marker != "" &&
        first_marker == list_markers[enclosing_depth + 1]
    # A new list cannot interrupt a paragraph with an empty item or an ordered start other than one.
    can_interrupt = first_marker_end && first_content <= line_length &&
        (first_marker ~ /[-+*]/ || substr(line, 1, first_marker_end - 2) + 0 == 1)
    # A type 7 HTML tag cannot interrupt a lazy quote continuation.
    if (quote_paragraph && line !~ /^>/ && !sibling && !can_interrupt && thematic > 1 &&
        !atx_heading(line) && fence_marker(line) == "" && html_block_end(line, 1) == "") next
    if (line !~ /^>/) quote_depth = quote_paragraph = 0
    # An outdented paragraph continuation can still belong to its list item.
    if (paragraph && enclosing_depth < list_depth && !sibling && !can_interrupt &&
        thematic > 1 && !atx_heading(line) && fence_marker(line) == "" &&
        line !~ /^>/ && html_block_end(line, paragraph) == "") next

    if (paragraph && enclosing_depth == list_depth && line ~ /^(-+|=+)[[:blank:]]*$/) {
        paragraph = 0
        next
    }
    if (enclosing_depth < list_depth) paragraph = 0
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
        list_markers[++list_depth] = substr(line, marker_end - 1, 1)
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
        if (position > 1) quote_depth = 0
        quote_paragraph = quoted_paragraph(item, content_indent)
        paragraph = 0
        next
    }
    quote_depth = quote_paragraph = 0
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
