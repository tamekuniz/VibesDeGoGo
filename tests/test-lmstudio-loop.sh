#!/bin/bash
# LM Studio edition loop tools (vdgg-loop.sh): freeze / interventions / stuck
# gates wrapped around the core state transitions, plus the beat. The core
# scripts are only sourced read-only.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/lib/assert.sh"

L="$ROOT/lmstudio/skills/vibesdegogolmstudio/scripts/vdgg-loop.sh"
TMPDIR_VDGG=$(mktemp -d)
trap 'rm -rf "$TMPDIR_VDGG"' EXIT

BOX="$TMPDIR_VDGG/repo"
mkdir -p "$BOX/src"
cd "$BOX" || exit 1
git init -q .
git config user.email vdgg-test@example.com
git config user.name vdgg-test
printf 'one\n' > src/a.sh
git add -A && git commit -qm init

run_loop() { # subcommand args...
    set +e
    VDGG_LM_ROOT="$BOX" VDGG_CODEX_SKILL_DIR="$ROOT/.agents/skills/vibesdegogo" \
        bash "$L" "$@" >/tmp/vdgg-loop-test.out 2>/tmp/vdgg-loop-test.err
    local rc=$?
    set -e
    echo "$rc"
}

# Session bootstrap through the core helpers (read-only reuse).
(
    cd "$BOX" || exit 1
    VDGG_CWD="$BOX"
    # Hosts (e.g. the ClaudeQwen wrapper) may export VDGG_FORMATION;
    # the bootstrap must not depend on it — the formation-scoped test below
    # rewrites an empty formation= line itself.
    unset VDGG_FORMATION
    # shellcheck source=/dev/null
    source "$ROOT/.agents/skills/vibesdegogo/scripts/vdgg-state.sh"
    vdgg_state_init >/dev/null 2>&1
)
ID="$(cat "$BOX/.codex/.vdgg-active")"
assert_ne "" "$ID" "core init created a session"

REQ="$BOX/tasks/vdgg/$ID/requirements.md"

# --- advance + freeze ----------------------------------------------------------
STATUS=$(run_loop advance 2 requirements)
assert_exit_code 0 "$STATUS" "advance 2 ok"
printf '## Acceptance criteria\n- always true\n  ```bash\n  true\n  ```\n' > "$REQ"
STATUS=$(run_loop advance 3 investigating)
assert_exit_code 0 "$STATUS" "advance 3 ok"
assert_file_exists "$BOX/.codex/.vdgg-requirements-$ID" "advance 3 froze requirements"
assert_file_exists "$BOX/.codex/.vdgg-requirements-$ID.sha256" "freeze recorded the hash"

printf 'lowered bar\n' >> "$REQ"
STATUS=$(run_loop advance 4 planning)
assert_exit_code 1 "$STATUS" "drifted requirements block the next transition"
assert_contains "$(cat /tmp/vdgg-loop-test.err)" "freeze-restore" "block message offers the restore path"
STATUS=$(run_loop freeze-check)
assert_exit_code 1 "$STATUS" "freeze-check reports drift"

STATUS=$(run_loop freeze-restore)
assert_exit_code 0 "$STATUS" "freeze-restore passes"
STATUS=$(run_loop advance 4 planning)
assert_exit_code 0 "$STATUS" "restored requirements allow the transition"

printf '\nuser-agreed change\n' >> "$REQ"
STATUS=$(run_loop advance 5 task-selected)
assert_exit_code 1 "$STATUS" "consented change still needs an explicit re-freeze"
STATUS=$(run_loop freeze-refreeze)
assert_exit_code 0 "$STATUS" "freeze-refreeze passes"
HIST_LINES=$(wc -l < "$BOX/.codex/.vdgg-requirements-history-$ID" | tr -d ' ')
assert_eq "2" "$HIST_LINES" "history log has both freeze lines"
STATUS=$(run_loop advance 5 task-selected)
assert_exit_code 0 "$STATUS" "transition passes after re-freeze"

