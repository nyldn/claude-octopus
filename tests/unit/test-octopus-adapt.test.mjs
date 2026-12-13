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
    HOST_ALIASES,
    inspectHostAdapter,
    normalizeHostId,
    renderRuleBlock,
    resolveContainedTargetPath,
    spliceRuleBlock,
} from '../../scripts/adapt.mjs';
import { loadAdapterRegistry } from '../../scripts/generate-compatibility-table.mjs';

const ROOT = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));
const OCTOPUS_BIN = path.join(ROOT, 'bin', 'octopus');
const HOST_RUNTIME = path.join(ROOT, 'scripts', 'lib', 'host-runtime.sh');

function cleanEnv(extra = {}) {
    const env = { ...process.env };
    for (const key of Object.keys(env)) {
        if (
            key.startsWith('CLAUDE_') ||
            key.startsWith('CODEX_') ||
            key.startsWith('DROID_') ||
            key.startsWith('OCTOPUS_') ||
            key.startsWith('CURSOR_') ||
            key === 'CLAUDECODE' ||
            key === 'OPENCODE' ||
            key === 'COPILOT_CLI' ||
            key === 'GEMINI_CLI' ||
            key === 'QWEN_CODE' ||
            key === 'WINDSURF_SESSION' ||
            key === 'ANTIGRAVITY_AGENT' ||
            key === 'GOOSE_SESSION_ID' ||
            key === 'AMP_THREAD_ID' ||
            key === 'ZED_TERM'
        ) {
            delete env[key];
        }
    }
    return { ...env, ...extra };
}

