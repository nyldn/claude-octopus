// @ts-check
import fs from 'node:fs';
import {spawnSync} from 'node:child_process';
import {fileURLToPath} from 'node:url';
import path from 'node:path';
import os from 'node:os';
import {createHash, randomUUID} from 'node:crypto';

const decoder = new TextDecoder('utf-8', {fatal: true});
const hostname = os.hostname().replace(/[^A-Za-z0-9._-]/g, '_');
const pause = new Int32Array(new SharedArrayBuffer(4));

/**
 * @typedef {{ writeSync: typeof fs.writeSync, fsyncSync: typeof fs.fsyncSync }} StoreIo
 */

/** @param {unknown} error @returns {string | undefined} */
function errorCode(error) {
  return error && typeof error === 'object' && 'code' in error
    ? /** @type {{ code?: string }} */ (error).code
    : undefined;
}

/**
 * Resolve a directory for reading/writing. When `boundary` is provided, every
 * component strictly beneath `boundary` must be a real directory (not a symlink).
 * Without `boundary`, symlinked ancestors such as `/home -> /var/home` or a
 * dotfile-managed `~/.claude-octopus` are followed cleanly, matching Bash.
 *
 * @param {string} dir
 * @param {boolean} [create]
 * @param {string} [boundary]
 * @returns {string}
 */
export function checkDirectory(dir, create = false, boundary = '') {
  if (boundary) {
    const base = fs.realpathSync.native(boundary);
    const rel = path.relative(boundary, dir);
    if (rel === '..' || rel.startsWith('..' + path.sep) || path.isAbsolute(rel)) {
      throw Error('Unsafe directory outside boundary: ' + dir);
    }
    let current = base;
    for (const component of rel.split(path.sep).filter(Boolean)) {
      current = path.join(current, component);
      if (create) {
        try { fs.mkdirSync(current, {mode: 0o700}); }
        catch (error) { if (errorCode(error) !== 'EEXIST') throw error; }
      }
      const stat = fs.lstatSync(current);
      if (!stat.isDirectory()) throw Error('Unsafe directory: ' + current);
    }
    return current;
  }
  if (create) {
    fs.mkdirSync(dir, {recursive: true, mode: 0o700});
  }
  const stat = fs.statSync(dir);
  if (!stat.isDirectory()) throw Error('Unsafe directory: ' + dir);
  return fs.realpathSync.native(dir);
}

/** @param {string} target @param {boolean} [create] @param {string} [boundary] @returns {string} */
function checkPath(target, create = false, boundary = '') {
  if (target.endsWith('/') || (process.platform === 'win32' && target.endsWith('\\'))) {
    throw Error('JSON target must name a file: ' + target);
  }
  const realParent = checkDirectory(path.dirname(target), create, boundary);
  const realTarget = path.join(realParent, path.basename(target));
  const stat = fs.lstatSync(realTarget, {throwIfNoEntry: false});
  if (stat && !stat.isFile()) throw Error('Unsafe JSON target: ' + target);
  return realTarget;
}

/** @param {string} file @param {{ boundary?: string, preserveNumbers?: boolean }} [options] */
export function readJson(file, options = {}) {
  const target = checkPath(file, false, options.boundary || '');
  const source = readText(target);
  return options.preserveNumbers ? parseWithNumberLiterals(source) : parseJson(source);
}

/** @param {string} target */
function readText(target) {
  const fd = fs.openSync(target, fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW || 0));
  try { return decoder.decode(fs.readFileSync(fd)); }
  finally { fs.closeSync(fd); }
}

/** @param {string} source */
function parseJson(source) {
  return JSON.parse(source, (_, value) =>
    value && typeof value === 'object' && !Array.isArray(value)
      ? {__proto__:null, ...value} : value);
}

// Node 20 JSON revivers cannot see numeric source tokens. Escape NUL-prefixed
// string values before using a single NUL to identify a preserved number.
const quotedValue = /"(?:\\.|[^"\\])*"(?:\s*:)?/g;
const jsonToken = /"(?:\\.|[^"\\])*"(?:\s*:)?|-?(?:0|[1-9]\d*)(?:\.\d+)?(?:[eE][+-]?\d+)?/g;

