#!/usr/bin/env python3
"""Redact recognizable credentials and certify portable artifact text silently."""

import re
import sys

MAX_BYTES = 1048576
PROVIDER = re.compile(r"(?:pplx-|sk-(?:ant-|proj-)?|sk_live_|rk_live_|gh[pousr]_|github_pat_|glpat-|xox[baprs]-|hf_|AIza)[A-Za-z0-9._-]{16,}|(?:AKIA|ASIA)[0-9A-Z]{16}")
PRIVATE_KEY = re.compile(r"-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----.*?-----END (?:[A-Z0-9 ]+ )?PRIVATE KEY-----", re.S)
BEARER = re.compile(r"\b(?:Bearer|Basic)[ \t]+([A-Za-z0-9._~+/-]+={0,2})", re.I)
JWT = re.compile(r"eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}")
URL_AUTH = re.compile(r"[A-Za-z][A-Za-z0-9+.-]*://[^\s@/:]*:[^\s@/]+@")
AUTH_HEADER = re.compile(r"Authorization[\"']?\s*:\s*[\"']?(?:Bearer|Basic)\s+[A-Za-z0-9._~+/-]+={0,2}", re.I)
PRIVATE_START = re.compile(r'-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY-----')
_KEY_PATTERN = (
    r'(?:[A-Za-z][A-Za-z0-9_]*(?:API_KEY|ACCESS_TOKEN|REFRESH_TOKEN|SECRET|PASSWORD|PRIVATE_KEY)'
    r'|API_KEY|ACCESS_TOKEN|REFRESH_TOKEN|PRIVATE_KEY|TOKEN|SECRET|PASSWORD)'
)
ASSIGNMENT = re.compile(rf'''(?im)["']?\b({_KEY_PATTERN})["']?\s*[:=]\s*(.*)''')
ASSIGNMENT_HEAD = re.compile(
    rf'''(?i)(?:(?P<jq>["'])\b(?P<jkey>{_KEY_PATTERN})(?P=jq)\s*:\s*|["']?\b(?P<key>{_KEY_PATTERN})["']?[ \t]*[:=][ \t]*)'''
)
NEXT_ASSIGNMENT_LOOKAHEAD = re.compile(r'''["']?[A-Za-z_][A-Za-z0-9_]*["']?[ \t]*[:=]''')
_BLANK_PREFIX = re.compile(r'[ \t]*(?:[-*][ \t]+)?')


def placeholder(value):
    value = value.strip().strip('"\'`*_ ,;')
    return (value.lower() in ('', 'redacted', '<redacted>', 'example', '***')
            or re.fullmatch(r'\[REDACTED(?:-[A-Z-]+)?\]', value)
            or re.fullmatch(r'\$\{?[A-Za-z][A-Za-z0-9_]*\}?', value)
            or re.fullmatch(r'\$\{\{\s*(?:secrets|vars|env)\.[A-Za-z][A-Za-z0-9_]*\s*\}\}', value, re.I))


def auth_prose(match):
    # Keep these documentation phrases; headers are always credentials.
    scheme = match.group(0).split()[0].lower()
    value = match.group(1).lower()
    if scheme == 'basic' and value in ('authentication', 'usage', 'example'):
        return True
    return (scheme == 'bearer' and value == 'of'
            and re.search(r'\bthe[ \t]+$', match.string[:match.start()], re.I)
            and re.match(r'[ \t]+the[ \t]+token\b', match.string[match.end():], re.I))


def _is_policy_prose(text, head_match, line_start, line_end):
    # Only unquoted bare prose keys and complete policy phrases qualify.
    # Unknown values, quoted assignments and environment identifiers fail closed.
    name = head_match.group('jkey') or head_match.group('key')
    if head_match.group(0).startswith(('"', "'")) or name.isupper():
        return False
    patterns = {'password': r'(?:must contain )?[0-9]+ characters\.?',
                'secret': r'rotated monthly\.?'}
    pattern = patterns.get(name.lower())
    if not pattern:
        return False
    if not _BLANK_PREFIX.fullmatch(text, line_start, head_match.start()):
        return False
    value = text[head_match.end():line_end].strip()
    return bool(re.fullmatch(pattern, value, re.I))


