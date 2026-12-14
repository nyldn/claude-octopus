import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {spawnSync, spawn} from 'node:child_process';
import {once} from 'node:events';
import {fileURLToPath} from 'node:url';
import {readJson,updateJson} from '../../runtime/json-store.mjs';
import {homeDir,stateRoot,linkDirectory} from '../../runtime/platform.mjs';

const bin = fileURLToPath(new URL('../../bin/octopus', import.meta.url));
function fixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(),'octopus-runtime-'));
  t.after(() => fs.rmSync(dir,{recursive:true,force:true}));
  return dir;
}

for (const command of ['version','state-path','profile show','profile full','profile invalid','install-state show','install-state record','install-state invalid','cache-check --json','cache-check','repair --json','repair --apply --json','repair --apply --dry-run']) {
  test('runtime parity: ' + command, t => {
    const dir = fixture(t);
    function run(runtime) {
      const home = path.join(dir,runtime);
      fs.mkdirSync(home);
      const result = spawnSync(bin,command.split(' '),{cwd:dir,encoding:'utf8',env:{
        HOME:home, PATH:process.env.PATH, OCTOPUS_RUNTIME:runtime, OCTOPUS_HOST:'standalone'
      }});
      return [result.status,result.stdout.replaceAll(home,'<HOME>'),result.stderr.replaceAll(home,'<HOME>')];
    }
    assert.deepEqual(run('node'),run('bash'));
  });
}

test('auto and explicit routing', t => {
  const dir = fixture(t);
  for (const name of ['bash','dirname','jq']) {
    const exe = spawnSync('which',[name],{encoding:'utf8'}).stdout.trim();
    fs.symlinkSync(exe,path.join(dir,name));
  }
  const run = runtime => spawnSync(bin,['version'],{encoding:'utf8',env:{HOME:dir,PATH:dir,OCTOPUS_RUNTIME:runtime}});
  for (const exists of [false,true]) {
    if (exists) fs.writeFileSync(path.join(dir,'node'),'#!/bin/sh\necho v18.19.0\n',{mode:0o700});
    assert.equal(run('auto').status,0);
    assert.equal(run('node').status,1);
  }
  fs.writeFileSync(path.join(dir,'node'),'#!/bin/sh\n[ "$1" = --version ] && { echo v20.0.0; exit 0; }\necho node-route\n');
  assert.equal(run('auto').stdout,'node-route\n');
  assert.notEqual(run('bash').stdout,'node-route\n');
  assert.equal(run('bogus').status,2);
});

test('JSON writes flush all bytes and reject symlinks and malformed UTF-8', t => {
  const dir = fixture(t);
  const file = path.join(dir,'store.json');
  let flushed = false;
  updateJson(file,() => ({hello:'world'}),{
    writeSync(fd,buf,offset,length) { return fs.writeSync(fd,buf,offset,Math.min(length,2)); },
    fsyncSync(fd) { fs.fsyncSync(fd); flushed = true; }
  });
  assert.ok(flushed);
  assert.equal(readJson(file).hello,'world');
  assert.equal(fs.statSync(file).mode & 0o777,0o600);
  fs.symlinkSync(file,path.join(dir,'alias'));
  assert.throws(() => updateJson(path.join(dir,'alias'),() => 1));
  fs.symlinkSync(dir,path.join(dir,'link'));
  assert.throws(() => updateJson(path.join(dir,'link','other'),() => 1));
  fs.writeFileSync(file,Buffer.from([34,255,34]));
  assert.throws(() => readJson(file));
});

test('stale owner reclamation and concurrent JSON updates', async t => {
  const dir = fixture(t);
  const file = path.join(dir,'store.json');
  const lock = file + '.lock';
  fs.mkdirSync(lock);
  fs.mkdirSync(path.join(lock,'owner-' + os.hostname().replace(/[^A-Za-z0-9._-]/g,'_') + '-2147483647'));
  updateJson(file,() => 0);
  const module = new URL('../../runtime/json-store.mjs',import.meta.url).href;
  const code = 'import {updateJson} from ' + JSON.stringify(module) + ';updateJson(process.argv[1],v=>v+1)';
  const exits = await Promise.all(Array.from({length:6},() => once(spawn(process.execPath,['--input-type=module','-e',code,file]),'exit')));
  assert.ok(exits.every(([status]) => status === 0));
  assert.equal(readJson(file),6);
  assert.equal(fs.existsSync(lock),false);
});

