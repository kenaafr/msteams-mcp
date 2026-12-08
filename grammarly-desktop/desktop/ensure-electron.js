import fs from 'node:fs';
import path from 'node:path';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

const projectRoot = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..');
const electronDir = path.join(projectRoot, 'node_modules', 'electron');
const installerPath = path.join(electronDir, 'install.js');

const platformPath =
  process.platform === 'win32'
    ? 'electron.exe'
    : process.platform === 'darwin'
      ? 'Electron.app/Contents/MacOS/Electron'
      : 'electron';

const executablePath = path.join(electronDir, 'dist', platformPath);

if (fs.existsSync(executablePath)) {
  process.exit(0);
}

if (!fs.existsSync(installerPath)) {
  console.error('Electron package is missing. Run npm install first.');
  process.exit(1);
}

// Some environments set this globally, which makes Electron's installer exit
// immediately without downloading the desktop binary.
delete process.env.ELECTRON_SKIP_BINARY_DOWNLOAD;

console.log('Electron binary is missing. Downloading it now...');

const result = spawnSync(process.execPath, [installerPath], {
  cwd: projectRoot,
  env: process.env,
  stdio: 'inherit'
});

if (result.status !== 0 || !fs.existsSync(executablePath)) {
  console.error('Electron installation failed. Try running: npm rebuild electron');
  process.exit(1);
}
