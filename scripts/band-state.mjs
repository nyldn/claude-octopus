#!/usr/bin/env node
// @ts-check
// octopus band-state: print cached session, spend, and provider health for the
// Claude Code band. It reads local cache files only. It never spawns a process,
// opens a socket, or touches a keychain, so it is safe to call on every render.

import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const MAX_READ_BYTES = 2 * 1024 * 1024;
export const USAGE_CHECKPOINT_FILENAME = 'band-usage-checkpoint.json';
const SHA256_HEX = /^[0-9a-f]{64}$/;
const PROVIDER_ID = /^[A-Za-z0-9._-]{1,64}$/;
const TERMINAL_STATES = new Set(['completed', 'failed', 'cancelled', 'timeout']);
const RUNNING_STATUSES = new Set(['in_progress', 'active', 'running', 'started']);
const DONE_PHASES = new Set(['complete', 'completed', 'finished', 'done']);
const CONSENSUS_LEVELS = new Set(['confirmed', 'needs-verification', 'unverified']);
const CONSENSUS_SOURCES = new Set(['review', 'council']);
const CONSENSUS_BASES = new Set(['parallel-independent', 'sequential-chain']);
const CONSENSUS_MAX_AGE_MS = 24 * 60 * 60 * 1000;
const CONSENSUS_MAX_FUTURE_SKEW_MS = 5 * 60 * 1000;
const CONSENSUS_SUMMARY_PATHS = [
    'council-latest.json',
    'review-latest.json',
    'run-summary.json',
    'summary.json',
    'state/run-summary.json',
    'state/summary.json',
    'session.json',
];
const TRUTHY = new Set(['1', 'true', 'on', 'yes']);
const STATUS_RANK = { available: 1, unknown: 1, unavailable: 2, degraded: 3, quota_exhausted: 4 };

export const ACTIONS = Object.freeze([
    { id: 'review', label: 'Review', command: '/octo:review' },
    { id: 'council', label: 'Council', command: '/octo:council' },
    { id: 'budget', label: 'Budget', command: '/octo:usage --view costs' },
    { id: 'details', label: 'Details', command: '/octo:usage' },
]);

const USAGE = `Usage: octopus band-state [--json] [--state-dir <dir>] [--session-id <id>]

Print cached workflow, spend, and provider health for the Claude Code band.
Reads local cache files only; never probes providers or the network.

Options:
  --json             Emit one line of JSON matching schemas/band-state.schema.json
  --state-dir <dir>  Read this state directory only (no legacy fallback)
  --session-id <id>  Host session to match (default CLAUDE_CODE_SESSION_ID)
  -h, --help         Show this help

Option values that start with "-" need the --opt=value form.
Without --json, prints a one-line human summary.
State directory: CLAUDE_PLUGIN_DATA > CLAUDE_OCTOPUS_WORKSPACE > WORKSPACE_DIR > ~/.claude-octopus
Budget: OCTOPUS_MAX_COST_USD > CLAUDE_PLUGIN_OPTION_MAX_COST_USD > user-config.json max_cost_usd
(--state-dir, else Claude snapshot via CLAUDE_PLUGIN_DATA or per-profile HOME mirror, then ~/.claude-octopus). 0 or a non-numeric value disables it.
`;

/**
 * @typedef {{ cost_usd: number, calls: number, tokens: number }} ProviderSpend
 * @typedef {{ id: string, status: string, source: string, updated_at: string | null }} ProviderEntry
 * @typedef {{ text: string, bytes: Buffer, mtimeMs: number }} CachedFile
 * @typedef {{ json: boolean, help: boolean, stateDir: string | null, sessionId: string | null }} CliOptions
 * @typedef {{ env?: NodeJS.ProcessEnv, home?: string, now?: number, stateDir?: string | null, sessionId?: string | null, runId?: string | null }} CollectOptions
 */

/**
 * @param {string[]} argv
 * @returns {{ ok: true, options: CliOptions } | { ok: false, error: string }}
 */
export function parseArgs(argv) {
    /** @type {CliOptions} */
    const options = { json: false, help: false, stateDir: null, sessionId: null };
    for (let i = 0; i < argv.length; i += 1) {
        const arg = argv[i];
        const eq = arg.startsWith('--') ? arg.indexOf('=') : -1;
        const name = eq > 0 ? arg.slice(0, eq) : arg;
        if (arg === '--json') options.json = true;
        else if (arg === '--help' || arg === '-h') options.help = true;
        else if (name === '--state-dir' || name === '--session-id') {
            const inline = eq > 0;
            const value = inline ? arg.slice(eq + 1) : argv[i + 1];
            // A following option (for example --state-dir -h) is a missing value, not a path.
            if (value === undefined || value === '' || (!inline && value.startsWith('-'))) {
                return { ok: false, error: `${name} requires a value` };
            }
            if (name === '--state-dir') options.stateDir = value;
            else options.sessionId = value;
            if (!inline) i += 1;
        } else {
            return { ok: false, error: `unknown option: ${arg}` };
        }
    }
    return { ok: true, options };
}

/**
 * Drop only trailing LF characters in linear time, matching shell $(...)
 * without quadratic regex backtracking on long interior runs of '\n'.
 * @param {string} value
 */
function stripTrailingNewlines(value) {
    let end = value.length;
    while (end > 0 && value.charCodeAt(end - 1) === 10) end -= 1;
    return end === value.length ? value : value.slice(0, end);
}

/**
 * Read a regular file of at most MAX_READ_BYTES, reporting whether a regular
 * file was rejected solely for exceeding MAX_READ_BYTES.
 * @param {string} file
 * @returns {{ file: CachedFile | null, oversized: boolean }}
 */
function readCachedFileStatus(file) {
    /** @type {number | undefined} */
    let fd;
    try {
        const stat = fs.lstatSync(file);
        if (!stat.isFile()) return { file: null, oversized: false };
        if (stat.size > MAX_READ_BYTES) return { file: null, oversized: true };
        // O_NOFOLLOW refuses a symlink swapped in after the lstat; O_NONBLOCK does the same for a FIFO.
        const flags = fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK ?? 0) | (fs.constants.O_NOFOLLOW ?? 0);
        fd = fs.openSync(file, flags);
        const fdStat = fs.fstatSync(fd);
        if (!fdStat.isFile() || fdStat.dev !== stat.dev || fdStat.ino !== stat.ino) {
            return { file: null, oversized: false };
        }
        if (fdStat.size > MAX_READ_BYTES) return { file: null, oversized: true };
        const buffer = Buffer.alloc(MAX_READ_BYTES + 1);
        let length = 0;
        while (length < buffer.length) {
            const read = fs.readSync(fd, buffer, length, buffer.length - length, length);
            if (read === 0) break;
            length += read;
        }
        if (length > MAX_READ_BYTES) return { file: null, oversized: true };
        return {
            file: { text: buffer.toString('utf8', 0, length), bytes: buffer.subarray(0, length), mtimeMs: fdStat.mtimeMs },
            oversized: false,
        };
    } catch {
        return { file: null, oversized: false };
    } finally {
        if (fd !== undefined) {
            try { fs.closeSync(fd); } catch { /* already closed */ }
        }
    }
}

/**
 * Read a regular file of at most MAX_READ_BYTES. Symlinks, FIFOs, sockets,
 * devices, directories, and oversized files return null instead of blocking,
 * throwing, or exposing a file outside the state directory.
 * @param {string} file
 * @returns {CachedFile | null}
 */
export function readCachedFile(file) {
    return readCachedFileStatus(file).file;
}

/**
 * @param {CachedFile | null} file
 * @returns {Record<string, any> | null}
 */
function parseObject(file) {
    if (!file) return null;
    try {
        const value = JSON.parse(file.text);
        return value && typeof value === 'object' && !Array.isArray(value) ? value : null;
    } catch {
        return null;
    }
}

/** @param {unknown} value */
function nonNegative(value) {
    const n = typeof value === 'string' && value.trim() !== '' ? Number(value) : value;
    return typeof n === 'number' && Number.isFinite(n) && n >= 0 ? n : null;
}

/** @param {number} n */
function saturate(n) {
    // Token and call totals stay schema integers instead of overflowing to Infinity (JSON null).
    return Math.min(n, Number.MAX_SAFE_INTEGER);
}

/** @param {unknown} value */
function count(value) {
    const n = nonNegative(value);
    return n === null ? 0 : saturate(Math.floor(n));
}

/** @param {unknown} value */
function str(value) {
    return typeof value === 'string' && value !== '' ? value : null;
}

/**
 * @param {number} ms
 * @returns {string | null} null for NaN or out-of-range times instead of a RangeError
 */
function iso(ms) {
    const date = new Date(ms);
    return Number.isNaN(date.getTime()) ? null : date.toISOString();
}

/** @param {number} value */
function money(value) {
    // Saturate instead of emitting Infinity, which JSON would serialize as null.
    if (!Number.isFinite(value)) return Number.MAX_VALUE;
    // Rounding to 1e-6 only matters for small values, and value * 1e6 overflows near 1.8e302.
    return Math.abs(value) < 1e12 ? Math.round(value * 1e6) / 1e6 : value;
}

/**
 * jq `.a // .b` printed with -r: the first value that is not null or false, as text.
 * @param {...unknown} values
 */
function jqText(...values) {
    const value = values.find(v => v !== undefined && v !== null && v !== false);
    return value === undefined ? '' : typeof value === 'string' ? value : JSON.stringify(value);
}

/** @param {string} file */
function exists(file) {
    try { fs.lstatSync(file); return true; } catch { return false; }
}

/**
 * True when the state directory and every directory between it and `relative`
 * are real directories. Ancestors above the state directory (macOS /var) are not checked.
 * @param {string} dir
 * @param {string} relative
 */
function stateDirsReal(dir, relative) {
    let current = path.resolve(dir);
    for (const part of ['', ...relative.split('/').slice(0, -1)]) {
        current = part ? path.join(current, part) : current;
        try { if (!fs.lstatSync(current).isDirectory()) return false; } catch { return false; }
    }
    return true;
}

