import test from 'node:test';
import {createHash} from 'node:crypto';
import {ensureStablePluginRoot, stableStatus, validateRoot, windowsShim, repair, cacheCheck} from '../../runtime/plugin-root.mjs';
import {detectHostRuntime, installedRoot, isValidPluginRoot, missingWindowsCommandFiles, resolvePluginRoot, WINDOWS_ROUTED_COMMAND_FILES} from '../../runtime/host-runtime.mjs';
import {version} from '../../runtime/config.mjs';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import {spawnSync, spawn} from 'node:child_process';
import {once} from 'node:events';
import {fileURLToPath} from 'node:url';
import {readJson,updateJson,updateWindowsSetting} from '../../runtime/json-store.mjs';
import {homeDir,stateRoot,resolveStateDir,linkDirectory} from '../../runtime/platform.mjs';
import {installState, receiptSchema} from '../../runtime/install-state.mjs';
import {evaluateGuard} from '../../runtime/hooks/guard.mjs';

const bin = fileURLToPath(new URL('../../bin/octopus', import.meta.url));
const nativeWindows = process.platform === 'win32';
const nodeTooOld = Number(process.versions.node.split('.')[0]) < 20;
const posix = {skip: nativeWindows};
const routed = {skip: nodeTooOld || nativeWindows};
const parity = {skip: routed.skip || (spawnSync('jq',['--version']).status !== 0 && 'Bash parity needs jq')};
// Early Node 19 lacks per-test cleanup hooks.
const deferredCleanup = [];
process.once('exit', () => { for (const cleanup of deferredCleanup) cleanup(); });

function fixture(t) {
  const dir = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(),'octopus-runtime-')));
  const cleanup = () => fs.rmSync(dir,{recursive:true,force:true});
  if (t.after) t.after(cleanup);
  else deferredCleanup.push(cleanup);
  return dir;
}

function copyWindowsCommandFiles(root, {fullRegistry = false} = {}) {
  for (const rel of WINDOWS_ROUTED_COMMAND_FILES) {
    if (!fullRegistry && rel === 'config/adapters.json') continue;
    const dst = path.join(root, rel);
    fs.mkdirSync(path.dirname(dst), {recursive: true});
    fs.copyFileSync(path.join(installedRoot, rel), dst);
  }
  if (fullRegistry) {
    const registry = JSON.parse(fs.readFileSync(path.join(installedRoot, 'config/adapters.json'), 'utf8'));
    for (const adapter of registry.adapters) {
      if (!adapter.implemented) continue;
      for (const rel of adapter.manifest_paths || []) {
        const dst = path.join(root, rel);
        if (!fs.existsSync(dst)) {
          fs.mkdirSync(path.dirname(dst), {recursive: true});
          fs.copyFileSync(path.join(installedRoot, rel), dst);
        }
      }
      if (adapter.context_file) {
        const dst = path.join(root, adapter.context_file);
        if (!fs.existsSync(dst)) {
          fs.mkdirSync(path.dirname(dst), {recursive: true});
          fs.copyFileSync(path.join(installedRoot, adapter.context_file), dst);
        }
      }
      if (adapter.skills_dir) {
        fs.mkdirSync(path.join(root, adapter.skills_dir), {recursive: true});
      }
    }
  } else {
    const minimalRegistry = {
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
    };
    fs.mkdirSync(path.join(root, 'config'), {recursive: true});
    fs.writeFileSync(path.join(root, 'config/adapters.json'), JSON.stringify(minimalRegistry, null, 2) + '\n');
  }
}

function linkFixtureTool(directory, name, required = true) {
  const candidates = name === 'node' ? [process.execPath]
    : (process.env.PATH || '').split(path.delimiter).map(entry => path.resolve(entry, name));
  const executable = candidates.find(candidate => {
    try {
      fs.accessSync(candidate, fs.constants.X_OK);
      return fs.statSync(candidate).isFile();
    } catch { return false; }
  });
  if (executable) fs.symlinkSync(executable,path.join(directory,name));
  else if (required) assert.fail('Missing fixture tool: ' + name);
}

for (const command of ['version','state-path','profile show','profile full','profile invalid','install-state show','install-state record','install-state invalid','cache-check --json','cache-check','repair --json','repair --apply --json','repair --apply --dry-run']) {
  const needsJq = /^(install-state (show|record)|profile (show|full)|cache-check|repair (?!.*--dry-run))/.test(command);
  test('runtime parity: ' + command, needsJq ? parity : routed, t => {
    const dir = fixture(t);
    function run(runtime) {
      const home = path.join(dir,runtime);
      fs.mkdirSync(home);
      const result = spawnSync(bin,command.split(' '),{cwd:dir,encoding:'utf8',env:{
        HOME:home, PATH:process.env.PATH, OCTOPUS_RUNTIME:runtime, OCTOPUS_HOST:'standalone'
      }});
      if (command === 'profile full') {
        assert.equal(result.status,0,result.stderr);
        const show = spawnSync(bin,['profile','show'],{cwd:dir,encoding:'utf8',
          env:{HOME:home,PATH:process.env.PATH,OCTOPUS_RUNTIME:runtime}});
        assert.equal(show.status,0,show.stderr);
        assert.equal(show.stdout,'full\n');
      }
      return [result.status,result.stdout.replaceAll(home,'<HOME>'),result.stderr.replaceAll(home,'<HOME>')];
    }
    assert.deepEqual(run('node'),run('bash'));
  });
}

test('auto and explicit routing', routed, t => {
  const dir = fixture(t);
  fs.writeFileSync(path.join(dir,'jq'),'#!/bin/sh\necho bash-route\n',{mode:0o755});
  for (const name of ['bash','dirname']) {
    linkFixtureTool(dir,name);
  }
  const run = runtime => spawnSync(bin,['version'],{encoding:'utf8',env:{HOME:dir,PATH:dir,OCTOPUS_RUNTIME:runtime}});
  for (const exists of [false,true]) {
    if (exists) fs.writeFileSync(path.join(dir,'node'),'#!/bin/sh\necho v18.19.0\n',{mode:0o700});
    assert.equal(run('auto').status,0);
    assert.equal(run('node').status,1);
  }
  fs.writeFileSync(path.join(dir,'node'),'#!/bin/sh\n[ "$1" = --version ] && { echo v20.0.0; exit 0; }\necho node-route\n');
  assert.equal(run('auto').stdout,'node-route\n');
  assert.equal(run('bash').stdout,'bash-route\n');
  assert.equal(run('bogus').status,2);
});

test('Git Bash passes its converted home to native Node or keeps auto on Bash', routed, t => {
  const dir = fixture(t);
  for (const name of ['bash','dirname']) linkFixtureTool(dir,name);
  const helper = path.join(dir,'cygpath');
  fs.writeFileSync(helper,'#!/bin/sh\n[ "$3" = "/git/home" ] || exit 1\nprintf "C:/Git Home\\n"\n',{mode:0o755});
  fs.writeFileSync(path.join(dir,'node'),'#!/bin/sh\n[ "$1" = --version ] && { echo v20.0.0; exit 0; }\nprintf "%s\\n" "$OCTOPUS_BASH_HOME"\n',{mode:0o755});
  fs.writeFileSync(path.join(dir,'jq'),'#!/bin/sh\necho bash-route\n',{mode:0o755});
  const run = runtime => spawnSync(bin,['version'],{encoding:'utf8',env:{
    HOME:'/git/home',USERPROFILE:'C:/Windows Home',PATH:dir,MSYSTEM:'MINGW64',OCTOPUS_RUNTIME:runtime
  }});
  for (const runtime of ['auto','node']) assert.equal(run(runtime).stdout,'C:/Git Home\n');
  fs.unlinkSync(helper);
  assert.equal(run('auto').stdout,'bash-route\n');
  assert.equal(run('node').status,1);
});

test('Git Bash passes converted OCTOPUS_BASH_HOME to Node-only commands (map, setup, install) and fails clearly without Node 20+ or cygpath', routed, t => {
  const dir = fixture(t);
  for (const name of ['bash','dirname']) linkFixtureTool(dir,name);
  const helper = path.join(dir,'cygpath');
  const fakeNode = path.join(dir,'node');
  fs.writeFileSync(helper,'#!/bin/sh\n[ "$3" = "/git/home" ] || exit 1\nprintf "C:/Git Home\\n"\n',{mode:0o755});
  fs.writeFileSync(fakeNode,'#!/bin/sh\n[ "$1" = --version ] && { echo v20.0.0; exit 0; }\nprintf "%s|%s\\n" "$2" "$OCTOPUS_BASH_HOME"\n',{mode:0o755});
  for (const cmd of ['map','setup','install']) {
    const ok = spawnSync(bin,[cmd],{encoding:'utf8',env:{
      HOME:'/git/home',USERPROFILE:'C:/Windows Home',PATH:dir,MSYSTEM:'MINGW64'
    }});
    assert.equal(ok.status,0,ok.stderr);
    assert.equal(ok.stdout,`${cmd}|C:/Git Home\n`);
  }
  fs.unlinkSync(helper);
  for (const cmd of ['map','setup','install']) {
    const noCyg = spawnSync(bin,[cmd],{encoding:'utf8',env:{
      HOME:'/git/home',USERPROFILE:'C:/Windows Home',PATH:dir,MSYSTEM:'MINGW64'
    }});
    assert.equal(noCyg.status,1);
    assert.match(noCyg.stderr,/Unable to convert the shell home/);
  }
  fs.writeFileSync(fakeNode,'#!/bin/sh\n[ "$1" = --version ] && { echo v18.19.0; exit 0; }\nexit 0\n',{mode:0o755});
  for (const cmd of ['map','setup','install']) {
    const oldNode = spawnSync(bin,[cmd],{encoding:'utf8',env:{HOME:dir,PATH:dir}});
    assert.equal(oldNode.status,1);
    assert.match(oldNode.stderr,new RegExp(`octopus ${cmd} requires Node\\.js 20\\+`));
  }
});

test('JSON writes flush all bytes and reject symlinks and malformed UTF-8', posix, t => {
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
  assert.throws(() => updateJson(path.join(dir,'link','other'),() => 1,undefined,{boundary:dir}));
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
  const exits = await Promise.all(Array.from({length:6},async () => {
    const child = spawn(process.execPath,['--input-type=module','-e',code,file]);
    let stderr = '';
    child.stderr.setEncoding('utf8').on('data',chunk => { stderr += chunk; });
    const [status,signal] = await once(child,'close');
    return {status,signal,stderr};
  }));
  for (const {status,signal,stderr} of exits) {
    assert.equal(status,0,stderr || `writer exited with status ${status}, signal ${signal}`);
  }
  assert.equal(readJson(file),6);
  assert.equal(fs.existsSync(lock),false);
});

for (const scenario of ['temporary denial', 'persistent denial', 'lost ownership', 'other error', 'unreadable destination']) {
  test('Windows JSON replacement handles ' + scenario, {skip: !test.mock?.method}, t => {
    const dir = fixture(t);
    const file = path.join(dir,'store.json');
    const lock = file + '.lock';
    updateJson(file,() => 1);
    const rename = fs.renameSync;
    const denied = Object.assign(Error('JSON destination is in use'), {
      code: scenario === 'other error' ? 'EISDIR' : 'EPERM'
    });
    const unreadable = Object.assign(Error('Cannot stat JSON destination'), {code:'EIO'});
    let attempts = 0, writes = 0;
    let destinationUnreadable = false;
    const lstat = fs.lstatSync;
    t.mock.method(fs,'lstatSync',(target,options) => {
      if (target === file && destinationUnreadable) throw unreadable;
      return lstat(target,options);
    });
    t.mock.method(fs,'renameSync',(source,destination) => {
      if (destination === file && (++attempts === 1 || scenario === 'persistent denial')) throw denied;
      return rename(source,destination);
    });
    const wait = t.mock.method(Atomics,'wait',() => {
      assert.equal(readJson(file),1);
      if (scenario === 'lost ownership') {
        rename(lock,path.join(dir,'previous-lock'));
        fs.mkdirSync(path.join(lock,'successor'),{recursive:true});
      }
      destinationUnreadable = scenario === 'unreadable destination';
      return 'timed-out';
    });
    const platform = Object.getOwnPropertyDescriptor(process,'platform');
    Object.defineProperty(process,'platform',{...platform,value:'win32'});
    try {
      const write = () => updateJson(file,value => { writes++; return value + 1; });
      if (scenario === 'temporary denial') write();
      else assert.throws(write,error => error === (scenario === 'unreadable destination' ? unreadable : denied));
    } finally {
      destinationUnreadable = false;
      Object.defineProperty(process,'platform',platform);
    }
    assert.equal(writes,1);
    assert.equal(readJson(file),scenario === 'temporary denial' ? 2 : 1);
    if (scenario === 'persistent denial') {
      assert.ok(attempts > 1 && attempts <= 21);
    } else {
      assert.equal(attempts,scenario === 'temporary denial' ? 2 : 1);
    }
    if (scenario === 'other error') assert.equal(wait.mock.callCount(),0);
    if (scenario === 'lost ownership') {
      assert.equal(wait.mock.callCount(),1);
      assert.deepEqual(fs.readdirSync(lock),['successor']);
    } else {
      assert.equal(fs.existsSync(lock),false);
    }
    assert.ok(fs.readdirSync(dir).every(name => !name.startsWith('.octopus-')));
  });
}

for (const scenario of ['temporary denial', 'persistent denial', 'successor']) {
  test('Windows receipt lock retirement handles ' + scenario, {skip: !test.mock?.method}, t => {
    const dir = fixture(t);
    const file = path.join(dir,'store.json');
    const lock = file + '.lock';
    const original = path.join(dir,'original');
    const rename = fs.renameSync;
    const platform = Object.getOwnPropertyDescriptor(process,'platform');
    const denied = Object.assign(Error('Windows directory is in use'),{code:'EPERM'});
    let attempts = 0, writes = 0;
    t.mock.method(fs,'renameSync',(source,destination) => {
      if (source === lock && (++attempts === 1 || scenario !== 'temporary denial')) throw denied;
      return rename(source,destination);
    });
    const wait = t.mock.method(Atomics,'wait',() => {
      if (scenario === 'successor') {
        rename(lock,original);
        fs.mkdirSync(path.join(lock,'successor'),{recursive:true});
      }
      return 'timed-out';
    });
    const write = () => updateJson(file,() => ++writes);
    Object.defineProperty(process,'platform',{...platform,value:'win32'});
    try {
      if (scenario === 'temporary denial') write();
      else assert.throws(write,error => {
        assert.equal(error.exitCode,6);
        assert.equal(error.committedPath,file);
        assert.equal(error.cause,denied);
        return true;
      });
    } finally {
      Object.defineProperty(process,'platform',platform);
    }
    assert.equal(writes,1);
    assert.equal(readJson(file),1);
    assert.ok(wait.mock.callCount() > 0);
    if (scenario === 'successor') {
      assert.equal(attempts,1);
      assert.deepEqual(fs.readdirSync(lock),['successor']);
      assert.equal(fs.readdirSync(original).length,1);
    } else {
      assert.ok(attempts > 1 && attempts < 100);
      assert.equal(fs.existsSync(lock),scenario === 'persistent denial');
    }
    assert.ok(fs.readdirSync(dir).every(name => !name.startsWith('.octo-lock-')));
  });
}

test('a Windows claim retries when the winning writer retires before inspection', {skip: !test.mock?.method}, t => {
  const dir = fixture(t);
  const file = path.join(dir,'store.json');
  const lock = file + '.lock';
  const retired = path.join(dir,'retired');
  const rename = fs.renameSync;
  const platform = Object.getOwnPropertyDescriptor(process,'platform');
  const collision = Object.assign(Error('Windows lock rename was denied'),{code:'EPERM'});
  let collided = false;
  t.mock.method(fs,'renameSync',(source,destination) => {
    if (destination === lock && !collided) {
      fs.mkdirSync(path.join(lock,'winner'),{recursive:true});
      fs.writeFileSync(file,'1\n');
      collided = true;
      // The winner commits and retires its directory before the loser can stat it.
      rename(lock,retired);
      throw collision;
    }
    return rename(source,destination);
  });
  Object.defineProperty(process,'platform',{...platform,value:'win32'});
  try {
    updateJson(file,value => value + 1);
  } finally {
    Object.defineProperty(process,'platform',platform);
  }
  assert.ok(collided);
  assert.equal(readJson(file),2);
  assert.equal(fs.existsSync(lock),false);
  assert.deepEqual(fs.readdirSync(retired),['winner']);
});

