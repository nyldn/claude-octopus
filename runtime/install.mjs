// @ts-check
import crypto from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';
import {fileURLToPath} from 'node:url';
import {canonicalRealpath, contained, installedRoot, resolvePluginRoot} from './host-runtime.mjs';
import {childPath, codexHome, homeDir, isWindows, linkDirectory, resolveStateDir} from './platform.mjs';
import {version as readPluginVersion} from './config.mjs';
import {ensureStablePluginRoot, stableStatus, validateRootResult} from './plugin-root.mjs';
import {record, snapshot} from './install-state.mjs';

export const PACKAGE_NAME = '@nyldn/octopus';
// Not on the npm registry. Quoted because zsh expands the *; semver:* picks the newest release tag.
export const INSTALL_SPEC = '"github:nyldn/claude-octopus#semver:*"';
export const SUPPORTED_HOSTS = Object.freeze(['claude', 'codex', 'cursor', 'factory', 'opencode']);
export const VALID_HOST_OPTIONS = Object.freeze(['auto', 'all', ...SUPPORTED_HOSTS]);
export const HOST_REQUIRED_MANIFESTS = Object.freeze({
  claude: '.claude-plugin/plugin.json',
  codex: '.codex-plugin/plugin.json',
  cursor: '.cursor-plugin/plugin.json',
  factory: 'adapters/factory/.factory-plugin/plugin.json',
  opencode: 'opencode.json',
});
export const STARTER_HOOK_FREE_MANIFEST_REL = 'config/starter-hook-free-manifest.json';
export const STARTER_SUPPORT_DIRS = Object.freeze(['scripts', 'runtime', 'config']);
export const STARTER_LINK_DIRS = Object.freeze(['commands', 'skills', 'scripts', 'runtime', 'config']);

/**
 * @typedef {'claude' | 'codex' | 'cursor' | 'factory' | 'opencode'} SupportedHost
 * @typedef {'auto' | 'all' | SupportedHost} HostOption
 * @typedef {{
 *   host?: string,
 *   hookFree?: boolean,
 *   allowEphemeral?: boolean,
 *   dryRun?: boolean,
 *   apply?: boolean,
 *   json?: boolean,
 *   env?: NodeJS.ProcessEnv,
 *   platform?: string,
 *   pluginRoot?: string,
 * }} InstallOptions
 * @typedef {{
 *   stdout?: (line: string) => void,
 *   stderr?: (line: string) => void,
 *   platform?: string,
 *   pluginRoot?: string,
 * }} CliIo
 */

const USAGE = [
  `Usage: npx ${INSTALL_SPEC} install [options]`,
  '',
  'Zero-dependency installer and setup planner for Claude Octopus.',
  'Defaults to a safe preview (--dry-run); pass --apply to create/repair',
  'the stable plugin root and record host install-state metadata.',
  '',
  'Options:',
  '  --host <target>    Target host: auto (default), claude, codex, cursor, factory, opencode, all',
  '  --hook-free        Materialize a zero-hook starter plugin directory from starter-hook-free-manifest.json',
  '  --allow-ephemeral  Allow --apply from an ephemeral npx/npm cache directory (not recommended)',
  '  --dry-run          Preview actions without modifying files (default)',
  '  --apply            Create/repair stable plugin root and record install-state receipt',
  '  --json             Emit structured JSON output for scripting',
  '  -h, --help         Show this help message',
].join('\n');

/** @param {string} target */
function dirExists(target) {
  if (!target) return false;
  try { return fs.statSync(target).isDirectory(); } catch { return false; }
}

/**
 * Normalize a filesystem path to forward-slash form for cross-platform prefix checks.
 * @param {string} value
 * @param {string} platform
 */
function normalizeComparablePath(value, platform) {
  const replaced = value.replaceAll('\\', '/').replace(/\/+$/, '');
  return isWindows(platform) ? replaced.toLowerCase() : replaced;
}

/**
 * Detect whether the resolved plugin root resides inside an ephemeral `npx` or
 * `npm_config_cache` directory that npm may purge later.
 *
 * @param {string} pluginRoot
 * @param {NodeJS.ProcessEnv} [env]
 * @param {string} [platform]
 * @returns {boolean}
 */
export function isEphemeralNpxRoot(pluginRoot, env = process.env, platform = process.platform) {
  if (!pluginRoot) return false;
  const candidates = [pluginRoot];
  const real = canonicalRealpath(pluginRoot);
  if (real && real !== pluginRoot) candidates.push(real);

  for (const candidate of candidates) {
    const norm = normalizeComparablePath(candidate, platform);
    if (/(?:^|\/)_npx(?:\/|$)/.test(norm)) return true;
  }

  const rawCache = env.npm_config_cache || env.NPM_CONFIG_CACHE || '';
  if (rawCache && rawCache.trim()) {
    const trimmedCache = rawCache.trim();
    const cacheCandidates = [trimmedCache];
    const resolvedCache = canonicalRealpath(trimmedCache) || path.resolve(trimmedCache);
    if (resolvedCache && !cacheCandidates.includes(resolvedCache)) cacheCandidates.push(resolvedCache);

    for (const candidate of candidates) {
      const normRoot = normalizeComparablePath(candidate, platform);
      for (const cacheDir of cacheCandidates) {
        const normCache = normalizeComparablePath(cacheDir, platform);
        if (!normCache) continue;
        if (normRoot === normCache || normRoot.startsWith(normCache + '/')) return true;
      }
    }
  }

  return false;
}

/**
 * Dynamically read the Factory AI Droid marketplace selector (`<plugin>@<marketplace>`)
 * from `.factory-plugin/marketplace.json` and `adapters/factory/.factory-plugin/plugin.json`.
 * Falls back to `claude-octopus@nyldn-plugins` (never `claude-octopus@claude-octopus`).
 *
 * @param {string} root
 * @returns {string}
 */
export function resolveFactorySelector(root) {
  let marketplaceName = 'nyldn-plugins';
  let pluginName = 'claude-octopus';
  if (root) {
    try {
      const mp = JSON.parse(fs.readFileSync(path.join(root, '.factory-plugin', 'marketplace.json'), 'utf8'));
      if (mp && typeof mp.name === 'string' && mp.name.trim()) {
        marketplaceName = mp.name.trim();
      }
    } catch {}
    try {
      const plugin = JSON.parse(
        fs.readFileSync(path.join(root, 'adapters', 'factory', '.factory-plugin', 'plugin.json'), 'utf8'),
      );
      if (plugin && typeof plugin.name === 'string' && plugin.name.trim()) {
        pluginName = plugin.name.trim();
      }
    } catch {}
  }
  return `${pluginName}@${marketplaceName}`;
}

/** @param {string} bin @param {NodeJS.ProcessEnv} env @param {string} platform */
function hasBinaryOnPath(bin, env, platform) {
  const pathEnv = env.PATH || env.Path || '';
  if (!pathEnv) return false;
  const sep = isWindows(platform) ? ';' : ':';
  const extensions = isWindows(platform)
    ? (env.PATHEXT || '.COM;.EXE;.BAT;.CMD').split(';').filter(Boolean)
    : [''];
  for (const rawDir of pathEnv.split(sep)) {
    if (!rawDir) continue;
    for (const ext of extensions) {
      const candidate = path.join(rawDir, bin + ext);
      try {
        const stat = fs.statSync(candidate);
        if (!stat.isFile()) continue;
        if (isWindows(platform)) return true;
        fs.accessSync(candidate, fs.constants.X_OK);
        return true;
      } catch {}
    }
  }
  return false;
}

