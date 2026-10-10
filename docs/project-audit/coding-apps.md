# AI coding apps: Antigravity, Claude, Claude Code

Implemented in `neurodesk_agent/agent/tools/dev_apps.py` (ApplicationRegistry + adapters), `agent/mcp_approve.py` (permission relay), `neurodesk-backend/app/services/dev_chat.py` (chat), desktop `agent_provider.dart` (`agent_type: dev_app`).

| Capability | Antigravity | Claude (desktop app) | Claude Code (CLI) |
|---|---|---|---|
| Detect | `%LOCALAPPDATA%\Programs\Antigravity IDE` | Store app id via `Get-StartApps` | `claude` on PATH / `~/.local/bin` / npm |
| Open app | exe, window checked | `shell:AppsFolder\<app id>`, window checked | — (runs per task) |
| Open folder | its CLI `<folder>`, verified by window title | only via `claude --desktop` (needs Claude Code ≥ 2.1.285) | same |
| Run a prompt | its CLI `chat -m agent -r "<prompt>"` in the folder | **not possible** (no interface) | `claude -p … --output-format stream-json` |
| Progress | **not reported**; "what changed?" lists files modified since the prompt | — | each tool use streamed to the chat |
| Permission prompts to phone | **not possible** (not exposed) | — | `--permission-prompt-tool mcp__neurodesk__approve` → Allow/Deny on phone/desktop, 15 min, no answer = deny |
| Continue | sends "Continue the task." | — | `-r <session_id>` |
| Result | submitted + window check | — | final text, changed files, denied tools, turns, cost |

Every step is a normal NeuroDesk task: permission engine (opening = applications; running an AI agent on code = terminal, asked by default), queue, Emergency Stop (Claude Code process is registered and killed), saved in the chat.

Detected on this PC (2026-10-11, read-only): Antigravity IDE 1.107.0 with CLI; Claude desktop `Claude_pzs8sxrjxfjjc!Claude`; Claude Code not installed.

Not verified: no real Antigravity prompt or Claude Code run was started here (it would act on the user's desktop/projects). The permission-tool reply format (`{"behavior": "allow", "updatedInput": …}` / `{"behavior": "deny", "message": …}`) follows the Agent SDK convention; the CLI reference documents the flag but not the reply shape, so check it on first real use. Windows UAC prompts can never be relayed.