test('a persistent Windows claim denial reaches the caller without writing state', {skip: !test.mock?.method}, t => {
  const dir = fixture(t);
  const file = path.join(dir,'store.json');
  const platform = Object.getOwnPropertyDescriptor(process,'platform');
  const denied = Object.assign(Error('Access denied'),{code:'EPERM'});
  const rename = t.mock.method(fs,'renameSync',() => { throw denied; });
  t.mock.method(Atomics,'wait',() => 'ok');
  Object.defineProperty(process,'platform',{...platform,value:'win32'});
  try {
    assert.throws(() => updateJson(file,() => 1),error => error === denied);
  } finally {
    Object.defineProperty(process,'platform',platform);
  }
  assert.ok(rename.mock.callCount() > 1);
  assert.deepEqual(fs.readdirSync(dir),[]);
});

test('a later lock holder supersedes an earlier Windows claim denial', {skip: !test.mock?.method}, t => {
  const dir = fixture(t);
  const file = path.join(dir,'store.json');
  const lock = file + '.lock';
  const owner = 'owner-' + os.hostname().replace(/[^A-Za-z0-9._-]/g,'_') + '-' + process.pid;
  const platform = Object.getOwnPropertyDescriptor(process,'platform');
  const denied = Object.assign(Error('Access denied'),{code:'EPERM'});
  const rename = t.mock.method(fs,'renameSync',() => { throw denied; });
  t.mock.method(Atomics,'wait',() => fs.mkdirSync(path.join(lock,owner),{recursive:true}));
  Object.defineProperty(process,'platform',{...platform,value:'win32'});
  try {
    assert.throws(() => updateJson(file,() => 1),{exitCode:6});
  } finally {
    Object.defineProperty(process,'platform',platform);
  }
  assert.equal(rename.mock.callCount(),1);
  assert.equal(fs.existsSync(file),false);
  assert.deepEqual(fs.readdirSync(lock),[owner]);
});

test('Windows locations, junction type, and launcher contract', () => {
  const env = {HOME:'ignored',USERPROFILE:'C:\\Users\\user',LOCALAPPDATA:'D:\\Local'};
  assert.equal(homeDir(env,'win32'),env.USERPROFILE);
  assert.equal(homeDir({...env,OCTOPUS_BASH_HOME:'D:/Git Home'},'win32'),'D:/Git Home');
  assert.equal(stateRoot(env,'win32'),'D:\\Local\\claude-octopus');
  let args;
  linkDirectory('target','link','win32',{symlinkSync(...values) { args = values; }});
  assert.deepEqual(args,['target','link','junction']);
  const cmd = fs.readFileSync(bin + '.cmd','utf8');
  assert.ok(cmd.includes('for %%I in ("%~dp0..") do set "PLUGIN_DIR=%%~fI"'));
  assert.ok(cmd.includes('node "%~dp0..\\runtime\\cli.mjs" %*'));
  assert.match(cmd,/set "ERRORLEVEL="[\s\S]*call node -e/i);
  assert.match(cmd,/exit \/b %ERRORLEVEL%/i);
});

test('Windows repair generates an escaped shim next to the stable junction', t => {
  const dir = fixture(t);
  const root = path.join(dir,'target');
  fs.cpSync(path.join(installedRoot,'runtime'),path.join(root,'runtime'),{recursive:true});
  copyWindowsCommandFiles(root);
  const stable = path.join(dir,'plugin %PATH%! &');
  ensureStablePluginRoot(root,stable,'win32');
  const content = fs.readFileSync(path.join(dir,'octopus.cmd'),'utf8');
  assert.ok(content.includes('DisableDelayedExpansion'));
  assert.ok(content.includes('node "%~dp0plugin %%PATH%%! &\\runtime\\cli.mjs" %*'));
  assert.match(content,/set "ERRORLEVEL="\r\nnode .*%[\s\S]*exit \/b %ERRORLEVEL%/);
  assert.equal(fs.realpathSync.native(stable),fs.realpathSync.native(root));
  const file = path.join(dir,'octopus.cmd');
  const next = path.join(dir,'plugin-next');
  fs.writeFileSync(file,content.replace('set "ERRORLEVEL="\r\n',''));
  ensureStablePluginRoot(root,stable,'win32');
  assert.equal(fs.readFileSync(file,'utf8'),content);
  assert.throws(() => ensureStablePluginRoot(root,next,'win32'),/belongs to a different stable directory/);
  assert.equal(fs.lstatSync(next,{throwIfNoEntry:false}),undefined);
  assert.equal(fs.readFileSync(file,'utf8'),content);
  fs.writeFileSync(file,content + 'echo user\r\n');
  const conflict = path.join(dir,'conflict');
  assert.throws(() => ensureStablePluginRoot(root,conflict,'win32'),/launcher/i);
  assert.equal(fs.lstatSync(conflict,{throwIfNoEntry:false}),undefined);
  assert.match(fs.readFileSync(file,'utf8'),/echo user/);
});

test('runtime markers and executable root validation', t => {
  const dir = fixture(t);
  fs.mkdirSync(path.join(dir,'config'));
  fs.writeFileSync(path.join(dir,'config/adapters.json'),'{}');
  assert.equal(isValidPluginRoot(dir),false);
  assert.equal(resolvePluginRoot(installedRoot,{OCTOPUS_PLUGIN_ROOT:dir}),installedRoot);
  assert.equal(detectHostRuntime('',{CLAUDECODE:'1', CODEX_HOME:dir}),'claude');
  assert.equal(detectHostRuntime('',{CLAUDECODE:'1', CODEX_THREAD_ID:'1'}),'codex');
  assert.equal(detectHostRuntime('',{DROID_PLUGIN_ROOT:dir, CODEX_THREAD_ID:'1'}),'factory');
});

test('install receipt preserves host entries, including prototype property names', routed, t => {
  const dir = fixture(t);
  const file = path.join(dir,'.claude-octopus/install-state.json');
  fs.mkdirSync(path.dirname(file));
  fs.writeFileSync(file,'{"schema":1,"host":"previous","plugin_version":"1","revision":9007199254740993}');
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
  assert.match(fs.readFileSync(file,'utf8'),/"revision":9007199254740993/);
  assert.match(run('previous','show').stdout,/"revision":9007199254740993/);
  assert.equal(run('invalid host','record').status,2);
  fs.writeFileSync(file,'{"schema":2}{"schema":1}');
  assert.equal(run('claude','record').status,5);
  assert.equal(fs.readFileSync(file,'utf8'),'{"schema":2}{"schema":1}');
});

test('repair refreshes validated Bash wrappers and refuses modified wrappers', routed, t => {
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

test('POSIX repair preserves a destination replaced during a wrapper batch', {skip: process.platform === 'win32' || !test.mock?.method}, t => {
  const dir = fs.realpathSync.native(fixture(t));
  const stable = path.join(dir,'stable');
  const first = path.join(stable,'scripts/orchestrate.sh');
  const later = path.join(stable,'scripts/install-deps.sh');
  fs.mkdirSync(path.dirname(first),{recursive:true});
  fs.writeFileSync(first,'#!/usr/bin/env bash\nexec /stale/scripts/orchestrate.sh "$@"\n',{mode:0o755});
  const replacement = '#!/usr/bin/env bash\nprintf "%s\\n" "user-owned script"\n';
  const rename = fs.renameSync;
  t.mock.method(fs,'renameSync',(src,dst) => {
    rename(src,dst);
    if (dst === first) fs.writeFileSync(later,replacement,{mode:0o755});
  });
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],{HOME:dir,OCTOPUS_STABLE_PLUGIN_ROOT:stable}),1);
  assert.equal(JSON.parse(log.mock.calls.at(-1).arguments[0]).result,'failed');
  assert.equal(fs.readFileSync(later,'utf8'),replacement);
});

test('symlinked HOME and dotfile state dir match Bash across profile, install-state, and repair', parity, t => {
  const dir = fixture(t);
  for (const kind of ['home', 'dotdir']) {
    function runCmd(runtime, args) {
      const base = path.join(dir, kind + '-' + runtime + '-' + args[0]);
      const realHome = path.join(base, 'real-home');
      let home = realHome;
      fs.mkdirSync(realHome, {recursive: true});
      if (kind === 'home') {
        home = path.join(base, 'link-home');
        fs.symlinkSync(realHome, home);
      } else {
        const dotTarget = path.join(base, 'dotfiles-octo');
        fs.mkdirSync(dotTarget, {recursive: true});
        fs.symlinkSync(dotTarget, path.join(realHome, '.claude-octopus'));
      }
      fs.mkdirSync(path.join(home, '.claude-octopus'), {recursive: true});
      fs.writeFileSync(path.join(home, '.claude-octopus', 'user-config.json'), JSON.stringify({context_profile: 'full'}));
      const res = spawnSync(bin, args, {
        cwd: dir, encoding: 'utf8',
        env: {HOME: home, PATH: process.env.PATH, OCTOPUS_RUNTIME: runtime, OCTOPUS_HOST: 'standalone'},
      });
      return [res.status, res.stdout.replaceAll(home, '<HOME>'), res.stderr.replaceAll(home, '<HOME>')];
    }
    for (const args of [['profile', 'show'], ['install-state', 'record'], ['repair', '--apply', '--json']]) {
      const nodeRes = runCmd('node', args);
      const bashRes = runCmd('bash', args);
      assert.deepEqual(nodeRes, bashRes, kind + ' ' + args.join(' '));
      assert.equal(nodeRes[0], 0, kind + ' ' + args.join(' '));
    }
  }
});

test('ambient PLUGIN_DIR, empty OCTOPUS_RUNTIME, and symlinked PWD match Bash', parity, t => {
  const dir = fixture(t);
  const scriptsDir = path.join(path.dirname(path.dirname(bin)), 'scripts');
  for (const args of [['install-state', 'show'], ['repair', '--json'], ['cache-check', '--json']]) {
    const run = runtime => {
      const home = path.join(dir, runtime + '-' + args[0]);
      fs.mkdirSync(home, {recursive: true});
      const res = spawnSync(bin, args, {
        cwd: dir, encoding: 'utf8',
        env: {HOME: home, PATH: process.env.PATH, OCTOPUS_RUNTIME: runtime, OCTOPUS_HOST: 'standalone', PLUGIN_DIR: scriptsDir},
      });
      return [res.status, res.stdout.replaceAll(home, '<HOME>'), res.stderr.replaceAll(home, '<HOME>')];
    };
    assert.deepEqual(run('node'), run('bash'), args.join(' '));
  }

  // Empty OCTOPUS_RUNTIME defaults to auto; unrouted commands ignore OCTOPUS_RUNTIME.
  assert.equal(spawnSync(bin, ['version'], {encoding: 'utf8', env: {HOME: dir, PATH: process.env.PATH, OCTOPUS_RUNTIME: ''}}).status, 0);
  assert.equal(spawnSync(bin, ['help'], {encoding: 'utf8', env: {HOME: dir, PATH: process.env.PATH, OCTOPUS_RUNTIME: ''}}).status, 0);
  assert.equal(spawnSync(bin, ['help'], {encoding: 'utf8', env: {HOME: dir, PATH: process.env.PATH, OCTOPUS_RUNTIME: 'bogus'}}).status, 0);

  // Unset HOME inside a symlinked PWD uses logical PWD matching Bash.
  const realDir = path.join(dir, 'real-pwd');
  const linkDir = path.join(dir, 'link-pwd');
  fs.mkdirSync(realDir);
  fs.symlinkSync(realDir, linkDir);
  const runPwd = runtime => spawnSync(bin, ['state-path'], {
    cwd: linkDir, encoding: 'utf8',
    env: {PATH: process.env.PATH, PWD: linkDir, OCTOPUS_RUNTIME: runtime},
  });
  assert.equal(runPwd('node').stdout, runPwd('bash').stdout);
});

test('hook and context profiles match Bash across config sources', parity, t => {
  const home = fixture(t);
  const dir = path.join(home,'.claude-octopus');
  fs.mkdirSync(dir);
  const legacy = path.join(dir,'user-config.json');
  fs.writeFileSync(legacy,'{"context_profile":"core","hook_profile":"full"}');
  function check(extra, expected, context = 'core') {
    for (const runtime of ['bash','node']) {
      const env = {HOME:home,PATH:process.env.PATH,OCTOPUS_RUNTIME:runtime,OCTOPUS_HOST:'claude',...extra};
      const run = spawnSync(bin,['install-state','show'],{env,encoding:'utf8'});
      assert.equal(run.status,0,run.stderr);
      const state = JSON.parse(run.stdout).expected;
      assert.deepEqual([state.hook_profile,state.context_profile],[expected,context],runtime + JSON.stringify(extra));
    }
  }
  check({},'full');
  const mirror = path.join(dir,'plugin-user-config.json');
  fs.writeFileSync(mirror,'{"hook_profile":"workflow"}');
  check({},'orchestration');
  check({OCTOPUS_HOST:'codex'},'full');
  const custom = path.join(home,'custom');
  const digest = createHash('sha256').update(custom).digest('hex');
  fs.writeFileSync(path.join(dir,'plugin-user-config-' + digest + '.json'),'{"hook_profile":"minimal"}');
  check({CLAUDE_CONFIG_DIR:custom+'///'},'core');
  const data = path.join(home,'data');
  fs.mkdirSync(data);
  const snapshot = path.join(data,'user-config.json');
  fs.writeFileSync(snapshot,'{"hook_profile":"core"}');
  const env = {CLAUDE_PLUGIN_DATA:data};
  check(env,'core');
  check({...env,OCTOPUS_HOST:'',CODEX_HOME:home},'core');
  check({...env,OCTOPUS_HOST:'',CODEX_THREAD_ID:'test'},'full');
  const option = {...env,CLAUDE_PLUGIN_OPTION_HOOK_PROFILE:'workflow'};
  check(option,'orchestration');
  check({...option,OCTOPUS_CONTEXT_PROFILE:'all'},'full','full');
  check({...option,OCTOPUS_CONTEXT_PROFILE:'all',OCTOPUS_HOOK_PROFILE:'minimal'},'core','full');
  fs.symlinkSync(data,path.join(home,'alias'));
  check({CLAUDE_PLUGIN_DATA:path.join(home,'alias')},'full');
  fs.unlinkSync(snapshot);
  fs.symlinkSync(mirror,snapshot);
  check(env,'full');
  fs.unlinkSync(legacy);
  fs.writeFileSync(path.join(home,'settings'),'{"context_profile":"workflow"}');
  fs.symlinkSync(path.join(home,'settings'),legacy);
  check(env,'orchestration','orchestration');
  fs.unlinkSync(snapshot);
  fs.linkSync(path.join(home,'settings'),snapshot);
  check(env,'orchestration','orchestration');
  for (const runtime of ['bash','node']) {
    const run = spawnSync(bin,['profile','show'],{encoding:'utf8',env:{HOME:home,PATH:process.env.PATH,OCTOPUS_RUNTIME:runtime}});
    assert.equal(run.stdout,'orchestration\n');
  }
});

test('state-path uses the workflow MD5 fallback without SHA utilities', routed, t => {
  const dir = fixture(t);
  for (const name of ['bash','dirname','node']) {
    linkFixtureTool(dir,name);
  }
  fs.writeFileSync(
    path.join(dir,'md5sum'),
    '#!/bin/sh\nwhile IFS= read -r line || [ -n "$line" ]; do :; done\necho 0123456789abcdef0123456789abcdef\n',
    {mode:0o755},
  );
  for (const runtime of ['bash','node','auto']) {
    const run = spawnSync(bin,['state-path'],{cwd:dir,encoding:'utf8',env:{HOME:dir,PATH:dir,OCTOPUS_RUNTIME:runtime}});
    assert.equal(run.status,0,run.stderr);
    assert.match(run.stdout,/\/projects\/0123456789abcdef0123456789abcdef\/state.json/);
  }
});

test('state-path uses the existing POSIX workflow namespace for paths ending in a newline', routed, t => {
  const dir = fixture(t);
  for (const [project, workspace] of [['project\n', 'workspace'], ['project', 'workspace\n']]) {
    const cwd = path.join(dir, project);
    fs.mkdirSync(cwd);
    const env = {HOME: dir, PATH: process.env.PATH, CLAUDE_OCTOPUS_WORKSPACE: path.join(dir, workspace)};
    const run = runtime => spawnSync(bin, ['state-path'], {
      cwd, encoding: 'utf8', env: {...env, OCTOPUS_RUNTIME: runtime},
    });
    const baseline = run('bash');
    assert.equal(baseline.status, 0, baseline.stderr);
    assert.match(baseline.stdout, /\/workspace\/projects\/[a-f0-9]{32}(?:[a-f0-9]{32})?\/state\.json\n$/);
    for (const runtime of ['node', 'auto']) {
      const actual = run(runtime);
      assert.equal(actual.status, 0, actual.stderr);
      assert.equal(actual.stdout, baseline.stdout, runtime + ' ' + JSON.stringify([project, workspace]));
    }
    const direct = spawnSync(process.execPath, [path.join(installedRoot, 'runtime/cli.mjs'), 'state-path'], {
      cwd, encoding: 'utf8', env,
    });
    assert.equal(direct.status, 0, direct.stderr);
    assert.equal(direct.stdout, baseline.stdout);
  }
});

