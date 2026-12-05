// VibesDeGoGo! state helpers for the LM Studio plugin.
//
// This module is intentionally dependency-free (no @lmstudio/sdk import) so it
// can be unit-tested with plain `node --test` and so a broken plugin still
// reads state the same way the Codex / pi editions do.
'use strict';

const { existsSync, readFileSync } = require('node:fs');
const { join } = require('node:path');

const DEFAULT_STEPS_PATH = join(__dirname, 'steps.json');

/**
 * Reads the active VDGG session for a repository root.
 *
 * Returns null when no session is armed (no `.codex/.vdgg-active`) — the
 * plugin then injects nothing and the chat behaves as usual.
 *
 * Otherwise returns an object with the parsed state and, when the session
 * cannot be read, a non-empty `warning` string. Never throws: a preprocessor
 * must not cost the user their message.
 */
function readVddgState(root) {
  const activeFile = join(root, '.codex', '.vdgg-active');
  if (!existsSync(activeFile)) return null;

  const base = {
    id: '',
    step: '',
    phase: '',
    loopCount: '0',
    currentTask: '',
    formation: '',
    lastUpdated: '',
    warning: null,
  };

  let id;
  try {
    id = readFileSync(activeFile, 'utf8').trim();
  } catch (error) {
    return { ...base, warning: `cannot read .codex/.vdgg-active: ${error.message}` };
  }

  if (!/^[A-Za-z0-9-]+$/.test(id)) {
    return { ...base, id, warning: `invalid id in .codex/.vdgg-active: ${JSON.stringify(id)}` };
  }

  const stateFile = join(root, '.codex', `.vdgg-state-${id}`);
  let raw;
  try {
    raw = readFileSync(stateFile, 'utf8');
  } catch (error) {
    return { ...base, id, warning: `cannot read state file .codex/.vdgg-state-${id}: ${error.message}` };
  }

  const fields = {};
  for (const line of raw.trim().split('\n')) {
    const i = line.indexOf('=');
    if (i === -1) continue;
    const key = line.slice(0, i).trim();
    if (key) fields[key] = line.slice(i + 1);
  }

  return {
    ...base,
    id,
    step: fields.step ?? '',
    phase: fields.phase ?? '',
    loopCount: fields.loop_count ?? '0',
    currentTask: fields.current_task ?? '',
    formation: fields.formation ?? '',
    lastUpdated: fields.last_updated ?? '',
  };
}

/**
 * Loads the per-phase instruction map from the plugin's steps.json.
 * Returns an empty object when the file is missing or unreadable — the
 * preprocessor then simply skips the instruction line.
 */
function loadSteps(path = DEFAULT_STEPS_PATH) {
  try {
    const parsed = JSON.parse(readFileSync(path, 'utf8'));
    return parsed && typeof parsed === 'object' && !Array.isArray(parsed) ? parsed : {};
  } catch {
    return {};
  }
}

/**
 * Builds the compact state block injected into each user message.
 * Returns an empty string when there is nothing useful to say.
 */
function buildStateBlock(state, steps) {
  if (!state) return '';
  const lines = [];
  const meta = [
    `id=${state.id || '(unknown)'}`,
    `step=${state.step || '?'}`,
    `phase=${state.phase || '?'}`,
    `loop=${state.loopCount}`,
  ];
  if (state.currentTask) meta.push(`task=${state.currentTask}`);
  if (state.formation) meta.push(`formation=${state.formation}`);
  lines.push(`[VibesDeGoGo! state] ${meta.join(' ')}`);
  if (state.warning) lines.push(`[VibesDeGoGo! warning] ${state.warning}`);
  const instruction = (steps && steps[state.phase]) || '';
  if (instruction) lines.push(`[Step ${state.step || '?'} · ${state.phase || '?'}] ${instruction}`);
  return lines.join('\n');
}

/**
 * Prepends the state block to a user message text. Returns the block alone
 * when there is no text (e.g. an attachment-only message), and the plain
 * text when there is no block to add.
 */
function buildPreprocessOutput(state, steps, text) {
  const block = buildStateBlock(state, steps);
  const original = typeof text === 'string' ? text : '';
  if (!block) return original;
  if (!original) return block;
  return `${block}\n\n${original}`;
}

module.exports = {
  DEFAULT_STEPS_PATH,
  readVddgState,
  loadSteps,
  buildStateBlock,
  buildPreprocessOutput,
};
