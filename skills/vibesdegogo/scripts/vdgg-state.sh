#!/bin/bash
# vdgg-state.sh - Claude Code edition shim for the unified VibesDeGoGo! core.
#
# state file: .claude/.vdgg-state-{id}
# active file: .claude/.vdgg-active
# tasks dir:   tasks/vdgg/{id}/

VDGG_EDITION="claude"
: "${VDGG_CWD:=$(pwd)}"
VDGG_STATE_DIR="${VDGG_STATE_DIR:-${VDGG_CWD}/.claude}"
VDGG_TASKS_DIR="${VDGG_TASKS_DIR:-${VDGG_CWD}/tasks/vdgg}"

_VDGG_SHIM_DIR=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)
_VDGG_CORE_FILE="${VDGG_CORE_DIR:-${_VDGG_SHIM_DIR}/../../../core}/vdgg-state-core.sh"
if [ ! -f "$_VDGG_CORE_FILE" ]; then
    echo "vdgg-state: unified core not found at ${_VDGG_CORE_FILE}" >&2
    return 1
fi
# shellcheck source=../../../core/vdgg-state-core.sh
. "$_VDGG_CORE_FILE"