# --- plan size gate (TASK_SIZE) -----------------------------------------------
write_todo_bad() {
    printf '## T1: first change\n\n### Location\n`src/a.sh:1`\n\n### Location\n`src/b.sh:1`\n\n### Intent\ntwo places in one task\n\n## T2: second change\n\n### Location\n`src/c.sh:1`\n\n### Intent\none place\n' > "$BOX/tasks/vdgg/$ID/todo.md"
}
write_todo_small() {
    printf '## T1: first change\n\n### Location\n`src/a.sh:1`\n\n### Intent\none place\n\n## T2: second change\n\n### Location\n`src/c.sh:1`\n\n### Intent\none place\n' > "$BOX/tasks/vdgg/$ID/todo.md"
}
printf 'TASK_SIZE=1\n' > "$BOX/vdgg.conf"
write_todo_bad
STATUS=$(run_loop advance 5 task-selected)
assert_exit_code 1 "$STATUS" "TASK_SIZE blocks an oversized task"
assert_contains "$(cat /tmp/vdgg-loop-test.err)" "TASK_SIZE=1" "block names the cap"
assert_contains "$(cat /tmp/vdgg-loop-test.err)" "T1" "block names the offending task"
write_todo_small
STATUS=$(run_loop advance 5 task-selected)
assert_exit_code 0 "$STATUS" "compliant plan passes the gate"

# per-formation override: TASK_SIZE_<formation> wins over TASK_SIZE
sed -i.bak 's/^formation=$/formation=qwen/' "$BOX/.codex/.vdgg-state-$ID" && rm -f "$BOX/.codex/.vdgg-state-$ID.bak"
printf 'TASK_SIZE=9\nTASK_SIZE_qwen=1\n' > "$BOX/vdgg.conf"
write_todo_bad
STATUS=$(run_loop advance 5 task-selected)
assert_exit_code 1 "$STATUS" "formation-scoped cap applies"
write_todo_small
STATUS=$(run_loop advance 5 task-selected)
assert_exit_code 0 "$STATUS" "compliant plan passes the formation-scoped gate"
rm "$BOX/vdgg.conf"

# --- interventions -------------------------------------------------------------
printf '## I-1: stop touching that module\nuse the adapter instead\n' > "$BOX/tasks/vdgg/$ID/interventions.md"
STATUS=$(run_loop advance 6 implementing)
assert_exit_code 1 "$STATUS" "undigested intervention blocks the transition"
assert_contains "$(cat /tmp/vdgg-loop-test.err)" "I-1" "block names the pending id"
STATUS=$(run_loop interventions)
assert_exit_code 0 "$STATUS" "interventions command runs"
assert_contains "$(cat /tmp/vdgg-loop-test.out)" "I-1" "pending list shows I-1"

printf '# progress\n\n### Intervention: I-1\nswitched to the adapter as instructed\n' > "$BOX/tasks/vdgg/$ID/progress.md"
STATUS=$(run_loop advance 6 implementing)
assert_exit_code 0 "$STATUS" "digested intervention allows the transition"
STATUS=$(run_loop interventions)
assert_eq "pending:" "$(cat /tmp/vdgg-loop-test.out)" "no pending after digest"

# --- stuck detection on loop ----------------------------------------------------
printf 'two\n' >> src/a.sh
STATUS=$(run_loop loop 6 implementing)
assert_exit_code 0 "$STATUS" "loop after a code change passes"

STATUS=$(run_loop loop 6 implementing)
assert_exit_code 0 "$STATUS" "first no-change loop passes"
STATUS=$(run_loop loop 6 implementing)
assert_exit_code 1 "$STATUS" "second no-change loop refused"
assert_contains "$(cat /tmp/vdgg-loop-test.err)" "dead-ends.md" "refusal names dead-ends.md"

printf '## Dead end: appending never fixes it\nsymptom -> wrong assumption -> new approach\n' >> "$BOX/tasks/vdgg/$ID/dead-ends.md"
STATUS=$(run_loop loop 6 implementing)
assert_exit_code 0 "$STATUS" "dead-end entry unblocks the retry"

