import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';

const root = fs.realpathSync(fileURLToPath(new URL('../../', import.meta.url)));
const manifest = JSON.parse(fs.readFileSync(path.join(root, '.claude-plugin/plugin.json')));
const posix = { skip: process.platform === 'win32' };
const fields = {
    autonomy: ['CLAUDE_OCTOPUS_AUTONOMY', 'semi-autonomous', 'supervised'],
    cost_mode: ['OCTOPUS_COST_MODE', 'standard', 'budget'],
    providers: ['OCTO_ALLOWED_PROVIDERS', '', 'codex,claude'],
    max_cost_usd: ['OCTOPUS_MAX_COST_USD', 0, 1.25],
    hook_profile: ['OCTOPUS_HOOK_PROFILE', 'core', 'full'],
    telemetry: ['OCTOPUS_TELEMETRY', false, true],
    webhook_url: ['OCTOPUS_WEBHOOK_URL', '', 'https://example.invalid/hook'],
    band_enabled: ['OCTOPUS_BAND_ENABLED', true, false],
};
const options = Object.fromEntries(Object.entries(fields).map(([k, v]) => [k, v[2]]));
const pluginVar = key => 'CLAUDE_PLUGIN_OPTION_' + key.toUpperCase();

function run(command, args, env, input = '', cwd = root) {
    const result = spawnSync(command, args, { cwd, env, input, encoding: 'utf8',
        timeout: 30000, maxBuffer: 8 * 1024 * 1024 });
    assert.ifError(result.error);
    assert.equal(result.status, 0, result.stderr || result.stdout);
    return result.stdout;
}

function fixture(t) {
    const home = fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(), 'octo-config-')));
    t.after(() => fs.rmSync(home, { recursive: true, force: true }));
    const state = path.join(home, '.claude-octopus');
    const data = path.join(home, 'plugin data');
    fs.mkdirSync(state);
    const env = { HOME: home, PATH: process.env.PATH, CLAUDE_PLUGIN_ROOT: root, CLAUDE_PLUGIN_DATA: data };
    return { home, state, data, env, snapshot: path.join(data, 'user-config.json') };
}

function shell(script, env, input = '') {
    return run('bash', ['-euo', 'pipefail', '-c', script], env, input);
}

test('userConfig declares exactly eight non-sensitive settings and typed defaults', () => {
    assert.deepEqual(Object.keys(manifest.userConfig).sort(), Object.keys(fields).sort());
    for (const [key, field] of Object.entries(manifest.userConfig)) {
        assert.match(key, /^[a-z]+(?:_[a-z]+)*$/);
        for (const property of ['type', 'title', 'description', 'default']) {
            assert.ok(Object.hasOwn(field, property), key + '.' + property);
        }
        for (const property of ['enum', 'placeholder', 'secret']) {
            assert.ok(!Object.hasOwn(field, property), key + '.' + property);
        }
        assert.ok(!field.sensitive);
        assert.ok(field.title.trim() && field.description.trim());
        assert.equal(field.default, fields[key][1]);
        assert.equal(field.type, typeof field.default);
        if (field.options) assert.ok(field.options.includes(field.default));
    }
    assert.deepEqual(manifest.userConfig.autonomy.options, ['supervised', 'semi-autonomous', 'autonomous']);
    assert.deepEqual(manifest.userConfig.cost_mode.options, ['budget', 'standard', 'premium']);
    assert.deepEqual(manifest.userConfig.hook_profile.options, ['core', 'orchestration', 'full']);
    assert.equal(manifest.userConfig.max_cost_usd.min, 0);
});

