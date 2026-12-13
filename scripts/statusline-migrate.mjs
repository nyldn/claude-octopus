#!/usr/bin/env node
// @ts-check
/**
 * Claude Octopus statusline migration for Claude Code settings.json.
 *
 * Zero external dependencies (Node 20+ built-ins only). Parses settings.json as
 * JSON, changes only the statusLine key, and writes through a backup plus a
 * same-directory temp file, fsync, and atomic rename. A symlinked settings.json
 * stays a symlink; its resolved target is updated instead.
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
const OCTOPUS_RE = /claude-octopus\/statusline\.sh|(?:^|[\s/"'])hooks\/octopus-statusline\.sh/;
const VERSIONED_CACHE_RE = /plugins\/cache\/[^/\s"']+\/octo\/[^/\s"']+\/hooks\/octopus-statusline\.sh/;
const UTF8 = new TextDecoder('utf-8', { fatal: true });

export const USAGE = `Usage: octopus statusline migrate [--dry-run | --apply] [--settings <path>] [--mode <band|legacy>] [--json] [--help]

Migrate the Octopus statusLine entry in Claude Code settings.json.

  --dry-run          Show the change without writing anything (default)
  --apply            Back up settings.json, then write the change atomically
  --settings <path>  settings.json to edit (default: $CLAUDE_CONFIG_DIR/settings.json,
                     then ~/.claude/settings.json)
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
    const args = [...argv];
    if (args[0] === 'migrate') args.shift();
    while (args.length) {
        const arg = /** @type {string} */ (args.shift());
        if (arg === '--help' || arg === '-h') opts.help = true;
        else if (arg === '--dry-run') dryRun = true;
        else if (arg === '--apply') opts.apply = true;
        else if (arg === '--json') opts.json = true;
        else if (arg === '--settings' || arg === '--mode') {
            const value = args.shift();
            if (value === undefined || value === '' || value.startsWith('--')) {
                throw new MigrateError(`${arg} requires a value`, 'usage');
            }
            if (arg === '--settings') opts.settings = value;
            else if (value === 'band' || value === 'legacy') opts.mode = value;
            else throw new MigrateError(`unknown --mode: ${value} (expected band or legacy)`, 'usage');
        } else {
            throw new MigrateError(`unknown argument: ${arg}`, 'usage');
        }
    }
    if (dryRun && opts.apply) throw new MigrateError('--dry-run and --apply are mutually exclusive', 'usage');
    return opts;
}

/**
 * @param {string | null | undefined} explicit
 * @param {NodeJS.ProcessEnv} env
 */
export function resolveSettingsPath(explicit, env) {
    if (explicit) return path.resolve(explicit);
    if (env.CLAUDE_CONFIG_DIR) return path.resolve(env.CLAUDE_CONFIG_DIR, 'settings.json');
    return path.join(env.HOME || os.homedir(), '.claude', 'settings.json');
}

/** @param {unknown} statusLine */
function statusCommand(statusLine) {
    if (typeof statusLine === 'string') return statusLine;
    if (statusLine && typeof statusLine === 'object' && !Array.isArray(statusLine)) {
        const s = /** @type {Record<string, unknown>} */ (statusLine);
        if (s.type === 'command' && typeof s.command === 'string') return s.command;
    }
    return null;
}

/** @param {string} text */
function detectFormat(text) {
    const trailingNewline = /\n$/.test(text);
    const body = text.replace(/\s+$/, '');
    if (!body.includes('\n')) return { indent: /** @type {string | number} */ (0), trailingNewline };
    const m = /^\{[ \t]*\r?\n([ \t]+)\S/.exec(body);
    return { indent: m ? m[1] : 2, trailingNewline };
}

/**
 * Single-hunk diff: only statusLine changes, so common prefix and suffix lines frame it.
 * @param {string} before @param {string} after @param {string} label
 */
function lineDiff(before, after, label) {
    const a = before.split('\n');
    const b = after.split('\n');
    let start = 0;
    while (start < a.length && start < b.length && a[start] === b[start]) start++;
    let endA = a.length;
    let endB = b.length;
    while (endA > start && endB > start && a[endA - 1] === b[endB - 1]) { endA--; endB--; }
    const lines = [`--- ${label}`, `+++ ${label} (after)`, `@@ -${start + 1},${endA - start} +${start + 1},${endB - start} @@`];
    for (const line of a.slice(start, endA)) lines.push(`-${line}`);
    for (const line of b.slice(start, endB)) lines.push(`+${line}`);
    return `${lines.join('\n')}\n`;
}

/** @param {number} fd */
function fsyncQuiet(fd) {
    try { fs.fsyncSync(fd); } catch { /* best effort on filesystems without fsync */ }
}

/**
 * Write data to a new file created with O_EXCL, matching mode, then fsync.
 * @param {string} file @param {Buffer} data @param {number} mode
 */
function writeExclusive(file, data, mode) {
    const fd = fs.openSync(file, fs.constants.O_CREAT | fs.constants.O_EXCL | fs.constants.O_WRONLY, mode);
    try {
        fs.fchmodSync(fd, mode);
        fs.writeSync(fd, data, 0, data.length, 0);
        fs.fsyncSync(fd);
    } finally {
        fs.closeSync(fd);
    }
}

/** @param {Date} now */
function timestamp(now) {
    return now.toISOString().replace(/[-:]/g, '').replace(/\.\d+Z$/, 'Z');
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
    const fd = fs.openSync(target,fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK || 0) | (fs.constants.O_NOFOLLOW || 0));
    try {
        const st = fs.fstatSync(fd);
        if (!st.isFile()) throw new MigrateError(`settings target is not a regular file: ${target}`, 'unsupported_target');
        if (st.size > MAX_SETTINGS_BYTES) throw new MigrateError(`settings target exceeds ${MAX_SETTINGS_BYTES} bytes: ${target}`, 'unsupported_target');
        const raw = fs.readFileSync(fd);
        if (raw.length > MAX_SETTINGS_BYTES) throw new MigrateError(`settings target exceeds ${MAX_SETTINGS_BYTES} bytes: ${target}`, 'unsupported_target');
        return { target, raw, mode: st.mode & 0o7777 };
    } finally {
        fs.closeSync(fd);
    }
}

