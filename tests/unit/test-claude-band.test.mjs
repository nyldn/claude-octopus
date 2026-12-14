import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const ROOT = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));
const REGISTER = path.join(ROOT, 'hooks', 'band', 'register.tsx');
const TYPES = path.join(ROOT, 'hooks', 'band', 'types.d.ts');
const PLUGIN_TEST = path.join(ROOT, 'tests', 'fixtures', 'claude-band', 'band.test.tsx');
const VALIDATOR = path.join(ROOT, 'scripts', 'validate-plugin-assembly.py');
const readJson = rel => JSON.parse(fs.readFileSync(path.join(ROOT, rel), 'utf8'));
const source = fs.readFileSync(REGISTER, 'utf8');

function tmp(t) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-claude-band-'));
    t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
    return dir;
}

function write(file, content) {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, typeof content === 'string' ? content : JSON.stringify(content));
}

test('Claude manifest wires the band module and its types contract', () => {
    const claude = readJson('.claude-plugin/plugin.json');
    assert.deepEqual(claude.hooks, ['./hooks/claude-hooks.json', './hooks/claude-band.json']);
    assert.equal(claude.types, './hooks/band/types.d.ts');
    for (const key of ['band', 'modules']) assert.ok(!Object.hasOwn(claude, key), key);
    assert.deepEqual(readJson('hooks/claude-band.json'), { modules: ['./band/register.tsx'] });
    for (const file of [REGISTER, TYPES]) assert.ok(fs.lstatSync(file).isFile(), file);
    assert.match(fs.readFileSync(TYPES, 'utf8'), /interface PluginState\s*\{\s*octo:\s*\{\s*band: BandState \| null\s*\}/);
    assert.ok(readJson('package.json').files.includes('hooks/'));
    for (const rel of ['.codex-plugin/plugin.json', '.cursor-plugin/plugin.json', 'adapters/factory/.factory-plugin/plugin.json',
        '.github/plugin/plugin.json', 'adapters/devin/.devin-plugin/plugin.json', 'adapters/gemini/gemini-extension.json']) {
        const manifest = readJson(rel);
        for (const key of ['hooks', 'modules', 'types', 'band']) assert.ok(!Object.hasOwn(manifest, key), `${rel} ${key}`);
    }
});

test('register.tsx keeps every $ helper at top level and reads only band-state', () => {
    const start = source.indexOf('export const register: Register = (on, options) => {');
    assert.ok(start > 0, 'register must be the last top-level export');
    const body = source.slice(start);
    // Hooks passed to on(...) are the only functions taking $ inside register.
    assert.doesNotMatch(body, /(?:const|let|var)\s+\w+\s*=\s*(?:async\s*)?(?:function\s*)?\(\s*\$/);
    assert.doesNotMatch(body, /function\s+\w+\s*\(\s*\$/);
    for (const helper of ['loadBandState', 'refreshBand']) {
        assert.match(source.slice(0, start), new RegExp(`^async function ${helper}\\(\\$: EngineInterface`, 'm'));
    }
    assert.match(source, /\[`\$\{root\}\$\{sep\}bin\/octopus`, 'band-state', '--json'\]/);
    assert.equal((source.match(/\$\.process\.run\(/g) ?? []).length, 1, 'one cache-only child per refresh');
    assert.doesNotMatch(source, /\$\.process\.spawn|\$\.http|import\(/);
    assert.doesNotMatch(source, /[\u2013\u2014]/);
});

function loadHelper(name) {
    // Pull one plain helper out of the TSX and drop its type annotations.
    const match = new RegExp(`^function ${name}\\(options: PluginOptions\\): [^{]+\\{\\n[\\s\\S]*?^\\}$`, 'm').exec(source);
    assert.ok(match, name);
    const js = match[0].replace('(options: PluginOptions)', '(options)').replace(/\): [^{]+\{/, ') {');
    return new Function(`${js}; return ${name}`)();
}

test('register.tsx normalizes band_enabled and providers options', () => {
    const bandEnabled = loadHelper('bandEnabled');
    assert.equal(bandEnabled({}), true);
    assert.equal(bandEnabled({ band_enabled: true }), true);
    assert.equal(bandEnabled({ band_enabled: 'true' }), true);
    assert.equal(bandEnabled({ band_enabled: false }), false);
    assert.equal(bandEnabled({ band_enabled: 'false' }), false);
    assert.equal(bandEnabled({ band_enabled: 'FALSE' }), false);
    assert.equal(bandEnabled({ band_enabled: '0' }), false);
    assert.match(source, /if \(!bandEnabled\(options\)\) return\n/);

    const providerFilter = loadHelper('providerFilter');
    assert.deepEqual(providerFilter({}), []);
    assert.deepEqual(providerFilter({ providers: '' }), []);
    assert.deepEqual(providerFilter({ providers: 'codex,gemini claude' }), ['codex', 'gemini', 'claude']);
    assert.deepEqual(providerFilter({ providers: ['codex', ' gemini '] }), ['codex', 'gemini']);
});

test('register.tsx formats ledger coverage and spend states hermetically', () => {
    const evalHelpers = new Function(`
        const BAR_CELLS = 10;
        const LEDGER_COVERAGES = new Set(['complete', 'absent', 'unavailable']);
        function isObject(value) { return typeof value === 'object' && value !== null && !Array.isArray(value); }
        function isNonNegativeFinite(value) { return typeof value === 'number' && Number.isFinite(value) && value >= 0; }
        ${/function money[\s\S]*?^\}/m.exec(source)[0].replace(/value: number\): string/, 'value)')}
        ${/function spendBar[\s\S]*?^\}/m.exec(source)[0].replace(/spent: number, budget: number\): string/, 'spent, budget)')}
        ${/function spendText[\s\S]*?^\}/m.exec(source)[0].replace(/spend: BandState\['spend'\]\): string/, 'spend)')}
        ${/function parseBandState[\s\S]*?^\}/m.exec(source)[0]
            .replace(/stdout: string\): BandState \| null/, 'stdout)')
            .replace(/let data: unknown/, 'let data')
            .replace(/return data as BandState/, 'return data')}
        return { spendText, parseBandState };
    `);
    const { spendText, parseBandState } = evalHelpers();
    assert.equal(
        spendText({ total_cost_usd: 3.5, budget_usd: 10, budget_status: 'ok', ledger_coverage: 'complete', source: 'usage-session.json.log' }),
        '$3.50 / $10.00 ████░░░░░░',
    );
    assert.equal(
        spendText({ total_cost_usd: 3.5, budget_usd: null, budget_status: 'none', ledger_coverage: 'complete', source: 'usage-session.json.log' }),
        '$3.50 spent',
    );
    assert.equal(
        spendText({ total_cost_usd: 0, budget_usd: 10, budget_status: 'ok', ledger_coverage: 'unavailable', source: null }),
        'spend unavailable / $10.00 [ledger unavailable]',
    );
    assert.equal(
        spendText({ total_cost_usd: 0, budget_usd: null, budget_status: 'none', ledger_coverage: 'unavailable', source: null }),
        'spend unavailable [ledger unavailable]',
    );
    assert.equal(
        spendText({ total_cost_usd: 4.2, budget_usd: 10, budget_status: 'ok', ledger_coverage: 'unavailable', source: 'metrics-session.json' }),
        '$4.20 / $10.00 [ledger unavailable]',
    );
    assert.equal(
        spendText({ total_cost_usd: 4.2, budget_usd: null, budget_status: 'none', ledger_coverage: 'unavailable', source: 'metrics-session.json' }),
        '$4.20 spent [ledger unavailable]',
    );
    const valid = {
        schema_version: 1,
        workflow: { active: false },
        spend: { total_cost_usd: 0, budget_usd: null, budget_status: 'none', ledger_coverage: 'absent', source: null },
        providers: [],
        actions: [],
    };
    assert.ok(parseBandState(JSON.stringify(valid)));
    assert.equal(parseBandState(JSON.stringify({ ...valid, spend: { ...valid.spend, ledger_coverage: 'partial' } })), null);
    assert.equal(parseBandState(JSON.stringify({ ...valid, spend: { ...valid.spend, source: 42 } })), null);
});

function validateManifest(root) {
    const script = `
import importlib.util, json, pathlib, sys
spec = importlib.util.spec_from_file_location("vpa", sys.argv[1])
vpa = importlib.util.module_from_spec(spec); spec.loader.exec_module(vpa)
root = pathlib.Path(sys.argv[2]).resolve(); errors = []
vpa.validate_plugin_manifest(root, errors); vpa.validate_no_foreign_mods(root, errors)
print(json.dumps(errors))`;
    const run = spawnSync('python3', ['-I', '-c', script, VALIDATOR, root], { encoding: 'utf8' });
    assert.equal(run.status, 0, run.stderr);
    return JSON.parse(run.stdout);
}

function modFixture(t, { manifest = {}, band = { modules: ['./band/register.tsx'] } } = {}) {
    const root = tmp(t);
    write(path.join(root, '.claude-plugin/plugin.json'), {
        name: 'fixture', version: '1.0.0', description: 'band fixture',
        hooks: ['./hooks/claude-hooks.json', './hooks/claude-band.json'],
        types: './hooks/band/types.d.ts', ...manifest,
    });
    write(path.join(root, 'hooks/claude-hooks.json'), { hooks: {} });
    write(path.join(root, 'hooks/claude-band.json'), band);
    write(path.join(root, 'hooks/band/register.tsx'), 'export const register = () => {}\n');
    write(path.join(root, 'hooks/band/types.d.ts'), 'export {}\n');
    return root;
}

test('assembly validator accepts the mod wiring and the repository', t => {
    assert.deepEqual(validateManifest(modFixture(t)), []);
    assert.deepEqual(validateManifest(modFixture(t, { manifest: { hooks: './hooks/claude-hooks.json', types: undefined } })), []);
    const run = spawnSync('python3', [VALIDATOR, '--root', ROOT], { encoding: 'utf8' });
    assert.equal(run.status, 0, run.stderr);
});

test('assembly validator rejects unsafe or incomplete mod wiring', t => {
    const cases = [
        ['missing module', { band: { modules: ['./band/missing.tsx'] } }, /does not exist/],
        ['empty modules', { band: { modules: [] } }, /modules must be a non-empty list/],
        ['wrong suffix', { band: { modules: ['./band/register.json'] } }, /module must be a \.\/ relative/],
        ['module traversal', { band: { modules: ['./../band/register.tsx'] } }, /escapes plugin root/],
        ['mixed manifest', { band: { modules: ['./band/register.tsx'], hooks: {} } }, /must not mix modules/],
        ['missing types file', { manifest: { types: './hooks/band/missing.d.ts' } }, /does not exist/],
        ['types traversal', { manifest: { types: './../types.d.ts' } }, /escapes plugin root/],
        ['types not .d.ts', { manifest: { types: './hooks/band/register.tsx' } }, /types must be a \.\/ relative \.d\.ts/],
        ['modules without types', { manifest: { types: undefined } }, /require a types contract/],
        ['missing hook manifest', { manifest: { hooks: ['./hooks/missing.json'] } }, /hook manifest does not exist/],
        ['empty hooks list', { manifest: { hooks: [] } }, /non-empty list/],
    ];
    for (const [name, options, pattern] of cases) {
        const errors = validateManifest(modFixture(t, options));
        assert.ok(errors.some(error => pattern.test(error)), `${name}: ${JSON.stringify(errors)}`);
    }

    // An existing target reached by leaving the root and coming back in is still an escape.
    const escaped = modFixture(t);
    const reentry = `./hooks/../../${path.basename(escaped)}/hooks/claude-band.json`;
    write(path.join(escaped, '.claude-plugin/plugin.json'), {
        ...JSON.parse(fs.readFileSync(path.join(escaped, '.claude-plugin/plugin.json'), 'utf8')),
        hooks: ['./hooks/claude-hooks.json', reentry],
    });
    assert.ok(validateManifest(escaped).some(error => /escapes plugin root/.test(error)));

    const linked = modFixture(t);
    fs.renameSync(path.join(linked, 'hooks/band/register.tsx'), path.join(linked, 'real.tsx'));
    fs.symlinkSync(path.join(linked, 'real.tsx'), path.join(linked, 'hooks/band/register.tsx'));
    assert.ok(validateManifest(linked).some(error => /symlink not allowed/.test(error)));

    const linkedTypes = modFixture(t);
    fs.renameSync(path.join(linkedTypes, 'hooks/band/types.d.ts'), path.join(linkedTypes, 'types.d.ts'));
    fs.symlinkSync(path.join(linkedTypes, 'types.d.ts'), path.join(linkedTypes, 'hooks/band/types.d.ts'));
    assert.ok(validateManifest(linkedTypes).some(error => /symlink not allowed/.test(error)));

    for (const [rel, key] of [['.codex-plugin/plugin.json', 'modules'], ['.cursor-plugin/plugin.json', 'types'],
        ['adapters/gemini/gemini-extension.json', 'band']]) {
        const root = modFixture(t);
        write(path.join(root, rel), { name: 'fixture', [key]: ['./hooks/band/register.tsx'] });
        assert.ok(validateManifest(root).some(error => error.startsWith(`${rel}: non-Claude manifest`) && error.endsWith(key)), rel);
    }

    const dupHooks = modFixture(t);
    write(path.join(dupHooks, '.claude-plugin/plugin.json'), {
        name: 'fixture',
        hooks: ['./hooks/claude-band.json', './hooks/claude-band.json'],
        types: './hooks/band/types.d.ts',
    });
    assert.ok(validateManifest(dupHooks).some(error => /duplicate hook manifest registration/.test(error)));

    const dupModules = modFixture(t);
    write(path.join(dupModules, 'hooks/claude-band.json'), {
        modules: ['./band/register.tsx', './band/register.tsx'],
    });
    assert.ok(validateManifest(dupModules).some(error => /duplicate module registration/.test(error)));
});

if (process.env.OCTOPUS_TEST_CLAUDE_CLI === '1') {
    const CLAUDE = process.env.CLAUDE_BIN || 'claude';

    function isolatedClaude(t, args, cwd) {
        const home = tmp(t);
        const env = Object.fromEntries(Object.entries(process.env)
            .filter(([key]) => !/^(CLAUDE_|CLAUDECODE|OCTOPUS_|OCTO_|ANTHROPIC_)/.test(key)));
        return spawnSync(CLAUDE, args, {
            cwd, encoding: 'utf8', timeout: 180_000,
            env: { ...env, HOME: home, CLAUDE_CONFIG_DIR: path.join(home, '.claude') },
        });
    }

    test('claude plugin validate --strict passes on the staged package (opt-in)', t => {
        const stage = tmp(t);
        for (const entry of [...readJson('package.json').files, 'package.json']) {
            if (fs.existsSync(path.join(ROOT, entry))) {
                fs.cpSync(path.join(ROOT, entry), path.join(stage, entry), { recursive: true, verbatimSymlinks: true });
            }
        }
        const run = isolatedClaude(t, ['plugin', 'validate', '--strict', '--json', stage], stage);
        assert.equal(run.status, 0, run.stdout + run.stderr);
        const report = JSON.parse(run.stdout);
        const files = [report.manifest, ...(report.contents ?? [])];
        assert.equal(report.success, true);
        assert.deepEqual(files.flatMap(file => [...file.errors, ...file.warnings]), []);
        const band = files.find(file => file.file.endsWith('hooks/claude-band.json'));
        assert.ok(band, 'claude-band.json must be validated as a hooks module manifest');
        assert.deepEqual(band.modules.map(module => module.module), ['./band/register.tsx']);
    });

    test('claude plugin test renders, fails safe, and hides offline (opt-in)', t => {
        const plugin = tmp(t);
        // Derive the test manifest directly from the shipped plugin manifest so userConfig stays faithful.
        const shipped = readJson('.claude-plugin/plugin.json');
        assert.ok(shipped.userConfig?.band_enabled, 'shipped plugin.json must declare band_enabled');
        assert.ok(shipped.userConfig?.providers, 'shipped plugin.json must declare providers');
        write(path.join(plugin, '.claude-plugin/plugin.json'), {
            name: shipped.name,
            version: shipped.version,
            description: shipped.description,
            hooks: ['./hooks/claude-band.json'],
            types: shipped.types,
            userConfig: shipped.userConfig,
        });
        fs.cpSync(path.join(ROOT, 'hooks/claude-band.json'), path.join(plugin, 'hooks/claude-band.json'));
        fs.cpSync(path.join(ROOT, 'hooks/band'), path.join(plugin, 'hooks/band'), { recursive: true });
        fs.cpSync(PLUGIN_TEST, path.join(plugin, 'tests/band.test.tsx'));
        const run = isolatedClaude(t, ['plugin', 'test', plugin], plugin);
        const output = run.stdout + run.stderr;
        assert.equal(run.status, 0, output);
        assert.match(output, /\b17 pass\b/);
        assert.match(output, /\b0 fail\b/);
    });
}
