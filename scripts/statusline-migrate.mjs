#!/usr/bin/env node
// @ts-check
/**
 * Claude Octopus statusline migration for Claude Code settings.json.
 *
 * Zero external dependencies (Node 20+ built-ins only). Validates settings.json
 * with JSON.parse, then splices only the top-level statusLine entry (band) or
 * only its command string (legacy) by exact character span, so every other
 * byte stays verbatim. Writes through a backup plus a same-directory temp file,
 * fsync, a concurrent-change check, and atomic rename. A symlinked
 * settings.json stays a symlink; its resolved target is updated instead.
 *
 * Usage:
 *   octopus statusline migrate [--dry-run | --apply] [--settings <path>]
 *                              [--mode <band|legacy>] [--json] [--help]
 *
 * Modes:
 *   band    Remove an Octopus statusLine entry so the native Claude Code band
 *           takes over. ~/.claude-octopus/statusline.sh stays on disk.
 *   legacy  Rewrite a stale versioned plugin cache statusLine command to
 *           bash ~/.claude-octopus/statusline.sh.
 */

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import crypto from 'node:crypto';
import { fileURLToPath } from 'node:url';

export const STABLE_COMMAND = 'bash ~/.claude-octopus/statusline.sh';
export const MAX_SETTINGS_BYTES = 5 * 1024 * 1024;
export const MAX_RESOLVER_BYTES = 256 * 1024;
export const RESOLVER_MIN_VERSION = 2;
const RESOLVER_VERSION_RE = /^#[ \t]*octopus-statusline-resolver-version:[ \t]*(\d+)[ \t]*$/m;
const VERSIONED_CACHE_RE = /(?:^|\/)plugins\/cache\/[^/]+\/octo\/[^/]+\/hooks\/octopus-statusline\.sh$/;
// ignoreBOM keeps a leading BOM in the decoded text so splices write it back.
const UTF8 = new TextDecoder('utf-8', { fatal: true, ignoreBOM: true });

export const USAGE = `Usage: octopus statusline migrate [--dry-run | --apply] [--settings <path>] [--mode <band|legacy>] [--json] [--help]

Migrate the Octopus statusLine entry in Claude Code settings.json.

  --dry-run          Show the change without writing anything (default)
  --apply            Back up settings.json, then write via temp file and rename
                     (run while Claude Code is not editing settings.json)
  --settings <path>  settings.json to edit (default: $CLAUDE_CONFIG_DIR/settings.json,
                     then ~/.claude/settings.json); use --settings=<path> for a path starting with -
  --mode band        Remove the Octopus statusLine entry so the native band takes over (default)
  --mode legacy      Repair a stale versioned cache path to ${STABLE_COMMAND}
  --json             Print a JSON result
  --help             Show this help

Exit codes: 0 success or nothing to do, 1 refused or failed, 2 usage error.
`;

/**
 * @typedef {'band' | 'legacy'} Mode
 * @typedef {{ help: boolean, apply: boolean, json: boolean, mode: Mode, settings: string | null }} CliOptions
 * @typedef {{
 *   writeSync?: (fd: number, buf: Buffer, offset: number, length: number, kind: 'backup' | 'temp') => number,
 *   beforeRename?: (info: { target: string, backup: string, tmp: string }) => void,
 * }} TestHooks
 * @typedef {{
 *   status: 'migrated' | 'repaired' | 'already_migrated' | 'no_settings' | 'no_statusline' | 'not_octopus',
 *   mode: Mode,
 *   changed: boolean,
 *   applied: boolean,
 *   settings_path: string,
 *   target_path: string,
 *   backup_path: string | null,
 *   before: unknown,
 *   after: unknown,
 *   diff: string,
 * }} MigrateResult
 */

export class MigrateError extends Error {
    /** @param {string} message @param {string} code */
    constructor(message, code) {
        super(message);
        this.code = code;
    }
}

/**
 * @param {string[]} argv
 * @returns {CliOptions}
 */
