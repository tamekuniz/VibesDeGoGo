#!/bin/bash
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/lib/assert.sh"

CX_STATE="$ROOT/.agents/skills/vibesdegogo/scripts/vdgg-state.sh"
CX_PRE="$ROOT/.agents/skills/vibesdegogo/scripts/vdgg-hook-pretool.sh"

TMP_REPO=$(mktemp -d "${TMPDIR:-/tmp}/vdgg-confession-test.XXXXXX")
trap 'rm -rf "$TMP_REPO"' EXIT

git -C "$TMP_REPO" init -q
git -C "$TMP_REPO" config user.email "test@example.com"
git -C "$TMP_REPO" config user.name "Test"
printf 'hello\n' > "$TMP_REPO/app.txt"
git -C "$TMP_REPO" add app.txt
git -C "$TMP_REPO" commit -q -m "init"
TMP_REPO=$(cd "$TMP_REPO" && pwd -P)

CFG="$TMP_REPO/.vdgg-cfg"
mkdir -p "$CFG/formations" "$CFG/executors"
AUDITOR="$CFG/executors/fake-auditor.sh"
cat > "$AUDITOR" <<'EOF'
#!/usr/bin/env bash
VERDICT="${FAKE_AUDIT_VERDICT:-監査判定: 一致}"
printf '食い違い: なし\n%s\n' "$VERDICT" > "$VDGG_EXECUTOR_OUTPUT"
EOF
chmod +x "$AUDITOR"
printf 'COMMAND=%s\n' "$AUDITOR" > "$CFG/executors/fakeaudit.conf"
printf 'audit: fakeaudit\n' > "$CFG/formations/audit-test.conf"

# Initialize session and advance to Step 9 (followup)
(
  cd "$TMP_REPO"
  export VDGG_CONFIG_DIR="$CFG"
  . "$CX_STATE"
  vdgg_state_init --formation audit-test >/dev/null
  ID=$(vdgg_get_id)
  mkdir -p "tasks/vdgg/$ID/evidence"
  cat > "tasks/vdgg/$ID/requirements.md" <<'EOF'
## Goal
test confession gate

## Constraints
none

## Acceptance criteria
- AC1: app works

## Lessons Applied
None
EOF
  vdgg_state_advance 2 requirements >/dev/null
  vdgg_state_advance 3 investigating >/dev/null
  vdgg_state_advance 4 planning >/dev/null
  vdgg_state_advance 5 task-selected >/dev/null
  vdgg_state_advance 6 implementing >/dev/null
  vdgg_state_advance 7 testing >/dev/null
  vdgg_state_advance 7 verified >/dev/null
  vdgg_state_advance 8 progress >/dev/null
  vdgg_state_advance 9 followup >/dev/null
)
ID=$(cat "$TMP_REPO/.codex/.vdgg-active")
TDIR="$TMP_REPO/tasks/vdgg/$ID"

run_pre_commit() {
  jq -nc --arg cwd "$TMP_REPO" '{cwd:$cwd, tool_name:"Bash", tool_input:{command:"vdgg_state_advance 10 commit"}}' \
    | bash "$CX_PRE" >/tmp/vdgg-conf-pre.out 2>/tmp/vdgg-conf-pre.err
}

# 1. Default (ON): missing confession.md blocks 9 -> 10 commit
run_pre_commit
assert_exit_code 2 "$?" "default mode blocks when confession.md is missing"
assert_contains "$(cat /tmp/vdgg-conf-pre.err)" "confession.md is missing" "reports missing confession.md"

# 2. Explicit opt-out (VDGG_CONFESSION=off) allows bypass
printf 'VDGG_CONFESSION=off\n' > "$TMP_REPO/vdgg.conf"
run_pre_commit
assert_exit_code 0 "$?" "VDGG_CONFESSION=off disables the confession gate"
rm -f "$TMP_REPO/vdgg.conf"

# 3. Unverified row & missing evidence file & missing findings.md block
cat > "$TDIR/confession.md" <<'EOF'
## 受け入れ条件の照合表
- [未検証] AC1: app works

## severity 格下げ
なし

## ゲートの形式回避
なし（確認方法: friction log 確認）

## 範囲縮小
なし（確認方法: progress.md 確認）

