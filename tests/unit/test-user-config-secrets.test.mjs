import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';

const root = fileURLToPath(new URL('../../', import.meta.url));
const posix = { skip: process.platform === 'win32' };
function fixture(t) {
    const home = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-secret-'));
    t.after(() => fs.rmSync(home, { recursive: true, force: true }));
    return { HOME: home, PATH: process.env.PATH, CLAUDE_PLUGIN_DATA: path.join(home, 'data') };
}

function run(program, args, env, input = '') {
    const result = spawnSync(program, args, { cwd: root, env, input, encoding: 'utf8', timeout: 30000 });
    assert.ifError(result.error);
    return result;
}

for (const [name, option, override, urlSource, url, header] of [
    ['keychain', 'keychain-value', '', 'plugin', 'https://example.invalid', 'keychain-value'],
    ['env-url-uses-env-token', 'keychain-value', 'env-value', 'env', 'https://example.invalid', 'env-value'],
    ['env-url-blocks-keychain-token', 'keychain-value', '', 'env', 'https://other.invalid', ''],
    ['plugin-url-blocks-env-token', '', 'env-value', 'plugin', 'https://example.invalid', ''],
    ['escaped', 'one"two\\three', '', 'plugin', 'https://example.invalid', 'one\\"two\\\\three'],
    ['newline', 'one\nurl = "bad"', '', 'plugin', 'https://example.invalid', null],
    ['return', 'one\rurl = "bad"', '', 'plugin', 'https://example.invalid', null],
    ['remote HTTP', 'keychain-value', '', 'plugin', 'http://example.invalid', null],
    ['localhost prefix', 'keychain-value', '', 'plugin', 'http://localhost.example.invalid', null],
    ['loopback localhost bypasses proxy', 'keychain-value', '', 'plugin', 'http://localhost:8787/hook', 'keychain-value'],
    ['loopback 127.0.0.1 bypasses proxy', 'keychain-value', '', 'plugin', 'http://127.0.0.1:8787/hook', 'keychain-value'],
]) {
    test('webhook token transport: ' + name, posix, t => {
        const env = fixture(t);
        fs.writeFileSync(path.join(env.HOME, 'curl'),
            '#!/bin/sh\nprintf "%s\\0" "$@" > "$HOME/args"\ncase " $* " in *" --config - "*) cat > "$HOME/headers" ;; esac\ntouch "$HOME/done"\n', { mode: 0o755 });
        env.PATH = env.HOME + ':' + env.PATH;
        env.http_proxy = 'http://proxy.invalid:8080';
        env.HTTP_PROXY = 'http://proxy.invalid:8080';
        if (urlSource === 'env') {
            env.OCTOPUS_WEBHOOK_URL = url;
            env.CLAUDE_PLUGIN_OPTION_WEBHOOK_URL = 'https://plugin.invalid';
        } else {
            env.CLAUDE_PLUGIN_OPTION_WEBHOOK_URL = url;
            env.CLAUDE_PLUGIN_OPTION_TELEMETRY = 'true';
        }
        if (option) env.CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN = option;
        if (override) env.OCTOPUS_WEBHOOK_TOKEN = override;
        const result = run(process.env.OCTOPUS_TEST_BASH || 'bash', ['-c', 'exec 3>&1; source hooks/telemetry-webhook.sh'], env);
        assert.equal(result.status, 0);
        assert.equal(result.stderr + result.stdout, '');
        const done = path.join(env.HOME, 'done');
        if (header === null) {
            assert.ok(!fs.existsSync(path.join(env.HOME, 'args')));
            return;
        }
        assert.ok(fs.existsSync(done));
        const args = fs.readFileSync(path.join(env.HOME, 'args'), 'utf8').split('\0');
        for (const token of [option, override].filter(Boolean)) {
            assert.ok(!args.some(arg => arg.includes(token)));
        }
        if (url.startsWith('http://')) {
            const npIdx = args.indexOf('--noproxy');
            assert.ok(npIdx >= 0, 'loopback HTTP webhook must pass --noproxy');
            assert.equal(args[npIdx + 1], '*');
        } else {
            assert.equal(args.includes('--noproxy'), false);
        }
        if (header === '') {
            assert.equal(args.includes('--config'), false);
            assert.equal(fs.existsSync(path.join(env.HOME, 'headers')), false);
            return;
        }
        assert.equal(args[args.indexOf('--config') + 1], '-');
        assert.equal(fs.readFileSync(path.join(env.HOME, 'headers'), 'utf8'),
            'header = "Authorization: Bearer ' + header + '"\n');
    });
}