def policy_prose(match):
    line_end = match.string.find('\n', match.end(1))
    if line_end < 0:
        line_end = len(match.string)
    head_end = match.start(2) if match.lastindex and match.lastindex >= 2 else match.end()
    name = match.group(1)
    line_start = match.string.rfind('\n', 0, match.start()) + 1
    prefix = match.string[line_start:match.start()]
    if (match.group(0).startswith(('"', "'")) or name.isupper()
            or not re.fullmatch(r'[ \t]*(?:[-*][ \t]+)?', prefix)):
        return False
    value = match.string[head_end:line_end].strip()
    patterns = {'password': r'(?:must contain )?[0-9]+ characters\.?',
                'secret': r'rotated monthly\.?'}
    pattern = patterns.get(name.lower())
    return bool(pattern and re.fullmatch(pattern, value, re.I))


def _semicolon_ends_assignment(text, pos, line_end):
    """Return True only when `;` ends the line/comment or starts another assignment."""
    j = pos + 1
    while j < line_end and text[j] in (' ', '\t'):
        j += 1
    if j >= line_end or text[j] == '#' or text.startswith('//', j):
        return True
    return bool(NEXT_ASSIGNMENT_LOOKAHEAD.match(text, j, line_end))


def _scan_value_token(text, start, line_end, stop_at_struct):
    """Iteratively scan one contiguous value token (adjacent quoted/unquoted/expr pieces)."""
    i = start
    segments = []
    unclosed = False
    containers = []

    while i < line_end:
        ch = text[i]
        if ch in ('"', "'"):
            quote = ch
            j = i + 1
            escaped = False
            closed = False
            while j < line_end:
                c = text[j]
                if escaped:
                    escaped = False
                elif c == '\\' and quote == '"':
                    escaped = True
                elif c == quote:
                    closed = True
                    break
                j += 1
            if not closed:
                unclosed = True
                segments.append(('unclosed', text[i:line_end]))
                i = line_end
                break
            segments.append(('quoted', text[i + 1:j]))
            i = j + 1
        elif text.startswith('${{', i):
            close = text.find('}}', i + 3, line_end)
            if close < 0:
                unclosed = True
                segments.append(('unclosed', text[i:line_end]))
                i = line_end
                break
            segments.append(('expr', text[i:close + 2]))
            i = close + 2
        elif (not containers
              and (ch in (' ', '\t')
                   or (not stop_at_struct and ch == ';' and _semicolon_ends_assignment(text, i, line_end))
                   or (stop_at_struct and ch in (',', '}', ']')))):
            break
        else:
            seg_start = i
            mismatched = False
            while i < line_end:
                c = text[i]
                if not stop_at_struct and c == '\\':
                    if i + 1 < line_end:
                        i += 2
                        continue
                    unclosed = True
                    i = line_end
                    break
                if c in ('"', "'") or text.startswith('${{', i):
                    break
                if not containers and (
                        c in (' ', '\t')
                        or (not stop_at_struct and c == ';' and _semicolon_ends_assignment(text, i, line_end))
                        or (stop_at_struct and c == ',')):
                    break
                if stop_at_struct:
                    if c == '{':
                        containers.append('}')
                    elif c == '[':
                        containers.append(']')
                    elif c in ('}', ']'):
                        if not containers:
                            break
                        if containers[-1] != c:
                            unclosed = True
                            mismatched = True
                            i = line_end
                            break
                        containers.pop()
                elif c == '(' and i > start and text[i - 1] == '$':
                    containers.append(')')
                elif c == ')' and containers and containers[-1] == ')':
                    containers.pop()
                i += 1
            if mismatched:
                segments.append(('unclosed', text[seg_start:line_end]))
                break
            segments.append(('unquoted', text[seg_start:i]))

    if containers:
        unclosed = True
    return i, segments, unclosed


