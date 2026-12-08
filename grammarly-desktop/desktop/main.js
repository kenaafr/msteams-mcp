import {
  app,
  BrowserWindow,
  ipcMain,
  globalShortcut,
  safeStorage,
  shell,
  Tray,
  Menu,
  nativeImage,
  clipboard
} from 'electron';
import dotenv from 'dotenv';
import { spawnSync } from 'node:child_process';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import {
  DEFAULT_MODEL,
  GEMINI_API_KEY_URL,
  GEMINI_API_URL,
  buildGeminiRequest,
  formatGeminiError,
  getModelCandidates,
  isTransientStatus,
  normalizeSuggestions,
  parseGeminiResponse
} from './gemini.js';

dotenv.config();

const __dirname = path.dirname(fileURLToPath(import.meta.url));
const projectRoot = path.resolve(__dirname, '..');
const iconPath = path.join(__dirname, 'assets', 'icon.png');
const icoPath = path.join(__dirname, 'assets', 'icon.ico');
const TOGGLE_SHORTCUT = 'CommandOrControl+Shift+G';
const CAPTURE_SHORTCUT = 'CommandOrControl+Alt+G';

let mainWindow = null;
let tray = null;
let isQuitting = false;
let captureInProgress = false;
let capturedWindowHandle = null;
let capturedClipboardSnapshot = null;

function settingsPath() {
  return path.join(app.getPath('userData'), 'settings.json');
}

function readStoredSettings() {
  try {
    return JSON.parse(fs.readFileSync(settingsPath(), 'utf8'));
  } catch {
    return {};
  }
}

function loadSettings() {
  const stored = readStoredSettings();
  let apiKey = process.env.GEMINI_API_KEY || '';

  if (stored.geminiEncryptedApiKey && safeStorage.isEncryptionAvailable()) {
    try {
      apiKey = safeStorage.decryptString(Buffer.from(stored.geminiEncryptedApiKey, 'base64'));
    } catch {
      apiKey = process.env.GEMINI_API_KEY || '';
    }
  }

  return {
    apiKey,
    model:
      stored.provider === 'gemini' && stored.model
        ? stored.model
        : process.env.GEMINI_MODEL || DEFAULT_MODEL
  };
}

function publicSettings() {
  const settings = loadSettings();
  return {
    provider: 'gemini',
    hasApiKey: Boolean(settings.apiKey),
    model: settings.model,
    defaultModel: DEFAULT_MODEL,
    apiKeyUrl: GEMINI_API_KEY_URL,
    encryptionAvailable: safeStorage.isEncryptionAvailable()
  };
}

function saveSettings(settings) {
  const stored = readStoredSettings();
  let geminiEncryptedApiKey = stored.geminiEncryptedApiKey;

  if (settings.apiKey) {
    if (!safeStorage.isEncryptionAvailable()) {
      throw new Error('Windows DPAPI encryption is not available on this system.');
    }
    geminiEncryptedApiKey = safeStorage.encryptString(settings.apiKey).toString('base64');
  }

  const model = String(settings.model || DEFAULT_MODEL).trim() || DEFAULT_MODEL;
  fs.writeFileSync(
    settingsPath(),
    JSON.stringify({ provider: 'gemini', geminiEncryptedApiKey, model }, null, 2),
    { mode: 0o600 }
  );

  return publicSettings();
}

function sleep(milliseconds) {
  return new Promise((resolve) => setTimeout(resolve, milliseconds));
}

function reportProgress(onProgress, message) {
  if (typeof onProgress === 'function') onProgress(message);
}

