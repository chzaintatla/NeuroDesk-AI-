# Applications — Test Report (2026-10-12)

## Suites

| Suite | Result |
|---|---|
| Agent `pytest` | **72 passed, 2 skipped** — `test_app_inventory.py` 10 (9 + the live Notepad test, run with `NEURODESK_LIVE=1`: passed); the skipped ones are the live browser search and the live Notepad test in the default run |
| Backend `pytest` | **171 passed** — `test_applications.py` 17 (the PC is simulated: the test answers each app step with the agent's JSON) |
| Mobile `flutter test` | **246 passed** — 7 Applications screen tests |
| Desktop `flutter test` | **162 passed** |
| `flutter analyze` mobile + desktop | no issues |

## Real Windows checks on this PC (executed)

| Check | Result |
|---|---|
| Installed discovery | 153 apps (Start 155, registry 39) in 2.5 s; Android Studio 2026.1, Antigravity 2.5.5, VS Code, Notepad (Store) … ; the old winget header rows gone |
| Running discovery | Claude, Android Studio, Antigravity, File Explorer, Firefox, NeuroDesk AI, VS Code — each window separate, matched to installed apps where possible |
| Store app matched to its running window | Notepad (`WindowsApps\Microsoft.WindowsNotepad_…`) — fixed during testing (first attempt could not match) |
| Launch Notepad, verified by its new window | passed |
| Minimize → restore → maximize → focus → close, each read back | passed |
| `/apps/op` on the running agent | 153 apps |

## Acceptance tests (section 18)

Legend: **Real** = executed on this Windows PC · **Simulated PC** = backend / chat logic with the agent's answers
simulated · **Widget** = Flutter widget test against a fake server · **Not executed**.

| Area | Test | Result |
|---|---|---|
| Installed | several desktop apps | Real |
| | packaged app | Real (Notepad, Calculator, Camera…) |
| | missing executable / no launch target | Unit (merge) + Simulated PC (`no_launch_target`) |
| | duplicate names | Unit + Simulated PC + chat choice card |
| | 32/64-bit and user/machine entries | Unit (merge keeps both); Real read of all three registry views |
| | no icon | Unit (`icon: null`, never invented) |
| | refresh after install / stale entry after uninstall | Simulated PC (list replaced; removed apps disappear). A real install/uninstall was **not executed** |
| | cached results kept when refresh fails | Simulated PC + Widget |
| Running | detect running app, several windows, match to installed | Real + Unit + Simulated PC |
| | background processes / no window | Real (not listed by design; screen says so) |
| | window closes during discovery / stale handle | Unit (`no_window` when the handle is gone or belongs to another process) |
| | running list updates | Widget (refresh) + Real |
| Actions | launch, already running, minimize / restore / maximize / focus / close | Real (Notepad) + Simulated PC + Widget |
| | close the intended window only | Real (only the Notepad window closed) + chat test choosing between two VS Code windows |
| | app that fails to start / missing target | Unit + Simulated PC (`not confirmed` message, `no_launch_target`) |
| Mobile & backend | load list, refresh, offline state, details, unauthorized user | Widget + Simulated PC |
| | send a task from mobile | Widget path → chat; the chat task itself **not executed end-to-end on the phone** |
| | task progress / reconnect recovery | uses existing task events and `/commands/{id}/result`; **not separately executed** |
| UI | loading, empty, no matches, refresh failure, offline, unpaired | Widget |
| | dark theme / small screen / long names | ellipsis applied; **not separately executed** |

## Definition of done (section 20)

| Workflow | Status |
|---|---|
| A — installed inventory on mobile | Implemented; data path executed on the PC (agent) and with simulated PC (server, phone). **End-to-end phone → server → PC not yet run**: it needs the desktop app hot-restarted (new `app_op` relay) and the backend deploy finished. |
| B — running apps, focus / minimize, verified | Same as A; actions verified on the real PC through the agent. |
| C — VS Code open project + run tests | Opening a folder in VS Code implemented (verified by window title), not run live here; running the tests goes through the existing chat / terminal tools ("Run a task"). **Partially implemented.** |
| D — "Open Chrome", new YouTube tab, close it | Uses Browser Automation (needs the extension v1.2 paired in a profile). **Not executed live.** |
| E — offline recovery | Implemented (cached list + offline state; auto refresh on reconnect when stale); Simulated PC + Widget. |

## Known limitations

- App icons are not extracted (initial letter shown).
- Inside-app automation is limited to the existing NeuroDesk tools (terminal, browser, files, coding apps) and VS Code
  folder opening; no generic UI Automation adapter yet.
- Windows may refuse to bring a window to the front (foreground lock); this is reported, not forced.
- The installed `NeuroDeskAgent.exe` must be rebuilt to include `/apps/op`.
