# OpenAI dots as a VDGG seat

`dots` is a builtin Formation value. A dot can plan (`4`), write the patch (`6`)
or review (`7`). It takes no model or effort tokens.

```text
4: dots
7: dots
```

Dots have no API that a script can call. The executor therefore puts the input
in a local queue and waits. The dot reads the request and submits the answer
through three MCP tools:

| Tool | Effect |
| --- | --- |
| `vdgg_list_requests` | Lists the requests VDGG is waiting on |
| `vdgg_read_request` | Returns one request's content and sha256 |
| `vdgg_submit_answer` | Delivers the answer, once per request |

## Setup

You need a dot, a Platform API key with Tunnels Read + Use, and
[tunnel-client](https://github.com/openai/tunnel-client/releases/latest).

1. Create a tunnel in [Platform tunnel settings](https://platform.openai.com/settings/organization/tunnels)
   and associate it with the ChatGPT workspace your dot belongs to.
2. Create a profile that starts this repository's MCP server:

   ```bash
   tunnel-client init --sample sample_mcp_stdio_local --profile vdgg-dots \
     --tunnel-id tunnel_... \
     --mcp-command "python3 /absolute/path/to/VibesDeGoGo/core/vdgg-exec-dots.py mcp"
   ```

3. Set `CONTROL_PLANE_API_KEY` and keep `tunnel-client run --profile vdgg-dots` running.
4. At <https://chatgpt.com/plugins>, choose **Add custom MCP server**, select
   the tunnel, and set authentication to none.

VibesDeGoGoGo's `mcp/server.py` already includes these tools. If you use it, you
do not need a second tunnel.

## Running a seat

1. Start `vdgg_executor_run` as a background command. It prints one JSON line
   with the `request_id` and then waits.
2. Send the dot the message from that line at <https://chatgpt.com/dots>. VDGG
   does not wake the dot by itself.
3. When the command exits 0, validate the artifact as for any other executor.

The wait is 1800 seconds; set `VDGG_DOTS_TIMEOUT` (1 to 7200) to change it. A
timeout, a changed input or an empty answer fails the seat, and VDGG does not
fall back to the host model.

## What leaves the machine

The complete input file is sent to OpenAI, and nothing else. The dot cannot open
local paths, so put the diff and the requirements in the input itself, and keep
secrets out of it. Requests are removed from `~/.local/state/vdgg/dots` when the
executor exits; the next run removes what a killed executor left behind.