/**
 * readCachedFileStatus for a path under a state directory; a symlinked directory supplies nothing.
 * @param {string} dir
 * @param {string} relative
 */
function readStateFileStatus(dir, relative) {
    return stateDirsReal(dir, relative)
        ? readCachedFileStatus(path.join(path.resolve(dir), relative))
        : { file: null, oversized: false };
}

/**
 * readCachedFile for a path under a state directory; a symlinked directory supplies nothing.
 * @param {string} dir
 * @param {string} relative
 */
function readStateFile(dir, relative) {
    return readStateFileStatus(dir, relative).file;
}

/**
 * @param {NodeJS.ProcessEnv} env
 * @param {string} home
 * @param {string | null | undefined} override
 */
export function resolveStateDirs(env, home, override) {
    const legacy = path.join(home, '.claude-octopus');
    if (override) return { stateDir: path.resolve(override), dirs: [path.resolve(override)] };
    // Match resolve_octopus_workspace in scripts/state-manager.sh: expand leading ~ only for
    // CLAUDE_PLUGIN_DATA and CLAUDE_OCTOPUS_WORKSPACE, leaving WORKSPACE_DIR and --state-dir untouched.
    const expandHome = (/** @type {string} */ value) => (value.startsWith('~') ? home + value.slice(1) : value);
    const pluginData = env.CLAUDE_PLUGIN_DATA ? expandHome(env.CLAUDE_PLUGIN_DATA) : '';
    const workspace = env.CLAUDE_OCTOPUS_WORKSPACE ? expandHome(env.CLAUDE_OCTOPUS_WORKSPACE) : '';
    const stateDir = path.resolve(pluginData || workspace || env.WORKSPACE_DIR || legacy);
    return { stateDir, dirs: stateDir === path.resolve(legacy) ? [stateDir] : [stateDir, path.resolve(legacy)] };
}

/**
 * First readable cache file among the state directories.
 * @param {string[]} dirs
 * @param {string} relative
 */
function firstCached(dirs, relative) {
    for (const dir of dirs) {
        const file = readStateFile(dir, relative);
        if (file) return file;
    }
    return null;
}

/**
 * @param {string[]} dirs
 * @param {NodeJS.ProcessEnv} env
 * @param {string | null} sessionId
 * @param {number} now
 * @returns {{
 *   workflow: { active: boolean, phase: string | null, status: string | null, session_id: string | null, updated_at: string | null },
 *   session: Record<string, any> | null,
 * }}
 */
function readWorkflow(dirs, env, sessionId, now) {
    // Same checks as octo_hook_workflow_active in scripts/lib/hook-activation.sh.
    const forced = TRUTHY.has(env.OCTOPUS_ACTIVE_WORKFLOW ?? '');
    const file = firstCached(dirs, 'session.json');
    const session = parseObject(file);
    if (!file || !session) {
        return {
            workflow: { active: forced, phase: null, status: null, session_id: null, updated_at: null },
            session: null,
        };
    }
    // $(jq -r ...) in the shell drops trailing newlines from each value.
    const shell = (/** @type {unknown[]} */ ...values) => stripTrailingNewlines(jqText(...values));
    const stateSession = shell(session.host_session_id);
    // hook-activation.sh captures the caller session through $(...) too.
    const callerSession = stripTrailingNewlines(sessionId ?? '');
    const mtimeSec = Number.isFinite(file.mtimeMs) ? Math.floor(file.mtimeMs / 1000) : NaN;
    const nowSec = Number.isFinite(now) ? Math.floor(now / 1000) : NaN;
    const expired = Number.isFinite(mtimeSec) && mtimeSec >= 0
        && Number.isFinite(nowSec) && nowSec >= 0
        && (nowSec - mtimeSec > 86400);
    const active = forced || (!expired && callerSession !== '' && stateSession !== '' && stateSession === callerSession
        && RUNNING_STATUSES.has(shell(session.status, session.workflow_status, session.phase_status))
        && !DONE_PHASES.has(shell(session.current_phase, session.phase)));
    return {
        workflow: {
            active,
            phase: str(session.current_phase) ?? str(session.phase),
            status: str(session.status) ?? str(session.workflow_status) ?? str(session.phase_status),
            session_id: str(session.host_session_id) ?? str(session.session_id),
            updated_at: str(session.updated_at) ?? str(session.last_updated) ?? iso(file.mtimeMs),
        },
        session: active ? session : null,
    };
}

const LEGACY_TIME = /^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}(\.[0-9]+)?(Z|[+-][0-9]{2}:?[0-9]{2})$/;
const LEGACY_INT = /^([0-9]+|null|unknown)?$/;
const LEGACY_COST = /^([0-9]+([.][0-9]+)?([eE][+-]?[0-9]+)?|null|unknown)?$/;

/**
 * timestamp|agent|model|phase|role|input|output|total|cost|duration[|account], as cost.sh wrote it.
 * U+FFFD marks bytes that were not valid UTF-8.
 * @param {string[]} fields
 * @param {string} line
 */
function isLegacyRow(fields, line) {
    return (fields.length === 10 || fields.length === 11) && !line.includes('\uFFFD')
        && LEGACY_TIME.test(fields[0]) && PROVIDER_ID.test(fields[1])
        && [5, 6, 7, 9].every(i => LEGACY_INT.test(fields[i])) && LEGACY_COST.test(fields[8]);
}

/**
 * Rebuild one record per call from the append-only usage ledger, following
 * scripts/helpers/usage-ledger.py: the first terminal event per call_id wins.
 * Each record's `seq` is the line that set its current state, so callers can
 * order outcomes by when they finished rather than when they were reserved.
 * Raw bytes are split on 0x0a and each line decoded strictly; a line that is not
 * valid UTF-8 is corruption and skipped before either parser sees it.
 * @param {string | Uint8Array} input
 */
export function reconcileUsageLog(input) {
    /** @type {Map<string, Record<string, any>>} */
    const records = new Map();
    const decoder = new TextDecoder('utf-8', { fatal: true });
    /** @type {(string | null)[]} */
    const lines = typeof input === 'string' ? input.split('\n') : [];
    if (typeof input !== 'string') {
        for (let start = 0; start <= input.length;) {
            let end = input.indexOf(0x0a, start);
            if (end === -1) end = input.length;
            try { lines.push(decoder.decode(input.subarray(start, end))); } catch { lines.push(null); }
            start = end + 1;
        }
    }
    lines.forEach((raw, index) => {
        if (raw === null) return;
        const line = raw.trim();
        if (!line) return;
        if (!line.startsWith('{')) {
            const fields = line.split('|');
            // Unlike usage-ledger.py, a row unlike the old cost.sh writer's is corruption, not a call.
            if (!isLegacyRow(fields, line)) return;
            records.set(`legacy-row-${index + 1}`, {
                agent: str(fields[1]), state: 'legacy', timestamp: str(fields[0]), seq: index,
                total_tokens: nonNegative(fields[7]), cost_usd: nonNegative(fields[8]),
            });
            return;
        }
        /** @type {any} */
        let event;
        try { event = JSON.parse(line); } catch { return; }
        if (!event || event.schema !== 'octopus/usage-event-v2' || !str(event.call_id)) return;
        const usage = event.usage && typeof event.usage === 'object' ? event.usage : {};
        const incoming = {
            agent: str(event.agent), state: str(event.state), timestamp: str(event.timestamp), seq: index,
            total_tokens: nonNegative(usage.total), cost_usd: nonNegative(event.cost_usd),
        };
        const current = records.get(event.call_id);
        if (!current) {
            records.set(event.call_id, incoming);
        } else if (TERMINAL_STATES.has(incoming.state ?? '') && !TERMINAL_STATES.has(current.state ?? '')) {
            current.state = incoming.state;
            current.seq = index;
            current.timestamp = incoming.timestamp ?? current.timestamp;
            if (incoming.agent) current.agent = incoming.agent;
            if (incoming.state === 'completed') {
                // usage-ledger.py: a completed event replaces the reservation estimate, even with unknown values.
                current.total_tokens = incoming.total_tokens;
                current.cost_usd = incoming.cost_usd;
            } else {
                if (incoming.total_tokens !== null) current.total_tokens = incoming.total_tokens;
                if (incoming.cost_usd !== null) current.cost_usd = incoming.cost_usd;
            }
        }
    });
    return [...records.values()];
}

/**
 * @param {Map<string, ProviderSpend>} byProvider keyed by provider id; a Map so ids such as __proto__ are plain keys
 * @param {unknown} agent
 * @param {unknown} cost
 * @param {unknown} tokens
 * @param {number} [calls]
 */
function addSpend(byProvider, agent, cost, tokens, calls = 1) {
    const id = str(agent);
    if (!id || !PROVIDER_ID.test(id)) return;
    let row = byProvider.get(id);
    if (!row) byProvider.set(id, row = { cost_usd: 0, calls: 0, tokens: 0 });
    // Raw sum; money() rounds once at output so many tiny calls are not each rounded away.
    row.cost_usd += nonNegative(cost) ?? 0;
    row.calls = saturate(row.calls + calls);
    row.tokens = saturate(row.tokens + count(tokens));
}

/**
 * @typedef {{ agent: string | null, state: string | null, timestamp: string | null, seq: number, total_tokens: number | null, cost_usd: number | null }} UsageRecord
 * @typedef {{
 *   lineCount: number,
 *   totals: { cost: number, hasNumericCost: boolean, calls: number, tokens: number, byProvider: Map<string, ProviderSpend> },
 *   pending: Map<string, UsageRecord>,
 *   terminalIds: Set<string>,
 *   providerLast: Map<string, UsageRecord>,
 * }} UsageAccumulator
 */

/** @returns {UsageAccumulator} */
function createUsageAccumulator() {
    return {
        lineCount: 0,
        totals: { cost: 0, hasNumericCost: false, calls: 0, tokens: 0, byProvider: new Map() },
        pending: new Map(),
        terminalIds: new Set(),
        providerLast: new Map(),
    };
}