export function parseArgs(argv) {
    /** @type {CliOptions} */
    const opts = { help: false, apply: false, json: false, mode: 'band', settings: null };
    let dryRun = false;
    let sawMode = false;
    const args = [...argv];
    if (args[0] === 'migrate') args.shift();
    while (args.length) {
        let arg = /** @type {string} */ (args.shift());
        /** @type {string | undefined} */
        let value;
        const eq = arg.indexOf('=');
        if (eq > 0 && (arg.startsWith('--settings=') || arg.startsWith('--mode='))) {
            value = arg.slice(eq + 1);
            arg = arg.slice(0, eq);
            if (value === '') throw new MigrateError(`${arg} requires a value`, 'usage');
        }
        if (arg === '--help' || arg === '-h') opts.help = true;
        else if (arg === '--dry-run') dryRun = true;
        else if (arg === '--apply') opts.apply = true;
        else if (arg === '--json') opts.json = true;
        else if (arg === '--settings' || arg === '--mode') {
            if (value === undefined) {
                value = args.shift();
                // A separate value that looks like a flag is almost always a missing value.
                if (value === undefined || value === '' || value.startsWith('-')) {
                    throw new MigrateError(`${arg} requires a value`, 'usage');
                }
            }
            if (arg === '--settings') {
                if (opts.settings !== null) throw new MigrateError('--settings given more than once', 'usage');
                opts.settings = value;
            } else {
                if (sawMode) throw new MigrateError('--mode given more than once', 'usage');
                sawMode = true;
                if (value === 'band' || value === 'legacy') opts.mode = value;
                else throw new MigrateError(`unknown --mode: ${value} (expected band or legacy)`, 'usage');
            }
        } else {
            throw new MigrateError(`unknown argument: ${arg}`, 'usage');
        }
    }
    if (dryRun && opts.apply) throw new MigrateError('--dry-run and --apply are mutually exclusive', 'usage');
    return opts;
}

/**
 * @param {string} value
 * @param {NodeJS.ProcessEnv} env
 */
function expandHome(value, env) {
    const home = env.HOME || os.homedir();
    if (!home) return value;
    if (value === '~') return home;
    if (value.startsWith('~/')) return path.join(home, value.slice(2));
    return value;
}

/**
 * @param {string | null | undefined} explicit
 * @param {NodeJS.ProcessEnv} env
 */
export function resolveSettingsPath(explicit, env) {
    if (explicit) return path.resolve(explicit);
    if (env.CLAUDE_CONFIG_DIR) return path.resolve(expandHome(env.CLAUDE_CONFIG_DIR, env), 'settings.json');
    return path.join(env.HOME || os.homedir(), '.claude', 'settings.json');
}

/**
 * Split a shell command into word tokens with source offsets. Returns null for
 * anything beyond a single simple command: chaining, pipes, background,
 * substitution, redirection, subshells, or newlines.
 * @param {string} command
 * @returns {Array<{ value: string, start: number, end: number }> | null}
 */
function shellWordTokens(command) {
    if (/[\n\r]/.test(command)) return null;
    /** @type {Array<{ value: string, start: number, end: number }>} */
    const tokens = [];
    let cur = '';
    let inWord = false;
    let wordStart = -1;
    for (let i = 0; i < command.length; i++) {
        const c = command[i];
        if (c === "'") {
            const end = command.indexOf("'", i + 1);
            if (end < 0) return null;
            if (!inWord) wordStart = i;
            cur += command.slice(i + 1, end);
            inWord = true;
            i = end;
        } else if (c === '"') {
            if (!inWord) wordStart = i;
            inWord = true;
            for (i++; ; i++) {
                if (i >= command.length) return null;
                const d = command[i];
                if (d === '"') break;
                if (d === '`' || (d === '$' && command[i + 1] === '(')) return null;
                if (d === '\\' && i + 1 < command.length && '"\\$`\n'.includes(command[i + 1])) cur += command[++i];
                else cur += d;
            }
        } else if (c === '\\') {
            if (i + 1 >= command.length || command[i + 1] === '\n') return null;
            if (!inWord) wordStart = i;
            cur += command[++i];
            inWord = true;
        } else if (c === ' ' || c === '\t') {
            if (inWord) tokens.push({ value: cur, start: wordStart, end: i });
            cur = '';
            inWord = false;
            wordStart = -1;
        } else if (c === '#' && !inWord) {
            break;
        } else if (';&|<>()`'.includes(c) || (c === '$' && command[i + 1] === '(')) {
            return null;
        } else {
            if (!inWord) wordStart = i;
            cur += c;
            inWord = true;
        }
    }
    if (inWord) tokens.push({ value: cur, start: wordStart, end: command.length });
    return tokens;
}

