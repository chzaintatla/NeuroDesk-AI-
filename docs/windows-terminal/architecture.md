# Windows Terminal — Architecture

## Audit (before this work)

| Existed | Gap |
|---|---|
| `terminal.execute` registry tool: one PowerShell command per task, run by the desktop app (`Process.run powershell`), output captured at the end | no sessions, no cmd / PowerShell 7, no live output, no per-command cancel, no input to a waiting program |
| `project.run` (run / build / install / test detected per project), `terminal.open` (visible window) | dependency installs not inspected first |
| a regex of destructive commands → "critical" | no graded risk; "always allow terminal" covered everything |
| Session Worker (8003) for GUI input; agent runs in the user's session (launcher.py) | no administrator path at all |
| `winget list` text as the app list | no install / verify / uninstall flow |

## Now

```
chat (phone or desktop) ─► terminal_chat.py ─► command_risk.analyze ─► (high / critical: confirm in chat) ─►
   dispatch: plan {agent_type "terminal_op", tool "terminal", action read|run|execute|install|uninstall|service|elevate|session|list}
   ─► PermissionEngine (category terminal) ─► WebSocket ─► desktop agent_provider._runTerminalOp
   ─► POST 127.0.0.1:8002/terminal/op ─► agent/services/terminal.py | software.py
        live output: POST /commands/{id}/progress (newest lines, at most every 2 s) → task.progress to both apps
   ─► result JSON ─► PUT /commands/{id}/status ─► finish_in_conversation ─► terminal_chat.on_result (chat message)
desktop Terminal screen ─► POST /terminal/risk (same rules) ─► /terminal/op directly ─► POST /terminal/audit
```

| Component (prompt name) | Where |
|---|---|
| TerminalDiscoveryService | `terminal.discover()` — powershell.exe (System32), pwsh (PATH / Program Files\PowerShell\7), cmd.exe; version from the shell; VS Code terminals reported unsupported |
| TerminalSessionManager | `terminal.Session` — one shell process per session with its own pipes, folder and variables; max 8; ids are random |
| WindowsCommandExecutionService | `Session.run / execute / run_once` — stdin + end marker on the same line (exit code + folder); stdout / stderr separate; timeout; 2 MB output cap |
| TerminalProcessMonitor | `Session._watch` — timeout, waiting-for-input detection (prompt text + 3 s quiet), `send_input` |
| Cancellation | `Session.cancel` — ends the session's child processes (never its console host); if the shell itself is busy, the session is closed and that is said |
| ElevationManager | `terminal.run_elevated` — `Start-Process -Verb RunAs` → Windows UAC on the PC; the elevated process records `IsInRole(Administrator)`; declined → `elevation_denied`, not run |
| SoftwareInstallationManager | `software.py` — winget find / show / list / install / upgrade / uninstall, source checks, before/after verification |
| Windows services | `software.service_status / service_action` (start / stop / restart via the UAC path, state read back) |
| CommandRiskAnalyzer | `app/security/command_risk.py` |
| Chat | `app/services/terminal_chat.py`; tools in `app/tools/registry.py` (`terminal.run`, `terminal.discover`, `terminal.list_sessions`, `software.find`, `software.check_installed`, `windows_service.get_status`, `system.get_installed_software`) |
| Desktop UI | `neurodesk_desktop/lib/features/terminal/terminal_screen.dart` (sidebar "Terminal") |

Sessions live in the agent process: if the agent restarts, they are gone (the chat says "not open … NeuroDesk
restarted" and keeps the history of what ran). Task history and outputs are the normal `commands` / task execution
rows in PostgreSQL; no new tables were needed.
