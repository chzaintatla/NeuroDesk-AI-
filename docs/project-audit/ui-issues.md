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
| U7 | Medium | Desktop | `chat_screen.dart` composer | Enter/Shift+Enter, no stop button | — | **Fixed (Phase 2)**: Enter sends, Shift+Enter newline, Stop cancels the running task, text kept while a send is in flight |
| U8 | Medium | Both | chat bubbles | No Markdown / code blocks | — | **Fixed (Phase 2)**: `core/widgets/chat_markdown.dart`, code blocks scroll sideways with Copy |
| U9 | Medium | Both | history | Date groups | — | **Fixed (Phase 3)**: Today / Yesterday / Previous 7 / Previous 30 days / Older in both apps; desktop and mobile reopen the last open chat |
| U10 | Low | Both | analyzer | lint infos | — | **Fixed (Phase 2)**: both apps `No issues found` |
| U11 | Low | Desktop | window | No minimum size | — | **Fixed (Phase 2)**: 760x560 (DPI-scaled) via WM_GETMINMAXINFO |
| U12 | Low | Both | Keyboard/a11y | Focus order and semantics labels not reviewed | — | Needs device check |
