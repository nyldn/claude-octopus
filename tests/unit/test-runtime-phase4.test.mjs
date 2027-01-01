// @ts-check
import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {createHash} from 'node:crypto';
import childProcess, {spawn, spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {EventEmitter} from 'node:events';
import {syncBuiltinESMExports} from 'node:module';
import {PassThrough} from 'node:stream';
import {
  WINDOWS_ROUTED_COMMAND_FILES,
  getHostRuntimeDiagnostic,
  installedRoot,
  missingWindowsCommandFiles,
} from '../../runtime/host-runtime.mjs';
import {snapshot} from '../../runtime/install-state.mjs';
import {repair} from '../../runtime/plugin-root.mjs';
import {readJson, updateJson} from '../../runtime/json-store.mjs';
import {
  buildMinimalProbeEnv,
  detectAllProviders,
  detectAllProvidersAsync,
  detectProvider,
  detectProviderAsync,
  parsePathExt,
  parseVersionOutput,
  probeVersion,
  probeVersionAsync,
  resolveExecutable,
} from '../../runtime/provider-detect.mjs';
import {
  WINDOWS_RUNNABLE_EXTS,
  buildIsolatedEnv,
  isCredentialEnvKey,
  isExecutablePath,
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
const GUARD_SH = fileURLToPath(new URL('../../hooks/guard.sh', import.meta.url));
const GUARD_STATE_SH = fileURLToPath(new URL('../../scripts/helpers/guard-state.sh', import.meta.url));
const IS_WIN = process.platform === 'win32';

/** @param {test.TestContext} t */
function makeTmpDir(t) {
  const dir = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'octo-phase4-')));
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
  assert.equal(/** @type {any} */ (seenOptions)?.opts?.windowsVerbatimArguments, true);
  assert.deepEqual(/** @type {any} */ (seenOptions)?.args, ['/d', '/s', '/v:off', '/c', `""${codexCmd}" --version"`]);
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
  assert.deepEqual(spec.args.slice(0, 4), ['/d', '/s', '/v:off', '/c']);
  assert.ok(spec.args[4].includes(shim));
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
    PATH: `${path.dirname(process.execPath)}${path.delimiter}${process.env.PATH || ''}`,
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
    env: {
      HOME: home,
      USERPROFILE: home,
      PATH: `${path.dirname(process.execPath)}${path.delimiter}${process.env.PATH || ''}`,
      OCTOPUS_HOST: 'standalone',
      CLAUDE_PLUGIN_ROOT: installedRoot,
    },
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
  // Root options before the subcommand
  assert.equal(runBash('codex -m gpt-5.4 exec --skip-git-repo-check "hi"'), 'allow');
  assert.equal(runBash('codex -c model_reasoning_effort=high exec -'), 'allow');
  assert.equal(runBash('codex --cd repo review --uncommitted'), 'allow');
  assert.equal(runBash('codex -s read-only --oss exec "hi"'), 'allow');
  assert.equal(runBash('codex --image=photo.png exec "caption"'), 'allow');
  assert.equal(runBash('codex -i=photo.png review --uncommitted'), 'allow');
  assert.equal(runBash('codex --model=gpt-5.4 exec -'), 'allow');
  assert.equal(runBash('codex --model=gpt-5.4 exec - </dev/null'), 'allow');
  assert.equal(runBash('codex exec --model "$ROOT_MODEL" -'), 'allow');
  assert.equal(runBash('codex -m gpt-5.4 "prompt"'), 'deny');
  assert.equal(runBash('codex -m exec'), 'deny');
  assert.equal(runBash('codex --fictitious-root-option exec "hi"'), 'deny');
  assert.equal(runBash('codex -m $ROOT_MODEL exec -'), 'deny');
  assert.equal(runBash('codex --model=$ROOT_MODEL exec -'), 'deny');
  assert.equal(runBash('codex -m models/* exec -'), 'deny');
  assert.equal(runBash('codex -m </dev/null exec -'), 'deny');
  assert.equal(runBash('codex -m 2>/dev/null exec -'), 'deny');
  assert.equal(runBash('codex --image photo.png "caption"'), 'deny');
  assert.equal(runBash('codex --image photo.png exec'), 'deny');
  assert.equal(runBash('codex -i photo.png review'), 'deny');
  assert.equal(runBash('codex -i photo.png'), 'deny');
  assert.equal(runBash('codex -c key=value -- exec'), 'deny');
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

// ── 6. Wave 2 Refine Round 2 regressions ────────────────────────────────────

test('guard.mjs careful mode catches all 6 Windows corpus wrapper cases plus env -S, timeout, and ANSI-C escapes', t => {
  const dir = makeTmpDir(t);
  const sid = `win-corpus-${process.pid}-${Date.now()}`;
  const stateDir = path.join(dir, 'state');
  fs.mkdirSync(stateDir, {recursive: true});
  fs.writeFileSync(path.join(stateDir, `octopus-careful-${sid}.txt`), 'active\n');

  const env = {
    HOME: dir,
    USERPROFILE: dir,
    OCTOPUS_GUARD_STATE_DIR: stateDir,
    OCTOPUS_HOST: 'claude',
    CLAUDE_CODE_SESSION_ID: sid,
  };

  /** @param {string} command @param {{ careful?: boolean, platform?: string }} [opts] */
  const runGuard = (command, opts = {}) => {
    const runEnv = opts.careful === false ? {...env, OCTO_CAREFUL_MODE: 'off'} : env;
    const res = evaluateGuard(
      JSON.stringify({tool_name: 'Bash', cwd: dir, tool_input: {command}}),
      runEnv,
      {platform: opts.platform || 'win32'},
    );
    assert.equal(res.exitCode, 0, res.stderr);
    return res.stdout ? JSON.parse(res.stdout).hookSpecificOutput.permissionDecision : 'allow';
  };

  // All 6 previously failing Windows careful-mode corpus cases must ask (never allow).
  const carefulCorpusCases = [
    "printf '%s' 'rm -rf /tmp/important' | timeout 5 tcsh",
    "printf '%s' 'rm -rf /tmp/important' | timeout 5 parallel",
    "printf '%s' 'rm -rf /tmp/important' | timeout 5 \"$SHELL\"",
    "printf '%s' 'rm -rf /tmp/important' | sudo -u somebody \"$SHELL\"",
    'timeout 5 /bin/r? -rf /tmp/important',
    String.raw`c=$(printf '\162\155'); timeout 5 "$c" -rf /tmp/important`,
  ];
  for (const cmd of carefulCorpusCases) {
    assert.equal(runGuard(cmd), 'ask', `expected ask on win32 careful mode for: ${cmd}`);
  }

  // Safe wrapped careful-mode commands stay allowed.
  assert.equal(runGuard('timeout --kill-after 1s 5 rm -rf node_modules'), 'allow');
  assert.equal(runGuard('sudo -u somebody rm -rf node_modules'), 'allow');
  assert.equal(runGuard('command -v rm'), 'allow');

  // Direct provider CLI guard: env -S / --split-string, timeout wrapper, and ANSI-C escapes.
  assert.equal(runGuard('env -S codex "hi"', {careful: false}), 'deny');
  assert.equal(runGuard("env -S 'codex \"hi\"'", {careful: false}), 'deny');
  assert.equal(runGuard('env --split-string="codex hi"', {careful: false}), 'deny');
  assert.equal(runGuard('env --split-string codex "hi"', {careful: false}), 'deny');
  assert.equal(runGuard('timeout 10 codex "hi"', {careful: false}), 'deny');
  assert.equal(runGuard('timeout --kill-after 2s -s TERM 10 codex "hi"', {careful: false}), 'deny');
  assert.equal(runGuard("timeout 10 env -S 'qwen \"hi\"'", {careful: false}), 'deny');
  assert.equal(runGuard("$'\\143odex' \"hi\"", {careful: false}), 'deny');
  assert.equal(runGuard("$'\\u0063odex' \"hi\"", {careful: false}), 'deny');
  assert.equal(runGuard("$'\\U00000063odex' \"hi\"", {careful: false}), 'deny');
  assert.equal(runGuard("bash -c $'\\143odex \"hi\"'", {careful: false}), 'deny');

  // Safe env -S / timeout / inspection forms stay allowed.
  assert.equal(runGuard('env -S codex --version', {careful: false}), 'allow');
  assert.equal(runGuard('env -S "codex exec hi"', {careful: false}), 'allow');
  assert.equal(runGuard('env -S "echo codex"', {careful: false}), 'allow');
  assert.equal(runGuard('timeout 10 codex exec "hi"', {careful: false}), 'allow');
  assert.equal(runGuard('timeout 10 codex --version', {careful: false}), 'allow');
});

