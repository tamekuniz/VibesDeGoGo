#!/bin/bash
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/lib/assert.sh"

CORE="$ROOT/core"
CC="$ROOT/skills/vibesdegogo"
CX="$ROOT/.agents/skills/vibesdegogo"

# Canonical core scripts live once under core/. Both editions delegate to them
# through thin shims so bug fixes and state-machine updates never drift.
CORE_SCRIPTS=(
    vdgg-state-core.sh
    vdgg-review-core.sh
    vdgg-evidence.sh
    vdgg-llm-start.sh
    vdgg-exec-claude.sh
    vdgg-exec-codex.sh
    vdgg-exec-agy.sh
)

for name in "${CORE_SCRIPTS[@]}"; do
    assert_file_exists "$CORE/$name" "unified core has $name"
done

SHIM_SCRIPTS=(
    vdgg-state.sh
    vdgg-evidence.sh
    vdgg-llm-start.sh
    vdgg-exec-claude.sh
    vdgg-exec-codex.sh
    vdgg-exec-agy.sh
)

for name in "${SHIM_SCRIPTS[@]}"; do
    assert_file_exists "$CC/scripts/$name" "Claude Code edition has shim scripts/$name"
    assert_file_exists "$CX/scripts/$name" "Codex edition has shim scripts/$name"
    grep -q 'core' "$CC/scripts/$name"
    assert_exit_code 0 "$?" "Claude Code scripts/$name delegates to core/"
    grep -q 'core' "$CX/scripts/$name"
    assert_exit_code 0 "$?" "Codex scripts/$name delegates to core/"
done

# Non-script reference pairs that remain verbatim across the two editions.
REF_PAIRS=(
    references/servers-conf.md
    references/servers.conf.example
)

for rel in "${REF_PAIRS[@]}"; do
    assert_file_exists "$CC/$rel" "Claude Code edition has $rel"
    assert_file_exists "$CX/$rel" "Codex edition has $rel"
    cmp -s "$CC/$rel" "$CX/$rel"
    assert_exit_code 0 "$?" "editions are byte-identical: $rel"
done
