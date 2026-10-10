# Implementation plan

Ordered by risk and dependency. Each phase ends with tests run and a commit; backend changes are deployed to Render.

## Phase 1 — Audit and baseline (this document set) ✅

## Phase 2 — UI stabilization + critical safety
1. Fix A1: agent tools pass arguments as separate process arguments / escaped single-quoted PowerShell literals; validate app names and URLs. Add agent unit tests.
2. Chat composer: Enter sends, Shift+Enter newline, double-send guard, stop/cancel running task.
3. Markdown + code blocks with copy in both apps.
4. Clear analyzer lints; desktop minimum window size.

## Phase 3 — Persistent chat and history
1. Introduce Alembic with a baseline matching the live DB; move `migrate.py` columns into revisions.
2. `client_message_id` idempotency on message submit.
3. History grouping (Today/Yesterday/7/30 days/older); restore last open conversation on both apps.
4. Mark tasks `interrupted` when a device drops mid-run; show actual state.

## Phase 4 — Unified agent execution
1. Every entry point (Tools, Habits, History re-run, Compose Email) posts into a conversation (existing or new) and opens it in Chat.
2. Backend task timeout sweeper; permission request `expires_at`.

## Phase 5 — Real-time sync
1. Envelope `v: 1` + `conversation_id`; new event names with old ones kept as aliases for one release.
2. Clients dedupe by `message_id`; refetch authoritative state on reconnect (already partly done).

## Phase 6 — Gmail (needs OAuth client from the user)
OAuth connect/disconnect, encrypted token storage, search by local-day ranges with pagination, summaries citing message/thread IDs, threaded reply, send policies A/B, verification via Sent lookup. Mocked tests.

## Phase 7 — Claude / Antigravity
ApplicationRegistry (detect exe, launch, window check), open-folder via CLI where available, best-effort prompt submission via UI automation, honest capability reporting.

## Phase 8 — Security and verification
Ownership tests for every resource, secret redaction in logs, final test report and limitations.