test('version fails visibly for broken manifests while diagnostics keep working', t => {
  const root = fixture(t);
  fs.cpSync(path.join(installedRoot,'runtime'),path.join(root,'runtime'),{recursive:true});
  const cli = path.join(root,'runtime/cli.mjs');
  for (const host of ['claude','codex']) {
    const manifest = path.join(root,'.' + host + '-plugin/plugin.json');
    fs.mkdirSync(path.dirname(manifest));
    fs.writeFileSync(manifest,'{"version":');
    const run = spawnSync(process.execPath,[cli,'version'],{encoding:'utf8'});
    assert.equal(run.status,1);
    assert.ok(run.stderr);
    assert.equal(run.stdout,'');
    assert.equal(version(root),'unknown');
    fs.unlinkSync(manifest);
  }
});

test('plugin manifest readers accept one leading UTF-8 BOM', t => {
  const root = fixture(t);
  const cli = path.join(root, 'runtime/cli.mjs');
  const manifest = path.join(root, '.codex-plugin/plugin.json');
  fs.cpSync(path.join(installedRoot, 'runtime'), path.dirname(cli), {recursive: true});
  copyWindowsCommandFiles(root);
  fs.mkdirSync(path.dirname(manifest));
  const cliVersion = () => spawnSync(process.execPath, [cli, 'version'], {encoding: 'utf8'});

  fs.writeFileSync(manifest, '\uFEFF{"version":"1.2.3"}');
  const stringVersion = cliVersion();
  assert.equal(stringVersion.status, 0, stringVersion.stderr);
  assert.equal(stringVersion.stdout, '1.2.3\n');
  assert.equal(version(root), '1.2.3');
  assert.equal(validateRoot(root, 'codex', 'win32'), 'manifest, runtime, and typed references are valid');

  fs.writeFileSync(manifest, '\uFEFF{"version":9007199254740993}');
  const numericVersion = cliVersion();
  assert.equal(numericVersion.status, 0, numericVersion.stderr);
  assert.equal(numericVersion.stdout, '9007199254740993\n');
  assert.equal(version(root), '9007199254740993');

  for (const invalid of ['\uFEFF{"version":', '\uFEFF\uFEFF{"version":"1.2.3"}']) {
    fs.writeFileSync(manifest, invalid);
    const run = cliVersion();
    assert.equal(run.status, 1);
    assert.equal(run.stdout, '');
    assert.equal(version(root), 'unknown');
    assert.match(validateRoot(root, 'codex', 'win32'), /manifest is invalid/);
  }
});

test('lifecycle diagnostics fall back to a readable Codex manifest', {skip: process.platform === 'win32' || process.getuid?.() === 0}, t => {
  const root = fixture(t);
  const claude = path.join(root,'.claude-plugin/plugin.json');
  const codex = path.join(root,'.codex-plugin/plugin.json');
  for (const manifest of [claude,codex]) fs.mkdirSync(path.dirname(manifest));
  fs.writeFileSync(claude,'{"version":"1.0.0"}',{mode:0o000});
  fs.writeFileSync(codex,'{"version":"2.0.0"}');
  assert.throws(() => fs.readFileSync(claude),{code:'EACCES'});
  assert.equal(version(root),'2.0.0');

  fs.cpSync(path.join(installedRoot,'runtime'),path.join(root,'runtime'),{recursive:true});
  const run = spawnSync(process.execPath,[path.join(root,'runtime/cli.mjs'),'version'],{encoding:'utf8'});
  assert.equal(run.status,1);
  assert.match(run.stderr,/EACCES/);
  assert.equal(run.stdout,'');

  fs.chmodSync(claude,0o600);
  assert.equal(version(root),'1.0.0');
  fs.writeFileSync(claude,'{"version":');
  assert.equal(version(root),'unknown');
});

test('lifecycle uses the Codex manifest for a Claude symlink loop', posix, t => {
  const root = fixture(t);
  const claude = path.join(root,'.claude-plugin/plugin.json');
  const codex = path.join(root,'.codex-plugin/plugin.json');
  for (const manifest of [claude,codex]) fs.mkdirSync(path.dirname(manifest));
  fs.symlinkSync('plugin.json',claude);
  fs.writeFileSync(codex,'{"version":"9.9.9"}');
  assert.equal(version(root),'9.9.9');
  fs.cpSync(path.join(installedRoot,'runtime'),path.join(root,'runtime'),{recursive:true});
  const direct = spawnSync(process.execPath,[path.join(root,'runtime/cli.mjs'),'version'],{encoding:'utf8'});
  assert.equal(direct.status,1);
  assert.match(direct.stderr,/ELOOP/);
});

test('ownerless locks cannot prove abandonment at any age, and Bash reclaims dead Node owners', {skip: nativeWindows || !test.mock?.method}, t => {
  const dir = fixture(t);
  const file = path.join(dir,'value');
  const lock = file + '.lock';
  fs.mkdirSync(lock);
  t.mock.method(Atomics,'wait',() => 'ok');
  // Fresh empty lock mimics Bash _octo_lifecycle_lock between mkdir(lock) and mkdir(owner).
  assert.throws(() => updateJson(file,() => 1),{exitCode:6});
  assert.equal(fs.readdirSync(lock).length,0);
  // A suspended Bash writer can still publish its owner after five minutes.
  const staleTime = new Date(Date.now() - 310_000);
  fs.utimesSync(lock,staleTime,staleTime);
  assert.throws(() => updateJson(file,() => 1),{exitCode:6});
  assert.deepEqual(fs.readdirSync(lock),[]);
  fs.rmdirSync(lock);
  let observedOwner = '';
  updateJson(file,() => {
    const entries = fs.readdirSync(lock);
    assert.equal(entries.length,1);
    observedOwner = entries[0];
    assert.match(observedOwner,/^owner-[A-Za-z0-9._-]+-[1-9][0-9]*$/);
    return 1;
  });
  assert.equal(readJson(file),1);
  // Dead Node owner name (no UUID suffix) is reclaimable by Bash _octo_lifecycle_reclaim.
  const host = os.hostname().replace(/[^A-Za-z0-9._-]/g,'_');
  fs.mkdirSync(path.join(lock,'owner-' + host + '-2147483647'),{recursive:true});
  const bashReclaim = spawnSync('bash',['-c',
    'source scripts/lib/lifecycle.sh; _octo_lifecycle_reclaim "$1" "$2"','_',lock,host],
    {cwd:installedRoot,encoding:'utf8'});
  assert.equal(bashReclaim.status,0,bashReclaim.stderr);
  assert.equal(fs.existsSync(lock),false);
});

test('a delayed stale-owner takeover cannot retire a successor', {skip: !test.mock?.method}, t => {
  const dir = fs.realpathSync.native(fixture(t));
  const file = path.join(dir,'value');
  const lock = file + '.lock';
  const prefix = 'owner-' + os.hostname().replace(/[^A-Za-z0-9._-]/g,'_') + '-';
  const stale = path.join(lock,prefix + '2147483647');
  fs.mkdirSync(stale,{recursive:true});
  const successor = path.join(lock,prefix + process.pid);
  const rename = fs.renameSync;
  let raced = false;
  t.mock.method(fs,'renameSync',(src,dst) => {
    if (src === stale) {
      raced = true;
      rename(stale,successor);
    }
    return rename(src,dst);
  });
  t.mock.method(Atomics,'wait',() => 'ok');
  assert.throws(() => updateJson(file,() => 1),{exitCode:6});
  assert.ok(raced);
  assert.ok(fs.existsSync(successor));
  assert.equal(fs.existsSync(file),false);
});

function pluginFixture(dir) {
  const root = path.join(fs.realpathSync.native(dir),'a~b');
  fs.mkdirSync(path.join(root,'scripts'),{recursive:true});
  fs.mkdirSync(path.join(root,'.claude-plugin'));
  fs.writeFileSync(path.join(root,'.claude-plugin/plugin.json'),'{"version":"1","skills":"."}');
  for (const name of ['orchestrate.sh','install-deps.sh']) {
    fs.writeFileSync(path.join(root,'scripts',name),'#!/bin/sh\n',{mode:0o755});
  }
  return root;
}

test("Bash and Node can repair each other's wrappers with embedded tilde", posix, t => {
  const dir = fixture(t);
  const root = pluginFixture(dir);
  assert.match(validateRoot(root,'claude'),/are valid/);
  const stable = path.join(dir,'stable');
  const script = path.join(stable,'scripts/install-deps.sh');
  const bash = command => {
    const run = spawnSync('bash',['-c','source scripts/lib/plugin-root.sh; ' + command,'_',root,stable],
      {cwd:installedRoot,encoding:'utf8'});
    assert.equal(run.status,0,run.stderr);
  };
  bash('octo_write_stable_script_shim "$1" "$2" scripts/orchestrate.sh');
  ensureStablePluginRoot(root,stable);
  assert.match(fs.readFileSync(script,'utf8'),/a~b/);
  bash('octo_ensure_stable_plugin_root "$1" "$2"');
  fs.chmodSync(script,0o644);
  ensureStablePluginRoot(root,stable);
  fs.accessSync(script,fs.constants.X_OK);
  const content = fs.readFileSync(script,'utf8');
  fs.writeFileSync(script,content.replace('a~b','a\\~b'));
  ensureStablePluginRoot(root,stable);
  assert.equal(fs.readFileSync(script,'utf8'),content);
  fs.writeFileSync(script,content.replace('a~b','a;echo bad'));
  assert.equal(stableStatus(root,stable,'claude'),'invalid');
});

