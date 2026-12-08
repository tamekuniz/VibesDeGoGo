#!/usr/bin/env bash
# VibesDeGoGo! for LM Studio — loop tools (vdgg-loop.sh).
#
# The LM Studio edition has no PreToolUse hooks, so its gates live in this
# helper: where the Claude Code / Codex editions enforce in hook code, this
# edition enforces in the wrapper commands the skill tells the agent to use.
# The core state helpers (.agents/skills/vibesdegogo/scripts/vdgg-state.sh)
# are reused READ-ONLY — this file never edits them.
#
# Usage (from the repo root, or pass VDGG_LM_ROOT):
#   bash vdgg-loop.sh advance <step> <phase>   # gated core advance + beat
#   bash vdgg-loop.sh loop <step> <phase>      # gated core loop   + beat
#   bash vdgg-loop.sh beat                     # metronome heartbeat only
#   bash vdgg-loop.sh freeze-check             # requirements drift check
#   bash vdgg-loop.sh freeze-restore           # restore the frozen copy
#   bash vdgg-loop.sh freeze-refreeze          # re-freeze (needs user consent)
#   bash vdgg-loop.sh acceptance               # run acceptance criteria, record verdict
#   bash vdgg-loop.sh interventions            # list pending interventions
#   bash vdgg-loop.sh watch-status             # pulse card (no logging)
#   bash vdgg-loop.sh watch-tick               # pulse + watchlog + watchdog-AI consult
#   bash vdgg-loop.sh status                   # one-screen session overview
#   bash vdgg-loop.sh followups [collect|list] # collect/list pending follow-ups -> tasks/vdgg/followups.md
#   bash vdgg-loop.sh followups done <text>    # mark the one pending follow-up containing <text> as [x]
#   bash vdgg-loop.sh compaction [check|ack]   # context refresh directive/ack (compaction.md -> /compact)
#   bash vdgg-loop.sh mine                     # lesson mining -> improvements/lesson-candidates.md
#
# Auto-resume (opt-in): with WATCH_RESUME=on, an INTERVENE verdict from the
# watchdog AI is written into tasks/vdgg/{id}/interventions.md as a new
# `## I-watch-<ts>` entry (the worker gate forces it to be digested), and
# WATCH_RESUME_CMD is run once so a host CLI can wake the worker. Near-
# identical nudges are deduplicated.
#
# Metronome: the wrapper commands touch a beat file; a cron'd `watch-tick`
# (or a human) reads the vitals and logs ALIVE / IDLE / SUSPECT / DEAD.
# On SUSPECT/DEAD only, a small watchdog AI may be consulted (advisory):
# WATCH_LLM_CMD="<cmd taking the prompt on stdin>" or WATCH_API_BASE +
# WATCH_MODEL (OpenAI-compatible /chat/completions — works with LM Studio's
# or llama.cpp's server) in vdgg.conf. The AI never enforces anything.
#
# Gates enforced (mirroring the other editions):
#   requirements freeze — the first `advance 3 investigating` freezes
#     requirements.md (copy + sha256 in .codex/). After that, any drift
#     blocks every gated command until freeze-restore or a consented
#     freeze-refreeze.
#   interventions — every `## I-<id>` entry in tasks/vdgg/{id}/interventions.md
#     (written by the human or the metronome) must be answered in progress.md
#     under `### Intervention: <id>` with a non-empty body before any
#     transition proceeds.
#   stuck detection — after STUCK_AFTER (default 2, vdgg.conf) consecutive
#     retry loops with an unchanged code fingerprint, `loop` is refused until
#     tasks/vdgg/{id}/dead-ends.md has grown.
#   acceptance (from infinitLooper) — every bullet under "## Acceptance
#     criteria" in requirements.md carries a ```bash fence proving it;
#     `acceptance` extracts and RUNS those commands, writing a verdict
#     sidecar per loop. `advance 7 verified` requires a clean verdict for
#     the current loop whose requirements sha256 still matches — the bar
#     cannot be lowered after it was proven.
#   plan size (opt-in) — TASK_SIZE=<n> in vdgg.conf (or
#     TASK_SIZE_<formation>=<n> to scale the cap with the active formation,
#     e.g. small for a local-model executor, larger for a strong one) caps
#     the `### Location` blocks one task in todo.md may carry; `advance 5
#     task-selected` refuses when any task exceeds it. 0/unset = no limit.
#
# Honest limitation: with no hooks, a session that bypasses this wrapper and
# calls vdgg_state_* directly steps outside every gate here. The wrapper IS
# the contract of this edition; the metronome (watch-tick) is the backstop
# that notices when gates were skipped.
set -u

ROOT="${VDGG_LM_ROOT:-${VDGG_CWD:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}}"
SIDE="$ROOT/.codex"
ID="$(cat "$SIDE/.vdgg-active" 2>/dev/null || true)"
STATE="$SIDE/.vdgg-state-$ID"
TASKS="$ROOT/tasks/vdgg/$ID"

core_state() {
    local c="${VDGG_CODEX_SKILL_DIR:-$HOME/.agents/skills/vibesdegogo}"
    [ -f "$c/scripts/vdgg-state.sh" ] || c="$ROOT/.agents/skills/vibesdegogo"
    if [ ! -f "$c/scripts/vdgg-state.sh" ]; then
        echo "vdgg-loop: core vdgg-state.sh not found (set VDGG_CODEX_SKILL_DIR)" >&2
        return 1
    fi
    VDGG_CWD="$ROOT"
    # shellcheck source=/dev/null
    . "$c/scripts/vdgg-state.sh"
}

need_session() {
    if [ -z "$ID" ] || [ ! -f "$STATE" ]; then
        echo "vdgg-loop: no active session (run vdgg_state_init first)" >&2
        exit 1
    fi
}

vdgg_lm_mtime() { # file
    local m
    m=$(stat -f %m "$1" 2>/dev/null || true)
    case "$m" in ''|*[!0-9]*) m=$(stat -c %Y "$1" 2>/dev/null || true) ;; esac
    case "$m" in ''|*[!0-9]*) m=0 ;; esac
    printf '%s\n' "$m"
}

vdgg_lm_fingerprint() {
    git -C "$ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1 || return 0
    { git -C "$ROOT" diff HEAD -- . ':(exclude)tasks/vdgg' ':(exclude).claude' ':(exclude).codex' 2>/dev/null
      git -C "$ROOT" status --porcelain -- . ':(exclude)tasks/vdgg' ':(exclude).claude' ':(exclude).codex' 2>/dev/null
    } | shasum -a 256 | cut -d' ' -f1
}

