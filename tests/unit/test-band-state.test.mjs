import test from 'node:test';
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
    MAX_READ_BYTES,
    budgetStatus,
    collectBandState,
    computeCostProjection,
    formatSummary,
    inClaudeContext,
    main,
    parseArgs,
    pluginConfigMirrorName,
    readCachedFile,
    reconcileUsageLog,
    resolveBudget,
    resolveStateDirs,
    validateBandState,
} from '../../scripts/band-state.mjs';

const ROOT = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));
const SCRIPT = path.join(ROOT, 'scripts', 'band-state.mjs');
const OCTOPUS_BIN = path.join(ROOT, 'bin', 'octopus');
const SCHEMA = JSON.parse(fs.readFileSync(path.join(ROOT, 'schemas', 'band-state.schema.json'), 'utf8'));
const NOW = Date.parse('2026-12-13T12:00:00Z');

function tmp(t) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-band-'));
    t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
    return dir;
}

function write(file, content) {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, typeof content === 'string' ? content : JSON.stringify(content));
}

function collect(stateDir, home, extra = {}) {
    return collectBandState({ env: extra.env ?? {}, home, now: NOW, stateDir, sessionId: extra.sessionId });
}

function cleanEnv(extra = {}) {
    const env = { ...process.env };
    for (const key of Object.keys(env)) {
        if (/^(CLAUDE_|OCTOPUS_|OCTO_)/.test(key) || key === 'WORKSPACE_DIR') delete env[key];
    }
    return { ...env, ...extra };
}

function assertValid(state) {
    assert.deepEqual(validateBandState(state, SCHEMA), []);
}

test('schema is draft 2020-12, closed, and versioned', () => {
    assert.equal(SCHEMA.$schema, 'https://json-schema.org/draft/2020-12/schema');
    assert.equal(SCHEMA.additionalProperties, false);
    assert.deepEqual(SCHEMA.properties.schema_version, { const: 1 });
    assert.deepEqual(SCHEMA.required.sort(),
        ['actions', 'generated_at', 'providers', 'schema_version', 'spend', 'state_dir', 'workflow']);
});

test('validator rejects extra properties, bad enums, and wrong types', t => {
    const state = collect(path.join(tmp(t), 'missing'), tmp(t));
    assertValid(state);
    assert.ok(validateBandState({ ...state, extra: 1 }, SCHEMA).some(e => e.includes('additional property')));
    assert.ok(validateBandState({ ...state, schema_version: 2 }, SCHEMA).length > 0);
    assert.ok(validateBandState({ ...state, spend: { ...state.spend, budget_status: 'red' } }, SCHEMA).length > 0);
    assert.ok(validateBandState({ ...state, spend: { ...state.spend, total_calls: 1.5 } }, SCHEMA).length > 0);
    assert.ok(validateBandState({ ...state, workflow: { ...state.workflow, active: 'yes' } }, SCHEMA).length > 0);
    assert.ok(validateBandState({ ...state, providers: [{ id: 'x', status: 'ok', source: 's', updated_at: null }] }, SCHEMA).length > 0);
    assert.ok(validateBandState({ ...state, actions: [{ id: 'deploy', label: 'D', command: 'x' }] }, SCHEMA).length > 0);
    const { spend, ...missing } = state;
    assert.ok(validateBandState(missing, SCHEMA).includes('$.spend: required'));
});

test('missing state directory yields valid idle JSON quickly via the CLI', t => {
    const home = tmp(t);
    const started = process.hrtime.bigint();
    const result = spawnSync(process.execPath, [SCRIPT, '--json', '--state-dir', path.join(home, 'none')], {
        encoding: 'utf8', env: cleanEnv({ HOME: home }),
    });
    const elapsedMs = Number(process.hrtime.bigint() - started) / 1e6;
    assert.equal(result.status, 0);
    assert.equal(result.stderr, '');
    assert.ok(elapsedMs < 200 || process.env.CI, `took ${elapsedMs}ms`);
    const state = JSON.parse(result.stdout);
    assertValid(state);
    assert.equal(state.workflow.active, false);
    assert.equal(state.spend.total_cost_usd, 0);
    assert.equal(state.spend.budget_status, 'none');
    assert.equal(state.spend.source, null);
    assert.deepEqual(state.providers, []);
    assert.deepEqual(state.actions.map(a => a.id), ['review', 'council', 'budget', 'details']);
});

test('active phases, completed phases, and session isolation', t => {
    const home = tmp(t);
    const dir = tmp(t);
    for (const phase of ['probe', 'grasp', 'tangle', 'ink']) {
        write(path.join(dir, 'session.json'), { current_phase: phase, status: 'in_progress', host_session_id: 'abc' });
        const state = collect(dir, home, { sessionId: 'abc' });
        assertValid(state);
        assert.equal(state.workflow.active, true, phase);
        assert.equal(state.workflow.phase, phase);
        assert.equal(state.workflow.session_id, 'abc');
        assert.match(state.workflow.updated_at, /^\d{4}-/);
    }
    assert.equal(collect(dir, home, { sessionId: 'other' }).workflow.active, false);
    assert.equal(collect(dir, home, { sessionId: 'other', env: { OCTOPUS_ACTIVE_WORKFLOW: 'true' } }).workflow.active, true);
    assert.equal(collectBandState({ env: { CLAUDE_CODE_SESSION_ID: 'other' }, home, now: NOW, stateDir: dir }).workflow.active, false);

    write(path.join(dir, 'session.json'), { current_phase: 'complete', status: 'in_progress', host_session_id: 'abc' });
    assert.equal(collect(dir, home, { sessionId: 'abc' }).workflow.active, false);
    write(path.join(dir, 'session.json'), { current_phase: 'tangle', status: 'failed', updated_at: '2026-12-13T11:00:00Z' });
    const failed = collect(dir, home);
    assert.equal(failed.workflow.active, false);
    assert.equal(failed.workflow.updated_at, '2026-12-13T11:00:00Z');
});

test('spend from metrics-session.json, usage-session.json, and the usage log', t => {
    const home = tmp(t);
    const dir = tmp(t);
    write(path.join(dir, 'metrics-session.json'), {
        phases: [{ agent: 'codex', estimated_tokens: 100, estimated_cost_usd: 0.5 }],
        totals: { estimated_cost_usd: 0.5, agent_calls: 1, estimated_tokens: 100 },
    });
    let state = collect(dir, home);
    assertValid(state);
    assert.equal(state.spend.source, 'metrics-session.json');
    assert.equal(state.spend.total_cost_usd, 0.5);
    assert.deepEqual(state.spend.by_provider, { codex: { cost_usd: 0.5, calls: 1, tokens: 100 } });

    // A freshly initialised usage file with zero totals does not hide real metrics.
    write(path.join(dir, 'usage-session.json'), { total_calls: 0, total_cost_estimated: 0 });
    assert.equal(collect(dir, home).spend.source, 'metrics-session.json');
    write(path.join(dir, 'usage-session.json'), { total_calls: 3, total_cost_estimated: 1.25, total_tokens_estimated: 900 });
    state = collect(dir, home);
    assert.equal(state.spend.source, 'usage-session.json');
    assert.equal(state.spend.total_cost_usd, 1.25);
    assert.equal(state.spend.total_calls, 3);

    const event = (call, state_, agent, cost, total, ts = '2026-12-13T11:00:00Z') => JSON.stringify({
        schema: 'octopus/usage-event-v2', call_id: call, state: state_, agent, timestamp: ts,
        cost_usd: cost, usage: { total },
    });
    write(path.join(dir, 'usage-session.json.log'), [
        event('a', 'reserved', 'codex', null, null),
        event('a', 'completed', 'codex', 0.2, 1000),
        event('a', 'completed', 'codex', 9, 9999),
        event('b', 'completed', 'gemini', 0.3, 500),
        '{not json',
        '2026-12-13T10:00:00Z|claude|opus|probe|legacy|1|2|300|0.1|5|x',
        '',
    ].join('\n'));
    state = collect(dir, home);
    assertValid(state);
    assert.equal(state.spend.source, 'usage-session.json.log');
    assert.equal(state.spend.total_calls, 3);
    assert.equal(state.spend.total_tokens, 1800);
    assert.equal(state.spend.total_cost_usd, 0.6);
    assert.deepEqual(Object.keys(state.spend.by_provider), ['claude', 'codex', 'gemini']);
    assert.deepEqual(state.spend.by_provider.codex, { cost_usd: 0.2, calls: 1, tokens: 1000 });
});

test('budget thresholds and precedence', t => {
    assert.equal(budgetStatus(5, null), 'none');
    assert.equal(budgetStatus(5, 0), 'none');
    assert.equal(budgetStatus(7.99, 10), 'ok');
    assert.equal(budgetStatus(8, 10), 'warning');
    assert.equal(budgetStatus(10, 10), 'over');

    const home = tmp(t);
    const pluginData = tmp(t);
    write(path.join(pluginData, 'metrics-session.json'), { totals: { estimated_cost_usd: 8, agent_calls: 1 } });
    write(path.join(home, '.claude-octopus', 'user-config.json'), { max_cost_usd: 100 });
    const run = env => collectBandState({ env, home, now: NOW });
    let state = run({ CLAUDE_PLUGIN_DATA: pluginData });
    assert.equal(state.spend.budget_usd, 100);
    assert.equal(state.spend.budget_status, 'ok');
    write(path.join(pluginData, 'user-config.json'), { max_cost_usd: 10 });
    state = run({ CLAUDE_PLUGIN_DATA: pluginData });
    assert.equal(state.spend.budget_usd, 10);
    assert.equal(state.spend.budget_status, 'warning');
    state = run({ CLAUDE_PLUGIN_DATA: pluginData, OCTOPUS_MAX_COST_USD: '5' });
    assert.equal(state.spend.budget_usd, 5);
    assert.equal(state.spend.budget_status, 'over');
    assertValid(state);
});

test('state dir precedence and legacy fallback', t => {
    const home = tmp(t);
    const legacy = path.join(home, '.claude-octopus');
    const a = tmp(t);
    const b = tmp(t);
    write(path.join(legacy, 'session.json'), { current_phase: 'probe' });
    assert.equal(collectBandState({ env: { CLAUDE_OCTOPUS_WORKSPACE: a, WORKSPACE_DIR: b }, home }).state_dir, a);
    assert.equal(collectBandState({ env: { WORKSPACE_DIR: b }, home }).state_dir, b);
    assert.equal(collectBandState({ env: {}, home }).state_dir, legacy);
    // Legacy session.json is used when the resolved dir has none, but not with --state-dir.
    assert.equal(collectBandState({ env: { CLAUDE_PLUGIN_DATA: a }, home }).workflow.phase, 'probe');
    assert.equal(collectBandState({ env: { CLAUDE_PLUGIN_DATA: a }, home, stateDir: b }).workflow.phase, null);
});

test('cached provider health from markers, breakers, and the usage log', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const nowSec = Math.floor(NOW / 1000);
    write(path.join(dir, 'state', '.provider-quota-dead'), 'agy\ngemini\nexpired\n../bad\n');
    write(path.join(dir, 'state', '.provider-quota-dead.meta'),
        `agy\t${nowSec - 7200}\t0\ngemini\t${nowSec - 60}\tdefault\nexpired\t${nowSec - 7200}\t3600\n`);
    write(path.join(dir, 'provider-state', 'qwen.cooldown'), `${nowSec - 30}\n`);
    write(path.join(dir, 'provider-state', 'old.cooldown'), `${nowSec - 3600}\n`);
    write(path.join(dir, 'usage-session.json.log'), [
        { call_id: '1', state: 'failed', agent: 'codex', timestamp: '2026-12-13T10:00:00Z' },
        { call_id: '2', state: 'completed', agent: 'codex', timestamp: '2026-12-13T11:00:00Z' },
        { call_id: '3', state: 'completed', agent: 'agy', timestamp: '2026-12-13T11:00:00Z' },
        { call_id: '4', state: 'timeout', agent: 'claude', timestamp: '2026-12-13T11:30:00Z' },
    ].map(e => JSON.stringify({ schema: 'octopus/usage-event-v2', ...e })).join('\n'));
    const state = collect(dir, home);
    assertValid(state);
    assert.deepEqual(state.providers.map(p => [p.id, p.status, p.source]), [
        ['agy', 'quota_exhausted', 'quota-dead-marker'],
        ['claude', 'degraded', 'usage-session.json.log'],
        ['codex', 'available', 'usage-session.json.log'],
        ['gemini', 'quota_exhausted', 'quota-dead-marker'],
        ['qwen', 'degraded', 'circuit-breaker'],
    ]);
});

