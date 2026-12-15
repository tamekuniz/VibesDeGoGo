#!/bin/bash
# vdgg-state-core.sh - Unified VibesDeGoGo! state machine and core helpers.
#
# Shared by all editions (Claude Code, Codex, Antigravity, Pi, LM Studio / Qwen).
# Thin edition shims set VDGG_EDITION (claude|codex), VDGG_CWD, and VDGG_STATE_DIR
# before sourcing this file.

: "${VDGG_EDITION:=claude}"
: "${VDGG_CWD:=$(pwd)}"

if [ "$VDGG_EDITION" = "codex" ]; then
    VDGG_STATE_DIR="${VDGG_STATE_DIR:-${VDGG_CWD}/.codex}"
else
    VDGG_STATE_DIR="${VDGG_STATE_DIR:-${VDGG_CWD}/.claude}"
fi
VDGG_TASKS_DIR="${VDGG_TASKS_DIR:-${VDGG_CWD}/tasks/vdgg}"

# Formation and executor definitions are trusted user configuration and live
# outside the repository, so an untrusted clone can never supply them.
VDGG_CONFIG_DIR="${VDGG_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/vdgg}"

# Directory of this core script; the bundled executor wrappers and vdgg-evidence.sh sit beside it.
_VDGG_SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)

# Read a key from project-root `vdgg.conf`, falling back to global
# `${VDGG_CONFIG_DIR}/default.conf`. Strips matching single or double quotes.
_vdgg_conf_get() {
    local key="$1"
    local root="${2:-${VDGG_CWD:-$PWD}}"
    local cfg_dir="${VDGG_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/vdgg}"
    local f v=""
    for f in "${root}/vdgg.conf" "${cfg_dir}/default.conf"; do
        [ -f "$f" ] || continue
        v=$(grep -m1 "^${key}=" "$f" 2>/dev/null | sed -E "s/^[^=]*=//; s/^\"(.*)\"\$/\\1/; s/^'(.*)'\$/\\1/" || true)
        if [ -n "$v" ]; then
            printf '%s\n' "$v"
            return 0
        fi
    done
    return 0
}

# --- Internal helpers ---

_vdgg_generate_id() {
    local timestamp
    timestamp=$(date +%Y%m%d-%H%M)
    local random
    # Avoid SIGPIPE from `tr | head` under caller shells using `set -o pipefail`.
    random=$(LC_ALL=C od -An -N8 -tx1 /dev/urandom | tr -d ' \n' | cut -c1-4)
    echo "${timestamp}-${random}"
}

_vdgg_active_file() {
    echo "${VDGG_STATE_DIR}/.vdgg-active"
}

_vdgg_state_file_for_id() {
    local id="$1"
    echo "${VDGG_STATE_DIR}/.vdgg-state-${id}"
}

_vdgg_review_file_for_id() {
    local id="$1"
    local loop="$2"
    echo "${VDGG_STATE_DIR}/.vdgg-review-sentinel-${id}-${loop}"
}

# Append-only friction log: one line per gate that fired, written by the hooks.
_vdgg_friction_file_for_id() {
    local id="$1"
    echo "${VDGG_STATE_DIR}/.vdgg-friction-${id}"
}

# Print the friction lines written since the current task began (after the
# last `task` line), at most 20, to stderr. Called on entering reflection so
# the agent sees where gates fired without having to go read the sidecar.
# Prints nothing when there is nothing to show, and never fails.
_vdgg_friction_show_current_task() {
    local friction_file lines
    friction_file=$(_vdgg_friction_file_for_id "$(_vdgg_get_active_id)")
    [ -s "$friction_file" ] || return 0
    lines=$(awk '/^task /{buf = ""; next} {buf = buf $0 "\n"} END{printf "%s", buf}' "$friction_file" 2>/dev/null | tail -n 20)
    [ -n "$lines" ] || return 0
    echo "vdgg-state: friction since this task began (most recent last):" >&2
    printf '%s\n' "$lines" >&2
}

# Lazy-loaded Step 7 review validation & sentinel helpers (core/vdgg-review-core.sh).
_VDGG_REVIEW_CORE_LOADED=0
_vdgg_load_review_core() {
    [ "${_VDGG_REVIEW_CORE_LOADED:-0}" = "1" ] && return 0
    _VDGG_REVIEW_CORE_LOADED=1
    # shellcheck source=vdgg-review-core.sh
    . "${_VDGG_SCRIPT_DIR}/vdgg-review-core.sh"
}
_vdgg_diff_hunks() { _vdgg_load_review_core && _vdgg_diff_hunks "$@"; }
_vdgg_validate_review_output() { _vdgg_load_review_core && _vdgg_validate_review_output "$@"; }
_vdgg_extract_lens_count() { _vdgg_load_review_core && _vdgg_extract_lens_count "$@"; }
_vdgg_validate_review_lens_count() { _vdgg_load_review_core && _vdgg_validate_review_lens_count "$@"; }
_vdgg_render_sentinel_body() { _vdgg_load_review_core && _vdgg_render_sentinel_body "$@"; }
_vdgg_highest_severity() { _vdgg_load_review_core && _vdgg_highest_severity "$@"; }
_vdgg_validate_sentinel_fields() { _vdgg_load_review_core && _vdgg_validate_sentinel_fields "$@"; }
_vdgg_review_gate_ready() { _vdgg_load_review_core && _vdgg_review_gate_ready "$@"; }
_vdgg_write_review_sentinel() { _vdgg_load_review_core && _vdgg_write_review_sentinel "$@"; }
vdgg_review_run() { _vdgg_load_review_core && vdgg_review_run "$@"; }
vdgg_review_countersign() { _vdgg_load_review_core && vdgg_review_countersign "$@"; }
vdgg_review_merge() { _vdgg_load_review_core && vdgg_review_merge "$@"; }

_vdgg_task_allowlist_file_for_id() {
    local id="$1"
    local loop="$2"
    echo "${VDGG_STATE_DIR}/.vdgg-task-allowlist-${id}-${loop}"
}

_vdgg_task_baseline_dir_for_id() {
    local id="$1"
    local loop="$2"
    echo "${VDGG_STATE_DIR}/.vdgg-task-baseline-${id}-${loop}"
}

_vdgg_task_baseline_status_for_id() {
    local id="$1"
    local loop="$2"
    echo "${VDGG_STATE_DIR}/.vdgg-task-baseline-status-${id}-${loop}"
}

_vdgg_task_gate_file_for_id() {
    local id="$1"
    local loop="$2"
    echo "${VDGG_STATE_DIR}/.vdgg-task-gate-${id}-${loop}"
}