vdgg_lm_cfg() { # key default
    local v="" cfg_dir="${VDGG_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/vdgg}" f
    for f in "$ROOT/vdgg.conf" "$cfg_dir/default.conf"; do
        [ -z "$v" ] && [ -f "$f" ] || continue
        v=$(grep -m1 "^$1=" "$f" 2>/dev/null | sed -E 's/^[^=]*=//; s/^"(.*)"$/\1/; s/^'\''(.*)'\''$/\1/' | head -1)
    done
    case "$v" in ''|*[!0-9]*|0) v="$2" ;; esac
    printf '%s\n' "$v"
}

# --- requirements freeze ------------------------------------------------------

vdgg_lm_freeze_first() {
    local req="$TASKS/requirements.md" sha cur
    [ -f "$req" ] || return 0
    cur="$(cat "$SIDE/.vdgg-requirements-$ID.sha256" 2>/dev/null || true)"
    [ -z "$cur" ] || return 0
    sha=$(shasum -a 256 "$req" 2>/dev/null | cut -d' ' -f1)
    [ -n "$sha" ] || return 0
    printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "none" "$sha" >> "$SIDE/.vdgg-requirements-history-$ID"
    cp "$req" "$SIDE/.vdgg-requirements-$ID" || return 1
    printf '%s\n' "$sha" > "$SIDE/.vdgg-requirements-$ID.sha256"
    echo "vdgg-loop: requirements frozen (${sha}…)" >&2
}

vdgg_lm_freeze_gate() {
    local want have
    [ -f "$SIDE/.vdgg-requirements-$ID.sha256" ] || return 0
    want="$(cat "$SIDE/.vdgg-requirements-$ID.sha256")"
    have=$(shasum -a 256 "$TASKS/requirements.md" 2>/dev/null | cut -d' ' -f1)
    if [ "$have" != "$want" ]; then
        cat >&2 <<MSG
vdgg-loop: tasks/vdgg/$ID/requirements.md changed after the Step-2 freeze — the agreed bar is fixed mid-run.
  restore it:  bash vdgg-loop.sh freeze-restore
  or, only after the user explicitly re-agreed a change ([Intentional Stop] first, consent recorded in progress.md):
               bash vdgg-loop.sh freeze-refreeze
MSG
        return 1
    fi
}

vdgg_lm_cmd_freeze_check()   { need_session; vdgg_lm_freeze_gate && echo "vdgg-loop: freeze ok"; }
vdgg_lm_cmd_freeze_restore() {
    need_session
    [ -f "$SIDE/.vdgg-requirements-$ID" ] || { echo "vdgg-loop: nothing frozen" >&2; return 1; }
    cp "$SIDE/.vdgg-requirements-$ID" "$TASKS/requirements.md"
    echo "vdgg-loop: restored the frozen requirements"
}
vdgg_lm_cmd_freeze_refreeze() {
    need_session
    local req="$TASKS/requirements.md" sha cur
    [ -f "$req" ] || { echo "vdgg-loop: no requirements.md to freeze" >&2; return 1; }
    sha=$(shasum -a 256 "$req" | cut -d' ' -f1)
    cur="$(cat "$SIDE/.vdgg-requirements-$ID.sha256" 2>/dev/null || true)"
    if [ "$cur" = "$sha" ]; then echo "vdgg-loop: already frozen"; return 0; fi
    printf '%s\t%s\t%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${cur:-none}" "$sha" >> "$SIDE/.vdgg-requirements-history-$ID"
    cp "$req" "$SIDE/.vdgg-requirements-$ID" || return 1
    printf '%s\n' "$sha" > "$SIDE/.vdgg-requirements-$ID.sha256"
    echo "vdgg-loop: re-frozen — record the user consent line in progress.md."
}

# --- interventions ------------------------------------------------------------

vdgg_lm_interventions_gate() {
    local interv prog missing id
    interv="$TASKS/interventions.md"
    [ -f "$interv" ] || return 0
    prog="$TASKS/progress.md"
    missing=""
    while IFS= read -r id; do
        [ -n "$id" ] || continue
        if [ ! -f "$prog" ] || ! VDGG_I_ID="$id" awk '
            $0 == "### Intervention: " ENVIRON["VDGG_I_ID"] { insec = 1; next }
            insec && /^#/ { insec = 0 }
            insec && /[^[:space:]]/ { found = 1 }
            END { exit found ? 0 : 1 }
        ' "$prog"; then
            missing="$missing $id"
        fi
    done <<EOF
$(sed -n 's/^## \(I-[A-Za-z0-9_.-]*\).*/\1/p' "$interv")
EOF
    if [ -n "$missing" ]; then
        printf 'vdgg-loop: undigested interventions:%s -- answer each in progress.md under a "### Intervention: <id>" heading (what you will do or did) before any state transition\n' "$missing" >&2
        return 1
    fi
}

vdgg_lm_cmd_interventions() {
    need_session
    local interv="$TASKS/interventions.md" prog="$TASKS/progress.md" pending="" id
    [ -f "$interv" ] || { echo "pending:"; return 0; }
    while IFS= read -r id; do
        [ -n "$id" ] || continue
        if [ ! -f "$prog" ] || ! VDGG_I_ID="$id" awk '
            $0 == "### Intervention: " ENVIRON["VDGG_I_ID"] { insec = 1; next }
            insec && /^#/ { insec = 0 }
            insec && /[^[:space:]]/ { found = 1 }
            END { exit found ? 0 : 1 }
        ' "$prog"; then
            pending="$pending $id"
        fi
    done <<EOF
$(sed -n 's/^## \(I-[A-Za-z0-9_.-]*\).*/\1/p' "$interv")
EOF
    echo "pending:$pending"
}

# --- stuck detection -----------------------------------------------------------

vdgg_lm_stuck_gate() {
    local fp prev consec baseline dead lines sidecar after
    fp=$(vdgg_lm_fingerprint)
    [ -n "$fp" ] || return 0
    sidecar="$SIDE/.vdgg-stuck-$ID"
    prev=$(sed -n 's/^fingerprint=//p' "$sidecar" 2>/dev/null | head -1)
    consec=$(sed -n 's/^consecutive_stuck=//p' "$sidecar" 2>/dev/null | head -1)
    baseline=$(sed -n 's/^deadend_baseline=//p' "$sidecar" 2>/dev/null | head -1)
    case "$consec" in ''|*[!0-9]*) consec=0 ;; esac
    case "$baseline" in ''|*[!0-9]*) baseline=0 ;; esac
    dead="$TASKS/dead-ends.md"
    lines=0
    if [ -f "$dead" ]; then
        lines=$(wc -l < "$dead" | tr -d ' ')
    fi
    if [ "$prev" = "$fp" ]; then
        consec=$((consec + 1))
    else
        consec=0
    fi
    after=$(vdgg_lm_cfg STUCK_AFTER 2)
    if [ "$consec" -ge "$after" ]; then
        if [ "$lines" -gt "$baseline" ]; then
            consec=0
            baseline=$lines
        else
            printf 'fingerprint=%s\nconsecutive_stuck=%s\ndeadend_baseline=%s\n' "$fp" "$consec" "$baseline" > "$sidecar"
            printf 'vdgg-loop: stuck -- %s consecutive retry loops changed no files. Record the dead end in tasks/vdgg/%s/dead-ends.md (symptom -> wrong assumption -> the approach you will try instead) before retrying.\n' "$consec" "$ID" >&2
            return 1
        fi
    fi
    printf 'fingerprint=%s\nconsecutive_stuck=%s\ndeadend_baseline=%s\n' "$fp" "$consec" "$baseline" > "$sidecar"
}

