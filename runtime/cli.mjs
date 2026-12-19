// @ts-check
import {fileURLToPath} from 'node:url';
import {spawnSync} from 'node:child_process';
import path from 'node:path';
import {canonicalRealpath, installedRoot, resolvePluginRoot} from './host-runtime.mjs';
import {windowsStatePath, profileCommand, manifestVersion} from './config.mjs';
import {cacheCheck, repair} from './plugin-root.mjs';
import {installState} from './install-state.mjs';
import {doctor} from './doctor.mjs';
import {runMapCli} from './lib/map.mjs';
import {runSetupCli} from './setup.mjs';
import {runInstallCli} from './install.mjs';

/** @param {string[]} args */
export function main([command = 'help', ...args]) {
  switch (command) {
    case 'version': console.log(manifestVersion()); return 0;
    case 'state-path': {
      if (process.platform === 'win32') {
        console.log(windowsStatePath());
        return 0;
      }
      // Use the workflow writer's namespace, including its hash fallback and failure handling.
      const result = spawnSync(path.join(installedRoot, 'scripts/state-manager.sh'), ['state_path'], {stdio: 'inherit'});
      if (result.error) throw result.error;
      return result.status ?? 1;
    }
    case 'root':
      if (['--help','-h'].includes(args[0])) console.log('Usage: octopus root [--help]\n\nPrint the canonical physical path of the installed Claude Octopus root.');
      else if (args[0]) { console.error('Unknown octopus root option: ' + args[0] + '\nUsage: octopus root [--help]'); return 2; }
      else {
        const root = resolvePluginRoot(installedRoot);
        if (!root) { console.error('Unable to resolve the Octopus plugin root.'); return 1; }
        console.log(root);
      }
      return 0;
    case 'profile': return profileCommand(args);
    case 'install-state': return installState(args);
    case 'repair': return repair(args);
    case 'check-cache':
    case 'cache-check': return cacheCheck(args);
    case 'doctor': return doctor(args);
    case 'adapt': {
      const root = resolvePluginRoot(installedRoot) || installedRoot;
      const result = spawnSync(
        process.execPath,
        [path.join(installedRoot, 'scripts', 'adapt.mjs'), '--root', root, ...args],
        {stdio: 'inherit', shell: false},
      );
      if (result.error) throw result.error;
      return result.status ?? 1;
    }
    case 'band-state': {
      const result = spawnSync(
        process.execPath,
        [path.join(installedRoot, 'scripts', 'band-state.mjs'), ...args],
        {stdio: 'inherit', shell: false},
      );
      if (result.error) throw result.error;
      return result.status ?? 1;
    }
    case 'statusline': {
      const result = spawnSync(
        process.execPath,
        [path.join(installedRoot, 'scripts', 'statusline-migrate.mjs'), ...args],
        {stdio: 'inherit', shell: false},
      );
      if (result.error) throw result.error;
      return result.status ?? 1;
    }
    case 'map': return runMapCli(args, process.env);
    case 'setup': return runSetupCli(args, process.env);
    case 'install': return runInstallCli(args, process.env);
    case '-h':
    case '--help':
    case 'help': console.log('Usage: octopus <root|version|state-path|profile|install-state|repair|cache-check|doctor|adapt|band-state|statusline|map|setup|install>'); return 0;
    default: console.error('Unknown octopus command: ' + command + '\nRun octopus help for available commands.'); return 2;
  }
}

if (process.argv[1] && canonicalRealpath(process.argv[1]) === canonicalRealpath(fileURLToPath(import.meta.url))) {
  try { process.exitCode = main(process.argv.slice(2)); }
  catch (error) { console.error(error instanceof Error ? error.message : String(error)); process.exitCode = 1; }
}