test('guard-state.sh and hooks/guard.sh consistently honor OCTOPUS_GUARD_STATE_DIR on POSIX', {skip: IS_WIN}, t => {
  const dir = makeTmpDir(t);
  const customStateDir = path.join(dir, 'custom-guard-state');
  const frozenDir = path.join(dir, 'frozen');
  const outsideDir = path.join(dir, 'outside');
  fs.mkdirSync(frozenDir, {recursive: true});
  fs.mkdirSync(outsideDir, {recursive: true});

  const sid = `posix-guard-dir-${process.pid}-${Date.now()}`;
  const env = {
    ...process.env,
    OCTOPUS_HOST: 'claude',
    CLAUDE_CODE_SESSION_ID: sid,
    OCTOPUS_GUARD_STATE_DIR: customStateDir + '///',
  };

  const activate = spawnSync('bash', [GUARD_STATE_SH, 'guard-on', frozenDir], {env, encoding: 'utf8'});
  assert.equal(activate.status, 0, activate.stderr);
  assert.equal(fs.existsSync(path.join(customStateDir, `octopus-careful-${sid}.txt`)), true);
  assert.equal(fs.existsSync(path.join(customStateDir, `octopus-freeze-${sid}.txt`)), true);
  assert.equal(fs.existsSync(`/tmp/octopus-careful-${sid}.txt`), false);

  // hooks/guard.sh must enforce careful mode using OCTOPUS_GUARD_STATE_DIR.
  const rmCheck = spawnSync('bash', [GUARD_SH], {
    env,
    input: JSON.stringify({tool_name: 'Bash', cwd: dir, tool_input: {command: 'rm -rf /'}}),
    encoding: 'utf8',
  });
  assert.equal(rmCheck.status, 0, rmCheck.stderr);
  assert.equal(JSON.parse(rmCheck.stdout).hookSpecificOutput.permissionDecision, 'ask');

  // hooks/guard.sh must also enforce freeze mode using OCTOPUS_GUARD_STATE_DIR.
  const freezeCheck = spawnSync('bash', [GUARD_SH], {
    env,
    input: JSON.stringify({tool_name: 'Write', cwd: dir, tool_input: {file_path: path.join(outsideDir, 'escape.txt')}}),
    encoding: 'utf8',
  });
  assert.equal(freezeCheck.status, 0, freezeCheck.stderr);
  assert.equal(JSON.parse(freezeCheck.stdout).hookSpecificOutput.permissionDecision, 'deny');

  // Deactivating clears state in the custom dir and restores pass-through.
  assert.equal(spawnSync('bash', [GUARD_STATE_SH, 'careful-off'], {env, encoding: 'utf8'}).status, 0);
  assert.equal(spawnSync('bash', [GUARD_STATE_SH, 'freeze-off'], {env, encoding: 'utf8'}).status, 0);
  const afterOff = spawnSync('bash', [GUARD_SH], {
    env,
    input: JSON.stringify({tool_name: 'Bash', cwd: dir, tool_input: {command: 'rm -rf /'}}),
    encoding: 'utf8',
  });
  assert.equal(afterOff.status, 0, afterOff.stderr);
  assert.equal(afterOff.stdout, '');
});

test('process-runner settles after timeout when taskkill fails or descendant holds pipes open, and quotes trailing backslashes with /v:off', async t => {
  const dir = makeTmpDir(t);

  // 1. .cmd trailing-backslash quoting and /v:off flag in prepareSpawnSpec.
  const npmDir = path.join(dir, 'npm');
  fs.mkdirSync(npmDir, {recursive: true});
  const shim = path.join(npmDir, 'codex.cmd');
  fs.writeFileSync(shim, '@echo off\r\n');
  const spec = prepareSpawnSpec('codex', ['C:\\Program Files\\', 'a b\\\\', 'plain\\'], {
    platform: 'win32',
    env: {PATH: npmDir, PATHEXT: '.CMD', ComSpec: 'C:\\Windows\\System32\\cmd.exe'},
  });
  assert.deepEqual(spec.args.slice(0, 4), ['/d', '/s', '/v:off', '/c']);
  assert.equal(spec.windowsVerbatimArguments, true);
  assert.ok(spec.args[4].includes('"C:\\Program Files\\\\"'), `expected doubled trailing backslash, got: ${spec.args[4]}`);
  assert.ok(spec.args[4].includes('"a b\\\\\\\\"'), `expected doubled trailing backslashes, got: ${spec.args[4]}`);
  assert.ok(spec.args[4].includes(' plain\\'), `expected unquoted plain arg, got: ${spec.args[4]}`);

  // 2. terminateProcessTree falls back when taskkill emits error or exits non-zero.
  let fallbackCount = 0;
  terminateProcessTree(99999, {
    platform: 'win32',
    fallbackKill: () => { fallbackCount++; },
    spawnTaskkill: /** @type {any} */ (() => {
      const ee = new EventEmitter();
      queueMicrotask(() => ee.emit('error', Object.assign(Error('ENOENT'), {code: 'ENOENT'})));
      return ee;
    }),
  });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(fallbackCount, 1);

  let nonZeroFallbackCount = 0;
  terminateProcessTree(99998, {
    platform: 'win32',
    fallbackKill: () => { nonZeroFallbackCount++; },
    spawnTaskkill: /** @type {any} */ (() => {
      const ee = new EventEmitter();
      queueMicrotask(() => ee.emit('close', 128));
      return ee;
    }),
  });
  await new Promise(resolve => setImmediate(resolve));
  assert.equal(nonZeroFallbackCount, 1);

  // 3. runProcess settles within bounded cleanup deadline even when a detached
  //    descendant keeps stdout open after the parent exits on timeout.
  if (!IS_WIN) {
    const start = Date.now();
    const res = await runProcess(
      process.execPath,
      [
        '-e',
        'const {spawn} = require("child_process");' +
        'const gc = spawn(process.execPath, ["-e", "setTimeout(() => {}, 3000)"], {detached: true, stdio: ["ignore", 1, 2]});' +
        'gc.unref();' +
        'console.log("parent-ready");' +
        'setTimeout(() => {}, 10000);',
      ],
      {timeoutMs: 150, killGraceMs: 40, cleanupDeadlineMs: 120},
    );
    const elapsed = Date.now() - start;
    assert.equal(res.timedOut, true);
    assert.equal(res.timeoutReason, 'wall');
    assert.ok(elapsed < 2000, `runProcess hung waiting on open descendant pipe (${elapsed}ms)`);
  }
});

test('provider-detect rejects .MJS in PATHEXT and extensionless files on simulated win32', t => {
  const dir = makeTmpDir(t);
  const binDir = path.join(dir, 'bin');
  fs.mkdirSync(binDir, {recursive: true});

  const mjsFile = path.join(binDir, 'codex.mjs');
  const bareFile = path.join(binDir, 'codex');
  const jsFile = path.join(binDir, 'qwen.js');
  const exeFile = path.join(binDir, 'gemini.exe');
  fs.writeFileSync(mjsFile, 'console.log("codex 1.0.0");\n');
  fs.writeFileSync(bareFile, '#!/bin/sh\necho codex\n', {mode: 0o755});
  fs.writeFileSync(jsFile, 'console.log("qwen 1.0.0");\n');
  fs.writeFileSync(exeFile, 'MZ');

  assert.deepEqual([...WINDOWS_RUNNABLE_EXTS], ['.exe', '.cmd', '.bat', '.com']);
  assert.equal(isExecutablePath(mjsFile, 'win32'), false);
  assert.equal(isExecutablePath(bareFile, 'win32'), false);
  assert.equal(isExecutablePath(jsFile, 'win32'), false);
  assert.equal(isExecutablePath(exeFile, 'win32'), true);

  const env = {PATH: binDir, PATHEXT: '.MJS;.JS;.EXE;.CMD'};
  assert.deepEqual(parsePathExt(env, 'win32'), ['.EXE', '.CMD']);
  assert.deepEqual(parsePathExt({PATH: binDir, PATHEXT: '.MJS;.JS'}, 'win32'), []);

  assert.equal(resolveExecutable('codex', {env, platform: 'win32', includeWellKnown: false}), '');
  assert.equal(resolveExecutable('codex.mjs', {env, platform: 'win32', includeWellKnown: false}), '');
  assert.equal(resolveExecutable('qwen', {env, platform: 'win32', includeWellKnown: false}), '');
  const resolvedExe = resolveExecutable('gemini', {env, platform: 'win32', includeWellKnown: false});
  assert.ok(resolvedExe.toLowerCase().endsWith('gemini.exe'), `expected gemini.exe, got ${resolvedExe}`);
});

test('doctor restricts windows-safety-guard node lookup to PATH and validates --host adapter files', t => {
  const dir = makeTmpDir(t);
  const home = path.join(dir, 'home');
  const offPathBin = path.join(home, '.local', 'bin');
  fs.mkdirSync(offPathBin, {recursive: true});
  fs.writeFileSync(path.join(offPathBin, 'node'), '#!/bin/sh\necho v22.0.0\n', {mode: 0o755});
  fs.writeFileSync(path.join(offPathBin, 'node.exe'), 'MZ');

  // Off-PATH node in ~/.local/bin must NOT pass windows-safety-guard.
  const emptyPath = path.join(dir, 'empty-path');
  fs.mkdirSync(emptyPath, {recursive: true});
  for (const plat of ['linux', 'win32']) {
    const report = runDoctor({
      category: 'hooks',
      platform: plat,
      nodeVersion: '22.0.0',
      env: {
        HOME: home,
        USERPROFILE: home,
        LOCALAPPDATA: home,
        PATH: emptyPath,
        OCTOPUS_HOST: 'standalone',
        CLAUDE_PLUGIN_ROOT: installedRoot,
      },
    });
    const guardCheck = report.results.find(r => r.name === 'windows-safety-guard');
    assert.equal(guardCheck?.status, 'fail', `off-PATH node must fail on ${plat}`);
    assert.match(guardCheck?.message || '', /node executable not found on PATH/);
  }

  // --host validates real adapter manifests/files on installedRoot.
  for (const host of ['claude', 'codex', 'cursor', 'factory', 'opencode']) {
    const okReport = runDoctor({
      category: 'installation',
      hostFilter: host,
      env: {HOME: home, USERPROFILE: home, PATH: process.env.PATH, OCTOPUS_HOST: 'standalone', CLAUDE_PLUGIN_ROOT: installedRoot},
    });
    const hostCheck = okReport.results.find(r => r.name === 'host-adapter');
    assert.equal(hostCheck?.status, 'pass', `expected host ${host} to pass: ${hostCheck?.message}`);
  }

  // Unknown host fails in runDoctor (never echoes pass/info).
  const unknownReport = runDoctor({
    category: 'installation',
    hostFilter: 'nonexistent-ide',
    env: {HOME: home, USERPROFILE: home, PATH: process.env.PATH, OCTOPUS_HOST: 'standalone', CLAUDE_PLUGIN_ROOT: installedRoot},
  });
  const unknownCheck = unknownReport.results.find(r => r.name === 'host-adapter');
  assert.equal(unknownCheck?.status, 'fail');
  assert.equal(unknownReport.summary.exit_code, 1);

  // Missing adapter manifest/files fail validation for that host.
  const brokenRoot = path.join(dir, 'broken-plugin');
  fs.mkdirSync(path.join(brokenRoot, '.claude-plugin'), {recursive: true});
  fs.writeFileSync(path.join(brokenRoot, '.claude-plugin', 'plugin.json'), '{"version":"1.0.0"}\n');
  const missingHooksReport = runDoctor({
    category: 'installation',
    hostFilter: 'claude',
    env: {HOME: home, USERPROFILE: home, PATH: process.env.PATH, OCTOPUS_HOST: 'standalone', CLAUDE_PLUGIN_ROOT: brokenRoot},
  });
  const missingHooksCheck = missingHooksReport.results.find(r => r.name === 'host-adapter');
  assert.equal(missingHooksCheck?.status, 'fail');
  assert.match(missingHooksCheck?.message || '', /hooks\/claude-hooks\.json/);

  const missingCodexReport = runDoctor({
    category: 'installation',
    hostFilter: 'codex',
    env: {HOME: home, USERPROFILE: home, PATH: process.env.PATH, OCTOPUS_HOST: 'standalone', CLAUDE_PLUGIN_ROOT: brokenRoot},
  });
  const missingCodexCheck = missingCodexReport.results.find(r => r.name === 'host-adapter');
  assert.equal(missingCodexCheck?.status, 'fail');
  assert.match(missingCodexCheck?.message || '', /\.codex-plugin\/plugin\.json/);
});

