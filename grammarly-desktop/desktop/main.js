import { app, BrowserWindow, ipcMain, globalShortcut, safeStorage, shell } from 'electron';
import dotenv from 'dotenv';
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
let mainWindow = null;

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

  const requestBody = JSON.stringify(buildGeminiRequest({ text, tone }));
  const models = getModelCandidates(settings.model);
  const maxAttempts = 3;
  let lastError;

  for (let modelIndex = 0; modelIndex < models.length; modelIndex += 1) {
    const model = models[modelIndex];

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

function createWindow() {
  mainWindow = new BrowserWindow({
    width: 1100,
    height: 760,
    minWidth: 820,
    minHeight: 600,
    backgroundColor: '#f5f6fa',
    autoHideMenuBar: true,
    webPreferences: {
      preload: path.join(__dirname, 'preload.js'),
      contextIsolation: true,
      nodeIntegration: false,
      sandbox: true
    }
  });

  mainWindow.loadFile(path.join(__dirname, 'renderer', 'index.html'));
  mainWindow.on('closed', () => {
    mainWindow = null;
  });
}

function toggleWindow() {
  if (!mainWindow) {
    createWindow();
    return;
  }

  if (mainWindow.isMinimized()) mainWindow.restore();
  if (mainWindow.isVisible()) mainWindow.hide();
  else mainWindow.show();
  mainWindow.focus();
}

app.setAppUserModelId('com.example.writingassistant');

app.whenReady().then(() => {
  ipcMain.handle('get-settings', () => publicSettings());
  ipcMain.handle('save-settings', (_event, settings) => saveSettings(settings || {}));
  ipcMain.handle('review-text', (event, { text, tone }) =>
    reviewText(text, tone, (message) => event.sender.send('review-status', message))
  );
  ipcMain.handle('open-api-key-page', () => shell.openExternal(GEMINI_API_KEY_URL));

  createWindow();
  globalShortcut.register('CommandOrControl+Shift+G', toggleWindow);

  app.on('activate', () => {
    if (BrowserWindow.getAllWindows().length === 0) createWindow();
  });
});

app.on('window-all-closed', () => {
  if (process.platform !== 'darwin') app.quit();
});

app.on('will-quit', () => {
  globalShortcut.unregisterAll();
});
