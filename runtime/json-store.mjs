// @ts-check
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import {randomUUID} from 'node:crypto';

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
 * @param {string} directory
 * @param {boolean} [create]
 * @param {string} [boundary]
 * @returns {string}
 */
export function checkDirectory(directory, create = false, boundary = '') {
  const dir = path.resolve(directory);
  if (boundary) {
    const base = fs.realpathSync(path.resolve(boundary));
    const resolvedDir = path.resolve(dir);
    const rel = path.relative(path.resolve(boundary), resolvedDir);
    if (rel.startsWith('..') || path.isAbsolute(rel)) {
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
  return fs.realpathSync(dir);
}

/** @param {string} target @param {boolean} [create] @param {string} [boundary] @returns {string} */
function checkPath(target, create = false, boundary = '') {
  const realParent = checkDirectory(path.dirname(target), create, boundary);
  const realTarget = path.join(realParent, path.basename(target));
  const stat = fs.lstatSync(realTarget, {throwIfNoEntry: false});
  if (stat && !stat.isFile()) throw Error('Unsafe JSON target: ' + target);
  return realTarget;
}

/** @param {string} file @param {{ boundary?: string }} [options] */
export function readJson(file, options = {}) {
  const target = checkPath(file, false, options.boundary || '');
  const fd = fs.openSync(target, fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW || 0));
  try {
    return JSON.parse(decoder.decode(fs.readFileSync(fd)), (_, value) =>
      value && typeof value === 'object' && !Array.isArray(value)
        ? Object.assign(Object.create(null), value) : value);
  } finally { fs.closeSync(fd); }
}

/** @param {string} lock */
function reclaim(lock) {
  const stat = fs.lstatSync(lock, {throwIfNoEntry: false});
  if (!stat) return;
  if (!stat.isDirectory()) throw Error('Unsafe lock: ' + lock);
  const prefix = 'owner-' + hostname + '-';
  try {
    for (const owner of fs.readdirSync(lock)) {
      if (!owner.startsWith(prefix)) continue;
      const pid = owner.slice(prefix.length);
      if (!/^[1-9][0-9]*$/.test(pid)) continue;
      try { process.kill(Number(pid), 0); }
      catch (error) {
        if (errorCode(error) !== 'ESRCH') continue;
        fs.rmdirSync(path.join(lock, owner));
        fs.rmdirSync(lock);
        return;
      }
    }
    if (Date.now() - stat.mtimeMs > 300000) fs.rmdirSync(lock);
  } catch (error) {
    const code = errorCode(error);
    if (!code || !['ENOENT', 'ENOTEMPTY', 'EEXIST'].includes(code)) throw error;
  }
}

/**
 * @param {string} file
 * @param {(previous: any) => any} change
 * @param {StoreIo} [io]
 * @param {{ boundary?: string }} [options]
 */
export function updateJson(file, change, io = fs, options = {}) {
  const boundary = options.boundary || '';
  const target = checkPath(file, true, boundary);
  const lock = target + '.lock';
  const owner = path.join(lock, 'owner-' + hostname + '-' + process.pid);
  for (let attempt = 0; ; attempt++) {
    try { fs.mkdirSync(lock, {mode: 0o700}); break; }
    catch (error) {
      if (errorCode(error) !== 'EEXIST') throw error;
      if (attempt >= 100) throw Object.assign(Error('JSON store is locked'), {exitCode: 6});
      reclaim(lock);
      Atomics.wait(pause, 0, 0, 20);
    }
  }
  let owned = false;
  let temp = '';
  try {
    fs.mkdirSync(owner);
    owned = true;
    let previous;
    try { previous = readJson(target, options); }
    catch (error) { if (errorCode(error) !== 'ENOENT') throw error; }
    const bytes = Buffer.from(JSON.stringify(change(previous)) + '\n');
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
      io.fsyncSync(fd);
    } finally { fs.closeSync(fd); }
    checkPath(file, false, boundary);
    fs.renameSync(temp, target);
    temp = '';
    if (process.platform !== 'win32') fs.chmodSync(target, 0o600);
  } finally {
    try { if (temp) fs.unlinkSync(temp); }
    finally {
      if (owned) fs.rmdirSync(owner);
      fs.rmdirSync(lock);
    }
  }
}
