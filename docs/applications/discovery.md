# Applications — Discovery (agent/services/app_inventory.py)

## Installed (`get_installed_applications`)

| Source | Read with | Gives |
|---|---|---|
| Start menu app list | `Get-StartApps` (PowerShell, read-only) | every app a user can start, desktop and Microsoft Store (packaged) alike, with its registered AppID |
| Uninstall registry, machine, 64-bit view | `winreg` `HKLM\Software\Microsoft\Windows\CurrentVersion\Uninstall` (KEY_WOW64_64KEY) | name, publisher, version, install date, install folder, icon / exe |
| Uninstall registry, machine, 32-bit view | same key, KEY_WOW64_32KEY | 32-bit programs |
| Uninstall registry, current user | `HKCU\...\Uninstall` | per-user installs (e.g. VS Code user setup) |

No disk scan, no admin rights. Left out: `SystemComponent=1`, entries with `ParentKeyName` (updates), `ReleaseType`
update / hotfix, "KB…" / "Security Update" names, Start entries that are documents, links, uninstallers or help files.

**Merge:** a Start app is matched to a registry entry by normalized name (exact, then contained). Two registry
entries with the same name but different folders stay two apps (`duplicate_name: true`); a Start entry picks the one
whose folder is in its AppID. Registry-only entries are listed too (often not openable).

**Stable id:** `sha1("start" | AppID)[:16]` for Start apps; `sha1("reg" | scope | registry key | name)[:16]` otherwise.
An update changes the version, not the AppID, so the id stays.

**Fields never invented:** version, publisher, date and folder are present only when Windows records them (Store apps
usually have none). Icons are not extracted yet (`icon: null`; the apps show an initial).

**Category:** explicit name / publisher mappings (Development, Browsers, Communication, Productivity, Media & design,
Remote & utilities), otherwise "Other".

**On this PC (2026-10-12):** 153 apps (155 Start entries, 39 registry entries) in 2.5 s; 8 without a way to open them.

## Running (`get_running_applications`)

`EnumWindows` → visible, un-owned, non-tool, non-cloaked top-level windows with a title. Each window: handle, process
id, title, state (minimized / maximized / normal via IsIconic / IsZoomed), whether it is in front. Grouped by the
process's executable (psutil); several windows of one app stay separate entries. Matched to an installed app by
exe path, install folder, or — for Store apps — the `WindowsApps\<package>_…__<publisher id>` folder. Background
processes without a window are not listed (the screen says so). `session` reports whether the agent can reach the
desktop (not in session 0) and whether it looks locked.