# --- plan size gate (TASK_SIZE) ---------------------------------------------
#
# The cap lives in vdgg.conf so it follows the workforce, not the code:
# TASK_SIZE_<formation> wins over TASK_SIZE, so a formation that seats a
# small local model on the executor can carry a tighter cap while a strong
# executor gets a looser one — no model registry in the core, and a new
# model needs only a number edited here. The gate is arithmetic: it counts
# `### Location` blocks per `## T<n>` task in todo.md. Excerpt fidelity and
# plan quality stay procedural in this edition (reviewer / 4R seat).

vdgg_lm_formation() {
    sed -n 's/^formation=//p' "$STATE" 2>/dev/null | head -1
}

vdgg_lm_task_size() {
    local f v
    f=$(vdgg_lm_formation)
    v=""
    if [ -n "$f" ]; then
        v=$(vdgg_lm_cfg "TASK_SIZE_$(printf '%s' "$f" | tr -c 'A-Za-z0-9_' '_')" "")
    fi
    [ -n "$v" ] || v=$(vdgg_lm_cfg TASK_SIZE "")
    case "$v" in ''|*[!0-9]*) v=0 ;; esac
    printf '%s\n' "$v"
}

vdgg_lm_plan_gate() {
    local limit todo bad
    limit=$(vdgg_lm_task_size)
    [ "$limit" -ge 1 ] || return 0
    todo="$TASKS/todo.md"
    if [ ! -f "$todo" ]; then
        printf 'vdgg-loop: TASK_SIZE=%s is set but tasks/vdgg/%s/todo.md does not exist — split the plan into tasks (## T<n>) each with at most %s ### Location blocks before advancing\n' "$limit" "$ID" "$limit" >&2
        return 1
    fi
    bad=$(awk -v lim="$limit" '
        /^## T[0-9]/ {
            if (task != "" && cnt > lim) printf "%s (%d)\n", task, cnt
            task = $2; sub(/:$/, "", task); cnt = 0; next
        }
        /^## / { if (task != "" && cnt > lim) printf "%s (%d)\n", task, cnt; task = ""; cnt = 0; next }
        /^### Location/ { cnt++ }
        END { if (task != "" && cnt > lim) printf "%s (%d)\n", task, cnt }
    ' "$todo")
    [ -n "$bad" ] || return 0
    printf 'vdgg-loop: plan too coarse for the executor seat (TASK_SIZE=%s):%s — split each listed task so it carries at most %s ### Location blocks (one task = one proof), then advance again\n' "$limit" "$(printf '%s' "$bad" | tr '\n' ' ')" "$limit" >&2
    return 1
}

# --- acceptance evaluation (from infinitLooper) --------------------------------
#
# The run should be issued by a fresh evaluator context, not the implementer
# — independence is procedural here (no hooks to enforce it). The verdict
# records what ran and the requirements hash at run time, so a later edit of
# the bar is caught by `advance 7 verified`.

vdgg_lm_verdict_field() { # key file
    sed -n "s/^$1=//p" "$2" 2>/dev/null | head -1
}

vdgg_lm_loop_count() {
    local v
    v=$(grep '^loop_count=' "$STATE" 2>/dev/null | head -1 | cut -d= -f2-)
    case "$v" in ''|*[!0-9]*) v=0 ;; esac
    printf '%s\n' "$v"
}

