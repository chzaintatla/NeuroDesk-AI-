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
