# Applications — Opening and controlling apps

## Launch (`launch(app_id, new_instance)`)

1. The app id must be in the agent's last inventory (re-read if not) — never a path from the network.
2. Already open and no `new_instance` → `already_running` with its windows (the phone offers "open another").
3. Start apps: `explorer.exe shell:AppsFolder\<AppID>` (the same as clicking it in Start; works for desktop and Store
   apps). Registry-only apps: their recorded `.exe` if it exists. Argument lists, no shell.
4. Verified when a new window of that app appears within 15 s; otherwise reported as *not confirmed* with the reason.

`open_with(app_id, path)`: only for VS Code (its own `bin\code.cmd`), only an existing absolute path; verified when a
VS Code window titled with that folder / file appears.

## Window actions (`window_action(hwnd, pid, action)`)

The handle must currently be a visible top-level window **of that process id** (a reused handle is refused).

| action | how | verified by |
|---|---|---|
| focus | restore if minimized, `SetForegroundWindow` | `GetForegroundWindow` (Windows may refuse; reported) |
| minimize / maximize / restore | `ShowWindow` | state read back |
| close | `WM_CLOSE` (the app's own close — it can still ask to save) | window gone within 6 s; otherwise "still open — it may be asking to save" |

There is no force-kill here: ending a process is a separate, higher-risk action (the existing `app.close` tool,
which needs approval).

## From the chat (app_chat.py)

| say | does |
|---|---|
| "show the apps installed on my PC" | fresh discovery, summary by category |
| "which apps are running" / "show open application windows" | fresh look, windows per app |
| "is Git installed" | answer from the stored list (with its date); says a listing doesn't prove it runs |
| "open notepad" | launch by stable id; several apps with that name → choice card |
| "open F:\Fyp\neurodesk_mobile in VS Code" | `open_with`; a vague "my project" asks for the path (or uses the PC's current workspace) |
| "minimize / maximize / restore / close / bring up VS Code" | fresh window list, then the action; several windows → choice card |

Browser tabs and pages stay with browser automation; files and folders with File Management; coding tasks
("run the Flutter tests") with the coding-app / terminal tools — "Run a task" on the details screen sends the text to
the chat so it goes through the same planner and approvals.

## Adapters (what an app supports beyond open / windows)

Declared per app in `ADAPTERS` and shown on the details screen: VS Code (open folder; terminal for commands),
Chrome / Edge / Brave (Browser Automation), Android Studio, Notepad, File Explorer (File Management), PowerShell /
Terminal / Command Prompt (terminal tool), Git (terminal), Claude / Antigravity (coding apps). Only VS Code's
`open_with` is implemented inside this service; the others point to the existing NeuroDesk features.
