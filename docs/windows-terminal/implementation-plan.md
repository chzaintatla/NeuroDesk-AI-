# Windows Terminal — Implementation

| Phase | Done |
|---|---|
| 1 Audit | see architecture.md |
| 2 Discovery | `terminal.discover` (real executables and versions; pwsh only when present) |
| 3 Sessions | independent shells, folder / variable isolation, one command at a time per session, close, list |
| 4 Execution | marker-based completion with exit code and folder, stdout / stderr, timeout, output cap, waiting-for-input + answer, cancel |
| 5 Elevation | per-command UAC (`-Verb RunAs`) with verified admin flag; no standing elevated session |
| 6 Software | winget: find (known ids + search), details with source checks, install / upgrade / uninstall with before/after verification, Authenticode + SHA256 check of a given installer file |
| 7 System admin | version checks, any read-only command, service status, service start / stop / restart (UAC), process listing through commands |
| 8 Chat | `terminal_chat.py` (sessions, run, cancel, output, input, admin, versions, install / update / uninstall, project dependencies, services) |
| 9 Mobile | through the chat (same messages, confirmations and live progress on the phone); no separate phone terminal screen |
| 10 QA | tests in agent / backend / desktop; see test-report.md |

## Changed files

- Agent: `agent/services/terminal.py` (new), `agent/services/software.py` (new), `agent/main.py` (`POST /terminal/op`).
- Backend: `app/security/command_risk.py` (new), `app/services/terminal_chat.py` (new), `app/api/terminal.py` (new: `/terminal/risk`, `/terminal/audit`),
  `app/api/commands.py` (chat routing), `app/services/dispatch_service.py` (results), `app/security/permission_service.py` (terminal actions),
  `app/tools/registry.py` (tools), tests.
- Desktop: `agent_provider.dart` (`terminal_op` relay), `features/terminal/terminal_screen.dart`, router + sidebar, test.

## Not done

- Official-website discovery through Browser Automation (installs use winget's manifest; the vendor domain check uses the manifest's own links).
- Chocolatey / Scoop adapters; downloading a vendor installer outside winget.
- Standing elevated sessions; PowerShell 7 sessions untested here (not installed on this PC).
- VS Code integrated terminals (not observable from outside VS Code).
- Terminal-specific WebSocket event names: live output uses the existing `task.progress` / execution events.
