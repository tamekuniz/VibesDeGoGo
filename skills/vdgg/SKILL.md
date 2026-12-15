---
name: vdgg
description: "VDGGの主エディション。宿主（Claude Code / ClaudeQwen / Antigravity / pi・Qwen / Codex）上で LM Studio 版系統（ループツール・メトロノーム・顧問業務・TASK_SIZE ゲート）を回す薄いラッパー。ユーザーが `/vdgg` と打つか「VDGG」「VDGG LMStudio」「VDGGVLStudio」と明示したときだけ起動する。hook 強制の原本は VDGG Legacy（`/vibesdegogo`）。"
---

# vdgg

LM Studio 版系統の契約を他宿主（Claude Code / ClaudeQwen / Antigravity / pi・Qwen / Codex）で回す参照ラッパー。手順本体は複製せず、エディション契約を Read して従う。

## 解決（Bash / run_command ごとに先頭で）

シェルは呼び出し間で持続しないため、ラッパー系コマンドを呼ぶたびに先頭へ含める:

```bash
VDGG_REPO="${VDGG_REPO:-$HOME/Project/tamekuniz/VibesDeGoGo}"
[ -d "$VDGG_REPO" ] || { echo "vdgg: VDGG repo が見つからない — VDGG_REPO を設定せよ" >&2; exit 69; }
export VDGG_CODEX_SKILL_DIR="${VDGG_CODEX_SKILL_DIR:-$VDGG_REPO/.agents/skills/vibesdegogo}"
export VDGG_CWD="${VDGG_CWD:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
```

## 手順

1. `$VDGG_REPO/lmstudio/skills/vibesdegogolmstudio/SKILL.md` を Read して従う（ループツール・メトロノーム・stop note・各種ゲート・Formation）。
2. 状態遷移はすべて `bash "$VDGG_REPO/lmstudio/skills/vibesdegogolmstudio/scripts/vdgg-loop.sh" <cmd>` 経由（`--help` で一覧）。`vdgg_state_advance` / `vdgg_state_loop` の直呼び禁止。
3. 開始時に1回だけ state を初期化（`.codex/` に記録、現在地は `vdgg-loop.sh status`）:
   ```bash
   source "$VDGG_CODEX_SKILL_DIR/scripts/vdgg-state.sh"
   if [ -n "${VDGG_FORMATION:-}" ]; then
     vdgg_state_init --formation "$VDGG_FORMATION"
   else
     vdgg_state_init
   fi
   ```
   ユーザーが `primary=<席,席…>`（例: `/vdgg primary=7,6R,MAGI-C`）と指定したら、`export VDGG_PRIMARY="<席,席…>"` を Step 0 の preflight / resolve と上の初期化の前に置く。その席は Formation の割り当てに関係なく今のセッションが担当し、初期化の時点で固定される。席名は Formation ファイルと同じ（`*` は不可）。
4. ユーザーへ制御を返す停止直前に `tasks/vdgg/{id}/status.md` へ stop note（1行カード）を書く（書式はエディション契約の「運用」節）。

## 宿主側の補完・運用

- **Step 詳細の参照**: LM Studio の `[Step ...]` 自動注入がない宿主では、`vdgg-loop.sh status` と宿主側 VDGG スキル（`vibesdegogo` / `vibesdegogo-pi`、無ければ `$VDGG_REPO/skills/vibesdegogo/SKILL.md` の該当 Step 節）を参照する。
- **hook と二重起動防止**: `.codex/` state は宿主側の hooks（`vdgg-hook-*` / `vdgg-agy-*` / `vdgg.mjs`）が強制する。同一セッションで Legacy（`.claude` 側）の `vdgg_state_init` を併用しない。
- **テスト実行の使い分け**: 数秒（1〜5秒）で終わる単発テストはメインで直接実行し、重い全体テストや Step 7 acceptance はサブエージェントへ委譲して簡潔な結果サマリーだけ受け取る。
- **外部レビュー席の `claude -p`**: 同一リポジトリ内で直接呼ぶ場合は `VDGG_HOOK_BYPASS=1 claude -p --safe-mode ... < prompt.txt`（引数渡しなら `< /dev/null`）を付ける（Stop hook 干渉・plugin 全起動遅延・stdin EOF 待ちを防ぐ）。