test('source has no process, network, or keychain access', () => {
    const source = fs.readFileSync(SCRIPT, 'utf8');
    assert.doesNotMatch(source, /from ['"]node:(child_process|net|http|https|dns|tls|dgram|worker_threads)['"]/);
    assert.doesNotMatch(source, /\b(execSync|execFile|spawn|fetch|keychain)\s*\(/i);
});

test('CLI never invokes binaries on PATH', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const bin = tmp(t);
    const sentinel = path.join(home, 'spawned');
    for (const name of ['jq', 'python3', 'codex', 'gemini', 'agy', 'claude', 'curl', 'security', 'secret-tool', 'git', 'bash', 'sh']) {
        write(path.join(bin, name), `#!/bin/sh\necho ${name} >> '${sentinel}'\n`);
        fs.chmodSync(path.join(bin, name), 0o755);
    }
    write(path.join(dir, 'session.json'), { current_phase: 'probe', status: 'running' });
    write(path.join(dir, 'state', '.provider-quota-dead'), 'codex\n');
    const result = spawnSync(process.execPath, [SCRIPT, '--json', '--state-dir', dir], {
        encoding: 'utf8', env: cleanEnv({ HOME: home, PATH: bin }),
    });
    assert.equal(result.status, 0, result.stderr);
    assert.equal(fs.existsSync(sentinel), false, 'a PATH binary was invoked');
    assertValid(JSON.parse(result.stdout));
});

test('corrupt, oversized, directory, and FIFO caches degrade cleanly', { skip: process.platform === 'win32' }, t => {
    const home = tmp(t);
    const dir = tmp(t);
    write(path.join(dir, 'session.json'), '{not json');
    write(path.join(dir, 'metrics-session.json'), '[1,2,3]');
    write(path.join(dir, 'usage-session.json'), `{"total_calls": 1, "pad": "${'x'.repeat(MAX_READ_BYTES)}"}`);
    fs.mkdirSync(path.join(dir, 'usage-session.json.log'));
    fs.mkdirSync(path.join(dir, 'state'));
    const fifo = path.join(dir, 'state', '.provider-quota-dead');
    const made = spawnSync('mkfifo', [fifo]);
    assert.equal(made.status, 0, 'mkfifo unavailable');
    fs.symlinkSync(fifo, path.join(dir, 'provider-state-link'));
    assert.equal(readCachedFile(fifo), null);
    assert.equal(readCachedFile(path.join(dir, 'provider-state-link')), null);
    assert.equal(readCachedFile(path.join(dir, 'usage-session.json')), null);

    const result = spawnSync(process.execPath, [SCRIPT, '--json', '--state-dir', dir], {
        encoding: 'utf8', env: cleanEnv({ HOME: home }), timeout: 5000,
    });
    assert.equal(result.error, undefined);
    assert.equal(result.status, 0);
    assert.equal(result.stderr, '');
    const state = JSON.parse(result.stdout);
    assertValid(state);
    assert.equal(state.workflow.active, false);
    assert.equal(state.spend.total_cost_usd, 0);
    assert.deepEqual(state.providers, []);
});

test('parseArgs and main handle flags, help, and errors', t => {
    assert.deepEqual(parseArgs(['--json', '--state-dir', '/x', '--session-id', 's']),
        { ok: true, options: { json: true, help: false, stateDir: '/x', sessionId: 's' } });
    assert.equal(parseArgs(['--state-dir']).ok, false);
    assert.equal(parseArgs(['--session-id', '--json']).ok, false);
    assert.equal(parseArgs(['--nope']).ok, false);
    let out = '';
    let err = '';
    const io = { stdout: s => { out += s; }, stderr: s => { err += s; }, env: {}, home: tmp(t), now: NOW };
    assert.equal(main(['--bogus'], io), 2);
    assert.match(err, /unknown option/);
    assert.equal(main(['--state-dir', path.join(io.home, 'none')], io), 0);
    assert.match(out, /^octopus: idle \| spend \$0\.00 \(no budget\) \| providers none cached\n$/);
});

test('bin/octopus dispatches band-state', { skip: process.platform === 'win32' }, t => {
    const home = tmp(t);
    const env = cleanEnv({ HOME: home });
    const json = spawnSync('bash', [OCTOPUS_BIN, 'band-state', '--json', '--state-dir', path.join(home, 'none')], { encoding: 'utf8', env });
    assert.equal(json.status, 0, json.stderr);
    assertValid(JSON.parse(json.stdout));
    const help = spawnSync('bash', [OCTOPUS_BIN, 'band-state', '--help'], { encoding: 'utf8', env });
    assert.equal(help.status, 0);
    assert.match(help.stdout, /Usage: octopus band-state/);
    const bad = spawnSync('bash', [OCTOPUS_BIN, 'band-state', '--state-dir'], { encoding: 'utf8', env });
    assert.equal(bad.status, 2);
    assert.match(bad.stderr, /requires a value/);
    const top = spawnSync('bash', [OCTOPUS_BIN, 'help'], { encoding: 'utf8', env });
    assert.match(top.stdout, /band-state/);
});

// Regression tests for the Round 1 cross-family review of PR 3.3.

const ledgerEvent = (call, state, agent, cost, total, ts) => JSON.stringify({
    schema: 'octopus/usage-event-v2', call_id: call, state, agent, timestamp: ts, cost_usd: cost, usage: { total },
});

test('provider ids that name Object.prototype members never touch a prototype', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const before = Object.getOwnPropertyNames(Object.prototype).sort();
    write(path.join(dir, 'usage-session.json.log'), ['__proto__', 'constructor', 'toString'].map((agent, i) =>
        ledgerEvent(`c${i}`, 'completed', agent, 0.25, 10, '2026-12-13T11:00:00Z')).join('\n'));
    const state = collect(dir, home);
    assert.deepEqual(Object.getOwnPropertyNames(Object.prototype).sort(), before);
    assert.equal(({}).cost_usd, undefined);
    assert.equal(typeof ({}).toString, 'function');
    assertValid(state);
    const parsed = JSON.parse(JSON.stringify(state));
    assert.deepEqual(Object.keys(parsed.spend.by_provider), ['__proto__', 'constructor', 'toString']);
    for (const id of ['__proto__', 'constructor', 'toString']) {
        assert.deepEqual(Object.getOwnPropertyDescriptor(parsed.spend.by_provider, id).value,
            { cost_usd: 0.25, calls: 1, tokens: 10 }, id);
    }
    // Aggregated usage-session.json rows take the same path.
    fs.rmSync(path.join(dir, 'usage-session.json.log'));
    write(path.join(dir, 'usage-session.json'),
        '{"total_calls":2,"total_cost_estimated":1,"by_agent":{"__proto__":{"cost":0.5,"calls":1},"toString":{"cost":0.5,"calls":1}}}');
    const usage = collect(dir, home);
    assert.deepEqual(Object.keys(JSON.parse(JSON.stringify(usage)).spend.by_provider), ['__proto__', 'toString']);
    assert.deepEqual(Object.getOwnPropertyNames(Object.prototype).sort(), before);
});

test('workflow activation matches hook-activation.sh in both directions', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const missing = path.join(dir, 'none');
    assert.equal(collect(missing, home, { env: { OCTOPUS_ACTIVE_WORKFLOW: 'true' } }).workflow.active, true);
    for (const flag of ['1', 'on', 'yes']) {
        assert.equal(collect(missing, home, { env: { OCTOPUS_ACTIVE_WORKFLOW: flag } }).workflow.active, true, flag);
    }
    for (const flag of ['TRUE', 'Yes', 'enabled', '']) {
        assert.equal(collect(missing, home, { env: { OCTOPUS_ACTIVE_WORKFLOW: flag } }).workflow.active, false, flag);
    }
    const session = (value, extra) => { write(path.join(dir, 'session.json'), value); return collect(dir, home, extra).workflow.active; };
    assert.equal(session({ phase: 'ink' }, { sessionId: 'abc' }), false);
    assert.equal(session({ phase: 'ink', status: 'running' }, { sessionId: 'abc' }), false, 'no host_session_id');
    assert.equal(session({ phase: 'ink', host_session_id: 'abc' }, { sessionId: 'abc' }), false, 'no status');
    assert.equal(session({ phase: 'ink', status: 'running', host_session_id: 'abc' }, {}), false, 'no resolved session');
    assert.equal(session({ status: 'running', host_session_id: 'abc' }, { sessionId: 'abc' }), true, 'phase omitted');
    assert.equal(session({ phase: null, workflow_status: 'started', host_session_id: 'abc' }, { sessionId: 'abc' }), true);
    assert.equal(session({ phase: 'done', status: 'active', host_session_id: 'abc' }, { sessionId: 'abc' }), false);
    assert.equal(session({ phase: 'ink', status: 'paused', host_session_id: 'abc' }, { sessionId: 'abc' }), false);
    assert.equal(session([{ status: 'running', host_session_id: 'abc' }], { sessionId: 'abc' }), false, 'array');
    assert.equal(session({ phase: 'ink', status: 'running', host_session_id: 'abc' },
        { env: { CLAUDE_SESSION_ID: 'abc' } }), true, 'CLAUDE_SESSION_ID fallback');
    assert.equal(session({ phase: 'ink', status: 'running', host_session_id: 'abc' },
        { sessionId: 'abc', env: { CLAUDE_CODE_SESSION_ID: 'zzz' } }), true, '--session-id wins');
});

test('budget precedence, explicit --state-dir isolation, and disabled values', t => {
    const home = tmp(t);
    const pluginData = tmp(t);
    const explicit = tmp(t);
    write(path.join(home, '.claude-octopus', 'user-config.json'), { max_cost_usd: 100 });
    write(path.join(pluginData, 'user-config.json'), { max_cost_usd: 10 });
    assert.equal(resolveBudget({ CLAUDE_PLUGIN_DATA: pluginData, CLAUDE_PLUGIN_OPTION_MAX_COST_USD: '7' }, home), 7);
    assert.equal(resolveBudget({ CLAUDE_PLUGIN_DATA: pluginData, CLAUDE_PLUGIN_OPTION_MAX_COST_USD: '7',
        OCTOPUS_MAX_COST_USD: '3' }, home), 3);
    // An explicit --state-dir reads only its own user-config.json.
    assert.equal(resolveBudget({ CLAUDE_PLUGIN_DATA: pluginData }, home, explicit), null);
    write(path.join(explicit, 'user-config.json'), { max_cost_usd: 4 });
    assert.equal(resolveBudget({ CLAUDE_PLUGIN_DATA: pluginData }, home, explicit), 4);
    assert.equal(collectBandState({ env: {}, home, now: NOW, stateDir: explicit }).spend.budget_usd, 4);
    // Zero, negative, and non-numeric values disable the budget, as in PR 3.1 budget-gate.sh, instead of falling through.
    for (const value of ['0', '0.0', '-2', 'abc', ' 5', '5abc', '1e999']) {
        assert.equal(resolveBudget({ OCTOPUS_MAX_COST_USD: value, CLAUDE_PLUGIN_DATA: pluginData }, home), null, value);
    }
    assert.equal(resolveBudget({ OCTOPUS_MAX_COST_USD: '1.5e1' }, home), 15);
    assert.equal(resolveBudget({ OCTOPUS_MAX_COST_USD: '.5', CLAUDE_PLUGIN_DATA: pluginData }, home), 0.5);
    assert.equal(resolveBudget({ OCTOPUS_MAX_COST_USD: '.5\n', CLAUDE_PLUGIN_DATA: pluginData }, home), 0.5);
    assert.equal(resolveBudget({ OCTOPUS_MAX_COST_USD: '2.5\n\n', CLAUDE_PLUGIN_DATA: pluginData }, home), 2.5);
    assert.equal(resolveBudget({ OCTOPUS_MAX_COST_USD: '.5e-400', CLAUDE_PLUGIN_DATA: pluginData }, home), Number.MIN_VALUE);
    assert.equal(budgetStatus(10, resolveBudget({ OCTOPUS_MAX_COST_USD: '.5e-400' }, home)), 'over');
    for (const value of ['.0', '.', '..5', '\n', '0.0e-400']) {
        assert.equal(resolveBudget({ OCTOPUS_MAX_COST_USD: value, CLAUDE_PLUGIN_DATA: pluginData }, home), null, value);
    }
    write(path.join(pluginData, 'user-config.json'), { max_cost_usd: 0 });
    assert.equal(resolveBudget({ CLAUDE_PLUGIN_DATA: pluginData }, home), null, 'config 0 does not fall through to legacy');
    write(path.join(pluginData, 'user-config.json'), { max_cost_usd: '12.5' });
    assert.equal(resolveBudget({ CLAUDE_PLUGIN_DATA: pluginData }, home), 12.5);
    write(path.join(pluginData, 'user-config.json'), { max_cost_usd: true });
    assert.equal(resolveBudget({ CLAUDE_PLUGIN_DATA: pluginData }, home), null);
    write(path.join(pluginData, 'user-config.json'), { max_cost_usd: null });
    assert.equal(resolveBudget({ CLAUDE_PLUGIN_DATA: pluginData }, home), 100, 'null falls through');
    const link = path.join(tmp(t), 'plugin-link');
    fs.symlinkSync(explicit, link);
    assert.equal(resolveBudget({ CLAUDE_PLUGIN_DATA: link }, home), 100, 'symlinked CLAUDE_PLUGIN_DATA is skipped');
    const state = collectBandState({ env: { OCTOPUS_MAX_COST_USD: '0' }, home, now: NOW, stateDir: explicit });
    assert.equal(state.spend.budget_usd, null);
    assert.equal(state.spend.budget_status, 'none');
    assertValid(state);
});

