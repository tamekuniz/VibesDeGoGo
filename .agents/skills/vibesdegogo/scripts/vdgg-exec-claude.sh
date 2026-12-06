#!/bin/sh
_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec "${VDGG_CORE_DIR:-$_dir/../../../../core}/vdgg-exec-claude.sh" "$@"
