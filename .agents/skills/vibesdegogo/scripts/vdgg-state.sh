#!/bin/bash
# vdgg-state.sh - Codex / Antigravity / Pi / LM Studio shim for the unified VibesDeGoGo! core.
set -euo pipefail

VDGG_EDITION="codex"
if [ -z "${VDGG_CWD:-}" ]; then
    VDGG_CWD=$(git -C "$(pwd)" rev-parse --show-toplevel 2>/dev/null || pwd)
fi
VDGG_STATE_DIR="${VDGG_STATE_DIR:-${VDGG_CWD}/.codex}"
VDGG_TASKS_DIR="${VDGG_TASKS_DIR:-${VDGG_CWD}/tasks/vdgg}"

_VDGG_SHIM_DIR=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)
_VDGG_CORE_FILE="${VDGG_CORE_DIR:-${_VDGG_SHIM_DIR}/../../../../core}/vdgg-state-core.sh"
if [ ! -f "$_VDGG_CORE_FILE" ]; then
    echo "vdgg-state: unified core not found at ${_VDGG_CORE_FILE}" >&2
    return 1
fi
# shellcheck source=../../../../core/vdgg-state-core.sh
. "$_VDGG_CORE_FILE"