test('octopus root resolves canonical physical root including through symlinks and rejects bad flags', () => {
    const res = spawnSync(OCTOPUS_BIN, ['root'], { env: cleanEnv(), encoding: 'utf8', timeout: 5000 });
    assert.equal(res.status, 0, `octopus root failed: ${res.stderr}`);
    assert.equal(res.stdout.trim(), fs.realpathSync(ROOT));

    const helpRes = spawnSync(OCTOPUS_BIN, ['root', '--help'], { env: cleanEnv(), encoding: 'utf8', timeout: 5000 });
    assert.equal(helpRes.status, 0);
    assert.ok(helpRes.stdout.includes('Usage: octopus root'));

    const badRes = spawnSync(OCTOPUS_BIN, ['root', '--bogus'], { env: cleanEnv(), encoding: 'utf8', timeout: 5000 });
    assert.equal(badRes.status, 2);

    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-root-link-'));
    try {
        const binLink = path.join(scratch, 'octopus');
        fs.symlinkSync(OCTOPUS_BIN, binLink);
        const linkRes = spawnSync(binLink, ['root'], { env: cleanEnv(), encoding: 'utf8', timeout: 5000 });
        assert.equal(linkRes.status, 0, `symlinked octopus root failed: ${linkRes.stderr}`);
        assert.equal(linkRes.stdout.trim(), fs.realpathSync(ROOT));

        // OCTOPUS_PLUGIN_ROOT override takes precedence when valid.
        const fakeRoot = path.join(scratch, 'override-root');
        fs.mkdirSync(path.join(fakeRoot, 'config'), { recursive: true });
        fs.writeFileSync(path.join(fakeRoot, 'config', 'adapters.json'), '{}');
        const overrideRes = spawnSync(OCTOPUS_BIN, ['root'], {
            env: cleanEnv({ OCTOPUS_PLUGIN_ROOT: fakeRoot }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(overrideRes.status, 0);
        assert.equal(overrideRes.stdout.trim(), fs.realpathSync(fakeRoot));
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});

test('host-runtime.sh octo_normalize_host_id and octo_detect_adapter_host stay in parity with adapt.mjs while keeping octo_detect_host_runtime intact', () => {
    const registry = loadAdapterRegistry(ROOT);
    for (const adapter of registry.adapters) {
        assert.equal(normalizeHostId(adapter.id), adapter.id);
    }

    // Verify every alias in HOST_ALIASES matches octo_normalize_host_id in Bash.
    const aliasPairs = Object.entries(HOST_ALIASES);
    const bashCheck = spawnSync('bash', ['-c', `
        set -euo pipefail
        source "$1"
        shift
        while [[ $# -gt 0 ]]; do
            raw="$1"; expected="$2"; shift 2
            got="$(octo_normalize_host_id "$raw")"
            [[ "$got" == "$expected" ]] || { echo "MISMATCH $raw: got=$got expected=$expected" >&2; exit 1; }
        done
        if octo_normalize_host_id "not-a-real-host" >/dev/null 2>&1; then
            echo "UNEXPECTED PASS for invalid host" >&2
            exit 1
        fi
    `, '_', HOST_RUNTIME, ...aliasPairs.flat()], { env: cleanEnv(), encoding: 'utf8', timeout: 5000 });
    assert.equal(bashCheck.status, 0, `host-runtime alias parity failed: ${bashCheck.stderr}`);

    // Verify octo_detect_adapter_host maps Claude/Codex/Tier 2/Tier 3 env markers while octo_detect_host_runtime stays legacy-compatible.
    const cases = [
        [{ CLAUDE_PLUGIN_ROOT: ROOT }, 'claude', 'claude-code'],
        [{ CODEX_THREAD_ID: 't-1', CLAUDE_PLUGIN_ROOT: ROOT }, 'codex', 'codex'],
        [{ DROID_PLUGIN_ROOT: ROOT }, 'factory', 'factory'],
        [{ CURSOR_PLUGIN_ROOT: ROOT }, 'standalone', 'cursor'],
        [{ OPENCODE: '1' }, 'standalone', 'opencode'],
        [{ WINDSURF_SESSION: 'w1' }, 'standalone', 'windsurf'],
        [{}, 'standalone', 'standalone'],
    ];
    for (const [envVars, wantLegacy, wantAdapter] of cases) {
        const probe = spawnSync('bash', ['-c', 'source "$1"; printf "%s\\t%s\\n" "$(octo_detect_host_runtime)" "$(octo_detect_adapter_host)"', '_', HOST_RUNTIME], {
            env: cleanEnv(envVars),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(probe.status, 0, probe.stderr);
        const [gotLegacy, gotAdapter] = probe.stdout.trim().split('\t');
        assert.equal(gotLegacy, wantLegacy, `legacy detector mismatch for ${JSON.stringify(envVars)}`);
        assert.equal(gotAdapter, wantAdapter, `adapter detector mismatch for ${JSON.stringify(envVars)}`);
    }
});

test('octopus adapt handles --list, --help, argument validation, and Tier 1/2 inspection without writing files', () => {
    const helpRes = spawnSync(OCTOPUS_BIN, ['adapt', '--help'], { env: cleanEnv(), encoding: 'utf8', timeout: 5000 });
    assert.equal(helpRes.status, 0);
    assert.ok(helpRes.stdout.includes('Usage: octopus adapt'));

    const listRes = spawnSync(OCTOPUS_BIN, ['adapt', '--list', '--json'], { env: cleanEnv(), encoding: 'utf8', timeout: 5000 });
    assert.equal(listRes.status, 0, listRes.stderr);
    const listData = JSON.parse(listRes.stdout);
    assert.equal(listData.adapters.length, 19);

    assert.equal(spawnSync(OCTOPUS_BIN, ['adapt'], { env: cleanEnv(), encoding: 'utf8' }).status, 2);
    assert.equal(spawnSync(OCTOPUS_BIN, ['adapt', 'unknown-host'], { env: cleanEnv(), encoding: 'utf8' }).status, 2);
    assert.equal(spawnSync(OCTOPUS_BIN, ['adapt', 'windsurf', '--project', '--user'], { env: cleanEnv(), encoding: 'utf8' }).status, 2);
    assert.equal(spawnSync(OCTOPUS_BIN, ['adapt', 'windsurf', '--bad-flag'], { env: cleanEnv(), encoding: 'utf8' }).status, 2);

    // Tier 1 (alias claude -> claude-code) and Tier 2 (alias copilot -> copilot-cli) inspect cleanly without writing.
    const claudeRes = spawnSync(OCTOPUS_BIN, ['adapt', 'claude', '--dry-run', '--json'], { env: cleanEnv(), encoding: 'utf8', timeout: 5000 });
    assert.equal(claudeRes.status, 0, claudeRes.stderr);
    const claudeJson = JSON.parse(claudeRes.stdout);
    assert.equal(claudeJson.host, 'claude-code');
    assert.equal(claudeJson.tier, 1);
    assert.equal(claudeJson.written, false);
    assert.equal(claudeJson.bundled_hooks, true);

    const copilotRes = spawnSync(OCTOPUS_BIN, ['adapt', 'copilot', '--json'], { env: cleanEnv(), encoding: 'utf8', timeout: 5000 });
    assert.equal(copilotRes.status, 0, copilotRes.stderr);
    const copilotJson = JSON.parse(copilotRes.stdout);
    assert.equal(copilotJson.host, 'copilot-cli');
    assert.equal(copilotJson.tier, 2);
    assert.equal(copilotJson.bundled_hooks, false);
    assert.equal(copilotJson.written, false);
});

test('octopus adapt Tier 3 supports --dry-run, idempotent marker writes, mode preservation, --user errors, and symlink rejection', () => {
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-adapt-t3-'));
    try {
        const projDir = path.join(scratch, 'project');
        const homeDir = path.join(scratch, 'home');
        const outsideDir = path.join(scratch, 'outside');
        fs.mkdirSync(projDir, { recursive: true });
        fs.mkdirSync(homeDir, { recursive: true });
        fs.mkdirSync(outsideDir, { recursive: true });

        // 1. --dry-run creates nothing on disk.
        const rulesPath = path.join(projDir, '.windsurf', 'rules', 'octopus.md');
        const dryRes = spawnSync(OCTOPUS_BIN, ['adapt', 'windsurf', '--project', '--dry-run', `--target-dir=${projDir}`, '--json'], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(dryRes.status, 0, dryRes.stderr);
        const dryJson = JSON.parse(dryRes.stdout);
        assert.equal(dryJson.host, 'windsurf');
        assert.equal(dryJson.dry_run, true);
        assert.equal(dryJson.written, false);
        assert.equal(dryJson.action, 'create');
        assert.equal(fs.existsSync(rulesPath), false, '--dry-run must not write files');

        // 2. Live write preserves existing user prose, CRLF, and restrictive 0600 permissions, and is idempotent.
        fs.mkdirSync(path.dirname(rulesPath), { recursive: true });
        fs.writeFileSync(rulesPath, '# Local project rules\r\nKeep this note.\r\n', { encoding: 'utf8', mode: 0o600 });
        if (process.platform !== 'win32') {
            fs.chmodSync(rulesPath, 0o600);
        }

        const write1 = spawnSync(OCTOPUS_BIN, ['adapt', 'windsurf', '--project', '--target-dir', projDir, '--json'], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(write1.status, 0, write1.stderr);
        const j1 = JSON.parse(write1.stdout);
        assert.equal(j1.written, true);
        assert.equal(j1.action, 'update');
        const after1 = fs.readFileSync(rulesPath, 'utf8');
        assert.ok(after1.startsWith('# Local project rules\r\nKeep this note.\r\n\r\n' + ADAPTER_BEGIN_MARKER + '\r\n'));
        assert.ok(after1.includes(fs.realpathSync(ROOT)));
        assert.ok(!after1.includes('<OCTOPUS_ROOT>'));
        assert.ok(after1.endsWith(ADAPTER_END_MARKER + '\r\n'));
        if (process.platform !== 'win32') {
            assert.equal(fs.statSync(rulesPath).mode & 0o777, 0o600, 'must preserve restrictive 0600 mode');
        }

        // Repeat run is a byte-identical no-op (unchanged, written: false).
        const write2 = spawnSync(OCTOPUS_BIN, ['adapt', 'windsurf', '--project', '--target-dir', projDir, '--json'], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(write2.status, 0, write2.stderr);
        const j2 = JSON.parse(write2.stdout);
        assert.equal(j2.written, false);
        assert.equal(j2.action, 'unchanged');
        assert.equal(fs.readFileSync(rulesPath, 'utf8'), after1);

        // 3. --user writes under HOME when supported (antigravity) and fails cleanly when user target is null (jules).
        const userOk = spawnSync(OCTOPUS_BIN, ['adapt', 'agy', '--user', '--json'], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(userOk.status, 0, userOk.stderr);
        const jUser = JSON.parse(userOk.stdout);
        assert.equal(jUser.host, 'antigravity');
        assert.equal(jUser.written, true);
        assert.equal(jUser.target_path, path.join(fs.realpathSync(homeDir), '.gemini', 'antigravity', 'rules', 'octopus.md'));
        assert.ok(fs.existsSync(jUser.target_path));

        const userUnsupported = spawnSync(OCTOPUS_BIN, ['adapt', 'jules', '--user'], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(userUnsupported.status, 1);
        assert.ok(userUnsupported.stderr.includes('does not support --user'));

        // 4. Symlink escaping project directory (direct or multi-hop broken parent chain) and
        //    non-file targets are rejected without touching outside targets.
        const escapedFile = path.join(outsideDir, 'secret.md');
        fs.writeFileSync(escapedFile, 'DO NOT TOUCH\n');
        fs.symlinkSync(escapedFile, path.join(projDir, '.goosehints'));
        const symRes = spawnSync(OCTOPUS_BIN, ['adapt', 'goose', '--project', '--target-dir', projDir], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(symRes.status, 1);
        assert.equal(fs.readFileSync(escapedFile, 'utf8'), 'DO NOT TOUCH\n');

        // Broken 2-hop parent symlink chain escaping projDir is also rejected.
        fs.symlinkSync(path.join(outsideDir, 'nonexistent-dir'), path.join(projDir, '.hop2'));
        fs.symlinkSync('.hop2', path.join(projDir, '.clinerules'));
        const hopRes = spawnSync(OCTOPUS_BIN, ['adapt', 'cline', '--project', '--target-dir', projDir], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(hopRes.status, 1);
        assert.equal(fs.existsSync(path.join(outsideDir, 'nonexistent-dir')), false);

        // Non-file target (directory at target path) fails cleanly with exit 1.
        fs.mkdirSync(path.join(projDir, '.rules'), { recursive: true });
        const dirRes = spawnSync(OCTOPUS_BIN, ['adapt', 'zed', '--project', '--target-dir', projDir], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(dirRes.status, 1);
        assert.ok(dirRes.stderr.includes('not a regular file'));

        // 5. Special dollar replacement sequences in root path are preserved literally.
        const dollarBlock = renderRuleBlock('Run <OCTOPUS_ROOT>/scripts/orchestrate.sh', '/opt/$&/$$/octo');
        assert.ok(dollarBlock.includes('/opt/$&/$$/octo/scripts/orchestrate.sh'));

        // 6. Malformed duplicate markers fail closed.
        assert.throws(() => spliceRuleBlock(`${ADAPTER_BEGIN_MARKER}\na\n${ADAPTER_BEGIN_MARKER}\n${ADAPTER_END_MARKER}\n`, dollarBlock));
        assert.throws(() => resolveContainedTargetPath(projDir, '../outside/secret.md'));
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});

test('octopus doctor --host <h> emits valid Doctor 2.0 JSON (schema_version 10.0) across tiers and rejects unknown hosts', () => {
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-doc-host-'));
    try {
        const homeDir = path.join(scratch, 'home');
        const projDir = path.join(scratch, 'project');
        fs.mkdirSync(homeDir, { recursive: true });
        fs.mkdirSync(projDir, { recursive: true });

        for (const [rawHost, expectedHost] of [
            ['claude', 'claude-code'],
            ['codex', 'codex'],
            ['cursor', 'cursor'],
            ['copilot', 'copilot-cli'],
            ['windsurf', 'windsurf'],
        ]) {
            const res = spawnSync(OCTOPUS_BIN, ['doctor', '--host', rawHost, '--json'], {
                cwd: projDir,
                env: cleanEnv({ HOME: homeDir }),
                encoding: 'utf8',
                timeout: 15000,
            });
            assert.equal(res.status, 0, `doctor --host ${rawHost} failed (rc=${res.status}): stderr=${res.stderr} stdout=${res.stdout}`);
            const parsed = JSON.parse(res.stdout);
            assert.equal(parsed.schema_version, '10.0');
            assert.equal(parsed.summary.failures, 0, `unexpected failures for ${rawHost}: ${res.stdout}`);
            const regCheck = parsed.results.find((r) => r.name === 'host-adapter-registry');
            assert.ok(regCheck && regCheck.message.includes(`(${expectedHost})`), `missing registry check for ${expectedHost}: ${res.stdout}`);
        }

        // After adapting windsurf in projDir, doctor --host windsurf reports host-adapter-rule as pass.
        const adaptRes = spawnSync(OCTOPUS_BIN, ['adapt', 'windsurf', '--project', '--target-dir', projDir], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(adaptRes.status, 0, adaptRes.stderr);
        const docAfter = spawnSync(OCTOPUS_BIN, ['doctor', '--host=windsurf', '--json'], {
            cwd: projDir,
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 15000,
        });
        assert.equal(docAfter.status, 0, docAfter.stderr);
        const parsedAfter = JSON.parse(docAfter.stdout);
        const ruleCheck = parsedAfter.results.find((r) => r.name === 'host-adapter-rule');
        assert.equal(ruleCheck?.status, 'pass', `expected adapted rule pass, got: ${docAfter.stdout}`);

        // Malformed markers fail closed in doctor --host instead of falsely passing.
        fs.writeFileSync(
            path.join(projDir, '.windsurf', 'rules', 'octopus.md'),
            `${ADAPTER_END_MARKER}\nbad\n${ADAPTER_BEGIN_MARKER}\n`,
        );
        const docMalformed = spawnSync(OCTOPUS_BIN, ['doctor', '--host=windsurf', '--json'], {
            cwd: projDir,
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 15000,
        });
        assert.equal(docMalformed.status, 1, `expected exit 1 on malformed marker failure: ${docMalformed.stdout}`);
        const parsedMalformed = JSON.parse(docMalformed.stdout);
        assert.equal(parsedMalformed.summary.failures, 1);
        const malformedCheck = parsedMalformed.results.find((r) => r.name === 'host-adapter-rule');
        assert.equal(malformedCheck?.status, 'fail', `expected malformed marker fail, got: ${docMalformed.stdout}`);

        // Unknown host and missing value exit 2.
        const badHost = spawnSync(OCTOPUS_BIN, ['doctor', '--host', 'not-a-host'], {
            cwd: projDir,
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(badHost.status, 2);
        const missingHost = spawnSync(OCTOPUS_BIN, ['doctor', '--host'], {
            cwd: projDir,
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(missingHost.status, 2);

        // Direct API check sanity.
        const direct = inspectHostAdapter(ROOT, 'codex', { projectDir: projDir, homeDir });
        assert.equal(direct.host, 'codex');
        assert.ok(direct.checks.every((c) => c.status !== 'fail'));
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});
