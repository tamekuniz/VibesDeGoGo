#!/bin/bash
# vdgg-agy-preinvocation.sh - Injects active VibesDeGoGo! state before model calls.
#
# When no session is active in the workspace, returns {} and stays out of the way.

set -euo pipefail

if [ "${VDGG_HOOK_BYPASS:-0}" = "1" ]; then
  printf '{}\n'
  exit 0
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd -P)"
# shellcheck source=vdgg-agy-common.sh
. "$SCRIPT_DIR/vdgg-agy-common.sh"

INPUT=$(cat)

if ! command -v jq >/dev/null 2>&1; then
  printf '{}\n'
  exit 0
fi

RAW_CWD=$(printf '%s' "$INPUT" | jq -r '.cwd // .workspacePaths[0] // empty')
ROOT=$(_vdgg_agy_resolve_root "$RAW_CWD")

if ! VDGG_ID=$(_vdgg_agy_active_id "$ROOT" 2>/dev/null); then
  printf '{}\n'
  exit 0
fi

CODEX_SKILL_DIR=$(_vdgg_agy_resolve_codex_skill_dir 2>/dev/null || printf '%s' "$HOME/.agents/skills/vibesdegogo")
STATE_FILE="$ROOT/.codex/.vdgg-state-${VDGG_ID}"
STEP="" PHASE="" LOOP_COUNT="" CURRENT_TASK="" FORMATION=""
while IFS='=' read -r _k _v; do
  case "$_k" in
    step) STEP="$_v" ;;
    phase) PHASE="$_v" ;;
    loop_count) LOOP_COUNT="$_v" ;;
    current_task) CURRENT_TASK="$_v" ;;
    formation) FORMATION="$_v" ;;
  esac
done < "$STATE_FILE"

MSG="VDGG active: id=${VDGG_ID} step=${STEP} phase=${PHASE} loop=${LOOP_COUNT:-0}"
[ -n "$CURRENT_TASK" ] && MSG="${MSG} task=${CURRENT_TASK}"
[ -n "$FORMATION" ] && MSG="${MSG} formation=${FORMATION}"
_COMP_MIN="${VDGG_COMPACTION_MIN_LOOP:-}"
_CFG_DIR="${VDGG_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/vdgg}"
for _cf in "$ROOT/vdgg.conf" "$_CFG_DIR/default.conf"; do
  [ -z "$_COMP_MIN" ] && [ -f "$_cf" ] || continue
  _COMP_MIN=$(grep -m1 '^VDGG_COMPACTION_MIN_LOOP=' "$_cf" 2>/dev/null | sed -E 's/^[^=]*=//; s/^"(.*)"$/\1/; s/^'\''(.*)'\''$/\1/' || true)
done
_COMP_MIN="${_COMP_MIN:-3}"
if [ "${LOOP_COUNT:-0}" -ge "$_COMP_MIN" ] 2>/dev/null; then
  _ACK_LOOP=0
  [ -f "$ROOT/.codex/.vdgg-compacted-${VDGG_ID}" ] && _ACK_LOOP=$(sed -n 's/^loop=//p' "$ROOT/.codex/.vdgg-compacted-${VDGG_ID}" 2>/dev/null | head -n1)
  if [ "${_ACK_LOOP:-0}" -lt "${LOOP_COUNT:-0}" ] 2>/dev/null; then
    MSG="${MSG} | REFRESH NEEDED: write compaction.md -> [Intentional Stop] -> /compact"
  fi
fi
MSG="${MSG} | source \"${CODEX_SKILL_DIR}/scripts/vdgg-state.sh\" | literal step/phase | [Intentional Stop] to pause"

jq -nc --arg msg "$MSG" '{injectSteps: [{systemMessage: {systemMessage: $msg}}]}'
exit 0