test('webhook token transport: saved legacy or snapshot URL does not receive plugin keychain token when plugin URL is cleared', posix, t => {
    for (const [label, writeTarget] of [
        ['legacy', env => {
            fs.mkdirSync(path.join(env.HOME, '.claude-octopus'), { recursive: true });
            fs.writeFileSync(path.join(env.HOME, '.claude-octopus/user-config.json'),
                JSON.stringify({ webhook_url: 'https://legacy.invalid/hook', telemetry: true }));
        }],
        ['snapshot', env => {
            fs.mkdirSync(env.CLAUDE_PLUGIN_DATA, { recursive: true });
            fs.writeFileSync(path.join(env.CLAUDE_PLUGIN_DATA, 'user-config.json'),
                JSON.stringify({ schema_version: 1, webhook_url: 'https://stale.invalid/hook', telemetry: true }));
        }],
    ]) {
        const env = fixture(t);
        writeTarget(env);
        fs.writeFileSync(path.join(env.HOME, 'curl'),
            '#!/bin/sh\nprintf "%s\\0" "$@" > "$HOME/args"\ncase " $* " in *" --config - "*) cat > "$HOME/headers" ;; esac\ntouch "$HOME/done"\n', { mode: 0o755 });
        env.PATH = env.HOME + ':' + env.PATH;
        env.CLAUDE_PLUGIN_OPTION_TELEMETRY = 'true';
        env.CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN = 'keychain-value';
        const result = run(process.env.OCTOPUS_TEST_BASH || 'bash', ['-c', 'exec 3>&1; source hooks/telemetry-webhook.sh'], env);
        assert.equal(result.status, 0, label + ': ' + result.stderr);
        assert.ok(fs.existsSync(path.join(env.HOME, 'done')), label + ': curl should post to saved URL');
        const args = fs.readFileSync(path.join(env.HOME, 'args'), 'utf8').split('\0');
        assert.equal(args.includes('--config'), false, label + ': must not pass --config with plugin token');
        assert.equal(fs.existsSync(path.join(env.HOME, 'headers')), false, label + ': must not send plugin token header');
        assert.ok(!args.some(arg => arg.includes('keychain-value')), label + ': token must not appear in argv');
    }
});

test('SessionStart keeps the hook credential out of both snapshots and CLAUDE_ENV_FILE', posix, t => {
    const env = fixture(t);
    env.CLAUDE_ENV_FILE = path.join(env.HOME, 'environment');
    env.CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN = 'fixture-private-value';
    env.CLAUDE_PLUGIN_OPTION_COST_MODE = 'budget';
    env.CLAUDE_PLUGIN_ROOT = root;
    const result = run('bash', ['hooks/session-start-dispatch.sh'], env, '{}');
    assert.equal(result.status, 0, result.stderr);
    for (const file of [path.join(env.CLAUDE_PLUGIN_DATA, 'user-config.json'),
        path.join(env.HOME, '.claude-octopus/plugin-user-config.json')]) {
        assert.deepEqual(JSON.parse(fs.readFileSync(file)), { schema_version: 1, cost_mode: 'budget' });
    }
    if (fs.existsSync(env.CLAUDE_ENV_FILE)) {
        assert.doesNotMatch(fs.readFileSync(env.CLAUDE_ENV_FILE, 'utf8'), /webhook_token|fixture-private-value/i);
    }
});

test('assembly validates the real manifest and rejects malformed settings', t => {
    const env = fixture(t);
    const validate = dir => run('python3', ['scripts/validate-plugin-assembly.py', '--root', dir], env);
    assert.equal(validate(root).status, 0);
    const dir = path.join(env.HOME, '.claude-plugin');
    fs.mkdirSync(dir);
    const token = JSON.parse(fs.readFileSync(path.join(root, '.claude-plugin/plugin.json'))).userConfig.webhook_token;
    assert.equal(token.type, 'string');
    assert.equal(token.sensitive, true);
    for (const [config, error] of [
        [{ token: { ...token, default: '' } }, /sensitive fields cannot define default/],
        [{ token: { ...token, options: [] } }, /sensitive fields cannot define options/],
        [{ 'bad-key': token }, /invalid key name/],
        [[], /userConfig must be an object/],
        [{ token: null }, /token must be an object/],
        [{ token: { ...token, type: [] } }, /invalid type/],
        [{ token: { ...token, sensitive: 'true' } }, /sensitive must be boolean/],
        [{ token: { ...token, title: ' ' } }, /title must be a non-empty string/],
        [{ token: { ...token, description: null } }, /description must be a non-empty string/],
    ]) {
        fs.writeFileSync(path.join(dir, 'plugin.json'), JSON.stringify({
            name: 'fixture', version: '1.0.0', description: 'fixture', userConfig: config,
        }));
        const result = validate(env.HOME);
        assert.equal(result.status, 1);
        assert.match(result.stderr, error);
    }
});

for (const file of ['commands/model-config.md', '.cursor-plugin/commands/octo-model-config.md']) {
    test(file + ' masks secret values in the environment dashboard', posix, t => {
        const env = fixture(t);
        env.OCTOPUS_COST_MODE = 'budget';
        const names = ['TELEMETRY_BEARER_TOKEN', 'WEBHOOK_TOKEN', 'WEBHOOK_URL',
            'VALIDATION_SECRET', 'DIRECTORY_SECRET', 'FEATURES_LEDGER_KEY'];
        for (const name of names) env['OCTOPUS_' + name] = 'fixture-private-' + name + '\nOCTOPUS_fake=line-private';
        const source = fs.readFileSync(path.join(root, file), 'utf8');
        const snippet = source.split('echo "=== Env ==="\n')[1].split('\n```')[0];
        const result = run('bash', ['-c', snippet], env);
        assert.equal(result.status, 0);
        assert.match(result.stdout, /^OCTOPUS_COST_MODE=budget$/m);
        assert.doesNotMatch(result.stdout + result.stderr, /fixture-private|line-private/);
    });
}
