#!/bin/bash
# VibesDeGoGo! — Context Refresh Compaction helper (EoCC + /compact handoff).
#
# Inspired by arXiv:2611.05306 ("You Don't Need Long Context"). Instead of
# re-injecting a 3KB recap on every turn while keeping dirty history, this
# helper triggers a clean context refresh once loop_count reaches the threshold
# (default 3, override via VDGG_COMPACTION_MIN_LOOP env, vdgg.conf, or default.conf):
#   1. Instructs the agent to write tasks/vdgg/{id}/compaction.md (5 headings)
#      from state files (requirements / investigation / progress / dead-ends).
#   2. Instructs the agent to pause with [Intentional Stop] and ask the user to
#      run /compact (or start a fresh session).
#   3. After refresh, `--ack` records the refreshed loop in .vdgg-compacted-{id}
#      and prints compaction.md once as the clean starting handoff.
#
# Usage:
#   bash core/vdgg-compaction.sh [repo-root]          # check status / directive
#   bash core/vdgg-compaction.sh --ack [repo-root]    # mark refreshed & print recap
#
# Exit codes:
#   0   no refresh needed (below threshold or already refreshed for this loop)
#   20  compaction.md missing or incomplete (write it first)
#   21  compaction.md ready -> pause with [Intentional Stop] for /compact / fresh session
set -u

MODE="check"
if [ "${1:-}" = "--ack" ]; then
    MODE="ack"
    shift
fi

ROOT="${1:-${VDGG_CWD:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}}"

# Locate active state sidecar (.codex preferred, fallback .claude)
SIDE=""
ID=""
for d in "$ROOT/.codex" "$ROOT/.claude"; do
    if [ -f "$d/.vdgg-active" ]; then
        SIDE="$d"
        ID=$(cat "$d/.vdgg-active" 2>/dev/null || true)
        [ -n "$ID" ] && break
    fi
done

[ -n "$ID" ] && [ -f "$SIDE/.vdgg-state-$ID" ] || exit 0

STATE="$SIDE/.vdgg-state-$ID"
LOOP=$(sed -n 's/^loop_count=//p' "$STATE" 2>/dev/null | head -n1)
MIN="${VDGG_COMPACTION_MIN_LOOP:-}"
_CFG_DIR="${VDGG_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/vdgg}"
for _cf in "$ROOT/vdgg.conf" "$_CFG_DIR/default.conf"; do
    [ -z "$MIN" ] && [ -f "$_cf" ] || continue
    MIN=$(grep -m1 '^VDGG_COMPACTION_MIN_LOOP=' "$_cf" 2>/dev/null | sed -E 's/^[^=]*=//; s/^"(.*)"$/\1/; s/^'\''(.*)'\''$/\1/' || true)
done
MIN="${MIN:-3}"

case "$LOOP" in ''|*[!0-9]*) exit 0 ;; esac
case "$MIN" in ''|*[!0-9]*) MIN=3 ;; esac
[ "$LOOP" -ge "$MIN" ] || exit 0

FILE="$ROOT/tasks/vdgg/$ID/compaction.md"
MARKER="$SIDE/.vdgg-compacted-$ID"

_check_compaction_headings() {
    local f="$1" sec line h on has_body missing=""
    for sec in "目的" "確定事実" "変更済み" "行き詰まり" "次の一手"; do
        on=0
        has_body=0
        while IFS= read -r line || [ -n "$line" ]; do
            case "$line" in
                "## "*)
                    h="${line#\#\# }"
                    while [ -n "$h" ]; do
                        case "$h" in
                            *" "|*"	") h="${h%?}" ;;
                            *) break ;;
                        esac
                    done
                    if [ "$h" = "$sec" ]; then
                        on=1
                    else
                        on=0
                    fi
                    ;;
                *)
                    if [ "$on" -eq 1 ]; then
                        case "$line" in
                            *[!$' \t\r']*) has_body=1; break ;;
                        esac
                    fi
                    ;;
            esac
        done < "$f"
        if [ "$has_body" -eq 0 ]; then
            missing="${missing} ## ${sec}"
        fi
    done
    [ -z "$missing" ] && return 0
    printf '%s\n' "${missing# }"
    return 1
}

if [ "$MODE" = "ack" ]; then
    if [ ! -s "$FILE" ]; then
        printf '[VibesDeGoGo! compaction] compaction.md not found: tasks/vdgg/%s/compaction.md\n' "$ID" >&2
        exit 20
    fi
    if MISSING=$(_check_compaction_headings "$FILE"); then
        :
    else
        printf '[VibesDeGoGo! compaction] compaction.md is missing non-empty sections: %s\n' "$MISSING" >&2
        exit 20
    fi
    printf 'loop=%s\nts=%s\n' "$LOOP" "$(date -u +%Y-%m-%dT%H:%M:%SZ)" > "$MARKER"
    printf '[VibesDeGoGo! refreshed] loop=%s — clean handoff from tasks/vdgg/%s/compaction.md:\n' "$LOOP" "$ID"
    head -c 4000 "$FILE"
    printf '\n'
    exit 0
fi

# Check if already refreshed for the current loop
if [ -f "$MARKER" ]; then
    ACK_LOOP=$(sed -n 's/^loop=//p' "$MARKER" 2>/dev/null | head -n1)
    case "$ACK_LOOP" in
        ''|*[!0-9]*) ;;
        *) [ "$ACK_LOOP" -ge "$LOOP" ] && exit 0 ;;
    esac
fi

if [ ! -s "$FILE" ]; then
    printf '[VibesDeGoGo! compaction] loop=%s (threshold=%s). Context refresh recommended.\n' "$LOOP" "$MIN"
    printf '1. Write tasks/vdgg/%s/compaction.md from state files (requirements.md / investigation*.md / progress.md / dead-ends.md) with 5 non-empty headings: ## 目的 / ## 確定事実 / ## 変更済み / ## 行き詰まり / ## 次の一手.\n' "$ID"
    printf '2. Write stop note to tasks/vdgg/%s/status.md, pause with [Intentional Stop], and ask the user to run /compact (or start a fresh session).\n' "$ID"
    exit 20
fi

if MISSING=$(_check_compaction_headings "$FILE"); then
    :
else
    printf '[VibesDeGoGo! compaction] loop=%s: tasks/vdgg/%s/compaction.md is missing non-empty sections: %s\n' "$LOOP" "$ID" "$MISSING"
    exit 20
fi

printf '[VibesDeGoGo! refresh-ready] loop=%s: tasks/vdgg/%s/compaction.md is ready.\n' "$LOOP" "$ID"
printf 'Pause with [Intentional Stop] and ask the user to run /compact (or start a fresh session). After refresh, run: bash vdgg-loop.sh compaction ack\n'
exit 21