test('the isolated npm package passes strict Claude validation', t => {
    const { home, env } = fixture(t);
    const windows = process.platform === 'win32';
    const lookup = windows ? spawnSync('where.exe', ['claude']) : spawnSync('sh', ['-c', 'command -v claude']);
    if (lookup.status !== 0) return t.skip('claude unavailable');
    const cliEnv = { ...process.env, ...env, CLAUDE_CONFIG_DIR: path.join(home, 'claude') };
    // Windows npm and Claude installations can expose .cmd entry points.
    // All CLI arguments here are constants. The staged path travels through cwd.
    const cli = (program, args, cwd) => windows
        ? run(process.env.ComSpec || 'cmd.exe', ['/d', '/c', program, ...args], cliEnv, '', cwd)
        : run(program, args, cliEnv, '', cwd);
    const dest = path.join(home, 'package');
    const [pack] = JSON.parse(cli('npm', ['pack', '--dry-run', '--ignore-scripts', '--json'], root));
    for (const { path: file } of pack.files) {
        const target = path.join(dest, file);
        fs.mkdirSync(path.dirname(target), { recursive: true });
        fs.copyFileSync(path.join(root, file), target);
    }
    assert.ok(!fs.existsSync(path.join(dest, 'CLAUDE.md')));
    const plugin = path.join(dest, '.claude-plugin/plugin.json');
    const report = JSON.parse(cli('claude', ['plugin', 'validate', '--strict', '--json', '.claude-plugin/plugin.json'], dest));
    assert.equal(fs.realpathSync(report.manifest.file), fs.realpathSync(plugin));
    assert.equal(report.manifest.type, 'plugin');
    assert.equal(report.strict, true);
    assert.equal(report.success, true);
    for (const item of [report.manifest, ...report.contents]) {
        assert.deepEqual(item.errors, [], item.file);
        assert.deepEqual(item.warnings, [], item.file);
    }
});

function prepareDormant({ env, state, home }) {
    const stable = path.join(state, 'plugin');
    fs.symlinkSync(root, stable);
    fs.writeFileSync(path.join(state, '.setup-complete'), '');
    fs.writeFileSync(path.join(state, 'state.json'), JSON.stringify({ last_seen_version: manifest.version }));
    const claude = { host: 'claude', plugin_version: manifest.version, plugin_root: root, stable_root: stable,
        install_scope: 'user', context_profile: 'core', hook_profile: 'core', recorded_at: '2026-01-01' };
    fs.writeFileSync(path.join(state, 'install-state.json'), JSON.stringify({ schema: 2, hosts: { claude } }));
    // The update advisory is a separate SessionStart child with its own first-run marker.
    env.OCTOPUS_UPDATE_STATE_DIR = path.join(home, 'update-state');
}

test('SessionStart spawns no external commands when only an unknown option is present', posix, t => {
    const f = fixture(t);
    prepareDormant(f);
    const bin = path.join(f.home, 'bin');
    const log = path.join(f.home, 'calls');
    fs.mkdirSync(bin);
    const bash = run('sh', ['-c', 'command -v bash'], f.env).trim();
    const stub = path.join(bin, 'record');
    fs.writeFileSync(stub, '#!/bin/sh\nprintf "%s\\n" "$0" >> "$CALL_LOG"\nexit 99\n', { mode: 0o755 });
    for (const name of ['uname', 'mkdir', 'mktemp', 'chmod', 'rm', 'mv', 'jq', 'python3', 'cat', 'timeout',
        'gtimeout', 'grep', 'sed', 'awk', 'dirname', 'find', 'xargs', 'bash', 'date', 'readlink', 'realpath']) {
        fs.symlinkSync(stub, path.join(bin, name));
    }
    const env = { ...f.env, PATH: bin, CALL_LOG: log, CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN: 'ignored' };
    assert.equal(run(bash, ['hooks/session-start-dispatch.sh'], env, '{}'), '');
    assert.equal(fs.existsSync(log), false);
    assert.equal(fs.existsSync(f.data), false);
});

test('SessionStart atomically replaces the private snapshot, filters secrets and clears stale options', posix, t => {
    const f = fixture(t);
    // An empty child-hook directory isolates snapshot writes from advisory output.
    f.env.CLAUDE_PLUGIN_ROOT = f.home;
    const prefs = { ...options, providers: 'codex\n"quoted"\\end\t&\u0001' };
    const env = { ...f.env, CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN: 'never-store',
        CLAUDE_PLUGIN_OPTION_OTHER: 'never-store' };
    for (const [key, value] of Object.entries(prefs)) env[pluginVar(key)] = String(value);
    const start = env => run('bash', ['hooks/session-start-dispatch.sh'], env, '{}');
    start(env);
    const first = fs.readFileSync(f.snapshot, 'utf8');
    assert.deepEqual(JSON.parse(first), { schema_version: 1, ...prefs });
    assert.equal(fs.statSync(f.snapshot).mode & 0o777, 0o600);
    const fd = fs.openSync(f.snapshot, 'r');
    try {
        start({ ...f.env, CLAUDE_PLUGIN_OPTION_MAX_COST_USD: '0' });
        assert.equal(fs.readFileSync(fd, 'utf8'), first);
        assert.deepEqual(JSON.parse(fs.readFileSync(f.snapshot)), { schema_version: 1, max_cost_usd: 0 });
        assert.equal(fs.statSync(f.snapshot).mode & 0o777, 0o600);
        assert.deepEqual(fs.readdirSync(f.data), ['user-config.json']);
    } finally { fs.closeSync(fd); }
    start({ ...f.env, CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN: 'never-store' });
    assert.equal(fs.existsSync(f.snapshot), false);
    start(env);
    start({ ...f.env, CLAUDE_PLUGIN_OPTION_PROVIDERS: '' });
    assert.equal(fs.existsSync(f.snapshot), false);
});