test('host-runtime reports missing Node-routed Windows commands and doctor reflects incomplete readiness', t => {
  const dir = makeTmpDir(t);
  const root = path.join(dir, 'plugin');
  fs.cpSync(path.join(installedRoot, 'runtime'), path.join(root, 'runtime'), {recursive: true});
  fs.mkdirSync(path.join(root, 'bin'), {recursive: true});
  fs.copyFileSync(path.join(installedRoot, 'bin', 'octopus.cmd'), path.join(root, 'bin', 'octopus.cmd'));
  fs.mkdirSync(path.join(root, '.claude-plugin'), {recursive: true});
  fs.writeFileSync(path.join(root, '.claude-plugin', 'plugin.json'), '{"version":"1.0.0"}\n');
  fs.mkdirSync(path.join(root, 'scripts'), {recursive: true});

  // Full repo is Windows-ready with all Node-routed command entrypoints and registry assets.
  const fullDiag = getHostRuntimeDiagnostic(installedRoot, {OCTOPUS_HOST: 'standalone'}, 'win32');
  assert.equal(fullDiag.windowsReady, true);
  assert.deepEqual(fullDiag.missingCommandFiles, []);
  assert.deepEqual(fullDiag.availableCommandFiles, [...WINDOWS_ROUTED_COMMAND_FILES]);

  // Missing all command entrypoints must be reported explicitly.
  const missingAll = getHostRuntimeDiagnostic(root, {OCTOPUS_HOST: 'standalone'}, 'win32');
  assert.equal(missingAll.windowsReady, false);
  assert.deepEqual(missingAll.missingCommandFiles, [...WINDOWS_ROUTED_COMMAND_FILES]);
  assert.deepEqual(missingWindowsCommandFiles(root), [...WINDOWS_ROUTED_COMMAND_FILES]);

  // Copy all required Windows command files except portable/OCTOPUS.md and statusline-migrate.mjs.
  for (const rel of WINDOWS_ROUTED_COMMAND_FILES) {
    if (rel === 'scripts/statusline-migrate.mjs' || rel === 'portable/OCTOPUS.md') continue;
    const dst = path.join(root, ...rel.split('/'));
    fs.mkdirSync(path.dirname(dst), {recursive: true});
    fs.copyFileSync(path.join(installedRoot, ...rel.split('/')), dst);
  }
  // Without portable/OCTOPUS.md and implemented adapter manifests, readiness is false AND adapt --list exits 1.
  const partialDiag = getHostRuntimeDiagnostic(root, {OCTOPUS_HOST: 'standalone'}, 'win32');
  assert.equal(partialDiag.windowsReady, false);
  assert.ok(partialDiag.missingCommandFiles.includes('portable/OCTOPUS.md'));
  assert.ok(partialDiag.missingCommandFiles.includes('scripts/statusline-migrate.mjs'));
  assert.ok(partialDiag.missingCommandFiles.includes('.cursor-plugin/plugin.json'));

  const adaptMissing = spawnSync(
    process.execPath,
    [path.join(root, 'runtime', 'cli.mjs'), 'adapt', '--list', '--json'],
    {encoding: 'utf8', env: {HOME: dir, USERPROFILE: dir, PATH: process.env.PATH, OCTOPUS_PLUGIN_ROOT: root}},
  );
  assert.equal(adaptMissing.status, 1);

  // Copy all implemented adapter registry assets declared by config/adapters.json (leaving only statusline-migrate.mjs missing).
  const registry = JSON.parse(fs.readFileSync(path.join(installedRoot, 'config', 'adapters.json'), 'utf8'));
  const assetFiles = new Set([registry.portable_instructions]);
  const assetDirs = new Set();
  for (const adapter of registry.adapters) {
    if (!adapter.implemented) continue;
    for (const rel of adapter.manifest_paths || []) assetFiles.add(rel);
    if (adapter.context_file) assetFiles.add(adapter.context_file);
    if (adapter.skills_dir) assetDirs.add(adapter.skills_dir);
  }
  for (const rel of assetFiles) {
    const dst = path.join(root, ...rel.split('/'));
    fs.mkdirSync(path.dirname(dst), {recursive: true});
    fs.copyFileSync(path.join(installedRoot, ...rel.split('/')), dst);
  }
  for (const rel of assetDirs) {
    fs.mkdirSync(path.join(root, ...rel.split('/')), {recursive: true});
  }

  const missingOne = getHostRuntimeDiagnostic(root, {OCTOPUS_HOST: 'standalone'}, 'win32');
  assert.equal(missingOne.windowsReady, false);
  assert.deepEqual(missingOne.missingCommandFiles, ['scripts/statusline-migrate.mjs']);

  const docReport = runDoctor({
    category: 'installation',
    platform: 'win32',
    nodeVersion: '22.0.0',
    env: {HOME: dir, USERPROFILE: dir, PATH: process.env.PATH, OCTOPUS_HOST: 'standalone', CLAUDE_PLUGIN_ROOT: root},
  });
  const winReadyCheck = docReport.results.find(r => r.name === 'windows-readiness');
  assert.equal(winReadyCheck?.status, 'fail');
  assert.match(winReadyCheck?.message || '', /scripts\/statusline-migrate\.mjs/);

  // Adding the remaining required command file restores readiness AND adapt --list succeeds on the exact same checkout.
  fs.copyFileSync(path.join(installedRoot, 'scripts', 'statusline-migrate.mjs'), path.join(root, 'scripts', 'statusline-migrate.mjs'));
  assert.equal(getHostRuntimeDiagnostic(root, {OCTOPUS_HOST: 'standalone'}, 'win32').windowsReady, true);
  const adaptReady = spawnSync(
    process.execPath,
    [path.join(root, 'runtime', 'cli.mjs'), 'adapt', '--list', '--json'],
    {encoding: 'utf8', env: {HOME: dir, USERPROFILE: dir, PATH: process.env.PATH, OCTOPUS_PLUGIN_ROOT: root}},
  );
  assert.equal(adaptReady.status, 0, adaptReady.stderr);
  assert.ok(Array.isArray(JSON.parse(adaptReady.stdout).adapters));

  // Removing portable/OCTOPUS.md makes both readiness and adapt --list fail again on that checkout.
  fs.unlinkSync(path.join(root, 'portable', 'OCTOPUS.md'));
  assert.equal(getHostRuntimeDiagnostic(root, {OCTOPUS_HOST: 'standalone'}, 'win32').windowsReady, false);
  const adaptAfterDrop = spawnSync(
    process.execPath,
    [path.join(root, 'runtime', 'cli.mjs'), 'adapt', '--list', '--json'],
    {encoding: 'utf8', env: {HOME: dir, USERPROFILE: dir, PATH: process.env.PATH, OCTOPUS_PLUGIN_ROOT: root}},
  );
  assert.equal(adaptAfterDrop.status, 1);
});

test('json-store preserves recovery sidecar when owner directory creation fails during fallback-lock recovery', {skip: IS_WIN || !test.mock?.method}, t => {
  const dir = makeTmpDir(t);
  const file = path.join(dir, 'state.json');
  const lock = file + '.lock';
  fs.mkdirSync(lock, {mode: 0o700});
  const stat = fs.lstatSync(lock, {bigint: true});
  const host = os.hostname().replace(/[^A-Za-z0-9._-]/g, '_');
  const sidecar = path.join(dir, `.${path.basename(lock)}.claim-owner-${host}-2147483647`);
  const expectedContent = `${stat.dev}:${stat.ino}\n`;
  fs.writeFileSync(sidecar, expectedContent, {mode: 0o600});

  const realMkdir = fs.mkdirSync;
  let injected = false;
  t.mock.method(fs, 'mkdirSync', (/** @type {any} */ target, /** @type {any} */ opts) => {
    if (String(target).startsWith(lock + path.sep)) {
      injected = true;
      throw Object.assign(Error('no space left on device'), {code: 'ENOSPC'});
    }
    return realMkdir(target, opts);
  });
  t.mock.method(Atomics, 'wait', () => 'ok');

  assert.throws(() => updateJson(file, () => ({recovered: true})), {exitCode: 6});
  assert.equal(injected, true);
  // Recovery evidence sidecar must still exist intact so a later recovery can succeed!
  assert.equal(fs.existsSync(sidecar), true);
  assert.equal(fs.readFileSync(sidecar, 'utf8'), expectedContent);

  // Restore mkdirSync and verify a subsequent recovery succeeds using the preserved sidecar.
  t.mock.restoreAll();
  updateJson(file, () => ({recoveredAfterEnospc: true}));
  assert.equal(readJson(file).recoveredAfterEnospc, true);
  assert.equal(fs.existsSync(lock), false);
  assert.equal(fs.existsSync(sidecar), false);
});

