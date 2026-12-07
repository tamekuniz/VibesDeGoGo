#!/bin/bash
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/lib/assert.sh"

TMPDIR_VDGG=$(mktemp -d)
trap 'rm -rf "$TMPDIR_VDGG"' EXIT

cd "$TMPDIR_VDGG" || exit 1
VDGG_CWD="$TMPDIR_VDGG"
source "$ROOT/skills/vibesdegogo/scripts/vdgg-state.sh"

# 0. vdgg_state_init emits Step 0-2 (declare) guide to stderr.
INIT_OUT="$TMPDIR_VDGG/init.out"
INIT_ERR="$TMPDIR_VDGG/init.err"
vdgg_state_init >"$INIT_OUT" 2>"$INIT_ERR"
assert_contains "$(cat "$INIT_ERR")" "[VDGG Step Guide: declare]" "init emits declare guide"

# 1. advance emits the matching step guide to stderr and keeps stdout empty.
OUT_FILE="$TMPDIR_VDGG/out"
ERR_FILE="$TMPDIR_VDGG/err"
vdgg_state_advance 2 requirements >"$OUT_FILE" 2>"$ERR_FILE"
assert_eq "" "$(cat "$OUT_FILE")" "advance keeps stdout empty"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Step Guide: requirements]" "requirements guide header emitted"
assert_contains "$(cat "$ERR_FILE")" "自分の言葉で言い換える" "requirements guide body emitted"

vdgg_state_advance 3 investigating >"$OUT_FILE" 2>"$ERR_FILE"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Step Guide: investigating]" "investigating guide emitted"

vdgg_state_advance 4 planning >"$OUT_FILE" 2>"$ERR_FILE"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Step Guide: planning]" "planning guide emitted"

vdgg_state_advance 5 task-selected >"$OUT_FILE" 2>"$ERR_FILE"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Step Guide: task-selected]" "task-selected guide emitted"

vdgg_state_advance 6 implementing >"$OUT_FILE" 2>"$ERR_FILE"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Step Guide: implementing]" "implementing guide emitted"
assert_contains "$(cat "$ERR_FILE")" "entered Step 6 without vdgg_task_begin" "warns when entering Step 6 without allowlist"

# 1b. Recovery 6 -> 5 task-selected is allowed when allowlist is empty.
vdgg_state_advance 5 task-selected >"$OUT_FILE" 2>"$ERR_FILE"
assert_eq "0" "$?" "6->5 recovery succeeds when allowlist is empty"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Step Guide: task-selected]" "6->5 recovery emits task-selected guide"
vdgg_state_advance 6 implementing >/dev/null 2>&1

# 2. loop=1 emits guide without Attack-the-Premise warning; loop=2 emits warning.
vdgg_state_loop 6 implementing >"$OUT_FILE" 2>"$ERR_FILE"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Step Guide: implementing]" "loop=1 emits implementing guide"
case "$(cat "$ERR_FILE")" in
    *"Attack the Premise"*)
        assert_eq "no-warning" "got-warning" "loop=1 must not emit Attack the Premise warning"
        ;;
esac

vdgg_state_loop 6 implementing >"$OUT_FILE" 2>"$ERR_FILE"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Guide WARNING] loop=2" "loop=2 emits Attack the Premise warning"

# 3. testing emits guide (including parallel multi-lens + fix code guidance); verified does not duplicate it.
vdgg_state_advance 7 testing >"$OUT_FILE" 2>"$ERR_FILE"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Step Guide: testing]" "testing guide emitted"
assert_contains "$(cat "$ERR_FILE")" "vdgg_review_merge" "testing guide names vdgg_review_merge"
assert_contains "$(cat "$ERR_FILE")" "解決用コード" "testing guide requires concrete fix code"

# 3b. reflection emits 06r-reflection.md (including up-to-3 review fixes rule) and Attack-the-Premise warning when loop>=2.
vdgg_state_advance 6 reflection >"$OUT_FILE" 2>"$ERR_FILE"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Step Guide: reflection]" "reflection guide emitted"
assert_contains "$(cat "$ERR_FILE")" "最大 3 件まで" "reflection guide states up-to-3 review fixes limit"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Guide WARNING] loop=2" "reflection at loop=2 emits Attack the Premise warning"
vdgg_state_loop 6 implementing >/dev/null 2>&1
vdgg_state_advance 7 testing >/dev/null 2>&1

vdgg_state_advance 7 verified >"$OUT_FILE" 2>"$ERR_FILE"
case "$(cat "$ERR_FILE")" in
    *"[VDGG Step Guide:"*)
        assert_eq "no-guide" "got-guide" "verified must not duplicate testing guide"
        ;;
esac

# 4. progress, 8->5 reset, followup, commit all emit their guides.
vdgg_state_advance 8 progress >"$OUT_FILE" 2>"$ERR_FILE"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Step Guide: progress]" "progress guide emitted"

vdgg_state_advance 5 task-selected >"$OUT_FILE" 2>"$ERR_FILE"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Step Guide: task-selected]" "8->5 emits task-selected guide"

vdgg_state_advance 6 implementing >/dev/null 2>&1
vdgg_state_advance 7 testing >/dev/null 2>&1
vdgg_state_advance 7 verified >/dev/null 2>&1
vdgg_state_advance 8 progress >/dev/null 2>&1

vdgg_state_advance 9 followup >"$OUT_FILE" 2>"$ERR_FILE"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Step Guide: followup]" "followup guide emitted"

vdgg_state_advance 10 commit >"$OUT_FILE" 2>"$ERR_FILE"
assert_contains "$(cat "$ERR_FILE")" "[VDGG Step Guide: commit]" "commit guide emitted"

# 5. VDGG_GUIDES=off suppresses output; missing guides dir never fails transition.
VDGG_GUIDES=off vdgg_state_advance 6 implementing >"$OUT_FILE" 2>"$ERR_FILE"
case "$(cat "$ERR_FILE")" in
    *"[VDGG Step Guide:"*)
        assert_eq "suppressed" "emitted" "VDGG_GUIDES=off suppresses step guide"
        ;;
esac

VDGG_GUIDES_DIR="$TMPDIR_VDGG/no-such-dir" vdgg_state_advance 7 testing >"$OUT_FILE" 2>"$ERR_FILE"
assert_eq "0" "$?" "missing guides dir does not fail advance"

echo "PASS: test-step-guides"