export class JsonNumber {
  /** @param {string} literal */
  constructor(literal) { this.literal = literal; }
}

/** @param {string} value */
function escapeLiteral(value) { return value.startsWith('\0') ? '\0' + value : value; }

/** @param {string} source */
export function parseWithNumberLiterals(source) {
  JSON.parse(source);
  const escaped = source.replace(jsonToken, token => {
    if (!token.startsWith('"')) return JSON.stringify('\0' + token);
    return token.endsWith(':') ? token : JSON.stringify(escapeLiteral(JSON.parse(token)));
  });
  return JSON.parse(escaped, (_, value) => {
    if (typeof value === 'string' && value.startsWith('\0')) {
      return value.startsWith('\0\0') ? value.slice(1) : new JsonNumber(value.slice(1));
    }
    return value && typeof value === 'object' && !Array.isArray(value)
      ? {__proto__:null, ...value} : value;
  });
}

/** @param {unknown} value @param {(literal: string) => string} [format] @param {number} [space] */
export function stringifyWithNumberLiterals(value, format = literal => literal, space) {
  const escaped = JSON.stringify(value, (_, entry) => {
    if (entry instanceof JsonNumber) return '\0' + entry.literal;
    return typeof entry === 'string' ? escapeLiteral(entry) : entry;
  }, space);
  return escaped.replace(quotedValue, token => {
    if (token.endsWith(':') || !token.startsWith('"\\u0000')) return token;
    const decoded = JSON.parse(token);
    return decoded.startsWith('\0\0') ? JSON.stringify(decoded.slice(1)) : format(decoded.slice(1));
  });
}

const ownerPrefix = 'owner-' + hostname + '-';
const publishReceiptLock = fileURLToPath(new URL('../scripts/helpers/publish-receipt-lock.py', import.meta.url));

/** @param {string} staging @param {string} destination @param {boolean} [exchange] */
export function publishPosixEntry(staging, destination, exchange = false) {
  const flags = exchange ? ['--exchange'] : [];
  const result = spawnSync('python3', [publishReceiptLock, ...flags, staging, destination], {encoding:'utf8'});
  if (!exchange && result.status === 75) return false;
  if (result.error || result.status !== 0) {
    const detail = result.error?.message || result.stderr?.trim() || result.status;
    throw Object.assign(Error('Cannot publish ' + destination + ': ' + detail),
      {code: result.status === 76 ? 'ENOTSUP' : errorCode(result.error)});
  }
  return true;
}

/** @param {string} lock */
function claimSidecarPrefix(lock) {
  const base = path.basename(lock);
  const key = base.length > 96
    ? createHash('sha256').update(base).digest('hex').slice(0, 24)
    : base;
  return '.' + key + '.claim-';
}

/** @param {string} lock @param {string} owner */
function claimSidecarPath(lock, owner) {
  return path.join(path.dirname(lock), claimSidecarPrefix(lock) + owner);
}

/**
 * Recover an interrupted Node fallback claim whose creator process died between
 * mkdir(lock) and mkdir(lock/owner). Requires an exact dev:ino match on a
 * regular sidecar file so ownerless Bash locks are never disturbed.
 * @param {string} lock @param {string} owner
 */
