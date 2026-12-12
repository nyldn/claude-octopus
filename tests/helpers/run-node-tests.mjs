// Runs zero-dependency node:test unit suites directly.
// Requires Node.js >= 18.17.0 (JSONL case timing via node-case-reporter.mjs requires >= 22.15.0).
import { readdirSync, realpathSync } from 'node:fs';
import { join } from 'node:path';
import { spawn } from 'node:child_process';
import { constants } from 'node:os';

const [nodeMajor, nodeMinor] = process.versions.node.split('.').map(part => Number.parseInt(part, 10));
if (!(nodeMajor > 18 || (nodeMajor === 18 && nodeMinor >= 17))) {
    console.error(`Node unit tests require Node.js >= 18.17.0 (found ${process.versions.node}).`);
    process.exitCode = 2;
} else {
    const unitDir = realpathSync(new URL('../unit/', import.meta.url));
    const suites = readdirSync(unitDir, { withFileTypes: true })
        .filter(entry => entry.isFile() && entry.name.endsWith('.test.mjs'))
        .map(entry => entry.name)
        .sort();
    const args = process.argv.slice(2);
    const unitPrefix = unitDir.replaceAll('\\', '/') + '/';
    const filters = args.filter(arg => arg !== '--list').map(arg => {
        const path = arg.replaceAll('\\', '/').replace(/^(?:\.\/)+/, '');
        if (path.startsWith(unitPrefix)) return path.slice(unitPrefix.length);
        return path.replace(/^(?:tests\/)?unit\//, '');
    });

    if (filters.some(name => !suites.includes(name))) {
        console.error('Usage: run-node-tests.mjs [--list] [suite.test.mjs ...]');
        process.exitCode = 2;
    } else {
        const selected = filters.length ? suites.filter(name => filters.includes(name)) : suites;
        if (args.includes('--list')) {
            for (const suite of selected) console.log('unit/' + suite);
        } else if (selected.length === 0) {
            console.error('No Node unit suites found.');
            process.exitCode = 2;
        } else {
            const env = { ...process.env };
            // Run every case independently of the caller's node:test settings.
            delete env.NODE_TEST_CONTEXT;
            delete env.NODE_OPTIONS;

            // On POSIX, signal the test runner and its workers together, including on HUP.
            const ownGroup = process.platform !== 'win32';
            let child;
            const signals = ['SIGINT', 'SIGTERM', 'SIGHUP'];
            let caughtSignal;
            function forwardSignal(signal) {
                caughtSignal ??= signal;
                if (!child?.pid) return;
                try {
                    if (ownGroup) process.kill(-child.pid, signal);
                    else child.kill(signal);
                } catch (error) {
                    if (error.code !== 'ESRCH') throw error;
                }
            }

            for (const signal of signals) process.on(signal, forwardSignal);
            child = spawn(process.execPath, ['--test', ...selected.map(name => join(unitDir, name))], {
                env, stdio: 'inherit', detached: ownGroup,
            });
            child.on('error', error => console.error(error.message));
            child.once('close', (code, signal) => {
                for (const name of signals) process.removeListener(name, forwardSignal);
                const termination = caughtSignal ?? signal;
                process.exitCode = termination ? 128 + constants.signals[termination] : code ?? 1;
            });
        }
    }
}