# --- acceptance evaluation -----------------------------------------------------
write_req_pass() {
    printf '## Acceptance criteria\n- always true\n  ```bash\n  true\n  ```\n' > "$REQ"
}
LOOP=$(sed -n 's/^loop_count=//p' "$BOX/.codex/.vdgg-state-$ID" | head -1)

STATUS=$(run_loop advance 7 verified)
assert_exit_code 1 "$STATUS" "verified blocked without an acceptance verdict"
assert_contains "$(cat /tmp/vdgg-loop-test.err)" "vdgg-loop.sh acceptance" "block names the acceptance command"

write_req_pass
printf -- '- always false\n  ```bash\n  false\n  ```\n' >> "$REQ"
STATUS=$(run_loop acceptance)
assert_exit_code 1 "$STATUS" "acceptance fails when a criterion fails"
assert_contains "$(cat /tmp/vdgg-loop-test.out)" "1/2" "run reports the pass count"
assert_file_exists "$BOX/tasks/vdgg/$ID/review/acceptance-$LOOP.md" "report written per loop"
assert_file_exists "$BOX/.codex/.vdgg-acceptance-$ID-$LOOP" "verdict sidecar written"

STATUS=$(run_loop freeze-refreeze)
assert_exit_code 0 "$STATUS" "re-freeze onto the failing-bar (setup for the verdict gate)"
STATUS=$(run_loop advance 7 verified)
assert_exit_code 1 "$STATUS" "dirty verdict blocks verified"
assert_contains "$(cat /tmp/vdgg-loop-test.err)" "not clean" "block explains the dirty verdict"

write_req_pass
STATUS=$(run_loop freeze-refreeze)
assert_exit_code 0 "$STATUS" "re-freeze onto the fixed bar"
STATUS=$(run_loop advance 7 verified)
assert_exit_code 1 "$STATUS" "verified still blocked: verdict predates the bar rewrite"
assert_contains "$(cat /tmp/vdgg-loop-test.err)" "changed after the acceptance run" "block names the sha mismatch"
STATUS=$(run_loop acceptance)
assert_exit_code 0 "$STATUS" "clean acceptance run passes"
STATUS=$(run_loop advance 7 testing)
assert_exit_code 0 "$STATUS" "testing transition needs no verdict"
STATUS=$(run_loop advance 7 verified)
assert_exit_code 0 "$STATUS" "clean verdict allows verified"

# --- metronome -----------------------------------------------------------------
STATUS=$(run_loop watch-status)
assert_exit_code 0 "$STATUS" "watch-status runs"
assert_contains "$(cat /tmp/vdgg-loop-test.out)" "watch_verdict=ALIVE" "fresh beat is ALIVE"
STATUS=$(run_loop watch-tick)
assert_exit_code 0 "$STATUS" "watch-tick succeeds"
assert_file_exists "$BOX/tasks/vdgg/$ID/watchlog.md" "tick logs the watchlog"
assert_contains "$(cat "$BOX/tasks/vdgg/$ID/watchlog.md")" "verdict=ALIVE" "watchlog records the ALIVE pulse"

printf 'WATCH_BEAT_LIVE=1\n' > "$BOX/vdgg.conf"
sleep 2
STATUS=$(run_loop watch-status)
assert_contains "$(cat /tmp/vdgg-loop-test.out)" "watch_verdict=SUSPECT" "stale beat with no stop note is SUSPECT"

printf 'stopped | ask-continue | waiting for the user\n' > "$BOX/tasks/vdgg/$ID/status.md"
STATUS=$(run_loop watch-status)
assert_contains "$(cat /tmp/vdgg-loop-test.out)" "watch_verdict=IDLE" "a stop note downgrades the stale beat to IDLE"
rm "$BOX/tasks/vdgg/$ID/status.md"
printf 'WATCH_BEAT_LIVE=1\nWATCH_STALL=1\n' > "$BOX/vdgg.conf"
STATUS=$(run_loop watch-status)
assert_contains "$(cat /tmp/vdgg-loop-test.out)" "watch_verdict=DEAD" "past WATCH_STALL with no stop note is DEAD"