/**
 * Shallow-clone an accumulator for folding an uncommitted trailing line.
 * @param {UsageAccumulator} acc
 * @returns {UsageAccumulator}
 */
function cloneUsageAccumulator(acc) {
    /** @type {Map<string, ProviderSpend>} */
    const byProvider = new Map();
    for (const [id, row] of acc.totals.byProvider) byProvider.set(id, { ...row });
    /** @type {Map<string, UsageRecord>} */
    const pending = new Map();
    for (const [id, rec] of acc.pending) pending.set(id, { ...rec });
    /** @type {Map<string, UsageRecord>} */
    const providerLast = new Map();
    for (const [id, rec] of acc.providerLast) providerLast.set(id, { ...rec });
    return {
        lineCount: acc.lineCount,
        totals: {
            cost: acc.totals.cost,
            hasNumericCost: acc.totals.hasNumericCost,
            calls: acc.totals.calls,
            tokens: acc.totals.tokens,
            byProvider,
        },
        pending,
        terminalIds: new Set(acc.terminalIds),
        providerLast,
    };
}

/**
 * Whether a record is finalized (legacy row or terminal v2 event) and eligible
 * to be committed once no earlier pending call remains ahead of it.
 * @param {UsageRecord} record
 */
function isFinalizedRecord(record) {
    return record.state === 'legacy' || TERMINAL_STATES.has(record.state ?? '');
}

/**
 * Record the latest terminal non-cancelled outcome per provider by sequence order.
 * @param {UsageAccumulator} acc
 * @param {UsageRecord} record
 */
function recordProviderLast(acc, record) {
    if (record.agent && TERMINAL_STATES.has(record.state ?? '') && record.state !== 'cancelled') {
        const prev = acc.providerLast.get(record.agent);
        if (!prev || record.seq >= prev.seq) {
            acc.providerLast.set(record.agent, { ...record });
        }
    }
}

/**
 * Fold a finalized (terminal or legacy) usage record into accumulator totals.
 * @param {UsageAccumulator} acc
 * @param {UsageRecord} record
 */
function commitUsageRecord(acc, record) {
    if (record.cost_usd !== null) {
        acc.totals.cost += record.cost_usd;
        acc.totals.hasNumericCost = true;
    }
    acc.totals.calls = saturate(acc.totals.calls + 1);
    acc.totals.tokens = saturate(acc.totals.tokens + count(record.total_tokens));
    addSpend(acc.totals.byProvider, record.agent, record.cost_usd, record.total_tokens);
    recordProviderLast(acc, record);
}

/**
 * Flush finalized records from the head of `acc.pending` in first-seen order
 * until the earliest still-pending call is reached, preserving reconcileUsageLog
 * floating-point accumulation order across out-of-order completions.
 * @param {UsageAccumulator} acc
 */
function flushOrderedRecords(acc) {
    for (const [id, record] of acc.pending) {
        if (!isFinalizedRecord(record)) break;
        acc.pending.delete(id);
        commitUsageRecord(acc, record);
    }
}

/**
 * Fold one decoded ledger line into an accumulator, matching reconcileUsageLog().
 * @param {UsageAccumulator} acc
 * @param {string | null} raw
 * @param {number} lineIndex
 */
function foldUsageLine(acc, raw, lineIndex) {
    if (raw === null) return;
    const line = raw.trim();
    if (!line) return;
    if (!line.startsWith('{')) {
        const fields = line.split('|');
        if (!isLegacyRow(fields, line)) return;
        const legacyRecord = {
            agent: str(fields[1]), state: 'legacy', timestamp: str(fields[0]), seq: lineIndex,
            total_tokens: nonNegative(fields[7]), cost_usd: nonNegative(fields[8]),
        };
        if (acc.pending.size === 0) {
            commitUsageRecord(acc, legacyRecord);
        } else {
            acc.pending.set(`legacy-row-${lineIndex + 1}`, legacyRecord);
        }
        return;
    }
    /** @type {any} */
    let event;
    try { event = JSON.parse(line); } catch { return; }
    const callId = event && event.schema === 'octopus/usage-event-v2' ? str(event.call_id) : null;
    if (!callId) return;
    if (acc.terminalIds.has(callId)) return;
    const usage = event.usage && typeof event.usage === 'object' ? event.usage : {};
    /** @type {UsageRecord} */
    const incoming = {
        agent: str(event.agent), state: str(event.state), timestamp: str(event.timestamp), seq: lineIndex,
        total_tokens: nonNegative(usage.total), cost_usd: nonNegative(event.cost_usd),
    };
    const isTerminal = TERMINAL_STATES.has(incoming.state ?? '');
    const current = acc.pending.get(callId);
    if (!current) {
        if (isTerminal) {
            acc.terminalIds.add(callId);
            recordProviderLast(acc, incoming);
            if (acc.pending.size === 0) {
                commitUsageRecord(acc, incoming);
            } else {
                acc.pending.set(callId, incoming);
            }
        } else {
            acc.pending.set(callId, incoming);
        }
    } else if (isTerminal) {
        current.state = incoming.state;
        current.seq = lineIndex;
        current.timestamp = incoming.timestamp ?? current.timestamp;
        if (incoming.agent) current.agent = incoming.agent;
        if (incoming.state === 'completed') {
            current.total_tokens = incoming.total_tokens;
            current.cost_usd = incoming.cost_usd;
        } else {
            if (incoming.total_tokens !== null) current.total_tokens = incoming.total_tokens;
            if (incoming.cost_usd !== null) current.cost_usd = incoming.cost_usd;
        }
        acc.terminalIds.add(callId);
        recordProviderLast(acc, current);
        flushOrderedRecords(acc);
    }
}

/**
 * Fold newline-terminated complete UTF-8 lines from `bytes` into `acc`.
 * @param {UsageAccumulator} acc
 * @param {Uint8Array} bytes
 */
function foldCompleteUsageBytes(acc, bytes) {
    if (bytes.length === 0) return;
    const decoder = new TextDecoder('utf-8', { fatal: true });
    let start = 0;
    while (start < bytes.length) {
        const end = bytes.indexOf(0x0a, start);
        if (end === -1) break;
        /** @type {string | null} */
        let decoded = null;
        try { decoded = decoder.decode(bytes.subarray(start, end)); } catch { decoded = null; }
        foldUsageLine(acc, decoded, acc.lineCount);
        acc.lineCount += 1;
        start = end + 1;
    }
}

/**
 * Materialize spend totals and provider records from finalized + pending calls.
 * @param {UsageAccumulator} acc
 */
function materializeUsageAccumulator(acc) {
    /** @type {Map<string, ProviderSpend>} */
    const byProvider = new Map();
    for (const [id, row] of acc.totals.byProvider) byProvider.set(id, { ...row });
    let cost = acc.totals.cost;
    let hasNumericCost = acc.totals.hasNumericCost;
    let calls = acc.totals.calls;
    let tokens = acc.totals.tokens;
    for (const record of acc.pending.values()) {
        if (record.cost_usd !== null) {
            cost += record.cost_usd;
            hasNumericCost = true;
        }
        calls = saturate(calls + 1);
        tokens = saturate(tokens + count(record.total_tokens));
        addSpend(byProvider, record.agent, record.cost_usd, record.total_tokens);
    }
    return {
        totals: { cost, hasNumericCost, calls, tokens, byProvider },
        records: [...acc.providerLast.values()],
    };
}

/**
 * Stream bytes `[0, offset)` on `fd` in a single pass, verifying the SHA-256
 * digest against `expectedHash` and optionally priming a second hasher over
 * the same prefix so append-only updates can hash the new committed bytes
 * without reading `[0, offset)` a second time.
 * @param {number} fd
 * @param {number} offset
 * @param {string} expectedHash
 * @param {boolean} primeNext
 * @returns {{ ok: boolean, nextHash: crypto.Hash | null }}
 */
function verifyPrefixHash(fd, offset, expectedHash, primeNext) {
    const oldHash = crypto.createHash('sha256');
    const nextHash = primeNext ? crypto.createHash('sha256') : null;
    if (offset > 0) {
        const chunkSize = Math.min(offset, 65536);
        const buf = Buffer.allocUnsafe(chunkSize);
        let pos = 0;
        while (pos < offset) {
            const toRead = Math.min(chunkSize, offset - pos);
            const n = fs.readSync(fd, buf, 0, toRead, pos);
            if (n === 0) return { ok: false, nextHash: null };
            const slice = n === buf.length ? buf : buf.subarray(0, n);
            oldHash.update(slice);
            if (nextHash) nextHash.update(slice);
            pos += n;
        }
    }
    if (oldHash.digest('hex') !== expectedHash) {
        return { ok: false, nextHash: null };
    }
    return { ok: true, nextHash };
}

/**
 * Validate a serialized usage record from a checkpoint.
 * @param {unknown} value
 * @returns {UsageRecord | null}
 */
function parseCheckpointRecord(value) {
    if (!value || typeof value !== 'object' || Array.isArray(value)) return null;
    const rec = /** @type {Record<string, unknown>} */ (value);
    if (!Number.isSafeInteger(rec.seq) || /** @type {number} */ (rec.seq) < 0) return null;
    const totalTokens = rec.total_tokens === null ? null : nonNegative(rec.total_tokens);
    if (rec.total_tokens !== null && totalTokens === null) return null;
    const costUsd = rec.cost_usd === null ? null : nonNegative(rec.cost_usd);
    if (rec.cost_usd !== null && costUsd === null) return null;
    return {
        agent: rec.agent === null ? null : str(rec.agent),
        state: rec.state === null ? null : str(rec.state),
        timestamp: rec.timestamp === null ? null : str(rec.timestamp),
        seq: /** @type {number} */ (rec.seq),
        total_tokens: totalTokens,
        cost_usd: costUsd,
    };
}

