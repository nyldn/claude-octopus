import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {
  INSTALL_SPEC,
  PACKAGE_NAME,
  SUPPORTED_HOSTS,
  detectInstalledHosts,
  isEphemeralNpxRoot,
  resolveFactorySelector,
  runInstall,
  runInstallCli,
} from '../../runtime/install.mjs';
import {inspectReceipt, snapshot} from '../../runtime/install-state.mjs';
import {WINDOWS_ROUTED_COMMAND_FILES} from '../../runtime/host-runtime.mjs';
import {runBinCli, resolveGitBashHome} from '../../bin/octopus.mjs';

const ROOT = fs.realpathSync.native(path.resolve(path.dirname(fileURLToPath(import.meta.url)), '../..'));

function makeTempFixture(t) {
  const dir = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'octo-wave3c-')));
  t.after(() => fs.rmSync(dir, {recursive: true, force: true}));
  return dir;
}

/**
 * Create a minimal, self-contained valid plugin root (POSIX + native Windows)
 * so installer tests remain hermetic even if sibling commits edit manifests.
 */
function makeValidPluginRoot(baseDir, subdir = 'plugin-src') {
  const root = path.join(baseDir, subdir);
  fs.mkdirSync(path.join(root, '.claude-plugin'), {recursive: true});
  fs.mkdirSync(path.join(root, '.codex-plugin'), {recursive: true});
  fs.mkdirSync(path.join(root, '.cursor-plugin'), {recursive: true});
  fs.mkdirSync(path.join(root, '.factory-plugin'), {recursive: true});
  fs.mkdirSync(path.join(root, 'adapters', 'factory', '.factory-plugin'), {recursive: true});
  fs.mkdirSync(path.join(root, 'scripts'), {recursive: true});
  fs.mkdirSync(path.join(root, 'config'), {recursive: true});
  fs.mkdirSync(path.join(root, 'commands'), {recursive: true});
  fs.mkdirSync(path.join(root, 'skills'), {recursive: true});
  fs.mkdirSync(path.join(root, 'hooks'), {recursive: true});

  const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
  const starterManifest = JSON.parse(
    fs.readFileSync(path.join(ROOT, 'config/starter-hook-free-manifest.json'), 'utf8'),
  );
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
  fs.writeFileSync(
    path.join(root, '.cursor-plugin/plugin.json'),
    JSON.stringify({
      name: 'claude-octopus',
      version: pkg.version,
    }, null, 2),
  );
  fs.writeFileSync(
    path.join(root, 'opencode.json'),
    JSON.stringify({
      $schema: 'https://opencode.ai/config.json',
      instructions: ['portable/OCTOPUS.md'],
    }, null, 2),
  );
  for (const cmdRel of starterManifest.commands) {
    const cmdName = path.posix.basename(cmdRel);
    fs.writeFileSync(
      path.join(root, 'commands', cmdName),
      `---\ncommand: ${cmdName.replace(/\.md$/, '')}\n---\n`,
    );
  }
  // Extra non-starter commands to verify --hook-free links ONLY the 10 core commands.
  for (const extraCmd of ['deck.md', 'docs.md', 'km.md']) {
    fs.writeFileSync(
      path.join(root, 'commands', extraCmd),
      `---\ncommand: ${extraCmd.replace(/\.md$/, '')}\n---\n`,
    );
  }
  for (const skillRel of starterManifest.skills) {
    const skillName = path.posix.basename(skillRel);
    const skillDir = path.join(root, 'skills', skillName);
    fs.mkdirSync(skillDir, {recursive: true});
    fs.writeFileSync(path.join(skillDir, 'SKILL.md'), `---\nname: ${skillName}\n---\n`);
  }
  // Extra non-starter skill to verify --hook-free links ONLY the listed starter skills.
  const extraSkillDir = path.join(root, 'skills', 'extra-non-starter');
  fs.mkdirSync(extraSkillDir, {recursive: true});
  fs.writeFileSync(path.join(extraSkillDir, 'SKILL.md'), '---\nname: extra-non-starter\n---\n');
  fs.writeFileSync(path.join(root, 'hooks/claude-hooks.json'), JSON.stringify({hooks: {PreToolUse: []}}, null, 2));

  // Copy runtime & Windows-routed command prerequisites so validateRoot passes on win32 too.
  fs.cpSync(path.join(ROOT, 'runtime'), path.join(root, 'runtime'), {recursive: true});
  for (const rel of WINDOWS_ROUTED_COMMAND_FILES) {
    if (rel === 'config/adapters.json') continue;
    const dst = path.join(root, rel);
    fs.mkdirSync(path.dirname(dst), {recursive: true});
    fs.copyFileSync(path.join(ROOT, rel), dst);
  }
  fs.writeFileSync(
    path.join(root, 'config/adapters.json'),
    JSON.stringify({
      schema_version: 1,
      portable_instructions: 'portable/OCTOPUS.md',
      portable_skills_dir: 'portable-skills',
      tiers: {1: 'Native', 2: 'Static', 3: 'Rule'},
      adapters: [{
        id: 'windsurf',
        name: 'Windsurf',
        tier: 3,
        integration_mode: 'rule-file',
        bundled_hooks: false,
        hooks_manifest: null,
        manifest_paths: [],
        skills_dir: null,
        target_skills_dir: null,
        context_file: 'portable/OCTOPUS.md',
        rule_target: {project: '.windsurf/rules/octopus.md', user: null, format: 'marker-block'},
        invocation: 'scripts/orchestrate.sh embrace "<prompt>"',
        implemented: true,
        status: 'static',
        verification_basis: null,
        notes: 'Minimal test registry',
      }],
    }, null, 2) + '\n',
  );

  const orchestrate = path.join(root, 'scripts/orchestrate.sh');
  fs.writeFileSync(orchestrate, '#!/usr/bin/env bash\nexit 0\n', {mode: 0o755});
  if (process.platform !== 'win32') fs.chmodSync(orchestrate, 0o755);
  fs.copyFileSync(
    path.join(ROOT, 'config/starter-hook-free-manifest.json'),
    path.join(root, 'config/starter-hook-free-manifest.json'),
  );
  fs.copyFileSync(
    path.join(ROOT, '.factory-plugin/marketplace.json'),
    path.join(root, '.factory-plugin/marketplace.json'),
  );
  fs.copyFileSync(
    path.join(ROOT, 'adapters/factory/.factory-plugin/plugin.json'),
    path.join(root, 'adapters/factory/.factory-plugin/plugin.json'),
  );
  return root;
}

