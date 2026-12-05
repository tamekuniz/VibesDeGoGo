// VibesDeGoGo! for LM Studio — plugin entry point.
//
// Registers the per-chat config schematic and the prompt preprocessor. The
// preprocessor injects the current VDGG state plus the current Step
// instruction into every user message. The plugin deliberately does not
// replace the Codex / pi edition enforcement hooks: LM Studio exposes no
// PreToolUse / PostToolUse / Stop equivalent, so this edition is a
// composition layer, not a hard gate.
'use strict';

const { configSchematics } = require('./config');
const { preprocess } = require('./preprocess');

async function main(context) {
  context.withConfigSchematics(configSchematics);
  context.withPromptPreprocessor(preprocess);
}

module.exports = { main };