test('budget resolves per-CLAUDE_CONFIG_DIR HOME mirror only in Claude context', t => {
    const home = tmp(t);
    const legacyDir = path.join(home, '.claude-octopus');
    const pluginData = tmp(t);
    const profileDir = path.join(home, 'work-profile');
    const digest = crypto.createHash('sha256').update(profileDir, 'utf8').digest('hex');
    const profileMirror = `plugin-user-config-${digest}.json`;

    write(path.join(legacyDir, 'user-config.json'), { max_cost_usd: 100 });
    write(path.join(legacyDir, 'plugin-user-config.json'), { max_cost_usd: 25 });
    write(path.join(legacyDir, profileMirror), { max_cost_usd: '.75' });
    write(path.join(pluginData, 'user-config.json'), { max_cost_usd: 15 });

    // Default profile mirror in Claude context when CLAUDE_PLUGIN_DATA is absent.
    assert.equal(pluginConfigMirrorName({}, home), 'plugin-user-config.json');
    assert.equal(pluginConfigMirrorName({ CLAUDE_CONFIG_DIR: `${home}/.claude///` }, home), 'plugin-user-config.json');
    assert.equal(resolveBudget({ CLAUDECODE: '1' }, home), 25);
    assert.equal(resolveBudget({ CLAUDECODE: '1', CLAUDE_CONFIG_DIR: `${home}/.claude/` }, home), 25);

    // Custom CLAUDE_CONFIG_DIR with trailing slashes matches plugin-config-path.sh SHA-256 mirror.
    assert.equal(pluginConfigMirrorName({ CLAUDE_CONFIG_DIR: `${profileDir}///` }, home), profileMirror);
    assert.equal(resolveBudget({ CLAUDECODE: '1', CLAUDE_CONFIG_DIR: `${profileDir}///` }, home), 0.75);

    // CLAUDE_PLUGIN_DATA wins over the HOME mirror without falling through to the mirror.
    write(path.join(pluginData, 'user-config.json'), { max_cost_usd: null });
    assert.equal(resolveBudget({ CLAUDECODE: '1', CLAUDE_PLUGIN_DATA: pluginData }, home), 100);

    // Non-Claude contexts (Codex, Factory, standalone) ignore both HOME mirrors and CLAUDE_PLUGIN_DATA.
    write(path.join(pluginData, 'user-config.json'), { max_cost_usd: 15 });
    for (const [label, env] of [
        ['standalone with CLAUDE_CONFIG_DIR only', { CLAUDE_CONFIG_DIR: profileDir }],
        ['codex thread', { CLAUDECODE: '1', CODEX_THREAD_ID: 't1', CLAUDE_PLUGIN_DATA: pluginData }],
        ['factory droid', { CLAUDECODE: '1', DROID_PLUGIN_ROOT: '/opt/factory', CLAUDE_PLUGIN_DATA: pluginData }],
        ['codex cache CLAUDE_PLUGIN_ROOT', { CLAUDE_PLUGIN_ROOT: '/home/u/.codex/plugins/cache/octo' }],
        ['CODEX_HOME cache CLAUDE_PLUGIN_ROOT', { CODEX_HOME: '/tmp/ch', CLAUDE_PLUGIN_ROOT: '/tmp/ch/plugins/cache/octo' }],
        ['explicit OCTOPUS_HOST=codex', { CLAUDECODE: '1', OCTOPUS_HOST: 'codex', CLAUDE_PLUGIN_DATA: pluginData }],
    ]) {
        assert.equal(inClaudeContext(env), false, label);
        assert.equal(resolveBudget(env, home), 100, label);
    }

    // CODEX_HOME=/ strips its trailing slash to empty like host-runtime.sh, so /plugins/cache/octo stays Claude.
    assert.equal(inClaudeContext({ CODEX_HOME: '/', CLAUDE_PLUGIN_ROOT: '/plugins/cache/octo' }), true);
    assert.equal(resolveBudget({ CODEX_HOME: '/', CLAUDE_PLUGIN_ROOT: '/plugins/cache/octo' }, home), 25);

    // Non-UTF-8 POSIX bytes in CLAUDE_CONFIG_DIR hash the raw OS bytes on Linux to match plugin-config-path.sh.
    if (process.platform === 'linux') {
        const rawProfile = Buffer.concat([Buffer.from('/tmp/caf', 'utf8'), Buffer.from([0xe9])]);
        const rawDigest = crypto.createHash('sha256').update(rawProfile).digest('hex');
        write(path.join(legacyDir, `plugin-user-config-${rawDigest}.json`), { max_cost_usd: 7 });
        const py = spawnSync('python3', ['-c',
            'import os, subprocess, sys; env = {"HOME": sys.argv[1], "PATH": os.environ["PATH"], "CLAUDECODE": "1"}; '
            + 'env_b = {k.encode(): v.encode() for k, v in env.items()}; '
            + 'env_b[b"CLAUDE_CONFIG_DIR"] = b"/tmp/caf\\xe9"; '
            + 'r = subprocess.run([sys.argv[2], sys.argv[3], "--json"], env=env_b, capture_output=True); '
            + 'sys.stdout.buffer.write(r.stdout); sys.exit(r.returncode)',
            home, process.execPath, SCRIPT], { encoding: 'utf8' });
        assert.equal(py.status, 0);
        assert.equal(JSON.parse(py.stdout).spend.budget_usd, 7);
    }

    // Symlinked mirror file is refused and falls through to legacy user-config.json.
    const symlinkHome = tmp(t);
    const symlinkLegacy = path.join(symlinkHome, '.claude-octopus');
    const outside = path.join(tmp(t), 'secret.json');
    write(outside, { max_cost_usd: 1 });
    write(path.join(symlinkLegacy, 'user-config.json'), { max_cost_usd: 88 });
    fs.symlinkSync(outside, path.join(symlinkLegacy, 'plugin-user-config.json'));
    assert.equal(resolveBudget({ CLAUDECODE: '1' }, symlinkHome), 88);
});

test('a completed event with unknown usage replaces the reservation estimate', () => {
    const records = reconcileUsageLog([
        ledgerEvent('a', 'reserved', 'codex', 5, 500, 'T1'),
        ledgerEvent('a', 'completed', 'codex', null, null, 'T2'),
        ledgerEvent('a', 'failed', 'codex', 9, 900, 'T3'),
        ledgerEvent('b', 'reserved', 'gemini', 2, 200, 'T1'),
        ledgerEvent('b', 'failed', 'gemini', null, null, 'T2'),
    ].join('\n'));
    assert.deepEqual(records.map(r => [r.state, r.cost_usd, r.total_tokens]), [
        ['completed', null, null],
        // usage-ledger.py keeps known values when a non-completed terminal event omits them.
        ['failed', 2, 200],
    ]);
});

test('provider health follows the order calls finished, not reservation order', t => {
    const home = tmp(t);
    const dir = tmp(t);
    write(path.join(dir, 'usage-session.json.log'), [
        ledgerEvent('A', 'reserved', 'codex', null, null, '2026-12-13T10:00:00Z'),
        ledgerEvent('B', 'reserved', 'codex', null, null, '2026-12-13T10:01:00Z'),
        ledgerEvent('B', 'completed', 'codex', 0.1, 10, '2026-12-13T10:02:00Z'),
        ledgerEvent('A', 'failed', 'codex', null, null, '2026-12-13T10:05:00Z'),
    ].join('\n'));
    assert.deepEqual(collect(dir, home).providers,
        [{ id: 'codex', status: 'degraded', source: 'usage-session.json.log', updated_at: '2026-12-13T10:05:00Z' }]);
});

test('legacy state never overrides a populated workspace', t => {
    const home = tmp(t);
    const legacy = path.join(home, '.claude-octopus');
    const workspace = tmp(t);
    write(path.join(legacy, 'usage-session.json.log'), ledgerEvent('x', 'completed', 'claude', 9, 900, 'T'));
    write(path.join(legacy, 'state', '.provider-quota-dead'), 'codex\n');
    write(path.join(workspace, 'metrics-session.json'), { totals: { estimated_cost_usd: 1, agent_calls: 1 } });
    const env = { CLAUDE_PLUGIN_DATA: workspace };
    let state = collectBandState({ env, home, now: NOW });
    assert.equal(state.spend.source, 'metrics-session.json');
    assert.equal(state.spend.total_cost_usd, 1);
    // Legacy quota marks still apply while the workspace has no marker file at all.
    assert.deepEqual(state.providers.map(p => p.id), ['codex']);
    write(path.join(workspace, 'state', '.provider-quota-dead'), '');
    state = collectBandState({ env, home, now: NOW });
    assert.deepEqual(state.providers, [], 'an emptied workspace marker is authoritative');
    // With no workspace spend source at all, legacy spend is the fallback.
    fs.rmSync(path.join(workspace, 'metrics-session.json'));
    assert.equal(collectBandState({ env, home, now: NOW }).spend.source, 'usage-session.json.log');
});

test('symlinks inside a state directory are never followed', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const outside = tmp(t);
    write(path.join(outside, 'secret.json'), { current_phase: 'leak', status: 'running', host_session_id: 'abc',
        totals: { estimated_cost_usd: 42, agent_calls: 1 }, max_cost_usd: 1 });
    write(path.join(outside, 'list'), 'codex\n');
    for (const name of ['session.json', 'metrics-session.json', 'user-config.json']) {
        fs.symlinkSync(path.join(outside, 'secret.json'), path.join(dir, name));
    }
    fs.mkdirSync(path.join(dir, 'state'));
    fs.symlinkSync(path.join(outside, 'list'), path.join(dir, 'state', '.provider-quota-dead'));
    assert.equal(readCachedFile(path.join(dir, 'session.json')), null);
    const state = collect(dir, home, { sessionId: 'abc' });
    assert.equal(state.workflow.phase, null);
    assert.equal(state.spend.total_cost_usd, 0);
    assert.equal(state.spend.budget_usd, null);
    assert.equal(state.workflow.active, false);
    assert.equal(state.providers.length, 0);
    assert.doesNotMatch(JSON.stringify(state), /leak/);
});

test('quota markers follow quota-watcher.sh expiry and never throw on bad timestamps', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const nowSec = Math.floor(NOW / 1000);
    const marker = path.join(dir, 'state', '.provider-quota-dead');
    const run = (list, meta, { fallback, mtime = nowSec - 10, env = {} } = {}) => {
        fs.rmSync(path.join(dir, 'state'), { recursive: true, force: true });
        write(marker, list);
        if (meta !== undefined) write(`${marker}.meta`, meta);
        if (fallback !== undefined) write(`${marker}.meta.fallback`, fallback);
        fs.utimesSync(marker, mtime, mtime);
        const state = collect(dir, home, { env });
        assertValid(state);
        return state.providers.map(p => [p.id, p.updated_at]);
    };
    assert.deepEqual(run('agy\n', 'agy\t99999999999999999\t0\n'), [['agy', null]], 'out-of-range timestamp');
    // A malformed TTL falls back to the marker mtime and the global TTL.
    assert.deepEqual(run('agy\n', `agy\t${nowSec - 7200}\tabc\n`), [['agy', new Date((nowSec - 10) * 1000).toISOString()]]);
    assert.deepEqual(run('agy\n', `agy\t${nowSec - 60}\tabc\n`, { mtime: nowSec - 7200 }), []);
    // "default" with a malformed OCTOPUS_QUOTA_DEAD_TTL stays in force.
    assert.equal(run('agy\n', `agy\t${nowSec - 99999}\tdefault\n`, { env: { OCTOPUS_QUOTA_DEAD_TTL: 'abc' } }).length, 1);
    // A malformed global TTL disables mtime expiry.
    assert.equal(run('agy\n', undefined, { mtime: nowSec - 99999, env: { OCTOPUS_QUOTA_DEAD_TTL: 'x' } }).length, 1);
    // The fallback sidecar row wins over the main metadata row, and the last row per provider wins.
    assert.deepEqual(run('agy\n', `agy\t${nowSec}\t0\n`, { fallback: `agy\t${nowSec - 7200}\t3600\n` }), []);
    assert.equal(run('agy\n', `agy\t${nowSec - 7200}\t3600\nagy\t${nowSec}\t0\n`).length, 1);
    // grep -qxF matches whole lines only.
    assert.deepEqual(run(' agy\nagy \n', undefined), []);
});

