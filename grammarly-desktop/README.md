# Writing Assistant Desktop

A Windows desktop writing assistant built with Electron and the Google Gemini API. It provides grammar, spelling, clarity, and tone suggestions in a simple two-panel editor.

This is an original MVP, not a clone of Grammarly's branding or interface.

## Features

- Grammar, spelling, clarity, concision, and tone suggestions
- Seven tone modes: Kena, neutral, professional, friendly, confident, concise, academic
- Apply one suggestion or fix all
- Clipboard paste and copy
- Word count
- Global show/hide shortcut: `Ctrl + Shift + G`
- Global selected-text capture shortcut: `Ctrl + Alt + G`
- Windows system tray with quick actions
- Close-to-tray behaviour on Windows
- Review shortcut inside the editor: `Ctrl + Enter`
- Gemini API key encrypted at rest with Windows DPAPI through Electron `safeStorage`
- Structured JSON responses with validated character offsets
- Automatic retries for temporary Gemini errors, with a free backup model
- Low-latency thinking settings for faster reviews

## Requirements

- Windows 10 or 11
- Node.js 20+
- A free Gemini API key from [Google AI Studio](https://aistudio.google.com/apikey)

Google's Free Tier has rate limits and model availability can change. Check your current limits in [Google AI Studio](https://aistudio.google.com/). The model ID is configurable in Settings.

## Run in development

```powershell
cd grammarly-desktop
npm install
Copy-Item .env.example .env
```

Edit `.env` and add your key:

```env
GEMINI_API_KEY=your-gemini-api-key
GEMINI_MODEL=gemini-4-hydrogen
```

Then start the app:

```powershell
npm run dev
```

You can also skip `.env` and enter the API key in the app's **Settings** window. Settings includes buttons to open Google AI Studio's API key page and create a Windows desktop shortcut.

## Quick Windows access

- `Ctrl + Shift + G` — show or hide Writing Assistant
- `Ctrl + Alt + G` — capture selected text from another app
- `Ctrl + Enter` — review text inside the editor
- Click the system tray icon to open the app
- Closing the window keeps Writing Assistant running in the tray; use **Quit** from the tray menu to exit completely
- The Windows installer creates Start Menu and desktop shortcuts automatically

## Selected-text mode

1. Select text in another Windows app.
2. Press `Ctrl + Alt + G`.
3. Review the captured text in Writing Assistant.
4. Apply any suggestions.
5. Click **Paste back** to return the corrected text to the original app.

This uses the Windows clipboard and restores the previous clipboard contents afterwards. It pastes plain text, so rich formatting may not be preserved in apps such as Word. Some protected or custom apps may block synthetic copy/paste shortcuts.

### Troubleshooting: Electron failed to install correctly

Newer npm versions block dependency install scripts until they are approved. Electron needs its postinstall script to download the desktop binary. The `start`, `dev`, and `build` commands now check for the Electron binary and run its installer automatically if it is missing.

If you see `Electron failed to install correctly`, run:

```powershell
npm install-scripts approve electron
npm rebuild electron
npm run dev
```

If the binary is still missing, clear any skip flag and run Electron's installer directly:

```powershell
Remove-Item Env:ELECTRON_SKIP_BINARY_DOWNLOAD -ErrorAction SilentlyContinue
node node_modules\electron\install.js
npm run dev
```

Do not run `npm audit fix --force` just to resolve the audit summary; it can introduce breaking dependency upgrades.

### Troubleshooting: Gemini 503 / high demand

A `503` means Google's model is temporarily overloaded. The app automatically retries transient errors with exponential backoff, then tries `gemini-3.5-flash-lite` as a free backup model. If all attempts fail, wait a minute and click **Review writing** again.

## Kena mode

**Kena** is a built-in rewriting mode distilled from the supplied writing-style files. It aims for an ambitious academic voice with conceptual precision, mechanism-grounding, embedded short quotations, controlled connectives, and differentiated comparative argument.

The mode is instructed to preserve meaning, avoid invented quotations or critics, avoid unsupported character-interiority claims, and adapt the style when the input is not academic or literary. The raw personal source documents are not bundled with the app; only the distilled style instructions are included.

To use it, choose **Kena** in the Tone dropdown, paste your text, and click **Review writing**.

## Build a Windows installer

```powershell
npm run build
```

The installer is written to `dist/`.

## Tests

```powershell
npm test
```

The tests cover Gemini request construction, response parsing, suggestion offset normalization, and common API errors without making network requests.

## How it works

1. The renderer sends text to Electron's main process through a narrow preload API.
2. The main process calls Gemini's `generateContent` REST endpoint with the API key in the `x-goog-api-key` header.
3. Gemini is asked for schema-constrained JSON containing suggestion offsets, original text, replacements, explanations, and categories.
4. The main process validates or recovers every suggestion's character range before returning it to the editor.
5. The renderer validates the suggested range again before applying a change.
6. The API key never enters the renderer and is encrypted with Windows DPAPI when saved through Settings.

## Privacy and cost notes

- Text is sent to Google only when you click **Review writing**.
- The app does not send text in the background.
- API keys are stored using Windows DPAPI when saved in Settings.
- During development, a key in `.env` is read by the main process and is not exposed to the renderer.
- Google's Free Tier has rate limits. Google states that content submitted through the Free Tier may be used to improve its products; do not use it for sensitive writing.
- The app uses `gemini-4-hydrogen` by default because it is listed on the Free Tier at the time of writing. If Google changes availability, update the model in Settings.
- Any OpenAI key saved by an earlier version is intentionally ignored rather than sent to Google.

## MVP limitations

- No system-wide text capture inside other apps yet.
- No local/offline model support yet.
- No custom style guide or brand voice memory.
- AI suggestions should still be reviewed before accepting.

## Good next features

- Global shortcut to capture selected text from the active app
- Local model support through Ollama
- Custom style guides and banned-word lists
- Suggestion history and undo
- Document import/export
