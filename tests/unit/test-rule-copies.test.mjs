import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import {
    ADAPTER_BEGIN_MARKER,
    ADAPTER_END_MARKER,
    inspectHostAdapter,
    main as adaptMain,
    renderRuleBlock,
    resolveTier3TargetPath,
    spliceRuleBlock,
} from '../../scripts/adapt.mjs';
import { loadAdapterRegistry, validateAdapterRegistry } from '../../scripts/generate-compatibility-table.mjs';

const ROOT = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));
const OCTOPUS_BIN = path.join(ROOT, 'bin', 'octopus');

const EXPECTED_TIER3_HOSTS = [
    { id: 'windsurf', project: '.windsurf/rules/octopus.md', user: null, xdg: false, precedence: undefined },
    { id: 'cline', project: '.clinerules/octopus.md', user: null, xdg: false, precedence: undefined },
    { id: 'antigravity', project: 'GEMINI.md', user: '~/.gemini/GEMINI.md', xdg: false, precedence: undefined },
    { id: 'goose', project: '.goosehints', user: '~/.config/goose/.goosehints', xdg: true, precedence: undefined },
    { id: 'kiro', project: '.kiro/steering/octopus.md', user: '~/.kiro/steering/octopus.md', xdg: false, precedence: undefined },
    {
        id: 'zed',
        project: '.rules',
        user: null,
        xdg: false,
        precedence: [
            '.rules',
            '.cursorrules',
            '.windsurfrules',
            '.clinerules',
            '.github/copilot-instructions.md',
            'AGENT.md',
            'AGENTS.md',
            'CLAUDE.md',
            'GEMINI.md',
        ],
    },
    { id: 'amp', project: 'AGENTS.md', user: '~/.config/amp/AGENTS.md', xdg: true, precedence: undefined },
    {
        id: 'junie',
        project: '.junie/guidelines.md',
        user: null,
        xdg: false,
        precedence: ['.junie/AGENTS.md', 'AGENTS.md', '.junie/guidelines.md'],
    },
    { id: 'jules', project: 'AGENTS.md', user: null, xdg: false, precedence: undefined },
];

/**
 * Build a clean environment isolated from ambient HOME/XDG/plugin overrides.
 * @param {Record<string, string | undefined>} extra
 * @returns {NodeJS.ProcessEnv}
 */
function cleanEnv(extra = {}) {
    const env = { ...process.env };
    for (const key of [
        'CLAUDE_PLUGIN_ROOT',
        'CODEX_PLUGIN_ROOT',
        'OCTOPUS_PLUGIN_ROOT',
        'OCTOPUS_PROJECT_DIR',
        'OCTOPUS_STATE_PROJECT_ROOT',
        'XDG_CONFIG_HOME',
    ]) {
        delete env[key];
    }
    return { ...env, ...extra };
}

/**
 * Run adapt.mjs in-process with captured stdout/stderr for fast coverage across all 9 hosts.
 * @param {string[]} argv
 * @param {{ cwd: string, homeDir: string, env?: NodeJS.ProcessEnv }} io
 */
function runAdaptInProcess(argv, io) {
    let stdout = '';
    let stderr = '';
    const status = adaptMain(argv, {
        cwd: io.cwd,
        homeDir: io.homeDir,
        env: io.env || cleanEnv({ HOME: io.homeDir }),
        stdout: (chunk) => { stdout += chunk; },
        stderr: (chunk) => { stderr += chunk; },
    });
    return { status, stdout, stderr };
}

