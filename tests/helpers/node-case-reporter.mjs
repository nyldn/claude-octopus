// Used alongside TAP in the Bash runner when JSONL case timing is enabled.
import { appendFileSync, writeFileSync } from 'node:fs';

export default async function* reportCases(events) {
    const { OCTO_CASE_TIMING_FILE: cases, OCTO_LAST_CASE_FILE: last } = process.env;
    for await (const { type, data } of events) {
        // File-level failures belong to the suite result.
        if (data.name === data.file || data.details?.type === 'suite') continue;
        if (type === 'test:start') {
            writeFileSync(last, JSON.stringify(data.name) + '\n');
        } else if (type === 'test:pass' || type === 'test:fail') {
            const status = data.skip || data.todo ? 'skip' : type === 'test:pass' ? 'pass' : 'fail';
            appendFileSync(cases, JSON.stringify({
                case_name: data.name,
                status,
                duration_ms: Math.round(data.details.duration_ms),
            }) + '\n');
        }
    }
}
