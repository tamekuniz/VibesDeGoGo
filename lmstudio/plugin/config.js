// VibesDeGoGo! plugin configuration.
//
// Per-chat config only: the injection toggle. Deliberately small — a small
// local model is not tempted into settings it does not understand.
'use strict';

const { createConfigSchematics } = require('@lmstudio/sdk');

const configSchematics = createConfigSchematics()
  .field(
    'enabled',
    'boolean',
    {
      displayName: 'VibesDeGoGo! state injection',
      subtitle:
        'Inject the current VDGG state and the current Step instruction into every user message.',
    },
    true,
  )
  .build();

module.exports = { configSchematics };