/**
 * Load and validate a per-session usage checkpoint if it matches `fdStat`.
 * Always verifies `prefixHash` on both unchanged and appended files in a single
 * streaming pass (returning a primed hasher on append so `[0, offset)` is never
 * read twice).
 * @param {string} dir
 * @param {string} logPath
 * @param {number} fd
 * @param {fs.Stats} fdStat
 * @returns {{ acc: UsageAccumulator, offset: number, mtimeMs: number, unchanged: boolean, nextHash: crypto.Hash | null } | null}
 */
function loadUsageCheckpoint(dir, logPath, fd, fdStat) {
    const raw = parseObject(readStateFile(dir, USAGE_CHECKPOINT_FILENAME));
    if (!raw || raw.version !== 2 || raw.logPath !== logPath) return null;
    if (raw.dev !== fdStat.dev || raw.ino !== fdStat.ino) return null;
    if (!Number.isSafeInteger(raw.offset) || raw.offset < 0 || raw.offset > fdStat.size) return null;
    if (!Number.isSafeInteger(raw.lineCount) || raw.lineCount < 0) return null;
    if (typeof raw.mtimeMs !== 'number' || !Number.isFinite(raw.mtimeMs)) return null;
    if (typeof raw.ctimeMs !== 'number' || !Number.isFinite(raw.ctimeMs)) return null;
    if (typeof raw.prefixHash !== 'string' || !SHA256_HEX.test(raw.prefixHash)) return null;
    if (!raw.totals || typeof raw.totals !== 'object' || Array.isArray(raw.totals)) return null;
    if (!Array.isArray(raw.totals.byProvider) || !Array.isArray(raw.calls)
        || !Array.isArray(raw.terminalCallIds) || !Array.isArray(raw.providerLast)) {
        return null;
    }

    const totalCost = nonNegative(raw.totals.cost);
    const hasNumericCost = typeof raw.totals.hasNumericCost === 'boolean' ? raw.totals.hasNumericCost : null;
    const totalCalls = Number.isSafeInteger(raw.totals.calls) && raw.totals.calls >= 0 ? raw.totals.calls : null;
    const totalTokens = Number.isSafeInteger(raw.totals.tokens) && raw.totals.tokens >= 0 ? raw.totals.tokens : null;
    if (totalCost === null || hasNumericCost === null || (!hasNumericCost && totalCost > 0)
        || totalCalls === null || totalTokens === null) {
        return null;
    }

    const acc = createUsageAccumulator();
    acc.lineCount = raw.lineCount;
    acc.totals.cost = totalCost;
    acc.totals.hasNumericCost = hasNumericCost;
    acc.totals.calls = totalCalls;
    acc.totals.tokens = totalTokens;

    for (const entry of raw.totals.byProvider) {
        if (!Array.isArray(entry) || entry.length !== 2 || typeof entry[0] !== 'string' || !PROVIDER_ID.test(entry[0])) return null;
        const row = entry[1];
        if (!row || typeof row !== 'object' || Array.isArray(row)) return null;
        const rowCost = nonNegative(row.cost_usd);
        if (rowCost === null || !Number.isSafeInteger(row.calls) || row.calls < 0
            || !Number.isSafeInteger(row.tokens) || row.tokens < 0) return null;
        acc.totals.byProvider.set(entry[0], { cost_usd: rowCost, calls: row.calls, tokens: row.tokens });
    }
    for (const entry of raw.calls) {
        if (!Array.isArray(entry) || entry.length !== 2 || typeof entry[0] !== 'string' || entry[0] === '') return null;
        const parsed = parseCheckpointRecord(entry[1]);
        if (!parsed) return null;
        acc.pending.set(entry[0], parsed);
    }
    for (const id of raw.terminalCallIds) {
        if (typeof id !== 'string' || id === '') return null;
        acc.terminalIds.add(id);
    }
    for (const entry of raw.providerLast) {
        if (!Array.isArray(entry) || entry.length !== 2 || typeof entry[0] !== 'string' || entry[0] === '') return null;
        const parsed = parseCheckpointRecord(entry[1]);
        if (!parsed) return null;
        acc.providerLast.set(entry[0], parsed);
    }

    if (fdStat.size === raw.offset) {
        if (fdStat.mtimeMs !== raw.mtimeMs || fdStat.ctimeMs !== raw.ctimeMs) {
            return null;
        }
        // Always verify prefixHash on unchanged size/timestamps so delayed
        // same-size/same-mtime overwrites or restored files never return stale totals.
        const verified = verifyPrefixHash(fd, raw.offset, raw.prefixHash, false);
        if (!verified.ok) return null;
        return { acc, offset: raw.offset, mtimeMs: raw.mtimeMs, unchanged: true, nextHash: null };
    }
    // Single-pass append verification: verify committed prefix SHA-256 while
    // priming `nextHash` with bytes `[0, raw.offset)` so writing the updated
    // checkpoint only hashes the appended complete delta bytes.
    const verified = verifyPrefixHash(fd, raw.offset, raw.prefixHash, true);
    if (!verified.ok || !verified.nextHash) {
        return null;
    }
    return { acc, offset: raw.offset, mtimeMs: raw.mtimeMs, unchanged: false, nextHash: verified.nextHash };
}

/**
 * Atomically persist the usage checkpoint with mode 0600, refusing symlinks
 * and silently ignoring read-only or non-writable directories.
 * @param {string} dir
 * @param {string} logPath
 * @param {fs.Stats} fdStat
 * @param {number} committedOffset
 * @param {string} prefixHash
 * @param {UsageAccumulator} acc
 */
function writeUsageCheckpoint(dir, logPath, fdStat, committedOffset, prefixHash, acc) {
    if (!stateDirsReal(dir, USAGE_CHECKPOINT_FILENAME)) return;
    if (!SHA256_HEX.test(prefixHash)) return;
    if (!Number.isFinite(acc.totals.cost)) return;
    for (const row of acc.totals.byProvider.values()) {
        if (!Number.isFinite(row.cost_usd)) return;
    }
    const resolvedDir = path.resolve(dir);
    const cpPath = path.join(resolvedDir, USAGE_CHECKPOINT_FILENAME);
    try {
        const existing = fs.lstatSync(cpPath);
        if (!existing.isFile()) return;
    } catch (err) {
        if (/** @type {NodeJS.ErrnoException} */ (err)?.code !== 'ENOENT') return;
    }
    const payload = JSON.stringify({
        version: 2,
        logPath,
        dev: fdStat.dev,
        ino: fdStat.ino,
        mtimeMs: fdStat.mtimeMs,
        ctimeMs: fdStat.ctimeMs,
        offset: committedOffset,
        lineCount: acc.lineCount,
        prefixHash,
        totals: {
            cost: acc.totals.cost,
            hasNumericCost: acc.totals.hasNumericCost,
            calls: acc.totals.calls,
            tokens: acc.totals.tokens,
            byProvider: [...acc.totals.byProvider.entries()],
        },
        calls: [...acc.pending.entries()],
        terminalCallIds: [...acc.terminalIds],
        providerLast: [...acc.providerLast.entries()],
    });
    if (Buffer.byteLength(payload, 'utf8') > MAX_READ_BYTES) return;

    const tmpPath = path.join(
        resolvedDir,
        `.${USAGE_CHECKPOINT_FILENAME}.${process.pid}.${crypto.randomBytes(6).toString('hex')}.tmp`,
    );
    /** @type {number | undefined} */
    let tmpFd;
    try {
        const flags = fs.constants.O_WRONLY | fs.constants.O_CREAT | fs.constants.O_EXCL | (fs.constants.O_NOFOLLOW ?? 0);
        tmpFd = fs.openSync(tmpPath, flags, 0o600);
        fs.writeFileSync(tmpFd, payload, 'utf8');
        fs.closeSync(tmpFd);
        tmpFd = undefined;
        fs.chmodSync(tmpPath, 0o600);
        try {
            const targetStat = fs.lstatSync(cpPath);
            if (!targetStat.isFile()) {
                fs.unlinkSync(tmpPath);
                return;
            }
        } catch (err) {
            if (/** @type {NodeJS.ErrnoException} */ (err)?.code !== 'ENOENT') {
                fs.unlinkSync(tmpPath);
                return;
            }
        }
        fs.renameSync(tmpPath, cpPath);
    } catch {
        if (tmpFd !== undefined) {
            try { fs.closeSync(tmpFd); } catch { /* ignore */ }
        }
        try { fs.unlinkSync(tmpPath); } catch { /* ignore */ }
    }
}

/**
 * Read and reconcile `usage-session.json.log` using a per-session checkpoint:
 * verifies the committed prefix SHA-256 in a single streaming pass (priming
 * the next digest without re-reading `[0, cp.offset)`) and parses only the
 * newly appended delta bytes `[cp.offset, stat.size)`. Falls back cleanly to a
 * full scan on rotation, truncation, overwrite, or corrupt checkpoint, and
 * never fails when the state directory is read-only.
 * @param {string} dir
 * @returns {{
 *   ledgerCoverage: 'complete' | 'absent' | 'unavailable',
 *   candidate: { totals: { cost: number, hasNumericCost: boolean, calls: number, tokens: number, byProvider: Map<string, ProviderSpend> }, source: string, records: UsageRecord[] } | null,
 * }}
 */
