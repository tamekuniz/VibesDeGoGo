#!/bin/bash
# test-e2e-multitask.sh — end-to-end Step 0 -> 10 integration test combining:
# - multi-task plan (T1 -> T2) via vdgg-loop.sh
# - Claude Code PreToolUse hook recording native Read paths into .codex/.vdgg-read-*
# - deferred acceptance gate on intermediate task T1, enforced on final task T2 and Step 9
# - bundled codex & agy executors passing VDGG_HOOK_BYPASS=1 and agy shell-disabled note
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/lib/assert.sh"
. "$ROOT/tests/lib/req-fixtures.sh"

L="$ROOT/lmstudio/skills/vibesdegogolmstudio/scripts/vdgg-loop.sh"
PRETOOL="$ROOT/skills/vibesdegogo/scripts/vdgg-hook-pretool.sh"
EXEC_CODEX="$ROOT/skills/vibesdegogo/scripts/vdgg-exec-codex.sh"
EXEC_AGY="$ROOT/skills/vibesdegogo/scripts/vdgg-exec-agy.sh"

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
TMP=$(cd "$TMP" && pwd -P)

BOX="$TMP/repo"
BIN="$TMP/bin"
mkdir -p "$BOX/src" "$BIN"

# Stub codex and agy binaries to verify environment & prompt contract without real LLMs.
cat > "$BIN/codex" <<'EOF'
#!/bin/sh
out=""
{
  printf 'bypass=%s\n' "${VDGG_HOOK_BYPASS:-}"
  while [ "$#" -gt 0 ]; do
    if [ "$1" = "-o" ] && [ "$#" -ge 2 ]; then out="$2"; fi
    shift
  done
} > "${FAKE_CODEX_LOG:?}"
[ -n "$out" ] && printf '{"verdict":"approve","findings":[]}\n' > "$out"
exit 0
EOF
chmod +x "$BIN/codex"

cat > "$BIN/agy" <<'EOF'
#!/bin/sh
printf 'bypass=%s\n' "${VDGG_HOOK_BYPASS:-}"
for a in "$@"; do printf '[%s]\n' "$a"; done
exit 0
EOF
chmod +x "$BIN/agy"

# Initialize a clean git repository.
(
    cd "$BOX" || exit 1
    git init -q .
    git config user.email vdgg-e2e@example.com
    git config user.name vdgg-e2e
    printf 'part1-initial\n' > src/part1.txt
    printf 'VDGG_CONFESSION=off\n' > vdgg.conf
    git add -A && git commit -qm init
    VDGG_CWD="$BOX"
    unset VDGG_FORMATION
    source "$ROOT/.agents/skills/vibesdegogo/scripts/vdgg-state.sh"
    vdgg_state_init >/dev/null 2>&1
)

ID="$(cat "$BOX/.codex/.vdgg-active")"
TASKS="$BOX/tasks/vdgg/$ID"
assert_eq "1" "$(sed -n 's/^step=//p' "$BOX/.codex/.vdgg-state-$ID" | head -1)" "starts at step 1 (declare)"

run_loop() {
    set +e
    (
        cd "$BOX" || exit 1
        VDGG_CWD="$BOX" VDGG_CODEX_SKILL_DIR="$ROOT/.agents/skills/vibesdegogo" \
            bash "$L" "$@" >"$TMP/loop.out" 2>"$TMP/loop.err"
    )
    local rc=$?
    set -e
    echo "$rc"
}

run_pretool() {
    set +e
    printf '%s' "$1" | bash "$PRETOOL" >/dev/null 2>&1
    local rc=$?
    set -e
    echo "$rc"
}

# --- Step 0 -> 2 -> 3: requirements freeze + Claude Code Read tracking --------
STATUS=$(run_loop advance 2 requirements)
assert_exit_code 0 "$STATUS" "advance 2 requirements passes"

cat > "$TASKS/requirements.md" <<'EOF'
## Acceptance criteria
- final deliverable part2 exists (depends on T2)
  ```bash
  test -f src/part2.txt
  ```
EOF

STATUS=$(run_loop advance 3 investigating)
assert_exit_code 0 "$STATUS" "advance 3 investigating freezes requirements"

# Simulate Claude Code running `/vdgg` (no .claude/.vdgg-active, only .codex/.vdgg-active).
STATUS=$(run_pretool '{"tool_name":"Read","cwd":"'"$BOX"'","tool_input":{"file_path":"'"$BOX"'/src/part1.txt"}}')
assert_exit_code 0 "$STATUS" "Claude PreToolUse hook allows Read during /vdgg investigating"
assert_file_exists "$BOX/.codex/.vdgg-read-$ID" "Read path is recorded in .codex/.vdgg-read-<id>"
assert_contains "$(cat "$BOX/.codex/.vdgg-read-$ID")" "src/part1.txt" "recorded read log contains src/part1.txt"

printf '%s' "$VDGG_INV_COMMON" > "$TASKS/investigation.md"

# --- Step 3 -> 4: multi-task plan (T1 + T2) -----------------------------------
STATUS=$(run_loop advance 4 planning)
assert_exit_code 0 "$STATUS" "advance 4 planning passes"

cat > "$TASKS/todo.md" <<'EOF'
# Plan

