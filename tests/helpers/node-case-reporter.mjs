// Used alongside TAP in the Bash runner when JSONL case timing is enabled.
// Requires Node.js >= 22.15.0 (>= 23.7.0 / >= 24) for typed test:enqueue/test:dequeue
// events (nodejs/node#54049) so suites are never recorded as started test cases.
import { appendFileSync, readFileSync, writeFileSync } from 'node:fs';
import { resolve } from 'node:path';

const [nodeMajor, nodeMinor] = process.versions.node.split('.').map(part => Number.parseInt(part, 10));
const supportsTypedQueueEvents =
    (nodeMajor === 22 && nodeMinor >= 15) ||
    (nodeMajor === 23 && nodeMinor >= 7) ||
    nodeMajor >= 24;
if (!supportsTypedQueueEvents) {
    throw new Error(
        `node-case-reporter.mjs requires Node.js >= 22.15.0 (>= 23.7.0 / >= 24) for typed test:enqueue/test:dequeue events (found ${process.versions.node}).`
    );
}

// When preloaded inside the test worker via --import, synchronously record each
// test's start before its body can block the event loop and delay IPC delivery.
if (process.env.OCTO_LAST_CASE_FILE && process.env.NODE_TEST_CONTEXT) {
    const last = process.env.OCTO_LAST_CASE_FILE;
    const { beforeEach } = await import('node:test');
    beforeEach((t) => {
        writeFileSync(last, JSON.stringify(t.name) + '\n');
    });
}

function caseKey(data) {
    return JSON.stringify([data.file, data.nesting, data.line, data.column, data.testNumber, data.name]);
}

export default async function* reportCases(events) {
    const { OCTO_CASE_TIMING_FILE: cases, OCTO_LAST_CASE_FILE: last } = process.env;
    const pending = new Map();
    const completed = new Map();
    const seenStarted = new Set();
    const appendCase = (data, status) => {
        appendFileSync(cases, JSON.stringify({
            case_name: data.name,
            status,
            duration_ms: Math.round(data.details?.duration_ms ?? 0),
        }) + '\n');
    };
    for await (const { type, data } of events) {
        // Node's synthetic file-level container uses the suite path (possibly
        // relative) as its name at nesting 0, line 1, column 1. Requiring
        // line 1, column 1 keeps real top-level ESM tests named after the
        // suite file (which must appear after an import and never at 1:1).
        if (
            data.nesting === 0 &&
            data.line === 1 &&
            data.column === 1 &&
            typeof data.name === 'string' &&
            typeof data.file === 'string' &&
            (data.name === data.file || resolve(data.name) === resolve(data.file))
        ) continue;
        if (type === 'test:enqueue' || type === 'test:dequeue') {
            // Dequeue tracks execution. On Node 22 a queued test can report its
            // parent's type on dequeue, so use the type from enqueue.
            const key = JSON.stringify([data.file, data.nesting, data.line, data.column, data.name]);
            const types = pending.get(key) ?? [];
            if (type === 'test:enqueue') {
                types.push(data.type);
                pending.set(key, types);
            } else {
                const startedType = types.shift() ?? data.type;
                if (!types.length) pending.delete(key);
                if (startedType === 'test') {
                    // Never clobber a newer worker-recorded start when the parent
                    // reporter lags behind a synchronously blocking worker.
                    let current = null;
                    try {
                        current = JSON.parse(readFileSync(last, 'utf8'));
                    } catch {
                        current = null;
                    }
                    if (current === null || seenStarted.has(current)) {
                        writeFileSync(last, JSON.stringify(data.name) + '\n');
                    }
                    seenStarted.add(data.name);
                }
            }
        } else if (type === 'test:complete') {
            if (data.details?.type === 'suite') continue;
            const key = caseKey(data);
            completed.set(key, (completed.get(key) ?? 0) + 1);
            const status = data.skip || data.todo ? 'skip' : data.details?.passed ? 'pass' : 'fail';
            appendCase(data, status);
        } else if (type === 'test:pass' || type === 'test:fail') {
            if (data.details?.type === 'suite') continue;
            const key = caseKey(data);
            const seen = completed.get(key) ?? 0;
            if (seen > 0) {
                if (seen === 1) completed.delete(key);
                else completed.set(key, seen - 1);
                continue;
            }
            const status = data.skip || data.todo ? 'skip' : type === 'test:pass' ? 'pass' : 'fail';
            appendCase(data, status);
        }
    }
}