function makeIsolatedEnv(homeDir, extra = {}) {
  return {
    HOME: homeDir,
    USERPROFILE: homeDir,
    PATH: '',
    ...extra,
  };
}

// ── 1. package.json (@nyldn/octopus) & bin/octopus.mjs ──────────────────────

test('package.json defines @nyldn/octopus brand, Node bin shims, and files entries', () => {
  const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
  const claudePlugin = JSON.parse(fs.readFileSync(path.join(ROOT, '.claude-plugin/plugin.json'), 'utf8'));
  const starterManifest = JSON.parse(fs.readFileSync(path.join(ROOT, 'config/starter-hook-free-manifest.json'), 'utf8'));

  assert.equal(pkg.name, '@nyldn/octopus');
  assert.equal(pkg.version, claudePlugin.version);
  assert.equal(starterManifest.version, pkg.version, 'starter-hook-free-manifest.json version must match package.json');
  assert.deepEqual(pkg.bin, {
    octopus: './bin/octopus.mjs',
    octo: './bin/octopus.mjs',
  });
  assert.ok(fs.statSync(path.join(ROOT, 'bin/octopus.mjs')).isFile(), 'bin/octopus.mjs must exist');
  if (process.platform !== 'win32') {
    assert.ok((fs.statSync(path.join(ROOT, 'bin/octopus.mjs')).mode & 0o111) !== 0, 'bin/octopus.mjs must be executable');
  }
  assert.ok(Array.isArray(pkg.files), 'package.json files must be an array');
  assert.ok(pkg.files.includes('benchmarks/'), 'files[] must include benchmarks/');
  assert.ok(pkg.files.includes('data/benchmarks/'), 'files[] must include the Council benchmark data');
  assert.ok(pkg.files.includes('i18n/'), 'files[] must include i18n/');
  assert.ok(pkg.files.includes('bin/'), 'files[] must include bin/');
  assert.ok(pkg.files.includes('runtime/'), 'files[] must include runtime/');
  assert.equal(pkg.engines?.node, '>=20');
});

test('bin/octopus.mjs executes Node-native commands cross-platform and exits 78 for Bash-only commands on win32', (t) => {
  const tmp = makeTempFixture(t);
  const home = path.join(tmp, 'home');
  fs.mkdirSync(home, {recursive: true});
  const binMjs = path.join(ROOT, 'bin/octopus.mjs');
  const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
  const env = {
    ...process.env,
    HOME: home,
    USERPROFILE: home,
    OCTOPUS_PLUGIN_ROOT: ROOT,
    OCTOPUS_HOST: 'claude',
  };

  const versionRes = spawnSync(process.execPath, [binMjs, 'version'], {env, encoding: 'utf8'});
  assert.equal(versionRes.status, 0, versionRes.stderr);
  assert.equal(versionRes.stdout.trim(), pkg.version);

  const helpRes = spawnSync(process.execPath, [binMjs, '--help'], {env, encoding: 'utf8'});
  assert.equal(helpRes.status, 0, helpRes.stderr);
  assert.match(helpRes.stdout, /Usage: octopus/);

  const mapHelpRes = spawnSync(process.execPath, [binMjs, 'map', '--help'], {env, encoding: 'utf8'});
  assert.equal(mapHelpRes.status, 0, mapHelpRes.stderr);
  assert.match(mapHelpRes.stdout, /map/i);

  const setupRes = spawnSync(process.execPath, [binMjs, 'setup', '--check', '--json'], {env, encoding: 'utf8'});
  assert.equal(setupRes.status, 0, setupRes.stderr);
  const setupParsed = JSON.parse(setupRes.stdout);
  assert.equal(setupParsed.schema, 'octopus/setup-v1');
  assert.equal(setupParsed.plugin.validation, 'pass');

  const installRes = spawnSync(process.execPath, [binMjs, 'install', '--dry-run', '--json'], {env, encoding: 'utf8'});
  assert.equal(installRes.status, 0, installRes.stderr);
  const installParsed = JSON.parse(installRes.stdout);
  assert.equal(installParsed.package, '@nyldn/octopus');
  assert.equal(installParsed.mode, 'dry-run');

  // Bash-only commands on win32 print WSL guidance and exit 78
  const errLines = [];
  const winRc = runBinCli(['session'], {
    platform: 'win32',
    env,
    stderr: line => errLines.push(line),
  });
  assert.equal(winRc, 78);
  assert.match(errLines.join('\n'), /WSL/i);
  assert.match(errLines.join('\n'), /setup/);
  assert.match(errLines.join('\n'), /install/);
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
  assert.match(helpOut.join('\n'), /npx "github:nyldn\/claude-octopus#semver:\*" install/);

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
  const expectedStarterDir = path.join(home, '.claude-octopus', 'starter-hook-free');
  assert.equal(parsed.starter_dir, expectedStarterDir);
  assert.equal(parsed.starter_materialized, false);
  assert.ok(
    parsed.hosts[0].commands.some(cmd => cmd.includes(`claude --plugin-dir "${expectedStarterDir}"`)),
    'dry-run --hook-free must point claude --plugin-dir at starter-hook-free dir',
  );
  assert.equal(fs.existsSync(expectedStarterDir), false, 'dry-run must not materialize starter-hook-free');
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
  assert.equal(fs.realpathSync.native(stableRoot), fs.realpathSync.native(pluginRoot));
  assert.ok(fs.existsSync(receiptFile), 'install-state receipt must be written');

  const expected = snapshot({
    ...env,
    OCTOPUS_HOST: 'claude',
    CLAUDE_PLUGIN_ROOT: pluginRoot,
    CODEX_PLUGIN_ROOT: pluginRoot,
    PLUGIN_DIR: pluginRoot,
  });
  const receipt = inspectReceipt(receiptFile, expected);
  assert.equal(receipt.present, true);
  assert.equal(receipt.current, true, 'recorded install-state receipt must match snapshot');
});

