#!/bin/bash
set -euo pipefail

# Bypass hooks when running as an external review/executor seat.
if [ "${VDGG_HOOK_BYPASS:-0}" = "1" ]; then
  printf '{}\n'
  exit 0
fi

INPUT=$(cat)

if ! command -v jq >/dev/null 2>&1; then
  exit 0
fi

STOP_HOOK_ACTIVE="" CWD="" LAST_MESSAGE=""
{
  IFS= read -r -d '' STOP_HOOK_ACTIVE || true
  IFS= read -r -d '' CWD || true
  IFS= read -r -d '' LAST_MESSAGE || true
} < <(printf '%s' "$INPUT" | jq -j '
  ((.stop_hook_active // false) | tostring), "\u0000",
  (.cwd // ""), "\u0000",
  (.last_assistant_message // ""), "\u0000"
')
[ "$STOP_HOOK_ACTIVE" = "true" ] && exit 0

[ -n "$CWD" ] || CWD=$(pwd)
if ROOT=$(git -C "$CWD" rev-parse --show-toplevel 2>/dev/null); then
  CWD="$ROOT"
fi
ACTIVE_FILE="$CWD/.codex/.vdgg-active"
[ -f "$ACTIVE_FILE" ] || { printf '{}\n'; exit 0; }
VDGG_ID=$(cat "$ACTIVE_FILE")
[ -n "$VDGG_ID" ] || { printf '{}\n'; exit 0; }
STATE_FILE="$CWD/.codex/.vdgg-state-${VDGG_ID}"
[ -f "$STATE_FILE" ] || { printf '{}\n'; exit 0; }

if printf '%s' "$LAST_MESSAGE" | grep -qF '[Intentional Stop]'; then
  printf '{}\n'
  exit 0
fi

STEP="" PHASE=""
while IFS='=' read -r _k _v; do
  case "$_k" in
    step) STEP="$_v" ;;
    phase) PHASE="$_v" ;;
  esac
done < "$STATE_FILE"
printf 'stop phase=%s\n' "${PHASE:-}" 2>/dev/null >> "$CWD/.codex/.vdgg-friction-${VDGG_ID}" || true

cat <<EOF
{
  "decision": "block",
  "reason": "VibesDeGoGo! for Codex [${VDGG_ID}] is still active at step=${STEP}, phase=${PHASE}. Continue the workflow, clear state after Step 10, or output [Intentional Stop] with the reason. Waiting on a background subagent/task to finish is a legitimate reason to stop — say so with [Intentional Stop]."
}
EOF
