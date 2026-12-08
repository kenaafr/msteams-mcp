import { app, BrowserWindow, ipcMain, globalShortcut, safeStorage } from 'electron';
import dotenv from 'dotenv';
import fs from 'node:fs';
import path from 'node:path';
import { fileURLToPath } from 'node:url';

dotenv.config();

const __dirname = path.dirname(fileURLToPath(import.meta.url));
let mainWindow = null;

const SYSTEM_PROMPT = `You are a precise writing assistant. Review the user's text for grammar, spelling, clarity, concision, and tone.

Return ONLY valid JSON in this exact shape:
{
  "summary": "one short sentence",
  "suggestions": [
    {
      "start": 0,
      "end": 0,
      "original": "exact text to replace",
      "replacement": "suggested replacement",
      "message": "short explanation",
      "category": "grammar | spelling | clarity | tone"
    }
  ]
}

Rules:
- start and end are zero-based UTF-16 character offsets into the original text.
- original must exactly match text.slice(start, end).
- Do not invent changes or rewrite the user's voice unnecessarily.
- If there are no issues, return an empty suggestions array.
- Keep messages concise and useful.`;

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
  let apiKey = process.env.OPENAI_API_KEY || '';

  if (stored.encryptedApiKey && safeStorage.isEncryptionAvailable()) {
    try {
      apiKey = safeStorage.decryptString(Buffer.from(stored.encryptedApiKey, 'base64'));
    } catch {
      apiKey = process.env.OPENAI_API_KEY || '';
    }
  }

  return {
    apiKey,
    model: stored.model || process.env.OPENAI_MODEL || 'gpt-4o-mini'
  };
}

function publicSettings() {
  const settings = loadSettings();
  return {
    hasApiKey: Boolean(settings.apiKey),
    model: settings.model,
    encryptionAvailable: safeStorage.isEncryptionAvailable()
  };
}

function saveSettings(settings) {
  const stored = readStoredSettings();
  let encryptedApiKey = stored.encryptedApiKey;

  if (settings.apiKey) {
    if (!safeStorage.isEncryptionAvailable()) {
      throw new Error('Windows DPAPI encryption is not available on this system.');
    }
    encryptedApiKey = safeStorage.encryptString(settings.apiKey).toString('base64');
  }

  const model = String(settings.model || 'gpt-4o-mini').trim() || 'gpt-4o-mini';
  fs.writeFileSync(
    settingsPath(),
    JSON.stringify({ encryptedApiKey, model }, null, 2),
    { mode: 0o600 }
  );

  return publicSettings();
}

function normalizeSuggestions(value) {
  if (!Array.isArray(value)) return [];

  return value
    .filter((item) => item && typeof item === 'object')
    .map((item) => ({
      start: Number.isInteger(item.start) ? item.start : undefined,
      end: Number.isInteger(item.end) ? item.end : undefined,
      original: String(item.original ?? ''),
      replacement: String(item.replacement ?? ''),
      message: String(item.message ?? 'Suggested improvement'),
      category: String(item.category ?? 'clarity')
    }))
    .filter((item) => item.original && item.replacement !== undefined);
}

async function reviewText(text, tone) {
  if (typeof text !== 'string' || !text.trim()) {
    throw new Error('Add some text before running a review.');
  }
  if (text.length > 20000) {
    throw new Error('Please keep each review under 20,000 characters.');
  }

  const settings = loadSettings();
  if (!settings.apiKey) {
    throw new Error('Add your OpenAI API key in Settings first.');
  }

  const response = await fetch('https://api.openai.com/v1/chat/completions', {
    method: 'POST',
    headers: {
      Authorization: `Bearer ${settings.apiKey}`,
      'Content-Type': 'application/json'
    },
    body: JSON.stringify({
      model: settings.model,
      temperature: 0.2,
      response_format: { type: 'json_object' },
      messages: [
        { role: 'system', content: SYSTEM_PROMPT },
        {
          role: 'user',
          content: JSON.stringify({
            text,
            tone: tone || 'neutral'
          })
        }
      ]
    })
  });

  if (!response.ok) {
    let detail = '';
    try {
      const errorBody = await response.json();
      detail = errorBody?.error?.message || '';
    } catch {
      // Ignore non-JSON error bodies.
    }
    throw new Error(`OpenAI request failed (${response.status}). ${detail}`.trim());
  }

  const data = await response.json();
  const content = data?.choices?.[0]?.message?.content;
  if (!content) {
    throw new Error('OpenAI returned an empty response.');
  }

  let parsed;
  try {
    parsed = JSON.parse(content);
  } catch {
    throw new Error('OpenAI returned invalid JSON. Try again.');
  }

  return {
    summary: String(parsed.summary ?? ''),
    suggestions: normalizeSuggestions(parsed.suggestions)
  };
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
  ipcMain.handle('review-text', (_event, { text, tone }) => reviewText(text, tone));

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