// ── 7. Wave 2 CodeRabbit Group B regressions (Threads 05, 06, 07, 16, 17, 26, 28, 29, 30) ──

test('doctor rejects --host combined with non-installation categories (Thread #5)', t => {
  const dir = makeTmpDir(t);
  const env = {
    HOME: dir,
    USERPROFILE: dir,
    PATH: `${path.dirname(process.execPath)}${path.delimiter}${process.env.PATH || ''}`,
    OCTOPUS_HOST: 'standalone',
    CLAUDE_PLUGIN_ROOT: installedRoot,
  };

  /** @type {string[]} */
  const errs = [];
  const errMock = t.mock?.method ? t.mock.method(console, 'error', (/** @type {unknown} */ msg) => { errs.push(String(msg)); }) : null;
  const logMock = t.mock?.method ? t.mock.method(console, 'log', () => {}) : null;

  assert.equal(doctor(['hooks', '--host', 'cursor', '--json'], env), 2);
  assert.equal(doctor(['--category', 'config', '--host=cursor'], env), 2);
  if (errMock) {
    assert.ok(errs.some(msg => msg.includes('installation')), errs.join('\n'));
  }

  assert.throws(
    () => runDoctor({category: 'hooks', hostFilter: 'cursor', env}),
    /installation/,
  );

  // Valid combinations still run host-adapter validation.
  const installReport = runDoctor({category: 'installation', hostFilter: 'cursor', env});
  assert.equal(installReport.results.find(r => r.name === 'host-adapter')?.status, 'pass');
  assert.equal(doctor(['installation', '--host', 'cursor', '--json'], env), 0);
  assert.equal(doctor(['--host', 'cursor', '--json'], env), 0);

  logMock?.mock.restore();
  errMock?.mock.restore();
});

test('doctor reports malformed PreToolUse hook groups without throwing and emits --json (Thread #6)', t => {
  const dir = makeTmpDir(t);
  const root = path.join(dir, 'plugin');
  fs.mkdirSync(path.join(root, '.claude-plugin'), {recursive: true});
  fs.mkdirSync(path.join(root, 'hooks'), {recursive: true});
  fs.mkdirSync(path.join(root, 'runtime', 'hooks'), {recursive: true});
  fs.writeFileSync(path.join(root, '.claude-plugin', 'plugin.json'), '{"version":"1.0.0"}\n');
  fs.writeFileSync(path.join(root, 'runtime', 'hooks', 'guard.mjs'), '// guard\n');
  fs.writeFileSync(
    path.join(root, 'hooks', 'claude-hooks.json'),
    JSON.stringify({hooks: {PreToolUse: [null, {matcher: '.*'}]}}),
  );

  const env = {
    HOME: dir,
    USERPROFILE: dir,
    PATH: `${path.dirname(process.execPath)}${path.delimiter}${process.env.PATH || ''}`,
    OCTOPUS_HOST: 'standalone',
    CLAUDE_PLUGIN_ROOT: root,
  };

  const report = runDoctor({category: 'hooks', env});
  const manifestCheck = report.results.find(r => r.name === 'hooks-manifest');
  assert.equal(manifestCheck?.status, 'fail');
  assert.match(manifestCheck?.message || '', /malformed hook group/i);
  assert.match(manifestCheck?.message || '', /PreToolUse\[0\]/);
  assert.equal(report.summary.exit_code, 1);

  /** @type {string[]} */
  const logs = [];
  const logMock = t.mock?.method ? t.mock.method(console, 'log', (/** @type {unknown} */ msg) => { logs.push(String(msg)); }) : null;
  const rc = doctor(['hooks', '--json'], env);
  assert.equal(rc, 1);
  if (logMock) {
    const parsed = JSON.parse(logs.at(-1) || '{}');
    assert.equal(parsed.schema_version, '10.0');
    assert.equal(parsed.results.find((/** @type {any} */ r) => r.name === 'hooks-manifest')?.status, 'fail');
    logMock.mock.restore();
  }
});

test('doctor verifies PATH-resolved node version for windows-safety-guard instead of assuming Doctor version (Thread #7)', t => {
  const dir = makeTmpDir(t);
  const oldBin = path.join(dir, 'old-node-bin');
  const newBin = path.join(dir, 'new-node-bin');
  fs.mkdirSync(oldBin, {recursive: true});
  fs.mkdirSync(newBin, {recursive: true});

  if (IS_WIN) {
    fs.writeFileSync(path.join(oldBin, 'node.cmd'), '@echo off\r\necho v18.20.0\r\n');
    fs.writeFileSync(path.join(newBin, 'node.cmd'), '@echo off\r\necho v22.9.0\r\n');
  } else {
    fs.writeFileSync(path.join(oldBin, 'node'), '#!/bin/sh\necho v18.20.0\n', {mode: 0o755});
    fs.writeFileSync(path.join(newBin, 'node'), '#!/bin/sh\necho v22.9.0\n', {mode: 0o755});
  }

  const baseEnv = {
    HOME: dir,
    USERPROFILE: dir,
    ComSpec: process.env.ComSpec,
    SystemRoot: process.env.SystemRoot,
    PATHEXT: process.env.PATHEXT || '.COM;.EXE;.BAT;.CMD',
    OCTOPUS_HOST: 'standalone',
    CLAUDE_PLUGIN_ROOT: installedRoot,
  };

  // Non-live: PATH selects a different executable than process.execPath -> unverified warn, never pass claiming Doctor's v22.
  const staticDifferent = runDoctor({
    category: 'hooks',
    live: false,
    nodeVersion: '22.10.0',
    env: {...baseEnv, PATH: oldBin},
  });
  const staticGuard = staticDifferent.results.find(r => r.name === 'windows-safety-guard');
  assert.equal(staticGuard?.status, 'warn');
  assert.match(staticGuard?.message || '', /unverified/i);
  assert.doesNotMatch(staticGuard?.detail || '', /v22\.10\.0/);

  // Live: probes PATH's node -> catches Node 18 as fail and verifies Node 22.9.0 as pass.
  const liveOld = runDoctor({
    category: 'hooks',
    live: true,
    nodeVersion: '22.10.0',
    env: {...baseEnv, PATH: oldBin},
  });
  const liveOldGuard = liveOld.results.find(r => r.name === 'windows-safety-guard');
  assert.equal(liveOldGuard?.status, 'fail');
  assert.match(liveOldGuard?.message || '', /v18\.20\.0/);
  assert.match(liveOldGuard?.message || '', /below required >=20/);

  const liveNew = runDoctor({
    category: 'hooks',
    live: true,
    nodeVersion: '22.10.0',
    env: {...baseEnv, PATH: newBin},
  });
  const liveNewGuard = liveNew.results.find(r => r.name === 'windows-safety-guard');
  assert.equal(liveNewGuard?.status, 'pass');
  assert.match(liveNewGuard?.detail || '', /v22\.9\.0/);
});

test('doctor --host fails when required adapters.json record is missing for hosts without static fallback (Thread #26)', t => {
  const dir = makeTmpDir(t);
  const root = path.join(dir, 'incomplete-root');
  fs.mkdirSync(path.join(root, '.claude-plugin'), {recursive: true});
  fs.mkdirSync(path.join(root, 'config'), {recursive: true});
  fs.mkdirSync(path.join(root, 'hooks'), {recursive: true});
  fs.mkdirSync(path.join(root, 'skills'), {recursive: true});
  fs.writeFileSync(path.join(root, '.claude-plugin', 'plugin.json'), '{"version":"1.0.0"}\n');
  fs.writeFileSync(path.join(root, 'hooks', 'claude-hooks.json'), '{"hooks":{}}\n');
  // Valid JSON object, but omits the windsurf adapter record.
  fs.writeFileSync(path.join(root, 'config', 'adapters.json'), JSON.stringify({schema_version: 1, adapters: []}));

  const env = {
    HOME: dir,
    USERPROFILE: dir,
    PATH: `${path.dirname(process.execPath)}${path.delimiter}${process.env.PATH || ''}`,
    OCTOPUS_HOST: 'standalone',
    CLAUDE_PLUGIN_ROOT: root,
  };

  const windsurfReport = runDoctor({category: 'installation', hostFilter: 'windsurf', env});
  const windsurfCheck = windsurfReport.results.find(r => r.name === 'host-adapter');
  assert.equal(windsurfCheck?.status, 'fail');
  assert.match(windsurfCheck?.message || '', /missing registry record/i);
  assert.equal(windsurfReport.summary.exit_code, 1);

  // Hosts with static fallback still run explicit file checks even when adapters.json omits them.
  const claudeReport = runDoctor({category: 'installation', hostFilter: 'claude', env});
  assert.equal(claudeReport.results.find(r => r.name === 'host-adapter')?.status, 'pass');

  const cursorReport = runDoctor({category: 'installation', hostFilter: 'cursor', env});
  const cursorCheck = cursorReport.results.find(r => r.name === 'host-adapter');
  assert.equal(cursorCheck?.status, 'fail');
  assert.match(cursorCheck?.message || '', /\.cursor-plugin\/plugin\.json/);

  // Complete repository has the windsurf record and portable/OCTOPUS.md -> passes.
  const validWindsurf = runDoctor({
    category: 'installation',
    hostFilter: 'windsurf',
    env: {...env, CLAUDE_PLUGIN_ROOT: installedRoot},
  });
  assert.equal(validWindsurf.results.find(r => r.name === 'host-adapter')?.status, 'pass');
});

