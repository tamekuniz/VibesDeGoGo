---
name: vdgg
description: "VDGGの主エディション。宿主（Claude Code / ClaudeQwen / Antigravity / pi・Qwen / Codex）上で LM Studio 版系統（ループツール・メトロノーム・顧問業務・TASK_SIZE ゲート）を回す薄いラッパー。ユーザーが `/vdgg` と打つか「VDGG」「VDGG LMStudio」「VDGGVLStudio」と明示したときだけ起動する。hook 強制の原本は VDGG Legacy（`/vibesdegogo`）。"
---

# vdgg

VDGGの主エディション。LM Studio 版系統の手順を、LM Studio 以外の宿主（Claude Code / ClaudeQwen / Antigravity / pi・Qwen / Codex）で回す参照ラッパー。手順本体とゲートは複製しない — エディション契約を Read して従い、状態遷移は `vdgg-loop.sh` 経由にする。

## 解決（Bash / run_command ごとに先頭で）

シェルは呼び出し間で持続しない（Antigravity の `run_command` も同じ）。次のブロックを、ラッパー経由のコマンドを呼ぶ Bash（Antigravity では `run_command`）のたびに先頭へ含める。

```bash
VDGG_REPO="${VDGG_REPO:-$HOME/Project/tamekuniz/VibesDeGoGo}"
[ -d "$VDGG_REPO" ] || { echo "vdgg: VDGG repo が見つからない — VDGG_REPO を設定せよ" >&2; exit 69; }
export VDGG_CODEX_SKILL_DIR="${VDGG_CODEX_SKILL_DIR:-$VDGG_REPO/.agents/skills/vibesdegogo}"
export VDGG_CWD="${VDGG_CWD:-$(git rev-parse --show-toplevel 2>/dev/null || pwd)}"
```

`VDGG_CWD` を設定しないとコアの state dir が `/.codex`（先頭スラッシュ付きの絶対パス）になる。作業リポジトリのルートを必ず渡す。`VDGG_CODEX_SKILL_DIR` はコア既定（`$HOME/.agents/skills/vibesdegogo`）とは別に、このラッパーでは VDGG リポジトリ内を向く — リポジトリの checkout とコアの版を揃えるため。

## 手順

1. `$VDGG_REPO/lmstudio/skills/vibesdegogolmstudio/SKILL.md` を Read して従う。これがエディション契約（ループツール、メトロノーム、stop note、freeze / acceptance / TASK_SIZE ゲート）。
2. 状態遷移はすべて `bash "$VDGG_REPO/lmstudio/skills/vibesdegogolmstudio/scripts/vdgg-loop.sh" <cmd>` 経由（一覧は `--help`）。`vdgg_state_advance` / `vdgg_state_loop` の直呼びはゲート通過保証なしとみなす。
3. セッション開始時に1回だけ:

```bash
source "$VDGG_CODEX_SKILL_DIR/scripts/vdgg-state.sh"
vdgg_state_init --formation "${VDGG_FORMATION:-qwenclaude-local}"
```

state は作業リポジトリの `.codex/` に書かれる。現在地は `vdgg-loop.sh status` で見る。

4. コントロールをユーザーへ返す停止の直前に `tasks/vdgg/{id}/status.md` へ stop note（1行カード）を書く。書式と上書きルールはエディション契約の『運用』節どおり — メトロノームの IDLE 判定がこの付箋に直結する。

## 宿主側の補完（LM Studio にあるものが無い分）

- **plugin 注入が無い**: LM Studio のプラグインは毎 user メッセージへ `[Step ...]` ブロックを前置するが、この宿主には無い。現在 Step の詳細は `vdgg-loop.sh status` と `.codex/` 配の state ファイル直読みで得る。Step 0–9 の定義は宿主側の VDGG スキル（`vibesdegogo` / `vibesdegogo-pi`、無ければ `$VDGG_REPO/skills/vibesdegogo/SKILL.md` の該当 Step 節）を参照する。
- **hook は宿主で強制する**: Claude Code / ClaudeQwen では hook が系統2つ — Legacy セッション（`.claude` state）は vdgg-hook-* が、本フロー（`.codex` state）は `~/.agents` 側の vdgg-hook-* が強制する（settings に配線済み）。Antigravity の vdgg-agy-* hooks・pi の vdgg.mjs 拡張・Codex の vdgg-hook-* も同じ `.codex/` state へ Codex 版の証拠ゲートを overlay する。同一セッションで Legacy の `vdgg_state_init`（.claude 側）を二重に起動しない — 状態機械が分岐する。
- **外部レビュー席での `claude -p` 呼び出し**: 同一リポジトリ内で `claude -p` を外部レビュー席として直接呼ぶ場合は `VDGG_HOOK_BYPASS=1 claude -p --safe-mode ... < prompt.txt`（引数渡しなら `< /dev/null`）を付ける（Stop hook による `[Intentional Stop]` 上書き・MCP/plugin 全起動による遅延・stdin EOF 待ちによるタイムアウトを防ぐ）。

## Formation

既定 formation は `qwenclaude-local`（手順3の init と同じ）。席構成・Step 7 の委譲・TASK_SIZE の粒度指針はエディション契約の「Formation: ClaudeQwen パターン」とループツール節に従う。
