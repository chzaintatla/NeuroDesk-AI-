# Browser Automation — Test Report (2026-10-12)

## Suites run

| Suite | Result | What runs |
|---|---|---|
| Backend `pytest` | **154 passed** | 20 in `tests/test_browser_chat.py` (the PC is simulated: the test answers each browser step with the extension's JSON) |
| Agent `pytest` (with backend venv) | **63 passed, 1 skipped** | `test_extension_chrome.py`: the real extension loaded into real headless Chrome 155 (DevTools `Extensions.loadUnpacked`), local test pages; `test_page_ops_chrome.py`: page functions in real Chrome; `test_browser_agent.py`: discovery, relay, screenshot upload |
| Desktop `flutter test` | **162 passed** | `browser_screen_test.dart`: toolbar actions against a pretend agent |
| Mobile `flutter test` | **243 passed** | existing suite (tile added) |

The skipped test is the live web search: Google and DuckDuckGo both showed a bot challenge to the fresh headless
browser, so it could not be checked automatically. It is reported as **not executed**, not passed.

## Acceptance tests (section 33)

Legend: **Passed (real Chrome)** = executed against a real browser through the extension · **Passed (simulated PC)** =
chat logic executed with the extension's answers simulated · **Not executed** = not run.

### General search

| Test | Result |
|---|---|
| Search a topic and show up to 20 actual results | Passed (simulated PC) for the chat; multi-page collection in the extension **not executed live** (bot challenge in headless Chrome) |
| Each result has a real destination URL | Passed (simulated PC) — URLs come only from the page; Google/DuckDuckGo redirect links are decoded by the extractor (extractor itself run in real Chrome only on a local page for Google; DuckDuckGo extractor not executed live) |
| Concise descriptions grounded in result data | Passed (simulated PC) — snippet as shown; "no description on the results page" when absent |
| Open a selected result | Passed (simulated PC); `navigate` passed (real Chrome, local pages) |
| Open multiple results in separate tabs | Passed (simulated PC) — three `new_tab` steps in order |
| Compare selected results | Passed (simulated PC) — "compare websites 2, 4 and 7", no browser step |
| Preserve search context for follow-ups | Passed (simulated PC) — open / compare / filter / all again / 20 more |
| Fewer than requested, nothing fabricated | Passed (simulated PC) — "Only 3 of the 20 asked for…" |

### Tab isolation

| Test | Result |
|---|---|
| Open at least three tabs | Passed (real Chrome) |
| Close one specified tab; others stay open | Passed (real Chrome) — closed tab gone, other two present, window list unchanged |
| Close a tab by title or domain | Passed (simulated PC) — "close the tab containing flights" resolved against a fresh tab list |
| Several tabs match → ask | Passed (simulated PC) |
| Switch to a specific tab | Passed (real Chrome: `focus_tab`); "switch to gmail" Passed (simulated PC) |
| Closing a tab never invokes close-window | Passed (real Chrome + simulated PC + desktop widget test) |
| Closing the last tab keeps the window | Passed (real Chrome) — replacement tab opened first, same window id remains |
| Unsaved-work warning | Passed (real Chrome) — typed text blocks the close, `force` closes it; chat asks "Close it anyway?" (simulated PC) |
| Close duplicates; keep one and close others (with confirmation); reopen closed tab | Passed (simulated PC); reopen + pin + duplicate Passed (real Chrome) |

### Window controls

| Test | Result |
|---|---|
| Minimize, restore, maximize, full screen, exit full screen | Passed (real headless Chrome) — each state read back from `chrome.windows`; exit full screen returns to the state before (maximized) |
| Full screen does not close tabs or disconnect | Passed (real Chrome) — tab count unchanged; the next op still works |
| Close Window and Close Tab are different actions | Passed (real Chrome: closes only the second window; the first and its tabs remain) and desktop widget test |
| Mobile commands target the desktop browser | Passed (simulated PC) — the chat (same path for phone and desktop) dispatches to the conversation's browser PC; not run from a physical phone |
| A state the browser refuses is reported, not claimed | Passed (simulated PC) |

### Autonomous workflows

| Test | Result |
|---|---|
| Multi-step: search 20 → open first three in tabs → close old YouTube tab → full screen | Passed (simulated PC) — steps run in order, each after the previous result |
| Pause on failure, continue, cancel | Passed (simulated PC) |
| Search for a ticket (flights), missing date asked | Passed (simulated PC); live Google Flights **not executed** |
| Compare options / open cheapest | Passed (simulated PC) |
| Fill permitted fields | `type` by reference Passed (real Chrome, local page); sensitive fields refused Passed (real Chrome) |
| Pause before a consequential submission; resume after "yes" | Passed (simulated PC) — "click Book now" needs "yes, click it" |
| Verify the final booking page / confirmation number | **Not executed** — no real booking was made (and none would be without the user) |
| Recover when the browser disconnects | Passed (simulated PC) — `session_unavailable` message with reconnect / switch options |
| Site blocks automation | Passed (real Chrome) — Google CAPTCHA detected, DuckDuckGo challenge detected; reported, not bypassed |

## Bugs found by the real-browser tests and fixed

- A stray brace in `background.js` made the extension's service worker fail to load (plain `node --check` missed it; the
  module check is now part of the workflow).
- Chrome can swap a tab's id during navigation (`tabs.onReplaced`); the extension reported "tab closed". It now follows
  the swap.
- `chrome.windows.create` rejected an unknown `populate` option.
- Google's `/sorry/` "unusual traffic" page was not treated as a CAPTCHA.

## Needs the user's real browser

Live sites (Google, YouTube, Google Flights, shops, Upwork) were not driven in this run. To check them: reload the
extension v1.2 in a Chrome profile, pair it, say "browser automation" in the chat and try the examples in
`architecture.md`. Set `NEURODESK_LIVE=1` to run the live search test.
