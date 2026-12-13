import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
    STABLE_COMMAND,
    main,
    migrateStatusline,
    parseArgs,
    resolveSettingsPath,
} from '../../scripts/statusline-migrate.mjs';

const ROOT = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));
const OCTOPUS_BIN = path.join(ROOT, 'bin', 'octopus');
const MIGRATE = path.join(ROOT, 'scripts', 'statusline-migrate.mjs');

const VERSIONED = 'bash /home/u/.claude/plugins/cache/nyldn-plugins/octo/11.2.0/hooks/octopus-statusline.sh';
const HOOKS = { PreToolUse: [{ matcher: 'Bash', hooks: [{ type: 'command', command: 'bash /x/guard.sh' }] }] };
// Exact spike reproducer: one line, hooks before a versioned Octopus statusLine.
const SINGLE_LINE = JSON.stringify({
    hooks: HOOKS,
    statusLine: { type: 'command', command: VERSIONED, padding: 0 },
    permissions: { allow: ['Bash(ls:*)'] },
    env: { FOO: 'bar' },
    pluginConfigs: { octo: { enabled: true } },
});

function tmpHome(t) {
    const home = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-slm-'));
    t.after(() => fs.rmSync(home, { recursive: true, force: true }));
    fs.mkdirSync(path.join(home, '.claude'), { recursive: true });
    return home;
}

function installResolver(home) {
    fs.mkdirSync(path.join(home, '.claude-octopus'), { recursive: true });
    fs.writeFileSync(path.join(home, '.claude-octopus', 'statusline.sh'), '#!/bin/bash\n');
}

function writeSettings(home, text, mode = 0o600) {
    const file = path.join(home, '.claude', 'settings.json');
    fs.writeFileSync(file, text);
    fs.chmodSync(file, mode);
    return file;
}

function backups(dir) {
    return fs.readdirSync(dir).filter((name) => name.includes('.octo-bak.'));
}

function strayTemps(dir) {
    return fs.readdirSync(dir).filter((name) => name.includes('.octo-tmp-'));
}

function envFor(home, extra = {}) {
    const env = { ...process.env, HOME: home, ...extra };
    if (!('CLAUDE_CONFIG_DIR' in extra)) delete env.CLAUDE_CONFIG_DIR;
    return env;
}

test('single-line settings with hooks keep every non-statusLine key in band and legacy modes', async (t) => {
    for (const mode of /** @type {const} */ (['band', 'legacy'])) {
        await t.test(mode, (st) => {
            const home = tmpHome(st);
            installResolver(home);
            const file = writeSettings(home, SINGLE_LINE);
            const r = migrateStatusline({ mode, apply: true, env: envFor(home) });
            assert.equal(r.status, mode === 'band' ? 'migrated' : 'repaired');
            const after = JSON.parse(fs.readFileSync(file, 'utf8'));
            const before = JSON.parse(SINGLE_LINE);
            for (const key of ['hooks', 'permissions', 'env', 'pluginConfigs']) {
                assert.deepEqual(after[key], before[key], `${mode} changed ${key}`);
            }
            if (mode === 'band') assert.equal('statusLine' in after, false);
            else assert.deepEqual(after.statusLine, { type: 'command', command: STABLE_COMMAND, padding: 0 });
            assert.deepEqual(Object.keys(after).filter((k) => k !== 'statusLine'), ['hooks', 'permissions', 'env', 'pluginConfigs']);
            assert.equal(fs.readFileSync(file, 'utf8').includes('\n'), false, 'compact input stays compact');
            assert.equal(fs.readFileSync(r.backup_path, 'utf8'), SINGLE_LINE);
        });
    }
});