test('Node recognizes Bash 3.2 wrappers with unescaped tilde after colon or equals', posix, t => {
  const dir = fixture(t);
  const escapeBash32 = value => value.replace(/[^a-zA-Z0-9_./+=:@%#~\u0080-\uffff-]/g, ch => '\\' + ch);
  for (const name of ['a:~b','a=~b']) {
    const root = path.join(fs.realpathSync.native(dir),name);
    fs.mkdirSync(path.join(root,'scripts'),{recursive:true});
    fs.mkdirSync(path.join(root,'.claude-plugin'));
    fs.writeFileSync(path.join(root,'.claude-plugin/plugin.json'),'{"version":"1","skills":"."}');
    for (const file of ['orchestrate.sh','install-deps.sh']) {
      fs.writeFileSync(path.join(root,'scripts',file),'#!/bin/sh\n',{mode:0o755});
    }
    const stable = path.join(dir,'stable-' + name.replace(/[^a-z]/g,''));
    fs.mkdirSync(path.join(stable,'scripts'),{recursive:true});
    for (const file of ['orchestrate.sh','install-deps.sh']) {
      fs.writeFileSync(path.join(stable,'scripts',file),
        '#!/usr/bin/env bash\nexec ' + escapeBash32(path.join(root,'scripts',file)) + ' "$@"\n',{mode:0o755});
    }
    assert.equal(stableStatus(root,stable,'claude'),'shim');
    ensureStablePluginRoot(root,stable);
    assert.equal(stableStatus(root,stable,'claude'),'shim');
  }
});

test('edge cases: broken sha256sum, symlink-loop legacy/root, long lock basename, native stable link, Windows launcher collision', posix, t => {
  const dir = fs.realpathSync.native(fixture(t));
  // 1. Broken sha256sum on PATH matches Bash workflow failure.
  const binDir = path.join(dir,'broken-sha-bin');
  fs.mkdirSync(binDir);
  for (const tool of ['bash','env','node','dirname','basename','readlink','pwd','cat','git','tr','cut','awk']) {
    linkFixtureTool(binDir,tool,['bash','env','node','dirname'].includes(tool));
  }
  const marker = path.join(dir,'sha-called');
  fs.writeFileSync(path.join(binDir,'sha256sum'),'#!/bin/sh\n: > "$MARKER"\nexit 1\n',{mode:0o755});
  function hashFailure(runtime) {
    const run = spawnSync(bin,['state-path'],{
      cwd:dir,env:{HOME:dir,PATH:binDir,MARKER:marker,OCTOPUS_RUNTIME:runtime},encoding:'utf8'
    });
    assert.ok(fs.existsSync(marker),run.stderr);
    fs.unlinkSync(marker);
    assert.ok(run.status > 0);
    return [run.status,run.stdout,run.stderr];
  }
  const baseline = hashFailure('bash');
  if (!routed.skip) assert.deepEqual(hashFailure('node'),baseline);
  // 2. Symlink-loop legacy user-config.json still reads valid Claude plugin snapshot.
  const snapHome = path.join(dir,'snap-home');
  const snapDir = path.join(snapHome,'.claude-octopus');
  fs.mkdirSync(snapDir,{recursive:true});
  fs.symlinkSync(path.join(snapDir,'user-config.json'),path.join(snapDir,'user-config.json'));
  fs.writeFileSync(path.join(snapDir,'plugin-user-config.json'),'{"hook_profile":"full"}\n');
  const snapRun = spawnSync(process.execPath,[path.join(installedRoot,'runtime/cli.mjs'),'install-state','show'],
    {env:{HOME:snapHome,OCTOPUS_HOST:'claude',CLAUDECODE:'1'},encoding:'utf8'});
  assert.equal(snapRun.status,0,snapRun.stderr);
  assert.equal(JSON.parse(snapRun.stdout).expected.hook_profile,'full');
  // 3. Symlink-loop CLAUDE_PLUGIN_ROOT returns status 4 on install-state record.
  const loopRoot = path.join(dir,'loop-root');
  fs.symlinkSync(loopRoot,loopRoot);
  const loopRec = spawnSync(process.execPath,[path.join(installedRoot,'runtime/cli.mjs'),'install-state','record'],
    {env:{HOME:dir,OCTOPUS_HOST:'claude',CLAUDE_PLUGIN_ROOT:loopRoot},encoding:'utf8'});
  assert.equal(loopRec.status,4);
  // 4. Long 220-byte install-state basename commits and cleans up lock without ENAMETOOLONG.
  const longFile = path.join(dir,'s'.repeat(215) + '.json');
  updateJson(longFile,() => ({ok:true}));
  assert.equal(readJson(longFile).ok,true);
  assert.equal(fs.existsSync(longFile + '.lock'),false);
  // 5. Native resolution in version() and ensureStablePluginRoot() with symlink + '..'.
  fs.mkdirSync(path.join(dir,'rootA'));
  fs.mkdirSync(path.join(dir,'rootB'));
  const rootA = pluginFixture(path.join(dir,'rootA'));
  const rootB = pluginFixture(path.join(dir,'rootB'));
  fs.writeFileSync(path.join(rootA,'.claude-plugin/plugin.json'),'{"version":"1.0.0","skills":"."}');
  fs.writeFileSync(path.join(rootB,'.claude-plugin/plugin.json'),'{"version":"2.0.0","skills":"."}');
  const aliasBase = path.join(dir,'native-alias');
  const otherChild = path.join(aliasBase,'other/child');
  fs.mkdirSync(otherChild,{recursive:true});
  fs.symlinkSync(otherChild,path.join(aliasBase,'alias'));
  fs.symlinkSync(rootB,path.join(aliasBase,'other/plugin'));
  fs.symlinkSync(rootA,path.join(aliasBase,'plugin'));
  assert.equal(version(aliasBase + '/alias/../plugin'),'2.0.0');
  const linkPath = path.join(aliasBase,'stable-link');
  fs.symlinkSync(aliasBase + '/alias/../plugin',linkPath);
  ensureStablePluginRoot(rootA,linkPath);
  assert.equal(fs.realpathSync.native(linkPath),rootA);
  // 6. Windows stable path colliding with octopus.cmd is rejected before junction publish.
  const winDir = path.join(dir,'win-collide');
  fs.mkdirSync(winDir);
  assert.throws(() => ensureStablePluginRoot(installedRoot,path.join(winDir,'OCTOPUS.CMD'),'win32'),/collides/);
  assert.equal(fs.existsSync(path.join(winDir,'OCTOPUS.CMD')),false);
  assert.equal(fs.existsSync(path.join(winDir,'octopus.cmd')),false);
});

test('stable paths follow parent symlinks before dot-dot for links and shims', posix, t => {
  const dir = fixture(t);
  const root = pluginFixture(dir);
  const child = path.join(dir,'other/child');
  fs.mkdirSync(child,{recursive:true});
  fs.symlinkSync(child,path.join(dir,'alias'));
  const stable = dir + '/alias/../plugin';
  const actual = path.join(dir,'other/plugin');
  ensureStablePluginRoot(root,stable);
  assert.equal(fs.realpathSync.native(actual),root);
  assert.equal(stableStatus(root,stable,'claude'),'ok');
  fs.unlinkSync(actual);
  fs.mkdirSync(path.join(actual,'scripts'),{recursive:true});
  fs.writeFileSync(path.join(actual,'scripts/orchestrate.sh'),'#!/usr/bin/env bash\nexec /old/scripts/orchestrate.sh "$@"\n',{mode:0o755});
  ensureStablePluginRoot(root,stable);
  assert.equal(stableStatus(root,stable,'claude'),'shim');
  assert.equal(fs.existsSync(path.join(dir,'plugin')),false);
});

test('cache validation checks the checkout reached by a symlink before dot-dot', routed, t => {
  const dir = fixture(t);
  const nested = path.join(dir, 'actual', 'child');
  fs.mkdirSync(nested, {recursive: true});
  fs.symlinkSync(nested, path.join(dir, 'alias'));
  const decoy = pluginFixture(dir);
  const actual = pluginFixture(path.dirname(nested));
  const candidate = dir + '/alias/../' + path.basename(decoy);
  fs.writeFileSync(path.join(actual, '.claude-plugin/plugin.json'), '{"version":"1","skills":"./missing"}');

  assert.equal(fs.realpathSync.native(candidate), actual);
  assert.match(validateRoot(decoy, 'claude'), /are valid/);
  const run = spawnSync(bin, ['cache-check', '--json'], {
    encoding: 'utf8',
    env: {HOME: dir, PATH: process.env.PATH, OCTOPUS_HOST: 'claude', CLAUDE_PLUGIN_ROOT: candidate,
      OCTOPUS_RUNTIME: 'node'},
  });
  assert.equal(run.status, 1, run.stdout);
  const loaded = JSON.parse(run.stdout).checks.find(check => check.role === 'loaded');
  assert.equal(loaded.root, actual);
  assert.equal(loaded.status, 'fail');

  fs.unlinkSync(path.join(actual, 'scripts/orchestrate.sh'));
  assert.equal(resolvePluginRoot(installedRoot, {OCTOPUS_PLUGIN_ROOT: candidate}), installedRoot);
});

test('manifest reference symlinks resolve physically and stay within the plugin root', posix, t => {
  const dir = fixture(t);
  const root = pluginFixture(dir);
  const outside = path.join(dir, 'outside');
  const inside = path.join(root, 'inside');
  const bridge = path.join(root, 'bridge');
  fs.mkdirSync(path.join(outside, 'child'), {recursive: true});
  fs.mkdirSync(path.join(inside, 'child'), {recursive: true});
  fs.mkdirSync(path.join(root, 'real-skills'));
  fs.symlinkSync('bridge/../real-skills', path.join(root, 'skills'));
  fs.writeFileSync(path.join(root, '.claude-plugin/plugin.json'), '{"version":"1","skills":"./skills"}');

  fs.symlinkSync(path.join(outside, 'child'), bridge);
  assert.match(validateRoot(root, 'claude'), /must be a contained directory/);
  fs.mkdirSync(path.join(outside, 'real-skills'));
  assert.match(validateRoot(root, 'claude'), /must be a contained directory/);

  fs.unlinkSync(bridge);
  fs.symlinkSync(path.join(inside, 'child'), bridge);
  fs.mkdirSync(path.join(inside, 'real-skills'));
  fs.rmdirSync(path.join(root, 'real-skills'));
  assert.match(validateRoot(root, 'claude'), /are valid/);
});

test('non-directory stable parent still produces repair and cache JSON', t => {
  const dir = fixture(t);
  fs.writeFileSync(path.join(dir,'file'),'');
  const env = {HOME:dir,OCTOPUS_HOST:'claude',OCTOPUS_STABLE_PLUGIN_ROOT:path.join(dir,'file/plugin')};
  for (const command of ['repair','cache-check']) {
    const run = spawnSync(process.execPath,[path.join(installedRoot,'runtime/cli.mjs'),command,'--json'],{env,encoding:'utf8'});
    assert.equal(run.status,0,run.stderr);
    const report = JSON.parse(run.stdout);
    if (command === 'repair') assert.equal(report.status,'missing');
    else assert.equal(report.checks.find(c => c.role === 'stable').status,'info');
  }
});

for (const side of ['source', 'destination']) {
  test(`broken optional shim ${side} remains visible in repair and cache JSON`, {skip: process.platform === 'win32'}, t => {
    const dir = fs.realpathSync.native(fixture(t));
    const root = pluginFixture(dir);
    const stable = path.join(dir, 'stable');
    const stableScripts = path.join(stable, 'scripts');
    fs.mkdirSync(stableScripts, {recursive: true});
    for (const name of ['orchestrate.sh', 'install-deps.sh']) {
      fs.symlinkSync(path.join(root, 'scripts', name), path.join(stableScripts, name));
    }
    assert.equal(stableStatus(root, stable, 'claude'), 'ok');
    const optionalShim = path.join(side === 'source' ? path.join(root, 'scripts') : stableScripts, 'install-deps.sh');
    fs.unlinkSync(optionalShim);
    fs.symlinkSync('install-deps.sh', optionalShim);

    const env = {
      HOME: dir, OCTOPUS_HOST: 'claude', CLAUDE_PLUGIN_ROOT: root, OCTOPUS_STABLE_PLUGIN_ROOT: stable
    };
    const cli = path.join(installedRoot, 'runtime/cli.mjs');
    const repaired = spawnSync(process.execPath, [cli, 'repair', '--apply', '--json'], {env, encoding: 'utf8'});
    assert.equal(repaired.status, 1, repaired.stderr);
    const repairReport = JSON.parse(repaired.stdout);
    assert.equal(repairReport.status, 'invalid');
    assert.equal(repairReport.result, 'blocked');

    const checked = spawnSync(process.execPath, [cli, 'cache-check', '--json'], {env, encoding: 'utf8'});
    assert.equal(checked.status, 1, checked.stderr);
    const stableCheck = JSON.parse(checked.stdout).checks.find(check => check.role === 'stable');
    assert.equal(stableCheck.status, 'fail');
    assert.equal(stableCheck.detail, 'stable root is invalid');
    assert.equal(fs.readlinkSync(optionalShim), 'install-deps.sh');
    assert.equal(fs.existsSync(path.join(dir, '.claude-octopus/install-state.json')), false);
  });
}

const cli = path.join(installedRoot,'runtime/cli.mjs');
function runCli(env,...args) {
  return spawnSync(process.execPath,[cli,...args],{encoding:'utf8',env:{PATH:process.env.PATH,USERPROFILE:env.HOME,...env}});
}

test('receipt, profile, snapshot and both cache overrides follow symlinks before ..', posix, t => {
  const dir = fs.realpathSync.native(fixture(t));
  const physical = path.join(dir,'other');
  fs.mkdirSync(path.join(physical,'child'),{recursive:true});
  fs.symlinkSync(path.join(physical,'child'),path.join(dir,'alias'));
  const base = dir + '/alias/..';
  const env = {HOME:base,OCTOPUS_HOST:'claude',CLAUDE_PLUGIN_DATA:base + '/data',
    OCTOPUS_INSTALL_STATE_FILE:base + '/new/receipt.json',
    OCTOPUS_CLAUDE_CACHE_DIR:base + '/claude',OCTOPUS_CODEX_CACHE_DIR:base + '/codex'};
  for (const folder of [dir,physical]) {
    fs.mkdirSync(path.join(folder,'.claude-octopus'));
    fs.writeFileSync(path.join(folder,'.claude-octopus/user-config.json'),'{"context_profile":"core"}');
    fs.mkdirSync(path.join(folder,'data'));
    fs.writeFileSync(path.join(folder,'data/user-config.json'),JSON.stringify({hook_profile:folder === dir ? 'core' : 'full'}));
    for (const host of ['claude','codex']) {
      const cache = path.join(folder,host);
      fs.mkdirSync(cache);
      const root = pluginFixture(cache);
      if (host === 'codex') fs.renameSync(path.join(root,'.claude-plugin'),path.join(root,'.codex-plugin'));
      if (folder === physical) fs.unlinkSync(path.join(root,'scripts/orchestrate.sh'));
      fs.renameSync(root,path.join(cache,'1.2.3'));
    }
  }
  const profile = runCli(env,'profile','full');
  assert.equal(profile.status,0,profile.stderr);
  assert.equal(runCli(env,'profile','show').stdout,'full\n');
  assert.equal(readJson(path.join(dir,'.claude-octopus/user-config.json')).context_profile,'core');
  assert.equal(runCli(env,'install-state','record').status,0);
  assert.equal(fs.existsSync(path.join(dir,'new')),false);
  const receipt = readJson(path.join(physical,'new/receipt.json'));
  assert.equal(receipt.hosts.claude.hook_profile,'full');
  assert.equal(JSON.parse(runCli(env,'install-state','show').stdout).current,true);
  const report = JSON.parse(runCli(env,'cache-check','--json').stdout);
  const newest = report.checks.filter(c => c.role === 'newest');
  assert.deepEqual(newest.map(c => c.status),['fail','fail']);
  assert.deepEqual(newest.map(c => c.root),[env.OCTOPUS_CLAUDE_CACHE_DIR,env.OCTOPUS_CODEX_CACHE_DIR].map(cache => cache + '/1.2.3'));
  delete env.OCTOPUS_INSTALL_STATE_FILE;
  assert.equal(runCli(env,'install-state','record').status,0);
  assert.ok(fs.existsSync(path.join(physical,'.claude-octopus/install-state.json')));
});

test('a retargeted state parent aborts the commit and cleans the original lock', posix, t => {
  const dir = fixture(t);
  const alias = path.join(dir,'alias');
  for (const name of ['a','b']) fs.mkdirSync(path.join(dir,name));
  fs.symlinkSync('a',alias);
  assert.throws(() => updateJson(path.join(alias,'state'),() => {
    fs.unlinkSync(alias);
    fs.symlinkSync('b',alias);
    return 1;
  }),/changed/);
  for (const name of ['a','b']) assert.deepEqual(fs.readdirSync(path.join(dir,name)),[]);
});

test('contention on a long receipt name waits for the existing writer', {skip: !test.mock?.method}, t => {
  const dir = fixture(t);
  const file = path.join(dir,'x'.repeat(244));
  fs.mkdirSync(file + '.lock');
  t.mock.method(Atomics,'wait',() => fs.rmdirSync(file + '.lock'));
  updateJson(file,() => 1);
  assert.equal(readJson(file),1);
});

test('lock publication keeps an unfinished claim private and preserves a competing Bash lock', {skip: nativeWindows || !test.mock?.method}, t => {
  const dir = fixture(t);
  const file = path.join(dir,'receipt.json');
  const lock = file + '.lock';
  const mkdir = fs.mkdirSync;
  let contention = false;
  t.mock.method(fs,'mkdirSync',(target,options) => {
    if (!contention && path.basename(path.dirname(target)).startsWith('.octo-claim-')) {
      assert.equal(fs.existsSync(lock),false);
      // The old Bash writer publishes an empty directory before its marker.
      mkdir(lock);
      contention = true;
    }
    return mkdir(target,options);
  });
  const waits = t.mock.method(Atomics,'wait',() => {
    assert.deepEqual(fs.readdirSync(lock),[]);
    fs.rmdirSync(lock);
  });
  updateJson(file,() => {
    assert.deepEqual(fs.readdirSync(lock),['owner-' + os.hostname().replace(/[^A-Za-z0-9._-]/g,'_') + '-' + process.pid]);
    return 1;
  });
  assert.equal(waits.mock.callCount(),1);
  assert.deepEqual(fs.readdirSync(dir),['receipt.json']);
});

test('Linux receipt helper can publish without the libc renameat2 wrapper', {skip: process.platform !== 'linux'}, t => {
  const dir = fixture(t);
  const helper = path.join(installedRoot,'scripts/helpers/publish-receipt-lock.py');
  const probe = `
import ctypes
import errno
import os
import runpy
import sys

helper, directory = sys.argv[1:]
libc = ctypes.CDLL(None, use_errno=True)
class WithoutRenameWrapper:
    syscall = libc.syscall

ctypes.CDLL = lambda *args, **kwargs: WithoutRenameWrapper()
publish = runpy.run_path(helper)["publish"]
stage = os.path.join(directory, "stage")
claim = os.path.join(directory, "receipt.lock")
os.mkdir(stage)
os.mkdir(os.path.join(stage, "owner"))
os.mkdir(claim)
try:
    publish(stage, claim)
except OSError as exc:
    assert exc.errno == errno.EEXIST, exc
else:
    raise AssertionError("Existing lock was replaced")
assert not os.listdir(claim)
os.rmdir(claim)
publish(stage, claim)
assert os.listdir(claim) == ["owner"]
assert not os.path.exists(stage)
`;
  const res = spawnSync('python3',['-c',probe,helper,dir],{encoding:'utf8'});
  assert.equal(res.status,0,res.stderr);
});

test('receipt fails with unsupported-locking error without creating lock when exclusive rename is unsupported', posix, t => {
  const dir = fixture(t);
  const file = path.join(dir,'receipt.json');
  fs.writeFileSync(path.join(dir,'python3'),'#!/bin/sh\nexit 76\n',{mode:0o755});
  const env = {HOME:dir,PATH:dir,OCTOPUS_HOST:'claude',OCTOPUS_INSTALL_STATE_FILE:file};
  const command = () => spawnSync(process.execPath,[cli,'install-state','record'],{encoding:'utf8',env});
  const result = command();
  assert.equal(result.status,6,result.stderr);
  assert.match(result.stderr,/does not support atomic exclusive receipt locking/);
  assert.deepEqual(fs.readdirSync(dir).sort(),['python3']);
});

test('POSIX backslashes are literal and lifecycle version fields are strings', posix, t => {
  const dir = fixture(t);
  assert.equal(detectHostRuntime('/project\\.claude\\sub',{}),'standalone');
  assert.equal(detectHostRuntime('',{CLAUDE_PLUGIN_ROOT:'/x\\.codex\\plugins\\cache\\p'}),'claude');
  const root = pluginFixture(dir);
  const env = {HOME:dir,CLAUDE_PLUGIN_ROOT:root,OCTOPUS_HOST:'claude'};
  for (const [manifest,expected] of [
    ['{"version":9007199254740993}','9007199254740993'],
    ['{"version":1.20e+03}','1.20E+3'],
    ['{"version":0.000000100}','1.00E-7'],
    ['{"version":1e9999999999}','1.7976931348623157e+308'],
    ['{"version":-1e9999999999}','-1.7976931348623157e+308'],
    ['{"version":0e3}','0E+3'],
    ['{"version":{"n":[9007199254740993,1.20e3]}}','{\n  "n": [\n    9007199254740993,\n    1.20E+3\n  ]\n}'],
    ['{"version":"123"}','123'],
    ['{}','unknown'],
  ]) {
    fs.writeFileSync(path.join(root,'.claude-plugin/plugin.json'),manifest);
    assert.equal(runCli(env,'install-state','record').status,0);
    assert.equal(JSON.parse(runCli(env,'install-state','show').stdout).recorded.plugin_version,expected);
  }
});

test('strict version reports null for missing values and rejects an unreadable manifest', t => {
  const dir = fixture(t);
  const root = pluginFixture(dir);
  fs.cpSync(path.join(installedRoot,'runtime'),path.join(root,'runtime'),{recursive:true});
  const manifest = path.join(root,'.claude-plugin/plugin.json');
  const cli = path.join(root,'runtime/cli.mjs');
  for (const raw of ['{}','{"version":null}']) {
    fs.writeFileSync(manifest,raw);
    const result = spawnSync(process.execPath,[cli,'version'],{encoding:'utf8'});
    assert.equal(result.status,0,result.stderr);
    assert.equal(result.stdout,'null\n');
  }
  fs.writeFileSync(manifest,'{');
  assert.equal(spawnSync(process.execPath,[cli,'version'],{encoding:'utf8'}).status,1);
});

test('receipt paths with a trailing separator cannot create or read a regular file', t => {
  const file = path.join(fixture(t),'receipt.json');
  const env = {OCTOPUS_INSTALL_STATE_FILE:file + '/'};
  assert.equal(runCli(env,'install-state','record').status,5);
  assert.equal(fs.existsSync(file),false);
  fs.writeFileSync(file,'{}');
  assert.throws(() => readJson(file + '/'),/must name a file/);
  assert.equal(fs.readFileSync(file,'utf8'),'{}');
});

test('root reports a partial install without a usable entrypoint', t => {
  const dir = fixture(t);
  fs.cpSync(path.join(installedRoot,'runtime'),path.join(dir,'runtime'),{recursive:true});
  const incomplete = path.join(dir,'incomplete');
  fs.mkdirSync(path.join(incomplete,'runtime'),{recursive:true});
  fs.copyFileSync(cli,path.join(incomplete,'runtime/cli.mjs'));
  assert.equal(isValidPluginRoot(incomplete,'win32'),false);
  if (nativeWindows) {
    const fallback = runCli({HOME:dir,OCTOPUS_PLUGIN_ROOT:incomplete},'root');
    assert.equal(fallback.status,0,fallback.stderr);
    assert.equal(path.normalize(fallback.stdout.trim()),path.normalize(fs.realpathSync.native(installedRoot)));
    return;
  }
  const run = spawnSync(process.execPath,[path.join(dir,'runtime/cli.mjs'),'root'],{encoding:'utf8',env:{HOME:dir,USERPROFILE:dir}});
  assert.equal(run.status,1);
  assert.match(run.stderr,/plugin root/i);
  assert.equal(run.stdout,'');
});

test('an invalid tab in a wrapper yields complete repair and cache diagnostics', posix, t => {
  const dir = fixture(t);
  const stable = path.join(dir,'stable');
  fs.mkdirSync(path.join(stable,'scripts'),{recursive:true});
  fs.writeFileSync(path.join(stable,'scripts/orchestrate.sh'),'#!/usr/bin/env bash\nexec /a\tb/scripts/orchestrate.sh "$@"\n',{mode:0o755});
  const env = {HOME:dir,OCTOPUS_STABLE_PLUGIN_ROOT:stable};
  assert.equal(JSON.parse(runCli(env,'repair','--json').stdout).result,'blocked');
  assert.equal(JSON.parse(runCli(env,'cache-check','--json').stdout).checks.at(-1).status,'fail');
});

test('POSIX repair preserves a file created at a missing stable path', {skip: process.platform === 'win32' || !test.mock?.method}, t => {
  const dir = fs.realpathSync.native(fixture(t));
  const stable = path.join(dir,'plugin');
  const env = {HOME:dir,OCTOPUS_HOST:'claude',OCTOPUS_STABLE_PLUGIN_ROOT:stable};
  const lstat = fs.lstatSync;
  let fileCreated = false;
  t.mock.method(fs,'lstatSync',(file,options) => {
    const stat = lstat(file,options);
    if (file === stable && options?.bigint && !stat) {
      fs.writeFileSync(stable,'preserve this file',{flag:'wx'});
      fileCreated = true;
    }
    return stat;
  });
  t.mock.method(console,'log',() => {});
  const status = repair(['--apply','--json'],env);
  assert.ok(fileCreated);
  assert.equal(fs.readFileSync(stable,'utf8'),'preserve this file');
  assert.equal(status,1);
  assert.equal(fs.existsSync(path.join(dir,'.claude-octopus/install-state.json')),false);
});

test('a POSIX writer never replaces the persistent flock or trusts a profile override', {skip: process.platform === 'win32'}, t => {
  const dir = fixture(t);
  const env = {HOME:dir};
  const file = path.join(dir,'.claude-octopus/user-config.json');
  assert.equal(runCli(env,'profile','full').status,0);
  const original = fs.statSync(file + '.lock');
  assert.ok(original.isFile());
  const noPython = {...env,PATH:dir,OCTOPUS_CONTEXT_PROFILE:'core'};
  assert.equal(runCli(noPython,'profile','full').status,0);
  const rejected = runCli(noPython,'profile','core');
  assert.equal(rejected.status,1);
  assert.match(rejected.stderr,/python3/);
  assert.equal(fs.statSync(file + '.lock').ino,original.ino);
  assert.equal(readJson(file).context_profile,'full');

  fs.renameSync(path.dirname(file),path.join(dir,'dotfiles'));
  fs.symlinkSync('dotfiles',path.dirname(file));
  fs.writeFileSync(file,'{"context_profile":"full\\n","hook_profile":"\\n"}');
  const expected = JSON.parse(runCli({...env,OCTOPUS_HOST:'standalone'},'install-state','show').stdout).expected;
  assert.equal(expected.hook_profile,'core');
  const alreadySet = runCli(env,'profile','full');
  assert.equal(alreadySet.status,0);
  const rejectedLink = runCli({...env,OCTOPUS_CONTEXT_PROFILE:'core'},'profile','core');
  assert.equal(rejectedLink.status,1);
  assert.match(rejectedLink.stderr,/state directory is inaccessible/);
  assert.equal(readJson(file).context_profile,'full\n');
});

test('native Windows settings preserve a migrated flock and unrelated JSON literals', t => {
  const dir = fixture(t);
  const file = path.join(dir,'user-config.json');
  const lock = file + '.lock';
  fs.writeFileSync(lock,'legacy');
  const other = '"big":9007199254740993,"nested":{"context_profile":"core","message":"},\\""},"n":1e1000';
  for (const previous of ['',' ,"context_profile":"core"',' ,"context\\u005fprofile":[{},[1,2]]']) {
    fs.writeFileSync(file,'{' + other + previous + '}\n');
    updateWindowsSetting(file,'context_profile','full');
    assert.ok(fs.readFileSync(file,'utf8').includes(other));
    assert.equal(readJson(file).context_profile,'full');
    assert.equal(fs.readFileSync(lock,'utf8'),'legacy');
    assert.equal(fs.existsSync(file + '.node-lock'),false);
  }
  for (const bad of ['[]','{','{"context_profile":0,"context_profile":1}']) {
    fs.writeFileSync(file,bad);
    assert.throws(() => updateWindowsSetting(file,'context_profile','full'));
    assert.equal(fs.readFileSync(file,'utf8'),bad);
  }
});

test('Linux profile mirror uses the original CLAUDE_CONFIG_DIR bytes', {skip:process.platform !== 'linux'}, t => {
  const dir = fixture(t);
  const digest = createHash('sha256').update(Buffer.from([47,120,255])).digest('hex');
  fs.mkdirSync(path.join(dir,'.claude-octopus'));
  fs.writeFileSync(path.join(dir,'.claude-octopus','plugin-user-config-' + digest + '.json'),'{"hook_profile":"full"}');
  const run = spawnSync('bash',['-c',"export CLAUDE_CONFIG_DIR=$'/x\\xff///'; exec \"$1\" \"$2\" install-state show",
    '_',process.execPath,cli],{env:{HOME:dir,PATH:process.env.PATH,OCTOPUS_HOST:'claude'},encoding:'utf8'});
  assert.equal(run.status,0,run.stderr);
  assert.equal(JSON.parse(run.stdout).expected.hook_profile,'full');
});

function repairFixture(t) {
  const dir = fs.realpathSync.native(fixture(t));
  const root = pluginFixture(dir);
  fs.cpSync(path.join(installedRoot,'runtime'),path.join(root,'runtime'),{recursive:true});
  copyWindowsCommandFiles(root);
  const stable = path.join(dir,'plugin');
  const launcher = path.join(dir,'octopus.cmd');
  const env = {HOME:dir,USERPROFILE:dir,OCTOPUS_HOST:'claude',CLAUDE_PLUGIN_ROOT:root,OCTOPUS_STABLE_PLUGIN_ROOT:stable};
  return {dir,root,stable,launcher,env};
}

function legacyWindowsShim(name) {
  return windowsShim(name).replace('set "ERRORLEVEL="\r\n','');
}

function afterStableRootPublication(t, stable, platform, callback) {
  if (platform === 'win32') {
    const rename = fs.renameSync;
    t.mock.method(fs,'renameSync',(src,dst) => {
      rename(src,dst);
      if (dst === stable) callback();
    });
  } else {
    const symlink = fs.symlinkSync;
    t.mock.method(fs,'symlinkSync',(src,dst,type) => {
      symlink(src,dst,type);
      if (dst === stable) callback();
    });
  }
}

for (const platform of new Set([process.platform,'win32'])) {
  test(`${platform}: failed post-repair verification leaves no install receipt`, {skip: !test.mock?.method}, t => {
    const {dir,stable,env} = repairFixture(t);
    afterStableRootPublication(t, stable, platform, () => fs.unlinkSync(stable));
    const log = t.mock.method(console,'log',() => {});
    assert.equal(repair(['--apply','--json'],env,platform),1);
    const report = JSON.parse(log.mock.calls[0].arguments[0]);
    assert.equal(report.result,'failed');
    assert.equal(report.status,'missing');
    assert.equal(fs.existsSync(path.join(dir,'.claude-octopus/install-state.json')),false);
  });

  test(`${platform}: repair refreshes profile fields after stable root publication`, {skip: !test.mock?.method}, t => {
    const {dir,stable,env} = repairFixture(t);
    fs.mkdirSync(path.join(dir,'.claude-octopus'));
    afterStableRootPublication(t, stable, platform, () => {
      fs.writeFileSync(path.join(dir,'.claude-octopus/user-config.json'),'{"context_profile":"full"}');
    });
    t.mock.method(console,'log',() => {});
    assert.equal(repair(['--apply','--json'],env,platform),0);
    const reported = JSON.parse(runCli(env,'install-state','show').stdout);
    assert.equal(reported.recorded.context_profile,'full');
    assert.equal(reported.current,true);
  });
}

test('Windows repair preserves a real directory moved in place of the previous junction', {skip: !test.mock?.method}, t => {
  const {dir,stable,launcher,env} = repairFixture(t);
  const old = path.join(dir,'old');
  fs.mkdirSync(old);
  fs.symlinkSync(old,stable,'junction');
  fs.writeFileSync(launcher,legacyWindowsShim('plugin'));
  const rename = fs.renameSync;
  t.mock.method(fs,'renameSync',(src,dst) => {
    if (src === stable && path.basename(dst) === 'previous') {
      fs.unlinkSync(stable);
      fs.mkdirSync(stable);
      fs.writeFileSync(path.join(stable,'data'),'preserve me');
    }
    return rename(src,dst);
  });
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],env,'win32'),1);
  assert.equal(JSON.parse(log.mock.calls.at(-1).arguments[0]).result,'failed');
  assert.equal(fs.readFileSync(path.join(stable,'data'),'utf8'),'preserve me');
  assert.equal(fs.readFileSync(launcher,'utf8'),legacyWindowsShim('plugin'));
  assert.equal(fs.existsSync(path.join(dir,'.claude-octopus/install-state.json')),false);
});

