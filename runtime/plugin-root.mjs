// @ts-check
import fs from 'node:fs';
import path from 'node:path';
import {canonicalRealpath, isValidPluginRoot} from './host-runtime.mjs';
import {linkDirectory, homeDir, codexHome} from './platform.mjs';
import {snapshot, record} from './install-state.mjs';
import {version} from './config.mjs';
import {checkDirectory} from './json-store.mjs';

const pass = 'manifest, runtime, and typed references are valid';
/** @param {unknown} x */
function object(x) { return !!x && typeof x === 'object' && !Array.isArray(x); }
/** @param {unknown} x */
function text(x) { return typeof x === 'string' && x.length > 0 && !/[\x00-\x1f\x7f]/.test(x); }

/** @param {string} root @param {string} ref @param {string} kind */
function contained(root, ref, kind) {
  if (!text(ref) || /[:\\]/.test(ref) || path.isAbsolute(ref) || ref.split('/').includes('..')) return false;
  let target = path.join(root, ref);
  try {
    for (let hops = 0; ; hops++) {
      target = path.join(fs.realpathSync(path.dirname(target)), path.basename(target));
      if (!target.startsWith(root + path.sep)) return false;
      if (!fs.lstatSync(target).isSymbolicLink()) break;
      if (hops >= 40) return false;
      target = path.resolve(path.dirname(target),fs.readlinkSync(target));
    }
    const s = fs.statSync(target);
    if (kind === 'directory') return s.isDirectory();
    fs.accessSync(target, fs.constants.R_OK | (kind === 'executable' ? fs.constants.X_OK : 0));
    return s.isFile();
  } catch { return false; }
}

/** @param {string} candidate @param {string} host */
export function validateRoot(candidate, host) {
  const root = canonicalRealpath(candidate);
  if (!root || !fs.statSync(root).isDirectory()) return 'plugin root is missing or inaccessible';
  const manifest = host === 'codex' ? '.codex-plugin/plugin.json' : '.claude-plugin/plugin.json';
  if (!contained(root, manifest, 'file')) return 'manifest is missing, unreadable, or outside the plugin root';
  const invalid = 'manifest is invalid or has incorrectly typed references';
  let data;
  try { data = JSON.parse(fs.readFileSync(path.join(root, manifest), 'utf8')); } catch { return invalid; }
  if (!object(data) || !text(data.version) || (data.interface != null && !object(data.interface))) return invalid;
  const refs = [];
  for (const key of ['skills','commands','agents','hooks','mcpServers','lspServers']) {
    const value = data[key];
    if (value == null || (['hooks','mcpServers','lspServers'].includes(key) && object(value))) continue;
    for (const ref of Array.isArray(value) ? value : [value]) {
      if (!text(ref)) return invalid;
      const dir = key === 'skills' || (['commands','agents'].includes(key) && !Array.isArray(value) && !ref.endsWith('.md'));
      refs.push([ref, dir ? 'directory' : 'file']);
    }
  }
  for (const ref of [data.interface?.composerIcon, data.interface?.logo]) {
    if (ref == null) continue;
    if (!text(ref)) return invalid;
    refs.push([ref, 'file']);
  }
  const windows = process.platform === 'win32';
  if (!contained(root, windows ? 'runtime/cli.mjs' : 'scripts/orchestrate.sh', windows ? 'file' : 'executable')) {
    return 'scripts/orchestrate.sh is missing, not executable, or outside the plugin root';
  }
  for (const [ref, kind] of refs) if (!contained(root, ref, kind)) return 'manifest reference must be a contained ' + kind + ': ' + ref;
  return pass;
}

const shimScripts = ['scripts/orchestrate.sh','scripts/install-deps.sh','scripts/helpers/check-providers.sh',
  'scripts/helpers/workflow-result.sh','scripts/scheduler/octopus-scheduler.sh','scripts/state-manager.sh',
  'scripts/octo-state.sh','scripts/agent-registry.sh','scripts/reactions.sh','scripts/migrate-todos.sh',
  'scripts/claude-mem-bridge.sh'];

/** @param {string} source */
function bashWrapper(source) {
  if (/[\x00-\x1f\x7f]/.test(source)) throw Error('Unsupported wrapper path');
  const quoted = source.replace(/[^a-zA-Z0-9_./+=:@%-]/g, character => '\\' + character);
  return '#!/usr/bin/env bash\nexec ' + quoted + ' "$@"\n';
}

