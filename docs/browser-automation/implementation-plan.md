# Browser Automation — Implementation

## Audit (before this work)

- `browser.open` / `browser.search` / `browser.list_profiles` in the registry opened a browser by script; no control of
  tabs, windows or pages; the desktop `/browser` page was a generic quick-actions list; guided "browser" flows in
  `app/api/flows.py`.
- The NeuroDesk extension (Gmail only) and the agent bridge (`ws://127.0.0.1:8002/ext`) existed from Phase 6 and were
  reused.

## What was built

| Area | Files |
|---|---|
| Extension v1.2 (general browsing) | `neurodesk_browser_extension/background.js` (`browse()`), `page_ops.js`, `manifest.json` (+`identity`, `identity.email`, `sessions`, all http/https hosts) |
| Agent | `agent/services/browser_discovery.py`, `agent/main.py` `POST /browser/op` |
| Backend | `app/services/browser_chat.py` (chat rules, results, tabs, windows, workflows, on_result), migration `0005_browser_session`, `commands.py` / `dispatch_service.py` hooks, permission actions, 22 registry tools, orchestrator passes the chat's profile |
| Desktop | `agent_provider.dart` `_runBrowserOp` (auto-starts the agent), `features/browser/browser_screen.dart` (profiles, status, toolbar with separate page / tab / window groups, address + search box, results, tabs panel, screenshot preview) |
| Mobile | Home tile "Browser" starts browser automation in the chat; results, profile cards and confirmations arrive as chat messages |
| Removed | browser guided flow in `flows.py` (the chat handles it) |

## Phase order used

1. Discovery + profile cards + session per conversation.
2. Navigation, tabs, page snapshot / click / type, guards.
3. Search extractors (web, YouTube, shopping, flights, Upwork), media control, screenshots.
4. Tab isolation and window controls (separate actions), unsaved-input protection, last-tab handling.
5. 20-result web search (multi-page, dedupe, page type), open-many, compare-list, filter, more, recommendation.
6. Multi-step workflows (plan, run, pause, continue, cancel).
7. Registry tools, desktop screen, mobile tile, tests, docs.

## Still to do by the user / later

- Reload the extension (v1.2) in each Chrome / Edge profile: new permissions (`sessions`, all sites) need approval.
- Rebuild the installer agent (`NeuroDeskAgent.exe`) so the installed agent has `/browser/op`.
- Firefox: no add-on yet.
- Train / bus / event / movie ticket sites: handled as web search + open + page actions; there are no site-specific
  extractors beyond Google Flights.