test('Windows staging cleanup errors retain the working launcher and junction', {skip: !test.mock?.method}, t => {
  const {dir,root,stable,launcher,env} = repairFixture(t);
  const rmdir = fs.rmdirSync;
  let denied = false;
  t.mock.method(fs,'rmdirSync',(target,options) => {
    if (!denied && typeof target === 'string' && path.basename(target).startsWith('.octo-cmd.')) {
      denied = true;
      throw Object.assign(Error('staging directory busy'),{code:'EPERM'});
    }
    return rmdir(target,options);
  });
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],env,'win32'),0);
  const report = JSON.parse(log.mock.calls.at(-1).arguments[0]);
  assert.equal(report.status,'ok');
  assert.equal(report.cleanup_paths.length,1);
  assert.match(path.basename(report.cleanup_paths[0]),/^\.octo-cmd\./);
  assert.equal(fs.realpathSync.native(stable),root);
  assert.equal(fs.readFileSync(launcher,'utf8'),windowsShim('plugin'));
  assert.ok(fs.existsSync(path.join(dir,'.claude-octopus/install-state.json')));
});

test('Windows repair reports staging cleanup errors after rolling back a failed launcher publish', {skip: !test.mock?.method}, t => {
  const {dir,stable,launcher,env} = repairFixture(t);
  const old = path.join(dir,'old');
  fs.mkdirSync(old);
  fs.symlinkSync(old,stable,'junction');
  fs.writeFileSync(launcher,legacyWindowsShim('plugin'));
  const rename = fs.renameSync;
  t.mock.method(fs,'renameSync',(src,dst) => {
    if (dst === launcher) throw Object.assign(Error('launcher busy'),{code:'EPERM'});
    return rename(src,dst);
  });
  const rmdir = fs.rmdirSync;
  let denied = false;
  t.mock.method(fs,'rmdirSync',(target,options) => {
    if (!denied && typeof target === 'string' && path.basename(target).startsWith('.octo-cmd.')) {
      denied = true;
      throw Object.assign(Error('staging directory busy'),{code:'EPERM'});
    }
    return rmdir(target,options);
  });
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],env,'win32'),1);
  const report = JSON.parse(log.mock.calls.at(-1).arguments[0]);
  assert.equal(report.result,'failed');
  assert.equal(report.cleanup_paths.length,1);
  assert.match(path.basename(report.cleanup_paths[0]),/^\.octo-cmd\./);
  assert.ok(fs.existsSync(report.cleanup_paths[0]));
  assert.equal(fs.realpathSync.native(stable),old);
  assert.equal(fs.readFileSync(launcher,'utf8'),legacyWindowsShim('plugin'));
  assert.equal(fs.existsSync(path.join(dir,'.claude-octopus/install-state.json')),false);
});

test('Windows repair preserves an edit made to the launcher during junction publication', {skip: !test.mock?.method}, t => {
  const {dir,stable,launcher,env} = repairFixture(t);
  const old = path.join(dir,'old');
  fs.mkdirSync(old);
  fs.symlinkSync(old,stable,'junction');
  fs.writeFileSync(launcher,legacyWindowsShim('plugin'));
  const rename = fs.renameSync;
  const edit = '@echo user edited\r\n';
  t.mock.method(fs,'renameSync',(src,dst) => {
    rename(src,dst);
    if (dst === stable && path.basename(src) === 'link') fs.writeFileSync(launcher,edit);
  });
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],env,'win32'),1);
  assert.equal(JSON.parse(log.mock.calls.at(-1).arguments[0]).result,'failed');
  assert.equal(fs.realpathSync.native(stable),old);
  assert.equal(fs.readFileSync(launcher,'utf8'),edit);
  assert.equal(fs.existsSync(path.join(dir,'.claude-octopus/install-state.json')),false);
});

test('Windows repair blocks a checkout missing a required CLI import', {skip: !test.mock?.method}, t => {
  const {dir,root,stable,launcher,env} = repairFixture(t);
  fs.unlinkSync(path.join(root,'runtime/config.mjs'));
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],env,'win32'),1);
  assert.equal(JSON.parse(log.mock.calls.at(-1).arguments[0]).status,'invalid-target');
  for (const file of [stable,launcher,path.join(dir,'.claude-octopus/install-state.json')]) assert.equal(fs.existsSync(file),false);
  fs.copyFileSync(path.join(installedRoot,'runtime/config.mjs'),path.join(root,'runtime/config.mjs'));
  assert.equal(repair(['--apply','--json'],env,'win32'),0);
});

test('Windows repair rejects a runtime entrypoint whose real directory lacks its imports', posix, t => {
  const {root,stable,launcher} = repairFixture(t);
  const reloc = path.join(root,'relocated');
  const cli = path.join(root,'runtime/cli.mjs');
  fs.mkdirSync(reloc);
  fs.renameSync(cli,path.join(reloc,'cli.mjs'));
  fs.symlinkSync('../relocated/cli.mjs',cli);
  assert.equal(isValidPluginRoot(root,'win32'),false);
  assert.throws(() => ensureStablePluginRoot(root,stable,'win32'),/runtime\/cli\.mjs/);
  for (const entry of [stable,launcher]) assert.equal(fs.existsSync(entry),false);
});

test('Windows repair rejects an optional band module path that is a directory', {skip: !test.mock?.method}, t => {
  const {dir,root,stable,launcher,env} = repairFixture(t);
  const bandModule = path.join(root,'scripts/band-state.mjs');
  fs.unlinkSync(bandModule);
  fs.mkdirSync(bandModule);
  const direct = spawnSync(process.execPath,[path.join(root,'runtime/cli.mjs'),'repair','--json'],{encoding:'utf8',env});
  assert.doesNotThrow(() => JSON.parse(direct.stdout),direct.stderr);
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],env,'win32'),1);
  assert.equal(JSON.parse(log.mock.calls.at(-1).arguments[0]).status,'invalid-target');
  assert.throws(() => ensureStablePluginRoot(root,stable,'win32'),/scripts\/band-state\.mjs/);
  for (const file of [stable,launcher,path.join(dir,'.claude-octopus/install-state.json')]) {
    assert.equal(fs.existsSync(file),false);
  }

  fs.rmdirSync(bandModule);
  fs.copyFileSync(path.join(installedRoot,'scripts/band-state.mjs'),bandModule);
  assert.equal(repair(['--apply','--json'],env,'win32'),0);
  const run = spawnSync(process.execPath,[path.join(stable,'runtime/cli.mjs'),'version'],{encoding:'utf8'});
  assert.equal(run.status,0,run.stderr);
  assert.equal(run.stdout,'1\n');
});

