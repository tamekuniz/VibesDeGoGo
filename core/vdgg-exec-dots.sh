#!/bin/sh
# Bundled executor for the builtin "dots" formation value (OpenAI dots).
# Queues the input and waits until a dot submits the answer over MCP.
_dir=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
exec python3 "$_dir/vdgg-exec-dots.py" "$@"
