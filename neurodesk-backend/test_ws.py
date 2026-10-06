"""
WebSocket smoke test for NeuroDesk AI backend.

Verifies:
  - heartbeat -> heartbeat ack
  - task.result is broadcast back to the same device channel

The socket now requires ?token=<JWT> for a user who owns the device_id (see
app/main.py _authenticate_ws) — get one via POST /auth/login and pass it in.

Run (backend serving on 8001):
    venv\\Scripts\\python.exe test_ws.py <device_id> <jwt_token>
"""
import asyncio
import json
import sys
import websockets


async def main():
    if len(sys.argv) < 3:
        print("Usage: python test_ws.py <device_id> <jwt_token>")
        sys.exit(2)
    device_id, token = sys.argv[1], sys.argv[2]
    uri = f"ws://127.0.0.1:8001/ws/{device_id}?token={token}"

    failures = 0
    async with websockets.connect(uri) as ws:
        # heartbeat -> heartbeat ack
        await ws.send(json.dumps({"type": "heartbeat", "payload": {}}))
        resp = json.loads(await asyncio.wait_for(ws.recv(), timeout=5))
        ok = resp.get("type") == "heartbeat" and resp.get("payload", {}).get("ack") is True
        print(f"[{'PASS' if ok else 'FAIL'}] heartbeat -> ack  got={resp}")
        failures += 0 if ok else 1

        # task.result is broadcast back to this same connection
        await ws.send(json.dumps({
            "type": "task.result",
            "task_id": "99",
            "payload": {"command_id": 99, "status": "completed", "output": "hello"},
        }))
        resp = json.loads(await asyncio.wait_for(ws.recv(), timeout=5))
        ok = resp.get("type") == "task.result" and resp.get("payload", {}).get("command_id") == 99
        print(f"[{'PASS' if ok else 'FAIL'}] task.result broadcast  got={resp}")
        failures += 0 if ok else 1

    print(f"\nWS test: {'ALL PASS' if failures == 0 else str(failures) + ' FAIL'}")
    sys.exit(1 if failures else 0)


if __name__ == "__main__":
    asyncio.run(main())