async function reviewText(text, tone, onProgress) {
  if (typeof text !== 'string' || !text.trim()) {
    throw new Error('Add some text before running a review.');
  }
  if (text.length > 20000) {
    throw new Error('Please keep each review under 20,000 characters.');
  }

  const settings = loadSettings();
  if (!settings.apiKey) {
    throw new Error('Add your free Gemini API key in Settings first.');
  }

  const models = getModelCandidates(settings.model);
  const maxAttempts = 3;
  let lastError;

  for (let modelIndex = 0; modelIndex < models.length; modelIndex += 1) {
    const model = models[modelIndex];
    const requestBody = JSON.stringify(buildGeminiRequest({ text, tone, model }));

    for (let attempt = 0; attempt < maxAttempts; attempt += 1) {
      let response;
      try {
        response = await fetch(`${GEMINI_API_URL}/${encodeURIComponent(model)}:generateContent`, {
          method: 'POST',
          headers: {
            'x-goog-api-key': settings.apiKey,
            'Content-Type': 'application/json'
          },
          body: requestBody,
          signal: AbortSignal.timeout(60000)
        });
      } catch (error) {
        lastError = new Error(
          error?.name === 'TimeoutError'
            ? 'Gemini took too long to respond. Try again.'
            : 'Could not reach Gemini. Check your internet connection and try again.'
        );

        if (attempt < maxAttempts - 1) {
          const delay = Math.round(1500 * 2 ** attempt + Math.random() * 500);
          reportProgress(onProgress, `Connection issue. Retrying in ${Math.ceil(delay / 1000)}s...`);
          await sleep(delay);
          continue;
        }
        break;
      }

      if (response.ok) {
        const data = await response.json();
        const parsed = parseGeminiResponse(data);
        return {
          summary: parsed.summary,
          suggestions: normalizeSuggestions(parsed.suggestions, text)
        };
      }

      let errorBody;
      try {
        errorBody = await response.json();
      } catch {
        // Ignore non-JSON error bodies.
      }

      lastError = new Error(formatGeminiError(response.status, errorBody));

      if (!isTransientStatus(response.status)) {
        throw lastError;
      }

      if (attempt < maxAttempts - 1) {
        const delay = Math.round(1500 * 2 ** attempt + Math.random() * 500);
        reportProgress(onProgress, `Gemini is busy (${response.status}). Retrying in ${Math.ceil(delay / 1000)}s...`);
        await sleep(delay);
      }
    }

    if (modelIndex < models.length - 1) {
      reportProgress(onProgress, 'Still busy. Trying a backup Gemini model...');
    }
  }

  throw lastError || new Error('Gemini is busy right now. Please try again in a minute.');
}

function runPowerShell(script) {
  const result = spawnSync('powershell.exe', ['-NoProfile', '-STA', '-Command', script], {
    encoding: 'utf8',
    windowsHide: true
  });

  if (result.error) {
    throw new Error(`Windows automation failed: ${result.error.message}`);
  }
  if (result.status !== 0) {
    throw new Error(result.stderr.trim() || 'Windows automation failed.');
  }

  return result.stdout.trim();
}

function snapshotClipboard() {
  const snapshot = new Map();
  for (const format of clipboard.availableFormats()) {
    try {
      const buffer = clipboard.readBuffer(format);
      if (buffer && buffer.length > 0) snapshot.set(format, buffer);
    } catch {
      // Some clipboard formats cannot be read as buffers.
    }
  }
  return snapshot;
}

function restoreClipboard(snapshot) {
  try {
    clipboard.clear();
  } catch {
    // Ignore clipboard cleanup failures.
  }

  for (const [format, buffer] of snapshot) {
    try {
      clipboard.writeBuffer(format, buffer);
    } catch {
      // Ignore formats Windows/Electron cannot restore.
    }
  }
}

function sendCaptureStatus(message, type = '') {
  mainWindow?.webContents.send('capture-status', { message, type });
}

function showWindow() {
  if (!mainWindow || mainWindow.isDestroyed()) {
    createWindow();
  } else {
    if (mainWindow.isMinimized()) mainWindow.restore();
    mainWindow.show();
  }
  mainWindow.focus();
}

