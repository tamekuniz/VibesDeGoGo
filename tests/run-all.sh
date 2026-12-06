#!/bin/bash
set -u

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
FAILED=0
TOTAL=0

# Every test runs under both shells. bash alone reports a full green on
# zsh-only breakage, so the zsh pass is the only thing that catches it; zsh is
# a hard requirement of the suite rather than an optional extra pass.
if ! command -v zsh >/dev/null 2>&1; then
    echo "error: zsh not found. The suite runs every test under bash and zsh." >&2
    echo "       Install it: brew install zsh / sudo apt-get install -y zsh" >&2
    exit 1
fi

# Parallelism: run distinct test files concurrently (each file runs bash then
# zsh sequentially to avoid intra-file /tmp collisions). Override with
# VDGG_TEST_JOBS=1 for serial debugging.
JOBS="${VDGG_TEST_JOBS:-}"
if [ -z "$JOBS" ]; then
    JOBS=$(sysctl -n hw.ncpu 2>/dev/null || nproc 2>/dev/null || echo 4)
    case "$JOBS" in ''|*[!0-9]*|0) JOBS=4 ;; esac
    [ "$JOBS" -gt 8 ] && JOBS=8
fi

OUT_DIR=$(mktemp -d "${TMPDIR:-/tmp}/vdgg-run-all.XXXXXX")
trap 'rm -rf "$OUT_DIR"' EXIT

TEST_FILES=()
for f in "$SCRIPT_DIR"/test-*.sh; do
    TEST_FILES+=("$f")
done

run_one_file() {
    local idx="$1" test_file="$2" base sh rc
    base=$(basename "$test_file")
    for sh in bash zsh; do
        local log="$OUT_DIR/${idx}.${sh}.log"
        local rcfile="$OUT_DIR/${idx}.${sh}.rc"
        if "$sh" "$test_file" >"$log" 2>&1; then
            rc=0
        else
            rc=$?
        fi
        printf '%s\n' "$rc" > "$rcfile"
    done
}

PIDS=()
i=0
for test_file in "${TEST_FILES[@]}"; do
    run_one_file "$i" "$test_file" &
    PIDS+=("$!")
    i=$((i + 1))
    while [ "$(jobs -rp | wc -l | tr -d ' ')" -ge "$JOBS" ]; do
        sleep 0.1
    done
done

for pid in "${PIDS[@]}"; do
    wait "$pid" || true
done

i=0
for test_file in "${TEST_FILES[@]}"; do
    base=$(basename "$test_file")
    for sh in bash zsh; do
        TOTAL=$((TOTAL + 1))
        rc=$(cat "$OUT_DIR/${i}.${sh}.rc" 2>/dev/null || echo 1)
        echo "==> ${base} [${sh}]"
        if [ "$rc" -eq 0 ]; then
            echo "   PASS"
        else
            cat "$OUT_DIR/${i}.${sh}.log" 2>/dev/null || true
            echo "   FAIL"
            FAILED=$((FAILED + 1))
        fi
    done
    i=$((i + 1))
done

echo ""
echo "$TOTAL runs across bash and zsh, $FAILED failed (jobs=$JOBS)"
[ "$FAILED" -eq 0 ]