test('corrupt ledger text does not hide a valid spend source', t => {
    const home = tmp(t);
    const dir = tmp(t);
    write(path.join(dir, 'metrics-session.json'), { totals: { estimated_cost_usd: 0.5, agent_calls: 2 } });
    fs.writeFileSync(path.join(dir, 'usage-session.json.log'), Buffer.from('truncated\n\xff\xfe\x00garbage\n{"partial', 'latin1'));
    const state = collect(dir, home);
    assert.equal(state.spend.source, 'metrics-session.json');
    assert.equal(state.spend.total_calls, 2);
    assert.deepEqual(reconcileUsageLog('truncated\nnot|a|ledger|row'), []);
});

test('huge finite spend stays finite and the validator ignores inherited keys', t => {
    const home = tmp(t);
    const dir = tmp(t);
    write(path.join(dir, 'metrics-session.json'), {
        phases: [{ agent: 'codex', estimated_cost_usd: 1e308 }, { agent: 'codex', estimated_cost_usd: 1e308 }],
        totals: { estimated_cost_usd: 1e305, agent_calls: 2 },
    });
    const state = JSON.parse(JSON.stringify(collect(dir, home)));
    assert.equal(state.spend.total_cost_usd, 1e305);
    assert.equal(state.spend.by_provider.codex.cost_usd, Number.MAX_VALUE);
    assertValid(state);
    assert.ok(validateBandState({ ...state, workflow: { ...state.workflow, constructor: 1 } }, SCHEMA)
        .includes('$.workflow.constructor: additional property'));
    assert.ok(validateBandState({ ...state, toString: 'x' }, SCHEMA).includes('$.toString: additional property'));
    assert.ok(validateBandState(Object.create(state), SCHEMA).includes('$.spend: required'));
});

test('option-like values, multi-line summaries, and padded cooldowns are rejected', t => {
    for (const argv of [['--state-dir', '-h'], ['--state-dir', '--json'], ['--session-id', '-x'], ['--state-dir='], ['--session-id', '']]) {
        assert.equal(parseArgs(argv).ok, false, argv.join(' '));
    }
    assert.equal(parseArgs(['--state-dir=-weird']).options.stateDir, '-weird');
    assert.equal(parseArgs(['--session-id=a=b']).options.sessionId, 'a=b');
    let err = '';
    assert.equal(main(['--state-dir', '-h'], { stdout: () => {}, stderr: s => { err += s; }, env: {}, home: tmp(t), now: NOW }), 2);
    assert.match(err, /--state-dir requires a value/);

    const home = tmp(t);
    const dir = tmp(t);
    write(path.join(dir, 'session.json'), { phase: 'ink\r\nINJECTED x' });
    let out = '';
    assert.equal(main(['--state-dir', dir], { stdout: s => { out += s; }, env: { OCTOPUS_ACTIVE_WORKFLOW: '1' }, home, now: NOW }), 0);
    assert.equal(out.split('\n').length, 2, JSON.stringify(out));
    assert.match(out, /^octopus: active ink INJECTED x \|/);

    const nowSec = Math.floor(NOW / 1000);
    const breaker = path.join(dir, 'provider-state');
    write(path.join(breaker, 'a.cooldown'), `${nowSec - 30}\n`);
    write(path.join(breaker, 'b.cooldown'), ` ${nowSec - 30}`);
    write(path.join(breaker, 'c.cooldown'), `${nowSec - 30} `);
    write(path.join(breaker, 'd.cooldown'), `${nowSec - 30}\r\n`);
    write(path.join(breaker, 'e.cooldown'), `${nowSec + 30}`);
    assert.deepEqual(collect(dir, home).providers.map(p => p.id), ['a']);
});

test('symlinked state directories and subdirectories supply no data', { skip: process.platform === 'win32' }, t => {
    const home = tmp(t);
    const target = tmp(t);
    const nowSec = Math.floor(NOW / 1000);
    write(path.join(target, 'session.json'), { current_phase: 'leak', status: 'running', host_session_id: 'abc' });
    write(path.join(target, 'metrics-session.json'), { totals: { estimated_cost_usd: 42, agent_calls: 1 } });
    write(path.join(target, 'user-config.json'), { max_cost_usd: 1 });
    write(path.join(target, 'state', '.provider-quota-dead'), 'codex\n');
    write(path.join(target, 'provider-state', 'gemini.cooldown'), `${nowSec - 10}`);
    const link = path.join(tmp(t), 'plugin-data');
    fs.symlinkSync(target, link);
    const empty = state => {
        assertValid(state);
        assert.equal(state.workflow.phase, null);
        assert.equal(state.workflow.active, false);
        assert.equal(state.spend.source, null);
        assert.equal(state.spend.budget_usd, null);
        assert.deepEqual(state.providers, []);
        assert.equal(state.providers.length, 0);
        assert.equal(state.spend.total_cost_usd, 0);
        assert.doesNotMatch(JSON.stringify(state), /leak/);
    };
    for (const env of [{ CLAUDE_PLUGIN_DATA: link }, { CLAUDE_PLUGIN_DATA: `${link}/` },
        { CLAUDE_OCTOPUS_WORKSPACE: link }, { WORKSPACE_DIR: link }]) {
        empty(collectBandState({ env, home, now: NOW, sessionId: 'abc' }));
    }
    empty(collect(link, home, { sessionId: 'abc' }));
    // A symlinked legacy ~/.claude-octopus is refused the same way.
    const linkedHome = tmp(t);
    fs.symlinkSync(target, path.join(linkedHome, '.claude-octopus'));
    empty(collectBandState({ env: {}, home: linkedHome, now: NOW, sessionId: 'abc' }));

    // Real state directory, symlinked state/ and provider-state/ subdirectories.
    const dir = tmp(t);
    fs.symlinkSync(path.join(target, 'state'), path.join(dir, 'state'));
    fs.symlinkSync(path.join(target, 'provider-state'), path.join(dir, 'provider-state'));
    assert.deepEqual(collect(dir, home).providers, []);
    fs.rmSync(path.join(dir, 'state'));
    fs.rmSync(path.join(dir, 'provider-state'));
    write(path.join(dir, 'state', '.provider-quota-dead'), 'codex\n');
    write(path.join(dir, 'provider-state', 'gemini.cooldown'), `${nowSec - 10}`);
    assert.deepEqual(collect(dir, home).providers.map(p => p.id), ['codex', 'gemini'], 'real directories still work');
});

test('token totals saturate at MAX_SAFE_INTEGER instead of serializing as null', t => {
    const home = tmp(t);
    const dir = tmp(t);
    write(path.join(dir, 'metrics-session.json'), {
        phases: [{ agent: 'codex', estimated_tokens: 1e308 }, { agent: 'codex', estimated_tokens: 1e308 }],
        totals: { estimated_cost_usd: 1, agent_calls: 2, estimated_tokens: 1e308 },
    });
    let state = JSON.parse(JSON.stringify(collect(dir, home)));
    assert.equal(state.spend.total_tokens, Number.MAX_SAFE_INTEGER);
    assert.equal(state.spend.by_provider.codex.tokens, Number.MAX_SAFE_INTEGER);
    assertValid(state);
    write(path.join(dir, 'usage-session.json.log'), [
        ledgerEvent('a', 'completed', 'codex', 0.1, 1e308, 'T1'),
        ledgerEvent('b', 'completed', 'codex', 0.1, 1e308, 'T2'),
    ].join('\n'));
    state = JSON.parse(JSON.stringify(collect(dir, home)));
    assert.equal(state.spend.source, 'usage-session.json.log');
    assert.equal(state.spend.total_tokens, Number.MAX_SAFE_INTEGER);
    assert.equal(state.spend.by_provider.codex.tokens, Number.MAX_SAFE_INTEGER);
    assertValid(state);
});

test('an explicit max_cost_usd of false or another scalar never revives the legacy budget', t => {
    const home = tmp(t);
    const pluginData = tmp(t);
    write(path.join(home, '.claude-octopus', 'user-config.json'), { max_cost_usd: 100 });
    const budget = value => {
        write(path.join(pluginData, 'user-config.json'), { max_cost_usd: value });
        return resolveBudget({ CLAUDE_PLUGIN_DATA: pluginData }, home);
    };
    for (const value of [false, true, 0, -5, 'abc', '0']) assert.equal(budget(value), null, JSON.stringify(value));
    // Matches jq `scalars | select(. != null and . != "")`: these are absent and fall through.
    for (const value of [null, '', [], {}]) assert.equal(budget(value), 100, JSON.stringify(value));
    const state = collectBandState({ env: { CLAUDE_PLUGIN_DATA: pluginData }, home, now: NOW });
    assert.equal(state.spend.budget_usd, 100);
    budget(false);
    const disabled = collectBandState({ env: { CLAUDE_PLUGIN_DATA: pluginData }, home, now: NOW });
    assert.equal(disabled.spend.budget_usd, null);
    assert.equal(disabled.spend.budget_status, 'none');
});

test('budget status uses unrounded spend, as budget-gate.sh does', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const status = (cost, limit) => {
        write(path.join(dir, 'metrics-session.json'), { totals: { estimated_cost_usd: cost, agent_calls: 1 } });
        return collect(dir, home, { env: { OCTOPUS_MAX_COST_USD: limit } }).spend;
    };
    assert.deepEqual([status(0.0000004, '0.0000004').budget_status, status(0.0000004, '0.0000004').total_cost_usd], ['over', 0]);
    assert.equal(status(0.00000035, '0.0000004').budget_status, 'warning');
    assert.equal(status(0.0000001, '0.0000004').budget_status, 'ok');
});

test('invalid UTF-8 and malformed legacy rows do not hide valid spend', t => {
    const home = tmp(t);
    const dir = tmp(t);
    write(path.join(dir, 'usage-session.json'), { total_calls: 3, total_cost_usd: 0.25 });
    const log = path.join(dir, 'usage-session.json.log');
    fs.writeFileSync(log, Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from('|a|b|c|d|e|f|g|h\n')]));
    let state = collect(dir, home);
    assert.equal(state.spend.source, 'usage-session.json');
    assert.equal(state.spend.total_calls, 3);
    const good = '2026-12-13T10:00:00Z|codex|gpt|probe|actual|1|2|3|0.5|10';
    for (const bad of [
        'x|a|b|c|d|e|f|g|h',
        good.replace('2026-12-13T10:00:00Z', 'yesterday'),
        good.replace('|codex|', '|co dex|'),
        good.replace('|3|', '|3.5|'),
        good.replace('|0.5|', '|-0.5|'),
        good.replace('|10', '|10|acct|extra'),
        good.replace('gpt', 'g�t'),
    ]) {
        assert.deepEqual(reconcileUsageLog(bad), [], bad);
    }
    assert.equal(reconcileUsageLog(good).length, 1);
    assert.equal(reconcileUsageLog(`${good}|acct`).length, 1);
    assert.equal(reconcileUsageLog(good.replace('|1|2|3|0.5|', '|null|unknown||unknown|')).length, 1);
    fs.writeFileSync(log, `${good}\n`);
    state = collect(dir, home);
    assert.equal(state.spend.source, 'usage-session.json.log');
    assert.equal(state.spend.total_cost_usd, 0.5);
});

test('many tiny calls keep their spend per provider and in total', t => {
    const home = tmp(t);
    const dir = tmp(t);
    write(path.join(dir, 'usage-session.json.log'), Array.from({ length: 10 }, (_, i) =>
        ledgerEvent(`c${i}`, 'completed', 'codex', 0.0000004, 1, `T${i}`)).join('\n'));
    let state = collect(dir, home);
    assert.equal(state.spend.total_cost_usd, 0.000004);
    assert.equal(state.spend.by_provider.codex.cost_usd, 0.000004);
    fs.rmSync(path.join(dir, 'usage-session.json.log'));
    write(path.join(dir, 'metrics-session.json'), {
        phases: Array.from({ length: 10 }, () => ({ agent: 'gemini', estimated_cost_usd: 0.0000004 })),
        totals: { estimated_cost_usd: 0.000004, agent_calls: 10 },
    });
    state = collect(dir, home);
    assert.equal(state.spend.by_provider.gemini.cost_usd, 0.000004);
    assertValid(state);
});