## T1: update part1
- files: src/part1.txt

## T2: create part2
- files: src/part2.txt
EOF

# --- Task 1 (T1): Step 5 -> 6 -> 7 -> 8 (acceptance deferred) -----------------
STATUS=$(run_loop advance 5 task-selected)
assert_exit_code 0 "$STATUS" "T1 advance 5 task-selected passes"

(
    cd "$BOX" || exit 1
    VDGG_CWD="$BOX"
    source "$ROOT/.agents/skills/vibesdegogo/scripts/vdgg-state.sh"
    vdgg_task_begin "T1: update part1" src/part1.txt >/dev/null 2>&1
)
assert_exit_code 0 "$?" "T1 vdgg_task_begin passes"

STATUS=$(run_loop advance 6 implementing)
assert_exit_code 0 "$STATUS" "T1 advance 6 implementing passes"

printf 'part1-updated\n' > "$BOX/src/part1.txt"

STATUS=$(run_loop advance 7 testing)
assert_exit_code 0 "$STATUS" "T1 advance 7 testing passes"

# Step 7 Formation executors: verify codex & agy seats get VDGG_HOOK_BYPASS=1 and agy note.
printf 'Review T1 changes\n' > "$TASKS/review-prompt.md"
(
    cd "$BOX" || exit 1
    PATH="$BIN:$PATH" FAKE_CODEX_LOG="$TMP/codex.log" \
        VDGG_EXECUTOR_INPUT="$TASKS/review-prompt.md" \
        VDGG_EXECUTOR_OUTPUT="$TASKS/review-codex.json" \
        "$EXEC_CODEX"
)
assert_exit_code 0 "$?" "Step 7 codex seat succeeds"
assert_contains "$(cat "$TMP/codex.log")" "bypass=1" "Step 7 codex seat receives VDGG_HOOK_BYPASS=1"

(
    cd "$BOX" || exit 1
    PATH="$BIN:$PATH" \
        VDGG_EXECUTOR_INPUT="$TASKS/review-prompt.md" \
        VDGG_EXECUTOR_OUTPUT="$TASKS/review-agy.out" \
        "$EXEC_AGY"
)
assert_exit_code 0 "$?" "Step 7 agy seat succeeds"
assert_contains "$(cat "$TASKS/review-agy.out")" "bypass=1" "Step 7 agy seat receives VDGG_HOOK_BYPASS=1"
assert_contains "$(cat "$TASKS/review-agy.out")" "where shell execution is disabled" "Step 7 agy seat receives shell-disabled note"

# Intermediate task T1 must NOT deadlock on T2-dependent acceptance criteria.
STATUS=$(run_loop advance 7 verified)
assert_exit_code 0 "$STATUS" "T1 advance 7 verified passes with deferred acceptance gate"
assert_contains "$(cat "$TMP/loop.err")" "deferring full acceptance gate" "T1 stderr explains deferred acceptance gate"

STATUS=$(run_loop advance 8 progress)
assert_exit_code 0 "$STATUS" "T1 advance 8 progress passes"

# --- Task 2 (T2): Step 8 -> 5 -> 6 -> 7 -> 8 (final task enforces acceptance) -
STATUS=$(run_loop loop 5 task-selected)
assert_exit_code 0 "$STATUS" "loop back to Step 5 for T2 passes"

(
    cd "$BOX" || exit 1
    VDGG_CWD="$BOX"
    source "$ROOT/.agents/skills/vibesdegogo/scripts/vdgg-state.sh"
    vdgg_task_begin "T2: create part2" src/part2.txt >/dev/null 2>&1
)
assert_exit_code 0 "$?" "T2 vdgg_task_begin passes"

STATUS=$(run_loop advance 6 implementing)
assert_exit_code 0 "$STATUS" "T2 advance 6 implementing passes"

STATUS=$(run_loop advance 7 testing)
assert_exit_code 0 "$STATUS" "T2 advance 7 testing passes"

# Final task T2 must block verified without a clean acceptance verdict.
STATUS=$(run_loop advance 7 verified)
assert_exit_code 1 "$STATUS" "T2 (final task) blocks verified without acceptance verdict"

# Produce part2.txt, run acceptance, and pass verified.
printf 'part2-done\n' > "$BOX/src/part2.txt"
STATUS=$(run_loop acceptance)
assert_exit_code 0 "$STATUS" "T2 acceptance passes once part2.txt exists"

STATUS=$(run_loop advance 7 verified)
assert_exit_code 0 "$STATUS" "T2 advance 7 verified passes after clean acceptance"

STATUS=$(run_loop advance 8 progress)
assert_exit_code 0 "$STATUS" "T2 advance 8 progress passes"

# --- Step 8 -> 9 -> 10 --------------------------------------------------------
STATUS=$(run_loop advance 9 followup)
assert_exit_code 0 "$STATUS" "advance 9 followup passes with clean acceptance"

STATUS=$(run_loop advance 10 commit)
assert_exit_code 0 "$STATUS" "advance 10 commit reaches final step"
assert_eq "10" "$(sed -n 's/^step=//p' "$BOX/.codex/.vdgg-state-$ID" | head -1)" "final state is step 10"

echo "e2e multitask: all checks passed"
