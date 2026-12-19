// @ts-check
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {createHash} from 'node:crypto';
import {spawn, spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {installedRoot} from '../../runtime/host-runtime.mjs';
import {snapshot} from '../../runtime/install-state.mjs';
import {repair} from '../../runtime/plugin-root.mjs';
import {readJson, updateJson} from '../../runtime/json-store.mjs';
import {
  buildMinimalProbeEnv,
  detectAllProviders,
  detectProvider,
  parsePathExt,
  parseVersionOutput,
  probeVersion,
  resolveExecutable,
} from '../../runtime/provider-detect.mjs';
import {
  buildIsolatedEnv,
  isCredentialEnvKey,
  loadEnvAllowlist,
  prepareSpawnSpec,
  runProcess,
  terminateProcessTree,
} from '../../runtime/process-runner.mjs';
import {resolveStateDir} from '../../runtime/platform.mjs';
import {windowsStatePath} from '../../runtime/config.mjs';
import {SUPPORTED_NODE_CATEGORIES, doctor, formatDoctorHuman, runDoctor} from '../../runtime/doctor.mjs';
import {evaluateGuard} from '../../runtime/hooks/guard.mjs';

const BIN_OCTOPUS = fileURLToPath(new URL('../../bin/octopus', import.meta.url));
const CLI_MJS = fileURLToPath(new URL('../../runtime/cli.mjs', import.meta.url));
const GUARD_MJS = fileURLToPath(new URL('../../runtime/hooks/guard.mjs', import.meta.url));
const GUARD_STATE_SH = fileURLToPath(new URL('../../scripts/helpers/guard-state.sh', import.meta.url));
const IS_WIN = process.platform === 'win32';

/** @param {test.TestContext} t */
function makeTmpDir(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-phase4-'));
  t.after?.(() => fs.rmSync(dir, {recursive: true, force: true}));
  return dir;
}

/** @param {string} root */
function listTree(root) {
  /** @type {string[]} */
  const entries = [];
  /** @param {string} dir */
  const walk = dir => {
    for (const entry of fs.readdirSync(dir, {withFileTypes: true}).sort((a, b) => a.name.localeCompare(b.name))) {
      const full = path.join(dir, entry.name);
      entries.push(path.relative(root, full) + (entry.isDirectory() ? '/' : ''));
      if (entry.isDirectory()) walk(full);
    }
  };
  if (fs.existsSync(root)) walk(root);
  return entries;
}

// ── 1. PR #1692 CodeRabbit review fixes ─────────────────────────────────────

test('snapshot honors PLUGIN_DIR when no host-specific root override is set', t => {
  const dir = makeTmpDir(t);
  const customRoot = path.join(dir, 'checkout-b');
  fs.mkdirSync(path.join(customRoot, '.claude-plugin'), {recursive: true});
  fs.writeFileSync(path.join(customRoot, '.claude-plugin/plugin.json'), '{"version":"9.9.9"}\n');

  const snapFromPluginDir = snapshot({
    HOME: dir,
    OCTOPUS_HOST: 'standalone',
    PLUGIN_DIR: customRoot,
  });
  assert.equal(snapFromPluginDir.plugin_root, fs.realpathSync.native(customRoot));
  assert.equal(snapFromPluginDir.plugin_version, '9.9.9');

  // Host-specific CLAUDE_PLUGIN_ROOT takes precedence over PLUGIN_DIR.
  const claudeRoot = path.join(dir, 'claude-root');
  fs.mkdirSync(path.join(claudeRoot, '.claude-plugin'), {recursive: true});
  fs.writeFileSync(path.join(claudeRoot, '.claude-plugin/plugin.json'), '{"version":"10.0.0"}\n');
  const snapWithHostOverride = snapshot({
    HOME: dir,
    OCTOPUS_HOST: 'claude',
    CLAUDE_PLUGIN_ROOT: claudeRoot,
    PLUGIN_DIR: customRoot,
  });
  assert.equal(snapWithHostOverride.plugin_root, fs.realpathSync.native(claudeRoot));
  assert.equal(snapWithHostOverride.plugin_version, '10.0.0');
});

test('POSIX repair restores a non-symlink directory placed at stable path during exchange', {skip: IS_WIN || !test.mock?.method}, t => {
  const dir = fs.realpathSync(makeTmpDir(t));
  const root = path.join(dir, 'plugin');
  const previous = path.join(dir, 'previous');
  const stable = path.join(dir, 'stable');
  fs.mkdirSync(path.join(root, '.claude-plugin'), {recursive: true});
  fs.mkdirSync(path.join(root, 'scripts'), {recursive: true});
  fs.writeFileSync(path.join(root, '.claude-plugin/plugin.json'), '{"version":"11.0.0"}\n');
  fs.writeFileSync(path.join(root, 'scripts/orchestrate.sh'), '#!/bin/sh\nexit 0\n', {mode: 0o755});
  fs.mkdirSync(previous);
  fs.symlinkSync(previous, stable);

  const lstat = fs.lstatSync;
  let checked = 0;
  t.mock.method(fs, 'lstatSync', (/** @type {any} */ file, /** @type {any} */ options) => {
    const entry = lstat(file, options);
    if (file === stable && options?.bigint && ++checked === 2) {
      fs.renameSync(stable, path.join(dir, 'saved-link'));
      fs.mkdirSync(stable);
      fs.writeFileSync(path.join(stable, 'important.txt'), 'keep me');
    }
    return entry;
  });

  const log = t.mock.method(console, 'log', () => {});
  const env = {HOME: dir, CLAUDE_PLUGIN_ROOT: root, OCTOPUS_HOST: 'claude', OCTOPUS_STABLE_PLUGIN_ROOT: stable};
  assert.equal(repair(['--apply', '--json'], env), 1);
  const report = JSON.parse(String(log.mock.calls.at(-1)?.arguments[0]));
  assert.equal(report.result, 'failed');
  assert.match(report.failure_detail, /restored original directory/);
  assert.equal(report.recovery_path, undefined);

  // User directory is back in place untouched, NOT displaced into staging.
  assert.equal(lstat(stable).isDirectory(), true);
  assert.equal(lstat(stable).isSymbolicLink(), false);
  assert.equal(fs.readFileSync(path.join(stable, 'important.txt'), 'utf8'), 'keep me');
  assert.equal(fs.readdirSync(dir).some(name => name.startsWith('.octo-link.')), false);
});

test('json-store safely recovers interrupted fallback lock claims with matching dev:ino sidecar', {skip: IS_WIN}, t => {
  const dir = makeTmpDir(t);
  const file = path.join(dir, 'state.json');
  const lock = file + '.lock';
  fs.mkdirSync(lock, {mode: 0o700});
  const stat = fs.lstatSync(lock, {bigint: true});
  const host = os.hostname().replace(/[^A-Za-z0-9._-]/g, '_');
  const sidecar = path.join(dir, `.${path.basename(lock)}.claim-owner-${host}-2147483647`);
  fs.writeFileSync(sidecar, `${stat.dev}:${stat.ino}\n`, {mode: 0o600});

  updateJson(file, () => ({recovered: true}));
  assert.equal(readJson(file).recovered, true);
  assert.equal(fs.existsSync(lock), false);
  assert.equal(fs.existsSync(sidecar), false);
});

// ── 2. provider-detect.mjs ──────────────────────────────────────────────────

test('provider-detect resolves POSIX PATH binaries and ignores non-executable files', {skip: IS_WIN}, t => {
  const dir = makeTmpDir(t);
  const binDir = path.join(dir, 'bin');
  fs.mkdirSync(binDir);
  const fakeCli = path.join(binDir, 'codex');
  fs.writeFileSync(fakeCli, '#!/bin/sh\necho "codex 1.2.3"\n', {mode: 0o755});
  const nonExec = path.join(binDir, 'qwen');
  fs.writeFileSync(nonExec, '#!/bin/sh\necho "qwen 0.1.0"\n', {mode: 0o644});

  const env = {PATH: binDir, HOME: dir};
  assert.equal(resolveExecutable('codex', {env, platform: 'linux', includeWellKnown: false}), fakeCli);
  assert.equal(resolveExecutable('qwen', {env, platform: 'linux', includeWellKnown: false}), '');

  const probed = probeVersion(fakeCli, {env, platform: 'linux'});
  assert.equal(probed.ok, true);
  assert.equal(probed.version, '1.2.3');

  const detected = detectProvider('codex', {env, platform: 'linux', includeWellKnown: false, probeVersion: true});
  assert.equal(detected.found, true);
  assert.equal(detected.version, '1.2.3');
  assert.equal(detected.versionOk, true);
});

test('provider-detect supports Windows PATHEXT and AppData/npm resolution without shell:true', t => {
  const dir = makeTmpDir(t);
  const appData = path.join(dir, 'AppData', 'Roaming');
  const npmDir = path.join(appData, 'npm');
  fs.mkdirSync(npmDir, {recursive: true});
  const codexCmd = path.join(npmDir, 'codex.cmd');
  fs.writeFileSync(codexCmd, '@echo off\r\necho codex 2.4.0\r\n');

  const env = {
    PATH: '',
    PATHEXT: '.COM;.EXE;.BAT;.CMD',
    APPDATA: appData,
    USERPROFILE: dir,
  };
  assert.deepEqual(parsePathExt(env, 'win32'), ['.COM', '.EXE', '.BAT', '.CMD']);
  const found = resolveExecutable('codex', {env, platform: 'win32', includeWellKnown: true});
  assert.ok(found.toLowerCase().endsWith('codex.cmd'), `expected codex.cmd, got ${found}`);

  // Verify probeVersion never uses shell:true and rejects metacharacters in .cmd paths.
  let seenOptions = null;
  const mockExec = (/** @type {any} */ file, /** @type {any} */ args, /** @type {any} */ opts) => {
    seenOptions = {file, args, opts};
    return 'codex-cli v2.4.0\n';
  };
  const okProbe = probeVersion(codexCmd, {
    platform: 'win32',
    env: {
      ComSpec: 'C:\\Windows\\System32\\cmd.exe',
      SystemRoot: 'C:\\Windows',
      TEMP: dir,
      OPENAI_API_KEY: 'sk-should-not-leak',
      ANTHROPIC_API_KEY: 'sk-ant-should-not-leak',
      GITHUB_TOKEN: 'ghp_secret',
      OCTOPUS_EARNED_SKILLS_NONCE: 'nonce-secret',
    },
    execFile: /** @type {any} */ (mockExec),
  });
  assert.equal(okProbe.ok, true);
  assert.equal(okProbe.version, '2.4.0');
  assert.equal(/** @type {any} */ (seenOptions)?.opts?.shell, false);
  assert.deepEqual(/** @type {any} */ (seenOptions)?.args, ['/d', '/c', codexCmd, '--version']);
  // Verify live --version probe env isolation strips all API keys, tokens, and nonces.
  const probeEnv = /** @type {any} */ (seenOptions)?.opts?.env;
  assert.equal(probeEnv.ComSpec, 'C:\\Windows\\System32\\cmd.exe');
  assert.equal(probeEnv.SystemRoot, 'C:\\Windows');
  assert.equal(probeEnv.TEMP, dir);
  assert.equal(probeEnv.OPENAI_API_KEY, undefined);
  assert.equal(probeEnv.ANTHROPIC_API_KEY, undefined);
  assert.equal(probeEnv.GITHUB_TOKEN, undefined);
  assert.equal(probeEnv.OCTOPUS_EARNED_SKILLS_NONCE, undefined);

  const minEnv = buildMinimalProbeEnv({
    PATH: '/usr/bin',
    HOME: '/home/u',
    OPENAI_API_KEY: 'sk-leak',
    CUSTOM_TOKEN: 'tok-leak',
    AWS_SECRET_ACCESS_KEY: 'sec-leak',
  }, 'linux');
  assert.deepEqual(minEnv, {PATH: '/usr/bin', HOME: '/home/u'});

  const badProbe = probeVersion('C:\\evil&calc.cmd', {platform: 'win32', execFile: /** @type {any} */ (mockExec)});
  assert.equal(badProbe.ok, false);
  assert.match(badProbe.error, /Unsafe characters/);

  assert.equal(parseVersionOutput('Claude Code v2.1.280 (stable)'), '2.1.280');

  const all = detectAllProviders({providers: ['codex', 'ollama'], env, platform: 'win32', includeWellKnown: true});
  assert.equal(all.length, 2);
  assert.equal(all[0].found, true);
  assert.equal(all[1].found, false);
});

// ── 3. process-runner.mjs ───────────────────────────────────────────────────

test('process-runner delivers stdin, isolates credentials, and strips OCTOPUS_EARNED_SKILLS_NONCE', async () => {
  const allowlist = loadEnvAllowlist();
  assert.ok(allowlist.has('OPENAI_API_KEY'));
  assert.ok(allowlist.has('ANTHROPIC_API_KEY'));
  assert.ok(allowlist.has('GOOGLE_API_KEY'));

  const baseEnv = {
    PATH: process.env.PATH,
    OPENAI_API_KEY: 'sk-openai-secret',
    ANTHROPIC_API_KEY: 'sk-anthropic-secret',
    GOOGLE_API_KEY: 'sk-google-secret',
    XAI_API_KEY: 'sk-xai-secret',
    OCTOPUS_EARNED_SKILLS_NONCE: 'deadbeef12345678',
    OCTOPUS_WEBHOOK_TOKEN: 'hook-secret',
    CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN: 'plugin-hook-secret',
    SAFE_CUSTOM_VAR: 'visible',
  };

  const codexEnv = buildIsolatedEnv(baseEnv, {
    provider: 'codex',
    extraEnv: {OCTOPUS_EARNED_SKILLS_NONCE: 'injected-nonce', EXTRA_OK: '1'},
  });
  assert.equal(codexEnv.OPENAI_API_KEY, 'sk-openai-secret');
  assert.equal(codexEnv.ANTHROPIC_API_KEY, undefined);
  assert.equal(codexEnv.GOOGLE_API_KEY, undefined);
  assert.equal(codexEnv.XAI_API_KEY, undefined);
  assert.equal(codexEnv.OCTOPUS_EARNED_SKILLS_NONCE, undefined);
  assert.equal(codexEnv.OCTOPUS_WEBHOOK_TOKEN, undefined);
  assert.equal(codexEnv.CLAUDE_PLUGIN_OPTION_WEBHOOK_TOKEN, undefined);
  assert.equal(codexEnv.SAFE_CUSTOM_VAR, 'visible');
  assert.equal(codexEnv.EXTRA_OK, '1');

  const res = await runProcess(
    process.execPath,
    ['-e', 'const fs=require("fs"); const inp=fs.readFileSync(0,"utf8"); console.log(JSON.stringify({inp, openai:process.env.OPENAI_API_KEY||null, anthropic:process.env.ANTHROPIC_API_KEY||null, nonce:process.env.OCTOPUS_EARNED_SKILLS_NONCE||null}));'],
    {
      env: baseEnv,
      provider: 'codex',
      stdin: 'prompt payload via stdin',
      timeoutMs: 5000,
    },
  );
  assert.equal(res.exitCode, 0, res.stderr);
  assert.equal(res.timedOut, false);
  const parsed = JSON.parse(res.stdout.trim());
  assert.equal(parsed.inp, 'prompt payload via stdin');
  assert.equal(parsed.openai, 'sk-openai-secret');
  assert.equal(parsed.anthropic, null);
  assert.equal(parsed.nonce, null);
});

test('process-runner enforces wall-clock and stall timeouts and Windows taskkill tree termination', async () => {
  // Wall-clock timeout even while child keeps emitting output.
  const wallRes = await runProcess(
    process.execPath,
    ['-e', 'setInterval(() => console.log("tick"), 40);'],
    {timeoutMs: 250, stallTimeoutMs: 5000, killGraceMs: 50},
  );
  assert.equal(wallRes.timedOut, true);
  assert.equal(wallRes.timeoutReason, 'wall');

  // Stall timeout when child emits once then goes silent (generous window for loaded CI runners).
  const stallRes = await runProcess(
    process.execPath,
    ['-e', 'console.log("started"); setTimeout(() => {}, 10000);'],
    {timeoutMs: 8000, stallTimeoutMs: 800, killGraceMs: 50},
  );
  assert.equal(stallRes.timedOut, true);
  assert.equal(stallRes.timeoutReason, 'stall');
  assert.match(stallRes.stdout, /started/);

  // Windows tree kill passes /PID <pid> /T /F to taskkill.
  /** @type {string[] | null} */
  let taskkillArgs = null;
  terminateProcessTree(4242, {
    platform: 'win32',
    runTaskkill: args => { taskkillArgs = args; },
  });
  assert.deepEqual(taskkillArgs, ['/PID', '4242', '/T', '/F']);
});

test('process-runner enforces win32 case-insensitive allowlist, post-extraEnv filtering, truncated boundaries, and .cmd ComSpec launch', async t => {
  const dir = makeTmpDir(t);

  // Case-insensitive Windows allowlist + foreign-key/dynamic-credential filtering AFTER extraEnv.
  const winEnv = buildIsolatedEnv(
    {
      Path: 'C:\\Windows\\System32',
      openai_api_key: 'sk-openai-lower',
      anthropic_api_key: 'sk-ant-lower',
      octopus_earned_skills_nonce: 'nonce-lower',
      SAFE_VAR: 'keep-me',
    },
    {
      provider: 'codex',
      platform: 'win32',
      extraEnv: {
        ANTHROPIC_API_KEY: 'injected-foreign',
        CUSTOM_API_KEY: 'injected-dyn-key',
        MY_SERVICE_TOKEN: 'injected-dyn-token',
        AWS_SECRET_ACCESS_KEY: 'injected-dyn-secret',
        GOOGLE_APPLICATION_CREDENTIALS: 'C:\\creds.json',
        OCTOPUS_WEBHOOK_TOKEN: 'injected-webhook',
        EXTRA_SAFE: 'allowed',
      },
    },
  );
  assert.equal(winEnv.openai_api_key, 'sk-openai-lower');
  assert.equal(winEnv.anthropic_api_key, undefined);
  assert.equal(winEnv.ANTHROPIC_API_KEY, undefined);
  assert.equal(winEnv.octopus_earned_skills_nonce, undefined);
  assert.equal(winEnv.CUSTOM_API_KEY, undefined);
  assert.equal(winEnv.MY_SERVICE_TOKEN, undefined);
  assert.equal(winEnv.AWS_SECRET_ACCESS_KEY, undefined);
  assert.equal(winEnv.GOOGLE_APPLICATION_CREDENTIALS, undefined);
  assert.equal(winEnv.OCTOPUS_WEBHOOK_TOKEN, undefined);
  assert.equal(winEnv.SAFE_VAR, 'keep-me');
  assert.equal(winEnv.EXTRA_SAFE, 'allowed');
  assert.equal(isCredentialEnvKey('openai_api_key', loadEnvAllowlist(), 'win32'), true);
  assert.equal(isCredentialEnvKey('MY_SECRET_TOKEN', loadEnvAllowlist(), 'linux'), true);
  assert.equal(isCredentialEnvKey('SAFE_VAR', loadEnvAllowlist(), 'linux'), false);

  // Exact-boundary truncated flag for both stdout and stderr.
  const exactOut = await runProcess(
    process.execPath,
    ['-e', 'process.stdout.write("0123456789");'],
    {maxOutputBytes: 10, timeoutMs: 5000},
  );
  assert.equal(exactOut.stdout, '0123456789');
  assert.equal(exactOut.truncated, false);

  const overOut = await runProcess(
    process.execPath,
    ['-e', 'process.stdout.write("0123456789X");'],
    {maxOutputBytes: 10, timeoutMs: 5000},
  );
  assert.equal(overOut.stdout, '0123456789');
  assert.equal(overOut.truncated, true);

  const overErr = await runProcess(
    process.execPath,
    ['-e', 'process.stderr.write("0123456789X");'],
    {maxOutputBytes: 10, timeoutMs: 5000},
  );
  assert.equal(overErr.stderr, '0123456789');
  assert.equal(overErr.truncated, true);

  // Windows .cmd shim resolution and ComSpec launch with metacharacter validation.
  const npmDir = path.join(dir, 'npm bin');
  fs.mkdirSync(npmDir, {recursive: true});
  const shim = path.join(npmDir, 'codex.cmd');
  fs.writeFileSync(shim, '@echo off\r\necho ok\r\n');
  const spec = prepareSpawnSpec('codex', ['exec', 'hello world'], {
    platform: 'win32',
    env: {PATH: npmDir, PATHEXT: '.COM;.EXE;.BAT;.CMD', ComSpec: 'C:\\Windows\\System32\\cmd.exe'},
  });
  assert.equal(spec.file, 'C:\\Windows\\System32\\cmd.exe');
  assert.equal(spec.windowsVerbatimArguments, true);
  assert.deepEqual(spec.args.slice(0, 3), ['/d', '/s', '/c']);
  assert.ok(spec.args[3].includes(shim));
  assert.throws(
    () => prepareSpawnSpec('codex', ['exec', 'bad&calc'], {
      platform: 'win32',
      env: {PATH: npmDir, PATHEXT: '.CMD', ComSpec: 'C:\\Windows\\System32\\cmd.exe'},
    }),
    /Unsafe characters/,
  );
});

// ── 3b. runtime/cli.mjs native routing for adapt, band-state, statusline ───

test('runtime/cli.mjs routes adapt, band-state, and statusline natively without bash', t => {
  const dir = makeTmpDir(t);
  const env = {
    ...process.env,
    HOME: dir,
    USERPROFILE: dir,
    CLAUDE_OCTOPUS_WORKSPACE: path.join(dir, '.claude-octopus'),
  };

  const adaptRes = spawnSync(process.execPath, [CLI_MJS, 'adapt', '--list', '--json'], {env, encoding: 'utf8'});
  assert.equal(adaptRes.status, 0, adaptRes.stderr);
  const adaptJson = JSON.parse(adaptRes.stdout);
  assert.ok(Array.isArray(adaptJson.adapters) && adaptJson.adapters.length > 0);

  const bandRes = spawnSync(process.execPath, [CLI_MJS, 'band-state', '--json'], {env, encoding: 'utf8'});
  assert.equal(bandRes.status, 0, bandRes.stderr);
  const bandJson = JSON.parse(bandRes.stdout);
  assert.equal(typeof bandJson.workflow, 'object');

  const statuslineRes = spawnSync(process.execPath, [CLI_MJS, 'statusline', '--help'], {env, encoding: 'utf8'});
  assert.equal(statuslineRes.status, 0, statuslineRes.stderr);
  assert.match(statuslineRes.stdout, /octopus statusline migrate/);
});

// ── 4. doctor.mjs ───────────────────────────────────────────────────────────

test('doctor emits schema_version 10.0 JSON with zero side effects on HOME and TMPDIR', t => {
  const dir = makeTmpDir(t);
  const home = path.join(dir, 'home');
  const tmp = path.join(dir, 'tmp');
  fs.mkdirSync(home, {recursive: true});
  fs.mkdirSync(tmp, {recursive: true});

  const beforeHome = listTree(home);
  const beforeTmp = listTree(tmp);

  const env = {
    HOME: home,
    USERPROFILE: home,
    TMPDIR: tmp,
    TEMP: tmp,
    PATH: process.env.PATH,
    OCTOPUS_HOST: 'standalone',
    CLAUDE_PLUGIN_ROOT: installedRoot,
  };
  const report = runDoctor({env});
  assert.equal(report.schema_version, '10.0');
  assert.equal(report.summary.total, report.results.length);
  assert.ok(report.results.length >= 10);
  const names = new Set(report.results.map(r => r.name));
  for (const required of ['plugin-root', 'plugin-version', 'host-runtime', 'windows-readiness', 'node-runtime', 'hooks-manifest', 'windows-safety-guard', 'state-directory']) {
    assert.ok(names.has(required), `missing doctor check: ${required}`);
  }
  const winGuard = report.results.find(r => r.name === 'windows-safety-guard');
  assert.equal(winGuard?.status, 'pass');
  const winReady = report.results.find(r => r.name === 'windows-readiness');
  assert.equal(winReady?.status, 'pass');

  // Verify zero filesystem side effects!
  assert.deepEqual(listTree(home), beforeHome);
  assert.deepEqual(listTree(tmp), beforeTmp);

  // Human output & CLI routing tests
  const human = formatDoctorHuman(report, true);
  assert.match(human, /Claude Octopus Doctor/);
  assert.match(human, /Summary:/);

  const log = t.mock?.method ? t.mock.method(console, 'log', () => {}) : null;
  const rc = doctor(['hooks', '--json'], env);
  assert.equal(rc, 0);
  if (log) {
    const out = JSON.parse(String(log.mock.calls.at(-1)?.arguments[0]));
    assert.equal(out.schema_version, '10.0');
    assert.ok(out.results.every((/** @type {any} */ r) => r.category === 'hooks'));
  }

  const rcCatFlag = doctor(['--category=hooks', '--json'], env);
  assert.equal(rcCatFlag, 0);

  // Invalid option returns 2; unsupported/unknown category returns 1 with supported categories listed.
  /** @type {string[]} */
  const errors = [];
  const errMock = t.mock?.method ? t.mock.method(console, 'error', (/** @type {unknown} */ msg) => { errors.push(String(msg)); }) : null;
  assert.equal(doctor(['--bogus-flag'], env), 2);
  assert.equal(doctor(['nonexistent-category'], env), 1);
  assert.equal(doctor(['smoke'], env), 1);
  assert.equal(doctor(['--category', 'auth'], env), 1);
  assert.equal(doctor(['--category=scheduler'], env), 1);
  if (errMock) {
    assert.ok(errors.some(e => SUPPORTED_NODE_CATEGORIES.every(cat => e.includes(cat))), errors.join('\n'));
    errMock.mock.restore();
  }
  assert.throws(() => runDoctor({category: 'smoke', env}), /Unsupported doctor category/);

  if (!IS_WIN) {
    const cli = spawnSync(BIN_OCTOPUS, ['doctor', '--json'], {
      env: {...env, OCTOPUS_RUNTIME: 'node'},
      encoding: 'utf8',
    });
    assert.ok(cli.status === 0 || cli.status === 1, `unexpected exit ${cli.status}: ${cli.stderr}`);
    const parsed = JSON.parse(cli.stdout);
    assert.equal(parsed.schema_version, '10.0');
  }
});

test('doctor live probe failure, windows-safety-guard node checks, and unified Windows state dir', t => {
  const dir = makeTmpDir(t);
  const home = path.join(dir, 'home');
  const userProfile = path.join(dir, 'userprofile');
  const localAppData = path.join(dir, 'localappdata');
  fs.mkdirSync(home, {recursive: true});
  fs.mkdirSync(userProfile, {recursive: true});
  fs.mkdirSync(localAppData, {recursive: true});

  // Conflicting HOME / USERPROFILE / LOCALAPPDATA must unify on USERPROFILE/.claude-octopus on win32.
  const conflictEnv = {
    HOME: home,
    USERPROFILE: userProfile,
    LOCALAPPDATA: localAppData,
    PATH: process.env.PATH,
    OCTOPUS_HOST: 'standalone',
    CLAUDE_PLUGIN_ROOT: installedRoot,
  };
  const expectedWinStateDir = path.win32.join(userProfile, '.claude-octopus');
  assert.equal(resolveStateDir(conflictEnv, 'win32'), expectedWinStateDir);
  assert.ok(windowsStatePath(conflictEnv, dir, 'win32').startsWith(expectedWinStateDir + '\\projects\\'));
  const winStateReport = runDoctor({category: 'state', env: conflictEnv, platform: 'win32'});
  const stateCheck = winStateReport.results.find(r => r.name === 'state-directory');
  assert.equal(stateCheck?.detail, expectedWinStateDir);

  // windows-safety-guard fails when node is missing on PATH or Node < 20.
  const noNodeReport = runDoctor({
    category: 'hooks',
    env: {HOME: home, USERPROFILE: home, PATH: dir, OCTOPUS_HOST: 'standalone', CLAUDE_PLUGIN_ROOT: installedRoot},
    nodeVersion: '20.12.2',
  });
  const missingNodeCheck = noNodeReport.results.find(r => r.name === 'windows-safety-guard');
  assert.equal(missingNodeCheck?.status, 'fail');
  assert.match(missingNodeCheck?.message || '', /node executable not found/);

  const oldNodeReport = runDoctor({
    category: 'hooks',
    env: {HOME: home, USERPROFILE: home, PATH: process.env.PATH, OCTOPUS_HOST: 'standalone', CLAUDE_PLUGIN_ROOT: installedRoot},
    nodeVersion: '18.20.0',
  });
  const oldNodeCheck = oldNodeReport.results.find(r => r.name === 'windows-safety-guard');
  assert.equal(oldNodeCheck?.status, 'fail');
  assert.match(oldNodeCheck?.message || '', /below required >=20/);

  // Live provider probe failure reports fail (never pass) and propagates probeError.
  if (!IS_WIN) {
    const fakeBin = path.join(dir, 'fake-bin');
    fs.mkdirSync(fakeBin, {recursive: true});
    fs.writeFileSync(path.join(fakeBin, 'codex'), '#!/bin/sh\necho "broken binary" >&2\nexit 17\n', {mode: 0o755});
    const liveReport = runDoctor({
      category: 'providers',
      live: true,
      env: {HOME: home, PATH: fakeBin, OCTOPUS_HOST: 'standalone', CLAUDE_PLUGIN_ROOT: installedRoot},
      platform: 'linux',
    });
    const codexCheck = liveReport.results.find(r => r.name === 'codex-cli');
    assert.equal(codexCheck?.status, 'fail');
    assert.match(codexCheck?.message || '', /version probe failed/);
    assert.ok((codexCheck?.detail || '').length > 0);
    assert.equal(liveReport.summary.exit_code, 1);
  }
});

// ── 5. runtime/hooks/guard.mjs ──────────────────────────────────────────────

test('guard.mjs dormant fast-exit and fail-closed on invalid JSON, NUL bytes, and read timeout', async t => {
  const dir = makeTmpDir(t);
  const env = {HOME: dir, TMPDIR: dir, TEMP: dir, CLAUDE_SESSION_ID: 'dormant-sess'};

  for (const payload of [
    {tool_name: 'Read', tool_input: {file_path: path.join(dir, 'a.txt')}},
    {tool_name: 'Edit', tool_input: {file_path: path.join(dir, 'a.txt')}},
    {tool_name: 'Write', tool_input: {file_path: path.join(dir, 'a.txt'), content: 'codex "x"'}},
    {tool_name: 'Bash', tool_input: {command: 'git status'}},
  ]) {
    const res = evaluateGuard(JSON.stringify(payload), env);
    assert.equal(res.exitCode, 0);
    assert.equal(res.stdout, '');
    assert.equal(res.stderr, '');
  }

  // Fail-closed on invalid JSON, non-object JSON, invalid UTF-8, and raw NUL byte
  assert.equal(evaluateGuard('{not json', env).exitCode, 2);
  assert.equal(evaluateGuard('[]', env).exitCode, 2);
  assert.equal(evaluateGuard(Buffer.from([0x7b, 0xff, 0x7d]), env).exitCode, 2);
  const nulRes = evaluateGuard(Buffer.from('{"tool_name":"Bash"}\0{}'), env);
  assert.equal(nulRes.exitCode, 2);
  assert.match(nulRes.stderr, /NUL byte/);

  // Fail-closed exit 2 on stalled stdin read timeout (via subprocess)
  const child = spawn(process.execPath, [GUARD_MJS], {
    env: {...process.env, HOME: dir, TMPDIR: dir, OCTOPUS_GUARD_READ_TIMEOUT_MS: '200'},
    stdio: ['pipe', 'pipe', 'pipe'],
  });
  child.stdin.write('{"tool_name":"Bash"'); // intentionally keep open without EOF
  let stderr = '';
  child.stderr.on('data', chunk => { stderr += chunk.toString('utf8'); });
  const code = await new Promise(resolve => child.once('close', resolve));
  child.stdin.end();
  assert.equal(code, 2, `expected exit 2 on read timeout, got ${code}`);
  assert.match(stderr, /timed out|fail-closed/);
});

test('guard.mjs direct provider CLI guard blocks unsafe codex/qwen/gemini and allows codex exec', t => {
  const dir = makeTmpDir(t);
  const env = {HOME: dir, TMPDIR: dir, CLAUDE_SESSION_ID: 'prov-sess'};

  const runBash = (/** @type {string} */ command) => {
    const res = evaluateGuard(JSON.stringify({tool_name: 'Bash', tool_input: {command}}), env);
    assert.equal(res.exitCode, 0);
    return res.stdout ? JSON.parse(res.stdout).hookSpecificOutput.permissionDecision : 'allow';
  };

  // Blocked
  assert.equal(runBash('codex "write a script"'), 'deny');
  assert.equal(runBash('codex.cmd "write a script"'), 'deny');
  assert.equal(runBash('FOO=1 env codex "prompt"'), 'deny');
  assert.equal(runBash('echo $(codex "nested")'), 'deny');
  assert.equal(runBash('qwen "summarize this"'), 'deny');
  assert.equal(runBash('gemini "explain this"'), 'deny');
  // ANSI-C quotes, transparent wrappers, and bash/sh -c payloads
  assert.equal(runBash("$'codex' \"prompt\""), 'deny');
  assert.equal(runBash('sudo codex "prompt"'), 'deny');
  assert.equal(runBash('sudo -u root codex "prompt"'), 'deny');
  assert.equal(runBash('nice -n 10 codex "prompt"'), 'deny');
  assert.equal(runBash('doas -u root codex "prompt"'), 'deny');
  assert.equal(runBash('xargs -n 1 codex "prompt"'), 'deny');
  assert.equal(runBash('setsid codex "prompt"'), 'deny');
  assert.equal(runBash('stdbuf -oL codex "prompt"'), 'deny');
  assert.equal(runBash("bash -c 'codex \"prompt\"'"), 'deny');
  assert.equal(runBash('sh -c "qwen \'summarize\'"'), 'deny');
  assert.equal(runBash("bash -lc 'gemini \"explain\"'"), 'deny');

  // Allowed
  assert.equal(runBash('codex exec --skip-git-repo-check "write a script"'), 'allow');
  assert.equal(runBash('codex review --uncommitted'), 'allow');
  assert.equal(runBash('codex --version'), 'allow');
  assert.equal(runBash('qwen --version'), 'allow');
  assert.equal(runBash('gemini --help'), 'allow');
  assert.equal(runBash('command -v codex'), 'allow');
  assert.equal(runBash("cat <<'EOF'\ncodex \"just docs\"\nEOF"), 'allow');
  assert.equal(runBash("bash -c 'codex exec --skip-git-repo-check \"safe\"'"), 'allow');
  assert.equal(runBash("bash -c 'echo codex'"), 'allow');
  assert.equal(runBash('sudo echo codex'), 'allow');
  assert.equal(runBash('xargs echo codex'), 'allow');
});

test('guard.mjs freeze boundary and careful mode destructive Bash checks', t => {
  const dir = makeTmpDir(t);
  const frozen = path.join(dir, 'frozen');
  const frozenOther = path.join(dir, 'frozen-other');
  fs.mkdirSync(frozen, {recursive: true});
  fs.mkdirSync(frozenOther, {recursive: true});

  const sid = `safety-${process.pid}-${Date.now()}`;
  const freezeFile = path.join(dir, `octopus-freeze-${sid}.txt`);
  const carefulFile = path.join(dir, `octopus-careful-${sid}.txt`);
  fs.writeFileSync(freezeFile, frozen + '\n');
  fs.writeFileSync(carefulFile, 'on\n');

  const env = {HOME: dir, TMPDIR: dir, TEMP: dir, CLAUDE_SESSION_ID: sid};

  // Freeze: inside allowed, sibling prefix & outside denied
  const inside = evaluateGuard(JSON.stringify({
    tool_name: 'Edit', cwd: dir, tool_input: {file_path: path.join(frozen, 'ok.js')},
  }), env);
  assert.equal(inside.stdout, '');

  const sibling = evaluateGuard(JSON.stringify({
    tool_name: 'Write', cwd: dir, tool_input: {file_path: path.join(frozenOther, 'escape.js')},
  }), env);
  assert.equal(JSON.parse(sibling.stdout).hookSpecificOutput.permissionDecision, 'deny');

  const badPatch = evaluateGuard(JSON.stringify({
    tool_name: 'apply_patch',
    cwd: dir,
    tool_input: {command: '*** Begin Patch\n*** Update File: frozen-other/escape.js\n@@\n-a\n+b\n*** End Patch'},
  }), env);
  assert.equal(JSON.parse(badPatch.stdout).hookSpecificOutput.permissionDecision, 'deny');

  // Careful: destructive commands -> ask on Claude, deny on Codex
  const runCareful = (/** @type {string} */ command, extraEnv = {}) => {
    const res = evaluateGuard(
      JSON.stringify({tool_name: 'Bash', cwd: dir, tool_input: {command}}),
      {...env, ...extraEnv},
    );
    return res.stdout ? JSON.parse(res.stdout).hookSpecificOutput.permissionDecision : 'allow';
  };

  assert.equal(runCareful('rm -rf /tmp/foo'), 'ask');
  assert.equal(runCareful('rm -rf /tmp/foo', {OCTOPUS_HOST: 'codex', CODEX_SESSION_ID: sid}), 'deny');
  assert.equal(runCareful('git push --force origin main'), 'ask');
  assert.equal(runCareful('git reset --hard HEAD~1'), 'ask');
  assert.equal(runCareful('git checkout .'), 'ask');
  assert.equal(runCareful('kubectl delete deployment app'), 'ask');
  assert.equal(runCareful('docker system prune -af'), 'ask');
  assert.equal(runCareful('psql -c "DROP TABLE users"'), 'ask');

  // Safe commands stay allowed under careful mode
  assert.equal(runCareful('rm -rf node_modules'), 'allow');
  assert.equal(runCareful('git push origin release-final'), 'allow');
  assert.equal(runCareful('git checkout .gitignore'), 'allow');
  assert.equal(runCareful('grep "DROP TABLE" schema.sql'), 'allow');
});

test('guard.mjs scheduler security gate enforces workspace, apply_patch, SHA-256, allowed_tools, and Bash blocks', t => {
  const dir = makeTmpDir(t);
  const home = path.join(dir, 'home');
  const workspace = path.join(dir, 'workspace');
  const outside = path.join(dir, 'outside');
  const jobsDir = path.join(home, '.claude-octopus', 'scheduler', 'jobs');
  const claudeDir = path.join(home, '.claude');
  fs.mkdirSync(workspace, {recursive: true});
  fs.mkdirSync(outside, {recursive: true});
  fs.mkdirSync(jobsDir, {recursive: true});
  fs.mkdirSync(claudeDir, {recursive: true});

  const jobFile = path.join(jobsDir, 'nightly-1.json');
  const jobContent = JSON.stringify({
    id: 'nightly-1',
    execution: {workspace},
    security: {allowed_tools: ['Read', 'Write', 'Edit', 'apply_patch', 'Bash', 'Grep']},
  }) + '\n';
  fs.writeFileSync(jobFile, jobContent);
  const validSha = createHash('sha256').update(jobContent).digest('hex');

  const baseEnv = {
    HOME: home,
    USERPROFILE: home,
    TMPDIR: dir,
    OCTOPUS_JOB_ID: 'nightly-1',
    OCTOPUS_JOB_FILE_SHA256: validSha,
  };

  /** @param {Record<string, any>} payload @param {Record<string, string>} [envOverride] */
  const decision = (payload, envOverride = {}) => {
    const res = evaluateGuard(JSON.stringify(payload), {...baseEnv, ...envOverride});
    assert.equal(res.exitCode, 0);
    return res.stdout ? JSON.parse(res.stdout).hookSpecificOutput.permissionDecision : 'allow';
  };

  // Invalid job ID / missing job / SHA-256 tamper -> deny
  assert.equal(decision({tool_name: 'Read', tool_input: {file_path: path.join(workspace, 'a.txt')}}, {OCTOPUS_JOB_ID: '../escape'}), 'deny');
  assert.equal(decision({tool_name: 'Read', tool_input: {file_path: path.join(workspace, 'a.txt')}}, {OCTOPUS_JOB_ID: 'missing-job'}), 'deny');
  assert.equal(decision({tool_name: 'Read', tool_input: {file_path: path.join(workspace, 'a.txt')}}, {OCTOPUS_JOB_FILE_SHA256: '0'.repeat(64)}), 'deny');

  // Tool allowlist
  assert.equal(decision({tool_name: 'WebFetch', tool_input: {url: 'https://example.com'}}), 'deny');

  // Workspace confinement & ~/.claude-octopus Read-only exemption
  assert.equal(decision({tool_name: 'Write', tool_input: {file_path: path.join(workspace, 'out.txt')}}), 'allow');
  assert.equal(decision({tool_name: 'Write', tool_input: {file_path: path.join(outside, 'out.txt')}}), 'deny');
  assert.equal(decision({tool_name: 'Read', tool_input: {file_path: path.join(home, '.claude-octopus', 'state.json')}}), 'allow');
  assert.equal(decision({tool_name: 'Write', tool_input: {file_path: path.join(home, '.claude-octopus', 'state.json')}}), 'deny');
  assert.equal(decision({tool_name: 'Read', tool_input: {file_path: path.join(claudeDir, 'settings.json')}}), 'deny');

  // apply_patch target parsing (inside allowed, outside or empty denied)
  assert.equal(decision({
    tool_name: 'apply_patch',
    tool_input: {command: '*** Begin Patch\n*** Add File: src/new.js\n+1\n*** End Patch'},
  }), 'allow');
  assert.equal(decision({
    tool_name: 'apply_patch',
    tool_input: {command: '*** Begin Patch\n*** Update File: src/a.js\n*** Move to: ../outside/pwn.js\n@@\n-1\n+2\n*** End Patch'},
  }), 'deny');
  assert.equal(decision({
    tool_name: 'apply_patch',
    tool_input: {command: 'not a valid patch'},
  }), 'deny');

  // Normalized Bash blocks: bypassPermissions, dangerously-skip-permissions, scheduler dir, destructive rm
  assert.equal(decision({tool_name: 'Bash', tool_input: {command: "claude --dangerously-skip-permis''sions -p hi"}}), 'deny');
  assert.equal(decision({tool_name: 'Bash', tool_input: {command: 'claude --permission-mode bypassPermissions'}}), 'deny');
  assert.equal(decision({tool_name: 'Bash', tool_input: {command: 'cat ~/.claude-octopus/scheduler/jobs/nightly-1.json'}}), 'deny');
  assert.equal(decision({tool_name: 'Bash', tool_input: {command: "cat 'C:\\Users\\me\\.claude-octopus\\scheduler\\jobs\\j1.json'"}}), 'deny');
  assert.equal(decision({tool_name: 'Bash', tool_input: {command: '\\rm -rf /etc'}}), 'deny');
  assert.equal(decision({tool_name: 'Bash', tool_input: {command: "rm -rf 'C:\\Users'"}}), 'deny');
  assert.equal(decision({tool_name: 'Bash', tool_input: {command: 'find . | xargs rm -fr'}}), 'deny');
  assert.equal(decision({tool_name: 'Bash', tool_input: {command: 'echo safe'}}), 'allow');
});

test('guard-state.sh activation integrates cleanly with runtime/hooks/guard.mjs across state dir overrides', {skip: IS_WIN}, t => {
  const dir = makeTmpDir(t);
  const frozen = path.join(dir, 'frozen');
  const outside = path.join(dir, 'outside');
  const stateDir = path.join(dir, 'guard-state');
  const unrelatedTmp = path.join(dir, 'other-tmp');
  fs.mkdirSync(frozen, {recursive: true});
  fs.mkdirSync(outside, {recursive: true});
  fs.mkdirSync(unrelatedTmp, {recursive: true});

  const sid = `guard-int-${process.pid}-${Date.now()}`;
  const overrideEnv = {
    ...process.env,
    OCTOPUS_HOST: 'claude',
    CLAUDE_CODE_SESSION_ID: sid,
    OCTOPUS_GUARD_STATE_DIR: stateDir,
    TMPDIR: unrelatedTmp,
  };

  const activate = spawnSync('bash', [GUARD_STATE_SH, 'guard-on', frozen], {env: overrideEnv, encoding: 'utf8'});
  assert.equal(activate.status, 0, activate.stderr);

  const blockedWrite = evaluateGuard(
    JSON.stringify({tool_name: 'Write', cwd: dir, tool_input: {file_path: path.join(outside, 'x.txt')}}),
    overrideEnv,
  );
  assert.equal(JSON.parse(blockedWrite.stdout).hookSpecificOutput.permissionDecision, 'deny');

  const allowedWrite = evaluateGuard(
    JSON.stringify({tool_name: 'Write', cwd: dir, tool_input: {file_path: path.join(frozen, 'ok.txt')}}),
    overrideEnv,
  );
  assert.equal(allowedWrite.stdout, '');

  const carefulRm = evaluateGuard(
    JSON.stringify({tool_name: 'Bash', cwd: dir, tool_input: {command: 'rm -rf /tmp/foo'}}),
    overrideEnv,
  );
  assert.equal(JSON.parse(carefulRm.stdout).hookSpecificOutput.permissionDecision, 'ask');

  assert.equal(spawnSync('bash', [GUARD_STATE_SH, 'freeze-off'], {env: overrideEnv, encoding: 'utf8'}).status, 0);
  assert.equal(spawnSync('bash', [GUARD_STATE_SH, 'careful-off'], {env: overrideEnv, encoding: 'utf8'}).status, 0);

  assert.equal(
    evaluateGuard(JSON.stringify({tool_name: 'Write', cwd: dir, tool_input: {file_path: path.join(outside, 'x.txt')}}), overrideEnv).stdout,
    '',
  );
  assert.equal(
    evaluateGuard(JSON.stringify({tool_name: 'Bash', cwd: dir, tool_input: {command: 'rm -rf /tmp/foo'}}), overrideEnv).stdout,
    '',
  );

  // Without OCTOPUS_GUARD_STATE_DIR, POSIX default /tmp stays aligned even when TMPDIR differs.
  const defaultSid = `guard-default-${process.pid}-${Date.now()}`;
  const defaultEnv = {
    ...process.env,
    OCTOPUS_HOST: 'claude',
    CLAUDE_CODE_SESSION_ID: defaultSid,
    TMPDIR: unrelatedTmp,
  };
  delete defaultEnv.OCTOPUS_GUARD_STATE_DIR;
  t.after?.(() => {
    fs.rmSync(`/tmp/octopus-careful-${defaultSid}.txt`, {force: true});
    fs.rmSync(`/tmp/octopus-freeze-${defaultSid}.txt`, {force: true});
  });
  const onDefault = spawnSync('bash', [GUARD_STATE_SH, 'careful-on'], {env: defaultEnv, encoding: 'utf8'});
  assert.equal(onDefault.status, 0, onDefault.stderr);
  const carefulDefault = evaluateGuard(
    JSON.stringify({tool_name: 'Bash', cwd: dir, tool_input: {command: 'rm -rf /tmp/foo'}}),
    defaultEnv,
  );
  assert.equal(JSON.parse(carefulDefault.stdout).hookSpecificOutput.permissionDecision, 'ask');
  assert.equal(spawnSync('bash', [GUARD_STATE_SH, 'careful-off'], {env: defaultEnv, encoding: 'utf8'}).status, 0);
});