test('Windows repair restores the previous junction if launcher publication fails', {skip: !test.mock?.method}, t => {
  const {dir,stable,launcher,env} = repairFixture(t);
  const old = path.join(dir,'old');
  fs.mkdirSync(old);
  fs.symlinkSync(old,stable,'junction');
  fs.writeFileSync(launcher,legacyWindowsShim('plugin'));
  const rename = fs.renameSync;
  let denyRollback = false;
  t.mock.method(fs,'renameSync',(src,dst) => {
    if (dst === launcher) throw Object.assign(Error('launcher busy'),{code:'EPERM'});
    if (denyRollback && src === stable && path.basename(dst) === 'link') throw Object.assign(Error('junction busy'),{code:'EPERM'});
    return rename(src,dst);
  });
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],env,'win32'),1);
  const report = JSON.parse(log.mock.calls.at(-1).arguments[0]);
  assert.equal(report.result,'failed');
  assert.equal(report.recovery_path,undefined);
  assert.equal(fs.realpathSync.native(stable),old);
  assert.equal(fs.readFileSync(launcher,'utf8'),legacyWindowsShim('plugin'));
  assert.equal(fs.existsSync(path.join(dir,'.claude-octopus/install-state.json')),false);

  denyRollback = true;
  assert.equal(repair(['--apply','--json'],env,'win32'),1);
  const failedRollback = JSON.parse(log.mock.calls.at(-1).arguments[0]);
  assert.equal(failedRollback.result,'failed');
  assert.equal(fs.realpathSync.native(failedRollback.recovery_path),old);
  assert.equal(fs.existsSync(path.join(dir,'.claude-octopus/install-state.json')),false);
});

test('Windows rollback preserves a successor junction captured during the rollback move', {skip: !test.mock?.method}, t => {
  const {dir,stable,launcher,env} = repairFixture(t);
  const old = path.join(dir,'old');
  const successor = path.join(dir,'successor');
  fs.mkdirSync(old);
  fs.mkdirSync(successor);
  fs.symlinkSync(old,stable,'junction');
  fs.writeFileSync(launcher,legacyWindowsShim('plugin'));
  const rename = fs.renameSync;
  t.mock.method(fs,'renameSync',(src,dst) => {
    if (dst === launcher) throw Object.assign(Error('launcher busy'),{code:'EPERM'});
    if (src === stable && path.basename(dst) === 'link') {
      rename(stable,path.join(dir,'displaced'));
      fs.symlinkSync(successor,stable,'junction');
    }
    return rename(src,dst);
  });
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],env,'win32'),1);
  const report = JSON.parse(log.mock.calls.at(-1).arguments[0]);
  assert.equal(report.result,'failed');
  assert.equal(fs.realpathSync.native(report.recovery_path),old);
  assert.equal(fs.realpathSync.native(stable),successor);
  assert.equal(fs.existsSync(path.join(dir,'.claude-octopus/install-state.json')),false);
});

test('Windows diagnostics check the launcher independently of the junction', {skip: !test.mock?.method}, t => {
  const {dir,root,stable,launcher,env} = repairFixture(t);
  const log = t.mock.method(console,'log',() => {});
  function report(mode, expected) {
    assert.equal(repair([mode,'--json'],env,'win32'),expected);
    return JSON.parse(log.mock.calls.at(-1).arguments[0]);
  }
  ensureStablePluginRoot(root,stable,'win32');
  fs.unlinkSync(launcher);
  assert.equal(report('--dry-run',0).status,'launcher-missing');
  assert.equal(fs.existsSync(launcher),false);
  assert.equal(report('--apply',0).status,'ok');
  assert.equal(fs.readFileSync(launcher,'utf8'),windowsShim('plugin'));
  fs.writeFileSync(launcher,legacyWindowsShim('plugin'));
  assert.equal(report('--dry-run',0).status,'launcher-mismatch');
  fs.writeFileSync(launcher,'user file');
  assert.equal(report('--apply',1).result,'blocked');
  assert.equal(fs.readFileSync(launcher,'utf8'),'user file');
  fs.unlinkSync(launcher);
  const unsupported = path.join(dir,'plügïn');
  assert.throws(() => ensureStablePluginRoot(root,unsupported,'win32'),/Invalid stable directory name/);
  assert.equal(fs.existsSync(unsupported),false);
});

test('failed junction rollback retains and reports the previous junction', {skip: !test.mock?.method}, t => {
  const {dir,stable,env} = repairFixture(t);
  const old = path.join(dir,'old');
  fs.mkdirSync(old);
  fs.symlinkSync(old,stable,'junction');
  const rename = fs.renameSync;
  let denyRestore = false;
  t.mock.method(fs,'renameSync',(src,dst) => {
    if (dst === stable && (path.basename(src) === 'link' || denyRestore)) {
      throw Object.assign(Error('junction busy'),{code:'EPERM'});
    }
    return rename(src,dst);
  });
  const log = t.mock.method(console,'log',() => {});
  for (denyRestore of [false,true]) {
    assert.equal(repair(['--apply','--json'],env,'win32'),1);
    const report = JSON.parse(log.mock.calls.at(-1).arguments[0]);
    assert.equal(report.result,'failed');
    if (denyRestore) {
      assert.equal(path.basename(report.recovery_path),'previous');
      assert.equal(fs.realpathSync.native(report.recovery_path),old);
    } else {
      assert.equal(report.recovery_path,undefined);
      assert.equal(fs.realpathSync.native(stable),old);
      assert.ok(!fs.readdirSync(dir).some(name => name.startsWith('.octo-link.')));
    }
  }
  assert.equal(fs.existsSync(path.join(dir,'.claude-octopus/install-state.json')),false);
});

test('Bash and Node serialize receipt writers through one physical lock', parity, async t => {
  const dir = fs.realpathSync.native(fixture(t));
  const physical = path.join(dir,'actual');
  fs.mkdirSync(path.join(physical,'child'),{recursive:true});
  fs.symlinkSync(path.join(physical,'child'),path.join(dir,'alias'));
  const file = path.join(physical,'state.json');
  const hosts = ['bash-1','node-1','bash-2','node-2'];
  const exits = await Promise.all(hosts.map(host => {
    const runtime = host.split('-')[0];
    const env = {HOME:dir,PATH:process.env.PATH,OCTOPUS_RUNTIME:runtime,OCTOPUS_HOST:host,
      OCTOPUS_INSTALL_STATE_FILE:runtime === 'node' ? dir + '/alias/../state.json' : file};
    return once(spawn(bin,['install-state','record'],{env}), 'exit');
  }));
  assert.deepEqual(exits.map(([status]) => status),[0,0,0,0]);
  assert.deepEqual(Object.keys(readJson(file).hosts).sort(),hosts.sort());
  assert.equal(fs.existsSync(file + '.lock'),false);
  assert.equal(fs.existsSync(path.join(dir,'state.json')),false);
});

test('a writer that loses its lock cannot commit or remove a successor', t => {
  const dir = fixture(t);
  const file = path.join(dir,'state');
  const lock = file + '.lock';
  fs.writeFileSync(file,'1');
  assert.throws(() => updateJson(file,() => {
    fs.renameSync(lock,lock + '.previous');
    fs.mkdirSync(path.join(lock,'owner-successor'),{recursive:true});
    return 2;
  }),/ownership changed/);
  assert.equal(readJson(file),1);
  assert.deepEqual(fs.readdirSync(lock),['owner-successor']);
  assert.ok(!fs.readdirSync(dir).some(name => name.startsWith('.octopus-')));
});

test('manifest references retain the declared file and directory spelling', posix, t => {
  const root = pluginFixture(fixture(t));
  const manifest = path.join(root,'.claude-plugin/plugin.json');
  const hooks = path.join(root,'hooks.json');
  fs.writeFileSync(hooks,'{}');
  const realpath = fs.realpathSync.native;
  // macOS realpath can erase directory syntax even when hooks.json is a file.
  t.mock?.method(fs.realpathSync,'native',(file,options) => {
    if (file === hooks + '/.' || file === hooks + '/') return hooks;
    return realpath(file,options);
  });
  for (const ref of ['hooks.json/.','hooks.json/']) {
    fs.writeFileSync(manifest,JSON.stringify({version:'1',hooks:ref}));
    assert.match(validateRoot(root,'claude'),/manifest reference must be a contained file/);
  }
  fs.writeFileSync(manifest,'{"version":"1","hooks":"hooks.json","skills":"scripts/."}');
  assert.equal(validateRoot(root,'claude'),'manifest, runtime, and typed references are valid');
});

test('a missing optional band target keeps core root valid while repair requires command entrypoints', posix, t => {
  const {root,stable} = repairFixture(t);
  const bandModule = path.join(root,'scripts/band-state.mjs');
  fs.unlinkSync(bandModule);
  fs.symlinkSync('absent.mjs',bandModule);
  assert.equal(isValidPluginRoot(root,'win32'),true);
  assert.throws(() => ensureStablePluginRoot(root,stable,'win32'),/scripts\/band-state\.mjs/);
  fs.unlinkSync(bandModule);
  fs.copyFileSync(path.join(installedRoot,'scripts/band-state.mjs'),bandModule);
  ensureStablePluginRoot(root,stable,'win32');
  assert.equal(fs.realpathSync.native(stable),root);
});

test('CLI diagnoses a broken optional band module and keeps JSON output usable', t => {
  const {root,env} = repairFixture(t);
  const bandModule = path.join(root,'scripts/band-state.mjs');
  fs.unlinkSync(bandModule);
  const run = () => spawnSync(process.execPath,[path.join(root,'runtime/cli.mjs'),'repair','--json'],{encoding:'utf8',env});
  const missing = run();
  assert.equal(missing.status, nativeWindows ? 1 : 0, missing.stderr);
  assert.equal(missing.stderr,'');
  fs.writeFileSync(bandModule,'export const invalid = ;\n');
  const broken = run();
  assert.equal(broken.status,0,broken.stderr);
  assert.match(broken.stderr,/Cannot load scripts\/band-state\.mjs: Unexpected token/);
  assert.equal(JSON.parse(broken.stdout).status,'missing');
});

test('POSIX repair publishes wrappers when the filesystem refuses links', {skip:nativeWindows || !test.mock?.method}, t => {
  const {dir,root,stable,env} = repairFixture(t);
  const unsupported = () => Object.assign(new Error('Links unavailable'),{code:'ENOTSUP'});
  t.mock.method(fs,'symlinkSync',() => { throw unsupported(); });
  t.mock.method(fs,'linkSync',() => { throw unsupported(); });
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],env),0);
  const report = JSON.parse(log.mock.calls[0].arguments[0]);
  assert.equal(report.status,'shim');
  assert.ok(fs.readFileSync(path.join(stable,'scripts/orchestrate.sh'),'utf8').includes(root));
  assert.equal(readJson(path.join(dir,'.claude-octopus/install-state.json')).hosts.claude.plugin_root,root);
});

test('POSIX wrapper preparation failure leaves the stable path available for retry', {skip:nativeWindows || !test.mock?.method}, t => {
  const {dir,root,stable,env} = repairFixture(t);
  t.mock.method(fs,'symlinkSync',() => { throw Object.assign(Error('Links unavailable'),{code:'EPERM'}); });
  const mkdtemp = fs.mkdtempSync;
  const scratch = t.mock.method(fs,'mkdtempSync',(prefix,options) => {
    if (path.basename(prefix).startsWith('.octo-shim.')) throw Object.assign(Error('Disk full'),{code:'ENOSPC'});
    return mkdtemp(prefix,options);
  });
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],env),1);
  const failed = JSON.parse(log.mock.calls.at(-1).arguments[0]);
  assert.equal(failed.status,'missing');
  assert.equal(failed.result,'failed');
  assert.equal(fs.existsSync(stable),false);
  assert.ok(!fs.readdirSync(dir).some(name => name.startsWith('.octo-wrappers.')));
  assert.equal(fs.existsSync(path.join(dir,'.claude-octopus/install-state.json')),false);
  scratch.mock.restore();

  assert.equal(repair(['--apply','--json'],env),0);
  assert.equal(JSON.parse(log.mock.calls.at(-1).arguments[0]).status,'shim');
  assert.ok(fs.readFileSync(path.join(stable,'scripts/orchestrate.sh'),'utf8').includes(root));
});

test('POSIX wrapper cleanup and permission failures remain visible in repair reports', {skip:nativeWindows || !test.mock?.method}, t => {
  const {root,stable,env} = repairFixture(t);
  const script = path.join(stable,'scripts/orchestrate.sh');
  fs.mkdirSync(path.dirname(script),{recursive:true});
  fs.writeFileSync(script,'#!/usr/bin/env bash\nexec /old/scripts/orchestrate.sh "$@"\n',{mode:0o755});
  const rmdir = fs.rmdirSync;
  const cleanup = t.mock.method(fs,'rmdirSync',(file,options) => {
    if (path.basename(file).startsWith('.octo-shim.')) throw Object.assign(new Error('Cleanup denied'),{code:'EACCES'});
    return rmdir(file,options);
  });
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],env),0);
  assert.ok(JSON.parse(log.mock.calls.at(-1).arguments[0]).cleanup_paths.length);
  assert.ok(fs.readFileSync(script,'utf8').includes(root));
  cleanup.mock.restore();

  const read = fs.readFileSync;
  t.mock.method(fs,'readFileSync',(file,options) => {
    if (file === script) throw Object.assign(new Error('Read denied'),{code:'EACCES'});
    return read(file,options);
  });
  assert.equal(repair(['--json'],env),1);
  assert.equal(JSON.parse(log.mock.calls.at(-1).arguments[0]).status,'invalid');
});

test('a committed receipt reports its previous physical location if the configured directory moves', {skip:nativeWindows || !test.mock?.method}, t => {
  const dir = fs.realpathSync.native(fixture(t));
  const previous = path.join(dir,'old');
  const next = path.join(dir,'new');
  const alias = path.join(dir,'current');
  fs.mkdirSync(previous);
  fs.mkdirSync(next);
  fs.symlinkSync(previous,alias);
  const target = path.join(previous,'receipt.json');
  const rename = fs.renameSync;
  t.mock.method(fs,'renameSync',(from,to) => {
    if (to === target) {
      fs.unlinkSync(alias);
      fs.symlinkSync(next,alias);
    }
    return rename(from,to);
  });
  assert.throws(() => updateJson(path.join(alias,'receipt.json'),() => 1),{writtenPath:target,exitCode:5});
  assert.equal(readJson(target),1);
  assert.equal(fs.existsSync(path.join(next,'receipt.json')),false);
  assert.equal(fs.existsSync(target + '.lock'),false);
});

test('retired receipt lock cleanup does not invalidate the committed write', {skip:!test.mock?.method}, t => {
  const dir = fs.realpathSync.native(fixture(t));
  const file = path.join(dir,'receipt.json');
  const rm = fs.rmSync;
  const mock = t.mock.method(fs,'rmSync',(target,options) => {
    if (path.basename(target).startsWith('.octo-lock-')) throw Object.assign(new Error('Cleanup denied'),{code:'EACCES'});
    return rm(target,options);
  });
  const cleanupPaths = [];
  updateJson(file,() => 1,undefined,{cleanupPaths});
  assert.equal(readJson(file),1);
  assert.equal(fs.existsSync(file + '.lock'),false);
  assert.equal(cleanupPaths.length,1);
  assert.ok(fs.existsSync(cleanupPaths[0]));
  mock.mock.restore();
});

test('lock release failure preserves an earlier post-write destination error', {skip:nativeWindows || !test.mock?.method}, t => {
  const dir = fs.realpathSync.native(fixture(t));
  const old = path.join(dir,'old');
  const next = path.join(dir,'new');
  const alias = path.join(dir,'current');
  fs.mkdirSync(old);
  fs.mkdirSync(next);
  fs.symlinkSync(old,alias);
  const target = path.join(old,'receipt.json');
  const rename = fs.renameSync;
  t.mock.method(fs,'renameSync',(from,to) => {
    if (from === target + '.lock') throw Object.assign(Error('Release denied'),{code:'EACCES'});
    rename(from,to);
    if (to === target) {
      fs.unlinkSync(alias);
      fs.symlinkSync(next,alias);
    }
  });
  assert.throws(() => updateJson(path.join(alias,'receipt.json'),() => 1),error => {
    assert.equal(error.writtenPath,target);
    assert.equal(error.exitCode,5);
    assert.match(error.cause.message,/Cannot release JSON store lock/);
    return true;
  });
  assert.equal(readJson(target),1);
});

