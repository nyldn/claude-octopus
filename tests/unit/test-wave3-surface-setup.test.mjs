import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {checkNodeVersion, runSetup, runSetupCli} from '../../runtime/setup.mjs';
import {validateRootResult} from '../../runtime/plugin-root.mjs';
import {inspectReceipt, snapshot} from '../../runtime/install-state.mjs';
import {WINDOWS_ROUTED_COMMAND_FILES} from '../../runtime/host-runtime.mjs';

const ROOT = fs.realpathSync.native(path.resolve(fileURLToPath(new URL('../../', import.meta.url))));

const RETIRED_COMMANDS = [
  'budget-mode',
  'standard-mode',
  'premium-mode',
  'costs',
  'dev',
  'ladder',
  'octo',
];

const EXPECTED_CORE_COMMANDS = [
  'setup',
  'auto',
  'review',
  'council',
  'research',
  'embrace',
  'plan',
  'security',
  'model-config',
  'usage',
];

const SIDE_QUEST_COMMANDS = ['deck', 'docs', 'km', 'extract', 'pipeline'];

function lineCount(filePath) {
  const raw = fs.readFileSync(filePath, 'utf8').replace(/\r\n/g, '\n');
  return raw.endsWith('\n') ? raw.slice(0, -1).split('\n').length : raw.split('\n').length;
}

function snapshotTree(dir) {
  const entries = [];
  function walk(current) {
    for (const item of fs.readdirSync(current, {withFileTypes: true})) {
      const full = path.join(current, item.name);
      const rel = path.relative(dir, full);
      if (item.isSymbolicLink()) {
        entries.push(`L:${rel}->${fs.readlinkSync(full)}`);
      } else if (item.isDirectory()) {
        entries.push(`D:${rel}`);
        walk(full);
      } else {
        entries.push(`F:${rel}:${fs.statSync(full).size}`);
      }
    }
  }
  walk(dir);
  return entries.sort();
}

function parseFrontmatterField(filePath, fieldName) {
  const text = fs.readFileSync(filePath, 'utf8').replace(/\r\n/g, '\n');
  assert.ok(text.startsWith('---\n'), `${filePath}: missing opening YAML frontmatter`);
  const end = text.indexOf('\n---\n', 4);
  assert.notEqual(end, -1, `${filePath}: missing closing YAML frontmatter`);
  const fm = text.slice(4, end);
  const re = new RegExp(`^\\s*${fieldName}:\\s*(.+)$`, 'm');
  const match = fm.match(re);
  if (!match) return null;
  const raw = match[1].trim();
  assert.ok(raw.startsWith('"') && raw.endsWith('"'), `${filePath}: ${fieldName} must be double-quoted valid YAML: ${raw}`);
  // JSON.parse validates double-quoted YAML scalar escaping strictly.
  return JSON.parse(raw);
}

function parseOpenAiYamlShortDescription(filePath) {
  const text = fs.readFileSync(filePath, 'utf8').replace(/\r\n/g, '\n');
  const match = text.match(/^\s*short_description:\s*(.+)$/m);
  assert.ok(match, `${filePath}: missing short_description field`);
  const raw = match[1].trim();
  assert.ok(raw.startsWith('"') && raw.endsWith('"'), `${filePath}: short_description must be double-quoted valid YAML: ${raw}`);
  return JSON.parse(raw);
}

