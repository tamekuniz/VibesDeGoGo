---
name: vibesdegogolmstudio
description: LM Studio（Bionic）上でVibesDeGoGoのStep 0–10を実行する。実装・修正・検証タスク用。
---

# VibesDeGoGo! for LM Studio

LM Studio プラグイン（`lmstudio/plugin/`）が各 user メッセージ先頭に現在 state と `[Step ...]` 指示を注入する。判定は既存 VDGG helper が行う。

- 1応答1ツール。短い調査 → 1仮説 → 小さい patch → 検証の順で進める。
- 毎 Bash で `source "$VDGG_CODEX_SKILL_DIR/scripts/vdgg-state.sh"` してから helper を呼ぶ。
- **状態遷移は必ず `vdgg-loop.sh` 経由**。`vdgg_state_advance` / `vdgg_state_loop` の直呼びはゲート迂回とみなす。
- Step 番号・phase は literal 指定。ファイル作成と状態遷移は別 tool call に分ける。
- 現在 phase の詳細は注入された `[Step ...]` を読む（Codex 版 SKILL 全文は通常不要）。
- Formation 選択時は Step 0 で preflight/resolve し `vdgg_state_init --formation <name>` で保持。各 Step 前に `vdgg_formation_resolve <STEP_KEY>`、外部席は `vdgg_executor_run`（無指定は起動中モデル、失敗時の inline 代演禁止）。

## Formation: ClaudeQwen パターン

既定の参考 formation は `qwenclaude-local`（Step 7 レビューのみ `gemma-review` へ委譲、他はすべて `primary` = LM Studio ローカルモデル）:
`0, 0G, 1–6, 6R, 8, 9, 10: primary` / `7: gemma-review`

- 軽量化は `[qwen-lite]` 等の swap-in を使用。Formation 未指定なら全席 primary（Step 7 は `vdgg.conf` の `REVIEW_COMMAND`）。

## MAGI

VDGG 内の審議は **MAGI**（`zmagi` / 旧 `magi`）を明示選択し、Step 0 の要件合意と Step 7 の主観的成果物のみ軽量議にかける（コードの正しさはテストと外部 review で検証）。MAGI 専用 Formation があれば優先、無ければ VDGG Formation を `--vdgg-helper "$VDGG_CODEX_SKILL_DIR/scripts/vdgg-state.sh"` で渡す（Formation なしは全席 primary）。外部席は毎回独立実行し応答を改変しない。欠席・失敗・不正形式では可決しない。

## ループツール（`vdgg-loop.sh`）

リポジトリルートから `bash lmstudio/skills/vibesdegogolmstudio/scripts/vdgg-loop.sh <cmd>`（`--help` で一覧）:

