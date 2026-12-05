#!/bin/sh
# VibesDeGoGo! for LM Studio — resource checker / setup guide.
#
# Mirrors pi/vdgg-pi.sh's role: verify the edition's resources exist, then
# print the setup instructions. Exits 69 (EX_UNAVAILABLE) when a required
# resource is missing.
set -eu

edition=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
core="$edition/../.agents/skills/vibesdegogo"

missing=0
for resource in \
  "$core/scripts/vdgg-state.sh" \
  "$core/scripts/vdgg-hook-pretool.sh" \
  "$core/scripts/vdgg-hook-posttool.sh" \
  "$core/scripts/vdgg-hook-stop.sh" \
  "$core/scripts/vdgg-evidence.sh" \
  "$edition/plugin/index.js" \
  "$edition/plugin/config.js" \
  "$edition/plugin/preprocess.js" \
  "$edition/plugin/state.js" \
  "$edition/plugin/steps.json" \
  "$edition/plugin/manifest.json" \
  "$edition/plugin/package.json" \
  "$edition/skills/vibesdegogolmstudio/SKILL.md" \
  "$edition/skills/vibesdegogolmstudio/scripts/vdgg-loop.sh"; do
  if [ ! -f "$resource" ]; then
    echo "vdgg-lmstudio: required resource missing: $resource" >&2
    missing=1
  fi
done
[ "$missing" -eq 0 ] || exit 69

command -v git >/dev/null 2>&1 || { echo 'vdgg-lmstudio: git is required' >&2; exit 69; }
command -v jq >/dev/null 2>&1 || { echo 'vdgg-lmstudio: jq is required (state helpers)' >&2; exit 69; }

cat <<'SETUP'
VibesDeGoGo! for LM Studio — resources OK

Setup:
  1. cd lmstudio/plugin
  2. lms dev                 # development (hot reload)
     or lms dev --install    # installed plugin
  3. Settings → Skills で lmstudio/skills/vibesdegogolmstudio/SKILL.md をロード
  4. Bash で `source "$VDGG_CODEX_SKILL_DIR/scripts/vdgg-state.sh"` してからhelperを使う

Note: LM Studio has no PreToolUse / PostToolUse / Stop hooks. The plugin
injects the current state; the evidence gates are enforced by procedure, not
by hooks. See lmstudio/README.md.
SETUP
