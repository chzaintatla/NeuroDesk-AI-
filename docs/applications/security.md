# Applications — Security

| Rule | Enforcement |
|---|---|
| Only the owner's PC | Every `/devices/{id}/applications…` route checks the device belongs to the signed-in user (404 otherwise); tested with a second user. |
| No arbitrary executables from the phone | The phone sends an app id (must be in that PC's stored list, and the agent re-checks its own inventory) or a window handle + process id (must be a current visible window of that process). Paths are accepted only for VS Code `open_with`, must exist, and are passed as an argument (no shell). Unknown ops → 400 at the agent; unknown window actions → 422 at the server. |
| Least privilege | Discovery is read-only (registry read, Start list, window list); no admin rights. The agent works in the signed-in user's session; in a service session it reports that window control is unavailable. |
| Permissions | Plans use category `applications` (open / list / focus = safe, `close` action for closing windows); the PermissionEngine applies the user's modes; approvals are asked inline on the phone. |
| No discarding work | Close sends the app's own close message; an app asking to save stays open and the user is told. No force-kill from this feature. |
| Nothing stored that isn't needed | Name, version, publisher, folder, category, launch kind; no environment, credentials, documents or window contents. Window titles are kept only in the last running snapshot. |
| Untrusted text | App names and window titles are shown as data; chat matching uses the stored list, never instructions inside titles. |
| One discovery at a time | `apps_command_id` dedupes refreshes (3-minute window). |
| Emergency Stop | `/apps/op` refuses launch / window actions while it is on. |
| Not bypassed | UAC, the lock screen and Windows' foreground-window rules are respected; a refused focus is reported, not forced. |