test('workflow activation drops trailing newlines like shell command substitution', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const active = session => {
        write(path.join(dir, 'session.json'), session);
        return collect(dir, home, { sessionId: 'abc' }).workflow.active;
    };
    assert.equal(active({ status: 'running\n', phase: 'ink', host_session_id: 'abc' }), true);
    assert.equal(active({ status: 'running', phase: 'done\n', host_session_id: 'abc' }), false);
    assert.equal(active({ status: 'running', current_phase: 'complete\n\n', host_session_id: 'abc' }), false);
    assert.equal(active({ workflow_status: 'active\n', host_session_id: 'abc\n' }), true);
    assert.equal(active({ status: 'running\r\n', phase: 'ink', host_session_id: 'abc' }), false, 'only \\n is dropped');
    write(path.join(dir, 'session.json'), { status: 'running\n', phase: 'ink', host_session_id: 'abc\n' });
    assert.equal(collect(dir, home, { sessionId: 'abc\n' }).workflow.active, true, 'caller id from --session-id');
    for (const env of [{ CLAUDE_CODE_SESSION_ID: 'abc\n' }, { CLAUDE_SESSION_ID: 'abc\n' }]) {
        assert.equal(collectBandState({ env: { ...env, CLAUDE_PLUGIN_DATA: dir }, home, now: NOW }).workflow.active, true);
    }
    assert.equal(collect(dir, home, { sessionId: '\n' }).workflow.active, false, 'newline-only caller id');
});

test('a JSON ledger row with invalid UTF-8 is skipped, not counted', t => {
    const home = tmp(t);
    const dir = tmp(t);
    write(path.join(dir, 'usage-session.json'), { total_calls: 1, total_cost_usd: 9 });
    const row = (/** @type {string} */ agent) => Buffer.from(JSON.stringify({
        schema: 'octopus/usage-event-v2', call_id: `c-${agent}`, agent, state: 'completed', cost_usd: 1, usage: { total: 5 },
    }));
    const log = path.join(dir, 'usage-session.json.log');
    // 0xff inside the agent string: lossy decoding would turn it into a counted U+FFFD row.
    const bad = row('codex-X');
    bad[bad.indexOf('-X') + 1] = 0xff;
    fs.writeFileSync(log, bad);
    let state = collect(dir, home);
    assert.equal(state.spend.source, 'usage-session.json');
    assert.equal(state.spend.total_cost_usd, 9);
    assert.deepEqual(reconcileUsageLog(bad), []);
    // A valid line in the same log still counts.
    fs.writeFileSync(log, Buffer.concat([bad, Buffer.from('\n'), row('gemini'), Buffer.from('\n')]));
    state = collect(dir, home);
    assert.equal(state.spend.source, 'usage-session.json.log');
    assert.equal(state.spend.total_cost_usd, 1);
    assert.deepEqual(Object.keys(state.spend.by_provider), ['gemini']);
});

test('PR #1681 review regressions: tilde expansion, snapshot newline fallback, oversized ledger coverage, and linear LF trim', t => {
    const home = tmp(t);
    // 1. Expand leading ~ in CLAUDE_PLUGIN_DATA and CLAUDE_OCTOPUS_WORKSPACE, leaving WORKSPACE_DIR and --state-dir literal.
    assert.equal(resolveStateDirs({ CLAUDE_OCTOPUS_WORKSPACE: '~/octo-ws' }, home).stateDir, path.join(home, 'octo-ws'));
    assert.equal(resolveStateDirs({ CLAUDE_PLUGIN_DATA: '~/plugin-data', CLAUDE_OCTOPUS_WORKSPACE: '~/octo-ws' }, home).stateDir, path.join(home, 'plugin-data'));
    assert.equal(resolveStateDirs({ WORKSPACE_DIR: '~/literal-ws' }, home).stateDir, path.resolve('~/literal-ws'));
    assert.equal(resolveStateDirs({ CLAUDE_OCTOPUS_WORKSPACE: '~/octo-ws' }, home, '~/explicit').stateDir, path.resolve('~/explicit'));

    // 2. Snapshot {"max_cost_usd":"\n"} falls back to legacy budget, while env "\n", 0, and false still disable.
    const legacyDir = path.join(home, '.claude-octopus');
    const pluginData = path.join(home, 'plugin-data');
    write(path.join(legacyDir, 'user-config.json'), { max_cost_usd: 100 });
    write(path.join(pluginData, 'user-config.json'), { max_cost_usd: '\n' });
    assert.equal(resolveBudget({ CLAUDE_PLUGIN_DATA: pluginData, CLAUDECODE: '1' }, home), 100);
    assert.equal(resolveBudget({ OCTOPUS_MAX_COST_USD: '\n', CLAUDE_PLUGIN_DATA: pluginData, CLAUDECODE: '1' }, home), null);
    write(path.join(pluginData, 'user-config.json'), { max_cost_usd: '0' });
    assert.equal(resolveBudget({ CLAUDE_PLUGIN_DATA: pluginData, CLAUDECODE: '1' }, home), null);
    write(path.join(pluginData, 'user-config.json'), { max_cost_usd: false });
    assert.equal(resolveBudget({ CLAUDE_PLUGIN_DATA: pluginData, CLAUDECODE: '1' }, home), null);

    // 3. Oversized usage-session.json.log reports ledger_coverage='unavailable', preserves fallback source, and blocks legacy fallback.
    const ws = tmp(t);
    write(path.join(legacyDir, 'usage-session.json'), { total_calls: 9, total_cost_usd: 99 });
    fs.writeFileSync(path.join(ws, 'usage-session.json.log'), 'x'.repeat(MAX_READ_BYTES + 1));
    let state = collectBandState({ env: { CLAUDE_OCTOPUS_WORKSPACE: ws }, home, now: NOW });
    assertValid(state);
    assert.equal(state.spend.ledger_coverage, 'unavailable');
    assert.equal(state.spend.source, null);
    assert.equal(state.spend.total_cost_usd, 0);
    assert.ok(formatSummary(state).includes('[ledger unavailable]'));
    write(path.join(ws, 'usage-session.json'), { total_calls: 2, total_cost_usd: 3.5 });
    state = collectBandState({ env: { CLAUDE_OCTOPUS_WORKSPACE: ws }, home, now: NOW });
    assertValid(state);
    assert.equal(state.spend.ledger_coverage, 'unavailable');
    assert.equal(state.spend.source, 'usage-session.json');
    assert.equal(state.spend.total_cost_usd, 3.5);

    // 4. Linear trailing-LF stripping handles long interior LF runs quickly without backtracking.
    const interiorLfs = `${'\n'.repeat(100_000)}x\n\n`;
    const started = process.hrtime.bigint();
    assert.equal(resolveBudget({ OCTOPUS_MAX_COST_USD: interiorLfs }, home), null);
    const elapsedMs = Number(process.hrtime.bigint() - started) / 1e6;
    assert.ok(elapsedMs < 200, `trailing LF strip took ${elapsedMs}ms`);
});

test('workflow activation applies 24-hour expiry rule matching hook-activation.sh', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const sessionFile = path.join(dir, 'session.json');
    write(sessionFile, { current_phase: 'tangle', status: 'in_progress', host_session_id: 'abc' });

    // Exactly 86400s old is still active (strictly > 86400 expires).
    const exactBoundary = new Date(NOW - 86400 * 1000);
    fs.utimesSync(sessionFile, exactBoundary, exactBoundary);
    assert.equal(collect(dir, home, { sessionId: 'abc' }).workflow.active, true, '86400s boundary stays active');

    // 86401s old is expired -> inactive by default.
    const expiredTime = new Date(NOW - 86401 * 1000);
    fs.utimesSync(sessionFile, expiredTime, expiredTime);
    assert.equal(collect(dir, home, { sessionId: 'abc' }).workflow.active, false, '86401s session expires');

    // Explicit OCTOPUS_ACTIVE_WORKFLOW override still activates an expired session.
    assert.equal(
        collect(dir, home, { sessionId: 'abc', env: { OCTOPUS_ACTIVE_WORKFLOW: 'true' } }).workflow.active,
        true,
        'explicit activation override wins over expiry',
    );

    // Timestamp lookup failure (non-finite now) preserves active behavior instead of failing closed.
    assert.equal(
        collectBandState({ env: {}, home, now: Number.NaN, stateDir: dir, sessionId: 'abc' }).workflow.active,
        true,
        'timestamp failure preserves active state',
    );
});

test('incremental usage checkpoint matches full parse across appends, transitions, and incomplete lines', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const log = path.join(dir, 'usage-session.json.log');
    const cpPath = path.join(dir, 'band-usage-checkpoint.json');

    // Initial write: one pending reservation + one completed call + one legacy row (all newline-terminated).
    const chunk1 = [
        ledgerEvent('r1', 'reserved', 'codex', 5, 500, '2026-12-13T10:00:00Z'),
        ledgerEvent('c1', 'completed', 'gemini', 0.25, 400, '2026-12-13T10:01:00Z'),
        '2026-12-13T10:02:00Z|claude|opus|probe|legacy|1|2|300|0.1|5',
        '',
    ].join('\n');
    write(log, chunk1);

    const state1 = collect(dir, home);
    assertValid(state1);
    assert.equal(state1.spend.source, 'usage-session.json.log');
    assert.equal(state1.spend.total_calls, 3);
    assert.equal(state1.spend.total_cost_usd, 5.35);
    assert.equal(state1.spend.total_tokens, 1200);
    assert.ok(fs.existsSync(cpPath), 'checkpoint should be persisted');
    if (process.platform !== 'win32') {
        assert.equal(fs.lstatSync(cpPath).mode & 0o777, 0o600, 'checkpoint must be mode 0600');
    }
    const cp1 = JSON.parse(fs.readFileSync(cpPath, 'utf8'));
    assert.equal(cp1.offset, Buffer.byteLength(chunk1, 'utf8'));
    assert.equal(cp1.ino, fs.statSync(log).ino);

    // Append across checkpoint boundary: resolve r1 (replacing estimate), duplicate c1 (ignored), add new failed call + incomplete trailing line.
    const chunk2Complete = [
        ledgerEvent('r1', 'completed', 'codex', 0.4, 800, '2026-12-13T10:05:00Z'),
        ledgerEvent('c1', 'failed', 'gemini', 99, 99999, '2026-12-13T10:06:00Z'),
        ledgerEvent('f1', 'failed', 'codex', 0.05, 50, '2026-12-13T10:07:00Z'),
        '',
    ].join('\n');
    const partialTail = ledgerEvent('tail', 'completed', 'agy', 0.15, 200, '2026-12-13T10:08:00Z');
    fs.appendFileSync(log, chunk2Complete + partialTail);

    const state2 = collect(dir, home);
    assertValid(state2);
    // Parity check against fresh full scan in an isolated directory (no checkpoint).
    const freshDir = tmp(t);
    fs.copyFileSync(log, path.join(freshDir, 'usage-session.json.log'));
    const freshState = collect(freshDir, home);
    assert.deepEqual(state2.spend, freshState.spend);
    assert.deepEqual(state2.providers, freshState.providers);

    // Checkpoint offset stops at the last complete newline (does not swallow partialTail).
    const cp2 = JSON.parse(fs.readFileSync(cpPath, 'utf8'));
    assert.equal(cp2.offset, Buffer.byteLength(chunk1 + chunk2Complete, 'utf8'));

    // Finish partialTail with newline and append one more event.
    const chunk3 = '\n' + ledgerEvent('c2', 'completed', 'codex', 0.1, 100, '2026-12-13T10:09:00Z') + '\n';
    fs.appendFileSync(log, chunk3);
    const state3 = collect(dir, home);
    const freshDir3 = tmp(t);
    fs.copyFileSync(log, path.join(freshDir3, 'usage-session.json.log'));
    const freshState3 = collect(freshDir3, home);
    assert.deepEqual(state3.spend, freshState3.spend);
    assert.deepEqual(state3.providers, freshState3.providers);
    assert.equal(JSON.parse(fs.readFileSync(cpPath, 'utf8')).offset, fs.statSync(log).size);
});

