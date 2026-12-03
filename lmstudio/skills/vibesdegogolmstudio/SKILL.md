---
name: vibesdegogolmstudio
description: LM Studio（Bionic）上でVibesDeGoGoのStep 0–9を実行する。実装・修正・検証タスク用。
---

# VibesDeGoGo! for LM Studio

LM Studioのプラグイン（`lmstudio/plugin/`）とセットで使う。プラグインが各userメッセージの先頭に現在stateと該当Stepの指示を前置注入する。状態・証拠・allowlist・patch・test・reviewの判定は既存VDGG helperが行う。

1回の応答でツールは1件だけ。短い調査、1仮説、小さいpatch、検証の順で進める。
毎Bashで `source "$VDGG_CODEX_SKILL_DIR/scripts/vdgg-state.sh"` してからhelperを呼ぶ。
状態遷移はStep番号とphaseをliteralで書く。ファイル作成と遷移は別tool callにする。
現在phaseの詳細はプラグインが注入する `[Step ...]` ブロックを読む。Codex版SKILL全文は通常不要。
Formationを選んだらStep 0で同名をpreflight/resolveし、`vdgg_state_init --formation <name>` で保持する。各Step開始前に `vdgg_formation_resolve <STEP_KEY>` を解決する。外部seatは `vdgg_executor_run`、無指定seatは起動中のモデル。失敗をinlineで代演しない。

## Formation: ClaudeQwen パターン

参考にする formation は実績のある `qwenclaude-local`（Claude Code のバックエンドを Qwen にしたバージョン）:

```text
0: primary
0G: primary
1: primary
2: primary
3: primary
4: primary
5: primary
6: primary
6R: primary
7: gemma-review
8: primary
9: primary
```

- primary は **LM Studio のローカルモデル**（`lmstudio` executor、OpenAI 互換の `/v1/chat/completions`）を backend に使う。
- 席は primary で始め、**Step 7（レビュー）だけ別モデルへ委譲**するのが ClaudeQwen の要点。
- 軽量化したいときは `[qwen-lite]` のような lightweight swap-in を使う。
- Formation なしなら全席 primary（起動中のモデル）。`.vdgg-target` の `REVIEW_COMMAND` が Step 7 のレビューを決める。

## MAGI

VDGG内の審議は明示的に **MAGI**（`zmagi`、旧 `magi`）を選ぶ。ロード済みMAGIのSKILLとFormation仕様に従う。Step 0の要件合意とStep 7の主観的成果物だけを軽量議にかける。コードの正しさはテストと外部reviewで確認する。MAGI専用Formationがあれば全席その定義を優先。専用FormationがなくVDGG Formationがある場合、MAGIのresolve/runへ同じ `--vdgg-helper "$VDGG_CODEX_SKILL_DIR/scripts/vdgg-state.sh"` を渡す。Formationなしならhelperを渡さず全席primary。外部席は毎回独立実行し、応答は改変しない。欠席・失敗・不正形式では可決しない。

## 運用

readやpatchの対象だけを渡し、大きいログ/全repoをcontextへ詰め込まない。
失敗commandの次Bashには `[Error Acknowledged]` と原因/修正方針を書く。
制約変更・破壊操作・未決要件では `[Intentional Stop]` と具体的な理由を表示しstateを保持。
完了時は検証結果、残課題、lessons applied/newを報告する。
ユーザーに制御を返す停止（`[Intentional Stop]` 含むすべて）の直前に、`tasks/vdgg/{id}/status.md` へ1行書く（毎回上書き、最新1行のみ保持）:
`stopped | ask-continue / needs-decision / safety / done のいずれか1つ | 理由一行 | ISO-8601時刻`
再開時は `running | resumed | | 時刻` に置き換える。このeditionにはhookがないため、この付箋が唯一の外部への引き継ぎ窓口。付箋なしの停止は未完扱い。

## 重要: 強制hookは存在しない

LM StudioにはPreToolUse / PostToolUse / Stop相当のhookがない。このeditionは**合成レイヤー**であり、証拠ゲート（Step 3→4、Step 4→5、Step 6 patch-first、Step 7 review）をhookでブロックしない。ステップはSKILL.mdと注入された `[Step ...]` ブロックに従って進めること。差分はユーザーがレビューすること。
