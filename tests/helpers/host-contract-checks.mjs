import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';

export const manifestPaths = {
    claude: '.claude-plugin/plugin.json',
    claudeMarket: '.claude-plugin/marketplace.json',
    claudeBrowse: '.claude-plugin/plugin-manifest.json',
    codex: '.codex-plugin/plugin.json',
    cursor: '.cursor-plugin/plugin.json',
    factory: 'adapters/factory/.factory-plugin/plugin.json',
    factoryMarket: '.factory-plugin/marketplace.json',
    copilot: '.github/plugin/plugin.json',
    copilotMarket: '.github/plugin/marketplace.json',
    geminiExtension: 'adapters/gemini/gemini-extension.json',
    devin: 'adapters/devin/.devin-plugin/plugin.json',
    npm: 'package.json',
};

export function resolveHostPath(root, entry, type) {
    root = fs.realpathSync(root);
    assert.equal(typeof entry, 'string', 'Expected a plugin-relative path');
    assert.ok(entry && !path.posix.isAbsolute(entry) && !path.win32.isAbsolute(entry) &&
        !/[:\\]/.test(entry), 'Expected a plugin-relative path: ' + entry);
    const withinRoot = target => {
        const relative = path.relative(root, target);
        assert.ok(relative !== '..' && !relative.startsWith('..' + path.sep) &&
            !path.isAbsolute(relative), 'Path escapes the plugin root: ' + entry);
    };
    const resolved = path.resolve(root, entry);
    withinRoot(resolved);
    const target = fs.realpathSync(resolved);
    withinRoot(target);
    if (type === 'file') assert.ok(fs.statSync(target).isFile(), entry + ' must be a file');
    if (type === 'directory') assert.ok(fs.statSync(target).isDirectory(), entry + ' must be a directory');
    return target;
}

function readJson(root, entry) {
    return JSON.parse(fs.readFileSync(resolveHostPath(root, entry, 'file'), 'utf8'));
}

export function readHostManifests(root) {
    return Object.fromEntries(Object.entries(manifestPaths)
        .map(([host, entry]) => [host, readJson(root, entry)]));
}

export function validateClaudeHooks(root, claude, codex) {
    assert.ok(!Object.hasOwn(codex, 'hooks'), 'Codex manifest must omit hooks');
    assert.equal(fs.lstatSync(path.join(root, 'hooks/hooks.json'), { throwIfNoEntry: false }),
        undefined, 'hooks/hooks.json would register duplicate Claude Code hooks');
    assert.deepEqual(claude.hooks, ['./hooks/claude-hooks.json', './hooks/claude-band.json']);
    assert.deepEqual(readJson(root, claude.hooks[1]), { modules: ['./band/register.tsx'] });
    assert.equal(claude.types, './hooks/band/types.d.ts');
    for (const entry of [claude.types, 'hooks/band/register.tsx']) {
        resolveHostPath(root, entry, 'file');
        assert.ok(!fs.lstatSync(path.join(root, entry)).isSymbolicLink(), entry + ' must not be a symlink');
    }
    assert.match(fs.readFileSync(path.join(root, claude.types), 'utf8'), /interface PluginState\s*\{\s*octo:/);
    const { hooks } = readJson(root, claude.hooks[0]);
    assert.ok(hooks && Object.keys(hooks).length > 0, 'Claude hook events are required');

    for (const [event, groups] of Object.entries(hooks)) {
        assert.ok(Array.isArray(groups) && groups.length > 0, event);
        for (const group of groups) {
            assert.ok(Array.isArray(group.hooks) && group.hooks.length > 0, event);
            for (const hook of group.hooks) {
                assert.equal(hook.type, 'command', event);
                const script = /^"\$\{CLAUDE_PLUGIN_ROOT\}\/([^"]+)"(?:\s|$)/.exec(hook.command);
                assert.ok(script, event + ' must reference a plugin-relative command script');
                const target = resolveHostPath(root, script[1], 'file');
                if (process.platform !== 'win32') fs.accessSync(target, fs.constants.X_OK);
            }
        }
    }
}

export function marketplacePlugin(market, name) {
    const matches = market.plugins.filter(plugin => plugin.name === name);
    assert.equal(matches.length, 1, 'Expected one marketplace entry for ' + name);
    return matches[0];
}

export function validateHostVersions(manifests) {
    const {
        claude, claudeBrowse, claudeMarket, codex, cursor, factory, factoryMarket,
        copilot, copilotMarket, geminiExtension, devin, npm,
    } = manifests;
    assert.match(npm.version, /^\d+\.\d+\.\d+(?:[-+][\w.+-]+)?$/);
    const pkgShortName = npm.name.split('/').at(-1);
    const versioned = {
        claude, claudeBrowse, codex, cursor, factory,
        claudeMarket: claudeMarket.metadata,
        claudeListing: marketplacePlugin(claudeMarket, claude.name),
        factoryMarket: factoryMarket.metadata,
        factoryListing: marketplacePlugin(factoryMarket, pkgShortName),
        ...(copilot ? { copilot } : {}),
        ...(copilotMarket ? {
            copilotMarket: copilotMarket.metadata,
            copilotListing: marketplacePlugin(copilotMarket, pkgShortName),
        } : {}),
        ...(geminiExtension ? { geminiExtension } : {}),
        ...(devin ? { devin } : {}),
    };
    for (const [component, manifest] of Object.entries(versioned)) {
        assert.equal(manifest.version, npm.version, component + ' version must match package.json');
    }
}

export function validatePackageFiles(npm) {
    assert.equal(npm.name, '@anthropic-plugins/claude-octopus');
    assert.equal(npm.scripts.test, 'make test');
    assert.deepEqual(npm.devDependencies, {});
    assert.ok(Array.isArray(npm.files));
    for (const entry of [
        '.claude-plugin/', '.codex-plugin/', '.cursor-plugin/', '.factory-plugin/',
        '.github/plugin/', '.opencode/', 'opencode.json', 'adapters/',
        'scripts/', 'hooks/', 'skills/', 'codex-skills/', 'portable/', 'portable-skills/',
    ]) {
        assert.ok(npm.files.includes(entry), 'package.json files must include ' + entry);
    }
}

export function readHostMarkdown(file) {
    const text = fs.readFileSync(file, 'utf8').replace(/\r\n/g, '\n');
    const match = /^---\n([\s\S]*?)\n---\n([\s\S]+)$/.exec(text);
    assert.ok(match && match[2].trim(), file + ' must have frontmatter and a body');
    const description = /^description:[ \t]*(\S.*)$/m.exec(match[1])?.[1].trim();
    assert.ok(description && description !== '""' && description !== "''", file + ' needs a description');
    return { frontmatter: match[1], body: match[2].trim() };
}
