#!/bin/bash
# test-exec-dots.sh — the builtin "dots" seat queues a request, the MCP tools
# list/read/submit it, and only a matching, unexpired answer becomes the artifact.
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
. "$ROOT/tests/lib/assert.sh"
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# The builtin resolves through a Formation without executors/dots.conf.
mkdir -p "$T/config/formations"
printf '4: dots\n7: dots\n' > "$T/config/formations/d.conf"
printf '4: dots high\n' > "$T/config/formations/bad.conf"
for edition in skills .agents/skills; do
    (
        export VDGG_CONFIG_DIR="$T/config"
        . "$ROOT/$edition/vibesdegogo/scripts/vdgg-state.sh"
        vdgg_formation_preflight d >/dev/null || exit 1
        vdgg_formation_preflight bad >/dev/null 2>&1 && exit 2
        exit 0
    )
    assert_exit_code 0 "$?" "$edition: dots is a builtin that takes no model or effort"
done

PYTHONDONTWRITEBYTECODE=1 python3 - "$ROOT" "$T" <<'PY'
import json, os, pathlib, signal, subprocess, sys, time
root, tmp = map(pathlib.Path, sys.argv[1:])
core = root / "core"
env = dict(os.environ, VDGG_DOTS_QUEUE=str(tmp / "queue"), VDGG_DOTS_TIMEOUT="20", VDGG_EXECUTOR_STEP="STEP_4_AI")
source = tmp / "input.md"


def mcp(*requests):
    lines = "".join((r if isinstance(r, str) else json.dumps(r)) + "\n" for r in requests)
    out = subprocess.run([sys.executable, core / "vdgg-exec-dots.py", "mcp"], input=lines, env=env,
                         capture_output=True, text=True, timeout=20)
    assert out.returncode == 0, out.stderr
    return [json.loads(line) for line in out.stdout.splitlines()]


def tool(name, **args):
    result = mcp({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                  "params": {"name": name, "arguments": args}})[0]["result"]
    return result["content"][0]["text"], result["isError"]


def start(name, **extra):
    source.write_text("Plan the change: 計画\n")
    output = tmp / name
    proc = subprocess.Popen([core / "vdgg-exec-dots.sh"], stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                            env=dict(env, VDGG_EXECUTOR_INPUT=str(source), VDGG_EXECUTOR_OUTPUT=str(output), **extra))
    notice = json.loads(proc.stdout.readline())
    return proc, output, notice["request_id"]


# Handshake, tool list, and malformed lines.
replies = mcp({"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {"protocolVersion": "2025-06-18"}},
              {"jsonrpc": "2.0", "method": "notifications/initialized"},
              {"jsonrpc": "2.0", "id": 2, "method": "tools/list"}, "not json", "[]",
              {"jsonrpc": "2.0", "id": 3, "method": "nope"})
assert replies[0]["result"]["protocolVersion"] == "2025-06-18"
tools = {t["name"]: t["annotations"]["readOnlyHint"] for t in replies[1]["result"]["tools"]}
assert tools == {"vdgg_list_requests": True, "vdgg_read_request": True, "vdgg_submit_answer": False}, tools
assert [r["error"]["code"] for r in replies[2:]] == [-32700, -32600, -32601]
assert tool("vdgg_list_requests") == ("[]", False)

# Round trip.
proc, output, rid = start("plan.md")
listed = json.loads(tool("vdgg_list_requests")[0])
assert [r["id"] for r in listed] == [rid] and listed[0]["step"] == "STEP_4_AI"
assert str(tmp) not in json.dumps(listed)  # local paths stay local
request = json.loads(tool("vdgg_read_request", request_id=rid)[0])
assert request["content"] == "Plan the change: 計画\n"
assert tool("vdgg_submit_answer", request_id=rid, sha256="0" * 64, answer="x")[1]
assert tool("vdgg_submit_answer", request_id=rid, sha256=request["sha256"], answer="  \n")[1]
assert tool("vdgg_submit_answer", request_id="../../x", sha256=request["sha256"], answer="x")[1]
assert tool("vdgg_read_request", request_id=["x"])[1]
assert tool("vdgg_read_request", request_id="f" * 32)[1]
assert not output.exists() and proc.poll() is None
assert not tool("vdgg_submit_answer", request_id=rid, sha256=request["sha256"], answer="# 計画\nT1")[1]
assert proc.wait(10) == 0, proc.stderr.read()
assert output.read_text() == "# 計画\nT1\n"
assert tool("vdgg_submit_answer", request_id=rid, sha256=request["sha256"], answer="again")[1]
assert tool("vdgg_list_requests") == ("[]", False)

# The input changed while waiting: the answer is for something else.
proc, output, rid = start("stale.md")
sha = json.loads(tool("vdgg_read_request", request_id=rid)[0])["sha256"]
source.write_text("changed")
assert not tool("vdgg_submit_answer", request_id=rid, sha256=sha, answer="old")[1]
assert proc.wait(10) == 1 and not output.exists()

# Timeout and termination close the request.
proc, output, rid = start("late.md", VDGG_DOTS_TIMEOUT="1")
assert proc.wait(10) == 1 and not output.exists()
assert tool("vdgg_read_request", request_id=rid)[1]
for number in (signal.SIGTERM, signal.SIGHUP):
    proc, output, rid = start("killed.md")
    proc.send_signal(number)
    assert proc.wait(10) == 128 + number and not (tmp / "queue" / rid).exists()
# SIGKILL leaves request.json pending, but nobody is waiting any more.
proc, output, rid = start("killed9.md")
proc.kill(); proc.wait()
assert tool("vdgg_list_requests") == ("[]", False)
# Its PID may be reused by another user's process (PID 1 here), and the next executor cleans it up.
left = tmp / "queue" / rid / "request.json"
left.write_text(json.dumps(dict(json.loads(left.read_text()), pid=1)))
assert tool("vdgg_list_requests") == ("[]", False)
proc, output, rid = start("next.md")
assert [p.name for p in (tmp / "queue").iterdir()] == [rid]
proc.terminate(); proc.wait()

# An editing seat has no output artifact: refuse instead of waiting.
bad = subprocess.run([core / "vdgg-exec-dots.sh"], capture_output=True, text=True,
                     env=dict(env, VDGG_EXECUTOR_INPUT=str(source), VDGG_EXECUTOR_OUTPUT=""))
assert bad.returncode == 64 and "output" in bad.stderr
assert (tmp / "queue").stat().st_mode & 0o077 == 0
assert [p.name for p in (tmp / "queue").iterdir()] == []
PY
assert_exit_code 0 "$?" "queue, MCP tools and answer checks"
echo "exec dots: all checks passed"