/**
 * Detect installed AI coding hosts without mutating any host state.
 * @param {NodeJS.ProcessEnv} [env]
 * @param {string} [platform]
 * @returns {SupportedHost[]}
 */
export function detectInstalledHosts(env = process.env, platform = process.platform) {
  const home = homeDir(env, platform);
  const xdgConfig = env.XDG_CONFIG_HOME || childPath(home, '.config', platform);
  /** @type {SupportedHost[]} */
  const detected = [];

  if (
    dirExists(env.CLAUDE_CONFIG_DIR || childPath(home, '.claude', platform)) ||
    Boolean(env.CLAUDE_PLUGIN_ROOT || env.CLAUDECODE || env.CLAUDE_CODE_ENTRYPOINT) ||
    hasBinaryOnPath('claude', env, platform)
  ) {
    detected.push('claude');
  }

  if (
    dirExists(codexHome(env, platform)) ||
    Boolean(env.CODEX_PLUGIN_ROOT || env.CODEX_SESSION_ID || env.CODEX_THREAD_ID) ||
    hasBinaryOnPath('codex', env, platform)
  ) {
    detected.push('codex');
  }

  if (
    dirExists(childPath(home, '.cursor', platform)) ||
    hasBinaryOnPath('cursor', env, platform)
  ) {
    detected.push('cursor');
  }

  if (
    dirExists(childPath(home, '.factory', platform)) ||
    Boolean(env.DROID_PLUGIN_ROOT) ||
    hasBinaryOnPath('droid', env, platform)
  ) {
    detected.push('factory');
  }

  if (
    dirExists(childPath(home, '.opencode', platform)) ||
    dirExists(childPath(xdgConfig, 'opencode', platform)) ||
    hasBinaryOnPath('opencode', env, platform)
  ) {
    detected.push('opencode');
  }

  return detected;
}

/**
 * Validate a plugin root for a specific target host, verifying both
 * `validateRootResult(root, host, platform)` and the host's required
 * manifest/adapter file.
 *
 * @param {string} root
 * @param {SupportedHost} host
 * @param {string} platform
 * @returns {{ host: SupportedHost, ok: boolean, manifest: string, detail: string }}
 */
export function validateHostTarget(root, host, platform = process.platform) {
  const manifestRel = HOST_REQUIRED_MANIFESTS[host];
  const realRoot = canonicalRealpath(root);
  if (!realRoot) {
    return {
      host,
      ok: false,
      manifest: manifestRel,
      detail: 'plugin root is missing or inaccessible',
    };
  }
  const rootResult = validateRootResult(realRoot, host, platform);
  if (!rootResult.ok) {
    return {
      host,
      ok: false,
      manifest: manifestRel,
      detail: rootResult.detail,
    };
  }
  if (!contained(realRoot, manifestRel, 'file')) {
    return {
      host,
      ok: false,
      manifest: manifestRel,
      detail: `required host manifest ${manifestRel} is missing, unreadable, or outside the plugin root`,
    };
  }
  try {
    const parsed = JSON.parse(fs.readFileSync(path.join(realRoot, manifestRel), 'utf8'));
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return {
        host,
        ok: false,
        manifest: manifestRel,
        detail: `required host manifest ${manifestRel} must be a JSON object`,
      };
    }
  } catch {
    return {
      host,
      ok: false,
      manifest: manifestRel,
      detail: `required host manifest ${manifestRel} is not valid JSON`,
    };
  }
  return {
    host,
    ok: true,
    manifest: manifestRel,
    detail: rootResult.detail,
  };
}

/** @param {string} root */
function readStarterHookFreeManifest(root) {
  const realRoot = canonicalRealpath(root) || root;
  const manifestPath = path.join(realRoot, STARTER_HOOK_FREE_MANIFEST_REL);
  if (!contained(realRoot, STARTER_HOOK_FREE_MANIFEST_REL, 'file')) {
    return {
      path: STARTER_HOOK_FREE_MANIFEST_REL,
      exists: fs.existsSync(manifestPath),
      valid: false,
      command_count: 0,
      skill_count: 0,
      hooks_count: -1,
      commands: [],
      skills: [],
    };
  }
  try {
    const parsed = JSON.parse(fs.readFileSync(manifestPath, 'utf8'));
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) {
      return {
        path: STARTER_HOOK_FREE_MANIFEST_REL,
        exists: true,
        valid: false,
        command_count: 0,
        skill_count: 0,
        hooks_count: -1,
        commands: [],
        skills: [],
      };
    }
    const commands = Array.isArray(parsed.commands)
      ? parsed.commands.filter(c => typeof c === 'string' && c.trim().length > 0)
      : [];
    const skills = Array.isArray(parsed.skills)
      ? parsed.skills.filter(s => typeof s === 'string' && s.trim().length > 0)
      : [];
    const hooksObj = parsed.hooks && typeof parsed.hooks === 'object' && !Array.isArray(parsed.hooks)
      ? parsed.hooks
      : null;
    const hooksCount = hooksObj ? Object.keys(hooksObj).length : -1;
    return {
      path: STARTER_HOOK_FREE_MANIFEST_REL,
      exists: true,
      valid: Boolean(hooksObj && hooksCount === 0 && commands.length > 0 && skills.length > 0),
      command_count: commands.length,
      skill_count: skills.length,
      hooks_count: hooksCount,
      commands,
      skills,
    };
  } catch {
    return {
      path: STARTER_HOOK_FREE_MANIFEST_REL,
      exists: true,
      valid: false,
      command_count: 0,
      skill_count: 0,
      hooks_count: -1,
      commands: [],
      skills: [],
    };
  }
}

/**
 * Normalize a manifest asset path (e.g. `./commands/setup.md`) and verify it
 * stays strictly one level under `expectedDir` with no path traversal.
 *
 * @param {string} rawRef
 * @param {'commands' | 'skills'} expectedDir
 * @returns {string}
 */
