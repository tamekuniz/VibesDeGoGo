#!/bin/bash
# Thin shim forwarding to the unified core/vdgg-evidence.sh.
_VDGG_EVIDENCE_SHIM_DIR=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)
# shellcheck source=../../../../core/vdgg-evidence.sh
. "${VDGG_CORE_DIR:-${_VDGG_EVIDENCE_SHIM_DIR}/../../../../core}/vdgg-evidence.sh"