- `advance <step> <phase>` / `loop <step> <phase>` — ゲート検査（freeze → 介入 → step7 verified なら acceptance → step6 loop なら stuck）通過後に遷移＋beat。
- `beat` / `status` — 心拍記録 / パルスカード＋各ゲート一覧。
- `followups [collect|list]` — Step 9 用。`tasks/vdgg/*/followup*.md` の未回収項目を `tasks/vdgg/followups.md` へ重複排除して集約し、未対応一覧を表示。有効項目は `todo.md` へ追加して `advance 5 task-selected` で掃討し、直した項目は `followups done <文字列>`（未対応 1 件だけに一致する文字列）で `[x]` にして、0 件（またはスキップ承認）で `advance 10 commit` へ進む。
- `compaction [check|ack]` — ループが閾値（既定 3、`VDGG_COMPACTION_MIN_LOOP`）に達したときのコンテキストリフレッシュ用。`tasks/vdgg/{id}/compaction.md`（5見出し）を作成 → `[Intentional Stop]` で `/compact`（または新セッション再開）を促し、再開時に `compaction ack` でクリーンに引き継ぐ。
- `freeze-check` / `freeze-restore` / `freeze-refreeze` — `advance 3 investigating` で `requirements.md` を初回凍結。以後の変更は restore か合意済み refreeze（`[Intentional Stop]`＋`progress.md` 記録）まで全遷移ブロック。
- `interventions` — `interventions.md` の `## I-<id>` 未消化一覧。`progress.md` に `### Intervention: <id>` で対応方針を書くまで遷移不可。
- `acceptance` — `requirements.md` の `## Acceptance criteria` 各項目（`- ` / `* ` / `1. ` / `1) ` / `### ` 見出し）に付いた ```bash（または ```sh）コマンドを実行し、`review/acceptance-<loop>.md` と判定 sidecar を出力。初回凍結時に抽出件数 >= 1 とフェンス有無を事前検証。`advance 7 verified` は現 loop のクリーン判定＋requirements の sha256 一致を要求（実装者とは別文脈・サブエージェントでの実行推奨）。
- `loop 6 implementing` スタック検出 — 連続 `STUCK_AFTER`（既定2、`vdgg.conf`）回ファイル無変更なら拒否。`dead-ends.md` に「症状→誤前提→次方針」を追記して解除。
- `TASK_SIZE=<n>`（`vdgg.conf`、未指定=無制限、formation 別上書き `TASK_SIZE_<name>=<n>`） — `todo.md` 1タスク（`## T<n>`）あたりの `### Location` 上限。超過で `advance 5 task-selected` を拒否（目安: 小型モデル 2〜3、強モデル 5〜6）。

## メトロノーム（監視・自動再開・採掘）

- `watch-status` / `watch-tick` — 外部監視役が叩く。判定は決定論的（bash）: `ALIVE` / `IDLE`（`status.md` が `stopped | ` 始まり＝意図的停止、触らない）/ `SUSPECT` / `DEAD`。`SUSPECT`/`DEAD` 時のみ Formation の `watch:` 席（`WATCH_AI`、未指定なら `vdgg.conf` の `WATCH_LLM_CMD` または `WATCH_API_BASE`+`WATCH_MODEL`）で顧問 AI に相談し `watchlog.md` へ記録。
- `WATCH_RESUME=on` — 顧問が `VERDICT: INTERVENE` を返すと `interventions.md` へ `## I-watch-<ts>` を追記し `WATCH_RESUME_CMD` を1回実行（重複抑制あり）。ALIVE 中の Step 3/4 では `gate-ahead` 助言のみ記録。
- `mine` — dead-ends・watchlog・acceptance 失敗を `tasks/vdgg/improvements/lesson-candidates.md` へ集約（SKILL 昇格は人間判断）。

## 運用

- 対象ファイルのみ渡し、大きいログや全 repo をコンテキストへ詰め込まない。
- **テスト実行の使い分け**: 数秒（1〜5秒）で終わる単発テストはメインで直接実行し、重い全体テストや Step 7 acceptance はサブエージェント（利用可能な宿主）へ委譲して簡潔な結果サマリーだけ受け取る。
- 失敗 command の次 Bash には `[Error Acknowledged]` と原因/修正方針を書く。
- 制約変更・破壊操作・未決要件は `[Intentional Stop]` と理由を示して state 保持。完了時は検証結果・残課題・lessons applied/new を報告。
- ユーザーへ制御を返す停止直前に `tasks/vdgg/{id}/status.md` を1行で上書き（付箋なし停止は未完扱い）:
  `stopped | ask-continue / needs-decision / safety / done | 理由一行 | ISO-8601時刻`
  再開時は `running | resumed | | 時刻` に上書き。

## 重要: LM Studio には強制 hook が無い

PreToolUse / PostToolUse / Stop 相当の hook が無いため、`vdgg-loop.sh` 自体がゲート契約（直呼びは契約違反、watch-tick が事後検知）。tripwire はスタック検出＋`dead-ends.md`、改ざん抑止は sha 照合で代替。差分はユーザーがレビューする。
