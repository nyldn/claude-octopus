import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import {checkNodeVersion, runSetup, runSetupCli} from '../../runtime/setup.mjs';

const ROOT = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));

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

function parseFrontmatterDescription(filePath) {
  const text = fs.readFileSync(filePath, 'utf8').replace(/\r\n/g, '\n');
  assert.ok(text.startsWith('---\n'), `${filePath}: missing opening YAML frontmatter`);
  const end = text.indexOf('\n---\n', 4);
  assert.notEqual(end, -1, `${filePath}: missing closing YAML frontmatter`);
  const fm = text.slice(4, end);
  const match = fm.match(/^description:\s*(.+)$/m);
  assert.ok(match, `${filePath}: missing description field`);
  const raw = match[1].trim();
  assert.ok(raw.startsWith('"') && raw.endsWith('"'), `${filePath}: Codex description must be double-quoted valid YAML: ${raw}`);
  // JSON.parse validates double-quoted YAML scalar escaping strictly.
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

test('Wave 3B: codex-skills descriptions are <= 90 chars and valid YAML, and portable-skills deduplicate preamble via portable/OCTOPUS.md', () => {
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
    const desc = parseFrontmatterDescription(file);
    const charLen = [...desc].length;
    assert.ok(charLen > 0 && charLen <= 90, `${path.relative(ROOT, file)}: description length ${charLen} > 90: ${desc}`);
    assert.ok(!desc.includes('\n'), `${path.relative(ROOT, file)}: description must be single-line`);
  }

  const portableSample = fs.readFileSync(path.join(ROOT, 'portable-skills/flow-spec/SKILL.md'), 'utf8');
  assert.ok(portableSample.includes('portable/OCTOPUS.md'), 'portable-skills preamble must reference portable/OCTOPUS.md');
  assert.ok(portableSample.includes('portable-host-adapter.md'), 'portable-skills preamble must reference portable-host-adapter.md');
  assert.ok(portableSample.includes('export OCTO_ROOT'), 'portable-skills preamble must retain export OCTO_ROOT');
});

test('Wave 3B: runtime/setup.mjs runs deterministically in --json and --check modes with zero side effects on HOME/TMPDIR', () => {
  const scratch = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-wave3-setup-'));
  try {
    const fakeHome = path.join(scratch, 'home');
    const fakeTmp = path.join(scratch, 'tmp');
    const fakeBin = path.join(scratch, 'bin');
    fs.mkdirSync(path.join(fakeHome, '.claude'), {recursive: true});
    fs.mkdirSync(fakeTmp, {recursive: true});
    fs.mkdirSync(fakeBin, {recursive: true});
    const fakeCodex = path.join(fakeBin, 'codex');
    fs.writeFileSync(fakeCodex, '#!/bin/sh\necho "codex 0.1.0"\n', {mode: 0o755});

    const isolatedEnv = {
      PATH: `${fakeBin}:/usr/bin:/bin`,
      HOME: fakeHome,
      TMPDIR: fakeTmp,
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
