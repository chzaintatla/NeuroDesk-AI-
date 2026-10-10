# NeuroDesk AI — final report (phases 1–8, 2026-10-11)

Companion documents: `repository-audit.md`, `architecture-and-data-flow.md`, `ui-issues.md`, `feature-gap-analysis.md`, `implementation-plan.md`, `test-report.md`, `email-setup.md`, `coding-apps.md`.

## 1. Original issues found (phase 1)

| ID | Severity | Issue | Outcome |
|---|---|---|---|
| A1 | Critical | Python agent built PowerShell commands from app names / URLs (command injection) | Fixed (phase 2) |
| A2 | High | No way to read Gmail | Fixed (phase 6): browser-session mode + optional Google sign-in |
| A3 | High | No versioned migrations | Fixed (phase 3): Alembic, revisions 0001–0003 |
| A4 | High | A retried message could run twice | Fixed (phase 3): `client_message_id` |
| A5 | High | Tools / Habits / Run again ran outside the chat | Fixed (phase 4) |
| A6 | Medium | Live events without version / conversation id | Fixed (phase 5) |
| A7 | Medium | No Claude / Antigravity integration | Fixed (phase 7) within what the apps expose |
| A8 | Medium | Permission requests never expired | Fixed (phase 4): 15 minutes |
| P8-1 | High | Sign-in tokens written to server logs (WebSocket `?token=` in Uvicorn lines) | Fixed (phase 8): log redaction |
| P8-2 | Medium | Uploads read whole into memory; files never deleted | Fixed (phase 8): streamed with cap, 7-day retention |

## 2. Components changed

- **Backend** (`neurodesk-backend`, deployed to Render): `app/database/alembic/*`, `migrations.py`, `models.py` (EmailAccount, BrowserEmailSession, EmailSendPolicy, message/permission/conversation columns), `api/commands.py` (idempotency, progress, external permission, timezone), `api/conversations.py`, `api/permissions.py`, `api/email_accounts.py`, `api/files.py`, `services/email_chat.py`, `browser_mail.py`, `email_agent.py`, `gmail_service.py`, `dev_chat.py`, `sweeper.py`, `dispatch_service.py`, `websocket/protocol.py`, `core/log_redaction.py`, `core/config.py`.
- **Python agent** (`neurodesk_agent`): `tools/_ps.py` + safe `application_tool`/`browser_tool`, `services/mail_bridge.py`, `tools/dev_apps.py`, `mcp_approve.py`, `main.py` (`/ext`, `/mail/*`, `/dev/*`), `run_installed_agent.py`.
- **Browser extension** (new, `neurodesk_browser_extension`): MV3 for Chrome/Edge.
- **Desktop app**: chat composer (Enter/Shift+Enter, Stop), Markdown + code copy, min window size, history groups, restore last chat, message ids + retry, reconnect resync, Actions/Habits into chat, Settings → Browser email, `browser_mail` / `dev_app` task types, timezone.
- **Mobile app**: Markdown, run-in-chat for all tool screens, message ids + retry, event dedupe + backoff, 30-day group, saved choice cards, Email accounts screen, timezone.
- **Installer**: ships the extension to `{app}\browser_extension`.

## 3. What was implemented, by status

### Implemented and tested (automated tests against the real code)
- Persistent conversations: create, auto title, rename, search, archive, delete, paging, date groups, restore last chat (both apps), duplicate-safe resend.
- Unified pipeline: every chat, tool screen, habit and "run again" goes through the conversation + permission engine + dispatch; results saved and pushed to both apps.
- Task states incl. `interrupted` (PC dropped mid-task, not re-run) and timeout sweep (2 h); Stop from the composer; Emergency Stop.
- Permission requests expire (15 min); expired ones are refused and never run.
- Versioned WebSocket envelope; client dedupe, backoff, resync on reconnect.
- Browser-session email (server side, agent bridge): discovery with server ids, unverified identities never guessed, per-chat account, switch, local-day ranges, partial-retrieval notice, numbered sources with thread ids and links, reply targeting, confirm-before-send, auto policy limits, unverified send reported, expired / changed session pauses without switching, no cookies stored or returned.
- Coding apps (server + agent with fakes): open app/folder, folder by name with choice, project remembered, Antigravity prompt via its CLI with honest progress, Claude Code run with streamed progress/result/session/changed files, continue, permission relay Allow/Deny/expiry.
- Security: all routes need sign-in except a public list; cross-user access refused for conversations, messages, commands, devices, permission requests, email sessions and policies, files; log redaction; upload path safety; agent refuses web pages; extension bridge refuses non-extension origins and wrong pairing codes.

### Implemented but not verified against the real external service
- NeuroDesk Browser Email extension against real Gmail in Chrome/Edge (selectors of Gmail's web page).
- Google sign-in mode against Google (needs `GOOGLE_CLIENT_ID/SECRET`).
- Antigravity prompt submission and folder opening on this PC (detection verified read-only).
- Claude Code run and its permission-tool reply format (Claude Code not installed here).

### Partially implemented
- Token-by-token streaming (`message.delta`): not implemented; replies arrive whole.
- Antigravity progress: only "files changed since the prompt" + window check.
- Mobile/desktop keyboard focus order and screen-reader labels: not audited.

### Blocked by platform limits
- Antigravity and the Claude desktop app do not expose their permission prompts or a prompt API (Claude desktop) to other programs.
- Windows UAC and other OS security prompts cannot be answered remotely, by design.
- Gmail in a browser profile requires the user to install the extension (Developer mode until published to the Chrome Web Store).

## 4. How to run

```bash
# backend (local)
cd neurodesk-backend && python -m venv .venv && .venv/Scripts/pip install -r requirements.txt
.venv/Scripts/uvicorn app.main:app --reload --port 8000
# migrations run at startup; to run them alone: python -c "from app.database.db import engine; from app.database import migrations; migrations.upgrade(engine)"

# Python agent (local, 127.0.0.1:8002)
cd neurodesk_agent && python -m agent.main

# desktop
cd neurodesk_desktop && flutter run -d windows

# mobile
cd neurodesk_mobile && flutter run

# tests
cd neurodesk-backend && .venv/Scripts/python -m pytest -q
cd neurodesk_agent && python -m pytest -q tests
cd neurodesk_desktop && flutter test
cd neurodesk_mobile && flutter test
```

Environment variables: see `neurodesk-backend/.env.example` (placeholders only). New: `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `GOOGLE_REDIRECT_URI`, `TOKEN_ENCRYPTION_KEY` (all optional).

Database migrations: Alembic revisions in `app/database/alembic/versions` run automatically on every start (idempotent; each step checks before changing). Add a new numbered revision file for every schema change. Live database is at revision 0003.

## 5. Remaining work and known limitations
- Rebuild the installer (`installer/build_installer.ps1`) so installed agents include the email bridge, coding-app adapters and `--mcp-approve`.
- Publish the extension to the Chrome Web Store / Edge Add-ons to avoid Developer mode.
- First real runs: browser email in a profile with Gmail; "open antigravity"; a Claude Code task once installed.
- CORS allows any origin (bearer-token auth, no cookies, so not exploitable as CSRF); narrow it if a web client is added.
- Agent HTTP endpoints accept any local process on the PC (web pages are refused); a per-install shared secret between desktop app and agent would harden this.
- 2900+ deprecation warnings (`datetime.utcnow`, `Query.get`) in tests: harmless now, worth cleaning.
