# VDGG ステップ別ベストプラクティスガイド

VDGG の Step 0〜10（および 6R）ごとに、**AI が良い判断・高い品質を出すための思考ガイド**をまとめたファイル群です。
[cursor/plugins の pstack](https://github.com/cursor/plugins/tree/main/pstack)（MIT License, v0.15.51）のガイド・原則・スキルを分解し、VDGG のフェーズ構造に合わせて再編成しています。

> `SKILL.md` からは独立した外側ガイドです。毎ターンのコンテキストを圧迫せず、必要なステップだけ参照・活用できます。

## ステップ別インデックス

| ファイル | 対象ステップ / フェーズ | 核となる考え方 |
| :--- | :--- | :--- |
| [02-requirements.md](02-requirements.md) | Step 0〜2 (`declare` / `requirements`) | 目的を自分の言葉で言い換え、完了条件を「検証できる形」で先に決める |
| [03-investigating.md](03-investigating.md) | Step 3 (`investigating`) | コードだけでなく履歴から「なぜ」を追い、grep が拾えない影響範囲を実測する |
| [04-planning.md](04-planning.md) | Step 4 (`planning` / `4R`) | 境界をまたぐ前に設計案を2つ比べ、不要なものを削ってから足す |
| [05-task-selected.md](05-task-selected.md) | Step 5 (`task-selected`) | 1タスク = 1回の検証で証明できる最小単位に切る |
| [06-implementing.md](06-implementing.md) | Step 6 (`implementing`) | 最小の変更で根本原因を直し、不要コメントや余計な防壁を掃除する |
| [06r-reflection.md](06r-reflection.md) | Step 6R (`reflection`) | 同じ失敗を2回したら3回目を書く前に「前提」を1文で書いて検証する |
| [07-testing.md](07-testing.md) | Step 7 (`testing` / `verified`) | 実物の動作で証明し、口だけのレビュー指摘を捨てて再現証拠つきのみ通す |
| [08-progress.md](08-progress.md) | Step 8 (`progress`) | 専門ノイズを省き「何が変わったか」「人間が決めること」だけを短く伝える |
| [09-followup.md](09-followup.md) | Step 9 (`followup` / `audit`) | 異種モデルで判断ログを監査し、繰り返すミスは文書ではなく仕組みで潰す |
| [10-commit.md](10-commit.md) | Step 10 (`commit`) | 小さく並んだコミットに整え、1分で読める PR ブリーフィングを書く |
