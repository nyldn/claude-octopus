import test from 'node:test';
import assert from 'node:assert/strict';
import { fileURLToPath } from 'node:url';
import {
    readHostManifests, validateClaudeHooks, validateHostVersions, validatePackageFiles,
} from '../helpers/host-contract-checks.mjs';

const root = fileURLToPath(new URL('../../', import.meta.url));
const manifests = readHostManifests(root);

test('Claude registers executable hook scripts once and Codex stays hook-free', () => {
    validateClaudeHooks(root, manifests.claude, manifests.codex);
});

test('all Octopus host listings and the npm package share a version', () => {
    validateHostVersions(manifests);
});

test('the npm package lists the host adapters and runtime directories', () => {
    validatePackageFiles(manifests.npm);
    assert.deepEqual(manifests.npm.dependencies === undefined ? {} : manifests.npm.dependencies, {});
    assert.ok(manifests.npm.files.includes('commands/'), 'package.json files must include commands/');
});