test('process-runner resolves relative Windows command paths and PATH entries against options.cwd (Thread #16)', t => {
  const dir = makeTmpDir(t);
  const parentDir = path.join(dir, 'parent');
  const childDir = path.join(dir, 'child');
  fs.mkdirSync(path.join(parentDir, 'bin'), {recursive: true});
  fs.mkdirSync(path.join(childDir, 'bin'), {recursive: true});

  // Parent has bin/tool.exe while requested child cwd has bin/tool.cmd.
  const parentExe = path.join(parentDir, 'bin', 'tool.exe');
  const childCmd = path.join(childDir, 'bin', 'tool.cmd');
  const absExe = path.join(dir, 'abs-tool.exe');
  fs.writeFileSync(parentExe, 'MZ');
  fs.writeFileSync(childCmd, '@echo off\r\necho child\r\n');
  fs.writeFileSync(absExe, 'MZ');

  const origCwd = process.cwd();
  process.chdir(parentDir);
  try {
    const winEnv = {PATH: 'bin', PATHEXT: '.EXE;.CMD', ComSpec: 'C:\\Windows\\System32\\cmd.exe'};

    // Bare command resolved via relative PATH='bin' against childDir selects child/bin/tool.cmd (ComSpec branch).
    const specViaPath = prepareSpawnSpec('tool', ['--ok'], {platform: 'win32', env: winEnv, cwd: childDir});
    assert.equal(specViaPath.file, 'C:\\Windows\\System32\\cmd.exe');
    assert.equal(specViaPath.windowsVerbatimArguments, true);
    assert.ok(specViaPath.args[4].includes(childCmd), `expected child .cmd in ${specViaPath.args[4]}`);

    // Relative command path 'bin\\tool' resolved against childDir also selects child/bin/tool.cmd.
    const specViaRelCmd = prepareSpawnSpec('bin\\tool', ['--ok'], {platform: 'win32', env: {PATHEXT: '.EXE;.CMD', ComSpec: 'C:\\Windows\\System32\\cmd.exe'}, cwd: childDir});
    assert.equal(specViaRelCmd.file, 'C:\\Windows\\System32\\cmd.exe');
    assert.equal(specViaRelCmd.windowsVerbatimArguments, true);
    assert.ok(specViaRelCmd.args[4].includes(childCmd), `expected child .cmd in ${specViaRelCmd.args[4]}`);

    // When cwd is parentDir, it selects parent/bin/tool.exe (native executable branch).
    const specParent = prepareSpawnSpec('tool', ['--ok'], {platform: 'win32', env: winEnv, cwd: parentDir});
    assert.equal(specParent.file, parentExe);
    assert.equal(specParent.windowsVerbatimArguments, false);

    // Absolute command path remains unchanged regardless of cwd.
    const specAbs = prepareSpawnSpec(absExe, ['--ok'], {platform: 'win32', env: winEnv, cwd: childDir});
    assert.equal(specAbs.file, absExe);
    assert.equal(specAbs.windowsVerbatimArguments, false);
  } finally {
    process.chdir(origCwd);
  }
});

test('Windows command lookup uses the child directory and saved working directory for each drive', t => {
  const files = new Set([
    'C:\\parent\\work\\tool.cmd',
    'C:\\work\\tool.cmd',
    'C:\\saved\\tool.cmd',
    'D:\\other\\bin\\tool.cmd',
  ]);
  t.mock.method(process, 'cwd', () => 'C:\\parent');
  t.mock.method(fs, 'statSync', file => ({isFile: () => files.has(String(file))}));
  t.mock.method(fs, 'accessSync', () => {});
  const options = {
    platform: 'win32',
    env: {Path: 'D:bin', PATHEXT: '.CMD', ComSpec: 'C:\\Windows\\System32\\cmd.exe', '=C:': undefined, '=c:': 'C:\\saved'},
  };

  assert.equal(resolveExecutable('C:.\\tool.cmd', {...options, cwd: 'work'}), 'C:\\parent\\work\\tool.cmd');
  assert.equal(resolveExecutable('c:.\\tool.cmd', {...options, cwd: '\\work'}), 'C:\\work\\tool.cmd');
  assert.equal(resolveExecutable('c:tool.cmd', {...options, cwd: 'D:\\other'}), 'C:\\saved\\tool.cmd');
  assert.equal(resolveExecutable('tool', {...options, cwd: 'D:\\other'}), 'D:\\other\\bin\\tool.cmd');

  const spec = prepareSpawnSpec('c:tool.cmd', ['sample'], {...options, cwd: 'D:\\other'});
  assert.equal(spec.file, options.env.ComSpec);
  assert.equal(spec.args.at(-1), '""C:\\saved\\tool.cmd" sample"');
});

test('version probes launch the executable found with the full Windows environment', async t => {
  const files = new Set(['C:\\saved\\bin\\tool.exe', 'C:\\bin\\tool.exe', 'C:\\bin\\missing.exe',
    'C:\\bash-home\\.local\\bin\\homed.exe', 'C:\\profile\\.local\\bin\\homed.exe']);
  t.mock.method(fs, 'statSync', file => ({isFile: () => files.has(String(file))}));
  t.mock.method(fs, 'accessSync', () => {});
  const calls = [];
  const env = {Path: 'C:bin', PATHEXT: '.EXE', OCTOPUS_BASH_HOME: 'C:\\bash-home', USERPROFILE: 'C:\\profile'};
  // Windows hides saved drive directories from process.env enumeration.
  Object.defineProperty(env, '=C:', {value: 'C:\\saved', enumerable: false});
  const options = {
    platform: 'win32',
    cwd: 'D:\\other',
    env,
    processRunner: async (_command, _args, runOptions) => {
      calls.push(runOptions);
      return {exitCode: 0, signal: null, timedOut: false, stdout: 'tool 1.2.3', stderr: ''};
    },
  };
  for (const name of ['tool', 'missing', 'homed']) await probeVersionAsync(name, options);
  assert.deepEqual(calls.map(call => call.spawnSpec.file),
    ['C:\\saved\\bin\\tool.exe', 'missing', 'C:\\bash-home\\.local\\bin\\homed.exe']);
  assert.ok(calls.every(call => !('=C:' in call.env) && !('OCTOPUS_BASH_HOME' in call.env)));
});

test('synchronous version probe and runProcess launch the executable found with saved drive directories', {skip: process.platform === 'win32'}, async t => {
  const dir = makeTmpDir(t);
  const saved = path.join(dir, 'saved.exe');
  fs.writeFileSync(saved, '#!/bin/sh\necho 9.8.7\n', {mode: 0o755});
  t.mock.method(path.win32, 'join', (...parts) => parts.join('\\') === 'C:\\saved\\bin\\tool.exe' ? saved : parts.join('\\'));
  const env = {Path: 'C:bin', PATHEXT: '.EXE'};
  Object.defineProperty(env, '=C:', {value: 'C:\\saved', enumerable: false, configurable: true});
  const options = {platform: 'win32', cwd: dir, env, timeoutMs: 15000};
  assert.equal(probeVersion('tool', options).version, '9.8.7');
  assert.equal((await runProcess('tool', [], options)).stdout.trim(), '9.8.7');
  // A drive directory supplied in extraEnv replaces the one saved in the base environment.
  Object.defineProperty(env, '=C:', {value: 'C:\\stale', enumerable: false});
  for (const isolateEnv of [true, false]) {
    const result = await runProcess('tool', [], {...options, isolateEnv, extraEnv: {'=c:': 'C:\\saved'}});
    assert.equal(result.stdout.trim(), '9.8.7');
  }
  // An empty or unset override clears the saved directory, leaving the drive root.
  Object.defineProperty(env, '=C:', {value: 'C:\\saved', enumerable: false});
  for (const cleared of ['', undefined]) {
    await assert.rejects(runProcess('tool', [], {...options, extraEnv: {'=c:': cleared}}), /ENOENT/);
  }
  const listed = {Path: 'C:bin', PATHEXT: '.EXE', '=C:': 'C:\\stale'};
  const result = await runProcess('tool', [], {...options, env: listed, isolateEnv: false, extraEnv: {'=c:': 'C:\\saved'}});
  assert.equal(result.stdout.trim(), '9.8.7');
});

test('version probes start a real executable when a drive directory is saved', async () => {
  const cwd = process.cwd();
  const options = {env: {...process.env, [`=${cwd.slice(0, 2)}`]: cwd}, timeoutMs: 15000};
  assert.equal(probeVersion(process.execPath, options).version, process.versions.node);
  assert.equal((await probeVersionAsync(process.execPath, options)).version, process.versions.node);
});

