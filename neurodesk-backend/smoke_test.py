"""
NeuroDesk AI — full REST API smoke test.

Exercises every endpoint group against a locally running backend (port 8001),
automating the OTP email-verification gate by reading users.otp_code directly
from Postgres (SMTP is mocked locally).

Run (from neurodesk-backend, backend already serving):
    venv\\Scripts\\python.exe smoke_test.py
"""
import sys
import time
import requests
from sqlalchemy import text
from app.database.db import engine

BASE = "http://127.0.0.1:8001"
EMAIL = f"smoke_{int(time.time())}@example.com"
PASSWORD = "Password@123"
NAME = "Smoke Tester"

results = []  # (group, name, ok, detail)
token = None
device_id = None
command_id = None
workflow_id = None
notification_id = None


def record(group, name, ok, detail=""):
    results.append((group, name, ok, detail))
    flag = "PASS" if ok else "FAIL"
    print(f"  [{flag}] {group} :: {name}  {detail}")


def auth_headers():
    return {"Authorization": f"Bearer {token}"}


def expect(group, name, resp, codes=(200,)):
    ok = resp.status_code in codes
    detail = f"-> {resp.status_code}"
    if not ok:
        detail += f" body={resp.text[:160]}"
    record(group, name, ok, detail)
    return ok


def get_otp(email):
    with engine.connect() as conn:
        row = conn.execute(
            text("SELECT otp_code FROM users WHERE email = :e"), {"e": email}
        ).first()
        return row[0] if row else None


