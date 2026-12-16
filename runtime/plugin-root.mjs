// @ts-check
import fs from 'node:fs';
import path from 'node:path';
import {canonicalRealpath, isValidPluginRoot} from './host-runtime.mjs';
import {childPath, linkDirectory, homeDir, codexHome} from './platform.mjs';
import {snapshot, record, receiptPath} from './install-state.mjs';
import {readManifestSource, version} from './config.mjs';

const pass = 'manifest, runtime, and typed references are valid';
/** @param {unknown} x */
function object(x) { return !!x && typeof x === 'object' && !Array.isArray(x); }
/** @param {unknown} x */
function text(x) { return typeof x === 'string' && x.length > 0 && !/[\x00-\x1f\x7f]/.test(x); }

/** @param {string} root @param {string} ref @param {string} kind */
function contained(root, ref, kind) {
  if (!text(ref) || /[:\\]/.test(ref) || path.isAbsolute(ref) || ref.split('/').includes('..')) return false;
  const requested = path.join(root, ref);
  let target = requested;
  try {
    for (let hops = 0; ; hops++) {
      target = path.join(fs.realpathSync.native(path.dirname(target)), path.basename(target));
      if (!(kind === 'directory' && target === root) && !target.startsWith(root + path.sep)) return false;
      if (!fs.lstatSync(target).isSymbolicLink()) break;
      if (hops >= 40) return false;
      const link = fs.readlinkSync(target);
      // Preserve ".." until the filesystem has followed any parent symlinks.
      target = path.isAbsolute(link) ? link : path.dirname(target) + path.sep + link;
    }
    const resolved = fs.realpathSync.native(requested);
    if (!(kind === 'directory' && resolved === root) && !resolved.startsWith(root + path.sep)) return false;
    const s = fs.statSync(resolved);
    if (kind === 'directory') return s.isDirectory();
    fs.accessSync(resolved, fs.constants.R_OK | (kind === 'executable' ? fs.constants.X_OK : 0));
    return s.isFile();
  } catch { return false; }
}

const windowsRuntimeFiles = ['cli.mjs','config.mjs','host-runtime.mjs','install-state.mjs','json-store.mjs','platform.mjs','plugin-root.mjs'];

/** @param {string} root */
function invalidWindowsRuntimeFile(root) {
  const missing = windowsRuntimeFiles.map(file => 'runtime/' + file).find(file => !contained(root,file,'file'));
  if (missing) return missing;

  // config.mjs imports this optional module when its path exists.
  const band = 'scripts/band-state.mjs';
  try {
    if (!fs.lstatSync(path.join(root,band), {throwIfNoEntry:false}) || contained(root,band,'file')) return;
  } catch {}
  return band;
}

/** @param {string} candidate @param {string} host @param {string} [platform] */
export function validateRoot(candidate, host, platform = process.platform) {
  const root = canonicalRealpath(candidate);
  if (!root || !fs.statSync(root).isDirectory()) return 'plugin root is missing or inaccessible';
  const manifest = host === 'codex' ? '.codex-plugin/plugin.json' : '.claude-plugin/plugin.json';
  if (!contained(root, manifest, 'file')) return 'manifest is missing, unreadable, or outside the plugin root';
  const invalid = 'manifest is invalid or has incorrectly typed references';
  let data;
  try { data = JSON.parse(readManifestSource(path.join(root, manifest))); } catch { return invalid; }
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
  if (platform === 'win32') {
    const missing = invalidWindowsRuntimeFile(root);
    if (missing) return missing + ' is missing, unreadable, or outside the plugin root';
  } else if (!contained(root, 'scripts/orchestrate.sh', 'executable')) {
    return 'scripts/orchestrate.sh is missing, not executable, or outside the plugin root';
  }
  for (const [ref, kind] of refs) if (!contained(root, ref, kind)) return 'manifest reference must be a contained ' + kind + ': ' + ref;
  return pass;
}

const shimScripts = ['scripts/orchestrate.sh','scripts/install-deps.sh','scripts/helpers/check-providers.sh',
  'scripts/helpers/workflow-result.sh','scripts/scheduler/octopus-scheduler.sh','scripts/state-manager.sh',
  'scripts/octo-state.sh','scripts/agent-registry.sh','scripts/reactions.sh','scripts/migrate-todos.sh',
  'scripts/claude-mem-bridge.sh'];