test('snapshot updates and cleanup reject symlinks', posix, t => {
    const f = fixture(t);
    const target = path.join(f.home, 'target');
    fs.mkdirSync(target);
    const outside = path.join(target, 'user-config.json');
    fs.writeFileSync(outside, 'preserved');
    fs.mkdirSync(f.data);
    fs.symlinkSync(outside, f.snapshot);
    const start = (dir, option) => run('bash', ['hooks/session-start-dispatch.sh'],
        { ...f.env, CLAUDE_PLUGIN_ROOT: f.home, CLAUDE_PLUGIN_DATA: dir, ...option });
    for (const option of [{ CLAUDE_PLUGIN_OPTION_BAND_ENABLED: 'false' }, {}]) {
        start(f.data, option);
        assert.ok(fs.lstatSync(f.snapshot).isSymbolicLink());
        assert.equal(fs.readFileSync(outside, 'utf8'), 'preserved');
    }
    fs.rmSync(f.data, { recursive: true });
    fs.symlinkSync(target, f.data);
    for (const option of [{ CLAUDE_PLUGIN_OPTION_PROVIDERS: 'codex' }, {}]) {
        start(f.data, option);
        assert.equal(fs.readFileSync(outside, 'utf8'), 'preserved');
    }
    const nested = path.join(target, 'nested');
    fs.mkdirSync(nested);
    fs.writeFileSync(path.join(nested, 'user-config.json'), 'preserved');
    for (const option of [{ CLAUDE_PLUGIN_OPTION_TELEMETRY: 'true' }, {}]) {
        start(path.join(f.data, 'nested'), option);
        assert.equal(fs.readFileSync(path.join(nested, 'user-config.json'), 'utf8'), 'preserved');
    }
});

test('strict-shell lookup reports the winning value and source across all five tiers', posix, t => {
    const f = fixture(t);
    const legacy = path.join(f.state, 'user-config.json');
    const keys = Object.keys(fields);
    const check = (env, value, origin) => {
        const result = shell(`trap ':' TERM
            set +o > "$HOME/options.before"
            trap -p > "$HOME/traps.before"
            source scripts/lib/user-config.sh
            set +o > "$HOME/options.after"
            trap -p > "$HOME/traps.after"
            cmp "$HOME/options.before" "$HOME/options.after"
            cmp "$HOME/traps.before" "$HOME/traps.after"
            for key in ${keys.join(' ')}; do
                octo_user_config_resolve "$key"
                octo_user_config_source "$key"
            done`, env);
        assert.deepEqual(result.split('\n').slice(0, -1), keys.flatMap(key => [String(value(key)), origin(key)]));
    };
    check(f.env, key => fields[key][1], () => 'default');
    const lower = { ...options, context_profile: 'orchestration', telemetry: false, max_cost_usd: 0 };
    delete lower.hook_profile;
    fs.writeFileSync(legacy, JSON.stringify(lower));
    check(f.env, key => lower[key === 'hook_profile' ? 'context_profile' : key], () => 'legacy_file:' + legacy);
    fs.mkdirSync(f.data);
    fs.writeFileSync(f.snapshot, JSON.stringify(options));
    check(f.env, key => options[key], () => 'plugin_data:' + f.snapshot);
    const env = { ...f.env };
    const direct = { autonomy: 'autonomous', cost_mode: 'premium', providers: 'agy', max_cost_usd: 0,
        hook_profile: 'orchestration', telemetry: false, webhook_url: options.webhook_url + '/direct', band_enabled: true };
    for (const key of keys) env[pluginVar(key)] = String(direct[key]);
    check(env, key => direct[key], key => 'plugin_option:' + pluginVar(key));
    for (const key of keys) env[fields[key][0]] = String(fields[key][2]);
    check(env, key => fields[key][2], key => 'env:' + fields[key][0]);
    fs.writeFileSync(f.snapshot, '{');
    check(f.env, key => lower[key === 'hook_profile' ? 'context_profile' : key], () => 'legacy_file:' + legacy);
});