/**
 * Split a shell command into words. Returns null for anything beyond a single
 * simple command: chaining, pipes, background, substitution, redirection,
 * subshells, or newlines (anywhere, since a newline ends a comment too).
 * @param {string} command
 * @returns {string[] | null}
 */
export function shellWords(command) {
    const tokens = shellWordTokens(command);
    return tokens ? tokens.map((t) => t.value) : null;
}

/** @param {string} script */
function isOctopusScript(script) {
    if (/(?:^|\/)hooks\/octopus-statusline\.sh$/.test(script)) return true;
    return /^(?:~|\$HOME|\$\{HOME\}|\/.*)\/\.claude-octopus\/statusline\.sh$/.test(script);
}

/**
 * Parse an Octopus statusLine command and capture any leading assignment/env
 * prefix and trailing arguments/comment so legacy repair preserves them.
 * @param {string} command
 * @returns {{ script: string, prefix: string, suffix: string } | null}
 */
function parseOctopusCommand(command) {
    const tokens = shellWordTokens(command);
    if (!tokens || !tokens.length) return null;
    let i = 0;
    const assignment = /^[A-Za-z_][A-Za-z0-9_]*=/;
    while (i < tokens.length && assignment.test(tokens[i].value)) i++;
    if (tokens[i]?.value === 'env' || tokens[i]?.value === '/usr/bin/env') {
        i++;
        while (i < tokens.length && assignment.test(tokens[i].value)) i++;
    }
    const prefixCount = i;
    const execStart = tokens[i]?.start ?? command.length;
    if (/^(?:(?:\/usr)?\/bin\/)?(?:bash|sh)$/.test(tokens[i]?.value || '')) i++;
    const scriptTok = tokens[i];
    if (!scriptTok || !isOctopusScript(scriptTok.value)) return null;
    return {
        script: scriptTok.value,
        prefix: prefixCount > 0 ? command.slice(tokens[0].start, execStart) : '',
        suffix: command.slice(scriptTok.end),
    };
}

/**
 * The Octopus script a statusLine command invokes, or null when the invoked
 * program is anything else. Only the executable position counts: an Octopus
 * path in a comment or an argument to another tool does not.
 * @param {string} command
 * @returns {string | null}
 */
export function invokedOctopusScript(command) {
    return parseOctopusCommand(command)?.script ?? null;
}

/**
 * The command of a statusLine value, or null when it is not a command statusLine.
 * @param {unknown} statusLine
 */
function statusCommand(statusLine) {
    if (typeof statusLine === 'string') return statusLine;
    if (statusLine && typeof statusLine === 'object' && !Array.isArray(statusLine)) {
        const s = /** @type {Record<string, unknown>} */ (statusLine);
        if (s.type !== 'command') return null;
        if (typeof s.command === 'string') return s.command;
    }
    return null;
}

// ── Exact JSON span locator (input already validated by JSON.parse) ──────────

/** @param {string} text @param {number} i */
function skipWs(text, i) {
    while (i < text.length && (text[i] === ' ' || text[i] === '\t' || text[i] === '\n' || text[i] === '\r')) i++;
    return i;
}

/** @param {string} text @param {number} i index of the opening quote */
function stringEnd(text, i) {
    for (i++; ; i++) {
        if (text[i] === '\\') i++;
        else if (text[i] === '"') return i + 1;
    }
}

/** @param {string} text @param {number} i */
function valueEnd(text, i) {
    const c = text[i];
    if (c === '"') return stringEnd(text, i);
    if (c === '{' || c === '[') {
        let depth = 0;
        for (; ; i++) {
            const d = text[i];
            if (d === '"') i = stringEnd(text, i) - 1;
            else if (d === '{' || d === '[') depth++;
            else if (d === '}' || d === ']') {
                if (--depth === 0) return i + 1;
            }
        }
    }
    while (i < text.length && !',}] \t\r\n'.includes(text[i])) i++;
    return i;
}

