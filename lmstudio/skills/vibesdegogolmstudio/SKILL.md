---
name: vibesdegogolmstudio
description: LM Studio（Bionic）上でVibesDeGoGoのStep 0–9を実行する。実装・修正・検証タスク用。
---

# VibesDeGoGo! for LM Studio

LM Studioのプラグイン（`lmstudio/plugin/`）とセットで使う。プラグインが各userメッセージの先頭に現在stateと該当Stepの指示を前置注入する。状態・証拠・allowlist・patch・test・reviewの判定は既存VDGG helperが行う。

1回の応答でツールは1件だけ。短い調査、1仮説、小さいpatch、検証の順で進める。
毎Bashで `source "$VDGG_CODEX_SKILL_DIR/scripts/vdgg-state.sh"` してからhelperを呼ぶ。
**状態遷移は必ずラッパー経由**（下記「ループツール」）。`vdgg_state_advance` / `vdgg_state_loop` の直呼びはゲート通過保証なしとみなす。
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

## ループツール（vdgg-loop.sh）— 状態遷移はここを通す

リポジトリルートから `bash lmstudio/skills/vibesdegogolmstudio/scripts/vdgg-loop.sh <cmd>` で実行する（`--help` で一覧）。

- `advance <step> <phase>` / `loop <step> <phase>` — ゲート通過済みの状態遷移＋beat。freeze→介入→（step7 verifiedならacceptance）→（step6 loopならstuck）の順に検査し、1つでも不通過なら遷移しない。
- `beat` — 遷移しない長い作業の合間に心拍だけ打つ。
- `freeze-check` / `freeze-restore` / `freeze-refreeze` — Step 2で合意した requirements.md の凍結。`advance 3 investigating` で初回凍結され、以後の変更はrestoreまたは合意済みのrefreeze（`[Intentional Stop]`＋progress.mdへの合意記録）がない限り全遷移をブロック。
- `interventions` — 未消化の介入一覧。`interventions.md` の `## I-<id>` ごとに、`progress.md` へ `### Intervention: <id>` 見出しで対応方針を書くまで遷移できない（人間からもメトロノームからも書かれる通道）。
- `acceptance` — requirements.md の `## Acceptance criteria` 各項目に付いた ```bash（または ```sh）フェンスのコマンドを実際に実行し、`review/acceptance-<loop>.md` と判定sidecarを書く。受理する項目書式は箇条書き（`- ` / `* `）、番号付きリスト（`1. ` / `1) `）、または `### ` 見出し（例: `### AC-1: ...`）の3種で、初回凍結（`advance 3 investigating`）時に抽出件数 >= 1 と各項目への ```bash フェンス有無を事前検証する。`advance 7 verified` は「現loopのクリーンな判定＋requirementsのsha256一致」を要求。基準は証明後に下げられない。実行は実装者とは別の文脈（レビュー役や別セッション）がやるのが望ましい。
- `status` — パルスカード＋freeze／介入／stuck／acceptance の一覧。迷ったらまずこれ。
- `loop 6 implementing` のスタック検出: 連続 STUCK_AFTER（既定2、`.vdgg-target`）回ファイルが変わらなければ拒否。`dead-ends.md` に「症状→誤った前提→次に試す方針」を追記して Unblock。
- `TASK_SIZE=<n>`（`.vdgg-target`、未指定=無制限）: todo.md の1タスク（`## T<n>`）あたりの `### Location` 数の上限。超過タスクがあると `advance 5 task-selected` を拒否する。執行席が弱いほど小さく切る: ローカル小型モデルは 2〜3、強いモデルは 5〜6、新モデルは小さく始めて緑が続いたら緩める。formation 別の上書きは `TASK_SIZE_<formation名>=<n>`（実行者の差し替えに合わせて上限も差し替わる）。数字は `.vdgg-target` にのみ置く——コアにモデル能力表は作らない。Excerpt の忠実さや分割の質はゲートでは数えない（reviewer / 4R席の仕事）。

## メトロノーム（循環構造）

`watch-status`（パルスカードのみ）/ `watch-tick`（記録＋小AI相談）。tickは外部cronや別セッションの監視役が叩く。判定は決定論的: ALIVE（beatが新しい）/ IDLE（status.md が `stopped | ` 始まり＝意図的停止、触るな）/ SUSPECT / DEAD。SUSPECT・DEADのときだけ `.vdgg-target` の `WATCH_LLM_CMD`（stdinでprompt→stdoutで答）または `WATCH_API_BASE`+`WATCH_MODEL`（OpenAI互換。LM Studio server でも llama.cpp でも動く小型モデルで十分）で顧問AIに相談し、結果は `watchlog.md` に書くだけ。**AIは強制しない。判定はbashが決める。**

- `WATCH_RESUME=on` で自動再開: 顧問が `VERDICT: INTERVENE` と答えると `interventions.md` へ `## I-watch-<ts>` として指示が書き込まれ（ワーカーは消化するまで遷移不可）、`WATCH_RESUME_CMD` が1回実行される。同一文面のnudgeは重複抑制される。
- ALIVE中、Step 3/4では先回り助言: コアの事前checkを走らせ、問題があれば `watchlog.md` に `gate-ahead` として記録（助言のみ、ブロックしない）。
- `mine` — 顧問業務の采掘。dead-ends・watchlog・acceptance失敗を集約し、教訓候補を `tasks/vdgg/improvements/lesson-candidates.md` へ。**SKILL本体への昇格は人間の判断。**

## 運用

readやpatchの対象だけを渡し、大きいログ/全repoをcontextへ詰め込まない。
失敗commandの次Bashには `[Error Acknowledged]` と原因/修正方針を書く。
制約変更・破壊操作・未決要件では `[Intentional Stop]` と具体的な理由を表示しstateを保持。
完了時は検証結果、残課題、lessons applied/newを報告する。
ユーザーに制御を返す停止（`[Intentional Stop]` 含むすべて）の直前に、`tasks/vdgg/{id}/status.md` へ1行書く（毎回上書き、最新1行のみ保持）:
`stopped | ask-continue / needs-decision / safety / done のいずれか1つ | 理由一行 | ISO-8601時刻`
再開時は `running | resumed | | 時刻` に置き換える。この付箋がメトロノームのIDLE判定と引き継ぎの唯一の窓口。付箋なしの停止は未完扱い。

## 重要: 強制hookは存在しない

LM StudioにはPreToolUse / PostToolUse / Stop相当のhookがない。このeditionのゲートは**ラッパーコマンドそのもの**であり、`vdgg-loop.sh` を経由せず `vdgg_state_*` を直接叩けばゲートを素通りしてしまう——それは契約違反であり、メトロノーム（watch-tick）がその兆候を拾う最後の安全網。同一コマンド反復の即時遮断（tripwire）はhookなしでは実現不能なので、スタック検出とdead-ends.mdで代替している。interventions.md やフリーズコピーの書換え抑止もhookではできない——sha照合による事後検知のみ。証拠ゲート（Step 3→4、Step 4→5）はSKILL.mdと注入された `[Step ...]` ブロックに従って進め。差分はユーザーがレビューすること。
