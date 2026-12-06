#!/bin/bash
# test-exec-codex.sh — the bundled codex executor passes VDGG_HOOK_BYPASS=1,
# model/effort flags, and the right sandbox mode for artifact vs editing seats.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/lib/assert.sh"
W="$ROOT/skills/vibesdegogo/scripts/vdgg-exec-codex.sh"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

mkdir -p "$T/bin"
cat > "$T/bin/codex" <<'EOF'
#!/bin/sh
log="${FAKE_CODEX_LOG:?}"
out=""
{
  printf 'bypass=%s\n' "${VDGG_HOOK_BYPASS:-}"
  while [ "$#" -gt 0 ]; do
    printf '[%s]\n' "$1"
    if [ "$1" = "-o" ] && [ "$#" -ge 2 ]; then
      out="$2"
    fi
    shift
  done
  printf 'stdin='
  cat
  printf '\n'
} > "$log"
if [ -n "$out" ]; then
  printf 'codex-artifact-ok\n' > "$out"
fi
exit 0
EOF
chmod +x "$T/bin/codex"

printf 'review this change\n' > "$T/input.md"

# 1) Artifact seat (VDGG_EXECUTOR_OUTPUT set): read-only sandbox + VDGG_HOOK_BYPASS=1.
PATH="$T/bin:$PATH" \
  FAKE_CODEX_LOG="$T/art.log" \
  VDGG_EXECUTOR_INPUT="$T/input.md" \
  VDGG_EXECUTOR_OUTPUT="$T/out.md" \
  VDGG_EXECUTOR_MODEL=gpt-5.4 \
  VDGG_EXECUTOR_EFFORT=high \
  "$W"
assert_exit_code 0 "$?" "artifact seat succeeds"
art=$(cat "$T/art.log")
assert_contains "$art" "bypass=1" "artifact seat passes VDGG_HOOK_BYPASS=1"
assert_contains "$art" "[read-only]" "artifact seat uses read-only sandbox"
assert_contains "$art" "[gpt-5.4]" "model reaches codex"
assert_contains "$art" '[model_reasoning_effort="high"]' "effort reaches codex"
assert_contains "$art" "stdin=review this change" "prompt is piped to stdin"
assert_eq "codex-artifact-ok" "$(cat "$T/out.md")" "artifact output file is written"

# 2) Editing seat (VDGG_EXECUTOR_OUTPUT empty): workspace-write sandbox + VDGG_HOOK_BYPASS=1.
PATH="$T/bin:$PATH" \
  FAKE_CODEX_LOG="$T/edit.log" \
  VDGG_EXECUTOR_INPUT="$T/input.md" \
  VDGG_EXECUTOR_OUTPUT= \
  "$W"
assert_exit_code 0 "$?" "editing seat succeeds"
edit=$(cat "$T/edit.log")
assert_contains "$edit" "bypass=1" "editing seat passes VDGG_HOOK_BYPASS=1"
assert_contains "$edit" "[workspace-write]" "editing seat uses workspace-write sandbox"
assert_contains "$edit" "stdin=review this change" "editing seat pipes prompt to stdin"

# 3) Missing input fails with EX_USAGE (64).
PATH="$T/bin:$PATH" \
  FAKE_CODEX_LOG="$T/missing.log" \
  VDGG_EXECUTOR_INPUT="$T/nonexistent.md" \
  VDGG_EXECUTOR_OUTPUT="$T/out2.md" \
  "$W" 2>/dev/null
assert_exit_code 64 "$?" "missing input fails with 64"

echo "exec codex: all checks passed"