function readUsageLogIncremental(dir) {
    if (!stateDirsReal(dir, 'usage-session.json.log')) {
        return { ledgerCoverage: 'absent', candidate: null };
    }
    const logPath = path.join(path.resolve(dir), 'usage-session.json.log');
    /** @type {number | undefined} */
    let fd;
    try {
        const stat = fs.lstatSync(logPath);
        if (!stat.isFile()) return { ledgerCoverage: 'absent', candidate: null };
        if (stat.size > MAX_READ_BYTES) return { ledgerCoverage: 'unavailable', candidate: null };
        const flags = fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK ?? 0) | (fs.constants.O_NOFOLLOW ?? 0);
        fd = fs.openSync(logPath, flags);
        const fdStat = fs.fstatSync(fd);
        if (!fdStat.isFile() || fdStat.dev !== stat.dev || fdStat.ino !== stat.ino) {
            return { ledgerCoverage: 'absent', candidate: null };
        }
        if (fdStat.size > MAX_READ_BYTES) return { ledgerCoverage: 'unavailable', candidate: null };

        const checkpoint = loadUsageCheckpoint(dir, logPath, fd, fdStat);
        if (checkpoint && checkpoint.unchanged) {
            const view = materializeUsageAccumulator(checkpoint.acc);
            return {
                ledgerCoverage: 'complete',
                candidate: view.totals.calls > 0
                    ? { totals: view.totals, source: 'usage-session.json.log', records: view.records }
                    : null,
            };
        }

        const startOffset = checkpoint ? checkpoint.offset : 0;
        const acc = checkpoint ? checkpoint.acc : createUsageAccumulator();
        const nextHash = checkpoint?.nextHash ?? crypto.createHash('sha256');
        const maxRemaining = MAX_READ_BYTES - startOffset;
        const deltaBuf = Buffer.alloc(maxRemaining + 1);
        let deltaLen = 0;
        while (deltaLen < deltaBuf.length) {
            const n = fs.readSync(fd, deltaBuf, deltaLen, deltaBuf.length - deltaLen, startOffset + deltaLen);
            if (n === 0) break;
            deltaLen += n;
        }
        if (deltaLen > maxRemaining) return { ledgerCoverage: 'unavailable', candidate: null };

        const delta = deltaBuf.subarray(0, deltaLen);
        const lastLf = delta.lastIndexOf(0x0a);
        const completeBytes = lastLf >= 0 ? delta.subarray(0, lastLf + 1) : Buffer.alloc(0);
        const tailBytes = lastLf >= 0 ? delta.subarray(lastLf + 1) : delta;

        foldCompleteUsageBytes(acc, completeBytes);
        const committedOffset = startOffset + completeBytes.length;

        if (fdStat.size > 0 && (!checkpoint || committedOffset !== checkpoint.offset || fdStat.mtimeMs !== checkpoint.mtimeMs)) {
            if (completeBytes.length > 0) nextHash.update(completeBytes);
            writeUsageCheckpoint(dir, logPath, fdStat, committedOffset, nextHash.digest('hex'), acc);
        }

        let effectiveAcc = acc;
        if (tailBytes.length > 0) {
            effectiveAcc = cloneUsageAccumulator(acc);
            const decoder = new TextDecoder('utf-8', { fatal: true });
            /** @type {string | null} */
            let decoded = null;
            try { decoded = decoder.decode(tailBytes); } catch { decoded = null; }
            foldUsageLine(effectiveAcc, decoded, effectiveAcc.lineCount);
        }

        const view = materializeUsageAccumulator(effectiveAcc);
        return {
            ledgerCoverage: 'complete',
            candidate: view.totals.calls > 0
                ? { totals: view.totals, source: 'usage-session.json.log', records: view.records }
                : null,
        };
    } catch {
        return { ledgerCoverage: 'absent', candidate: null };
    } finally {
        if (fd !== undefined) {
            try { fs.closeSync(fd); } catch { /* already closed */ }
        }
    }
}

/**
 * Spend sources in one state directory, most detailed first, plus ledger read coverage.
 * @param {string} dir
 * @returns {{
 *   candidates: { totals: { cost: number, hasNumericCost?: boolean, calls: number, tokens: number, byProvider: Map<string, ProviderSpend> }, measuredCost: number | null, source: string, records?: Record<string, any>[] }[],
 *   ledgerCoverage: 'complete' | 'absent' | 'unavailable',
 * }}
 */
function spendCandidates(dir) {
    const candidates = [];
    const { ledgerCoverage, candidate: logCandidate } = readUsageLogIncremental(dir);
    if (logCandidate) {
        candidates.push({
            ...logCandidate,
            measuredCost: logCandidate.totals.hasNumericCost ? logCandidate.totals.cost : null,
        });
    }
    const usage = parseObject(readStateFile(dir, 'usage-session.json'));
    if (usage) {
        /** @type {Map<string, ProviderSpend>} */
        const byProvider = new Map();
        if (usage.by_agent && typeof usage.by_agent === 'object') {
            for (const [agent, row] of Object.entries(usage.by_agent)) {
                if (row && typeof row === 'object') {
                    addSpend(byProvider, agent, row.cost_usd ?? row.cost, row.tokens ?? row.total_tokens, count(row.calls));
                }
            }
        }
        const measuredCost = nonNegative(usage.total_cost_usd ?? usage.total_cost_estimated);
        candidates.push({
            totals: {
                cost: measuredCost ?? 0,
                calls: count(usage.total_calls),
                tokens: count(usage.total_tokens ?? usage.total_tokens_estimated),
                byProvider,
            },
            measuredCost,
            source: 'usage-session.json',
        });
    }
    const metrics = parseObject(readStateFile(dir, 'metrics-session.json'));
    if (metrics) {
        const totals = metrics.totals && typeof metrics.totals === 'object' ? metrics.totals : {};
        /** @type {Map<string, ProviderSpend>} */
        const byProvider = new Map();
        if (Array.isArray(metrics.phases)) {
            for (const phase of metrics.phases) {
                if (phase && typeof phase === 'object') {
                    addSpend(byProvider, phase.agent, phase.estimated_cost_usd, phase.estimated_tokens);
                }
            }
        }
        const measuredCost = nonNegative(totals.estimated_cost_usd);
        candidates.push({
            totals: {
                cost: measuredCost ?? 0,
                calls: count(totals.agent_calls),
                tokens: count(totals.estimated_tokens),
                byProvider,
            },
            measuredCost,
            source: 'metrics-session.json',
        });
    }
    return { candidates, ledgerCoverage };
}

/**
 * True when the environment represents a Claude Code session (matching
 * _octo_in_claude_context in scripts/lib/user-config.sh).
 * @param {NodeJS.ProcessEnv} env
 */
export function inClaudeContext(env) {
    if (env.OCTOPUS_HOST) {
        return env.OCTOPUS_HOST === 'claude' || env.OCTOPUS_HOST === 'claude-code';
    }
    if (env.DROID_PLUGIN_ROOT || env.CODEX_THREAD_ID || env.CODEX_SESSION_ID
        || env.CODEX_SANDBOX || env.CODEX_PLUGIN_ROOT) {
        return false;
    }
    const root = env.CLAUDE_PLUGIN_ROOT || '';
    if (root.includes('/.codex/') || root.includes('/codex-skills')) return false;
    const codexHome = (env.CODEX_HOME || '').replace(/\/$/, '');
    if (codexHome && root.startsWith(`${codexHome}/plugins/cache/`)) {
        return false;
    }
    return Boolean(env.CLAUDECODE || env.CLAUDE_CODE_ENTRYPOINT || env.CLAUDE_CODE_SESSION_ID
        || env.CLAUDE_PLUGIN_DATA || env.CLAUDE_SESSION_ID || env.CLAUDE_PLUGIN_ROOT);
}

/**
 * Read raw OS bytes of an environment variable from /proc/self/environ on Linux
 * when Node's UTF-8 decoding introduced U+FFFD replacement characters.
 * @param {string} name
 * @returns {Buffer | null}
 */
function readRawEnvBytes(name) {
    if (process.platform !== 'linux') return null;
    try {
        const raw = fs.readFileSync('/proc/self/environ');
        const prefix = Buffer.from(`${name}=`, 'utf8');
        let start = 0;
        while (start < raw.length) {
            let end = raw.indexOf(0, start);
            if (end === -1) end = raw.length;
            if (end - start >= prefix.length && raw.subarray(start, start + prefix.length).equals(prefix)) {
                return raw.subarray(start + prefix.length, end);
            }
            start = end + 1;
        }
    } catch { /* procfs unavailable */ }
    return null;
}

/**
 * Filename of the per-CLAUDE_CONFIG_DIR HOME snapshot mirror under ~/.claude-octopus,
 * matching octo_plugin_config_mirror_path in scripts/lib/plugin-config-path.sh.
 * @param {NodeJS.ProcessEnv} env
 * @param {string} home
 */
export function pluginConfigMirrorName(env, home) {
    /** @type {Buffer} */
    let homeBytes;
    if (env === process.env && home === (env.HOME || '') && home.includes('\uFFFD')) {
        const rawHome = readRawEnvBytes('HOME');
        homeBytes = rawHome && rawHome.toString('utf8') === home ? rawHome : Buffer.from(home, 'utf8');
    } else {
        homeBytes = Buffer.from(home, 'utf8');
    }
    const homeTrimmed = homeBytes.length > 0 && homeBytes[homeBytes.length - 1] === 0x2f
        ? homeBytes.subarray(0, homeBytes.length - 1)
        : homeBytes;
    const defaultProfile = Buffer.concat([homeTrimmed, Buffer.from('/.claude', 'utf8')]);
    /** @type {Buffer} */
    let profileBytes;
    const rawProfileStr = env.CLAUDE_CONFIG_DIR || '';
    if (env === process.env && rawProfileStr.includes('\uFFFD')) {
        const rawProfile = readRawEnvBytes('CLAUDE_CONFIG_DIR');
        profileBytes = rawProfile && rawProfile.toString('utf8') === rawProfileStr
            ? rawProfile
            : Buffer.from(rawProfileStr, 'utf8');
    } else {
        profileBytes = Buffer.from(rawProfileStr, 'utf8');
    }
    let end = profileBytes.length;
    while (end > 1 && profileBytes[end - 1] === 0x2f) end -= 1;
    profileBytes = profileBytes.subarray(0, end);
    if (profileBytes.length > 0 && !profileBytes.equals(defaultProfile)) {
        const digest = crypto.createHash('sha256').update(profileBytes).digest('hex');
        return `plugin-user-config-${digest}.json`;
    }
    return 'plugin-user-config.json';
}

