// Prompt preprocessor: injects the current VibesDeGoGo! state into each user
// message so a local model does not lose the workflow between turns.
//
// Runs on every user message and must never throw: any failure falls back to
// the original message, exactly like the pi edition's `before_agent_start`
// context injection, but through LM Studio's prompt-preprocessor hook.
'use strict';

const { ChatMessage } = require('@lmstudio/sdk');
const { configSchematics } = require('./config');
const { readVddgState, loadSteps, buildPreprocessOutput } = require('./state');

// Accepts a ChatMessage, a plain string, or anything message-shaped.
function readMessageText(message) {
  if (typeof message === 'string') return message;
  if (message === null || typeof message !== 'object') return undefined;
  try {
    if (typeof message.getText === 'function') {
      const text = message.getText();
      if (typeof text === 'string') return text;
    }
  } catch {
    // Fall through to the plain shapes below.
  }
  if (typeof message.text === 'string') return message.text;
  if (typeof message.content === 'string') return message.content;
  return undefined;
}

// Returns a message carrying `full`. Attachments only survive on a real
// ChatMessage, so that path is preferred whenever the message has files.
function withPrepended(message, full) {
  try {
    if (message instanceof ChatMessage && message.hasFiles()) {
      const copy = ChatMessage.from(message);
      copy.replaceText(full);
      return copy;
    }
  } catch {
    // Fall back to plain text rather than losing the turn.
  }
  return full;
}

function rootFor(ctl) {
  try {
    const cwd = ctl && typeof ctl.getWorkingDirectory === 'function' ? ctl.getWorkingDirectory() : '';
    if (typeof cwd === 'string' && cwd.trim() !== '') return cwd;
  } catch {
    // Fall back to the process working directory.
  }
  return process.cwd();
}

async function preprocess(ctl, userMessage) {
  try {
    let enabled = true;
    try {
      const config = ctl && typeof ctl.getPluginConfig === 'function' ? ctl.getPluginConfig(configSchematics) : null;
      if (config) enabled = config.get('enabled') !== false;
    } catch {
      // No config available (older host, or called outside a prediction): use defaults.
    }
    if (!enabled) return userMessage;

    const state = readVddgState(rootFor(ctl));
    if (!state) return userMessage;

    const text = readMessageText(userMessage);
    if (text === undefined) return userMessage;

    const full = buildPreprocessOutput(state, loadSteps(), text);
    if (full === text) return userMessage;
    return withPrepended(userMessage, full);
  } catch {
    // A preprocessor failure must never cost the user their message.
    return userMessage;
  }
}

module.exports = { preprocess };
