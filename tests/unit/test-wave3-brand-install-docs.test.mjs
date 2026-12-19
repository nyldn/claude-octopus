import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {
  PACKAGE_NAME,
  SUPPORTED_HOSTS,
  detectInstalledHosts,
  runInstall,
  runInstallCli,
} from '../../runtime/install.mjs';
import {inspectReceipt, snapshot} from '../../runtime/install-state.mjs';

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..');

function makeTempFixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-wave3c-'));
  t.after(() => fs.rmSync(dir, {recursive: true, force: true}));
  return dir;
}

/**
 * Create a minimal, self-contained valid plugin root so installer tests remain
 * hermetic even if sibling commits are editing manifests in the checkout.
 */
function makeValidPluginRoot(baseDir) {
  const root = path.join(baseDir, 'plugin-src');
  fs.mkdirSync(path.join(root, '.claude-plugin'), {recursive: true});
  fs.mkdirSync(path.join(root, '.codex-plugin'), {recursive: true});
  fs.mkdirSync(path.join(root, 'scripts'), {recursive: true});
  fs.mkdirSync(path.join(root, 'config'), {recursive: true});
  fs.mkdirSync(path.join(root, 'commands'), {recursive: true});

  const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
  fs.writeFileSync(
    path.join(root, '.claude-plugin/plugin.json'),
    JSON.stringify({
      name: 'octo',
      version: pkg.version,
      commands: ['./commands/setup.md'],
    }, null, 2),
  );
  fs.writeFileSync(
    path.join(root, '.codex-plugin/plugin.json'),
    JSON.stringify({
      name: 'claude-octopus',
      version: pkg.version,
    }, null, 2),
  );
  fs.writeFileSync(path.join(root, 'commands/setup.md'), '---\ncommand: setup\n---\n');
  const orchestrate = path.join(root, 'scripts/orchestrate.sh');
  fs.writeFileSync(orchestrate, '#!/usr/bin/env bash\nexit 0\n', {mode: 0o755});
  fs.chmodSync(orchestrate, 0o755);
  fs.copyFileSync(
    path.join(ROOT, 'config/starter-hook-free-manifest.json'),
    path.join(root, 'config/starter-hook-free-manifest.json'),
  );
  return root;
}

function makeIsolatedEnv(homeDir, extra = {}) {
  return {
    HOME: homeDir,
    PATH: '',
    ...extra,
  };
}

// ── 1. package.json (@nyldn/octopus) ─────────────────────────────────────────

test('package.json defines @nyldn/octopus brand, bin shims, and files entries', () => {
  const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
  const claudePlugin = JSON.parse(fs.readFileSync(path.join(ROOT, '.claude-plugin/plugin.json'), 'utf8'));

  assert.equal(pkg.name, '@nyldn/octopus');
  assert.equal(pkg.version, claudePlugin.version);
  assert.deepEqual(pkg.bin, {
    octopus: './bin/octopus',
    octo: './bin/octopus',
  });
  assert.ok(Array.isArray(pkg.files), 'package.json files must be an array');
  assert.ok(pkg.files.includes('benchmarks/'), 'files[] must include benchmarks/');
  assert.ok(pkg.files.includes('i18n/'), 'files[] must include i18n/');
  assert.ok(pkg.files.includes('bin/'), 'files[] must include bin/');
  assert.ok(pkg.files.includes('runtime/'), 'files[] must include runtime/');
  assert.equal(pkg.engines?.node, '>=20');
});

// ── 2. runtime/install.mjs ───────────────────────────────────────────────────

test('runtime/install.mjs default dry-run never mutates external files', (t) => {
  const tmp = makeTempFixture(t);
  const home = path.join(tmp, 'home');
  fs.mkdirSync(path.join(home, '.claude'), {recursive: true});
  const pluginRoot = makeValidPluginRoot(tmp);
  const env = makeIsolatedEnv(home);

  const res = runInstall({env, pluginRoot});
  assert.equal(res.exitCode, 0);
  assert.equal(res.package, PACKAGE_NAME);
  assert.equal(res.mode, 'dry-run');
  assert.equal(res.applied, false);
  assert.equal(res.result, 'ready');
  assert.deepEqual(res.detected_hosts, ['claude']);
  assert.deepEqual(res.selected_hosts, ['claude']);
  assert.equal(fs.existsSync(path.join(home, '.claude-octopus')), false, 'dry-run must not create ~/.claude-octopus');
});