def _parse_assignment_value(text, start, line_end, stop_at_struct=False):
    """Iteratively parse one assignment value with quote-aware boundary handling.

    Returns (end_index, is_safe_placeholder, is_unclosed). Concatenated suffixes
    (e.g. `'[REDACTED]'private-suffix`, `"[REDACTED]" + "real"`,
    `"[REDACTED]" "real"`) are consumed as part of the value and fail the
    placeholder check, while subsequent assignments on the same line remain for
    the caller to inspect. Unclosed quoted/expression prefixes report
    `is_unclosed=True` so redaction leaves them unsafe for certification.
    """
    if start >= line_end:
        return start, False, False

    i, segments, unclosed = _scan_value_token(text, start, line_end, stop_at_struct)
    if unclosed or not segments:
        return i, False, unclosed

    def _skip_ws(pos):
        while pos < line_end and text[pos] in (' ', '\t'):
            pos += 1
        return pos

    # Iteratively consume explicit string concatenation (`+ <rhs>`) or adjacent
    # quoted literal concatenation (`"[REDACTED]" "secret"`), stopping before
    # another assignment.
    while True:
        ws_next = _skip_ws(i)
        if ws_next >= line_end:
            break
        if text[ws_next] == '+':
            rhs_start = _skip_ws(ws_next + 1)
            if rhs_start >= line_end:
                segments.append(('concat', text[ws_next:line_end]))
                i = line_end
                break
            rhs_end, _, rhs_unclosed = _scan_value_token(text, rhs_start, line_end, stop_at_struct)
            if rhs_end <= rhs_start:
                break
            segments.append(('concat', text[ws_next:rhs_end]))
            i = rhs_end
            if rhs_unclosed:
                unclosed = True
                break
            continue
        if (segments[0][0] == 'quoted'
                and text[ws_next] in ('"', "'")
                and not NEXT_ASSIGNMENT_LOOKAHEAD.match(text, ws_next, line_end)):
            rhs_end, _, rhs_unclosed = _scan_value_token(text, ws_next, line_end, stop_at_struct)
            if rhs_end <= ws_next:
                break
            segments.append(('concat', text[ws_next:rhs_end]))
            i = rhs_end
            if rhs_unclosed:
                unclosed = True
                break
            continue
        break

    if unclosed:
        return i, False, True

    if len(segments) == 1:
        kind, content = segments[0]
        if kind == 'quoted':
            is_safe = bool(placeholder(content))
        elif kind in ('unquoted', 'expr'):
            is_safe = bool(content.strip()) and bool(placeholder(content))
        else:
            is_safe = False
    else:
        is_safe = False

    words_start = i
    # Iteratively extend values (quoted, expr, or unquoted) through remaining
    # plain words (e.g. `PASSWORD="[REDACTED]" realsecret` or `PASSWORD=[REDACTED] hunter2`)
    # while stopping before comments, JSON structural delimiters, top-level
    # terminating semicolons, or another assignment. Trailing words after a
    # placeholder make the assignment unsafe so they are redacted in full.
    stop_chars = ('#',) + ((',', '}', ']') if stop_at_struct else ())
    while True:
        nxt = _skip_ws(i)
        if nxt >= line_end:
            break
        if text[nxt] in stop_chars:
            break
        if not stop_at_struct and text[nxt] == ';' and _semicolon_ends_assignment(text, nxt, line_end):
            break
        if text.startswith('//', nxt):
            break
        if NEXT_ASSIGNMENT_LOOKAHEAD.match(text, nxt, line_end):
            break
        word_end, _, word_unclosed = _scan_value_token(text, nxt, line_end, stop_at_struct)
        if word_end <= nxt:
            break
        i = word_end
        if word_unclosed:
            unclosed = True
            break
    if i > words_start:
        is_safe = False

    return i, is_safe, unclosed