printf 'WATCH_BEAT_LIVE=1\nWATCH_STALL=1\nWATCH_LLM_CMD=echo "VERDICT: INTERVENE try the adapter"\n' > "$BOX/vdgg.conf"
STATUS=$(run_loop watch-tick)
assert_exit_code 0 "$STATUS" "tick with a watchdog AI succeeds"
assert_contains "$(cat "$BOX/tasks/vdgg/$ID/watchlog.md")" "VERDICT: INTERVENE" "AI consult lands in the watchlog"

# --- status / auto-resume / mine ----------------------------------------------
STATUS=$(run_loop status)
assert_exit_code 0 "$STATUS" "status runs"
OUT=$(cat /tmp/vdgg-loop-test.out)
assert_contains "$OUT" "watch_verdict=" "status shows the pulse card"
assert_contains "$OUT" "freeze=" "status shows the freeze state"
assert_contains "$OUT" "acceptance_loop=" "status shows the acceptance state"

printf 'WATCH_BEAT_LIVE=1\nWATCH_STALL=1\nWATCH_LLM_CMD=echo "VERDICT: INTERVENE check the tests first"\nWATCH_RESUME=on\nWATCH_RESUME_CMD=true\n' > "$BOX/vdgg.conf"
STATUS=$(run_loop watch-tick)
assert_exit_code 0 "$STATUS" "auto-resume tick succeeds"
assert_contains "$(cat "$BOX/tasks/vdgg/$ID/interventions.md")" "I-watch-" "INTERVENE lands in interventions.md"
assert_contains "$(cat "$BOX/tasks/vdgg/$ID/watchlog.md")" "resume=intervened" "watchlog records the intervention"
assert_contains "$(cat "$BOX/tasks/vdgg/$ID/watchlog.md")" "resume=cmd" "WATCH_RESUME_CMD ran"
STATUS=$(run_loop watch-tick)
assert_contains "$(cat "$BOX/tasks/vdgg/$ID/watchlog.md")" "resume=skip-dup" "identical nudge is deduplicated"
STATUS=$(run_loop advance 8 progress)
assert_exit_code 1 "$STATUS" "the metronome nudge blocks the next transition"
assert_contains "$(cat /tmp/vdgg-loop-test.err)" "I-watch" "the block names the nudge"

STATUS=$(run_loop mine)
assert_exit_code 0 "$STATUS" "mine runs with the advisor AI"
assert_file_exists "$BOX/tasks/vdgg/improvements/lesson-candidates.md" "lesson candidates file written"
assert_contains "$(cat "$BOX/tasks/vdgg/improvements/lesson-candidates.md")" "## Mining" "mining section appended"

# gate-ahead: force the state file to step 4 and give an ALIVE pulse; a
# missing todo.md must surface as a gate-ahead block in the watchlog.
sed -i.bak 's/^step=.*/step=4/' "$BOX/.codex/.vdgg-state-$ID" && rm -f "$BOX/.codex/.vdgg-state-$ID.bak"
printf 'WATCH_LLM_CMD=echo "VERDICT: LEAVE"\n' > "$BOX/vdgg.conf"
STATUS=$(run_loop beat)
STATUS=$(run_loop watch-tick)
assert_exit_code 0 "$STATUS" "alive tick succeeds"
assert_contains "$(cat "$BOX/tasks/vdgg/$ID/watchlog.md")" "gate-ahead step=4" "gate-ahead advice logged on the alive pulse"

STATUS=$(run_loop beat)
assert_exit_code 0 "$STATUS" "beat passes"
assert_file_exists "$BOX/.codex/.vdgg-beat-$ID" "beat file touched"

# --- VDGG_CWD fallback from outside repo --------------------------------------
set +e
(
    cd /tmp || exit 1
    unset VDGG_LM_ROOT
    VDGG_CWD="$BOX" VDGG_CODEX_SKILL_DIR="$ROOT/.agents/skills/vibesdegogo" \
        bash "$L" status >/tmp/vdgg-loop-cwd.out 2>/tmp/vdgg-loop-cwd.err
)
CWD_RC=$?
set -e
assert_exit_code 0 "$CWD_RC" "vdgg-loop honors VDGG_CWD when invoked outside repo"
assert_contains "$(cat /tmp/vdgg-loop-cwd.out)" "id=$ID" "VDGG_CWD resolves the active session"