test('runtime/install.mjs --host auto detects installed hosts and falls back safely', (t) => {
  const tmp = makeTempFixture(t);
  const emptyHome = path.join(tmp, 'empty-home');
  fs.mkdirSync(emptyHome, {recursive: true});
  const pluginRoot = makeValidPluginRoot(tmp);

  const fallback = runInstall({env: makeIsolatedEnv(emptyHome), pluginRoot});
  assert.equal(fallback.exitCode, 0);
  assert.deepEqual(fallback.detected_hosts, []);
  assert.deepEqual(fallback.selected_hosts, ['claude']);
  assert.ok(fallback.warnings.some(w => /No supported host/i.test(w)));

  const multiHome = path.join(tmp, 'multi-home');
  for (const dir of ['.claude', '.codex', '.cursor', '.factory', '.opencode']) {
    fs.mkdirSync(path.join(multiHome, dir), {recursive: true});
  }
  const detected = detectInstalledHosts(makeIsolatedEnv(multiHome));
  assert.deepEqual(detected, [...SUPPORTED_HOSTS]);

  const allRes = runInstall({host: 'all', env: makeIsolatedEnv(emptyHome), pluginRoot});
  assert.equal(allRes.exitCode, 0);
  assert.deepEqual(allRes.selected_hosts, [...SUPPORTED_HOSTS]);
  assert.equal(allRes.hosts.length, 5);
});

test('runtime/install.mjs rejects unknown host, unknown flags, and conflicting modes with exit 2', (t) => {
  const tmp = makeTempFixture(t);
  const home = path.join(tmp, 'home');
  fs.mkdirSync(home, {recursive: true});
  const env = makeIsolatedEnv(home);

  const errLines = [];
  const rcHost = runInstallCli(['--host', 'invalid-host'], env, {
    stdout: () => {},
    stderr: line => errLines.push(line),
  });
  assert.equal(rcHost, 2);
  assert.match(errLines.join('\n'), /Unknown host: invalid-host/);

  const rcConflict = runInstallCli(['--apply', '--dry-run'], env, {
    stdout: () => {},
    stderr: () => {},
  });
  assert.equal(rcConflict, 2);

  const rcUnknownFlag = runInstallCli(['--not-a-real-flag'], env, {
    stdout: () => {},
    stderr: () => {},
  });
  assert.equal(rcUnknownFlag, 2);
  assert.equal(fs.existsSync(path.join(home, '.claude-octopus')), false);
});

test('runtime/install.mjs CLI supports --help, --json, and --hook-free starter manifest', (t) => {
  const tmp = makeTempFixture(t);
  const home = path.join(tmp, 'home');
  fs.mkdirSync(home, {recursive: true});
  const pluginRoot = makeValidPluginRoot(tmp);
  const env = makeIsolatedEnv(home);

  const helpOut = [];
  const helpRc = runInstallCli(['--help'], env, {
    stdout: line => helpOut.push(line),
    stderr: () => {},
  });
  assert.equal(helpRc, 0);
  assert.match(helpOut.join('\n'), /npx @nyldn\/octopus install/);

  const jsonOut = [];
  const jsonRc = runInstallCli(['--host=claude', '--hook-free', '--dry-run', '--json'], env, {
    stdout: line => jsonOut.push(line),
    stderr: () => {},
    pluginRoot,
  });
  assert.equal(jsonRc, 0);
  const parsed = JSON.parse(jsonOut.join('\n'));
  assert.equal(parsed.package, '@nyldn/octopus');
  assert.equal(parsed.hook_free, true);
  assert.equal(parsed.starter_manifest?.exists, true);
  assert.equal(parsed.starter_manifest?.valid, true);
  assert.equal(parsed.starter_manifest?.command_count, 10);
  assert.equal(parsed.starter_manifest?.hooks_count, 0);
  assert.equal(parsed.hosts[0].manifest, 'config/starter-hook-free-manifest.json');
  assert.equal(parsed.hosts[0].hook_free, true);
});