test('runtime/install.mjs refuses --apply from ephemeral _npx or npm_config_cache unless --allow-ephemeral is set', (t) => {
  const tmp = makeTempFixture(t);
  const home = path.join(tmp, 'home');
  fs.mkdirSync(home, {recursive: true});

  // 1. Inside /_npx/
  const npxRoot = makeValidPluginRoot(tmp, path.join('_npx', 'abc123', 'node_modules', '@nyldn', 'octopus'));
  const stable1 = path.join(home, '.claude-octopus', 'plugin');
  const receipt1 = path.join(home, '.claude-octopus', 'install-state.json');
  const env1 = makeIsolatedEnv(home, {
    OCTOPUS_STABLE_PLUGIN_ROOT: stable1,
    OCTOPUS_INSTALL_STATE_FILE: receipt1,
  });

  assert.equal(isEphemeralNpxRoot(npxRoot, env1), true);
  const blockedNpx = runInstall({host: 'claude', apply: true, env: env1, pluginRoot: npxRoot});
  assert.equal(blockedNpx.exitCode, 1);
  assert.equal(blockedNpx.result, 'blocked');
  assert.equal(blockedNpx.applied, false);
  assert.match(blockedNpx.error || '', /ephemeral/i);
  assert.ok((blockedNpx.error || '').includes(`npm install -g ${INSTALL_SPEC}`));
  assert.match(blockedNpx.error || '', /octo@nyldn-plugins/);
  assert.equal(fs.existsSync(stable1), false, 'refused ephemeral apply must not create stable root');
  assert.equal(fs.existsSync(receipt1), false, 'refused ephemeral apply must not write receipt');

  // 2. Inside npm_config_cache
  const cacheDir = path.join(tmp, 'custom-npm-cache');
  const cachedRoot = makeValidPluginRoot(cacheDir, path.join('pkg', 'octopus'));
  const envCache = makeIsolatedEnv(home, {
    npm_config_cache: cacheDir,
    OCTOPUS_STABLE_PLUGIN_ROOT: stable1,
    OCTOPUS_INSTALL_STATE_FILE: receipt1,
  });
  assert.equal(isEphemeralNpxRoot(cachedRoot, envCache), true);
  const blockedCache = runInstall({host: 'claude', apply: true, env: envCache, pluginRoot: cachedRoot});
  assert.equal(blockedCache.exitCode, 1);
  assert.equal(blockedCache.result, 'blocked');
  assert.equal(fs.existsSync(stable1), false);

  // 3. Explicit --allow-ephemeral overrides the guard
  const allowed = runInstall({host: 'claude', apply: true, allowEphemeral: true, env: env1, pluginRoot: npxRoot});
  assert.equal(allowed.exitCode, 0, allowed.error || 'expected --allow-ephemeral to succeed');
  assert.equal(allowed.applied, true);
  assert.equal(fs.realpathSync.native(stable1), fs.realpathSync.native(npxRoot));
});