test('all 9 Tier 3 hosts are implemented as static hook-free marker-block adapters in config/adapters.json', () => {
    const registry = loadAdapterRegistry(ROOT);
    assert.doesNotThrow(() => validateAdapterRegistry(ROOT, registry));

    const tier3 = registry.adapters.filter((a) => a.tier === 3);
    assert.deepEqual(
        tier3.map((a) => a.id),
        EXPECTED_TIER3_HOSTS.map((h) => h.id),
        'Tier 3 adapter order and host roster must match the 9 rule-file hosts',
    );

    for (const spec of EXPECTED_TIER3_HOSTS) {
        const entry = tier3.find((a) => a.id === spec.id);
        assert.ok(entry, `missing Tier 3 adapter: ${spec.id}`);
        assert.equal(entry.implemented, true, `${spec.id} must be marked implemented=true`);
        assert.equal(entry.status, 'static', `${spec.id} must have status=static (never verified or planned)`);
        assert.equal(entry.integration_mode, 'rule-file', `${spec.id} must use integration_mode=rule-file`);
        assert.equal(entry.bundled_hooks, false, `${spec.id} must not bundle hooks`);
        assert.equal(entry.hooks_manifest, null, `${spec.id} must set hooks_manifest=null`);
        assert.deepEqual(entry.manifest_paths, [], `${spec.id} must not ship static manifest files`);
        assert.equal(entry.context_file, 'portable/OCTOPUS.md', `${spec.id} must source portable/OCTOPUS.md`);
        const expectedRuleTarget = {
            project: spec.project,
            ...(spec.precedence ? { precedence: spec.precedence } : {}),
            user: spec.user,
            format: 'marker-block',
        };
        assert.deepEqual(entry.rule_target, expectedRuleTarget);
    }

    const listRun = runAdaptInProcess(['--list'], { cwd: ROOT, homeDir: os.tmpdir() });
    assert.equal(listRun.status, 0, listRun.stderr);
    for (const spec of EXPECTED_TIER3_HOSTS) {
        assert.match(listRun.stdout, new RegExp(`- ${spec.id}\\s+.*\\[static\\]`), `--list must show ${spec.id} as [static]`);
    }
});