/** @param {string} stable @param {string} root @param {boolean} [apply] */
function inspectShims(stable, root, apply = false) {
  stable = path.resolve(stable);
  if (!isValidPluginRoot(stable)) return 'invalid';
  const updates = [];
  let identical = false;
  for (const rel of shimScripts) {
    const dst = path.join(stable,rel), src = path.join(root,rel);
    const original = fs.statSync(src,{throwIfNoEntry:false});
    const actual = fs.statSync(dst,{throwIfNoEntry:false});
    if (original && actual && original.dev === actual.dev && original.ino === actual.ino) {
      if (rel === shimScripts[0]) identical = true;
      continue;
    }
    let parent = path.dirname(dst);
    while (parent !== stable) {
      const stat = fs.lstatSync(parent,{throwIfNoEntry:false});
      if (stat && !stat.isDirectory()) return 'invalid';
      parent = path.dirname(parent);
    }
    const entry = fs.lstatSync(dst,{throwIfNoEntry:false});
    if (entry) {
      if (!entry.isFile()) return 'invalid';
      const content = fs.readFileSync(dst,'utf8');
      const match = /^#!\/usr\/bin\/env bash\nexec (.+) "\$@"\n$/.exec(content);
      const source = match?.[1].replace(/\\(.)/g,'$1');
      if (!source?.startsWith('/') || !source.endsWith('/' + rel) || bashWrapper(source) !== content) return 'invalid';
      if (source === src) continue;
    }
    if (original?.isFile()) updates.push({src,dst});
    else if (entry) return 'mismatch';
  }
  if (updates.length && !apply) return 'mismatch';
  for (const {src,dst} of updates) {
    fs.mkdirSync(path.dirname(dst),{recursive:true});
    const tmp = fs.mkdtempSync(path.join(path.dirname(dst),'.octo-shim.'));
    try {
      fs.writeFileSync(path.join(tmp,'script'),bashWrapper(src),{mode:0o755,flag:'wx'});
      fs.renameSync(path.join(tmp,'script'),dst);
    } finally { fs.rmSync(tmp,{recursive:true,force:true}); }
  }
  return identical ? 'ok' : 'shim';
}

/** @param {string} root @param {string} stable @param {string} host */
export function stableStatus(root, stable, host) {
  if (validateRoot(root, host) !== pass) return 'invalid-target';
  const stat = fs.lstatSync(stable, {throwIfNoEntry:false});
  if (!stat) return 'missing';
  const real = canonicalRealpath(stable);
  if (real === canonicalRealpath(root)) return 'ok';
  if (stat.isSymbolicLink()) return real ? 'mismatch' : 'broken';
  return stat.isDirectory() ? inspectShims(stable,root) : 'invalid';
}

/** @param {string} root @param {string} stable @param {string} [platform] */
export function ensureStablePluginRoot(root, stable, platform = process.platform) {
  const target = canonicalRealpath(root || discoverPluginRoot());
  if (!isValidPluginRoot(target, platform)) throw Error('Invalid plugin target');
  if (target === canonicalRealpath(stable)) {
    if (platform === 'win32') ensureWindowsShim(stable);
    return;
  }
  const parent = path.dirname(stable);
  checkDirectory(parent,true);
  const current = fs.lstatSync(stable, {throwIfNoEntry:false});
  if (current?.isDirectory() && platform !== 'win32' && ['ok','shim'].includes(inspectShims(stable,target,true))) return;
  if (current && !current.isSymbolicLink()) throw Error('Unowned stable path');
  const staging = fs.mkdtempSync(path.join(parent, '.octo-link.'));
  try {
    const link = path.join(staging, 'link');
    linkDirectory(target, link, platform);
    try { fs.renameSync(link, stable); }
    catch (error) {
      if (platform !== 'win32' || !current?.isSymbolicLink() ||
          !['EEXIST','EPERM','ENOTEMPTY','EACCES'].includes(error.code)) throw error;
      const old = path.join(staging,'previous');
      fs.renameSync(stable,old);
      try { fs.renameSync(link,stable); }
      catch (replacement) { fs.renameSync(old,stable); throw replacement; }
    }
    if (platform === 'win32') ensureWindowsShim(stable);
  } finally { fs.rmSync(staging, {recursive:true, force:true}); }
}