/** @param {string} source @param {'canonical' | 'bash32' | 'legacy'} [mode] */
function bashWrapper(source, mode = 'canonical') {
  if (/[\x00-\x1f\x7f]/.test(source)) throw Error('Unsupported wrapper path');
  // Bash 5 printf %q leaves embedded # and ~ alone, except ~ after : or =.
  // Bash 3.2 printf %q also leaves ~ unescaped after : or =.
  const escape = mode === 'legacy'
    ? /[^a-zA-Z0-9_./+=:@%-]/g
    : mode === 'bash32'
      ? /[^a-zA-Z0-9_./+=:@%#~\u0080-\uffff-]/g
      : /[^a-zA-Z0-9_./+=:@%#~\u0080-\uffff-]|(?<=[:=])~/g;
  const quoted = source.replace(escape, character => '\\' + character);
  return '#!/usr/bin/env bash\nexec ' + quoted + ' "$@"\n';
}

/** @param {string} stable @param {string} dst */
function shimDestination(stable, dst) {
  if (!fs.lstatSync(stable,{throwIfNoEntry:false})?.isDirectory()) return false;
  for (let parent = path.dirname(dst); parent !== stable; parent = path.dirname(parent)) {
    const stat = fs.lstatSync(parent,{throwIfNoEntry:false});
    if (stat && !stat.isDirectory()) return false;
  }
  const entry = fs.lstatSync(dst,{throwIfNoEntry:false});
  if (!entry) return undefined;
  return entry.isFile() ? fs.readFileSync(dst,'utf8') : false;
}

/** @param {string} stable @param {string} root @param {boolean} [apply] */
function inspectShims(stable, root, apply = false) {
  stable = fs.realpathSync.native(stable);
  if (!isValidPluginRoot(stable)) return 'invalid';
  const updates = [];
  let identical = false;
  for (const rel of shimScripts) {
    const dst = path.join(stable,rel), src = path.join(root,rel);
    let original;
    let actual;
    try {
      original = fs.statSync(src, {throwIfNoEntry: false});
      actual = fs.statSync(dst, {throwIfNoEntry: false});
    } catch (error) {
      // A broken shim should appear in the report as an invalid stable path.
      if (['ELOOP','ENOTDIR'].includes(errorCode(error) || '')) return 'invalid';
      throw error;
    }
    if (original && actual && original.dev === actual.dev && original.ino === actual.ino) {
      if (rel === shimScripts[0]) identical = true;
      continue;
    }
    const content = shimDestination(stable,dst);
    if (content === false) return 'invalid';
    if (content !== undefined) {
      const match = /^#!\/usr\/bin\/env bash\nexec (.+) "\$@"\n$/.exec(content);
      const source = match?.[1].replace(/\\(.)/g,'$1');
      if (!source?.startsWith('/') || !text(source) || !source.endsWith('/' + rel)) return 'invalid';
      const canonical = bashWrapper(source) === content;
      const bash32 = !canonical && bashWrapper(source, 'bash32') === content;
      if (!canonical && !bash32 && bashWrapper(source, 'legacy') !== content) return 'invalid';
      if ((canonical || bash32) && source === src && original?.isFile()) {
        try { fs.accessSync(dst, fs.constants.X_OK); continue; }
        catch (error) { if (errorCode(error) !== 'EACCES') throw error; }
      }
    }
    if (original?.isFile()) updates.push({src,dst,content});
    else if (content !== undefined) return 'mismatch';
  }
  if (updates.length && !apply) return 'mismatch';
  for (const {src,dst,content} of updates) {
    if (shimDestination(stable,dst) !== content) return 'invalid';
    fs.mkdirSync(path.dirname(dst),{recursive:true});
    const tmp = fs.mkdtempSync(path.join(path.dirname(dst),'.octo-shim.'));
    try {
      const script = path.join(tmp,'script');
      fs.writeFileSync(script,bashWrapper(src),{mode:0o755,flag:'wx'});
      fs.chmodSync(script,0o755);
      if (shimDestination(stable,dst) !== content) return 'invalid';
      if (content === undefined) fs.linkSync(script,dst);
      else fs.renameSync(script,dst);
    } finally { fs.rmSync(tmp,{recursive:true,force:true}); }
  }
  return identical ? 'ok' : 'shim';
}

/** @param {string} root @param {string} stable @param {string} host @param {string} [platform] */
export function stableStatus(root, stable, host, platform = process.platform) {
  if (validateRoot(root, host, platform) !== pass) return 'invalid-target';
  let launcher = 'ok';
  if (platform === 'win32') {
    try { launcher = prepareWindowsShim(stable).status; }
    catch { return 'invalid-launcher'; }
  }
  let stat;
  try { stat = fs.lstatSync(stable, {throwIfNoEntry:false}); }
  catch (error) {
    if (errorCode(error) === 'ENOTDIR') return 'missing';
    throw error;
  }
  if (!stat) return 'missing';
  let real = '';
  try { real = fs.realpathSync.native(stable); }
  catch (error) {
    if (!['ENOENT','ENOTDIR','ELOOP'].includes(errorCode(error) || '')) throw error;
  }
  if (real === canonicalRealpath(root)) return launcher;
  if (stat.isSymbolicLink()) return real ? 'mismatch' : 'broken';
  return platform !== 'win32' && stat.isDirectory() ? inspectShims(stable,root) : 'invalid';
}

/** @param {unknown} error @returns {string | undefined} */
function errorCode(error) {
  return error && typeof error === 'object' && 'code' in error
    ? /** @type {{ code?: string }} */ (error).code
    : undefined;
}

/** @param {fs.BigIntStats | undefined} actual @param {fs.BigIntStats} expected */
function sameEntry(actual, expected) {
  return actual?.dev === expected.dev && actual.ino === expected.ino;
}

/** @param {string} directory @param {string[]} entries @param {string[]} cleanupPaths */
function removeRepairStage(directory, entries, cleanupPaths) {
  try {
    for (const entry of entries) {
      try { fs.unlinkSync(path.join(directory,entry)); }
      catch (error) { if (errorCode(error) !== 'ENOENT') throw error; }
    }
    fs.rmdirSync(directory);
  } catch (error) {
    if (errorCode(error) !== 'ENOENT') cleanupPaths.push(directory);
  }
}

/** @param {string} root @param {string} stable @param {string} [platform] @param {string[]} [cleanupPaths] */
export function ensureStablePluginRoot(root, stable, platform = process.platform, cleanupPaths = []) {
  const target = canonicalRealpath(root);
  if (!isValidPluginRoot(target, platform)) throw Error('Invalid plugin target');
  if (platform === 'win32') {
    const missing = invalidWindowsRuntimeFile(target);
    if (missing) throw Error('Missing or unsafe Windows runtime file: ' + missing);
  }
  // Let the OS follow symlinks before interpreting a subsequent '..'.
  const parent = path.dirname(stable);
  fs.mkdirSync(parent, {recursive:true, mode:0o700});
  const realParent = fs.realpathSync.native(parent);
  const stablePath = path.join(realParent, path.basename(stable));
  const publishShim = platform === 'win32' ? prepareWindowsShim(stablePath).publish : undefined;
  let currentTarget = '';
  try { currentTarget = fs.realpathSync.native(stablePath); } catch {}
  if (target === currentTarget) {
    publishShim?.(cleanupPaths);
    return cleanupPaths;
  }
  const current = fs.lstatSync(stablePath, {bigint:true,throwIfNoEntry:false});
  if (current?.isDirectory() && platform !== 'win32' && ['ok','shim'].includes(inspectShims(stablePath,target,true))) return cleanupPaths;
  if (current && !current.isSymbolicLink()) throw Error('Unowned stable path');
  if (!current && platform !== 'win32') {
    // Creating the symlink directly preserves an entry that appears during repair.
    linkDirectory(target,stablePath,platform);
    return cleanupPaths;
  }
  const staging = fs.mkdtempSync(path.join(realParent, '.octo-link.'));
  let keepBackup = false;
  try {
    const link = path.join(staging, 'link');
    linkDirectory(target, link, platform);
    if (platform !== 'win32') {
      fs.renameSync(link,stablePath);
      return cleanupPaths;
    }
    const publishedLink = fs.lstatSync(link,{bigint:true});
    const previous = current ? path.join(staging,'previous') : '';
    let moved = false;
    let published = false;
    try {
      if (current) {
        const entry = fs.lstatSync(stablePath,{bigint:true,throwIfNoEntry:false});
        if (!entry?.isSymbolicLink() || !sameEntry(entry,current)) throw Error('Stable path changed during repair');
        fs.renameSync(stablePath,previous);
        moved = true;
        const captured = fs.lstatSync(previous,{bigint:true,throwIfNoEntry:false});
        if (!captured?.isSymbolicLink() || !sameEntry(captured,current)) throw Error('A different stable path entry was moved');
      }
      fs.renameSync(link,stablePath);
      published = true;
      publishShim?.(cleanupPaths);
    } catch (error) {
      let recoveryPath = moved ? previous : '';
      try {
        if (published) {
          const entry = fs.lstatSync(stablePath,{bigint:true,throwIfNoEntry:false});
          if (entry) {
            if (!entry.isSymbolicLink() || !sameEntry(entry,publishedLink)) throw Error('Stable junction changed');
            fs.renameSync(stablePath,link);
            // The path can change between the identity check and the move.
            // Preserve a successor junction rather than treating it as ours.
            recoveryPath = link;
            const captured = fs.lstatSync(link,{bigint:true,throwIfNoEntry:false});
            if (!captured?.isSymbolicLink() || !sameEntry(captured,publishedLink)) {
              if (fs.lstatSync(stablePath,{throwIfNoEntry:false})) throw Error('Stable path was replaced during rollback');
              fs.renameSync(link,stablePath);
              recoveryPath = moved ? previous : '';
              throw Error('Preserved a different stable path entry during rollback');
            }
            recoveryPath = moved ? previous : '';
          }
        }
        if (moved) {
          if (fs.lstatSync(stablePath,{throwIfNoEntry:false})) throw Error('Stable path was replaced during rollback');
          fs.renameSync(previous,stablePath);
        }
      } catch (rollbackError) {
        if (!recoveryPath) throw rollbackError;
        keepBackup = true;
        throw Object.assign(Error('Repair backup retained at ' + recoveryPath), {recoveryPath});
      }
      throw error;
    }
    return cleanupPaths;
  } finally {
    // A moved entry may be an unrelated directory. Unlink only leaf entries.
    if (!keepBackup) removeRepairStage(staging,['link','previous'],cleanupPaths);
  }
}

/** @param {string[]} args @param {NodeJS.ProcessEnv} [env] @param {string} [platform] */
export function repair(args, env = process.env, platform = process.platform) {
  let mode = '';
  for (const arg of args) {
    if (arg === '--json') continue;
    if (['--help','-h'].includes(arg)) { console.log('Usage: repair.sh [--dry-run|--apply] [--json]'); return 0; }
    if (!['--apply','--dry-run'].includes(arg)) { console.error('Unknown repair option: ' + arg); return 2; }
    if (mode && mode !== arg.slice(2)) { console.error('Choose either --apply or --dry-run'); return 2; }
    mode = arg.slice(2);
  }
  mode ||= 'dry-run';
  const {plugin_root,stable_root,host} = snapshot(env);
  let status = stableStatus(plugin_root,stable_root,host,platform);
  const actions = new Map([
    ['missing','create stable plugin root'], ['broken','replace broken stable plugin link'],
    ['mismatch','replace stale stable plugin link'], ['invalid-target','manual review required: plugin target failed validation'],
    ['launcher-missing','create missing Windows launcher'], ['launcher-mismatch','refresh Windows launcher'],
    ['invalid-launcher','manual review required: invalid Windows launcher or stable directory name'],
    ['invalid','manual review required: stable path is not an Octopus link or shim']
  ]);
  const action = actions.get(status) || 'none';
  let recovery_path;
  /** @type {string[]} */
  const cleanupPaths = [];
  let result = status.startsWith('invalid') ? 'blocked' : 'ready';
  if (mode === 'apply' && result === 'ready') {
    try {
      ensureStablePluginRoot(plugin_root, stable_root, platform, cleanupPaths);
      status = stableStatus(plugin_root,stable_root,host,platform);
      if (!['ok','shim'].includes(status)) result = 'failed';
      else {
        const entry = snapshot(env);
        if (entry.plugin_root !== plugin_root || entry.stable_root !== stable_root || entry.host !== host) result = 'failed';
        else if (record(entry, receiptPath(env))) result = 'state-write-failed';
      }
    } catch (error) {
      result = 'failed';
      if (error instanceof Error && 'recoveryPath' in error) recovery_path = error.recoveryPath;
    }
  }
  const cleanup_paths = cleanupPaths.length ? cleanupPaths : undefined;
  if (args.includes('--json')) console.log(JSON.stringify({schema:1,mode,plugin_root,stable_root,status,action,result,recovery_path,cleanup_paths}));
  else console.log(`Claude Octopus repair (${mode})\n  plugin root: ${plugin_root}\n  stable root: ${stable_root}\n  status: ${status}\n  action: ${action}\n  result: ${result}`);
  if (!args.includes('--json')) {
    if (recovery_path) console.error('Repair backup retained at ' + recovery_path);
    if (cleanup_paths) console.error('Repair staging could not be removed: ' + cleanup_paths.join(', '));
  }
  return result === 'ready' ? 0 : 1;
}

/** @param {string[]} args @param {NodeJS.ProcessEnv} [env] */
export function cacheCheck(args, env = process.env) {
  for (const arg of args) {
    if (['-h','--help'].includes(arg)) { console.log('Usage: cache-check.sh [--json]'); return 0; }
    if (!['json','--json'].includes(arg)) { console.error('Unknown cache-check option: ' + arg); return 2; }
  }
  /** @type {Array<{host: string, version: string, role: string, status: string, root: string, detail: string}>} */
  const checks = [];
  /** @param {string} host @param {string} version @param {string} role @param {string} status @param {string} root @param {string} detail */
  function add(host, version, role, status, root, detail) { checks.push({host,version,role,status,root,detail}); }
  /** @type {Array<[string, string, string | undefined]>} */
  const cacheSpecs = [
    ['claude',env.OCTOPUS_CLAUDE_CACHE_DIR || childPath(homeDir(env), '.claude/plugins/cache/nyldn-plugins/octo'), env.CLAUDE_PLUGIN_ROOT],
    ['codex',env.OCTOPUS_CODEX_CACHE_DIR || childPath(codexHome(env), 'plugins/cache/nyldn-plugins/claude-octopus'), env.CODEX_PLUGIN_ROOT]
  ];
  for (const [host,cache,active] of cacheSpecs) {
    const directory = canonicalRealpath(cache);
    let seen = false;
    /** @type {string[]} */
    let versions = [];
    try {
      versions = fs.readdirSync(directory, {withFileTypes:true}).filter(e => e.isDirectory() && /^\d+\.\d+\.\d+$/.test(e.name)).map(e => e.name).sort((a,b) => a.localeCompare(b,'en',{numeric:true}));
      if (!versions.length) add(host,'','cache','info',cache,'cache directory has no versions');
    } catch { add(host,'','cache','info',cache,'cache directory is absent'); }
    for (const v of versions) {
      const dir = path.join(directory,v);
      let role = v === versions.at(-1) ? 'newest' : 'stale';
      if (active && canonicalRealpath(active) === canonicalRealpath(dir)) { role = 'active'; seen = true; }
      const detail = validateRoot(dir,host);
      add(host,v,role,detail === pass ? 'pass' : role === 'stale' ? 'warn' : 'fail',cache + '/' + v,detail);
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

/** @param {string} stableName */
export function windowsShim(stableName) {
  // cmd.exe decodes batch literals using the active code page. The parent
  // comes from %~dp0, but the embedded basename must be printable ASCII.
  if (!stableName || /[\\/:"<>|?*]|[^\x20-\x7e]|[. ]$/.test(stableName)) throw Error('Invalid stable directory name');
  const name = stableName.replaceAll('%','%%');
  return '@echo off\r\nsetlocal DisableDelayedExpansion\r\nset "ERRORLEVEL="\r\nnode "%~dp0' + name + '\\runtime\\cli.mjs" %*\r\nexit /b %ERRORLEVEL%\r\n';
}

/** @param {string} stable */
function prepareWindowsShim(stable) {
  const stableName = path.basename(stable);
  if (stableName.toLowerCase() === 'octopus.cmd') throw Error('Stable path collides with Windows launcher');
  const parent = path.dirname(stable);
  const file = path.join(parent,'octopus.cmd');
  const content = windowsShim(stableName);
  const existing = fs.lstatSync(file, {bigint:true,throwIfNoEntry:false});
  /** @type {string | undefined} */
  let previous;
  if (existing) {
    if (!existing.isFile()) throw Error('Unowned Windows launcher');
    previous = fs.readFileSync(file,'utf8');
    if (previous === content) return {status:'ok', publish:undefined};
    const name = /node "%~dp0([^\\\r\n]+)\\runtime\\cli\.mjs"/.exec(previous)?.[1];
    if (!name) throw Error('Unowned Windows launcher');
    const expected = windowsShim(name.replaceAll('%%','%'));
    if (previous !== expected && previous !== expected.replace('set "ERRORLEVEL="\r\n','')) {
      throw Error('Unowned Windows launcher');
    }
  }
  /** @param {string[]} cleanupPaths */
  function publish(cleanupPaths) {
    const tmp = fs.mkdtempSync(path.join(parent,'.octo-cmd.'));
    try {
      const staged = path.join(tmp,'octopus.cmd');
      fs.writeFileSync(staged, content, {flag:'wx'});
      if (existing) {
        const current = fs.lstatSync(file,{bigint:true,throwIfNoEntry:false});
        if (!current?.isFile() || !sameEntry(current,existing) || fs.readFileSync(file,'utf8') !== previous) {
          throw Error('Windows launcher changed during repair');
        }
        fs.renameSync(staged,file);
      } else fs.linkSync(staged,file);
    } finally { removeRepairStage(tmp,['octopus.cmd'],cleanupPaths); }
  }
  return {status:existing ? 'launcher-mismatch' : 'launcher-missing', publish};
}
