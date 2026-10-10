# File Manager Automation — report (2026-10-11)

## Audit findings (before)

| Finding | Severity | Outcome |
|---|---|---|
| File operations were PowerShell scripts generated on the server and run on the PC; paths were checked only by a server-side pattern | High | Replaced by `FileManagerService` in the PC agent: every path made canonical and checked on the PC |
| Attachments were remembered only in server memory, so a restart lost every "sent file" record | High | `attachments` table (migration 0004), owner-only download, checksum |
| Uploads read whole into memory; no retention | Medium | Fixed in Phase 8; retention now configurable (`ATTACHMENT_RETENTION_DAYS`, default 30) |
| Mobile "find a file" used a separate guided flow with its own scripts | Medium | Retired; chat requests go through `file_chat` + the agent like everything else |
| Desktop "Files" page was a list of quick-action buttons, no browser | Medium | Real File Management screen |
| ZIP: no link/junction protection, no verification, overwrote an existing ZIP | Medium | Fixed (see below) |
| No extract, no Recycle-Bin delete in the agent, no "open" guard against running programs | Medium | Implemented |

## What was built

**PC agent — `neurodesk_agent/agent/services/file_manager.py`, endpoint `POST /files/op`**
- Drives via Windows API (letter, label, type, total/free, availability) and the user's folders; only what exists.
- Directory listing (hidden/system skipped, sort name/type/size/modified, folders first, 2000 cap), details (+ SHA-256, folder size), search by name words / type / modified date (today, yesterday, week, date) under one root with time and result limits and "complete" flag, folder search, secrets (`.env`, keys) left out of broad searches, contents never read.
- Create folder, copy, move, rename (never overwrite; not into itself), delete to the Recycle Bin (`SHFileOperation` with undo), open (folders in Explorer; documents only — programs and scripts are refused).
- ZIP: relative structure kept, links/junctions not followed, unreadable files skipped and listed, size/file-count/disk-space limits, cancellation (Emergency Stop) removes the partial file, never overwrites (`name (1).zip`), re-read and checked (`testzip` + entry count) before it is reported, original untouched. Extract: refuses absolute/`..` entries ("zip slip") and zip bombs, goes into a new folder.
- Send to chat: uploads with the user's sign-in, compares size and SHA-256 with the server's before it counts as sent; a folder is zipped first.
- Path rules: absolute only, canonical (`realpath`), no device paths (`\\?\`, `\\.\`), no wildcards, no reserved names; writes refused inside Windows, Program Files, ProgramData and on a whole drive.

**Server**
- `app/services/file_chat.py`: chat resolver ("show my drives", "open D drive", "open Projects", "find my resume pdf", "find all pdf files about invoices in D drive", "show files modified yesterday", "send the second one", "send this folder (as a zip)", "compress its parent folder", "create a new folder called Invoices", "copy this file to Backup", "rename it to …", "delete this file" → asks first, "extract this zip", "select …"). Context kept in the chat (last listing, last results, last selection); several matches → buttons; folder + "send" → "open it or send it as a ZIP?". Results posted in the chat; a sent file appears as an attachment.
- `POST /files/op`: the visual file managers; browsing is not added to chat history, changes and sends always go into a conversation (the open one or a new one).
- Tool Registry: `file.open`, `folder.open`, `folder.list`, `file.list_drives`, `file.details`, `file.copy`, `file.move`, `file.rename`, `file.delete`, `file.search` (name/type/date/root), `file.send`, `folder.find`, `folder.zip`, `archive.extract`, `archive.verify` now use the agent service (the AI planner can use them). `folder.create`, `file.create`, `file.write`, `file.read` still use the earlier vetted scripts.
- Attachments: `attachments` table, `GET /files/{id}`, `GET /files/{id}/info`, owner-only, retention, `FILES_DIR` / `ATTACHMENT_MAX_MB` / `ATTACHMENT_RETENTION_DAYS`.

**Desktop** — `features/files/file_manager_screen.dart` (route `/files`): drive cards with usage bars, folders sidebar, back/forward/up/refresh, clickable breadcrumbs, filter + Enter to search below, sort, multi-select with select-all, selection toolbar with only the actions that fit (file: open, send in chat, zip, extract for .zip, copy path, copy to, move to, rename, details, delete; folder: open, send as ZIP, zip here, show in Explorer, …), delete confirmation listing the items, loading/empty/error states.

**Mobile** — `features/files/pc_files_screen.dart` (File Management tile): same operations through the server; drive cards, breadcrumbs, sort menu, file/folder search, long-press multi-select, bottom-sheet actions, approval waiting state, offline message (queued/locked PC is reported, not shown as a stale listing), "send" goes into the open chat and switches to it.

## Tests (actual results)

| Suite | Result |
|---|---|
| Agent `tests/test_file_manager.py` | **20 passed** (real files: drives, unicode names, sorting/filter, bad paths, traversal resolved, search name/type/date/limit/secrets, create/copy/move/rename incl. no-overwrite and into-itself, Recycle Bin delete, ZIP structure + junction not followed + no overwrite, inside-itself/empty refused, cancel removes partial, unreadable reported, zip-slip blocked, extract, programs never opened, upload size/integrity, HTTP endpoint incl. web-page origin refused) |
| Agent total | **40 passed** |
| Backend `tests/test_file_manager_chat.py` | **19 passed** (workflow 3 continuity; open folder in listing/by path; unrelated "open" not taken; folder send asks open-or-zip; explicit ZIP send with skipped files; search-then-send single match; several matches ask; ordinal out of range / nothing listed; type + scope + date; partial search; create/copy/rename; delete confirmation used once; PC failure reported; visual manager browse not in chat but send is; keeps current chat; other user's device refused; delete follows permission engine; attachment stored with conversation and checksum; registry tools use the service) |
| Backend total | **134 passed** |
| Desktop | **160 passed** (incl. File Management in light/dark × en/ur × 2 sizes, and a widget test: drives → open drive → file vs folder actions → delete needs confirmation; error state); `flutter build windows` OK; analyzer clean |
| Mobile | **243 passed** (incl. widget test: drives → open drive → long-press select → Send in chat goes to the open chat and switches to it); analyzer clean |
| Migration 0004 on a version-0003 database | table added, re-run no-op |

## Status

- **Implemented and tested**: everything listed above, against real files on this PC (agent) and with the PC simulated (server, apps).
- **Implemented, not verified end-to-end**: the full round trip live (app → Render → desktop app → agent → upload → chat) — needs the updated desktop app and agent running on the PC; the agent bundled in the installer must be rebuilt.
- **Partial**: preview inside the file manager (images/PDFs are previewed once sent to chat, not in the browser); resumable/chunked uploads (100 MB cap, single request); progress bars for ZIPs show as task progress text, not a percentage bar; mobile search is not cancellable mid-way (Emergency Stop does stop it).
- **Blocked / by design**: files on Render's default disk are lost on redeploy unless `FILES_DIR` points to a persistent disk (the attachment then shows as "no longer on the server"); NeuroDesk never runs programs, elevates, or bypasses Windows permissions.