/**
 * max_cost_usd from <dir>/<filename> as _octo_user_config_scalar prints it, or ''
 * when absent, null, "", or not a scalar. false is present (jq keeps it) and disables the budget.
 * @param {string} dir
 * @param {string} [filename]
 */
function configBudget(dir, filename = 'user-config.json') {
    const config = parseObject(readStateFile(dir, filename));
    if (!config || !Object.hasOwn(config, 'max_cost_usd')) return '';
    const value = config.max_cost_usd;
    if (typeof value === 'string') return stripTrailingNewlines(value);
    return typeof value === 'boolean' || typeof value === 'number' ? JSON.stringify(value) : '';
}

/**
 * Same precedence and validation as octo_user_config_resolve max_cost_usd and
 * hooks/budget-gate.sh from PR 3.1: the first nonempty value wins, and a zero,
 * negative, or non-numeric value disables the budget instead of falling through.
 * @param {NodeJS.ProcessEnv} env
 * @param {string} home
 * @param {string | null} [stateDirOverride] explicit --state-dir; its user-config.json is the only file read
 * @returns {number | null}
 */
export function resolveBudget(env, home, stateDirOverride = null) {
    let value = env.OCTOPUS_MAX_COST_USD || env.CLAUDE_PLUGIN_OPTION_MAX_COST_USD || '';
    if (!value && stateDirOverride) {
        value = configBudget(stateDirOverride);
    } else if (!value) {
        const legacyDir = path.join(home, '.claude-octopus');
        if (inClaudeContext(env)) {
            if (env.CLAUDE_PLUGIN_DATA) {
                value = configBudget(env.CLAUDE_PLUGIN_DATA);
            } else {
                value = configBudget(legacyDir, pluginConfigMirrorName(env, home));
            }
        }
        value ||= configBudget(legacyDir);
    }
    value = stripTrailingNewlines(value);
    if (value.startsWith('.')) value = `0${value}`;
    if (!/^[0-9]+([.][0-9]+)?([eE][+-]?[0-9]+)?$/.test(value)) return null;
    if (/^0+([.]0+)?([eE][+-]?[0-9]+)?$/.test(value)) return null;
    const budget = Number(value);
    if (!Number.isFinite(budget)) return null;
    return budget > 0 ? budget : Number.MIN_VALUE;
}

/**
 * @param {number} cost
 * @param {number | null} budget
 * @returns {'none' | 'ok' | 'warning' | 'over'}
 */
export function budgetStatus(cost, budget) {
    if (budget === null || !(budget > 0)) return 'none';
    if (cost >= budget) return 'over';
    if (cost >= budget * 0.8) return 'warning';
    return 'ok';
}

/**
 * Last metadata row per provider, as `awk '$1 == provider { row = $0 }'` then `cut -f2,3` see it.
 * @param {string} text
 */
function metaRows(text) {
    /** @type {Map<string, { marked: string, ttl: string }>} */
    const rows = new Map();
    for (const line of text.split('\n')) {
        const fields = line.split('\t');
        // cut prints a line without a delimiter unchanged for every field.
        const cut = (/** @type {number} */ n) => (fields.length === 1 ? line : fields[n] ?? '');
        if (fields[0]) rows.set(fields[0], { marked: cut(1), ttl: cut(2) });
    }
    return rows;
}

const DIGITS = /^[0-9]+$/;

/**
 * octo_quota_is_dead from scripts/lib/quota-watcher.sh for one listed provider.
 * @param {{ marked: string, ttl: string } | undefined} row
 * @param {string} ttlDefault OCTOPUS_QUOTA_DEAD_TTL after its 3600 default
 * @param {number} nowSec
 * @param {number} mtimeSec
 * @returns {{ dead: boolean, markedMs: number }}
 */
function quotaState(row, ttlDefault, nowSec, mtimeSec) {
    if (row && DIGITS.test(row.marked)) {
        const markedMs = Number(row.marked) * 1000;
        let ttl = row.ttl;
        if (ttl === 'default') {
            ttl = ttlDefault;
            if (!DIGITS.test(ttl)) return { dead: true, markedMs };
        }
        if (DIGITS.test(ttl)) {
            return { dead: Number(ttl) === 0 || nowSec - Number(row.marked) <= Number(ttl), markedMs };
        }
    }
    // No usable metadata, including a malformed TTL: the marker file mtime and the global TTL decide.
    const ttl = DIGITS.test(ttlDefault) ? Number(ttlDefault) : 0;
    return { dead: !(ttl > 0 && nowSec - mtimeSec > ttl), markedMs: mtimeSec * 1000 };
}

/**
 * @param {string[]} dirs
 * @param {NodeJS.ProcessEnv} env
 * @param {number} now
 * @param {Record<string, any>[]} usageRecords
 * @returns {ProviderEntry[]}
 */
function readProviders(dirs, env, now, usageRecords) {
    /** @type {Map<string, ProviderEntry>} */
    const providers = new Map();
    /** @param {ProviderEntry} entry */
    const offer = entry => {
        if (!PROVIDER_ID.test(entry.id)) return;
        const current = providers.get(entry.id);
        if (!current || (STATUS_RANK[/** @type {keyof typeof STATUS_RANK} */ (entry.status)] ?? 0)
            > (STATUS_RANK[/** @type {keyof typeof STATUS_RANK} */ (current.status)] ?? 0)) {
            providers.set(entry.id, entry);
        }
    };

    // Recent dispatch outcomes in the order they finished, so the last call to end wins per provider.
    /** @type {Map<string, ProviderEntry>} */
    const recent = new Map();
    const finished = usageRecords.filter(r => TERMINAL_STATES.has(r.state) && r.state !== 'cancelled');
    for (const record of finished.sort((a, b) => a.seq - b.seq)) {
        const id = str(record.agent);
        if (!id) continue;
        recent.set(id, {
            id,
            status: record.state === 'completed' ? 'available' : 'degraded',
            source: 'usage-session.json.log',
            updated_at: str(record.timestamp),
        });
    }
    recent.forEach(offer);

    const nowSec = Math.floor(now / 1000);
    const ttlDefault = env.OCTOPUS_QUOTA_DEAD_TTL || '3600';
    const cooldownSecs = Number(DIGITS.test(env.OCTO_CB_COOLDOWN_SECS ?? '') ? env.OCTO_CB_COOLDOWN_SECS : 300);
    let quotaOwner = false;
    for (const dir of dirs) {
        // The first directory with a marker file owns quota state, even when the watcher emptied it.
        const markerPath = path.join(dir, 'state', '.provider-quota-dead');
        const owns = !quotaOwner && stateDirsReal(dir, 'state/.provider-quota-dead') && exists(markerPath);
        if (owns) quotaOwner = true;
        const marker = owns ? readStateFile(dir, 'state/.provider-quota-dead') : null;
        if (marker) {
            const meta = metaRows(readStateFile(dir, 'state/.provider-quota-dead.meta')?.text ?? '');
            const fallback = metaRows(readStateFile(dir, 'state/.provider-quota-dead.meta.fallback')?.text ?? '');
            // grep -qxF: whole-line matches only, so no trimming.
            for (const id of new Set(marker.text.split('\n').filter(Boolean))) {
                const { dead, markedMs } = quotaState(fallback.get(id) ?? meta.get(id), ttlDefault, nowSec,
                    Math.floor(marker.mtimeMs / 1000));
                if (dead) offer({ id, status: 'quota_exhausted', source: 'quota-dead-marker', updated_at: iso(markedMs) });
            }
        }

        // Circuit-breaker cooldowns written by scripts/provider-router.sh.
        /** @type {string[]} */
        let names = [];
        try {
            const breakerDir = path.join(dir, 'provider-state');
            if (stateDirsReal(dir, 'provider-state/')) names = fs.readdirSync(breakerDir);
        } catch { /* no breaker state */ }
        for (const name of names) {
            if (!name.endsWith('.cooldown')) continue;
            const file = readStateFile(dir, `provider-state/${name}`);
            // _provider_cooldown_elapsed in scripts/provider-router.sh: $(cat) drops only trailing newlines.
            const started = stripTrailingNewlines(file?.text ?? '');
            if (!/^[0-9]{1,18}$/.test(started)) continue;
            const elapsed = nowSec - Number(started);
            // A future timestamp counts as fully elapsed there too.
            if (elapsed < 0 || elapsed >= cooldownSecs) continue;
            offer({ id: name.slice(0, -'.cooldown'.length), status: 'degraded', source: 'circuit-breaker', updated_at: iso(Number(started) * 1000) });
        }
    }
    return [...providers.values()].sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
}

/**
 * Read active run_id from session.json if present (without exposing extra fields on workflow).
 * @param {string[]} dirs
 * @returns {string | null}
 */
function readActiveRunId(dirs) {
    const session = parseObject(firstCached(dirs, 'session.json'));
    return session ? str(session.run_id) : null;
}

/**
 * Extract validated consensus metadata matching schemas/band-state.schema.json
 * from council-latest.json, review-latest.json, and cached summary files.
 * Enforces strict active session_id/run_id matching when present (skipping
 * missing/null or mismatched pointers), rejects entries older than 24 hours or
 * more than 5 minutes in the future, validates all field types/bounds, and
 * selects the newest valid matching entry across all candidates.
 * @param {string[]} dirs
 * @param {{ sessionId?: string | null, runId?: string | null, now?: number }} [options]
 * @returns {{ level: 'confirmed' | 'needs-verification' | 'unverified', agreement_ratio: number, consensus_score: number, agreeing: number, total: number, source: 'review' | 'council', basis?: 'parallel-independent' | 'sequential-chain' } | null}
 */