test('Wave 3B: all 7 deprecated commands are removed and tiers.core has the exact 10 flagship commands', () => {
  const plugin = JSON.parse(fs.readFileSync(path.join(ROOT, '.claude-plugin/plugin.json'), 'utf8'));
  const compat = JSON.parse(fs.readFileSync(path.join(ROOT, 'config/command-compatibility.json'), 'utf8'));

  assert.equal(plugin.commands.length, 49, `expected 49 registered commands, got ${plugin.commands.length}`);
  assert.deepEqual(compat.tiers.core, EXPECTED_CORE_COMMANDS);
  assert.deepEqual(compat.tiers.deprecated, []);
  assert.deepEqual(compat.entries, []);

  for (const cmd of SIDE_QUEST_COMMANDS) {
    assert.ok(compat.tiers.advanced.includes(cmd), `non-coding command ${cmd} must be in tiers.advanced`);
    assert.ok(!compat.tiers.core.includes(cmd), `non-coding command ${cmd} must not be in tiers.core`);
    assert.ok(!compat.tiers.supported.includes(cmd), `non-coding command ${cmd} must not be in tiers.supported`);
  }

  for (const retired of RETIRED_COMMANDS) {
    assert.equal(fs.existsSync(path.join(ROOT, 'commands', `${retired}.md`)), false, `commands/${retired}.md must be deleted`);
    assert.equal(plugin.commands.includes(`./commands/${retired}.md`), false, `plugin.json must not register ${retired}`);
    const generatedName = retired === 'octo' ? 'octo.md' : `octo-${retired}.md`;
    assert.equal(fs.existsSync(path.join(ROOT, '.cursor-plugin/commands', generatedName)), false, `.cursor-plugin/commands/${generatedName} must be deleted`);
    assert.equal(fs.existsSync(path.join(ROOT, 'adapters/factory/commands', generatedName)), false, `adapters/factory/commands/${generatedName} must be deleted`);
    assert.ok(compat.removed_in_v12?.[retired], `removed_in_v12 must record ${retired}`);
    assert.ok(
      plugin.commands.includes(`./commands/${compat.removed_in_v12[retired].destination}.md`),
      `removed_in_v12.${retired}.destination must point to an active command`,
    );
  }

  const refDoc = fs.readFileSync(path.join(ROOT, 'docs/COMMAND-REFERENCE.md'), 'utf8');
  assert.match(refDoc, /debate.*multi.*council preset/i);
  assert.match(refDoc, /staged-review.*review --staged/i);
  assert.match(refDoc, /careful.*freeze.*unfreeze.*guard/is);
});

test('Wave 3B: extract command and 5 slimmed mega-skills meet line budgets and link existing reference files', () => {
  const extractPath = path.join(ROOT, 'commands/extract.md');
  const extractLines = lineCount(extractPath);
  assert.ok(extractLines <= 450, `commands/extract.md has ${extractLines} lines (budget <= 450)`);
  const extractText = fs.readFileSync(extractPath, 'utf8');
  assert.ok(extractText.includes('docs/references/extract-reference.md'), 'commands/extract.md must link docs/references/extract-reference.md');
  assert.ok(fs.statSync(path.join(ROOT, 'docs/references/extract-reference.md')).isFile());

  const slimSkills = [
    'flow-parallel',
    'flow-deliver',
    'skill-debate',
    'flow-develop',
    'flow-define',
  ];

  for (const name of slimSkills) {
    for (const tree of ['.claude/skills', 'skills']) {
      const skillFile = path.join(ROOT, tree, name, 'SKILL.md');
      const lines = lineCount(skillFile);
      assert.ok(lines <= 500, `${tree}/${name}/SKILL.md has ${lines} lines (budget <= 500)`);
      const text = fs.readFileSync(skillFile, 'utf8');
      assert.ok(text.includes('references/reference.md'), `${tree}/${name}/SKILL.md must link references/reference.md`);
      const refFile = path.join(ROOT, tree, name, 'references/reference.md');
      assert.ok(fs.statSync(refFile).isFile(), `missing ${tree}/${name}/references/reference.md`);
    }
    for (const generatedTree of ['codex-skills', 'portable-skills']) {
      const refFile = path.join(ROOT, generatedTree, name, 'references/reference.md');
      assert.ok(fs.statSync(refFile).isFile(), `missing propagated ${generatedTree}/${name}/references/reference.md`);
    }
  }
});

