# Windows Terminal — Test Report (2026-10-12)

## Suites

| Suite | Result |
|---|---|
| Agent `pytest` | **85 passed, 2 skipped** — `test_terminal.py` 13, real PowerShell / cmd processes on this PC |
| Backend `pytest` | **214 passed** — `test_command_risk.py` 27, `test_terminal_chat.py` 15 (PC simulated), registry `terminal.run` |
| Desktop `flutter test` | **165 passed** — `terminal_screen_test.dart` 3 (pretend agent) |
| `flutter analyze` desktop | no issues |
| Agent over HTTP (`/terminal/op`, as the desktop calls it) | `run_once cmd "ver & where git"` → exit 0 with real output; `sw_find anydesk` → AnyDesk.AnyDesk 9.8.1, vendor domain ✓ |

## Section 22 tests

Legend: **Real** = executed on this Windows PC · **Simulated PC** = chat / server logic with the agent's answers
simulated · **Not executed**.

| Test | Result |
|---|---|
| Discover PowerShell / PowerShell 7 / CMD; missing pwsh | Real (pwsh not installed here → reported as not installed) |
| Several independent sessions, correct session, folder isolation | Real (PowerShell in one folder, cmd in another, variables kept per session) + Simulated PC + desktop widget |
| stdout / stderr / exit codes | Real (`Write-Error` → stderr "boom", `exit 3`; cmd 9009 "not recognized") |
| Live output | Implemented (progress posts every 2 s); **not observed end-to-end** |
| Waiting for input + answer | Real (`set /p` detected, answered, value read back) |
| Cancel the correct process | Real (ping ended, session alive, other session untouched) |
| Timeout | Real (`Start-Sleep 30` with 5 s timeout → timed_out) |
| Session recovery after restart | Not supported (sessions end with the agent); reported to the user |
| Elevation: detect, request, UAC approve / deny, verified level | Implemented; **not executed** (needs a person at the UAC prompt). Denial / verified-admin handling: Simulated PC |
| No silent escalation | Simulated PC (admin only on "as administrator" + yes) |
| Already installed / trusted source / failure / verification | Real winget lookups (show, list, search) + unit tests on recorded output; **no real install executed** |
| Checksum / signature | winget enforces the SHA256; `validate_installer` implemented, **not executed** on a real file |
| Untrusted (http) installer refused | Unit |
| Shell injection / bad ids / bad service names | Unit (package id, service name, shell type validated) |
| Dangerous command confirmation, blocked commands | Unit (27 cases) + Simulated PC + desktop widget |
| Cross-user access | existing ownership checks on tasks / devices (not terminal-specific test) |
| Excessive output | 2 MB cap implemented; **not executed** with a huge output |

## Definition of done (section 24)

| Workflow | Status |
|---|---|
| A Normal command | Implemented and tested (Real agent + Simulated PC); end-to-end through the phone **not yet run** (the desktop app needs a hot restart for the `terminal_op` relay) |
| B Multiple terminals | Implemented and tested (Real) |
| C Install AnyDesk | Implemented; source checks executed for real; **the install itself not executed** |
| D Administrator command | Implemented; **not executed** (UAC needs a person) |
| E Development environment | Implemented (inspects the project's files, proposes commands, runs after "yes"); tested with Simulated PC |
| F Mobile control | Through the chat; Simulated PC; not run on a phone |
| G Failure recovery | Failed install reported with reason, not retried, confirmation used up (Simulated PC); interrupted install → "Unknown" status |
