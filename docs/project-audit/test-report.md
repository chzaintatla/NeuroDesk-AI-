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
