---
name: vibesdegogo-agy
description: "Antigravity (App / IDE / CLI) で VibesDeGoGo! の Step 0–10 状態機械・証拠ゲート・Formations を実行する。実装・修正・リファクタリング・検証タスク用。"
---

# VibesDeGoGo! for Antigravity

Antigravity ネイティブプラグイン（`hooks.json`）で Codex 版の状態機械・証拠ゲート（`.agents/skills/vibesdegogo/`）を機械強制するエディション。

## 基本ルール

- **証拠ゲート**: 状態遷移・読み込み証拠・計画抜粋・パッチ適用・テスト・レビューは `PreToolUse` / `PostToolUse` / `Stop` フックが強制する。
- **毎回 `source`**: `run_command` はシェル状態を引き継がないため、`vdgg_*` 呼び出しごとに `PreInvocation` が通知するパスの `scripts/vdgg-state.sh` を `source` する。
- **リテラル遷移**: `vdgg_state_advance` / `vdgg_state_loop` / `vdgg_state_write` の Step 番号と phase 名はリテラル指定（変数展開不可）。
- **エラー確認と停止**: 失敗した `run_command` の次には `[Error Acknowledged]` と原因・修正方針を含める。制約違反・破壊的操作・確認待ちは `[Intentional Stop]` と理由を明記して止まる。
- **テスト実行の使い分け**: 数秒（1〜5秒）の単発テストはメインで直接実行し、重い全体テストや Step 7 acceptance はサブエージェントへ委譲して簡潔な結果サマリーだけ受け取る。
- **編集禁止**: サイドカー（`.codex/.vdgg-*`）や `.vdgg-target` を直接編集しない。

## フロー（Step 0–10）

1. **Step 0（合意）**: Goal / Constraints / Acceptance criteria をユーザーと合意（曖昧・高リスクなら壁打ち）。
2. **Step 1（開始）**: `vdgg_state_init`（Formation 指定時は `--formation <name>`）。`branch-pr` 既定なら `{type}/{slug}` ブランチを切る。
3. **Step 2（要件）**: `tasks/vdgg/{id}/requirements.md`（`## Goal`, `## Constraints`, `## Acceptance criteria`, `## Lessons Applied`）を書き `vdgg_state_advance 2 requirements`。
4. **Step 3（調査）**: 関連ファイルを実読（`read_file` / `grep_search` 成功は自動記録）し、`investigation.md`（必須7見出し＋`## 8. Lessons applied`）を書いて `vdgg_state_advance 3 investigating` → `4 planning`。
5. **Step 4（計画）**: `todo.md`（各 `## T<n>` に `### Location` / `### Excerpt` / `### Intent` のみ。新コードは書かない）と `progress.md` を作成。
6. **Step 5（選択）**: `vdgg_state_advance 5 task-selected` → `vdgg_task_begin "T1: ..." <allowlist...>`。
7. **Step 6（実装）**: `vdgg_state_advance 6 implementing`。実装ファイルへの直接編集は禁止。`tasks/vdgg/{id}/patch/<task>.patch` を作成し `vdgg_patch_apply`（または `vdgg_codemod_apply`）で適用。
8. **Step 7（検証）**: `vdgg_state_advance 7 testing` → `vdgg_task_gate <test-cmd>` → `vdgg_plan_diff` で差分を `progress.md` へ記録（`Plan reconciliation: T1`）→ `vdgg_review_run` → `vdgg_state_advance 7 verified`。失敗・指摘修正は `vdgg_state_loop 6 reflection`（`investigation-r{loop}.md`＋`progress.md` 更新）。
9. **Step 8（進捗）**: `vdgg_state_advance 8 progress`。全タスク完了まで Step 5 へ戻る。
10. **Step 9（フォローアップ掃討）**: `vdgg_state_advance 9 followup`。`vdgg-loop.sh followups` で溜まったフォローアップを `tasks/vdgg/followups.md` に回収し、解決済み・不要なものを `[x]` へ仕分け。残る有効項目は `todo.md` に追加して Step 5 へ戻り通常の安全フローで片付ける（未対応 0 件、またはユーザーがスキップ承認したら Step 10 へ）。
11. **Step 10（完了）**: `vdgg_state_advance 10 commit` → コミット・PR 作成 → `vdgg_state_clear`。

## Formations ＆ MAGI 連携

- `~/.config/vdgg/formations/<name>.conf` で実装・レビューを外部実行役（`claude` / `codex` / ローカル LLM）へ割当可能（失敗時の `inline` フォールバックなし）。
- **MAGI（`magi` 導入時）**: Step 0 の方針分岐は軽量議にかけて判断材料を提示（最終決定はユーザー）。Step 7 の主観的成果物は `magi` で審議し `tasks/vdgg/{id}/magi-verdict.md` へ記録して `vdgg_review_run grep -q '^MAGI判定: 可決' "tasks/vdgg/${ID}/magi-verdict.md"` で通過する。

> [!IMPORTANT]
> 同一リポジトリで他エディションと VDGG セッションを同時並行させない（`.codex/.vdgg-*` 共有のため、`git worktree` で分離する）。