function recoverInterruptedFallbackClaim(lock, owner) {
  const parent = path.dirname(lock);
  const prefix = claimSidecarPrefix(lock) + ownerPrefix;
  let names;
  try { names = fs.readdirSync(parent); } catch { return false; }
  const lockStat = fs.lstatSync(lock, {bigint:true, throwIfNoEntry:false});
  if (!lockStat?.isDirectory()) return false;
  const expectedId = `${lockStat.dev}:${lockStat.ino}`;
  for (const name of names) {
    if (!name.startsWith(prefix)) continue;
    const pidPart = name.slice(prefix.length);
    const match = /^([1-9][0-9]*)(?:-[a-f0-9-]{36})?$/.exec(pidPart);
    if (!match) continue;
    try { process.kill(Number(match[1]), 0); continue; }
    catch (error) { if (errorCode(error) !== 'ESRCH') continue; }
    const sidecar = path.join(parent, name);
    let sidecarStat;
    try { sidecarStat = fs.lstatSync(sidecar); } catch { continue; }
    if (!sidecarStat.isFile()) continue;
    let recorded = '';
    try { recorded = fs.readFileSync(sidecar, 'utf8').trim(); } catch { continue; }
    if (recorded !== expectedId) {
      // Stale sidecar from an earlier lock instance; clean it without touching lock.
      try { fs.unlinkSync(sidecar); } catch {}
      continue;
    }
    // Rename atomically to a valid sidecar owned by this reclaimer's PID so
    // recovery evidence remains recognizable (and protected while alive) even
    // if this process exits before creating the owner marker inside lock.
    const reclaiming = claimSidecarPath(lock, owner);
    try { fs.renameSync(sidecar, reclaiming); }
    catch { continue; }
    let consumed = false;
    try {
      const current = fs.lstatSync(lock, {bigint:true, throwIfNoEntry:false});
      if (!current?.isDirectory() || current.dev !== lockStat.dev || current.ino !== lockStat.ino) {
        consumed = true;
        return false;
      }
      if (fs.readdirSync(lock).length !== 0) {
        consumed = true;
        return false;
      }
      fs.mkdirSync(path.join(lock, owner), {mode:0o700});
      consumed = true;
      return true;
    } catch {
      // Restore recovery evidence when owner creation fails (e.g. ENOSPC/EACCES).
      try { fs.renameSync(reclaiming, sidecar); } catch {}
      return false;
    } finally {
      if (consumed) {
        try { fs.unlinkSync(reclaiming); } catch {}
      }
    }
  }
  return false;
}

/** @param {string} lock @param {string} owner */
function takeOver(lock, owner) {
  try {
    if (!fs.lstatSync(lock).isDirectory()) throw Error('Unsafe lock: ' + lock);
    const entries = fs.readdirSync(lock);
    if (entries.length === 0) return recoverInterruptedFallbackClaim(lock, owner);
    if (entries.length !== 1 || !entries[0].startsWith(ownerPrefix)) return false;
    const stale = entries[0];
    const match = /^([1-9][0-9]*)(?:-[a-f0-9-]{36})?$/.exec(stale.slice(ownerPrefix.length));
    if (!match) return false;
    const marker = path.join(lock, stale);
    if (!fs.lstatSync(marker).isDirectory() || fs.readdirSync(marker).length) return false;
    try { process.kill(Number(match[1]), 0); return false; }
    catch (error) { if (errorCode(error) !== 'ESRCH') return false; }
    // Claim the exact dead owner's entry. Renaming the whole lock here could
    // steal a successor's lock if another reclaimer won while we were paused.
    fs.renameSync(marker, path.join(lock, owner));
    return true;
  } catch (error) {
    if (errorCode(error) === 'ENOENT') return false;
    throw error;
  }
}

/** @param {string} lock @param {string} owner @param {string[]} [cleanupPaths] */
function publishClaim(lock, owner, cleanupPaths) {
  const staging = fs.mkdtempSync(path.join(path.dirname(lock), '.octo-claim-'));
  let movedStaging = false;
  try {
    fs.mkdirSync(path.join(staging,owner),{mode:0o700});
    if (process.platform === 'win32') {
      // Windows refuses to replace a directory with a directory rename.
      try { fs.renameSync(staging,lock); movedStaging = true; }
      catch (error) {
        const code = errorCode(error);
        if (code === 'EEXIST') return false;
        const destination = fs.lstatSync(lock,{throwIfNoEntry:false});
        if (destination?.isDirectory()) return false;
        // The winning writer can retire its directory before this inspection.
        // Let the acquisition loop retry and keep a persistent denial visible.
        if (!destination && error instanceof Error && (code === 'EPERM' || code === 'ENOTEMPTY')) return error;
        throw error;
      }
      return true;
    }
    // The POSIX receipt path shares the existing lifecycle Python prerequisite.
    // Publish ownership and the lock directory atomically via exclusive rename
    // (RENAME_NOREPLACE / RENAME_EXCL). Never fall back to mkdir(lock), which
    // would leave an unrecoverable empty lock if interrupted before writing an
    // ownership marker (while live Bash writers can also briefly hold empty locks).
    try {
      const published = publishPosixEntry(staging, lock);
      if (published) movedStaging = true;
      return published;
    } catch (cause) {
      const detail = cause instanceof Error ? cause.message : String(cause);
      if (errorCode(cause) === 'ENOTSUP') {
        throw Object.assign(
          Error('Filesystem does not support atomic exclusive receipt locking for ' + lock + ': ' + detail, {cause}),
          {code: 'ENOTSUP', exitCode: 6},
        );
      }
      throw Object.assign(Error('Cannot publish the receipt lock: ' + detail, {cause}), {exitCode: 6});
    }
  } finally {
    if (!movedStaging) {
      try { fs.rmSync(staging,{recursive:true,force:true}); }
      catch {
        if (cleanupPaths) cleanupPaths.push(staging);
        else console.error('Lock claim staging directory could not be removed: ' + staging);
      }
    }
  }
}

