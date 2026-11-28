import { test } from 'node:test';
import assert from 'node:assert/strict';
import { mkdtempSync, mkdirSync, writeFileSync, rmSync, existsSync, readFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { spawnSync } from 'node:child_process';
import {
  readVddgState,
  loadSteps,
  buildStateBlock,
  buildPreprocessOutput,
} from '../../lmstudio/plugin/state.js';

const pluginDir = resolve('lmstudio/plugin');
const editionDir = resolve('lmstudio');
const script = resolve('lmstudio/vdgg-lmstudio.sh');

function fixture(t, { active = true, id = 'test-id', state = {} } = {}) {
  const root = mkdtempSync(join(tmpdir(), 'vdgg-lmstudio-'));
  t.after(() => rmSync(root, { recursive: true, force: true }));
  if (!active) return root;
  mkdirSync(join(root, '.codex'), { recursive: true });
  writeFileSync(join(root, '.codex/.vdgg-active'), id + '\n');
  const fields = {
    step: '7',
    phase: 'testing',
    loop_count: '3',
    current_task: 'T2: fixture',
    task_allowlist_file: '',
    task_base_ref: '',
    formation: '',
    vdgg_id: id,
    last_updated: '2026-11-29T00:00:00Z',
    ...state,
  };
  writeFileSync(
    join(root, `.codex/.vdgg-state-${id}`),
    Object.entries(fields).map(([k, v]) => `${k}=${v}`).join('\n') + '\n',
  );
  return root;
}

test('readVddgState returns null when no session is armed', (t) => {
  const root = fixture(t, { active: false });
  assert.equal(readVddgState(root), null);
});

test('readVddgState parses an armed session', (t) => {
  const root = fixture(t, { id: '20261129-0000-abcd', state: { step: '7', phase: 'testing', loop_count: '2', current_task: 'T2: fixture', formation: 'local-balanced' } });
  const state = readVddgState(root);
  assert.equal(state.id, '20261129-0000-abcd');
  assert.equal(state.step, '7');
  assert.equal(state.phase, 'testing');
  assert.equal(state.loopCount, '2');
  assert.equal(state.currentTask, 'T2: fixture');
  assert.equal(state.formation, 'local-balanced');
  assert.equal(state.warning, null);
});

test('readVddgState reports a warning instead of throwing on a bad active id', (t) => {
  const root = fixture(t, { id: 'bad id!' });
  const state = readVddgState(root);
  assert.ok(state);
  assert.equal(state.id, 'bad id!');
  assert.match(state.warning, /invalid id/);
});

test('readVddgState reports a warning instead of throwing when the state file is missing', (t) => {
  const root = fixture(t, { id: 'missing-id' });
  rmSync(join(root, '.codex/.vdgg-state-missing-id'));
  const state = readVddgState(root);
  assert.ok(state);
  assert.equal(state.id, 'missing-id');
  assert.match(state.warning, /cannot read state file/);
});

test('loadSteps reads the bundled steps.json and rejects garbage', () => {
  const steps = loadSteps();
  assert.equal(typeof steps, 'object');
  for (const phase of ['declare', 'requirements', 'investigating', 'planning', 'task-selected', 'implementing', 'testing', 'reflection', 'verified', 'progress', 'commit']) {
    assert.ok(typeof steps[phase] === 'string' && steps[phase].trim().length > 0, `missing phase: ${phase}`);
  }
  assert.deepEqual(loadSteps(join(tmpdir(), 'does-not-exist.json')), {});
});

test('buildStateBlock carries state and the phase instruction', (t) => {
  const root = fixture(t);
  const state = readVddgState(root);
  const block = buildStateBlock(state, loadSteps());
  assert.match(block, /\[VibesDeGoGo! state\]/);
  assert.match(block, /id=test-id/);
  assert.match(block, /step=7/);
  assert.match(block, /phase=testing/);
  assert.match(block, /task=T2: fixture/);
  assert.match(block, /\[Step 7 · testing\]/);
});

test('buildStateBlock surfaces a warning instead of hiding it', (t) => {
  const root = fixture(t, { id: 'missing-id' });
  rmSync(join(root, '.codex/.vdgg-state-missing-id'));
  const state = readVddgState(root);
  const block = buildStateBlock(state, loadSteps());
  assert.match(block, /\[VibesDeGoGo! warning\]/);
  assert.match(block, /cannot read state file/);
});

test('buildStateBlock omits the instruction line for an unknown phase', (t) => {
  const root = fixture(t, { state: { phase: 'mystery-phase', step: '0' } });
  const state = readVddgState(root);
  const block = buildStateBlock(state, loadSteps());
  assert.match(block, /phase=mystery-phase/);
  assert.doesNotMatch(block, /\[Step 0 ·/);
});

test('buildPreprocessOutput prepends the block and keeps the original text', (t) => {
  const root = fixture(t);
  const state = readVddgState(root);
  const out = buildPreprocessOutput(state, loadSteps(), 'continue with the next task');
  assert.match(out, /^\[VibesDeGoGo! state\][\s\S]*\[Step 7 · testing\]/);
  assert.match(out, /\n\ncontinue with the next task$/);
});

test('buildPreprocessOutput returns the plain text when there is no session', () => {
  assert.equal(buildPreprocessOutput(null, {}, 'hello'), 'hello');
  assert.equal(buildPreprocessOutput(null, {}, ''), '');
});

test('plugin manifest and package metadata are loadable', () => {
  const manifest = JSON.parse(readFileSync(join(pluginDir, 'manifest.json'), 'utf8'));
  assert.equal(manifest.type, 'plugin');
  assert.equal(manifest.runner, 'node');
  assert.match(manifest.name, /^[a-z0-9-]+$/);
  assert.ok(manifest.owner);
  assert.equal(typeof manifest.revision, 'number');
  const pkg = JSON.parse(readFileSync(join(pluginDir, 'package.json'), 'utf8'));
  assert.equal(pkg.main, 'index.js');
  assert.ok(pkg.dependencies && pkg.dependencies['@lmstudio/sdk']);
  for (const file of ['index.js', 'config.js', 'preprocess.js', 'state.js', 'steps.json', 'manifest.json', 'package.json']) {
    assert.ok(existsSync(join(pluginDir, file)), `missing plugin file: ${file}`);
  }
  assert.ok(existsSync(join(editionDir, 'skills/vibesdegogo-lmstudio/SKILL.md')));
});

test('plugin sources pass node --check', () => {
  for (const file of ['index.js', 'config.js', 'preprocess.js', 'state.js']) {
    const result = spawnSync(process.execPath, ['--check', join(pluginDir, file)], { encoding: 'utf8' });
    assert.equal(result.status, 0, `node --check failed for ${file}: ${result.stderr}`);
  }
});

test('vdgg-lmstudio.sh reports resources OK', () => {
  const result = spawnSync('bash', [script], { encoding: 'utf8' });
  assert.equal(result.status, 0, result.stderr);
  assert.match(result.stdout, /resources OK/);
});

test('vdgg-lmstudio.sh exits 69 when a resource is missing', () => {
  const root = mkdtempSync(join(tmpdir(), 'vdgg-lmstudio-launcher-'));
  try {
    const lone = join(root, 'vdgg-lmstudio.sh');
    writeFileSync(lone, readFileSync(script, 'utf8'));
    const result = spawnSync('bash', [lone], { encoding: 'utf8' });
    assert.equal(result.status, 69, result.stdout + result.stderr);
    assert.match(result.stderr, /required resource missing/);
  } finally {
    rmSync(root, { recursive: true, force: true });
  }
});