function buildCopySelectionScript() {
  return [
    'Add-Type -AssemblyName System.Windows.Forms',
    'Add-Type -TypeDefinition @"',
    'using System;',
    'using System.Runtime.InteropServices;',
    'public class WritingAssistantWin32 {',
    '  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();',
    '}',
    '"@',
    '$handle = [WritingAssistantWin32]::GetForegroundWindow()',
    "[System.Windows.Forms.SendKeys]::SendWait('^c')",
    'Write-Output $handle.ToInt64()'
  ].join('\n');
}

function buildPasteScript(handle) {
  if (!/^\d+$/.test(String(handle))) {
    throw new Error('The original application window could not be restored.');
  }

  return [
    'Add-Type -AssemblyName System.Windows.Forms',
    'Add-Type -TypeDefinition @"',
    'using System;',
    'using System.Runtime.InteropServices;',
    'public class WritingAssistantWin32 {',
    '  [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr hWnd);',
    '  [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();',
    '}',
    '"@',
    `$handle = [IntPtr][long]'${handle}'`,
    '[WritingAssistantWin32]::SetForegroundWindow($handle) | Out-Null',
    'Start-Sleep -Milliseconds 120',
    'if ([WritingAssistantWin32]::GetForegroundWindow().ToInt64() -ne $handle.ToInt64()) { throw "Could not return focus to the original app." }',
    "[System.Windows.Forms.SendKeys]::SendWait('^v')"
  ].join('\n');
}

async function captureSelectedText() {
  if (process.platform !== 'win32') {
    sendCaptureStatus('Selected-text capture is currently Windows-only.', 'error');
    return;
  }
  if (captureInProgress) return;
  if (mainWindow?.isFocused()) {
    sendCaptureStatus('Select text in another app first, then press Ctrl+Alt+G.', 'error');
    return;
  }

  captureInProgress = true;
  const snapshot = snapshotClipboard();

  try {
    const handle = runPowerShell(buildCopySelectionScript());
    await sleep(180);
    const text = clipboard.readText();
    restoreClipboard(snapshot);

    if (!text.trim()) {
      sendCaptureStatus('No text was copied. Select some text and try again.', 'error');
      return;
    }
    if (!/^\d+$/.test(handle)) {
      throw new Error('The original application window could not be identified.');
    }

    capturedWindowHandle = handle;
    capturedClipboardSnapshot = snapshot;
    showWindow();
    mainWindow.webContents.send('captured-text', { text });
  } catch (error) {
    restoreClipboard(snapshot);
    sendCaptureStatus(error.message || 'Could not capture the selected text.', 'error');
  } finally {
    captureInProgress = false;
  }
}

async function pasteBackToOriginal(text) {
  if (!capturedWindowHandle) {
    throw new Error('Capture text from another app first.');
  }

  const snapshot = capturedClipboardSnapshot || snapshotClipboard();
  try {
    clipboard.writeText(text);
    await sleep(80);
    runPowerShell(buildPasteScript(capturedWindowHandle));
    await sleep(120);
    restoreClipboard(snapshot);
    capturedWindowHandle = null;
    capturedClipboardSnapshot = null;
    mainWindow?.webContents.send('paste-back-complete');
  } catch (error) {
    restoreClipboard(snapshot);
    throw error;
  }
}

function cancelCapture() {
  capturedWindowHandle = null;
  capturedClipboardSnapshot = null;
}

function powershellQuote(value) {
  return `'${String(value).replaceAll("'", "''")}'`;
}

