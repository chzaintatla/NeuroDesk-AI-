# Test report

## Baseline — 2026-10-11 (commit `9b35372`)

| Suite | Command | Result |
|---|---|---|
| Backend unit/integration | `pytest -q` in `neurodesk-backend` | **58 passed**, 0 failed, 1198 warnings (deprecations) |
| Desktop static analysis | `flutter analyze` in `neurodesk_desktop` | 0 errors, 43 lint issues |
| Desktop widget/screen tests | `flutter test` | **139 passed** (all screens × light/dark × en/ur × 2 window sizes) |
| Mobile static analysis | `flutter analyze` in `neurodesk_mobile` | 0 errors, 118 lint issues |
| Mobile screen tests | `flutter test` | **139 passed** (screens × light/dark × en/ur × 390/320 px) |
| Python agent | — | **No tests exist** |

## Not run

- End-to-end against the live Render server with a real paired PC (manual).
- Android device / APK build (stopped by the user earlier).
- Gmail, Claude, Antigravity workflows — not implemented yet.

## Phase 2 — 2026-10-11

| Suite | Result |
|---|---|
| Python agent `pytest tests` (new) | **6 passed** — quoting, injection attempts, non-web URLs, unknown browser |
| Desktop `flutter analyze` | No issues found |
| Mobile `flutter analyze` | No issues found |
| Desktop `flutter test` | **140 passed** (139 screens + new Markdown/code-copy test) |
| Mobile `flutter test` (whole suite) | **234 passed** |
| Desktop `flutter build windows --debug` | Built (verifies the minimum-window-size native change) |

Not run: the new Enter/Stop composer behaviour by hand in the real Windows app; the Stop button relies on the existing `POST /commands/{id}/cancel`, which marks the task cancelled and tells chat, but whether an already-running PC step is interrupted depends on the agent (covered by Emergency Stop).

## Phase 3 — 2026-10-11

| Suite | Result |
|---|---|
| Backend `pytest` | **62 passed** (4 new: migrations applied at version 0002; resent message returns the same task and saves one message; same id in another chat is separate; running task marked interrupted on PC disconnect) |
| Migration on an old-style database (columns removed, upgrade run twice) | Columns added, second run a no-op |
| Desktop `flutter analyze` / `flutter test` | No issues / **140 passed** |
| Mobile `flutter analyze` / `flutter test` | No issues / **234 passed** (incl. new 30-day group case) |

Design notes:
- Duplicate protection: apps send `client_message_id`; the server looks for that user message in the same chat. Found with its task → that task is returned; found but still planning → 409, and the app waits for the socket result. Both apps retry once, with the same id, only on network errors/timeouts. There is no DB unique constraint, so two requests arriving within milliseconds could still both run; acceptable for a single user's retries.
- Interrupted tasks are not re-run on reconnect (avoids doing something twice). If the PC later reports the result, it replaces "interrupted".

## Phase 4 — 2026-10-11

| Suite | Result |
|---|---|
| Backend `pytest` | **66 passed** (4 new: expired approval refused with 410 and hidden from pending; live one still listed; sweep expires request and cancels its task; sweep times out a task running > 2 h) |
| Desktop `flutter analyze` / `flutter test` | No issues / **140 passed** |
| Mobile `flutter analyze` / `flutter test` | No issues / **235 passed** (new: Compose Email from Tools is sent with the chat id and prompt, Chat tab opens) |

Behaviour:
- Mobile: Tools action forms (incl. Compose Email), Habits, History "Run again", task "Run again" and Custom Tasks now run in the open chat (or a new one) and switch to Chat. "Run in background" still saves into the chat but stays on the screen.
- Desktop: Actions and Habits do the same and open /chat.
- Not changed on purpose: background reads that feed a screen (file browser listing, running apps list, desktop-state sheet) and app open/close buttons on the Apps screen still run inline, so they don't fill the chat with housekeeping.
- Approval requests expire after 15 minutes; the task is cancelled and the chat says why. Tasks still "running" after 2 hours are marked failed.

