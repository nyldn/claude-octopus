#!/usr/bin/env node
// @ts-check
// octopus band-state: print cached session, spend, and provider health for the
// Claude Code band. It reads local cache files only. It never spawns a process,
// opens a socket, or touches a keychain, so it is safe to call on every render.

import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

export const MAX_READ_BYTES = 2 * 1024 * 1024;
const PROVIDER_ID = /^[A-Za-z0-9._-]{1,64}$/;
const TERMINAL_STATES = new Set(['completed', 'failed', 'cancelled', 'timeout']);
const RUNNING_STATUSES = new Set(['in_progress', 'active', 'running', 'started']);
const DONE_PHASES = new Set(['complete', 'completed', 'finished', 'done']);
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

Without --json, prints a one-line human summary.
State directory: CLAUDE_PLUGIN_DATA > CLAUDE_OCTOPUS_WORKSPACE > WORKSPACE_DIR > ~/.claude-octopus
Budget: OCTOPUS_MAX_COST_USD > user-config.json max_cost_usd
`;

/**
 * @typedef {{ cost_usd: number, calls: number, tokens: number }} ProviderSpend
 * @typedef {{ id: string, status: string, source: string, updated_at: string | null }} ProviderEntry
 * @typedef {{ text: string, mtimeMs: number }} CachedFile
 * @typedef {{ json: boolean, help: boolean, stateDir: string | null, sessionId: string | null }} CliOptions
 * @typedef {{ env?: NodeJS.ProcessEnv, home?: string, now?: number, stateDir?: string | null, sessionId?: string | null }} CollectOptions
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
        if (arg === '--json') options.json = true;
        else if (arg === '--help' || arg === '-h') options.help = true;
        else if (arg === '--state-dir' || arg === '--session-id') {
            const value = argv[i + 1];
            if (value === undefined || value === '' || value.startsWith('--')) {
                return { ok: false, error: `${arg} requires a value` };
            }
            if (arg === '--state-dir') options.stateDir = value;
            else options.sessionId = value;
            i += 1;
        } else {
            return { ok: false, error: `unknown option: ${arg}` };
        }
    }
    return { ok: true, options };
}

/**
 * Read a regular file of at most MAX_READ_BYTES. FIFOs, sockets, devices,
 * directories, and oversized files return null instead of blocking or throwing.
 * @param {string} file
 * @returns {CachedFile | null}
 */
export function readCachedFile(file) {
    /** @type {number | undefined} */
    let fd;
    try {
        const linkStat = fs.lstatSync(file);
        const stat = linkStat.isSymbolicLink() ? fs.statSync(file) : linkStat;
        if (!stat.isFile() || stat.size > MAX_READ_BYTES) return null;
        // O_NONBLOCK keeps a FIFO swapped in after the stat from blocking open().
        fd = fs.openSync(file, fs.constants.O_RDONLY | (fs.constants.O_NONBLOCK ?? 0));
        const fdStat = fs.fstatSync(fd);
        if (!fdStat.isFile() || fdStat.size > MAX_READ_BYTES) return null;
        const buffer = Buffer.alloc(MAX_READ_BYTES + 1);
        let length = 0;
        while (length < buffer.length) {
            const read = fs.readSync(fd, buffer, length, buffer.length - length, length);
            if (read === 0) break;
            length += read;
        }
        if (length > MAX_READ_BYTES) return null;
        return { text: buffer.toString('utf8', 0, length), mtimeMs: fdStat.mtimeMs };
    } catch {
        return null;
    } finally {
        if (fd !== undefined) {
            try { fs.closeSync(fd); } catch { /* already closed */ }
        }
    }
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

/** @param {unknown} value */
function count(value) {
    const n = nonNegative(value);
    return n === null ? 0 : Math.floor(n);
}

/** @param {unknown} value */
function str(value) {
    return typeof value === 'string' && value !== '' ? value : null;
}

/** @param {number} ms */
function iso(ms) {
    return new Date(ms).toISOString();
}

/** @param {number} value */
function money(value) {
    return Math.round(value * 1e6) / 1e6;
}

/**
 * @param {NodeJS.ProcessEnv} env
 * @param {string} home
 * @param {string | null | undefined} override
 */
export function resolveStateDirs(env, home, override) {
    const legacy = path.join(home, '.claude-octopus');
    if (override) return { stateDir: path.resolve(override), dirs: [path.resolve(override)] };
    const stateDir = path.resolve(env.CLAUDE_PLUGIN_DATA || env.CLAUDE_OCTOPUS_WORKSPACE || env.WORKSPACE_DIR || legacy);
    return { stateDir, dirs: stateDir === path.resolve(legacy) ? [stateDir] : [stateDir, path.resolve(legacy)] };
}

/**
 * First readable cache file among the state directories.
 * @param {string[]} dirs
 * @param {string} relative
 */
function firstCached(dirs, relative) {
    for (const dir of dirs) {
        const file = readCachedFile(path.join(dir, relative));
        if (file) return file;
    }
    return null;
}

/**
 * @param {string[]} dirs
 * @param {NodeJS.ProcessEnv} env
 * @param {string | null} sessionId
 */
function readWorkflow(dirs, env, sessionId) {
    const file = firstCached(dirs, 'session.json');
    const session = parseObject(file);
    const empty = { active: false, phase: null, status: null, session_id: null, updated_at: null };
    if (!file || !session) return empty;
    const phase = str(session.current_phase) ?? str(session.phase);
    const status = str(session.status) ?? str(session.workflow_status) ?? str(session.phase_status);
    const stateSession = str(session.host_session_id);
    let active = phase !== null && !DONE_PHASES.has(phase) && (status === null || RUNNING_STATUSES.has(status));
    // Mirror hook-activation.sh: another host session's workflow is not ours.
    if (active && sessionId && stateSession && stateSession !== sessionId
        && !TRUTHY.has(String(env.OCTOPUS_ACTIVE_WORKFLOW || '').toLowerCase())) {
        active = false;
    }
    return {
        active,
        phase,
        status,
        session_id: stateSession ?? str(session.session_id),
        updated_at: str(session.updated_at) ?? str(session.last_updated) ?? iso(file.mtimeMs),
    };
}

/**
 * Rebuild one record per call from the append-only usage ledger, following
 * scripts/helpers/usage-ledger.py: the first terminal event per call_id wins.
 * @param {string} text
 */
export function reconcileUsageLog(text) {
    /** @type {Map<string, Record<string, any>>} */
    const records = new Map();
    text.split('\n').forEach((raw, index) => {
        const line = raw.trim();
        if (!line) return;
        if (!line.startsWith('{')) {
            const fields = line.split('|');
            records.set(`legacy-row-${index + 1}`, {
                agent: str(fields[1]), state: 'legacy', timestamp: str(fields[0]),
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
            agent: str(event.agent), state: str(event.state), timestamp: str(event.timestamp),
            total_tokens: nonNegative(usage.total), cost_usd: nonNegative(event.cost_usd),
        };
        const current = records.get(event.call_id);
        if (!current) {
            records.set(event.call_id, incoming);
        } else if (TERMINAL_STATES.has(incoming.state ?? '') && !TERMINAL_STATES.has(current.state ?? '')) {
            current.state = incoming.state;
            current.timestamp = incoming.timestamp ?? current.timestamp;
            if (incoming.agent) current.agent = incoming.agent;
            if (incoming.total_tokens !== null) current.total_tokens = incoming.total_tokens;
            if (incoming.cost_usd !== null) current.cost_usd = incoming.cost_usd;
        }
    });
    return [...records.values()];
}

/**
 * @param {Record<string, ProviderSpend>} byProvider
 * @param {unknown} agent
 * @param {unknown} cost
 * @param {unknown} tokens
 * @param {number} [calls]
 */
function addSpend(byProvider, agent, cost, tokens, calls = 1) {
    const id = str(agent);
    if (!id || !PROVIDER_ID.test(id)) return;
    const row = byProvider[id] ?? (byProvider[id] = { cost_usd: 0, calls: 0, tokens: 0 });
    row.cost_usd = money(row.cost_usd + (nonNegative(cost) ?? 0));
    row.calls += calls;
    row.tokens += count(tokens);
}

/**
 * @param {string[]} dirs
 * @returns {{ totals: { cost: number, calls: number, tokens: number, byProvider: Record<string, ProviderSpend> }, source: string, records?: Record<string, any>[] }[]}
 */
function spendCandidates(dirs) {
    const candidates = [];
    const log = firstCached(dirs, 'usage-session.json.log');
    if (log) {
        const records = reconcileUsageLog(log.text);
        /** @type {Record<string, ProviderSpend>} */
        const byProvider = {};
        let cost = 0;
        let tokens = 0;
        for (const record of records) {
            cost += record.cost_usd ?? 0;
            tokens += count(record.total_tokens);
            addSpend(byProvider, record.agent, record.cost_usd, record.total_tokens);
        }
        candidates.push({ totals: { cost, calls: records.length, tokens, byProvider }, source: 'usage-session.json.log', records });
    }
    const usage = parseObject(firstCached(dirs, 'usage-session.json'));
    if (usage) {
        /** @type {Record<string, ProviderSpend>} */
        const byProvider = {};
        if (usage.by_agent && typeof usage.by_agent === 'object') {
            for (const [agent, row] of Object.entries(usage.by_agent)) {
                if (row && typeof row === 'object') {
                    addSpend(byProvider, agent, row.cost_usd ?? row.cost, row.tokens ?? row.total_tokens, count(row.calls));
                }
            }
        }
        candidates.push({
            totals: {
                cost: nonNegative(usage.total_cost_usd ?? usage.total_cost_estimated) ?? 0,
                calls: count(usage.total_calls),
                tokens: count(usage.total_tokens ?? usage.total_tokens_estimated),
                byProvider,
            },
            source: 'usage-session.json',
        });
    }
    const metrics = parseObject(firstCached(dirs, 'metrics-session.json'));
    if (metrics) {
        const totals = metrics.totals && typeof metrics.totals === 'object' ? metrics.totals : {};
        /** @type {Record<string, ProviderSpend>} */
        const byProvider = {};
        if (Array.isArray(metrics.phases)) {
            for (const phase of metrics.phases) {
                if (phase && typeof phase === 'object') {
                    addSpend(byProvider, phase.agent, phase.estimated_cost_usd, phase.estimated_tokens);
                }
            }
        }
        candidates.push({
            totals: {
                cost: nonNegative(totals.estimated_cost_usd) ?? 0,
                calls: count(totals.agent_calls),
                tokens: count(totals.estimated_tokens),
                byProvider,
            },
            source: 'metrics-session.json',
        });
    }
    return candidates;
}

/**
 * @param {NodeJS.ProcessEnv} env
 * @param {string} home
 */
export function resolveBudget(env, home) {
    const fromEnv = nonNegative(env.OCTOPUS_MAX_COST_USD);
    if (fromEnv !== null) return fromEnv;
    const configs = [];
    if (env.CLAUDE_PLUGIN_DATA) configs.push(path.join(env.CLAUDE_PLUGIN_DATA, 'user-config.json'));
    configs.push(path.join(home, '.claude-octopus', 'user-config.json'));
    for (const file of configs) {
        const budget = nonNegative(parseObject(readCachedFile(file))?.max_cost_usd);
        if (budget !== null) return budget;
    }
    return null;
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

/** @param {string} text */
function metaRows(text) {
    /** @type {Map<string, { markedAt: number, ttl: string }>} */
    const rows = new Map();
    for (const line of text.split('\n')) {
        const [provider, markedAt, ttl] = line.split('\t');
        if (provider && /^\d+$/.test(markedAt ?? '')) rows.set(provider, { markedAt: Number(markedAt), ttl: ttl ?? 'default' });
    }
    return rows;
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

    // Recent dispatch outcomes, oldest first so the latest call wins per provider.
    /** @type {Map<string, ProviderEntry>} */
    const recent = new Map();
    for (const record of usageRecords) {
        const id = str(record.agent);
        if (!id || !TERMINAL_STATES.has(record.state) || record.state === 'cancelled') continue;
        recent.set(id, {
            id,
            status: record.state === 'completed' ? 'available' : 'degraded',
            source: 'usage-session.json.log',
            updated_at: str(record.timestamp),
        });
    }
    recent.forEach(offer);

    const defaultTtl = Number(/^\d+$/.test(env.OCTOPUS_QUOTA_DEAD_TTL ?? '') ? env.OCTOPUS_QUOTA_DEAD_TTL : 3600);
    const cooldownSecs = Number(/^\d+$/.test(env.OCTO_CB_COOLDOWN_SECS ?? '') ? env.OCTO_CB_COOLDOWN_SECS : 300);
    for (const dir of dirs) {
        // Same expiry rules as octo_quota_is_dead in scripts/lib/quota-watcher.sh.
        const marker = readCachedFile(path.join(dir, 'state', '.provider-quota-dead'));
        if (marker) {
            const meta = readCachedFile(path.join(dir, 'state', '.provider-quota-dead.meta'));
            const fallback = readCachedFile(path.join(dir, 'state', '.provider-quota-dead.meta.fallback'));
            const rows = new Map([...metaRows(meta?.text ?? ''), ...metaRows(fallback?.text ?? '')]);
            for (const id of new Set(marker.text.split('\n').map(line => line.trim()).filter(Boolean))) {
                const row = rows.get(id);
                let markedMs = marker.mtimeMs;
                let ttl = defaultTtl;
                if (row) {
                    markedMs = row.markedAt * 1000;
                    ttl = /^\d+$/.test(row.ttl) ? Number(row.ttl) : defaultTtl;
                }
                if (ttl > 0 && now - markedMs > ttl * 1000) continue;
                offer({ id, status: 'quota_exhausted', source: 'quota-dead-marker', updated_at: iso(markedMs) });
            }
        }

        // Circuit-breaker cooldowns written by scripts/provider-router.sh.
        let names = [];
        try {
            const breakerDir = path.join(dir, 'provider-state');
            if (fs.lstatSync(breakerDir).isDirectory()) names = fs.readdirSync(breakerDir);
        } catch { /* no breaker state */ }
        for (const name of names) {
            if (!name.endsWith('.cooldown')) continue;
            const file = readCachedFile(path.join(dir, 'provider-state', name));
            const started = file?.text.trim() ?? '';
            if (!/^\d{1,18}$/.test(started)) continue;
            const startedMs = Number(started) * 1000;
            if (now - startedMs >= cooldownSecs * 1000 || startedMs > now) continue;
            offer({ id: name.slice(0, -'.cooldown'.length), status: 'degraded', source: 'circuit-breaker', updated_at: iso(startedMs) });
        }
    }
    return [...providers.values()].sort((a, b) => (a.id < b.id ? -1 : a.id > b.id ? 1 : 0));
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

    const candidates = spendCandidates(dirs);
    const chosen = candidates.find(c => c.totals.calls > 0 || c.totals.cost > 0) ?? candidates[0] ?? null;
    const usageLog = candidates.find(c => c.records);
    const totalCost = money(chosen?.totals.cost ?? 0);
    const budget = resolveBudget(env, home);
    /** @type {Record<string, ProviderSpend>} */
    const byProvider = {};
    for (const id of Object.keys(chosen?.totals.byProvider ?? {}).sort()) {
        byProvider[id] = /** @type {ProviderSpend} */ (chosen?.totals.byProvider[id]);
    }

    return {
        schema_version: 1,
        generated_at: iso(now),
        state_dir: stateDir,
        workflow: readWorkflow(dirs, env, sessionId),
        spend: {
            total_cost_usd: totalCost,
            budget_usd: budget,
            budget_status: budgetStatus(totalCost, budget),
            total_calls: chosen?.totals.calls ?? 0,
            total_tokens: chosen?.totals.tokens ?? 0,
            by_provider: byProvider,
            source: chosen?.source ?? null,
        },
        providers: readProviders(dirs, env, now, usageLog?.records ?? []),
        actions: ACTIONS.map(action => ({ ...action })),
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
        for (const key of schema.required ?? []) {
            if (!(key in record)) errors.push(`${at}.${key}: required`);
        }
        for (const [key, child] of Object.entries(record)) {
            if (schema.properties?.[key]) errors.push(...validateBandState(child, schema.properties[key], root, `${at}.${key}`));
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
    const spend = state.spend.budget_usd !== null && state.spend.budget_status !== 'none'
        ? `$${state.spend.total_cost_usd.toFixed(2)} of $${state.spend.budget_usd.toFixed(2)} (${state.spend.budget_status})`
        : `$${state.spend.total_cost_usd.toFixed(2)} (no budget)`;
    const providers = state.providers.length
        ? state.providers.map(p => `${p.id}:${p.status}`).join(' ')
        : 'none cached';
    return `octopus: ${workflow} | spend ${spend} | providers ${providers}`;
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