test('incremental checkpoint recovers seamlessly from rotation, truncation, overwrite, and corruption', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const log = path.join(dir, 'usage-session.json.log');
    const cpPath = path.join(dir, 'band-usage-checkpoint.json');

    write(log, [
        ledgerEvent('a1', 'completed', 'codex', 1.0, 100, '2026-12-13T10:00:00Z'),
        ledgerEvent('a2', 'completed', 'gemini', 2.0, 200, '2026-12-13T10:01:00Z'),
        '',
    ].join('\n'));
    assert.equal(collect(dir, home).spend.total_cost_usd, 3.0);

    // 1. Corrupt checkpoint JSON -> full scan and refresh.
    fs.writeFileSync(cpPath, '{corrupt json');
    assert.equal(collect(dir, home).spend.total_cost_usd, 3.0);
    assert.equal(JSON.parse(fs.readFileSync(cpPath, 'utf8')).offset, fs.statSync(log).size);

    // 2. Truncation (size < cp.offset) -> full scan and refresh.
    const smaller = ledgerEvent('b1', 'completed', 'claude', 0.5, 50, '2026-12-13T11:00:00Z') + '\n';
    fs.writeFileSync(log, smaller);
    let state = collect(dir, home);
    assert.equal(state.spend.total_cost_usd, 0.5);
    assert.equal(state.spend.total_calls, 1);
    assert.equal(JSON.parse(fs.readFileSync(cpPath, 'utf8')).offset, Buffer.byteLength(smaller, 'utf8'));

    // 3. In-place overwrite with larger size on same inode -> fingerprint catches it and full-scans.
    const largerSameInode = [
        ledgerEvent('c1', 'completed', 'codex', 4.0, 400, '2026-12-13T11:10:00Z'),
        ledgerEvent('c2', 'completed', 'codex', 1.5, 150, '2026-12-13T11:11:00Z'),
        '',
    ].join('\n');
    fs.writeFileSync(log, largerSameInode);
    state = collect(dir, home);
    assert.equal(state.spend.total_cost_usd, 5.5);
    assert.equal(state.spend.total_calls, 2);

    // 4. Rotation (unlink + recreate with new inode) -> full scan and refresh.
    fs.unlinkSync(log);
    const rotated = ledgerEvent('d1', 'completed', 'agy', 0.75, 75, '2026-12-13T12:00:00Z') + '\n';
    fs.writeFileSync(log, rotated);
    state = collect(dir, home);
    assert.equal(state.spend.total_cost_usd, 0.75);
    assert.equal(state.spend.total_calls, 1);
    assert.equal(JSON.parse(fs.readFileSync(cpPath, 'utf8')).ino, fs.statSync(log).ino);
});

test('incremental checkpoint invalidates on same-size interior overwrite and interior overwrite + append', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const log = path.join(dir, 'usage-session.json.log');
    const cpPath = path.join(dir, 'band-usage-checkpoint.json');

    // Three lines where head (>=64B) and tail (>=64B) stay identical across edits.
    const headLine = ledgerEvent('head-001', 'completed', 'codex', 1, 100, '2026-12-13T10:00:00Z');
    const midBefore = ledgerEvent('mid-002x', 'completed', 'gemini', 3, 300, '2026-12-13T10:01:00Z');
    const midAfter = ledgerEvent('mid-002', 'completed', 'gemini', 11, 300, '2026-12-13T10:01:00Z');
    const tailLine = ledgerEvent('tail-003', 'completed', 'claude', 2, 200, '2026-12-13T10:02:00Z');
    assert.equal(Buffer.byteLength(midBefore, 'utf8'), Buffer.byteLength(midAfter, 'utf8'), 'middle line must keep exact byte length');
    assert.ok(Buffer.byteLength(headLine, 'utf8') > 64 && Buffer.byteLength(tailLine, 'utf8') > 64);

    const initialContent = [headLine, midBefore, tailLine, ''].join('\n');
    const modifiedContent = [headLine, midAfter, tailLine, ''].join('\n');
    assert.equal(Buffer.byteLength(initialContent, 'utf8'), Buffer.byteLength(modifiedContent, 'utf8'));

    write(log, initialContent);
    const initialState = collect(dir, home);
    assert.equal(initialState.spend.total_cost_usd, 6);
    const cpInitial = JSON.parse(fs.readFileSync(cpPath, 'utf8'));
    assert.equal(cpInitial.version, 2);
    assert.match(cpInitial.prefixHash, /^[0-9a-f]{64}$/);

    // (a) Same-size interior overwrite on the same inode (head & tail bytes unchanged).
    const fd = fs.openSync(log, 'r+');
    try {
        fs.writeSync(fd, Buffer.from(modifiedContent, 'utf8'), 0, Buffer.byteLength(modifiedContent, 'utf8'), 0);
    } finally {
        fs.closeSync(fd);
    }
    const overwrittenState = collect(dir, home);
    assert.equal(overwrittenState.spend.total_cost_usd, 14, 'same-size interior overwrite ($3 -> $11) must invalidate checkpoint');
    assert.equal(overwrittenState.spend.by_provider.gemini.cost_usd, 11);

    // (b) Interior overwrite + append (size grows while original head & boundary tail bytes stay identical).
    const midAfter2 = ledgerEvent('mid-002', 'completed', 'gemini', 19, 300, '2026-12-13T10:01:00Z');
    const appendedLine = ledgerEvent('extra-04', 'completed', 'agy', 4, 400, '2026-12-13T10:03:00Z');
    assert.equal(Buffer.byteLength(midAfter2, 'utf8'), Buffer.byteLength(midAfter, 'utf8'));
    const overwrittenPlusAppend = [headLine, midAfter2, tailLine, appendedLine, ''].join('\n');
    const fd2 = fs.openSync(log, 'r+');
    try {
        fs.writeSync(fd2, Buffer.from(overwrittenPlusAppend, 'utf8'), 0, Buffer.byteLength(overwrittenPlusAppend, 'utf8'), 0);
    } finally {
        fs.closeSync(fd2);
    }
    const appendedState = collect(dir, home);
    assert.equal(appendedState.spend.total_cost_usd, 26, 'interior overwrite ($11 -> $19) + append ($4) must full-rescan');
    assert.equal(appendedState.spend.total_calls, 4);
    assert.equal(appendedState.spend.by_provider.gemini.cost_usd, 19);
    assert.equal(appendedState.spend.by_provider.agy.cost_usd, 4);
});

test('checkpoint rejects symlinks and degrades safely in read-only state directories', { skip: process.platform === 'win32' }, async t => {
    const home = tmp(t);
    const dir = tmp(t);
    const outside = tmp(t);
    const log = path.join(dir, 'usage-session.json.log');
    const cpPath = path.join(dir, 'band-usage-checkpoint.json');
    const outsideTarget = path.join(outside, 'victim.json');

    write(outsideTarget, '{"sentinel":"untouched"}');
    write(log, ledgerEvent('s1', 'completed', 'codex', 1.25, 100, '2026-12-13T10:00:00Z') + '\n');
    fs.symlinkSync(outsideTarget, cpPath);

    // Must ignore the symlinked checkpoint and never overwrite the symlink target.
    const state = collect(dir, home);
    assertValid(state);
    assert.equal(state.spend.total_cost_usd, 1.25);
    assert.equal(fs.lstatSync(cpPath).isSymbolicLink(), true, 'symlink must not be replaced');
    assert.equal(fs.readFileSync(outsideTarget, 'utf8'), '{"sentinel":"untouched"}');

    // Read-only state directory: probe that mode 0500 actually denies file
    // creation (root / CAP_DAC_OVERRIDE runners bypass DAC checks).
    await t.test('read-only state directory skips checkpoint without throwing', sub => {
        const roDir = tmp(sub);
        write(path.join(roDir, 'usage-session.json.log'), ledgerEvent('r1', 'completed', 'claude', 0.8, 80, '2026-12-13T10:00:00Z') + '\n');
        fs.chmodSync(roDir, 0o500);
        try {
            const probePath = path.join(roDir, '.write-probe');
            let deniesWrites = false;
            try {
                fs.writeFileSync(probePath, '');
                fs.unlinkSync(probePath);
            } catch {
                deniesWrites = true;
            }
            if (!deniesWrites) {
                sub.skip('runner allows writes inside mode 0500 directory (e.g., CAP_DAC_OVERRIDE)');
                return;
            }
            const roRes = spawnSync(process.execPath, [SCRIPT, '--json', '--state-dir', roDir], {
                encoding: 'utf8', env: cleanEnv({ HOME: home }),
            });
            assert.equal(roRes.status, 0, roRes.stderr);
            const roState = JSON.parse(roRes.stdout);
            assertValid(roState);
            assert.equal(roState.spend.total_cost_usd, 0.8);
            assert.equal(fs.existsSync(path.join(roDir, 'band-usage-checkpoint.json')), false);
        } finally {
            fs.chmodSync(roDir, 0o700);
        }
    });
});

test('checkpoint detects same-size same-mtime overwrite even after >100ms and updates single-pass append hash cleanly', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const log = path.join(dir, 'usage-session.json.log');
    const cpPath = path.join(dir, 'band-usage-checkpoint.json');

    const lineBefore = ledgerEvent('delayed-1', 'completed', 'codex', 2, 200, '2026-12-13T10:00:00Z') + '\n';
    const lineAfter = ledgerEvent('delayed-1', 'completed', 'codex', 9, 200, '2026-12-13T10:00:00Z') + '\n';
    assert.equal(Buffer.byteLength(lineBefore, 'utf8'), Buffer.byteLength(lineAfter, 'utf8'));

    write(log, lineBefore);
    // Backdate mtime by 10 seconds (far past any 100ms racy window) before initial checkpoint.
    const oldTime = new Date(Date.now() - 10_000);
    fs.utimesSync(log, oldTime, oldTime);

    const state1 = collect(dir, home);
    assert.equal(state1.spend.total_cost_usd, 2);
    const cp1 = JSON.parse(fs.readFileSync(cpPath, 'utf8'));
    const statBefore = fs.statSync(log);

    // Overwrite in place with exact same byte length, then restore the exact old mtime
    // and force the checkpoint's ctimeMs to match the overwritten file's ctimeMs
    // (simulating a delayed/restored same-size/same-timestamp file >100ms after mtime).
    const fd = fs.openSync(log, 'r+');
    try {
        fs.writeSync(fd, Buffer.from(lineAfter, 'utf8'), 0, Buffer.byteLength(lineAfter, 'utf8'), 0);
    } finally {
        fs.closeSync(fd);
    }
    fs.utimesSync(log, statBefore.atime, statBefore.mtime);
    const statAfter = fs.statSync(log);
    cp1.mtimeMs = statAfter.mtimeMs;
    cp1.ctimeMs = statAfter.ctimeMs;
    fs.writeFileSync(cpPath, JSON.stringify(cp1));

    const state2 = collect(dir, home);
    assert.equal(state2.spend.total_cost_usd, 9, 'same-size same-mtime overwrite >100ms old must still be detected via prefixHash');

    // Append a new line and verify single-pass prefix verification + updated checkpoint hash.
    const appended = ledgerEvent('delayed-2', 'completed', 'gemini', 3.5, 350, '2026-12-13T10:05:00Z') + '\n';
    fs.appendFileSync(log, appended);
    const state3 = collect(dir, home);
    assert.equal(state3.spend.total_cost_usd, 12.5);
    assert.equal(state3.spend.total_calls, 2);

    const cp3 = JSON.parse(fs.readFileSync(cpPath, 'utf8'));
    assert.equal(cp3.offset, fs.statSync(log).size);
    const expectedHash = crypto.createHash('sha256').update(fs.readFileSync(log)).digest('hex');
    assert.equal(cp3.prefixHash, expectedHash, 'single-pass append must persist exact SHA-256 of committed bytes');
});