/**
 * Members of the JSON object whose opening brace is at `open`.
 * @param {string} text @param {number} open
 */
function objectMembers(text, open) {
    /** @type {{ key: string, keyStart: number, valueStart: number, valueEnd: number }[]} */
    const members = [];
    let i = skipWs(text, open + 1);
    if (text[i] === '}') return { open, close: i, members };
    for (;;) {
        const keyStart = i;
        const keyEnd = stringEnd(text, i);
        const key = JSON.parse(text.slice(keyStart, keyEnd));
        i = skipWs(text, keyEnd) + 1; // past ':'
        const valueStart = skipWs(text, i);
        const end = valueEnd(text, valueStart);
        members.push({ key, keyStart, valueStart, valueEnd: end });
        i = skipWs(text, end);
        if (text[i] === '}') return { open, close: i, members };
        i = skipWs(text, i + 1); // past ','
    }
}

/**
 * @param {ReturnType<typeof objectMembers>} obj @param {string} key
 */
function uniqueMember(obj, key) {
    const found = obj.members.filter((m) => m.key === key);
    if (found.length > 1) throw new MigrateError(`settings.json has duplicate "${key}" keys; edit it by hand`, 'unsupported_json');
    return found[0] || null;
}

/**
 * Remove member `idx` and exactly one adjoining comma, leaving other bytes as is.
 * A non-final member goes with its own leading whitespace and its trailing comma,
 * so the next key keeps its own indentation.
 * @param {string} text @param {ReturnType<typeof objectMembers>} obj @param {number} idx
 */
function spliceOutMember(text, obj, idx) {
    const { members } = obj;
    if (members.length === 1) return text.slice(0, obj.open + 1) + text.slice(obj.close);
    if (idx < members.length - 1) {
        const from = idx === 0 ? obj.open + 1 : skipWs(text, members[idx - 1].valueEnd) + 1;
        return text.slice(0, from) + text.slice(skipWs(text, members[idx].valueEnd) + 1);
    }
    return text.slice(0, members[idx - 1].valueEnd) + text.slice(members[idx].valueEnd);
}

/** @param {string} text @param {{ valueStart: number, valueEnd: number }} m @param {string} json */
function spliceValue(text, m, json) {
    return text.slice(0, m.valueStart) + json + text.slice(m.valueEnd);
}

// ── File I/O ────────────────────────────────────────────────────────────────

/** @param {number} fd */
function fsyncQuiet(fd) {
    try { fs.fsyncSync(fd); } catch { /* best effort on filesystems without fsync */ }
}

/**
 * Write the whole buffer, looping over short writes.
 * @param {number} fd @param {Buffer} buf @param {'backup' | 'temp'} kind @param {TestHooks} hooks
 */
function writeAllSync(fd, buf, kind, hooks) {
    let offset = 0;
    while (offset < buf.length) {
        const n = hooks.writeSync
            ? hooks.writeSync(fd, buf, offset, buf.length - offset, kind)
            : fs.writeSync(fd, buf, offset, buf.length - offset);
        if (!(n > 0)) throw new MigrateError(`short write (${n}) to ${kind} file`, 'write_failed');
        offset += n;
    }
}

/**
 * Create a new file with O_EXCL, write all data with mode, and fsync. A file this
 * call created is removed again if any later step fails.
 * @param {string} file @param {Buffer} data @param {number} mode @param {'backup' | 'temp'} kind @param {TestHooks} hooks
 */
function writeExclusive(file, data, mode, kind, hooks) {
    const fd = fs.openSync(file, fs.constants.O_CREAT | fs.constants.O_EXCL | fs.constants.O_WRONLY, mode);
    try {
        fs.fchmodSync(fd, mode);
        writeAllSync(fd, data, kind, hooks);
        fs.fsyncSync(fd);
    } catch (e) {
        try { fs.closeSync(fd); } catch { /* already closed */ }
        try { fs.unlinkSync(file); } catch { /* already gone */ }
        throw e;
    }
    fs.closeSync(fd);
}