def main():
    global token, device_id, command_id, workflow_id, notification_id

    print(f"\n=== NeuroDesk AI smoke test ===\nUser: {EMAIL}\n")

    # ---- Health ----
    expect("Health", "GET /", requests.get(f"{BASE}/"))
    expect("Health", "GET /health", requests.get(f"{BASE}/health"))

    # ---- Auth: register -> verify-otp -> login ----
    r = requests.post(f"{BASE}/auth/register",
                      json={"name": NAME, "email": EMAIL, "password": PASSWORD})
    if not expect("Auth", "POST /auth/register", r):
        print("Cannot continue without registration. Aborting.")
        return summarize()

    otp = get_otp(EMAIL)
    record("Auth", "read OTP from DB", otp is not None, f"otp={otp}")
    r = requests.post(f"{BASE}/auth/verify-otp", json={"email": EMAIL, "otp": otp})
    expect("Auth", "POST /auth/verify-otp", r)

    r = requests.post(f"{BASE}/auth/login",
                      data={"username": EMAIL, "password": PASSWORD})
    if expect("Auth", "POST /auth/login", r):
        token = r.json().get("access_token")
    if not token:
        print("No token. Aborting protected tests.")
        return summarize()

    expect("Auth", "GET /auth/profile", requests.get(f"{BASE}/auth/profile", headers=auth_headers()))
    expect("Auth", "PUT /auth/update-profile",
           requests.put(f"{BASE}/auth/update-profile", params={"name": "Smoke Updated"}, headers=auth_headers()))
    expect("Auth", "POST /auth/refresh-token",
           requests.post(f"{BASE}/auth/refresh-token", headers=auth_headers()))

    # ---- Devices ----
    r = requests.post(f"{BASE}/devices/register",
                      json={"device_name": "Smoke Desktop", "os": "Windows"}, headers=auth_headers())
    if expect("Devices", "POST /devices/register", r):
        device_id = r.json().get("id")
    expect("Devices", "GET /devices/", requests.get(f"{BASE}/devices/", headers=auth_headers()))
    if device_id:
        expect("Devices", "GET /devices/{id}", requests.get(f"{BASE}/devices/{device_id}", headers=auth_headers()))
        expect("Devices", "PUT /devices/{id}",
               requests.put(f"{BASE}/devices/{device_id}", json={"status": "online"}, headers=auth_headers()))
    expect("Devices", "GET /devices/status/all", requests.get(f"{BASE}/devices/status/all", headers=auth_headers()))

    # ---- Commands ----
    if device_id:
        r = requests.post(f"{BASE}/commands/send",
                          json={"command": "echo hello", "device_id": device_id}, headers=auth_headers())
        if expect("Commands", "POST /commands/send", r):
            command_id = r.json().get("id")
        expect("Commands", "GET /commands/history", requests.get(f"{BASE}/commands/history", headers=auth_headers()))
        if command_id:
            expect("Commands", "GET /commands/{id}", requests.get(f"{BASE}/commands/{command_id}", headers=auth_headers()))
            expect("Commands", "PUT /commands/{id}/status",
                   requests.put(f"{BASE}/commands/{command_id}/status",
                                json={"status": "completed", "output": "ok", "exit_code": 0}, headers=auth_headers()))

    # ---- Chat / AI (Groq) ----
    r = requests.post(f"{BASE}/chat/generate-automation", json={"prompt": "open notepad"})
    expect("Chat", "POST /chat/generate-automation", r)
    if r.status_code == 200:
        record("Chat", "groq plan shape", isinstance(r.json(), dict) and "command" in r.json(), f"keys={list(r.json())[:4]}")
    r = requests.post(f"{BASE}/chat/groq", json={"input": "Say hi in one word", "model": "llama-3.1-8b-instant"})
    expect("Chat", "POST /chat/groq", r)

    # ---- Automation ----
    if device_id:
        expect("Automation", "desktop/open-app",
               requests.post(f"{BASE}/automation/desktop/open-app", json={"app_name": "notepad", "device_id": device_id}, headers=auth_headers()))
        expect("Automation", "desktop/close-app",
               requests.post(f"{BASE}/automation/desktop/close-app", json={"app_name": "notepad", "device_id": device_id}, headers=auth_headers()))
        expect("Automation", "desktop/mouse-action",
               requests.post(f"{BASE}/automation/desktop/mouse-action", json={"action": "move", "x": 100, "y": 100, "device_id": device_id}, headers=auth_headers()))
        expect("Automation", "desktop/keyboard-action",
               requests.post(f"{BASE}/automation/desktop/keyboard-action", json={"text": "hi", "device_id": device_id}, headers=auth_headers()))
        expect("Automation", "browser/open",
               requests.post(f"{BASE}/automation/browser/open", json={"url": "https://example.com", "device_id": device_id}, headers=auth_headers()))
        expect("Automation", "browser/login",
               requests.post(f"{BASE}/automation/browser/login", json={"url": "https://example.com", "username": "u", "password": "p", "device_id": device_id}, headers=auth_headers()))
        expect("Automation", "browser/fill-form",
               requests.post(f"{BASE}/automation/browser/fill-form", json={"url": "https://example.com", "form_data": {"a": "b"}, "device_id": device_id}, headers=auth_headers()))

    # ---- System ----
    expect("System", "GET /system/cpu", requests.get(f"{BASE}/system/cpu", headers=auth_headers()))
    expect("System", "GET /system/memory", requests.get(f"{BASE}/system/memory", headers=auth_headers()))
    if device_id:
        expect("System", "POST /system/run-command",
               requests.post(f"{BASE}/system/run-command", json={"command": "dir", "device_id": device_id}, headers=auth_headers()))

    # ---- Screen ----
    if device_id:
        expect("Screen", "POST /screen/capture",
               requests.post(f"{BASE}/screen/capture", json={"device_id": device_id}, headers=auth_headers()))
        expect("Screen", "POST /screen/read-text",
               requests.post(f"{BASE}/screen/read-text", json={"image_data": "abc", "device_id": device_id}, headers=auth_headers()))
    expect("Screen", "GET /screen/status", requests.get(f"{BASE}/screen/status", headers=auth_headers()))

    # ---- Memory ----
    expect("Memory", "POST /memory/store",
           requests.post(f"{BASE}/memory/store", json={"content": "remember this", "tags": ["note"]}, headers=auth_headers()))
    expect("Memory", "GET /memory/search",
           requests.get(f"{BASE}/memory/search", params={"query": "remember"}, headers=auth_headers()))

    # ---- Habits ----
    expect("Habits", "POST /habits/",
           requests.post(f"{BASE}/habits/", json={"habit": "open vscode", "frequency": 1}, headers=auth_headers()))
    expect("Habits", "GET /habits/", requests.get(f"{BASE}/habits/", headers=auth_headers()))
    expect("Habits", "GET /habits/summary", requests.get(f"{BASE}/habits/summary", headers=auth_headers()))

    # ---- Notifications ----
    r = requests.get(f"{BASE}/notifications/", headers=auth_headers())
    if expect("Notifications", "GET /notifications/", r) and r.json():
        notification_id = r.json()[0]["id"]
    if notification_id:
        expect("Notifications", "PUT /notifications/read",
               requests.put(f"{BASE}/notifications/read", params={"notification_id": notification_id}, headers=auth_headers()))

    # ---- Workflows ----
    r = requests.post(f"{BASE}/workflows/create",
                      json={"name": "Smoke WF", "description": "test", "device_id": device_id,
                            "steps": [{"action": "echo step1"}, {"action": "echo step2"}]}, headers=auth_headers())
    if expect("Workflows", "POST /workflows/create", r):
        workflow_id = r.json().get("workflow_id")
    if workflow_id:
        expect("Workflows", "POST /workflows/run",
               requests.post(f"{BASE}/workflows/run", params={"workflow_id": workflow_id}, headers=auth_headers()))

    # ---- Email ----
    expect("Email", "POST /email/send",
           requests.post(f"{BASE}/email/send", json={"to_email": "x@y.com", "subject": "hi", "body": "test"}, headers=auth_headers()))
    expect("Email", "GET /email/history", requests.get(f"{BASE}/email/history", headers=auth_headers()))

    # ---- Task executions ----
    expect("Tasks", "GET /task-executions/", requests.get(f"{BASE}/task-executions/", headers=auth_headers()))

    # ---- Agent report ----
    if device_id and command_id:
        expect("Agent", "POST /agent/report",
               requests.post(f"{BASE}/agent/report",
                             json={"device_id": device_id, "command_id": command_id, "status": "completed",
                                   "result": "done", "log": "ok"}, headers=auth_headers()))

    # ---- Cleanup (best effort) ----
    if command_id:
        expect("Cleanup", "DELETE /commands/{id}", requests.delete(f"{BASE}/commands/{command_id}", headers=auth_headers()), codes=(200, 404))
    if device_id:
        expect("Cleanup", "DELETE /devices/{id}", requests.delete(f"{BASE}/devices/{device_id}", headers=auth_headers()), codes=(200, 404))
    expect("Auth", "POST /auth/logout", requests.post(f"{BASE}/auth/logout", headers=auth_headers()))

    summarize()


def summarize():
    total = len(results)
    passed = sum(1 for *_, ok, _ in [(g, n, ok, d) for g, n, ok, d in results])
    passed = sum(1 for _g, _n, ok, _d in results if ok)
    failed = total - passed
    print("\n=== SUMMARY ===")
    print(f"Total: {total}   Passed: {passed}   Failed: {failed}")
    if failed:
        print("\nFailures:")
        for g, n, ok, d in results:
            if not ok:
                print(f"  - {g} :: {n}  {d}")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
