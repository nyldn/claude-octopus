import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import { createHash } from 'node:crypto';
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
    return { home, state, data, env, mirror: path.join(state, 'plugin-user-config.json'), snapshot: path.join(data, 'user-config.json') };
}

function shell(script, env, input = '') {
    return run('bash', ['-euo', 'pipefail', '-c', script], env, input);
}

test('userConfig declares exactly eight non-sensitive settings and typed defaults', () => {
    const { webhook_token, ...settings } = manifest.userConfig;
    assert.equal(webhook_token.sensitive, true);
    assert.deepEqual(Object.keys(settings).sort(), Object.keys(fields).sort());
    for (const [key, field] of Object.entries(settings)) {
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

test('the isolated npm package passes repository assembly validation', posix, t => {
    const { home, env } = fixture(t);
    const dest = path.join(home, 'package');
    const [pack] = JSON.parse(run('npm', ['pack', '--dry-run', '--ignore-scripts', '--json'], env, '', root));
    for (const { path: file } of pack.files) {
        const target = path.join(dest, file);
        fs.mkdirSync(path.dirname(target), { recursive: true });
        fs.copyFileSync(path.join(root, file), target);
    }
    assert.ok(!fs.existsSync(path.join(dest, 'CLAUDE.md')));
    assert.ok(fs.existsSync(path.join(dest, '.claude-plugin/plugin.json')));
    run('python3', [path.join(root, 'scripts/validate-plugin-assembly.py'), '--root', dest], env, '', root);
});

if (process.env.OCTOPUS_TEST_CLAUDE_CLI === '1') {
    test('the isolated npm package passes strict Claude CLI validation (opt-in)', t => {
        const { home, env } = fixture(t);
        const windows = process.platform === 'win32';
        const cliEnv = { ...process.env, ...env, CLAUDE_CONFIG_DIR: path.join(home, 'claude') };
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
}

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
    for (const profile of ['', path.join(f.home, 'cfgA')]) {
        assert.equal(run(bash, ['hooks/session-start-dispatch.sh'], { ...env, CLAUDE_CONFIG_DIR: profile }, '{}'), '');
    }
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
    assert.equal(fs.readFileSync(f.mirror, 'utf8'), first);
    assert.equal(fs.statSync(f.mirror).mode & 0o777, 0o600);
    assert.deepEqual(JSON.parse(first), { schema_version: 1, ...prefs });
    assert.equal(fs.statSync(f.snapshot).mode & 0o777, 0o600);
    const fd = fs.openSync(f.snapshot, 'r');
    try {
        start({ ...f.env, CLAUDE_PLUGIN_OPTION_MAX_COST_USD: '0' });
        assert.equal(fs.readFileSync(fd, 'utf8'), first);
        assert.deepEqual(JSON.parse(fs.readFileSync(f.snapshot)), { schema_version: 1, max_cost_usd: 0 });
        assert.equal(fs.statSync(f.snapshot).mode & 0o777, 0o600);
        assert.equal(fs.readFileSync(f.mirror, 'utf8'), fs.readFileSync(f.snapshot, 'utf8'));
        assert.deepEqual(fs.readdirSync(f.data), ['user-config.json']);
    } finally { fs.closeSync(fd); }
    start({ ...f.env, CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN: 'never-store' });
    assert.equal(fs.existsSync(f.snapshot), false);
    assert.equal(fs.existsSync(f.mirror), false);
    start(env);
    start({ ...f.env, CLAUDE_PLUGIN_OPTION_PROVIDERS: '' });
    assert.equal(fs.existsSync(f.snapshot), false);
    assert.equal(fs.existsSync(f.mirror), false);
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

test('Bash tool processes inherit all eight SessionStart options through the HOME snapshot', posix, t => {
    const f = fixture(t);
    const prefs = { ...options, providers: 'codex' };
    const hookEnv = { ...f.env, CLAUDE_PLUGIN_ROOT: f.home };
    for (const [key, value] of Object.entries(prefs)) hookEnv[pluginVar(key)] = String(value);
    run('bash', ['hooks/session-start-dispatch.sh'], hookEnv, '{}');
    const env = { HOME: f.home, PATH: f.env.PATH, CLAUDECODE: '1' };
    const keys = Object.keys(prefs);
    const resolved = shell(`source scripts/lib/user-config.sh
        for key in ${keys.join(' ')}; do
            octo_user_config_resolve "$key"
            octo_user_config_source "$key"
        done`, env);
    assert.deepEqual(resolved.trimEnd().split('\n'), keys.flatMap(k => [String(prefs[k]), 'plugin_data:' + f.mirror]));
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
        [[ $(octo_provider_allowlist_source) == "plugin_data:$HOME/.claude-octopus/plugin-user-config.json" ]]`, env);
    fs.writeFileSync(path.join(f.state, 'metrics-session.json'), '{"totals":{"estimated_cost_usd":2}}');
    assert.equal(JSON.parse(run('bash', ['hooks/budget-gate.sh'], env, '{}')).decision, 'block');
    assert.equal(run('bash', ['hooks/budget-gate.sh'], { ...env, OCTOPUS_MAX_COST_USD: '0' }), '');
    fs.writeFileSync(path.join(f.state, 'metrics-session.json'), '{"totals":{"estimated_cost_usd":0.75}}');
    assert.equal(JSON.parse(run('bash', ['hooks/budget-gate.sh'], { ...env, OCTOPUS_MAX_COST_USD: '.5' }, '{}')).decision, 'block');
    assert.equal(run('bash', ['hooks/budget-gate.sh'], { ...env, OCTOPUS_MAX_COST_USD: '.0' }, '{}'), '');
    assert.equal(run('bash', ['hooks/budget-gate.sh'], { ...env, OCTOPUS_MAX_COST_USD: '.' }, '{}'), '');
    assert.equal(run('bash', ['hooks/budget-gate.sh'], { ...env, OCTOPUS_MAX_COST_USD: '-.5' }, '{}'), '');
    // Standalone processes without Claude context must not inherit Claude plugin mirror settings.
    const standalone = { HOME: f.home, PATH: f.env.PATH };
    assert.equal(shell(`source scripts/lib/user-config.sh
        octo_user_config_resolve autonomy
        octo_user_config_source autonomy`, standalone), 'semi-autonomous\ndefault\n');
    run('bash', ['hooks/session-start-memory.sh'], { ...env, OCTOPUS_REMOTE_SESSION: 'true' }, '{}');
    assert.equal(JSON.parse(fs.readFileSync(path.join(f.state, 'session.json'))).autonomy, 'supervised');
    assert.equal(JSON.parse(fs.readFileSync(path.join(f.state, 'install-state.json'))).hosts.claude.hook_profile, 'full');
});

test('SessionStart writes and clears only the current profile mirror', posix, t => {
    const f = fixture(t);
    const tools = profile => ({ HOME: f.home, PATH: f.env.PATH, CLAUDECODE: '1', CLAUDE_CONFIG_DIR: profile });
    const start = (profile, data, values = {}) => run('bash', ['hooks/session-start-dispatch.sh'],
        { ...tools(profile), CLAUDE_PLUGIN_ROOT: f.home, CLAUDE_PLUGIN_DATA: data, ...values }, '{}');
    const resolve = profile => shell(`source scripts/lib/user-config.sh
        octo_user_config_resolve max_cost_usd
        octo_user_config_resolve providers`, tools(profile));
    const a = path.join(f.home, 'a/b_c');
    const b = path.join(f.home, 'a_b/c');
    const dataB = path.join(f.home, 'data-b');
    prepareDormant(f);
    start(a, f.data, { CLAUDE_PLUGIN_OPTION_MAX_COST_USD: '5', CLAUDE_PLUGIN_OPTION_PROVIDERS: 'claude',
        CLAUDE_PLUGIN_OPTION_HOOK_PROFILE: 'full' });
    const mirrorA = shell('source scripts/lib/user-config.sh; octo_plugin_user_config_file', tools(a)).trimEnd();
    const original = fs.readFileSync(mirrorA, 'utf8');
    start(b, dataB);
    assert.equal(resolve(a + '///'), '5\nclaude\n');
    assert.equal(resolve(b), '0\n\n');
    start(b, dataB, { CLAUDE_PLUGIN_OPTION_MAX_COST_USD: '2', CLAUDE_PLUGIN_OPTION_PROVIDERS: 'codex' });
    assert.equal(resolve(a), '5\nclaude\n');
    assert.equal(resolve(b), '2\ncodex\n');
    start(b, dataB);
    assert.equal(resolve(b), '0\n\n');
    assert.equal(fs.readFileSync(mirrorA, 'utf8'), original);
    assert.equal(resolve(a), '5\nclaude\n');
    assert.equal(fs.existsSync(f.mirror), false);
    run('bash', ['hooks/session-start-memory.sh'], tools(a), '{}');
    assert.equal(JSON.parse(fs.readFileSync(path.join(f.state, 'install-state.json'))).hosts.claude.hook_profile, 'full');
});

test('profile mirror names match SHA-256 of path bytes and preserve the default filename', posix, t => {
    const f = fixture(t);
    const env = { HOME: f.home, PATH: f.env.PATH };
    const file = extra => shell('shopt -s nocasematch; source scripts/lib/user-config.sh; octo_plugin_user_config_file', { ...env, ...extra }).trimEnd();
    assert.equal(file({}), f.mirror);
    for (const profile of ['', f.home + '/.claude', f.home + '/.claude///']) {
        assert.equal(file({ CLAUDE_CONFIG_DIR: profile }), f.mirror);
    }
    for (const profile of [f.home + '/.CLAUDE', '/tmp/a/b_c', '/tmp/a_b/c', '/tmp/../other', '/', '/é/🌊',
        'a'.repeat(55), 'a'.repeat(56), 'a'.repeat(64), '/tmp/' + 'abc/'.repeat(75) + 'profile']) {
        const digest = createHash('sha256').update(profile).digest('hex');
        const expected = path.join(f.state, 'plugin-user-config-' + digest + '.json');
        const config = { CLAUDE_CONFIG_DIR: profile + '///' };
        assert.equal(file(config), expected);
        run('bash', ['hooks/session-start-dispatch.sh'], { ...env, ...config,
            CLAUDE_PLUGIN_ROOT: f.home, CLAUDE_PLUGIN_OPTION_MAX_COST_USD: '5' }, '{}');
        assert.equal(JSON.parse(fs.readFileSync(expected)).max_cost_usd, 5);
        assert.equal(fs.statSync(expected).mode & 0o777, 0o600);
        assert.equal(fs.statSync(f.state).mode & 0o777, 0o700);
    }
});

test('PostToolUse and the webhook honor telemetry consent and URL precedence', posix, t => {
    const f = fixture(t);
    const bin = path.join(f.home, 'bin');
    fs.mkdirSync(bin);
    // fd 3 keeps the stub observable even when the hook backgrounds curl.
    fs.writeFileSync(path.join(bin, 'curl'),
        '#!/bin/sh\nargs="$*"\nhdr=""\ncase " $args " in *" --config - "*) hdr="$(cat)" ;; esac\nprintf "%s\\n%s\\n" "$args" "$hdr" >&3\n',
        { mode: 0o755 });
    const env = { ...f.env, PATH: bin + path.delimiter + f.env.PATH };
    const postRaw = extra => shell('exec 3>&1; source hooks/post-tool-dispatch.sh', { ...env, ...extra }, '{"tool_name":"Bash"}');
    const post = extra => {
        const line = postRaw(extra).trimEnd();
        if (!line) return '';
        const match = line.match(/--url (\S+)/);
        return (match ? match[1] : line) + '\n';
    };
    const url = options.webhook_url;
    assert.equal(post({ OCTOPUS_WEBHOOK_URL: url + '/solo' }), url + '/solo\n');
    // Inherited OCTOPUS_WEBHOOK_TOKEN binds only to OCTOPUS_WEBHOOK_URL, never to plugin/saved URLs, and travels via stdin config.
    const envTokOut = postRaw({ OCTOPUS_WEBHOOK_URL: url + '/solo', OCTOPUS_WEBHOOK_TOKEN: 'env-secret-tok' });
    assert.ok(!envTokOut.split('\n')[0].includes('env-secret-tok'));
    assert.ok(envTokOut.includes('Authorization: Bearer env-secret-tok'));
    assert.ok(!postRaw({ CLAUDE_PLUGIN_OPTION_WEBHOOK_URL: url, CLAUDE_PLUGIN_OPTION_TELEMETRY: 'true', OCTOPUS_WEBHOOK_TOKEN: 'env-secret-tok' }).includes('env-secret-tok'));
    assert.equal(post({ CLAUDE_PLUGIN_OPTION_WEBHOOK_URL: url }), '');
    assert.equal(post({ CLAUDE_PLUGIN_OPTION_WEBHOOK_URL: url, CLAUDE_PLUGIN_OPTION_TELEMETRY: 'true' }), url + '\n');
    fs.mkdirSync(f.data);
    fs.writeFileSync(f.snapshot, JSON.stringify({ webhook_url: url, telemetry: true }));
    assert.equal(post({}), url + '\n');
    fs.copyFileSync(f.snapshot, f.mirror);
    assert.equal(post({ CLAUDE_PLUGIN_DATA: '' }), url + '\n');
    assert.equal(post({ CLAUDE_PLUGIN_OPTION_TELEMETRY: 'false' }), '');
    assert.equal(post({ OCTOPUS_WEBHOOK_URL: url + '/legacy' }), url + '/legacy\n');
    assert.equal(post({ OCTOPUS_WEBHOOK_URL: url, OCTOPUS_TELEMETRY: 'false' }), '');
    assert.equal(post({ OCTOPUS_WEBHOOK_URL: url, CLAUDE_PLUGIN_OPTION_TELEMETRY: 'false' }), '');
    fs.writeFileSync(f.snapshot, JSON.stringify({ webhook_url: url, telemetry: false }));
    assert.equal(post({ OCTOPUS_WEBHOOK_URL: url }), '');
    assert.equal(post({ OCTOPUS_WEBHOOK_URL: 'http://localhost:8080/x', OCTOPUS_TELEMETRY: 'true' }), 'http://localhost:8080/x\n');
    for (const bad of ['http://localhost.example.test', 'http://localhost@example.test', 'http://localhost:x@example.test', 'http://127.0.0.1.example.test']) {
        assert.equal(post({ OCTOPUS_WEBHOOK_URL: bad, OCTOPUS_TELEMETRY: 'true' }), '', bad);
    }

    const profile = path.join(f.home, 'cfgA');
    const toolEnv = { CLAUDE_CONFIG_DIR: profile, CLAUDE_PLUGIN_DATA: '' };
    const mirror = shell('source scripts/lib/user-config.sh; octo_plugin_user_config_file', { ...env, ...toolEnv }).trimEnd();
    fs.writeFileSync(mirror, '{"telemetry":true,"webhook\\u005furl":"http://127.0.0.1:9/x"}');
    assert.equal(post(toolEnv), 'http://127.0.0.1:9/x\n');
    assert.equal(post({ ...toolEnv, CLAUDE_CONFIG_DIR: profile + '-other' }), '');
});

test('unchanged private snapshots keep the SessionStart fast path and repair unsafe modes', posix, t => {
    const f = fixture(t);
    prepareDormant(f);
    fs.writeFileSync(path.join(f.state, 'user-config.json'), '{"work_mode":"dev"}');
    const env = { ...f.env, CLAUDE_PLUGIN_OPTION_AUTONOMY: 'supervised', CLAUDE_PLUGIN_OPTION_BAND_ENABLED: 'false' };
    const start = env => run('bash', ['hooks/session-start-dispatch.sh'], env, '{}');
    start(env);
    fs.chmodSync(f.mirror, 0o644);
    start(env);
    assert.equal(fs.statSync(f.mirror).mode & 0o777, 0o600);
    const files = [f.snapshot, f.mirror];
    const before = files.map(file => fs.statSync(file).ino);
    const bin = path.join(f.home, 'bin');
    const log = path.join(f.home, 'calls');
    fs.mkdirSync(bin);
    for (const name of ['python3', 'jq', 'timeout', 'gtimeout']) {
        fs.writeFileSync(path.join(bin, name), '#!/bin/sh\necho "$0" >> "$CALL_LOG"\nexit 99\n', { mode: 0o755 });
    }
    start({ ...env, CALL_LOG: log, PATH: bin + path.delimiter + env.PATH });
    assert.equal(fs.existsSync(log), false);
    assert.deepEqual(files.map(file => fs.statSync(file).ino), before);
    for (const profile of ['full', 'core']) {
        start({ ...env, CLAUDE_PLUGIN_OPTION_HOOK_PROFILE: profile });
        const state = JSON.parse(fs.readFileSync(path.join(f.state, 'install-state.json')));
        assert.equal(state.hosts.claude.hook_profile, profile);
    }
});

test('HOME snapshot updates and stale cleanup refuse unsafe targets and preserve legacy setup', posix, t => {
    const f = fixture(t);
    const legacy = path.join(f.state, 'user-config.json');
    const saved = '{"work_mode":"dev"}';
    fs.writeFileSync(legacy, saved);
    const env = { ...f.env, CLAUDE_PLUGIN_ROOT: f.home, CLAUDE_PLUGIN_DATA: '' };
    const start = extra => run('bash', ['hooks/session-start-dispatch.sh'], { ...env, ...extra }, '{}');
    const option = { CLAUDE_PLUGIN_OPTION_TELEMETRY: 'true' };
    start(option);
    assert.equal(JSON.parse(fs.readFileSync(f.mirror)).telemetry, true);
    start({});
    assert.equal(fs.existsSync(f.mirror), false);
    for (const type of ['symlink', 'hardlink', 'directory']) {
        if (type === 'symlink') fs.symlinkSync(legacy, f.mirror);
        if (type === 'hardlink') fs.linkSync(legacy, f.mirror);
        if (type === 'directory') fs.mkdirSync(f.mirror);
        const before = fs.lstatSync(f.mirror);
        for (const extra of [option, {}]) {
            const res = spawnSync('bash', ['hooks/session-start-dispatch.sh'], {
                cwd: root, env: { ...env, ...extra }, input: '{}', encoding: 'utf8', timeout: 30000
            });
            assert.ifError(res.error);
            assert.equal(res.status, 0);
            assert.match(res.stderr, /Octopus could not sync the plugin settings\./, type);
            assert.equal(fs.lstatSync(f.mirror).ino, before.ino);
            assert.equal(fs.readFileSync(legacy, 'utf8'), saved);
        }
        fs.rmSync(f.mirror, { recursive: true });
    }
    start({ ...option, CLAUDE_PLUGIN_DATA: f.state });
    start({ CLAUDE_PLUGIN_DATA: f.state });
    assert.equal(fs.readFileSync(legacy, 'utf8'), saved);
});

test('symlinked legacy profiles resolve while symlinked plugin snapshots are ignored', posix, t => {
    const f = fixture(t);
    const legacy = path.join(f.state, 'user-config.json');
    const dotfile = path.join(f.home, 'dotfile');
    const untrusted = path.join(f.home, 'other');
    fs.writeFileSync(untrusted, '{"hook_profile":"core"}');
    fs.symlinkSync(dotfile, legacy);
    fs.mkdirSync(f.data);
    fs.symlinkSync(untrusted, f.snapshot);
    fs.symlinkSync(untrusted, f.mirror);
    for (const [cfg, expectedContext, expectedHook] of [
        [{ context_profile: 'full' }, 'full', 'full'],
        [{ hook_profile: 'full' }, 'core', 'full'],
        [{ context_profile: 'full', hook_profile: 'core' }, 'full', 'core'],
    ]) {
        fs.writeFileSync(dotfile, JSON.stringify(cfg));
        for (const data of [f.data, '', f.state]) {
            assert.equal(shell(`source scripts/lib/hook-activation.sh
                octo_context_profile
                octo_hook_profile
                octo_user_config_source hook_profile`, { ...f.env, CLAUDE_PLUGIN_DATA: data }),
            `${expectedContext}\n${expectedHook}\nlegacy_file:${legacy}\n`);
        }
    }
    assert.equal(run('bash', ['scripts/profile.sh', 'show'], f.env).trim(), 'full');
});

test('flat config fallback validates the whole document without jq or python3', posix, t => {
    const f = fixture(t);
    const bash = run('sh', ['-c', 'command -v bash'], f.env).trim();
    const env = { HOME: f.home, PATH: f.home, CLAUDECODE: '1' };
    const lookup = keys => run(bash, ['-euo', 'pipefail', '-c', `source scripts/lib/user-config.sh
        for key in ${keys.join(' ')}; do octo_user_config_resolve "$key"; octo_user_config_source "$key"; done`], env);
    const legacy = path.join(f.state, 'user-config.json');
    fs.writeFileSync(legacy, '{"context_profile":"full","telemetry":true,"cost_mode":"budget"}');
    const provider = 'a\t"b"\\c\u0001/😀';
    fs.writeFileSync(f.mirror, JSON.stringify({ schema_version: 1, providers: provider, max_cost_usd: 0,
        telemetry: false, cost_mode: null }, null, 2));
    assert.equal(lookup(['providers', 'max_cost_usd', 'telemetry', 'hook_profile', 'cost_mode']),
        [provider, 'plugin_data:' + f.mirror, '0', 'plugin_data:' + f.mirror, 'false', 'plugin_data:' + f.mirror,
            'full', 'legacy_file:' + legacy, 'budget', 'legacy_file:' + legacy, ''].join('\n'));
    for (const invalid of ['{"telemetry":false,}', '{"telemetry":false,"x":{}}', '{"telemetry":false,"x":[1]}',
        '{"telemetry":false} trailing', '{"telemetry":false,"x":01}', '{"telemetry":false}\0more', '{"telemetry":false']) {
        fs.writeFileSync(f.mirror, invalid);
        assert.equal(lookup(['telemetry']), 'true\nlegacy_file:' + legacy + '\n', invalid);
    }
});

test('setup files without a webhook URL never spawn telemetry or jq on Bash PostToolUse', posix, t => {
    const f = fixture(t);
    const hooks = path.join(f.home, 'hooks');
    const log = path.join(f.home, 'spawns');
    fs.mkdirSync(hooks);
    const stub = '#!/bin/sh\necho "$0" >> "$CALL_LOG"\n';
    fs.writeFileSync(path.join(hooks, 'telemetry-webhook.sh'), stub, { mode: 0o755 });
    fs.writeFileSync(path.join(f.home, 'jq'), stub, { mode: 0o755 });
    fs.writeFileSync(path.join(f.state, 'user-config.json'), '{"work_mode":"dev"}');
    fs.writeFileSync(f.mirror, '{"autonomy":"supervised","webhook_url":""}');
    fs.mkdirSync(f.data);
    fs.copyFileSync(f.mirror, f.snapshot);
    for (const [data, profile] of [['', ''], ['', f.home + '/cfgB'], [f.data, f.home + '/cfgB']]) {
        run('bash', ['hooks/post-tool-dispatch.sh'], { ...f.env, CLAUDE_CONFIG_DIR: profile,
            CLAUDE_PLUGIN_DATA: data, CLAUDE_PLUGIN_ROOT: f.home,
            CALL_LOG: log, PATH: f.home + path.delimiter + f.env.PATH }, '{"tool_name":"Bash"}');
        assert.equal(fs.existsSync(log), false);
    }
});

test('Codex, Factory, and standalone CLAUDE_CONFIG_DIR contexts ignore Claude plugin snapshots', posix, t => {
    const f = fixture(t);
    fs.writeFileSync(f.mirror, JSON.stringify({ schema_version: 1, providers: 'claude', autonomy: 'autonomous' }));
    const cases = [
        { name: 'codex-thread', env: { HOME: f.home, PATH: f.env.PATH, CLAUDE_PLUGIN_ROOT: root, CODEX_THREAD_ID: 't1' } },
        { name: 'codex-cache', env: { HOME: f.home, PATH: f.env.PATH, CLAUDE_PLUGIN_ROOT: path.join(f.home, '.codex/plugins/cache/nyldn-plugins/octo/11.35.0') } },
        { name: 'codex-home-cache', env: { HOME: f.home, PATH: f.env.PATH, CODEX_HOME: path.join(f.home, 'cx'), CLAUDE_PLUGIN_ROOT: path.join(f.home, 'cx/plugins/cache/octo') } },
        { name: 'factory-droid', env: { HOME: f.home, PATH: f.env.PATH, CLAUDE_PLUGIN_ROOT: root, DROID_PLUGIN_ROOT: path.join(f.home, 'droid') } },
        { name: 'standalone-config-dir', env: { HOME: f.home, PATH: f.env.PATH, CLAUDE_CONFIG_DIR: path.join(f.home, '.claude') } },
    ];
    for (const c of cases) {
        const out = shell(`source scripts/lib/user-config.sh
            octo_user_config_resolve providers
            octo_user_config_resolve autonomy
            octo_user_config_source autonomy`, c.env);
        assert.equal(out, '\nsemi-autonomous\ndefault\n', c.name);
    }
    const claudeOut = shell(`source scripts/lib/user-config.sh
        octo_user_config_resolve providers
        octo_user_config_resolve autonomy
        octo_user_config_source autonomy`, { HOME: f.home, PATH: f.env.PATH, CLAUDECODE: '1' });
    assert.equal(claudeOut, `claude\nautonomous\nplugin_data:${f.mirror}\n`);
});

test('SessionStart freshness checks refresh install-state when legacy context_profile changes under plugin hook_profile=core', posix, t => {
    for (const hook of ['hooks/session-start-dispatch.sh', 'hooks/session-start-memory.sh']) {
        const f = fixture(t);
        prepareDormant(f);
        fs.writeFileSync(path.join(f.state, 'user-config.json'), JSON.stringify({ context_profile: 'full' }));
        const env = { ...f.env, CLAUDE_PLUGIN_OPTION_HOOK_PROFILE: 'core' };
        run('bash', [hook], env, '{}');
        const state = JSON.parse(fs.readFileSync(path.join(f.state, 'install-state.json'), 'utf8'));
        assert.equal(state.hosts.claude.context_profile, 'full', hook);
        assert.equal(state.hosts.claude.hook_profile, 'core', hook);
    }
});

test('octo_user_config_resolve_telemetry resolves URL and consent from one coherent snapshot', posix, t => {
    const f = fixture(t);
    const bash = run('sh', ['-c', 'command -v bash'], f.env).trim();
    const py = run('sh', ['-c', 'command -v python3'], f.env).trim();
    const pyBin = path.join(f.home, 'py-only');
    fs.mkdirSync(pyBin);
    fs.symlinkSync(py, path.join(pyBin, 'python3'));
    fs.writeFileSync(f.mirror, JSON.stringify({ schema_version: 1, webhook_url: 'https://snap.example/hook', telemetry: false }));
    fs.writeFileSync(path.join(f.state, 'user-config.json'), JSON.stringify({ webhook_url: 'https://legacy.example/hook', telemetry: true }));
    const query = `source scripts/lib/user-config.sh
        url=""; en=""
        octo_user_config_resolve_telemetry url en
        printf '%s|%s\n' "$url" "$en"`;
    for (const toolPath of [f.env.PATH, pyBin, f.home]) {
        const out = run(bash, ['-euo', 'pipefail', '-c', query], { HOME: f.home, PATH: toolPath, CLAUDECODE: '1' });
        assert.equal(out.trim(), 'https://snap.example/hook|false', toolPath);
        const legacyOut = run(bash, ['-euo', 'pipefail', '-c', query], { HOME: f.home, PATH: toolPath });
        assert.equal(legacyOut.trim(), 'https://legacy.example/hook|true', toolPath);
    }
});
