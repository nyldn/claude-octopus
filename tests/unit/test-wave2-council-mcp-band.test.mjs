import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';
import { register as registerModuleHooks } from 'node:module';
import { fileURLToPath, pathToFileURL } from 'node:url';
import {
    USAGE_CHECKPOINT_FILENAME,
    collectBandState,
    reconcileUsageLog,
} from '../../scripts/band-state.mjs';

const ROOT = path.resolve(fileURLToPath(new URL('../../', import.meta.url)));
const MCP_DIR = path.join(ROOT, 'mcp-server');
const MCP_DIST = path.join(MCP_DIR, 'dist', 'index.js');
const MCP_PKG = JSON.parse(fs.readFileSync(path.join(MCP_DIR, 'package.json'), 'utf8'));
const REGISTER_TSX = path.join(ROOT, 'hooks', 'band', 'register.tsx');
const NOW = Date.parse('2026-12-19T10:00:00Z');

// When mcp-server/node_modules is cleaned (as required in git worktrees), provide
// lightweight ESM stubs for @modelcontextprotocol/sdk and zod so tests still execute
// the real compiled mcp-server/dist/index.js module end-to-end.
let mcpModulePromise;
async function loadMcpModule() {
    if (!mcpModulePromise) {
        mcpModulePromise = (async () => {
            if (!fs.existsSync(path.join(MCP_DIR, 'node_modules'))) {
                const hookSource = `
export async function resolve(specifier, context, nextResolve) {
  if (specifier === '@modelcontextprotocol/sdk/server/mcp.js') {
    return {
      shortCircuit: true,
      url: 'data:text/javascript,' + encodeURIComponent(
        'export class McpServer { constructor(info) { this.info = info; this.tools = []; } tool(name, desc, schema, handler) { this.tools.push({ name, desc, schema, handler }); } async connect() {} }'
      ),
    };
  }
  if (specifier === '@modelcontextprotocol/sdk/server/stdio.js') {
    return {
      shortCircuit: true,
      url: 'data:text/javascript,' + encodeURIComponent(
        'export class StdioServerTransport {}'
      ),
    };
  }
  if (specifier === 'zod') {
    const zodStub = \`
      function makeSchema(kind, extra = {}) {
        const node = { _kind: kind, description: undefined, ...extra };
        node.optional = () => makeSchema(kind, { ...node, isOptional: true });
        node.default = (v) => makeSchema(kind, { ...node, defaultValue: v });
        node.min = (v) => makeSchema(kind, { ...node, minValue: v });
        node.max = (v) => makeSchema(kind, { ...node, maxValue: v });
        node.describe = (d) => makeSchema(kind, { ...node, description: d });
        return node;
      }
      export const z = {
        string: () => makeSchema('string'),
        number: () => makeSchema('number'),
        boolean: () => makeSchema('boolean'),
        enum: (values) => makeSchema('enum', { values }),
        array: (item) => makeSchema('array', { item }),
      };
    \`;
    return {
      shortCircuit: true,
      url: 'data:text/javascript,' + encodeURIComponent(zodStub),
    };
  }
  return nextResolve(specifier, context);
}
`;
                registerModuleHooks(`data:text/javascript,${encodeURIComponent(hookSource)}`);
            }
            return import(pathToFileURL(MCP_DIST).href);
        })();
    }
    return mcpModulePromise;
}

function makeTmp(t) {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'octo-wave2-'));
    t.after(() => fs.rmSync(dir, { recursive: true, force: true }));
    return dir;
}

function ledgerEvent(callId, state, agent, cost, total, ts) {
    return JSON.stringify({
        schema: 'octopus/usage-event-v2',
        call_id: callId,
        state,
        agent,
        timestamp: ts,
        cost_usd: cost,
        usage: { total },
    });
}

// ---------------------------------------------------------------------------
// 1. Band State Incremental Checkpointing & Debounce
// ---------------------------------------------------------------------------

