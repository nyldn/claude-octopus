import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
    MAX_READ_BYTES,
    budgetStatus,
    collectBandState,
    main,
    parseArgs,
    readCachedFile,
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
