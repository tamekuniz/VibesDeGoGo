import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { createRequire } from 'node:module';

const pluginDir = resolve('lmstudio/plugin');
const require = createRequire(join(pluginDir, 'package.json'));

// The plugin imports @lmstudio/sdk at load time. Tests that need the SDK
// skip gracefully when it is not installed (e.g. a fresh clone) so the
// dependency-free suite still passes; run `npm install` in lmstudio/plugin
// and then `bash tests/test-lmstudio-adapter.sh` for the full check.
let sdk = null;
try {
  sdk = require('@lmstudio/sdk');
} catch {
  sdk = null;
}
const hasSdk = sdk !== null;
const skipReason = hasSdk ? false : '@lmstudio/sdk not installed (run `npm install` in lmstudio/plugin)';

function fixture(t, phase = 'testing', step = '7') {
  const root = mkdtempSync(join(tmpdir(), 'vdgg-lmstudio-plugin-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  mkdirSync(join(root, '.codex'), { recursive: true });
  writeFileSync(join(root, '.codex/.vdgg-active'), 'test-id\n');
  writeFileSync(join(root, '.codex/.vdgg-state-test-id'),
    `step=${step}\nphase=${phase}\nloop_count=1\ncurrent_task=T1: fixture\ntask_allowlist_file=\ntask_base_ref=\nformation=\nvdgg_id=test-id\nlast_updated=2026-11-29T00:00:00Z\n`);
  return root;
}

test('plugin main registers config schematics and a prompt preprocessor', { skip: skipReason }, async () => {
  const { main } = require(join(pluginDir, 'index.js'));
  const registered = { schematics: null, preprocessor: null };
  const context = {
    withConfigSchematics(schematics) { registered.schematics = schematics; return this; },
    withPromptPreprocessor(preprocess) { registered.preprocessor = preprocess; return this; },
  };
  await main(context);
  assert.ok(registered.schematics, 'withConfigSchematics was not called');
  assert.equal(typeof registered.preprocessor, 'function', 'withPromptPreprocessor was not called');
});

test('preprocessor injects state into a plain user message', { skip: skipReason }, async (t) => {
  const root = fixture(t);
  const { preprocess } = require(join(pluginDir, 'preprocess.js'));
  const ctl = {
    getWorkingDirectory: () => root,
    getPluginConfig: () => ({ get: () => true }),
  };
  const userMessage = {
    getText: () => 'continue with the next task',
    hasFiles: () => false,
    getRole: () => 'user',
  };
  const result = await preprocess(ctl, userMessage);
  assert.equal(typeof result, 'string', 'plain message should be returned as a string');
  assert.match(result, /^\[VibesDeGoGo! state\]/);
  assert.match(result, /id=test-id/);
  assert.match(result, /phase=testing/);
  assert.match(result, /\[Step 7 · testing\]/);
  assert.match(result, /\n\ncontinue with the next task$/);
});

test('preprocessor returns the original message when no session is armed', { skip: skipReason }, async (t) => {
  const root = mkdtempSync(join(tmpdir(), 'vdgg-lmstudio-empty-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  const { preprocess } = require(join(pluginDir, 'preprocess.js'));
  const ctl = { getWorkingDirectory: () => root, getPluginConfig: () => ({ get: () => true }) };
  const userMessage = { getText: () => 'hello', hasFiles: () => false };
  const result = await preprocess(ctl, userMessage);
  assert.equal(result, userMessage, 'should return the original message unchanged');
});

test('preprocessor never throws, even with a broken state file', { skip: skipReason }, async (t) => {
  const root = fixture(t);
  rmSync(join(root, '.codex/.vdgg-state-test-id'));
  const { preprocess } = require(join(pluginDir, 'preprocess.js'));
  const ctl = { getWorkingDirectory: () => root, getPluginConfig: () => ({ get: () => true }) };
  const userMessage = { getText: () => 'hello', hasFiles: () => false };
  const result = await preprocess(ctl, userMessage);
  assert.equal(typeof result, 'string');
  assert.match(result, /\[VibesDeGoGo! warning\]/);
});

test('preprocessor respects the enabled toggle', { skip: skipReason }, async (t) => {
  const root = fixture(t);
  const { preprocess } = require(join(pluginDir, 'preprocess.js'));
  const ctl = { getWorkingDirectory: () => root, getPluginConfig: () => ({ get: () => false }) };
  const userMessage = { getText: () => 'hello', hasFiles: () => false };
  const result = await preprocess(ctl, userMessage);
  assert.equal(result, userMessage, 'disabled toggle should return the original message');
});
