#!/bin/bash
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/lib/assert.sh"

COMP="$ROOT/core/vdgg-compaction.sh"
LOOP="$ROOT/lmstudio/skills/vibesdegogolmstudio/scripts/vdgg-loop.sh"
PREINV="$ROOT/antigravity/scripts/vdgg-agy-preinvocation.sh"
CX_STATE="$ROOT/.agents/skills/vibesdegogo/scripts/vdgg-state.sh"

assert_file_exists "$COMP" "core/vdgg-compaction.sh exists"
bash -n "$COMP"
assert_exit_code 0 "$?" "core/vdgg-compaction.sh syntax ok"

TMP_REPO=$(mktemp -d "${TMPDIR:-/tmp}/vdgg-compaction-test.XXXXXX")
trap 'rm -rf "$TMP_REPO"' EXIT

git -C "$TMP_REPO" init -q
git -C "$TMP_REPO" config user.email "test@example.com"
git -C "$TMP_REPO" config user.name "Test"
printf 'hello\n' > "$TMP_REPO/app.txt"
git -C "$TMP_REPO" add app.txt
git -C "$TMP_REPO" commit -q -m "init"
TMP_REPO=$(cd "$TMP_REPO" && pwd -P)

(
  cd "$TMP_REPO"
  . "$CX_STATE"
  vdgg_state_init >/dev/null
)
ID=$(cat "$TMP_REPO/.codex/.vdgg-active")
STATE="$TMP_REPO/.codex/.vdgg-state-$ID"
TDIR="$TMP_REPO/tasks/vdgg/$ID"
mkdir -p "$TDIR"

set_loop() {
  grep -v '^loop_count=' "$STATE" > "$STATE.tmp"
  printf 'loop_count=%s\n' "$1" >> "$STATE.tmp"
  mv "$STATE.tmp" "$STATE"
}

run_preinv() {
  jq -nc --arg cwd "$TMP_REPO" '{cwd:$cwd}' | bash "$PREINV" | jq -r '.injectSteps[0].systemMessage.systemMessage // empty'
}

# 1. Below threshold (loop=2 < 3): exit 0, silent, no REFRESH NEEDED in preinvocation
set_loop 2
OUT=$(bash "$COMP" "$TMP_REPO")
assert_exit_code 0 "$?" "loop=2 below threshold exits 0"
assert_eq "" "$OUT" "loop=2 prints nothing"
MSG=$(run_preinv)
! printf '%s' "$MSG" | grep -q 'REFRESH NEEDED'
assert_exit_code 0 "$?" "preinvocation omits REFRESH NEEDED below threshold"

# 2. At threshold (loop=3) without compaction.md: exit 20 with directive + /compact prompt
set_loop 3
OUT=$(bash "$COMP" "$TMP_REPO")
assert_exit_code 20 "$?" "loop=3 without compaction.md exits 20"
assert_contains "$OUT" "/compact" "directive tells agent to prompt /compact"
MSG=$(run_preinv)
assert_contains "$MSG" "REFRESH NEEDED" "preinvocation surfaces REFRESH NEEDED at threshold"

# 3. Incomplete compaction.md (missing headings): exit 20
printf '## 目的\nFix bug\n' > "$TDIR/compaction.md"
OUT=$(bash "$COMP" "$TMP_REPO")
assert_exit_code 20 "$?" "incomplete compaction.md exits 20"
assert_contains "$OUT" "## 確定事実" "reports missing headings"

# 4. Complete compaction.md (not yet acked): exit 21 refresh-ready
cat > "$TDIR/compaction.md" <<'EOF'
## 目的
Fix bug cleanly

## 確定事実
Root cause is in app.txt

## 変更済み
app.txt line 1

## 行き詰まり
None

## 次の一手
Run verification
EOF
OUT=$(VDGG_CWD="$TMP_REPO" bash "$LOOP" compaction check)
assert_exit_code 21 "$?" "complete unacked compaction.md exits 21 (refresh-ready)"
assert_contains "$OUT" "[Intentional Stop]" "refresh-ready asks for [Intentional Stop]"
assert_contains "$OUT" "/compact" "refresh-ready asks user to run /compact"

# 5. Ack after refresh: writes marker, prints clean handoff once, clears directive & preinvocation notice
OUT=$(VDGG_CWD="$TMP_REPO" bash "$LOOP" compaction ack)
assert_exit_code 0 "$?" "compaction ack exits 0"
assert_contains "$OUT" "[VibesDeGoGo! refreshed]" "ack prints refreshed banner"
assert_contains "$OUT" "Root cause is in app.txt" "ack prints compaction.md handoff"
assert_file_exists "$TMP_REPO/.codex/.vdgg-compacted-$ID" "compaction ack marker created"

OUT=$(bash "$COMP" "$TMP_REPO")
assert_exit_code 0 "$?" "subsequent check after ack exits 0"
assert_eq "" "$OUT" "subsequent check after ack is silent"
MSG=$(run_preinv)
! printf '%s' "$MSG" | grep -q 'REFRESH NEEDED'
assert_exit_code 0 "$?" "preinvocation clears REFRESH NEEDED after ack"

# 6. vdgg_state_clear removes .vdgg-compacted-* marker
(
  cd "$TMP_REPO"
  . "$CX_STATE"
  vdgg_state_clear >/dev/null 2>&1
)
assert_eq "0" "$(test -f "$TMP_REPO/.codex/.vdgg-compacted-$ID" && echo 1 || echo 0)" "vdgg_state_clear cleans up .vdgg-compacted-* marker"

echo "PASS: context refresh compaction tests"