def _iter_assignments(text):
    """Yield (head_match, val_start, val_end, is_safe, is_unclosed) for each non-policy assignment."""
    cursor = 0
    length = len(text)
    line_start = 0
    line_end = -1
    raw_line_end = -1
    while cursor < length:
        head_match = ASSIGNMENT_HEAD.search(text, cursor)
        if not head_match:
            break
        match_start = head_match.start()
        match_end = head_match.end()
        if match_start > raw_line_end:
            nl_before = text.rfind('\n', max(0, raw_line_end + 1), match_start)
            line_start = nl_before + 1 if nl_before >= 0 else (raw_line_end + 1 if raw_line_end >= 0 else 0)
        if match_end > raw_line_end:
            nl_after = text.find('\n', match_end)
            raw_line_end = nl_after if nl_after >= 0 else length
            line_end = raw_line_end - 1 if raw_line_end > match_end and text[raw_line_end - 1] == '\r' else raw_line_end
        if _is_policy_prose(text, head_match, line_start, line_end):
            cursor = raw_line_end
            continue
        is_json_colon = head_match.group('jkey') is not None
        val_start = match_end
        val_end, is_safe, is_unclosed = _parse_assignment_value(
            text, val_start, line_end, stop_at_struct=is_json_colon
        )
        yield head_match, val_start, val_end, is_safe, is_unclosed
        cursor = max(val_end, match_end)


def redact_assignments(text):
    """Redact generic credential assignments (keeping policy prose, lone placeholders, and failing closed on unclosed quotes)."""
    parts = []
    last = 0
    for _, val_start, val_end, is_safe, is_unclosed in _iter_assignments(text):
        if is_safe or is_unclosed or val_end == val_start:
            continue
        parts.append(text[last:val_start])
        parts.append('[REDACTED]')
        last = val_end
    if last == 0:
        return text
    parts.append(text[last:])
    return ''.join(parts)


def clean_text(text):
    """Return a redacted copy. Call certify afterwards; redaction is not proof."""
    text = PRIVATE_KEY.sub('[REDACTED-PRIVATE-KEY]', text)
    text = PROVIDER.sub('[REDACTED-API-KEY]', text)
    text = AUTH_HEADER.sub('[REDACTED-AUTHORIZATION]', text)
    text = BEARER.sub(lambda match: match.group(0) if auth_prose(match)
                      else '[REDACTED-AUTHORIZATION]', text)
    text = JWT.sub('[REDACTED-JWT]', text)
    text = URL_AUTH.sub('[REDACTED-URL]@', text)
    return text


def certify(text):
    if not isinstance(text, str) or len(text.encode('utf-8')) > MAX_BYTES:
        return False
    if any(ord(c) < 32 and c not in '\n\r\t' or ord(c) == 127 for c in text):
        return False
    if any(p.search(text) for p in (PROVIDER, PRIVATE_KEY, JWT, URL_AUTH)):
        return False
    if AUTH_HEADER.search(text):
        return False
    if any(not auth_prose(m) and not placeholder(m.group(1)) for m in BEARER.finditer(text)):
        return False
    if re.search(r'-----BEGIN [A-Z0-9 ]*PRIVATE KEY-----', text):
        return False
    for _, _, _, is_safe, _ in _iter_assignments(text):
        if not is_safe:
            return False
    return True


def main():
    try:
        data = sys.stdin.buffer.read(MAX_BYTES + 1)
        if len(data) > MAX_BYTES:
            return 65
        text = data.decode('utf-8', errors='strict')
        if '--recognizable-only' in sys.argv[1:]:
            return 65 if any(pattern.search(text) for pattern in (PROVIDER, PRIVATE_START, AUTH_HEADER, JWT, URL_AUTH)) else 0
        if '--redact' in sys.argv[1:]:
            text = clean_text(text)
        if not certify(text):
            return 65
        if '--redact' in sys.argv[1:]:
            sys.stdout.write(text)
        return 0
    except (OSError, UnicodeError, ValueError):
        return 65


if __name__ == '__main__':
    sys.exit(main())
