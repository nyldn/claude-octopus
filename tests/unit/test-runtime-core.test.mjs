import test from 'node:test';
import {createHash} from 'node:crypto';
import {ensureStablePluginRoot, stableStatus, validateRoot, windowsShim, repair} from '../../runtime/plugin-root.mjs';
import {installedRoot, resolvePluginRoot} from '../../runtime/host-runtime.mjs';
import {version} from '../../runtime/config.mjs';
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
const routed = {skip: Number(process.versions.node.split('.')[0]) < 20};
// Early Node 19 lacks per-test cleanup hooks.
const deferredCleanup = [];
process.once('exit', () => { for (const cleanup of deferredCleanup) cleanup(); });

function fixture(t) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(),'octopus-runtime-'));
  const cleanup = () => fs.rmSync(dir,{recursive:true,force:true});
  if (t.after) t.after(cleanup);
  else deferredCleanup.push(cleanup);
  return dir;
}

for (const command of ['version','state-path','profile show','profile full','profile invalid','install-state show','install-state record','install-state invalid','cache-check --json','cache-check','repair --json','repair --apply --json','repair --apply --dry-run']) {
  test('runtime parity: ' + command, routed, t => {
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
  assert.match(cmd,/set "ERRORLEVEL="[\s\S]*call node -e/i);
  assert.match(cmd,/exit \/b %ERRORLEVEL%/i);
});

test('Windows repair generates an escaped shim next to the stable junction', t => {
  const dir = fixture(t);
  const root = path.join(dir,'target');
  fs.mkdirSync(path.join(root,'runtime'),{recursive:true});
  fs.writeFileSync(path.join(root,'runtime','cli.mjs'),'');
  const stable = path.join(dir,'plugin %PATH%! &');
  ensureStablePluginRoot(root,stable,'win32');
  const content = fs.readFileSync(path.join(dir,'octopus.cmd'),'utf8');
  assert.ok(content.includes('DisableDelayedExpansion'));
  assert.ok(content.includes('node "%~dp0plugin %%PATH%%! &\\runtime\\cli.mjs" %*'));
  assert.match(content,/set "ERRORLEVEL="\r\nnode .*%[\s\S]*exit \/b %ERRORLEVEL%/);
  assert.equal(fs.realpathSync(stable),fs.realpathSync(root));
  const file = path.join(dir,'octopus.cmd');
  const next = path.join(dir,'plugin-next');
  fs.writeFileSync(file,content.replace('set "ERRORLEVEL="\r\n',''));
  ensureStablePluginRoot(root,next,'win32');
  assert.equal(fs.readFileSync(file,'utf8'),windowsShim('plugin-next'));
  fs.writeFileSync(file,windowsShim('plugin-next') + 'echo user\r\n');
  const conflict = path.join(dir,'conflict');
  assert.throws(() => ensureStablePluginRoot(root,conflict,'win32'),/Unowned/);
  assert.equal(fs.lstatSync(conflict,{throwIfNoEntry:false}),undefined);
  assert.match(fs.readFileSync(file,'utf8'),/echo user/);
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

test('install receipt preserves host entries, including prototype property names', routed, t => {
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

test('symlinked HOME and dotfile state dir match Bash across profile, install-state, and repair', routed, t => {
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

test('ambient PLUGIN_DIR, empty OCTOPUS_RUNTIME, and symlinked PWD match Bash', routed, t => {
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

test('hook and context profiles match Bash across config sources', routed, t => {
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
    fs.symlinkSync(spawnSync('which',[name],{encoding:'utf8'}).stdout.trim(),path.join(dir,name));
  }
  fs.writeFileSync(path.join(dir,'md5sum'),'#!/bin/sh\necho 0123456789abcdef0123456789abcdef\n',{mode:0o755});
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
    assert.match(baseline.stdout, /\/workspace\/projects\/[a-f0-9]{64}\/state\.json\n$/);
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

test('live empty locks are not stolen, stale empty locks reclaim, and Bash reclaims dead Node owners', {skip: !test.mock?.method}, t => {
  const dir = fixture(t);
  const file = path.join(dir,'value');
  const lock = file + '.lock';
  fs.mkdirSync(lock);
  t.mock.method(Atomics,'wait',() => 'ok');
  // Fresh empty lock mimics Bash _octo_lifecycle_lock between mkdir(lock) and mkdir(owner).
  assert.throws(() => updateJson(file,() => 1),{exitCode:6});
  assert.equal(fs.readdirSync(lock).length,0);
  // Once older than 300s, serialized empty-lock reclaim recovers safely.
  const staleTime = new Date(Date.now() - 310_000);
  fs.utimesSync(lock,staleTime,staleTime);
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
  const dir = fs.realpathSync(fixture(t));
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
  const root = path.join(fs.realpathSync(dir),'a~b');
  fs.mkdirSync(path.join(root,'scripts'),{recursive:true});
  fs.mkdirSync(path.join(root,'.claude-plugin'));
  fs.writeFileSync(path.join(root,'.claude-plugin/plugin.json'),'{"version":"1","skills":"."}');
  for (const name of ['orchestrate.sh','install-deps.sh']) {
    fs.writeFileSync(path.join(root,'scripts',name),'#!/bin/sh\n',{mode:0o755});
  }
  return root;
}

test("Bash and Node can repair each other's wrappers with embedded tilde", t => {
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

test('Node recognizes Bash 3.2 wrappers with unescaped tilde after colon or equals', t => {
  const dir = fixture(t);
  const escapeBash32 = value => value.replace(/[^a-zA-Z0-9_./+=:@%#~\u0080-\uffff-]/g, ch => '\\' + ch);
  for (const name of ['a:~b','a=~b']) {
    const root = path.join(fs.realpathSync(dir),name);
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

test('edge cases: broken sha256sum, symlink-loop legacy/root, long lock basename, native stable link, Windows launcher collision', t => {
  const dir = fs.realpathSync(fixture(t));
  // 1. Broken sha256sum on PATH matches Bash workflow failure.
  const binDir = path.join(dir,'broken-sha-bin');
  fs.mkdirSync(binDir);
  for (const tool of ['bash','env','node','dirname','basename','readlink','pwd','cat','git','tr','cut','awk']) {
    const found = spawnSync('which',[tool],{encoding:'utf8'}).stdout.trim();
    if (found) fs.symlinkSync(found,path.join(binDir,tool));
  }
  fs.writeFileSync(path.join(binDir,'sha256sum'),'#!/bin/sh\nexit 1\n',{mode:0o755});
  const brokenSha = spawnSync('bash',[path.join(installedRoot,'bin/octopus'),'state-path'],
    {cwd:dir,env:{HOME:dir,PATH:binDir,OCTOPUS_RUNTIME:'auto'},encoding:'utf8'});
  assert.notEqual(brokenSha.status,0);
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

test('stable paths follow parent symlinks before dot-dot for links and shims', t => {
  const dir = fixture(t);
  const root = pluginFixture(dir);
  const child = path.join(dir,'other/child');
  fs.mkdirSync(child,{recursive:true});
  fs.symlinkSync(child,path.join(dir,'alias'));
  const stable = dir + '/alias/../plugin';
  const actual = path.join(dir,'other/plugin');
  ensureStablePluginRoot(root,stable);
  assert.equal(fs.realpathSync(actual),root);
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

test('manifest reference symlinks resolve physically and stay within the plugin root', t => {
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
    const dir = fs.realpathSync(fixture(t));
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

test('failed post-repair verification leaves no install receipt', {skip: !test.mock?.method}, t => {
  const dir = fs.realpathSync(fixture(t));
  const stable = path.join(dir,'plugin');
  const rename = fs.renameSync;
  t.mock.method(fs,'renameSync',(src,dst) => {
    rename(src,dst);
    if (dst === stable) fs.unlinkSync(dst);
  });
  const log = t.mock.method(console,'log',() => {});
  assert.equal(repair(['--apply','--json'],{HOME:dir,OCTOPUS_HOST:'claude',OCTOPUS_STABLE_PLUGIN_ROOT:stable}),1);
  const report = JSON.parse(log.mock.calls[0].arguments[0]);
  assert.equal(report.result,'failed');
  assert.equal(report.status,'missing');
  assert.equal(fs.existsSync(path.join(dir,'.claude-octopus/install-state.json')),false);
});
