# Browser Automation — Architecture

## The path of one browser step

```
phone / desktop chat ──► backend  (app/services/browser_chat.py: understands the message, keeps the session,
                                    results, tabs and workflow in the conversation)
                           │  create_and_dispatch(plan: agent_type "browser_op", tool "browser", op, args, install_id)
                           │  PermissionEngine (category "browser", action per op)
                           ▼
                 desktop app (agent_provider.dart: _runBrowserOp)  ── WebSocket from the backend
                           │  POST http://127.0.0.1:8002/browser/op  (starts the agent if it is not running)
                           ▼
                 NeuroDesk agent (agent/main.py: /browser/op, allowlist of ops)
                           │  discover / launch: agent/services/browser_discovery.py (no extension needed)
                           │  everything else: mail_bridge → ws://127.0.0.1:8002/ext
                           ▼
                 NeuroDesk Browser Agent extension in the chosen profile (neurodesk_browser_extension/)
                     background.js  browse(op, args): chrome.tabs / chrome.windows / chrome.sessions / captureVisibleTab
                     page_ops.js    fixed page functions run with chrome.scripting (snapshot, click by ref, type, extract…)
                           │
                           ▼ result JSON (verified state)
                 agent → desktop → PUT /commands/{id}/status → dispatch_service.finish_in_conversation
                       → browser_chat.on_result → chat message with meta (results, tabs, window state…) → all devices
```

The mobile app never talks to the browser: it sends chat messages; the backend routes them to the PC that owns the
browser session (`Conversation.browser_device_id`). "Full screen" or "close window" from the phone therefore act on the
desktop browser window, never on the phone app.

## Session per conversation

`conversations.browser_install_id / browser_device_id / browser_label` (migration `0005_browser_session`) hold the
profile chosen in that chat. Nothing about the browser's cookies or storage is stored — only the extension's install id
and the label shown to the user. `disconnect the browser session` clears it; `switch browser` lists browsers again.

## Discovery

`browser_discovery.discover()` reads installed browsers (executables), running state (`tasklist`), and profiles from
each browser's own profile list (Chromium `Local State` → `info_cache`; Firefox `profiles.ini`). The identity shown is
only what the browser itself reports ("browser sign-in"); a profile without one shows "no account shown". Profiles with
the extension connected are matched by the account the extension reports (`chrome.identity.getProfileUserInfo`).
Firefox is listed but marked unsupported (no add-on yet).

## Conversation state (all in message `meta`, so it survives restarts and shows on every device)

| meta kind | what it holds | used by |
|---|---|---|
| `browser_results` | numbered items (title, url, domain, snippet, page_type, price…), query, engine, `all_items` after a filter | "open number 5", "compare 2, 4 and 7", "only show free ones", "show 20 more" |
| `browser_tabs` | the last tab list shown (tab ids) | "close tab 2", "switch to tab 3" (resolved to ids, never positions) |
| `browser_page` | url, title, tab id of the page we're on | "go back to my previous tab" |
| `browser_window` | state, previous_state, window id | "exit full screen" restores the state before full screen |
| `browser_confirm` | a pending sensitive step (click / close_window / close_tabs / force-close) | "yes" |
| `browser_workflow` | steps, status (running / paused / done / cancelled), next step | multi-step requests |

## Multi-step requests (workflows)

`_split_steps` splits a message only where every later part starts with a browser verb ("…, open the first three in
separate tabs, close the old YouTube tab, and make the browser full screen"). Each step is an ordinary chat command run
through the same `handle()`; the next starts only after the previous step's result (and any follow-up it started, e.g.
"list tabs → close the matching tab") has finished. A failed step pauses the workflow ("continue" / "cancel the
workflow"); a question (ambiguous tab) waits for the user's answer.

## Separate tab and window actions

- `close_tab` / `close_tabs`: `chrome.tabs.remove` only. If the tab is the last in its window, a new tab is created first
  so the window stays. Typed text in a tab (`unsavedInput`) stops the close and asks first.
- `window` with `minimize | maximize | restore | fullscreen | exit_fullscreen`: `chrome.windows.update(state)`, read back
  and reported as verified only when the browser reports the requested state.
- `close_window`: `chrome.windows.remove(window_id)` — separate op, separate permission action (`close_window`,
  sensitive), and the chat always asks first, showing the tab count.

## Web search

`web_search` with engine `google` reads up to 3 result pages in the same tab (≈10 per page), dropping repeated URLs,
until the asked count (default 20, max 30). `show 20 more` continues from the next page (`start`). If Google shows its
CAPTCHA / "unusual traffic" page, the extension tries DuckDuckGo's HTML results and says so; it never solves a CAPTCHA.
Fewer results than asked are reported as such — nothing is padded.

## Tool Registry

`app/tools/registry.py` has 25 `browser.*` tools; the 22 session tools build `browser_op` plans for the chat's chosen
profile (see `tool-registry.md`). The LLM planner (orchestrator) can use them for requests the chat rules don't cover;
they validate ids, URLs, engines and counts, and never produce a script.