test('record and repair report a committed receipt when its active lock cannot retire', {skip:!test.mock?.method}, t => {
  const {dir,env} = repairFixture(t);
  const file = path.join(dir,'receipt.json');
  const repairFile = path.join(dir,'repair.json');
  const rename = fs.renameSync;
  t.mock.method(fs,'renameSync',(from,to) => {
    if (from === file + '.lock' || from === repairFile + '.lock') throw Object.assign(Error('Release denied'),{code:'EACCES'});
    return rename(from,to);
  });
  const log = t.mock.method(console,'log',() => {});
  const errors = t.mock.method(console,'error',() => {});
  assert.equal(installState(['record'],{...env,OCTOPUS_INSTALL_STATE_FILE:file}),6);
  assert.deepEqual(errors.mock.calls.map(call => call.arguments[0]),[
    'Install state recorded at ' + file,'Cannot release JSON store lock: ' + file + '.lock'
  ]);
  assert.ok(readJson(file).hosts.claude);
  assert.equal(repair(['--apply','--json'],{...env,OCTOPUS_INSTALL_STATE_FILE:repairFile}),1);
  const report = JSON.parse(log.mock.calls.at(-1).arguments[0]);
  assert.equal(report.result,'state-write-failed');
  assert.equal(report.state_written_path,repairFile);
  assert.equal(report.state_lock_error,'Cannot release JSON store lock: ' + repairFile + '.lock');
  assert.ok(readJson(repairFile).hosts.claude);
});

test('repair and cache-check describe an inaccessible stable path in JSON', {skip:!test.mock?.method}, t => {
  const {stable,env} = repairFixture(t);
  const lstat = fs.lstatSync;
  const access = t.mock.method(fs,'lstatSync',(target,options) => {
    if (target === stable) throw Object.assign(Error('Access denied'),{code:'EACCES'});
    return lstat(target,options);
  });
  const log = t.mock.method(console,'log',() => {});
  const check = () => {
    assert.equal(repair(['--apply','--json'],env),1);
    const report = JSON.parse(log.mock.calls.at(-1).arguments[0]);
    assert.equal(report.status,'inaccessible');
    assert.equal(report.result,'blocked');
    assert.equal(cacheCheck(['--json'],env),1);
    const cache = JSON.parse(log.mock.calls.at(-1).arguments[0]);
    assert.equal(cache.checks.at(-1).detail,'stable root is inaccessible');
  };
  check();
  access.mock.restore();
  ensureStablePluginRoot(env.CLAUDE_PLUGIN_ROOT,stable);
  const realpath = fs.realpathSync.native;
  t.mock.method(fs.realpathSync,'native',target => {
    if (target === stable) throw Object.assign(Error('Access denied'),{code:'EACCES'});
    return realpath(target);
  });
  check();
});

test('POSIX repair stages a replacement while leaving the current link usable', {skip:nativeWindows || !test.mock?.method}, t => {
  const {dir,root,stable,env} = repairFixture(t);
  const previous = path.join(dir,'previous');
  fs.mkdirSync(previous);
  fs.symlinkSync(previous,stable);
  const stage = t.mock.method(fs,'symlinkSync',(target,destination,type) => {
    assert.equal(fs.realpathSync.native(stable),previous);
    assert.notEqual(destination,stable);
    throw Object.assign(Error('Disk full'),{code:'ENOSPC'});
  });
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],env),1);
  const report = JSON.parse(log.mock.calls[0].arguments[0]);
  assert.match(report.failure_detail,/Disk full/);
  assert.equal(fs.realpathSync.native(stable),previous);
  assert.equal(fs.existsSync(path.join(dir,'.claude-octopus/install-state.json')),false);
  stage.mock.restore();
  assert.equal(repair(['--apply','--json'],env),0);
  assert.equal(fs.realpathSync.native(stable),root);
  assert.ok(!fs.readdirSync(dir).some(name => name.startsWith('.octo-link.')));
});

test('POSIX repair reports a different entry captured by the atomic link exchange', {skip:nativeWindows || !test.mock?.method}, t => {
  const {dir,root,stable,env} = repairFixture(t);
  const previous = path.join(dir,'previous');
  fs.mkdirSync(previous);
  fs.symlinkSync(previous,stable);
  const lstat = fs.lstatSync;
  let checked = 0;
  t.mock.method(fs,'lstatSync',(file,options) => {
    const entry = lstat(file,options);
    if (file === stable && options?.bigint && ++checked === 2) {
      fs.renameSync(stable,path.join(dir,'saved-link'));
      fs.writeFileSync(stable,'user file',{flag:'wx'});
    }
    return entry;
  });
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],env),1);
  const report = JSON.parse(log.mock.calls[0].arguments[0]);
  assert.equal(fs.realpathSync.native(stable),root);
  assert.equal(fs.readFileSync(report.recovery_path,'utf8'),'user file');
  assert.equal(fs.existsSync(path.join(dir,'.claude-octopus/install-state.json')),false);
});

test('Git Bash state-path preserves Bash project namespace instead of win32 Node hashing', routed, t => {
  const dir = fixture(t);
  const run = runtime => spawnSync(bin, ['state-path'], {
    cwd: dir,
    encoding: 'utf8',
    env: {
      HOME: dir,
      PATH: process.env.PATH,
      MSYSTEM: 'MINGW64',
      OCTOPUS_RUNTIME: runtime,
    },
  });
  const bashOut = run('bash');
  assert.equal(bashOut.status, 0, bashOut.stderr);
  assert.equal(run('auto').stdout, bashOut.stdout);
  assert.equal(run('node').stdout, bashOut.stdout);
  assert.equal(run('bogus').status, 2);
});

test('resolveStateDir matches POSIX workflow leading-tilde and unset-HOME cwd rules and preserves Windows behavior', () => {
  assert.equal(resolveStateDir({HOME: '/home/user', CLAUDE_OCTOPUS_WORKSPACE: '~octopus'}, 'linux'), '/home/useroctopus');
  assert.equal(resolveStateDir({HOME: '/home/user', CLAUDE_OCTOPUS_WORKSPACE: '~/octopus'}, 'linux'), '/home/user/octopus');
  assert.equal(resolveStateDir({HOME: '/home/user', CLAUDE_OCTOPUS_WORKSPACE: '~'}, 'linux'), '/home/user');
  // When HOME is unset on POSIX, match scripts/state-manager.sh home_base="${HOME:-$PWD}" while leaving homeDir() unchanged.
  assert.equal(resolveStateDir({CLAUDE_OCTOPUS_WORKSPACE: '~octopus'}, 'linux', '/work/project'), '/work/projectoctopus');
  assert.equal(resolveStateDir({CLAUDE_OCTOPUS_WORKSPACE: '~/octopus'}, 'linux', '/work/project'), '/work/project/octopus');
  assert.equal(resolveStateDir({}, 'linux', '/work/project'), '/work/project/.claude-octopus');
  assert.equal(homeDir({}, 'linux'), os.homedir());
  assert.equal(resolveStateDir({USERPROFILE: 'C:\\Users\\user', CLAUDE_OCTOPUS_WORKSPACE: '~\\octopus'}, 'win32'), 'C:\\Users\\user\\octopus');
  assert.equal(resolveStateDir({USERPROFILE: 'C:\\Users\\user', CLAUDE_OCTOPUS_WORKSPACE: '~/octopus'}, 'win32'), 'C:\\Users\\user\\octopus');
  assert.equal(resolveStateDir({USERPROFILE: 'C:\\Users\\user', CLAUDE_OCTOPUS_WORKSPACE: '~octopus'}, 'win32'), '~octopus');
});

test('receiptSchema removes trailing zeros in linear time without regex backtracking', () => {
  const start = Date.now();
  const longNearOne = '1.' + '0'.repeat(20000) + '1';
  assert.equal(receiptSchema({constructor: Object}), null);
  const dir = fs.realpathSync.native(os.tmpdir());
  const env = {HOME: dir, OCTOPUS_HOST: 'claude'};
  const parsed = JSON.parse(`{"n":1}`);
  assert.ok(parsed.n === 1);
  // Test directly via installState on a receipt with a 20,000-zero schema literal ending in 1.
  const tmpDir = fs.realpathSync.native(fs.mkdtempSync(path.join(os.tmpdir(), 'octopus-schema-perf-')));
  try {
    const file = path.join(tmpDir, 'receipt.json');
    fs.writeFileSync(file, `{"schema":${longNearOne},"hosts":{}}`);
    assert.equal(installState(['record'], {...env, OCTOPUS_INSTALL_STATE_FILE: file}), 5);
    const elapsed = Date.now() - start;
    assert.ok(elapsed < 500, `receiptSchema took too long (${elapsed}ms)`);
  } finally {
    fs.rmSync(tmpDir, {recursive: true, force: true});
  }
});

test('install-state rejects near-integer schema literals while preserving equivalent exact spellings', t => {
  const dir = fixture(t);
  const file = path.join(dir, 'receipt.json');
  const env = {HOME: dir, USERPROFILE: dir, OCTOPUS_HOST: 'claude', OCTOPUS_INSTALL_STATE_FILE: file};

  // Near-1 literal with existing hosts must be rejected, not migrated as schema 1.
  const nearOne = '{"schema":1.00000000000000001,"host":"legacy","hosts":{"codex":{"plugin_version":"1"}}}';
  fs.writeFileSync(file, nearOne);
  assert.equal(installState(['record'], env), 5);
  assert.equal(fs.readFileSync(file, 'utf8'), nearOne);

  // Near-2 literal must be rejected by record and reported non-current by show.
  const nearTwo = '{"schema":2.0000000000000001,"hosts":{}}';
  fs.writeFileSync(file, nearTwo);
  assert.equal(installState(['record'], env), 5);
  assert.equal(fs.readFileSync(file, 'utf8'), nearTwo);

  // Equivalent exact spellings (2.0, 20e-1, 1.0) remain valid.
  for (const validSchema of ['2.0', '20e-1', '0.2e+1']) {
    fs.writeFileSync(file, `{"schema":${validSchema},"hosts":{}}`);
    assert.equal(installState(['record'], env), 0);
    assert.equal(readJson(file).hosts.claude.host, 'claude');
  }
  fs.writeFileSync(file, '{"schema":1.0,"host":"legacy","plugin_version":"1"}');
  assert.equal(installState(['record'], env), 0);
  const migrated = readJson(file);
  assert.equal(migrated.hosts.legacy.plugin_version, '1');
  assert.equal(migrated.hosts.claude.host, 'claude');
});

