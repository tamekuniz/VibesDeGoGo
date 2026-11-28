# VibesDeGoGo! for LM Studio

LM Studio（Bionic）でVibesDeGoGoのStep 0–9を実行する第4エディション。Codex版のstate/evidence/helperを共有し、プラグイン＋スキルで合成する。

Formation の参考パターンは、実績のある **ClaudeQwen**（`qwenclaude-local`）：Claude Code のバックエンドを Qwen にしたバージョン。primary はローカルモデル（このeditionでは `lmstudio` executor）、**Step 7（レビュー）だけ別モデルへ委譲**する。

## 構成

```text
lmstudio/
  README.md                          ← このファイル
  vdgg-lmstudio.sh                   ← リソース確認 / セットアップ案内
  plugin/                            ← LM Studio プラグイン（state注入）
    manifest.json                    ← plugin 定義（name=vdgg）
    package.json                     ← main=index.js、依存=@lmstudio/sdk
    .gitignore
    index.js                        ← main エクスポート（context.withConfigSchematics / withPromptPreprocessor）
    config.js                        ← 設定スキーマ（enabled トグル）
    preprocess.js                    ← prompt preprocessor（例外を投げない）
    state.js                        ← state 読込/ブロック生成（依存なし・テスト可能）
    steps.json                       ← phase別のStep指示（LM Studio 版）
  skills/
    vibesdegogo-lmstudio/
      SKILL.md                       ← 標準 Agent Skills 形式（Settings → Skills でロード）
```

## 必要条件

- LM Studio（Bionic）。プラグインの Node.js ランタイムはLM Studioが同梱する
- bash、git、jq（state helper用）
- `@lmstudio/sdk` は `lms dev` / `lms dev --install` が自動でインストールする（Node.js の独立インストールは不要）
- Formation を使うなら `~/.config/vdgg/formations/*.conf` と `~/.config/vdgg/executors/*.conf`

## セットアップ

```sh
bash lmstudio/vdgg-lmstudio.sh        # リソース確認 + 案内
cd lmstudio/plugin
lms dev                               # 開発中（ホットリロード）
# または
lms dev --install                     # インストール済みプラグインとして有効化
```

その後、LM Studioの Settings → Skills で `lmstudio/skills/vibesdegogo-lmstudio/SKILL.md` をロードする（`@` から明示的に呼ぶことも可能）。

Formation を使う場合は、ClaudeQwen のパターンに合わせて formation を書く：

```text
# ~/.config/vdgg/formations/lmstudio-local.conf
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

`primary` は起動中の LM Studio モデル（`lmstudio` executor）。Step 7 だけ別モデル（例: `gemma-review`）へ委譲する。軽量化したいときは `[qwen-lite]` のような lightweight swap-in を使う。

## 何ができる / できない

**できる**

- プラグインの prompt preprocessor が、各userメッセージの先頭に `[VibesDeGoGo! state]` ブロック（id/step/phase/loop/task/formation）と現Stepの指示を前置注入する。小さなローカルモデルがターン間で方針を失うのを防ぐ。
- 設定UIで注入の ON/OFF を切れる（per-chat `enabled`）。
- スキルでStep 0–9の手順をエージェントに渡す。
- Formation で席割り当てを行い、primary はローカルモデル、Step 7 は別モデルへ委譲する（ClaudeQwen パターン）。

**できない（重要）**

- LM StudioにはPreToolUse / PostToolUse / Stop相当のhookがない。Step 3→4 / Step 4→5 / Step 6 patch-first / Step 7 review の**証拠ゲートはhookではブロックできない**。このeditionは強制ではなく合成レイヤーであり、ゲートはスキルの手順とユーザーの差分レビューで守ること。
- 同一repo rootでCodex / pi / LM Studio のVDGGを並行実行しない。別worktreeを使う。

## state

- `.codex/.vdgg-active` / `.codex/.vdgg-state-{id}` — Codex / pi と共有。
- `tasks/vdgg/{id}/` — Codex / pi と共有。

## テスト

```sh
bash tests/test-lmstudio-adapter.sh   # node --test tests/lmstudio/*.test.mjs + リソース確認
bash tests/run-all.sh                  # 全体
```