test('Wave 3B: codex-skills have valid YAML descriptions and <= 90-char short descriptions, and portable-skills deduplicate preamble via portable/OCTOPUS.md', () => {
  const codexRoot = path.join(ROOT, 'codex-skills');
  const skillFiles = [];
  function walk(dir) {
    for (const entry of fs.readdirSync(dir, {withFileTypes: true})) {
      const full = path.join(dir, entry.name);
      if (entry.isDirectory()) walk(full);
      else if (entry.name === 'SKILL.md') skillFiles.push(full);
    }
  }
  walk(codexRoot);
  assert.ok(skillFiles.length >= 60, `expected >= 60 codex skills, found ${skillFiles.length}`);

  for (const file of skillFiles) {
    const desc = parseFrontmatterField(file, 'description');
    assert.ok(typeof desc === 'string', `${path.relative(ROOT, file)}: missing description field`);
    const descLen = [...desc].length;
    assert.ok(descLen > 0 && descLen <= 1024, `${path.relative(ROOT, file)}: description length ${descLen} out of range (1..1024)`);
    assert.ok(!desc.includes('\n'), `${path.relative(ROOT, file)}: description must be single-line`);

    const fmShort = parseFrontmatterField(file, 'short-description') ?? parseFrontmatterField(file, 'short_description');
    if (fmShort !== null) {
      const fmShortLen = [...fmShort].length;
      assert.ok(fmShortLen > 0 && fmShortLen <= 90, `${path.relative(ROOT, file)}: short-description length ${fmShortLen} > 90: ${fmShort}`);
      assert.ok(!fmShort.includes('\n'), `${path.relative(ROOT, file)}: short-description must be single-line`);
    }

    const openAiYaml = path.join(path.dirname(file), 'agents', 'openai.yaml');
    assert.ok(fs.existsSync(openAiYaml), `${path.relative(ROOT, openAiYaml)}: missing agents/openai.yaml`);
    const uiShort = parseOpenAiYamlShortDescription(openAiYaml);
    const uiShortLen = [...uiShort].length;
    assert.ok(uiShortLen > 0 && uiShortLen <= 90, `${path.relative(ROOT, openAiYaml)}: short_description length ${uiShortLen} > 90: ${uiShort}`);
    assert.ok(!uiShort.includes('\n'), `${path.relative(ROOT, openAiYaml)}: short_description must be single-line`);
  }

  const portableSample = fs.readFileSync(path.join(ROOT, 'portable-skills/flow-spec/SKILL.md'), 'utf8');
  assert.ok(portableSample.includes('portable/OCTOPUS.md'), 'portable-skills preamble must reference portable/OCTOPUS.md');
  assert.ok(portableSample.includes('portable-host-adapter.md'), 'portable-skills preamble must reference portable-host-adapter.md');
  assert.ok(portableSample.includes('export OCTO_ROOT'), 'portable-skills preamble must retain export OCTO_ROOT');
});

