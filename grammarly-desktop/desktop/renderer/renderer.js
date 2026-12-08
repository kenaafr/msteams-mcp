const editor = document.getElementById('editor');
const wordCount = document.getElementById('wordCount');
const tone = document.getElementById('tone');
const reviewButton = document.getElementById('reviewButton');
const fixAllButton = document.getElementById('fixAllButton');
const suggestionsContainer = document.getElementById('suggestions');
const status = document.getElementById('status');
const settingsButton = document.getElementById('settingsButton');
const settingsDialog = document.getElementById('settingsDialog');
const settingsForm = document.getElementById('settingsForm');
const apiKeyInput = document.getElementById('apiKey');
const modelInput = document.getElementById('model');
const cancelSettings = document.getElementById('cancelSettings');
const getApiKeyButton = document.getElementById('getApiKeyButton');
const desktopShortcutButton = document.getElementById('desktopShortcutButton');
const captureBanner = document.getElementById('captureBanner');
const exitCaptureButton = document.getElementById('exitCaptureButton');
const pasteBackButton = document.getElementById('pasteBackButton');

let currentSuggestions = [];
let captureMode = false;

function setStatus(message, type = '') {
  status.textContent = message;
  status.className = `status ${type}`.trim();
}

function setCaptureMode(active) {
  captureMode = active;
  captureBanner.hidden = !active;
  pasteBackButton.disabled = !active;
}

function exitCaptureMode() {
  window.writingAssistant.cancelCapture?.();
  setCaptureMode(false);
}

function updateWordCount() {
  const text = editor.value.trim();
  const count = text ? text.split(/\s+/).length : 0;
  wordCount.textContent = `${count} ${count === 1 ? 'word' : 'words'}`;
}

function findSuggestionRange(text, suggestion, fromEnd = false) {
  const original = String(suggestion.original ?? '');
  if (!original) return null;

  if (
    Number.isInteger(suggestion.start) &&
    Number.isInteger(suggestion.end) &&
    suggestion.end > suggestion.start &&
    text.slice(suggestion.start, suggestion.end) === original
  ) {
    return { start: suggestion.start, end: suggestion.end };
  }

  const index = fromEnd ? text.lastIndexOf(original) : text.indexOf(original);
  if (index === -1) return null;
  return { start: index, end: index + original.length };
}

function applySuggestion(suggestion, fromEnd = false) {
  const text = editor.value;
  const range = findSuggestionRange(text, suggestion, fromEnd);
  if (!range) {
    throw new Error('The original text could not be found. It may have already changed.');
  }

  editor.value =
    text.slice(0, range.start) +
    String(suggestion.replacement ?? '') +
    text.slice(range.end);

  currentSuggestions = currentSuggestions.filter((item) => item !== suggestion);
  updateWordCount();
  renderSuggestions();
}

function renderSuggestions() {
  fixAllButton.disabled = currentSuggestions.length === 0;
  suggestionsContainer.replaceChildren();

  if (currentSuggestions.length === 0) {
    const empty = document.createElement('div');
    empty.className = 'empty-state';
    empty.textContent = 'No suggestions yet. Paste some text and choose Review writing.';
    suggestionsContainer.appendChild(empty);
    return;
  }

  for (const suggestion of currentSuggestions) {
    const card = document.createElement('article');
    card.className = 'suggestion-card';

    const top = document.createElement('div');
    top.className = 'suggestion-top';

    const category = document.createElement('span');
    category.className = 'category';
    category.textContent = suggestion.category || 'suggestion';

    const message = document.createElement('p');
    message.className = 'suggestion-message';
    message.textContent = suggestion.message || 'Suggested improvement';

    const diff = document.createElement('div');
    diff.className = 'diff';

    if (suggestion.original) {
      const original = document.createElement('del');
      original.textContent = suggestion.original;
      diff.appendChild(original);
    }

    if (suggestion.replacement) {
      const replacement = document.createElement('ins');
      replacement.textContent = suggestion.replacement;
      diff.appendChild(replacement);
    }

    const actions = document.createElement('div');
    actions.className = 'card-actions';
    const applyButton = document.createElement('button');
    applyButton.type = 'button';
    applyButton.className = 'primary';
    applyButton.textContent = 'Apply';
    applyButton.addEventListener('click', () => {
      try {
        applySuggestion(suggestion);
        setStatus('Suggestion applied.', 'success');
      } catch (error) {
        setStatus(error.message, 'error');
      }
    });
    actions.appendChild(applyButton);

    card.append(top, category, message, diff, actions);
    suggestionsContainer.appendChild(card);
  }
}