test('out-of-order call completions preserve reconcileUsageLog accumulation order and budget_status at limit', t => {
    const home = tmp(t);
    const coldDir = tmp(t);
    const warmDir = tmp(t);

    // Reserve A first, complete B ($0.06) and C ($0.86), then complete A ($0.08).
    // In IEEE-754: 0.08 + 0.06 + 0.86 === 1 (over $1 budget),
    // whereas 0.06 + 0.86 + 0.08 === 0.9999999999999999 (would downgrade to warning).
    const reserveA = ledgerEvent('call-A', 'reserved', 'codex', 0.5, 500, '2026-12-13T10:00:00Z');
    const completeB = ledgerEvent('call-B', 'completed', 'claude', 0.06, 60, '2026-12-13T10:00:01Z');
    const completeC = ledgerEvent('call-C', 'completed', 'gemini', 0.86, 860, '2026-12-13T10:00:02Z');
    const completeA = ledgerEvent('call-A', 'completed', 'codex', 0.08, 80, '2026-12-13T10:00:03Z');
    const fullLog = `${[reserveA, completeB, completeC, completeA].join('\n')}\n`;

    // Ground truth from reconcileUsageLog().
    const expectedRawCost = reconcileUsageLog(fullLog).reduce((sum, rec) => sum + (rec.cost_usd ?? 0), 0);
    assert.equal(expectedRawCost, 1);
    assert.equal(budgetStatus(expectedRawCost, 1), 'over');

    // Cold full scan through incremental accumulator.
    write(path.join(coldDir, 'usage-session.json.log'), fullLog);
    const coldState = collect(coldDir, home, { env: { OCTOPUS_MAX_COST_USD: '1' } });
    assertValid(coldState);
    assert.equal(coldState.spend.total_cost_usd, 1);
    assert.equal(coldState.spend.budget_status, 'over', 'cold scan must match reconcileUsageLog accumulation order');

    // Warm checkpoint across the out-of-order completion boundary.
    const warmLog = path.join(warmDir, 'usage-session.json.log');
    write(warmLog, `${[reserveA, completeB, completeC].join('\n')}\n`);
    const midState = collect(warmDir, home, { env: { OCTOPUS_MAX_COST_USD: '1' } });
    assertValid(midState);
    assert.equal(midState.spend.total_calls, 3);
    assert.equal(midState.spend.budget_status, 'over');

    fs.appendFileSync(warmLog, `${completeA}\n`);
    const warmState = collect(warmDir, home, { env: { OCTOPUS_MAX_COST_USD: '1' } });
    assertValid(warmState);
    assert.equal(warmState.spend.total_cost_usd, 1);
    assert.equal(warmState.spend.budget_status, 'over', 'warm checkpoint must match reconcileUsageLog accumulation order');
    assert.deepEqual(warmState.spend, coldState.spend);
    assert.deepEqual(warmState.providers, coldState.providers);
});

test('cost projection attaches only when >= 2 completed and > 0 remaining steps, and surfaces budget warnings', t => {
    const home = tmp(t);
    const dir = tmp(t);
    write(path.join(dir, 'metrics-session.json'), {
        phases: [
            { agent: 'codex', estimated_tokens: 500, estimated_cost_usd: 1.2 },
            { agent: 'gemini', estimated_tokens: 500, estimated_cost_usd: 1.2 },
        ],
        totals: { estimated_cost_usd: 2.4, agent_calls: 2, estimated_tokens: 1000 },
    });

    // Fewer than 2 completed steps -> no projection
    write(path.join(dir, 'session.json'), {
        current_phase: 'grasp',
        status: 'in_progress',
        host_session_id: 's1',
        completed_steps: 1,
        remaining_steps: 3,
    });
    const underMin = collect(dir, home, { sessionId: 's1' });
    assertValid(underMin);
    assert.equal(underMin.spend.projection, undefined);
    assert.ok(!formatSummary(underMin).includes('Est. remaining:'));

    // Zero remaining steps -> no projection
    write(path.join(dir, 'session.json'), {
        current_phase: 'ink',
        status: 'in_progress',
        host_session_id: 's1',
        completed_steps: 4,
        remaining_steps: 0,
    });
    const noRemaining = collect(dir, home, { sessionId: 's1' });
    assertValid(noRemaining);
    assert.equal(noRemaining.spend.projection, undefined);

    // 2 completed, 3 remaining, $2.40 spent -> avg $1.20, est remaining $3.60, total $6.00 (under $10 ceiling)
    write(path.join(dir, 'session.json'), {
        current_phase: 'tangle',
        status: 'in_progress',
        host_session_id: 's1',
        completed_steps: 2,
        remaining_steps: 3,
    });
    const underBudget = collect(dir, home, { sessionId: 's1', env: { OCTOPUS_BUDGET_CEILING: '10.00' } });
    assertValid(underBudget);
    assert.deepEqual(underBudget.spend.projection, {
        completed_steps: 2,
        remaining_steps: 3,
        avg_cost_per_step: 1.2,
        projected_remaining: 3.6,
        projected_total: 6,
        budget_ceiling: 10,
        budget_warning: false,
        budget_overage: 0,
    });
    assert.ok(formatSummary(underBudget).includes('Est. remaining: $3.60'));
    assert.ok(!formatSummary(underBudget).includes('> $10.00 budget'));

    // Over $5.00 budget ceiling -> budget_warning true, overage $1.00
    const overBudget = collect(dir, home, { sessionId: 's1', env: { OCTOPUS_BUDGET_CEILING: '5.00' } });
    assertValid(overBudget);
    assert.equal(overBudget.spend.projection.budget_warning, true);
    assert.equal(overBudget.spend.projection.budget_overage, 1);
    assert.ok(formatSummary(overBudget).includes('Est. remaining: $3.60'));
    assert.ok(formatSummary(overBudget).includes('Est. $6.00 > $5.00 budget'));
});

test('cost projection requires active fresh session and actual measured spend source', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const sessionFile = path.join(dir, 'session.json');
    const metricsFile = path.join(dir, 'metrics-session.json');

    // Active session with no spend source at all -> no projection (never projects $0.00 from missing spend)
    write(sessionFile, {
        current_phase: 'tangle',
        status: 'in_progress',
        host_session_id: 's1',
        completed_steps: 2,
        remaining_steps: 3,
    });
    const missingSpend = collect(dir, home, { sessionId: 's1' });
    assertValid(missingSpend);
    assert.equal(missingSpend.workflow.active, true);
    assert.equal(missingSpend.spend.source, null);
    assert.equal(missingSpend.spend.projection, undefined);
    assert.equal(computeCostProjection([dir], null, null, {}, { workflowActive: true }), null);
    assert.equal(computeCostProjection([dir], undefined, null, {}, { workflowActive: true }), null);

    // Spend file lacking any numeric cost field -> no projection
    write(metricsFile, { totals: { agent_calls: 2, estimated_tokens: 500 } });
    const missingCostField = collect(dir, home, { sessionId: 's1' });
    assertValid(missingCostField);
    assert.equal(missingCostField.spend.projection, undefined);

    // Explicit measured $0.00 spend on active session -> projection IS computed
    write(metricsFile, { totals: { estimated_cost_usd: 0, agent_calls: 2, estimated_tokens: 500 } });
    const zeroMeasured = collect(dir, home, { sessionId: 's1' });
    assertValid(zeroMeasured);
    assert.deepEqual(zeroMeasured.spend.projection, {
        completed_steps: 2,
        remaining_steps: 3,
        avg_cost_per_step: 0,
        projected_remaining: 0,
        projected_total: 0,
        budget_ceiling: null,
        budget_warning: false,
        budget_overage: 0,
    });

    // Populate real spend ($2.40) and verify session-activity/freshness gates
    write(metricsFile, { totals: { estimated_cost_usd: 2.4, agent_calls: 2, estimated_tokens: 1000 } });

    // Foreign session id -> workflow inactive -> no projection
    const foreignSession = collect(dir, home, { sessionId: 'other-session' });
    assertValid(foreignSession);
    assert.equal(foreignSession.workflow.active, false);
    assert.equal(foreignSession.spend.projection, undefined);

    // Missing caller session id -> workflow inactive -> no projection
    const noSession = collect(dir, home);
    assertValid(noSession);
    assert.equal(noSession.workflow.active, false);
    assert.equal(noSession.spend.projection, undefined);

    // Completed / failed status or complete phase -> workflow inactive -> no projection
    for (const inactiveSession of [
        { current_phase: 'tangle', status: 'completed', host_session_id: 's1', completed_steps: 2, remaining_steps: 3 },
        { current_phase: 'tangle', status: 'failed', host_session_id: 's1', completed_steps: 2, remaining_steps: 3 },
        { current_phase: 'complete', status: 'in_progress', host_session_id: 's1', completed_steps: 2, remaining_steps: 3 },
    ]) {
        write(sessionFile, inactiveSession);
        const inactive = collect(dir, home, { sessionId: 's1' });
        assertValid(inactive);
        assert.equal(inactive.workflow.active, false);
        assert.equal(inactive.spend.projection, undefined);
    }

    // Expired session (> 24h old mtime) -> workflow inactive -> no projection
    write(sessionFile, {
        current_phase: 'tangle',
        status: 'in_progress',
        host_session_id: 's1',
        completed_steps: 2,
        remaining_steps: 3,
    });
    const expiredTime = new Date(NOW - 86401 * 1000);
    fs.utimesSync(sessionFile, expiredTime, expiredTime);
    const expired = collect(dir, home, { sessionId: 's1' });
    assertValid(expired);
    assert.equal(expired.workflow.active, false);
    assert.equal(expired.spend.projection, undefined);

    // Session without total_steps / total_phases / remaining_steps -> no projection
    write(sessionFile, {
        current_phase: 'tangle',
        status: 'in_progress',
        host_session_id: 's1',
        completed_phases: 2,
    });
    const noTotal = collect(dir, home, { sessionId: 's1' });
    assertValid(noTotal);
    assert.equal(noTotal.workflow.active, true);
    assert.equal(noTotal.spend.projection, undefined);
});

test('cost projection enforces unified budget ceiling precedence, strict numeric grammar, and finite bounds', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const sessionFile = path.join(dir, 'session.json');
    const metricsFile = path.join(dir, 'metrics-session.json');

    write(sessionFile, {
        current_phase: 'tangle',
        status: 'in_progress',
        host_session_id: 's1',
        completed_steps: 2,
        remaining_steps: 3,
    });
    write(metricsFile, {
        totals: { estimated_cost_usd: 2.4, agent_calls: 2, estimated_tokens: 1000 },
    });

    // Scientific notation 4e0 and OCTOPUS_MAX_COST_USD=4 parity
    const sci = collect(dir, home, { sessionId: 's1', env: { OCTOPUS_BUDGET_CEILING: '4e0' } });
    assertValid(sci);
    assert.equal(sci.spend.projection.budget_ceiling, 4);
    assert.equal(sci.spend.projection.budget_warning, true);
    assert.equal(sci.spend.projection.budget_overage, 2);

    const maxCost = collect(dir, home, { sessionId: 's1', env: { OCTOPUS_MAX_COST_USD: '4' } });
    assertValid(maxCost);
    assert.equal(maxCost.spend.projection.budget_ceiling, 4);
    assert.equal(maxCost.spend.projection.budget_warning, true);
    assert.equal(maxCost.spend.projection.budget_overage, 2);

    // Invalid ambient env vars are safely ignored and fall through to the next precedence source
    const fallthrough = collect(dir, home, {
        sessionId: 's1',
        env: { OCTOPUS_BUDGET_CEILING: 'abc', OCTO_BUDGET_CEILING: '0x10', OCTOPUS_MAX_COST_USD: '4' },
    });
    assertValid(fallthrough);
    assert.equal(fallthrough.spend.projection.budget_ceiling, 4);
    assert.equal(fallthrough.spend.projection.budget_warning, true);

    // Precedence: OCTOPUS_BUDGET_CEILING > OCTO_BUDGET_CEILING > OCTOPUS_MAX_COST_USD > session/metrics file
    write(sessionFile, {
        current_phase: 'tangle',
        status: 'in_progress',
        host_session_id: 's1',
        completed_steps: 2,
        remaining_steps: 3,
        budget_ceiling: 3,
    });
    assert.equal(
        collect(dir, home, {
            sessionId: 's1',
            env: { OCTOPUS_BUDGET_CEILING: '10', OCTO_BUDGET_CEILING: '5', OCTOPUS_MAX_COST_USD: '4' },
        }).spend.projection.budget_ceiling,
        10,
    );
    assert.equal(
        collect(dir, home, {
            sessionId: 's1',
            env: { OCTOPUS_BUDGET_CEILING: ' 10', OCTO_BUDGET_CEILING: '5', OCTOPUS_MAX_COST_USD: '4' },
        }).spend.projection.budget_ceiling,
        5,
    );
    assert.equal(
        collect(dir, home, {
            sessionId: 's1',
            env: { OCTOPUS_BUDGET_CEILING: 'abc', OCTO_BUDGET_CEILING: 'NaN', OCTOPUS_MAX_COST_USD: '4e0' },
        }).spend.projection.budget_ceiling,
        4,
    );
    assert.equal(
        collect(dir, home, {
            sessionId: 's1',
            env: { OCTOPUS_BUDGET_CEILING: ' 5', OCTO_BUDGET_CEILING: '0x10', OCTOPUS_MAX_COST_USD: 'Infinity' },
        }).spend.projection.budget_ceiling,
        3,
    );

    // Reject strict grammar violations across all invalid forms when no fallback exists
    write(sessionFile, {
        current_phase: 'tangle',
        status: 'in_progress',
        host_session_id: 's1',
        completed_steps: 2,
        remaining_steps: 3,
    });
    for (const bad of ['abc', ' 5', '5 ', '5\n', '0x10', 'Infinity', 'NaN', '1e15', '1e999', '0', '-5']) {
        const res = collect(dir, home, {
            sessionId: 's1',
            env: { OCTOPUS_BUDGET_CEILING: bad, OCTO_BUDGET_CEILING: bad, OCTOPUS_MAX_COST_USD: bad },
        });
        assertValid(res);
        assert.equal(res.spend.projection.budget_ceiling, null, `must reject ${JSON.stringify(bad)}`);
        assert.equal(res.spend.projection.budget_warning, false, `must not warn on ${JSON.stringify(bad)}`);
    }

    // Astronomical spend or computed projection >= 1e15 suppresses projection instead of overflowing
    write(metricsFile, { totals: { estimated_cost_usd: 1e15, agent_calls: 2 } });
    assert.equal(collect(dir, home, { sessionId: 's1' }).spend.projection, undefined);

    write(sessionFile, {
        current_phase: 'tangle',
        status: 'in_progress',
        host_session_id: 's1',
        completed_steps: 2,
        remaining_steps: 100,
    });
    write(metricsFile, { totals: { estimated_cost_usd: 1e14, agent_calls: 2 } });
    assert.equal(collect(dir, home, { sessionId: 's1' }).spend.projection, undefined);
});