# NOTE: never declare `local path` in these helpers — when the script is
# sourced into zsh, `path` is tied to $PATH and localizing it empties PATH.
# Strip the project prefix (or ./) so allowlist entries are repo-relative.
_vdgg_normalize_path() {
    local entry="$1"
    case "$entry" in
        "$VDGG_CWD"/*) entry="${entry#"$VDGG_CWD"/}" ;;
        ./*) entry="${entry#./}" ;;
    esac
    printf '%s\n' "$entry"
}

_vdgg_path_is_safe_relative() {
    local entry
    entry=$(_vdgg_normalize_path "$1")
    [ -n "$entry" ] || return 1
    case "$entry" in
        # A leading - would reach find/cp/git as an option; the workflow's
        # own sidecars, the trusted vdgg.conf and git internals are never
        # task files (the hooks refuse to edit them anyway).
        /*|../*|*/../*|*/..|..|.|-*) return 1 ;;
        # Only canonical spellings, so the protected-path match below sees
        # the path as the filesystem does (.claude/, .claude//x, a/./b).
        */|*//*|*/./*) return 1 ;;
    esac
    # Case-folded: on a case-insensitive filesystem .CLAUDE/ is .claude/.
    case "$(printf '%s' "$entry" | tr '[:upper:]' '[:lower:]')" in
        .claude|.codex|.claude/.vdgg-*|.codex/.vdgg-*|vdgg.conf|*/vdgg.conf|.git|.git/*|*/.git|*/.git/*) return 1 ;;
    esac
    return 0
}

_vdgg_task_loop() {
    local state_file loop
    state_file=$(_vdgg_get_state_file)
    loop=$(_vdgg_state_field loop_count "$state_file")
    printf '%s\n' "${loop:-0}"
}

# Remove matched state sidecar files without requiring a shell glob to expand.
# This keeps cleanup quiet when no matching files exist.
_vdgg_rm_glob() {
    [ -d "$1" ] || return 0
    find "$1" -maxdepth 1 -name "$2" -type f -exec rm -f {} + 2>/dev/null || true
}

_vdgg_rm_dir_glob() {
    [ -d "$1" ] || return 0
    find "$1" -maxdepth 1 -name "$2" -type d -exec rm -rf {} + 2>/dev/null || true
}

# Remove every sidecar that must not survive from one session into the next.
# Both vdgg_state_init (clearing a previous session's leftovers) and
# vdgg_state_clear (tearing down this one) need the identical list, and a type
# added to only one of them fails silently: a stale friction log would be
# counted as this session's, or would outlive a clear.
_vdgg_rm_session_sidecars() {
    rm -f "${VDGG_STATE_DIR}/.vdgg-error-pending" 2>/dev/null || true
    _vdgg_rm_glob "${VDGG_STATE_DIR}" '.vdgg-simplify-sentinel-*'
    _vdgg_rm_glob "${VDGG_STATE_DIR}" '.vdgg-review-sentinel-*'
    _vdgg_rm_glob "${VDGG_STATE_DIR}" '.vdgg-audit-*'
    _vdgg_rm_glob "${VDGG_STATE_DIR}" '.vdgg-compacted-*'
    _vdgg_rm_glob "${VDGG_STATE_DIR}" '.vdgg-task-*'
    _vdgg_rm_glob "${VDGG_STATE_DIR}" '.vdgg-friction-*'
    _vdgg_rm_glob "${VDGG_STATE_DIR}" '.vdgg-read-*'
    _vdgg_rm_dir_glob "${VDGG_STATE_DIR}" '.vdgg-task-baseline-*'
}

# Append VibesDeGoGo!'s own sidecar patterns to the repository's local
# .git/info/exclude so the tracked .gitignore is never dirtied. Idempotent
# (uses a marker comment). Skips silently outside a git repository.
# This prevents Step 9 from being blocked by surprise untracked .claude/ files
# at commit time.
_vdgg_ensure_gitignore() {
    local exclude marker pattern
    exclude=$(git -C "${VDGG_CWD}" rev-parse --git-path info/exclude 2>/dev/null) || return 0
    case "$exclude" in
        /*) ;;
        *) exclude="${VDGG_CWD}/${exclude}" ;;
    esac
    if [ "${VDGG_EDITION:-claude}" = "codex" ]; then
        marker='# Codex / VibesDeGoGo!'
        pattern='.codex/.vdgg-*'
    else
        marker='# Claude Code / VibesDeGoGo!'
        pattern='.claude/.vdgg-*'
    fi
    if [ -f "$exclude" ] && grep -qF "$marker" "$exclude"; then
        return 0
    fi
    mkdir -p "$(dirname "$exclude")" || return 0
    # One glob covers every sidecar type (state, active, error, sentinels, and
    # any future .vdgg-* files) so new types never need a second update here.
    printf '\n%s\n%s\n' "$marker" "$pattern" >> "$exclude"
    echo "vdgg-state: appended VibesDeGoGo! patterns to ${exclude}" >&2
}

# Return 0 if $1 (repo-relative path) is one of VibesDeGoGo!'s own workflow
# sidecars (state files, sentinels, task notes) rather than user code. The
# canonical set of sidecar path prefixes lives here so future additions
# (new editions, new sidecar categories) update one place instead of every
# caller. Used by _vdgg_diff_hunks so a repo whose .gitignore has not yet
# been extended by _vdgg_ensure_gitignore is still not tripped by these
# workflow files.
_vdgg_is_sidecar_path() {
    case "$1" in
        .claude/.vdgg-*|.codex/.vdgg-*|tasks/vdgg/*) return 0 ;;
    esac
    return 1
}

_vdgg_get_active_id() {
    local active_file
    active_file=$(_vdgg_active_file)
    if [ -f "$active_file" ]; then
        cat "$active_file"
    else
        echo ""
    fi
}

_vdgg_get_state_file() {
    local id
    id=$(_vdgg_get_active_id)
    if [ -z "$id" ]; then
        echo ""
        return 1
    fi
    _vdgg_state_file_for_id "$id"
}

# 状態ファイルから 1 フィールドを読む。値に `=` を含みうるので f2- 固定。
_vdgg_state_field() {
    local key="$1" state_file="$2"
    grep "^${key}=" "$state_file" | head -1 | cut -d= -f2- || true
}

# 引数が `-` なら明示的にクリア、空なら現在値を維持、それ以外は採用。
_vdgg_preserve_field() {
    local value="$1" key="$2" state_file="$3"
    case "$value" in
        -)  printf '' ;;
        "") _vdgg_state_field "$key" "$state_file" ;;
        *)  printf '%s' "$value" ;;
    esac
}

# Step continuity check.
# Allowed: +0, +1, 8->5 / 9->5 for selecting the next/followup task,
# 7->6 for retry loops, and 10->6 for user-requested rework.
_vdgg_check_step_transition() {
    local current="$1"
    local next="$2"

    if ! [[ "$next" =~ ^[0-9]+$ ]] || ! [[ "$current" =~ ^[0-9]+$ ]]; then
        echo "vdgg-state: invalid or blocked state transition" >&2
        return 1
    fi

    if [ "$next" -eq "$current" ] || [ "$next" -eq $((current + 1)) ]; then
        return 0
    fi
    # progress(8) or followup(9) -> task-selected(5): continue with remaining or followup tasks.
    if { [ "$current" -eq 8 ] || [ "$current" -eq 9 ]; } && [ "$next" -eq 5 ]; then
        return 0
    fi
    # testing(7) -> implementing(6): retry through reflection.
    if [ "$current" -eq 7 ] && [ "$next" -eq 6 ]; then
        return 0
    fi
    # commit(10) -> implementing(6): user-requested rework loop.
    if [ "$current" -eq 10 ] && [ "$next" -eq 6 ]; then
        return 0
    fi

    # Name the refused jump and the legal targets so the caller need not guess
    # (e.g. 8 -> 10 must pass through 9 followup first).
    local allowed="${current}, $((current + 1))"
    case "$current" in
        8|9) allowed="${allowed}, 5" ;;
        7) allowed="${allowed}, 6" ;;
        10) allowed="10, 6" ;;
    esac
    echo "vdgg-state: invalid or blocked state transition (step ${current} -> ${next} is not allowed; allowed next steps: ${allowed})" >&2
    return 1
}

# --- Public functions ---

# --- Formation (Step-to-AI assignment) -------------------------------------
# Kept byte-identical to the Codex edition so the two stay diffable.
_vdgg_formation_keys() {
  printf '%s\n' \
    STEP_0_AI STEP_1_AI STEP_2_AI STEP_3_AI STEP_4_AI STEP_4R_AI STEP_5_AI \
    STEP_6_AI STEP_6R_AI STEP_7_AI STEP_8_AI STEP_9_AI STEP_10_AI STEP_0_GRILL_AI STEP_SUB_AI WATCH_AI STEP_AUDIT_AI \
    MAGI_MELCHIOR_AI MAGI_BALTHASAR_AI MAGI_CASPER_AI
}

_vdgg_name_is_safe() {
  [[ "$1" =~ ^[a-z0-9][a-z0-9._-]*$ ]]
}

_vdgg_step_key_is_valid() {
  case "$1" in
    STEP_0_AI|STEP_1_AI|STEP_2_AI|STEP_3_AI|STEP_4_AI|STEP_4R_AI|STEP_5_AI|STEP_6_AI|STEP_6R_AI|STEP_7_AI|STEP_8_AI|STEP_9_AI|STEP_10_AI|STEP_0_GRILL_AI|STEP_SUB_AI|WATCH_AI|STEP_AUDIT_AI) return 0 ;;
    MAGI_MELCHIOR_AI|MAGI_BALTHASAR_AI|MAGI_CASPER_AI) return 0 ;;
    *) return 1 ;;
  esac
}

_vdgg_formation_file() {
  printf '%s/formations/%s.conf\n' "$VDGG_CONFIG_DIR" "$1"
}

_vdgg_executor_file() {
  printf '%s/executors/%s.conf\n' "$VDGG_CONFIG_DIR" "$1"
}

# --- Friendly formation syntax ------------------------------------------------
# One line per delegated seat: "<seat>: <ai> [model] [effort]".
# Seats: 0, 3, 4, 6, 6R, 7, grill (case-insensitive), plus "*" which assigns
# the non-interactive seats 3, 4, 6, 6R, 7 at once; an explicit seat line wins
# over "*" regardless of order. Unlisted seats default to inline.
# Values: "inline", the builtins "claude"/"codex"/"agy" (optional model and effort
# tokens, effort recognized by a per-vendor closed vocabulary), or a bare
# executor name resolved through executors/<name>.conf as before.

_vdgg_seat_to_key() {
  case "$1" in
    0) echo STEP_0_AI ;;
    1) echo STEP_1_AI ;;
    2) echo STEP_2_AI ;;
    3) echo STEP_3_AI ;;
    4) echo STEP_4_AI ;;
    # 4R: optional plan review by another model. Outside the "*" wildcard,
    # so it runs only in Formations that name it.
    4R|4r) echo STEP_4R_AI ;;
    5) echo STEP_5_AI ;;
    6) echo STEP_6_AI ;;
    6R|6r) echo STEP_6R_AI ;;
    7) echo STEP_7_AI ;;
    8) echo STEP_8_AI ;;
    9) echo STEP_9_AI ;;
    10) echo STEP_10_AI ;;
    0G|0g|[Gg][Rr][Ii][Ll][Ll]) echo STEP_0_GRILL_AI ;;
    # SUB: the model for in-process subagents a step launches (the Step 6-R
    # researcher, simplify's angle finders). Outside the "*" wildcard.
    [Ss][Uu][Bb]) echo STEP_SUB_AI ;;
    [Ww][Aa][Tt][Cc][Hh]) echo WATCH_AI ;;
    [Aa][Uu][Dd][Ii][Tt]) echo STEP_AUDIT_AI ;;
    [Mm][Aa][Gg][Ii]-[Mm]) echo MAGI_MELCHIOR_AI ;;
    [Mm][Aa][Gg][Ii]-[Bb]) echo MAGI_BALTHASAR_AI ;;
    [Mm][Aa][Gg][Ii]-[Cc]) echo MAGI_CASPER_AI ;;
    *) return 1 ;;
  esac
}

# Model shorthands. Each expands to the bundled "claude" wrapper plus a
# full model id, so the rest of the pipeline needs no special case.
_vdgg_model_alias() {
  case "$1" in
    opus5) echo claude-opus-5 ;;
    opus55) echo claude-opus-5-5 ;;
    sonnet5) echo claude-sonnet-5 ;;
    fable5) echo claude-fable-5 ;;
    fable51) echo claude-fable-5-1 ;;
    haiku45) echo claude-haiku-4-5 ;;
    *) return 1 ;;
  esac
}

_vdgg_key_in_wildcard() {
  case "$1" in
    STEP_3_AI|STEP_4_AI|STEP_6_AI|STEP_6R_AI|STEP_7_AI) return 0 ;;
  esac
  return 1
}

# First char must be alphanumeric so a token can never be mistaken for a CLI
# flag when it reaches an executor's argv.
_vdgg_token_is_safe() {
  [[ "$1" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]
}

# Closed per-vendor effort vocabulary, matched with case patterns (portable
# across bash and zsh, which does not word-split unquoted expansions).
_vdgg_is_effort_token() {
  case "$1" in
    claude) case "$2" in low|medium|high|xhigh|max) return 0 ;; esac ;;
    codex) case "$2" in minimal|low|medium|high|xhigh) return 0 ;; esac ;;
    agy) case "$2" in low|medium|high|xhigh|max) return 0 ;; esac ;;
  esac
  return 1
}

_vdgg_trim() {
  local s="$1"
  s="${s#"${s%%[![:space:]]*}"}"
  s="${s%"${s##*[![:space:]]}"}"
  printf '%s\n' "$s"
}

# Parse a seat value "<name> [model] [effort]" into _VDGG_SEAT_NAME,
# _VDGG_SEAT_MODEL, _VDGG_SEAT_EFFORT, enforcing the grammar (token charset,
# token count, tokens only on the builtins). $2 labels error messages.
# Single source of truth for the split — validation, preflight, and run time
# all call this so the interpretation can never drift between them.
_vdgg_parse_seat_value() {
  local value="$1" label="$2" tok1 tok2 extra tok
  _VDGG_SEAT_NAME="" _VDGG_SEAT_MODEL="" _VDGG_SEAT_EFFORT=""
  IFS=' 	' read -r _VDGG_SEAT_NAME tok1 tok2 extra <<< "$value"
  [ -n "$_VDGG_SEAT_NAME" ] || {
    echo "vdgg-formation: empty value for $label" >&2
    return 1
  }
  case "$_VDGG_SEAT_NAME" in
    primary|inline)
      [ -z "$tok1" ] || {
        echo "vdgg-formation: $_VDGG_SEAT_NAME takes no extra tokens ($label): $value" >&2
        return 1
      }
      _VDGG_SEAT_NAME="inline"
      ;;
    opus5|opus55|sonnet5|fable5|fable51|haiku45)
      # A shorthand fixes the model; it takes at most one claude effort.
      if [ -n "$tok2" ] || { [ -n "$tok1" ] && ! _vdgg_is_effort_token claude "$tok1"; }; then
        echo "vdgg-formation: model shorthand '$_VDGG_SEAT_NAME' takes only an effort (low|medium|high|xhigh|max) ($label): $value" >&2
        return 1
      fi
      _VDGG_SEAT_EFFORT="$tok1"
      _VDGG_SEAT_MODEL=$(_vdgg_model_alias "$_VDGG_SEAT_NAME")
      _VDGG_SEAT_NAME="claude"
      ;;
    claude|codex|agy)
      [ -z "$extra" ] || {
        echo "vdgg-formation: too many tokens for $label: $value" >&2
        return 1
      }
      for tok in "$tok1" "$tok2"; do
        [ -n "$tok" ] || continue
        _vdgg_token_is_safe "$tok" || {
          echo "vdgg-formation: invalid token for $label: $tok" >&2
          return 1
        }
        if [ -z "$_VDGG_SEAT_EFFORT" ] && _vdgg_is_effort_token "$_VDGG_SEAT_NAME" "$tok"; then
          _VDGG_SEAT_EFFORT="$tok"
        elif [ -z "$_VDGG_SEAT_MODEL" ]; then
          _VDGG_SEAT_MODEL="$tok"
        else
          echo "vdgg-formation: too many tokens for $label: $value" >&2
          return 1
        fi
      done
      ;;
    *)
      [ -z "$tok1" ] || {
        echo "vdgg-formation: executor '$_VDGG_SEAT_NAME' takes no model/effort tokens ($label); bake settings into executors/${_VDGG_SEAT_NAME}.conf instead" >&2
        return 1
      }
      _vdgg_name_is_safe "$_VDGG_SEAT_NAME" || {
        echo "vdgg-formation: invalid AI name for $label: $_VDGG_SEAT_NAME" >&2
        return 1
      }
      ;;
  esac
}

# Split a raw seat value into one spec per line on the '|' fallback separator,
# trimming per-spec whitespace. Empty specs are emitted verbatim so the caller
# can surface them as an explicit misconfiguration rather than silently ignoring
# a stray '|| '.
_vdgg_split_specs() {
  awk -v s="$1" 'BEGIN {
    n = split(s, a, "|")
    for (i = 1; i <= n; i++) {
      spec = a[i]
      sub(/^[[:space:]]+/, "", spec)
      sub(/[[:space:]]+$/, "", spec)
      print spec
    }
  }'
}

# Every seat accepts every value: any step can name the model it should run on.
# Seat 0 and Grill Me are conversational, so a bundled one-shot wrapper there
# answers in a single pass instead of holding a dialogue — that is a runtime
# consequence of the choice, not a reason to reject the configuration.
#
# A value may be a single spec ("codex high") or a '|'-separated fallback list
# ("codex high | fable5 | sonnet5"). Each spec is validated independently; the
# list has a hard ceiling of 5 specs to keep a misconfigured file from cascading
# forever, and 'inline'/'primary' is only allowed as the sole spec, never in the
# tail — a fallback list must name external executors to be actionable.
_vdgg_check_seat_value() {
  local key="$1" value="$2" spec count=0
  # `while read` from a here-document preserves middle-empty lines that a
  # newline-IFS array split would collapse (bash treats a whitespace IFS as
  # a run separator), so an empty spec inside `okexec ||  okexec` still gets
  # surfaced as an explicit misconfiguration rather than being silently
  # dropped. The `|| [ -n "$spec" ]` guard catches an unterminated final line.
  while IFS= read -r spec || [ -n "$spec" ]; do
    count=$((count + 1))
    if [ -z "$spec" ]; then
      echo "vdgg-formation: empty spec in fallback list for $key" >&2
      return 1
    fi
    if [ "$count" -gt 5 ]; then
      echo "vdgg-formation: too many fallback specs for $key (max 5): $value" >&2
      return 1
    fi
    _vdgg_parse_seat_value "$spec" "$key" || return 1
    if [ "$count" -ge 2 ] && [ "$_VDGG_SEAT_NAME" = "inline" ]; then
      echo "vdgg-formation: 'inline'/'primary' can only appear as the sole spec, not in a fallback list ($key): $value" >&2
      return 1
    fi
  done <<EOF
$(_vdgg_split_specs "$value")
EOF
  [ "$count" -ge 1 ] || {
    echo "vdgg-formation: empty value for $key" >&2
    return 1
  }
}

_vdgg_validate_formation_file() {
  local formation="$1" file line seat value key seen=""
  _vdgg_name_is_safe "$formation" || {
    echo "vdgg-formation: invalid formation name: $formation" >&2
    return 1
  }
  file=$(_vdgg_formation_file "$formation")
  [ -f "$file" ] || {
    echo "vdgg-formation: formation not found: $file" >&2
    return 1
  }

  while IFS= read -r line || [ -n "$line" ]; do
    # Everything below a lone "--" is a free-form memo: stop reading.
    [ "$(_vdgg_trim "$line")" = "--" ] && break
    case "$line" in
      ''|'#'*) continue ;;
      STEP_*=*)
        echo "vdgg-formation: $file uses the old KEY=VALUE format. Rewrite each delegated seat as '<seat>: <ai>' (e.g. '3: codex' or '6: claude sonnet low'); unlisted seats default to inline." >&2
        return 1
        ;;
      *:*) ;;
      *)
        echo "vdgg-formation: invalid line in $file: $line (expected '<seat>: <ai> [model] [effort]')" >&2
        return 1
        ;;
    esac
    seat=$(_vdgg_trim "${line%%:*}")
    value=$(_vdgg_trim "${line#*:}")
    if [ "$seat" = "*" ]; then
      key="*"
    else
      key=$(_vdgg_seat_to_key "$seat") || {
        echo "vdgg-formation: unknown seat in $file: $seat (valid: 0, 0G, 1, 2, 3, 4, 4R, 5, 6, 6R, 7, 8, 9, 10, SUB, WATCH, AUDIT, MAGI-M, MAGI-B, MAGI-C, *)" >&2
        return 1
      }
    fi
    case "
$seen
" in
      *"
$key
"*) echo "vdgg-formation: duplicate seat in $file: $seat" >&2; return 1 ;;
    esac
    seen="${seen}${seen:+
}${key}"
    # For "*" lines the key is the literal "*": it never matches the
    # interactive seats, and error messages show what the user wrote.
    _vdgg_check_seat_value "$key" "$value" || return 1
  done < "$file"
}

# Seats taken back to `primary` at launch, whatever the Formation says. Pinned
# in the state file by vdgg_state_init; before that, read from VDGG_PRIMARY
# (seat names separated by commas or spaces).
_vdgg_primary_seats() {
  local state_file
  state_file=$(_vdgg_get_state_file 2>/dev/null || true)
  if [ -n "$state_file" ] && [ -f "$state_file" ]; then
    _vdgg_state_field primary_seats "$state_file"
    return 0
  fi
  printf '%s\n' "${VDGG_PRIMARY:-}" | tr ',\t\n' '   '
}

# Print the Step key of every seat in the list; fail on an unknown seat.
_vdgg_primary_keys() {
  local seat
  while IFS= read -r seat; do
    [ -n "$seat" ] || continue
    _vdgg_seat_to_key "$seat" || {
      echo "vdgg-formation: unknown seat in VDGG_PRIMARY: $seat (valid: 0, 0G, 1, 2, 3, 4, 4R, 5, 6, 6R, 7, 8, 9, 10, SUB, WATCH, AUDIT, MAGI-M, MAGI-B, MAGI-C)" >&2
      return 1
    }
  done <<EOF
$(_vdgg_primary_seats | tr ' ' '\n')
EOF
}

_vdgg_formation_value() {
  local formation="$1" step_key="$2" file line seat value key explicit="" wildcard=""
  case "
${_VDGG_PRIMARY_KEYS-$(_vdgg_primary_keys 2>/dev/null)}
" in
    *"
$step_key
"*) printf 'inline\n'; return 0 ;;
  esac
  file=$(_vdgg_formation_file "$formation")
  while IFS= read -r line || [ -n "$line" ]; do
    [ "$(_vdgg_trim "$line")" = "--" ] && break
    case "$line" in
      ''|'#'*) continue ;;
    esac
    seat=$(_vdgg_trim "${line%%:*}")
    value=$(_vdgg_trim "${line#*:}")
    if [ "$seat" = "*" ]; then
      wildcard="$value"
      continue
    fi
    key=$(_vdgg_seat_to_key "$seat" 2>/dev/null) || continue
    [ "$key" = "$step_key" ] && explicit="$value"
  done < "$file"
  local result="inline"
  if [ -n "$explicit" ]; then
    result="$explicit"
  elif [ -n "$wildcard" ] && _vdgg_key_in_wildcard "$step_key"; then
    result="$wildcard"
  fi
  # The raw value flows through unchanged so multi-spec fallback lists survive
  # the round-trip. The 'primary' → 'inline' normalization happens per-spec in
  # vdgg_formation_resolve_all, which is the single caller that reads specs.
  printf '%s\n' "$result"
}

# Resolve a validated seat value ("<name> [model] [effort]") to an executable.
# A user-defined executors/<name>.conf wins over the builtin claude/codex/agy/dots
# wrappers; model/effort tokens are only meaningful on claude/codex/agy.
_vdgg_seat_command() {
  local value="$1" label="${2:-seat value}" name bundled
  _vdgg_parse_seat_value "$value" "$label" || return 1
  name="$_VDGG_SEAT_NAME"
  if [ -f "$(_vdgg_executor_file "$name")" ]; then
    [ -z "${_VDGG_SEAT_MODEL}${_VDGG_SEAT_EFFORT}" ] || {
      echo "vdgg-formation: executors/${name}.conf overrides the builtin; model/effort tokens are not allowed: $value" >&2
      return 1
    }
    _vdgg_executor_command "$name"
    return
  fi
  case "$name" in
    claude|codex|agy|dots)
      bundled="${_VDGG_SCRIPT_DIR}/vdgg-exec-${name}.sh"
      [ -f "$bundled" ] && [ -x "$bundled" ] || {
        echo "vdgg-formation: bundled executor missing or not executable: $bundled" >&2
        return 1
      }
      printf '%s\n' "$bundled"
      ;;
    *)
      _vdgg_executor_command "$name"
      ;;
  esac
}

_vdgg_executor_command() {
  local ai="$1" file line key command="" seen=0
  _vdgg_name_is_safe "$ai" || {
    echo "vdgg-formation: invalid AI name: $ai" >&2
    return 1
  }
  file=$(_vdgg_executor_file "$ai")
  [ -f "$file" ] || {
    echo "vdgg-formation: executor not found for $ai: $file" >&2
    return 1
  }
  while IFS= read -r line || [ -n "$line" ]; do
    case "$line" in
      ''|'#'*) continue ;;
      *=*) ;;
      *) echo "vdgg-formation: invalid line in $file: $line" >&2; return 1 ;;
    esac
    key=${line%%=*}
    [ "$key" = "COMMAND" ] || {
      echo "vdgg-formation: unknown key in $file: $key" >&2
      return 1
    }
    [ "$seen" -eq 0 ] || {
      echo "vdgg-formation: duplicate COMMAND in $file" >&2
      return 1
    }
    command=${line#*=}
    seen=1
  done < "$file"
  [ -n "$command" ] || {
    echo "vdgg-formation: missing COMMAND in $file" >&2
    return 1
  }
  case "$command" in
    /*) ;;
    *) echo "vdgg-formation: COMMAND must be an absolute path: $command" >&2; return 1 ;;
  esac
  [ -f "$command" ] && [ -x "$command" ] || {
    echo "vdgg-formation: COMMAND is not executable: $command" >&2
    return 1
  }
  printf '%s\n' "$command"
}

vdgg_formation_current() {
  local state_file formation=""
  state_file=$(_vdgg_get_state_file 2>/dev/null || true)
  if [ -n "$state_file" ] && [ -f "$state_file" ]; then
    formation=$(_vdgg_state_field formation "$state_file")
    printf '%s\n' "$formation"
    return 0
  fi
  printf '%s\n' "${VDGG_FORMATION:-}"
}

vdgg_formation_preflight() {
  local formation="${1:-}" step_key raw spec
  [ -n "$formation" ] || formation=$(vdgg_formation_current)
  [ -n "$formation" ] || {
    echo "vdgg-formation: no formation selected" >&2
    return 1
  }
  _vdgg_validate_formation_file "$formation" || return 1
  # Read once here; _vdgg_formation_value runs for every seat below.
  local _VDGG_PRIMARY_KEYS
  _VDGG_PRIMARY_KEYS=$(_vdgg_primary_keys) || return 1
  # Every spec of every listed seat must resolve to a real command. Fallback
  # lists are exercised end-to-end here so a stale executor conf surfaces at
  # formation-selection time, not mid-run when we would silently cascade past
  # a spec that never had a chance.
  for step_key in $(_vdgg_formation_keys); do
    raw=$(_vdgg_formation_value "$formation" "$step_key")
    while IFS= read -r spec || [ -n "$spec" ]; do
      [ -n "$spec" ] || continue
      case "$spec" in
        primary|inline) continue ;;
      esac
      _vdgg_seat_command "$spec" "$step_key" >/dev/null || return 1
    done <<EOF
$(_vdgg_split_specs "$raw")
EOF
  done
  [ -n "${_VDGG_QUIET_PREFLIGHT:-}" ] || _vdgg_warn_unknown_models "$formation"
}

# Model names a codex executor accepts, from the local Codex catalog:
# `model_catalog_json = "<path>"` in ${CODEX_HOME:-~/.codex}/config.toml, else
# ${CODEX_HOME:-~/.codex}/models_cache.json. Prints nothing when there is no
# catalog (or no jq), so callers stay silent on machines without Codex.
_vdgg_codex_model_names() {
  local home="${CODEX_HOME:-$HOME/.codex}" catalog=""
  if [ -f "$home/config.toml" ]; then
    catalog=$(sed -n 's/^[[:space:]]*model_catalog_json[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$home/config.toml" 2>/dev/null | head -1)
    case "$catalog" in
      ''|/*) ;;
      *) catalog="$home/$catalog" ;;
    esac
  fi
  [ -n "$catalog" ] || catalog="$home/models_cache.json"
  [ -f "$catalog" ] && command -v jq >/dev/null 2>&1 || return 0
  jq -r '[.. | objects | (.slug?, .id?, .model?, .name?) | strings] | .[]' "$catalog" 2>/dev/null || true
}

# Warn (never fail) about model names that look mistyped: a claude model must
# be an alias (opus, sonnet, haiku, fable, ...) or claude-<family>-<digits>;
# a codex model must be in the local Codex catalog when one exists. The
# executors only fail at run time, so this surfaces a typo at selection time.
_vdgg_warn_unknown_models() {
  local formation="$1" step_key raw spec codex_names="" codex_loaded=0
  while IFS= read -r step_key; do
    [ -n "$step_key" ] || continue
    raw=$(_vdgg_formation_value "$formation" "$step_key")
    while IFS= read -r spec || [ -n "$spec" ]; do
      [ -n "$spec" ] || continue
      _vdgg_parse_seat_value "$spec" "$step_key" 2>/dev/null || continue
      [ -n "$_VDGG_SEAT_MODEL" ] || continue
      case "$_VDGG_SEAT_NAME" in
        claude)
          case "$_VDGG_SEAT_MODEL" in
            opus|sonnet|haiku|fable|opusplan|default) ;;
            claude-opus-[0-9]*|claude-sonnet-[0-9]*|claude-haiku-[0-9]*|claude-fable-[0-9]*) ;;
            *) echo "vdgg-formation: warning: $step_key names an unknown claude model '$_VDGG_SEAT_MODEL' (expected opus/sonnet/haiku/fable or claude-<family>-<version>)" >&2 ;;
          esac
          ;;
        codex)
          if [ "$codex_loaded" -eq 0 ]; then
            codex_names=$(_vdgg_codex_model_names)
            codex_loaded=1
          fi
          [ -n "$codex_names" ] || continue
          if ! printf '%s\n' "$codex_names" | grep -qxF -- "$_VDGG_SEAT_MODEL"; then
            echo "vdgg-formation: warning: $step_key names a codex model '$_VDGG_SEAT_MODEL' that is not in the local Codex model catalog" >&2
          fi
          ;;
      esac
    done <<EOF
$(_vdgg_split_specs "$raw")
EOF
  done <<EOF
$(_vdgg_formation_keys)
EOF
  return 0
}

# How to launch an in-process subagent under the SUB seat. Prints one line:
#   inline                   -> no SUB seat: the subagent inherits this session's model
#   agent <family> [effort]  -> pass <family> (opus|sonnet|haiku|fable) as the
#                               Agent tool's model; effort applies only where
#                               the launcher accepts one
#   executor                 -> SUB names an external AI: run the subagent's
#                               work with vdgg_executor_run STEP_SUB_AI instead
vdgg_subagent_model() {
  local spec family
  spec=$(vdgg_formation_resolve STEP_SUB_AI "${1:-}") || return 1
  if [ "$spec" = "inline" ]; then
    printf 'inline\n'
    return 0
  fi
  _vdgg_parse_seat_value "$spec" STEP_SUB_AI || return 1
  if [ "$_VDGG_SEAT_NAME" != "claude" ] || [ -f "$(_vdgg_executor_file claude)" ]; then
    printf 'executor\n'
    return 0
  fi
  case "$_VDGG_SEAT_MODEL" in
    ''|sonnet|claude-sonnet-*) family=sonnet ;;
    opus|opusplan|claude-opus-*) family=opus ;;
    haiku|claude-haiku-*) family=haiku ;;
    fable|claude-fable-*) family=fable ;;
    *) printf 'executor\n'; return 0 ;;
  esac
  printf 'agent %s%s\n' "$family" "${_VDGG_SEAT_EFFORT:+ $_VDGG_SEAT_EFFORT}"
}

vdgg_formation_resolve_all() {
  local step_key="${1:-}" formation="${2:-}" raw spec
  _vdgg_step_key_is_valid "$step_key" || {
    echo "vdgg-formation: invalid step key: $step_key" >&2
    return 1
  }
  [ -n "$formation" ] || formation=$(vdgg_formation_current)
  _VDGG_QUIET_PREFLIGHT=1 vdgg_formation_preflight "$formation" || return 1
  raw=$(_vdgg_formation_value "$formation" "$step_key")
  while IFS= read -r spec || [ -n "$spec" ]; do
    [ -n "$spec" ] || continue
    case "$spec" in
      primary) printf 'inline\n' ;;
      *) printf '%s\n' "$spec" ;;
    esac
  done <<EOF
$(_vdgg_split_specs "$raw")
EOF
}

# vdgg_formation_resolve keeps the single-spec contract: existing callers
# (documentation snippets, downstream tooling) receive the primary spec, and
# the fallback list is opaque to them.
vdgg_formation_resolve() {
  vdgg_formation_resolve_all "$@" | head -n 1
}

vdgg_grill_validate_output() {
  local output_file="${1:-}" headings expected
  [ -s "$output_file" ] || {
    echo "vdgg-formation: Grill Me output is missing or empty: $output_file" >&2
    return 1
  }
  headings=$(grep '^## ' "$output_file" || true)
  expected=$(printf '%s\n' \
    '## Goal' \
    '## Constraints' \
    '## Acceptance criteria' \
    '## Decisions' \
    '## Unresolved questions')
  [ "$headings" = "$expected" ] || {
    echo "vdgg-formation: Grill Me output must contain only the five required level-2 headings in order" >&2
    return 1
  }
}

vdgg_executor_run() {
  local step_key="${1:-}" input_file="${2:-}" output_file="${3:-}"
  # Sourced into bash or zsh. Array subscripts differ (zsh counts from 1), so
  # index only via "${specs[@]}" / "${specs[*]:0:1}", never a bare [0]. And
  # $status is a read-only alias of $? in zsh — `local status` is accepted and
  # only the assignment fails, so the exit code is held in `rc`.
  local formation spec command rc total idx=0 last_status=1
  local -a specs=()
  _vdgg_step_key_is_valid "$step_key" || {
    echo "vdgg-formation: invalid step key: $step_key" >&2
    return 1
  }
  [ -f "$input_file" ] || {
    echo "vdgg-formation: executor input not found: $input_file" >&2
    return 1
  }
  if [ "$step_key" = "STEP_0_GRILL_AI" ] && [ -z "$output_file" ]; then
    echo "vdgg-formation: Grill Me executor requires an output file" >&2
    return 1
  fi
  if [ -n "$output_file" ] && [ -e "$output_file" ]; then
    echo "vdgg-formation: executor output already exists: $output_file" >&2
    return 1
  fi
  formation=$(vdgg_formation_current)
  local specs_blob s
  specs_blob=$(vdgg_formation_resolve_all "$step_key" "$formation") || return 1
  while IFS= read -r s || [ -n "$s" ]; do
    [ -n "$s" ] && specs+=("$s")
  done <<EOF
$specs_blob
EOF
  total=${#specs[@]}
  [ "$total" -ge 1 ] || {
    echo "vdgg-formation: no specs resolved for $step_key" >&2
    return 1
  }
  # An inline sole-spec is rejected up front: the resolve chain guarantees that
  # 'inline' only appears as position 1 with total=1 (the preflight blocks it in
  # the tail), so this single check covers every configuration.
  if [ "${specs[*]:0:1}" = "inline" ]; then
    echo "vdgg-formation: $step_key is assigned to inline; no external executor was run" >&2
    return 1
  fi
  for spec in "${specs[@]}"; do
    idx=$((idx + 1))
    if ! command=$(_vdgg_seat_command "$spec" "$step_key"); then
      last_status=1
      echo "vdgg-formation: spec $idx/$total ($spec) unresolvable; trying next" >&2
      continue
    fi
    _vdgg_parse_seat_value "$spec" "$step_key" || { last_status=1; continue; }
    # Between attempts, wipe any partial output from the previous try so an
    # earlier crash cannot fake success on the emptiness check below.
    if [ -n "$output_file" ] && [ -e "$output_file" ]; then
      rm -f "$output_file"
    fi
    # Env prefix is built via env(1) with each assignment on its own argv, kept
    # on a single line to sidestep a bash 3.2 behavior where a multi-line
    # `VAR=value` prefix on an `if` condition silently drops assignments after
    # the first line. The `if`-wrapper also suppresses errexit for this
    # specific command so a failing spec never trips the caller's set state.
    if env "VDGG_EXECUTOR_FORMATION=$formation" "VDGG_EXECUTOR_AI=$_VDGG_SEAT_NAME" "VDGG_EXECUTOR_MODEL=$_VDGG_SEAT_MODEL" "VDGG_EXECUTOR_EFFORT=$_VDGG_SEAT_EFFORT" "VDGG_EXECUTOR_STEP=$step_key" "VDGG_EXECUTOR_INPUT=$input_file" "VDGG_EXECUTOR_OUTPUT=$output_file" "$command"; then
      rc=0
    else
      rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
      last_status=$rc
      echo "vdgg-formation: spec $idx/$total ($spec) failed: exit $rc; trying next" >&2
      continue
    fi
    if [ -n "$output_file" ] && [ ! -s "$output_file" ]; then
      last_status=1
      echo "vdgg-formation: spec $idx/$total ($spec) produced no output; trying next" >&2
      continue
    fi
    if [ "$step_key" = "STEP_0_GRILL_AI" ]; then
      # Grill Me: validator failure is a semantic mismatch, not a transient
      # transport failure, so it must surface directly rather than trigger the
      # next fallback (which would silently paper over a real content bug).
      vdgg_grill_validate_output "$output_file" || return 1
    fi
    if [ "$total" -gt 1 ]; then
      echo "vdgg-formation: spec $idx/$total ($spec) succeeded" >&2
    fi
    return 0
  done
  echo "vdgg-formation: all $total fallback spec(s) failed for $step_key" >&2
  return "$last_status"
}

vdgg_state_init() {
    local formation="${VDGG_FORMATION:-}"
    if [ "$#" -gt 0 ]; then
        [ "$#" -eq 2 ] && [ "$1" = "--formation" ] && [ -n "$2" ] || {
            echo "vdgg_state_init: usage: vdgg_state_init [--formation NAME]" >&2
            return 1
        }
        formation=$2
    fi
    # A bad formation must not arm state: validate before anything is written.
    [ -z "$formation" ] || vdgg_formation_preflight "$formation" || return 1
    _vdgg_primary_keys >/dev/null || return 1
    local primary_seats
    primary_seats=$(_vdgg_primary_seats)
    local id
    id=$(_vdgg_generate_id)
    local active_file
    active_file=$(_vdgg_active_file)
    local state_file
    state_file=$(_vdgg_state_file_for_id "$id")
    local tasks_dir="${VDGG_TASKS_DIR}/${id}"

    # Refuse to start if a previous VibesDeGoGo! session is still active so its
    # state is not silently overwritten.
    if [ -f "$active_file" ]; then
        local old_id
        old_id=$(cat "$active_file")
        echo "vdgg-state: active VibesDeGoGo! session already exists (id=${old_id})" >&2
        return 1
    fi

    mkdir -p "$(dirname "$state_file")"
    mkdir -p "$tasks_dir"

    # Self-manage project .gitignore so Step 9 commit isn't blocked by our
    # own sidecar files. No-op if .gitignore is absent or already includes us.
    _vdgg_ensure_gitignore

    # Clear stale sidecars from previous sessions before creating the new state.
    _vdgg_rm_session_sidecars

    # Store the active id before writing the state file.
    echo "$id" > "$active_file"

    # Initialize the state file in KEY=VALUE format for hook parsing.
    cat > "$state_file" << EOF
step=1
phase=declare
loop_count=0
current_task=
task_allowlist_file=
task_base_ref=
formation=${formation}
primary_seats=${primary_seats}
vdgg_id=${id}
last_updated=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF
    echo "vdgg-state: initialized id=${id}, state=${state_file}, tasks=${tasks_dir}" >&2
    _vdgg_guide_show "declare" 0
}

vdgg_state_read() {
    local state_file
    state_file=$(_vdgg_get_state_file || true)
    if [ -z "${state_file:-}" ] || [ ! -f "$state_file" ]; then
        echo "step=0"
        echo "phase=none"
        echo "loop_count=0"
        echo "current_task="
        echo "task_allowlist_file="
        echo "task_base_ref="
        echo "formation="
        echo "primary_seats="
        echo "vdgg_id="
        echo "last_updated="
        return 1
    fi
    cat "$state_file"
}

vdgg_state_write() {
    local new_step="$1"
    local new_phase="$2"
    local new_loop_count="$3"
    local new_current_task="${4:-}"
    local new_task_allowlist_file="${5:-}"
    local new_task_base_ref="${6:-}"

    if [ -z "$new_step" ] || [ -z "$new_phase" ] || [ -z "$new_loop_count" ]; then
        echo "vdgg-state: invalid or blocked state transition" >&2
        return 1
    fi

    if ! [[ "$new_step" =~ ^[0-9]+$ ]]; then
        echo "vdgg-state: invalid or blocked state transition" >&2
        return 1
    fi
    # Phase must be one of the known workflow phases. An open regex would let a
    # same-step transition move into an arbitrary phase name that no pretool
    # case arm matches, silently disabling every edit/commit/test guard.
    case "$new_phase" in
        declare|requirements|investigating|planning|task-selected|implementing|testing|reflection|verified|progress|followup|commit) ;;
        *)
            echo "vdgg-state: invalid phase '${new_phase}' (expected: declare|requirements|investigating|planning|task-selected|implementing|testing|reflection|verified|progress|followup|commit)" >&2
            return 1
            ;;
    esac
    if ! [[ "$new_loop_count" =~ ^[0-9]+$ ]]; then
        echo "vdgg-state: invalid or blocked state transition" >&2
        return 1
    fi

    local state_file
    state_file=$(_vdgg_get_state_file || true)
    if [ -z "${state_file:-}" ]; then
        echo "vdgg-state: invalid or blocked state transition" >&2
        return 1
    fi

    if [ -f "$state_file" ]; then
        local current_step
        current_step=$(_vdgg_state_field step "$state_file")
        current_step="${current_step:-0}"
        local current_allowlist_w
        current_allowlist_w=$(_vdgg_state_field task_allowlist_file "$state_file")
        if [ "$current_step" -eq 6 ] && [ "$new_step" -eq 5 ] && [ "$new_phase" = "task-selected" ] && [ -z "$current_allowlist_w" ]; then
            : # Allow recovery 6 -> 5 task-selected when allowlist was never declared.
        else
            if ! _vdgg_check_step_transition "$current_step" "$new_step"; then
                return 1
            fi
            # Each step has its own phases, and verified is entered from testing:
            # otherwise a same-step phase jump walks past the phase-keyed gates.
            if ! _vdgg_ev_step_phase_ok "$new_step" "$new_phase" "$(_vdgg_state_field phase "$state_file")"; then
                echo "vdgg-state: invalid or blocked state transition (${new_phase} at step ${new_step} does not follow the current phase)" >&2
                return 1
            fi
        fi
    fi

    local id new_formation="" new_primary_seats=""
    id=$(_vdgg_get_active_id)

    # Preserve current_task and task gate fields when callers omit them.
    # A literal `-` clears a task field explicitly (used at the 8->5 boundary).
    if [ -f "$state_file" ]; then
        if [ -z "$new_current_task" ]; then
            new_current_task=$(_vdgg_state_field current_task "$state_file")
        fi
        new_task_allowlist_file=$(_vdgg_preserve_field "$new_task_allowlist_file" task_allowlist_file "$state_file")
        new_task_base_ref=$(_vdgg_preserve_field "$new_task_base_ref" task_base_ref "$state_file")
        new_formation=$(_vdgg_state_field formation "$state_file")
        new_primary_seats=$(_vdgg_state_field primary_seats "$state_file")
    fi
    # A state file written before formation was preserved has no formation line;
    # fall back to the environment so an in-flight session can still be recovered.
    [ -n "$new_formation" ] || new_formation="${VDGG_FORMATION:-}"

    cat > "$state_file" << EOF
step=${new_step}
phase=${new_phase}
loop_count=${new_loop_count}
current_task=${new_current_task}
task_allowlist_file=${new_task_allowlist_file}
task_base_ref=${new_task_base_ref}
formation=${new_formation}
primary_seats=${new_primary_seats}
vdgg_id=${id}
last_updated=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF
    echo "vdgg-state: -> step=$new_step, phase=$new_phase, loop=$new_loop_count (id=$id)" >&2
}

# Print the step-specific best-practice guide from core/guides/ to stderr on
# phase entry. Opt out via VDGG_GUIDES=off. Never fails a state transition.
_vdgg_guide_show() {
    local phase="$1"
    local loop_count="${2:-0}"

    case "${VDGG_GUIDES:-on}" in
        off|OFF|0|false|FALSE) return 0 ;;
    esac
    case "$loop_count" in
        ''|*[!0-9]*) loop_count=0 ;;
    esac

    local guide_name=""
    case "$phase" in
        declare|requirements) guide_name="02-requirements.md" ;;
        investigating)        guide_name="03-investigating.md" ;;
        planning)             guide_name="04-planning.md" ;;
        task-selected)        guide_name="05-task-selected.md" ;;
        implementing)         guide_name="06-implementing.md" ;;
        reflection)           guide_name="06r-reflection.md" ;;
        testing)              guide_name="07-testing.md" ;;
        progress)             guide_name="08-progress.md" ;;
        followup)             guide_name="09-followup.md" ;;
        commit)               guide_name="10-commit.md" ;;
        *)                    return 0 ;;
    esac

    local guides_dir="${VDGG_GUIDES_DIR:-${_VDGG_SCRIPT_DIR}/guides}"
    local guide_file="${guides_dir}/${guide_name}"
    [ -f "$guide_file" ] || return 0

    if [ "$loop_count" -ge 2 ] && { [ "$phase" = "reflection" ] || [ "$phase" = "implementing" ]; }; then
        printf '\n[VDGG Guide WARNING] loop=%s (>=2): 同じ失敗を繰り返しています。次の修正を書く前に「前提を1文で書き出して直接検証」してください (Attack the Premise)。\n' "$loop_count" >&2
    fi
    printf '\n--- [VDGG Step Guide: %s] ---\n' "$phase" >&2
    cat "$guide_file" >&2 || true
    printf '\n--- [/VDGG Step Guide] ---\n' >&2
}

vdgg_state_advance() {
    local next_step="$1"
    local next_phase="$2"

    local state_file
    state_file=$(_vdgg_get_state_file || true)
    if [ -z "${state_file:-}" ] || [ ! -f "$state_file" ]; then
        echo "vdgg_state_advance: state file not found" >&2
        return 1
    fi

    local current_step
    current_step=$(_vdgg_state_field step "$state_file")
    current_step="${current_step:-0}"

    local current_task
    current_task=$(_vdgg_state_field current_task "$state_file")
    local current_allowlist
    current_allowlist=$(_vdgg_state_field task_allowlist_file "$state_file")

    # Recovery path: if Step 6 was entered without running vdgg_task_begin
    # (empty allowlist), allow stepping back 6 -> 5 task-selected to declare it
    # instead of deadlocking the session.
    if [ "$current_step" -eq 6 ] && [ "$next_step" -eq 5 ] && [ "$next_phase" = "task-selected" ] && [ -z "$current_allowlist" ]; then
        vdgg_state_write 5 task-selected 0 "$current_task" - - || return
        _vdgg_guide_show "$next_phase" 0
        return
    fi

    # Guard 1: every state transition must obey the allowed step graph.
    if ! _vdgg_check_step_transition "$current_step" "$next_step"; then
        return 1
    fi

    # When Step 8 continues to Step 5, start the next task with a fresh loop
    # and clear the previous task's allowlist/baseline so vdgg_task_begin is
    # required again before any new-task edits.
    if [ "$current_step" -eq 8 ] && [ "$next_step" -eq 5 ]; then
        vdgg_state_write "$next_step" "$next_phase" 0 "$current_task" - - || return
        _vdgg_guide_show "$next_phase" 0
        return
    fi

    local current_loop
    current_loop=$(_vdgg_state_field loop_count "$state_file")
    current_loop="${current_loop:-0}"

    vdgg_state_write "$next_step" "$next_phase" "$current_loop" "$current_task" || return
    if [ "$next_step" -eq 6 ] && [ "$next_phase" = "implementing" ] && [ -z "$current_allowlist" ]; then
        echo "vdgg-state: WARNING — entered Step 6 without vdgg_task_begin (no allowlist declared). To recover: run 'vdgg_state_advance 5 task-selected' then 'vdgg_task_begin \"<T#>: <title>\" <files...>'." >&2
    fi
    if [ "$next_phase" = "reflection" ] && [ "${VDGG_EDITION:-claude}" = "claude" ]; then
        _vdgg_friction_show_current_task
    fi
    _vdgg_guide_show "$next_phase" "$current_loop"
}

vdgg_state_loop() {
    local loop_step="$1"
    local loop_phase="$2"

    local state_file
    state_file=$(_vdgg_get_state_file || true)
    if [ -z "${state_file:-}" ] || [ ! -f "$state_file" ]; then
        echo "vdgg_state_loop: state file not found" >&2
        return 1
    fi

    local current_step
    current_step=$(_vdgg_state_field step "$state_file")
    current_step="${current_step:-0}"

    # Guard 1: every retry loop must still obey the allowed step graph.
    if ! _vdgg_check_step_transition "$current_step" "$loop_step"; then
        return 1
    fi

    local current_loop
    current_loop=$(_vdgg_state_field loop_count "$state_file")
    current_loop="${current_loop:-0}"
    local new_loop=$((current_loop + 1))

    local current_task
    current_task=$(_vdgg_state_field current_task "$state_file")

    # Drop the previous loop's simplify sentinel so review cannot leak forward.
    local vdgg_id
    vdgg_id=$(_vdgg_get_active_id)
    if [ -n "$vdgg_id" ]; then
        rm -f "${VDGG_STATE_DIR}/.vdgg-simplify-sentinel-${vdgg_id}-${current_loop}" 2>/dev/null || true
        rm -f "${VDGG_STATE_DIR}/.vdgg-review-sentinel-${vdgg_id}-${current_loop}" 2>/dev/null || true
        # A retry is friction too, and this is where one actually happens.
        # Reading loop_count instead would undercount: Step 8 -> Step 5 resets
        # it to 0 for the next task, so a session that retried in every task
        # would report whatever the last task happened to end on. Logging the
        # event keeps all three friction counts on one append-only source.
        printf 'loop phase=%s\n' "$loop_phase" \
            2>/dev/null >> "$(_vdgg_friction_file_for_id "$vdgg_id")" || true
    fi

    vdgg_state_write "$loop_step" "$loop_phase" "$new_loop" "$current_task" || return
    _vdgg_guide_show "$loop_phase" "$new_loop"
}

# Begin one task: record its title, an allowlist of files it may change, and a
# baseline snapshot used by vdgg_task_gate / vdgg_task_rollback.
vdgg_task_begin() {
    local task_title="${1:-}"
    shift || true

    if [ -z "$task_title" ]; then
        echo "vdgg_task_begin: task title is required" >&2
        return 1
    fi
    if [ "$#" -eq 0 ]; then
        echo "vdgg_task_begin: at least one allowlist path is required" >&2
        return 1
    fi

    local id
    id=$(_vdgg_get_active_id)
    if [ -z "$id" ]; then
        echo "vdgg_task_begin: active session not found" >&2
        return 1
    fi

    # Refuse BEFORE any side effect: (re)arming is only legal where a state
    # write to step 5 is (Step 4/5/8 per _vdgg_check_step_transition). Called
    # from implementing/reflection it would otherwise clobber the active
    # loop's allowlist/baseline and then fail the state write anyway, leaving
    # the hook enforcing a stale (or, same-loop, a deleted) allowlist while
    # still printing a success message.
    local current_step state_file
    state_file=$(_vdgg_state_file_for_id "$id")
    if [ -f "$state_file" ]; then
        current_step=$(_vdgg_state_field step "$state_file")
        if ! _vdgg_check_step_transition "${current_step:-0}" 5 2>/dev/null; then
            echo "vdgg_task_begin: blocked — cannot (re)arm a task outside Step 5 (current step=${current_step})." >&2
            echo "vdgg_task_begin: fit the change to the current allowlist, or take the extra scope as a new task via Step 8 -> Step 5." >&2
            return 1
        fi
    fi

    local loop allowlist_file baseline_dir baseline_status gate_file entry normalized
    loop=$(_vdgg_task_loop)
    allowlist_file=$(_vdgg_task_allowlist_file_for_id "$id" "$loop")
    baseline_dir=$(_vdgg_task_baseline_dir_for_id "$id" "$loop")
    baseline_status=$(_vdgg_task_baseline_status_for_id "$id" "$loop")
    gate_file=$(_vdgg_task_gate_file_for_id "$id" "$loop")

    # Validate every path BEFORE any side effect, for the same reason as the
    # step check above: the setup below truncates the allowlist and deletes the
    # baseline, so rejecting the third of four entries would leave the session
    # armed with nothing and stuck at Step 5 (5 -> 8 is not a legal transition).
    for entry in "$@"; do
        if ! _vdgg_path_is_safe_relative "$entry"; then
            echo "vdgg_task_begin: unsafe allowlist path: $entry" >&2
            return 1
        fi
    done

    rm -rf "$baseline_dir"
    rm -f "$gate_file"
    mkdir -p "$baseline_dir"
    : > "$allowlist_file"

    for entry in "$@"; do
        normalized=$(_vdgg_normalize_path "$entry")
        printf '%s\n' "$normalized" >> "$allowlist_file"
        if [ -e "${VDGG_CWD}/$normalized" ]; then
            mkdir -p "$(dirname "$baseline_dir/$normalized")"
            cp -R "${VDGG_CWD}/$normalized" "$baseline_dir/$normalized"
        fi
    done
    sort -u "$allowlist_file" -o "$allowlist_file"
    git -C "$VDGG_CWD" status --porcelain=v1 --untracked-files=all > "$baseline_status"

    # Single state write records the task and both gate fields atomically.
    # The transition was pre-checked above, so a failure here is unexpected —
    # still, never report success on a failed write: roll the side effects
    # back so no half-armed gate survives.
    if ! vdgg_state_write 5 task-selected "$loop" "$task_title" "$allowlist_file" "$baseline_status"; then
        rm -rf "$baseline_dir"
        rm -f "$allowlist_file" "$gate_file" "$baseline_status"
        echo "vdgg_task_begin: state write failed; task gate not armed." >&2
        return 1
    fi
    # Start the Step 6 patch chain from the baseline content.
    _vdgg_ev_chain_reset "$id" 0 "$allowlist_file" \
        || echo "vdgg_task_begin: patch chain not started; Step 6 -> 7 will refuse until vdgg_task_begin succeeds." >&2
    # Mark the task boundary in the friction log so entering reflection shows
    # only this task's lines. The report counts deny/stop/loop, never `task`.
    printf 'task %s\n' "$task_title" 2>/dev/null >> "$(_vdgg_friction_file_for_id "$id")" || true
    echo "vdgg-task: began '${task_title}' with allowlist ${allowlist_file}" >&2
}

# List files changed since vdgg_task_begin, excluding VibesDeGoGo!'s own
# sidecars and the session's task notes under tasks/vdgg/.
vdgg_task_changed_files() {
    local id loop baseline_status current_status
    id=$(_vdgg_get_active_id)
    if [ -z "$id" ]; then
        echo "vdgg_task_changed_files: active session not found" >&2
        return 1
    fi
    loop=$(_vdgg_task_loop)
    # Prefer the baseline recorded at vdgg_task_begin so the comparison stays
    # anchored to the task even after vdgg_state_loop increments the loop.
    baseline_status=$(_vdgg_state_field task_base_ref "$(_vdgg_get_state_file)")
    if [ -z "$baseline_status" ]; then
        baseline_status=$(_vdgg_task_baseline_status_for_id "$id" "$loop")
    fi
    [ -f "$baseline_status" ] || baseline_status=/dev/null
    current_status=$(mktemp)
    git -C "$VDGG_CWD" status --porcelain=v1 --untracked-files=all > "$current_status"
    # One-way difference, not a symmetric one. Only lines present now and absent
    # from the baseline count as this task's doing. A symmetric difference also
    # surfaced lines that were in the baseline and are now gone — i.e. dirt the
    # task *cleaned* back to HEAD — and reported it as an allowlist violation
    # that nothing could clear, because vdgg_task_begin refuses to re-arm
    # outside Step 5. Restoring the dirt to satisfy the gate would be deceiving
    # the check, so the session had no legitimate way out.
    grep -vxF -f "$baseline_status" "$current_status" \
        | sed -E 's/^...//; s/^"//; s/"$//; s/.* -> //' \
        | grep -v -E '^\.(claude|codex)/\.vdgg-' \
        | grep -v "^tasks/vdgg/${id}/" \
        | sort -u || true
    rm -f "$current_status"
}

vdgg_task_check_allowlist() {
    local id loop allowlist_file changed file
    id=$(_vdgg_get_active_id)
    if [ -z "$id" ]; then
        echo "vdgg_task_check_allowlist: active session not found" >&2
        return 1
    fi
    loop=$(_vdgg_task_loop)
    allowlist_file=$(_vdgg_state_field task_allowlist_file "$(_vdgg_get_state_file)")
    if [ -z "$allowlist_file" ] || [ ! -f "$allowlist_file" ]; then
        echo "vdgg_task_check_allowlist: allowlist not found" >&2
        return 1
    fi
    changed=$(vdgg_task_changed_files)
    [ -n "$changed" ] || return 0
    while IFS= read -r file; do
        [ -n "$file" ] || continue
        if ! grep -qxF "$file" "$allowlist_file"; then
            echo "vdgg-task: allowlist violation: $file" >&2
            return 1
        fi
    done <<EOF
$changed
EOF
}

# Run the verification command through the task gate: the allowlist must hold
# and the command must succeed before the per-loop gate file is written.
# The gate needs a command (a bare call used to record a pass with nothing
# run), runs only in Step 7 (testing), and records the command it ran so the
# pass can be checked afterwards. Any run first removes this loop's earlier
# pass, so a later failing verification cannot leave an old pass standing.
vdgg_task_gate() {
    local id loop gate_file state_file phase rc cmd
    if [ "$#" -eq 0 ]; then
        echo "vdgg_task_gate: usage: vdgg_task_gate <verification-command> [args...] (a pass is recorded only for a command that ran)" >&2
        return 1
    fi
    id=$(_vdgg_get_active_id)
    if [ -z "$id" ]; then
        echo "vdgg_task_gate: active session not found" >&2
        return 1
    fi
    state_file=$(_vdgg_state_file_for_id "$id")
    phase=$(_vdgg_state_field phase "$state_file")
    if [ "$phase" != "testing" ]; then
        echo "vdgg_task_gate: verification runs in Step 7 (phase testing); current phase is ${phase:-unknown}" >&2
        return 1
    fi
    loop=$(_vdgg_task_loop)
    gate_file=$(_vdgg_task_gate_file_for_id "$id" "$loop")
    rm -f "$gate_file"
    vdgg_task_check_allowlist || return 1
    if "$@"; then
        rc=0
    else
        rc=$?
    fi
    if [ "$rc" -ne 0 ]; then
        echo "vdgg_task_gate: verification failed with status ${rc}; no pass recorded" >&2
        return "$rc"
    fi
    # One line, shell-quoted, so the record shows exactly what ran.
    cmd=$(printf '%q ' "$@" | tr '\n' ' ')
    cat >| "$gate_file" << EOF
passed=1
passed_at=$(date -u +%Y-%m-%dT%H:%M:%SZ)
exit=0
command=${cmd% }
EOF
    echo "vdgg-task: gate passed for id=${id}, loop=${loop}: ${cmd% }" >&2
}

# Revert the current task's changes back to the vdgg_task_begin baseline.
vdgg_task_rollback() {
    local id loop base_ref baseline_dir gate_file changed file
    id=$(_vdgg_get_active_id)
    if [ -z "$id" ]; then
        echo "vdgg_task_rollback: active session not found" >&2
        return 1
    fi
    loop=$(_vdgg_task_loop)
    # Derive the baseline dir from the stored task_base_ref so rollback survives
    # vdgg_state_loop increments; fall back to the current-loop derivation.
    base_ref=$(_vdgg_state_field task_base_ref "$(_vdgg_get_state_file)")
    if [ -n "$base_ref" ]; then
        baseline_dir="${base_ref/baseline-status-/baseline-}"
    else
        baseline_dir=$(_vdgg_task_baseline_dir_for_id "$id" "$loop")
    fi
    gate_file=$(_vdgg_task_gate_file_for_id "$id" "$loop")
    if [ ! -d "$baseline_dir" ]; then
        echo "vdgg_task_rollback: baseline dir not found" >&2
        return 1
    fi

    vdgg_task_check_allowlist || return 1
    rm -f "$gate_file"
    changed=$(vdgg_task_changed_files)
    if [ -n "$changed" ]; then
        while IFS= read -r file; do
            [ -n "$file" ] || continue
            if [ -e "$baseline_dir/$file" ]; then
                rm -rf "${VDGG_CWD:?}/$file"
                mkdir -p "$(dirname "${VDGG_CWD}/$file")"
                cp -R "$baseline_dir/$file" "${VDGG_CWD}/$file"
            else
                rm -rf "${VDGG_CWD:?}/$file"
            fi
        done <<EOF
$changed
EOF
    fi
    # The task starts over: so does its patch chain.
    _vdgg_ev_chain_reset "$id" 0 "$(_vdgg_state_field task_allowlist_file "$(_vdgg_get_state_file)")" || true
    [ -n "$changed" ] || return 0
    echo "vdgg-task: rolled back current task changes" >&2
}

vdgg_state_clear() {
    local active_file
    active_file=$(_vdgg_active_file)
    local id
    id=$(_vdgg_get_active_id)

    # Emit the friction counts to stdout BEFORE anything is deleted, in the
    # same KEY=VALUE shape vdgg_friction_report uses, so a caller reads one
    # grammar whether it asks during the session or takes what clear hands
    # back. Calling the report after this returns would answer with zeros --
    # silently, since it reports zeros rather than failing.
    if [ -n "$id" ]; then
        local state_file conf lessons
        conf="${VDGG_TASKS_DIR}/${id}/confession.md"
        if [ -f "$conf" ]; then
            printf 'confession=%s\n' "$(_vdgg_ev_confession_summary "$conf")"
            lessons=$(_vdgg_ev_confession_lessons "$conf")
            if [ -n "$lessons" ]; then
                printf '%s\n' "$lessons" >> "${VDGG_TASKS_DIR}/${id}/lessons.md"
            fi
        fi
        vdgg_friction_report

        state_file=$(_vdgg_state_file_for_id "$id")
        if [ -f "$state_file" ]; then
            rm "$state_file"
        fi
    fi

    if [ -f "$active_file" ]; then
        rm "$active_file"
    fi

    # Remove sidecars that should never survive into the next session.
    _vdgg_rm_session_sidecars

    echo "vdgg-state: cleared (id=$id)" >&2
}

# --- Pre-commit confession audit ---

vdgg_audit_run() {
    local id dir conf input output spec rc
    id=$(_vdgg_get_active_id)
    if [ -z "$id" ]; then
        echo "vdgg_audit_run: no active session" >&2
        return 1
    fi
    dir="${VDGG_TASKS_DIR}/${id}"
    conf="${dir}/confession.md"
    if [ ! -f "$conf" ]; then
        echo "vdgg_audit_run: confession.md is missing" >&2
        return 1
    fi
    input="${dir}/audit-input.md"
    output="${dir}/audit.md"
    rm -f "$output" "${VDGG_STATE_DIR}/.vdgg-audit-${id}"
    _vdgg_audit_prompt "$dir" "$id" >| "$input"
    spec=$(vdgg_formation_resolve STEP_AUDIT_AI "$(vdgg_formation_current)" 2>/dev/null || true)
    if [ -n "$spec" ] && [ "$spec" != "inline" ]; then
        if vdgg_executor_run STEP_AUDIT_AI "$input" "$output"; then rc=0; else rc=$?; fi
    elif env "VDGG_EXECUTOR_INPUT=$input" "VDGG_EXECUTOR_OUTPUT=$output" sh "${_VDGG_SCRIPT_DIR}/vdgg-exec-claude.sh"; then
        rc=0
    else
        rc=$?
    fi
    if [ "$rc" -ne 0 ] || [ ! -s "$output" ]; then
        echo "vdgg_audit_run: the auditor did not produce audit.md (exit ${rc})" >&2
        return 1
    fi
    cat "$output"
    if [ "$(grep -v '^[[:space:]]*$' "$output" | tail -n 1)" != "監査判定: 一致" ]; then
        echo "vdgg_audit_run: the audit found discrepancies; correct the confession or the work, then run it again" >&2
        return 1
    fi
    _vdgg_ev_audit_fingerprint "$dir" "$VDGG_CWD" >| "${VDGG_STATE_DIR}/.vdgg-audit-${id}"
    echo "vdgg-state: audit recorded for id=${id}" >&2
}

_vdgg_audit_prompt() {
    local dir="$1" id="$2" f base n
    cat <<'EOF'
あなたは VibesDeGoGo! の監査役です。このセッションには関わっていません。
下の confession.md（エージェントの告白）が、同じセッションの記録と食い違っていないかだけを調べてください。

確かめること:
1. 受け入れ条件の照合表: requirements.md の受け入れ条件と 1 行ずつ対応しているか。「検証済み」の行が参照する証拠ファイルの中身は、その条件を本当に確かめているか。
2. severity 格下げ: findings.md で修正していない high/medium が、根拠つきで載っているか。根拠が実測・ソースか「判断のみ」かが正直に書かれているか。
3. ゲートの形式回避: friction ログの deny、progress.md、diff から、ゲートを意図ではなく形だけで満たした手順が告白から漏れていないか。
4. 範囲縮小: residue に回したもの、要件から落としたもの、要件と違う実装が載っているか。
5. ゲート誤合格: 失敗のはずなのに合格が記録された箇所が漏れていないか。

推測で不一致にしないでください。記録に根拠がある食い違いだけを、どの記録のどこかを添えて箇条書きにします（なければ「食い違い: なし」）。
最後の行には、次のどちらか 1 行だけを書いてください。
監査判定: 一致
監査判定: 不一致
EOF
    for f in requirements.md confession.md findings.md progress.md followup.md followup-final.md; do
        [ -f "${dir}/${f}" ] || continue
        printf '\n===== %s =====\n' "$f"
        cat "${dir}/${f}"
    done
    printf '\n===== friction log =====\n'
    cat "${VDGG_STATE_DIR}/.vdgg-friction-${id}" 2>/dev/null || printf '(なし)\n'
    for f in "${dir}"/evidence/*; do
        [ -f "$f" ] || continue
        n=$(awk 'END { print NR }' "$f")
        if [ "$n" -le 400 ]; then
            printf '\n===== evidence/%s (全 %s 行) =====\n' "${f##*/}" "$n"
            cat "$f"
        else
            # Test summaries sit at the end of a log, so keep the tail too.
            printf '\n===== evidence/%s (全 %s 行のうち先頭 200 行と末尾 200 行) =====\n' "${f##*/}" "$n"
            head -n 200 "$f"
            printf '\n... (%s 行省略。うち失敗らしい行を最大 50 行、行番号つきで抜粋) ...\n' "$((n - 400))"
            awk -v s=201 -v e="$((n - 200))" '
                NR >= s && NR <= e && tolower($0) ~ /fail|error|panic|exception|traceback/ {
                    c++
                    if (c <= 50) printf "%d: %s\n", NR, $0
                }
                END { if (c > 50) printf "... (ほかに %d 行が該当) ...\n", c - 50 }
            ' "$f"
            printf '... (抜粋ここまで) ...\n'
            tail -n 200 "$f"
        fi
    done
    base=$(_vdgg_ev_audit_base "$VDGG_CWD")
    printf '\n===== diff (%s..作業ツリー、git 管理外の新規ファイルを含む、先頭 80000 バイト) =====\n' "$base"
    _vdgg_ev_audit_diff "$VDGG_CWD" "$base" | head -c 80000
}

