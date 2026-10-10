# UI issues

Status key: **Fixed** (fixed and covered by screen tests), **Open**, **Needs device check** (only verifiable on a real phone/window).

## Already fixed during this engagement (before this audit)

| ID | App | Issue | Fix | Status |
|---|---|---|---|---|
| U1 | Both | Many screens showed static/placeholder data | Wired to live APIs (Schedules, Settings, Memory, About, Defaults, History) | Fixed |
| U2 | Both | Hard-coded colours broke dark mode | Theme-aware tokens (`AppTheme` getters, `DynColor`/`ThemeSync`) | Fixed |
| U3 | Mobile | Overflow on 320 px phones (home tiles, tools grid, OTP boxes) | Aspect ratios + `Flexible` boxes | Fixed |
| U4 | Both | Urdu switched the whole layout to RTL | `Directionality(ltr)` in `MaterialApp.builder` | Fixed (`9b35372`) |
| U5 | Desktop | Agent dispose crash on close | Launcher captured in `initState` | Fixed |

## Open

| ID | Severity | App | Location | Issue | Root cause | Planned fix |
|---|---|---|---|---|---|---|
| U6 | High | Mobile | `features/tools/views/tools_screen.dart:145`, `tasks/task_screens.dart:42` | Tool actions open a separate task screen; the request never shows in chat | Calls `/commands/send` with no `conversation_id` | Route through conversations API, then open that chat (Phase 4) |
| U7 | Medium | Desktop | `features/chat/views/chat_screen.dart:466` | Composer: Enter behaviour / Shift+Enter newline not explicit; no stop button for running task | Plain `TextField` with `maxLines: 5` | Shortcuts + stop/cancel action (Phase 2) |
| U8 | Medium | Both | chat message bubbles | No Markdown or code-block rendering / copy button | No markdown package | Add `flutter_markdown` with code copy (Phase 2) |
| U9 | Medium | Desktop | chat sidebar | History not grouped by Today / Yesterday / 7 / 30 days | List is flat | Group by date (Phase 3) |
| U10 | Low | Both | analyzer | 43 (desktop) / 118 (mobile) lint infos (deprecated APIs, `withOpacity`, unused imports) | Accumulated | Clean up (Phase 2) |
| U11 | Low | Desktop | window | Minimum window size not enforced | No `window_manager` min size | Needs device check |
| U12 | Low | Both | Keyboard/a11y | Focus order and semantics labels not reviewed | — | Needs device check |