/** @param {string} lock @param {string[]} [cleanupPaths] */
function acquire(lock, cleanupPaths) {
  // Match Bash _octo_lifecycle_lock's owner-<host>-<pid> name so both runtimes
  // can reclaim each other's crashed locks without stealing an in-progress lock.
  const owner = ownerPrefix + process.pid;
  const marker = path.join(lock, owner);
  for (let attempt = 0; ; attempt++) {
    let claimError;
    if (!fs.lstatSync(lock,{throwIfNoEntry:false})) {
      const publication = publishClaim(lock,owner,cleanupPaths);
      if (publication === true) return marker;
      claimError = publication || undefined;
    }
    if (takeOver(lock, owner)) return marker;
    // Existing Bash locks may still have an owner in the process of publishing.
    if (attempt >= 100) {
      if (claimError) throw claimError;
      throw Object.assign(Error('JSON store is locked: ' + lock), {exitCode: 6});
    }
    Atomics.wait(pause, 0, 0, 20);
  }
}

/** @param {string} lock @param {() => boolean} ownsLock */
function retireLock(lock, ownsLock) {
  if (!ownsLock()) return '';
  const retired = path.join(path.dirname(lock), '.octo-lock-' + process.pid + '-' + randomUUID());
  for (let attempt = 0; ; attempt++) {
    try {
      fs.renameSync(lock, retired);
      return retired;
    } catch (error) {
      // A contender may briefly hold a Windows directory handle while inspecting the owner.
      if (process.platform !== 'win32' || errorCode(error) !== 'EPERM' || attempt >= 20) throw error;
      Atomics.wait(pause, 0, 0, 20);
      if (!ownsLock()) throw error;
    }
  }
}

/**
 * @param {string} file
 * @param {(previous: any) => any} change
 * @param {StoreIo} [io]
 * @param {{ boundary?: string, preserveNumbers?: boolean, cleanupPaths?: string[] }} [options]
 */
export function updateJson(file, change, io = fs, options = {}) {
  const parse = options.preserveNumbers ? parseWithNumberLiterals : parseJson;
  const stringify = options.preserveNumbers ? stringifyWithNumberLiterals : JSON.stringify;
  replaceText(file, source => stringify(change(source === undefined ? undefined : parse(source))) + '\n',
    io, options.boundary || '', '.lock', options.cleanupPaths);
}

/**
 * Change one top-level setting without rounding unrelated numbers through JS.
 * Native Windows has no setup-state.py writer. Leave a migrated POSIX flock
 * file untouched and coordinate Windows writers under a separate name.
 * @param {string} file @param {string} key @param {string} value
 */
