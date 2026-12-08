# Writing Assistant Desktop

A Windows desktop writing assistant built with Electron and the OpenAI API. It provides grammar, spelling, clarity, and tone suggestions in a simple two-panel editor.

This is an original MVP, not a clone of Grammarly's branding or interface.

## Features

- Grammar, spelling, clarity, concision, and tone suggestions
- Six tone modes: neutral, professional, friendly, confident, concise, academic
- Apply one suggestion or fix all
- Clipboard paste and copy
- Word count
- Global show/hide shortcut: `Ctrl + Shift + G`
- Review shortcut inside the editor: `Ctrl + Enter`
- API key encrypted at rest with Windows DPAPI through Electron `safeStorage`

## Requirements

- Windows 10 or 11
- Node.js 20+
- An OpenAI API key

## Run in development

```powershell
cd grammarly-desktop
npm install
Copy-Item .env.example .env
```

Edit `.env` and add your key:

```env
OPENAI_API_KEY=your-openai-api-key
OPENAI_MODEL=gpt-4o-mini
```

Then start the app:

```powershell
npm run dev
```

You can also skip `.env` and enter the API key in the app's **Settings** window.

## Build a Windows installer

```powershell
npm run build
```

The installer is written to `dist/`.

## How it works

1. The renderer sends text to Electron's main process through a narrow preload API.
2. The main process calls OpenAI's Chat Completions API.
3. The model returns strict JSON containing suggestion offsets, original text, replacements, explanations, and categories.
4. The renderer validates the suggested range before applying a change.
5. The API key never enters the renderer and is encrypted with Windows DPAPI when saved through Settings.

## Privacy notes

- Text is sent to OpenAI only when you click **Review writing**.
- The app does not send text in the background.
- API keys are stored using Windows DPAPI when saved in Settings.
- During development, a key in `.env` is read by the main process and is not exposed to the renderer.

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
