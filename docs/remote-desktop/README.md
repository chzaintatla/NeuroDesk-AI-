# Remote Desktop

The phone shows the PC's real screen (WebRTC H.264 video) and controls it with real mouse and keyboard input, for any program.
The AI works on the same desktop while the user watches, pauses, resumes, stops or takes over.

## How it connects

```
phone (Flutter)  <-- WebRTC video + "control" data channel (DTLS-SRTP, direct or via TURN) -->  agent (Python, on the PC)
phone  <-- wss /ws/remote/{session} (signalling, status, fallback for events) -->  FastAPI  <-- wss -->  agent
phone --POST /api/remote/connect--> server --WS remote_desktop.start--> desktop app --/api/remote/attach + /remote/start--> agent
```

1. The phone calls `POST /api/remote/connect` (signed in, owns a **paired** PC). It gets a one-time session token and a 4-digit code.
2. The server tells the desktop app, which attaches with the PC's pairing credential (a sign-in alone is refused) and hands the PC's
   token to the agent. The agent opens its own socket to the server.
3. **The agent asks the person at the PC** (Yes/No box showing the same code). Nothing is captured or injected before a Yes. No API
   answers that question. Then a banner stays on top of every window; clicking it ends access. If the banner cannot be shown, the
   session is refused or ends.

   **Trusted phones.** After a first Yes the PC also asks "Trust this phone?". On Yes, that phone (the account **plus** a random id
   the phone made for itself and sends in `/connect`; the PC keeps only a hash in `%LOCALAPPDATA%\NeuroDesk\trusted_phones.json`)
   starts next time without the question. The banner, the audit log and the confirmations for risky input stay. Another phone, or the
   same account from another phone, is asked as usual. A trusted phone unused for 30 days is forgotten; Settings > Permissions lists
   and removes them, and unpairing the PC clears the list. Only a Yes on the PC adds to it: `/remote/trusted` can list and remove, never add.
   The id passes through the server (to reach the PC), so a compromised server could replay it for a trusted phone; untrusted phones
   are unaffected.
4. The phone sends a WebRTC offer; the agent answers with H.264 (VP8 fallback). Input goes over the data channel, with the server as fallback.

## Control modes

| Mode | Behaviour |
|---|---|
| Manual | The user drives. AI tasks wait where they are. |
| AI | The AI drives. The user's input is refused until they pause it or switch mode. |
| Collaborative | The AI works; the first touch by the user pauses it (state kept). Resume continues it. |

Pause waits, it does not cancel. Stop cancels what is waiting or running (and the screen-reading loop) without Emergency Stop's lock-out.
Emergency Stop ends the remote session. Mechanism: `agent/remote/control_lock.py` (gate on the agent's endpoints, per-action input lock,
desktop-app gate before each AI task).

## Security

- Authenticated owner only; the PC side needs the pairing credential; sessions are per user and PC; others' sessions look like "not found".
- Tokens are hashed on the server and sent in the first socket message, never in a URL. Sessions expire after 4 h; idle 30 min without an AI task.
- Every event is validated on the server (pydantic, `extra=forbid`) and again on the agent (`agent/remote/security.py`). Unknown events/fields refused.
- The agent only talks to the server over HTTPS (`http` only for localhost).
- Risky input asks the phone user first: Enter or pasting in a terminal, admin tools, payment-looking pages, destructive commands, Shift+Delete,
  deleting in Explorer, locking. It is sent only if the same window is still under it. This is a guard against accidents, not a sandbox.
- Audit log: server `audit_logs` (category `remote_desktop`) and the PC's `%LOCALAPPDATA%\NeuroDesk\logs\remote-audit.log`. Never typed text or pictures.
- Revoking or deleting the PC ends its session. Held keys and buttons are released on every end and when the phone goes quiet.
- Browser-only remote view and Remote Desktop never run together.

## Files

New: `neurodesk_agent/agent/remote/*`, `agent/services/vision_control.py`, `neurodesk-backend/app/{api/remote.py,schemas/remote_schema.py,services/remote_session_service.py}`,
`neurodesk_desktop/lib/features/remote_desktop/*`, `neurodesk_mobile/lib/features/remote_desktop/*`, tests `test_remote_desktop.py` (agent, backend), `remote_desktop_test.dart`.
Changed: agent `main.py`, `desktop_control.py`, `execution_service.py`, `gui_tool.py`, `terminal.py`, `stop_control.py`, `remote_view.py`; backend `main.py`
(also: clients can no longer forge server-only socket messages), `devices.py`, `dispatch_service.py`, `sweeper.py`, `ui_loop.py`, `commands.py`, `screen.py`, `config.py`;
desktop `agent_provider.dart`, `dashboard_shell.dart`, `agent_server_service.dart` (now binds loopback only); mobile `tools_screen.dart`.
Dependencies: agent `av`, `websockets` (aiortc already present). Mobile and desktop: none.

## Deploy

- Run **one** backend worker (sessions are in memory, like the browser remote view). Serve over HTTPS/WSS.
- Behind strict NATs set `TURN_URLS` and `TURN_SHARED_SECRET` (or `TURN_USERNAME`/`TURN_CREDENTIAL`) on the server; STUN alone is the default.
- Optional: `GROQ_VISION_MODEL` lets "use <app> to ..." work in apps without readable controls by sending a picture of that one window to the model.
- Install the new agent requirements and restart the agent; the PC must be signed in and unlocked.

## Gestures

tap = click, double tap = double-click, long press = right-click, hold then drag = drag, one-finger drag = move (touchpad: relative),
two-finger tap = right-click, two-finger vertical swipe = scroll, pinch = zoom the phone's view. Toolbar: mouse/touchpad, keyboard, scroll,
fullscreen, screenshot, AI agent, more (browser, windows, apps, monitors, zoom, drag lock).

## Tested / not tested

Passing: agent `test_remote_desktop.py` (12: validation, confirmations, control lock, approval, input mapping, monitors, Emergency Stop, on a fake OS),
backend `test_remote_desktop.py` (4: auth, pairing, socket, event validation, revoke), mobile `remote_desktop_test.dart` (8: gestures, zoom, keyboard),
existing remote-view suites. Real capture on this PC (Desktop Duplication and the fallback grab) was exercised by hand.

**Not yet tested**: an end-to-end session with a real phone (video decode, touch feel, TURN), real SendInput against other apps,
the Urdu translations of the new strings (they show in English), the macOS and Linux adapters (experimental, written but never run),
and the full backend/Flutter suites after these changes (only the touched areas were rerun).

## Limits

Windows: UAC prompts, lock and sign-in screens cannot be seen or controlled; programs running as administrator cannot be controlled unless the agent does
too; Ctrl+Alt+Del cannot be sent. Linux: X11 only. macOS: main display, per-app windows, needs Screen Recording and Accessibility permission.
Uploading/downloading files through the remote screen works as it would on the PC; there is no separate file transfer in this feature.