test('Windows locations, junction type, and launcher contract', () => {
  const env = {HOME:'ignored',USERPROFILE:'C:\\Users\\user',LOCALAPPDATA:'D:\\Local'};
  assert.equal(homeDir(env,'win32'),env.USERPROFILE);
  assert.equal(stateRoot(env,'win32'),'D:\\Local\\claude-octopus');
  let args;
  linkDirectory('target','link','win32',{symlinkSync(...values) { args = values; }});
  assert.deepEqual(args,['target','link','junction']);
  const cmd = fs.readFileSync(bin + '.cmd','utf8');
  assert.ok(cmd.includes('node "%~dp0..\\runtime\\cli.mjs" %*'));
  assert.match(cmd,/exit \/b %ERRORLEVEL%/i);
});

test('Windows repair generates an escaped shim next to the stable junction', async t => {
  const {ensureStablePluginRoot} = await import('../../runtime/plugin-root.mjs');
  const dir = fixture(t);
  const root = path.join(dir,'target');
  fs.mkdirSync(path.join(root,'runtime'),{recursive:true});
  fs.writeFileSync(path.join(root,'runtime','cli.mjs'),'');
  const stable = path.join(dir,'plugin %PATH%! &');
  ensureStablePluginRoot(root,stable,'win32');
  const content = fs.readFileSync(path.join(dir,'octopus.cmd'),'utf8');
  assert.ok(content.includes('DisableDelayedExpansion'));
  assert.ok(content.includes('node "%~dp0plugin %%PATH%%! &\\runtime\\cli.mjs" %*'));
  assert.equal(fs.realpathSync(stable),root);
});

test('runtime markers and executable root validation', async t => {
  const {detectHostRuntime,isValidPluginRoot,resolvePluginRoot,installedRoot} = await import('../../runtime/host-runtime.mjs');
  const dir = fixture(t);
  fs.mkdirSync(path.join(dir,'config'));
  fs.writeFileSync(path.join(dir,'config/adapters.json'),'{}');
  assert.equal(isValidPluginRoot(dir),false);
  assert.equal(resolvePluginRoot(installedRoot,{OCTOPUS_PLUGIN_ROOT:dir}),installedRoot);
  assert.equal(detectHostRuntime('',{CLAUDECODE:'1', CODEX_HOME:dir}),'claude');
  assert.equal(detectHostRuntime('',{CLAUDECODE:'1', CODEX_THREAD_ID:'1'}),'codex');
  assert.equal(detectHostRuntime('',{DROID_PLUGIN_ROOT:dir, CODEX_THREAD_ID:'1'}),'factory');
});

test('install receipt preserves host entries, including prototype property names', t => {
  const dir = fixture(t);
  const file = path.join(dir,'.claude-octopus/install-state.json');
  fs.mkdirSync(path.dirname(file));
  fs.writeFileSync(file,JSON.stringify({schema:1,host:'previous',plugin_version:'1'}));
  function run(host,action) {
    return spawnSync(bin,['install-state',action],{env:{HOME:dir,PATH:process.env.PATH,OCTOPUS_RUNTIME:'node',OCTOPUS_HOST:host},encoding:'utf8'});
  }
  for (const host of ['__proto__','constructor','claude']) {
    assert.equal(run(host,'record').status,0);
    assert.equal(JSON.parse(run(host,'show').stdout).current,true);
  }
  const state = readJson(file);
  assert.equal(Object.getPrototypeOf(state.hosts),null);
  assert.deepEqual(Object.keys(state.hosts),['previous','__proto__','constructor','claude']);
  assert.equal(run('invalid host','record').status,2);
  fs.writeFileSync(file,'{"schema":2}{"schema":1}');
  assert.equal(run('claude','record').status,5);
  assert.equal(fs.readFileSync(file,'utf8'),'{"schema":2}{"schema":1}');
});

test('repair refreshes validated Bash wrappers and refuses modified wrappers', t => {
  const dir = fixture(t);
  const stable = path.join(dir,'stable');
  const script = path.join(stable,'scripts/orchestrate.sh');
  fs.mkdirSync(path.dirname(script),{recursive:true});
  fs.writeFileSync(script,'#!/usr/bin/env bash\nexec /stale/scripts/orchestrate.sh "$@"\n',{mode:0o755});
  const env = {HOME:dir, PATH:process.env.PATH,OCTOPUS_RUNTIME:'node',OCTOPUS_STABLE_PLUGIN_ROOT:stable};
  const run = () => spawnSync(bin,['repair','--apply','--json'],{env,encoding:'utf8'});
  assert.equal(JSON.parse(run().stdout).status,'shim');
  fs.appendFileSync(script,'# modified\n');
  assert.equal(JSON.parse(run().stdout).result,'blocked');
});
