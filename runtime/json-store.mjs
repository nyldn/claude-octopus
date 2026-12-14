// @ts-check
import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import {randomUUID} from 'node:crypto';

const decoder = new TextDecoder('utf-8', {fatal: true});
const hostname = os.hostname().replace(/[^A-Za-z0-9._-]/g, '_');
const pause = new Int32Array(new SharedArrayBuffer(4));

/** @param {string} directory @param {boolean} [create] */
export function checkDirectory(directory, create = false) {
  const dir = path.resolve(directory);
  const root = path.parse(dir).root;
  let current = root;
  for (const component of dir.slice(root.length).split(path.sep).filter(Boolean)) {
    current = path.join(current, component);
    if (create) {
      try { fs.mkdirSync(current, {mode: 0o700}); }
      catch (error) { if (error.code !== 'EEXIST') throw error; }
    }
    const stat = fs.lstatSync(current);
    // Darwin exposes these system-owned ancestors through /private.
    if (process.platform === 'darwin' && ['/var','/tmp'].includes(current) &&
        stat.isSymbolicLink() && stat.uid === 0 && fs.realpathSync(current) === '/private' + current) continue;
    if (!stat.isDirectory()) throw Error('Unsafe directory: ' + current);
  }
}

/** @param {string} target @param {boolean} [create] */
function checkPath(target, create = false) {
  checkDirectory(path.dirname(target), create);
  const stat = fs.lstatSync(target, {throwIfNoEntry: false});
  if (stat && !stat.isFile()) throw Error('Unsafe JSON target: ' + target);
}

/** @param {string} file */
export function readJson(file) {
  checkPath(file);
  const fd = fs.openSync(file, fs.constants.O_RDONLY | (fs.constants.O_NOFOLLOW || 0));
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
        if (error.code !== 'ESRCH') continue;
        fs.rmdirSync(path.join(lock, owner));
        fs.rmdirSync(lock);
        return;
      }
    }
    if (Date.now() - stat.mtimeMs > 300000) fs.rmdirSync(lock);
  } catch (error) {
    if (!['ENOENT', 'ENOTEMPTY', 'EEXIST'].includes(error.code)) throw error;
  }
}

/** @param {string} file @param {(previous: any) => any} change @param {Pick<typeof fs,'writeSync'|'fsyncSync'>} [io] */
export function updateJson(file, change, io = fs) {
  checkPath(file, true);
  const lock = file + '.lock';
  const owner = path.join(lock, 'owner-' + hostname + '-' + process.pid);
  for (let attempt = 0; ; attempt++) {
    try { fs.mkdirSync(lock, {mode: 0o700}); break; }
    catch (error) {
      if (error.code !== 'EEXIST') throw error;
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
    try { previous = readJson(file); } catch (error) { if (error.code !== 'ENOENT') throw error; }
    const bytes = Buffer.from(JSON.stringify(change(previous)) + '\n');
    const candidate = path.join(path.dirname(file), '.octopus-' + randomUUID());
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
    checkPath(file);
    fs.renameSync(temp, file);
    temp = '';
    if (process.platform !== 'win32') fs.chmodSync(file, 0o600);
  } finally {
    try { if (temp) fs.unlinkSync(temp); }
    finally {
      if (owned) fs.rmdirSync(owner);
      fs.rmdirSync(lock);
    }
  }
}
