# Repository audit — NeuroDesk Ai

Audit date: 2026-10-11. Baseline commit: `9b35372` (monorepo), backend deployed from the nested repo `neurodesk-backend` to Render.

## Components

| Component | Path | Stack | Size (approx.) |
|---|---|---|---|
| Backend API | `neurodesk-backend/` | FastAPI, SQLAlchemy, PostgreSQL (Render) | ~9.6k lines Python, 24 routers |
| Python Windows agent | `neurodesk_agent/` | Python, Windows service + session worker | ~1.7k lines |
| Desktop app | `neurodesk_desktop/` | Flutter (Windows), Riverpod, go_router | ~9.8k lines Dart |
| Mobile app | `neurodesk_mobile/` | Flutter (Android), Riverpod | ~14.4k lines Dart |
| Installer | `installer/` | Windows installer scripts | — |

## What exists today

- **Auth:** email + password, OTP verification, password reset (`app/api/auth.py`), JWT bearer tokens.
- **Devices and pairing:** register, QR / code pairing with approve/reject (`app/api/pairing.py`), per-device token hash and revocation.
- **Conversations:** `conversations` + `messages` tables; create, list (paged), search, rename, archive, soft delete, paged messages (`app/api/conversations.py`, `app/services/conversation_service.py`). AI-improved titles.
- **Task pipeline:** `commands` (tasks), `task_steps`, `execution_events`; planner with tool calling (`app/services/ai_service.py`, `app/agents/langchain_agent.py`), a Tool Registry with argument validation (`app/tools/registry.py`), orchestrator (`app/services/orchestrator.py`), dispatch to the PC over WebSocket (`dispatch_service.py`).
- **Context:** `context_service.py`, `device_state_service.py` (last known PC state persisted in `device_states`), `selection_service.py` (browser/profile/PC choice), preferences and memories.
- **Permissions:** permission settings per category, `permission_requests` with pending/allow-once/always/deny, audit log, emergency stop (`agent.stop` / `agent.resume`).
- **Realtime:** one socket per device `/ws/{device_id}` with a common envelope (`app/websocket/protocol.py`), desktop and mobile clients with 20 s ping and reconnect.
- **Email:** outbound only, via Brevo HTTPS or SMTP using server env credentials (`app/services/email_service.py`); `email_logs` history. **No reading of a user's mailbox.**
- **Python agent:** service + interactive session worker split, tools for files, apps, browser, GUI, system, plus a stop control.
- **UI:** both apps fully themed (light/dark), English/Urdu with fixed LTR layout, screen smoke tests.

## Baseline checks (run 2026-10-11)

| Check | Result |
|---|---|
| Backend `pytest` | 58 passed (1198 deprecation warnings) |
| Desktop `flutter analyze` | 0 errors, 43 infos/warnings-level lints |
| Mobile `flutter analyze` | 0 errors, 118 infos/lints |
| Desktop `flutter test` | 139 passed |
| Mobile `flutter test` (screen tests) | 139 passed |
| Python agent tests | none exist |

## Findings summary

Detailed list with severity, root cause, fix and status in `feature-gap-analysis.md` and `ui-issues.md`. Highest items:

| ID | Severity | Finding |
|---|---|---|
| A1 | Critical (**Fixed Phase 2**: values passed as single-quoted literals via `agent/tools/_ps.py`, non-web URLs refused, tests in `neurodesk_agent/tests`) | Python agent tools build PowerShell strings by f-string interpolation of `target` (`agent/tools/application_tool.py:19-48`, `browser_tool.py:20-48`). A name containing `"` or `;` can inject commands. Backend registry validates most inputs, but the agent must not trust it. |
| A2 | High | No Gmail read access at all; "read/summarise yesterday's email" cannot work. Agent `email_tool.summarize_recent` is a stub returning a note. |
| A3 | High (**Fixed Phase 3**: Alembic under `app/database/alembic`, run at startup) | Schema changes rely on `create_all()` plus a hand-rolled `ALTER TABLE ADD COLUMN` list (`app/database/migrate.py`); no versioned migrations (Alembic). |
| A4 | High (**Fixed Phase 3**: `client_message_id`) | No idempotency key on message submission (`POST /conversations/{id}/messages`); a retry after a network drop can create a second task. |
| A5 | High (**Fixed Phase 4**) | Mobile Tools screens (`compose`, quick actions, habits run) send `/commands/send` without a conversation, so their tasks never appear in chat history. |
| A6 | Medium (**Fixed Phase 5**: `v`, `event_id`, `event`, `conversation_id`) | WebSocket envelope has no schema version or conversation ID; event names differ from the target set (`task.result` vs `task.completed`, `permission.request` vs `permission.requested`). |
| A7 | Medium | No Claude / Antigravity application adapter; only generic `open_app`. |
| A8 | Medium (**Fixed Phase 4**: 15 min expiry) | Permission requests have no expiry column. |
| A9 | Low | Integer primary keys (not UUIDs) for conversations/messages; acceptable, but client-generated IDs are needed for dedupe (covered by A4). |
| A10 | Low | 1198 `datetime.utcnow()` / SQLAlchemy deprecation warnings in tests. |