# --- ### heading acceptance criteria + pre-freeze validation + 9->6 loop ------
BOX2="$TMPDIR_VDGG/repo2"
mkdir -p "$BOX2/src"
(
    cd "$BOX2" || exit 1
    git init -q .
    git config user.email vdgg-test@example.com
    git config user.name vdgg-test
    printf 'one\n' > src/a.sh
    git add -A && git commit -qm init
    VDGG_CWD="$BOX2"
    unset VDGG_FORMATION
    source "$ROOT/.agents/skills/vibesdegogo/scripts/vdgg-state.sh"
    vdgg_state_init >/dev/null 2>&1
)
ID2="$(cat "$BOX2/.codex/.vdgg-active")"
REQ2="$BOX2/tasks/vdgg/$ID2/requirements.md"
run_loop2() {
    set +e
    (
        cd /tmp || exit 1
        unset VDGG_LM_ROOT
        VDGG_CWD="$BOX2" VDGG_CODEX_SKILL_DIR="$ROOT/.agents/skills/vibesdegogo" \
            bash "$L" "$@" >/tmp/vdgg-loop-test2.out 2>/tmp/vdgg-loop-test2.err
    )
    local rc=$?
    set -e
    echo "$rc"
}
STATUS=$(run_loop2 advance 2 requirements)
assert_exit_code 0 "$STATUS" "repo2 advance 2 ok"
printf '## Acceptance criteria\nJust prose with no criteria bullets or headings.\n' > "$REQ2"
STATUS=$(run_loop2 advance 3 investigating)
assert_exit_code 1 "$STATUS" "advance 3 blocks freeze when 0 acceptance criteria are extracted"
assert_contains "$(cat /tmp/vdgg-loop-test2.err)" "0 acceptance criteria" "pre-freeze block explains empty criteria"

cat > "$REQ2" <<'EOF'
## Acceptance criteria