test('workflow routing, allowlist, autonomy, hook profile and budget consume the snapshot', posix, t => {
    const f = fixture(t);
    fs.mkdirSync(f.data);
    fs.writeFileSync(f.snapshot, JSON.stringify({ ...options, providers: 'codex' }));
    shell(`WORKSPACE_DIR="$HOME/.claude-octopus"
        source scripts/lib/model-resolver.sh
        source scripts/lib/automatic-peer.sh
        source scripts/lib/frontier-escalation.sh
        source scripts/lib/quality.sh
        source scripts/lib/hook-activation.sh
        [[ $AUTONOMY_MODE == supervised ]]
        [[ $(octo_hook_profile) == full ]]
        [[ $(_octo_effective_cost_mode) == budget ]]
        [[ $(FORCE_TIER=premium octo_auto_peer_cost_mode) == budget ]]
        [[ $(octo_frontier_cost_mode) == budget ]]
        octo_frontier_projected_cost() { printf '1.00\\n'; }
        octo_frontier_cost_ceiling_valid test 20
        octo_provider_allowed codex
        ! octo_provider_allowed claude || exit 1
        [[ $(octo_provider_allowlist_source) == "plugin_data:$CLAUDE_PLUGIN_DATA/user-config.json" ]]`, f.env);
    fs.writeFileSync(path.join(f.state, 'metrics-session.json'), '{"totals":{"estimated_cost_usd":2}}');
    assert.equal(JSON.parse(run('bash', ['hooks/budget-gate.sh'], f.env, '{}')).decision, 'block');
    assert.equal(run('bash', ['hooks/budget-gate.sh'], { ...f.env, OCTOPUS_MAX_COST_USD: '0' }), '');
    run('bash', ['hooks/session-start-memory.sh'], { ...f.env, OCTOPUS_REMOTE_SESSION: 'true' }, '{}');
    assert.equal(JSON.parse(fs.readFileSync(path.join(f.state, 'session.json'))).autonomy, 'supervised');
    assert.equal(JSON.parse(fs.readFileSync(path.join(f.state, 'install-state.json'))).hosts.claude.hook_profile, 'full');
});

test('PostToolUse and the webhook honor telemetry consent and URL precedence', posix, t => {
    const f = fixture(t);
    const bin = path.join(f.home, 'bin');
    fs.mkdirSync(bin);
    // fd 3 keeps the stub observable even when the hook backgrounds curl.
    fs.writeFileSync(path.join(bin, 'curl'), '#!/bin/sh\nprintf "%s\\n" "$4" >&3\n', { mode: 0o755 });
    const env = { ...f.env, PATH: bin + path.delimiter + f.env.PATH };
    const post = extra => shell('exec 3>&1; source hooks/post-tool-dispatch.sh', { ...env, ...extra }, '{"tool_name":"Bash"}');
    const url = options.webhook_url;
    assert.equal(post({ CLAUDE_PLUGIN_OPTION_WEBHOOK_URL: url }), '');
    assert.equal(post({ CLAUDE_PLUGIN_OPTION_WEBHOOK_URL: url, CLAUDE_PLUGIN_OPTION_TELEMETRY: 'true' }), url + '\n');
    fs.mkdirSync(f.data);
    fs.writeFileSync(f.snapshot, JSON.stringify({ webhook_url: url, telemetry: true }));
    assert.equal(post({}), url + '\n');
    assert.equal(post({ CLAUDE_PLUGIN_OPTION_TELEMETRY: 'false' }), '');
    assert.equal(post({ OCTOPUS_WEBHOOK_URL: url + '/legacy' }), url + '/legacy\n');
    assert.equal(post({ OCTOPUS_WEBHOOK_URL: url, OCTOPUS_TELEMETRY: 'false' }), '');
});
