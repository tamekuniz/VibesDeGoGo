# Keep-alive SSE relay

CLI コーディングエージェント(codex / claude など)とローカルモデルサーバの間に挟む、依存ゼロの HTTP リレイです。上流(SSE)が沈黙したら `: vdgg-keepalive` コメントを注入し、クライアントのアイドルタイムアウトによる切断を防ぎます。payload は 1 バイトも書き換えないため、OpenAI 互換 / Anthropic 互換を問わずそのまま通せます。

SSE コメントは仕様上すべてのパーサが無視するので、クライアント側の変更は不要です。

## 起動

```sh
UPSTREAM=http://127.0.0.1:1234 PORT=8077 KEEPALIVE_MS=5000 node relay/keepalive-relay.mjs
```

| 変数 | 既定 | 説明 |
|---|---|---|
| `PORT` | 8077 | リレイの待ち受けポート |
| `UPSTREAM` | http://127.0.0.1:1234 | 上流の基底 URL(LM Studio のローカルサーバ等) |
| `KEEPALIVE_MS` | 5000 | 何 ms の沈黙で ping を打つか |
| `RELAY_LOG` | – | `1` でリクエスト毎に stderr ログ |

## 使い方(codex CLI + LM Studio)

LM Studio の Settings → Developer でサーバーを有効にし、その上で:

```sh
UPSTREAM=http://127.0.0.1:1234 node relay/keepalive-relay.mjs
```

codex の `~/.codex/config.toml` のプロバイダ URL をリレイに向ける:

```toml
[model_providers.lmstudio-relayed]
name = "LM Studio via keep-alive relay"
base_url = "http://127.0.0.1:8077/v1"
```

T3 Code は codex/claude CLI を駆動するので、CLI 側をこう設定すれば T3 経由でもそのまま効きます。

## claude CLI のとき

claude CLI は Anthropic Messages API を話すので、リレイだけでは通りません。API 変換プロキシ(mightyCode の `anthropic_proxy.py` など)が既に keep-alive を内蔵していることが多いので、変換層を使う場合はリレイはその上流または下流に直列に噛ませれば足ります(リレイは方言非依存)。

## テスト

```sh
bash tests/test-keepalive-relay.sh
```
