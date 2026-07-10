"""
WebSocket smoke test for NeuroDesk AI backend.

Verifies:
  - ping -> pong
  - command_result event is broadcast back to the same device channel

Run (backend serving on 8001):
    venv\\Scripts\\python.exe test_ws.py
"""
import asyncio
import json
import sys
import websockets

URI = "ws://127.0.0.1:8001/ws/1"


async def main():
    failures = 0
    async with websockets.connect(URI) as ws:
        # ping -> pong
        await ws.send(json.dumps({"event": "ping"}))
        resp = json.loads(await asyncio.wait_for(ws.recv(), timeout=5))
        ok = resp.get("event") == "pong"
        print(f"[{'PASS' if ok else 'FAIL'}] ping -> pong  got={resp}")
        failures += 0 if ok else 1

        # command_result is broadcast back to this same connection
        await ws.send(json.dumps({
            "event": "command_result", "command_id": 99,
            "status": "completed", "output": "hello"
        }))
        resp = json.loads(await asyncio.wait_for(ws.recv(), timeout=5))
        ok = resp.get("event") == "command_result" and resp.get("command_id") == 99
        print(f"[{'PASS' if ok else 'FAIL'}] command_result broadcast  got={resp}")
        failures += 0 if ok else 1

    print(f"\nWS test: {'ALL PASS' if failures == 0 else str(failures) + ' FAIL'}")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    asyncio.run(main())