test('runProcess checks pre-aborted AbortSignal before spawning and preserves post-start abort (Thread #17)', async t => {
  const dir = makeTmpDir(t);
  const marker = path.join(dir, 'should-not-exist.txt');

  // Pre-aborted signal must not spawn the child at all.
  const preAborted = new AbortController();
  preAborted.abort();
  const preRes = await runProcess(
    process.execPath,
    ['-e', 'require("fs").writeFileSync(process.argv[1], "ran")', marker],
    {signal: preAborted.signal, timeoutMs: 5000},
  );
  assert.equal(preRes.pid, undefined);
  assert.equal(preRes.timedOut, true);
  assert.equal(preRes.timeoutReason, 'abort');
  assert.equal(preRes.exitCode, null);
  assert.equal(preRes.signal, null);
  assert.equal(preRes.cleanupIncomplete, false);
  assert.equal(fs.existsSync(marker), false);

  // Abort after startup terminates the running child with a numeric PID.
  // The cleanup deadline leaves time for Windows to start taskkill on a slow runner.
  const liveAbort = new AbortController();
  const timer = setTimeout(() => liveAbort.abort(), 100);
  t.after?.(() => clearTimeout(timer));
  const postRes = await runProcess(
    process.execPath,
    ['-e', 'setTimeout(() => {}, 10000);'],
    {signal: liveAbort.signal, timeoutMs: 5000, killGraceMs: 40, cleanupDeadlineMs: 5000},
  );
  assert.equal(typeof postRes.pid, 'number');
  assert.equal(postRes.timedOut, true);
  assert.equal(postRes.timeoutReason, 'abort');
  assert.equal(postRes.cleanupIncomplete, false);
});

test('runProcess cleanup deadline reports only observed exit code/signal without fabricating SIGKILL (Thread #28)', {skip: IS_WIN}, async () => {
  // The wall timeout leaves time for Node to start on a slow runner before the signal arrives.
  // Case 1: child exits cleanly with code 0, while a detached descendant holds stdout open past cleanup deadline.
  const cleanExitRes = await runProcess(
    process.execPath,
    [
      '-e',
      'const {spawn} = require("child_process");' +
      'const gc = spawn(process.execPath, ["-e", "setTimeout(() => {}, 6000)"], {detached: true, stdio: ["ignore", 1, 2]});' +
      'gc.unref();' +
      'process.exit(0);',
    ],
    {timeoutMs: 2000, killGraceMs: 40, cleanupDeadlineMs: 80},
  );
  assert.equal(cleanExitRes.timedOut, true);
  assert.equal(cleanExitRes.timeoutReason, 'wall');
  assert.equal(cleanExitRes.exitCode, 0);
  assert.equal(cleanExitRes.signal, null);
  assert.equal(cleanExitRes.cleanupIncomplete, true);

  // Case 2: child ignores SIGTERM and has not exited before cleanupDeadlineMs fires -> both exitCode and signal stay null.
  const noExitRes = await runProcess(
    process.execPath,
    ['-e', 'process.on("SIGTERM", () => {}); setTimeout(() => {}, 10000);'],
    {timeoutMs: 2000, killGraceMs: 5000, cleanupDeadlineMs: 80},
  );
  assert.equal(noExitRes.timedOut, true);
  assert.equal(noExitRes.timeoutReason, 'wall');
  assert.equal(noExitRes.exitCode, null);
  assert.equal(noExitRes.signal, null);
  assert.equal(noExitRes.cleanupIncomplete, true);
});

test('runProcess waits for a worker with its own stdio before it reports cleanup', {skip: IS_WIN}, async t => {
  const dir = makeTmpDir(t);
  const start = (/** @type {string} */ log) => [
    '-e',
    'const {spawn} = require("child_process");' +
    'const worker = \'process.on("SIGTERM", () => {}); setInterval(() => require("fs").appendFileSync(process.argv[1], "x"), 20)\';' +
    'spawn(process.execPath, ["-e", worker, process.argv[1]], {stdio: "ignore"});' +
    'setInterval(() => {}, 1000);',
    log,
  ];
  const size = (/** @type {string} */ log) => (fs.existsSync(log) ? fs.statSync(log).size : 0);

  // The worker starts two Node processes deep, so a slow runner needs seconds before the wall timeout.
  const startupMs = 3000;
  for (const reason of ['wall', 'abort']) {
    const log = path.join(dir, `${reason}.log`);
    const controller = new AbortController();
    if (reason === 'abort') setTimeout(() => controller.abort(), startupMs);
    const res = await runProcess(process.execPath, start(log), {
      signal: controller.signal,
      timeoutMs: reason === 'wall' ? startupMs : 10000,
      killGraceMs: 300,
      cleanupDeadlineMs: 5000,
    });
    const atReturn = size(log);
    assert.equal(res.timeoutReason, reason);
    assert.equal(res.cleanupIncomplete, false);
    assert.ok(atReturn > 0, 'the worker never started');
    await new Promise(resolve => setTimeout(resolve, 120));
    assert.equal(size(log), atReturn, 'the worker outlived a clean result');
  }

  // The deadline comes before SIGKILL: the result must say that cleanup was not confirmed.
  const late = await runProcess(process.execPath, start(path.join(dir, 'late.log')), {
    timeoutMs: startupMs,
    killGraceMs: 5000,
    cleanupDeadlineMs: 100,
  });
  assert.equal(late.cleanupIncomplete, true);
});

test('runProcess reports whether Windows taskkill ended the tree', async () => {
  for (const [status, incomplete] of /** @type {Array<[number, boolean]>} */ ([[0, false], [1, true]])) {
    const res = await runProcess(process.execPath, ['-e', 'setTimeout(() => {}, 10000)'], {
      platform: 'win32',
      spawnSpec: {file: process.execPath, args: ['-e', 'setTimeout(() => {}, 10000)'], windowsVerbatimArguments: false},
      timeoutMs: 100,
      cleanupDeadlineMs: 5000,
      runTaskkill: args => {
        process.kill(Number(args[1]), 'SIGKILL');
        return status;
      },
    });
    assert.equal(res.timeoutReason, 'wall');
    assert.equal(res.cleanupIncomplete, incomplete);
  }
});

test('runProcess settles at the deadline when taskkill never reports', {skip: IS_WIN}, async t => {
  const script = path.join(makeTmpDir(t), 'caller.mjs');
  // A separate process, because the test runner itself would keep the event loop alive.
  fs.writeFileSync(script, `
    import {EventEmitter} from 'node:events';
    import {runProcess} from ${JSON.stringify(new URL('../../runtime/process-runner.mjs', import.meta.url).href)};
    const args = ['-e', 'setTimeout(() => {}, 10000)'];
    const res = await runProcess(process.execPath, args, {
      platform: 'win32',
      spawnSpec: {file: process.execPath, args, windowsVerbatimArguments: false},
      timeoutMs: 100,
      cleanupDeadlineMs: 200,
      spawnTaskkill: (_file, killArgs) => {
        process.kill(Number(killArgs[1]), 'SIGKILL');
        return new EventEmitter();
      },
    });
    console.log(res.timeoutReason, res.cleanupIncomplete);
  `);
  const res = childProcess.spawnSync(process.execPath, [script], {encoding: 'utf8', timeout: 20000});
  assert.equal(res.status, 0, res.stderr);
  assert.equal(res.stdout.trim(), 'wall true');
});

test('probeVersionAsync says when a timed-out probe may still be running', async () => {
  const result = await probeVersionAsync(process.execPath, {
    processRunner: async () => ({
      exitCode: null, signal: null, stdout: '', stderr: '', timedOut: true, timeoutReason: 'wall',
      durationMs: 1, pid: 1, truncated: false, cleanupIncomplete: true,
    }),
  });
  assert.equal(result.exitCode, 124);
  assert.match(result.error, /may still be running/);
});

test('Windows process cleanup does not taskkill a PID after the child has exited', async t => {
  const child = Object.assign(new EventEmitter(), {
    pid: 12345,
    stdin: new PassThrough(),
    stdout: new PassThrough(),
    stderr: new PassThrough(),
    kill: t.mock.fn(),
  });
  const taskkill = t.mock.fn();
  const spawnMock = t.mock.method(childProcess, 'spawn', () => child);
  /** @type {Array<() => void>} */
  const callbacks = [];
  const setTimer = t.mock.method(globalThis, 'setTimeout', (/** @type {() => void} */ callback) => {
    callbacks.push(callback);
    return {unref() {}};
  });
  const clearTimer = t.mock.method(globalThis, 'clearTimeout', () => {});
  syncBuiltinESMExports();
  let pending;
  try {
    pending = runProcess(process.execPath, [], {
      platform: 'win32',
      timeoutMs: 50,
      cleanupDeadlineMs: 25,
      runTaskkill: taskkill,
    });
    // Keep the pipes open after the child exits, then deliver the wall and cleanup deadlines.
    child.emit('exit', 0, null);
    assert.equal(callbacks.length, 1);
    callbacks.shift()?.();
    assert.equal(callbacks.length, 1);
    callbacks.shift()?.();
  } finally {
    setTimer.mock.restore();
    clearTimer.mock.restore();
    spawnMock.mock.restore();
    syncBuiltinESMExports();
  }

  const result = await pending;
  assert.equal(result.timedOut, true);
  assert.equal(result.timeoutReason, 'wall');
  assert.equal(result.exitCode, 0);
  assert.equal(taskkill.mock.callCount(), 0);
  assert.equal(child.kill.mock.callCount(), 0);
  assert.equal(result.cleanupIncomplete, true);
  assert.ok(child.stdout.destroyed);
  assert.ok(child.stderr.destroyed);
});

