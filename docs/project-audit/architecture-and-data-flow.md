# Architecture and data flow

## Runtime topology

```
 Mobile app (Flutter) ──HTTPS──┐                 ┌── PostgreSQL (Render)
                               ├── FastAPI backend ┤
 Desktop app (Flutter) ─HTTPS──┘   (Render)        └── Groq LLM API, Brevo email
        │  ▲                          ▲
        │  └──── WSS /ws/{device_id} ─┤  (desktop + mobile sockets share a device id)
        ▼                             │
 Local agent server in desktop app ───┘
        │  HTTP 127.0.0.1:8002
        ▼
 Python agent (neurodesk_agent): Windows service + interactive session worker
```

## Message → task flow (as implemented)

1. Client calls `POST /conversations/{id}/messages` (mobile/desktop chat) or `POST /commands/send` (tools, history re-run).
2. `commands.plan_and_dispatch` saves the user message, sets a provisional title, and builds context (`context_service`: recent messages, device state, preferences, memories).
3. Planner (`ai_service` / `langchain_agent`) returns one of: answer, clarification, selection (which browser/profile/PC), or tool calls.
4. Tool calls are validated by `tools/registry.py` (`registry.build`) into a plan of steps with a risk level.
5. `security/permission_service.py` decides: run, ask (creates `permission_requests`, sends `permission.request`), or refuse.
6. `dispatch_service` sends `task.execute` to the desktop socket; if offline the task waits as `pending`.
7. Desktop agent server (`agent_server_service.dart`) executes simple steps itself (open_app, keyboard, media, files, powershell) or forwards multi-step plans to the Python agent.
8. Results return as `task.progress` / `task.result`; `orchestrator` records `execution_events`, `task_steps`, writes a result message into the conversation and pushes `chat.message` to both clients.

## Persistence

- Source of truth: PostgreSQL. Conversations, messages, commands (tasks), task_steps, execution_events, permission_requests, device_states, memories, preferences, audit_logs, schedules, notifications.
- Clients keep only UI state; on reconnect both apps refetch the open conversation (`ws.reconnected` handling).

## WebSocket envelope (current)

```json
{"message_id": "msg_…", "type": "task.result", "task_id": "123", "timestamp": "…Z", "payload": {…}}
```
Types: see `app/websocket/protocol.py` `MESSAGE_TYPES`. Missing vs target spec: `v` (schema version), `conversation_id` at top level, `message.delta` streaming, `task.cancelled` / `task.failed` as distinct types.

## Mapping to target interfaces

| Target interface | Existing equivalent | Gap |
|---|---|---|
| ConversationContextManager | `context_service.py` | email references not tracked as context |
| TaskPlanner | `ai_service.py`, `langchain_agent.py` | — |
| TaskOrchestrator | `orchestrator.py`, `dispatch_service.py` | step cap/timeouts partly in agent only |
| ToolRegistry | `tools/registry.py` | no Gmail / editor tools |
| PermissionEngine | `security/permission_service.py` | no expiry, no scoped auto-send policy |
| ApplicationRegistry | `installed_applications`, `system_inventory` tables | no launch/health/window detection layer |
| DesktopStateService | `device_state_service.py` | — |
| AgentConnectionManager | `websocket/manager.py`, `presence_service.py` | — |
| ExecutionVerifier | per-tool result checks in orchestrator | no independent verification step |
| ArtifactService | `api/files.py`, `screen.py` | screenshots not stored with retention policy |
| NotificationService | `notify_service.py` | — |

## WebSocket envelope v1 (Phase 5)

```json
{"v": 1, "message_id": "msg_…", "event_id": "msg_…", "type": "chat.message", "event": "message.created",
 "task_id": "123", "conversation_id": 7, "timestamp": "…Z", "payload": {…}}
```
`type` keeps the original names the shipped apps use; `event` is the contract name (`message.created`, `task.completed` / `task.failed` / `task.cancelled` by result status, `permission.requested`, `permission.resolved`, `desktop.state`, `agent.log`, `task.created`, `task.awaiting_input`, `connection.status`; others unchanged). Clients drop an event whose id they already handled (last 500), reconnect with backoff 2 s → 60 s with jitter, and on reconnect refetch the open conversation and history from the server (the database is the source of truth; socket delivery is never relied on for persistence).
Not implemented: token-by-token `message.delta` streaming (replies are produced whole by the planner).