export function readConsensus(dirs, options = {}) {
    const nowMs = typeof options.now === 'number' && Number.isFinite(options.now) ? options.now : Date.now();
    const activeSessionId = str(options.sessionId);
    const activeRunId = str(options.runId);

    /** @param {unknown} v */
    const unitNumber = (v) => {
        if (typeof v !== 'number' || !Number.isFinite(v) || v < 0 || v > 1) return null;
        return Math.round(v * 10000) / 10000;
    };
    /** @param {unknown} v */
    const nonNegInt = (v) => (typeof v === 'number' && Number.isSafeInteger(v) && v >= 0 ? v : null);

    /**
     * @param {string} relPath
     * @param {Record<string, any>} doc
     * @param {Record<string, any>} node
     * @returns {'review' | 'council'}
     */
    const resolveSource = (relPath, doc, node) => {
        for (const candidate of [doc.source, node.source, doc.command]) {
            const s = str(candidate)?.toLowerCase();
            if (s && CONSENSUS_SOURCES.has(s)) {
                return /** @type {'review' | 'council'} */ (s);
            }
        }
        if (relPath === 'council-latest.json') return 'council';
        if (relPath === 'review-latest.json') return 'review';
        const runId = str(doc.run_id)?.toLowerCase() ?? '';
        if (runId.startsWith('council') || (doc.quorum && typeof doc.quorum === 'object')) return 'council';
        return 'review';
    };

    /** @type {{ consensus: { level: 'confirmed' | 'needs-verification' | 'unverified', agreement_ratio: number, consensus_score: number, agreeing: number, total: number, source: 'review' | 'council', basis?: 'parallel-independent' | 'sequential-chain' }, timestampMs: number } | null} */
    let best = null;

    for (const dir of dirs) {
        for (const relPath of CONSENSUS_SUMMARY_PATHS) {
            const file = readStateFile(dir, relPath);
            const doc = parseObject(file);
            if (!file || !doc) continue;

            // Enforce strict active session_id and run_id scoping when present.
            const docSessionId = str(doc.session_id) ?? str(doc.host_session_id);
            const docRunId = str(doc.run_id);
            if (activeSessionId && (!docSessionId || docSessionId !== activeSessionId)) continue;
            if (activeRunId && (!docRunId || docRunId !== activeRunId)) continue;

            // Reject stale (> 24h), unparseable, or implausible future (> 5 min ahead) timestamps.
            const rawTimestamp = str(doc.generated_at) ?? str(doc.updated_at);
            /** @type {number} */
            let entryMs;
            if (rawTimestamp !== null) {
                const parsedTs = Date.parse(rawTimestamp);
                if (!Number.isFinite(parsedTs)) continue;
                if (nowMs - parsedTs > CONSENSUS_MAX_AGE_MS) continue;
                if (parsedTs > nowMs + CONSENSUS_MAX_FUTURE_SKEW_MS) continue;
                entryMs = parsedTs;
            } else if (Number.isFinite(file.mtimeMs)) {
                if (nowMs - file.mtimeMs > CONSENSUS_MAX_AGE_MS) continue;
                if (file.mtimeMs > nowMs + CONSENSUS_MAX_FUTURE_SKEW_MS) continue;
                entryMs = file.mtimeMs;
            } else {
                continue;
            }

            const node = doc.consensus && typeof doc.consensus === 'object' && !Array.isArray(doc.consensus)
                ? /** @type {Record<string, unknown>} */ (doc.consensus)
                : doc;
            const rawLevel = str(node.level) ?? str(node.consensus_level);
            if (!rawLevel || !CONSENSUS_LEVELS.has(rawLevel)) continue;
            const agreement_ratio = unitNumber(node.agreement_ratio);
            const consensus_score = unitNumber(node.consensus_score);
            const agreeing = nonNegInt(node.agreeing);
            const total = nonNegInt(node.total);
            if (agreement_ratio === null || consensus_score === null || agreeing === null || total === null) continue;
            if (agreeing > total) continue;

            const source = resolveSource(relPath, doc, node);
            const rawBasis = str(node.consensus_basis) ?? str(node.basis) ?? str(doc.consensus_basis) ?? str(doc.basis);
            const basis = rawBasis && CONSENSUS_BASES.has(rawBasis)
                ? /** @type {'parallel-independent' | 'sequential-chain'} */ (rawBasis)
                : undefined;
            if (!best || entryMs > best.timestampMs) {
                best = {
                    consensus: {
                        level: /** @type {'confirmed' | 'needs-verification' | 'unverified'} */ (rawLevel),
                        agreement_ratio,
                        consensus_score,
                        agreeing,
                        total,
                        source,
                        ...(basis ? { basis } : {}),
                    },
                    timestampMs: entryMs,
                };
            }
        }
    }
    return best ? best.consensus : null;
}

const STRICT_BUDGET_CEILING_RE = /^([0-9]+(\.[0-9]+)?|\.[0-9]+)([eE][+-]?[0-9]+)?$/;
const MAX_PROJECTION_VALUE = 1e15;

/**
 * Parse a strict positive finite budget ceiling (> 0 and < 1e15) matching the
 * cross-consumer grammar (^([0-9]+(\.[0-9]+)?|\.[0-9]+)([eE][+-]?[0-9]+)?$).
 * Rejects whitespace, hex, Infinity, NaN, >= 1e15, and <= 0.
 * @param {unknown} raw
 * @returns {number | null}
 */
function parsePositiveCeiling(raw) {
    if (typeof raw === 'number') {
        return Number.isFinite(raw) && raw > 0 && raw < MAX_PROJECTION_VALUE ? raw : null;
    }
    if (typeof raw !== 'string' || !STRICT_BUDGET_CEILING_RE.test(raw)) return null;
    const val = Number(raw);
    return Number.isFinite(val) && val > 0 && val < MAX_PROJECTION_VALUE ? val : null;
}

/**
 * Compute remaining cost projection from cached session step counts and measured spend.
 * Requires an active workflow session, actual measured spend (not null/undefined),
 * completed_steps >= 2, and remaining_steps > 0; returns null otherwise.
 * Callers that already validated session.json via readWorkflow pass the validated
 * snapshot in `options.session` so session.json is never re-read without re-validating
 * session-ID and 24-hour expiry checks.
 * @param {string[]} dirs
 * @param {number | null | undefined} spent
 * @param {number | null} budget
 * @param {NodeJS.ProcessEnv} env
 * @param {{ workflowActive?: boolean, session?: Record<string, any> | null, sessionId?: string | null, now?: number }} [options]
 * @returns {{
 *   completed_steps: number,
 *   remaining_steps: number,
 *   avg_cost_per_step: number,
 *   projected_remaining: number,
 *   projected_total: number,
 *   budget_ceiling: number | null,
 *   budget_warning: boolean,
 *   budget_overage: number,
 * } | null}
 */
export function computeCostProjection(dirs, spent, budget, env, options = {}) {
    if (options.workflowActive === false) return null;

    if (typeof spent !== 'number' || !Number.isFinite(spent) || spent < 0 || spent >= MAX_PROJECTION_VALUE) {
        return null;
    }

    /** @type {Record<string, any> | null} */
    let session = null;
    if (Object.hasOwn(options, 'session')) {
        const provided = options.session;
        session = provided && typeof provided === 'object' && !Array.isArray(provided) ? provided : null;
    } else {
        const { workflow, session: validatedSession } = readWorkflow(
            dirs,
            env,
            options.sessionId ?? env.CLAUDE_CODE_SESSION_ID ?? env.CLAUDE_SESSION_ID ?? null,
            options.now ?? Date.now(),
        );
        if (!workflow.active) return null;
        session = validatedSession;
    }
    if (!session) return null;
    const isStepInt = (/** @type {unknown} */ v) => (
        typeof v === 'number' && Number.isSafeInteger(v) && v >= 0 && v < MAX_PROJECTION_VALUE
    );
    const rawCompleted = isStepInt(session.completed_steps)
        ? session.completed_steps
        : isStepInt(session.completed_phases)
            ? session.completed_phases
            : null;
    if (rawCompleted === null || rawCompleted < 2) {
        return null;
    }
    let remaining = 0;
    if (isStepInt(session.remaining_steps)) {
        remaining = session.remaining_steps;
    } else if (isStepInt(session.remaining_phases)) {
        remaining = session.remaining_phases;
    } else if (isStepInt(session.total_steps)) {
        remaining = Math.max(0, session.total_steps - rawCompleted);
    } else if (isStepInt(session.total_phases)) {
        remaining = Math.max(0, session.total_phases - rawCompleted);
    }
    if (remaining <= 0) return null;

    const avg = spent / rawCompleted;
    const projectedRemaining = avg * remaining;
    const projectedTotal = spent + projectedRemaining;
    if (
        !Number.isFinite(avg) || avg < 0 || avg >= MAX_PROJECTION_VALUE
        || !Number.isFinite(projectedRemaining) || projectedRemaining < 0 || projectedRemaining >= MAX_PROJECTION_VALUE
        || !Number.isFinite(projectedTotal) || projectedTotal < 0 || projectedTotal >= MAX_PROJECTION_VALUE
    ) {
        return null;
    }

    // Unified budget ceiling precedence:
    // OCTOPUS_BUDGET_CEILING > OCTO_BUDGET_CEILING > OCTOPUS_MAX_COST_USD > session/metrics file (> resolved config budget)
    /** @type {number | null} */
    let ceiling = null;
    for (const candidate of [env.OCTOPUS_BUDGET_CEILING, env.OCTO_BUDGET_CEILING, env.OCTOPUS_MAX_COST_USD]) {
        const parsed = parsePositiveCeiling(candidate);
        if (parsed !== null) {
            ceiling = parsed;
            break;
        }
    }
    if (ceiling === null) {
        for (const candidate of [session.budget_ceiling, session.budget_usd, session.budget]) {
            const parsed = parsePositiveCeiling(candidate);
            if (parsed !== null) {
                ceiling = parsed;
                break;
            }
        }
    }
    if (ceiling === null) {
        const metrics = parseObject(firstCached(dirs, 'metrics-session.json'));
        if (metrics) {
            for (const candidate of [metrics.budget_ceiling, metrics.budget_usd, metrics.budget]) {
                const parsed = parsePositiveCeiling(candidate);
                if (parsed !== null) {
                    ceiling = parsed;
                    break;
                }
            }
        }
    }
    if (ceiling === null && !env.OCTOPUS_MAX_COST_USD) {
        const parsed = parsePositiveCeiling(budget);
        if (parsed !== null) ceiling = parsed;
    }

    const budgetWarning = ceiling !== null
        && Number(projectedTotal.toFixed(6)) > Number(ceiling.toFixed(6));
    const rawOverage = budgetWarning && ceiling !== null ? projectedTotal - ceiling : 0;
    if (!Number.isFinite(rawOverage) || rawOverage < 0 || rawOverage >= MAX_PROJECTION_VALUE) {
        return null;
    }
    const budgetOverage = budgetWarning ? money(rawOverage) : 0;

    return {
        completed_steps: rawCompleted,
        remaining_steps: remaining,
        avg_cost_per_step: money(avg),
        projected_remaining: money(projectedRemaining),
        projected_total: money(projectedTotal),
        budget_ceiling: ceiling !== null ? money(ceiling) : null,
        budget_warning: budgetWarning,
        budget_overage: budgetOverage,
    };
}