test('provider-detect preserves explicit relative executable paths as absolute paths (Thread #29)', {skip: IS_WIN}, t => {
  const dir = makeTmpDir(t);
  const localDir = path.join(dir, 'local');
  const pathDir = path.join(dir, 'other-path');
  fs.mkdirSync(localDir, {recursive: true});
  fs.mkdirSync(pathDir, {recursive: true});

  const localCodex = path.join(localDir, 'codex');
  const pathCodex = path.join(pathDir, 'codex');
  fs.writeFileSync(localCodex, '#!/bin/sh\necho "codex 9.8.7"\n', {mode: 0o755});
  fs.writeFileSync(pathCodex, '#!/bin/sh\necho "codex 1.0.0"\n', {mode: 0o755});

  const env = {PATH: pathDir, HOME: dir};
  const resolved = resolveExecutable('./codex', {cwd: localDir, env, platform: 'linux', includeWellKnown: false});
  assert.equal(resolved, localCodex);
  assert.equal(path.isAbsolute(resolved), true);

  // Live probe must execute the local ./codex (9.8.7), NOT the one on PATH (1.0.0).
  const detected = detectProvider('./codex', {
    cwd: localDir,
    env,
    platform: 'linux',
    includeWellKnown: false,
    probeVersion: true,
  });
  assert.equal(detected.found, true);
  assert.equal(detected.path, localCodex);
  assert.equal(detected.versionOk, true);
  assert.equal(detected.version, '9.8.7');
});

test('provider-detect enforces hard probe deadlines on SIGTERM-trapping children while preserving minimal env (Thread #30)', {skip: IS_WIN}, async t => {
  const dir = makeTmpDir(t);
  const binDir = path.join(dir, 'bin');
  fs.mkdirSync(binDir, {recursive: true});

  const quotedNode = `'${process.execPath.replace(/'/g, "'\\''")}'`;

  const trappedCli = path.join(binDir, 'codex');
  fs.writeFileSync(
    trappedCli,
    `#!/bin/sh\nexec ${quotedNode} -e "process.on('SIGTERM', () => {}); setTimeout(() => console.log('codex 9.9.9'), 10000);"\n`,
    {mode: 0o755},
  );

  const envProbeCli = path.join(binDir, 'qwen');
  fs.writeFileSync(
    envProbeCli,
    `#!/bin/sh\nexec ${quotedNode} -e "if (process.env.OPENAI_API_KEY || process.env.OCTOPUS_EARNED_SKILLS_NONCE) process.exit(42); console.log('qwen 3.4.5');"\n`,
    {mode: 0o755},
  );

  const env = {
    PATH: binDir,
    HOME: dir,
    OPENAI_API_KEY: 'sk-must-not-leak',
    OCTOPUS_EARNED_SKILLS_NONCE: 'nonce-must-not-leak',
  };

  // Async live probe kills SIGTERM-trapping child well before its 10-second timer.
  const t0 = Date.now();
  const asyncTimeout = await probeVersionAsync(trappedCli, {
    env,
    platform: 'linux',
    timeoutMs: 200,
    killGraceMs: 40,
    cleanupDeadlineMs: 80,
  });
  const asyncElapsed = Date.now() - t0;
  assert.equal(asyncTimeout.ok, false);
  assert.equal(asyncTimeout.timedOut, true);
  assert.equal(asyncTimeout.exitCode, 124);
  assert.ok(asyncElapsed < 1500, `async probe waited past deadline (${asyncElapsed}ms)`);

  // Synchronous live probe (used by doctor providers --live) also enforces the deadline.
  const t1 = Date.now();
  const syncTimeout = probeVersion(trappedCli, {
    env,
    platform: 'linux',
    timeoutMs: 200,
    killGraceMs: 40,
    cleanupDeadlineMs: 80,
  });
  const syncElapsed = Date.now() - t1;
  assert.equal(syncTimeout.ok, false);
  assert.equal(syncTimeout.timedOut, true);
  assert.equal(syncTimeout.exitCode, 124);
  assert.ok(syncElapsed < 1500, `sync probe waited past deadline (${syncElapsed}ms)`);

  // Minimal env is preserved and successful probes still parse versions in both sync & async APIs.
  const okAsync = await detectProviderAsync('qwen', {env, platform: 'linux', includeWellKnown: false, probeVersion: true});
  assert.equal(okAsync.found, true);
  assert.equal(okAsync.versionOk, true);
  assert.equal(okAsync.version, '3.4.5');

  const allSync = detectAllProviders({
    providers: ['codex', 'qwen'],
    env,
    platform: 'linux',
    includeWellKnown: false,
    probeVersion: true,
    timeoutMs: 2000, // qwen must answer in time, so leave room for Node to start on a slow runner.
    killGraceMs: 40,
    cleanupDeadlineMs: 80,
  });
  assert.equal(allSync[0].found, true);
  assert.equal(allSync[0].versionOk, false);
  assert.equal(allSync[1].found, true);
  assert.equal(allSync[1].versionOk, true);
  assert.equal(allSync[1].version, '3.4.5');

  const allAsync = await detectAllProvidersAsync({
    providers: ['qwen'],
    env,
    platform: 'linux',
    includeWellKnown: false,
    probeVersion: true,
  });
  assert.equal(allAsync[0].versionOk, true);
  assert.equal(allAsync[0].version, '3.4.5');
});

// ── 8. Wave 2 CodeRabbit Round 2 regressions (Threads #5, #6, #12, #13) ─────

test('doctor install-state check reuses exact receipt validation and rejects 2.0000000000000001 (R2 Thread #5)', t => {
  const dir = makeTmpDir(t);
  const receiptFile = path.join(dir, 'install-state.json');
  const env = {
    HOME: dir,
    USERPROFILE: dir,
    PATH: `${path.dirname(process.execPath)}${path.delimiter}${process.env.PATH || ''}`,
    OCTOPUS_HOST: 'standalone',
    CLAUDE_PLUGIN_ROOT: installedRoot,
    OCTOPUS_INSTALL_STATE_FILE: receiptFile,
  };
  const snap = snapshot(env);

  // Near-2 schema literal must NOT pass in Doctor (agrees with install-state show).
  fs.writeFileSync(
    receiptFile,
    `{"schema":2.0000000000000001,"hosts":${JSON.stringify({[snap.host]: snap})}}\n`,
  );
  const badReport = runDoctor({category: 'installation', env});
  assert.equal(badReport.results.find(r => r.name === 'install-state')?.status, 'warn');

  // Exact schema 2 and equivalent exact 20e-1 must pass in Doctor.
  for (const validSchema of ['2', '20e-1']) {
    fs.writeFileSync(
      receiptFile,
      `{"schema":${validSchema},"hosts":${JSON.stringify({[snap.host]: snap})}}\n`,
    );
    const okReport = runDoctor({category: 'installation', env});
    assert.equal(okReport.results.find(r => r.name === 'install-state')?.status, 'pass', validSchema);
  }
});

test('Windows guard.mjs uses single authoritative state dir so stale TMP markers do not outlive TEMP deactivation (R2 Thread #6)', t => {
  const dir = makeTmpDir(t);
  const tempDir = path.join(dir, 'temp-active');
  const tmpDir = path.join(dir, 'tmp-legacy');
  const overrideDir = path.join(dir, 'override-dir');
  const frozen = path.join(dir, 'frozen');
  const outside = path.join(dir, 'outside');
  for (const p of [tempDir, tmpDir, overrideDir, frozen, outside]) {
    fs.mkdirSync(p, {recursive: true});
  }
  const sid = `win-sync-${process.pid}`;
  // Stale markers left in TMP while TEMP is now set and empty (e.g. after freeze-off/careful-off).
  fs.writeFileSync(path.join(tmpDir, `octopus-freeze-${sid}.txt`), frozen + '\n');
  fs.writeFileSync(path.join(tmpDir, `octopus-careful-${sid}.txt`), 'active\n');

  const winEnv = {HOME: dir, USERPROFILE: dir, TEMP: tempDir, TMP: tmpDir, CLAUDE_CODE_SESSION_ID: sid};
  const editPayload = JSON.stringify({tool_name: 'Edit', cwd: dir, tool_input: {file_path: path.join(outside, 'x.txt')}});
  const rmPayload = JSON.stringify({tool_name: 'Bash', cwd: dir, tool_input: {command: 'rm -rf /tmp/foo'}});

  // Must NOT fall through to TMP when TEMP is authoritative.
  assert.equal(evaluateGuard(editPayload, winEnv, {platform: 'win32'}).stdout, '');
  assert.equal(evaluateGuard(rmPayload, winEnv, {platform: 'win32'}).stdout, '');

  // When TEMP is unset, TMP becomes authoritative and enforces both markers.
  const tmpOnlyEnv = {HOME: dir, USERPROFILE: dir, TMP: tmpDir, CLAUDE_CODE_SESSION_ID: sid};
  assert.equal(JSON.parse(evaluateGuard(editPayload, tmpOnlyEnv, {platform: 'win32'}).stdout).hookSpecificOutput.permissionDecision, 'deny');
  assert.equal(JSON.parse(evaluateGuard(rmPayload, tmpOnlyEnv, {platform: 'win32'}).stdout).hookSpecificOutput.permissionDecision, 'ask');

  // Explicit OCTOPUS_GUARD_STATE_DIR always takes precedence over TEMP and TMP.
  const overrideEnv = {...tmpOnlyEnv, OCTOPUS_GUARD_STATE_DIR: overrideDir};
  assert.equal(evaluateGuard(editPayload, overrideEnv, {platform: 'win32'}).stdout, '');
  fs.writeFileSync(path.join(overrideDir, `octopus-freeze-${sid}.txt`), frozen + '\n');
  assert.equal(JSON.parse(evaluateGuard(editPayload, overrideEnv, {platform: 'win32'}).stdout).hookSpecificOutput.permissionDecision, 'deny');
});