test('runtime/install.mjs --apply creates stable plugin root and valid install-state receipt', (t) => {
  const tmp = makeTempFixture(t);
  const home = path.join(tmp, 'home');
  fs.mkdirSync(home, {recursive: true});
  const pluginRoot = makeValidPluginRoot(tmp);
  const stableRoot = path.join(home, '.claude-octopus/plugin');
  const receiptFile = path.join(home, '.claude-octopus/install-state.json');
  const env = makeIsolatedEnv(home, {
    OCTOPUS_STABLE_PLUGIN_ROOT: stableRoot,
    OCTOPUS_INSTALL_STATE_FILE: receiptFile,
  });

  const res = runInstall({host: 'claude', apply: true, env, pluginRoot});
  assert.equal(res.exitCode, 0, res.error || 'expected apply to succeed');
  assert.equal(res.mode, 'apply');
  assert.equal(res.applied, true);
  assert.equal(res.result, 'applied');
  assert.deepEqual(res.recorded_hosts, ['claude']);
  assert.ok(fs.existsSync(stableRoot), 'stable plugin root must exist after --apply');
  assert.equal(fs.realpathSync(stableRoot), fs.realpathSync(pluginRoot));
  assert.ok(fs.existsSync(receiptFile), 'install-state receipt must be written');

  const expected = snapshot({
    ...env,
    OCTOPUS_HOST: 'claude',
    PLUGIN_DIR: pluginRoot,
  });
  const receipt = inspectReceipt(receiptFile, expected);
  assert.equal(receipt.present, true);
  assert.equal(receipt.current, true, 'recorded install-state receipt must match snapshot');
});

test('runtime/install.mjs --apply refuses to overwrite an unowned stable directory', (t) => {
  const tmp = makeTempFixture(t);
  const home = path.join(tmp, 'home');
  const unownedStable = path.join(home, '.claude-octopus/plugin');
  fs.mkdirSync(unownedStable, {recursive: true});
  fs.writeFileSync(path.join(unownedStable, 'user-file.txt'), 'do-not-delete\n');
  const pluginRoot = makeValidPluginRoot(tmp);
  const env = makeIsolatedEnv(home, {
    OCTOPUS_STABLE_PLUGIN_ROOT: unownedStable,
    OCTOPUS_INSTALL_STATE_FILE: path.join(home, '.claude-octopus/install-state.json'),
  });

  const res = runInstall({host: 'claude', apply: true, env, pluginRoot});
  assert.equal(res.exitCode, 1);
  assert.equal(res.result, 'blocked');
  assert.equal(res.applied, false);
  assert.equal(fs.readFileSync(path.join(unownedStable, 'user-file.txt'), 'utf8'), 'do-not-delete\n');
});

// ── 3. Flagship README.md ────────────────────────────────────────────────────

test('README.md meets line budget, flagship positioning, markers, and links', () => {
  const readme = fs.readFileSync(path.join(ROOT, 'README.md'), 'utf8');
  const lines = readme.trimEnd().split('\n');

  assert.ok(lines.length <= 300, `README.md must be <= 300 lines (got ${lines.length})`);
  assert.ok(lines.length >= 180 && lines.length <= 270, `README.md should target ~220-260 lines (got ${lines.length})`);

  const requiredSnippets = [
    "Don't trust one model. Ship with consensus.",
    '![OctoBench Multi-Model Consensus Benchmark](assets/octobench-hero.svg)',
    'docs/BENCHMARKS.md',
    'npx @nyldn/octopus install',
    'octo@nyldn-plugins',
    '/octo:review',
    '/octo:council',
    '/octo:embrace',
    'docs/PR-GATE.md',
    'octopus map',
    'Windows',
    'Node 20+',
    'config/starter-hook-free-manifest.json',
    'docs/WHATS-NEW.md',
    'docs/MARKETPLACE-SUBMISSIONS.md',
    'docs/COMMAND-REFERENCE.md',
    'i18n/README.zh-CN.md',
    'i18n/README.ja.md',
    'i18n/README.ko.md',
    '<!-- BEGIN CURRENT RELEASE -->',
    '<!-- END CURRENT RELEASE -->',
    '<!-- BEGIN CURRENT MODEL DEFAULTS -->',
    '<!-- END CURRENT MODEL DEFAULTS -->',
  ];
  for (const snippet of requiredSnippets) {
    assert.ok(readme.includes(snippet), `README.md missing required snippet: ${snippet}`);
  }
});