test('runtime/install.mjs --hook-free validates manifest and materializes a genuinely hook-free starter directory', (t) => {
  const tmp = makeTempFixture(t);
  const home = path.join(tmp, 'home');
  fs.mkdirSync(home, {recursive: true});
  const pluginRoot = makeValidPluginRoot(tmp);
  const stableRoot = path.join(home, '.claude-octopus', 'plugin');
  const receiptFile = path.join(home, '.claude-octopus', 'install-state.json');
  const expectedStarterDir = path.join(home, '.claude-octopus', 'starter-hook-free');
  const env = makeIsolatedEnv(home, {
    OCTOPUS_STABLE_PLUGIN_ROOT: stableRoot,
    OCTOPUS_INSTALL_STATE_FILE: receiptFile,
  });

  // 1. Valid --hook-free --apply materializes starter-hook-free/ with hooks: {} and zero hooks/ dir
  const res = runInstall({host: 'claude', hookFree: true, apply: true, env, pluginRoot});
  assert.equal(res.exitCode, 0, res.error || 'expected --hook-free --apply to succeed');
  assert.equal(res.applied, true);
  assert.equal(res.starter_materialized, true);
  assert.equal(res.starter_dir, expectedStarterDir);
  assert.ok(
    res.hosts[0].commands.some(cmd => cmd.includes(`claude --plugin-dir "${expectedStarterDir}"`)),
    'applied --hook-free must point claude --plugin-dir at starter-hook-free',
  );
  assert.equal(
    res.hosts[0].commands.some(cmd => cmd.includes(`claude --plugin-dir "${stableRoot}"`)),
    false,
    'applied --hook-free must NOT point claude --plugin-dir at hook-enabled stable root',
  );

  const starterManifestPath = path.join(expectedStarterDir, '.claude-plugin', 'plugin.json');
  assert.ok(fs.statSync(starterManifestPath).isFile(), 'materialized .claude-plugin/plugin.json must exist');
  const materializedManifest = JSON.parse(fs.readFileSync(starterManifestPath, 'utf8'));
  assert.deepEqual(materializedManifest.hooks, {}, 'materialized manifest must have "hooks": {}');
  assert.equal(fs.existsSync(path.join(expectedStarterDir, 'hooks')), false, 'starter-hook-free must NOT contain hooks/');
  for (const dirName of ['scripts', 'runtime', 'config']) {
    const linked = path.join(expectedStarterDir, dirName);
    assert.ok(fs.existsSync(linked), `starter-hook-free must link ${dirName}/`);
    assert.equal(fs.realpathSync.native(linked), fs.realpathSync.native(path.join(pluginRoot, dirName)));
  }

  // Lean materialization: commands/ has ONLY the 10 core commands (not extra commands)
  const starterCommandsDir = path.join(expectedStarterDir, 'commands');
  assert.equal(fs.lstatSync(starterCommandsDir).isDirectory(), true);
  assert.equal(fs.lstatSync(starterCommandsDir).isSymbolicLink(), false, 'commands/ must be a curated dir, not a symlink to all commands');
  const starterCommandEntries = fs.readdirSync(starterCommandsDir).sort();
  assert.equal(starterCommandEntries.length, 10, `expected exactly 10 core commands, got ${starterCommandEntries.length}`);
  assert.equal(starterCommandEntries.includes('deck.md'), false, 'non-starter command deck.md must NOT be linked');
  assert.equal(starterCommandEntries.includes('setup.md'), true);
  assert.equal(
    fs.realpathSync.native(path.join(starterCommandsDir, 'setup.md')),
    fs.realpathSync.native(path.join(pluginRoot, 'commands', 'setup.md')),
  );

  // Lean materialization: skills/ has ONLY the 12 listed starter skills (not extra skills)
  const starterSkillsDir = path.join(expectedStarterDir, 'skills');
  assert.equal(fs.lstatSync(starterSkillsDir).isDirectory(), true);
  assert.equal(fs.lstatSync(starterSkillsDir).isSymbolicLink(), false, 'skills/ must be a curated dir, not a symlink to all skills');
  const starterSkillEntries = fs.readdirSync(starterSkillsDir).sort();
  assert.equal(starterSkillEntries.length, materializedManifest.skills.length);
  assert.equal(starterSkillEntries.includes('extra-non-starter'), false, 'non-starter skill must NOT be linked');
  assert.equal(
    fs.realpathSync.native(path.join(starterSkillsDir, 'sys-configure')),
    fs.realpathSync.native(path.join(pluginRoot, 'skills', 'sys-configure')),
  );

  // Idempotent re-apply succeeds cleanly via atomic swap without leaving staging/backup leftovers
  const reapply = runInstall({host: 'claude', hookFree: true, apply: true, env, pluginRoot});
  assert.equal(reapply.exitCode, 0, reapply.error || 'expected --hook-free re-apply to succeed');
  assert.equal(reapply.starter_materialized, true);
  const stateEntries = fs.readdirSync(path.join(home, '.claude-octopus'));
  assert.equal(
    stateEntries.some(name => name.startsWith('.starter-hook-free.')),
    false,
    `unexpected leftover staging/backup dirs: ${stateEntries.join(', ')}`,
  );

  // 2. Destination conflict preserves existing manifest untouched (atomic prevalidation)
  const homeConflict = path.join(tmp, 'home-conflict');
  const conflictStarter = path.join(homeConflict, '.claude-octopus', 'starter-hook-free');
  fs.mkdirSync(path.join(conflictStarter, '.claude-plugin'), {recursive: true});
  fs.mkdirSync(path.join(conflictStarter, 'scripts'), {recursive: true}); // unowned non-symlink dir
  const sentinelManifest = JSON.stringify({name: 'custom-sentinel', hooks: {}, keep: true}) + '\n';
  fs.writeFileSync(path.join(conflictStarter, '.claude-plugin', 'plugin.json'), sentinelManifest);
  const conflictEnv = makeIsolatedEnv(homeConflict, {
    OCTOPUS_STABLE_PLUGIN_ROOT: path.join(homeConflict, '.claude-octopus', 'plugin'),
    OCTOPUS_INSTALL_STATE_FILE: path.join(homeConflict, '.claude-octopus', 'install-state.json'),
  });
  const conflictRes = runInstall({host: 'claude', hookFree: true, apply: true, env: conflictEnv, pluginRoot});
  assert.equal(conflictRes.exitCode, 1);
  assert.equal(conflictRes.applied, false);
  assert.equal(conflictRes.starter_materialized, false);
  assert.match(conflictRes.error || '', /non-symlink/i);
  assert.equal(
    fs.readFileSync(path.join(conflictStarter, '.claude-plugin', 'plugin.json'), 'utf8'),
    sentinelManifest,
    'destination conflict MUST preserve existing starter manifest untouched',
  );
  assert.equal(
    fs.existsSync(path.join(homeConflict, '.claude-octopus', 'install-state.json')),
    false,
    'destination conflict MUST fail before writing install-state receipt',
  );

  // 3. Invalid or missing starter-hook-free-manifest.json refuses BOTH dry-run and --apply
  const badRoot = makeValidPluginRoot(tmp, 'bad-starter-src');
  fs.writeFileSync(
    path.join(badRoot, 'config', 'starter-hook-free-manifest.json'),
    JSON.stringify({name: 'octo', hooks: {PreToolUse: ['oops']}, commands: ['./commands/setup.md']}),
  );
  const homeBad = path.join(tmp, 'home-bad');
  fs.mkdirSync(homeBad, {recursive: true});
  const badDry = runInstall({host: 'claude', hookFree: true, dryRun: true, env: makeIsolatedEnv(homeBad), pluginRoot: badRoot});
  assert.equal(badDry.exitCode, 1);
  assert.equal(badDry.result, 'blocked');
  assert.match(badDry.error || '', /starter-hook-free-manifest\.json/);

  const badApply = runInstall({host: 'claude', hookFree: true, apply: true, env: makeIsolatedEnv(homeBad), pluginRoot: badRoot});
  assert.equal(badApply.exitCode, 1);
  assert.equal(badApply.result, 'blocked');
  assert.equal(badApply.applied, false);
  assert.equal(fs.existsSync(path.join(homeBad, '.claude-octopus')), false, 'invalid --hook-free --apply must not write anything');

  // 4. Real repository --hook-free materialization includes all transitive instruction assets
  const homeReal = path.join(tmp, 'home-real');
  fs.mkdirSync(homeReal, {recursive: true});
  const realStarterDir = path.join(homeReal, '.claude-octopus', 'starter-hook-free');
  const realEnv = makeIsolatedEnv(homeReal, {
    OCTOPUS_STABLE_PLUGIN_ROOT: path.join(homeReal, '.claude-octopus', 'plugin'),
    OCTOPUS_INSTALL_STATE_FILE: path.join(homeReal, '.claude-octopus', 'install-state.json'),
  });
  const realRes = runInstall({host: 'claude', hookFree: true, apply: true, env: realEnv, pluginRoot: ROOT});
  assert.equal(realRes.exitCode, 0, realRes.error || 'expected real ROOT --hook-free --apply to succeed');
  assert.equal(fs.existsSync(path.join(realStarterDir, 'hooks')), false, 'real starter must NOT contain hooks/');
  for (const rel of [
    '.claude/skills/skill-tdd/SKILL.md',
    '.claude/skills/skill-debug/SKILL.md',
    '.claude/skills/skill-deep-research/SKILL.md',
    '.claude/skills/skill-security-framing/SKILL.md',
    'skills/blocks/debug-feedback-loop.md',
    'skills/blocks/engineering-method-selection.md',
    '.claude/skills/skill-doc-sync/SKILL.md',
    '.claude/skills/skill-ship/SKILL.md',
    '.claude/skills/skill-finish-branch/SKILL.md',
    'agents/personas/code-reviewer.md',
    'agents/personas/security-auditor.md',
  ]) {
    assert.ok(
      fs.statSync(path.join(realStarterDir, rel)).isFile(),
      `real hook-free starter missing transitive instruction asset: ${rel}`,
    );
  }
  const realReapply = runInstall({host: 'claude', hookFree: true, apply: true, env: realEnv, pluginRoot: ROOT});
  assert.equal(realReapply.exitCode, 0, realReapply.error || 'expected real ROOT --hook-free re-apply to succeed');
});