test('usage ledger tracks hasNumericCost across accumulator, pending records, and checkpoints (null cost suppresses $0.00 projection, explicit 0 projects $0.00)', t => {
    const home = tmp(t);
    const dir = tmp(t);
    const sessionFile = path.join(dir, 'session.json');
    const log = path.join(dir, 'usage-session.json.log');
    const cpPath = path.join(dir, 'band-usage-checkpoint.json');

    write(sessionFile, {
        current_phase: 'tangle',
        status: 'in_progress',
        host_session_id: 's1',
        completed_steps: 2,
        remaining_steps: 3,
    });

    // 1. Ledger events with only cost_usd: null -> no $0.00 projection (cold scan + warm checkpoint hit)
    write(log, [
        ledgerEvent('null-1', 'completed', 'codex', null, 500, '2026-12-13T10:00:00Z'),
        ledgerEvent('null-2', 'completed', 'gemini', null, 600, '2026-12-13T10:01:00Z'),
        '',
    ].join('\n'));
    const coldNull = collect(dir, home, { sessionId: 's1' });
    assertValid(coldNull);
    assert.equal(coldNull.spend.source, 'usage-session.json.log');
    assert.equal(coldNull.spend.total_calls, 2);
    assert.equal(coldNull.spend.total_cost_usd, 0);
    assert.equal(coldNull.spend.projection ?? null, null);
    assert.ok(!formatSummary(coldNull).includes('Est. remaining:'));

    const cpNull = JSON.parse(fs.readFileSync(cpPath, 'utf8'));
    assert.equal(cpNull.totals.hasNumericCost, false);

    // Warm checkpoint hit preserves hasNumericCost: false
    const warmNull = collect(dir, home, { sessionId: 's1' });
    assertValid(warmNull);
    assert.equal(warmNull.spend.projection ?? null, null);

    // Legacy checkpoint missing totals.hasNumericCost triggers full rescan and rewrites flag cleanly
    delete cpNull.totals.hasNumericCost;
    fs.writeFileSync(cpPath, JSON.stringify(cpNull));
    const rescannedNull = collect(dir, home, { sessionId: 's1' });
    assertValid(rescannedNull);
    assert.equal(rescannedNull.spend.projection ?? null, null);
    assert.equal(JSON.parse(fs.readFileSync(cpPath, 'utf8')).totals.hasNumericCost, false);

    // 2. Reserved event with numeric cost_usd -> projected while pending; completed with cost_usd: null replaces it -> suppressed
    fs.appendFileSync(log, ledgerEvent('pend-1', 'reserved', 'codex', 2.0, 200, '2026-12-13T10:02:00Z') + '\n');
    const pendingNumeric = collect(dir, home, { sessionId: 's1' });
    assertValid(pendingNumeric);
    assert.equal(pendingNumeric.spend.projection?.projected_total, 5);
    assert.equal(JSON.parse(fs.readFileSync(cpPath, 'utf8')).totals.hasNumericCost, false);

    fs.appendFileSync(log, ledgerEvent('pend-1', 'completed', 'codex', null, 250, '2026-12-13T10:03:00Z') + '\n');
    const resolvedNull = collect(dir, home, { sessionId: 's1' });
    assertValid(resolvedNull);
    assert.equal(resolvedNull.spend.projection ?? null, null);
    assert.equal(JSON.parse(fs.readFileSync(cpPath, 'utf8')).totals.hasNumericCost, false);

    // 3. Appending explicit numeric cost_usd: 0 flips hasNumericCost to true and projects $0.00 (cold + warm)
    fs.appendFileSync(log, ledgerEvent('zero-1', 'completed', 'claude', 0, 100, '2026-12-13T10:04:00Z') + '\n');
    const appendedZero = collect(dir, home, { sessionId: 's1' });
    assertValid(appendedZero);
    assert.deepEqual(appendedZero.spend.projection, {
        completed_steps: 2,
        remaining_steps: 3,
        avg_cost_per_step: 0,
        projected_remaining: 0,
        projected_total: 0,
        budget_ceiling: null,
        budget_warning: false,
        budget_overage: 0,
    });
    assert.ok(formatSummary(appendedZero).includes('Est. remaining: $0.00'));
    assert.equal(JSON.parse(fs.readFileSync(cpPath, 'utf8')).totals.hasNumericCost, true);

    // Warm checkpoint hit preserves hasNumericCost: true and $0.00 projection
    const warmZero = collect(dir, home, { sessionId: 's1' });
    assertValid(warmZero);
    assert.deepEqual(warmZero.spend.projection, appendedZero.spend.projection);

    // 4. Fresh log with only a pending reserved cost_usd: 0 also projects $0.00
    const zeroPendingDir = tmp(t);
    write(path.join(zeroPendingDir, 'session.json'), {
        current_phase: 'tangle',
        status: 'in_progress',
        host_session_id: 's1',
        completed_steps: 2,
        remaining_steps: 3,
    });
    write(path.join(zeroPendingDir, 'usage-session.json.log'), ledgerEvent('z-res', 'reserved', 'codex', 0, 50, '2026-12-13T10:05:00Z') + '\n');
    const pendingZero = collect(zeroPendingDir, home, { sessionId: 's1' });
    assertValid(pendingZero);
    assert.equal(pendingZero.spend.projection?.projected_total, 0);
});

test('computeCostProjection uses passed validated session snapshot without re-reading disk and validates disk reads when omitted', t => {
    const dir = tmp(t);
    const sessionFile = path.join(dir, 'session.json');

    // Write a DIFFERENT, expired, foreign session.json on disk
    write(sessionFile, {
        current_phase: 'tangle',
        status: 'in_progress',
        host_session_id: 'foreign-session',
        completed_steps: 9,
        remaining_steps: 1,
        budget_ceiling: 1,
    });
    const expiredTime = new Date(NOW - 86401 * 1000);
    fs.utimesSync(sessionFile, expiredTime, expiredTime);

    // 1. Passing an already-validated session snapshot uses it directly without reading disk
    const snapshot = {
        current_phase: 'tangle',
        status: 'in_progress',
        host_session_id: 's1',
        completed_steps: 2,
        remaining_steps: 3,
        budget_ceiling: 5,
    };
    const fromSnapshot = computeCostProjection([dir], 2.4, null, {}, {
        workflowActive: true,
        session: snapshot,
    });
    assert.deepEqual(fromSnapshot, {
        completed_steps: 2,
        remaining_steps: 3,
        avg_cost_per_step: 1.2,
        projected_remaining: 3.6,
        projected_total: 6,
        budget_ceiling: 5,
        budget_warning: true,
        budget_overage: 1,
    });

    // 2. Works with passed snapshot even when no session.json exists on disk at all
    const emptyDir = tmp(t);
    const fromSnapshotNoDisk = computeCostProjection([emptyDir], 2.4, null, {}, {
        workflowActive: true,
        session: snapshot,
    });
    assert.deepEqual(fromSnapshotNoDisk, fromSnapshot);

    // 3. Explicit workflowActive: false still suppresses projection even if session snapshot is provided
    assert.equal(computeCostProjection([emptyDir], 2.4, null, {}, {
        workflowActive: false,
        session: snapshot,
    }), null);

    // 4. Without options.session, disk session.json MUST pass readWorkflow validation (rejects expired/foreign even if workflowActive: true)
    assert.equal(computeCostProjection([dir], 2.4, null, {}, {
        workflowActive: true,
        sessionId: 's1',
        now: NOW,
    }), null);

    // 5. Once session.json on disk is fresh and matches caller sessionId, omitting options.session validates once and succeeds
    write(sessionFile, snapshot);
    fs.utimesSync(sessionFile, new Date(NOW), new Date(NOW));
    const fromValidatedDisk = computeCostProjection([dir], 2.4, null, {}, {
        sessionId: 's1',
        now: NOW,
    });
    assert.deepEqual(fromValidatedDisk, fromSnapshot);
});

test('consensus_basis preserves sequential-chain vs parallel-independent in JSON, schema, and status band formatting', t => {
    const home = tmp(t);

    // 1. sequential-chain review artifact: preserved in consensus.basis and rendered distinctly from parallel consensus.
    const chainDir = tmp(t);
    write(path.join(chainDir, 'review-latest.json'), {
        session_id: 'sess-chain',
        run_id: 'review-chain-1',
        generated_at: '2026-12-13T11:50:00Z',
        source: 'review',
        consensus: {
            agreeing: 3,
            total: 3,
            agreement_ratio: 1,
            consensus_level: 'confirmed',
            consensus_score: 0.9,
            consensus_basis: 'sequential-chain',
        },
    });
    const chainState = collect(chainDir, home, { sessionId: 'sess-chain' });
    assertValid(chainState);
    assert.equal(chainState.consensus?.basis, 'sequential-chain');
    const chainSummary = formatSummary(chainState);
    assert.match(chainSummary, /\| chain confirmed \(100%\)$/);
    assert.doesNotMatch(chainSummary, /\| consensus confirmed/);

    // 2. parallel-independent review artifact: preserved in consensus.basis and keeps exact existing display.
    const parallelDir = tmp(t);
    write(path.join(parallelDir, 'review-latest.json'), {
        session_id: 'sess-par',
        run_id: 'review-par-1',
        generated_at: '2026-12-13T11:50:00Z',
        source: 'review',
        consensus: {
            agreeing: 3,
            total: 3,
            agreement_ratio: 1,
            consensus_level: 'confirmed',
            consensus_score: 0.9,
            consensus_basis: 'parallel-independent',
        },
    });
    const parallelState = collect(parallelDir, home, { sessionId: 'sess-par' });
    assertValid(parallelState);
    assert.equal(parallelState.consensus?.basis, 'parallel-independent');
    const parallelSummary = formatSummary(parallelState);
    assert.match(parallelSummary, /\| consensus confirmed \(100%\)$/);
    assert.notEqual(chainSummary, parallelSummary);

    // 3. Older artifact without consensus_basis omits basis and keeps exact existing display.
    const legacyDir = tmp(t);
    write(path.join(legacyDir, 'review-latest.json'), {
        session_id: 'sess-legacy',
        run_id: 'review-legacy-1',
        generated_at: '2026-12-13T11:50:00Z',
        source: 'review',
        consensus: {
            agreeing: 3,
            total: 3,
            agreement_ratio: 1,
            consensus_level: 'confirmed',
            consensus_score: 0.9,
        },
    });
    const legacyState = collect(legacyDir, home, { sessionId: 'sess-legacy' });
    assertValid(legacyState);
    assert.equal(Object.hasOwn(legacyState.consensus, 'basis'), false);
    assert.match(formatSummary(legacyState), /\| consensus confirmed \(100%\)$/);

    // 4. Schema rejects invalid consensus.basis values and unrecognized artifact basis values are omitted safely.
    assert.ok(
        validateBandState({ ...chainState, consensus: { ...chainState.consensus, basis: 'invalid-basis' } }, SCHEMA).length > 0,
    );
    const badBasisDir = tmp(t);
    write(path.join(badBasisDir, 'review-latest.json'), {
        generated_at: '2026-12-13T11:50:00Z',
        source: 'review',
        consensus: {
            agreeing: 2,
            total: 2,
            agreement_ratio: 1,
            consensus_level: 'confirmed',
            consensus_score: 0.85,
            consensus_basis: 'unknown-mode',
        },
    });
    const badBasisState = collect(badBasisDir, home);
    assertValid(badBasisState);
    assert.equal(Object.hasOwn(badBasisState.consensus, 'basis'), false);
    assert.match(formatSummary(badBasisState), /\| consensus confirmed \(100%\)$/);
});