export function updateWindowsSetting(file, key, value) {
  replaceText(file, (source = '{}') => {
    const config = JSON.parse(source);
    if (!config || typeof config !== 'object' || Array.isArray(config)) throw Error('Invalid user configuration');
    const encoded = JSON.stringify(value);
    if (!Object.hasOwn(config, key)) {
      const comma = Object.keys(config).length ? ',' : '';
      return source.replace(/}\s*$/, () => comma + JSON.stringify(key) + ':' + encoded + '}\n');
    }

    // JSON.parse validated the syntax. Skip quoted strings and nested containers
    // while locating the requested value, including escaped property names.
    let depth = 0, start = -1, end = -1;
    for (const match of source.matchAll(/"(?:\\.|[^"\\])*"\s*:?|[{}\[\],]/g)) {
      const token = match[0];
      if (depth === 1 && token.endsWith(':') && JSON.parse(token.slice(0,-1)) === key) {
        if (start !== -1) throw Error('Duplicate setting: ' + key);
        start = match.index + token.length;
      }
      if (depth === 1 && start !== -1 && end === -1 && (token === ',' || token === '}')) end = match.index;
      if (token === '{' || token === '[') depth++;
      if (token === '}' || token === ']') depth--;
    }
    if (start < 0 || end <= start) throw Error('Unable to locate setting: ' + key);
    return source.slice(0,start) + encoded + source.slice(end);
  }, fs, '', '.node-lock');
}

/**
 * @param {string} file
 * @param {(source?: string) => string} change
 * @param {StoreIo} io
 * @param {string} boundary
 * @param {string} suffix
 * @param {string[]} [cleanupPaths]
 */
function replaceText(file, change, io, boundary, suffix, cleanupPaths) {
  const target = checkPath(file, true, boundary);
  const lock = target + suffix;
  let temp = '';
  let committed = false;
  const marker = acquire(lock, cleanupPaths);
  const claim = fs.lstatSync(marker, {bigint:true});
  function ownsLock() {
    const current = fs.lstatSync(marker, {bigint:true, throwIfNoEntry:false});
    return current?.dev === claim.dev && current.ino === claim.ino && fs.readdirSync(lock).length === 1;
  }
  let failure;
  try {
    let previous;
    if (checkPath(file, false, boundary) !== target) throw Error('JSON destination changed while locking');
    try { previous = readText(target); }
    catch (error) { if (errorCode(error) !== 'ENOENT') throw error; }
    const bytes = Buffer.from(change(previous));
    const candidate = path.join(path.dirname(target), '.octopus-' + randomUUID());
    const fd = fs.openSync(candidate, 'wx', 0o600);
    temp = candidate;
    try {
      let offset = 0;
      while (offset < bytes.length) {
        const written = io.writeSync(fd, bytes, offset, bytes.length - offset);
        if (!written) throw Error('Short JSON write');
        offset += written;
      }
      if (process.platform !== 'win32') fs.fchmodSync(fd, 0o600);
      io.fsyncSync(fd);
    } finally { fs.closeSync(fd); }
    for (let attempt = 0; ; attempt++) {
      if (checkPath(file, false, boundary) !== target) throw Error('JSON destination changed during write');
      if (!ownsLock()) throw Error('JSON lock ownership changed during write');
      try {
        fs.renameSync(temp, target);
        break;
      } catch (error) {
        // A Windows reader may briefly keep the destination open without delete sharing.
        if (process.platform !== 'win32' || errorCode(error) !== 'EPERM' || attempt >= 20) throw error;
        Atomics.wait(pause, 0, 0, 20);
        if (!ownsLock()) throw error;
      }
    }
    committed = true;
    temp = '';
    try {
      if (checkPath(file, false, boundary) === target) return;
    } catch {}
    throw Object.assign(Error('JSON committed at ' + target + ' but the configured destination changed'),
      {writtenPath:target, exitCode:5});
  } catch (error) {
    failure = error;
    throw error;
  } finally {
    try { if (temp) fs.unlinkSync(temp); }
    finally {
      let retired = '';
      try {
        retired = retireLock(lock, ownsLock);
      } catch (cause) {
        const release = Object.assign(Error('Cannot release JSON store lock: ' + lock, {cause}), {exitCode:6});
        const info = {lockReleaseError:release.message};
        if (!(failure instanceof Error)) {
          throw Object.assign(release,info,{committedPath:committed ? target : undefined});
        }
        Object.assign(failure,info);
        failure.cause ??= release;
      }
      try { if (retired) fs.rmSync(retired, {recursive:true, force:true}); }
      catch (error) {
        if (cleanupPaths) cleanupPaths.push(retired);
        else console.error('Retired JSON store lock could not be removed: ' + retired);
      }
    }
  }
}