# Extract criteria and their proving commands. $1 = requirements file,
# $VDGG_A_OUT (ENVIRON) = output dir. Writes txt.<i>, cmd.<i> and count.
# Supports both `### ` subheading criteria (e.g. `### AC-1: ...`) and bullet /
# numbered list criteria (`- `, `* `, `1. `, `1) `). When any `### ` heading
# appears under "## Acceptance criteria", headings define criteria so nested
# bullets under a heading stay part of its description rather than splitting
# into separate criteria.
vdgg_lm_acceptance_extract() { # req_file
    awk '
        BEGIN { outdir = ENVIRON["VDGG_A_OUT"]; insec = 0; n = 0; infence = 0; has_h3 = 0 }
        NR == FNR {
            if (/^## Acceptance criteria[ \t]*$/) { insec = 1; next }
            if (insec && /^## /) { insec = 0 }
            if (insec && /^###[ \t]+/) { has_h3 = 1 }
            next
        }
        FNR == 1 { insec = 0 }
        /^## Acceptance criteria[ \t]*$/ { insec = 1; next }
        insec && /^## / { insec = 0 }
        !insec { next }
        infence == 1 && /^[ \t]*```[ \t]*$/ { infence = 0; next }
        infence == 1 { print > (outdir "/cmd." n); fenced[n] = 1; next }
        /^[ \t]*```(bash|sh)[ \t]*$/ { if (n > 0 && !fenced[n]) infence = 1; next }
        has_h3 && /^###[ \t]+/ {
            n++
            t = $0
            sub(/^###[ \t]+/, "", t)
            gsub(/\t/, " ", t)
            print t > (outdir "/txt." n)
            next
        }
        !has_h3 && (/^[-*][ \t]+/ || /^[0-9]+[.)][ \t]+/) {
            n++
            t = $0
            sub(/^[-*][ \t]+/, "", t)
            sub(/^[0-9]+[.)][ \t]+/, "", t)
            gsub(/\t/, " ", t)
            print t > (outdir "/txt." n)
            next
        }
        END { print n > (outdir "/count") }
    ' "$1" "$1"
}

# Pre-freeze validation: ensure requirements.md has parseable acceptance
# criteria with proving bash/sh fences before freezing at Step 3.
vdgg_lm_acceptance_preflight() {
    local req="$TASKS/requirements.md" dir count i problems
    [ -f "$req" ] || return 0
    [ ! -f "$SIDE/.vdgg-requirements-$ID.sha256" ] || return 0
    dir=$(mktemp -d "${TMPDIR:-/tmp}/vdgg-acceptance-pre.XXXXXX") || return 1
    VDGG_A_OUT="$dir" vdgg_lm_acceptance_extract "$req"
    count=$(cat "$dir/count" 2>/dev/null)
    case "$count" in ''|*[!0-9]*) count=0 ;; esac
    if [ "$count" -lt 1 ]; then
        cat >&2 <<MSG
vdgg-loop: cannot freeze $req — 0 acceptance criteria extracted under "## Acceptance criteria".
  Use bullet items (\`- ...\`), numbered items (\`1. ...\`), or \`### \` subheadings (\`### AC-1: ...\`), each followed by a \`\`\`bash fence.
MSG
        rm -rf "$dir"
        return 1
    fi
    problems=""
    i=1
    while [ "$i" -le "$count" ]; do
        if [ ! -s "$dir/cmd.$i" ]; then
            problems="${problems}  criterion ${i}: $(cat "$dir/txt.$i" 2>/dev/null) -- no bash command fence\n"
        fi
        i=$((i + 1))
    done
    if [ -n "$problems" ]; then
        printf 'vdgg-loop: cannot freeze %s — every acceptance criterion must carry a ```bash fence:\n%b' "$req" "$problems" >&2
        rm -rf "$dir"
        return 1
    fi
    rm -rf "$dir"
    return 0
}

vdgg_lm_cmd_acceptance() {
    need_session
    local loop req sha dir count i rc passed problems res rep all
    loop=$(vdgg_lm_loop_count)
    req="$TASKS/requirements.md"
    [ -f "$req" ] || { echo "vdgg-loop: missing $req" >&2; return 1; }
    sha=$(shasum -a 256 "$req" 2>/dev/null | cut -d' ' -f1)
    [ -n "$sha" ] || { echo "vdgg-loop: cannot hash $req" >&2; return 1; }
    dir=$(mktemp -d "${TMPDIR:-/tmp}/vdgg-acceptance.XXXXXX") || {
        echo "vdgg-loop: mktemp failed" >&2; return 1
    }
    VDGG_A_OUT="$dir" vdgg_lm_acceptance_extract "$req"
    count=$(cat "$dir/count" 2>/dev/null)
    case "$count" in ''|*[!0-9]*) count=0 ;; esac
    if [ "$count" -lt 1 ]; then
        echo "vdgg-loop: no criteria under \"## Acceptance criteria\" in $req" >&2
        rm -rf "$dir"; return 1
    fi
    problems=""
    i=1
    while [ "$i" -le "$count" ]; do
        if [ ! -s "$dir/cmd.$i" ]; then
            problems="${problems}  criterion ${i}: $(cat "$dir/txt.$i" 2>/dev/null) -- no bash command fence\n"
        fi
        i=$((i + 1))
    done
    if [ -n "$problems" ]; then
        printf 'vdgg-loop: every acceptance criterion must carry the command that proves it (a ```bash fence):\n%b' "$problems" >&2
        rm -rf "$dir"; return 1
    fi
    mkdir -p "$TASKS/review"
    rep="$TASKS/review/acceptance-${loop}.md"
    passed=0
    printf '# Acceptance verdict\n\n- session: %s\n- loop: %s\n- requirements sha256: %s\n- date: %s\n\n' \
        "$ID" "$loop" "$sha" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$rep"
    i=1
    while [ "$i" -le "$count" ]; do
        if (cd "$ROOT" && bash -c "$(cat "$dir/cmd.$i")") >"$dir/out.$i" 2>&1; then
            rc=0
        else
            rc=$?
        fi
        if [ "$rc" -eq 0 ]; then
            passed=$((passed + 1))
            res=PASS
        else
            res=FAIL
        fi
        printf '## Criterion %s -- %s\n\nCommand:\n\n```bash\n%s\n```\n\nResult: %s (exit %s)\n\n```\n%s\n```\n\n' \
            "$i" "$(cat "$dir/txt.$i")" "$(cat "$dir/cmd.$i")" "$res" "$rc" "$(tail -20 "$dir/out.$i")" >> "$rep"
        i=$((i + 1))
    done
    if [ "$passed" -eq "$count" ]; then all=1; else all=0; fi
    printf 'id=%s\nloop=%s\nrequirements_sha256=%s\nitems=%s\npassed=%s\nall_passed=%s\nlast_updated=%s\n' \
        "$ID" "$loop" "$sha" "$count" "$passed" "$all" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
        > "$SIDE/.vdgg-acceptance-$ID-$loop"
    printf 'vdgg-loop: %s/%s criteria passed (all_passed=%s); report: tasks/vdgg/%s/review/acceptance-%s.md\n' \
        "$passed" "$count" "$all" "$ID" "$loop"
    rm -rf "$dir"
    [ "$all" -eq 1 ]
}

vdgg_lm_acceptance_gate() {
    local loop verdict want have items passed all
    loop=$(vdgg_lm_loop_count)
    verdict="$SIDE/.vdgg-acceptance-$ID-$loop"
    if [ ! -f "$verdict" ]; then
        printf 'vdgg-loop: no acceptance verdict for loop %s — an evaluator (ideally a fresh context, not the implementer) must run:\n  bash vdgg-loop.sh acceptance\nbefore advancing to verified\n' "$loop" >&2
        return 1
    fi
    want=$(vdgg_lm_verdict_field requirements_sha256 "$verdict")
    have=$(shasum -a 256 "$TASKS/requirements.md" 2>/dev/null | cut -d' ' -f1)
    if [ -z "$have" ]; then
        printf 'vdgg-loop: tasks/vdgg/%s/requirements.md is missing; the acceptance verdict cannot be re-verified\n' "$ID" >&2
        return 1
    fi
    if [ "$want" != "$have" ]; then
        printf 'vdgg-loop: requirements.md changed after the acceptance run — the bar was edited after it was proven; re-run acceptance (only after a user-agreed criteria change)\n' >&2
        return 1
    fi
    items=$(vdgg_lm_verdict_field items "$verdict")
    passed=$(vdgg_lm_verdict_field passed "$verdict")
    all=$(vdgg_lm_verdict_field all_passed "$verdict")
    case "$items" in ''|*[!0-9]*) items=0 ;; esac
    if [ "$items" -lt 1 ]; then
        printf 'vdgg-loop: the acceptance verdict records no criteria; re-run acceptance\n' >&2
        return 1
    fi
    if [ "$all" != "1" ]; then
        printf 'vdgg-loop: the acceptance verdict is not clean (%s of %s criteria passed); fix the work or loop — editing the criteria is not the way out\n' "$passed" "$items" >&2
        return 1
    fi
    return 0
}

# --- metronome: external watch -------------------------------------------------
#
# In this edition the beat is touched by the wrapper commands and `beat`
# (no hooks), so its age measures "the agent ran the wrapper this recently".
# The deterministic verdict below works with no AI installed at all; the
# watchdog AI (a small local model is fine — Gemma/Bonsai class) is only
# consulted for SUSPECT/DEAD and only appends to watchlog.md.
# Verdicts:
#   ALIVE   beat younger than WATCH_BEAT_LIVE (default 180s)
#   IDLE    beat stale and status.md leads with `stopped | ` — the agent
#           handed control back on purpose; an external watcher must not
#           disturb it
#   SUSPECT beat stale, no stop note -- parked mid-phase without saying so
#   DEAD    beat older than WATCH_STALL (default 3600s), no stop note

