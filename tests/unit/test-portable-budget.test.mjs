import test from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
    ADAPTER_BEGIN_MARKER,
    ADAPTER_END_MARKER,
    parseAdapterMarkers,
    renderRuleBlock,
} from '../../scripts/adapt.mjs';
import { MAX_PORTABLE_INSTRUCTIONS_LINES } from '../../scripts/generate-compatibility-table.mjs';

const ROOT = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));

const MAX_PORTABLE_INSTRUCTIONS_BYTES = 4096;
const MAX_RENDERED_RULE_LINES = MAX_PORTABLE_INSTRUCTIONS_LINES + 2;
const MAX_RENDERED_RULE_BYTES = 4608;
const MAX_SKILL_NAME_CHARS = 64;
const MAX_SKILL_DESCRIPTION_CHARS = 1024;
const MAX_SINGLE_PORTABLE_FILE_BYTES = 65536;
const MAX_TOTAL_PORTABLE_SKILLS_BYTES = 1572864;

// Direct or non-OCTO_ROOT host root variable references break host-neutral portable skills.
const HOST_ROOT_VAR_RE = /(?:\$\{#?(?:CLAUDE|CODEX)_PLUGIN_ROOT(?![A-Za-z0-9_])|\$(?:CLAUDE|CODEX)_PLUGIN_ROOT\b)/;

/**
 * Strip balanced portable root-resolution fallback chains (`${OCTO_ROOT:-...}`
 * or multi-host `${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-...}}` chains with
 * an empty or OCTO_ROOT fallback) so only direct or non-portable references to
 * CLAUDE_PLUGIN_ROOT / CODEX_PLUGIN_ROOT remain.
 * @param {string} text
 * @returns {string}
 */
export function stripPortableRootFallbacks(text) {
    const markers = [
        '${OCTO_ROOT:-',
        '${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-}}',
        '${CLAUDE_PLUGIN_ROOT:-${CODEX_PLUGIN_ROOT:-${OCTO_ROOT:-}}}',
    ];
    let out = '';
    let pos = 0;
    while (pos < text.length) {
        let nextIdx = -1;
        let matchedMarker = '';
        for (const m of markers) {
            const idx = text.indexOf(m, pos);
            if (idx !== -1 && (nextIdx === -1 || idx < nextIdx)) {
                nextIdx = idx;
                matchedMarker = m;
            }
        }
        if (nextIdx === -1) {
            out += text.slice(pos);
            break;
        }
        out += text.slice(pos, nextIdx);
        if (matchedMarker.endsWith('}')) {
            pos = nextIdx + matchedMarker.length;
            continue;
        }
        let depth = 1;
        let scan = nextIdx + 2;
        while (scan < text.length && depth > 0) {
            const ch = text[scan];
            if (ch === '\\' && scan + 1 < text.length) {
                scan += 2;
                continue;
            }
            if (ch === '$' && text[scan + 1] === '{') {
                depth += 1;
                scan += 2;
                continue;
            }
            if (ch === '}') {
                depth -= 1;
                scan += 1;
                continue;
            }
            scan += 1;
        }
        if (depth === 0) {
            pos = scan;
        } else {
            out += text.slice(nextIdx);
            break;
        }
    }
    return out;
}

/**
 * Check whether a string ends with an unescaped trailing backslash (YAML double-quoted line fold).
 * @param {string} str
 * @returns {boolean}
 */
function endsWithEscapedNewline(str) {
    let backslashes = 0;
    for (let k = str.length - 1; k >= 0 && str[k] === '\\'; k -= 1) {
        backslashes += 1;
    }
    return backslashes % 2 === 1;
}

/**
 * Decode standard YAML 1.2 double-quoted scalar escape sequences, returning null
 * on unknown escapes or out-of-range/surrogate Unicode code points.
 * @param {string} raw
 * @returns {string | null}
 */
function decodeYamlDoubleQuoted(raw) {
    let out = '';
    for (let i = 0; i < raw.length; i += 1) {
        const ch = raw[i];
        if (ch !== '\\') {
            out += ch;
            continue;
        }
        if (i + 1 >= raw.length) {
            return null;
        }
        const esc = raw[i + 1];
        i += 1;
        switch (esc) {
            case '\\': out += '\\'; break;
            case '"': out += '"'; break;
            case '/': out += '/'; break;
            case '0': out += '\0'; break;
            case 'a': out += '\x07'; break;
            case 'b': out += '\b'; break;
            case 't':
            case '\t': out += '\t'; break;
            case 'n': out += '\n'; break;
            case 'v': out += '\v'; break;
            case 'f': out += '\f'; break;
            case 'r': out += '\r'; break;
            case 'e': out += '\x1b'; break;
            case ' ': out += ' '; break;
            case 'N': out += '\u0085'; break;
            case '_': out += '\u00a0'; break;
            case 'L': out += '\u2028'; break;
            case 'P': out += '\u2029'; break;
            case 'x':
            case 'u':
            case 'U': {
                const width = esc === 'x' ? 2 : esc === 'u' ? 4 : 8;
                const hex = raw.slice(i + 1, i + 1 + width);
                if (hex.length !== width || !/^[0-9a-fA-F]+$/.test(hex)) {
                    return null;
                }
                const cp = Number.parseInt(hex, 16);
                if (cp > 0x10ffff) {
                    return null;
                }
                out += String.fromCodePoint(cp);
                i += width;
                break;
            }
            default:
                return null;
        }
    }
    return out;
}

// Exact implicit-tag regexes from PyYAML 6.0.3 yaml.resolver.Resolver so the JS
// fallback classifies plain scalars identically to yaml.safe_load.
const PYYAML_NULL_RE = /^(?:~|null|Null|NULL|)$/;
const PYYAML_BOOL_RE = /^(?:yes|Yes|YES|no|No|NO|true|True|TRUE|false|False|FALSE|on|On|ON|off|Off|OFF)$/;
const PYYAML_INT_RE = /^(?:[-+]?0b[0-1_]+|[-+]?0[0-7_]+|[-+]?(?:0|[1-9][0-9_]*)|[-+]?0x[0-9a-fA-F_]+|[-+]?[1-9][0-9_]*(?::[0-5]?[0-9])+)$/;
const PYYAML_FLOAT_RE = /^(?:[-+]?(?:[0-9][0-9_]*)\.[0-9_]*(?:[eE][-+][0-9]+)?|\.[0-9][0-9_]*(?:[eE][-+][0-9]+)?|[-+]?[0-9][0-9_]*(?::[0-5]?[0-9])+\.[0-9_]*|[-+]?\.(?:inf|Inf|INF)|\.(?:nan|NaN|NAN))$/;
const PYYAML_TIMESTAMP_RE = /^(?:[0-9]{4}-[0-9]{2}-[0-9]{2}|[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}(?:[Tt]|[ \t]+)[0-9]{1,2}:[0-9]{2}:[0-9]{2}(?:\.[0-9]*)?(?:[ \t]*(?:Z|[-+][0-9]{1,2}(?::[0-9]{2})?))?)$/;
const PYYAML_SPECIAL_RE = /^(?:<<|=)$/;

/**
 * Return true if an unquoted YAML plain scalar resolves to a non-string type
 * under PyYAML 6.0.3 (null, bool, int, float, timestamp, merge/value) or starts
 * with an invalid plain indicator.
 * @param {string} val
 * @returns {boolean}
 */
function isYamlPlainNonString(val) {
    return PYYAML_NULL_RE.test(val)
        || PYYAML_BOOL_RE.test(val)
        || PYYAML_INT_RE.test(val)
        || PYYAML_FLOAT_RE.test(val)
        || PYYAML_TIMESTAMP_RE.test(val)
        || PYYAML_SPECIAL_RE.test(val)
        || /^[\[\]{},&*!|>'"%@`]/.test(val)
        || /^[-?:](?:[ \t\r\n]|$)/.test(val)
        || /:(?:[ \t\r\n]|$)/.test(val);
}

/**
 * Extract the inner text of a closed YAML double- or single-quoted scalar,
 * allowing an optional trailing `# comment` separated by whitespace.
 * Returns null if the scalar is unclosed or has invalid trailing non-comment text.
 * @param {string} str
 * @param {'"' | "'"} quoteChar
 * @returns {string | null}
 */
function extractClosedQuotedScalar(str, quoteChar) {
    if (str.length < 2 || !str.startsWith(quoteChar)) {
        return null;
    }
    let idx = 1;
    while (idx < str.length) {
        const ch = str[idx];
        if (quoteChar === '"') {
            if (ch === '\\') {
                if (idx + 1 >= str.length) {
                    return null;
                }
                idx += 2;
                continue;
            }
            if (ch === '"') {
                const tail = str.slice(idx + 1);
                if (tail === '' || /^[ \t]*$/.test(tail) || /^[ \t]+#.*$/.test(tail)) {
                    return str.slice(1, idx);
                }
                return null;
            }
        } else if (ch === "'") {
            if (str[idx + 1] === "'") {
                idx += 2;
                continue;
            }
            const tail = str.slice(idx + 1);
            if (tail === '' || /^[ \t]*$/.test(tail) || /^[ \t]+#.*$/.test(tail)) {
                return str.slice(1, idx);
            }
            return null;
        }
        idx += 1;
    }
    return null;
}

/**
 * Count Unicode code points (matching UTF-8 character counts used by build-codex-skills.sh).
 * @param {string} str
 * @returns {number}
 */
function codePointLength(str) {
    return Array.from(str).length;
}

/**
 * Trim only YAML horizontal whitespace (ASCII space and tab), preserving Unicode
 * characters such as U+00A0 non-breaking space that are valid scalar content.
 * @param {string} str
 * @returns {string}
 */
function trimYamlHorizontal(str) {
    return str.replace(/^[ \t]+|[ \t]+$/g, '');
}

/**
 * Trim trailing YAML horizontal whitespace (ASCII space and tab) only.
 * @param {string} str
 * @returns {string}
 */
function trimYamlHorizontalEnd(str) {
    return str.replace(/[ \t]+$/, '');
}

/**
 * Extract the raw YAML frontmatter text between leading `---\n` and `\n---\n`,
 * preserving the trailing newline so final block scalars keep YAML chomping semantics.
 * @param {string} raw
 * @returns {string | null}
 */
function extractFrontmatterText(raw) {
    const normalized = raw.replace(/\r\n/g, '\n');
    if (!normalized.startsWith('---\n')) {
        return null;
    }
    const endIdx = normalized.indexOf('\n---\n', 4);
    if (endIdx === -1) {
        return null;
    }
    return normalized.slice(4, endIdx + 1);
}

const HAS_PYYAML = (() => {
    const probe = spawnSync('python3', ['-c', 'import yaml'], {
        encoding: 'utf8',
        env: { ...process.env, PYTHONDONTWRITEBYTECODE: '1' },
    });
    return probe.status === 0;
})();

const PYYAML_BATCH_SCRIPT = [
    'import json, sys, yaml',
    'items = json.load(sys.stdin)',
    'out = []',
    'for raw in items:',
    '    try:',
    '        data = yaml.safe_load(raw)',
    '    except Exception:',
    '        out.append(None)',
    '        continue',
    '    if not isinstance(data, dict):',
    '        out.append(None)',
    '        continue',
    '    name = data.get("name")',
    '    desc = data.get("description")',
    '    dmi = data.get("disable-model-invocation")',
    '    dmi_ok = False',
    '    if dmi is True:',
    '        node = yaml.compose(raw, Loader=yaml.SafeLoader)',
    '        if isinstance(node, yaml.MappingNode):',
    '            for k_node, v_node in node.value:',
    '                if isinstance(k_node, yaml.ScalarNode) and k_node.value == "disable-model-invocation":',
    '                    dmi_ok = isinstance(v_node, yaml.ScalarNode) and v_node.style is None and v_node.value in ("true", "True", "TRUE")',
    '    if not isinstance(name, str) or not isinstance(desc, str):',
    '        out.append(None)',
    '        continue',
    '    out.append({"name": name, "description": desc, "disableModelInvocation": dmi_ok})',
    'json.dump(out, sys.stdout)',
].join('\n');

/**
 * Parse a batch of YAML frontmatter strings via PyYAML in one Python invocation.
 * Throws if PyYAML execution fails after HAS_PYYAML was confirmed.
 * @param {string[]} frontmatters
 * @param {{ spawnFn?: typeof spawnSync }} [opts]
 * @returns {Array<{ name: string, description: string } | null>}
 */
export function parseFrontmattersWithPyYaml(frontmatters, opts = {}) {
    if (frontmatters.length === 0) {
        return [];
    }
    const spawnFn = opts.spawnFn || spawnSync;
    const res = spawnFn('python3', ['-c', PYYAML_BATCH_SCRIPT], {
        input: JSON.stringify(frontmatters),
        encoding: 'utf8',
        maxBuffer: 16 * 1024 * 1024,
        env: { ...process.env, PYTHONDONTWRITEBYTECODE: '1' },
    });
    if (res.error) {
        throw new Error(`PyYAML batch execution failed: ${res.error.message}`);
    }
    if (res.status !== 0 || !res.stdout) {
        throw new Error(`PyYAML batch parser exited ${res.status}: ${(res.stderr || '').trim() || 'no stdout'}`);
    }
    let parsed;
    try {
        parsed = JSON.parse(res.stdout);
    } catch (err) {
        throw new Error(`PyYAML batch parser emitted invalid JSON: ${err instanceof Error ? err.message : String(err)}`);
    }
    if (!Array.isArray(parsed) || parsed.length !== frontmatters.length) {
        throw new Error(`PyYAML batch parser returned ${Array.isArray(parsed) ? parsed.length : typeof parsed} items for ${frontmatters.length} inputs`);
    }
    return parsed;
}

/**
 * Parse a YAML block scalar starting at line `headerLineIdx` given `headerNoComment`.
 * Returns both the decoded scalar string and the last line index consumed.
 * @param {string[]} lines
 * @param {number} headerLineIdx
 * @param {string} headerNoComment
 * @param {number} [minIndent=0]
 * @returns {{ value: string, endIndex: number }}
 */
function parseYamlBlockScalar(lines, headerLineIdx, headerNoComment, minIndent = 0) {
    const folded = headerNoComment.startsWith('>');
    const chompStrip = headerNoComment.includes('-');
    const chompKeep = headerNoComment.includes('+');
    const explicitIndentMatch = headerNoComment.match(/(\d+)/);
    const explicitIndent = explicitIndentMatch ? minIndent + Number.parseInt(explicitIndentMatch[1], 10) : null;
    /** @type {Array<{ raw: string, spaceOnly: boolean }>} */
    const rawBlockLines = [];
    let baseIndent = explicitIndent;
    for (let j = headerLineIdx + 1; j < lines.length; j += 1) {
        const line = lines[j];
        if (/^[ ]*$/.test(line)) {
            rawBlockLines.push({ raw: line, spaceOnly: true });
            continue;
        }
        const indentMatch = line.match(/^([ ]+)/);
        if (!indentMatch || indentMatch[1].length <= minIndent) {
            break;
        }
        if (baseIndent === null) {
            baseIndent = indentMatch[1].length;
        }
        if (indentMatch[1].length < baseIndent) {
            break;
        }
        rawBlockLines.push({ raw: line, spaceOnly: false });
    }
    const endIndex = headerLineIdx + rawBlockLines.length;
    if (baseIndent === null) {
        return { value: chompKeep ? '\n'.repeat(rawBlockLines.length) : '', endIndex };
    }
    const effectiveIndent = baseIndent;
    /** @type {string[]} */
    const blockLines = rawBlockLines.map((entry) => {
        if (entry.spaceOnly && entry.raw.length <= effectiveIndent) {
            return '';
        }
        return entry.raw.slice(effectiveIndent);
    });
    let trailingBlanks = 0;
    while (blockLines.length > 0 && blockLines[blockLines.length - 1] === '') {
        blockLines.pop();
        trailingBlanks += 1;
    }
    if (blockLines.length === 0) {
        return { value: chompKeep ? '\n'.repeat(trailingBlanks) : '', endIndex };
    }
    let joined;
    if (folded) {
        const parts = [];
        let blankRun = 0;
        let prevMoreIndented = false;
        for (let k = 0; k < blockLines.length; k += 1) {
            const cur = blockLines[k];
            if (cur === '') {
                blankRun += 1;
            } else {
                const curMoreIndented = /^[ \t]/.test(cur);
                if (parts.length === 0) {
                    if (blankRun > 0) {
                        parts.push('\n'.repeat(blankRun));
                    }
                } else if (prevMoreIndented || curMoreIndented) {
                    parts.push('\n'.repeat(blankRun + 1));
                } else if (blankRun > 0) {
                    parts.push('\n'.repeat(blankRun));
                } else {
                    parts.push(' ');
                }
                blankRun = 0;
                prevMoreIndented = curMoreIndented;
                parts.push(cur);
            }
        }
        joined = parts.join('');
    } else {
        joined = blockLines.join('\n');
    }
    if (chompStrip) {
        return { value: joined, endIndex };
    }
    if (chompKeep) {
        return { value: `${joined}\n${'\n'.repeat(trailingBlanks)}`, endIndex };
    }
    return { value: `${joined}\n`, endIndex };
}

/**
 * Parse a column-0 top-level YAML mapping key (`plain:`, `"quoted":`, or `'quoted':`).
 * Returns null if the line is not a valid top-level mapping entry.
 * @param {string} line
 * @returns {{ key: string, rest: string } | null}
 */
function parseTopLevelMappingKey(line) {
    if (/^[ \t]/.test(line)) {
        return null;
    }
    if (line.startsWith('"')) {
        const m = line.match(/^"((?:[^"\\]|\\.)*)"[ \t]*:(?:[ \t]+(.*)|[ \t]*)$/);
        if (!m) {
            return null;
        }
        const key = decodeYamlDoubleQuoted(m[1]);
        if (key === null) {
            return null;
        }
        return { key, rest: m[2] ?? '' };
    }
    if (line.startsWith("'")) {
        const m = line.match(/^'((?:[^']|'')*)'[ \t]*:(?:[ \t]+(.*)|[ \t]*)$/);
        if (!m) {
            return null;
        }
        return { key: m[1].replace(/''/g, "'"), rest: m[2] ?? '' };
    }
    for (let k = 0; k < line.length; k += 1) {
        const ch = line[k];
        if (ch === '#' && (k === 0 || line[k - 1] === ' ' || line[k - 1] === '\t')) {
            return null;
        }
        if (ch === ':' && (k + 1 === line.length || line[k + 1] === ' ' || line[k + 1] === '\t')) {
            const key = trimYamlHorizontalEnd(line.slice(0, k));
            if (!key) {
                return null;
            }
            const after = line.slice(k + 1);
            return { key, rest: after.replace(/^[ \t]+/, '') };
        }
    }
    return null;
}