test('probeVersion reports worker startup errors as structured probe failures instead of throwing (R2 Thread #12)', {skip: IS_WIN}, t => {
  const dir = makeTmpDir(t);
  const permFlag = Number(process.versions.node.split('.')[0]) >= 24 ? '--permission' : '--experimental-permission';
  const script = `
    import {probeVersion} from ${JSON.stringify(new URL('../../runtime/provider-detect.mjs', import.meta.url).href)};
    const res = probeVersion(process.execPath, {args: ['-v'], timeoutMs: 2000});
    console.log(JSON.stringify(res));
  `;
  const run = spawnSync(
    process.execPath,
    [permFlag, '--allow-child-process', '--allow-fs-read=*', '--input-type=module', '-e', script],
    {encoding: 'utf8', cwd: dir},
  );
  assert.equal(run.status, 0, run.stderr);
  const parsed = JSON.parse(run.stdout.trim());
  assert.equal(parsed.ok, false);
  assert.equal(parsed.exitCode, 1);
  assert.equal(parsed.timedOut, false);
  assert.match(parsed.error, /worker startup failed/i);
});

test('probeVersion passes options.cwd to injected synchronous execFile (R2 Thread #13)', t => {
  const dir = makeTmpDir(t);
  const targetCwd = path.join(dir, 'sub');
  fs.mkdirSync(targetCwd, {recursive: true});
  /** @type {Record<string, unknown> | undefined} */
  let seenOpts;
  const res = probeVersion(process.execPath, {
    cwd: targetCwd,
    execFile(_file, _args, opts) {
      seenOpts = opts;
      return 'codex 4.5.6\n';
    },
  });
  assert.equal(res.ok, true);
  assert.equal(res.version, '4.5.6');
  assert.equal(seenOpts?.cwd, targetCwd);
});

// ── 9. Wave 2 CodeRabbit Round 3 regressions (Threads #1, #2, #3, #5) ───────

test('Windows readiness matches adapt validator line limits, tiers, JSON BOM rejection, and hook lookup failures (R3 Threads #1-#3)', t => {
  const dir = makeTmpDir(t);
  const root = path.join(dir, 'plugin');
  fs.cpSync(path.join(installedRoot, 'runtime'), path.join(root, 'runtime'), {recursive: true});
  fs.mkdirSync(path.join(root, 'bin'), {recursive: true});
  fs.copyFileSync(path.join(installedRoot, 'bin', 'octopus.cmd'), path.join(root, 'bin', 'octopus.cmd'));
  fs.mkdirSync(path.join(root, '.claude-plugin'), {recursive: true});
  fs.writeFileSync(path.join(root, '.claude-plugin', 'plugin.json'), '{"version":"1.0.0"}\n');
  for (const rel of WINDOWS_ROUTED_COMMAND_FILES) {
    if (rel === 'config/adapters.json') continue;
    const dst = path.join(root, ...rel.split('/'));
    fs.mkdirSync(path.dirname(dst), {recursive: true});
    fs.copyFileSync(path.join(installedRoot, ...rel.split('/')), dst);
  }
  const cursorManifest = path.join(root, '.cursor-plugin', 'plugin.json');
  fs.mkdirSync(path.dirname(cursorManifest), {recursive: true});
  fs.writeFileSync(cursorManifest, '{"name":"claude-octopus","version":"1.0.0"}\n');
  fs.mkdirSync(path.join(root, 'portable-skills'), {recursive: true});

  const validRegistry = {
    schema_version: 1,
    portable_instructions: 'portable/OCTOPUS.md',
    portable_skills_dir: 'portable-skills',
    tiers: {'1': 'Native', '2': 'Static', '3': 'Rule'},
    adapters: [{
      id: 'cursor',
      name: 'Cursor',
      tier: 2,
      integration_mode: 'static-manifest',
      bundled_hooks: false,
      hooks_manifest: null,
      manifest_paths: ['.cursor-plugin/plugin.json'],
      skills_dir: 'portable-skills',
      target_skills_dir: 'portable-skills',
      context_file: 'portable/OCTOPUS.md',
      rule_target: null,
      invocation: '/octo-<command>',
      implemented: true,
      status: 'static',
      verification_basis: null,
      notes: 'Test cursor adapter',
    }],
  };
  const registryPath = path.join(root, 'config', 'adapters.json');
  const portablePath = path.join(root, 'portable', 'OCTOPUS.md');
  const origPortable = fs.readFileSync(portablePath, 'utf8');
  fs.mkdirSync(path.dirname(registryPath), {recursive: true});
  fs.writeFileSync(registryPath, JSON.stringify(validRegistry, null, 2) + '\n');

  const runAdaptList = () => spawnSync(
    process.execPath,
    [path.join(root, 'runtime', 'cli.mjs'), 'adapt', '--list', '--json'],
    {encoding: 'utf8', env: {HOME: dir, USERPROFILE: dir, PATH: process.env.PATH, OCTOPUS_PLUGIN_ROOT: root}},
  );

  // Baseline valid checkout passes both readiness and adapt --list.
  assert.equal(getHostRuntimeDiagnostic(root, {OCTOPUS_HOST: 'standalone'}, 'win32').windowsReady, true);
  assert.equal(runAdaptList().status, 0);

  // Thread #1a: 61-line portable/OCTOPUS.md fails both readiness and adapt --list (60-line limit).
  fs.writeFileSync(portablePath, Array.from({length: 61}, (_, i) => `line ${i + 1}`).join('\n') + '\n');
  assert.equal(getHostRuntimeDiagnostic(root, {OCTOPUS_HOST: 'standalone'}, 'win32').windowsReady, false);
  assert.ok(missingWindowsCommandFiles(root).includes('portable/OCTOPUS.md'));
  assert.equal(runAdaptList().status, 1);
  fs.writeFileSync(portablePath, origPortable);

  // Thread #1b: registry omitting tiers fails both readiness and adapt --list without throwing.
  const noTiers = {...validRegistry};
  delete /** @type {any} */ (noTiers).tiers;
  fs.writeFileSync(registryPath, JSON.stringify(noTiers, null, 2) + '\n');
  const noTiersMissing = missingWindowsCommandFiles(root);
  assert.ok(noTiersMissing.length > 0 && noTiersMissing.some(m => m.includes('tiers')));
  assert.equal(getHostRuntimeDiagnostic(root, {OCTOPUS_HOST: 'standalone'}, 'win32').windowsReady, false);
  assert.equal(runAdaptList().status, 1);
  fs.writeFileSync(registryPath, JSON.stringify(validRegistry, null, 2) + '\n');

  // Thread #2: UTF-8 BOM in adapters.json or an implemented JSON manifest fails both readiness and adapt --list.
  fs.writeFileSync(registryPath, '\uFEFF' + JSON.stringify(validRegistry, null, 2) + '\n');
  assert.ok(missingWindowsCommandFiles(root).includes('config/adapters.json'));
  assert.equal(runAdaptList().status, 1);
  fs.writeFileSync(registryPath, JSON.stringify(validRegistry, null, 2) + '\n');

  fs.writeFileSync(cursorManifest, '\uFEFF{"name":"claude-octopus","version":"1.0.0"}\n');
  assert.ok(missingWindowsCommandFiles(root).includes('.cursor-plugin/plugin.json'));
  assert.equal(runAdaptList().status, 1);
  fs.writeFileSync(cursorManifest, '{"name":"claude-octopus","version":"1.0.0"}\n');

  // Thread #3: regular file at `hooks` causes lstatSync('hooks/hooks.json') ENOTDIR; must report as diagnostic without throwing.
  const hooksPath = path.join(root, 'hooks');
  fs.writeFileSync(hooksPath, 'not a directory\n');
  assert.ok(missingWindowsCommandFiles(root).includes('hooks/hooks.json'));
  const docReport = runDoctor({
    category: 'installation',
    platform: 'win32',
    nodeVersion: '22.0.0',
    env: {HOME: dir, USERPROFILE: dir, PATH: process.env.PATH, OCTOPUS_HOST: 'standalone', CLAUDE_PLUGIN_ROOT: root},
  });
  assert.equal(docReport.results.find(r => r.name === 'windows-readiness')?.status, 'fail');
  assert.match(docReport.results.find(r => r.name === 'windows-readiness')?.message || '', /hooks\/hooks\.json/);

  // Forbidden root hooks/hooks.json is still rejected as a diagnostic.
  fs.unlinkSync(hooksPath);
  fs.mkdirSync(hooksPath);
  fs.writeFileSync(path.join(hooksPath, 'hooks.json'), '{}\n');
  assert.ok(missingWindowsCommandFiles(root).includes('hooks/hooks.json'));
  assert.equal(getHostRuntimeDiagnostic(root, {OCTOPUS_HOST: 'standalone'}, 'win32').windowsReady, false);
});

test('doctor state check succeeds with explicit CLAUDE_PLUGIN_DATA even when HOME is unset and process.cwd throws ENOENT (R3 Thread #5)', {skip: !test.mock?.method}, t => {
  const dir = makeTmpDir(t);
  const dataDir = path.join(dir, 'plugin-data');
  fs.mkdirSync(dataDir, {recursive: true});

  const cwdMock = t.mock.method(process, 'cwd', () => {
    throw Object.assign(Error('ENOENT: uv_cwd'), {code: 'ENOENT'});
  });
  const logs = [];
  const logMock = t.mock.method(console, 'log', (/** @type {unknown} */ msg) => { logs.push(String(msg)); });
  const rc = doctor(['state', '--json'], {
    CLAUDE_PLUGIN_DATA: dataDir,
    PATH: process.env.PATH,
    OCTOPUS_HOST: 'standalone',
    CLAUDE_PLUGIN_ROOT: installedRoot,
  });
  cwdMock.mock.restore();
  logMock.mock.restore();

  assert.equal(rc, 0);
  const parsed = JSON.parse(logs.at(-1) || '{}');
  assert.equal(parsed.schema_version, '10.0');
  const stateCheck = parsed.results.find((/** @type {any} */ r) => r.name === 'state-directory');
  assert.equal(stateCheck?.status, 'pass');
  assert.equal(stateCheck?.detail, dataDir);
});
