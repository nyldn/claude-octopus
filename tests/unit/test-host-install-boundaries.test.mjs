import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { fileURLToPath } from 'node:url';
import { spawnSync } from 'node:child_process';
import {
    marketplacePlugin, readHostManifests, readHostMarkdown, resolveHostPath,
    validateClaudeHooks, validateHostVersions,
} from '../helpers/host-contract-checks.mjs';

const root = fileURLToPath(new URL('../../', import.meta.url));
const { claude, codex, cursor, factory, factoryMarket, npm } = readHostManifests(root);
const helper = 'tests/helpers/run-node-tests.mjs';

function withTemp(testBody) {
    const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'octopus-node-'));
    try {
        testBody(temp);
    } finally {
        fs.rmSync(temp, { recursive: true, force: true });
    }
}

test('Cursor publishes one structurally valid adapter per command entrypoint', () => {
    assert.equal(cursor.commands, './.cursor-plugin/commands/');
    const commands = resolveHostPath(root, cursor.commands, 'directory');
    resolveHostPath(root, cursor.skills, 'directory');
    resolveHostPath(root, cursor.agents, 'directory');

    const sources = new Map([['octo-doctor.md', 'skills/skill-doctor/SKILL.md']]);
    for (const name of fs.readdirSync(path.join(root, 'commands')).filter(name => name.endsWith('.md'))) {
        sources.set(name === 'octo.md' ? name : 'octo-' + name, 'commands/' + name);
    }
    assert.deepEqual(fs.readdirSync(commands).filter(name => name.endsWith('.md')).sort(),
        [...sources.keys()].sort());
    for (const [name, source] of sources) {
        const adapter = resolveHostPath(root, path.posix.join(cursor.commands, name), 'file');
        assert.equal(readHostMarkdown(adapter).body,
            readHostMarkdown(resolveHostPath(root, source, 'file')).body, name + ' body drifted');
    }
});

test('Codex registers the adapted skills and packaged interface assets', () => {
    assert.equal(codex.skills, './codex-skills/');
    resolveHostPath(root, codex.skills, 'directory');
    for (const asset of [codex.interface.logo, codex.interface.composerIcon]) {
        resolveHostPath(root, asset, 'file');
    }
    const expected = claude.skills.map(entry => {
        assert.ok(entry.startsWith('./skills/'), entry);
        return entry.slice('./skills/'.length);
    }).sort();
    const actual = [];
    function checkSkills(dir) {
        for (const entry of fs.readdirSync(resolveHostPath(root, dir, 'directory'), { withFileTypes: true })) {
            const resource = path.posix.join(dir, entry.name);
            assert.ok(!entry.isSymbolicLink(), resource + ' must ship as a regular entry');
            if (entry.isDirectory()) checkSkills(resource);
            if (entry.name !== 'SKILL.md') continue;
            const { frontmatter } = readHostMarkdown(resolveHostPath(root, resource, 'file'));
            assert.equal(/^name:[ \t]*(.*)$/m.exec(frontmatter)?.[1], path.posix.basename(dir), resource);
            actual.push(dir.slice('codex-skills/'.length));
        }
    }
    checkSkills('codex-skills');
    assert.deepEqual(actual.sort(), expected);
});

test('Factory resolves the marketplace entry to the shipped plugin', () => {
    assert.equal(factory.repository, claude.repository);
    assert.ok(factory.description.trim());
    const listing = marketplacePlugin(factoryMarket, npm.name.split('/').at(-1));
    // Droid installs <plugin>@<marketplace>, so the package name matches its listing.
    assert.equal(factory.name, listing.name);
    assert.equal(listing.repository, factory.repository);
    const pkg = resolveHostPath(root, listing.source, 'directory');
    assert.equal(pkg, fs.realpathSync(path.join(root, 'adapters', 'factory')));
    // Droid ignores manifest component paths and scans fixed folders in the source directory.
    for (const key of ['skills', 'agents', 'commands', 'hooks']) assert.ok(!Object.hasOwn(factory, key), key);
    assert.ok(fs.statSync(path.join(pkg, 'skills', 'flow-spec', 'SKILL.md')).isFile());
    assert.ok(fs.statSync(path.join(pkg, 'commands', 'octo-setup.md')).isFile());
    assert.ok(fs.readdirSync(path.join(pkg, 'droids')).some((name) => /^octo-.+\.md$/.test(name)));
    for (const hook of ['hooks', 'hooks.json']) assert.ok(!fs.existsSync(path.join(pkg, hook)), hook);
});

test('contract validators reject a Codex hook, mismatched version and escaped path', () => {
    assert.throws(() => validateClaudeHooks(root, claude, { ...codex, hooks: {} }), /Codex.*omit hooks/);
    assert.throws(() => validateHostVersions({
        ...readHostManifests(root), codex: { ...codex, version: '0.0.0' },
    }), /codex version must match/);
    assert.throws(() => resolveHostPath(root, '../outside'), /escapes the plugin root/);
});

test('the Bash-free helper lists real Node suites in sorted order from another cwd', () => {
    const expected = fs.readdirSync(path.join(root, 'tests/unit'), { withFileTypes: true })
        .filter(entry => entry.isFile() && entry.name.endsWith('.test.mjs'))
        .map(entry => 'unit/' + entry.name).sort();
    withTemp(temp => {
        const result = spawnSync(process.execPath, [path.join(root, helper), '--list'], {
            cwd: temp, encoding: 'utf8', timeout: 10000,
        });
        assert.ifError(result.error);
        assert.equal(result.status, 0, result.stderr);
        assert.deepEqual(result.stdout.trim().split(/\r?\n/), expected);
    });
});

test('the helper runs via a symlink and propagates a failing fixture exit code', () => {
    withTemp(temp => {
        const fixture = path.join(temp, 'fixture with spaces');
        const link = path.join(temp, 'link with spaces');
        fs.mkdirSync(path.join(fixture, 'tests/helpers'), { recursive: true });
        fs.mkdirSync(path.join(fixture, 'tests/unit'));
        fs.copyFileSync(path.join(root, helper), path.join(fixture, helper));
        fs.symlinkSync(fixture, link, process.platform === 'win32' ? 'junction' : 'dir');

        const good = 'a fixture.test.mjs';
        const bad = 'z fixture.test.mjs';
        fs.writeFileSync(path.join(fixture, 'tests/unit', good),
            "import test from 'node:test'; test('fixture passes', () => {});\n");
        fs.writeFileSync(path.join(fixture, 'tests/unit', bad),
            "import test from 'node:test'; test('fixture fails', () => { throw new Error('fixture failure'); });\n");

        const run = (...args) => {
            const result = spawnSync(process.execPath, [path.join(link, helper), ...args], {
                cwd: temp, encoding: 'utf8', timeout: 10000,
            });
            assert.ifError(result.error);
            return result;
        };
        const listed = run('--list');
        assert.equal(listed.status, 0, listed.stderr);
        assert.deepEqual(listed.stdout.trim().split(/\r?\n/), ['unit/' + good, 'unit/' + bad]);
        const passed = run('unit/' + good);
        assert.equal(passed.status, 0, passed.stdout + passed.stderr);
        assert.match(passed.stdout, /fixture passes/);
        const failed = run(bad);
        assert.equal(failed.status, 1, failed.stdout + failed.stderr);
        assert.match(failed.stdout, /fixture failure/);
        assert.deepEqual(fs.readdirSync(temp).sort(), ['fixture with spaces', 'link with spaces']);
        assert.deepEqual(fs.readdirSync(path.join(fixture, 'tests/unit')).sort(), [good, bad]);
    });
});