test('all 9 Tier 3 hosts support idempotent project create, stale warning, refresh update, and dry-run isolation', () => {
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-tier3-proj-'));
    const realRoot = fs.realpathSync(ROOT);
    try {
        for (const spec of EXPECTED_TIER3_HOSTS) {
            const projDir = path.join(scratch, `proj-${spec.id}`);
            const homeDir = path.join(scratch, `home-${spec.id}`);
            fs.mkdirSync(projDir, { recursive: true });
            fs.mkdirSync(homeDir, { recursive: true });
            const env = cleanEnv({ HOME: homeDir });
            const expectedTarget = path.join(fs.realpathSync(projDir), ...spec.project.split('/'));

            // Initial doctor reports info before installation.
            const beforeDoc = inspectHostAdapter(ROOT, spec.id, { projectDir: projDir, homeDir, env });
            const beforeRule = beforeDoc.checks.find((c) => c.name === 'host-adapter-rule');
            assert.equal(beforeRule?.status, 'info', `${spec.id}: expected info before adapt`);

            // Dry-run reports create without creating parent directories or files.
            const dryRes = runAdaptInProcess([spec.id, '--project', '--dry-run', '--json'], { cwd: projDir, homeDir, env });
            assert.equal(dryRes.status, 0, `${spec.id} dry-run failed: ${dryRes.stderr}`);
            const dryJson = JSON.parse(dryRes.stdout);
            assert.equal(dryJson.host, spec.id);
            assert.equal(dryJson.tier, 3);
            assert.equal(dryJson.status, 'static');
            assert.equal(dryJson.bundled_hooks, false);
            assert.equal(dryJson.action, 'create');
            assert.equal(dryJson.written, false);
            assert.equal(dryJson.target_path, expectedTarget);
            assert.equal(fs.existsSync(expectedTarget), false, `${spec.id} dry-run must not create target file`);

            // Create writes marker-delimited rule file with resolved Octopus root and zero symlinks.
            const createRes = runAdaptInProcess([spec.id, '--project', '--json'], { cwd: projDir, homeDir, env });
            assert.equal(createRes.status, 0, `${spec.id} create failed: ${createRes.stderr}`);
            const createJson = JSON.parse(createRes.stdout);
            assert.equal(createJson.action, 'create');
            assert.equal(createJson.written, true);
            assert.equal(createJson.target_path, expectedTarget);
            assert.equal(fs.lstatSync(expectedTarget).isFile(), true, `${spec.id} target must be a regular file`);
            assert.equal(fs.lstatSync(expectedTarget).isSymbolicLink(), false, `${spec.id} target must never be a symlink`);

            const firstContent = fs.readFileSync(expectedTarget, 'utf8');
            assert.ok(firstContent.startsWith(`${ADAPTER_BEGIN_MARKER}\n`), `${spec.id} must start with begin marker`);
            assert.ok(firstContent.endsWith(`${ADAPTER_END_MARKER}\n`), `${spec.id} must end with end marker`);
            assert.ok(firstContent.includes(realRoot), `${spec.id} must substitute resolved Octopus root`);
            assert.equal(firstContent.includes('<OCTOPUS_ROOT>'), false, `${spec.id} must not leave raw <OCTOPUS_ROOT>`);

            // Doctor passes after adapt.
            const passDoc = inspectHostAdapter(ROOT, spec.id, { projectDir: projDir, homeDir, env });
            const passRule = passDoc.checks.find((c) => c.name === 'host-adapter-rule');
            assert.equal(passRule?.status, 'pass', `${spec.id}: doctor must pass after adapt`);

            // Second run is strictly idempotent (unchanged, written=false, byte-identical).
            const secondRes = runAdaptInProcess([spec.id, '--project', '--json'], { cwd: projDir, homeDir, env });
            assert.equal(secondRes.status, 0, `${spec.id} second run failed: ${secondRes.stderr}`);
            const secondJson = JSON.parse(secondRes.stdout);
            assert.equal(secondJson.action, 'unchanged');
            assert.equal(secondJson.written, false);
            assert.equal(fs.readFileSync(expectedTarget, 'utf8'), firstContent);

            // Stale managed block (e.g. old Octopus root) triggers doctor warn, and re-adapt refreshes it.
            const staleContent = `# Team Header\n\n${ADAPTER_BEGIN_MARKER}\nOld path /moved/octopus\n${ADAPTER_END_MARKER}\n\n# Team Footer\n`;
            fs.writeFileSync(expectedTarget, staleContent, 'utf8');
            const staleDoc = inspectHostAdapter(ROOT, spec.id, { projectDir: projDir, homeDir, env });
            const staleRule = staleDoc.checks.find((c) => c.name === 'host-adapter-rule');
            assert.equal(staleRule?.status, 'warn', `${spec.id}: stale managed block must report warn in doctor`);
            assert.match(staleRule?.message || '', /out of date/i);

            const refreshRes = runAdaptInProcess([spec.id, '--project', '--json'], { cwd: projDir, homeDir, env });
            assert.equal(refreshRes.status, 0, `${spec.id} refresh failed: ${refreshRes.stderr}`);
            const refreshJson = JSON.parse(refreshRes.stdout);
            assert.equal(refreshJson.action, 'update');
            assert.equal(refreshJson.written, true);
            const refreshed = fs.readFileSync(expectedTarget, 'utf8');
            assert.ok(refreshed.startsWith('# Team Header\n\n'), `${spec.id}: header prose must survive refresh`);
            assert.ok(refreshed.endsWith('\n# Team Footer\n'), `${spec.id}: footer prose must survive refresh`);
            assert.equal(refreshed.includes('/moved/octopus'), false, `${spec.id}: stale body must be replaced`);

            const refreshedDoc = inspectHostAdapter(ROOT, spec.id, { projectDir: projDir, homeDir, env });
            assert.equal(refreshedDoc.checks.find((c) => c.name === 'host-adapter-rule')?.status, 'pass');
        }
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});

test('Tier 3 --user scope works for Antigravity, Goose, Kiro, and Amp (with verbatim XDG_CONFIG_HOME) and fails closed for project-only hosts', () => {
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-tier3-user-'));
    const registry = loadAdapterRegistry(ROOT);
    try {
        const projDir = path.join(scratch, 'proj');
        const homeDir = path.join(scratch, 'home');
        fs.mkdirSync(projDir, { recursive: true });
        fs.mkdirSync(homeDir, { recursive: true });
        const realHome = fs.realpathSync(homeDir);
        const baseEnv = cleanEnv({ HOME: homeDir });

        // Project-only hosts fail closed on --user without creating any file.
        for (const spec of EXPECTED_TIER3_HOSTS.filter((h) => h.user === null)) {
            const res = runAdaptInProcess([spec.id, '--user', '--json'], { cwd: projDir, homeDir, env: baseEnv });
            assert.equal(res.status, 1, `${spec.id} --user must fail closed`);
            assert.match(res.stderr, /does not support --user scope/i);
        }

        // User-supporting hosts write to HOME targets by default and pass doctor --host.
        for (const spec of EXPECTED_TIER3_HOSTS.filter((h) => h.user !== null)) {
            const rel = spec.user.slice(2);
            const expectedPath = path.join(realHome, ...rel.split('/'));
            const res = runAdaptInProcess([spec.id, '--user', '--json'], { cwd: projDir, homeDir, env: baseEnv });
            assert.equal(res.status, 0, `${spec.id} --user failed: ${res.stderr}`);
            const json = JSON.parse(res.stdout);
            assert.equal(json.scope, 'user');
            assert.equal(json.action, 'create');
            assert.equal(json.written, true);
            assert.equal(json.target_path, expectedPath);
            assert.equal(fs.existsSync(expectedPath), true);

            const doc = inspectHostAdapter(ROOT, spec.id, { projectDir: projDir, homeDir, env: baseEnv });
            assert.equal(doc.checks.find((c) => c.name === 'host-adapter-rule')?.status, 'pass');

            // Direct inspectHostAdapter callers injecting HOME via opts.env (without opts.homeDir) must also resolve user targets.
            const docFromEnvOnly = inspectHostAdapter(ROOT, spec.id, { projectDir: projDir, env: baseEnv });
            assert.equal(
                docFromEnvOnly.checks.find((c) => c.name === 'host-adapter-rule')?.status,
                'pass',
                `${spec.id}: inspectHostAdapter must honor opts.env.HOME when opts.homeDir is omitted`,
            );

            // Stale user rule file warns even when project rule file is freshly adapted.
            const projRes = runAdaptInProcess([spec.id, '--project', '--json'], { cwd: projDir, homeDir, env: baseEnv });
            assert.equal(projRes.status, 0, projRes.stderr);
            fs.writeFileSync(expectedPath, `${ADAPTER_BEGIN_MARKER}\nold user block\n${ADAPTER_END_MARKER}\n`, 'utf8');
            const staleUserDoc = inspectHostAdapter(ROOT, spec.id, { projectDir: projDir, homeDir, env: baseEnv });
            const staleRule = staleUserDoc.checks.find((c) => c.name === 'host-adapter-rule');
            assert.equal(staleRule?.status, 'warn', `${spec.id}: stale user rule must warn even when project rule is valid`);
            assert.match(staleRule?.message || '', /user rule file is out of date/i);
            fs.rmSync(path.join(projDir, ...spec.project.split('/')), { force: true });
            fs.rmSync(expectedPath, { force: true });
        }

        // Absolute XDG_CONFIG_HOME (including trailing space) overrides ~/.config/ for goose and amp,
        // while antigravity and kiro stay under HOME, and non-absolute values fall back to HOME/.config/.
        const xdgDir = path.join(scratch, 'xdg-space ');
        fs.mkdirSync(xdgDir, { recursive: true });
        const realXdg = fs.realpathSync(xdgDir);
        const xdgEnv = cleanEnv({ HOME: homeDir, XDG_CONFIG_HOME: xdgDir });

        for (const spec of EXPECTED_TIER3_HOSTS.filter((h) => h.xdg)) {
            const xdgRel = spec.user.slice('~/.config/'.length);
            const expectedXdgPath = path.join(realXdg, ...xdgRel.split('/'));
            const homeFallbackPath = path.join(realHome, ...spec.user.slice(2).split('/'));
            const adapter = registry.adapters.find((a) => a.id === spec.id);
            assert.equal(resolveTier3TargetPath(adapter, 'user', projDir, homeDir, xdgEnv), expectedXdgPath);

            const writeRes = runAdaptInProcess([spec.id, '--user', '--json'], { cwd: projDir, homeDir, env: xdgEnv });
            assert.equal(writeRes.status, 0, writeRes.stderr);
            assert.equal(JSON.parse(writeRes.stdout).target_path, expectedXdgPath);
            assert.equal(fs.existsSync(expectedXdgPath), true);
            assert.equal(fs.existsSync(homeFallbackPath), false, `${spec.id} must not write under HOME/.config when XDG_CONFIG_HOME is set`);

            const docXdg = inspectHostAdapter(ROOT, spec.id, { projectDir: projDir, homeDir, env: xdgEnv });
            assert.equal(docXdg.checks.find((c) => c.name === 'host-adapter-rule')?.status, 'pass');

            // Relative and leading-space XDG_CONFIG_HOME values must be ignored per XDG spec.
            for (const badXdg of ['relative/xdg', ` ${xdgDir}`]) {
                const badEnv = cleanEnv({ HOME: homeDir, XDG_CONFIG_HOME: badXdg });
                const dryRes = runAdaptInProcess([spec.id, '--user', '--dry-run', '--json'], { cwd: projDir, homeDir, env: badEnv });
                assert.equal(dryRes.status, 0, dryRes.stderr);
                assert.equal(JSON.parse(dryRes.stdout).target_path, homeFallbackPath);
            }
        }

        // Antigravity and Kiro are not ~/.config/ paths and must ignore XDG_CONFIG_HOME.
        for (const nonXdgId of ['antigravity', 'kiro']) {
            const spec = EXPECTED_TIER3_HOSTS.find((h) => h.id === nonXdgId);
            const expectedHomePath = path.join(realHome, ...spec.user.slice(2).split('/'));
            const dryRes = runAdaptInProcess([nonXdgId, '--user', '--dry-run', '--json'], { cwd: projDir, homeDir, env: xdgEnv });
            assert.equal(dryRes.status, 0, dryRes.stderr);
            assert.equal(JSON.parse(dryRes.stdout).target_path, expectedHomePath);
        }
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});

test('shared AGENTS.md across Amp and Jules preserves user prose, CRLF, BOM, and mode, and rejects malformed markers', () => {
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-tier3-shared-'));
    try {
        const projDir = path.join(scratch, 'proj');
        const homeDir = path.join(scratch, 'home');
        fs.mkdirSync(projDir, { recursive: true });
        fs.mkdirSync(homeDir, { recursive: true });
        const env = cleanEnv({ HOME: homeDir });
        const agentsPath = path.join(projDir, 'AGENTS.md');

        // Pre-existing CRLF AGENTS.md with UTF-8 BOM and restrictive permissions.
        const initialBytes = Buffer.concat([
            Buffer.from([0xef, 0xbb, 0xbf]),
            Buffer.from('# Repo Rules\r\n\r\nKeep commits small.\r\n', 'utf8'),
        ]);
        fs.writeFileSync(agentsPath, initialBytes);
        if (process.platform !== 'win32') {
            fs.chmodSync(agentsPath, 0o600);
        }

        // Amp adapts AGENTS.md via real CLI bin/octopus, preserving BOM, CRLF, and user prose.
        const ampCli = spawnSync(OCTOPUS_BIN, ['adapt', 'amp', '--project', '--json'], {
            cwd: projDir,
            env,
            encoding: 'utf8',
            timeout: 10000,
        });
        assert.equal(ampCli.status, 0, ampCli.stderr);
        assert.equal(JSON.parse(ampCli.stdout).action, 'update');

        const afterAmpBuf = fs.readFileSync(agentsPath);
        assert.deepEqual([...afterAmpBuf.subarray(0, 3)], [0xef, 0xbb, 0xbf], 'UTF-8 BOM must be preserved');
        const afterAmpText = afterAmpBuf.subarray(3).toString('utf8');
        assert.ok(afterAmpText.startsWith('# Repo Rules\r\n\r\nKeep commits small.\r\n\r\n'));
        assert.equal(/(?:^|[^\r])\n/.test(afterAmpText), false, 'CRLF-only file must not acquire bare LF endings');
        if (process.platform !== 'win32') {
            assert.equal(fs.statSync(agentsPath).mode & 0o777, 0o600, 'restrictive mode 0600 must be preserved');
        }

        // Jules shares AGENTS.md and sees the existing managed block as unchanged.
        const julesRes = runAdaptInProcess(['jules', '--project', '--json'], { cwd: projDir, homeDir, env });
        assert.equal(julesRes.status, 0, julesRes.stderr);
        assert.equal(JSON.parse(julesRes.stdout).action, 'unchanged');
        assert.equal(JSON.parse(julesRes.stdout).written, false);
        assert.deepEqual(fs.readFileSync(agentsPath), afterAmpBuf);

        // Both doctor --host amp and doctor --host jules pass via bin/octopus CLI.
        for (const host of ['amp', 'jules']) {
            const docCli = spawnSync(OCTOPUS_BIN, ['doctor', '--host', host, '--json'], {
                cwd: projDir,
                env,
                encoding: 'utf8',
                timeout: 15000,
            });
            assert.equal(docCli.status, 0, `doctor --host ${host}: ${docCli.stderr}`);
            const parsed = JSON.parse(docCli.stdout);
            assert.equal(parsed.results.find((r) => r.name === 'host-adapter-rule')?.status, 'pass');
        }

        // Malformed marker variants fail closed without touching file contents.
        const block = renderRuleBlock(fs.readFileSync(path.join(ROOT, 'portable', 'OCTOPUS.md'), 'utf8'), ROOT);
        const malformedCases = [
            `# Unpaired\n${ADAPTER_BEGIN_MARKER}\nbody\n`,
            `# Reversed\n${ADAPTER_END_MARKER}\n${ADAPTER_BEGIN_MARKER}\n`,
            `# Duplicate\n${ADAPTER_BEGIN_MARKER}\na\n${ADAPTER_END_MARKER}\n${ADAPTER_BEGIN_MARKER}\nb\n${ADAPTER_END_MARKER}\n`,
            `# Inline\nNote: ${ADAPTER_BEGIN_MARKER} inline\n${ADAPTER_END_MARKER}\n`,
            `# Bare CR\r${ADAPTER_BEGIN_MARKER}\rbody\r${ADAPTER_END_MARKER}\r`,
        ];
        for (const bad of malformedCases) {
            assert.throws(() => spliceRuleBlock(bad, block));
            fs.writeFileSync(agentsPath, bad, 'utf8');
            const failRes = runAdaptInProcess(['jules', '--project'], { cwd: projDir, homeDir, env });
            assert.equal(failRes.status, 1, 'malformed markers must fail closed');
            assert.equal(fs.readFileSync(agentsPath, 'utf8'), bad, 'failed adapt must leave file bytes untouched');
            const failDoc = inspectHostAdapter(ROOT, 'jules', { projectDir: projDir, homeDir, env });
            assert.equal(failDoc.checks.find((c) => c.name === 'host-adapter-rule')?.status, 'fail');
        }
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});

test('Zed and Junie follow host instruction precedence so adapt never shadows team instructions or installs into ignored files', () => {
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-tier3-precedence-'));
    try {
        const homeDir = path.join(scratch, 'home');
        fs.mkdirSync(homeDir, { recursive: true });
        const env = cleanEnv({ HOME: homeDir });

        // 1. Zed with an existing project AGENTS.md (and Cline .clinerules/ dir) appends to AGENTS.md and never creates .rules.
        const zedProj = path.join(scratch, 'zed-existing-agents');
        fs.mkdirSync(path.join(zedProj, '.clinerules'), { recursive: true });
        fs.writeFileSync(path.join(zedProj, '.clinerules', 'octopus.md'), '# Cline rules\n', 'utf8');
        const zedAgents = path.join(zedProj, 'AGENTS.md');
        fs.writeFileSync(zedAgents, '# Team Engineering Rules\n\nAlways write tests.\n', 'utf8');

        const zedRes = runAdaptInProcess(['zed', '--project', '--json'], { cwd: zedProj, homeDir, env });
        assert.equal(zedRes.status, 0, zedRes.stderr);
        const zedJson = JSON.parse(zedRes.stdout);
        assert.equal(zedJson.action, 'update');
        assert.equal(zedJson.target_path, fs.realpathSync(zedAgents));
        assert.equal(fs.existsSync(path.join(zedProj, '.rules')), false, 'adapt zed must not create shadowing .rules when AGENTS.md exists');
        const zedAgentsAfter = fs.readFileSync(zedAgents, 'utf8');
        assert.ok(zedAgentsAfter.startsWith('# Team Engineering Rules\n\nAlways write tests.\n\n'));
        assert.ok(zedAgentsAfter.includes(ADAPTER_BEGIN_MARKER));

        const zedDoc = inspectHostAdapter(ROOT, 'zed', { projectDir: zedProj, homeDir, env });
        assert.equal(zedDoc.checks.find((c) => c.name === 'host-adapter-rule')?.status, 'pass');

        // If a higher-precedence Zed file (.cursorrules) is later added without Octopus, doctor stops reporting pass.
        fs.writeFileSync(path.join(zedProj, '.cursorrules'), '# Cursor team rules\n', 'utf8');
        const zedShadowDoc = inspectHostAdapter(ROOT, 'zed', { projectDir: zedProj, homeDir, env });
        const zedShadowRule = zedShadowDoc.checks.find((c) => c.name === 'host-adapter-rule');
        assert.equal(zedShadowRule?.status, 'info', 'doctor --host zed must inspect the active highest-precedence file');
        assert.match(zedShadowRule?.detail || '', /\.cursorrules/);

        // 2. Junie prefers .junie/AGENTS.md > AGENTS.md > .junie/guidelines.md.
        const junieProj = path.join(scratch, 'junie-agents');
        fs.mkdirSync(junieProj, { recursive: true });
        const junieRootAgents = path.join(junieProj, 'AGENTS.md');
        fs.writeFileSync(junieRootAgents, '# Repo Agent Instructions\n', 'utf8');

        const junieRes = runAdaptInProcess(['junie', '--project', '--json'], { cwd: junieProj, homeDir, env });
        assert.equal(junieRes.status, 0, junieRes.stderr);
        const junieJson = JSON.parse(junieRes.stdout);
        assert.equal(junieJson.action, 'update');
        assert.equal(junieJson.target_path, fs.realpathSync(junieRootAgents));
        assert.equal(
            fs.existsSync(path.join(junieProj, '.junie', 'guidelines.md')),
            false,
            'adapt junie must not write ignored .junie/guidelines.md when AGENTS.md exists',
        );
        const junieDoc = inspectHostAdapter(ROOT, 'junie', { projectDir: junieProj, homeDir, env });
        assert.equal(junieDoc.checks.find((c) => c.name === 'host-adapter-rule')?.status, 'pass');

        // Adding higher-priority .junie/AGENTS.md shifts both doctor and adapt to .junie/AGENTS.md.
        fs.mkdirSync(path.join(junieProj, '.junie'), { recursive: true });
        const junieTopAgents = path.join(junieProj, '.junie', 'AGENTS.md');
        fs.writeFileSync(junieTopAgents, '# Junie Specific Rules\n', 'utf8');
        const junieShadowDoc = inspectHostAdapter(ROOT, 'junie', { projectDir: junieProj, homeDir, env });
        assert.equal(junieShadowDoc.checks.find((c) => c.name === 'host-adapter-rule')?.status, 'info');

        const junieTopRes = runAdaptInProcess(['junie', '--project', '--json'], { cwd: junieProj, homeDir, env });
        assert.equal(junieTopRes.status, 0, junieTopRes.stderr);
        assert.equal(JSON.parse(junieTopRes.stdout).target_path, fs.realpathSync(junieTopAgents));
        const junieTopDoc = inspectHostAdapter(ROOT, 'junie', { projectDir: junieProj, homeDir, env });
        assert.equal(junieTopDoc.checks.find((c) => c.name === 'host-adapter-rule')?.status, 'pass');

        // 3. Regular file at .github (non-directory) does not crash Zed's precedence scan over .github/copilot-instructions.md.
        const zedGithubFileProj = path.join(scratch, 'zed-github-file');
        fs.mkdirSync(zedGithubFileProj, { recursive: true });
        fs.writeFileSync(path.join(zedGithubFileProj, '.github'), 'not-a-dir\n', 'utf8');
        fs.writeFileSync(path.join(zedGithubFileProj, 'AGENTS.md'), '# Agents\n', 'utf8');
        const zedGhRes = runAdaptInProcess(['zed', '--project', '--json'], { cwd: zedGithubFileProj, homeDir, env });
        assert.equal(zedGhRes.status, 0, zedGhRes.stderr);
        assert.equal(JSON.parse(zedGhRes.stdout).target_path, fs.realpathSync(path.join(zedGithubFileProj, 'AGENTS.md')));

        // 4. Doctor stale-project remedy binds --project-dir when OCTOPUS_PROJECT_DIR selects another project.
        const projA = path.join(scratch, 'project A');
        const projB = path.join(scratch, 'project B');
        fs.mkdirSync(path.join(projA, '.windsurf', 'rules'), { recursive: true });
        fs.mkdirSync(projB, { recursive: true });
        fs.writeFileSync(
            path.join(projA, '.windsurf', 'rules', 'octopus.md'),
            `${ADAPTER_BEGIN_MARKER}\nOutdated Octopus rules.\n${ADAPTER_END_MARKER}\n`,
            'utf8',
        );
        const crossDoc = inspectHostAdapter(ROOT, 'windsurf', {
            projectDir: projA,
            cwd: projB,
            homeDir,
            env,
        });
        const crossRule = crossDoc.checks.find((c) => c.name === 'host-adapter-rule');
        assert.equal(crossRule?.status, 'warn');
        assert.ok(
            crossRule?.detail.includes(`--project-dir '${fs.realpathSync(projA)}'`),
            `expected quoted --project-dir for inspected project, got: ${crossRule?.detail}`,
        );
        const cliDoc = spawnSync(OCTOPUS_BIN, ['doctor', '--host', 'windsurf', '--json'], {
            cwd: projB,
            env: cleanEnv({ HOME: homeDir, OCTOPUS_PROJECT_DIR: projA }),
            encoding: 'utf8',
            timeout: 15000,
        });
        assert.equal(cliDoc.status, 0, cliDoc.stderr);
        const cliRule = JSON.parse(cliDoc.stdout).results.find((r) => r.name === 'host-adapter-rule');
        assert.equal(cliRule?.status, 'warn');
        assert.ok(
            cliRule?.detail.includes(`--project-dir '${fs.realpathSync(projA)}'`),
            `expected CLI doctor stale remedy to bind project A, got: ${cliRule?.detail}`,
        );

        // 5. Symlinked parent traversal (`cwd/alias/..` -> `other`) and relative `projectDir` with injected `cwd`
        // both resolve to the single physical target for inspection and remediation.
        const otherRoot = path.join(scratch, 'other-root');
        const otherSub = path.join(otherRoot, 'sub');
        fs.mkdirSync(otherSub, { recursive: true });
        fs.writeFileSync(
            path.join(otherRoot, 'AGENTS.md'),
            `${ADAPTER_BEGIN_MARKER}\nOutdated symlinked project rules.\n${ADAPTER_END_MARKER}\n`,
            'utf8',
        );
        const linkCwd = path.join(scratch, 'link-cwd');
        fs.mkdirSync(linkCwd, { recursive: true });
        fs.symlinkSync(otherSub, path.join(linkCwd, 'alias'));
        const symlinkDoc = inspectHostAdapter(ROOT, 'jules', {
            projectDir: `${linkCwd}${path.sep}alias${path.sep}..`,
            cwd: linkCwd,
            homeDir,
            env,
        });
        const symlinkRule = symlinkDoc.checks.find((c) => c.name === 'host-adapter-rule');
        assert.equal(symlinkRule?.status, 'warn');
        assert.ok(
            symlinkRule?.detail.includes(`--project-dir ${fs.realpathSync(otherRoot)}`),
            `expected symlink-traversed doctor remedy to bind physical otherRoot, got: ${symlinkRule?.detail}`,
        );

        const relParent = path.join(scratch, 'rel-parent');
        const relChild = path.join(relParent, 'child-proj');
        fs.mkdirSync(relChild, { recursive: true });
        fs.writeFileSync(
            path.join(relChild, 'AGENTS.md'),
            `${ADAPTER_BEGIN_MARKER}\nOutdated relative child rules.\n${ADAPTER_END_MARKER}\n`,
            'utf8',
        );
        const relDoc = inspectHostAdapter(ROOT, 'jules', {
            projectDir: 'child-proj',
            cwd: relParent,
            homeDir,
            env,
        });
        const relRule = relDoc.checks.find((c) => c.name === 'host-adapter-rule');
        assert.equal(relRule?.status, 'warn');
        assert.ok(
            relRule?.detail.includes(`--project-dir ${fs.realpathSync(relChild)}`)
                && relRule?.detail.includes(path.join(fs.realpathSync(relChild), 'AGENTS.md')),
            `expected relative projectDir with injected cwd to inspect and bind child-proj, got: ${relRule?.detail}`,
        );

        // Relative injected cwd + relative projectDir must not double-prefix cwd.
        const relCwdFromProcess = path.relative(process.cwd(), relParent);
        const relCwdDoc = inspectHostAdapter(ROOT, 'jules', {
            projectDir: 'child-proj',
            cwd: relCwdFromProcess,
            homeDir,
            env,
        });
        const relCwdRule = relCwdDoc.checks.find((c) => c.name === 'host-adapter-rule');
        assert.equal(relCwdRule?.status, 'warn');
        assert.ok(
            relCwdRule?.detail.includes(`--project-dir ${fs.realpathSync(relChild)}`),
            `expected relative injected cwd to resolve physical child-proj without doubling, got: ${relCwdRule?.detail}`,
        );

        // main(['--doctor-host', ...]) with relative io.cwd must not double-prefix cwd either.
        const relChildFromProcess = path.relative(process.cwd(), relChild);
        const mainRelRes = runAdaptInProcess(['--doctor-host', 'jules', '--json'], {
            cwd: relChildFromProcess,
            homeDir,
            env,
        });
        assert.equal(mainRelRes.status, 0, mainRelRes.stderr);
        const mainRelRule = JSON.parse(mainRelRes.stdout).checks.find((c) => c.name === 'host-adapter-rule');
        assert.equal(mainRelRule?.status, 'warn');
        assert.equal(
            mainRelRule?.detail.includes('--project-dir'),
            false,
            `doctor with matching relative io.cwd should not emit --project-dir: ${mainRelRule?.detail}`,
        );
        assert.ok(
            mainRelRule?.detail.includes(path.join(fs.realpathSync(relChild), 'AGENTS.md')),
            `expected main doctor with relative io.cwd to inspect physical child-proj, got: ${mainRelRule?.detail}`,
        );
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});