test('band-state incremental checkpoint maintains exact parity across 200+ appended events', t => {
    const home = makeTmp(t);
    const dir = makeTmp(t);
    const logPath = path.join(dir, 'usage-session.json.log');
    const cpPath = path.join(dir, USAGE_CHECKPOINT_FILENAME);

    const lines1 = [];
    for (let i = 0; i < 100; i += 1) {
        const provider = i % 3 === 0 ? 'codex' : i % 3 === 1 ? 'claude' : 'agy';
        lines1.push(ledgerEvent(`call-${i}`, 'reserved', provider, 0.5, 500, `2026-12-19T09:${String(i % 60).padStart(2, '0')}:00Z`));
        if (i < 80) {
            lines1.push(ledgerEvent(`call-${i}`, 'completed', provider, 0.02, 200, `2026-12-19T09:${String(i % 60).padStart(2, '0')}:05Z`));
        }
    }
    fs.writeFileSync(logPath, `${lines1.join('\n')}\n`);

    const state1 = collectBandState({ env: {}, home, now: NOW, stateDir: dir });
    assert.equal(state1.spend.total_calls, 100);
    const cp1 = JSON.parse(fs.readFileSync(cpPath, 'utf8'));
    assert.equal(cp1.offset, fs.statSync(logPath).size);
    assert.equal(cp1.calls.length, 20, '20 reserved calls should remain pending in checkpoint');

    // Append completions for the 20 pending reservations + 50 brand-new completed calls.
    const lines2 = [];
    for (let i = 80; i < 100; i += 1) {
        const provider = i % 3 === 0 ? 'codex' : i % 3 === 1 ? 'claude' : 'agy';
        lines2.push(ledgerEvent(`call-${i}`, 'completed', provider, 0.03, 300, `2026-12-19T09:50:${String(i - 80).padStart(2, '0')}Z`));
    }
    for (let i = 100; i < 150; i += 1) {
        const provider = i % 2 === 0 ? 'codex' : 'gemini';
        lines2.push(ledgerEvent(`call-${i}`, 'completed', provider, 0.01, 100, `2026-12-19T09:55:${String(i - 100).padStart(2, '0')}Z`));
    }
    fs.appendFileSync(logPath, `${lines2.join('\n')}\n`);

    const incremental = collectBandState({ env: {}, home, now: NOW, stateDir: dir });
    const fullRecords = reconcileUsageLog(fs.readFileSync(logPath));
    assert.equal(incremental.spend.total_calls, fullRecords.length);

    // Compare against a fresh full scan with no prior checkpoint.
    const freshDir = makeTmp(t);
    fs.copyFileSync(logPath, path.join(freshDir, 'usage-session.json.log'));
    const fullScan = collectBandState({ env: {}, home, now: NOW, stateDir: freshDir });
    assert.deepEqual(incremental.spend, fullScan.spend);
    assert.deepEqual(incremental.providers, fullScan.providers);

    const cp2 = JSON.parse(fs.readFileSync(cpPath, 'utf8'));
    assert.equal(cp2.offset, fs.statSync(logPath).size);
    assert.equal(cp2.calls.length, 0, 'all pending calls resolved');
});

test('hooks/band/register.tsx debounces rapid turn.complete refreshes while forcing session.start', () => {
    const src = fs.readFileSync(REGISTER_TSX, 'utf8');
    assert.match(src, /const REFRESH_DEBOUNCE_MS\s*=\s*250\b/);
    assert.match(src, /await refreshBand\(\$, tracker, true\)/, 'session.start should force refresh');
    assert.match(src, /await refreshBand\(\$, tracker, false\)/, 'turn.complete should use debounced refresh');
    assert.match(src, /now - tracker\.lastAt < REFRESH_DEBOUNCE_MS/);
});

// ---------------------------------------------------------------------------
// 2. MCP Server Package & Schema Tightening
// ---------------------------------------------------------------------------

test('mcp-server package.json requires Node >=20', () => {
    assert.equal(MCP_PKG.engines?.node, '>=20');
});