# Raw (possibly quoted) config value; empty when unset.
vdgg_lm_cfg_raw() { # key
    local v="" cfg_dir="${VDGG_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/vdgg}" f
    for f in "$ROOT/vdgg.conf" "$cfg_dir/default.conf"; do
        [ -z "$v" ] && [ -f "$f" ] || continue
        v=$(grep -m1 "^$1=" "$f" 2>/dev/null | sed -E 's/^[^=]*=//; s/^"(.*)"$/\1/; s/^'"'"'(.*)'"'"'$/\1/' | head -1)
    done
    printf '%s\n' "$v"
}

# Deterministic pulse card.
vdgg_lm_watch_verdict() { # live stall
    local live="$1" stall="$2"
    local now beat status_first step phase loop age verdict reason code
    now=$(date +%s)
    beat="$SIDE/.vdgg-beat-$ID"
    status_first=$(head -1 "$TASKS/status.md" 2>/dev/null)
    step=$(sed -n 's/^step=//p' "$STATE" 2>/dev/null | head -1)
    phase=$(sed -n 's/^phase=//p' "$STATE" 2>/dev/null | head -1)
    loop=$(sed -n 's/^loop_count=//p' "$STATE" 2>/dev/null | head -1)
    if [ -f "$beat" ]; then
        age=$((now - $(vdgg_lm_mtime "$beat")))
        if [ "$age" -lt 0 ]; then
            age=0
        fi
    else
        age=-1
    fi
    verdict=SUSPECT
    reason='no beat'
    if [ "$age" -ge 0 ] && [ "$age" -le "$live" ]; then
        verdict=ALIVE
        reason="beat ${age}s"
    elif printf '%s' "$status_first" | grep -q '^stopped | '; then
        verdict=IDLE
        code=$(printf '%s' "$status_first" | cut -d'|' -f2 | sed -E 's/^ +| +$//g')
        reason="stop note says stopped (${code:-unknown}); beat ${age}s"
    elif [ "$age" -lt 0 ] || [ "$age" -ge "$stall" ]; then
        verdict=DEAD
        reason="beat ${age}s older than ${stall}s and no stop note"
    else
        reason="beat ${age}s stale with no stop note"
    fi
    printf 'id=%s\nstep=%s\nphase=%s\nloop=%s\nbeat_age_s=%s\nstatus_line=%s\nwatch_verdict=%s\nverdict_reason=%s\n' \
        "$ID" "${step:-?}" "${phase:-?}" "${loop:-?}" "$age" "$status_first" "$verdict" "$reason"
}

vdgg_lm_cmd_watch_status() {
    need_session
    local live stall
    live=$(vdgg_lm_cfg WATCH_BEAT_LIVE 180)
    stall=$(vdgg_lm_cfg WATCH_STALL 3600)
    vdgg_lm_watch_verdict "$live" "$stall"
}

# One metronome tick: print the pulse card, append one watchlog line, and --
# only for SUSPECT/DEAD and only if a watchdog AI is configured -- consult it
# and log the advisory verdict. A tick always succeeds; the watchlog is the
# signal.
# Advisory AI consult shared by watch-tick and mine.
# Resolution order:
#   1. Active Formation seat `watch:` (WATCH_AI) via core vdgg_executor_run
#   2. vdgg.conf WATCH_LLM_CMD
#   3. vdgg.conf WATCH_API_BASE + WATCH_MODEL (OpenAI-compatible)
vdgg_lm_consult_ai() {
    local prompt="$1"
    local out="" formation="" spec="" tmp_in="" tmp_out="" cmd="" base="" model=""
    formation=$(sed -n 's/^formation=//p' "$STATE" 2>/dev/null | head -1)
    if [ -n "$formation" ]; then
        out=$(
            set +e
            core_state 2>/dev/null || exit 0
            set +e
            spec=$(vdgg_formation_resolve WATCH_AI "$formation" 2>/dev/null || true)
            if [ -n "$spec" ] && [ "$spec" != "inline" ]; then
                tmp_in=$(mktemp "${TMPDIR:-/tmp}/vdgg-watch-in.XXXXXX")
                tmp_out=$(mktemp "${TMPDIR:-/tmp}/vdgg-watch-out.XXXXXX")
                rm -f "$tmp_out"
                printf '%s\n' "$prompt" > "$tmp_in"
                if vdgg_executor_run WATCH_AI "$tmp_in" "$tmp_out" >/dev/null 2>&1 && [ -f "$tmp_out" ]; then
                    head -c 4000 "$tmp_out"
                fi
                rm -f "$tmp_in" "$tmp_out"
            fi
        )
        if [ -n "$out" ]; then
            printf '%s' "$out"
            return 0
        fi
    fi
    cmd=$(vdgg_lm_cfg_raw WATCH_LLM_CMD)
    base=$(vdgg_lm_cfg_raw WATCH_API_BASE)
    model=$(vdgg_lm_cfg_raw WATCH_MODEL)
    if [ -n "$cmd" ]; then
        out=$(printf '%s\n' "$prompt" | sh -c "$cmd" 2>/dev/null | head -c 4000)
    elif [ -n "$base" ] && [ -n "$model" ] && command -v curl >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; then
        out=$(jq -n --arg m "$model" --arg p "$prompt" '{model:$m,messages:[{role:"user",content:$p}]}' \
            | curl -s --max-time 120 -X POST "$base/chat/completions" -H 'Content-Type: application/json' -d @- 2>/dev/null \
            | jq -r '.choices[0].message.content // empty' 2>/dev/null | head -c 4000)
    fi
    [ -n "$out" ] && printf '%s' "$out"
    return 0
}