/**
 * Collect band state from local caches only.
 * @param {CollectOptions} [options]
 */
export function collectBandState(options = {}) {
    const env = options.env ?? process.env;
    const home = options.home ?? os.homedir();
    const now = options.now ?? Date.now();
    const sessionId = options.sessionId || env.CLAUDE_CODE_SESSION_ID || env.CLAUDE_SESSION_ID || null;
    const { stateDir, dirs } = resolveStateDirs(env, home, options.stateDir);

    // Legacy state is a fallback only when the resolved directory has no spend source or oversized ledger.
    let spendScan = /** @type {ReturnType<typeof spendCandidates>} */ ({ candidates: [], ledgerCoverage: 'absent' });
    for (const dir of dirs) {
        spendScan = spendCandidates(dir);
        if (spendScan.candidates.length || spendScan.ledgerCoverage === 'unavailable') break;
    }
    const { candidates, ledgerCoverage } = spendScan;
    const chosen = candidates.find(c => c.totals.calls > 0 || c.totals.cost > 0) ?? candidates[0] ?? null;
    const usageLog = candidates.find(c => c.records);
    const rawCost = chosen?.totals.cost ?? 0;
    const measuredSpend = chosen ? chosen.measuredCost : null;
    const budget = resolveBudget(env, home, options.stateDir);
    const { workflow, session: validatedSession } = readWorkflow(dirs, env, sessionId, now);
    const projection = workflow.active && validatedSession && measuredSpend !== null
        ? computeCostProjection(dirs, measuredSpend, budget, env, { workflowActive: true, session: validatedSession })
        : null;
    // fromEntries defines own properties, so ids like __proto__ never touch a prototype.
    const byProvider = Object.fromEntries([...(chosen?.totals.byProvider ?? [])]
        .sort(([a], [b]) => (a < b ? -1 : a > b ? 1 : 0))
        .map(([id, row]) => [id, { ...row, cost_usd: money(row.cost_usd) }]));
    const activeRunId = str(options.runId) ?? str(env.OCTOPUS_RUN_ID) ?? readActiveRunId(dirs);
    const consensus = readConsensus(dirs, {
        sessionId: sessionId ?? workflow.session_id,
        runId: activeRunId,
        now,
    });

    return {
        schema_version: 1,
        generated_at: iso(now) ?? new Date().toISOString(),
        state_dir: stateDir,
        workflow,
        spend: {
            total_cost_usd: money(rawCost),
            budget_usd: budget,
            // Unrounded, as budget-gate.sh compares, so 4e-7 of a 4e-7 limit is over.
            budget_status: budgetStatus(rawCost, budget),
            total_calls: chosen?.totals.calls ?? 0,
            total_tokens: chosen?.totals.tokens ?? 0,
            by_provider: byProvider,
            source: chosen?.source ?? null,
            ledger_coverage: ledgerCoverage,
            ...(projection ? { projection } : {}),
        },
        providers: readProviders(dirs, env, now, usageLog?.records ?? []),
        actions: ACTIONS.map(action => ({ ...action })),
        ...(consensus ? { consensus } : {}),
    };
}

/**
 * Validate a value against the subset of JSON Schema 2020-12 used by
 * schemas/band-state.schema.json. Returns a list of error paths.
 * @param {unknown} value
 * @param {Record<string, any>} schema
 * @param {Record<string, any>} [root]
 * @param {string} [at]
 * @returns {string[]}
 */
export function validateBandState(value, schema, root = schema, at = '$') {
    if (schema.$ref) {
        const target = String(schema.$ref).replace(/^#\//, '').split('/').reduce((node, key) => node?.[key], root);
        return validateBandState(value, target, root, at);
    }
    const errors = [];
    const typeOf = (/** @type {unknown} */ v) => (v === null ? 'null' : Array.isArray(v) ? 'array'
        : Number.isInteger(v) ? 'integer' : typeof v);
    if ('const' in schema && value !== schema.const) errors.push(`${at}: expected ${JSON.stringify(schema.const)}`);
    if (schema.enum && !schema.enum.includes(value)) errors.push(`${at}: not in enum`);
    if (schema.type) {
        const types = Array.isArray(schema.type) ? schema.type : [schema.type];
        const actual = typeOf(value);
        if (!types.includes(actual) && !(actual === 'integer' && types.includes('number'))) {
            return [...errors, `${at}: expected ${types.join('|')}, got ${actual}`];
        }
    }
    if (typeof value === 'number') {
        if (!Number.isFinite(value)) errors.push(`${at}: not finite`);
        if (schema.minimum !== undefined && value < schema.minimum) errors.push(`${at}: below minimum`);
        if (schema.maximum !== undefined && value > schema.maximum) errors.push(`${at}: above maximum`);
    }
    if (typeof value === 'string') {
        if (schema.minLength !== undefined && value.length < schema.minLength) errors.push(`${at}: too short`);
        if (schema.pattern && !new RegExp(schema.pattern, 'u').test(value)) errors.push(`${at}: pattern mismatch`);
    }
    if (Array.isArray(value) && schema.items) {
        value.forEach((item, i) => errors.push(...validateBandState(item, schema.items, root, `${at}[${i}]`)));
    }
    if (value && typeof value === 'object' && !Array.isArray(value)) {
        const record = /** @type {Record<string, unknown>} */ (value);
        // Own properties only: inherited names such as constructor are neither present nor declared.
        for (const key of schema.required ?? []) {
            if (!Object.hasOwn(record, key)) errors.push(`${at}.${key}: required`);
        }
        for (const [key, child] of Object.entries(record)) {
            if (schema.properties && Object.hasOwn(schema.properties, key)) {
                errors.push(...validateBandState(child, schema.properties[key], root, `${at}.${key}`));
            }
            else if (schema.additionalProperties === false) errors.push(`${at}.${key}: additional property`);
            else if (schema.additionalProperties && typeof schema.additionalProperties === 'object') {
                errors.push(...validateBandState(child, schema.additionalProperties, root, `${at}.${key}`));
            }
        }
    }
    return errors;
}

/** @param {ReturnType<typeof collectBandState>} state */
export function formatSummary(state) {
    const wf = state.workflow;
    const workflow = wf.active ? `active ${wf.phase ?? 'workflow'}` : 'idle';
    const spendBase = state.spend.budget_usd !== null && state.spend.budget_status !== 'none'
        ? `$${state.spend.total_cost_usd.toFixed(2)} of $${state.spend.budget_usd.toFixed(2)} (${state.spend.budget_status})`
        : `$${state.spend.total_cost_usd.toFixed(2)} (no budget)`;
    const spend = state.spend.ledger_coverage === 'unavailable'
        ? `${spendBase} [ledger unavailable]`
        : spendBase;
    const providers = state.providers.length
        ? state.providers.map(p => `${p.id}:${p.status}`).join(' ')
        : 'none cached';
    let projectionPart = '';
    if (state.spend.projection) {
        const proj = state.spend.projection;
        projectionPart = ` | Est. remaining: $${proj.projected_remaining.toFixed(2)}`;
        if (proj.budget_warning && proj.budget_ceiling !== null) {
            projectionPart += ` | ⚠️ Est. $${proj.projected_total.toFixed(2)} > $${proj.budget_ceiling.toFixed(2)} budget`;
        }
    }
    let consensusPart = '';
    if (state.consensus) {
        const level = state.consensus.level;
        const ratio = state.consensus.agreement_ratio;
        const pct = typeof ratio === 'number' ? `${Math.round(ratio * 100)}%` : null;
        const label = state.consensus.basis === 'sequential-chain' ? 'chain' : 'consensus';
        if (level && pct) consensusPart = ` | ${label} ${level} (${pct})`;
        else if (level) consensusPart = ` | ${label} ${level}`;
        else if (pct) consensusPart = ` | ${label} ${pct}`;
    }
    // Cache text such as a phase name must not break the one-line contract.
    return `octopus: ${workflow} | spend ${spend}${projectionPart} | providers ${providers}${consensusPart}`
        .replace(/[\u0000-\u001f\u007f-\u009f\u2028\u2029]+/g, ' ');
}

/**
 * @param {string[]} argv
 * @param {{ stdout?: (s: string) => void, stderr?: (s: string) => void, env?: NodeJS.ProcessEnv, home?: string, now?: number }} [io]
 * @returns {number}
 */
export function main(argv, io = {}) {
    const out = io.stdout ?? (s => { process.stdout.write(s); });
    const err = io.stderr ?? (s => { process.stderr.write(s); });
    const parsed = parseArgs(argv);
    if (!parsed.ok) {
        err(`octopus band-state: ${parsed.error}\n${USAGE}`);
        return 2;
    }
    if (parsed.options.help) {
        out(USAGE);
        return 0;
    }
    const state = collectBandState({
        env: io.env, home: io.home, now: io.now,
        stateDir: parsed.options.stateDir, sessionId: parsed.options.sessionId,
    });
    out(parsed.options.json ? `${JSON.stringify(state)}\n` : `${formatSummary(state)}\n`);
    return 0;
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