test('Windows validation and repair check native command entrypoints and adapt dependencies', {skip: !test.mock?.method}, t => {
  const {dir, root, stable, launcher, env} = repairFixture(t);
  assert.deepEqual(missingWindowsCommandFiles(root), []);
  assert.equal(validateRoot(root, 'claude', 'win32'), 'manifest, runtime, and typed references are valid');

  for (const requiredFile of ['scripts/statusline-migrate.mjs', 'scripts/generate-compatibility-table.mjs', 'config/adapters.json', 'portable/OCTOPUS.md']) {
    const abs = path.join(root, requiredFile);
    const saved = fs.readFileSync(abs);
    fs.unlinkSync(abs);
    assert.ok(missingWindowsCommandFiles(root).includes(requiredFile));
    assert.match(validateRoot(root, 'claude', 'win32'), new RegExp(requiredFile.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')));
    assert.throws(() => ensureStablePluginRoot(root, stable, 'win32'), new RegExp(requiredFile.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')));
    const log = t.mock.method(console, 'log', () => {});
    assert.equal(repair(['--apply', '--json'], env, 'win32'), 1);
    assert.equal(JSON.parse(log.mock.calls.at(-1).arguments[0]).status, 'invalid-target');
    log.mock.restore();
    assert.equal(fs.existsSync(stable), false);
    assert.equal(fs.existsSync(launcher), false);
    fs.writeFileSync(abs, saved);
  }

  // Positive control: the exact same fixture root runs adapt --list --json cleanly.
  const adaptList = spawnSync(process.execPath, [path.join(root, 'runtime/cli.mjs'), 'adapt', '--list', '--json'], {
    encoding: 'utf8',
    env: {...env, OCTOPUS_PLUGIN_ROOT: root},
  });
  assert.equal(adaptList.status, 0, adaptList.stderr);
  assert.ok(Array.isArray(JSON.parse(adaptList.stdout).adapters));
});

test('POSIX repair leaves existing link usable and untouched when atomic exchange is unavailable', posix, t => {
  const {dir, stable, env} = repairFixture(t);
  const previous = path.join(dir, 'previous');
  fs.mkdirSync(previous);
  fs.symlinkSync(previous, stable);

  // Case 1: python3 absent (ENOENT) leaves stale symlink in place and reports unsupported repair.
  const noPyBin = path.join(dir, 'no-py-bin');
  fs.mkdirSync(noPyBin);
  linkFixtureTool(noPyBin, 'node');
  const noPyRes = spawnSync(process.execPath, [cli, 'repair', '--apply', '--json'], {
    encoding: 'utf8',
    env: {...env, PATH: noPyBin},
  });
  assert.equal(noPyRes.status, 1);
  const noPyReport = JSON.parse(noPyRes.stdout);
  assert.equal(noPyReport.result, 'failed');
  assert.equal(noPyReport.status, 'mismatch');
  assert.equal(noPyReport.recovery_path, undefined);
  assert.match(noPyReport.failure_detail, /atomic exchange/);
  assert.equal(fs.realpathSync.native(stable), previous);
  assert.equal(fs.readdirSync(dir).some(name => name.startsWith('.octo-link.')), false);

  // Case 2: RENAME_EXCHANGE unsupported (exit 76 -> ENOTSUP) also leaves stale symlink untouched.
  const noExclBin = path.join(dir, 'no-excl-bin');
  fs.mkdirSync(noExclBin);
  linkFixtureTool(noExclBin, 'node');
  fs.writeFileSync(path.join(noExclBin, 'python3'), '#!/bin/sh\nexit 76\n', {mode: 0o755});
  const noExclRes = spawnSync(process.execPath, [cli, 'repair', '--apply', '--json'], {
    encoding: 'utf8',
    env: {...env, PATH: noExclBin},
  });
  assert.equal(noExclRes.status, 1);
  const noExclReport = JSON.parse(noExclRes.stdout);
  assert.equal(noExclReport.result, 'failed');
  assert.equal(noExclReport.status, 'mismatch');
  assert.equal(noExclReport.recovery_path, undefined);
  assert.match(noExclReport.failure_detail, /atomic exchange/);
  assert.equal(fs.realpathSync.native(stable), previous);
  assert.equal(fs.readdirSync(dir).some(name => name.startsWith('.octo-link.')), false);
});

test('POSIX repair never displaces a successor directory without atomic exchange and protects backups on post-exchange inspection failure', {skip: nativeWindows || !test.mock?.method}, t => {
  const {dir, stable, env} = repairFixture(t);
  const previous = path.join(dir, 'previous');
  fs.mkdirSync(previous);
  fs.symlinkSync(previous, stable);

  // Case 1: python3 unavailable + concurrent directory replacement -> directory stays in place, never moved.
  const noPyBin = path.join(dir, 'no-py-bin');
  fs.mkdirSync(noPyBin);
  linkFixtureTool(noPyBin, 'node');
  const savedPath = process.env.PATH;
  process.env.PATH = noPyBin;
  t.after(() => { process.env.PATH = savedPath; });

  const realLstat = fs.lstatSync;
  let checked = 0;
  const dirRaceMock = t.mock.method(fs, 'lstatSync', (file, options) => {
    const entry = realLstat(file, options);
    if (file === stable && options?.bigint && ++checked === 2) {
      fs.unlinkSync(stable);
      fs.mkdirSync(stable);
      fs.writeFileSync(path.join(stable, 'keep.txt'), 'user dir');
    }
    return entry;
  });
  const log = t.mock.method(console, 'log', () => {});
  assert.equal(repair(['--apply', '--json'], env), 1);
  const dirReport = JSON.parse(log.mock.calls.at(-1).arguments[0]);
  assert.equal(dirReport.result, 'failed');
  assert.equal(dirReport.recovery_path, undefined);
  assert.equal(realLstat(stable).isDirectory(), true);
  assert.equal(fs.readFileSync(path.join(stable, 'keep.txt'), 'utf8'), 'user dir');
  assert.equal(fs.readdirSync(dir).some(name => name.startsWith('.octo-link.')), false);
  dirRaceMock.mock.restore();

  // Case 2: post-exchange lstatSync failure keeps backup protected and reports recovery_path.
  process.env.PATH = savedPath;
  fs.rmSync(stable, {recursive: true, force: true});
  fs.symlinkSync(previous, stable);
  let linkStats = 0;
  const inspectFailMock = t.mock.method(fs, 'lstatSync', (file, options) => {
    if (path.basename(String(file)) === 'link' && options?.bigint && ++linkStats === 2) {
      throw Object.assign(Error('I/O failure during inspection'), {code: 'EIO'});
    }
    return realLstat(file, options);
  });
  assert.equal(repair(['--apply', '--json'], env), 1);
  const inspectReport = JSON.parse(log.mock.calls.at(-1).arguments[0]);
  assert.equal(inspectReport.result, 'failed');
  assert.ok(inspectReport.recovery_path, 'expected recovery_path when post-exchange inspection fails');
  assert.ok(realLstat(inspectReport.recovery_path, {throwIfNoEntry: false}), 'backup must remain intact');
  inspectFailMock.mock.restore();
  log.mock.restore();
});

test('resolveStateDir preserves logical PWD with dot segments and returns explicit overrides without calling process.cwd', {skip: !test.mock?.method}, t => {
  const dir = fixture(t);
  const realDir = path.join(dir, 'project');
  const subDir = path.join(realDir, 'sub');
  const otherDir = path.join(dir, 'other');
  fs.mkdirSync(subDir, {recursive: true});
  fs.mkdirSync(otherDir, {recursive: true});

  // Thread #5: explicit non-tilde override must succeed even if process.cwd() throws ENOENT (removed cwd, HOME unset).
  const cwdMock = t.mock.method(process, 'cwd', () => {
    throw Object.assign(Error('ENOENT: uv_cwd'), {code: 'ENOENT'});
  });
  assert.equal(resolveStateDir({CLAUDE_PLUGIN_DATA: otherDir}, 'linux'), otherDir);
  assert.equal(resolveStateDir({CLAUDE_OCTOPUS_WORKSPACE: otherDir}, 'linux'), otherDir);
  assert.equal(cwdMock.mock.callCount(), 0);
  cwdMock.mock.restore();

  if (!nativeWindows) {
    // Thread #4: logical PWD containing '.' or '..' that identifies cwd is preserved (matching Bash).
    const aliasDir = path.join(dir, 'alias');
    fs.symlinkSync(realDir, aliasDir);
    const origCwd = process.cwd();
    process.chdir(realDir);
    try {
      const dotPwd = `${aliasDir}/.`;
      const dotDotPwd = `${aliasDir}/sub/..`;
      assert.equal(resolveStateDir({PWD: dotPwd, CLAUDE_OCTOPUS_WORKSPACE: '~octopus'}, 'linux'), `${dotPwd}octopus`);
      assert.equal(resolveStateDir({PWD: dotDotPwd, CLAUDE_OCTOPUS_WORKSPACE: '~octopus'}, 'linux'), `${dotDotPwd}octopus`);
      // Non-matching PWD still falls back to process.cwd().
      assert.equal(resolveStateDir({PWD: otherDir, CLAUDE_OCTOPUS_WORKSPACE: '~octopus'}, 'linux'), `${realDir}octopus`);
    } finally {
      process.chdir(origCwd);
    }
  }
});

test('fallback-lock recovery keeps sidecar recognizable if a reclaimer exits before owner creation', {skip: nativeWindows || !test.mock?.method}, t => {
  const dir = fixture(t);
  const file = path.join(dir, 'state.json');
  const lock = file + '.lock';
  fs.mkdirSync(lock, {mode: 0o700});
  const stat = fs.lstatSync(lock, {bigint: true});
  const host = os.hostname().replace(/[^A-Za-z0-9._-]/g, '_');
  const firstDead = path.join(dir, `.${path.basename(lock)}.claim-owner-${host}-2147483647`);
  fs.writeFileSync(firstDead, `${stat.dev}:${stat.ino}\n`, {mode: 0o600});

  // Simulate reclaimer #1 renaming sidecar to its own PID and dying before mkdir(lock/owner).
  const secondDead = path.join(dir, `.${path.basename(lock)}.claim-owner-${host}-2147483646`);
  const rename = fs.renameSync;
  let renamedTo = '';
  t.mock.method(fs, 'renameSync', (from, to) => {
    if (from === firstDead) {
      renamedTo = String(to);
      rename(from, to);
      // Simulate process crash by throwing out before mkdir(lock/owner), leaving renamed sidecar as dead PID.
      rename(to, secondDead);
      throw Object.assign(Error('simulated crash'), {code: 'EIO'});
    }
    return rename(from, to);
  });
  t.mock.method(Atomics, 'wait', () => 'ok');
  updateJson(file, () => ({recovered: true}));
  assert.match(path.basename(renamedTo), new RegExp(`^\\.${path.basename(lock).replace('.', '\\.')}\\.claim-owner-${host}-${process.pid}$`));
  assert.equal(readJson(file).recovered, true);
  assert.equal(fs.existsSync(lock), false);
  assert.equal(fs.existsSync(secondDead), false);
});

test('publishClaim rejects unsupported exclusive rename without creating lock and records staging cleanup failure', {skip: nativeWindows || !test.mock?.method}, t => {
  const dir = fixture(t);
  const file = path.join(dir, 'receipt.json');
  const noExclBin = path.join(dir, 'bin');
  fs.mkdirSync(noExclBin);
  fs.writeFileSync(path.join(noExclBin, 'python3'), '#!/bin/sh\nexit 76\n', {mode: 0o755});
  const savedPath = process.env.PATH;
  process.env.PATH = noExclBin;
  t.after(() => { process.env.PATH = savedPath; });

  const rm = fs.rmSync;
  let injected = false;
  t.mock.method(fs, 'rmSync', (target, options) => {
    if (!injected && path.basename(String(target)).startsWith('.octo-claim-')) {
      injected = true;
      throw Object.assign(Error('staging busy'), {code: 'EACCES'});
    }
    return rm(target, options);
  });

  const cleanupPaths = [];
  assert.throws(
    () => updateJson(file, () => ({first: true}), undefined, {cleanupPaths}),
    {code: 'ENOTSUP', exitCode: 6},
  );
  assert.equal(injected, true);
  assert.equal(fs.existsSync(file), false);
  assert.equal(fs.existsSync(file + '.lock'), false);
  assert.equal(cleanupPaths.length, 1);
  assert.match(path.basename(cleanupPaths[0]), /^\.octo-claim-/);
});

test('ownsLock lookup failure during cleanup reports committed receipt and preserves earlier errors', {skip: !test.mock?.method}, t => {
  const {dir, env} = repairFixture(t);
  const file = path.join(dir, 'receipt.json');
  const lock = file + '.lock';
  const readdir = fs.readdirSync;
  let calls = 0;
  const mockReaddir = t.mock.method(fs, 'readdirSync', (target, options) => {
    if (String(target) === lock && ++calls === 2) {
      throw Object.assign(Error('lock dir unreadable'), {code: 'EACCES'});
    }
    return readdir(target, options);
  });
  const errors = t.mock.method(console, 'error', () => {});
  assert.equal(installState(['record'], {...env, OCTOPUS_INSTALL_STATE_FILE: file}), 6);
  assert.ok(readJson(file).hosts.claude);
  assert.ok(fs.existsSync(lock));
  assert.deepEqual(errors.mock.calls.map(c => c.arguments[0]), [
    'Install state recorded at ' + file,
    'Cannot release JSON store lock: ' + lock,
  ]);
  mockReaddir.mock.restore();
  fs.rmSync(lock, {recursive: true, force: true});
});

test('guard.mjs distinguishes inaccessible state from confirmed missing markers', {skip: nativeWindows || !test.mock?.method}, t => {
  const dir = fixture(t);
  const stateDir = path.join(dir, 'guard-state');
  fs.mkdirSync(stateDir);
  const sid = 'sess-eacces';
  const env = {OCTOPUS_GUARD_STATE_DIR: stateDir, CLAUDE_CODE_SESSION_ID: sid};

  const stat = fs.statSync;
  t.mock.method(fs, 'statSync', (target, options) => {
    if (String(target).startsWith(stateDir + path.sep)) {
      throw Object.assign(Error('permission denied'), {code: 'EACCES'});
    }
    return stat(target, options);
  });

  // Freeze-covered Edit must be blocked with a diagnostic.
  const editRes = evaluateGuard(JSON.stringify({tool_name: 'Edit', cwd: dir, tool_input: {file_path: path.join(dir, 'a.txt')}}), env);
  assert.equal(editRes.exitCode, 0);
  assert.equal(JSON.parse(editRes.stdout).hookSpecificOutput.permissionDecision, 'deny');
  assert.match(JSON.parse(editRes.stdout).hookSpecificOutput.permissionDecisionReason, /freeze mode state/);

  // Careful-covered Bash must be blocked with a diagnostic.
  const bashRes = evaluateGuard(JSON.stringify({tool_name: 'Bash', cwd: dir, tool_input: {command: 'git status'}}), env);
  assert.equal(bashRes.exitCode, 0);
  assert.equal(JSON.parse(bashRes.stdout).hookSpecificOutput.permissionDecision, 'deny');
  assert.match(JSON.parse(bashRes.stdout).hookSpecificOutput.permissionDecisionReason, /careful mode state/);

  // Ordinary Read remains unaffected.
  const readRes = evaluateGuard(JSON.stringify({tool_name: 'Read', cwd: dir, tool_input: {file_path: path.join(dir, 'a.txt')}}), env);
  assert.equal(readRes.exitCode, 0);
  assert.equal(readRes.stdout, '');

  // Explicitly disabled modes retain normal behavior.
  const disabledEdit = evaluateGuard(
    JSON.stringify({tool_name: 'Edit', cwd: dir, tool_input: {file_path: path.join(dir, 'a.txt')}}),
    {...env, OCTO_FREEZE_MODE: 'off'},
  );
  assert.equal(disabledEdit.exitCode, 0);
  assert.equal(disabledEdit.stdout, '');

  const disabledBash = evaluateGuard(
    JSON.stringify({tool_name: 'Bash', cwd: dir, tool_input: {command: 'git status'}}),
    {...env, OCTO_CAREFUL_MODE: 'off'},
  );
  assert.equal(disabledBash.exitCode, 0);
  assert.equal(disabledBash.stdout, '');
});

test('host guard recommends WSL without Git Bash for Bash-only workflows', posix, () => {
  const res = spawnSync('bash', ['-c', 'source scripts/lib/plugin-root.sh; octo_is_windows_git_bash() { return 0; }; octo_require_supported_workflow_host council'], {
    cwd: installedRoot,
    encoding: 'utf8',
  });
  assert.equal(res.status, 78);
  assert.match(res.stderr, /WSL/);
  assert.doesNotMatch(res.stderr, /Git Bash/);
});

test('skill-debug auto-freeze honors OCTOPUS_GUARD_STATE_DIR end to end', posix, t => {
  const dir = fixture(t);
  const stateDir = path.join(dir, 'custom-guard-state');
  const modDir = path.join(dir, 'module');
  const outsideDir = path.join(dir, 'outside');
  fs.mkdirSync(modDir, {recursive: true});
  fs.mkdirSync(outsideDir, {recursive: true});
  const sid = 'octo-debug-override-' + process.pid;
  const skillText = fs.readFileSync(path.join(installedRoot, 'skills/skill-debug/SKILL.md'), 'utf8');
  const section = skillText.split('## Scoped freeze guard')[1];
  const block = section.match(/```bash\n([\s\S]*?)\n```/)[1].replaceAll('<module-directory>', modDir);
  const env = {
    HOME: dir,
    PATH: process.env.PATH,
    CLAUDE_PLUGIN_ROOT: installedRoot,
    CLAUDE_CODE_SESSION_ID: sid,
    OCTOPUS_HOST: 'claude',
    OCTOPUS_GUARD_STATE_DIR: stateDir,
  };
  const act = spawnSync('bash', ['-c', block], {cwd: dir, env, encoding: 'utf8'});
  assert.equal(act.status, 0, act.stderr);
  const marker = path.join(stateDir, `octopus-freeze-${sid}.txt`);
  assert.equal(fs.readFileSync(marker, 'utf8').trim(), modDir);

  // guard.sh enforces the freeze boundary in the override directory.
  const denied = spawnSync('bash', [path.join(installedRoot, 'hooks/guard.sh')], {
    cwd: dir,
    env,
    input: JSON.stringify({
      session_id: sid,
      hook_event_name: 'PreToolUse',
      tool_name: 'Edit',
      cwd: dir,
      tool_input: {file_path: path.join(outsideDir, 'x.txt'), old_string: 'a', new_string: 'b'},
    }),
    encoding: 'utf8',
  });
  assert.equal(denied.status, 0, denied.stderr);
  assert.equal(JSON.parse(denied.stdout).hookSpecificOutput.permissionDecision, 'deny');

  // Hyphen-prefixed OCTOPUS_GUARD_STATE_DIR must not fail mkdir option parsing (R2 Thread #15).
  const hyphenSid = 'octo-debug-hyphen-' + process.pid;
  const hyphenEnv = {...env, CLAUDE_CODE_SESSION_ID: hyphenSid, OCTOPUS_GUARD_STATE_DIR: '-state'};
  const hyphenAct = spawnSync('bash', ['-c', block], {cwd: dir, env: hyphenEnv, encoding: 'utf8'});
  assert.equal(hyphenAct.status, 0, hyphenAct.stderr);
  assert.equal(fs.readFileSync(path.join(dir, '-state', `octopus-freeze-${hyphenSid}.txt`), 'utf8').trim(), modDir);
});

test('hooks/guard.sh Windows bridge passes resolved native guard-state dir to Node (R2 Thread #2)', posix, t => {
  const dir = fixture(t);
  const fakeBin = path.join(dir, 'bin');
  const winTmp = path.join(dir, 'win-tmp');
  const winTemp = path.join(dir, 'win-temp');
  const winOverride = path.join(dir, 'win-override');
  const winShellTmp = path.join(dir, 'win-shell-tmp');
  for (const p of [fakeBin, winTmp, winTemp, winOverride, winShellTmp]) {
    fs.mkdirSync(p, {recursive: true});
  }
  // Mock cygpath -am -- <path>: map /tmp -> winShellTmp, /override -> winOverride, else echo unchanged.
  fs.writeFileSync(
    path.join(fakeBin, 'cygpath'),
    `#!/bin/sh\nif [ "$1" = "-am" ] && [ "$2" = "--" ]; then\n  case "$3" in\n    /tmp) printf '%s\\n' ${JSON.stringify(winShellTmp)} ;;\n    /override) printf '%s\\n' ${JSON.stringify(winOverride)} ;;\n    *) printf '%s\\n' "$3" ;;\n  esac\nelse\n  printf '%s\\n' "$1"\nfi\n`,
    {mode: 0o755},
  );
  // Mock node that prints the OCTOPUS_GUARD_STATE_DIR it received.
  fs.writeFileSync(
    path.join(fakeBin, 'node'),
    '#!/bin/sh\nprintf "%s\\n" "${OCTOPUS_GUARD_STATE_DIR:-}"\n',
    {mode: 0o755},
  );
  const pathEnv = `${fakeBin}${path.delimiter}${process.env.PATH || ''}`;

  // Case 1: no override or TEMP/TMP/TMPDIR -> resolves /tmp via cygpath -am and passes to Node.
  const noVars = spawnSync('bash', [path.join(installedRoot, 'hooks/guard.sh')], {
    cwd: dir,
    env: {PATH: pathEnv, HOME: dir, OSTYPE: 'msys', MSYSTEM: 'MINGW64'},
    input: '{}',
    encoding: 'utf8',
  });
  assert.equal(noVars.status, 0, noVars.stderr);
  assert.equal(noVars.stdout.trim(), winShellTmp);

  // Case 2: both TEMP and TMP set -> resolves TEMP (matching activation) and passes to Node.
  const bothTempTmp = spawnSync('bash', [path.join(installedRoot, 'hooks/guard.sh')], {
    cwd: dir,
    env: {PATH: pathEnv, HOME: dir, OSTYPE: 'msys', MSYSTEM: 'MINGW64', TEMP: winTemp, TMP: winTmp},
    input: '{}',
    encoding: 'utf8',
  });
  assert.equal(bothTempTmp.status, 0, bothTempTmp.stderr);
  assert.equal(bothTempTmp.stdout.trim(), winTemp);

  // Case 3: explicit OCTOPUS_GUARD_STATE_DIR override is preserved and converted via cygpath -am.
  const withOverride = spawnSync('bash', [path.join(installedRoot, 'hooks/guard.sh')], {
    cwd: dir,
    env: {PATH: pathEnv, HOME: dir, OSTYPE: 'msys', MSYSTEM: 'MINGW64', TEMP: winTemp, OCTOPUS_GUARD_STATE_DIR: '/override'},
    input: '{}',
    encoding: 'utf8',
  });
  assert.equal(withOverride.status, 0, withOverride.stderr);
  assert.equal(withOverride.stdout.trim(), winOverride);
});
