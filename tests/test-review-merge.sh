#!/bin/bash
# test-review-merge.sh — verifies vdgg_review_merge combines N single-lens /
# multi-model Step 7 review JSONs into a Layer 1 + Layer 2 valid artifact.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/lib/assert.sh"

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

REPO="$T/repo"
OUT="$T/out"
mkdir -p "$REPO/src" "$OUT"
cd "$REPO" || exit 1
git init -q .
git config user.email vdgg-test@example.com
git config user.name vdgg-test
printf 'line1\nline2\n' > src/app.sh
git add -A && git commit -qm init

# Create a working-tree change so _vdgg_diff_hunks has a real hunk to validate against.
printf 'line1\nline2-changed\n' > src/app.sh

VDGG_CWD="$REPO"
source "$ROOT/skills/vibesdegogo/scripts/vdgg-state.sh"
vdgg_state_init >/dev/null 2>&1
vdgg_state_advance 2 requirements >/dev/null 2>&1
vdgg_state_advance 3 investigating >/dev/null 2>&1
vdgg_state_advance 4 planning >/dev/null 2>&1
vdgg_state_advance 5 task-selected >/dev/null 2>&1
vdgg_state_advance 6 implementing >/dev/null 2>&1
vdgg_state_advance 7 testing >/dev/null 2>&1

# Three parallel lens outputs (including a duplicate finding with different severity & fix detail).
cat > "$OUT/lens1.json" <<'EOF'
{
  "coverage": [
    {"file": "src/app.sh", "hunk_start": 2, "hunk_lines": 1, "judgment": "ok"}
  ],
  "findings": [
    {
      "file": "src/app.sh",
      "line": 2,
      "severity": "medium",
      "summary": "unchecked input",
      "fix": "validate input",
      "cost": "low"
    }
  ]
}
EOF

cat > "$OUT/lens2.json" <<'EOF'
{
  "coverage": [
    {"file": "src/app.sh", "hunk_start": 2, "hunk_lines": 1, "judgment": "finding"}
  ],
  "findings": [
    {
      "file": "src/app.sh",
      "line": 2,
      "severity": "high",
      "summary": "unchecked input",
      "fix": "Add explicit guard: [ -n \"$val\" ] || return 1 before writing.",
      "cost": "low"
    }
  ]
}
EOF

cat > "$OUT/lens3.json" <<'EOF'
{
  "coverage": [
    {"file": "src/app.sh", "hunk_start": 2, "hunk_lines": 1, "judgment": "ok"}
  ],
  "findings": [
    {
      "file": "src/app.sh",
      "line": 2,
      "severity": "low",
      "summary": "naming tweak",
      "fix": "rename helper to parse_line",
      "cost": "low"
    }
  ]
}
EOF

MERGED="$OUT/merged.json"
vdgg_review_merge --output "$MERGED" "$OUT/lens1.json" "$OUT/lens2.json" "$OUT/lens3.json"
assert_exit_code 0 "$?" "vdgg_review_merge succeeds on 3 valid lens outputs"

assert_eq "3" "$(jq -r '.lens_count' "$MERGED")" "lens_count sums to 3"
assert_eq "1" "$(jq -r '.coverage | length' "$MERGED")" "duplicate hunk coverage is merged into 1 entry"
assert_eq "finding" "$(jq -r '.coverage[0].judgment' "$MERGED")" "finding judgment wins over ok"
assert_eq "2" "$(jq -r '.findings | length' "$MERGED")" "duplicate finding is deduplicated (3 -> 2)"
assert_eq "high" "$(jq -r '.findings[] | select(.summary == "unchecked input") | .severity' "$MERGED")" "highest severity wins on dedup"
assert_contains "$(jq -r '.findings[] | select(.summary == "unchecked input") | .fix' "$MERGED")" "Add explicit guard" "detailed fix is preserved on dedup"

# Merged output must pass vdgg_review_run Layer 1 (schema) + Layer 2 (lens_count >= 3).
vdgg_review_run --review-output "$MERGED" true >/dev/null 2>&1
assert_exit_code 0 "$?" "merged review output passes vdgg_review_run Layer 1 + Layer 2"

# Explicit lens_count fields are summed properly (2 + 1 = 3).
cat > "$OUT/multi.json" <<'EOF'
{
  "lens_count": 2,
  "coverage": [{"file": "src/app.sh", "hunk_start": 2, "hunk_lines": 1, "judgment": "ok"}],
  "findings": []
}
EOF
vdgg_review_merge --output "$OUT/merged2.json" "$OUT/multi.json" "$OUT/lens3.json"
assert_exit_code 0 "$?" "merge with explicit lens_count succeeds"
assert_eq "3" "$(jq -r '.lens_count' "$OUT/merged2.json")" "explicit lens_count values are summed (2+1=3)"

# Error cases: missing file and invalid JSON.
vdgg_review_merge --output "$OUT/bad.json" "$OUT/does-not-exist.json" 2>/dev/null
assert_exit_code 2 "$?" "missing input file fails with 2"

printf '{"not_review":true}\n' > "$OUT/invalid.json"
vdgg_review_merge --output "$OUT/bad.json" "$OUT/invalid.json" 2>/dev/null
assert_exit_code 1 "$?" "invalid review JSON fails with 1"

echo "review merge: all checks passed"