### AC-1: repo root file exists
- nested bullet explanation must not split into a separate criterion
```bash
test -f src/a.sh
```
EOF
STATUS=$(run_loop2 advance 3 investigating)
assert_exit_code 0 "$STATUS" "advance 3 accepts ### heading acceptance criteria"
STATUS=$(run_loop2 advance 4 planning)
STATUS=$(run_loop2 advance 5 task-selected)
STATUS=$(run_loop2 advance 6 implementing)
STATUS=$(run_loop2 advance 7 testing)
STATUS=$(run_loop2 acceptance)
assert_exit_code 0 "$STATUS" "acceptance runs ### heading criterion from repo root even when invoked from /tmp"
STATUS=$(run_loop2 advance 7 verified)
assert_exit_code 0 "$STATUS" "advance 7 verified passes with ### heading acceptance verdict"
STATUS=$(run_loop2 advance 8 progress)
assert_exit_code 0 "$STATUS" "advance 8 progress ok"
STATUS=$(VDGG_CONFESSION=off run_loop2 advance 10 commit)
assert_exit_code 1 "$STATUS" "step 8 cannot skip to step 10"
assert_contains "$(cat /tmp/vdgg-loop-test2.err)" "step 8 -> 10 is not allowed" "refused transition names the jump"
assert_contains "$(cat /tmp/vdgg-loop-test2.err)" "allowed next steps: 8, 9, 5" "refused transition lists the allowed steps"
STATUS=$(run_loop2 advance 9 followup)
assert_exit_code 0 "$STATUS" "advance 9 followup ok"
# followups command collects from tasks/vdgg/*/followup*.md and deduplicates on re-run
mkdir -p "$BOX2/tasks/vdgg/20260101-0000-old1"
cat > "$BOX2/tasks/vdgg/20260101-0000-old1/followup-r0.md" <<'EOF'
# Followups
1. severity=low — tidy helper
- second item
EOF
STATUS=$(run_loop2 followups)
assert_exit_code 0 "$STATUS" "followups collect succeeds"
assert_contains "$(cat /tmp/vdgg-loop-test2.out)" "added=2, pending=2" "followups collects 2 entries"
STATUS=$(run_loop2 followups)
assert_exit_code 0 "$STATUS" "followups re-run succeeds"
assert_contains "$(cat /tmp/vdgg-loop-test2.out)" "added=0, pending=2" "followups deduplicates already-collected entries"
# followups done marks exactly one pending entry as [x]; re-collect keeps it closed
STATUS=$(run_loop2 followups done "e")
assert_exit_code 1 "$STATUS" "followups done refuses an ambiguous match"
STATUS=$(run_loop2 followups done "tidy helper")
assert_exit_code 0 "$STATUS" "followups done marks a matching entry"
assert_contains "$(cat "$BOX2/tasks/vdgg/followups.md")" "- [x] [20260101-0000-old1] severity=low — tidy helper" "followups done writes [x]"
assert_contains "$(cat /tmp/vdgg-loop-test2.out)" "pending=1" "followups done reports the new pending count"
STATUS=$(run_loop2 followups done "no such item")
assert_exit_code 1 "$STATUS" "followups done refuses a missing match"
STATUS=$(run_loop2 followups done)
assert_exit_code 1 "$STATUS" "followups done needs a match text"
STATUS=$(run_loop2 followups)
assert_contains "$(cat /tmp/vdgg-loop-test2.out)" "added=0, pending=1" "re-collect does not reopen a done entry"
printf 'VDGG_CONFESSION=off\n' > "$BOX2/vdgg.conf"
STATUS=$(run_loop2 advance 10 commit)
assert_exit_code 0 "$STATUS" "advance 10 commit ok"
STATUS=$(run_loop2 loop 6 implementing)
assert_exit_code 0 "$STATUS" "loop 6 implementing from step 10 (commit) succeeds"

# --- Formation `watch:` seat (WATCH_AI) drives watch-tick consult -------------
CFG_WATCH="$BOX2/.vdgg-cfg-watch"
mkdir -p "$CFG_WATCH/formations" "$CFG_WATCH/executors"
cat > "$CFG_WATCH/executors/fake-watch.sh" <<'EOF'
#!/usr/bin/env bash
printf 'VERDICT: LEAVE\nFormation watch seat responded.\n' > "$VDGG_EXECUTOR_OUTPUT"
EOF
chmod +x "$CFG_WATCH/executors/fake-watch.sh"
printf 'COMMAND=%s\n' "$CFG_WATCH/executors/fake-watch.sh" > "$CFG_WATCH/executors/fakewatch.conf"
cat > "$CFG_WATCH/formations/watch-test.conf" <<'EOF'
watch: fakewatch
EOF
grep -v '^formation=' "$BOX2/.codex/.vdgg-state-$ID2" > "$BOX2/.codex/.vdgg-state-$ID2.tmp"
printf 'formation=watch-test\n' >> "$BOX2/.codex/.vdgg-state-$ID2.tmp"
mv "$BOX2/.codex/.vdgg-state-$ID2.tmp" "$BOX2/.codex/.vdgg-state-$ID2"
touch -t 202001010000 "$BOX2/.codex/.vdgg-beat-$ID2"
set +e
(
    cd "$BOX2" || exit 1
    VDGG_CONFIG_DIR="$CFG_WATCH" VDGG_CWD="$BOX2" VDGG_CODEX_SKILL_DIR="$ROOT/.agents/skills/vibesdegogo" \
        bash "$L" watch-tick >/tmp/vdgg-loop-watch.out 2>/tmp/vdgg-loop-watch.err
)
WRC=$?
set -e
assert_exit_code 0 "$WRC" "watch-tick with Formation watch: seat succeeds"
assert_contains "$(cat "$BOX2/tasks/vdgg/$ID2/watchlog.md")" "Formation watch seat responded." "watch-tick consults Formation watch: seat"

echo "lmstudio-loop: all checks passed"
