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
#   stuck detection — after STUCK_AFTER (default 2, .vdgg-target) consecutive
#     retry loops with an unchanged code fingerprint, `loop` is refused until
#     tasks/vdgg/{id}/dead-ends.md has grown.
#   acceptance (from infinitLooper) — every bullet under "## Acceptance
#     criteria" in requirements.md carries a ```bash fence proving it;
#     `acceptance` extracts and RUNS those commands, writing a verdict
#     sidecar per loop. `advance 7 verified` requires a clean verdict for
#     the current loop whose requirements sha256 still matches — the bar
#     cannot be lowered after it was proven.
#
# Honest limitation: with no hooks, a session that bypasses this wrapper and
# calls vdgg_state_* directly steps outside every gate here. The wrapper IS
# the contract of this edition; the metronome (watch-tick) is the backstop
# that notices when gates were skipped.
set -u

ROOT="${VDGG_LM_ROOT:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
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
    local v
    v=$(grep -m1 "^$1=" "$ROOT/.vdgg-target" 2>/dev/null | sed -E 's/^[^=]*=//; s/^"(.*)"$/\1/' | head -1)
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
vdgg_lm_acceptance_extract() { # req_file
    awk '
        BEGIN { outdir = ENVIRON["VDGG_A_OUT"]; insec = 0; n = 0; infence = 0 }
        /^## Acceptance criteria[ \t]*$/ { insec = 1; next }
        insec && /^## / { insec = 0 }
        !insec { next }
        infence == 1 && /^[ \t]*```[ \t]*$/ { infence = 0; next }
        infence == 1 { print > (outdir "/cmd." n); fenced[n] = 1; next }
        /^[ \t]*```(bash|sh)[ \t]*$/ { if (n > 0 && !fenced[n]) infence = 1; next }
        /^[-*][ \t]+/ || /^[0-9]+[.)][ \t]+/ {
            n++
            t = $0
            sub(/^[-*][ \t]+/, "", t)
            sub(/^[0-9]+[.)][ \t]+/, "", t)
            gsub(/\t/, " ", t)
            print t > (outdir "/txt." n)
            next
        }
        END { print n > (outdir "/count") }
    ' "$1"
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
        if bash -c "$(cat "$dir/cmd.$i")" >"$dir/out.$i" 2>&1; then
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

# --- commands ------------------------------------------------------------------

vdgg_lm_beat() {
    touch "$SIDE/.vdgg-beat-$ID" 2>/dev/null || true
}

vdgg_lm_cmd_advance() {
    local step="$1" phase="$2"
    need_session
    vdgg_lm_freeze_gate || exit 1
    vdgg_lm_interventions_gate || exit 1
    if [ "$step" = "7" ] && [ "$phase" = "verified" ]; then
        vdgg_lm_acceptance_gate || exit 1
    fi
    core_state || exit 1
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

cmd="${1:-help}"
shift 2>/dev/null || true
case "$cmd" in
    advance)         vdgg_lm_cmd_advance "${1:-}" "${2:-}" ;;
    loop)            vdgg_lm_cmd_loop "${1:-}" "${2:-}" ;;
    beat)            need_session; vdgg_lm_beat ;;
    freeze-check)    vdgg_lm_cmd_freeze_check ;;
    freeze-restore)  vdgg_lm_cmd_freeze_restore ;;
    freeze-refreeze) vdgg_lm_cmd_freeze_refreeze ;;
    acceptance)      vdgg_lm_cmd_acceptance ;;
    interventions)   vdgg_lm_cmd_interventions ;;
    help|*)
        awk 'NR > 1 && /^#/ { print; next } NR > 1 { exit }' "$0"
        ;;
esac