function createDesktopShortcut() {
  if (process.platform !== 'win32') {
    throw new Error('Desktop shortcuts are currently Windows-only.');
  }

  const shortcutPath = path.join(app.getPath('desktop'), 'Writing Assistant.lnk');
  const packaged = app.isPackaged;
  const targetPath = packaged
    ? process.execPath
    : process.env.ComSpec || 'C:\\Windows\\System32\\cmd.exe';
  const args = packaged ? '' : `/c "cd /d "${projectRoot}" && npm run dev"`;
  const workingDirectory = packaged ? path.dirname(process.execPath) : projectRoot;
  const shortcutIcon = fs.existsSync(icoPath) ? icoPath : process.execPath;

  const script = [
    '$WshShell = New-Object -ComObject WScript.Shell',
    `$Shortcut = $WshShell.CreateShortcut(${powershellQuote(shortcutPath)})`,
    `$Shortcut.TargetPath = ${powershellQuote(targetPath)}`,
    `$Shortcut.Arguments = ${powershellQuote(args)}`,
    `$Shortcut.WorkingDirectory = ${powershellQuote(workingDirectory)}`,
    `$Shortcut.IconLocation = ${powershellQuote(shortcutIcon)}`,
    "$Shortcut.Description = 'Open Writing Assistant'",
    '$Shortcut.Save()'
  ].join('\n');

  runPowerShell(script);
  return shortcutPath;
}

function createTray() {
  const icon = nativeImage.createFromPath(iconPath).resize({ width: 32, height: 32 });
  tray = new Tray(icon);
  tray.setToolTip('Writing Assistant');
  tray.setContextMenu(
    Menu.buildFromTemplate([
      { label: 'Open Writing Assistant', click: showWindow },
      { label: 'Capture selected text (Ctrl+Alt+G)', click: captureSelectedText },
      { type: 'separator' },
      {
        label: 'Quit',
        click: () => {
          isQuitting = true;
          app.quit();
        }
      }
    ])
  );
  tray.on('click', showWindow);
}

function createWindow() {
  mainWindow = new BrowserWindow({
    width: 1100,
    height: 760,
    minWidth: 820,
    minHeight: 600,
    backgroundColor: '#f5f6fa',
    autoHideMenuBar: true,
    icon: iconPath,
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true
    }
  });

  mainWindow.loadFile(path.join(__dirname, 'renderer', 'index.html'));
  mainWindow.on('close', (event) => {
    if (process.platform === 'win32' && !isQuitting) {
      event.preventDefault();
      mainWindow.hide();
    }
  });

  mainWindow.on('closed', () => {
    mainWindow = null;
  });
}

function toggleWindow() {
  if (!mainWindow || mainWindow.isDestroyed()) {
    showWindow();
    return;
  }

  if (mainWindow.isMinimized()) mainWindow.restore();
  if (mainWindow.isVisible()) mainWindow.hide();
  else mainWindow.show();
  mainWindow.focus();
}

app.setAppUserModelId('com.example.writingassistant');

if (!app.requestSingleInstanceLock()) {
  app.quit();
} else {
  app.on('second-instance', showWindow);

  app.whenReady().then(() => {
    ipcMain.handle('get-settings', () => publicSettings());
    ipcMain.handle('save-settings', (_event, settings) => saveSettings(settings || {}));
    ipcMain.handle('review-text', (event, { text, tone }) =>
      reviewText(text, tone, (message) => event.sender.send('review-status', message))
    );
    ipcMain.handle('open-api-key-page', () => shell.openExternal(GEMINI_API_KEY_URL));
    ipcMain.handle('create-desktop-shortcut', () => createDesktopShortcut());
    ipcMain.handle('paste-back-to-original', (_event, text) => pasteBackToOriginal(text));
    ipcMain.handle('cancel-capture', () => cancelCapture());

    createWindow();
    createTray();
    globalShortcut.register(TOGGLE_SHORTCUT, toggleWindow);
    globalShortcut.register(CAPTURE_SHORTCUT, captureSelectedText);

    app.on('activate', () => {
      if (BrowserWindow.getAllWindows().length === 0) createWindow();
    });
  });
}

app.on('before-quit', () => {
  isQuitting = true;
});

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') app.quit();
});

app.on('will-quit', () => {
  globalShortcut.unregisterAll();
});