/**
 * Advance across a multiline quoted scalar or flow collection (`[...]` / `{...}`)
 * belonging to a non-tracked mapping entry so embedded `key: value` text is never
 * misidentified as a top-level mapping key. Returns the last consumed line index,
 * or -1 if EOF or a document marker is reached before quotes/flow delimiters close.
 * @param {string[]} lines
 * @param {number} startIdx
 * @param {string} initialText
 * @returns {number}
 */
function consumeNonTrackedFlowOrQuote(lines, startIdx, initialText) {
    /** @type {'"' | "'" | null} */
    let quote = null;
    /** @type {Array<']' | '}'>} */
    const stack = [];
    let expectTokenStart = true;
    let completedTopValue = false;
    for (let j = startIdx; j < lines.length; j += 1) {
        const text = j === startIdx ? initialText : lines[j];
        if (j > startIdx && /^(?:---|\.\.\.)[ \t]*$/.test(text)) {
            return -1;
        }
        for (let k = 0; k < text.length; k += 1) {
            const ch = text[k];
            if (quote === '"') {
                if (ch === '\\') {
                    if (k + 1 >= text.length) {
                        break;
                    }
                    k += 1;
                } else if (ch === '"') {
                    quote = null;
                    expectTokenStart = false;
                    if (stack.length === 0) {
                        completedTopValue = true;
                    }
                }
            } else if (quote === "'") {
                if (ch === "'") {
                    if (text[k + 1] === "'") {
                        k += 1;
                    } else {
                        quote = null;
                        expectTokenStart = false;
                        if (stack.length === 0) {
                            completedTopValue = true;
                        }
                    }
                }
            } else {
                if (ch === '#' && (k === 0 || text[k - 1] === ' ' || text[k - 1] === '\t')) {
                    break;
                }
                if (ch === ' ' || ch === '\t') {
                    continue;
                }
                if (completedTopValue) {
                    return -1;
                }
                if (expectTokenStart && ch === '&') {
                    let end = k + 1;
                    while (end < text.length && !/[ \t,\[\]{}]/.test(text[end])) {
                        end += 1;
                    }
                    const anchorName = text.slice(k + 1, end);
                    if (!/^[0-9A-Za-z_-]+$/.test(anchorName)) {
                        return -1;
                    }
                    k = end - 1;
                    continue;
                }
                if (expectTokenStart && ch === '!') {
                    let end = k + 1;
                    while (end < text.length && !/[ \t,\[\]{}]/.test(text[end])) {
                        end += 1;
                    }
                    const tagTok = text.slice(k, end);
                    if (
                        tagTok !== '!'
                        && !/^!!(?:str|bool|int|float|null|timestamp|binary|seq|map|set|omap|pairs|merge|value)$/.test(tagTok)
                    ) {
                        return -1;
                    }
                    k = end - 1;
                    continue;
                }
                if (expectTokenStart && (ch === '"' || ch === "'")) {
                    quote = ch;
                    expectTokenStart = false;
                } else if (ch === '[') {
                    stack.push(']');
                    expectTokenStart = true;
                } else if (ch === '{') {
                    stack.push('}');
                    expectTokenStart = true;
                } else if (ch === ']' || ch === '}') {
                    if (stack.length === 0 || stack[stack.length - 1] !== ch) {
                        return -1;
                    }
                    stack.pop();
                    expectTokenStart = false;
                    if (stack.length === 0) {
                        completedTopValue = true;
                    }
                } else if (ch === ',') {
                    expectTokenStart = true;
                } else if (
                    ch === ':'
                    && (
                        k + 1 >= text.length
                        || /[ \t,\[\]{}]/.test(text[k + 1])
                        || (stack.length > 0 && stack[stack.length - 1] === '}' && /["']/.test(text[k + 1]))
                    )
                ) {
                    expectTokenStart = true;
                } else {
                    expectTokenStart = false;
                }
            }
        }
        if (quote === null && stack.length === 0) {
            return j;
        }
    }
    return -1;
}

/**
 * Scan a single physical line of an open YAML quoted scalar in O(line.length).
 * Returns 'open' if the scalar continues, 'closed' if validly terminated (with
 * optional horizontal whitespace or `# comment`), or 'invalid' on bad trailing text.
 * @param {string} line
 * @param {'"' | "'"} quoteChar
 * @param {number} startIdx
 * @returns {'open' | 'closed' | 'invalid'}
 */
function scanQuotedLine(line, quoteChar, startIdx) {
    let idx = startIdx;
    while (idx < line.length) {
        const ch = line[idx];
        if (quoteChar === '"') {
            if (ch === '\\') {
                if (idx + 1 >= line.length) {
                    return 'open';
                }
                idx += 2;
                continue;
            }
            if (ch === '"') {
                const tail = line.slice(idx + 1);
                return (tail === '' || /^[ \t]*$/.test(tail) || /^[ \t]+#.*$/.test(tail)) ? 'closed' : 'invalid';
            }
        } else if (ch === "'") {
            if (line[idx + 1] === "'") {
                idx += 2;
                continue;
            }
            const tail = line.slice(idx + 1);
            return (tail === '' || /^[ \t]*$/.test(tail) || /^[ \t]+#.*$/.test(tail)) ? 'closed' : 'invalid';
        }
        idx += 1;
    }
    return 'open';
}

const SAFE_YAML_TAG_RE = /^!!(?:str|bool|int|float|null|timestamp|binary|seq|map|set|omap|pairs|merge|value)$/;

/**
 * Strip at most one YAML `&anchor` (PyYAML `[0-9A-Za-z_-]+`) and at most one safe
 * `!` / `!!...` tag from the start of a value. Returns null on duplicate properties,
 * invalid anchor names, or unsupported custom tags (matching PyYAML 6.0.3 SafeLoader).
 * @param {string} str
 * @param {boolean} allowSafeTags
 * @param {{ seenAnchor?: boolean, seenTag?: boolean }} [prior]
 * @returns {{ text: string, seenAnchor: boolean, seenTag: boolean } | null}
 */
function stripYamlNodeProperties(str, allowSafeTags, prior = {}) {
    let cur = str;
    let seenAnchor = Boolean(prior.seenAnchor);
    let seenTag = Boolean(prior.seenTag);
    while (cur.startsWith('&') || cur.startsWith('!')) {
        const m = cur.match(/^([&!][^ \t,\[\]{}]*)(?:[ \t]+(.*)|[ \t]*)$/);
        if (!m) {
            return null;
        }
        const prop = m[1];
        if (prop.startsWith('&')) {
            if (seenAnchor || !/^&[0-9A-Za-z_-]+$/.test(prop)) {
                return null;
            }
            seenAnchor = true;
        } else {
            if (seenTag) {
                return null;
            }
            if (prop !== '!' && (!allowSafeTags || !SAFE_YAML_TAG_RE.test(prop))) {
                return null;
            }
            seenTag = true;
        }
        cur = trimYamlHorizontal(m[2] ?? '');
    }
    return { text: cur, seenAnchor, seenTag };
}

/**
 * Pure-JS fallback frontmatter parser used when PyYAML is unavailable (e.g. bare Windows).
 * Scans the top-level YAML mapping in a single pass so scalar boundaries for all keys
 * are respected before applying last-key-wins duplicate semantics.
 * @param {string} raw
 * @returns {{ name: string, description: string, disableModelInvocation: boolean, frontmatter: string } | null}
 */
export function parseSkillFrontmatterJs(raw) {
    const frontmatter = extractFrontmatterText(raw);
    if (frontmatter === null) {
        return null;
    }
    const lines = (frontmatter.endsWith('\n') ? frontmatter.slice(0, -1) : frontmatter).split('\n');
    const TRACKED_KEYS = new Set(['name', 'description', 'disable-model-invocation']);
    /** @type {Map<string, { value: string, kind: 'plain' | 'quoted' | 'block' }>} */
    const entries = new Map();

    for (let i = 0; i < lines.length; i += 1) {
        const rawLine = lines[i];
        if (/^[ \t]*$/.test(rawLine) || /^[ \t]*#/.test(rawLine)) {
            continue;
        }

        // Indented nested mapping/sequence lines or column-0 sequence items under a preceding
        // non-tracked key: track nested block scalars, multiline quotes, flow collections,
        // and next-line values so embedded `description: ...` text never acts as a top-level key.
        if (/^[ \t]/.test(rawLine) || /^-(?:[ \t]|$)/.test(rawLine)) {
            const baseIndent = rawLine.match(/^([ ]*)/)?.[1].length ?? 0;
            let blockMinIndent = baseIndent;
            let keyIndent = baseIndent;
            let rhs = trimYamlHorizontal(rawLine);
            let hadNestedStructure = false;
            while (/^-(?:[ \t]|$)/.test(rhs)) {
                hadNestedStructure = true;
                blockMinIndent = keyIndent;
                const afterDash = rhs.slice(1);
                const wsMatch = afterDash.match(/^([ \t]*)/);
                keyIndent += 1 + (wsMatch ? wsMatch[1].length : 0);
                rhs = trimYamlHorizontal(afterDash);
            }
            if (rhs && !rhs.startsWith('"') && !rhs.startsWith("'") && !rhs.startsWith('[') && !rhs.startsWith('{')) {
                const nestedKey = parseTopLevelMappingKey(rhs);
                if (nestedKey) {
                    hadNestedStructure = true;
                    blockMinIndent = keyIndent;
                    rhs = trimYamlHorizontal(nestedKey.rest);
                }
            }
            const rhsProps = stripYamlNodeProperties(rhs, true);
            if (rhsProps === null) {
                return null;
            }
            rhs = rhsProps.text;
            const nestedHeader = trimYamlHorizontalEnd(rhs.replace(/[ \t]+#.*$/, ''));
            if (nestedHeader.startsWith('|') || nestedHeader.startsWith('>')) {
                if (!/^[>|](?:[+-]?[1-9]?|[1-9]?[+-]?)$/.test(nestedHeader)) {
                    return null;
                }
                const blockRes = parseYamlBlockScalar(lines, i, nestedHeader, blockMinIndent);
                i = blockRes.endIndex;
                continue;
            }
            if (rhs.startsWith('"') || rhs.startsWith("'") || rhs.startsWith('[') || rhs.startsWith('{')) {
                const endIdx = consumeNonTrackedFlowOrQuote(lines, i, rhs);
                if (endIdx === -1) {
                    return null;
                }
                i = endIdx;
                continue;
            }
            // Empty value on a nested mapping key or sequence item (`  sub:` or `-`): check
            // whether the next indented line starts a standalone block/quoted/flow/plain scalar
            // relative to `blockMinIndent` (preserving parent indentation for `|2` and plain context).
            if (hadNestedStructure && (rhs === '' || rhs.startsWith('#'))) {
                let consumedTo = i;
                let inPlain = false;
                let childPropsState = { seenAnchor: rhsProps.seenAnchor, seenTag: rhsProps.seenTag };
                for (let j = i + 1; j < lines.length; j += 1) {
                    const nextLine = lines[j];
                    if (/^[ \t]*$/.test(nextLine)) {
                        continue;
                    }
                    if (!inPlain && /^[ \t]*#/.test(nextLine)) {
                        continue;
                    }
                    const nextIndent = nextLine.match(/^([ ]*)/)?.[1].length ?? 0;
                    if (nextIndent <= blockMinIndent) {
                        break;
                    }
                    const nextTrimmed = trimYamlHorizontal(nextLine);
                    if (inPlain && nextTrimmed.startsWith('#')) {
                        break;
                    }
                    if (!inPlain) {
                        if (/^-(?:[ \t]|$)/.test(nextTrimmed)) {
                            break;
                        }
                        const childProps = stripYamlNodeProperties(nextTrimmed, true, childPropsState);
                        if (childProps === null) {
                            return null;
                        }
                        const strippedChild = childProps.text;
                        if (strippedChild === '' || strippedChild.startsWith('#')) {
                            childPropsState = { seenAnchor: childProps.seenAnchor, seenTag: childProps.seenTag };
                            consumedTo = j;
                            continue;
                        }
                        if (parseTopLevelMappingKey(strippedChild) !== null) {
                            break;
                        }
                        const childHeader = trimYamlHorizontalEnd(strippedChild.replace(/[ \t]+#.*$/, ''));
                        if (childHeader.startsWith('|') || childHeader.startsWith('>')) {
                            if (!/^[>|](?:[+-]?[1-9]?|[1-9]?[+-]?)$/.test(childHeader)) {
                                return null;
                            }
                            const blockRes = parseYamlBlockScalar(lines, j, childHeader, blockMinIndent);
                            consumedTo = blockRes.endIndex;
                            break;
                        }
                        if (
                            strippedChild.startsWith('"')
                            || strippedChild.startsWith("'")
                            || strippedChild.startsWith('[')
                            || strippedChild.startsWith('{')
                        ) {
                            const endIdx = consumeNonTrackedFlowOrQuote(lines, j, strippedChild);
                            if (endIdx === -1) {
                                return null;
                            }
                            consumedTo = endIdx;
                            break;
                        }
                        inPlain = true;
                        consumedTo = j;
                        if (/[ \t]+#/.test(strippedChild)) {
                            break;
                        }
                    } else {
                        const plainPart = trimYamlHorizontalEnd(nextTrimmed.replace(/[ \t]+#.*$/, ''));
                        if (/:(?:[ \t]|$)/.test(plainPart)) {
                            return null;
                        }
                        consumedTo = j;
                        if (plainPart.length !== nextTrimmed.length) {
                            break;
                        }
                    }
                }
                i = consumedTo;
            } else if (hadNestedStructure && rhs !== '' && !/[ \t]+#/.test(rhs)) {
                // Inline plain scalar on a nested mapping key or sequence item (`  sub: text` or
                // `- text`): consume deeper-indented plain continuations while rejecting `: `
                // mapping separators inside plain scalars (matching PyYAML ScannerError).
                let consumedTo = i;
                for (let j = i + 1; j < lines.length; j += 1) {
                    const nextLine = lines[j];
                    if (/^[ \t]*$/.test(nextLine)) {
                        continue;
                    }
                    const nextIndent = nextLine.match(/^([ ]*)/)?.[1].length ?? 0;
                    if (nextIndent <= blockMinIndent) {
                        break;
                    }
                    const nextTrimmed = trimYamlHorizontal(nextLine);
                    if (nextTrimmed.startsWith('#')) {
                        break;
                    }
                    const plainPart = trimYamlHorizontalEnd(nextTrimmed.replace(/[ \t]+#.*$/, ''));
                    if (/:(?:[ \t]|$)/.test(plainPart)) {
                        return null;
                    }
                    consumedTo = j;
                    if (plainPart.length !== nextTrimmed.length) {
                        break;
                    }
                }
                i = consumedTo;
            }
            continue;
        }

        const parsedKey = parseTopLevelMappingKey(rawLine);
        if (!parsedKey) {
            return null;
        }
        const { key } = parsedKey;
        const tracked = TRACKED_KEYS.has(key);
        const rawRest = trimYamlHorizontal(parsedKey.rest);
        const restProps = stripYamlNodeProperties(rawRest, !tracked);
        if (restProps === null) {
            return null;
        }
        const rest = restProps.text;
        let topPropsState = { seenAnchor: restProps.seenAnchor, seenTag: restProps.seenTag };
        const headerNoComment = trimYamlHorizontalEnd(rest.replace(/[ \t]+#.*$/, ''));

        if (headerNoComment.startsWith('|') || headerNoComment.startsWith('>')) {
            if (!/^[>|](?:[+-]?[1-9]?|[1-9]?[+-]?)$/.test(headerNoComment)) {
                return null;
            }
            const blockRes = parseYamlBlockScalar(lines, i, headerNoComment);
            i = blockRes.endIndex;
            if (tracked) {
                entries.set(key, { value: blockRes.value, kind: 'block' });
            }
            continue;
        }

        // Flow collections (`[...]` / `{...}`) on non-tracked keys may span column-0 lines.
        if (!tracked && (rest.startsWith('[') || rest.startsWith('{'))) {
            const endIdx = consumeNonTrackedFlowOrQuote(lines, i, rest);
            if (endIdx === -1) {
                return null;
            }
            i = endIdx;
            continue;
        }

        let val = rest;
        let quotedDouble = val.startsWith('"');
        let quotedSingle = val.startsWith("'");
        /** @type {string[]} */
        const quotedParts = [];
        let quoteState = /** @type {'open' | 'closed' | 'invalid'} */ ('open');
        let prevEndedWithEscapedNewline = false;
        if (quotedDouble || quotedSingle) {
            const qChar = quotedDouble ? '"' : "'";
            quoteState = scanQuotedLine(val, qChar, 1);
            if (quoteState === 'invalid') {
                return null;
            }
            quotedParts.push(val);
            prevEndedWithEscapedNewline = quotedDouble && endsWithEscapedNewline(val);
        } else {
            val = trimYamlHorizontalEnd(val.replace(/(?:^|[ \t]+)#.*$/, ''));
        }
        let consumedTo = i;
        let parsedSpecial = false;
        if (!(quotedDouble || quotedSingle) || quoteState === 'open') {
            let blankRun = 0;
            for (let j = i + 1; j < lines.length; j += 1) {
                const line = lines[j];
                if (/^[ \t]*$/.test(line)) {
                    blankRun += 1;
                    continue;
                }
                if (!quotedDouble && !quotedSingle && val === '' && /^[ \t]*#/.test(line)) {
                    blankRun = 0;
                    continue;
                }
                if ((quotedDouble || quotedSingle) && /^(?:---|\.\.\.)[ \t]*$/.test(line)) {
                    return null;
                }
                if (!quotedDouble && !quotedSingle && !/^[ \t]+/.test(line)) {
                    break;
                }
                const trimmed = trimYamlHorizontal(line);
                if (!quotedDouble && !quotedSingle && trimmed.startsWith('#')) {
                    break;
                }
                if (val === '' && !quotedDouble && !quotedSingle) {
                    if (!tracked && /^-(?:[ \t]|$)/.test(trimmed)) {
                        break;
                    }
                    const nextProps = stripYamlNodeProperties(trimmed, !tracked, topPropsState);
                    if (nextProps === null) {
                        return null;
                    }
                    const strippedNext = nextProps.text;
                    if (strippedNext === '' || strippedNext.startsWith('#')) {
                        topPropsState = { seenAnchor: nextProps.seenAnchor, seenTag: nextProps.seenTag };
                        consumedTo = j;
                        blankRun = 0;
                        continue;
                    }
                    // Delegate nested mapping entries (`sub: ...`) to the outer indented branch,
                    // checking AFTER stripping `&anchor` so `&n "hello: there` is parsed as a quote.
                    if (!tracked && parseTopLevelMappingKey(strippedNext) !== null) {
                        break;
                    }
                    consumedTo = j;
                    const nextHeader = trimYamlHorizontalEnd(strippedNext.replace(/[ \t]+#.*$/, ''));
                    if (nextHeader.startsWith('|') || nextHeader.startsWith('>')) {
                        if (!/^[>|](?:[+-]?[1-9]?|[1-9]?[+-]?)$/.test(nextHeader)) {
                            return null;
                        }
                        const blockRes = parseYamlBlockScalar(lines, j, nextHeader, 0);
                        consumedTo = blockRes.endIndex;
                        if (tracked) {
                            entries.set(key, { value: blockRes.value, kind: 'block' });
                        }
                        parsedSpecial = true;
                        break;
                    }
                    if (!tracked && (strippedNext.startsWith('[') || strippedNext.startsWith('{'))) {
                        const endIdx = consumeNonTrackedFlowOrQuote(lines, j, strippedNext);
                        if (endIdx === -1) {
                            return null;
                        }
                        consumedTo = endIdx;
                        parsedSpecial = true;
                        break;
                    }
                    val = strippedNext;
                    quotedDouble = val.startsWith('"');
                    quotedSingle = val.startsWith("'");
                    if (quotedDouble || quotedSingle) {
                        const qChar = quotedDouble ? '"' : "'";
                        quoteState = scanQuotedLine(val, qChar, 1);
                        if (quoteState === 'invalid') {
                            return null;
                        }
                        quotedParts.push(val);
                        prevEndedWithEscapedNewline = quotedDouble && endsWithEscapedNewline(val);
                        if (quoteState === 'closed') {
                            break;
                        }
                    } else {
                        val = trimYamlHorizontalEnd(val.replace(/(?:^|[ \t]+)#.*$/, ''));
                    }
                } else if (quotedDouble || quotedSingle) {
                    consumedTo = j;
                    const qChar = quotedDouble ? '"' : "'";
                    quoteState = scanQuotedLine(trimmed, qChar, 0);
                    if (quoteState === 'invalid') {
                        return null;
                    }
                    if (quotedDouble && prevEndedWithEscapedNewline) {
                        const lastIdx = quotedParts.length - 1;
                        quotedParts[lastIdx] = quotedParts[lastIdx].slice(0, -1);
                        if (blankRun > 0) {
                            quotedParts.push('\n'.repeat(blankRun));
                        }
                        quotedParts.push(trimmed);
                    } else {
                        quotedParts.push(blankRun > 0 ? '\n'.repeat(blankRun) : ' ');
                        quotedParts.push(trimmed);
                    }
                    prevEndedWithEscapedNewline = quotedDouble && endsWithEscapedNewline(trimmed);
                    if (quoteState === 'closed') {
                        break;
                    }
                } else {
                    consumedTo = j;
                    const plainPart = trimYamlHorizontalEnd(trimmed.replace(/[ \t]+#.*$/, ''));
                    if (/:(?:[ \t]|$)/.test(plainPart)) {
                        return null;
                    }
                    const hadComment = plainPart.length !== trimmed.length;
                    if (plainPart) {
                        val = `${val}${blankRun > 0 ? '\n'.repeat(blankRun) : ' '}${plainPart}`;
                    }
                    if (hadComment) {
                        break;
                    }
                }
                blankRun = 0;
            }
        }
        i = consumedTo;
        if (parsedSpecial) {
            continue;
        }
        if (quotedDouble) {
            if (quoteState !== 'closed') {
                return null;
            }
            const joinedQuoted = quotedParts.join('');
            const inner = extractClosedQuotedScalar(joinedQuoted, '"');
            if (inner === null) {
                return null;
            }
            const decoded = decodeYamlDoubleQuoted(inner);
            if (decoded === null) {
                return null;
            }
            if (tracked) {
                entries.set(key, { value: decoded, kind: 'quoted' });
            }
            continue;
        }
        if (quotedSingle) {
            if (quoteState !== 'closed') {
                return null;
            }
            const joinedQuoted = quotedParts.join('');
            const inner = extractClosedQuotedScalar(joinedQuoted, "'");
            if (inner === null) {
                return null;
            }
            if (tracked) {
                entries.set(key, { value: inner.replace(/''/g, "'"), kind: 'quoted' });
            }
            continue;
        }
        if (tracked) {
            entries.set(key, { value: val, kind: 'plain' });
        }
    }

    const nameRaw = entries.get('name') ?? null;
    const descRaw = entries.get('description') ?? null;
    if (nameRaw === null || descRaw === null) {
        return null;
    }
    if (nameRaw.kind === 'plain' && isYamlPlainNonString(nameRaw.value)) {
        return null;
    }
    if (descRaw.kind === 'plain' && isYamlPlainNonString(descRaw.value)) {
        return null;
    }
    const dmiRaw = entries.get('disable-model-invocation') ?? null;
    const disableModelInvocation = dmiRaw !== null
        && dmiRaw.kind === 'plain'
        && /^(?:true|True|TRUE)$/.test(dmiRaw.value);

    return {
        name: nameRaw.value,
        description: descRaw.value,
        disableModelInvocation,
        frontmatter,
    };
}

/**
 * Parse top-level YAML frontmatter scalars from a SKILL.md document, using
 * PyYAML when available and falling back to the zero-dep JS parser otherwise.
 * @param {string} raw
 * @returns {{ name: string, description: string, disableModelInvocation: boolean, frontmatter: string } | null}
 */
export function parseSkillFrontmatter(raw) {
    const frontmatter = extractFrontmatterText(raw);
    if (frontmatter === null) {
        return null;
    }
    if (HAS_PYYAML) {
        const entry = parseFrontmattersWithPyYaml([frontmatter])[0];
        return entry ? { ...entry, frontmatter } : null;
    }
    return parseSkillFrontmatterJs(raw);
}

/**
 * Validate a portable-skills directory tree against size, frontmatter, symlink,
 * and host-neutrality budgets. Throws AssertionError on any violation.
 * @param {string} portableDir
 * @param {string | null} codexDir
 * @returns {{ skillCount: number, fileCount: number, totalBytes: number }}
 */
export function assertPortableSkillsBudget(portableDir, codexDir) {
    /** @type {string[]} */
    const allFiles = [];
    /** @type {string[]} */
    const skillFiles = [];

    const walk = (dir) => {
        for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
            const abs = path.join(dir, entry.name);
            const st = fs.lstatSync(abs);
            const rel = path.relative(portableDir, abs).split(path.sep).join('/');
            assert.equal(st.isSymbolicLink(), false, `portable-skills must not contain symlinks: ${rel}`);
            if (st.isDirectory()) {
                walk(abs);
            } else if (st.isFile()) {
                allFiles.push(rel);
                if (entry.name === 'SKILL.md') {
                    skillFiles.push(rel);
                }
            }
        }
    };
    walk(portableDir);
    allFiles.sort();
    skillFiles.sort();

    if (codexDir !== null) {
        /** @type {string[]} */
        const codexSkills = [];
        const walkCodex = (dir) => {
            for (const entry of fs.readdirSync(dir, { withFileTypes: true })) {
                const abs = path.join(dir, entry.name);
                const st = fs.lstatSync(abs);
                if (st.isDirectory()) {
                    walkCodex(abs);
                } else if (st.isFile() && entry.name === 'SKILL.md') {
                    codexSkills.push(path.relative(codexDir, abs).split(path.sep).join('/'));
                }
            }
        };
        walkCodex(codexDir);
        codexSkills.sort();
        assert.ok(skillFiles.length >= 50, `expected at least 50 portable skills, got ${skillFiles.length}`);
        assert.deepEqual(skillFiles, codexSkills, 'portable-skills/ must match codex-skills/ SKILL.md coverage 1:1');

        const portableBlocks = path.join(portableDir, 'blocks');
        assert.equal(fs.lstatSync(portableBlocks).isDirectory(), true, 'portable-skills/blocks/ must exist');
        assert.equal(
            fs.existsSync(path.join(portableBlocks, 'portable-host-adapter.md')),
            true,
            'portable-skills/blocks/portable-host-adapter.md must exist',
        );
        assert.equal(
            fs.existsSync(path.join(portableBlocks, 'codex-host-adapter.md')),
            false,
            'portable-skills/blocks/ must not leak codex-host-adapter.md',
        );
    }

    let totalBytes = 0;
    /** @type {Array<{ rel: string, raw: string, frontmatter: string }>} */
    const skillDocs = [];
    for (const rel of allFiles) {
        const abs = path.join(portableDir, ...rel.split('/'));
        assert.equal(
            rel.endsWith('/agents/openai.yaml') || rel === 'agents/openai.yaml',
            false,
            `portable-skills/${rel} must not include Codex-only agents/openai.yaml`,
        );

        const rawBuf = fs.readFileSync(abs);
        totalBytes += rawBuf.length;
        assert.ok(
            rawBuf.length <= MAX_SINGLE_PORTABLE_FILE_BYTES,
            `portable-skills/${rel} is ${rawBuf.length} bytes (max ${MAX_SINGLE_PORTABLE_FILE_BYTES})`,
        );

        const raw = rawBuf.toString('utf8');
        assert.equal(
            raw.includes('codex-skills/'),
            false,
            `portable-skills/${rel} must not leak codex-skills/ paths`,
        );
        assert.equal(
            HOST_ROOT_VAR_RE.test(stripPortableRootFallbacks(raw)),
            false,
            `portable-skills/${rel} must not contain a direct $CLAUDE_PLUGIN_ROOT or $CODEX_PLUGIN_ROOT dependency without OCTO_ROOT fallback`,
        );
        assert.equal(
            raw.includes('hooks/claude-hooks.json'),
            false,
            `portable-skills/${rel} must not depend on hooks/claude-hooks.json`,
        );

        if (rel.endsWith('/SKILL.md') || rel === 'SKILL.md') {
            const frontmatter = extractFrontmatterText(raw);
            assert.notEqual(frontmatter, null, `portable-skills/${rel} must start with valid YAML frontmatter`);
            skillDocs.push({ rel, raw, frontmatter: /** @type {string} */ (frontmatter) });
        }
    }

    const pyBatch = HAS_PYYAML
        ? parseFrontmattersWithPyYaml(skillDocs.map((d) => d.frontmatter))
        : null;
    for (let idx = 0; idx < skillDocs.length; idx += 1) {
        const { rel, raw, frontmatter } = skillDocs[idx];
        const parsed = pyBatch !== null
            ? (pyBatch[idx] ? { ...pyBatch[idx], frontmatter } : null)
            : parseSkillFrontmatterJs(raw);
        assert.ok(parsed, `portable-skills/${rel} must start with valid YAML frontmatter`);
        const nameLen = codePointLength(parsed.name);
        const descLen = codePointLength(parsed.description);
        assert.ok(
            nameLen > 0 && nameLen <= MAX_SKILL_NAME_CHARS,
            `portable-skills/${rel} frontmatter name length invalid: ${nameLen}`,
        );
        assert.match(parsed.name, /^[a-zA-Z0-9_-]+$/, `portable-skills/${rel} name must stay Agent-Skills portable`);
        assert.ok(
            descLen > 0 && descLen <= MAX_SKILL_DESCRIPTION_CHARS,
            `portable-skills/${rel} description length ${descLen} exceeds limit (1..${MAX_SKILL_DESCRIPTION_CHARS})`,
        );
        assert.equal(
            parsed.disableModelInvocation,
            true,
            `portable-skills/${rel} frontmatter must keep disable-model-invocation: true for explicit-only activation`,
        );
        assert.equal(
            parsed.frontmatter.includes('allow_implicit_invocation'),
            false,
            `portable-skills/${rel} frontmatter must not leak Codex-only allow_implicit_invocation`,
        );
    }

    assert.ok(
        totalBytes <= MAX_TOTAL_PORTABLE_SKILLS_BYTES,
        `portable-skills/ total size is ${totalBytes} bytes (max ${MAX_TOTAL_PORTABLE_SKILLS_BYTES})`,
    );

    return { skillCount: skillFiles.length, fileCount: allFiles.length, totalBytes };
}

test('portable/OCTOPUS.md stays within line and byte budgets, stays host-neutral, and matches synced adapter copies', () => {
    const portablePath = path.join(ROOT, 'portable', 'OCTOPUS.md');
    const rawBuf = fs.readFileSync(portablePath);
    const raw = rawBuf.toString('utf8');

    assert.equal(/\r(?!\n)/.test(raw), false, 'portable/OCTOPUS.md must not contain bare CR line endings');
    assert.ok(rawBuf.length > 200, `portable/OCTOPUS.md looks unexpectedly small (${rawBuf.length} bytes)`);
    assert.ok(
        rawBuf.length <= MAX_PORTABLE_INSTRUCTIONS_BYTES,
        `portable/OCTOPUS.md is ${rawBuf.length} bytes (max ${MAX_PORTABLE_INSTRUCTIONS_BYTES})`,
    );

    const normalized = raw.replace(/\r\n/g, '\n');
    const lines = normalized.endsWith('\n') ? normalized.slice(0, -1).split('\n') : normalized.split('\n');
    assert.ok(
        lines.length <= MAX_PORTABLE_INSTRUCTIONS_LINES,
        `portable/OCTOPUS.md is ${lines.length} lines (max ${MAX_PORTABLE_INSTRUCTIONS_LINES})`,
    );

    assert.equal(normalized.startsWith('---\n'), false, 'portable/OCTOPUS.md must not depend on YAML frontmatter');
    assert.ok(normalized.includes('<OCTOPUS_ROOT>'), 'portable/OCTOPUS.md must contain <OCTOPUS_ROOT> placeholder');
    assert.match(normalized, /Stay dormant until the user explicitly asks/i, 'portable/OCTOPUS.md must state explicit-only activation');
    for (const forbidden of [
        'CLAUDE_PLUGIN_ROOT',
        'CODEX_PLUGIN_ROOT',
        'disable-model-invocation',
        'allow_implicit_invocation',
        '/octo:',
        'hooks/claude-hooks.json',
    ]) {
        assert.equal(
            normalized.includes(forbidden),
            false,
            `portable/OCTOPUS.md must not include host-specific token: ${forbidden}`,
        );
    }

    for (const copyRel of ['adapters/gemini/OCTOPUS.md', 'adapters/devin/AGENTS.md']) {
        const copyBuf = fs.readFileSync(path.join(ROOT, ...copyRel.split('/')));
        assert.deepEqual(copyBuf, rawBuf, `${copyRel} must match portable/OCTOPUS.md byte-for-byte`);
    }
});

test('rendered Tier 3 rule block stays within marker and size budgets and quotes shell paths safely', () => {
    const portableMd = fs.readFileSync(path.join(ROOT, 'portable', 'OCTOPUS.md'), 'utf8');
    const sampleRoot = '/opt/claude-octopus';
    const block = renderRuleBlock(portableMd, sampleRoot);

    const check = parseAdapterMarkers(block);
    assert.equal(check.state, 'valid', check.reason || 'rendered block must have a valid marker pair');
    assert.ok(block.startsWith(`${ADAPTER_BEGIN_MARKER}\n`));
    assert.ok(block.endsWith(`${ADAPTER_END_MARKER}\n`));

    const lines = block.slice(0, -1).split('\n');
    assert.ok(
        lines.length <= MAX_RENDERED_RULE_LINES,
        `rendered Tier 3 rule block is ${lines.length} lines (max ${MAX_RENDERED_RULE_LINES})`,
    );
    const bytes = Buffer.byteLength(block, 'utf8');
    assert.ok(
        bytes <= MAX_RENDERED_RULE_BYTES,
        `rendered Tier 3 rule block is ${bytes} bytes (max ${MAX_RENDERED_RULE_BYTES})`,
    );
    assert.equal(block.includes('<OCTOPUS_ROOT>'), false, 'rendered block must resolve every <OCTOPUS_ROOT>');
    assert.ok(
        block.includes(`'${sampleRoot}/scripts/orchestrate.sh'`),
        'rendered block must single-quote shell command paths',
    );
});

test('portable-skills/ stays within size budgets, matches codex-skills/ coverage, and rejects folded-YAML, bare env var, and blocks/ budget violations', () => {
    const portableDir = path.join(ROOT, 'portable-skills');
    const codexDir = path.join(ROOT, 'codex-skills');
    const summary = assertPortableSkillsBudget(portableDir, codexDir);
    assert.ok(summary.fileCount > summary.skillCount, 'portable-skills/ budget must include blocks/ and supporting files');

    // Negative checks prove the budget validator actually fails on each violation class.
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-portable-budget-neg-'));
    try {
        // 1. Folded multiline YAML description exceeding 1,024 chars is rejected.
        const foldedDir = path.join(scratch, 'folded');
        fs.mkdirSync(path.join(foldedDir, 'demo-skill'), { recursive: true });
        const longDesc = `${'a'.repeat(520)}\n  ${'b'.repeat(510)}`;
        fs.writeFileSync(
            path.join(foldedDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: >-\n  ${longDesc}\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(foldedDir, null), /description length 1031 exceeds limit/);

        // 2. Direct bare $CLAUDE_PLUGIN_ROOT dependency without OCTO_ROOT fallback is rejected.
        const bareEnvDir = path.join(scratch, 'bare-env');
        fs.mkdirSync(path.join(bareEnvDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(bareEnvDir, 'demo-skill', 'SKILL.md'),
            '---\nname: demo-skill\ndescription: "Valid"\ndisable-model-invocation: true\n---\n\nRun "$CLAUDE_PLUGIN_ROOT/scripts/x.sh"\n',
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(bareEnvDir, null), /direct \$CLAUDE_PLUGIN_ROOT/);

        // 3. Oversized supporting file under blocks/ trips per-file and total byte budgets.
        const blocksDir = path.join(scratch, 'oversized-block');
        fs.mkdirSync(path.join(blocksDir, 'blocks'), { recursive: true });
        fs.writeFileSync(path.join(blocksDir, 'blocks', 'huge.md'), 'x'.repeat(MAX_SINGLE_PORTABLE_FILE_BYTES + 1), 'utf8');
        assert.throws(() => assertPortableSkillsBudget(blocksDir, null), /bytes \(max 65536\)/);

        // 4. Escaped double-quoted YAML description of 1024 decoded chars passes; 1025 decoded chars fails.
        const escapedOkDir = path.join(scratch, 'escaped-ok');
        fs.mkdirSync(path.join(escapedOkDir, 'demo-skill'), { recursive: true });
        const exact1024Escaped = `${'a'.repeat(1021)}\\"\\\\b`; // decodes to 1021 + '"' + '\' + 'b' = 1024 chars
        fs.writeFileSync(
            path.join(escapedOkDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: "${exact1024Escaped}"\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.doesNotThrow(() => assertPortableSkillsBudget(escapedOkDir, null));

        const escapedTooLongDir = path.join(scratch, 'escaped-too-long');
        fs.mkdirSync(path.join(escapedTooLongDir, 'demo-skill'), { recursive: true });
        const over1024Escaped = `${'a'.repeat(1022)}\\"\\\\b`; // decodes to 1025 chars
        fs.writeFileSync(
            path.join(escapedTooLongDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: "${over1024Escaped}"\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(escapedTooLongDir, null), /description length 1025 exceeds limit/);

        // 5. Clip/keep block scalars (`>`, `>+`, `|`, `|+`) count trailing newline (1024 chars + \n = 1025).
        for (const [idx, indicator] of ['>', '>+', '|', '|+'].entries()) {
            const blockDir = path.join(scratch, `block-${idx}`);
            fs.mkdirSync(path.join(blockDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(blockDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\ndescription: ${indicator}\n  ${'a'.repeat(1024)}\ndisable-model-invocation: true\n---\n\nBody.\n`,
                'utf8',
            );
            assert.throws(
                () => assertPortableSkillsBudget(blockDir, null),
                /description length 1025 exceeds limit/,
                `block indicator ${indicator} must include its trailing newline in length check`,
            );
        }

        // 6. Multiline double-quoted scalar containing a blank line is measured in full (1106 chars).
        const quotedBlankDir = path.join(scratch, 'quoted-blank');
        fs.mkdirSync(path.join(quotedBlankDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(quotedBlankDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: "prefix\n\n  ${'b'.repeat(1099)}"\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(quotedBlankDir, null), /description length 1106 exceeds limit/);

        // 7. Unrelated fallback expressions like ${OTHER:-$CLAUDE_PLUGIN_ROOT} are rejected for both Claude and Codex vars.
        for (const [idx, expr] of [
            '${OTHER:-$CLAUDE_PLUGIN_ROOT}',
            '${OTHER:-${CLAUDE_PLUGIN_ROOT}}',
            '${OTHER:-$CODEX_PLUGIN_ROOT}',
            '${OTHER:-${CODEX_PLUGIN_ROOT}}',
        ].entries()) {
            const otherFallbackDir = path.join(scratch, `other-fallback-${idx}`);
            fs.mkdirSync(path.join(otherFallbackDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(otherFallbackDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\ndescription: "Valid"\ndisable-model-invocation: true\n---\n\nRun "${expr}/scripts/x.sh"\n`,
                'utf8',
            );
            assert.throws(
                () => assertPortableSkillsBudget(otherFallbackDir, null),
                /direct \$CLAUDE_PLUGIN_ROOT/,
                `unrelated fallback ${expr} must be rejected`,
            );
        }

        // 8. Folded block scalar with blank line before a more-indented line preserves both newlines (1025 chars).
        const moreIndentedDir = path.join(scratch, 'folded-more-indented');
        fs.mkdirSync(path.join(moreIndentedDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(moreIndentedDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: >\n  ${'a'.repeat(1019)}\n\n    b\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(moreIndentedDir, null), /description length 1025 exceeds limit/);

        // 9. Unclosed quoted scalar fails closed instead of measuring only the opening fragment.
        const unclosedQuotedDir = path.join(scratch, 'unclosed-quoted');
        fs.mkdirSync(path.join(unclosedQuotedDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(unclosedQuotedDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: "Short\n\n  ${'x'.repeat(1025)}\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(unclosedQuotedDir, null), /valid YAML frontmatter/);

        // 10. Unicode supplementary characters count by code point (1023 ASCII + emoji = 1024 passes; 1024 + emoji = 1025 fails).
        const emojiOkDir = path.join(scratch, 'emoji-ok');
        fs.mkdirSync(path.join(emojiOkDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(emojiOkDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: "${'a'.repeat(1023)}😀"\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.doesNotThrow(() => assertPortableSkillsBudget(emojiOkDir, null));

        const emojiOverDir = path.join(scratch, 'emoji-over');
        fs.mkdirSync(path.join(emojiOverDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(emojiOverDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: "${'a'.repeat(1024)}😀"\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(emojiOverDir, null), /description length 1025 exceeds limit/);

        // 11. Space-only line wider than block indentation counts as more-indented content (1025 chars).
        const widerSpacesDir = path.join(scratch, 'folded-wider-spaces');
        fs.mkdirSync(path.join(widerSpacesDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(widerSpacesDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: >\n  ${'a'.repeat(1019)}\n    \n  b\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(widerSpacesDir, null), /description length 1025 exceeds limit/);

        // 12. Valid quoted descriptions with trailing YAML comments pass for both double and single quotes.
        for (const [idx, descLine] of [
            'description: "Short" # note',
            "description: 'Short' # note",
            'description: "Short \\"q\\"" # note',
            "description: 'Short ''q''' # note",
        ].entries()) {
            const commentDir = path.join(scratch, `quoted-comment-${idx}`);
            fs.mkdirSync(path.join(commentDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(commentDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\n${descLine}\ndisable-model-invocation: true\n---\n\nBody.\n`,
                'utf8',
            );
            assert.doesNotThrow(() => assertPortableSkillsBudget(commentDir, null), `${descLine} should pass`);
        }

        // 13. Empty space-only block description (`>` followed only by spaces) decodes to empty and fails.
        const emptyBlockDir = path.join(scratch, 'empty-space-block');
        fs.mkdirSync(path.join(emptyBlockDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(emptyBlockDir, 'demo-skill', 'SKILL.md'),
            '---\nname: demo-skill\ndescription: >\n    \ndisable-model-invocation: true\n---\n\nBody.\n',
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(emptyBlockDir, null), /description length 0 exceeds limit/);

        // 14. Leading comments (both indented and column-1) before a multiline scalar do not mask or truncate it.
        const leadingCommentDir = path.join(scratch, 'leading-comment-plain');
        fs.mkdirSync(path.join(leadingCommentDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(leadingCommentDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: # first\n  # second\n  ${'a'.repeat(1025)}\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(leadingCommentDir, null), /description length 1025 exceeds limit/);

        const col1CommentDir = path.join(scratch, 'col1-comment-valid');
        fs.mkdirSync(path.join(col1CommentDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(col1CommentDir, 'demo-skill', 'SKILL.md'),
            '---\nname: demo-skill\ndescription: # first\n# second\n  hello\ndisable-model-invocation: true\n---\n\nBody.\n',
            'utf8',
        );
        assert.doesNotThrow(() => assertPortableSkillsBudget(col1CommentDir, null));

        // 15. Indented block header (`|-`) after leading comments is decoded and rejected when over 1,024 chars.
        const commentBlockRaw = `---\nname: demo-skill\ndescription: # first\n# second\n  |-\n    #${'x'.repeat(1024)}\ndisable-model-invocation: true\n---\n\nBody.\n`;
        const commentBlockDir = path.join(scratch, 'comment-then-block');
        fs.mkdirSync(path.join(commentBlockDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(path.join(commentBlockDir, 'demo-skill', 'SKILL.md'), commentBlockRaw, 'utf8');
        assert.throws(() => assertPortableSkillsBudget(commentBlockDir, null), /description length 1025 exceeds limit/);
        assert.equal(parseSkillFrontmatterJs(commentBlockRaw)?.description.length, 1025);

        // 16. Leading non-breaking space (U+00A0) before `#` is scalar content, not a YAML comment.
        const nbspRaw = '---\nname: demo-skill\ndescription: # first\n  \u00a0#topic\n  hello\ndisable-model-invocation: true\n---\n\nBody.\n';
        const nbspDir = path.join(scratch, 'nbsp-plain');
        fs.mkdirSync(path.join(nbspDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(path.join(nbspDir, 'demo-skill', 'SKILL.md'), nbspRaw, 'utf8');
        assert.doesNotThrow(() => assertPortableSkillsBudget(nbspDir, null));
        assert.equal(parseSkillFrontmatterJs(nbspRaw)?.description, '\u00a0#topic hello');

        // 17. Final `description: |` right before closing `---` retains its trailing newline (1024 + \n = 1025).
        const finalBlockDir = path.join(scratch, 'final-block-field');
        fs.mkdirSync(path.join(finalBlockDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(finalBlockDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndisable-model-invocation: true\ndescription: |\n  ${'x'.repeat(1024)}\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(finalBlockDir, null), /description length 1025 exceeds limit/);

        // 18. Non-string plain scalars (null, booleans, binary/octal/hex/decimal numbers, dates),
        // PyYAML string scalars (`y`, `n`, `0o7`, `1e5`), missing keys, invalid block indicators,
        // unknown/out-of-range escapes, colon-free host expansions, and non-`true` disable-model-invocation fail closed.
        for (const nonStrVal of ['null', 'Null', 'NULL', '~', '', 'false', 'true', 'yes', 'on', '123', '0b101', '077', '0x1f', '1:20', '2026-12-13', '=', '<<', 'short: invalid', 'short:', 'short:\n\n  invalid', '- item', '-\n\n  invalid', '? key']) {
            const badDoc = `---\nname: demo-skill\ndescription: ${nonStrVal}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            assert.equal(parseSkillFrontmatter(badDoc), null, `unquoted ${JSON.stringify(nonStrVal)} must fail closed`);
            assert.equal(parseSkillFrontmatterJs(badDoc), null, `JS fallback unquoted ${JSON.stringify(nonStrVal)} must fail closed`);
        }
        for (const plainStrVal of ['y', 'Y', 'n', 'N', '0o7', '08', '1e5', '0:20', '2026-1-2', 'https://example.com', 'a:b']) {
            const strDoc = `---\nname: demo-skill\ndescription: ${plainStrVal}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            assert.equal(parseSkillFrontmatter(strDoc)?.description, plainStrVal, `PyYAML plain string ${plainStrVal} must stay a string`);
            assert.equal(parseSkillFrontmatterJs(strDoc)?.description, plainStrVal, `JS fallback plain string ${plainStrVal} must stay a string`);
        }
        for (const quotedStr of ['"null"', "'null'", '"~"', '"false"', "'false'", '"123"', '"short: valid"']) {
            const quotedDoc = `---\nname: demo-skill\ndescription: ${quotedStr}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            const expected = quotedStr.slice(1, -1);
            assert.equal(parseSkillFrontmatter(quotedDoc)?.description, expected, `quoted ${quotedStr} must stay a string`);
            assert.equal(parseSkillFrontmatterJs(quotedDoc)?.description, expected, `JS fallback quoted ${quotedStr} must stay a string`);
        }
        // Omitted name or omitted description fail closed in both parsers.
        for (const missingDoc of [
            '---\ndescription: "No name"\ndisable-model-invocation: true\n---\n\nBody.\n',
            '---\nname: demo-skill\ndisable-model-invocation: true\n---\n\nBody.\n',
        ]) {
            assert.equal(parseSkillFrontmatter(missingDoc), null);
            assert.equal(parseSkillFrontmatterJs(missingDoc), null);
        }
        // Invalid YAML block headers (`|0`, `>0`, `|10`, `|bad`) fail closed while valid `|2` passes.
        for (const badHeader of ['|0', '>0', '|10', '|bad']) {
            const badBlockDoc = `---\nname: demo-skill\ndescription: ${badHeader}\n  hi\ndisable-model-invocation: true\n---\n\nBody.\n`;
            assert.equal(parseSkillFrontmatter(badBlockDoc), null, `invalid block header ${badHeader} must fail closed`);
            assert.equal(parseSkillFrontmatterJs(badBlockDoc), null, `JS fallback invalid block header ${badHeader} must fail closed`);
        }
        const validIndentBlock = '---\nname: demo-skill\ndescription: |2\n  hi\ndisable-model-invocation: true\n---\n\nBody.\n';
        assert.equal(parseSkillFrontmatter(validIndentBlock)?.description, 'hi\n');
        assert.equal(parseSkillFrontmatterJs(validIndentBlock)?.description, 'hi\n');
        // Invalid double-quoted escapes (`\q`, short `\u12`, out-of-range `\U00110000`) fail closed while `\\` decodes cleanly.
        for (const badEsc of ['"\\q" # note', '"\\u12"', '"\\U00110000"']) {
            const badEscDoc = `---\nname: demo-skill\ndescription: ${badEsc}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            assert.equal(parseSkillFrontmatter(badEscDoc), null, `invalid escape ${badEsc} must fail closed`);
            assert.equal(parseSkillFrontmatterJs(badEscDoc), null, `JS fallback invalid escape ${badEsc} must fail closed`);
        }
        const litBackslashDoc = '---\nname: demo-skill\ndescription: "a\\\\b" # note\ndisable-model-invocation: true\n---\n\nBody.\n';
        assert.equal(parseSkillFrontmatter(litBackslashDoc)?.description, 'a\\b');
        assert.equal(parseSkillFrontmatterJs(litBackslashDoc)?.description, 'a\\b');
        // Colon-free parameter expansions like ${CLAUDE_PLUGIN_ROOT-} and ${CODEX_PLUGIN_ROOT-} are rejected.
        for (const [idx, expr] of ['${CLAUDE_PLUGIN_ROOT-}', '${CODEX_PLUGIN_ROOT-}'].entries()) {
            const noColonDir = path.join(scratch, `no-colon-${idx}`);
            fs.mkdirSync(path.join(noColonDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(noColonDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\ndescription: "Valid"\ndisable-model-invocation: true\n---\n\nRun "${expr}/scripts/x.sh"\n`,
                'utf8',
            );
            assert.throws(() => assertPortableSkillsBudget(noColonDir, null), /direct \$CLAUDE_PLUGIN_ROOT/);
        }
        // Multiline continuation (`true\n  extra`), quoted `"true"`, and YAML 1.1 `on`/`yes` spellings fail closed.
        for (const [idx, dmiVal] of ['true\n  extra', '"true"', 'on', 'yes'].entries()) {
            const badDmiDir = path.join(scratch, `bad-dmi-${idx}`);
            fs.mkdirSync(path.join(badDmiDir, 'demo-skill'), { recursive: true });
            fs.writeFileSync(
                path.join(badDmiDir, 'demo-skill', 'SKILL.md'),
                `---\nname: demo-skill\ndescription: "Valid"\ndisable-model-invocation: ${dmiVal}\n---\n\nBody.\n`,
                'utf8',
            );
            assert.throws(() => assertPortableSkillsBudget(badDmiDir, null), /disable-model-invocation: true/);
        }
        // Duplicate keys follow YAML/PyYAML last-key-wins semantics in both orders on both parser paths.
        const dupShortThenLongDir = path.join(scratch, 'dup-short-then-long');
        fs.mkdirSync(path.join(dupShortThenLongDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(dupShortThenLongDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: Short\ndescription: "${'a'.repeat(1025)}"\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(dupShortThenLongDir, null), /description length 1025 exceeds limit/);

        const dupLongThenShortDir = path.join(scratch, 'dup-long-then-short');
        fs.mkdirSync(path.join(dupLongThenShortDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(dupLongThenShortDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: "${'a'.repeat(1025)}"\ndescription: Short\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.doesNotThrow(() => assertPortableSkillsBudget(dupLongThenShortDir, null));

        // Sibling key with embedded colon (`description:fr: <1025 chars>`) does not overwrite `description`,
        // while a quoted duplicate key (`"description": ...`) does overwrite it under both parsers.
        const siblingColonRaw = `---\nname: demo-skill\ndescription: Short\ndescription:fr: ${'a'.repeat(1025)}\ndisable-model-invocation: true\n---\n\nBody.\n`;
        const siblingColonKeyDir = path.join(scratch, 'sibling-colon-key');
        fs.mkdirSync(path.join(siblingColonKeyDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(path.join(siblingColonKeyDir, 'demo-skill', 'SKILL.md'), siblingColonRaw, 'utf8');
        assert.doesNotThrow(() => assertPortableSkillsBudget(siblingColonKeyDir, null));
        assert.equal(parseSkillFrontmatter(siblingColonRaw)?.description, 'Short');
        assert.equal(parseSkillFrontmatterJs(siblingColonRaw)?.description, 'Short');

        const quotedDupKeyDir = path.join(scratch, 'quoted-dup-key');
        fs.mkdirSync(path.join(quotedDupKeyDir, 'demo-skill'), { recursive: true });
        fs.writeFileSync(
            path.join(quotedDupKeyDir, 'demo-skill', 'SKILL.md'),
            `---\nname: demo-skill\ndescription: Short\n"description": "${'a'.repeat(1025)}"\ndisable-model-invocation: true\n---\n\nBody.\n`,
            'utf8',
        );
        assert.throws(() => assertPortableSkillsBudget(quotedDupKeyDir, null), /description length 1025 exceeds limit/);

        // Key-like text inside another key's multiline quoted scalar (at column 0, single-quoted,
        // nested mapping, sequence item, or flow collection) must NOT overwrite an over-budget description.
        for (const [label, notesBlock] of [
            ['double-quoted-col0', 'notes: "hello\ndescription: Short\nend"'],
            ['single-quoted-col0', "notes: 'hello\ndescription: Short\nend'"],
            ['nested-quoted-col0', 'notes:\n  sub: "hello\ndescription: Short\nend"'],
            ['seq-quoted-col0', 'tags:\n- "hello\ndescription: Short\nend"'],
            ['seq-mapping-quoted-col0', 'tags:\n- text: "hello\ndescription: Short\nend"'],
            ['flow-quoted-col0', 'tags: ["hello\ndescription: Short\nend"]'],
            ['flow-map-colon-quote', 'notes: {"key":"hello }\ndescription: Short\n# end"}'],
            ['anchored-quoted-col0', 'notes: &n "hello\ndescription: Short\n# end"'],
            ['nextline-anchored-quoted-colon', 'notes:\n  &n "hello: there\ndescription: Short\n# end"'],
            ['nested-anchored-quoted-colon', 'notes:\n  sub:\n    &n "hello: there\ndescription: Short\n# end"'],
        ]) {
            const quotedContentDir = path.join(scratch, `quoted-not-dup-${label}`);
            fs.mkdirSync(path.join(quotedContentDir, 'demo-skill'), { recursive: true });
            const rawDoc = `---\nname: demo-skill\ndescription: ${'a'.repeat(1025)}\n${notesBlock}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            fs.writeFileSync(path.join(quotedContentDir, 'demo-skill', 'SKILL.md'), rawDoc, 'utf8');
            assert.throws(
                () => assertPortableSkillsBudget(quotedContentDir, null),
                /description length 1025 exceeds limit/,
                `${label} must not allow quoted content to overwrite over-budget description`,
            );
            assert.equal(parseSkillFrontmatterJs(rawDoc)?.description.length, 1025, `${label} JS fallback must retain 1025-char description`);
        }

        // Next-line standalone block headers (`notes:\n  |2\n  > just words`) and next-line plain
        // continuations (`notes:\n  text\n  > just words`) stay valid under both PyYAML and JS fallback.
        for (const [label, block] of [
            ['standalone-block-header', 'notes:\n  |2\n  > just words'],
            ['nextline-plain-gt', 'notes:\n  text\n  > just words'],
            ['nested-standalone-block-header', 'notes:\n  sub:\n    |2\n    > just words'],
            ['nested-nextline-plain-gt', 'notes:\n  sub:\n    text\n    > just words'],
        ]) {
            const rawDoc = `---\nname: demo-skill\ndescription: Short\n${block}\ndisable-model-invocation: true\n---\n\nBody.\n`;
            assert.equal(parseSkillFrontmatter(rawDoc)?.description, 'Short', `${label} PyYAML must accept`);
            assert.equal(parseSkillFrontmatterJs(rawDoc)?.description, 'Short', `${label} JS fallback must accept`);
        }

        // Large multiline quoted non-tracked value scans in O(N) time without quadratic rescanning.
        const largeQuotedNotes = `---\nname: demo-skill\ndescription: Short\nnotes: "${Array.from({ length: 1200 }, () => '  line').join('\n')}\n"\ndisable-model-invocation: true\n---\n\nBody.\n`;
        const t0 = performance.now();
        assert.equal(parseSkillFrontmatterJs(largeQuotedNotes)?.description, 'Short');
        assert.ok(performance.now() - t0 < 500, 'large multiline quoted scan should stay linear and fast');

        // Flow collections allow internal apostrophes (`[the '90s]`), anchored quoted scalars (`[&s "]"]`),
        // and reject mismatched delimiters (`[hello}`).
        const validFlowRaw = "---\nname: demo-skill\ndescription: Short\nnotes: [the '90s]\ndisable-model-invocation: true\n---\n\nBody.\n";
        assert.equal(parseSkillFrontmatter(validFlowRaw)?.description, 'Short');
        assert.equal(parseSkillFrontmatterJs(validFlowRaw)?.description, 'Short');

        const anchoredFlowRaw = '---\nname: demo-skill\ndescription: Short\nnotes: [&s "]"]\ndisable-model-invocation: true\n---\n\nBody.\n';
        assert.equal(parseSkillFrontmatter(anchoredFlowRaw)?.description, 'Short');
        assert.equal(parseSkillFrontmatterJs(anchoredFlowRaw)?.description, 'Short');

        const seqLiteralQuoteRaw = `---\nname: demo-skill\ndescription: Short\ntags:\n- |\n  "\ndescription: ${'a'.repeat(1025)}\nother: xyz"\ndisable-model-invocation: true\n---\n\nBody.\n`;
        assert.equal(parseSkillFrontmatter(seqLiteralQuoteRaw)?.description.length, 1025);
        assert.equal(parseSkillFrontmatterJs(seqLiteralQuoteRaw)?.description.length, 1025);

        const mismatchedFlowRaw = '---\nname: demo-skill\ndescription: Short\nnotes: [hello}\ndisable-model-invocation: true\n---\n\nBody.\n';
        assert.equal(parseSkillFrontmatter(mismatchedFlowRaw), null);
        assert.equal(parseSkillFrontmatterJs(mismatchedFlowRaw), null);

        // Anchor/tag/plain-colon parity with PyYAML 6.0.3: reject duplicate or dot-bearing anchors
        // and mapping colons in nested plain continuations; accept `!!timestamp` and bare `!` tags.
        for (const badDoc of [
            '---\nname: demo-skill\ndescription: Short\ndisable-model-invocation: &a &b true\n---\n\nBody.\n',
            '---\nname: demo-skill\ndescription: Short\ndisable-model-invocation: &a.b true\n---\n\nBody.\n',
            '---\nname: demo-skill\ndescription: Short\nnotes:\n  sub: text\n    child: [unclosed\ndisable-model-invocation: true\n---\n\nBody.\n',
        ]) {
            assert.equal(parseSkillFrontmatter(badDoc), null);
            assert.equal(parseSkillFrontmatterJs(badDoc), null);
        }
        for (const goodDoc of [
            '---\nname: demo-skill\ndescription: Short\nnotes: !!timestamp 2026-12-13\ndisable-model-invocation: true\n---\n\nBody.\n',
            '---\nname: demo-skill\ndescription: Short\nnotes: ! "hi"\ndisable-model-invocation: true\n---\n\nBody.\n',
        ]) {
            assert.equal(parseSkillFrontmatter(goodDoc)?.description, 'Short');
            assert.equal(parseSkillFrontmatterJs(goodDoc)?.description, 'Short');
        }

        assert.throws(
            () => parseFrontmattersWithPyYaml(['name: demo\ndescription: ok\n'], {
                spawnFn: () => ({ status: 1, stdout: '', stderr: 'boom' }),
            }),
            /PyYAML batch parser exited 1/,
        );
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});