test('mcp-server/dist/index.js tightens octopus_council and octopus_review descriptions without changing param names', async () => {
    const mcp = await loadMcpModule();
    assert.ok(mcp.COUNCIL_TOOL_SCHEMA, 'COUNCIL_TOOL_SCHEMA should be exported');
    assert.ok(mcp.REVIEW_TOOL_SCHEMA, 'REVIEW_TOOL_SCHEMA should be exported');

    const expectedCouncilKeys = [
        'prompt', 'project_root', 'goal', 'domain', 'style', 'depth', 'members',
        'persona', 'implement', 'worktree', 'benchmark', 'providers', 'max_cost',
        'dry_run', 'json', 'output_dir',
    ];
    assert.deepEqual(Object.keys(mcp.COUNCIL_TOOL_SCHEMA), expectedCouncilKeys);

    const expectedReviewKeys = [
        'project_root', 'target', 'focus', 'provenance', 'autonomy', 'publish', 'debate',
    ];
    assert.deepEqual(Object.keys(mcp.REVIEW_TOOL_SCHEMA), expectedReviewKeys);

    const descChars = (schema) =>
        Object.entries(schema)
            .filter(([key]) => key !== 'project_root')
            .reduce((sum, [key, field]) => {
                assert.equal(typeof field.description, 'string', `${key} must have a description`);
                assert.ok(field.description.length >= 6, `${key} description should remain clear`);
                return sum + field.description.length;
            }, 0);

    // Pre-Wave-2 baselines: council params = 563 chars, review params = 371 chars.
    const councilChars = descChars(mcp.COUNCIL_TOOL_SCHEMA);
    const reviewChars = descChars(mcp.REVIEW_TOOL_SCHEMA);
    const councilReduction = (563 - councilChars) / 563;
    const reviewReduction = (371 - reviewChars) / 371;

    assert.ok(
        councilReduction >= 0.25 && councilReduction <= 0.45,
        `expected 25-45% tightening on octopus_council descriptions, got ${(councilReduction * 100).toFixed(1)}% (${councilChars} chars)`
    );
    assert.ok(
        reviewReduction >= 0.25 && reviewReduction <= 0.45,
        `expected 25-45% tightening on octopus_review descriptions, got ${(reviewReduction * 100).toFixed(1)}% (${reviewChars} chars)`
    );
});

// ---------------------------------------------------------------------------
// 3. MCP Server Streaming Capture (>1.5 MB), Truncation, Heartbeats & Timeout
// ---------------------------------------------------------------------------

test('spawnOrchestrate captures >1.5 MB stdout cleanly without ERR_CHILD_PROCESS_STDIO_MAXBUFFER', async () => {
    const mcp = await loadMcpModule();
    assert.equal(mcp.MAX_CAPTURE_BYTES, 16 * 1024 * 1024);

    const targetBytes = 1_600_000;
    const { stdout, stderr } = await mcp.spawnOrchestrate(
        process.execPath,
        ['-e', `process.stdout.write("X".repeat(${targetBytes}))`],
        { timeout: 15_000 }
    );
    assert.equal(stderr, '');
    assert.equal(stdout.length, targetBytes);
    assert.doesNotMatch(stdout, /Output truncated/);
});

test('spawnOrchestrate truncates output exceeding maxBufferBytes cleanly instead of crashing', async () => {
    const mcp = await loadMcpModule();
    const cap = 64 * 1024;
    const emitted = 256 * 1024;
    const { stdout } = await mcp.spawnOrchestrate(
        process.execPath,
        ['-e', `process.stdout.write("Y".repeat(${emitted}))`],
        { maxBufferBytes: cap, timeout: 15_000 }
    );
    assert.match(stdout, /\[Output truncated: exceeded 65536 bytes capture limit\]/);
    assert.ok(stdout.startsWith('Y'.repeat(1024)));
    assert.ok(stdout.length < cap + 256);
});

