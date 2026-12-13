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
    isEscapingRelative,
    normalizeHostId,
    renderRuleBlock,
    resolveContainedTargetPath,
    resolveNearestRealPath,
    resolveSymlinkTargetPath,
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
            key === 'ZED_TERM' ||
            key === 'XDG_CONFIG_HOME'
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

        // Symlinked bin/ directory (not just a symlinked binary) resolves to real root for root and adapt.
        const dirBinLink = path.join(scratch, 'linked-bin');
        fs.symlinkSync(path.join(ROOT, 'bin'), dirBinLink);
        const dirRootRes = spawnSync(path.join(dirBinLink, 'octopus'), ['root'], { env: cleanEnv(), encoding: 'utf8', timeout: 5000 });
        assert.equal(dirRootRes.status, 0, `symlinked bin dir root failed: ${dirRootRes.stderr}`);
        assert.equal(dirRootRes.stdout.trim(), fs.realpathSync(ROOT));
        const dirAdaptRes = spawnSync(path.join(dirBinLink, 'octopus'), ['adapt', '--list', '--json'], { env: cleanEnv(), encoding: 'utf8', timeout: 5000 });
        assert.equal(dirAdaptRes.status, 0, `symlinked bin dir adapt --list failed: ${dirAdaptRes.stderr}`);
        assert.equal(JSON.parse(dirAdaptRes.stdout).adapters.length, 19);

        // Relative symlink invocation stays immune to CDPATH shadowing a sibling shims dir.
        const cdpathWork = path.join(scratch, 'cdpath-work');
        const cdpathDecoy = path.join(scratch, 'cdpath-decoy');
        fs.mkdirSync(path.join(cdpathWork, 'shims'), { recursive: true });
        fs.mkdirSync(path.join(cdpathDecoy, 'shims'), { recursive: true });
        // Resolve physical paths before computing the relative symlink target so
        // macOS /var -> /private/var tmpdir aliasing does not leave a short `..` chain.
        const cdpathShimsReal = fs.realpathSync(path.join(cdpathWork, 'shims'));
        fs.symlinkSync(path.relative(cdpathShimsReal, fs.realpathSync(OCTOPUS_BIN)), path.join(cdpathShimsReal, 'octopus'));
        const cdpathRes = spawnSync('/bin/sh', ['-c', 'exec shims/octopus root'], {
            cwd: fs.realpathSync(cdpathWork),
            env: cleanEnv({ CDPATH: fs.realpathSync(cdpathDecoy) }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(cdpathRes.status, 0, `CDPATH relative symlink root failed: ${cdpathRes.stderr || cdpathRes.error}`);
        assert.equal(cdpathRes.stdout.trim(), fs.realpathSync(ROOT));

        // Directory-symlinked repo root invoking scripts/adapt.mjs directly also triggers main().
        const repoDirLink = path.join(scratch, 'repo-link');
        fs.symlinkSync(ROOT, repoDirLink);
        const directSymRes = spawnSync(process.execPath, [path.join(repoDirLink, 'scripts', 'adapt.mjs'), '--list', '--json'], {
            env: cleanEnv(),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(directSymRes.status, 0, `symlinked adapt.mjs failed: ${directSymRes.stderr}`);
        assert.equal(JSON.parse(directSymRes.stdout).adapters.length, 19);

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
        [{ CURSOR_PLUGIN_ROOT: ROOT, CODEX_HOME: '/tmp/codex-home' }, 'codex', 'cursor'],
        [{ OPENCODE: '1', CODEX_HOME: '/tmp/codex-home' }, 'codex', 'opencode'],
        [{ OPENCODE: '1' }, 'standalone', 'opencode'],
        [{ CODEX_HOME: '/tmp/codex-home' }, 'codex', 'codex'],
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

        // Broken 2-hop parent symlink chain with missing descendant (.clinerules -> .hop2/sub, .hop2 -> outside/missing)
        // is rejected by both resolveContainedTargetPath and --dry-run / live adapt.
        fs.symlinkSync(path.join(outsideDir, 'nonexistent-dir'), path.join(projDir, '.hop2'));
        fs.symlinkSync('.hop2/sub', path.join(projDir, '.clinerules'));
        assert.throws(() => resolveContainedTargetPath(projDir, '.clinerules/octopus.md'));
        const hopDryRes = spawnSync(OCTOPUS_BIN, ['adapt', 'cline', '--project', '--dry-run', '--target-dir', projDir], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(hopDryRes.status, 1, 'dangling symlink ancestor with missing descendant must fail --dry-run');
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

        // 5. Special dollar/quote/backtick sequences AND literal <OCTOPUS_ROOT> in root path
        //    are rendered shell-safely in one pass without double substitution.
        const trickyRoot = "/opt/$1/$$/`id`/o'brien/a\"b\\c/<OCTOPUS_ROOT>/octo";
        const quotedBlock = renderRuleBlock('bash "<OCTOPUS_ROOT>/scripts/orchestrate.sh" status\nRun <OCTOPUS_ROOT>/scripts/orchestrate.sh', trickyRoot);
        const cmdLine = quotedBlock.split('\n').find((l) => l.startsWith('bash '));
        assert.ok(cmdLine, 'expected bash command line in rendered block');
        const evalRes = spawnSync('bash', ['-c', `set -- WRONG_ARG\nprintf '%s' ${cmdLine.slice('bash '.length, -' status'.length)}`], {
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(evalRes.status, 0, evalRes.stderr);
        assert.equal(evalRes.stdout, `${trickyRoot}/scripts/orchestrate.sh`, 'shell command path must evaluate literally without Bash expansion or double substitution');

        // 6. Malformed duplicate, reversed, bare-CR (standalone markers), and inline/indented markers fail closed.
        assert.throws(() => spliceRuleBlock(`${ADAPTER_BEGIN_MARKER}\na\n${ADAPTER_BEGIN_MARKER}\n${ADAPTER_END_MARKER}\n`, quotedBlock));
        assert.throws(() => spliceRuleBlock(`Keep ${ADAPTER_BEGIN_MARKER} and ${ADAPTER_END_MARKER} inline.\n`, quotedBlock));
        assert.throws(() => spliceRuleBlock(`  ${ADAPTER_BEGIN_MARKER}\na\n  ${ADAPTER_END_MARKER}\n`, quotedBlock));
        assert.throws(
            () => spliceRuleBlock(`${ADAPTER_BEGIN_MARKER}\rbody\r${ADAPTER_END_MARKER}\r`, quotedBlock),
            /carriage-return/i,
        );
        assert.throws(
            () => renderRuleBlock('Run <OCTOPUS_ROOT>', '/opt/bad\rroot'),
            /carriage-return/i,
        );
        assert.throws(
            () => renderRuleBlock('line\r\r\nRun <OCTOPUS_ROOT>', '/opt/ok'),
            /carriage-return/i,
        );
        assert.throws(
            () => spliceRuleBlock(null, `${ADAPTER_BEGIN_MARKER}\rbad\r${ADAPTER_END_MARKER}\n`),
            /carriage-return/i,
        );
        assert.throws(
            () => spliceRuleBlock(null, `${ADAPTER_BEGIN_MARKER}\nbody\r\r\n${ADAPTER_END_MARKER}\n`),
            /carriage-return/i,
        );
        if (process.platform !== 'win32') {
            const crRoot = path.join(scratch, 'root\rdir');
            const crProj = path.join(scratch, 'cr-proj');
            fs.mkdirSync(crProj, { recursive: true });
            const registryData = JSON.parse(fs.readFileSync(path.join(ROOT, 'config', 'adapters.json'), 'utf8'));
            const copyRel = (rel) => {
                const src = path.join(ROOT, rel);
                if (!fs.existsSync(src)) return;
                const dst = path.join(crRoot, rel);
                fs.mkdirSync(path.dirname(dst), { recursive: true });
                fs.copyFileSync(src, dst);
            };
            copyRel('config/adapters.json');
            copyRel(registryData.portable_instructions);
            for (const entry of registryData.adapters) {
                if (entry.hooks_manifest) copyRel(entry.hooks_manifest);
                if (entry.context_file) copyRel(entry.context_file);
                if (entry.skills_dir && entry.implemented) {
                    fs.mkdirSync(path.join(crRoot, entry.skills_dir), { recursive: true });
                }
                for (const m of entry.manifest_paths || []) copyRel(m);
            }
            const crRes = spawnSync(OCTOPUS_BIN, ['adapt', 'zed', '--project', '--root', crRoot, '--target-dir', crProj], {
                env: cleanEnv({ HOME: homeDir }),
                encoding: 'utf8',
                timeout: 5000,
            });
            assert.equal(crRes.status, 1, `bare CR in physical root must fail CLI adapt cleanly: ${crRes.stderr}`);
            assert.match(crRes.stderr, /carriage-return/i);
            assert.equal(fs.existsSync(path.join(crProj, '.rules')), false, 'failed create must not write rule file');
        }
        assert.throws(() => resolveContainedTargetPath(projDir, '../outside/secret.md'));

        // 7. Mixed LF/CRLF user prose (including trailing blank lines) stays byte-for-byte intact,
        //    and UTF-8 BOM before a first-line begin marker is recognized and preserved.
        const mixedOriginal = 'Line 1 LF\nLine 2 CRLF\r\n\r\n\n';
        const mixedPath = path.join(projDir, 'AGENTS.md');
        fs.writeFileSync(mixedPath, mixedOriginal, 'utf8');
        const mixedWrite1 = spawnSync(OCTOPUS_BIN, ['adapt', 'amp', '--project', '--target-dir', projDir, '--json'], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(mixedWrite1.status, 0, mixedWrite1.stderr);
        const mixedAfter1 = fs.readFileSync(mixedPath, 'utf8');
        assert.ok(mixedAfter1.startsWith(mixedOriginal), 'mixed LF/CRLF user prose and trailing newlines must remain byte-for-byte untouched');
        const mixedWrite2 = spawnSync(OCTOPUS_BIN, ['adapt', 'amp', '--project', '--target-dir', projDir, '--json'], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(mixedWrite2.status, 0, mixedWrite2.stderr);
        assert.equal(JSON.parse(mixedWrite2.stdout).action, 'unchanged');
        assert.equal(fs.readFileSync(mixedPath, 'utf8'), mixedAfter1);

        // UTF-8 BOM immediately before a first-line begin marker updates in place and keeps BOM.
        const bomBefore = Buffer.concat([
            Buffer.from([0xef, 0xbb, 0xbf]),
            Buffer.from(`${ADAPTER_BEGIN_MARKER}\nstale\n${ADAPTER_END_MARKER}\n`, 'utf8'),
        ]);
        fs.writeFileSync(mixedPath, bomBefore);
        const bomWrite = spawnSync(OCTOPUS_BIN, ['adapt', 'amp', '--project', '--target-dir', projDir, '--json'], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(bomWrite.status, 0, `BOM-prefixed managed file should update cleanly: ${bomWrite.stderr}`);
        const bomWriteJson = JSON.parse(bomWrite.stdout);
        assert.equal(bomWriteJson.action, 'update', 'BOM-prefixed stale block must report update');
        assert.equal(bomWriteJson.written, true, 'BOM-prefixed stale block must be rewritten');
        const bomAfter = fs.readFileSync(mixedPath);
        assert.deepEqual([...bomAfter.subarray(0, 3)], [0xef, 0xbb, 0xbf], 'UTF-8 BOM must be preserved on update');
        assert.equal(bomAfter.toString('utf8').includes('\nstale\n'), false, 'stale block body must be replaced');
        const bomDoc = spawnSync(OCTOPUS_BIN, ['doctor', '--host', 'amp', '--json'], {
            cwd: projDir,
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 15000,
        });
        assert.equal(bomDoc.status, 0, `BOM-prefixed managed file should pass doctor: ${bomDoc.stdout}`);
        assert.equal(JSON.parse(bomDoc.stdout).results.find((r) => r.name === 'host-adapter-rule')?.status, 'pass');

        // 8. Directory symlink containing `..` after another symlink resolves to the OS target.
        const symBase = path.join(scratch, 'sym-dotdot');
        const realTeamCurrent = path.join(symBase, 'projects', 'team', 'current');
        fs.mkdirSync(path.join(symBase, 'projects', 'team', 'sub'), { recursive: true });
        fs.mkdirSync(realTeamCurrent, { recursive: true });
        fs.mkdirSync(path.join(symBase, 'current'), { recursive: true });
        fs.symlinkSync('projects/team/sub', path.join(symBase, 'link1'));
        fs.symlinkSync('link1/../current', path.join(symBase, 'active'));
        const dotDotDry = spawnSync(OCTOPUS_BIN, ['adapt', 'zed', '--project', '--dry-run', '--target-dir', path.join(symBase, 'active'), '--json'], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(dotDotDry.status, 0, dotDotDry.stderr);
        assert.equal(
            JSON.parse(dotDotDry.stdout).target_path,
            path.join(fs.realpathSync(realTeamCurrent), '.rules'),
            'symlink with .. after another symlink must resolve identically to the OS',
        );

        // Direct --target-dir link1/../current (relative and absolute) also resolves symlink before `..`.
        const relDotDot = spawnSync(OCTOPUS_BIN, ['adapt', 'zed', '--project', '--dry-run', '--target-dir', 'link1/../current', '--json'], {
            cwd: symBase,
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(relDotDot.status, 0, relDotDot.stderr);
        assert.equal(JSON.parse(relDotDot.stdout).target_path, path.join(fs.realpathSync(realTeamCurrent), '.rules'));

        const absDotDot = spawnSync(OCTOPUS_BIN, ['adapt', 'zed', '--project', '--dry-run', `--target-dir=${symBase}/link1/../current`, '--json'], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(absDotDot.status, 0, absDotDot.stderr);
        assert.equal(JSON.parse(absDotDot.stdout).target_path, path.join(fs.realpathSync(realTeamCurrent), '.rules'));

        // Untraversable symlink target (`note/../current` where `note` is a regular file) fails closed.
        fs.writeFileSync(path.join(symBase, 'note'), 'regular file\n');
        fs.symlinkSync('note/../current', path.join(symBase, 'bad-file-link'));
        const badFileLinkDry = spawnSync(OCTOPUS_BIN, ['adapt', 'zed', '--project', '--dry-run', '--target-dir', path.join(symBase, 'bad-file-link')], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(badFileLinkDry.status, 1, 'untraversable regular-file/../dir symlink must fail closed');

        // Parent symlink traversing `..` through a missing component (`missing/../shared`) fails closed.
        const missingDotProj = path.join(scratch, 'missing-dotdot-parent');
        fs.mkdirSync(path.join(missingDotProj, '.windsurf', 'shared'), { recursive: true });
        fs.symlinkSync('missing/../shared', path.join(missingDotProj, '.windsurf', 'rules'));
        const missingDotDry = spawnSync(OCTOPUS_BIN, ['adapt', 'windsurf', '--project', '--dry-run', '--target-dir', missingDotProj], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(missingDotDry.status, 1, 'parent symlink traversing missing/../shared must fail closed');

        // Cross-drive Windows absolute link preserves destination drive (C:\work\active -> D:\projects\team).
        const winResolved = resolveNearestRealPath('C:\\work\\active', 16, {
            pathApi: path.win32,
            cwd: 'C:\\work',
            fsApi: {
                lstatSync: (p) => {
                    if (p === 'C:\\work' || p === 'D:\\projects' || p === 'D:\\projects\\team') {
                        return { isSymbolicLink: () => false, isDirectory: () => true };
                    }
                    if (p === 'C:\\work\\active') {
                        return { isSymbolicLink: () => true, isDirectory: () => false };
                    }
                    return undefined;
                },
                readlinkSync: (p) => (p === 'C:\\work\\active' ? 'D:\\projects\\team' : ''),
            },
        });
        assert.equal(winResolved, 'D:\\projects\\team');

        // Drive-relative rooted Windows symlink (`\proj\shared` under `C:\proj\.windsurf\rules`)
        // preserves its containing drive `C:\` even when process cwd is on another drive (`D:\other`).
        const winDrivePreserved = resolveSymlinkTargetPath('C:\\proj\\.windsurf\\rules', '\\proj\\shared', path.win32);
        assert.equal(winDrivePreserved, 'C:\\proj\\shared');
        const winDriveTarget = resolveNearestRealPath(winDrivePreserved, 16, {
            pathApi: path.win32,
            cwd: 'D:\\other',
            fsApi: {
                lstatSync: (p) => {
                    if (p === 'C:\\proj' || p === 'C:\\proj\\shared') {
                        return { isSymbolicLink: () => false, isDirectory: () => true };
                    }
                    return undefined;
                },
                readlinkSync: () => '',
            },
        });
        assert.equal(winDriveTarget, 'C:\\proj\\shared');
        assert.equal(isEscapingRelative(path.win32.relative('C:\\proj', winDriveTarget), path.win32), false);
        assert.equal(isEscapingRelative('..\\outside', path.win32), true);
        assert.equal(isEscapingRelative('..\\shared-rules', path.posix), false);

        // Traversing `..` through a directory without search permission (0600) fails closed on POSIX,
        // while execute-only (0111) directories remain traversable.
        if (process.platform !== 'win32' && typeof process.getuid === 'function' && process.getuid() !== 0) {
            const noSearchDir = path.join(symBase, 'no-search');
            const execOnlyDir = path.join(symBase, 'exec-only');
            fs.mkdirSync(noSearchDir, { recursive: true });
            fs.mkdirSync(execOnlyDir, { recursive: true });
            fs.chmodSync(noSearchDir, 0o600);
            fs.chmodSync(execOnlyDir, 0o111);
            try {
                assert.throws(() => resolveNearestRealPath(`${noSearchDir}/../current`));
                assert.equal(
                    resolveNearestRealPath(`${execOnlyDir}/../current`),
                    fs.realpathSync(path.join(symBase, 'current')),
                );
            } finally {
                fs.chmodSync(noSearchDir, 0o700);
                fs.chmodSync(execOnlyDir, 0o700);
            }

            // Valid POSIX directory name containing a literal backslash (`..\shared-rules`) stays contained.
            const bsProj = path.join(scratch, 'posix-backslash-name');
            const bsShared = path.join(bsProj, '..\\shared-rules');
            fs.mkdirSync(path.join(bsProj, '.windsurf'), { recursive: true });
            fs.mkdirSync(bsShared, { recursive: true });
            fs.symlinkSync('../..\\shared-rules', path.join(bsProj, '.windsurf', 'rules'));
            const bsWrite = spawnSync(OCTOPUS_BIN, ['adapt', 'windsurf', '--project', '--target-dir', bsProj, '--json'], {
                env: cleanEnv({ HOME: homeDir }),
                encoding: 'utf8',
                timeout: 5000,
            });
            assert.equal(bsWrite.status, 0, `POSIX literal backslash dir name should stay contained: ${bsWrite.stderr}`);
            assert.equal(fs.existsSync(path.join(bsShared, 'octopus.md')), true);
        }

        // 8b. Contained parent rule-directory symlink (including a valid name starting with `..`,
        //     like `..shared-rules`) succeeds in --dry-run, live adapt, and doctor --host,
        //     while execute-only (0111) non-listable project roots remain traversable on Linux/POSIX.
        const containedProj = path.join(scratch, 'contained-parent');
        const sharedRulesDir = path.join(containedProj, '..shared-rules');
        fs.mkdirSync(path.join(containedProj, '.windsurf'), { recursive: true });
        fs.mkdirSync(sharedRulesDir, { recursive: true });
        fs.symlinkSync('../..shared-rules', path.join(containedProj, '.windsurf', 'rules'));
        const containedDry = spawnSync(OCTOPUS_BIN, ['adapt', 'windsurf', '--project', '--dry-run', '--target-dir', containedProj, '--json'], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(containedDry.status, 0, `contained parent symlink dry-run failed: ${containedDry.stderr}`);
        const containedWrite = spawnSync(OCTOPUS_BIN, ['adapt', 'windsurf', '--project', '--target-dir', containedProj, '--json'], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(containedWrite.status, 0, `contained parent symlink write failed: ${containedWrite.stderr}`);
        assert.equal(fs.existsSync(path.join(sharedRulesDir, 'octopus.md')), true);
        const containedDoc = spawnSync(OCTOPUS_BIN, ['doctor', '--host', 'windsurf', '--json'], {
            cwd: containedProj,
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 15000,
        });
        assert.equal(containedDoc.status, 0, `contained parent symlink doctor failed: ${containedDoc.stdout}`);
        assert.equal(JSON.parse(containedDoc.stdout).results.find((r) => r.name === 'host-adapter-rule')?.status, 'pass');

        if (process.platform === 'linux' && typeof process.getuid === 'function' && process.getuid() !== 0) {
            const noListProj = path.join(scratch, 'no-list-proj');
            fs.mkdirSync(path.join(noListProj, '.windsurf', 'rules'), { recursive: true });
            fs.chmodSync(noListProj, 0o111);
            try {
                const noListWrite = spawnSync(OCTOPUS_BIN, ['adapt', 'windsurf', '--project', '--target-dir', noListProj, '--json'], {
                    env: cleanEnv({ HOME: homeDir }),
                    encoding: 'utf8',
                    timeout: 5000,
                });
                assert.equal(noListWrite.status, 0, `adapt must traverse 0111 project root without list permission: ${noListWrite.stderr}`);
                const noListDoc = spawnSync(OCTOPUS_BIN, ['doctor', '--host', 'windsurf', '--json'], {
                    cwd: noListProj,
                    env: cleanEnv({ HOME: homeDir }),
                    encoding: 'utf8',
                    timeout: 15000,
                });
                assert.equal(noListDoc.status, 0, `doctor must traverse 0111 project root without list permission: ${noListDoc.stdout}`);
                assert.equal(JSON.parse(noListDoc.stdout).results.find((r) => r.name === 'host-adapter-rule')?.status, 'pass');
            } finally {
                fs.chmodSync(noListProj, 0o700);
            }
        }

        // 9. UTF-16LE rule file is rejected without modifying its bytes.
        const utf16Bytes = Buffer.concat([Buffer.from([0xff, 0xfe]), Buffer.from('# UTF-16 rules\n', 'utf16le')]);
        fs.writeFileSync(mixedPath, utf16Bytes);
        const utf16Res = spawnSync(OCTOPUS_BIN, ['adapt', 'amp', '--project', '--target-dir', projDir], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(utf16Res.status, 1, 'UTF-16 rule file must be rejected');
        assert.ok(Buffer.compare(fs.readFileSync(mixedPath), utf16Bytes) === 0, 'UTF-16 bytes must remain untouched');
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

        // Malformed markers (reversed and inline examples) fail closed in doctor --host instead of falsely passing.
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

        fs.writeFileSync(
            path.join(projDir, '.windsurf', 'rules', 'octopus.md'),
            `Example quoting ${ADAPTER_BEGIN_MARKER} and ${ADAPTER_END_MARKER} on one line.\n`,
        );
        const docInline = spawnSync(OCTOPUS_BIN, ['doctor', '--host=windsurf', '--json'], {
            cwd: projDir,
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 15000,
        });
        assert.equal(docInline.status, 1, 'inline marker examples must fail doctor --host instead of passing');
        assert.equal(JSON.parse(docInline.stdout).results.find((r) => r.name === 'host-adapter-rule')?.status, 'fail');

        // Bare CR with standalone markers fails doctor --host with bare-CR diagnostic instead of reporting absent.
        const zedRules = path.join(projDir, '.rules');
        fs.writeFileSync(zedRules, `${ADAPTER_BEGIN_MARKER}\rbody\r${ADAPTER_END_MARKER}\r`);
        const docBareCr = spawnSync(OCTOPUS_BIN, ['doctor', '--host', 'zed', '--json'], {
            cwd: projDir,
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 15000,
        });
        assert.equal(docBareCr.status, 1, 'bare CR rule file must fail doctor --host');
        const bareCrCheck = JSON.parse(docBareCr.stdout).results.find((r) => r.name === 'host-adapter-rule');
        assert.equal(bareCrCheck?.status, 'fail');
        assert.match(bareCrCheck?.detail || '', /carriage-return/i);
        fs.rmSync(zedRules, { force: true });

        // Unusable targets (directory, unreadable regular file, UTF-16 file, and FIFO on POSIX)
        // must fail doctor --host instead of reporting "not yet installed".
        fs.mkdirSync(zedRules, { recursive: true });
        const docDir = spawnSync(OCTOPUS_BIN, ['doctor', '--host', 'zed', '--json'], {
            cwd: projDir,
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 15000,
        });
        assert.equal(docDir.status, 1, 'directory at rule target must fail doctor --host');
        assert.equal(JSON.parse(docDir.stdout).results.find((r) => r.name === 'host-adapter-rule')?.status, 'fail');
        fs.rmSync(zedRules, { recursive: true, force: true });

        if (process.platform !== 'win32' && typeof process.getuid === 'function' && process.getuid() !== 0) {
            fs.writeFileSync(zedRules, 'secret\n', { mode: 0o000 });
            fs.chmodSync(zedRules, 0o000);
            try {
                const docUnreadable = spawnSync(OCTOPUS_BIN, ['doctor', '--host', 'zed', '--json'], {
                    cwd: projDir,
                    env: cleanEnv({ HOME: homeDir }),
                    encoding: 'utf8',
                    timeout: 15000,
                });
                assert.equal(docUnreadable.status, 1, 'unreadable rule file must fail doctor --host');
                assert.equal(JSON.parse(docUnreadable.stdout).results.find((r) => r.name === 'host-adapter-rule')?.status, 'fail');
            } finally {
                fs.chmodSync(zedRules, 0o600);
                fs.rmSync(zedRules, { force: true });
            }
        }

        // OCTOPUS_PLUGIN_ROOT override is honored by doctor --host (invalid adapters.json fails closed).
        const badOverrideRoot = path.join(scratch, 'bad-override');
        fs.mkdirSync(path.join(badOverrideRoot, 'config'), { recursive: true });
        fs.writeFileSync(path.join(badOverrideRoot, 'config', 'adapters.json'), '{"schema_version":999}\n');
        const docOverrideFail = spawnSync(OCTOPUS_BIN, ['doctor', '--host', 'codex', '--json'], {
            cwd: projDir,
            env: cleanEnv({ HOME: homeDir, OCTOPUS_PLUGIN_ROOT: badOverrideRoot }),
            encoding: 'utf8',
            timeout: 15000,
        });
        assert.equal(docOverrideFail.status, 1, 'doctor --host must inspect OCTOPUS_PLUGIN_ROOT override and fail on invalid registry');
        assert.equal(JSON.parse(docOverrideFail.stdout).results.find((r) => r.name === 'host-adapter-registry')?.status, 'fail');

        // Locale-independent whitespace parity between adapt and doctor --host:
        // ASCII spaces are trimmed by both; U+00A0 NBSP is rejected by both under LC_ALL=C.
        const wsEnv = cleanEnv({ HOME: homeDir, LC_ALL: 'C' });
        const wsDoc = spawnSync(OCTOPUS_BIN, ['doctor', '--host', ' CODEX_CLI ', '--json'], {
            cwd: projDir,
            env: wsEnv,
            encoding: 'utf8',
            timeout: 15000,
        });
        assert.equal(wsDoc.status, 0, `doctor --host should trim ASCII spaces like adapt: ${wsDoc.stderr}`);
        assert.ok(JSON.parse(wsDoc.stdout).results.some((r) => r.name === 'host-adapter-registry' && r.message.includes('(codex)')));

        const nbspHost = '\u00A0codex\u00A0';
        const nbspAdapt = spawnSync(OCTOPUS_BIN, ['adapt', nbspHost, '--dry-run'], {
            cwd: projDir,
            env: wsEnv,
            encoding: 'utf8',
            timeout: 5000,
        });
        const nbspDoc = spawnSync(OCTOPUS_BIN, ['doctor', '--host', nbspHost], {
            cwd: projDir,
            env: wsEnv,
            encoding: 'utf8',
            timeout: 15000,
        });
        assert.equal(nbspAdapt.status, 2, 'adapt must reject U+00A0 NBSP consistently with doctor');
        assert.equal(nbspDoc.status, 2, 'doctor --host must reject U+00A0 NBSP consistently with adapt');

        // ASCII-only case folding parity: Kelvin sign U+212A + "iro" is rejected by both; ASCII KIRO accepted by both.
        const kelvinHost = '\u212Airo';
        assert.equal(spawnSync(OCTOPUS_BIN, ['adapt', kelvinHost, '--dry-run'], { cwd: projDir, env: wsEnv, encoding: 'utf8', timeout: 5000 }).status, 2);
        assert.equal(spawnSync(OCTOPUS_BIN, ['doctor', '--host', kelvinHost], { cwd: projDir, env: wsEnv, encoding: 'utf8', timeout: 15000 }).status, 2);
        assert.equal(spawnSync(OCTOPUS_BIN, ['adapt', 'KIRO', '--dry-run'], { cwd: projDir, env: wsEnv, encoding: 'utf8', timeout: 5000 }).status, 0);
        assert.equal(spawnSync(OCTOPUS_BIN, ['doctor', '--host', 'KIRO', '--json'], { cwd: projDir, env: wsEnv, encoding: 'utf8', timeout: 15000 }).status, 0);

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

test('octopus adapt and doctor --host reject a FIFO rule target without blocking (POSIX)', (t) => {
    if (process.platform === 'win32') {
        t.skip('POSIX FIFO test not applicable on Windows');
        return;
    }
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-fifo-'));
    try {
        const homeDir = path.join(scratch, 'home');
        const projDir = path.join(scratch, 'project');
        fs.mkdirSync(homeDir, { recursive: true });
        fs.mkdirSync(projDir, { recursive: true });
        const zedRules = path.join(projDir, '.rules');
        const mkfifo = spawnSync('mkfifo', [zedRules], { encoding: 'utf8' });
        if (mkfifo.status !== 0) {
            t.skip('mkfifo unavailable');
            return;
        }
        const adaptFifo = spawnSync(OCTOPUS_BIN, ['adapt', 'zed', '--project', '--dry-run', '--target-dir', projDir], {
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 5000,
        });
        assert.equal(adaptFifo.status, 1, 'FIFO at rule target must fail adapt --dry-run without hanging');
        const docFifo = spawnSync(OCTOPUS_BIN, ['doctor', '--host', 'zed', '--json'], {
            cwd: projDir,
            env: cleanEnv({ HOME: homeDir }),
            encoding: 'utf8',
            timeout: 15000,
        });
        assert.equal(docFifo.status, 1, 'FIFO at rule target must fail doctor --host without hanging');
        assert.equal(JSON.parse(docFifo.stdout).results.find((r) => r.name === 'host-adapter-rule')?.status, 'fail');
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});

test('octopus adapt opencode/kilo merges opencode.json idempotently, preserves user keys and modes, and fails closed; doctor --host reports info/pass/fail', () => {
    const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-adapt-opencode-'));
    const realRoot = fs.realpathSync(ROOT);
    const instr = path.join(realRoot, 'portable', 'OCTOPUS.md');
    const skills = path.join(realRoot, 'portable-skills');
    const homeDir = path.join(scratch, 'home');
    const proj = path.join(scratch, 'proj');
    fs.mkdirSync(homeDir, { recursive: true });
    fs.mkdirSync(proj, { recursive: true });
    const env = cleanEnv({ HOME: homeDir });
    const adapt = (args, dir = proj) => spawnSync(OCTOPUS_BIN, ['adapt', ...args, '--target-dir', dir, '--json'], { env, encoding: 'utf8', timeout: 10000 });
    const doctor = (host, cwd = proj) => {
        const res = spawnSync(OCTOPUS_BIN, ['doctor', '--host', host, '--json'], { cwd, env, encoding: 'utf8', timeout: 15000 });
        assert.equal(res.status === 0 || res.status === 1, true, `doctor --host ${host}: ${res.stderr}`);
        return JSON.parse(res.stdout).results.find((r) => r.name === 'host-adapter-config');
    };
    try {
        // Unadapted doctor reports info for both opencode and kilo (with host-specific guidance).
        const docOpenInit = doctor('opencode');
        assert.equal(docOpenInit.status, 'info', JSON.stringify(docOpenInit));
        assert.ok(docOpenInit.detail.includes('octopus adapt opencode --project'));
        const docKiloInit = doctor('kilo');
        assert.equal(docKiloInit.status, 'info', JSON.stringify(docKiloInit));
        assert.ok(docKiloInit.detail.includes('octopus adapt kilo --user'));

        // --dry-run creates nothing and reports create (OpenCode project scope).
        const dry = adapt(['opencode', '--project', '--dry-run']);
        assert.equal(dry.status, 0, dry.stderr);
        const dryJson = JSON.parse(dry.stdout);
        assert.equal(dryJson.host, 'opencode');
        assert.equal(dryJson.action, 'create');
        assert.equal(dryJson.written, false);
        assert.equal(dryJson.dry_run, true);
        assert.equal(dryJson.bundled_hooks, false);
        for (const key of ['name', 'tier', 'integration_mode', 'status', 'scope', 'root', 'target_path', 'invocation', 'instructions_path', 'skills_path', 'manifests', 'notes']) {
            assert.ok(Object.hasOwn(dryJson, key), `missing JSON key ${key}`);
        }
        assert.equal(dryJson.instructions_path, instr);
        assert.equal(dryJson.skills_path, skills);
        assert.deepEqual(fs.readdirSync(proj), []);
        const dryNested = adapt(['opencode', '--dry-run'], path.join(proj, 'not', 'yet'));
        assert.equal(dryNested.status, 0, dryNested.stderr);
        assert.equal(JSON.parse(dryNested.stdout).action, 'create');
        assert.deepEqual(fs.readdirSync(proj), []);

        // Kilo project scope must fail closed when Octopus skills live outside the target project.
        const kiloExternalProj = adapt(['kilo', '--project']);
        assert.equal(kiloExternalProj.status, 1, 'kilo --project must fail closed for external Octopus root');
        assert.match(kiloExternalProj.stderr, /Kilo blocks project-scoped skill paths outside the project root/);
        assert.match(kiloExternalProj.stderr, /octopus adapt kilo --user/);
        assert.deepEqual(fs.readdirSync(proj), []);

        // Create, then idempotent unchanged run leaves bytes and mtime alone.
        const target = path.join(proj, 'opencode.json');
        const created = JSON.parse(adapt(['opencode', '--project']).stdout);
        assert.equal(created.action, 'create');
        assert.equal(created.written, true);
        assert.equal(created.target_path, path.join(fs.realpathSync(proj), 'opencode.json'));
        assert.deepEqual(JSON.parse(fs.readFileSync(target, 'utf8')), {
            $schema: 'https://opencode.ai/config.json', instructions: [instr], skills: [skills],
        });
        assert.ok(fs.readFileSync(target, 'utf8').endsWith('}\n'));
        const before = fs.readFileSync(target);
        const past = new Date(Date.now() - 60000);
        fs.utimesSync(target, past, past);
        const mtime = fs.statSync(target).mtimeMs;
        const again = JSON.parse(adapt(['opencode']).stdout);
        assert.equal(again.action, 'unchanged');
        assert.equal(again.written, false);
        assert.deepEqual(fs.readFileSync(target), before);
        assert.equal(fs.statSync(target).mtimeMs, mtime);
        assert.equal(doctor('opencode').status, 'pass');
        // doctor --host kilo must reject a project opencode.json referencing external Octopus skills.
        const kiloProjDoc = doctor('kilo');
        assert.equal(kiloProjDoc.status, 'fail', JSON.stringify(kiloProjDoc));
        assert.match(kiloProjDoc.detail, /Kilo blocks project-scoped skill paths outside the project root/);

        // When Octopus lives inside the project itself (repo root), kilo --project and doctor --host kilo succeed.
        const kiloInRepoDry = spawnSync(OCTOPUS_BIN, ['adapt', 'kilo', '--project', '--dry-run', '--target-dir', ROOT, '--json'], { env, encoding: 'utf8', timeout: 10000 });
        assert.equal(kiloInRepoDry.status, 0, kiloInRepoDry.stderr);
        assert.equal(JSON.parse(kiloInRepoDry.stdout).action, 'unchanged');
        assert.equal(doctor('kilo', ROOT).status, 'pass');

        // Merge preserves unrelated keys and existing entries without duplicating; mode is preserved.
        const existing = { model: 'anthropic/claude', permission: { edit: 'ask' }, instructions: ['AGENTS.md'], skills: ['./local-skills', skills] };
        fs.writeFileSync(target, JSON.stringify(existing), { mode: 0o600 });
        fs.chmodSync(target, 0o600);
        const merged = JSON.parse(adapt(['opencode']).stdout);
        assert.equal(merged.action, 'update');
        const mergedData = JSON.parse(fs.readFileSync(target, 'utf8'));
        assert.equal(mergedData.$schema, 'https://opencode.ai/config.json');
        assert.equal(mergedData.model, 'anthropic/claude');
        assert.deepEqual(mergedData.permission, { edit: 'ask' });
        assert.deepEqual(mergedData.instructions, ['AGENTS.md', instr]);
        assert.deepEqual(mergedData.skills, ['./local-skills', skills]);
        if (process.platform !== 'win32') {
            assert.equal(fs.statSync(target).mode & 0o777, 0o600);
        }
        assert.equal(JSON.parse(adapt(['opencode']).stdout).action, 'unchanged');

        // Existing $schema is kept; legacy skills object gains paths entry and keeps urls.
        fs.writeFileSync(target, JSON.stringify({ $schema: 'https://example.test/s.json', skills: { paths: ['./local-skills'], urls: ['https://example.test/skills'] } }));
        assert.equal(JSON.parse(adapt(['opencode']).stdout).action, 'update');
        const legacy = JSON.parse(fs.readFileSync(target, 'utf8'));
        assert.equal(legacy.$schema, 'https://example.test/s.json');
        assert.deepEqual(legacy.skills, { paths: ['./local-skills', skills], urls: ['https://example.test/skills'] });
        assert.deepEqual(legacy.instructions, [instr]);
        assert.equal(doctor('opencode').status, 'pass');
        fs.writeFileSync(target, JSON.stringify({ skills: { urls: ['https://example.test/skills'] } }));
        adapt(['opencode']);
        assert.deepEqual(JSON.parse(fs.readFileSync(target, 'utf8')).skills, { urls: ['https://example.test/skills'], paths: [skills] });

        // Fail closed on malformed JSON, JSONC, trailing commas, bad types, invalid skills.urls, unknown legacy keys, and non-object roots.
        for (const bad of [
            '{"model": ',
            '{\n  // comment\n  "model": "x"\n}\n',
            '{"model": "x",}\n',
            '[]\n',
            'null\n',
            JSON.stringify({ instructions: 'portable/OCTOPUS.md' }),
            JSON.stringify({ instructions: [1] }),
            JSON.stringify({ skills: 'portable-skills' }),
            JSON.stringify({ skills: { paths: 'x' } }),
            JSON.stringify({ skills: { urls: 42 } }),
            JSON.stringify({ skills: { urls: [123] } }),
            JSON.stringify({ skills: { paths: ['./local'], extra: true } }),
        ]) {
            fs.writeFileSync(target, bad);
            const res = adapt(['opencode']);
            assert.equal(res.status, 1, `must fail closed on ${bad}`);
            assert.equal(fs.readFileSync(target, 'utf8'), bad, 'malformed file must be untouched');
            assert.equal(doctor('opencode').status, 'fail', `doctor must fail on ${bad}`);
        }
        fs.rmSync(target);

        // --user writes ~/.config/opencode/opencode.json for opencode; relative user-level skill paths must NOT satisfy --user or doctor.
        const userConfigDir = path.join(homeDir, '.config', 'opencode');
        const userTarget = path.join(userConfigDir, 'opencode.json');
        fs.mkdirSync(userConfigDir, { recursive: true });
        const relFromUserDir = path.relative(userConfigDir, skills);
        fs.writeFileSync(userTarget, JSON.stringify({ $schema: 'https://opencode.ai/config.json', instructions: [instr], skills: [relFromUserDir] }));
        assert.equal(doctor('opencode').status, 'info', 'relative user-level skill path must not satisfy doctor');
        const userUpgrade = spawnSync(OCTOPUS_BIN, ['adapt', 'opencode', '--user', '--json'], { cwd: proj, env, encoding: 'utf8', timeout: 10000 });
        assert.equal(userUpgrade.status, 0, userUpgrade.stderr);
        assert.equal(JSON.parse(userUpgrade.stdout).action, 'update', 'relative user-level skill path must trigger update adding absolute path');
        assert.deepEqual(JSON.parse(fs.readFileSync(userTarget, 'utf8')).skills, [relFromUserDir, skills]);
        assert.equal(doctor('opencode').status, 'pass');
        // Kilo does NOT read ~/.config/opencode/opencode.json; doctor --host kilo must still report info.
        assert.equal(doctor('kilo').status, 'info', 'doctor --host kilo must not pass from ~/.config/opencode/opencode.json');
        fs.rmSync(userConfigDir, { recursive: true });

        // adapt kilo --user and opencode-kilo --user write ~/.config/kilo/opencode.json;
        // doctor --host kilo / opencode-kilo passes and doctor --host opencode stays info.
        // External project-scoped skills are also rejected for opencode-kilo.
        const kiloAliasProjRes = adapt(['opencode-kilo', '--project', '--json']);
        assert.equal(kiloAliasProjRes.status, 1);
        assert.match(kiloAliasProjRes.stderr, /outside the project root/i);
        assert.equal(fs.existsSync(target), false, 'adapt opencode-kilo --project must not write an unusable external-skills config');

        for (const kiloAlias of ['kilo', 'opencode-kilo']) {
            const kiloUserRes = spawnSync(OCTOPUS_BIN, ['adapt', kiloAlias, '--user', '--json'], { cwd: proj, env, encoding: 'utf8', timeout: 10000 });
            assert.equal(kiloUserRes.status, 0, kiloUserRes.stderr);
            const kiloUserJson = JSON.parse(kiloUserRes.stdout);
            assert.equal(kiloUserJson.scope, 'user');
            assert.equal(kiloUserJson.action, 'create');
            const kiloUserTarget = path.join(homeDir, '.config', 'kilo', 'opencode.json');
            assert.equal(kiloUserJson.target_path, path.join(fs.realpathSync(homeDir), '.config', 'kilo', 'opencode.json'));
            assert.deepEqual(JSON.parse(fs.readFileSync(kiloUserTarget, 'utf8')).skills, [skills]);
            assert.equal(doctor(kiloAlias).status, 'pass');
            assert.equal(doctor('opencode').status, 'info', 'doctor --host opencode must not pass from ~/.config/kilo/opencode.json');
            fs.rmSync(path.join(homeDir, '.config', 'kilo'), { recursive: true });
        }

        // Fresh opencode --user create check.
        const userRes = spawnSync(OCTOPUS_BIN, ['adapt', 'opencode', '--user', '--json'], { cwd: proj, env, encoding: 'utf8', timeout: 10000 });
        assert.equal(userRes.status, 0, userRes.stderr);
        const userJson = JSON.parse(userRes.stdout);
        assert.equal(userJson.scope, 'user');
        assert.equal(userJson.action, 'create');
        assert.deepEqual(JSON.parse(fs.readFileSync(userTarget, 'utf8')).instructions, [instr]);
        assert.equal(doctor('opencode').status, 'pass');
        fs.rmSync(userConfigDir, { recursive: true });

        // Absolute XDG_CONFIG_HOME overrides ~/.config for both opencode and kilo in adapt --user and doctor --host.
        const xdgDir = path.join(scratch, 'xdg-config');
        fs.mkdirSync(xdgDir, { recursive: true });
        const xdgEnv = cleanEnv({ HOME: homeDir, XDG_CONFIG_HOME: xdgDir });
        const xdgOpen = spawnSync(OCTOPUS_BIN, ['adapt', 'opencode', '--user', '--json'], { cwd: proj, env: xdgEnv, encoding: 'utf8', timeout: 10000 });
        assert.equal(xdgOpen.status, 0, xdgOpen.stderr);
        assert.equal(JSON.parse(xdgOpen.stdout).target_path, path.join(fs.realpathSync(xdgDir), 'opencode', 'opencode.json'));
        assert.equal(fs.existsSync(userTarget), false, 'XDG_CONFIG_HOME must not write under HOME/.config/opencode');
        const xdgDocOpen = spawnSync(OCTOPUS_BIN, ['doctor', '--host', 'opencode', '--json'], { cwd: proj, env: xdgEnv, encoding: 'utf8', timeout: 15000 });
        assert.equal(xdgDocOpen.status, 0, xdgDocOpen.stderr);
        assert.equal(JSON.parse(xdgDocOpen.stdout).results.find((r) => r.name === 'host-adapter-config')?.status, 'pass');
        const xdgKilo = spawnSync(OCTOPUS_BIN, ['adapt', 'kilo', '--user', '--json'], { cwd: proj, env: xdgEnv, encoding: 'utf8', timeout: 10000 });
        assert.equal(xdgKilo.status, 0, xdgKilo.stderr);
        assert.equal(JSON.parse(xdgKilo.stdout).target_path, path.join(fs.realpathSync(xdgDir), 'kilo', 'opencode.json'));
        const xdgDocKilo = spawnSync(OCTOPUS_BIN, ['doctor', '--host', 'kilo', '--json'], { cwd: proj, env: xdgEnv, encoding: 'utf8', timeout: 15000 });
        assert.equal(xdgDocKilo.status, 0, xdgDocKilo.stderr);
        assert.equal(JSON.parse(xdgDocKilo.stdout).results.find((r) => r.name === 'host-adapter-config')?.status, 'pass');
        // Relative XDG_CONFIG_HOME (including leading-space non-absolute paths) is ignored per XDG spec and falls back to HOME/.config.
        for (const nonAbsXdg of ['relative-xdg', ` ${xdgDir}`]) {
            const relXdgEnv = cleanEnv({ HOME: homeDir, XDG_CONFIG_HOME: nonAbsXdg });
            const relXdgDry = spawnSync(OCTOPUS_BIN, ['adapt', 'opencode', '--user', '--dry-run', '--json'], { cwd: proj, env: relXdgEnv, encoding: 'utf8', timeout: 10000 });
            assert.equal(relXdgDry.status, 0, relXdgDry.stderr);
            assert.equal(JSON.parse(relXdgDry.stdout).target_path, path.join(fs.realpathSync(homeDir), '.config', 'opencode', 'opencode.json'));
        }
        // An absolute XDG_CONFIG_HOME with a trailing space must be preserved verbatim rather than trimmed.
        const spacedXdg = path.join(scratch, 'xdg-space ');
        fs.mkdirSync(spacedXdg, { recursive: true });
        const spacedXdgEnv = cleanEnv({ HOME: homeDir, XDG_CONFIG_HOME: spacedXdg });
        const spacedKilo = spawnSync(OCTOPUS_BIN, ['adapt', 'kilo', '--user', '--json'], { cwd: proj, env: spacedXdgEnv, encoding: 'utf8', timeout: 10000 });
        assert.equal(spacedKilo.status, 0, spacedKilo.stderr);
        assert.equal(JSON.parse(spacedKilo.stdout).target_path, path.join(fs.realpathSync(spacedXdg), 'kilo', 'opencode.json'));
        assert.equal(fs.existsSync(path.join(spacedXdg, 'kilo', 'opencode.json')), true);

        if (process.platform !== 'win32') {
            // Symlink target and escaping parent symlink are rejected, outside file untouched.
            const outside = path.join(scratch, 'outside.json');
            fs.writeFileSync(outside, '{}\n');
            fs.symlinkSync(outside, target);
            assert.equal(adapt(['opencode']).status, 1);
            assert.equal(fs.readFileSync(outside, 'utf8'), '{}\n');
            assert.equal(doctor('opencode').status, 'fail');
            fs.rmSync(target);

            const outsideDir = path.join(scratch, 'outside-dir');
            fs.mkdirSync(outsideDir);
            fs.symlinkSync(outsideDir, path.join(homeDir, '.config', 'opencode'));
            const escRes = spawnSync(OCTOPUS_BIN, ['adapt', 'opencode', '--user'], { cwd: proj, env, encoding: 'utf8', timeout: 10000 });
            assert.equal(escRes.status, 1);
            assert.match(escRes.stderr, /escapes base directory/);
            assert.deepEqual(fs.readdirSync(outsideDir), []);
        }
    } finally {
        fs.rmSync(scratch, { recursive: true, force: true });
    }
});
