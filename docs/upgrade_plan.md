# NeuroDesk upgrade plan: phone controls everything on the PC

Goal: from the phone, do anything on the laptop (any app, browser, mail, forms, media). The PC app only monitors. Every
task asks permission first, lives in its own chat, and the chat stays open until the user ends it.

## Done in this pass
- Calculator / "type into an app": new `app.type` tool (backend registry) and `app_keys` op (PC agent, pywinauto). The
  request "10+2*5/8+2+5 (in Calculator)" is now matched without the AI and the answer is read back from the display.
- `app_op` plans from the registry now carry `args` (window.snap, app.kill, ide.open lost their target before).
- AI failures say why (usage limit / too slow / not configured) instead of one generic message.
- Browser extension: a slow-loading page (Google results) counts as opened, not as "timeout". The "Extension manifest
  must request permission" error now says what to do (Site access: On all sites).
- Mobile: removed User ID, Sign-in method, Account created, Theme row, the version line under Sign out, the drawer X.
  Notifications are only for the user's task (the automatic screenshot no longer notifies).
- Desktop app: removed chat, terminal, files, apps, browser, forms, email, system, schedules; kept Dashboard, History,
  Memory, Habits, Settings, About. Old links redirect to the dashboard.

## Phase A: new chat per entry point, never auto-closed (mobile + backend)
1. Entering Tools or an app card always creates a new conversation (`POST /conversations`), titled with the tool/app.
2. A conversation ends only by the user (End chat button); the sweeper must not expire it. Remove any idle auto-close.
3. Each conversation keeps a "context": the app/browser/profile chosen, so follow-up messages need no repeating.

## Phase B: ask before acting (browser / profile / app)
1. "Open YouTube", "open Gmail": always ask which browser and profile, offering the open ones first (exists as
   `needs_browser`; make it mandatory, no remembered default unless the user ticks "always").
2. Per-task approval card on the phone (exists); show what will happen in one line.

## Phase C: app packs (one driver per app)
For each app keep a small "driver": the controls it exposes, read with UI Automation, not guessed coordinates.
1. Scan: for a target app run `ui_tree` (pywinauto UIA backend, `py_win_auto`/`inspect.exe` to inspect) and save the
   result as `app_profiles/<app>.json`: window title, main controls (name, type, automation id), shortcuts.
2. Generic tools already there: `app.ui_tree`, `app.ui_act`, `app.type`. Per-app wrappers on top:
   - Antigravity / Cursor / VS Code: list recent projects, open a project (exists), send a prompt to its agent chat.
   - Claude desktop / Codex: open, new chat, send prompt, read the last reply, log in / log out through the account menu.
   - Calculator, Notepad: type + read result.
3. Mobile UI for an app = its profile: buttons for the controls, a text box for prompts, and a live view (screenshot).

## Phase D: YouTube and media from the phone
1. `browser.web_search` on YouTube returns title, channel, duration, thumbnail, URL (add thumbnail to the extension's
   result; `ytimg.com/vi/<id>/hqdefault.jpg` works from the video id).
2. Mobile shows the list as cards; tapping one sends `browser.navigate_tab` to that video.
3. Player remote on the phone, all through the extension's `media_ops` (exists: play, pause, seek, volume, speed, mute,
   fullscreen, next, skip_ad): add buttons +10s / -10s, volume slider, speed menu, captions, theatre mode.

## Phase E: email summaries (Gmail / Hotmail / Outlook)
1. Gmail and Outlook.com: through the extension (the user's own logged-in tab). Make sure Site access is "On all sites".
2. Outlook desktop: through the PC agent (Outlook COM / UIA).
3. Chat requests: today, yesterday, a given date, a given sender. Reply = one summary per mail with sender, subject, time
   and a short summary, plus numbered sources (the flow in `email_chat.py` already does this for Gmail; extend it to a
   date argument and to Outlook).

## Phase F: forms, step by step (the weakest part today)
1. Open the URL the user gave (browser question first, Phase B), then discover fields.
2. Walk the form one section at a time in the chat: text fields ask for a value, radio and dropdown send the options as
   buttons, checkbox groups send a multi-select, file fields ask for a file from the phone.
3. Never end the chat on its own; show a review card before Submit, submit only after the user taps Approve.
4. Add an end-to-end test against a local sample form (the e2e harness in `tests/test_form_*.py`).

## Phase G: robustness
1. The AI: keep Groq as the planner but add a second provider key (rate limit shown as "busy"), retry once with the
   smaller model and a shorter prompt (the planner prompt is about 14k characters).
2. Every failure screen on the phone shows a human sentence plus "Try again", not raw JSON (`{"ok":false,...}`).
3. Regression list to run on a real PC before a demo: Calculator, Notepad, Chrome search, YouTube play, Gmail summary,
   a form fill, Antigravity prompt, Claude prompt.
