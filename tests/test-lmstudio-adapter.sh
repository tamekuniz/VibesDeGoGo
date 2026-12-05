#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
node --test tests/lmstudio/*.test.mjs