/** @param {Date} now */
function timestamp(now) {
    return now.toISOString().replace(/[-:]/g, '').replace(/\.\d+Z$/, 'Z');
}

/**
 * Open and read a regular file without following a final symlink.
 * @param {string} target
 */
function readRegular(target) {
    const fd = fs.openSync(target, fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK || 0) | (fs.constants.O_NOFOLLOW || 0));
    try {
        const st = fs.fstatSync(fd, { bigint: true });
        if (!st.isFile()) throw new MigrateError(`settings target is not a regular file: ${target}`, 'unsupported_target');
        if (st.size > MAX_SETTINGS_BYTES) throw new MigrateError(`settings target exceeds ${MAX_SETTINGS_BYTES} bytes: ${target}`, 'unsupported_target');
        const raw = fs.readFileSync(fd);
        if (raw.length > MAX_SETTINGS_BYTES) throw new MigrateError(`settings target exceeds ${MAX_SETTINGS_BYTES} bytes: ${target}`, 'unsupported_target');
        return { raw, st };
    } finally {
        fs.closeSync(fd);
    }
}

/**
 * Read the resolved settings target, refusing anything that is not a small regular file.
 * @param {string} settingsPath
 */
function readTarget(settingsPath) {
    let lst;
    try {
        lst = fs.lstatSync(settingsPath);
    } catch (e) {
        if (/** @type {NodeJS.ErrnoException} */ (e).code === 'ENOENT') return null;
        throw e;
    }
    let target = settingsPath;
    if (lst.isSymbolicLink()) {
        try {
            target = fs.realpathSync(settingsPath);
        } catch {
            throw new MigrateError(`settings path is a dangling symlink: ${settingsPath}`, 'unsupported_target');
        }
    }
    if (!fs.statSync(target).isFile()) {
        throw new MigrateError(`settings target is not a regular file: ${target}`, 'unsupported_target');
    }
    const { raw, st } = readRegular(target);
    return { target, raw, st, mode: Number(st.mode & 0o7777n) };
}

/**
 * Scoped diff of the statusLine field only; other settings never appear in output.
 * @param {string} label @param {unknown} before @param {unknown} after
 */
function statusDiff(label, before, after) {
    const show = (/** @type {unknown} */ v) => {
        const cmd = statusCommand(v);
        return cmd === null ? `statusLine: ${JSON.stringify(v)}` : `statusLine.command: ${cmd}`;
    };
    return `--- ${label} (statusLine)\n+++ ${label} (statusLine, after)\n- ${show(before)}\n+ ${after === null ? 'statusLine: (removed)' : show(after)}\n`;
}

/**
 * @param {{ settingsPath?: string | null, mode?: Mode, apply?: boolean, env?: NodeJS.ProcessEnv, now?: Date, hooks?: TestHooks }} [options]
 * @returns {MigrateResult}
 */