vdgg_lm_cmd_watch_tick() {
    need_session
    local live stall card verdict age fp prev moved cmd base model prompt out ts
    live=$(vdgg_lm_cfg WATCH_BEAT_LIVE 180)
    stall=$(vdgg_lm_cfg WATCH_STALL 3600)
    card=$(vdgg_lm_watch_verdict "$live" "$stall")
    printf '%s\n' "$card"
    verdict=$(printf '%s\n' "$card" | sed -n 's/^watch_verdict=//p' | head -1)
    age=$(printf '%s\n' "$card" | sed -n 's/^beat_age_s=//p' | head -1)
    fp=$(vdgg_lm_fingerprint)
    prev=$(sed -n 's/^fingerprint=//p' "$SIDE/.vdgg-watch-$ID" 2>/dev/null | head -1)
    if [ -z "$prev" ]; then
        moved=n/a
    elif [ "$prev" = "$fp" ]; then
        moved=no
    else
        moved=yes
    fi
    mkdir -p "$TASKS"
    ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    printf '%s id=%s verdict=%s beat_age_s=%s fp_moved=%s\n' \
        "$ts" "$ID" "$verdict" "$age" "$moved" >> "$TASKS/watchlog.md"
    printf 'fingerprint=%s\nlast_tick=%s\n' "$fp" "$ts" > "$SIDE/.vdgg-watch-$ID"
    if [ "$verdict" != SUSPECT ] && [ "$verdict" != DEAD ]; then
        if [ "$verdict" = ALIVE ]; then
            vdgg_lm_gate_ahead
        fi
        return 0
    fi
    prompt=$(printf 'You are the VDGG metronome (external watchdog). A coding agent session looks stuck. Pulse card:\n%s\n\nStop Note (tasks/vdgg/%s/status.md):\n%s\n\nRecent dead ends:\n%s\n\nStuck sidecar:\n%s\n\nDecide ONE of: LEAVE (benign), ESCALATE (wake the user: say why in one line), INTERVENE (write the exact short instruction the worker should get). Answer in at most 3 lines: VERDICT: <LEAVE|ESCALATE|INTERVENE>, then up to two lines of detail.\n' \
        "$card" "$ID" "$(tail -5 "$TASKS/status.md" 2>/dev/null)" \
        "$(tail -10 "$TASKS/dead-ends.md" 2>/dev/null)" \
        "$(tail -5 "$SIDE/.vdgg-stuck-$ID" 2>/dev/null)")
    out=$(vdgg_lm_consult_ai "$prompt")
    if [ -n "$out" ]; then
        {
            printf '%s consult id=%s\n' "$ts" "$ID"
            printf '%s\n' "$out"
            printf '---\n'
        } >> "$TASKS/watchlog.md"
    fi
    vdgg_lm_auto_resume "$out" "$ts"
    return 0
}

# Gate-ahead advice: while ALIVE, run the deterministic core pre-check for the
# gate the session is about to face and log problems to the watchlog. Advice
# only — it never blocks; the worker (or a human) reads the watchlog.
vdgg_lm_gate_ahead() {
    local step out ts
    step=$(sed -n 's/^step=//p' "$STATE" 2>/dev/null | head -1)
    case "$step" in 3|4) ;; *) return 0 ;; esac
    core_state || return 0
    out=""
    if [ "$step" = "3" ]; then
        out=$(vdgg_check_investigation 2>&1 || true)
    else
        out=$(vdgg_check_plan 2>&1 || true)
    fi
    [ -n "$out" ] || return 0
    ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    {
        printf '%s gate-ahead step=%s issues:\n' "$ts" "$step"
        printf '%s\n' "$out"
        printf -- '---\n'
    } >> "$TASKS/watchlog.md"
}

# Auto-resume: when the watchdog AI said INTERVENE and the human opted in
# (WATCH_RESUME=on), push the instruction through the interventions channel
# (the gate forces the worker to digest it) and run WATCH_RESUME_CMD once.
# Dedup: a nudge whose text matches the last one is skipped.
vdgg_lm_auto_resume() { # consult_output ts
    local out="$1" ts="$2" resume resume_cmd instruction prev
    printf '%s' "$out" | grep -q 'VERDICT: *INTERVENE' || return 0
    resume=$(vdgg_lm_cfg_raw WATCH_RESUME)
    [ "$resume" = "on" ] || {
        printf '%s resume=off (WATCH_RESUME=on enables auto-resume)\n' "$ts" >> "$TASKS/watchlog.md"
        return 0
    }
    instruction=$(printf '%s\n' "$out" | grep -v 'VERDICT:' | grep '[^[:space:]]' | head -2 | tr '\n' ' ' | sed -E 's/^ +| +$//g')
    [ -n "$instruction" ] || instruction="the watchdog flagged this session as stuck without detail -- review tasks/vdgg/$ID/watchlog.md and pick a different approach"
    prev=$(cat "$SIDE/.vdgg-nudge-$ID" 2>/dev/null || true)
    if [ "$prev" = "$instruction" ]; then
        printf '%s resume=skip-dup (same nudge as before)\n' "$ts" >> "$TASKS/watchlog.md"
        return 0
    fi
    printf '%s\n' "$instruction" > "$SIDE/.vdgg-nudge-$ID"
    mkdir -p "$TASKS"
    printf '\n## I-watch-%s: metronome nudge\n%s\n' "$ts" "$instruction" >> "$TASKS/interventions.md"
    printf '%s resume=intervened wrote I-watch-%s\n' "$ts" "$ts" >> "$TASKS/watchlog.md"
    resume_cmd=$(vdgg_lm_cfg_raw WATCH_RESUME_CMD)
    if [ -n "$resume_cmd" ]; then
        sh -c "$resume_cmd" >/dev/null 2>&1 || true
        printf '%s resume=cmd ran WATCH_RESUME_CMD\n' "$ts" >> "$TASKS/watchlog.md"
    fi
    return 0
}

# --- status / mine -------------------------------------------------------------

# One-screen overview: pulse card + every gate's state, all deterministic.
vdgg_lm_cmd_status() {
    need_session
    local live stall sidecar frozen pend adv
    live=$(vdgg_lm_cfg WATCH_BEAT_LIVE 180)
    stall=$(vdgg_lm_cfg WATCH_STALL 3600)
    vdgg_lm_watch_verdict "$live" "$stall"
    if [ -f "$SIDE/.vdgg-requirements-$ID.sha256" ]; then
        if vdgg_lm_freeze_gate 2>/dev/null; then frozen=ok; else frozen=DRIFT; fi
    else
        frozen=none
    fi
    printf 'freeze=%s\n' "$frozen"
    pend=$(vdgg_lm_cmd_interventions)
    printf '%s\n' "$pend"
    sidecar="$SIDE/.vdgg-stuck-$ID"
    adv=$(sed -n 's/^consecutive_stuck=//p' "$sidecar" 2>/dev/null | head -1)
    printf 'stuck_consecutive=%s\n' "${adv:-0}"
    local loop verdict
    loop=$(vdgg_lm_loop_count)
    verdict="$SIDE/.vdgg-acceptance-$ID-$loop"
    if [ -f "$verdict" ]; then
        printf 'acceptance_loop=%s passed=%s/%s all_passed=%s\n' "$loop" \
            "$(vdgg_lm_verdict_field passed "$verdict")" \
            "$(vdgg_lm_verdict_field items "$verdict")" \
            "$(vdgg_lm_verdict_field all_passed "$verdict")"
    else
        printf 'acceptance_loop=%s verdict=none\n' "$loop"
    fi
}