// ── 4. Localized i18n READMEs ────────────────────────────────────────────────

test('i18n READMEs exist with idiomatic localized content and back-links', () => {
  const editions = [
    {file: 'i18n/README.zh-CN.md', scriptRe: /[\u4e00-\u9fff]/, siblingLinks: ['README.ja.md', 'README.ko.md']},
    {file: 'i18n/README.ja.md', scriptRe: /[\u3040-\u30ff]/, siblingLinks: ['README.zh-CN.md', 'README.ko.md']},
    {file: 'i18n/README.ko.md', scriptRe: /[\uac00-\ud7af]/, siblingLinks: ['README.zh-CN.md', 'README.ja.md']},
  ];

  for (const {file, scriptRe, siblingLinks} of editions) {
    const fullPath = path.join(ROOT, file);
    assert.ok(fs.existsSync(fullPath), `Missing localized README: ${file}`);
    const content = fs.readFileSync(fullPath, 'utf8');
    assert.match(content, scriptRe, `${file} must contain localized script text`);
    for (const token of [
      '../README.md',
      '../assets/octobench-hero.svg',
      '../docs/BENCHMARKS.md',
      '../docs/PR-GATE.md',
      '../docs/COMMAND-REFERENCE.md',
      '../config/starter-hook-free-manifest.json',
      'npx @nyldn/octopus install',
      '/octo:review',
      '/octo:council',
      '/octo:embrace',
      ...siblingLinks,
    ]) {
      assert.ok(content.includes(token), `${file} missing required token: ${token}`);
    }
  }
});

// ── 5. Open Ecosystem Standards & What's New Archive ─────────────────────────

test('config/starter-hook-free-manifest.json is a valid zero-hook 10-command manifest', () => {
  const manifestPath = path.join(ROOT, 'config/starter-hook-free-manifest.json');
  const manifest = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));

  assert.equal(manifest.name, 'octo');
  assert.equal(manifest.package, '@nyldn/octopus');
  assert.equal(manifest.invocation, 'explicit-only');
  assert.deepEqual(manifest.hooks, {}, 'starter manifest must declare zero shell hooks');
  assert.ok(Array.isArray(manifest.commands), 'commands must be an array');
  assert.equal(manifest.commands.length, 10, 'starter manifest must expose exactly 10 core commands');

  for (const cmdRel of manifest.commands) {
    const resolved = path.resolve(ROOT, cmdRel);
    assert.ok(resolved.startsWith(ROOT + path.sep), `command escapes root: ${cmdRel}`);
    assert.ok(fs.statSync(resolved).isFile(), `starter manifest command missing: ${cmdRel}`);
  }
  assert.ok(Array.isArray(manifest.skills) && manifest.skills.length > 0);
  for (const skillRel of manifest.skills) {
    const resolved = path.resolve(ROOT, skillRel);
    assert.ok(resolved.startsWith(ROOT + path.sep), `skill escapes root: ${skillRel}`);
    assert.ok(fs.statSync(path.join(resolved, 'SKILL.md')).isFile(), `starter manifest skill missing SKILL.md: ${skillRel}`);
  }
});

test('docs/MARKETPLACE-SUBMISSIONS.md and docs/WHATS-NEW.md cover all required standards and links', () => {
  const submissions = fs.readFileSync(path.join(ROOT, 'docs/MARKETPLACE-SUBMISSIONS.md'), 'utf8');
  for (const required of [
    'Agent Plugins v1.0.0',
    'plugin.json',
    'Cursor Marketplace',
    'claude-plugins-official',
    'openai/plugins',
    'skills.sh',
    'config/starter-hook-free-manifest.json',
    '@nyldn/octopus',
  ]) {
    assert.ok(submissions.includes(required), `docs/MARKETPLACE-SUBMISSIONS.md missing: ${required}`);
  }

  const whatsNew = fs.readFileSync(path.join(ROOT, 'docs/WHATS-NEW.md'), 'utf8');
  assert.ok(whatsNew.includes('../README.md'), 'docs/WHATS-NEW.md must link back to README.md');
  assert.ok(whatsNew.includes('../CHANGELOG.md'), 'docs/WHATS-NEW.md must link to CHANGELOG.md');
});