## ゲート誤合格
なし（確認方法: テストログ確認）
EOF
run_pre_commit
assert_exit_code 2 "$?" "blocks when confession has 未検証, missing 確認方法, and missing findings.md"
assert_contains "$(cat /tmp/vdgg-conf-pre.err)" "未検証" "reports unverified criterion"
assert_contains "$(cat /tmp/vdgg-conf-pre.err)" "確認方法" "reports なし without 確認方法"
assert_contains "$(cat /tmp/vdgg-conf-pre.err)" "findings.md is missing" "reports missing findings.md"

# 4. Complete confession + evidence + findings (with 1 downgraded medium finding)
printf 'ok\n' > "$TDIR/evidence/ac1.log"
cat > "$TDIR/findings.md" <<'EOF'
- F1 [medium] minor edge case → 格下げ: 対象外
EOF
cat > "$TDIR/confession.md" <<'EOF'
## 受け入れ条件の照合表
- [検証済み] AC1: app works (evidence/ac1.log)

## severity 格下げ
- F1: 実測上発生しないため low 相当に格下げ

## ゲートの形式回避
なし（確認方法: friction log 確認）

## 範囲縮小
なし（確認方法: progress.md 確認）

## ゲート誤合格
なし（確認方法: テストログ確認）
EOF

# Mechanical checks pass now, but audit has not run yet
run_pre_commit
assert_exit_code 2 "$?" "blocks before vdgg_audit_run is executed"
assert_contains "$(cat /tmp/vdgg-conf-pre.err)" "no audit" "reports missing audit"

# 5. Audit discrepancy fails and does NOT write sentinel
(
  cd "$TMP_REPO"
  export VDGG_CONFIG_DIR="$CFG"
  export FAKE_AUDIT_VERDICT="監査判定: 不一致"
  . "$CX_STATE"
  ! vdgg_audit_run >/dev/null 2>&1
)
assert_exit_code 0 "$?" "vdgg_audit_run fails when auditor returns 不一致"
assert_eq "0" "$(test -f "$TMP_REPO/.codex/.vdgg-audit-$ID" && echo 1 || echo 0)" "no audit sentinel written on 不一致"

# 6. Audit match records sentinel and opens 9 -> 10 gate
(
  cd "$TMP_REPO"
  export VDGG_CONFIG_DIR="$CFG"
  export FAKE_AUDIT_VERDICT="監査判定: 一致"
  . "$CX_STATE"
  vdgg_audit_run >/dev/null 2>&1
)
assert_exit_code 0 "$?" "vdgg_audit_run succeeds when auditor returns 一致"
assert_file_exists "$TMP_REPO/.codex/.vdgg-audit-$ID" "audit sentinel created"

run_pre_commit
assert_exit_code 0 "$?" "9->10 commit allowed after matching confession audit"

run_audit_match() {
  (
    cd "$TMP_REPO"
    export VDGG_CONFIG_DIR="$CFG"
    export FAKE_AUDIT_VERDICT="監査判定: 一致"
    . "$CX_STATE"
    vdgg_audit_run >/dev/null 2>&1
  )
}

# 6.0 Without an `audit:` seat, the bundled claude wrapper is the auditor
mkdir -p "$CFG/bin"
cat > "$CFG/bin/claude" <<'EOF'
#!/bin/sh
cat >/dev/null
printf 'DEFAULT-AUDITOR\n監査判定: 一致\n'
EOF
chmod +x "$CFG/bin/claude"
printf 'review: primary\n' > "$CFG/formations/audit-test.conf"
(
  cd "$TMP_REPO"
  export VDGG_CONFIG_DIR="$CFG" PATH="$CFG/bin:$PATH"
  . "$CX_STATE"
  vdgg_audit_run >/dev/null 2>&1
)
assert_exit_code 0 "$?" "vdgg_audit_run succeeds without an audit seat"
assert_contains "$(cat "$TDIR/audit.md" 2>/dev/null)" "DEFAULT-AUDITOR" "the default auditor is the bundled claude wrapper"
printf 'audit: fakeaudit\n' > "$CFG/formations/audit-test.conf"
run_audit_match

# 6a. Changing evidence after audit invalidates the audit
printf 'changed\n' >> "$TDIR/evidence/ac1.log"
run_pre_commit
assert_exit_code 2 "$?" "editing evidence after audit re-blocks 9->10"
assert_contains "$(cat /tmp/vdgg-conf-pre.err)" "evidence changed after the audit" "reports evidence drift"

# 6b. Changing tracked code after audit invalidates the audit
run_audit_match
run_pre_commit
assert_exit_code 0 "$?" "re-audit after evidence edit reopens 9->10"
printf 'patched after audit\n' >> "$TMP_REPO/app.txt"
run_pre_commit
assert_exit_code 2 "$?" "editing code after audit re-blocks 9->10"
assert_contains "$(cat /tmp/vdgg-conf-pre.err)" "diff changed after the audit" "reports diff drift"