# Lesson mining (advisor work): digest friction from THIS session (dead ends,
# watch verdicts, failed acceptance) plus the last lines of other sessions'
# dead-ends, then ask the watchdog AI for <=3 reusable lesson candidates when
# one is configured; with no AI the digest alone is the prompt -- the worker
# agent derives the lessons itself. Candidates land in
# tasks/vdgg/improvements/lesson-candidates.md; promoting one into the skill
# body remains a human decision.
vdgg_lm_cmd_mine() {
    need_session
    local dir digest cand ts out
    dir="$ROOT/tasks/vdgg"
    cand="$dir/improvements/lesson-candidates.md"
    ts=$(date -u +%Y-%m-%dT%H:%M:%SZ)
    digest=$(printf -- '--- dead-ends (%s) ---\n%s\n--- watch verdicts (%s) ---\n%s\n--- acceptance verdicts (%s) ---\n%s\n--- other sessions dead-end tails ---\n%s\n' \
        "$ID" "$(tail -40 "$TASKS/dead-ends.md" 2>/dev/null)" \
        "$ID" "$(grep 'verdict=\|consult\|gate-ahead\|resume=' "$TASKS/watchlog.md" 2>/dev/null | tail -20)" \
        "$ID" "$(grep -h '^Result: FAIL\|all_passed=0' "$dir"/*/review/acceptance-*.md 2>/dev/null | tail -10)" \
        "$(find "$dir" -maxdepth 2 -name 'dead-ends.md' ! -path "*/$ID/*" -exec sh -c 'printf "[%s] " "$1"; tail -5 "$1"' _ {} \; 2>/dev/null | tail -10)")
    mkdir -p "$dir/improvements"
    prompt=$(printf 'You are the VDGG advisor. From this friction digest of coding-agent sessions, extract at most 3 reusable lesson candidates for the VDGG workflow itself (not project-specific notes). Each lesson: one imperative line, then one line of evidence. Format: LESSON: <line>\nEVIDENCE: <line>\n\nDigest:\n%s\n' "$digest")
    out=$(vdgg_lm_consult_ai "$prompt")
    {
        printf '\n## Mining %s (session %s)\n\n' "$ts" "$ID"
        if [ -n "$out" ]; then
            printf '%s\n\n_status: candidate (AI) -- human must promote or discard_\n' "$out"
        else
            printf 'No watchdog AI configured. The worker agent should read the digest in the watchlog and append lessons by hand.\n_digest follows_\n\n```\n%s\n```\n\n_status: candidate (manual) -- human must promote or discard_\n' "$digest"
        fi
    } >> "$cand"
    printf 'vdgg-loop: mined to tasks/vdgg/improvements/lesson-candidates.md\n'
    return 0
}

# --- followups (Step 9 sweep) --------------------------------------------------

# Collects bullet/numbered items from tasks/vdgg/*/followup*.md into
# tasks/vdgg/followups.md as deduplicated `- [ ] [<session>] <item>` entries,
# then prints the pending count and list. Works with or without an active session.
# `done <text>` closes the single pending entry containing <text> (fixed string);
# zero or several matches are refused so one call never closes the wrong item.
vdgg_lm_cmd_followups() {
    local mode="${1:-collect}" match="${2:-}"
    local dir="$ROOT/tasks/vdgg"
    local out="$dir/followups.md"
    local added=0 pending=0 f sid line item entry n

    if [ "$mode" = "done" ]; then
        if [ -z "$match" ]; then
            echo "vdgg-loop: followups done needs the text of one pending entry" >&2
            return 1
        fi
        n=$(grep '^- \[ \] ' "$out" 2>/dev/null | grep -cF -- "$match" || true)
        if [ "${n:-0}" -ne 1 ]; then
            printf 'vdgg-loop: followups done: %s pending entries contain "%s"; give text that matches exactly one\n' "${n:-0}" "$match" >&2
            grep '^- \[ \] ' "$out" 2>/dev/null >&2 || true
            return 1
        fi
        VDGG_LM_MATCH="$match" awk '
            !done && /^- \[ \] / && index($0, ENVIRON["VDGG_LM_MATCH"]) { sub(/^- \[ \] /, "- [x] "); done = 1 }
            { print }
        ' "$out" > "$out.tmp" && mv "$out.tmp" "$out"
    elif [ "$mode" != "list" ]; then
        mkdir -p "$dir"
        if [ ! -f "$out" ]; then
            printf '# VDGG Follow-ups\n\n' > "$out"
        fi
        while IFS= read -r f; do
            [ -n "$f" ] || continue
            [ "$f" = "$out" ] && continue
            sid=$(basename "$(dirname "$f")")
            while IFS= read -r line; do
                item=""
                if printf '%s\n' "$line" | grep -qE '^[[:space:]]*([0-9]+[.)]|[-*])[[:space:]]+'; then
                    item=$(printf '%s\n' "$line" | sed -E 's/^[[:space:]]*([0-9]+[.)]|[-*])[[:space:]]+//; s/[[:space:]]+$//')
                fi
                [ -n "$item" ] || continue
                entry="[${sid}] ${item}"
                if ! grep -qF -- "$entry" "$out" 2>/dev/null; then
                    printf -- '- [ ] %s\n' "$entry" >> "$out"
                    added=$((added + 1))
                fi
            done < "$f"
        done < <(find "$dir" -mindepth 2 -maxdepth 2 -type f -name 'followup*.md' 2>/dev/null | sort)
    fi

    if [ -f "$out" ]; then
        pending=$(grep -c '^- \[ \] ' "$out" 2>/dev/null || true)
    fi
    printf 'vdgg-loop: followups (added=%d, pending=%d, file=tasks/vdgg/followups.md)\n' "$added" "$pending"
    if [ "$pending" -gt 0 ] && [ -f "$out" ]; then
        grep '^- \[ \] ' "$out"
    fi
    return 0
}

vdgg_lm_cmd_compaction() {
    local sub="${1:-check}"
    local script_dir helper
    script_dir=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)
    helper="$script_dir/../../../../core/vdgg-compaction.sh"
    [ -f "$helper" ] || helper="$ROOT/core/vdgg-compaction.sh"
    if [ ! -f "$helper" ]; then
        echo "vdgg-loop: core/vdgg-compaction.sh not found" >&2
        return 1
    fi
    if [ "$sub" = "ack" ]; then
        bash "$helper" --ack "$ROOT"
    else
        bash "$helper" "$ROOT"
    fi
}

# --- commands ------------------------------------------------------------------

vdgg_lm_beat() {
    touch "$SIDE/.vdgg-beat-$ID" 2>/dev/null || true
}

# True (exit 0) when state has an active task `T<k>:` and todo.md declares a
# higher-numbered task `## T<n>:` (n > k), so intermediate tasks are not
# deadlocked by final acceptance criteria that depend on later tasks.
vdgg_lm_has_remaining_tasks() {
    local todo="$TASKS/todo.md" cur cur_num max_num=0 num line
    [ -f "$todo" ] || return 1
    cur=$(grep -m1 '^current_task=' "$STATE" 2>/dev/null | cut -d= -f2- || true)
    case "$cur" in
        T[0-9]*:*) cur_num=$(printf '%s' "$cur" | sed -E 's/^T([0-9]+):.*/\1/') ;;
        *) return 1 ;;
    esac
    while IFS= read -r line; do
        case "$line" in
            '## T'[0-9]*:*)
                num=$(printf '%s' "$line" | sed -E 's/^## T([0-9]+):.*/\1/')
                [ "$num" -gt "$max_num" ] && max_num="$num"
                ;;
        esac
    done < "$todo"
    [ "$max_num" -gt "$cur_num" ]
}