export function migrateStatusline(options = {}) {
    const env = options.env || process.env;
    const mode = options.mode || 'band';
    const apply = Boolean(options.apply);
    const hooks = options.hooks || {};
    const settingsPath = resolveSettingsPath(options.settingsPath, env);
    /** @type {MigrateResult} */
    const result = {
        status: 'no_settings', mode, changed: false, applied: false,
        settings_path: settingsPath, target_path: settingsPath, backup_path: null,
        before: null, after: null, diff: '',
    };

    const read = readTarget(settingsPath);
    if (!read) return result;
    result.target_path = read.target;

    let text;
    let settings;
    let start;
    try {
        text = UTF8.decode(read.raw);
        start = text.charCodeAt(0) === 0xfeff ? 1 : 0;
        settings = JSON.parse(text.slice(start));
    } catch {
        // Parser messages quote nearby input, which can include secrets.
        throw new MigrateError('settings.json is not valid UTF-8 JSON', 'invalid_json');
    }
    if (!settings || typeof settings !== 'object' || Array.isArray(settings)) {
        throw new MigrateError('settings.json root is not a JSON object', 'invalid_json');
    }

    const root = objectMembers(text, skipWs(text, start));
    const entry = uniqueMember(root, 'statusLine');
    result.before = entry ? settings.statusLine : null;
    result.after = result.before;
    if (!entry) {
        result.status = mode === 'band' ? 'already_migrated' : 'no_statusline';
        return result;
    }
    const command = statusCommand(settings.statusLine);
    const parsedCmd = command === null ? null : parseOctopusCommand(command);
    if (!parsedCmd) {
        result.status = 'not_octopus';
        return result;
    }
    const { script } = parsedCmd;

    let updated;
    if (mode === 'band') {
        updated = spliceOutMember(text, root, root.members.indexOf(entry));
        result.after = null;
        result.status = 'migrated';
    } else {
        if (!VERSIONED_CACHE_RE.test(script)) {
            result.status = 'already_migrated';
            return result;
        }
        const resolver = path.join(env.HOME || os.homedir(), '.claude-octopus', 'statusline.sh');
        let resolverText = '';
        try {
            const fd = fs.openSync(resolver, fs.constants.O_RDONLY);
            try {
                const st = fs.fstatSync(fd);
                if (!st.isFile()) throw new Error('not a regular file');
                if (st.size > MAX_RESOLVER_BYTES) {
                    throw new MigrateError(
                        `resolver at ${resolver} is outdated or unrecognized; run install-deps.sh install-statusline first`,
                        'resolver_outdated',
                    );
                }
                const chunks = [];
                let total = 0;
                const buf = Buffer.allocUnsafe(8192);
                while (true) {
                    const n = fs.readSync(fd, buf, 0, buf.length, null);
                    if (n === 0) break;
                    total += n;
                    if (total > MAX_RESOLVER_BYTES) {
                        throw new MigrateError(
                            `resolver at ${resolver} is outdated or unrecognized; run install-deps.sh install-statusline first`,
                            'resolver_outdated',
                        );
                    }
                    chunks.push(Buffer.from(buf.subarray(0, n)));
                }
                resolverText = Buffer.concat(chunks, total).toString('utf8');
            } finally {
                fs.closeSync(fd);
            }
        } catch (e) {
            if (e instanceof MigrateError) throw e;
            throw new MigrateError(`resolver at ${resolver} is missing or not a readable regular file; run install-deps.sh install-statusline first`, 'resolver_missing');
        }
        const versionMatch = RESOLVER_VERSION_RE.exec(resolverText);
        const resolverVersion = versionMatch ? Number.parseInt(versionMatch[1], 10) : 0;
        if (!Number.isSafeInteger(resolverVersion) || resolverVersion < RESOLVER_MIN_VERSION) {
            throw new MigrateError(
                `resolver at ${resolver} is outdated (need v${RESOLVER_MIN_VERSION}+ for multi-marketplace and CLAUDE_CONFIG_DIR support); run install-deps.sh install-statusline first`,
                'resolver_outdated',
            );
        }
        const repairedCommand = `${parsedCmd.prefix}${STABLE_COMMAND}${parsedCmd.suffix}`;
        const quoted = JSON.stringify(repairedCommand);
        if (typeof settings.statusLine === 'string') {
            updated = spliceValue(text, entry, quoted);
            result.after = repairedCommand;
        } else {
            const cmd = /** @type {NonNullable<ReturnType<typeof uniqueMember>>} */ (uniqueMember(objectMembers(text, entry.valueStart), 'command'));
            updated = spliceValue(text, cmd, quoted);
            result.after = { ...settings.statusLine, command: repairedCommand };
        }
        result.status = 'repaired';
    }

    result.changed = true;
    result.diff = statusDiff(read.target, result.before, result.after);
    if (!apply) return result;

    const dir = path.dirname(read.target);
    const base = path.basename(read.target);
    const stamp = timestamp(options.now || new Date());
    let backup = '';
    for (let i = 0; ; i++) {
        backup = path.join(dir, `${base}.octo-bak.${stamp}${i ? `.${i}` : ''}`);
        try {
            writeExclusive(backup, read.raw, read.mode, 'backup', hooks);
            break;
        } catch (e) {
            if (/** @type {NodeJS.ErrnoException} */ (e).code !== 'EEXIST' || i >= 99) throw e;
        }
    }

    const tmp = path.join(dir, `.${base}.octo-tmp-${process.pid}-${crypto.randomBytes(4).toString('hex')}`);
    try {
        writeExclusive(tmp, Buffer.from(updated, 'utf8'), read.mode, 'temp', hooks);
        if (hooks.beforeRename) hooks.beforeRename({ target: read.target, backup, tmp });
        // shortcut: a writer landing between this check and rename can still be lost; a lock Claude Code honors would close it.
        let now;
        try { now = readRegular(read.target); } catch { now = null; }
        if (!now || now.st.dev !== read.st.dev || now.st.ino !== read.st.ino || now.st.size !== read.st.size
            || now.st.mode !== read.st.mode || now.st.mtimeNs !== read.st.mtimeNs || !now.raw.equals(read.raw)) {
            throw new MigrateError(`${read.target} changed while migrating; nothing written, re-run to retry`, 'concurrent_modification');
        }
        fs.renameSync(tmp, read.target);
    } catch (e) {
        try { fs.unlinkSync(tmp); } catch { /* temp never created or already renamed */ }
        try { fs.unlinkSync(backup); } catch { /* best effort */ }
        throw e;
    }
    result.backup_path = backup;
    try {
        const dfd = fs.openSync(dir, fs.constants.O_RDONLY);
        fsyncQuiet(dfd);
        fs.closeSync(dfd);
    } catch { /* directory fsync is best effort */ }
    result.applied = true;
    return result;
}