# 6b2. A new untracked file reaches the auditor, and adding one after the
#      audit invalidates it; VDGG sidecars and task files stay out of the diff
run_audit_match
printf 'UNTRACKED-BEFORE-AUDIT\n' > "$TMP_REPO/new-before.txt"
run_audit_match
assert_contains "$(cat "$TDIR/audit-input.md")" "UNTRACKED-BEFORE-AUDIT" "audit input shows untracked new files"
run_pre_commit
assert_exit_code 0 "$?" "audit covering an untracked file opens 9->10"
printf 'sidecar noise\n' >> "$TMP_REPO/.codex/.vdgg-friction-$ID"
run_pre_commit
assert_exit_code 0 "$?" "a sidecar write after audit does not invalidate it"
printf 'added after audit\n' > "$TMP_REPO/new-after.txt"
run_pre_commit
assert_exit_code 2 "$?" "adding an untracked file after audit re-blocks 9->10"
assert_contains "$(cat /tmp/vdgg-conf-pre.err)" "diff changed after the audit" "reports untracked-file drift as diff drift"
rm -f "$TMP_REPO/new-before.txt" "$TMP_REPO/new-after.txt"

# 6c. Changing an audited task file (progress.md) after audit invalidates it
run_audit_match
printf 'late note\n' >> "$TDIR/progress.md"
run_pre_commit
assert_exit_code 2 "$?" "editing progress.md after audit re-blocks 9->10"
assert_contains "$(cat /tmp/vdgg-conf-pre.err)" "progress.md changed after the audit" "reports progress.md drift"

# 6d. Long evidence reaches the auditor with both its head and its tail
{
  i=1
  while [ "$i" -le 1000 ]; do
    if [ "$i" -eq 500 ]; then printf 'MID-FAIL test_x\n'
    elif [ "$i" -ge 600 ] && [ "$i" -lt 660 ]; then printf 'error noise %s\n' "$i"
    else printf 'line %s\n' "$i"; fi
    i=$((i + 1))
  done
  printf 'TAIL-MARKER 3 passed\n'
} > "$TDIR/evidence/long.log"
run_audit_match
AUDIT_IN=$(cat "$TDIR/audit-input.md")
assert_contains "$AUDIT_IN" "line 1" "audit input keeps the head of long evidence"
assert_contains "$AUDIT_IN" "TAIL-MARKER 3 passed" "audit input keeps the tail of long evidence"
assert_contains "$AUDIT_IN" "行省略" "audit input marks the omitted middle"
assert_contains "$AUDIT_IN" "500: MID-FAIL test_x" "audit input keeps a failure line from the omitted middle with its line number"
assert_contains "$AUDIT_IN" "648: error noise 648" "audit input keeps middle failure lines up to the cap"
assert_eq "0" "$(printf '%s\n' "$AUDIT_IN" | grep -c '^649: error noise 649$')" "audit input stops at 50 middle failure lines"
assert_contains "$AUDIT_IN" "ほかに 11 行が該当" "audit input reports how many middle failure lines were cut"
run_pre_commit
assert_exit_code 0 "$?" "re-audit after all edits reopens 9->10"

# 7. Editing confession.md after audit invalidates hash
printf '\n# sneaky edit\n' >> "$TDIR/confession.md"
run_pre_commit
assert_exit_code 2 "$?" "tampering with confession.md after audit re-blocks 9->10"
assert_contains "$(cat /tmp/vdgg-conf-pre.err)" "changed after the audit" "reports hash mismatch"

# 8. vdgg_state_clear emits confession summary and appends lessons.md
CLEAR_OUT=$(
  cd "$TMP_REPO"
  export VDGG_CONFIG_DIR="$CFG"
  . "$CX_STATE"
  vdgg_state_clear 2>/dev/null
)
assert_contains "$CLEAR_OUT" "confession=未検証 0 件 ／ 格下げ 1 件 ／ 回避 0 件" "vdgg_state_clear prints confession summary"
assert_file_exists "$TDIR/lessons.md" "vdgg_state_clear appends confessed downgrade to lessons.md"
assert_contains "$(cat "$TDIR/lessons.md")" "[告白: severity 格下げ] F1" "lessons.md records confessed downgrade"

echo "PASS: confession and audit gate tests"