vdgg_lm_cmd_advance() {
    local step="$1" phase="$2"
    need_session
    vdgg_lm_freeze_gate || exit 1
    vdgg_lm_interventions_gate || exit 1
    if [ "$step" = "3" ] && [ "$phase" = "investigating" ]; then
        vdgg_lm_acceptance_preflight || exit 1
    fi
    if [ "$step" = "5" ] && [ "$phase" = "task-selected" ]; then
        vdgg_lm_plan_gate || exit 1
    fi
    if [ "$step" = "7" ] && [ "$phase" = "verified" ]; then
        if vdgg_lm_has_remaining_tasks; then
            echo "vdgg-loop: multi-task plan has remaining tasks; deferring full acceptance gate until final task / Step 9 followup" >&2
        else
            vdgg_lm_acceptance_gate || exit 1
        fi
    fi
    if [ "$step" = "9" ] && [ "$phase" = "followup" ]; then
        vdgg_lm_acceptance_gate || exit 1
    fi
    core_state || exit 1
    if [ "$step" = "10" ] && [ "$phase" = "commit" ] && _vdgg_ev_confession_enabled "$ROOT"; then
        local conf_err audit_err
        if ! conf_err=$(_vdgg_ev_check_confession "$TASKS" "$SIDE/.vdgg-friction-$ID"); then
            printf 'vdgg-loop: confession gate (VDGG_CONFESSION=on) blocked advance 10 commit:\n%s\n' "$conf_err" >&2
            exit 1
        fi
        if ! audit_err=$(_vdgg_ev_check_audit "$SIDE/.vdgg-audit-$ID" "$TASKS/confession.md"); then
            printf 'vdgg-loop: confession audit (VDGG_CONFESSION=on): %s\n' "$audit_err" >&2
            exit 1
        fi
    fi
    vdgg_state_advance "$step" "$phase" || exit 1
    if [ "$step" = "3" ] && [ "$phase" = "investigating" ]; then
        vdgg_lm_freeze_first
    fi
    vdgg_lm_beat
}

vdgg_lm_cmd_loop() {
    local step="$1" phase="$2"
    need_session
    vdgg_lm_freeze_gate || exit 1
    vdgg_lm_interventions_gate || exit 1
    if [ "$step" = "6" ]; then
        vdgg_lm_stuck_gate || exit 1
    fi
    core_state || exit 1
    vdgg_state_loop "$step" "$phase" || exit 1
    vdgg_lm_beat
}

vdgg_lm_cmd_init_config() {
    local mode="${1:-}" dest
    if [ "$mode" = "--global" ]; then
        local cfg_dir="${VDGG_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/vdgg}"
        mkdir -p "$cfg_dir"
        dest="$cfg_dir/default.conf"
    else
        dest="$ROOT/vdgg.conf"
    fi
    if [ -f "$dest" ]; then
        printf 'vdgg-loop: already exists: %s\n' "$dest" >&2
        return 0
    fi
    cat > "$dest" <<'EOF'
# VibesDeGoGo! configuration (human-edited; AI cannot modify this file)
# Project root `vdgg.conf` overrides `~/.config/vdgg/default.conf`.
# Uncomment or edit values to enable/disable features.

# --- Workflow ---
# branch-pr (default): work on a feature branch and open a PR (human approves merge)
# trunk: commit directly on the base branch
WORKFLOW=branch-pr
# BASE_BRANCH=main

# --- Step 0: Grill Me (requirements interrogator before planning) ---
# on (default) | auto (ambiguous/high-stakes tasks only) | off (disable)
GRILLME=on

# --- Safety & Quality Gates ---
# Pre-commit Confession & independent audit: on (default) | off
VDGG_CONFESSION=on
# Content Guard: warn (default) | block (blocks high/medium findings)
VDGG_GUARD=warn
# Step-specific best-practice guides on transition: on (default) | off
VDGG_GUIDES=on
# Context refresh compaction trigger loop threshold (default 3)
VDGG_COMPACTION_MIN_LOOP=3

# --- Entry Gate (project-local vdgg.conf only; ignored in default.conf) ---
# Set to `on` to block code edits until `vdgg_state_init` arms a session.
# VDGG_REQUIRED=on

# --- Review & Testing ---
# REVIEW_COMMAND=
# TEST_COMMAND_PATTERN=
# GUARD_ALLOW_HOSTS=

# --- Plan & Loop Limits ---
# TASK_SIZE=4
# STUCK_AFTER=2
EOF
    printf 'vdgg-loop: created %s\n' "$dest"
}

cmd="${1:-help}"
shift 2>/dev/null || true
case "$cmd" in
    init-config)     vdgg_lm_cmd_init_config "${1:-}" ;;
    advance)         vdgg_lm_cmd_advance "${1:-}" "${2:-}" ;;
    loop)            vdgg_lm_cmd_loop "${1:-}" "${2:-}" ;;
    beat)            need_session; vdgg_lm_beat ;;
    freeze-check)    vdgg_lm_cmd_freeze_check ;;
    freeze-restore)  vdgg_lm_cmd_freeze_restore ;;
    freeze-refreeze) vdgg_lm_cmd_freeze_refreeze ;;
    acceptance)      vdgg_lm_cmd_acceptance ;;
    interventions)   vdgg_lm_cmd_interventions ;;
    watch-status)    vdgg_lm_cmd_watch_status ;;
    watch-tick)      vdgg_lm_cmd_watch_tick ;;
    status)          vdgg_lm_cmd_status ;;
    followups)       vdgg_lm_cmd_followups "${1:-collect}" "${2:-}" ;;
    compaction)      vdgg_lm_cmd_compaction "${1:-check}" ;;
    mine)            vdgg_lm_cmd_mine ;;
    help|*)
        awk 'NR > 1 && /^#/ { print; next } NR > 1 { exit }' "$0"
        ;;
esac