/** @param {string[]} args @param {NodeJS.ProcessEnv} [env] */
export function repair(args, env = process.env) {
  let mode = '';
  for (const arg of args) {
    if (arg === '--json') continue;
    if (['--help','-h'].includes(arg)) { console.log('Usage: repair.sh [--dry-run|--apply] [--json]'); return 0; }
    if (!['--apply','--dry-run'].includes(arg)) { console.error('Unknown repair option: ' + arg); return 2; }
    if (mode && mode !== arg.slice(2)) { console.error('Choose either --apply or --dry-run'); return 2; }
    mode = arg.slice(2);
  }
  mode ||= 'dry-run';
  const entry = snapshot(env);
  const {plugin_root,stable_root,host} = entry;
  let status = stableStatus(plugin_root,stable_root,host);
  const actions = new Map([
    ['missing','create stable plugin root'], ['broken','replace broken stable plugin link'],
    ['mismatch','replace stale stable plugin link'], ['invalid-target','manual review required: plugin target failed validation'],
    ['invalid','manual review required: stable path is not an Octopus link or shim']
  ]);
  const action = actions.get(status) || 'none';
  let result = status.startsWith('invalid') ? 'blocked' : 'ready';
  if (mode === 'apply' && result === 'ready') {
    try {
      ensureStablePluginRoot(plugin_root, stable_root);
      status = stableStatus(plugin_root,stable_root,host);
      if (record(entry, env.OCTOPUS_INSTALL_STATE_FILE || path.join(homeDir(env), '.claude-octopus/install-state.json'))) result = 'state-write-failed';
    } catch { result = 'failed'; }
  }
  if (args.includes('--json')) console.log(JSON.stringify({schema:1,mode,plugin_root,stable_root,status,action,result}));
  else console.log(`Claude Octopus repair (${mode})\n  plugin root: ${plugin_root}\n  stable root: ${stable_root}\n  status: ${status}\n  action: ${action}\n  result: ${result}`);
  return result === 'ready' ? 0 : 1;
}

/** @param {string[]} args @param {NodeJS.ProcessEnv} [env] */
export function cacheCheck(args, env = process.env) {
  for (const arg of args) {
    if (['-h','--help'].includes(arg)) { console.log('Usage: cache-check.sh [--json]'); return 0; }
    if (!['json','--json'].includes(arg)) { console.error('Unknown cache-check option: ' + arg); return 2; }
  }
  const checks = [];
  function add(host, version, role, status, root, detail) { checks.push({host,version,role,status,root,detail}); }
  for (const [host,cache,active] of [
    ['claude',env.OCTOPUS_CLAUDE_CACHE_DIR || path.join(homeDir(env), '.claude/plugins/cache/nyldn-plugins/octo'), env.CLAUDE_PLUGIN_ROOT],
    ['codex',env.OCTOPUS_CODEX_CACHE_DIR || path.join(codexHome(env), 'plugins/cache/nyldn-plugins/claude-octopus'), env.CODEX_PLUGIN_ROOT]
  ]) {
    let seen = false;
    let versions = [];
    try {
      versions = fs.readdirSync(cache, {withFileTypes:true}).filter(e => e.isDirectory() && /^\d+\.\d+\.\d+$/.test(e.name)).map(e => e.name).sort((a,b) => a.localeCompare(b,'en',{numeric:true}));
      if (!versions.length) add(host,'','cache','info',cache,'cache directory has no versions');
    } catch { add(host,'','cache','info',cache,'cache directory is absent'); }
    for (const v of versions) {
      const dir = path.join(cache,v);
      let role = v === versions.at(-1) ? 'newest' : 'stale';
      if (active && canonicalRealpath(active) === canonicalRealpath(dir)) { role = 'active'; seen = true; }
      const detail = validateRoot(dir,host);
      add(host,v,role,detail === pass ? 'pass' : role === 'stale' ? 'warn' : 'fail',dir,detail);
    }
    if (active && !seen) {
      const detail = validateRoot(active,host);
      add(host,version(active),'active',detail === pass ? 'pass' : 'fail',active,detail + '; active root is outside the host cache');
    }
  }
  const {host,plugin_root,stable_root} = snapshot(env);
  const detail = validateRoot(plugin_root,host);
  add(host,version(plugin_root),'loaded',detail === pass ? 'pass' : 'fail',plugin_root,detail);
  const status = stableStatus(plugin_root,stable_root,host);
  if (['ok','shim'].includes(status)) add(host,version(stable_root),'stable','pass',stable_root,'stable root resolves to the loaded plugin');
  else add(host,'','stable',status === 'missing' ? 'info' : 'fail',stable_root,'stable root is ' + (status === 'missing' ? 'absent' : status));
  const failures = checks.filter(c => c.status === 'fail').length;
  if (args.length) console.log(JSON.stringify({schema:1,failures,checks}));
  else {
    console.log('Claude Octopus plugin cache check');
    for (const c of checks) console.log('  ' + [c.host,c.version,c.role,c.status,c.detail].join('\t'));
  }
  return failures ? 1 : 0;
}

/** @param {NodeJS.ProcessEnv} env */
function desktopCaches(env) {
  const home = homeDir(env);
  return [path.join(home, 'Library/Application Support/Claude'),
    ...(env.LOCALAPPDATA ? [path.join(env.LOCALAPPDATA, 'Claude')] : []),
    path.join(env.XDG_DATA_HOME || path.join(home,'.local/share'), 'Claude')];
}