/** @param {MigrateResult} r */
function describe(r) {
    const where = r.target_path === r.settings_path ? r.settings_path : `${r.settings_path} -> ${r.target_path}`;
    switch (r.status) {
        case 'no_settings': return `No settings file at ${r.settings_path}; nothing to do.\n`;
        case 'no_statusline': return `No statusLine in ${where}; nothing to do.\n`;
        case 'not_octopus': return `statusLine in ${where} is not an Octopus statusline; left unchanged.\n`;
        case 'already_migrated': return `statusLine in ${where} is already migrated (${r.mode}); nothing to do.\n`;
        default: {
            const verb = r.status === 'migrated' ? 'Removed Octopus statusLine' : `Repaired statusLine to ${STABLE_COMMAND}`;
            if (!r.applied) return `${r.diff}[dry-run] would update ${where}. Re-run with --apply to write it.\n`;
            return `${r.diff}${verb} in ${where}.\nBackup: ${r.backup_path}\n`;
        }
    }
}

/**
 * @param {string[]} argv
 * @param {{ env?: NodeJS.ProcessEnv, out?: (s: string) => void, err?: (s: string) => void, hooks?: TestHooks }} [io]
 * @returns {number}
 */
export function main(argv, io = {}) {
    const out = io.out || ((s) => { process.stdout.write(s); });
    const err = io.err || ((s) => { process.stderr.write(s); });
    /** @type {CliOptions} */
    let opts;
    try {
        opts = parseArgs(argv);
    } catch (e) {
        err(`error: ${/** @type {Error} */ (e).message}\n${USAGE}`);
        return 2;
    }
    if (opts.help) {
        out(USAGE);
        return 0;
    }
    try {
        const r = migrateStatusline({ settingsPath: opts.settings, mode: opts.mode, apply: opts.apply, env: io.env, hooks: io.hooks });
        out(opts.json ? `${JSON.stringify(r, null, 2)}\n` : describe(r));
        return 0;
    } catch (e) {
        const code = e instanceof MigrateError ? e.code : /** @type {NodeJS.ErrnoException} */ (e).code || 'error';
        const message = /** @type {Error} */ (e).message;
        if (opts.json) out(`${JSON.stringify({ status: 'error', code, message }, null, 2)}\n`);
        err(`error: ${message}\n`);
        return 1;
    }
}

function isDirectEntrypoint() {
    if (!process.argv[1]) return false;
    try {
        return fs.realpathSync(process.argv[1]) === fs.realpathSync(fileURLToPath(import.meta.url));
    } catch {
        return path.resolve(process.argv[1]) === path.resolve(fileURLToPath(import.meta.url));
    }
}

if (isDirectEntrypoint()) {
    process.exitCode = main(process.argv.slice(2));
}