test('dry-run reports a diff and JSON without writing files or backups', (t) => {
    const home = tmpHome(t);
    const pretty = `${JSON.stringify(JSON.parse(SINGLE_LINE), null, 2)}\n`;
    const file = writeSettings(home, pretty);
    const dir = path.dirname(file);
    const outText = [];
    assert.equal(main(['migrate'], { env: envFor(home), out: (s) => outText.push(s), err: () => {} }), 0);
    assert.match(outText.join(''), /^-\s+"statusLine": \{/m);
    assert.match(outText.join(''), /\[dry-run\] would update/);

    const outJson = [];
    assert.equal(main(['migrate', '--dry-run', '--json'], { env: envFor(home), out: (s) => outJson.push(s), err: () => {} }), 0);
    const r = JSON.parse(outJson.join(''));
    assert.equal(r.changed, true);
    assert.equal(r.applied, false);
    assert.equal(r.backup_path, null);
    assert.equal(r.target_path, file);
    assert.deepEqual(r.before, JSON.parse(SINGLE_LINE).statusLine);
    assert.equal(r.after, null);

    assert.equal(fs.readFileSync(file, 'utf8'), pretty);
    assert.deepEqual(backups(dir), []);
    assert.deepEqual(strayTemps(dir), []);
});

test('apply backs up, preserves file mode, and keeps 2-space formatting and trailing newline', (t) => {
    for (const mode of [0o600, 0o640]) {
        const home = tmpHome(t);
        const pretty = `${JSON.stringify(JSON.parse(SINGLE_LINE), null, 2)}\n`;
        const file = writeSettings(home, pretty, mode);
        const r = migrateStatusline({ apply: true, env: envFor(home), now: new Date('2026-12-13T10:20:30Z') });
        assert.equal(r.backup_path, `${file}.octo-bak.20261213T102030Z`);
        assert.equal(fs.statSync(file).mode & 0o777, mode);
        assert.equal(fs.statSync(r.backup_path).mode & 0o777, mode);
        assert.equal(fs.readFileSync(r.backup_path, 'utf8'), pretty);
        const expected = JSON.parse(SINGLE_LINE);
        delete expected.statusLine;
        assert.equal(fs.readFileSync(file, 'utf8'), `${JSON.stringify(expected, null, 2)}\n`);
        assert.deepEqual(strayTemps(path.dirname(file)), []);

        // Same-second rerun after restoring gets a unique backup name.
        fs.writeFileSync(file, pretty);
        const again = migrateStatusline({ apply: true, env: envFor(home), now: new Date('2026-12-13T10:20:30Z') });
        assert.equal(again.backup_path, `${file}.octo-bak.20261213T102030Z.1`);
    }
});

test('apply on a symlinked settings.json updates the target and keeps the symlink', (t) => {
    const home = tmpHome(t);
    const realDir = path.join(home, 'dotfiles');
    fs.mkdirSync(realDir);
    const real = path.join(realDir, 'claude-settings.json');
    fs.writeFileSync(real, SINGLE_LINE);
    fs.chmodSync(real, 0o640);
    const link = path.join(home, '.claude', 'settings.json');
    fs.symlinkSync(real, link);

    const r = migrateStatusline({ apply: true, env: envFor(home) });
    assert.equal(r.status, 'migrated');
    assert.equal(r.target_path, real);
    assert.equal(fs.lstatSync(link).isSymbolicLink(), true);
    assert.equal(fs.readlinkSync(link), real);
    assert.equal('statusLine' in JSON.parse(fs.readFileSync(real, 'utf8')), false);
    assert.equal(fs.statSync(real).mode & 0o777, 0o640);
    assert.equal(path.dirname(r.backup_path), realDir);
    assert.deepEqual(backups(path.join(home, '.claude')), []);
});

test('settings path precedence: --settings, then CLAUDE_CONFIG_DIR, then HOME', (t) => {
    const home = tmpHome(t);
    const cfg = path.join(home, 'cfg');
    fs.mkdirSync(cfg);
    assert.equal(resolveSettingsPath('/x/s.json', { HOME: home, CLAUDE_CONFIG_DIR: cfg }), '/x/s.json');
    assert.equal(resolveSettingsPath(null, { HOME: home, CLAUDE_CONFIG_DIR: cfg }), path.join(cfg, 'settings.json'));
    assert.equal(resolveSettingsPath(null, { HOME: home }), path.join(home, '.claude', 'settings.json'));

    fs.writeFileSync(path.join(cfg, 'settings.json'), SINGLE_LINE);
    const homeFile = writeSettings(home, SINGLE_LINE);
    const r = migrateStatusline({ apply: true, env: envFor(home, { CLAUDE_CONFIG_DIR: cfg }) });
    assert.equal(r.target_path, path.join(cfg, 'settings.json'));
    assert.equal(fs.readFileSync(homeFile, 'utf8'), SINGLE_LINE, 'HOME settings untouched');
});

test('marketplace-agnostic matching and non-Octopus statusLine left alone', (t) => {
    const octopus = [
        VERSIONED,
        'bash ~/.claude/plugins/cache/claude-plugins-official/octo/12.0.1/hooks/octopus-statusline.sh',
        'bash /opt/cfg/plugins/cache/acme-internal/octo/9.9.9/hooks/octopus-statusline.sh',
        STABLE_COMMAND,
        'bash /src/claude-octopus/hooks/octopus-statusline.sh',
    ];
    for (const command of octopus) {
        const home = tmpHome(t);
        writeSettings(home, JSON.stringify({ statusLine: { type: 'command', command } }));
        assert.equal(migrateStatusline({ env: envFor(home) }).status, 'migrated', command);
    }
    const home = tmpHome(t);
    writeSettings(home, JSON.stringify({ statusLine: 'bash ~/.claude/plugins/cache/acme/octo/1.0.0/hooks/octopus-statusline.sh' }));
    installResolver(home);
    const r = migrateStatusline({ mode: 'legacy', apply: true, env: envFor(home) });
    assert.equal(r.status, 'repaired');
    assert.equal(JSON.parse(fs.readFileSync(path.join(home, '.claude', 'settings.json'), 'utf8')).statusLine, STABLE_COMMAND);

    for (const statusLine of [{ type: 'command', command: 'bash ~/my-status.sh' }, 'npx ccstatusline', { type: 'static', text: 'claude-octopus/statusline.sh' }]) {
        const h = tmpHome(t);
        const text = JSON.stringify({ hooks: HOOKS, statusLine });
        const file = writeSettings(h, text);
        for (const mode of /** @type {const} */ (['band', 'legacy'])) {
            const res = migrateStatusline({ mode, apply: true, env: envFor(h) });
            assert.equal(res.status, 'not_octopus');
            assert.equal(res.changed, false);
        }
        assert.equal(fs.readFileSync(file, 'utf8'), text);
        assert.deepEqual(backups(path.dirname(file)), []);
    }
});

test('no-op cases exit 0 without backups', (t) => {
    const home = tmpHome(t);
    const env = envFor(home);
    assert.equal(migrateStatusline({ apply: true, env }).status, 'no_settings');
    const file = writeSettings(home, JSON.stringify({ hooks: HOOKS }));
    assert.equal(migrateStatusline({ apply: true, env }).status, 'already_migrated');
    assert.equal(migrateStatusline({ mode: 'legacy', apply: true, env }).status, 'no_statusline');
    fs.writeFileSync(file, JSON.stringify({ statusLine: STABLE_COMMAND }));
    assert.equal(migrateStatusline({ mode: 'legacy', apply: true, env }).status, 'already_migrated');
    assert.deepEqual(backups(path.dirname(file)), []);
});

test('legacy repair refuses when the stable resolver is not installed', (t) => {
    const home = tmpHome(t);
    const file = writeSettings(home, SINGLE_LINE);
    assert.throws(() => migrateStatusline({ mode: 'legacy', apply: true, env: envFor(home) }), { code: 'resolver_missing' });
    assert.equal(fs.readFileSync(file, 'utf8'), SINGLE_LINE);
    assert.deepEqual(backups(path.dirname(file)), []);
});

test('fails closed on corrupt JSON, non-object root, dangling symlink, directory, FIFO, and oversize', (t) => {
    const cases = [
        ['corrupt', (file) => fs.writeFileSync(file, '{"statusLine": "bash ~/.claude-octopus/statusline.sh",'), 'invalid_json'],
        ['array root', (file) => fs.writeFileSync(file, '["claude-octopus/statusline.sh"]'), 'invalid_json'],
        ['null root', (file) => fs.writeFileSync(file, 'null'), 'invalid_json'],
        ['dangling symlink', (file) => fs.symlinkSync(`${file}.missing`, file), 'unsupported_target'],
        ['directory', (file) => fs.mkdirSync(file), 'unsupported_target'],
        ['oversize', (file) => fs.writeFileSync(file, `{"statusLine":"${STABLE_COMMAND}","pad":"${'x'.repeat(5 * 1024 * 1024)}"}`), 'unsupported_target'],
    ];
    if (process.platform !== 'win32') {
        cases.push(['fifo', (file) => {
            const res = spawnSync('mkfifo', [file]);
            assert.equal(res.status, 0, 'mkfifo failed');
        }, 'unsupported_target']);
    }
    for (const [name, setup, code] of cases) {
        const home = tmpHome(t);
        const file = path.join(home, '.claude', 'settings.json');
        setup(file);
        const before = fs.lstatSync(file);
        const errs = [];
        const outs = [];
        const rc = main(['migrate', '--apply', '--json'], { env: envFor(home), out: (s) => outs.push(s), err: (s) => errs.push(s) });
        assert.equal(rc, 1, name);
        assert.equal(JSON.parse(outs.join('')).code, code, name);
        assert.match(errs.join(''), /^error: /, name);
        const after = fs.lstatSync(file);
        assert.equal(after.mtimeMs, before.mtimeMs, `${name} modified`);
        assert.equal(after.ino, before.ino, `${name} replaced`);
        assert.deepEqual(backups(path.join(home, '.claude')), [], name);
        assert.deepEqual(strayTemps(path.join(home, '.claude')), [], name);
    }
});

test('parseArgs defaults to dry-run band and rejects conflicting or unknown flags', () => {
    assert.deepEqual(parseArgs([]), { help: false, apply: false, json: false, mode: 'band', settings: null });
    assert.equal(parseArgs(['migrate', '--apply', '--mode', 'legacy']).mode, 'legacy');
    assert.equal(parseArgs(['--settings', '/s.json']).settings, '/s.json');
    for (const bad of [['--dry-run', '--apply'], ['--bogus'], ['--mode'], ['--mode', 'x'], ['--settings'], ['--settings', '--apply'], ['other']]) {
        assert.throws(() => parseArgs(bad), { code: 'usage' }, bad.join(' '));
        assert.equal(main(bad, { out: () => {}, err: () => {} }), 2, bad.join(' '));
    }
});

test('bin/octopus statusline runs end to end', (t) => {
    const home = tmpHome(t);
    const file = writeSettings(home, SINGLE_LINE);
    const env = envFor(home);
    const dry = spawnSync(OCTOPUS_BIN, ['statusline', 'migrate', '--dry-run'], { env, encoding: 'utf8', timeout: 10000 });
    assert.equal(dry.status, 0, dry.stderr);
    assert.match(dry.stdout, /\[dry-run\]/);
    assert.equal(fs.readFileSync(file, 'utf8'), SINGLE_LINE);

    const help = spawnSync(OCTOPUS_BIN, ['statusline', '--help'], { env, encoding: 'utf8', timeout: 10000 });
    assert.equal(help.status, 0);
    assert.match(help.stdout, /octopus statusline migrate/);

    const bad = spawnSync(OCTOPUS_BIN, ['statusline', 'migrate', '--dry-run', '--apply'], { env, encoding: 'utf8', timeout: 10000 });
    assert.equal(bad.status, 2);

    const listed = spawnSync(OCTOPUS_BIN, ['help'], { env, encoding: 'utf8', timeout: 10000 });
    assert.match(listed.stdout, /statusline/);

    const apply = spawnSync(OCTOPUS_BIN, ['statusline', 'migrate', '--apply'], { env, encoding: 'utf8', timeout: 10000 });
    assert.equal(apply.status, 0, apply.stderr);
    assert.equal('statusLine' in JSON.parse(fs.readFileSync(file, 'utf8')), false);

    // Direct invocation through a symlink still runs the CLI.
    const linkDir = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-slm-link-'));
    t.after(() => fs.rmSync(linkDir, { recursive: true, force: true }));
    const link = path.join(linkDir, 'migrate.mjs');
    fs.symlinkSync(MIGRATE, link);
    const viaLink = spawnSync(process.execPath, [link, '--help'], { env, encoding: 'utf8', timeout: 10000 });
    assert.equal(viaLink.status, 0);
    assert.match(viaLink.stdout, /Usage: octopus statusline migrate/);
});

test('install-deps install-statusline repairs settings via the migrator and keeps hooks', (t) => {
    const home = tmpHome(t);
    const cfg = path.join(home, 'cfg');
    fs.mkdirSync(cfg);
    const file = path.join(cfg, 'settings.json');
    fs.writeFileSync(file, SINGLE_LINE);
    const res = spawnSync('bash', [path.join(ROOT, 'scripts', 'install-deps.sh'), 'install-statusline'], {
        env: envFor(home, { CLAUDE_CONFIG_DIR: cfg }), encoding: 'utf8', timeout: 20000,
    });
    assert.equal(res.status, 0, res.stderr);
    const after = JSON.parse(fs.readFileSync(file, 'utf8'));
    assert.deepEqual(after.hooks, HOOKS);
    assert.equal(after.statusLine.command, STABLE_COMMAND);
    assert.equal(backups(cfg).length, 1);
});

test('statusline auto-repair is gone from SessionStart and greedy sed is gone from mutators', () => {
    const autoRepair = fs.readFileSync(path.join(ROOT, 'hooks', 'statusline-auto-repair.sh'), 'utf8');
    const installDeps = fs.readFileSync(path.join(ROOT, 'scripts', 'install-deps.sh'), 'utf8');
    const dispatch = fs.readFileSync(path.join(ROOT, 'hooks', 'session-start-dispatch.sh'), 'utf8');
    for (const [name, text] of [['statusline-auto-repair.sh', autoRepair], ['install-deps.sh', installDeps]]) {
        assert.doesNotMatch(text, /\bsed\b[^\n]*plugins\/cache/, `${name} still rewrites settings with sed`);
        assert.doesNotMatch(text, /mv "\$tmp" "\$settings"|mv "\$tmp" "\$SETTINGS"/, `${name} still replaces settings.json`);
    }
    assert.doesNotMatch(dispatch, /_ssd_run_child[^\n]*statusline-auto-repair/);
    assert.doesNotMatch(dispatch, /^[^#\n]*statusline-auto-repair\.sh/m);
});

test('statusline-auto-repair.sh refreshes the resolver only and never touches settings.json', (t) => {
    const home = tmpHome(t);
    const cfg = path.join(home, 'cfg');
    fs.mkdirSync(cfg);
    const file = path.join(cfg, 'settings.json');
    fs.writeFileSync(file, SINGLE_LINE);
    const res = spawnSync('bash', [path.join(ROOT, 'hooks', 'statusline-auto-repair.sh')], {
        env: envFor(home, { CLAUDE_CONFIG_DIR: cfg, CLAUDE_PLUGIN_ROOT: ROOT }), encoding: 'utf8', timeout: 10000,
    });
    assert.equal(res.status, 0, res.stderr);
    assert.equal(fs.readFileSync(file, 'utf8'), SINGLE_LINE);
    assert.equal(
        fs.readFileSync(path.join(home, '.claude-octopus', 'statusline.sh'), 'utf8'),
        fs.readFileSync(path.join(ROOT, 'hooks', 'statusline-resolver.sh'), 'utf8'),
    );
});
