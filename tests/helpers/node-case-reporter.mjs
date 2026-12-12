// Used alongside TAP in the Bash runner when JSONL case timing is enabled.
// Requires Node.js >= 18.17.0 for test:enqueue/test:dequeue start events.
import { appendFileSync, writeFileSync } from 'node:fs';

const [nodeMajor, nodeMinor] = process.versions.node.split('.').map(part => Number.parseInt(part, 10));
if (!(nodeMajor > 18 || (nodeMajor === 18 && nodeMinor >= 17))) {
    throw new Error(`node-case-reporter.mjs requires Node.js >= 18.17.0 (found ${process.versions.node}).`);
}

export default async function* reportCases(events) {
    const { OCTO_CASE_TIMING_FILE: cases, OCTO_LAST_CASE_FILE: last } = process.env;
    const pending = new Map();
    for await (const { type, data } of events) {
        // Node uses the suite path as the name of the file-level container.
        if (data.name === data.file) continue;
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
                // Node 18.17+ emits enqueue/dequeue without data.type; only skip explicit suites.
                if (startedType !== 'suite') writeFileSync(last, JSON.stringify(data.name) + '\n');
            }
        } else if (type === 'test:pass' || type === 'test:fail') {
            if (data.details?.type === 'suite') continue;
            const status = data.skip || data.todo ? 'skip' : type === 'test:pass' ? 'pass' : 'fail';
            appendFileSync(cases, JSON.stringify({
                case_name: data.name,
                status,
                duration_ms: Math.round(data.details.duration_ms),
            }) + '\n');
        }
    }
}
