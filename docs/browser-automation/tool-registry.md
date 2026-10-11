# Browser Automation — Tools

## Extension operations (agent allowlist `_BROWSER_OPS`, `agent/main.py`)

| op | what it does | verified by |
|---|---|---|
| `state` | current tab (url, title, tab id, window id) + page guard (CAPTCHA / login / consent) | — |
| `list_tabs`, `list_windows` | tabs (id, window id, title, url, active, pinned); windows (id, state, focused, tab count) | — |
| `new_tab` (`url`, `background`, `new_window`) | opens a tab (or a new window), waits for load | load complete |
| `navigate` (`url`, `tab_id`) | http/https only | load complete, landed URL reported |
| `back`, `forward`, `refresh` | page history | load complete |
| `focus_tab`, `duplicate_tab`, `pin_tab`, `unpin_tab`, `restore_closed_tab` | single tab actions (stable tab ids) | returned tab state |
| `close_tab` (`tab_id`, `force`, `keep_window`), `close_tabs` (`tab_ids`) | closes tabs only; replacement tab when last; refuses when text was typed unless `force` | `chrome.tabs.get` fails for each closed tab |
| `get_window_state`, `focus_window` | window info / bring to front | — |
| `window` (`action`: minimize, maximize, restore, fullscreen, exit_fullscreen; `previous_state`) | `chrome.windows.update` | state read back must equal the target |
| `close_window` (`window_id`) | closes that window only | window no longer exists |
| `web_search` (`engine`: google, youtube, shopping, flights, upwork; `query`, `max`, `start`, price filters) | search page + extractor; multi-page for google; DuckDuckGo fallback on CAPTCHA | — (results are as the page showed them) |
| `extract` (`kind`) | run one extractor on the current page | — |
| `snapshot`, `click` (`ref`), `type` (`ref`, `text`, `submit`), `select`, `scroll`, `press_key` | page interaction by element reference; password / card / OTP fields are refused | click reports navigation |
| `extract_text`, `extract_links`, `search_page` | read the page | — |
| `media` (`action`, `value`) | YouTube / `<video>` play, pause, volume, mute, seek, next | player state read back (`verified`) |
| `screenshot` | `captureVisibleTab`; uploaded to the chat as an attachment (only the file id comes back) | — |

`discover` and `launch` are done by the agent itself (`browser_discovery.py`).

## Registry tools (`app/tools/registry.py`)

Session tools (need a profile chosen in the chat; otherwise `SELECTION_REQUIRED`):

`browser.web_search`, `browser.list_tabs`, `browser.new_tab`, `browser.navigate_tab`, `browser.focus_tab`,
`browser.duplicate_tab`, `browser.pin_tab`, `browser.unpin_tab`, `browser.close_tab`, `browser.restore_closed_tab`,
`browser.go_back`, `browser.go_forward`, `browser.refresh`, `browser.screenshot`, `browser.list_windows`,
`browser.get_window_state`, `browser.focus_window`, `browser.minimize_window`, `browser.maximize_window`,
`browser.restore_window`, `browser.toggle_fullscreen`, `browser.close_window` (risk: dangerous).

Validation: tab/window ids must be positive integers; URLs must be http(s); engine must be one of the five; `max` 1–30.
Older script-based tools remain: `browser.open`, `browser.search`, `browser.list_profiles`.

## Result-set and workflow tools — where they live

The prompt's result-set and workflow tools are chat behaviours in `browser_chat.py`, because they work on the
conversation's saved results and plan rather than on the browser:

| requested tool | implemented as |
|---|---|
| `browser.collect_search_results`, `browser.continue_search` | `web_search` (multi-page) / "show 20 more" (`start`) |
| `browser.open_result`, `browser.open_results_in_tabs` | "open number 5", "open the first three in separate tabs", "open 1, 3 and 5 in new tabs", "open number 2 in a new tab" |
| `browser.compare_results`, `browser.filter_results` | "compare 2, 4 and 7", "only show free tools", "only show official websites", "show all results again" |
| `browser.get_result_details` | open the result, then "summarize this page" |
| `browser.plan_workflow`, `execute_workflow_step`, `pause/resume/cancel_workflow`, `get_workflow_status` | the `browser_workflow` message meta; "continue", "cancel the workflow"; the plan message shows the steps |
| `browser.verify_action` | each extension op reads back its result (`verified`); the chat reports unverified results as such |
