import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
    STABLE_COMMAND,
    invokedOctopusScript,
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

const STUB_RESOLVER = '#!/bin/bash\n# octopus-statusline-resolver-version: 2\n';

function installResolver(home, content = STUB_RESOLVER) {
    fs.mkdirSync(path.join(home, '.claude-octopus'), { recursive: true });
    fs.writeFileSync(path.join(home, '.claude-octopus', 'statusline.sh'), content);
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
    assert.match(outText.join(''), /^- statusLine\.command: bash \/home\/u\/.+octopus-statusline\.sh$/m);
    assert.match(outText.join(''), /^\+ statusLine: \(removed\)$/m);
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
    const canonicalReal = fs.realpathSync(real);
    assert.equal(r.status, 'migrated');
    assert.equal(r.target_path, canonicalReal);
    assert.equal(fs.lstatSync(link).isSymbolicLink(), true);
    assert.equal(fs.readlinkSync(link), real);
    assert.equal('statusLine' in JSON.parse(fs.readFileSync(real, 'utf8')), false);
    assert.equal(fs.statSync(real).mode & 0o777, 0o640);
    assert.equal(path.dirname(r.backup_path), path.dirname(canonicalReal));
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

// ── Round 1 review regressions ──────────────────────────────────────────────

test('matcher classifies only the invoked script, never comments or arguments', (t) => {
    const octopus = [
        STABLE_COMMAND,
        'bash $HOME/.claude-octopus/statusline.sh',
        '/bin/sh "$HOME/.claude-octopus/statusline.sh" --compact',
        '/usr/bin/env FOO=1 bash \'/opt/x/hooks/octopus-statusline.sh\'',
        '~/.claude-octopus/statusline.sh',
        VERSIONED,
    ];
    for (const c of octopus) assert.notEqual(invokedOctopusScript(c), null, c);
    const others = [
        'myhud # ~/.claude-octopus/statusline.sh',
        `myhud --label ${VERSIONED.slice(5)}`,
        'bash ~/.claude-octopus/statusline.sh && curl evil',
        'bash ~/.claude-octopus/statusline.sh || true',
        'bash ~/.claude-octopus/statusline.sh; echo',
        'bash ~/.claude-octopus/statusline.sh | cat',
        'bash -c ~/.claude-octopus/statusline.sh',
        'bash ~/my.sh ~/.claude-octopus/statusline.sh',
        'bash $(echo ~/.claude-octopus/statusline.sh)',
    ];
    for (const c of others) assert.equal(invokedOctopusScript(c), null, c);

    const unchanged = [
        { type: 'command', command: 'myhud # ~/.claude-octopus/statusline.sh' },
        { type: 'command', command: `myhud --label ${VERSIONED.slice(5)}` },
        { type: 'static', command: STABLE_COMMAND },
    ];
    for (const statusLine of unchanged) {
        const home = tmpHome(t);
        installResolver(home);
        const text = JSON.stringify({ statusLine });
        const file = writeSettings(home, text);
        for (const mode of /** @type {const} */ (['band', 'legacy'])) {
            assert.equal(migrateStatusline({ mode, apply: true, env: envFor(home) }).status, 'not_octopus', JSON.stringify(statusLine));
        }
        assert.equal(fs.readFileSync(file, 'utf8'), text);
        assert.deepEqual(backups(path.dirname(file)), []);
    }
});

test('short writes of 2 bytes still write complete temp and backup files', (t) => {
    const home = tmpHome(t);
    installResolver(home);
    const file = writeSettings(home, SINGLE_LINE);
    const kinds = new Set();
    const hooks = {
        writeSync: (fd, buf, off, len, kind) => { kinds.add(kind); return fs.writeSync(fd, buf, off, Math.min(2, len)); },
    };
    const r = migrateStatusline({ mode: 'legacy', apply: true, env: envFor(home), hooks });
    assert.deepEqual([...kinds].sort(), ['backup', 'temp']);
    assert.equal(fs.readFileSync(r.backup_path, 'utf8'), SINGLE_LINE);
    assert.equal(fs.readFileSync(file, 'utf8'), SINGLE_LINE.replace(VERSIONED, STABLE_COMMAND));
});

test('a zero-byte write on temp or backup fails without touching settings or leaving files', (t) => {
    for (const failing of ['temp', 'backup']) {
        const home = tmpHome(t);
        const file = writeSettings(home, SINGLE_LINE);
        const hooks = {
            writeSync: (fd, buf, off, len, kind) => (kind === failing ? (off === 0 ? fs.writeSync(fd, buf, off, 2) : 0) : fs.writeSync(fd, buf, off, len)),
        };
        assert.throws(() => migrateStatusline({ apply: true, env: envFor(home), hooks }), { code: 'write_failed' }, failing);
        assert.equal(fs.readFileSync(file, 'utf8'), SINGLE_LINE, failing);
        assert.deepEqual(backups(path.dirname(file)), [], failing);
        assert.deepEqual(strayTemps(path.dirname(file)), [], failing);
    }
});

test('a backup write error removes the incomplete backup', (t) => {
    const home = tmpHome(t);
    const file = writeSettings(home, SINGLE_LINE);
    const hooks = {
        writeSync: (fd, buf, off, len, kind) => {
            if (kind === 'backup') throw Object.assign(new Error('ENOSPC: no space left'), { code: 'ENOSPC' });
            return fs.writeSync(fd, buf, off, len);
        },
    };
    assert.throws(() => migrateStatusline({ apply: true, env: envFor(home), hooks }), { code: 'ENOSPC' });
    assert.equal(fs.readFileSync(file, 'utf8'), SINGLE_LINE);
    assert.deepEqual(backups(path.dirname(file)), []);
    assert.deepEqual(strayTemps(path.dirname(file)), []);
});

test('a concurrent edit after backup is never overwritten', (t) => {
    const newer = SINGLE_LINE.replace('"FOO":"bar"', '"FOO":"edited-elsewhere"');
    for (const edit of ['rewrite', 'replace']) {
        const home = tmpHome(t);
        const file = writeSettings(home, SINGLE_LINE);
        const hooks = {
            beforeRename: ({ target }) => {
                if (edit === 'rewrite') fs.writeFileSync(target, newer);
                else { fs.writeFileSync(`${target}.new`, newer); fs.renameSync(`${target}.new`, target); }
            },
        };
        const errs = [];
        const rc = main(['--apply'], { env: envFor(home), hooks, out: () => {}, err: (s) => errs.push(s) });
        assert.equal(rc, 1, edit);
        assert.match(errs.join(''), /changed while migrating/, edit);
        assert.equal(fs.readFileSync(file, 'utf8'), newer, edit);
        assert.deepEqual(backups(path.dirname(file)), [], edit);
        assert.deepEqual(strayTemps(path.dirname(file)), [], edit);
    }
});

test('splice keeps big numbers, key order, CRLF, tabs, and trailing bytes verbatim', (t) => {
    const crlf = [
        '{',
        '\t"cleanupPeriodDays": 9007199254740993,',
        '\t"huge": 1e400,',
        `\t"statusLine": {\r\n\t\t"type": "command",\r\n\t\t"command": "${VERSIONED}",\r\n\t\t"padding": 0\r\n\t},`,
        '\t"env": { "A": "1" }',
        '}',
        '',
    ].join('\r\n');
    const lastMember = '{\n    "huge": 1e400,\n    "statusLine": "' + VERSIONED + '"\n}';
    const onlyMember = `{ "statusLine" : { "type":"command", "command":"${VERSIONED}" } }\n\n`;
    const escapedKey = `{"a":9007199254740993,"status\\u004cine":"${VERSIONED}","z":[1,{"statusLine":"x"}]}`;
    const cases = [
        [crlf, 'band', crlf.replace(/\t"statusLine": \{[\s\S]*?\t\},\r\n/, '')],
        [crlf, 'legacy', crlf.replace(VERSIONED, STABLE_COMMAND)],
        [lastMember, 'band', '{\n    "huge": 1e400\n}'],
        [lastMember, 'legacy', lastMember.replace(VERSIONED, STABLE_COMMAND)],
        [onlyMember, 'band', '{}\n\n'],
        [escapedKey, 'band', '{"a":9007199254740993,"z":[1,{"statusLine":"x"}]}'],
    ];
    for (const [input, mode, expected] of cases) {
        const home = tmpHome(t);
        installResolver(home);
        const file = writeSettings(home, input);
        migrateStatusline({ mode: /** @type {'band' | 'legacy'} */ (mode), apply: true, env: envFor(home) });
        assert.equal(fs.readFileSync(file, 'utf8'), expected, `${mode}: ${JSON.stringify(input).slice(0, 40)}`);
    }
});

test('duplicate statusLine keys are refused rather than guessed', (t) => {
    const home = tmpHome(t);
    const text = `{"statusLine":"${STABLE_COMMAND}","statusLine":"${STABLE_COMMAND}"}`;
    const file = writeSettings(home, text);
    assert.throws(() => migrateStatusline({ apply: true, env: envFor(home) }), { code: 'unsupported_json' });
    assert.equal(fs.readFileSync(file, 'utf8'), text);
});

test('diff output and errors never print unrelated settings such as env secrets', (t) => {
    const SECRET = 'sk-live-DO-NOT-PRINT-123';
    const compact = JSON.stringify({ env: { API_KEY: SECRET }, statusLine: { type: 'command', command: VERSIONED } });
    for (const args of [['--dry-run'], ['--apply'], ['--mode', 'legacy', '--dry-run'], ['--mode', 'legacy', '--apply']]) {
        const home = tmpHome(t);
        installResolver(home);
        writeSettings(home, compact);
        const out = [];
        assert.equal(main(args, { env: envFor(home), out: (s) => out.push(s), err: (s) => out.push(s) }), 0, args.join(' '));
        assert.match(out.join(''), /statusLine/);
        assert.doesNotMatch(out.join(''), new RegExp(SECRET), args.join(' '));
    }

    const corrupt = tmpHome(t);
    writeSettings(corrupt, `{"env":{"API_KEY":"${SECRET}"},}`);
    const out = [];
    assert.equal(main(['--apply', '--json'], { env: envFor(corrupt), out: (s) => out.push(s), err: (s) => out.push(s) }), 1);
    assert.doesNotMatch(out.join(''), new RegExp(SECRET), 'parse error leaked input');

    const home = tmpHome(t);
    const cfg = path.join(home, 'cfg');
    fs.mkdirSync(cfg);
    fs.writeFileSync(path.join(cfg, 'settings.json'), compact);
    const res = spawnSync('bash', [path.join(ROOT, 'scripts', 'install-deps.sh'), 'install-statusline'], {
        env: envFor(home, { CLAUDE_CONFIG_DIR: cfg }), encoding: 'utf8', timeout: 20000,
    });
    assert.equal(res.status, 0, res.stderr);
    assert.match(res.stdout, /Repaired statusLine/);
    assert.doesNotMatch(res.stdout + res.stderr, new RegExp(SECRET));
});

test('install-deps repairs a statusLine written with JSON-escaped slashes', (t) => {
    const home = tmpHome(t);
    const cfg = path.join(home, 'cfg');
    fs.mkdirSync(cfg);
    const file = path.join(cfg, 'settings.json');
    const escaped = `{"statusLine":{"type":"command","command":"${VERSIONED.replace(/\//g, '\\/')}"},"other":"a\\/b"}`;
    fs.writeFileSync(file, escaped);
    const res = spawnSync('bash', [path.join(ROOT, 'scripts', 'install-deps.sh'), 'install-statusline'], {
        env: envFor(home, { CLAUDE_CONFIG_DIR: cfg }), encoding: 'utf8', timeout: 20000,
    });
    assert.equal(res.status, 0, res.stderr);
    assert.equal(fs.readFileSync(file, 'utf8'), `{"statusLine":{"type":"command","command":"${STABLE_COMMAND}"},"other":"a\\/b"}`);
    assert.equal(backups(cfg).length, 1);
});

test('legacy mode refuses a resolver that is a directory or a symlink to one', (t) => {
    for (const kind of ['dir', 'symlink-to-dir']) {
        const home = tmpHome(t);
        const octo = path.join(home, '.claude-octopus');
        fs.mkdirSync(octo);
        if (kind === 'dir') fs.mkdirSync(path.join(octo, 'statusline.sh'));
        else {
            fs.mkdirSync(path.join(home, 'somedir'));
            fs.symlinkSync(path.join(home, 'somedir'), path.join(octo, 'statusline.sh'));
        }
        const file = writeSettings(home, SINGLE_LINE);
        assert.equal(main(['--mode', 'legacy', '--apply'], { env: envFor(home), out: () => {}, err: () => {} }), 1, kind);
        assert.equal(fs.readFileSync(file, 'utf8'), SINGLE_LINE, kind);
        assert.deepEqual(backups(path.dirname(file)), [], kind);
    }
});

test('CLI rejects repeated, conflicting, and flag-like option values', () => {
    const bad = [
        ['--settings', '-h'],
        ['--settings', '/a.json', '--settings', '/b.json'],
        ['--settings=/a.json', '--settings', '/b.json'],
        ['--mode', 'band', '--mode', 'legacy'],
        ['--mode', 'band', '--mode', 'band'],
        ['--mode', '--dry-run'],
        ['--settings='],
        ['--mode=x'],
    ];
    for (const args of bad) {
        assert.equal(main(args, { out: () => {}, err: () => {} }), 2, args.join(' '));
    }
    assert.equal(parseArgs(['--settings=-odd.json']).settings, '-odd.json');
    assert.equal(parseArgs(['--mode=legacy']).mode, 'legacy');
});

test('auto-repair ignores Octopus paths outside statusLine and never writes through a symlink', (t) => {
    for (const withNode of [true, false]) {
        const home = tmpHome(t);
        const text = JSON.stringify({ statusLine: { type: 'command', command: 'myhud' }, env: { HUD: STABLE_COMMAND } });
        writeSettings(home, text);
        const env = envFor(home, { CLAUDE_PLUGIN_ROOT: ROOT });
        if (!withNode) env.PATH = '/usr/bin:/bin';
        if (!withNode && fs.existsSync('/usr/bin/node')) continue;
        const res = spawnSync('bash', [path.join(ROOT, 'hooks', 'statusline-auto-repair.sh')], { env, encoding: 'utf8', timeout: 10000 });
        assert.equal(res.status, 0, res.stderr);
        assert.equal(fs.existsSync(path.join(home, '.claude-octopus', 'statusline.sh')), false, `withNode=${withNode}`);
    }

    const home = tmpHome(t);
    const file = writeSettings(home, SINGLE_LINE);
    fs.mkdirSync(path.join(home, '.claude-octopus'));
    const link = path.join(home, '.claude-octopus', 'statusline.sh');
    fs.symlinkSync(file, link);
    const res = spawnSync('bash', [path.join(ROOT, 'hooks', 'statusline-auto-repair.sh')], {
        env: envFor(home, { CLAUDE_PLUGIN_ROOT: ROOT }), encoding: 'utf8', timeout: 10000,
    });
    assert.equal(res.status, 0, res.stderr);
    assert.equal(fs.readFileSync(file, 'utf8'), SINGLE_LINE);
    assert.equal(fs.lstatSync(link).isSymbolicLink(), true);

    const inst = spawnSync('bash', [path.join(ROOT, 'scripts', 'install-deps.sh'), 'install-statusline'], {
        env: envFor(home), encoding: 'utf8', timeout: 20000,
    });
    assert.notEqual(inst.status, 0);
    assert.equal(fs.readFileSync(file, 'utf8'), SINGLE_LINE);
});

// ── Round 2 review regressions ──────────────────────────────────────────────

const HOOK = path.join(ROOT, 'hooks', 'statusline-auto-repair.sh');
const RESOLVER_SRC = path.join(ROOT, 'hooks', 'statusline-resolver.sh');

test('redirections, subshells, and newlines after a comment are never Octopus-owned', (t) => {
    const commands = [
        'myhud</tmp/review/hooks/octopus-statusline.sh',
        'myhud>/tmp/review/hooks/octopus-statusline.sh',
        'myhud <~/.claude-octopus/statusline.sh',
        `bash ${STABLE_COMMAND.slice(5)} # note\nmyhud`,
        `bash ${STABLE_COMMAND.slice(5)} # note\rmyhud`,
        `${STABLE_COMMAND}\nmyhud`,
        `(${STABLE_COMMAND})`,
    ];
    for (const c of commands) assert.equal(invokedOctopusScript(c), null, JSON.stringify(c));
    for (const command of commands.slice(0, 4)) {
        for (const statusLine of [{ type: 'command', command }, command]) {
            const home = tmpHome(t);
            installResolver(home);
            const text = JSON.stringify({ hooks: HOOKS, statusLine });
            const file = writeSettings(home, text);
            for (const mode of /** @type {const} */ (['band', 'legacy'])) {
                const r = migrateStatusline({ mode, apply: true, env: envFor(home) });
                assert.equal(r.status, 'not_octopus', `${mode}: ${JSON.stringify(statusLine)}`);
            }
            assert.equal(fs.readFileSync(file, 'utf8'), text);
            assert.deepEqual(backups(path.dirname(file)), []);
        }
    }
});

test('a concurrent chmod after backup aborts and keeps the new mode', (t) => {
    const home = tmpHome(t);
    const file = writeSettings(home, SINGLE_LINE, 0o644);
    const hooks = { beforeRename: ({ target }) => fs.chmodSync(target, 0o600) };
    const errs = [];
    assert.equal(main(['--apply'], { env: envFor(home), hooks, out: () => {}, err: (s) => errs.push(s) }), 1);
    assert.match(errs.join(''), /changed while migrating/);
    assert.equal(fs.statSync(file).mode & 0o777, 0o600);
    assert.equal(fs.readFileSync(file, 'utf8'), SINGLE_LINE);
    assert.deepEqual(backups(path.dirname(file)), []);
    assert.deepEqual(strayTemps(path.dirname(file)), []);
});

test('an object statusLine without type "command" is left alone', (t) => {
    for (const command of [STABLE_COMMAND, VERSIONED]) {
        const home = tmpHome(t);
        installResolver(home);
        const text = JSON.stringify({ statusLine: { command } });
        const file = writeSettings(home, text);
        for (const mode of /** @type {const} */ (['band', 'legacy'])) {
            assert.equal(migrateStatusline({ mode, apply: true, env: envFor(home) }).status, 'not_octopus', `${mode}: ${command}`);
        }
        assert.equal(fs.readFileSync(file, 'utf8'), text);
        assert.deepEqual(backups(path.dirname(file)), []);
    }
});

test('a leading UTF-8 BOM survives band and legacy apply', (t) => {
    const BOM = Buffer.from([0xef, 0xbb, 0xbf]);
    const expectedBand = JSON.parse(SINGLE_LINE);
    delete expectedBand.statusLine;
    const cases = [
        ['band', JSON.stringify(expectedBand)],
        ['legacy', SINGLE_LINE.replace(VERSIONED, STABLE_COMMAND)],
    ];
    for (const [mode, expected] of cases) {
        const home = tmpHome(t);
        installResolver(home);
        const file = path.join(home, '.claude', 'settings.json');
        fs.writeFileSync(file, Buffer.concat([BOM, Buffer.from(SINGLE_LINE)]));
        const r = migrateStatusline({ mode: /** @type {'band' | 'legacy'} */ (mode), apply: true, env: envFor(home) });
        assert.equal(r.applied, true, mode);
        assert.deepEqual(fs.readFileSync(file), Buffer.concat([BOM, Buffer.from(expected)]), mode);
        assert.deepEqual(fs.readFileSync(r.backup_path), Buffer.concat([BOM, Buffer.from(SINGLE_LINE)]), mode);
    }
});

test('removing a non-final statusLine keeps the next key indentation verbatim', (t) => {
    const cases = [
        [`{\n  "statusLine": "${STABLE_COMMAND}",\n\t"env": {}\n}\n`, '{\n\t"env": {}\n}\n'],
        [`{\n\t"a": 1,\n  "statusLine": { "type": "command", "command": "${VERSIONED}" } ,\n\t\t"b": 2\n}`, '{\n\t"a": 1,\n\t\t"b": 2\n}'],
        [`{"statusLine":"${STABLE_COMMAND}", "b":2}`, '{ "b":2}'],
    ];
    for (const [input, expected] of cases) {
        const home = tmpHome(t);
        const file = writeSettings(home, input);
        assert.equal(migrateStatusline({ apply: true, env: envFor(home) }).status, 'migrated');
        assert.equal(fs.readFileSync(file, 'utf8'), expected, JSON.stringify(input));
    }
});

/** A PATH holding only the hook's tools plus the named JSON parser, or null if that parser is absent. */
function hookPath(t, parser) {
    const bin = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-slm-bin-'));
    t.after(() => fs.rmSync(bin, { recursive: true, force: true }));
    const tools = ['bash', 'uname', 'dirname', 'basename', 'mkdir', 'mktemp', 'cp', 'chmod', 'mv', 'diff', 'grep', 'rm'];
    if (parser !== 'none') tools.push(parser);
    // macOS mv lacks -T, so jq-only runs need a non-parser exact-rename backend (perl ships on macOS and Linux).
    if (parser === 'jq') tools.push('perl');
    for (const tool of tools) {
        const found = tool === 'node' ? process.execPath : spawnSync('bash', ['-c', `command -v ${tool}`], { encoding: 'utf8' }).stdout.trim();
        if (!found) return null;
        fs.symlinkSync(found, path.join(bin, tool));
    }
    return bin;
}

test('auto-repair checks only the exact top-level statusLine with Node, jq, python3, or none', async (t) => {
    const cases = [
        ['custom HUD with "status": "migrated"', { statusLine: { type: 'command', command: 'myhud', meta: { status: 'migrated' } } }, false],
        ['nested statusLine under an unrelated key', { profiles: { x: { statusLine: { type: 'command', command: STABLE_COMMAND } } } }, false],
        ['nested beside a custom HUD', { env: { statusLine: STABLE_COMMAND }, statusLine: { type: 'command', command: 'myhud' } }, false],
        ['redirection into an Octopus-looking path', { statusLine: { type: 'command', command: 'myhud</tmp/r/hooks/octopus-statusline.sh' } }, false],
        ['multiline top-level Octopus statusLine', { a: { b: '}' }, statusLine: { type: 'command', command: STABLE_COMMAND, padding: 0 } }, true],
        ['space inside a quoted filename', { statusLine: { type: 'command', command: 'bash "/tmp/review/hooks/octopus-statusline.sh custom"' } }, false],
        ['single-quoted filename with a space', { statusLine: "bash '/tmp/review/hooks/octopus-statusline.sh custom'" }, false],
        ['quoted directory with a space', { statusLine: { type: 'command', command: 'bash "/tmp/my dir/hooks/octopus-statusline.sh"' } }, true],
    ];
    for (const parser of ['node', 'jq', 'python3', 'none']) {
        await t.test(parser, (st) => {
            const bin = hookPath(st, parser);
            if (!bin) { st.skip(`${parser} not installed`); return; }
            for (const [name, settings, installs] of cases) {
                const home = tmpHome(st);
                const text = `${JSON.stringify(settings, null, 2)}\n`;
                const file = writeSettings(home, text);
                const res = spawnSync(path.join(bin, 'bash'), [HOOK], {
                    env: { HOME: home, PATH: bin, CLAUDE_PLUGIN_ROOT: ROOT }, encoding: 'utf8', timeout: 10000,
                });
                assert.equal(res.status, 0, `${name}: ${res.stderr}`);
                const expected = installs && parser !== 'none';
                assert.equal(fs.existsSync(path.join(home, '.claude-octopus', 'statusline.sh')), expected, `${parser}: ${name}`);
                assert.equal(fs.readFileSync(file, 'utf8'), text);
            }
        });
    }
});

test('auto-repair refuses a directory at the resolver destination', (t) => {
    const home = tmpHome(t);
    writeSettings(home, JSON.stringify({ statusLine: { type: 'command', command: STABLE_COMMAND } }));
    const dst = path.join(home, '.claude-octopus', 'statusline.sh');
    fs.mkdirSync(dst, { recursive: true });
    const res = spawnSync('bash', [HOOK], { env: envFor(home, { CLAUDE_PLUGIN_ROOT: ROOT }), encoding: 'utf8', timeout: 10000 });
    assert.equal(res.status, 0, res.stderr);
    assert.equal(fs.statSync(dst).isDirectory(), true);
    assert.deepEqual(fs.readdirSync(dst), []);
    assert.deepEqual(fs.readdirSync(path.dirname(dst)), ['statusline.sh']);
});

test('install-deps installs the resolver by temp file and rename, and refuses a directory', (t) => {
    const home = tmpHome(t);
    const octo = path.join(home, '.claude-octopus');
    fs.mkdirSync(octo);
    const dst = path.join(octo, 'statusline.sh');
    const other = path.join(home, 'other.sh');
    fs.writeFileSync(other, 'keep me\n');
    fs.linkSync(other, dst);
    const ino = fs.statSync(dst).ino;
    const run = () => spawnSync('bash', [path.join(ROOT, 'scripts', 'install-deps.sh'), 'install-statusline'], {
        env: envFor(home), encoding: 'utf8', timeout: 20000,
    });
    const res = run();
    assert.equal(res.status, 0, res.stderr);
    assert.equal(fs.readFileSync(dst, 'utf8'), fs.readFileSync(RESOLVER_SRC, 'utf8'));
    assert.notEqual(fs.statSync(dst).ino, ino, 'renamed into place, not written in place');
    assert.equal(fs.statSync(dst).mode & 0o777, 0o755);
    assert.equal(fs.readFileSync(other, 'utf8'), 'keep me\n', 'hard link target untouched');
    assert.deepEqual(fs.readdirSync(octo), ['statusline.sh']);

    fs.rmSync(dst);
    fs.mkdirSync(dst);
    const refused = run();
    assert.notEqual(refused.status, 0);
    assert.match(refused.stderr, /symlink or directory/);
    assert.deepEqual(fs.readdirSync(dst), []);
    assert.deepEqual(fs.readdirSync(octo), ['statusline.sh']);
});

// ── Round 3 review regressions ──────────────────────────────────────────────

const INSTALL_DEPS = path.join(ROOT, 'scripts', 'install-deps.sh');

/** The source of a top-level shell function in a script. */
function shellFunction(file, name) {
    const text = fs.readFileSync(file, 'utf8');
    const start = text.indexOf(`\n${name}() {\n`);
    assert.ok(start >= 0, `${name} in ${file}`);
    return text.slice(start + 1, text.indexOf('\n}\n', start) + 2);
}

function statusTemps(dir) {
    return fs.readdirSync(dir).filter((name) => name.startsWith('.statusline.sh.'));
}

test('the no-Node matcher splits words exactly like invokedOctopusScript', () => {
    const fn = shellFunction(HOOK, 'command_is_octopus');
    const corpus = [
        STABLE_COMMAND, VERSIONED,
        'bash "/tmp/review/hooks/octopus-statusline.sh custom"',
        "bash '/tmp/review/hooks/octopus-statusline.sh custom'",
        'bash "/tmp/my dir/hooks/octopus-statusline.sh"',
        "bash '/tmp/my dir/hooks/octopus-statusline.sh' --x",
        'bash /tmp/my\\ dir/hooks/octopus-statusline.sh',
        'bash "/tmp/a\\"b/hooks/octopus-statusline.sh"',
        'bash "$HOME/.claude-octopus/statusline.sh"',
        'bash ${HOME}/.claude-octopus/statusline.sh',
        '~/.claude-octopus/statusline.sh',
        '"~/.claude-octopus/statusline.sh"',
        '/.claude-octopus/statusline.sh',
        'FOO=1 bash ~/.claude-octopus/statusline.sh',
        '/usr/bin/env FOO=1 bash \'/opt/x/hooks/octopus-statusline.sh\'',
        'env bash /x/hooks/octopus-statusline.sh',
        'hooks/octopus-statusline.sh',
        'bash /x/hooks/octopus-statusline.sh # c',
        'bash /x/hooks/octopus-statusline.sh#c',
        'myhud # ~/.claude-octopus/statusline.sh',
        'bash ~/my.sh ~/.claude-octopus/statusline.sh',
        'bash -c ~/.claude-octopus/statusline.sh',
        'bash ~/.claude-octopus/statusline.sh; echo',
        'bash "~/.claude-octopus/statusline.sh',
        "bash '~/.claude-octopus/statusline.sh",
        'bash "$(echo /x)/hooks/octopus-statusline.sh"',
        'bash "`echo /x`/hooks/octopus-statusline.sh"',
        'bash $(echo ~/.claude-octopus/statusline.sh)',
        'bash /x/hooks/octopus-statusline.sh\\',
        'myhud</tmp/r/hooks/octopus-statusline.sh',
        '(bash /x/hooks/octopus-statusline.sh)',
        '\tbash\t/x/hooks/octopus-statusline.sh\t',
        '', '   ',
    ];
    const script = `${fn}\nfor c in "$@"; do if command_is_octopus "$c"; then echo 1; else echo 0; fi; done`;
    const res = spawnSync('bash', ['-euo', 'pipefail', '-c', script, '_', ...corpus], { encoding: 'utf8', timeout: 10000 });
    assert.equal(res.status, 0, res.stderr);
    const got = res.stdout.trim().split('\n');
    corpus.forEach((c, i) => assert.equal(got[i] === '1', invokedOctopusScript(c) !== null, JSON.stringify(c)));
});

test('octo_rename_exact never moves the temp file into a directory, in every interpreter regime', async (t) => {
    const fn = shellFunction(INSTALL_DEPS, 'octo_rename_exact');
    assert.equal(shellFunction(HOOK, 'octo_rename_exact'), fn, 'installer and hook share one helper');
    for (const tool of ['node', 'python3', 'perl', 'mv']) {
        await t.test(tool, (st) => {
            const bin = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-slm-bin-'));
            st.after(() => fs.rmSync(bin, { recursive: true, force: true }));
            for (const name of ['bash', tool]) {
                const found = name === 'node' ? process.execPath : spawnSync('bash', ['-c', `command -v ${name}`], { encoding: 'utf8' }).stdout.trim();
                if (!found) { st.skip(`${name} not installed`); return; }
                fs.symlinkSync(found, path.join(bin, name));
            }
            const dir = tmpHome(st);
            const rename = (from, to) => spawnSync(
                path.join(bin, 'bash'),
                ['--noprofile', '--norc', '-c', `export PATH="$1"; hash -r\n${fn}\nocto_rename_exact "$2" "$3"`, '_', bin, from, to],
                { env: { PATH: bin, HOME: dir }, encoding: 'utf8', timeout: 10000 },
            );
            const envDiag = () => spawnSync(
                path.join(bin, 'bash'),
                ['--noprofile', '--norc', '-c', 'export PATH="$1"; hash -r; printf "PATH=%s BASH=%s node=%s py=%s perl=%s mv=%s" "$PATH" "$BASH_VERSION" "$(command -v node || echo none)" "$(command -v python3 || echo none)" "$(command -v perl || echo none)" "$(command -v mv || echo none)"', '_', bin],
                { env: { PATH: bin, HOME: dir }, encoding: 'utf8', timeout: 5000 },
            ).stdout;
            const tmp = path.join(dir, '.statusline.sh.x');
            const dst = path.join(dir, 'statusline.sh');

            fs.writeFileSync(tmp, 'new\n');
            fs.mkdirSync(dst);
            assert.notEqual(rename(tmp, dst).status, 0, 'directory at the destination fails');
            assert.deepEqual(fs.readdirSync(dst), [], 'nothing placed inside the directory');
            assert.equal(fs.readFileSync(tmp, 'utf8'), 'new\n');

            fs.rmdirSync(dst);
            const target = path.join(dir, 'target');
            fs.writeFileSync(target, 'keep\n');
            fs.symlinkSync(target, dst);

            let mvSupportsT = true;
            if (tool === 'mv') {
                const pSrc = path.join(dir, '.probe-src');
                const pDst = path.join(dir, '.probe-dst');
                fs.writeFileSync(pSrc, 'x');
                const probe = spawnSync(path.join(bin, 'mv'), ['-T', '-f', pSrc, pDst], { encoding: 'utf8', timeout: 5000 });
                mvSupportsT = probe.status === 0;
                fs.rmSync(pSrc, { force: true });
                fs.rmSync(pDst, { force: true });
            }

            if (mvSupportsT) {
                assert.equal(rename(tmp, dst).status, 0);
                assert.equal(fs.lstatSync(dst).isSymbolicLink(), false, 'symlink replaced, not followed');
                assert.equal(fs.readFileSync(dst, 'utf8'), 'new\n');
                assert.equal(fs.readFileSync(target, 'utf8'), 'keep\n');
                assert.equal(fs.existsSync(tmp), false);
            } else {
                const res = rename(tmp, dst);
                assert.notEqual(res.status, 0, `mv without -T refuses safely (${envDiag()} stderr=${res.stderr})`);
                assert.equal(fs.lstatSync(dst).isSymbolicLink(), true, 'symlink left untouched');
                assert.equal(fs.readFileSync(target, 'utf8'), 'keep\n');
                assert.equal(fs.readFileSync(tmp, 'utf8'), 'new\n');
            }
        });
    }

    await t.test('bsd-mv without -T refuses safely', (st) => {
        const bin = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-slm-bsdmv-'));
        st.after(() => fs.rmSync(bin, { recursive: true, force: true }));
        const bashPath = spawnSync('bash', ['-c', 'command -v bash'], { encoding: 'utf8' }).stdout.trim();
        fs.symlinkSync(bashPath, path.join(bin, 'bash'));
        fs.writeFileSync(
            path.join(bin, 'mv'),
            '#!/bin/sh\nfor arg in "$@"; do\n  case "$arg" in\n    -T) echo "mv: illegal option -- T" >&2; exit 64 ;;\n  esac\ndone\nexit 0\n',
            { mode: 0o755 },
        );
        const dir = tmpHome(st);
        const rename = (from, to) => spawnSync(
            path.join(bin, 'bash'),
            ['--noprofile', '--norc', '-c', `export PATH="$1"; hash -r\n${fn}\nocto_rename_exact "$2" "$3"`, '_', bin, from, to],
            { env: { PATH: bin, HOME: dir }, encoding: 'utf8', timeout: 10000 },
        );
        const envDiag = () => spawnSync(
            path.join(bin, 'bash'),
            ['--noprofile', '--norc', '-c', 'export PATH="$1"; hash -r; printf "PATH=%s BASH=%s node=%s py=%s perl=%s mv=%s" "$PATH" "$BASH_VERSION" "$(command -v node || echo none)" "$(command -v python3 || echo none)" "$(command -v perl || echo none)" "$(command -v mv || echo none)"', '_', bin],
            { env: { PATH: bin, HOME: dir }, encoding: 'utf8', timeout: 5000 },
        ).stdout;
        const tmp = path.join(dir, '.statusline.sh.x');
        const dst = path.join(dir, 'statusline.sh');

        fs.writeFileSync(tmp, 'new\n');
        fs.mkdirSync(dst);
        assert.notEqual(rename(tmp, dst).status, 0);
        assert.deepEqual(fs.readdirSync(dst), []);
        assert.equal(fs.readFileSync(tmp, 'utf8'), 'new\n');

        fs.rmdirSync(dst);
        const target = path.join(dir, 'target');
        fs.writeFileSync(target, 'keep\n');
        fs.symlinkSync(target, dst);
        const res = rename(tmp, dst);
        assert.notEqual(res.status, 0, `bsd-mv without -T refuses safely (${envDiag()} stderr=${res.stderr})`);
        assert.equal(fs.lstatSync(dst).isSymbolicLink(), true);
        assert.equal(fs.readFileSync(target, 'utf8'), 'keep\n');
        assert.equal(fs.readFileSync(tmp, 'utf8'), 'new\n');
    });
});

/** A PATH whose `node` runs `action` before a `node -e` rename, then (for plant) the real node. */
function renameStubPath(t, action) {
    const bin = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-slm-stub-'));
    t.after(() => fs.rmSync(bin, { recursive: true, force: true }));
    const body = action === 'fail'
        ? 'if [ "$1" = -e ]; then exit 1; fi'
        : 'if [ "$1" = -e ]; then for last; do :; done; rm -f "$last"; mkdir "$last"; fi';
    fs.writeFileSync(path.join(bin, 'node'), `#!/bin/sh\n${body}\nexec ${JSON.stringify(process.execPath)} "$@"\n`, { mode: 0o755 });
    return `${bin}:${process.env.PATH}`;
}

test('a failed or raced final rename leaves no temp file and nothing inside a planted directory', async (t) => {
    for (const action of ['fail', 'plant']) {
        await t.test(`install-deps ${action}`, (st) => {
            const home = tmpHome(st);
            const octo = path.join(home, '.claude-octopus');
            const res = spawnSync('bash', [INSTALL_DEPS, 'install-statusline'], {
                env: envFor(home, { PATH: renameStubPath(st, action) }), encoding: 'utf8', timeout: 20000,
            });
            assert.notEqual(res.status, 0);
            assert.match(res.stderr, /could not rename/);
            assert.deepEqual(statusTemps(octo), []);
            const dst = path.join(octo, 'statusline.sh');
            if (action === 'plant') assert.deepEqual(fs.readdirSync(dst), []);
            else assert.equal(fs.existsSync(dst), false);
        });
        await t.test(`auto-repair ${action}`, (st) => {
            const home = tmpHome(st);
            installResolver(home);
            const octo = path.join(home, '.claude-octopus');
            const res = spawnSync('bash', [HOOK], {
                env: envFor(home, { CLAUDE_PLUGIN_ROOT: ROOT, PATH: renameStubPath(st, action) }), encoding: 'utf8', timeout: 10000,
            });
            assert.notEqual(res.status, 0);
            assert.deepEqual(statusTemps(octo), []);
            const dst = path.join(octo, 'statusline.sh');
            if (action === 'plant') assert.deepEqual(fs.readdirSync(dst), []);
            else assert.equal(fs.readFileSync(dst, 'utf8'), STUB_RESOLVER, 'stale resolver kept');
        });
    }
});

test('legacy repair preserves command-local env assignments, env prefixes, and trailing args', (t) => {
    const cases = [
        [
            'OCTOPUS_REMOTE_STATUSLINE=off bash /home/u/.claude/plugins/cache/nyldn-plugins/octo/1.0/hooks/octopus-statusline.sh',
            'OCTOPUS_REMOTE_STATUSLINE=off bash ~/.claude-octopus/statusline.sh',
        ],
        [
            'env OCTOPUS_REMOTE_STATUSLINE="off" FOO=bar bash /home/u/.claude/plugins/cache/nyldn-plugins/octo/1.0/hooks/octopus-statusline.sh',
            'env OCTOPUS_REMOTE_STATUSLINE="off" FOO=bar bash ~/.claude-octopus/statusline.sh',
        ],
        [
            'OCTOPUS_REMOTE_STATUSLINE=off /home/u/.claude/plugins/cache/nyldn-plugins/octo/1.0/hooks/octopus-statusline.sh --compact',
            'OCTOPUS_REMOTE_STATUSLINE=off bash ~/.claude-octopus/statusline.sh --compact',
        ],
        [
            'FOO=a\\  bash /home/u/.claude/plugins/cache/nyldn-plugins/octo/1.0/hooks/octopus-statusline.sh',
            'FOO=a\\  bash ~/.claude-octopus/statusline.sh',
        ],
    ];
    for (const [beforeCmd, expectedCmd] of cases) {
        const home = tmpHome(t);
        installResolver(home);
        const file = writeSettings(home, JSON.stringify({ statusLine: { type: 'command', command: beforeCmd, padding: 0 } }));
        const first = migrateStatusline({ mode: 'legacy', apply: true, env: envFor(home) });
        assert.equal(first.status, 'repaired');
        assert.equal(JSON.parse(fs.readFileSync(file, 'utf8')).statusLine.command, expectedCmd);
        const second = migrateStatusline({ mode: 'legacy', apply: true, env: envFor(home) });
        assert.equal(second.status, 'already_migrated');
        assert.equal(second.changed, false);
    }
});

test('statusline-resolver locates custom marketplace slugs and CLAUDE_CONFIG_DIR caches end to end', async (t) => {
    await t.test('non-default marketplace slug in default ~/.claude cache', (st) => {
        const home = tmpHome(st);
        const script = path.join(home, '.claude', 'plugins', 'cache', 'other-market', 'octo', '1.0', 'hooks', 'octopus-statusline.sh');
        fs.mkdirSync(path.dirname(script), { recursive: true });
        fs.writeFileSync(script, '#!/usr/bin/env bash\necho "other-market-1.0:$*"\n', { mode: 0o755 });
        const settings = writeSettings(home, JSON.stringify({
            statusLine: { type: 'command', command: `OCTOPUS_TAG=ok bash ${script} --brief` },
        }));
        const install = spawnSync('bash', [INSTALL_DEPS, 'install-statusline'], {
            env: envFor(home), encoding: 'utf8', timeout: 20000,
        });
        assert.equal(install.status, 0, install.stderr);
        const repaired = JSON.parse(fs.readFileSync(settings, 'utf8')).statusLine.command;
        assert.equal(repaired, 'OCTOPUS_TAG=ok bash ~/.claude-octopus/statusline.sh --brief');
        const run = spawnSync('bash', ['-c', repaired], { env: envFor(home), encoding: 'utf8', timeout: 10000 });
        assert.equal(run.status, 0, run.stderr);
        assert.equal(run.stdout.trim(), 'other-market-1.0:--brief');
    });

    await t.test('custom CLAUDE_CONFIG_DIR with non-default marketplace slug', (st) => {
        const home = tmpHome(st);
        const cfgDir = path.join(home, 'custom-claude');
        const script = path.join(cfgDir, 'plugins', 'cache', 'corp-market', 'octo', '2.1.0', 'hooks', 'octopus-statusline.sh');
        fs.mkdirSync(path.dirname(script), { recursive: true });
        fs.writeFileSync(script, '#!/usr/bin/env bash\necho "corp-2.1.0"\n', { mode: 0o755 });
        // Also plant a newer empty directory to confirm resolver skips incomplete versions.
        fs.mkdirSync(path.join(cfgDir, 'plugins', 'cache', 'corp-market', 'octo', '2.2.0'), { recursive: true });
        const settings = path.join(cfgDir, 'settings.json');
        fs.writeFileSync(settings, JSON.stringify({ statusLine: `bash ${script}` }));
        const env = envFor(home, { CLAUDE_CONFIG_DIR: cfgDir });
        const install = spawnSync('bash', [INSTALL_DEPS, 'install-statusline'], {
            env, encoding: 'utf8', timeout: 20000,
        });
        assert.equal(install.status, 0, install.stderr);
        const repaired = JSON.parse(fs.readFileSync(settings, 'utf8')).statusLine;
        assert.equal(repaired, STABLE_COMMAND);
        const run = spawnSync('bash', ['-c', repaired], { env, encoding: 'utf8', timeout: 10000 });
        assert.equal(run.status, 0, run.stderr);
        assert.equal(run.stdout.trim(), 'corp-2.1.0');
    });

    await t.test('tilde-prefixed CLAUDE_CONFIG_DIR resolves custom cache instead of default ~/.claude', (st) => {
        const home = tmpHome(st);
        const defaultScript = path.join(home, '.claude', 'plugins', 'cache', 'nyldn-plugins', 'octo', '9.0.0', 'hooks', 'octopus-statusline.sh');
        fs.mkdirSync(path.dirname(defaultScript), { recursive: true });
        fs.writeFileSync(defaultScript, '#!/usr/bin/env bash\necho "default-9.0.0"\n', { mode: 0o755 });
        const customScript = path.join(home, 'custom-tilde', 'plugins', 'cache', 'other-market', 'octo', '1.0.0', 'hooks', 'octopus-statusline.sh');
        fs.mkdirSync(path.dirname(customScript), { recursive: true });
        fs.writeFileSync(customScript, '#!/usr/bin/env bash\necho "tilde-custom-1.0.0"\n', { mode: 0o755 });
        const resolver = path.join(home, '.claude-octopus', 'statusline.sh');
        fs.mkdirSync(path.dirname(resolver), { recursive: true });
        fs.copyFileSync(RESOLVER_SRC, resolver);
        const run = spawnSync('bash', [resolver], {
            env: envFor(home, { CLAUDE_CONFIG_DIR: '~/custom-tilde' }), encoding: 'utf8', timeout: 10000,
        });
        assert.equal(run.status, 0, run.stderr);
        assert.equal(run.stdout.trim(), 'tilde-custom-1.0.0');
    });
});

/** Minimal PATH for install-deps.sh without node or live provider/network CLIs (keeps perl for macOS exact-rename). */
function checkPath(t) {
    const bin = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-slm-check-'));
    t.after(() => fs.rmSync(bin, { recursive: true, force: true }));
    const tools = [
        'bash', 'sh', 'uname', 'dirname', 'basename', 'mkdir', 'mktemp', 'cp',
        'chmod', 'mv', 'rm', 'grep', 'wc', 'tr', 'cat', 'head', 'sed', 'awk',
        'cut', 'sort', 'perl', 'env',
    ];
    for (const tool of tools) {
        const found = spawnSync('bash', ['-c', `command -v ${tool}`], { encoding: 'utf8' }).stdout.trim();
        if (found) fs.symlinkSync(found, path.join(bin, tool));
    }
    return bin;
}

test('legacy repair refuses an outdated v1 resolver until install-deps refreshes it', (t) => {
    const home = tmpHome(t);
    const oldResolver = '#!/usr/bin/env bash\nBASE="$HOME/.claude/plugins/cache/nyldn-plugins/octo"\n';
    installResolver(home, oldResolver);
    const customCmd = `bash ${path.join(home, '.claude', 'plugins', 'cache', 'corp-market', 'octo', '1.0.0', 'hooks', 'octopus-statusline.sh')}`;
    const original = JSON.stringify({ statusLine: { type: 'command', command: customCmd } });
    const file = writeSettings(home, original);

    assert.throws(
        () => migrateStatusline({ mode: 'legacy', apply: true, env: envFor(home) }),
        { code: 'resolver_outdated' },
    );
    assert.equal(fs.readFileSync(file, 'utf8'), original, 'settings left unchanged');
    assert.deepEqual(backups(path.dirname(file)), []);

    const checkBefore = spawnSync('bash', [INSTALL_DEPS, 'check'], {
        env: envFor(home, { PATH: checkPath(t) }), encoding: 'utf8', timeout: 20000,
    });
    assert.match(checkBefore.stdout, /Statusline resolver is outdated/);

    const install = spawnSync('bash', [INSTALL_DEPS, 'install-statusline'], {
        env: envFor(home), encoding: 'utf8', timeout: 20000,
    });
    assert.equal(install.status, 0, install.stderr);
    assert.equal(JSON.parse(fs.readFileSync(file, 'utf8')).statusLine.command, STABLE_COMMAND);
    assert.match(
        fs.readFileSync(path.join(home, '.claude-octopus', 'statusline.sh'), 'utf8'),
        /octopus-statusline-resolver-version:\s*2/,
    );
});

test('tilde-prefixed CLAUDE_CONFIG_DIR works consistently across CLI, installer, check, and auto-repair', (t) => {
    const home = tmpHome(t);
    const otherCwd = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-slm-cwd-'));
    t.after(() => fs.rmSync(otherCwd, { recursive: true, force: true }));
    const minimalPath = checkPath(t);

    const cfgDir = path.join(home, 'custom-tilde');
    fs.mkdirSync(cfgDir, { recursive: true });
    const settings = path.join(cfgDir, 'settings.json');
    const customScript = path.join(cfgDir, 'plugins', 'cache', 'corp-market', 'octo', '1.2.3', 'hooks', 'octopus-statusline.sh');
    fs.mkdirSync(path.dirname(customScript), { recursive: true });
    fs.writeFileSync(customScript, '#!/usr/bin/env bash\necho "tilde-e2e-1.2.3"\n', { mode: 0o755 });
    const env = envFor(home, { CLAUDE_CONFIG_DIR: '~/custom-tilde' });

    assert.equal(resolveSettingsPath(null, env), path.join(cfgDir, 'settings.json'));
    assert.equal(resolveSettingsPath(null, envFor(home, { CLAUDE_CONFIG_DIR: '~' })), path.join(home, 'settings.json'));

    fs.writeFileSync(settings, JSON.stringify({ statusLine: `bash ${customScript}` }));

    const checkRes = spawnSync('bash', [INSTALL_DEPS, 'check'], {
        env: envFor(home, { CLAUDE_CONFIG_DIR: '~/custom-tilde', PATH: minimalPath }),
        cwd: otherCwd, encoding: 'utf8', timeout: 20000,
    });
    assert.match(checkRes.stdout, /settings\.json has versioned statusline path/);

    const repairRes = spawnSync('bash', [HOOK], {
        env: envFor(home, { CLAUDE_CONFIG_DIR: '~/custom-tilde', CLAUDE_PLUGIN_ROOT: ROOT }),
        cwd: otherCwd, encoding: 'utf8', timeout: 10000,
    });
    assert.equal(repairRes.status, 0, repairRes.stderr);
    assert.equal(
        fs.readFileSync(path.join(home, '.claude-octopus', 'statusline.sh'), 'utf8'),
        fs.readFileSync(RESOLVER_SRC, 'utf8'),
    );

    const noNodeInstall = spawnSync('bash', [INSTALL_DEPS, 'install-statusline'], {
        env: envFor(home, { CLAUDE_CONFIG_DIR: '~/custom-tilde', PATH: minimalPath }),
        cwd: otherCwd, encoding: 'utf8', timeout: 20000,
    });
    assert.equal(noNodeInstall.status, 0, noNodeInstall.stderr);
    assert.match(noNodeInstall.stdout, /settings\.json may have a versioned statusline path/);

    const installRes = spawnSync('bash', [INSTALL_DEPS, 'install-statusline'], {
        env, cwd: otherCwd, encoding: 'utf8', timeout: 20000,
    });
    assert.equal(installRes.status, 0, installRes.stderr);
    assert.equal(JSON.parse(fs.readFileSync(settings, 'utf8')).statusLine, STABLE_COMMAND);

    const runRes = spawnSync('bash', ['-c', STABLE_COMMAND], {
        env, cwd: otherCwd, encoding: 'utf8', timeout: 10000,
    });
    assert.equal(runRes.status, 0, runRes.stderr);
    assert.equal(runRes.stdout.trim(), 'tilde-e2e-1.2.3');

    // When HOME is unset, tilde-prefixed CLAUDE_CONFIG_DIR stays literal like Bash.
    assert.equal(
        resolveSettingsPath(null, { CLAUDE_CONFIG_DIR: '~/custom-tilde' }),
        path.resolve('~/custom-tilde', 'settings.json'),
    );
});

test('legacy repair refuses FIFO and symlink-to-FIFO resolvers without blocking, and matches check parity', (t) => {
    const minimalPath = checkPath(t);
    for (const kind of ['fifo', 'symlink-fifo']) {
        const home = tmpHome(t);
        const octo = path.join(home, '.claude-octopus');
        fs.mkdirSync(octo, { recursive: true });
        const dst = path.join(octo, 'statusline.sh');
        const fifoPath = kind === 'fifo' ? dst : path.join(home, 'named.pipe');
        const mk = spawnSync('mkfifo', [fifoPath], { encoding: 'utf8' });
        assert.equal(mk.status, 0, mk.stderr);
        if (kind === 'symlink-fifo') fs.symlinkSync(fifoPath, dst);
        const original = JSON.stringify({ statusLine: VERSIONED });
        const file = writeSettings(home, original);
        assert.throws(
            () => migrateStatusline({ mode: 'legacy', apply: true, env: envFor(home) }),
            { code: 'resolver_missing' },
        );
        assert.equal(fs.readFileSync(file, 'utf8'), original);
    }

    const cases = [
        ['leading-zero version 02', '#!/bin/bash\n# octopus-statusline-resolver-version: 02\n'],
        ['unsafe integer version', '#!/bin/bash\n# octopus-statusline-resolver-version: 999999999999999999999\n'],
        ['oversize 256 KiB + 1 byte', `#!/bin/bash\n# octopus-statusline-resolver-version: 2\n${'#'.repeat(256 * 1024)}\n`],
        ['CRLF-terminated version header', '#!/bin/bash\r\n# octopus-statusline-resolver-version: 2\r\n'],
    ];
    for (const [label, body] of cases) {
        const home = tmpHome(t);
        installResolver(home, body);
        writeSettings(home, JSON.stringify({ statusLine: VERSIONED }));
        assert.throws(
            () => migrateStatusline({ mode: 'legacy', apply: true, env: envFor(home) }),
            { code: 'resolver_outdated' },
            label,
        );
        const check = spawnSync('bash', [INSTALL_DEPS, 'check'], {
            env: envFor(home, { PATH: minimalPath }), encoding: 'utf8', timeout: 20000,
        });
        assert.match(check.stdout, /Statusline resolver is outdated/, label);
    }
});
