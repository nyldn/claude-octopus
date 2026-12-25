import test, { describe } from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import * as nodeModule from 'node:module';
import os from 'node:os';
import path from 'node:path';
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
const NODE_MAJOR = Number.parseInt(process.versions.node.split('.')[0], 10);
const SUPPORTS_MCP_RUNTIME = Number.isFinite(NODE_MAJOR) && NODE_MAJOR >= 20;
const HAS_MCP_DEPS =
    fs.existsSync(path.join(MCP_DIR, 'node_modules', '@modelcontextprotocol', 'sdk')) &&
    fs.existsSync(path.join(MCP_DIR, 'node_modules', 'zod'));
const HAS_MODULE_REGISTER = typeof nodeModule.register === 'function';
const CAN_LOAD_MCP_RUNTIME = SUPPORTS_MCP_RUNTIME && (HAS_MCP_DEPS || HAS_MODULE_REGISTER);
const MCP_RUNTIME_SKIP = !SUPPORTS_MCP_RUNTIME
    ? `MCP server requires Node.js >= 20 (found ${process.versions.node}); band-state cases still run on Node 18.17+`
    : !CAN_LOAD_MCP_RUNTIME
        ? `mcp-server/node_modules is absent and node:module.register is unavailable on Node ${process.versions.node} (requires Node >= 20.6 or installed mcp-server/node_modules)`
        : false;

