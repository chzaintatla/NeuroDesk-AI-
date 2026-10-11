# Applications — Architecture

## Why the Installed tab was empty (root cause)

1. **The list was only ever sent once, at desktop start-up, in a 20-second race.** `neurodesk_desktop/lib/main.dart`
   `_pushSystemInventory` asked the agent for `/system/discover` 5 times, 4 s apart, and silently gave up. On this PC the
   agent often was not running at that moment (the launcher tried a bare `python`, which is the Microsoft Store alias),
   so nothing was ever sent and `GET /devices/{id}/inventory` answered 404 → "Your PC has not sent its app list yet".
2. **Nothing could ask again.** The phone had no way to request a discovery; "Try again" only re-read the same 404.
3. **The data itself was wrong when it did arrive.** `application_tool.list_installed()` ran `winget list` and kept
   each *text line* as an app name, including the table header and the dashes row, and cut the list at 50.
4. **Any error looked the same.** The screen mapped every 404 to "has not sent its app list", whether the cause was an
   offline PC, an agent that never started, or a missing row.

## What it is now

```
phone Applications screen ─► GET  /devices/{id}/applications            stored list + status (ready / refreshing / failed / never), online, freshness
                           ─► POST /devices/{id}/applications/discover   one discovery task at a time per PC
                           ─► POST /devices/{id}/applications/running    a fresh look at open windows
                           ─► POST /devices/{id}/applications/{app_id}/launch   (optional "path" for VS Code)
                           ─► POST /devices/{id}/applications/windows/action    {hwnd, pid, action}
                           ─► GET  /commands/{id}/result                 follows the task (approval asked inline)
chat ("open notepad", "minimize vs code", "which apps are running", "is git installed") ─► app_chat.py ─► same tasks

backend (app_inventory_service.dispatch) ─► create_and_dispatch(plan: agent_type "app_op", tool "application")
   ─► PermissionEngine (category applications) ─► WebSocket ─► desktop app (agent_provider._runAppOp)
   ─► POST http://127.0.0.1:8002/apps/op ─► agent/services/app_inventory.py (in the signed-in user's session)
   ─► result ─► PUT /commands/{id}/status ─► finish_in_conversation ─► app_inventory_service.on_result
        (stores the list / running snapshot / last-opened time, WebSocket event to the user's devices,
         chat message via app_chat.on_result when the task came from a chat)
```

- The list is refreshed automatically when the PC connects and the list is missing or older than 24 h
  (`refresh_if_stale` in the WebSocket connect path), when the phone opens the screen and the list is missing / stale,
  and on Refresh / pull-to-refresh. A refresh that fails keeps the previous list and reports the error.
- The old name-only `PUT /devices/{id}/inventory` snapshot no longer overwrites the detailed list.

## Data

`installed_applications` (migration 0006 adds): `app_id` (stable, indexed), publisher, version, install_date,
install_location, app_type (desktop / packaged), scope (user / machine), source, category, launchable, details (JSON:
capabilities, adapter, limitations, duplicate_name, launch kind), last_launched_at.
`system_inventory` adds: apps_status, apps_refreshed_at, apps_error, apps_command_id (dedupe), running_json, running_at.
Tasks (launches, window actions) are ordinary `commands` rows with their task executions and audit log.

## Events (WebSocket, `type` + `payload` with device_id, command_id, at, schema 1)

`applications.discovery_started`, `applications.inventory_updated`, `applications.discovery_failed`,
`applications.running_updated`, `application.launch_completed`, `application.launch_unverified`,
`application.window_state_changed`, plus the existing task events (started / progress / awaiting permission /
completed / failed). Clients re-read `GET /devices/{id}/applications` and `/commands/{id}/result` rather than relying on
having received every event.
