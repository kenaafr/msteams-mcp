import test from 'node:test';
import assert from 'node:assert/strict';
import {
  DEFAULT_MODEL,
  buildGeminiRequest,
  formatGeminiError,
  getModelCandidates,
  isTransientStatus,
  normalizeSuggestions,
  parseGeminiResponse,
  thinkingConfigForModel
} from '../desktop/gemini.js';

test('uses a current Free Tier model by default', () => {
  assert.equal(DEFAULT_MODEL, 'gemini-4-hydrogen');
});

test('builds a unique model list with a free fallback', () => {
  assert.deepEqual(getModelCandidates('gemini-4-hydrogen'), [
    'gemini-4-hydrogen',
    'gemini-3.5-flash-lite'
  ]);
  assert.deepEqual(getModelCandidates('gemini-3.5-flash-lite'), ['gemini-3.5-flash-lite']);
});

test('retries only transient HTTP statuses', () => {
  for (const status of [408, 429, 500, 502, 503, 504]) {
    assert.equal(isTransientStatus(status), true);
  }
  for (const status of [400, 401, 403, 404]) {
    assert.equal(isTransientStatus(status), false);
  }
});

test('uses fast thinking settings for the default and backup models', () => {
  assert.deepEqual(thinkingConfigForModel('gemini-4-hydrogen'), { thinkingLevel: 'low' });
  assert.deepEqual(thinkingConfigForModel('gemini-3.5-flash-lite'), { thinkingLevel: 'minimal' });
  assert.deepEqual(thinkingConfigForModel('gemini-3.8-flash'), { thinkingLevel: 'low' });
});

test('builds a Gemini request with structured JSON output', () => {
  const request = buildGeminiRequest({
    text: 'She go to school.',
    tone: 'professional',
    model: 'gemini-4-hydrogen'
  });

  assert.equal(request.systemInstruction.parts[0].text.includes('writing assistant'), true);
  assert.equal(request.contents[0].role, 'user');
  assert.deepEqual(JSON.parse(request.contents[0].parts[0].text), {
    text: 'She go to school.',
    tone: 'professional'
  });
  assert.equal(request.generationConfig.responseMimeType, 'application/json');
  assert.equal(request.generationConfig.responseSchema.type, 'OBJECT');
  assert.equal(request.generationConfig.responseSchema.required.includes('suggestions'), true);
  assert.deepEqual(request.generationConfig.thinkingConfig, { thinkingLevel: 'low' });
});

test('adds the Kena style instructions only in Kena mode', () => {
  const kenaRequest = buildGeminiRequest({ text: 'A sentence.', tone: 'kena' });
  const normalRequest = buildGeminiRequest({ text: 'A sentence.', tone: 'neutral' });

  assert.match(kenaRequest.systemInstruction.parts[0].text, /KENA MODE/);
  assert.match(kenaRequest.systemInstruction.parts[0].text, /Never invent or approximate quotations/);
  assert.doesNotMatch(normalRequest.systemInstruction.parts[0].text, /KENA MODE/);
});

test('parses Gemini response parts and ignores thought parts', () => {
  const result = parseGeminiResponse({
    candidates: [
      {
        finishReason: 'STOP',
        content: {
          parts: [
            { thought: true, text: 'internal reasoning' },
            { text: '{"summary":"One fix.",' },
            { text: '"suggestions":[]}' }
          ]
        }
      }
    ]
  });

  assert.equal(result.summary, 'One fix.');
  assert.deepEqual(result.suggestions, []);
});

test('accepts JSON wrapped in a markdown fence', () => {
  const result = parseGeminiResponse({
    candidates: [
      {
        finishReason: 'STOP',
        content: {
          parts: [{ text: '```json\n{"summary":"OK","suggestions":[]}\n```' }]
        }
      }
    ]
  });

  assert.equal(result.summary, 'OK');
});

test('reports blocked and empty responses clearly', () => {
  assert.throws(
    () => parseGeminiResponse({ promptFeedback: { blockReason: 'SAFETY' } }),
    /blocked this request/i
  );
  assert.throws(() => parseGeminiResponse({ candidates: [] }), /no response/i);
  assert.throws(
    () => parseGeminiResponse({ candidates: [{ finishReason: 'MAX_TOKENS' }] }),
    /full output limit/i
  );
});

test('normalizes offsets and filters suggestions not found in the text', () => {
  const text = 'She go to school.';
  const suggestions = normalizeSuggestions(
    [
      {
        start: 999,
        end: 1000,
        original: 'go',
        replacement: 'goes',
        message: 'Subject-verb agreement',
        category: 'grammar'
      },
      {
        start: 0,
        end: 3,
        original: 'missing',
        replacement: 'found',
        message: 'Invalid',
        category: 'grammar'
      },
      {
        start: 4,
        end: 6,
        original: 'go',
        replacement: 'goes',
        message: 'Duplicate',
        category: 'grammar'
      }
    ],
    text
  );

  assert.equal(suggestions.length, 1);
  assert.equal(suggestions[0].start, 4);
  assert.equal(suggestions[0].end, 6);
});

test('supports deletion suggestions and sorts by position', () => {
  const text = 'This is very very good.';
  const suggestions = normalizeSuggestions(
    [
      { original: 'very ', replacement: '', message: 'Remove repetition', category: 'concision' },
      { original: 'This', replacement: 'That', message: 'Clarity', category: 'clarity' }
    ],
    text
  );

  assert.equal(suggestions[0].original, 'This');
  assert.equal(suggestions[1].replacement, '');
});

test('formats rate-limit and invalid-key errors', () => {
  assert.match(formatGeminiError(429, {}), /rate limit reached/i);
  assert.match(
    formatGeminiError(400, { error: { status: 'API_KEY_INVALID', message: 'API key not valid.' } }),
    /rejected the API key/i
  );
  assert.match(formatGeminiError(404, { error: { status: 'NOT_FOUND' } }), /model not found/i);
  assert.match(formatGeminiError(503, {}), /temporarily overloaded/i);
});