test('Wave 3B: runtime/setup.mjs runs deterministically in --json and --check modes with zero side effects on HOME/TMPDIR', () => {
  const scratch = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'octo-wave3-setup-')));
  try {
    const isWin = process.platform === 'win32';
    const fakeHome = path.join(scratch, 'home');
    const fakeTmp = path.join(scratch, 'tmp');
    const fakeBin = path.join(scratch, 'bin');
    fs.mkdirSync(path.join(fakeHome, '.claude'), {recursive: true});
    fs.mkdirSync(fakeTmp, {recursive: true});
    fs.mkdirSync(fakeBin, {recursive: true});
    if (isWin) {
      fs.writeFileSync(path.join(fakeBin, 'codex.cmd'), '@echo off\r\necho codex 0.1.0\r\n');
    } else {
      fs.writeFileSync(path.join(fakeBin, 'codex'), '#!/bin/sh\necho "codex 0.1.0"\n', {mode: 0o755});
    }

    const isolatedEnv = {
      PATH: isWin
        ? [fakeBin, path.join(process.env.SystemRoot || 'C:\\Windows', 'System32')].join(path.delimiter)
        : [fakeBin, '/usr/bin', '/bin'].join(path.delimiter),
      HOME: fakeHome,
      USERPROFILE: fakeHome,
      TMPDIR: fakeTmp,
      TEMP: fakeTmp,
      TMP: fakeTmp,
      ...(isWin ? {
        PATHEXT: process.env.PATHEXT || '.COM;.EXE;.BAT;.CMD',
        SystemRoot: process.env.SystemRoot || 'C:\\Windows',
        ComSpec: process.env.ComSpec || 'C:\\Windows\\System32\\cmd.exe',
      } : {}),
      OCTOPUS_PLUGIN_ROOT: ROOT,
      OCTOPUS_HOST: 'claude',
    };

    const beforeHome = snapshotTree(fakeHome);
    const beforeTmp = snapshotTree(fakeTmp);

    const out1 = [];
    const err1 = [];
    const rc1 = runSetupCli(['--check', '--json', '--non-interactive'], isolatedEnv, {
      stdout: line => out1.push(line),
      stderr: line => err1.push(line),
      includeWellKnown: false,
    });
    assert.equal(rc1, 0, `expected exit 0, got ${rc1}: ${err1.join('\n')}`);
    assert.deepEqual(err1, []);

    const out2 = [];
    const rc2 = runSetupCli(['--check', '--json', '--non-interactive'], isolatedEnv, {
      stdout: line => out2.push(line),
      stderr: () => {},
      includeWellKnown: false,
    });
    assert.equal(rc2, 0);
    assert.equal(out1.join('\n'), out2.join('\n'), 'repeated --check --json output must be byte-identical');

    assert.deepEqual(snapshotTree(fakeHome), beforeHome, '--check --json must not touch HOME');
    assert.deepEqual(snapshotTree(fakeTmp), beforeTmp, '--check --json must not touch TMPDIR');

    const parsed = JSON.parse(out1.join('\n'));
    assert.equal(parsed.schema, 'octopus/setup-v1');
    assert.equal(parsed.mode, 'check');
    assert.equal(parsed.non_interactive, true);
    assert.equal(parsed.node.ok, true);
    assert.equal(parsed.plugin.valid, true);
    assert.equal(parsed.plugin.validation, 'pass');
    assert.equal(parsed.plan.find(step => step.id === 'plugin-root')?.status, 'pass');
    assert.equal(parsed.hooks.ok, true);
    assert.equal(parsed.hosts.find(h => h.id === 'claude')?.detected, true);
    assert.equal(parsed.hosts.find(h => h.id === 'codex')?.detected, true);
    assert.equal(parsed.providers.find(p => p.id === 'codex')?.found, true);
    assert.equal(parsed.install_state.present, false);
    assert.ok(Array.isArray(parsed.plan) && parsed.plan.length >= 5);
    assert.ok(Array.isArray(parsed.next_commands) && parsed.next_commands.length >= 1);

    // Direct CLI invocation (--help and --check --json)
    const cliHelp = spawnSync(process.execPath, [path.join(ROOT, 'runtime/setup.mjs'), '--help'], {
      env: isolatedEnv,
      encoding: 'utf8',
    });
    assert.equal(cliHelp.status, 0);
    assert.match(cliHelp.stdout, /Usage: node runtime\/setup\.mjs/);

    const cliBad = runSetupCli(['--bogus'], isolatedEnv, {stdout: () => {}, stderr: () => {}});
    assert.equal(cliBad, 2);

    const cliConflict = runSetupCli(['--apply', '--check'], isolatedEnv, {stdout: () => {}, stderr: () => {}});
    assert.equal(cliConflict, 2);

    assert.equal(checkNodeVersion('18.20.0').ok, false);
    assert.equal(checkNodeVersion('20.0.0').ok, true);
    const oldNode = runSetup({env: isolatedEnv, nodeVersion: '18.19.0', includeWellKnown: false});
    assert.equal(oldNode.status, 'error');
    assert.equal(oldNode.node.ok, false);

    // Explicit --apply updates stable plugin root and records install state cleanly.
    const applyOut = [];
    const applyRc = runSetupCli(['--apply', '--json', '--non-interactive'], isolatedEnv, {
      stdout: line => applyOut.push(line),
      stderr: () => {},
      includeWellKnown: false,
    });
    assert.equal(applyRc, 0, `expected --apply exit 0: ${applyOut.join('\n')}`);
    const applyParsed = JSON.parse(applyOut.join('\n'));
    assert.equal(applyParsed.applied.attempted, true);
    assert.equal(applyParsed.applied.stable_root_updated, true);
    assert.equal(applyParsed.applied.install_state_recorded, true);
    assert.equal(applyParsed.plugin.stable_status, 'ok');
    assert.equal(applyParsed.install_state.current, true);
    assert.equal(applyParsed.status, 'ready');
  } finally {
    fs.rmSync(scratch, {recursive: true, force: true});
  }
});

