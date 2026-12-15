#!/usr/bin/env python3
"""OpenAI dots executor: a local request queue plus the MCP tools a dot answers it with.

(no argument)  executor mode: queue VDGG_EXECUTOR_INPUT, wait, write VDGG_EXECUTOR_OUTPUT.
mcp            stdio MCP server exposing TOOLS. Other servers may import TOOLS and call_tool.

Dots have no API that a script can call, so the dot pulls requests instead. Only the
input snapshot leaves this machine; no tool takes a path or a command.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import sys
import time
import uuid

PROTOCOLS = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")
REQUEST_ID = re.compile(r"[0-9a-f]{32}")
MAX_ANSWER = 1_000_000


def _tool(name, title, description, properties, read_only):
    return {"name": name, "title": title, "description": description,
            "inputSchema": {"type": "object", "properties": properties, "required": list(properties),
                            "additionalProperties": False},
            "annotations": {"readOnlyHint": read_only, "destructiveHint": False, "openWorldHint": False}}


_ID = {"type": "string", "description": "Request ID from vdgg_list_requests."}
TOOLS = [
    _tool("vdgg_list_requests", "List VDGG requests",
          "List planning, coding and review requests that VDGG is waiting on. Read-only.", {}, True),
    _tool("vdgg_read_request", "Read a VDGG request",
          "Read one request: its full content and the sha256 needed to answer it. Read-only.",
          {"request_id": _ID}, True),
    _tool("vdgg_submit_answer", "Submit a VDGG answer",
          "Submit the complete answer to one request, in the format the request asks for. "
          "Each request accepts one answer. VDGG's host agent checks it before using it.",
          {"request_id": _ID, "sha256": {"type": "string", "description": "sha256 from vdgg_read_request."},
           "answer": {"type": "string", "description": "The complete answer text."}}, False),
]


def queue_dir():
    return Path(os.environ.get("VDGG_DOTS_QUEUE") or Path.home() / ".local/state/vdgg/dots")


def publish(path, value):
    """Write JSON atomically and never replace an existing file."""
    temporary = path.parent / (uuid.uuid4().hex + ".tmp")
    try:
        temporary.write_text(json.dumps(value, ensure_ascii=False), encoding="utf-8")
        os.link(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def is_waiting(request):
    """Whether the executor that queued this request still runs."""
    try:
        os.kill(request["pid"], 0)
    except OSError:  # gone, or the PID now belongs to another user
        return False
    return True


def is_open(job, request):
    return not (job / "answer.json").exists() and time.time() < request["expires"] and is_waiting(request)


def requests():
    """Yield (job directory, request). A request can disappear while we look."""
    for path in sorted(queue_dir().glob("*/request.json")):
        try:
            yield path.parent, json.loads(path.read_text(encoding="utf-8"))
        except FileNotFoundError:
            continue


def open_request(request_id):
    if not (isinstance(request_id, str) and REQUEST_ID.fullmatch(request_id)):
        raise ValueError("Invalid request_id. Call vdgg_list_requests.")
    job = queue_dir() / request_id
    if not (job / "request.json").is_file():
        raise ValueError("Request not found. It may be finished or cancelled.")
    request = json.loads((job / "request.json").read_text(encoding="utf-8"))
    if not is_open(job, request):
        raise ValueError("Request is already answered, expired or cancelled.")
    return job, request


def call_tool(name, args):
    """Run one tool. Returns (text, is_error)."""
    try:
        if name == "vdgg_list_requests":
            found = []
            for job, request in requests():
                if is_open(job, request):
                    found.append({"id": request["id"], "step": request["step"],
                                  "expires_in_seconds": int(request["expires"] - time.time())})
            return json.dumps(found), False
        job, request = open_request(args.get("request_id"))
        if name == "vdgg_read_request":
            return json.dumps({k: request[k] for k in ("id", "step", "sha256", "content")}, ensure_ascii=False), False
        answer = args.get("answer")
        if args.get("sha256") != request["sha256"]:
            raise ValueError("sha256 does not match this request. Read the request again.")
        if not isinstance(answer, str) or not answer.strip():
            raise ValueError("The answer is empty.")
        if len(answer) > MAX_ANSWER:
            raise ValueError(f"The answer is longer than {MAX_ANSWER} characters.")
        publish(job / "answer.json", {"answer": answer})
        return "Answer delivered to VDGG.", False
    except FileExistsError:
        return "Request is already answered.", True
    except ValueError as error:
        return str(error), True


def execute():
    source = Path(os.environ.get("VDGG_EXECUTOR_INPUT", ""))
    output = os.environ.get("VDGG_EXECUTOR_OUTPUT", "")
    if not source.is_file():
        print("vdgg-exec-dots: input is missing", file=sys.stderr)
        return 64
    if not output:
        print("vdgg-exec-dots: an output file is required; a dot cannot edit this machine's files", file=sys.stderr)
        return 64
    timeout = int(os.environ.get("VDGG_DOTS_TIMEOUT") or 1800)
    if not 1 <= timeout <= 7200:
        raise ValueError("VDGG_DOTS_TIMEOUT must be 1..7200 seconds")
    data = source.read_bytes()
    queue = queue_dir()
    queue.mkdir(parents=True, exist_ok=True, mode=0o700)
    for job, request in requests():  # left behind by a killed executor
        if not is_waiting(request):
            shutil.rmtree(job, ignore_errors=True)
    job = queue / uuid.uuid4().hex
    job.mkdir(mode=0o700)
    for number in (signal.SIGTERM, signal.SIGHUP):
        signal.signal(number, lambda received, _: sys.exit(128 + received))
    expires = time.time() + timeout
    try:
        publish(job / "request.json", {
            "id": job.name, "step": os.environ.get("VDGG_EXECUTOR_STEP", ""), "pid": os.getpid(), "expires": expires,
            "sha256": hashlib.sha256(data).hexdigest(), "content": data.decode("utf-8")})
        print(json.dumps({"request_id": job.name, "next": "Host: send the dot this message at https://chatgpt.com/dots "
                          f"- VDGG request {job.name} is waiting. Use vdgg_read_request, then vdgg_submit_answer."}),
              flush=True)
        while time.time() < expires:
            if (job / "answer.json").exists():
                if source.read_bytes() != data:
                    raise ValueError("the input changed while waiting for the dot")
                answer = json.loads((job / "answer.json").read_text(encoding="utf-8"))["answer"]
                with open(output, "x", encoding="utf-8") as stream:
                    stream.write(answer.rstrip("\n") + "\n")
                return 0
            time.sleep(0.2)
        raise ValueError(f"no answer from the dot within {timeout} seconds")
    finally:
        shutil.rmtree(job, ignore_errors=True)  # inputs can hold whole diffs; do not keep copies


def respond(line):
    """Return the JSON-RPC reply for one input line, or None for a notification."""
    def error(code, message, request_id=None):
        return {"jsonrpc": "2.0", "id": request_id, "error": {"code": code, "message": message}}
    try:
        message = json.loads(line)
    except ValueError:
        return error(-32700, "Parse error")
    if not isinstance(message, dict) or not isinstance(message.get("params", {}), dict):
        return error(-32600, "Invalid Request")
    if "id" not in message:
        return None
    method, params = message.get("method"), message.get("params", {})
    if method == "initialize":
        asked = params.get("protocolVersion")
        result = {"protocolVersion": asked if asked in PROTOCOLS else PROTOCOLS[0], "capabilities": {"tools": {}},
                  "serverInfo": {"name": "vdgg-dots", "version": "1"}}
    elif method == "ping":
        result = {}
    elif method == "tools/list":
        result = {"tools": TOOLS}
    elif method == "tools/call":
        args = params.get("arguments") or {}
        if params.get("name") not in [tool["name"] for tool in TOOLS] or not isinstance(args, dict):
            return error(-32602, "Unknown tool or invalid arguments", message["id"])
        try:
            text, is_error = call_tool(params["name"], args)
        except Exception as problem:  # keep serving; details stay in the local log
            print(f"vdgg-dots: {problem!r}", file=sys.stderr)
            text, is_error = "Internal error.", True
        result = {"content": [{"type": "text", "text": text}], "isError": is_error}
    else:
        return error(-32601, "Method not found", message["id"])
    return {"jsonrpc": "2.0", "id": message["id"], "result": result}


def main():
    if sys.argv[1:] == ["mcp"]:
        for line in sys.stdin:
            reply = respond(line) if line.strip() else None
            if reply is not None:
                print(json.dumps(reply), flush=True)
        return 0
    try:
        return execute()
    except (OSError, ValueError) as problem:
        print(f"vdgg-exec-dots: {problem}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