async function reviewWriting() {
  const text = editor.value;
  if (!text.trim()) {
    setStatus('Add some text first.', 'error');
    return;
  }

  reviewButton.disabled = true;
  fixAllButton.disabled = true;
  setStatus('Reviewing your writing...');

  try {
    const result = await window.writingAssistant.reviewText(text, tone.value);
    currentSuggestions = Array.isArray(result.suggestions) ? result.suggestions : [];
    renderSuggestions();

    if (currentSuggestions.length === 0) {
      setStatus('No issues found. Nice work!', 'success');
    } else {
      setStatus(`${currentSuggestions.length} suggestion${currentSuggestions.length === 1 ? '' : 's'} found.`, 'success');
    }
  } catch (error) {
    currentSuggestions = [];
    renderSuggestions();
    setStatus(error.message || 'Review failed.', 'error');
  } finally {
    reviewButton.disabled = false;
    fixAllButton.disabled = currentSuggestions.length === 0;
  }
}

async function openSettings() {
  try {
    const settings = await window.writingAssistant.getSettings();
    apiKeyInput.value = '';
    apiKeyInput.placeholder = settings.hasApiKey
      ? 'A Gemini key is saved. Leave blank to keep it.'
      : 'Paste your Google AI Studio key';
    modelInput.value = settings.model || settings.defaultModel || 'gemini-4-hydrogen';
    settingsDialog.showModal();
  } catch (error) {
    setStatus(error.message || 'Could not load settings.', 'error');
  }
}

editor.addEventListener('input', updateWordCount);
editor.addEventListener('keydown', (event) => {
  if ((event.ctrlKey || event.metaKey) && event.key === 'Enter') {
    event.preventDefault();
    reviewWriting();
  }
});

reviewButton.addEventListener('click', reviewWriting);

fixAllButton.addEventListener('click', () => {
  const ordered = [...currentSuggestions].sort(
    (a, b) => Number(b.start ?? 0) - Number(a.start ?? 0)
  );

  try {
    for (const suggestion of ordered) {
      applySuggestion(suggestion, true);
    }
    setStatus('All suggestions applied.', 'success');
  } catch (error) {
    setStatus(error.message, 'error');
  }
});

document.getElementById('pasteButton').addEventListener('click', async () => {
  try {
    editor.value = await window.writingAssistant.pasteFromClipboard();
    updateWordCount();
    editor.focus();
  } catch (error) {
    setStatus(error.message || 'Could not paste from clipboard.', 'error');
  }
});

document.getElementById('copyButton').addEventListener('click', async () => {
  try {
    await window.writingAssistant.copyToClipboard(editor.value);
    setStatus('Copied to clipboard.', 'success');
  } catch (error) {
    setStatus(error.message || 'Could not copy text.', 'error');
  }
});

document.getElementById('clearButton').addEventListener('click', () => {
  editor.value = '';
  currentSuggestions = [];
  exitCaptureMode();
  updateWordCount();
  renderSuggestions();
  setStatus('Ready.');
  editor.focus();
});

settingsButton.addEventListener('click', openSettings);
cancelSettings.addEventListener('click', () => settingsDialog.close());

getApiKeyButton.addEventListener('click', async () => {
  try {
    await window.writingAssistant.openApiKeyPage();
  } catch (error) {
    setStatus(error.message || 'Could not open Google AI Studio.', 'error');
  }
});

settingsForm.addEventListener('submit', async (event) => {
  event.preventDefault();
  try {
    await window.writingAssistant.saveSettings({
      apiKey: apiKeyInput.value.trim() || undefined,
      model: modelInput.value.trim() || 'gemini-4-hydrogen'
    });
    settingsDialog.close();
    setStatus('Settings saved.', 'success');
  } catch (error) {
    setStatus(error.message || 'Could not save settings.', 'error');
  }
});

desktopShortcutButton.addEventListener('click', async () => {
  try {
    const shortcutPath = await window.writingAssistant.createDesktopShortcut();
    setStatus(`Desktop shortcut created: ${shortcutPath}`, 'success');
  } catch (error) {
    setStatus(error.message || 'Could not create the desktop shortcut.', 'error');
  }
});

exitCaptureButton.addEventListener('click', () => {
  exitCaptureMode();
  setStatus('Capture mode closed.');
});

pasteBackButton.addEventListener('click', async () => {
  pasteBackButton.disabled = true;
  setStatus('Pasting corrected text back into the original app...');
  try {
    await window.writingAssistant.pasteBackToOriginal(editor.value);
  } catch (error) {
    setStatus(error.message || 'Could not paste the text back.', 'error');
    pasteBackButton.disabled = !captureMode;
  }
});

window.writingAssistant.onCapturedText?.(({ text }) => {
  editor.value = text;
  currentSuggestions = [];
  setCaptureMode(true);
  updateWordCount();
  renderSuggestions();
  setStatus('Text captured. Review it, then choose Paste back.', 'success');
  editor.focus();
});

window.writingAssistant.onCaptureStatus?.(({ message, type }) => {
  setStatus(message, type);
});

window.writingAssistant.onPasteBackComplete?.(() => {
  setCaptureMode(false);
  setStatus('Corrected text pasted back into the original app.', 'success');
});

window.writingAssistant.onReviewStatus?.((message) => {
  setStatus(message);
});

updateWordCount();
renderSuggestions();