/** @param {string} dir */
function directories(dir) {
  try { return fs.readdirSync(dir,{withFileTypes:true}).filter(e => e.isDirectory()).map(e => path.join(dir,e.name)); }
  catch { return []; }
}

/** @param {NodeJS.ProcessEnv} [env] */
export function discoverPluginRoot(env = process.env) {
  const cache = path.join(homeDir(env),'.claude/plugins/cache/nyldn-plugins/octo');
  const [latest] = directories(cache).sort((a,b) => fs.statSync(b).mtimeMs - fs.statSync(a).mtimeMs);
  if (latest && isValidPluginRoot(latest)) return latest;
  let level = desktopCaches(env);
  for (let i = 0; i <= 6; i++) {
    for (const dir of level) {
      if (dir.split(path.sep).slice(-3,-1).join('/') === 'nyldn-plugins/octo' && isValidPluginRoot(dir)) return dir;
    }
    level = level.flatMap(directories);
  }
  return '';
}

/** @param {string} root @param {NodeJS.ProcessEnv} env */
function installedCache(root, env) {
  const home = homeDir(env);
  return [env.CLAUDE_CONFIG_DIR, path.join(home,'.claude'), codexHome(env), path.join(home,'.codex')]
    .filter(Boolean).some(dir => {
      const cache = path.join(dir,'plugins/cache/nyldn-plugins');
      return root.startsWith((canonicalRealpath(cache) || cache) + path.sep);
    }) || desktopCaches(env).some(dir => root.startsWith((canonicalRealpath(dir) || dir) + path.sep) &&
      root.split(path.sep).join('/').includes('/nyldn-plugins/octo/'));
}

/** @param {string} root */
function packageVersion(root) {
  try {
    return /^(\d+(?:\.\d+)*)(?:-([\da-z.-]+))?$/i.exec(JSON.parse(fs.readFileSync(path.join(root,'package.json'),'utf8')).version);
  } catch { return null; }
}

/** @param {string} candidate @param {string} current */
function canUpgrade(candidate, current) {
  const a = packageVersion(candidate), b = packageVersion(current);
  if (!a || !b) return false;
  const left = a[1].split('.').map(BigInt), right = b[1].split('.').map(BigInt);
  for (let i = 0; i < Math.max(left.length,right.length); i++) {
    const diff = (left[i] || 0n) - (right[i] || 0n);
    if (diff !== 0n) return diff > 0n;
  }
  return !a[2] || a[2] === b[2];
}

/** @param {string} root @param {string} stable @param {NodeJS.ProcessEnv} [env] */
export function selfHealStablePluginRoot(root, stable, env = process.env) {
  const candidate = canonicalRealpath(root) || discoverPluginRoot(env);
  checkDirectory(path.dirname(stable),true);
  const lock = stable + '.lock';
  for (let attempt = 0; ; attempt++) {
    try { fs.mkdirSync(lock); break; }
    catch (error) {
      if (error.code !== 'EEXIST') throw error;
      if (attempt >= 50) return;
      const stat = fs.lstatSync(lock,{throwIfNoEntry:false});
      if (stat?.isDirectory() && Date.now() - stat.mtimeMs > 120000) {
        try { fs.rmdirSync(lock); } catch {}
      } else Atomics.wait(new Int32Array(new SharedArrayBuffer(4)),0,0,100);
    }
  }
  try {
    const current = canonicalRealpath(stable);
    if (current && isValidPluginRoot(current) && current !== candidate &&
      (!installedCache(candidate,env) || (installedCache(current,env) && !canUpgrade(candidate,current)))) return;
    ensureStablePluginRoot(candidate,stable);
  } finally { fs.rmdirSync(lock); }
}

/** @param {string} stableName */
export function windowsShim(stableName) {
  if (!stableName || /[\\/:"<>|?*\x00-\x1f]/.test(stableName)) throw Error('Invalid stable directory name');
  const name = stableName.replaceAll('%','%%');
  return '@echo off\r\nsetlocal DisableDelayedExpansion\r\nnode "%~dp0' + name + '\\runtime\\cli.mjs" %*\r\nexit /b %ERRORLEVEL%\r\n';
}

/** @param {string} stable */
function ensureWindowsShim(stable) {
  const file = path.join(path.dirname(stable),'octopus.cmd');
  const content = windowsShim(path.basename(stable));
  try { fs.writeFileSync(file,content,{flag:'wx'}); }
  catch (error) {
    if (error.code !== 'EEXIST' || !fs.lstatSync(file).isFile() || fs.readFileSync(file,'utf8') !== content) throw error;
  }
}
