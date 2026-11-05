"""A tiny MCP server (stdio, JSON-RPC 2.0) with one tool, `approve`, that Claude Code calls for every permission
prompt when it runs with `--permission-prompt-tool mcp__neurodesk__approve`.

The tool asks the NeuroDesk agent on this PC (POST /dev/approval), which creates an approval request for the
user (shown on the phone and the desktop), waits for Allow / Deny, and answers. Anything that goes wrong is a
deny: a request nobody approved never runs.

Run as: python -m agent.mcp_approve   (NEURODESK_RUN_ID tells the agent which run is asking)
"""
import json
import os
import sys

import requests

from agent import agent_key

AGENT = "http://127.0.0.1:8002"
TOOL = {
    "name": "approve",
    "description": "Asks the NeuroDesk user to allow or deny a tool call.",
    "inputSchema": {
        "type": "object",
        "properties": {"tool_name": {"type": "string"}, "input": {"type": "object"}, "tool_use_id": {"type": "string"}},
        "required": ["tool_name"],
    },
}


def decide(args: dict) -> dict:
    tool_input = args.get("input") or {}
    try:
        r = requests.post(f"{AGENT}/dev/approval", json={"run_id": os.environ.get("NEURODESK_RUN_ID", ""), "tool_name": args.get("tool_name", ""),
                                                         "input": tool_input}, timeout=16 * 60,
                          headers={agent_key.HEADER: agent_key.key()})
        decision = r.json() if r.status_code == 200 else {}
    except (requests.RequestException, ValueError):
        decision = {}
    if decision.get("allow"):
        return {"behavior": "allow", "updatedInput": tool_input}
    return {"behavior": "deny", "message": decision.get("message") or "Not approved by the NeuroDesk user."}


def handle(msg: dict):
    method, mid = msg.get("method"), msg.get("id")
    if method == "initialize":
        version = (msg.get("params") or {}).get("protocolVersion") or "2024-11-05"
        return {"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": version, "capabilities": {"tools": {}},
                                                        "serverInfo": {"name": "neurodesk", "version": "1.0.0"}}}
    if method == "tools/list":
        return {"jsonrpc": "2.0", "id": mid, "result": {"tools": [TOOL]}}
    if method == "tools/call":
        params = msg.get("params") or {}
        if params.get("name") != "approve":
            return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32602, "message": "Unknown tool"}}
        result = decide(params.get("arguments") or {})
        return {"jsonrpc": "2.0", "id": mid, "result": {"content": [{"type": "text", "text": json.dumps(result)}]}}
    if method == "ping":
        return {"jsonrpc": "2.0", "id": mid, "result": {}}
    if mid is None:
        return None  # a notification (e.g. notifications/initialized): no answer
    return {"jsonrpc": "2.0", "id": mid, "error": {"code": -32601, "message": "Method not found"}}


def main() -> None:
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            reply = handle(json.loads(line))
        except ValueError:
            continue
        if reply is not None:
            sys.stdout.write(json.dumps(reply) + "\n")
            sys.stdout.flush()


if __name__ == "__main__":
    main()
