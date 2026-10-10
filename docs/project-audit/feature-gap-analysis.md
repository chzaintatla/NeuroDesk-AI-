# Feature gap analysis

Each row: requirement from the master prompt → what exists → gap → severity.

| # | Requirement | Exists | Gap | Severity |
|---|---|---|---|---|
| 1 | Persistent conversations in PostgreSQL | Yes: create/list/search/rename/archive/delete/paged messages | Date grouping in UI; restore *last open* conversation after restart (mobile only partly) | Medium |
| 2 | No duplicate messages/tasks on retry | No | Add `client_message_id` (unique per user) to messages; return the existing message+task on repeat | High |
| 3 | Versioned migrations | No (create_all + additive ALTER) | Introduce Alembic with a baseline revision matching live schema | High |
| 4 | Context-aware follow-ups | Yes for PC/app/folder via context + device state | Email references and "the other project" not in context | Medium |
| 5 | Unified pipeline for all entry points | Chat yes; Tools/Habits/History re-run use `/commands/send` without conversation | Route all through a conversation | High |
| 6 | Task states incl. awaiting_permission, interrupted | pending/running/completed/failed/cancelled/awaiting | `interrupted` state on reconnect missing | Medium |
| 7 | Step cap, timeouts, loop guard | Agent-side timeouts, planner step limit | Backend-side task timeout sweeper missing | Medium |
| 8 | Versioned WS events with conversation_id | Envelope exists | Add `v`, `conversation_id`, rename/alias event types; dedupe by `message_id` on clients | Medium |
| 9 | Gmail read/search/thread/reply via OAuth | No | Whole feature: OAuth connect, token storage (encrypted), search with local-day boundaries, pagination, summaries with message/thread IDs, threaded reply, verification | High |
| 10 | Email send policies A/B | Sends immediately after permission check | Scoped auto-send policy table (accounts, recipients, max count, expiry) | High |
| 11 | ApplicationRegistry + Claude/Antigravity adapters | Generic open_app; installed app inventory | Detection of exe paths, open-folder via CLI (`antigravity <folder>`, Claude Desktop has no folder CLI), window verification. Prompt submission only via approved UI automation; no official API | Medium |
| 12 | Permission relay from other apps | Our own permission prompts relay to mobile | Detecting third-party app dialogs is not possible reliably; scope limited to UI-automation-observed dialogs | Medium |
| 13 | Permission expiry | No column | Add `expires_at`, refuse expired | Medium |
| 14 | Screenshots as artifacts | Capture exists; images sent as files | Artifact table, owner checks, retention | Medium |
| 15 | Markdown / code blocks in chat | No | Rendering + copy | Medium |
| 16 | Agent command-injection safety | Backend registry validates | Agent tools interpolate into PowerShell (A1) | Critical |
| 17 | Agent tests | None | Add unit tests for execution_service and tools | Medium |

## Blocked or needs the user

- **Gmail OAuth:** needs a Google Cloud project, OAuth client ID/secret, consent screen, and redirect URI. Scope `gmail.readonly` + `gmail.send` (or `gmail.modify`) are restricted scopes; publishing to other users needs Google verification. Testing works with test users.
- **Claude / Antigravity:** no documented public API for driving a prompt inside the desktop apps. Opening a folder is possible via each app's CLI if installed; prompt submission would rely on UI automation and must be marked best-effort.
- **Windows UAC / OS prompts:** cannot be approved remotely by design.
