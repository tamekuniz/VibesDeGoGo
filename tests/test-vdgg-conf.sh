#!/bin/bash
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/lib/assert.sh"

TMPDIR_VDGG=$(mktemp -d)
trap 'rm -rf "$TMPDIR_VDGG"' EXIT

export VDGG_CONFIG_DIR="$TMPDIR_VDGG/global-cfg"
WORK="$TMPDIR_VDGG/proj"
mkdir -p "$WORK"
cd "$WORK" || exit 1
export VDGG_CWD="$WORK"
export VDGG_CODEX_SKILL_DIR="$ROOT/.agents/skills/vibesdegogo"

LOOP="$ROOT/lmstudio/skills/vibesdegogolmstudio/scripts/vdgg-loop.sh"

# 1. init-config --global creates ~/.config/vdgg/default.conf with GRILLME=on.
OUT=$(bash "$LOOP" init-config --global)
assert_file_exists "$VDGG_CONFIG_DIR/default.conf" "global default.conf created"
assert_contains "$(cat "$VDGG_CONFIG_DIR/default.conf")" "GRILLME=on" "default template enables GRILLME=on"

# 2. _vdgg_conf_get falls back to global default.conf when project vdgg.conf is absent.
source "$ROOT/skills/vibesdegogo/scripts/vdgg-state.sh"
assert_eq "on" "$(_vdgg_conf_get GRILLME "$WORK")" "falls back to global default.conf"

# 3. Project vdgg.conf overrides global default.conf.
bash "$LOOP" init-config >/dev/null
assert_file_exists "$WORK/vdgg.conf" "project vdgg.conf created"
printf 'GRILLME=off\n' > "$WORK/vdgg.conf"
assert_eq "off" "$(_vdgg_conf_get GRILLME "$WORK")" "project vdgg.conf overrides default.conf"

# 4. Re-running init-config does not overwrite existing vdgg.conf.
bash "$LOOP" init-config >/dev/null 2>&1
assert_eq "GRILLME=off" "$(cat "$WORK/vdgg.conf")" "init-config does not clobber existing vdgg.conf"

echo "PASS: test-vdgg-conf"