function normalizeStarterAssetRel(rawRef, expectedDir) {
  if (typeof rawRef !== 'string') return '';
  const trimmed = rawRef.trim().replace(/^\.\//, '').replace(/\/+$/, '');
  if (!trimmed || /[\x00-\x1f\x7f\\:]/.test(trimmed) || path.isAbsolute(trimmed)) return '';
  const parts = trimmed.split('/');
  if (parts.length !== 2 || parts[0] !== expectedDir || !parts[1] || parts[1] === '.' || parts[1] === '..') {
    return '';
  }
  if (expectedDir === 'commands' && !parts[1].endsWith('.md')) return '';
  return `${expectedDir}/${parts[1]}`;
}

/**
 * Enqueue `references/*.md` files inside a contained skill directory if present.
 *
 * @param {string} realRoot
 * @param {string} skillDirRel
 * @param {string[]} queue
 */
function enqueueSkillReferenceFiles(realRoot, skillDirRel, queue) {
  const refsRel = `${skillDirRel}/references`;
  if (!contained(realRoot, refsRel, 'directory')) return;
  let entries;
  try {
    entries = fs.readdirSync(path.join(realRoot, refsRel)).sort();
  } catch {
    return;
  }
  for (const name of entries) {
    if (!name.endsWith('.md')) continue;
    const fileRel = `${refsRel}/${name}`;
    if (contained(realRoot, fileRel, 'file')) {
      queue.push(fileRel);
    }
  }
}

/**
 * Transitively discover instruction assets referenced by starter commands and
 * skills (`.claude/skills/<name>/SKILL.md`, `skills/blocks/<file>.md`,
 * `skills/<name>/SKILL.md`, and `agents/personas/<file>.md`).
 *
 * @param {string} realRoot
 * @param {string[]} commandRels
 * @param {string[]} manifestSkillRels
 */
function discoverStarterTransitiveAssets(realRoot, commandRels, manifestSkillRels) {
  const allSkillRels = new Set(manifestSkillRels);
  /** @type {Set<string>} */
  const claudeSkillRels = new Set();
  let needsSkillsBlocks = false;
  let needsAgentsDir = false;
  /** @type {string[]} */
  const errors = [];
  const seenErrors = new Set();

  /** @param {string} msg */
  const addError = (msg) => {
    if (!seenErrors.has(msg)) {
      seenErrors.add(msg);
      errors.push(msg);
    }
  };

  /** @type {string[]} */
  const queue = [...commandRels];
  for (const skillRel of manifestSkillRels) {
    queue.push(`${skillRel}/SKILL.md`);
    enqueueSkillReferenceFiles(realRoot, skillRel, queue);
  }

  const visited = new Set();
  const CLAUDE_SKILL_RE = /(?:^|[\s`"'(/${}])\.claude\/skills\/([A-Za-z0-9][A-Za-z0-9._-]*)\/SKILL\.md(?=$|[\s`"'),.;:])/g;
  const SKILL_BLOCK_RE = /(?:^|[\s`"'(/${}])(?<!\.claude\/)skills\/blocks\/([A-Za-z0-9][A-Za-z0-9._-]*\.md)(?=$|[\s`"'),.;:])/g;
  const SKILL_RE = /(?:^|[\s`"'(/${}])(?<!\.claude\/)skills\/([A-Za-z0-9][A-Za-z0-9._-]*)\/SKILL\.md(?=$|[\s`"'),.;:])/g;
  const PERSONA_RE = /(?:^|[\s`"'(/${}])agents\/personas\/([A-Za-z0-9][A-Za-z0-9._-]*\.md)(?=$|[\s`"'),.;:])/g;

  while (queue.length > 0) {
    const fileRel = /** @type {string} */ (queue.shift());
    if (visited.has(fileRel)) continue;
    visited.add(fileRel);

    let text = '';
    try {
      text = fs.readFileSync(path.join(realRoot, fileRel), 'utf8');
    } catch {
      continue;
    }

    for (const match of text.matchAll(CLAUDE_SKILL_RE)) {
      const name = match[1];
      if (!name || name === '.' || name === '..') continue;
      const dirRel = `.claude/skills/${name}`;
      const skillFileRel = `${dirRel}/SKILL.md`;
      if (!contained(realRoot, dirRel, 'directory') || !contained(realRoot, skillFileRel, 'file')) {
        addError(`Missing or uncontained transitive Claude skill referenced by ${fileRel}: ${skillFileRel}`);
        continue;
      }
      if (!claudeSkillRels.has(dirRel)) {
        claudeSkillRels.add(dirRel);
        queue.push(skillFileRel);
        enqueueSkillReferenceFiles(realRoot, dirRel, queue);
      }
    }

    for (const match of text.matchAll(SKILL_BLOCK_RE)) {
      const blockFile = match[1];
      if (!blockFile || blockFile === '.' || blockFile === '..') continue;
      needsSkillsBlocks = true;
      const blockRel = `skills/blocks/${blockFile}`;
      if (!contained(realRoot, 'skills/blocks', 'directory') || !contained(realRoot, blockRel, 'file')) {
        addError(`Missing or uncontained transitive skill block referenced by ${fileRel}: ${blockRel}`);
        continue;
      }
      queue.push(blockRel);
    }

    for (const match of text.matchAll(SKILL_RE)) {
      const name = match[1];
      if (!name || name === 'blocks' || name === '.' || name === '..') continue;
      const dirRel = `skills/${name}`;
      const skillFileRel = `${dirRel}/SKILL.md`;
      if (!contained(realRoot, dirRel, 'directory') || !contained(realRoot, skillFileRel, 'file')) {
        addError(`Missing or uncontained transitive skill referenced by ${fileRel}: ${skillFileRel}`);
        continue;
      }
      if (!allSkillRels.has(dirRel)) {
        allSkillRels.add(dirRel);
        queue.push(skillFileRel);
        enqueueSkillReferenceFiles(realRoot, dirRel, queue);
      }
    }

    for (const match of text.matchAll(PERSONA_RE)) {
      const personaFile = match[1];
      if (!personaFile || personaFile === '.' || personaFile === '..') continue;
      needsAgentsDir = true;
      const personaRel = `agents/personas/${personaFile}`;
      if (!contained(realRoot, 'agents', 'directory') || !contained(realRoot, personaRel, 'file')) {
        addError(`Missing or uncontained transitive agent persona referenced by ${fileRel}: ${personaRel}`);
      }
    }
  }

  return {
    skillRels: [...allSkillRels],
    claudeSkillRels: [...claudeSkillRels],
    needsSkillsBlocks,
    needsAgentsDir,
    errors,
  };
}

/**
 * Prevalidate all source assets required to materialize the hook-free starter
 * directory before creating any staging directory or mutating disk state.
 *
 * @param {string} realRoot
 * @param {ReturnType<typeof readStarterHookFreeManifest>} manifestInfo
 */
function validateStarterSources(realRoot, manifestInfo) {
  /** @type {string[]} */
  const errors = [];
  /** @type {string[]} */
  const commandRels = [];
  /** @type {string[]} */
  const manifestSkillRels = [];
  const seenCommands = new Set();
  const seenSkills = new Set();

  if (!manifestInfo.valid) {
    errors.push(`${STARTER_HOOK_FREE_MANIFEST_REL} is missing or invalid (must be valid JSON with "hooks": {}, non-empty "commands", and non-empty "skills")`);
    return {
      ok: false,
      errors,
      commandRels,
      skillRels: manifestSkillRels,
      claudeSkillRels: /** @type {string[]} */ ([]),
      needsSkillsBlocks: false,
      needsAgentsDir: false,
    };
  }

  for (const rawCmd of manifestInfo.commands) {
    const rel = normalizeStarterAssetRel(rawCmd, 'commands');
    if (!rel) {
      errors.push(`Invalid starter command path in manifest: ${rawCmd}`);
      continue;
    }
    if (!contained(realRoot, rel, 'file')) {
      errors.push(`Missing or uncontained starter command file: ${rel}`);
      continue;
    }
    if (!seenCommands.has(rel)) {
      seenCommands.add(rel);
      commandRels.push(rel);
    }
  }

  for (const rawSkill of manifestInfo.skills) {
    const rel = normalizeStarterAssetRel(rawSkill, 'skills');
    if (!rel) {
      errors.push(`Invalid starter skill path in manifest: ${rawSkill}`);
      continue;
    }
    if (!contained(realRoot, rel, 'directory') || !contained(realRoot, `${rel}/SKILL.md`, 'file')) {
      errors.push(`Missing or uncontained starter skill directory: ${rel}`);
      continue;
    }
    if (!seenSkills.has(rel)) {
      seenSkills.add(rel);
      manifestSkillRels.push(rel);
    }
  }

  for (const dirName of STARTER_SUPPORT_DIRS) {
    if (!contained(realRoot, dirName, 'directory')) {
      errors.push(`Missing or uncontained starter support directory: ${dirName}/`);
    }
  }

  const transitive = discoverStarterTransitiveAssets(realRoot, commandRels, manifestSkillRels);
  errors.push(...transitive.errors);

  return {
    ok: errors.length === 0 && commandRels.length > 0 && manifestSkillRels.length > 0,
    errors,
    commandRels,
    skillRels: transitive.skillRels,
    claudeSkillRels: transitive.claudeSkillRels,
    needsSkillsBlocks: transitive.needsSkillsBlocks,
    needsAgentsDir: transitive.needsAgentsDir,
  };
}

/**
 * Prevalidate the destination `starterDir` for unowned or conflicting entries
 * before writing anything to disk.
 *
 * @param {string} starterDir
 * @param {ReturnType<typeof validateStarterSources>} sourceCheck
 * @param {string} platform
 */
function checkStarterDestinationConflicts(starterDir, sourceCheck, platform) {
  /** @type {string[]} */
  const errors = [];
  const starterStat = fs.lstatSync(starterDir, {throwIfNoEntry: false});
  if (!starterStat) return {ok: true, errors};
  if (!starterStat.isDirectory()) {
    errors.push(`Refusing to overwrite non-directory entry at ${starterDir}`);
    return {ok: false, errors};
  }

  const hooksEntry = path.join(starterDir, 'hooks');
  if (fs.lstatSync(hooksEntry, {throwIfNoEntry: false})) {
    errors.push(`Refusing to materialize hook-free starter: unexpected hooks entry exists at ${hooksEntry}`);
  }

  const supportDirs = sourceCheck.needsAgentsDir
    ? [...STARTER_SUPPORT_DIRS, 'agents']
    : [...STARTER_SUPPORT_DIRS];
  const allowedTopLevel = new Set(['.claude-plugin', 'commands', 'skills', ...supportDirs]);
  if (sourceCheck.claudeSkillRels.length > 0) {
    allowedTopLevel.add('.claude');
  }
  const allowedCommandNames = new Set(sourceCheck.commandRels.map(rel => path.posix.basename(rel)));
  const allowedSkillNames = new Set(sourceCheck.skillRels.map(rel => path.posix.basename(rel)));
  if (sourceCheck.needsSkillsBlocks) {
    allowedSkillNames.add('blocks');
  }
  const allowedClaudeSkillNames = new Set(sourceCheck.claudeSkillRels.map(rel => path.posix.basename(rel)));

  for (const name of fs.readdirSync(starterDir)) {
    if (name === 'hooks') continue;
    const entryPath = path.join(starterDir, name);
    if (!allowedTopLevel.has(name)) {
      errors.push(`Refusing to overwrite unexpected entry at ${entryPath}`);
      continue;
    }
    const stat = fs.lstatSync(entryPath);
    if (name === '.claude-plugin') {
      if (!stat.isDirectory()) {
        errors.push(`Refusing to overwrite non-directory entry at ${entryPath}`);
        continue;
      }
      for (const metaChild of fs.readdirSync(entryPath)) {
        const metaPath = path.join(entryPath, metaChild);
        const metaStat = fs.lstatSync(metaPath);
        if (metaChild !== 'plugin.json' || (!metaStat.isFile() && !metaStat.isSymbolicLink())) {
          errors.push(`Refusing to overwrite unexpected entry at ${metaPath}`);
        }
      }
    } else if (name === '.claude') {
      if (!stat.isDirectory()) {
        errors.push(`Refusing to overwrite non-directory entry at ${entryPath}`);
        continue;
      }
      for (const claudeChild of fs.readdirSync(entryPath)) {
        const claudeChildPath = path.join(entryPath, claudeChild);
        const claudeChildStat = fs.lstatSync(claudeChildPath);
        if (claudeChild !== 'skills' || !claudeChildStat.isDirectory()) {
          errors.push(`Refusing to overwrite unexpected entry at ${claudeChildPath}`);
          continue;
        }
        for (const skillName of fs.readdirSync(claudeChildPath)) {
          const skillPath = path.join(claudeChildPath, skillName);
          const skillStat = fs.lstatSync(skillPath);
          if (!skillStat.isSymbolicLink() || !allowedClaudeSkillNames.has(skillName)) {
            errors.push(`Refusing to overwrite unowned entry at ${skillPath}`);
          }
        }
      }
    } else if (supportDirs.includes(name)) {
      if (!stat.isSymbolicLink()) {
        errors.push(`Refusing to overwrite non-symlink entry at ${entryPath}`);
      }
    } else if (name === 'commands') {
      if (stat.isSymbolicLink()) continue;
      if (!stat.isDirectory()) {
        errors.push(`Refusing to overwrite non-directory entry at ${entryPath}`);
        continue;
      }
      for (const cmdName of fs.readdirSync(entryPath)) {
        const cmdPath = path.join(entryPath, cmdName);
        const cmdStat = fs.lstatSync(cmdPath);
        const isManagedWinFile = isWindows(platform) && cmdStat.isFile() && allowedCommandNames.has(cmdName);
        if (!cmdStat.isSymbolicLink() && !isManagedWinFile) {
          errors.push(`Refusing to overwrite unowned entry at ${cmdPath}`);
        } else if (!allowedCommandNames.has(cmdName)) {
          errors.push(`Refusing to overwrite unowned entry at ${cmdPath}`);
        }
      }
    } else if (name === 'skills') {
      if (stat.isSymbolicLink()) continue;
      if (!stat.isDirectory()) {
        errors.push(`Refusing to overwrite non-directory entry at ${entryPath}`);
        continue;
      }
      for (const skillName of fs.readdirSync(entryPath)) {
        const skillPath = path.join(entryPath, skillName);
        const skillStat = fs.lstatSync(skillPath);
        if (!skillStat.isSymbolicLink() || !allowedSkillNames.has(skillName)) {
          errors.push(`Refusing to overwrite unowned entry at ${skillPath}`);
        }
      }
    }
  }

  return {ok: errors.length === 0, errors};
}

/** @param {unknown} error @returns {string | undefined} */
function fsErrorCode(error) {
  return error && typeof error === 'object' && 'code' in error
    ? /** @type {{ code?: string }} */ (error).code
    : undefined;
}

/**
 * Link a single starter command file into the staging directory.
 * Uses a symlink everywhere; on Windows without Developer Mode privileges,
 * falls back to a hard link and finally a file copy.
 *
 * @param {string} realSrc
 * @param {string} dst
 * @param {string} platform
 */
function linkStarterFile(realSrc, dst, platform) {
  try {
    fs.symlinkSync(realSrc, dst, 'file');
    return;
  } catch (error) {
    const code = fsErrorCode(error);
    if (!isWindows(platform) || !['EPERM', 'EACCES', 'ENOTSUP', 'ENOSYS'].includes(code || '')) {
      throw error;
    }
  }
  try {
    fs.linkSync(realSrc, dst);
  } catch (error) {
    const code = fsErrorCode(error);
    if (!['EXDEV', 'EPERM', 'EACCES', 'ENOTSUP', 'ENOSYS'].includes(code || '')) {
      throw error;
    }
    fs.copyFileSync(realSrc, dst);
  }
}

/**
 * Atomically materialize a lean, self-contained hook-free starter plugin
 * directory at `starterDir`:
 *   - Prevalidates all required source assets and destination conflicts BEFORE
 *     writing anything.
 *   - Builds the complete starter inside a sibling temporary staging directory
 *     (`.starter-hook-free.staging-<pid>-<rand>`), linking ONLY the listed core
 *     command files into `commands/` and ONLY the listed starter skills into
 *     `skills/`, plus `scripts/`, `runtime/`, `config/`, and
 *     `.claude-plugin/plugin.json` copied from `config/starter-hook-free-manifest.json`
 *     (zero `hooks/`).
 *   - Validates the staged directory, then atomically swaps it into place,
 *     retaining/restoring any previous starter on swap failure.
 *
 * @param {string} pluginRoot
 * @param {string} starterDir
 * @param {string} platform
 * @param {string[]} [cleanupPaths]
 */
function materializeHookFreeStarter(pluginRoot, starterDir, platform, cleanupPaths = []) {
  const realRoot = canonicalRealpath(pluginRoot) || pluginRoot;
  const manifestInfo = readStarterHookFreeManifest(realRoot);
  const sourceCheck = validateStarterSources(realRoot, manifestInfo);
  if (!sourceCheck.ok) {
    throw Error(`Cannot materialize hook-free starter: ${sourceCheck.errors.join('; ')}`);
  }

  const destCheck = checkStarterDestinationConflicts(starterDir, sourceCheck, platform);
  if (!destCheck.ok) {
    throw Error(destCheck.errors.join('; '));
  }

  const parentDir = path.dirname(starterDir);
  fs.mkdirSync(parentDir, {recursive: true, mode: 0o700});
  const realParent = canonicalRealpath(parentDir) || parentDir;
  const targetStarterDir = path.join(realParent, path.basename(starterDir));

  const rand = crypto.randomBytes(6).toString('hex');
  const stagingDir = path.join(realParent, `.starter-hook-free.staging-${process.pid}-${rand}`);
  fs.mkdirSync(stagingDir, {mode: 0o700});

  let stagingMoved = false;
  let backupDir = '';
  let backupMoved = false;

  try {
    const pluginMetaDir = path.join(stagingDir, '.claude-plugin');
    fs.mkdirSync(pluginMetaDir, {recursive: true});
    const manifestSrc = path.join(realRoot, STARTER_HOOK_FREE_MANIFEST_REL);
    const manifestDst = path.join(pluginMetaDir, 'plugin.json');
    fs.copyFileSync(manifestSrc, manifestDst);

    const stagedCommandsDir = path.join(stagingDir, 'commands');
    fs.mkdirSync(stagedCommandsDir, {recursive: true});
    for (const cmdRel of sourceCheck.commandRels) {
      const realSrc = canonicalRealpath(path.join(realRoot, cmdRel));
      if (!realSrc) throw Error(`Starter command file disappeared during staging: ${cmdRel}`);
      linkStarterFile(realSrc, path.join(stagedCommandsDir, path.posix.basename(cmdRel)), platform);
    }

    const stagedSkillsDir = path.join(stagingDir, 'skills');
    fs.mkdirSync(stagedSkillsDir, {recursive: true});
    for (const skillRel of sourceCheck.skillRels) {
      const realSrc = canonicalRealpath(path.join(realRoot, skillRel));
      if (!realSrc) throw Error(`Starter skill directory disappeared during staging: ${skillRel}`);
      linkDirectory(realSrc, path.join(stagedSkillsDir, path.posix.basename(skillRel)), platform);
    }
    if (sourceCheck.needsSkillsBlocks) {
      const realBlocksSrc = canonicalRealpath(path.join(realRoot, 'skills', 'blocks'));
      if (!realBlocksSrc) throw Error('Starter skill blocks directory disappeared during staging: skills/blocks');
      linkDirectory(realBlocksSrc, path.join(stagedSkillsDir, 'blocks'), platform);
    }

    if (sourceCheck.claudeSkillRels.length > 0) {
      const stagedClaudeSkillsDir = path.join(stagingDir, '.claude', 'skills');
      fs.mkdirSync(stagedClaudeSkillsDir, {recursive: true});
      for (const claudeSkillRel of sourceCheck.claudeSkillRels) {
        const realSrc = canonicalRealpath(path.join(realRoot, claudeSkillRel));
        if (!realSrc) throw Error(`Starter Claude skill directory disappeared during staging: ${claudeSkillRel}`);
        linkDirectory(realSrc, path.join(stagedClaudeSkillsDir, path.posix.basename(claudeSkillRel)), platform);
      }
    }

    const supportDirs = sourceCheck.needsAgentsDir
      ? [...STARTER_SUPPORT_DIRS, 'agents']
      : [...STARTER_SUPPORT_DIRS];
    for (const dirName of supportDirs) {
      const realSrc = canonicalRealpath(path.join(realRoot, dirName));
      if (!realSrc) throw Error(`Starter support directory disappeared during staging: ${dirName}`);
      linkDirectory(realSrc, path.join(stagingDir, dirName), platform);
    }

    // Validate the complete staged starter before swapping into place.
    const written = JSON.parse(fs.readFileSync(manifestDst, 'utf8'));
    if (!written || typeof written !== 'object' || !written.hooks || typeof written.hooks !== 'object' ||
        Array.isArray(written.hooks) || Object.keys(written.hooks).length !== 0) {
      throw Error(`Staged starter manifest at ${manifestDst} does not declare "hooks": {}`);
    }
    const stagedHooks = path.join(stagingDir, 'hooks');
    if (fs.lstatSync(stagedHooks, {throwIfNoEntry: false})) {
      throw Error(`Staged hook-free starter unexpectedly contains hooks/: ${stagedHooks}`);
    }
    const stagedCmdEntries = fs.readdirSync(stagedCommandsDir);
    if (stagedCmdEntries.length !== sourceCheck.commandRels.length) {
      throw Error(`Staged commands/ count mismatch: expected ${sourceCheck.commandRels.length}, found ${stagedCmdEntries.length}`);
    }
    for (const cmdRel of sourceCheck.commandRels) {
      if (!fs.statSync(path.join(stagedCommandsDir, path.posix.basename(cmdRel))).isFile()) {
        throw Error(`Staged starter command is not readable: ${cmdRel}`);
      }
    }
    const expectedSkillsCount = sourceCheck.skillRels.length + (sourceCheck.needsSkillsBlocks ? 1 : 0);
    const stagedSkillEntries = fs.readdirSync(stagedSkillsDir);
    if (stagedSkillEntries.length !== expectedSkillsCount) {
      throw Error(`Staged skills/ count mismatch: expected ${expectedSkillsCount}, found ${stagedSkillEntries.length}`);
    }
    for (const skillRel of sourceCheck.skillRels) {
      const skillName = path.posix.basename(skillRel);
      if (!fs.statSync(path.join(stagedSkillsDir, skillName, 'SKILL.md')).isFile()) {
        throw Error(`Staged starter skill is missing SKILL.md: ${skillRel}`);
      }
    }
    if (sourceCheck.needsSkillsBlocks) {
      if (canonicalRealpath(path.join(stagedSkillsDir, 'blocks')) !== canonicalRealpath(path.join(realRoot, 'skills', 'blocks'))) {
        throw Error('Staged starter skills/blocks does not resolve to source');
      }
    }
    if (sourceCheck.claudeSkillRels.length > 0) {
      const stagedClaudeSkillsDir = path.join(stagingDir, '.claude', 'skills');
      const stagedClaudeEntries = fs.readdirSync(stagedClaudeSkillsDir);
      if (stagedClaudeEntries.length !== sourceCheck.claudeSkillRels.length) {
        throw Error(`Staged .claude/skills/ count mismatch: expected ${sourceCheck.claudeSkillRels.length}, found ${stagedClaudeEntries.length}`);
      }
      for (const claudeSkillRel of sourceCheck.claudeSkillRels) {
        const skillName = path.posix.basename(claudeSkillRel);
        if (!fs.statSync(path.join(stagedClaudeSkillsDir, skillName, 'SKILL.md')).isFile()) {
          throw Error(`Staged starter Claude skill is missing SKILL.md: ${claudeSkillRel}`);
        }
      }
    }
    for (const dirName of supportDirs) {
      if (canonicalRealpath(path.join(stagingDir, dirName)) !== canonicalRealpath(path.join(realRoot, dirName))) {
        throw Error(`Staged starter support directory does not resolve to source: ${dirName}`);
      }
    }

    // Re-check destination conflicts right before swapping.
    const finalDestCheck = checkStarterDestinationConflicts(targetStarterDir, sourceCheck, platform);
    if (!finalDestCheck.ok) {
      throw Error(finalDestCheck.errors.join('; '));
    }

    const existingTarget = fs.lstatSync(targetStarterDir, {throwIfNoEntry: false});
    if (!existingTarget) {
      fs.renameSync(stagingDir, targetStarterDir);
      stagingMoved = true;
    } else {
      backupDir = path.join(realParent, `.starter-hook-free.backup-${process.pid}-${crypto.randomBytes(6).toString('hex')}`);
      fs.renameSync(targetStarterDir, backupDir);
      backupMoved = true;
      try {
        fs.renameSync(stagingDir, targetStarterDir);
        stagingMoved = true;
      } catch (swapError) {
        try {
          if (!fs.lstatSync(targetStarterDir, {throwIfNoEntry: false})) {
            fs.renameSync(backupDir, targetStarterDir);
            backupMoved = false;
          }
        } catch (restoreError) {
          throw Object.assign(
            Error(`Failed to swap hook-free starter and restore previous copy (backup retained at ${backupDir}): ${restoreError instanceof Error ? restoreError.message : String(restoreError)}`, {cause: swapError}),
            {recoveryPath: backupDir},
          );
        }
        throw swapError;
      }
      try {
        fs.rmSync(backupDir, {recursive: true, force: true});
        backupMoved = false;
      } catch {
        cleanupPaths.push(backupDir);
      }
    }
  } finally {
    if (!stagingMoved) {
      try { fs.rmSync(stagingDir, {recursive: true, force: true}); }
      catch { cleanupPaths.push(stagingDir); }
    }
    if (backupMoved && !stagingMoved) {
      try {
        if (!fs.lstatSync(targetStarterDir, {throwIfNoEntry: false})) {
          fs.renameSync(backupDir, targetStarterDir);
        }
      } catch {
        cleanupPaths.push(backupDir);
      }
    }
  }
}

/**
 * Build host-specific installation instructions.
 * @param {SupportedHost} host
 * @param {{ detected: boolean, hookFree: boolean, stableRoot: string, starterDir: string, factorySelector: string }} context
 */
function buildHostPlan(host, {detected, hookFree, stableRoot, starterDir, factorySelector}) {
  switch (host) {
    case 'claude':
      return {
        host,
        name: 'Claude Code',
        detected,
        hook_free: hookFree,
        manifest: hookFree ? STARTER_HOOK_FREE_MANIFEST_REL : '.claude-plugin/plugin.json',
        ...(hookFree ? {starter_dir: starterDir} : {}),
        commands: hookFree
          ? [
              `# Hook-free starter directory (manifest: ${STARTER_HOOK_FREE_MANIFEST_REL}, hooks: {})`,
              `claude --plugin-dir "${starterDir}"`,
              '/octo:setup',
            ]
          : [
              'claude plugin marketplace add https://github.com/nyldn/plugins.git',
              'claude plugin install octo@nyldn-plugins',
              '/octo:setup',
            ],
        notes: hookFree
          ? 'Uses the materialized zero-hook starter directory with no hooks/ directory attached.'
          : 'Dormant by default; commands remain explicit-only under /octo:*.',
      };
    case 'codex':
      return {
        host,
        name: 'Codex CLI',
        detected,
        hook_free: true,
        manifest: '.codex-plugin/plugin.json',
        commands: [
          'codex plugin marketplace add https://github.com/nyldn/plugins.git',
          'codex plugin add claude-octopus@nyldn-plugins',
        ],
        notes: 'Ships zero bundled hooks with dedicated codex-skills/ and explicit invocation.',
      };
    case 'cursor':
      return {
        host,
        name: 'Cursor',
        detected,
        hook_free: true,
        manifest: '.cursor-plugin/plugin.json',
        commands: [
          `# Load ${stableRoot} as a local Cursor plugin or install from Cursor Marketplace`,
          '/octo-setup',
        ],
        notes: 'Native hook-free Cursor plugin loading portable-skills/ and /octo-* commands.',
      };
    case 'factory':
      return {
        host,
        name: 'Factory AI Droid',
        detected,
        hook_free: true,
        manifest: 'adapters/factory/.factory-plugin/plugin.json',
        commands: [
          'droid plugin marketplace add https://github.com/nyldn/claude-octopus.git',
          `droid plugin install ${factorySelector}`,
          '/octo-setup',
        ],
        notes: 'Lightweight zero-hook Droid adapter that resolves the stable ~/.claude-octopus/plugin runtime.',
      };
    case 'opencode':
      return {
        host,
        name: 'OpenCode',
        detected,
        hook_free: true,
        manifest: 'opencode.json',
        commands: [
          'octopus adapt opencode --user',
          'octopus doctor --host opencode',
        ],
        notes: 'Zero-hook OpenCode/Kilo adapter merging portable/OCTOPUS.md and portable-skills/.',
      };
  }
}

/**
 * Execute the zero-dependency Octopus installer / setup planner.
 * Never mutates external files unless `options.apply === true` (and `dryRun !== true`).
 *
 * @param {InstallOptions} [options]
 */
export function runInstall(options = {}) {
  const env = options.env || process.env;
  const platform = options.platform || process.platform;
  const requestedHost = options.host ?? 'auto';
  const hookFree = Boolean(options.hookFree);
  const allowEphemeral = Boolean(options.allowEphemeral);

  if (options.apply && options.dryRun) {
    return {
      schema: 1,
      package: PACKAGE_NAME,
      version: '',
      mode: 'dry-run',
      requested_host: requestedHost,
      detected_hosts: [],
      selected_hosts: [],
      hook_free: hookFree,
      starter_manifest: null,
      starter_dir: null,
      starter_materialized: false,
      plugin_root: '',
      stable_root: '',
      receipt_file: '',
      stable_status_before: '',
      stable_status_after: '',
      applied: false,
      recorded_hosts: [],
      hosts: [],
      next_steps: [],
      warnings: [],
      error: 'Choose either --apply or --dry-run',
      exitCode: 2,
    };
  }

  if (typeof requestedHost !== 'string' || !VALID_HOST_OPTIONS.includes(requestedHost)) {
    return {
      schema: 1,
      package: PACKAGE_NAME,
      version: '',
      mode: options.apply ? 'apply' : 'dry-run',
      requested_host: String(requestedHost),
      detected_hosts: [],
      selected_hosts: [],
      hook_free: hookFree,
      starter_manifest: null,
      starter_dir: null,
      starter_materialized: false,
      plugin_root: '',
      stable_root: '',
      receipt_file: '',
      stable_status_before: '',
      stable_status_after: '',
      applied: false,
      recorded_hosts: [],
      hosts: [],
      next_steps: [],
      warnings: [],
      error: `Unknown host: ${requestedHost}. Expected one of: ${VALID_HOST_OPTIONS.join(', ')}`,
      exitCode: 2,
    };
  }

  const mode = options.apply ? 'apply' : 'dry-run';
  const candidateRoot = options.pluginRoot || resolvePluginRoot(installedRoot, env) || installedRoot;
  const pluginRoot = canonicalRealpath(candidateRoot) || candidateRoot;
  const pluginVersion = readPluginVersion(pluginRoot);
  const stateDir = resolveStateDir(env, platform);
  const stableRoot = env.OCTOPUS_STABLE_PLUGIN_ROOT || childPath(homeDir(env, platform), '.claude-octopus/plugin', platform);
  const receiptFile = env.OCTOPUS_INSTALL_STATE_FILE || childPath(homeDir(env, platform), '.claude-octopus/install-state.json', platform);
  const starterDir = childPath(stateDir, 'starter-hook-free', platform);
  const factorySelector = resolveFactorySelector(pluginRoot);

  const detectedHosts = detectInstalledHosts(env, platform);
  /** @type {SupportedHost[]} */
  let selectedHosts;
  /** @type {string[]} */
  const warnings = [];
  if (requestedHost === 'all') {
    selectedHosts = [...SUPPORTED_HOSTS];
  } else if (requestedHost === 'auto') {
    if (detectedHosts.length > 0) {
      selectedHosts = [...detectedHosts];
    } else {
      selectedHosts = ['claude'];
      warnings.push('No supported host installation detected automatically; defaulting guidance to claude.');
    }
  } else {
    selectedHosts = [/** @type {SupportedHost} */ (requestedHost)];
  }

  const starterManifest = hookFree ? readStarterHookFreeManifest(pluginRoot) : null;
  const starterSourceCheck = hookFree && starterManifest
    ? validateStarterSources(pluginRoot, starterManifest)
    : null;
  const starterDestCheck = hookFree && starterSourceCheck?.ok
    ? checkStarterDestinationConflicts(starterDir, starterSourceCheck, platform)
    : null;
  const ephemeralRoot = isEphemeralNpxRoot(pluginRoot, env, platform);
  if (ephemeralRoot && mode === 'dry-run') {
    warnings.push(
      `Plugin root (${pluginRoot}) is inside an ephemeral npx/npm cache. ` +
      `Install persistently via \`npm install -g ${INSTALL_SPEC}\` or \`/plugin install octo@nyldn-plugins\` before running --apply (or pass --allow-ephemeral).`,
    );
  }
  if (mode === 'dry-run' && hookFree && starterDestCheck && !starterDestCheck.ok) {
    for (const conflict of starterDestCheck.errors) warnings.push(conflict);
  }

  // Validate EVERY selected host before any mutation.
  const hostValidations = selectedHosts.map(host => validateHostTarget(pluginRoot, host, platform));
  const failedHostValidations = hostValidations.filter(v => !v.ok);
  const allHostsValid = failedHostValidations.length === 0;

  let statusBefore = 'invalid-target';
  if (allHostsValid) {
    const primaryHost = selectedHosts[0] || 'claude';
    statusBefore = stableStatus(pluginRoot, stableRoot, primaryHost === 'codex' ? 'codex' : 'claude', platform);
    for (const host of selectedHosts) {
      const hostStatus = stableStatus(pluginRoot, stableRoot, host === 'codex' ? 'codex' : 'claude', platform);
      if (hostStatus.startsWith('invalid') || hostStatus === 'inaccessible') {
        statusBefore = hostStatus;
        break;
      }
    }
  }
  let statusAfter = statusBefore;
  let applied = false;
  let starterMaterialized = false;
  /** @type {string[]} */
  const recordedHosts = [];
  /** @type {string[]} */
  const cleanupPaths = [];
  /** @type {string | undefined} */
  let errorDetail;
  /** @type {'ready' | 'applied' | 'blocked' | 'failed'} */
  let result = !allHostsValid || statusBefore.startsWith('invalid') || statusBefore === 'inaccessible'
    ? 'blocked'
    : 'ready';
  let exitCode = result === 'blocked' ? 1 : 0;

  if (!allHostsValid) {
    result = 'blocked';
    exitCode = 1;
    errorDetail = `Plugin root failed validation for selected host(s): ${failedHostValidations.map(v => `${v.host} (${v.detail})`).join('; ')}`;
  } else if (hookFree && (!starterManifest || !starterManifest.valid || !starterSourceCheck?.ok)) {
    result = 'blocked';
    exitCode = 1;
    errorDetail = starterSourceCheck && starterSourceCheck.errors.length > 0
      ? `Cannot use --hook-free: ${starterSourceCheck.errors.join('; ')}`
      : `Cannot use --hook-free: ${STARTER_HOOK_FREE_MANIFEST_REL} is missing or invalid (must be valid JSON with "hooks": {}, non-empty "commands", and non-empty "skills").`;
  } else if (mode === 'apply' && ephemeralRoot && !allowEphemeral) {
    result = 'blocked';
    exitCode = 1;
    errorDetail =
      `Refusing to --apply from ephemeral npx/npm cache (${pluginRoot}): npm may purge this cache and break the stable plugin link. ` +
      `Install persistently via \`npm install -g ${INSTALL_SPEC}\` or \`/plugin install octo@nyldn-plugins\`, or pass --allow-ephemeral to override.`;
  } else if (mode === 'apply' && hookFree && starterDestCheck && !starterDestCheck.ok) {
    result = 'blocked';
    exitCode = 1;
    errorDetail = `Cannot materialize hook-free starter: ${starterDestCheck.errors.join('; ')}`;
  } else if (mode === 'apply') {
    if (ephemeralRoot && allowEphemeral) {
      warnings.push(`Proceeding with --allow-ephemeral from ephemeral cache root: ${pluginRoot}`);
    }
    if (result === 'blocked') {
      errorDetail = `Cannot apply install while stable plugin root status is "${statusBefore}" (${stableRoot}).`;
      exitCode = 1;
    } else {
      try {
        ensureStablePluginRoot(pluginRoot, stableRoot, platform, cleanupPaths);
        const primaryHost = selectedHosts[0] || 'claude';
        statusAfter = stableStatus(pluginRoot, stableRoot, primaryHost === 'codex' ? 'codex' : 'claude', platform);
        for (const host of selectedHosts) {
          const hostStatus = stableStatus(pluginRoot, stableRoot, host === 'codex' ? 'codex' : 'claude', platform);
          if (!['ok', 'shim'].includes(hostStatus)) {
            statusAfter = hostStatus;
            break;
          }
        }
        const repairedRoot = statusAfter === 'ok' ? stableRoot : pluginRoot;
        const postHostValidations = ['ok', 'shim'].includes(statusAfter)
          ? selectedHosts.map(host => validateHostTarget(repairedRoot, host, platform))
          : [];
        const failedPostValidations = postHostValidations.filter(v => !v.ok);
        if (!['ok', 'shim'].includes(statusAfter) || failedPostValidations.length > 0) {
          result = 'failed';
          errorDetail = failedPostValidations.length > 0
            ? `Stable plugin root verification failed after apply for host(s): ${failedPostValidations.map(v => `${v.host} (${v.detail})`).join('; ')}`
            : `Stable plugin root verification failed after apply (stable root status is ${statusAfter}).`;
          exitCode = 1;
        } else {
          const verifiedRoot = canonicalRealpath(repairedRoot) || pluginRoot;
          if (hookFree) {
            materializeHookFreeStarter(verifiedRoot, starterDir, platform, cleanupPaths);
            starterMaterialized = true;
          }
          const validatedHosts = postHostValidations.filter(v => v.ok).map(v => v.host);
          for (const host of validatedHosts) {
            /** @type {NodeJS.ProcessEnv} */
            const hostEnv = {
              ...env,
              OCTOPUS_HOST: host,
              CLAUDE_PLUGIN_ROOT: verifiedRoot,
              CODEX_PLUGIN_ROOT: verifiedRoot,
              OCTOPUS_PLUGIN_ROOT: verifiedRoot,
              PLUGIN_DIR: verifiedRoot,
              OCTOPUS_STABLE_PLUGIN_ROOT: stableRoot,
              OCTOPUS_INSTALL_STATE_FILE: receiptFile,
            };
            const entry = snapshot(hostEnv);
            /** @type {import('./install-state.mjs').ReceiptReport} */
            const report = {cleanupPaths};
            const rc = record(entry, receiptFile, report);
            if (report.writtenPath) {
              warnings.push(`Install state recorded at ${report.writtenPath} but the configured destination changed`);
            }
            if (report.committedPath) {
              warnings.push(`Install state recorded at ${report.committedPath}`);
            }
            if (rc !== 0) {
              result = 'failed';
              errorDetail = report.lockUnsupportedError || report.lockReleaseError ||
                `Failed to record install-state receipt for host "${host}" (rc=${rc}).`;
              exitCode = 1;
              break;
            }
            recordedHosts.push(host);
          }
          if (exitCode === 0) {
            applied = true;
            result = 'applied';
          }
        }
      } catch (error) {
        result = 'failed';
        errorDetail = error instanceof Error ? error.message : String(error);
        exitCode = 1;
      }
    }
  }

  const hosts = selectedHosts.map(host =>
    buildHostPlan(host, {
      detected: detectedHosts.includes(host),
      hookFree,
      stableRoot,
      starterDir,
      factorySelector,
    }),
  );

  const applyFlags = `--host ${requestedHost}${hookFree ? ' --hook-free' : ''} --apply`;
  const nextSteps = mode === 'apply'
    ? [
        'Run `octopus doctor installation` to verify the stable plugin root and install-state receipt.',
        'Run `/octo:setup` inside your host session to detect available AI providers.',
      ]
    : ephemeralRoot
      ? [
          `Install persistently and apply: \`npm install -g ${INSTALL_SPEC} && octopus install ${applyFlags} && octopus setup\``,
          'Follow the host-specific commands above to enable Octopus in your AI coding host.',
        ]
      : [
          `Apply from this persistent checkout: \`octopus install ${applyFlags} && octopus setup\` (or install globally first: \`npm install -g ${INSTALL_SPEC} && octopus install ${applyFlags} && octopus setup\`).`,
          'Follow the host-specific commands above to enable Octopus in your AI coding host.',
        ];

  return {
    schema: 1,
    package: PACKAGE_NAME,
    version: pluginVersion,
    mode,
    requested_host: requestedHost,
    detected_hosts: detectedHosts,
    selected_hosts: selectedHosts,
    host_validations: hostValidations,
    hook_free: hookFree,
    starter_manifest: starterManifest,
    starter_dir: hookFree ? starterDir : null,
    starter_materialized: starterMaterialized,
    plugin_root: pluginRoot,
    stable_root: stableRoot,
    receipt_file: receiptFile,
    stable_status_before: statusBefore,
    stable_status_after: statusAfter,
    applied,
    recorded_hosts: recordedHosts,
    cleanup_paths: cleanupPaths.length ? cleanupPaths : undefined,
    result,
    hosts,
    next_steps: nextSteps,
    warnings,
    ...(errorDetail ? {error: errorDetail} : {}),
    exitCode,
  };
}

/**
 * Parse CLI arguments for `install`.
 * @param {string[]} argv
 */
function parseInstallArgs(argv) {
  let host = 'auto';
  let hookFree = false;
  let allowEphemeral = false;
  let dryRun = false;
  let apply = false;
  let json = false;
  let help = false;

  for (let i = 0; i < argv.length; i++) {
    const arg = argv[i];
    if (arg === '-h' || arg === '--help') {
      help = true;
    } else if (arg === '--hook-free') {
      hookFree = true;
    } else if (arg === '--allow-ephemeral') {
      allowEphemeral = true;
    } else if (arg === '--dry-run') {
      dryRun = true;
    } else if (arg === '--apply') {
      apply = true;
    } else if (arg === '--json') {
      json = true;
    } else if (arg === '--host') {
      if (i + 1 >= argv.length || argv[i + 1].startsWith('-')) {
        return {error: `Missing value for --host. Expected one of: ${VALID_HOST_OPTIONS.join(', ')}`};
      }
      host = argv[++i];
    } else if (arg.startsWith('--host=')) {
      host = arg.slice('--host='.length);
      if (!host) {
        return {error: `Missing value for --host. Expected one of: ${VALID_HOST_OPTIONS.join(', ')}`};
      }
    } else {
      return {error: `Unknown install option: ${arg}\nRun with --help for usage.`};
    }
  }

  return {host, hookFree, allowEphemeral, dryRun, apply, json, help, error: ''};
}

/** @param {ReturnType<typeof runInstall>} output */
function formatHumanOutput(output) {
  const lines = [
    `Claude Octopus Installer (${output.package} v${output.version || 'unknown'})`,
    `  mode: ${output.mode}${output.hook_free ? ' (hook-free starter)' : ''}`,
    `  hosts: ${output.selected_hosts.join(', ')} (detected: ${output.detected_hosts.length ? output.detected_hosts.join(', ') : 'none'})`,
    `  plugin root: ${output.plugin_root}`,
    `  stable root: ${output.stable_root} (${output.stable_status_before}${output.applied ? ` -> ${output.stable_status_after}` : ''})`,
    `  receipt: ${output.receipt_file}`,
    `  result: ${output.result}`,
  ];
  if (output.starter_manifest) {
    lines.push(`  starter manifest: ${output.starter_manifest.path} (${output.starter_manifest.command_count} commands, ${output.starter_manifest.hooks_count} hooks)`);
  }
  if (output.starter_dir) {
    lines.push(`  starter dir: ${output.starter_dir}${output.starter_materialized ? ' (materialized)' : ' (preview)'}`);
  }
  for (const hostPlan of output.hosts) {
    lines.push('');
    lines.push(`${hostPlan.name} (${hostPlan.host}) — manifest: ${hostPlan.manifest}`);
    for (const cmd of hostPlan.commands) lines.push(`  ${cmd}`);
  }
  if (output.warnings.length) {
    lines.push('');
    for (const warning of output.warnings) lines.push(`Warning: ${warning}`);
  }
  if (output.next_steps.length) {
    lines.push('');
    lines.push('Next steps:');
    for (const step of output.next_steps) lines.push(`  - ${step}`);
  }
  return lines.join('\n');
}

/**
 * CLI entry point for `octopus install`.
 * @param {string[]} [argv]
 * @param {NodeJS.ProcessEnv} [env]
 * @param {CliIo} [io]
 * @returns {number}
 */
export function runInstallCli(argv = [], env = process.env, io = {}) {
  const stdout = io.stdout || (line => console.log(line));
  const stderr = io.stderr || (line => console.error(line));

  const parsed = parseInstallArgs(argv);
  if (parsed.error) {
    stderr(parsed.error);
    return 2;
  }
  if (parsed.help) {
    stdout(USAGE);
    return 0;
  }

  const output = runInstall({
    host: parsed.host,
    hookFree: parsed.hookFree,
    allowEphemeral: parsed.allowEphemeral,
    dryRun: parsed.dryRun,
    apply: parsed.apply,
    json: parsed.json,
    env,
    platform: io.platform,
    pluginRoot: io.pluginRoot,
  });

  if (output.exitCode === 2 && output.error) {
    if (parsed.json) stdout(JSON.stringify(output, null, 2));
    else stderr(output.error);
    return 2;
  }

  if (parsed.json) {
    stdout(JSON.stringify(output, null, 2));
  } else {
    stdout(formatHumanOutput(output));
    if (output.error) stderr(output.error);
  }
  return output.exitCode;
}

if (process.argv[1] && canonicalRealpath(process.argv[1]) === canonicalRealpath(fileURLToPath(import.meta.url))) {
  try {
    process.exitCode = runInstallCli(process.argv.slice(2));
  } catch (error) {
    console.error(error instanceof Error ? error.message : String(error));
    process.exitCode = 1;
  }
}