test('Wave 3B: validateRootResult and setup.mjs propagate root validation failures and never record receipt on failed repair', () => {
  const scratch = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'octo-wave3-setup-guard-')));
  try {
    // 1. validateRootResult supports both (root, platform) and (root, host, platform)
    const validRes = validateRootResult(ROOT, process.platform);
    assert.equal(validRes.ok, true);
    assert.equal(validRes.status, 'pass');
    const validHostRes = validateRootResult(ROOT, 'claude', process.platform);
    assert.equal(validHostRes.ok, true);
    assert.equal(validHostRes.status, 'pass');

    // 2. Broken manifest triggers validateRootResult failure and setup error exit 1
    const brokenRoot = path.join(scratch, 'broken-root');
    fs.mkdirSync(path.join(brokenRoot, '.claude-plugin'), {recursive: true});
    fs.mkdirSync(path.join(brokenRoot, 'scripts'), {recursive: true});
    fs.mkdirSync(path.join(brokenRoot, 'hooks'), {recursive: true});
    fs.cpSync(path.join(ROOT, 'runtime'), path.join(brokenRoot, 'runtime'), {recursive: true});
    for (const rel of WINDOWS_ROUTED_COMMAND_FILES) {
      const dst = path.join(brokenRoot, rel);
      fs.mkdirSync(path.dirname(dst), {recursive: true});
      fs.copyFileSync(path.join(ROOT, rel), dst);
    }
    fs.copyFileSync(path.join(ROOT, 'hooks/claude-hooks.json'), path.join(brokenRoot, 'hooks/claude-hooks.json'));
    fs.copyFileSync(path.join(ROOT, 'hooks/guard.sh'), path.join(brokenRoot, 'hooks/guard.sh'));
    if (process.platform !== 'win32') fs.chmodSync(path.join(brokenRoot, 'hooks/guard.sh'), 0o755);
    const orch = path.join(brokenRoot, 'scripts/orchestrate.sh');
    fs.writeFileSync(orch, '#!/usr/bin/env bash\nexit 0\n', {mode: 0o755});
    if (process.platform !== 'win32') fs.chmodSync(orch, 0o755);
    fs.writeFileSync(path.join(brokenRoot, '.claude-plugin/plugin.json'), '{not-valid-json');

    const invalidRes = validateRootResult(brokenRoot, process.platform);
    assert.equal(invalidRes.ok, false);
    assert.equal(invalidRes.status, 'fail');

    const home1 = path.join(scratch, 'home-broken');
    fs.mkdirSync(home1, {recursive: true});
    const brokenOut = [];
    const brokenRc = runSetupCli(['--check', '--json'], {
      HOME: home1,
      USERPROFILE: home1,
      PATH: '',
      OCTOPUS_PLUGIN_ROOT: brokenRoot,
      OCTOPUS_HOST: 'claude',
    }, {
      stdout: line => brokenOut.push(line),
      stderr: () => {},
      includeWellKnown: false,
    });
    assert.equal(brokenRc, 1, 'broken manifest must cause non-zero setup exit');
    const brokenParsed = JSON.parse(brokenOut.join('\n'));
    assert.equal(brokenParsed.status, 'error');
    assert.equal(brokenParsed.plugin.valid, false);
    assert.equal(brokenParsed.plugin.validation, 'fail');
    assert.equal(brokenParsed.plan.find(step => step.id === 'plugin-root')?.status, 'fail');

    // 3. Failed repair (unowned stable dir) MUST NOT write install-state receipt
    const home2 = path.join(scratch, 'home-failed-repair');
    const unownedStable = path.join(home2, '.claude-octopus/plugin');
    const stateFile = path.join(home2, '.claude-octopus/install-state.json');
    fs.mkdirSync(unownedStable, {recursive: true});
    fs.writeFileSync(path.join(unownedStable, 'user-owned.txt'), 'keep\n');

    const failedApplyOut = [];
    const failedApplyRc = runSetupCli(['--apply', '--json'], {
      HOME: home2,
      USERPROFILE: home2,
      PATH: '',
      OCTOPUS_PLUGIN_ROOT: ROOT,
      OCTOPUS_STABLE_PLUGIN_ROOT: unownedStable,
      OCTOPUS_INSTALL_STATE_FILE: stateFile,
      OCTOPUS_HOST: 'claude',
    }, {
      stdout: line => failedApplyOut.push(line),
      stderr: () => {},
      includeWellKnown: false,
    });
    assert.equal(failedApplyRc, 1, 'failed stable root repair must exit 1');
    const failedApplyParsed = JSON.parse(failedApplyOut.join('\n'));
    assert.equal(failedApplyParsed.status, 'error');
    assert.equal(failedApplyParsed.applied.stable_root_updated, false);
    assert.equal(failedApplyParsed.applied.install_state_recorded, false);
    assert.equal(fs.existsSync(stateFile), false, 'must NOT write install-state receipt after failed repair');

    // 4. Stale ambient CODEX_PLUGIN_ROOT cannot override verified root in setup --apply receipt
    const home3 = path.join(scratch, 'home-stale-codex');
    const staleRoot = path.join(scratch, 'stale-codex-root');
    fs.mkdirSync(home3, {recursive: true});
    fs.mkdirSync(staleRoot, {recursive: true});
    const receipt3 = path.join(home3, '.claude-octopus/install-state.json');
    const stable3 = path.join(home3, '.claude-octopus/plugin');
    const env3 = {
      HOME: home3,
      USERPROFILE: home3,
      PATH: '',
      OCTOPUS_PLUGIN_ROOT: ROOT,
      CODEX_PLUGIN_ROOT: staleRoot,
      OCTOPUS_HOST: 'codex',
      OCTOPUS_STABLE_PLUGIN_ROOT: stable3,
      OCTOPUS_INSTALL_STATE_FILE: receipt3,
    };
    const pinnedRc = runSetupCli(['--apply', '--json'], env3, {
      stdout: () => {},
      stderr: () => {},
      includeWellKnown: false,
    });
    assert.equal(pinnedRc, 0);
    const expected = snapshot({
      ...env3,
      CLAUDE_PLUGIN_ROOT: ROOT,
      CODEX_PLUGIN_ROOT: ROOT,
      PLUGIN_DIR: ROOT,
    });
    const inspected = inspectReceipt(receipt3, expected);
    assert.equal(inspected.present, true);
    assert.equal(inspected.current, true);
    assert.equal(inspected.recorded?.plugin_root, ROOT);
  } finally {
    fs.rmSync(scratch, {recursive: true, force: true});
  }
});