/**
 * @param {{ settingsPath?: string | null, mode?: Mode, apply?: boolean, env?: NodeJS.ProcessEnv, now?: Date }} [options]
 * @returns {MigrateResult}
 */
export function migrateStatusline(options = {}) {
    const env = options.env || process.env;
    const mode = options.mode || 'band';
    const apply = Boolean(options.apply);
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
    try {
        text = UTF8.decode(read.raw);
        settings = JSON.parse(text);
    } catch (e) {
        throw new MigrateError(`settings.json is not valid UTF-8 JSON: ${/** @type {Error} */ (e).message}`, 'invalid_json');
    }
    if (!settings || typeof settings !== 'object' || Array.isArray(settings)) {
        throw new MigrateError('settings.json root is not a JSON object', 'invalid_json');
    }

    const hasStatusLine = Object.prototype.hasOwnProperty.call(settings, 'statusLine');
    result.before = hasStatusLine ? settings.statusLine : null;
    result.after = result.before;
    if (!hasStatusLine) {
        result.status = mode === 'band' ? 'already_migrated' : 'no_statusline';
        return result;
    }
    const command = statusCommand(settings.statusLine);
    if (command === null || !OCTOPUS_RE.test(command)) {
        result.status = 'not_octopus';
        return result;
    }

    if (mode === 'band') {
        delete settings.statusLine;
        result.after = null;
        result.status = 'migrated';
    } else {
        if (!VERSIONED_CACHE_RE.test(command)) {
            result.status = 'already_migrated';
            return result;
        }
        const resolver = path.join(env.HOME || os.homedir(), '.claude-octopus', 'statusline.sh');
        if (!fs.existsSync(resolver)) {
            throw new MigrateError(`resolver not installed at ${resolver}; run install-deps.sh install-statusline first`, 'resolver_missing');
        }
        settings.statusLine = typeof settings.statusLine === 'string'
            ? STABLE_COMMAND
            : { ...settings.statusLine, command: STABLE_COMMAND };
        result.after = settings.statusLine;
        result.status = 'repaired';
    }

    const fmt = detectFormat(text);
    const updated = JSON.stringify(settings, null, fmt.indent) + (fmt.trailingNewline ? '\n' : '');
    result.changed = true;
    result.diff = lineDiff(text, updated, read.target);
    if (!apply) return result;

    const dir = path.dirname(read.target);
    const base = path.basename(read.target);
    const stamp = timestamp(options.now || new Date());
    let backup = '';
    for (let i = 0; ; i++) {
        backup = path.join(dir, `${base}.octo-bak.${stamp}${i ? `.${i}` : ''}`);
        try {
            writeExclusive(backup, read.raw, read.mode);
            break;
        } catch (e) {
            if (/** @type {NodeJS.ErrnoException} */ (e).code !== 'EEXIST' || i >= 99) throw e;
        }
    }
    result.backup_path = backup;

    const tmp = path.join(dir, `.${base}.octo-tmp-${process.pid}-${crypto.randomBytes(4).toString('hex')}`);
    try {
        writeExclusive(tmp, Buffer.from(updated, 'utf8'), read.mode);
        fs.renameSync(tmp, read.target);
    } catch (e) {
        try { fs.unlinkSync(tmp); } catch { /* temp never created or already renamed */ }
        throw e;
    }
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
 * @param {{ env?: NodeJS.ProcessEnv, out?: (s: string) => void, err?: (s: string) => void }} [io]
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
        const r = migrateStatusline({ settingsPath: opts.settings, mode: opts.mode, apply: opts.apply, env: io.env });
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
