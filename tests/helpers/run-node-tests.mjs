import { readdirSync, realpathSync } from 'node:fs';
import { join } from 'node:path';
import { spawnSync } from 'node:child_process';

const unitDir = realpathSync(new URL('../unit/', import.meta.url));
const suites = readdirSync(unitDir, { withFileTypes: true })
    .filter(entry => entry.isFile() && entry.name.endsWith('.test.mjs'))
    .map(entry => entry.name)
    .sort();
const args = process.argv.slice(2);
const filters = args.filter(arg => arg !== '--list')
    .map(arg => arg.replace(/^(?:tests\/)?unit\//, ''));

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
        // A caller can itself be a node:test worker. Start an independent run.
        delete env.NODE_TEST_CONTEXT;
        const result = spawnSync(process.execPath, ['--test', ...selected.map(name => join(unitDir, name))], {
            env, stdio: 'inherit',
        });
        if (result.error) console.error(result.error.message);
        process.exitCode = result.status ?? 1;
    }
}