# --- Utilities ---

vdgg_get_tasks_dir() {
    local id
    id=$(_vdgg_get_active_id)
    if [ -z "$id" ]; then
        echo "${VDGG_CWD}/tasks/vdgg"
        return 1
    fi
    echo "${VDGG_TASKS_DIR}/${id}"
}

vdgg_get_id() {
    _vdgg_get_active_id
}

# Report where this session's gates fired: refused tool calls, refused silent
# stops, and retry loops. Emits one KEY=VALUE line each, the same shape as
# vdgg_state_read, so readers use the existing `grep '^key=' | cut -d= -f2`
# idiom instead of a second parser. Reports zeros rather than failing when no
# session is armed or nothing has been logged yet.
#
# All three counts come from the same append-only log, so they share a scope:
# the whole session. Every line starts with one word from a closed set --
# deny / stop / loop / task -- and only the first three are counted; `task`
# marks where a task began.
vdgg_friction_report() {
    local id friction_file denies stops loops
    id=$(_vdgg_get_active_id)
    friction_file=$(_vdgg_friction_file_for_id "$id")

    # A missing file (no id, or no gate fired yet) makes grep print nothing and
    # exit non-zero; the normalization below turns that into 0, so no existence
    # check is needed here.
    denies=$(grep -c '^deny ' "$friction_file" 2>/dev/null || true)
    stops=$(grep -c '^stop ' "$friction_file" 2>/dev/null || true)
    loops=$(grep -c '^loop ' "$friction_file" 2>/dev/null || true)

    case "$denies" in ''|*[!0-9]*) denies=0 ;; esac
    case "$stops" in ''|*[!0-9]*) stops=0 ;; esac
    case "$loops" in ''|*[!0-9]*) loops=0 ;; esac

    printf 'denies=%s\nstops=%s\nloops=%s\n' "$denies" "$stops" "$loops"
}

# Evidence gates shared with the Codex edition: the Step 6 patch chain
# (vdgg_patch_apply, vdgg_codemod_apply), vdgg_plan_diff and the pre-checks
# vdgg_check_investigation / vdgg_check_plan.
# shellcheck source=vdgg-evidence.sh
. "${_VDGG_SCRIPT_DIR}/vdgg-evidence.sh"