test('Wave 3B: setup.mjs refuses --apply from ephemeral _npx root unless --allow-ephemeral and rejects invalid explicit env overrides', () => {
  const scratch = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'octo-wave3-setup-r2-')));
  try {
    // 1. Invalid explicit OCTOPUS_PLUGIN_ROOT, CLAUDE_PLUGIN_ROOT, CODEX_PLUGIN_ROOT must NOT fall back to checkout root
    const home1 = path.join(scratch, 'home-invalid-env');
    fs.mkdirSync(home1, {recursive: true});
    const bogusPath = path.join(scratch, 'does-not-exist-plugin-root');

    for (const envVar of ['OCTOPUS_PLUGIN_ROOT', 'CLAUDE_PLUGIN_ROOT', 'CODEX_PLUGIN_ROOT']) {
      const out = [];
      const rc = runSetupCli(['--check', '--json'], {
        HOME: home1,
        USERPROFILE: home1,
        PATH: '',
        [envVar]: bogusPath,
      }, {
        stdout: line => out.push(line),
        stderr: () => {},
        includeWellKnown: false,
      });
      assert.equal(rc, 1, `invalid ${envVar} must exit 1`);
      const parsed = JSON.parse(out.join('\n'));
      assert.equal(parsed.status, 'error', `invalid ${envVar} must report status=error`);
      assert.equal(parsed.plugin.valid, false, `invalid ${envVar} must report plugin.valid=false`);
      assert.notEqual(parsed.plugin.root, ROOT, `invalid ${envVar} must NOT silently fall back to installedRoot`);
      assert.match(parsed.plugin.validation_detail, new RegExp(envVar), `diagnostic must name ${envVar}`);
      const rootStep = parsed.plan.find(step => step.id === 'plugin-root');
      assert.equal(rootStep?.status, 'fail');
      assert.match(rootStep?.summary || '', new RegExp(envVar));
    }

    // 2. Ephemeral _npx root: setup --apply refuses unless --allow-ephemeral is passed
    const npxRoot = path.join(scratch, '_npx', 'ephem123', 'node_modules', '@nyldn', 'octopus');
    fs.mkdirSync(path.join(npxRoot, '.claude-plugin'), {recursive: true});
    fs.mkdirSync(path.join(npxRoot, 'config'), {recursive: true});
    fs.mkdirSync(path.join(npxRoot, 'scripts'), {recursive: true});
    fs.mkdirSync(path.join(npxRoot, 'hooks'), {recursive: true});
    fs.cpSync(path.join(ROOT, 'runtime'), path.join(npxRoot, 'runtime'), {recursive: true});
    for (const rel of WINDOWS_ROUTED_COMMAND_FILES) {
      if (rel === 'config/adapters.json') continue;
      const dst = path.join(npxRoot, rel);
      fs.mkdirSync(path.dirname(dst), {recursive: true});
      fs.copyFileSync(path.join(ROOT, rel), dst);
    }
    fs.writeFileSync(
      path.join(npxRoot, 'config/adapters.json'),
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
    const pkg = JSON.parse(fs.readFileSync(path.join(ROOT, 'package.json'), 'utf8'));
    fs.writeFileSync(
      path.join(npxRoot, '.claude-plugin/plugin.json'),
      JSON.stringify({name: 'octo', version: pkg.version}, null, 2),
    );
    fs.copyFileSync(path.join(ROOT, 'hooks/claude-hooks.json'), path.join(npxRoot, 'hooks/claude-hooks.json'));
    fs.copyFileSync(path.join(ROOT, 'hooks/guard.sh'), path.join(npxRoot, 'hooks/guard.sh'));
    if (process.platform !== 'win32') fs.chmodSync(path.join(npxRoot, 'hooks/guard.sh'), 0o755);
    const orch = path.join(npxRoot, 'scripts/orchestrate.sh');
    fs.writeFileSync(orch, '#!/usr/bin/env bash\nexit 0\n', {mode: 0o755});
    if (process.platform !== 'win32') fs.chmodSync(orch, 0o755);

    const home2 = path.join(scratch, 'home-npx');
    fs.mkdirSync(home2, {recursive: true});
    const stable2 = path.join(home2, '.claude-octopus', 'plugin');
    const state2 = path.join(home2, '.claude-octopus', 'install-state.json');
    const npxEnv = {
      HOME: home2,
      USERPROFILE: home2,
      PATH: '',
      OCTOPUS_PLUGIN_ROOT: npxRoot,
      OCTOPUS_STABLE_PLUGIN_ROOT: stable2,
      OCTOPUS_INSTALL_STATE_FILE: state2,
      OCTOPUS_HOST: 'claude',
    };

    const refusedOut = [];
    const refusedRc = runSetupCli(['--apply', '--json'], npxEnv, {
      stdout: line => refusedOut.push(line),
      stderr: () => {},
      includeWellKnown: false,
    });
    assert.equal(refusedRc, 1, 'setup --apply must refuse ephemeral _npx root');
    const refusedParsed = JSON.parse(refusedOut.join('\n'));
    assert.equal(refusedParsed.status, 'error');
    assert.equal(refusedParsed.applied.stable_root_updated, false);
    assert.equal(refusedParsed.applied.install_state_recorded, false);
    assert.ok(refusedParsed.applied.errors.some(e => /ephemeral/i.test(e)));
    assert.equal(fs.existsSync(stable2), false, 'refused ephemeral setup --apply must not create stable root');
    assert.equal(fs.existsSync(state2), false, 'refused ephemeral setup --apply must not write install-state receipt');

    // Explicitly passing --allow-ephemeral allows setup --apply
    const allowedOut = [];
    const allowedRc = runSetupCli(['--apply', '--allow-ephemeral', '--json'], npxEnv, {
      stdout: line => allowedOut.push(line),
      stderr: () => {},
      includeWellKnown: false,
    });
    assert.equal(allowedRc, 0, `expected --allow-ephemeral to succeed: ${allowedOut.join('\n')}`);
    const allowedParsed = JSON.parse(allowedOut.join('\n'));
    assert.notEqual(allowedParsed.status, 'error');
    assert.equal(allowedParsed.applied.stable_root_updated, true);
    assert.equal(allowedParsed.applied.install_state_recorded, true);
    assert.equal(allowedParsed.plugin.stable_status, 'ok');
    assert.equal(allowedParsed.install_state.current, true);
    assert.ok(allowedParsed.applied.warnings.some(w => /allow-ephemeral/i.test(w)));
    assert.equal(fs.realpathSync.native(stable2), fs.realpathSync.native(npxRoot));
  } finally {
    fs.rmSync(scratch, {recursive: true, force: true});
  }
});