test('runtime/install.mjs pins verified root on receipt despite stale ambient CODEX_PLUGIN_ROOT and uses dynamic Factory selector', (t) => {
  const tmp = makeTempFixture(t);
  const home = path.join(tmp, 'home');
  const staleRoot = path.join(tmp, 'stale-codex');
  fs.mkdirSync(home, {recursive: true});
  fs.mkdirSync(staleRoot, {recursive: true});
  const pluginRoot = makeValidPluginRoot(tmp);
  const stableRoot = path.join(home, '.claude-octopus', 'plugin');
  const receiptFile = path.join(home, '.claude-octopus', 'install-state.json');

  const env = makeIsolatedEnv(home, {
    CODEX_PLUGIN_ROOT: staleRoot,
    CLAUDE_PLUGIN_ROOT: staleRoot,
    OCTOPUS_STABLE_PLUGIN_ROOT: stableRoot,
    OCTOPUS_INSTALL_STATE_FILE: receiptFile,
  });

  const res = runInstall({host: 'codex', apply: true, env, pluginRoot});
  assert.equal(res.exitCode, 0, res.error || 'expected codex apply to succeed');
  const expected = snapshot({
    ...env,
    OCTOPUS_HOST: 'codex',
    CLAUDE_PLUGIN_ROOT: pluginRoot,
    CODEX_PLUGIN_ROOT: pluginRoot,
    PLUGIN_DIR: pluginRoot,
  });
  const inspected = inspectReceipt(receiptFile, expected);
  assert.equal(inspected.present, true);
  assert.equal(inspected.current, true);
  assert.equal(inspected.recorded?.plugin_root, fs.realpathSync.native(pluginRoot));
  assert.notEqual(inspected.recorded?.plugin_root, fs.realpathSync.native(staleRoot));

  // Factory selector comes dynamically from .factory-plugin/marketplace.json & adapters/factory/.factory-plugin/plugin.json
  assert.equal(resolveFactorySelector(ROOT), 'claude-octopus@nyldn-plugins');
  const factoryPlan = runInstall({host: 'factory', dryRun: true, env: makeIsolatedEnv(home), pluginRoot: ROOT});
  assert.equal(factoryPlan.exitCode, 0);
  assert.ok(
    factoryPlan.hosts[0].commands.includes('droid plugin install claude-octopus@nyldn-plugins'),
    `expected Factory selector claude-octopus@nyldn-plugins, got: ${JSON.stringify(factoryPlan.hosts[0].commands)}`,
  );
  assert.equal(
    factoryPlan.hosts[0].commands.some(cmd => cmd.includes('claude-octopus@claude-octopus')),
    false,
    'Factory selector must NEVER be claude-octopus@claude-octopus',
  );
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
  const readme = fs.readFileSync(path.join(ROOT, 'README.md'), 'utf8').replace(/\r\n/g, '\n');
  const lines = readme.trimEnd().split('\n');

  assert.ok(lines.length <= 300, `README.md must be <= 300 lines (got ${lines.length})`);
  assert.ok(lines.length >= 180 && lines.length <= 270, `README.md should target ~220-260 lines (got ${lines.length})`);

  const requiredSnippets = [
    "Don't trust one model. Ship with consensus.",
    '![OctoBench Multi-Model Consensus Benchmark](assets/octobench-hero.svg)',
    'docs/BENCHMARKS.md',
    'npx "github:nyldn/claude-octopus#semver:*" install',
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
      'npx "github:nyldn/claude-octopus#semver:*" install',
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

// ── 6. Round 2 Regression Guards ─────────────────────────────────────────────

test('runtime/install.mjs multi-host validation blocks --host all when Codex manifest is missing and never records unvalidated hosts', (t) => {
  const tmp = makeTempFixture(t);
  const home = path.join(tmp, 'home');
  fs.mkdirSync(home, {recursive: true});
  const missingCodexRoot = makeValidPluginRoot(tmp, 'missing-codex-src');
  fs.rmSync(path.join(missingCodexRoot, '.codex-plugin', 'plugin.json'));

  const stableRoot = path.join(home, '.claude-octopus', 'plugin');
  const receiptFile = path.join(home, '.claude-octopus', 'install-state.json');
  const env = makeIsolatedEnv(home, {
    OCTOPUS_STABLE_PLUGIN_ROOT: stableRoot,
    OCTOPUS_INSTALL_STATE_FILE: receiptFile,
  });

  const dryRes = runInstall({host: 'all', dryRun: true, env, pluginRoot: missingCodexRoot});
  assert.equal(dryRes.exitCode, 1);
  assert.equal(dryRes.result, 'blocked');
  assert.equal(dryRes.stable_status_before, 'invalid-target');
  assert.match(dryRes.error || '', /codex/i);

  const applyRes = runInstall({host: 'all', apply: true, env, pluginRoot: missingCodexRoot});
  assert.equal(applyRes.exitCode, 1);
  assert.equal(applyRes.result, 'blocked');
  assert.equal(applyRes.stable_status_before, 'invalid-target');
  assert.equal(applyRes.applied, false);
  assert.deepEqual(applyRes.recorded_hosts, [], 'must never record receipts for unvalidated hosts');
  assert.equal(fs.existsSync(stableRoot), false, 'blocked multi-host apply must not create stable root');
  assert.equal(fs.existsSync(receiptFile), false, 'blocked multi-host apply must not write install-state receipt');
});

test('runtime/install.mjs dry-run next_steps never recommends npx ... install --apply', (t) => {
  const tmp = makeTempFixture(t);
  const home = path.join(tmp, 'home');
  fs.mkdirSync(home, {recursive: true});
  const persistentRoot = makeValidPluginRoot(tmp, 'persistent-src');
  const npxRoot = makeValidPluginRoot(tmp, path.join('_npx', 'temp123', 'node_modules', '@nyldn', 'octopus'));

  for (const root of [persistentRoot, npxRoot]) {
    const res = runInstall({host: 'auto', dryRun: true, env: makeIsolatedEnv(home), pluginRoot: root});
    assert.equal(res.exitCode, 0);
    const joined = res.next_steps.join('\n');
    assert.equal(
      /npx\s+\S+\s+install[^\n]*--apply/.test(joined),
      false,
      `dry-run next_steps must never recommend npx --apply: ${joined}`,
    );
    assert.match(joined, /octopus install --host auto --apply/);
  }
});

test('bin/octopus.mjs resolves OCTOPUS_BASH_HOME via cygpath under Git Bash / MSYS / Cygwin', (t) => {
  const tmp = makeTempFixture(t);
  const fakeHome = '/c/Users/octo-gitbash';
  const expectedWinHome = 'C:/Users/octo-gitbash';

  // 1. Direct helper test with mocked spawn
  const spawnCalls = [];
  const mockSpawn = (cmd, args, opts) => {
    spawnCalls.push({cmd, args, opts});
    return {status: 0, stdout: `${expectedWinHome}\r\n`, stderr: ''};
  };
  const env = {MSYSTEM: 'MINGW64', HOME: fakeHome, PATH: ''};
  const resolved = resolveGitBashHome(env, mockSpawn);
  assert.equal(resolved, expectedWinHome);
  assert.equal(spawnCalls.length, 1);
  assert.equal(spawnCalls[0].cmd, 'cygpath');
  assert.deepEqual(spawnCalls[0].args, ['-am', '--', fakeHome]);
  assert.equal(spawnCalls[0].opts.shell, false);

  // 2. Preserves pre-set OCTOPUS_BASH_HOME without spawning cygpath
  const presetCalls = [];
  const presetResolved = resolveGitBashHome(
    {MSYSTEM: 'MINGW64', HOME: fakeHome, OCTOPUS_BASH_HOME: 'D:/Custom/Home'},
    (...args) => { presetCalls.push(args); return {status: 0, stdout: ''}; },
  );
  assert.equal(presetResolved, 'D:/Custom/Home');
  assert.equal(presetCalls.length, 0);

  // 3. runBinCli sets env.OCTOPUS_BASH_HOME before dispatching Node-native command
  const binEnv = {MSYSTEM: 'MINGW64', HOME: fakeHome, PATH: ''};
  const rc = runBinCli(['--help'], {env: binEnv, spawn: mockSpawn});
  assert.equal(rc, 0);
  assert.equal(binEnv.OCTOPUS_BASH_HOME, expectedWinHome);

  // 4. End-to-end subprocess check with fake cygpath on PATH (POSIX)
  if (process.platform !== 'win32') {
    const fakeBin = path.join(tmp, 'bin');
    const convertedHome = path.join(tmp, 'converted-home');
    fs.mkdirSync(fakeBin, {recursive: true});
    fs.mkdirSync(convertedHome, {recursive: true});
    const fakeCygpath = path.join(fakeBin, 'cygpath');
    fs.writeFileSync(
      fakeCygpath,
      `#!/bin/sh\nif [ "$1" = "-am" ] && [ "$2" = "--" ]; then printf '%s\\n' "${convertedHome}"; exit 0; fi\nexit 1\n`,
      {mode: 0o755},
    );
    fs.chmodSync(fakeCygpath, 0o755);

    const subEnv = {
      ...process.env,
      MSYSTEM: 'MINGW64',
      HOME: '/fake/msys/home',
      PATH: [fakeBin, process.env.PATH || ''].filter(Boolean).join(path.delimiter),
      OCTOPUS_PLUGIN_ROOT: ROOT,
    };
    delete subEnv.OCTOPUS_BASH_HOME;

    // Verify bin/octopus.mjs populates process.env.OCTOPUS_BASH_HOME via cygpath
    const probe = spawnSync(
      process.execPath,
      [
        '--input-type=module',
        '-e',
        `import {runBinCli} from ${JSON.stringify(path.join(ROOT, 'bin/octopus.mjs'))};` +
        `const rc = runBinCli(['version']);` +
        `console.log('BASH_HOME=' + (process.env.OCTOPUS_BASH_HOME || ''));` +
        `process.exit(rc);`,
      ],
      {env: subEnv, encoding: 'utf8'},
    );
    assert.equal(probe.status, 0, probe.stderr);
    assert.match(probe.stdout, new RegExp(`BASH_HOME=${convertedHome.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')}`));
  }
});

test('scripts/release.sh and RELEASING.md track config/starter-hook-free-manifest.json and docs use valid commands', () => {
  const releaseSh = fs.readFileSync(path.join(ROOT, 'scripts/release.sh'), 'utf8');
  assert.match(releaseSh, /'config\/starter-hook-free-manifest\.json'/);
  assert.match(releaseSh, /^git add[^\n]*config\/starter-hook-free-manifest\.json/m);

  const releasingMd = fs.readFileSync(path.join(ROOT, 'RELEASING.md'), 'utf8');
  assert.ok(
    releasingMd.includes('`config/starter-hook-free-manifest.json`'),
    'RELEASING.md versioned-files table must list config/starter-hook-free-manifest.json',
  );

  const readme = fs.readFileSync(path.join(ROOT, 'README.md'), 'utf8');
  assert.ok(
    readme.includes('npm install -g "github:nyldn/claude-octopus#semver:*" && octopus install --host auto --apply && octopus setup'),
    'README.md quickstart must use persistent npm install -g flow',
  );
  assert.equal(readme.includes('npx "github:nyldn/claude-octopus#semver:*" install --host auto --apply'), false);
  assert.ok(readme.includes('claude plugin marketplace add'), 'README.md must offer the plugin marketplace');
  assert.ok(
    readme.indexOf('claude plugin marketplace add') < readme.indexOf('npm install -g'),
    'README.md must offer the plugin marketplace first',
  );
  for (const rel of ['README.md', 'i18n/README.zh-CN.md', 'i18n/README.ja.md', 'i18n/README.ko.md', 'docs/MARKETPLACE-SUBMISSIONS.md', 'runtime/install.mjs', 'runtime/setup.mjs']) {
    assert.doesNotMatch(
      fs.readFileSync(path.join(ROOT, rel), 'utf8'),
      /(?:npx|npm (?:i|install)(?: -g)?) (?:@nyldn\/octopus|\$\{PACKAGE_NAME\})/,
      `${rel} must not install from the npm registry, where the package does not exist`,
    );
  }
  assert.equal(readme.includes('/octo:review main..HEAD'), false, 'README.md must not use unsupported /octo:review main..HEAD');
  assert.equal(readme.includes('octopus doctor [installation|config|updates]'), false, 'README.md must not reference unsupported doctor updates');
  assert.equal(readme.includes('octopus doctor updates'), false);

  for (const rel of ['i18n/README.zh-CN.md', 'i18n/README.ja.md', 'i18n/README.ko.md']) {
    const content = fs.readFileSync(path.join(ROOT, rel), 'utf8');
    assert.ok(
      content.includes('npm install -g "github:nyldn/claude-octopus#semver:*" && octopus install --host auto --apply && octopus setup'),
      `${rel} quickstart must use persistent npm install -g flow`,
    );
    assert.equal(content.includes('npx "github:nyldn/claude-octopus#semver:*" install --host auto --apply'), false, `${rel} must not recommend npx --apply`);
  }
});

test('package.json prepublishOnly validates SemVer 2.0.0 including prereleases and matches npm-publish.yml', (t) => {
  const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
  const script = pkg.scripts?.prepublishOnly;
  assert.equal(typeof script, 'string', 'package.json must define scripts.prepublishOnly');

  // Verify regex parity with .github/workflows/npm-publish.yml
  const workflow = fs.readFileSync(path.join(ROOT, '.github/workflows/npm-publish.yml'), 'utf8');
  const workflowReMatch = workflow.match(/const semverRe = (\/[^\n]+\/);/);
  assert.ok(workflowReMatch, 'npm-publish.yml must define semverRe');
  assert.doesNotMatch(workflow, /^  release:/m, 'GitHub releases must not trigger an npm upload');
  assert.ok(
    script.includes(workflowReMatch[1]),
    'package.json prepublishOnly SemVer regex must match .github/workflows/npm-publish.yml',
  );

  const nodeCodeMatch = script.match(/^node -e "([^"]+)"/);
  assert.ok(nodeCodeMatch, 'prepublishOnly must begin with node -e "..." version check');
  const nodeCode = nodeCodeMatch[1];

  const tmp = makeTempFixture(t);
  const fixture = path.join(tmp, 'pkg-fixture');
  fs.mkdirSync(path.join(fixture, 'scripts'), {recursive: true});
  fs.writeFileSync(path.join(fixture, 'scripts', 'orchestrate.sh'), '#!/usr/bin/env bash\nexit 0\n');
  fs.writeFileSync(path.join(fixture, 'README.md'), '# Fixture\n');

  const runVersionCheck = version => {
    fs.writeFileSync(
      path.join(fixture, 'package.json'),
      JSON.stringify({name: '@nyldn/octopus', version}, null, 2) + '\n',
    );
    if (process.platform !== 'win32') {
      const shRes = spawnSync('sh', ['-c', script], {cwd: fixture, encoding: 'utf8'});
      assert.equal(shRes.error, undefined, shRes.error?.message);
      return shRes.status;
    }
    const nodeRes = spawnSync(process.execPath, ['-e', nodeCode], {cwd: fixture, encoding: 'utf8'});
    assert.equal(nodeRes.error, undefined, nodeRes.error?.message);
    return nodeRes.status;
  };

  for (const valid of ['12.1.0', '12.1.0-rc.1', '12.1.0-beta.2+build.42']) {
    assert.equal(runVersionCheck(valid), 0, `prepublishOnly should accept valid SemVer 2.0.0 version: ${valid}`);
  }
  for (const invalid of ['12.1', 'not-a-version', '01.2.3', '12.1.0-01', '12.1.0-']) {
    assert.notEqual(runVersionCheck(invalid), 0, `prepublishOnly should reject invalid version: ${invalid}`);
  }
});

test('README, i18n READMEs, and docs/BENCHMARKS.md disclose Opus synthesis and direct self-judging', () => {
  const readme = fs.readFileSync(path.join(ROOT, 'README.md'), 'utf8');
  assert.match(readme, /Opus-synthesized/, 'README.md hero caption must disclose Opus-synthesized consensus');

  for (const rel of ['i18n/README.ja.md', 'i18n/README.ko.md', 'i18n/README.zh-CN.md']) {
    const content = fs.readFileSync(path.join(ROOT, rel), 'utf8');
    assert.match(content, /Opus/, `${rel} hero caption must disclose Opus synthesis`);
  }

  const benchmarks = fs.readFileSync(path.join(ROOT, 'docs/BENCHMARKS.md'), 'utf8');
  assert.match(benchmarks, /direct self-judging/i, 'docs/BENCHMARKS.md must directly disclose self-judging overlap');
  assert.match(
    benchmarks,
    /`claude-opus-5-5` served as \*\*both\*\* the consensus synthesizer \*\*and\*\* one of the two blind rubric judges/,
    'docs/BENCHMARKS.md must state plainly that claude-opus-5-5 served as both synthesizer and judge',
  );
});