## Phase 5 — 2026-10-11

| Suite | Result |
|---|---|
| Backend `pytest` | **69 passed** (3 new: envelope fields, status → event mapping, unique ids) |
| Desktop `flutter analyze` / `flutter test` | No issues / **142 passed** (new: dedupe and backoff) |
| Mobile `flutter analyze` / `flutter test` | No issues / **237 passed** (same new tests) |

Not run: a real network drop against the live server with both apps open (manual check).

## Phase 6 — 2026-10-11 (email: browser sessions + optional Google sign-in)

| Suite | Result |
|---|---|
| Backend `pytest` | **91 passed** — 14 browser-email (two profiles / three accounts → choice card with server ids; choice reused; single verified account used; unverified never auto-chosen; nothing connected → setup text; local-day query for UTC+5; sources kept with thread ids and links; partial retrieval reported; reply needs "send it"; ambiguous target asks; unconfirmed send reported; expired session pauses without switching; account changed in tab refused; switching; sessions API has no cookies; auto policy only within allowed recipients; email permission still asked; results pushed live), 8 Google-mode (encrypted tokens, day boundaries, pagination complete/partial, 429 retry, revoked → reconnect, reply threading + Sent check, not-configured, OAuth state cannot log in) |
| Python agent `pytest` | **12 passed** — bridge refuses web-page origin and wrong code, handshake, discovery keeps only safe fields, missing profile → session_unavailable, unknown op rejected |
| Extension | `node --check` on all scripts, manifest parses |
| Desktop `flutter analyze` / `flutter test` | No issues / **150 passed** (incl. Browser email settings in light/dark/en/ur/2 sizes) |
| Mobile `flutter analyze` / `flutter test` | No issues / **243 passed** (incl. Email accounts screen) |
| Migration 0003 on a version-0002 database (run twice) | tables + column added, second run no-op |

Not run: the extension against real Gmail in Chrome/Edge; Google OAuth against Google.

## Phase 7 — 2026-10-11 (Antigravity, Claude, Claude Code)

| Suite | Result |
|---|---|
| Backend `pytest` | **107 passed** (16 new: open app; unverified open reported; open folder by path → project remembered → prompt uses it; folder by name asks when several / continues when one; "this folder" from PC state; unknown folder asks; Antigravity prompt honest about progress + "what changed?"; Claude Code result, changed files, denied tools, continue resumes session; not installed reported; permission question answered; external permission allow/deny (no re-run), expiry, refused for finished task; progress recorded; coding prompt with "messages" not taken as email) |
| Python agent `pytest` | **20 passed** (8 new: folder checks; Antigravity prompt as one argument, no shell; Claude desktop cannot open folders without CLI; changed-files detection; Claude Code run with a fake CLI streams progress and returns result/session/cost/files; MCP protocol + deny on failure; MCP server over stdio; approval relay) |
| Desktop `flutter analyze` / `flutter test` | No issues / **150 passed** |
| Read-only detection on this PC | Antigravity + CLI found, Claude desktop found, Claude Code not installed |

## Phase 8 — 2026-10-11 (security and final verification)

| Suite | Result |
|---|---|
| Backend `pytest` | **115 passed** (8 new: every route needs sign-in except the public list; 20 cross-user probes on conversations, messages, commands, devices, permission requests, email session choice all refused and nothing changed; policy for another user's account refused; log redaction of tokens, bearer headers, passwords, JWTs incl. Uvicorn WebSocket lines; upload name cannot choose the path; files owner-only and expire; WebSocket refuses a bad token) |
| Python agent `pytest` | **20 passed** |
| Desktop `flutter analyze` / `flutter test` | No issues / **150 passed** |
| Mobile `flutter analyze` / `flutter test` | No issues / **243 passed** |
| Secrets scan of both repos | none committed (only placeholders in `.env.example` / README) |