// When mcp-server/node_modules is cleaned (as required in git worktrees), provide
// lightweight ESM stubs for @modelcontextprotocol/sdk and zod so tests still execute
// the real compiled mcp-server/dist/index.js module end-to-end.
// Loaded lazily on Node >= 20 only (and requiring node:module.register when deps are absent)
// so `npm run test:node` stays compatible with Node 18.17+ and Node 20.0–20.5.
let mcpModulePromise;
async function loadMcpModule() {
    if (!SUPPORTS_MCP_RUNTIME) {
        throw new Error(`MCP runtime tests require Node.js >= 20 (found ${process.versions.node})`);
    }
    if (!mcpModulePromise) {
        mcpModulePromise = (async () => {
            if (!HAS_MCP_DEPS) {
                if (!HAS_MODULE_REGISTER) {
                    throw new Error(
                        `mcp-server/node_modules is absent and node:module.register is unavailable on Node ${process.versions.node}`
                    );
                }
                const hookSource = `
export async function resolve(specifier, context, nextResolve) {
  if (specifier === '@modelcontextprotocol/sdk/server/mcp.js') {
    return {
      shortCircuit: true,
      url: 'data:text/javascript,' + encodeURIComponent(
        'export class McpServer { constructor(info) { this.info = info; this.tools = []; } tool(name, desc, schema, annotations, handler) { this.tools.push({ name, desc, schema, annotations, handler }); } async connect() {} }'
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
                nodeModule.register(`data:text/javascript,${encodeURIComponent(hookSource)}`);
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

test('hooks/band/register.tsx debounces rapid turn.complete refreshes with $.clock.after while forcing session.start', () => {
    const src = fs.readFileSync(REGISTER_TSX, 'utf8');
    assert.match(src, /const REFRESH_DEBOUNCE_MS\s*=\s*250\b/);
    assert.match(src, /await refreshBand\(\$, tracker, true\)/, 'session.start should force refresh');
    assert.match(src, /await refreshBand\(\$, tracker, false\)/, 'turn.complete should use debounced refresh');
    assert.match(src, /now - tracker\.lastAt < REFRESH_DEBOUNCE_MS/);
    assert.match(src, /\$\.clock\.after\(/, 'debounced refresh must use Mod $.clock.after');
    assert.match(src, /tracker\.timer\.cancel\(\)/, 'pending Mod timer must be cancelled via .cancel()');
    assert.doesNotMatch(src, /\bsetTimeout\b|\bclearTimeout\b/, 'hooks module must not depend on Node timer globals');
});

test('hooks/band/register.tsx coalesces trailing refreshes via $.clock.after without dropping final turn.complete and supports Windows node invocation', async t => {
    const src = fs.readFileSync(REGISTER_TSX, 'utf8');

    // Extract bandStateCommand and refreshBand from register.tsx and execute behaviorally.
    const bandCmdMatch = /^function bandStateCommand\([\s\S]*?^\}/m.exec(src);
    const refreshMatch = /^async function refreshBand\([\s\S]*?^\}/m.exec(src);
    assert.ok(bandCmdMatch, 'bandStateCommand helper must exist');
    assert.ok(refreshMatch, 'refreshBand helper must exist');

    const bandCmdJs = bandCmdMatch[0]
        .replace('function bandStateCommand(root: string, platform?: string): string[]', 'function bandStateCommand(root, platform)');
    const refreshJs = refreshMatch[0]
        .replace('async function refreshBand($: EngineInterface, tracker?: RefreshTracker, force = false): Promise<void>', 'async function refreshBand($, tracker, force = false)');

    const factory = new Function(
        'REFRESH_DEBOUNCE_MS', 'loadBandState', 'update', 'band',
        `${bandCmdJs}\n${refreshJs}\nreturn { bandStateCommand, refreshBand };`
    );

    // Control elapsed time deterministically so debounce and cancellation never
    // depend on wall-clock scheduling speed.
    const originalDateNow = Date.now;
    let fakeNow = 10_000;
    Date.now = () => fakeNow;
    t.after(() => {
        Date.now = originalDateNow;
    });

    const makeShell = (id, clockTracker) => ({
        id,
        clock: {
            after(delayMs, fn) {
                const entry = {
                    delayMs,
                    runAt: fakeNow + delayMs,
                    fn,
                    cancelled: false,
                    fired: false,
                };
                clockTracker.scheduled.push(delayMs);
                clockTracker.timers.push(entry);
                return {
                    cancel() {
                        if (!entry.cancelled && !entry.fired) {
                            entry.cancelled = true;
                            clockTracker.cancelled += 1;
                        }
                    },
                };
            },
        },
    });

    const flushClock = async (clockTracker, advanceMs) => {
        fakeNow += advanceMs;
        for (const entry of clockTracker.timers) {
            if (!entry.cancelled && !entry.fired && entry.runAt <= fakeNow) {
                entry.fired = true;
                entry.fn();
            }
        }
        // Flush microtasks kicked off by `void refreshBand(...)` inside timer callbacks.
        await new Promise((r) => setImmediate(r));
    };

    // 1. Verify Windows vs POSIX invocation paths.
    const { bandStateCommand } = factory(40, async () => null, async () => {}, 'band');
    assert.deepEqual(
        bandStateCommand('C:\\Users\\dev\\octo', 'win32'),
        ['node', 'C:\\Users\\dev\\octo\\scripts\\band-state.mjs', '--json']
    );
    assert.deepEqual(
        bandStateCommand('C:\\Users\\dev\\octo\\', 'win32'),
        ['node', 'C:\\Users\\dev\\octo\\scripts\\band-state.mjs', '--json']
    );
    assert.deepEqual(
        bandStateCommand('/opt/octo', 'linux'),
        ['/opt/octo/bin/octopus', 'band-state', '--json']
    );

    // 2. Verify trailing refresh during debounce window via $.clock.after (no dropped final turn.complete)
    // and verify the trailing callback uses the freshest $ handle (refreshLatest).
    let version = 0;
    const observed = [];
    const seenShells = [];
    const clockStats = { scheduled: [], cancelled: 0, timers: [] };
    const { refreshBand: debouncedRefresh } = factory(
        50,
        async (shell) => {
            seenShells.push(shell.id);
            return { version };
        },
        async (shell, _atom, fn) => { observed.push({ id: shell.id, ...fn() }); },
        'band'
    );
    const tracker1 = { lastAt: 0, inFlight: false, pending: false, timer: null, refreshLatest: null };
    version = 1;
    await debouncedRefresh(makeShell('shell-1', clockStats), tracker1, true);
    assert.deepEqual(observed, [{ id: 'shell-1', version: 1 }]);

    // Rapid burst inside the 50ms debounce window with distinct $ handles: final state is version 4 / shell-4.
    fakeNow += 10;
    version = 2;
    await debouncedRefresh(makeShell('shell-2', clockStats), tracker1, false);
    fakeNow += 5;
    version = 3;
    await debouncedRefresh(makeShell('shell-3', clockStats), tracker1, false);
    fakeNow += 5;
    version = 4;
    await debouncedRefresh(makeShell('shell-4', clockStats), tracker1, false);
    assert.equal(observed.length, 1, 'burst within debounce window should coalesce');
    assert.equal(clockStats.scheduled.length, 1, 'burst should schedule exactly one $.clock.after timer');
    assert.equal(clockStats.scheduled[0], 40, 'debounce timer should schedule remaining window');

    await flushClock(clockStats, 30);
    assert.deepEqual(
        observed,
        [{ id: 'shell-1', version: 1 }, { id: 'shell-4', version: 4 }],
        'trailing refresh must deliver the final state using the latest $ handle'
    );
    assert.deepEqual(seenShells, ['shell-1', 'shell-4']);

    // Forced refresh while a debounced $.clock.after timer is pending must cancel it.
    fakeNow += 100;
    version = 5;
    await debouncedRefresh(makeShell('shell-5', clockStats), tracker1, true);
    fakeNow += 10;
    version = 6;
    await debouncedRefresh(makeShell('shell-6', clockStats), tracker1, false);
    assert.ok(tracker1.timer !== null, 'pending timer should exist inside debounce window');
    fakeNow += 10;
    version = 7;
    await debouncedRefresh(makeShell('shell-7', clockStats), tracker1, true);
    assert.equal(clockStats.cancelled, 1, 'forced refresh must call timer.cancel()');
    assert.equal(tracker1.timer, null);
    assert.deepEqual(observed.at(-1), { id: 'shell-7', version: 7 });
    const countAfterForced = observed.length;
    await flushClock(clockStats, 100);
    assert.equal(observed.length, countAfterForced, 'cancelled timer must not fire after advancing clock');

    // 3. Verify trailing refresh when a new event arrives while another refresh is inFlight.
    let inFlightVersion = 10;
    let releaseFirst;
    let loadCount = 0;
    const inFlightObserved = [];
    const { refreshBand: inFlightRefresh } = factory(
        50,
        async () => {
            loadCount += 1;
            const captured = inFlightVersion;
            if (loadCount === 1) {
                await new Promise((r) => { releaseFirst = r; });
            }
            return { version: captured };
        },
        async (shell, _atom, fn) => { inFlightObserved.push({ id: shell.id, ...fn() }); },
        'band'
    );
    const tracker2 = { lastAt: 0, inFlight: false, pending: false, timer: null, refreshLatest: null };
    const firstPromise = inFlightRefresh(makeShell('s-10', clockStats), tracker2, true);
    // While first load is still inFlight, two turn.complete events arrive with newer handles.
    inFlightVersion = 11;
    await inFlightRefresh(makeShell('s-11', clockStats), tracker2, false);
    inFlightVersion = 12;
    await inFlightRefresh(makeShell('s-12', clockStats), tracker2, false);
    assert.equal(tracker2.pending, true);

    releaseFirst();
    await firstPromise;
    assert.deepEqual(
        inFlightObserved,
        [{ id: 's-10', version: 10 }, { id: 's-12', version: 12 }],
        'inFlight completion must run exactly one trailing refresh capturing final state and latest $ handle'
    );
});

// ---------------------------------------------------------------------------
// 2. MCP Server Package Metadata (Node >= 18.17 static check)
// ---------------------------------------------------------------------------

test('mcp-server package.json, check-node-version.js, and dist/index.js require Node >=20', () => {
    assert.equal(MCP_PKG.engines?.node, '>=20');
    const checkSrc = fs.readFileSync(path.join(MCP_DIR, 'check-node-version.js'), 'utf8');
    assert.match(checkSrc, /major < 20/);
    assert.match(checkSrc, /Node\.js >= 20/);
    const distSrc = fs.readFileSync(MCP_DIST, 'utf8');
    assert.match(distSrc, /NODE_MAJOR < 20/);
    assert.match(distSrc, /Claude Octopus MCP server requires Node\.js >= 20/);
});

// ---------------------------------------------------------------------------
// 3. MCP Server Runtime Cases (Node >= 20; gated before importing dist/index.js)
// ---------------------------------------------------------------------------

describe('MCP server runtime (Node >= 20)', { skip: MCP_RUNTIME_SKIP }, () => {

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

test('spawnOrchestrate rejects pre-aborted signals before spawning any child process', async t => {
    const mcp = await loadMcpModule();
    const dir = makeTmp(t);
    const sentinel = path.join(dir, 'should-not-exist');
    const controller = new AbortController();
    controller.abort();

    await assert.rejects(
        () => mcp.spawnOrchestrate(
            process.execPath,
            ['-e', `require('node:fs').writeFileSync(${JSON.stringify(sentinel)}, 'spawned')`],
            { signal: controller.signal, timeout: 5000 }
        ),
        /Command aborted by client/
    );
    assert.equal(fs.existsSync(sentinel), false, 'pre-aborted signal must not spawn child process');
});

test('spawnOrchestrate terminates entire process tree including grandchildren on timeout/abort', { skip: process.platform === 'win32' }, async t => {
    const mcp = await loadMcpModule();
    const dir = makeTmp(t);
    const grandchildPidFile = path.join(dir, 'grandchild.pid');

    const parentScript = `
      const { spawn } = require('node:child_process');
      const fs = require('node:fs');
      const gc = spawn(process.execPath, ['-e', 'setTimeout(() => {}, 30000)'], { stdio: 'ignore' });
      fs.writeFileSync(${JSON.stringify(grandchildPidFile)}, String(gc.pid));
      setTimeout(() => {}, 30000);
    `;

    const controller = new AbortController();
    const runPromise = mcp.spawnOrchestrate(
        process.execPath,
        ['-e', parentScript],
        { signal: controller.signal, timeout: 10_000, killGraceMs: 150 }
    );

    // Wait for grandchild PID file to appear before aborting.
    const deadline = Date.now() + 5000;
    while (!fs.existsSync(grandchildPidFile) && Date.now() < deadline) {
        await new Promise((r) => setTimeout(r, 20));
    }
    assert.ok(fs.existsSync(grandchildPidFile), 'grandchild PID file should be written');
    const gcPid = Number(fs.readFileSync(grandchildPidFile, 'utf8').trim());
    assert.ok(Number.isInteger(gcPid) && gcPid > 1, `valid grandchild pid expected, got ${gcPid}`);

    controller.abort();
    await assert.rejects(() => runPromise, /Command aborted by client/);

    // Allow brief reaping window then assert grandchild is gone.
    let alive = true;
    const killDeadline = Date.now() + 2000;
    while (Date.now() < killDeadline) {
        try {
            process.kill(gcPid, 0);
            await new Promise((r) => setTimeout(r, 25));
        } catch (err) {
            if (err && err.code === 'ESRCH') {
                alive = false;
                break;
            }
            throw err;
        }
    }
    if (alive) {
        try { process.kill(gcPid, 'SIGKILL'); } catch { /* ignore */ }
    }
    assert.equal(alive, false, `grandchild PID ${gcPid} must be terminated with parent process group`);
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

test('loadSkillMetadata invalidates cache on same-length edit with restored mtime while retaining hits for unchanged files', async t => {
    const mcp = await loadMcpModule();
    const skillsRoot = makeTmp(t);
    const skillDir = path.join(skillsRoot, 'alpha-skill');
    const skillFile = path.join(skillDir, 'SKILL.md');
    fs.mkdirSync(skillDir, { recursive: true });
    fs.writeFileSync(skillFile, '---\nname: alpha\ndescription: "Same-length test"\n---\n');

    // Normalize initial timestamps to whole seconds so restoring mtime preserves exact mtimeMs.
    const fixedTime = new Date(Math.floor(Date.now() / 1000) * 1000);
    fs.utimesSync(skillFile, fixedTime, fixedTime);
    const origStat = fs.statSync(skillFile);

    mcp.clearSkillMetadataCache();
    const first = await mcp.loadSkillMetadata(skillsRoot);
    assert.equal(first.length, 1);
    assert.equal(first[0].name, 'alpha');
    assert.deepEqual(mcp.getSkillMetadataCacheStats(), { hits: 0, misses: 1 });

    // Unchanged file retains cache hit.
    const unchanged = await mcp.loadSkillMetadata(skillsRoot);
    assert.deepEqual(unchanged, first);
    assert.deepEqual(mcp.getSkillMetadataCacheStats(), { hits: 1, misses: 1 });

    // Wait briefly so ctimeMs advances even on coarse-grained filesystem clocks, then
    // perform a same-length rewrite and restore the original atime/mtime.
    await new Promise((r) => setTimeout(r, 25));
    fs.writeFileSync(skillFile, '---\nname: bravo\ndescription: "Same-length test"\n---\n');
    fs.utimesSync(skillFile, fixedTime, fixedTime);

    const rewrittenStat = fs.statSync(skillFile);
    assert.equal(rewrittenStat.size, origStat.size, 'fixture rewrite must preserve file size');
    assert.equal(rewrittenStat.mtimeMs, origStat.mtimeMs, 'fixture rewrite must preserve mtimeMs');

    const afterRewrite = await mcp.loadSkillMetadata(skillsRoot);
    assert.equal(afterRewrite.length, 1);
    assert.equal(afterRewrite[0].name, 'bravo');
    assert.deepEqual(mcp.getSkillMetadataCacheStats(), { hits: 1, misses: 2 });

    // Subsequent read without changes hits cache again.
    const cachedAfterRewrite = await mcp.loadSkillMetadata(skillsRoot);
    assert.deepEqual(cachedAfterRewrite, afterRewrite);
    assert.deepEqual(mcp.getSkillMetadataCacheStats(), { hits: 2, misses: 2 });
});

test('spawnOrchestrate escalates SIGKILL to process group even after direct child closes early', { skip: process.platform === 'win32' }, async t => {
    const mcp = await loadMcpModule();
    const dir = makeTmp(t);
    const grandchildPidFile = path.join(dir, 'stubborn-grandchild.pid');

    // Direct child exits immediately on SIGTERM, while its grandchild ignores SIGTERM
    // and keeps running in the same process group with stdio ignored so child 'close'
    // fires before killGraceMs elapses.
    const grandchildScript = `
      process.on('SIGTERM', () => {});
      process.on('SIGINT', () => {});
      process.on('SIGHUP', () => {});
      require('node:fs').writeFileSync(${JSON.stringify(grandchildPidFile)}, String(process.pid));
      setTimeout(() => {}, 30000);
    `;
    const parentScript = `
      const { spawn } = require('node:child_process');
      spawn(process.execPath, ['-e', ${JSON.stringify(grandchildScript)}], { stdio: 'ignore' });
      process.on('SIGTERM', () => process.exit(0));
      setTimeout(() => {}, 30000);
    `;

    const controller = new AbortController();
    const runPromise = mcp.spawnOrchestrate(
        process.execPath,
        ['-e', parentScript],
        { signal: controller.signal, timeout: 10_000, killGraceMs: 120 }
    );

    const waitDeadline = Date.now() + 5000;
    while (!fs.existsSync(grandchildPidFile) && Date.now() < waitDeadline) {
        await new Promise((r) => setTimeout(r, 20));
    }
    assert.ok(fs.existsSync(grandchildPidFile), 'grandchild PID file must exist');
    const gcPid = Number(fs.readFileSync(grandchildPidFile, 'utf8').trim());
    assert.ok(Number.isInteger(gcPid) && gcPid > 1, `valid grandchild pid expected, got ${gcPid}`);

    controller.abort();
    await assert.rejects(() => runPromise, /Command aborted by client/);

    let alive = true;
    const killDeadline = Date.now() + 2000;
    while (Date.now() < killDeadline) {
        try {
            process.kill(gcPid, 0);
            await new Promise((r) => setTimeout(r, 25));
        } catch (err) {
            if (err && err.code === 'ESRCH') {
                alive = false;
                break;
            }
            throw err;
        }
    }
    if (alive) {
        try { process.kill(gcPid, 'SIGKILL'); } catch { /* ignore */ }
    }
    assert.equal(alive, false, `SIGTERM-ignoring grandchild PID ${gcPid} must be killed by process-group SIGKILL even after direct child closed`);
});

test('loadSkillMetadata parses CRLF (\\r\\n) SKILL.md frontmatter and fallback directory names', async t => {
    const mcp = await loadMcpModule();
    const skillsRoot = makeTmp(t);

    const crlfDir = path.join(skillsRoot, 'windows-crlf-skill');
    fs.mkdirSync(crlfDir, { recursive: true });
    fs.writeFileSync(
        path.join(crlfDir, 'SKILL.md'),
        '\uFEFF---\r\nname: crlf-skill\r\ndescription: "Parsed from CRLF frontmatter"\r\n---\r\n\r\n# CRLF Skill\r\n'
    );

    const fallbackDir = path.join(skillsRoot, 'nested', 'fallback-name-skill');
    fs.mkdirSync(fallbackDir, { recursive: true });
    fs.writeFileSync(
        path.join(fallbackDir, 'SKILL.md'),
        '---\r\ndescription: Fallback directory name\r\n---\r\n\r\nBody\r\n'
    );

    mcp.clearSkillMetadataCache();
    const skills = await mcp.loadSkillMetadata(skillsRoot);
    assert.equal(skills.length, 2);

    const crlfSkill = skills.find((s) => s.name === 'crlf-skill');
    assert.ok(crlfSkill, 'CRLF skill with explicit name should be discovered');
    assert.equal(crlfSkill.description, 'Parsed from CRLF frontmatter');

    const fallbackSkill = skills.find((s) => s.name === 'fallback-name-skill');
    assert.ok(fallbackSkill, 'CRLF skill without explicit name should use parent directory basename');
    assert.equal(fallbackSkill.description, 'Fallback directory name');
});

test('spawnOrchestrate bounds pipe wait when a detached descendant outside the process group holds stdout open', { skip: process.platform === 'win32' }, async t => {
    const mcp = await loadMcpModule();
    const dir = makeTmp(t);
    const detachedPidFile = path.join(dir, 'detached.pid');
    const detachedPidTmp = path.join(dir, 'detached.pid.tmp');

    const parentScript = `
      const { spawn } = require('node:child_process');
      const fs = require('node:fs');
      const detached = spawn(process.execPath, ['-e', 'setTimeout(() => {}, 30000)'], {
        detached: true,
        stdio: ['ignore', process.stdout, process.stderr],
      });
      fs.writeFileSync(${JSON.stringify(detachedPidTmp)}, String(detached.pid));
      fs.renameSync(${JSON.stringify(detachedPidTmp)}, ${JSON.stringify(detachedPidFile)});
      detached.unref();
      setTimeout(() => {}, 30000);
    `;

    let detachedPid = null;
    t.after(() => {
        if (detachedPid) {
            try { process.kill(-detachedPid, 'SIGKILL'); } catch { /* ignore */ }
            try { process.kill(detachedPid, 'SIGKILL'); } catch { /* ignore */ }
        }
    });

    // Separate startup budget so loaded runners have ample time to boot Node and spawn
    // the detached pipe-holder before the command deadline fires.
    const startupBudgetMs = 2000;
    const timeoutMs = startupBudgetMs + 150;
    const killGraceMs = 100;
    const startedAt = Date.now();
    const commandDeadline = startedAt + timeoutMs;

    let runSettled = false;
    const trackedRun = mcp.spawnOrchestrate(
        process.execPath,
        ['-e', parentScript],
        { timeout: timeoutMs, killGraceMs }
    ).finally(() => {
        runSettled = true;
    });

    // Attach the rejection assertion immediately before polling so an early timeout or
    // failure can never surface as an unhandled rejection.
    const rejectionAssertion = assert.rejects(
        trackedRun,
        new RegExp(`Command timed out after ${timeoutMs}ms`)
    );

    const pidCheck = (async () => {
        const pollDeadline = startedAt + startupBudgetMs + 3000;
        while (!fs.existsSync(detachedPidFile) && !runSettled && Date.now() < pollDeadline) {
            await new Promise((r) => setTimeout(r, 15));
        }
        assert.ok(fs.existsSync(detachedPidFile), 'detached descendant PID file should be written before timeout');
        detachedPid = Number(fs.readFileSync(detachedPidFile, 'utf8').trim());
        assert.ok(Number.isInteger(detachedPid) && detachedPid > 1, `valid detached pid expected, got ${detachedPid}`);
    })();

    await Promise.all([pidCheck, rejectionAssertion]);
    const cleanupElapsedMs = Date.now() - commandDeadline;
    assert.ok(
        cleanupElapsedMs < 3000,
        `expected bounded pipe cleanup after command deadline, took ${cleanupElapsedMs}ms past deadline`
    );
    assert.doesNotThrow(
        () => process.kill(detachedPid, 0),
        `detached descendant PID ${detachedPid} should remain alive outside the terminated process group`
    );
});

test('loadSkillMetadata skips caching unreadable directories while caching valid empty directories', { skip: process.platform === 'win32' }, async t => {
    const mcp = await loadMcpModule();

    // 1. Valid empty directory IS cacheable.
    const emptyRoot = makeTmp(t);
    fs.mkdirSync(path.join(emptyRoot, 'empty-sub'), { recursive: true });
    mcp.clearSkillMetadataCache();
    assert.deepEqual(await mcp.loadSkillMetadata(emptyRoot), []);
    assert.deepEqual(await mcp.loadSkillMetadata(emptyRoot), []);
    assert.deepEqual(mcp.getSkillMetadataCacheStats(), { hits: 1, misses: 1 });

    // 2. Unreadable directory (mode 0111 -> stat succeeds, readdir EACCES) must NOT be cached.
    const root = makeTmp(t);
    const hiddenDir = path.join(root, 'hidden-skill');
    fs.mkdirSync(hiddenDir, { recursive: true });
    fs.writeFileSync(
        path.join(hiddenDir, 'SKILL.md'),
        '---\nname: recovered-skill\ndescription: "Recovered after chmod"\n---\n'
    );
    fs.chmodSync(hiddenDir, 0o111);
    t.after(() => {
        try { fs.chmodSync(hiddenDir, 0o700); } catch { /* ignore */ }
    });

    // Probe whether the runner actually enforces mode 0111 on readdir (root/CAP_DAC_OVERRIDE bypasses).
    let deniesReaddir = false;
    try {
        fs.readdirSync(hiddenDir);
    } catch {
        deniesReaddir = true;
    }
    if (!deniesReaddir) {
        t.skip('runner bypasses mode 0111 directory read restrictions (e.g., CAP_DAC_OVERRIDE)');
        return;
    }

    mcp.clearSkillMetadataCache();
    const partial = await mcp.loadSkillMetadata(root);
    assert.deepEqual(partial, []);
    assert.deepEqual(mcp.getSkillMetadataCacheStats(), { hits: 0, misses: 1 });

    // Restore read permission without changing directory mtime/size: must not serve stale empty cache.
    fs.chmodSync(hiddenDir, 0o700);
    const recovered = await mcp.loadSkillMetadata(root);
    assert.equal(recovered.length, 1);
    assert.equal(recovered[0].name, 'recovered-skill');
    assert.deepEqual(mcp.getSkillMetadataCacheStats(), { hits: 0, misses: 2 });

    // Now complete -> subsequent call hits cache.
    const cachedAfterRecovery = await mcp.loadSkillMetadata(root);
    assert.deepEqual(cachedAfterRecovery, recovered);
    assert.deepEqual(mcp.getSkillMetadataCacheStats(), { hits: 1, misses: 2 });
});

}); // end describe('MCP server runtime (Node >= 20)')