test('spawnOrchestrate emits periodic progress heartbeats and cleans up timed-out children', async () => {
    const mcp = await loadMcpModule();
    const ticks = [];
    const { stdout } = await mcp.spawnOrchestrate(
        process.execPath,
        ['-e', 'setTimeout(() => { process.stdout.write("done"); }, 180);'],
        {
            timeout: 5000,
            heartbeatIntervalMs: 45,
            onProgress: (progress, message) => {
                ticks.push({ progress, message });
            },
        }
    );
    assert.equal(stdout, 'done');
    assert.ok(ticks.length >= 2, `expected >=2 progress heartbeats, got ${ticks.length}`);

    // Timeout enforcement with SIGTERM/SIGKILL cleanup.
    await assert.rejects(
        () => mcp.spawnOrchestrate(
            process.execPath,
            ['-e', 'setTimeout(() => {}, 10000);'],
            { timeout: 100, killGraceMs: 100 }
        ),
        /Command timed out after 100ms/
    );
});

// ---------------------------------------------------------------------------
// 4. MCP Server Parallel Cached Skill Metadata & Mtime Invalidation
// ---------------------------------------------------------------------------

test('loadSkillMetadata caches parallel reads in memory and invalidates on skills/ mtime changes', async t => {
    const mcp = await loadMcpModule();
    const skillsRoot = makeTmp(t);

    const writeSkill = (relDir, name, desc) => {
        const dir = path.join(skillsRoot, relDir);
        fs.mkdirSync(dir, { recursive: true });
        fs.writeFileSync(
            path.join(dir, 'SKILL.md'),
            `---\nname: ${name}\ndescription: "${desc}"\n---\n\n# ${name}\n`
        );
    };

    for (let i = 0; i < 8; i += 1) {
        writeSkill(`skill-${String(i).padStart(2, '0')}`, `skill-${i}`, `Description ${i}`);
    }
    writeSkill('nested/sub-skill', 'nested-skill', 'Nested description');

    mcp.clearSkillMetadataCache();
    const first = await mcp.loadSkillMetadata(skillsRoot);
    assert.equal(first.length, 9);
    assert.deepEqual(mcp.getSkillMetadataCacheStats(), { hits: 0, misses: 1 });

    // Second call with no directory/file changes must hit in-memory cache.
    const second = await mcp.loadSkillMetadata(skillsRoot);
    assert.deepEqual(second, first);
    assert.deepEqual(mcp.getSkillMetadataCacheStats(), { hits: 1, misses: 1 });

    // Adding a new skill directory changes skillsRoot mtime -> cache invalidates automatically.
    writeSkill('skill-99', 'skill-99', 'Newly added skill');
    const future = new Date(Date.now() + 2000);
    fs.utimesSync(skillsRoot, future, future);

    const third = await mcp.loadSkillMetadata(skillsRoot);
    assert.equal(third.length, 10);
    assert.ok(third.some((s) => s.name === 'skill-99' && s.description === 'Newly added skill'));
    assert.deepEqual(mcp.getSkillMetadataCacheStats(), { hits: 1, misses: 2 });

    // Modifying an existing SKILL.md invalidates even when top-level skills/ mtime didn't change.
    const editedPath = path.join(skillsRoot, 'nested', 'sub-skill', 'SKILL.md');
    fs.writeFileSync(
        editedPath,
        '---\nname: nested-skill\ndescription: "Updated nested description"\n---\n'
    );
    const future2 = new Date(Date.now() + 4000);
    fs.utimesSync(editedPath, future2, future2);

    const fourth = await mcp.loadSkillMetadata(skillsRoot);
    assert.equal(fourth.find((s) => s.name === 'nested-skill')?.description, 'Updated nested description');
    assert.deepEqual(mcp.getSkillMetadataCacheStats(), { hits: 1, misses: 3 });

    // Default repo skills/ inventory also caches cleanly on repeat invocation.
    mcp.clearSkillMetadataCache();
    const repoSkills1 = await mcp.loadSkillMetadata();
    const repoSkills2 = await mcp.loadSkillMetadata();
    assert.ok(repoSkills1.length > 0);
    assert.deepEqual(repoSkills2, repoSkills1);
    assert.deepEqual(mcp.getSkillMetadataCacheStats(), { hits: 1, misses: 1 });
});
