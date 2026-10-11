# Browser Automation — Security

| Rule | How it is enforced |
|---|---|
| No cookies, storage or session secrets copied anywhere | The extension has no `cookies` permission and never reads storage; results carry only page-visible data (titles, URLs, text). Discovery reads profile names and the browser's own sign-in address only. The conversation stores the extension install id and a label. |
| The LLM never runs arbitrary JavaScript, shell or Python in the browser | The agent accepts only the ops in `_BROWSER_OPS` (anything else → 400); page actions are fixed functions in `page_ops.js`; registry browser tools build `browser_op` plans, never scripts; `launch` uses an argument list and validates profile ids and URLs. |
| Only web pages | `navigate` / `new_tab` accept http(s) only (`file:`, `javascript:` refused) in the extension, the registry and the agent launcher. |
| No passwords, card numbers or OTPs typed | `typeRef` refuses password, `cc-*`, one-time-code and card/CVV/IBAN/OTP fields; the snapshot marks them; the chat says to enter them yourself. |
| No CAPTCHA / login / MFA bypass | The page guard detects CAPTCHA, Google's "unusual traffic" page, DuckDuckGo's bot challenge, login and consent screens; the chat asks the user to complete them. Web search falls back to another engine but never solves a challenge. |
| No purchase, payment, booking, submission, application or message without explicit authorization | Clicks on elements whose name matches buy / pay / book / reserve / submit / send / apply / delete / connects … need "yes, click it" in the chat. Flight and shopping results say nothing is bought or booked without the user. |
| Destructive browser actions confirmed | `close_window` always asks (shows the tab count); closing several tabs ("keep Gmail and close the others") lists them and asks; a tab with typed text asks before closing. `close_tab` can never close a window. |
| Page content is untrusted | Summaries / proposals / recommendations wrap page text or result descriptions as data and instruct the model to ignore instructions in them; AI recommendations are labelled separately from search results. |
| No fabricated results | Results are only what the page showed; fewer than asked are reported; prices are "as shown when checked"; no currency conversion; result pages are not called verified unless opened. |
| Upwork | Proposals use placeholders for experience; nothing is submitted, sent or spent (Connects) without "yes". |
| Wrong account | Gmail tabs are checked against the expected address; a disconnected profile reports `session_unavailable` and asks to reconnect or switch — never silently uses another profile. |
| Permission engine | Category `browser`; actions: open / search / back / close / list / window (safe), read (default: sensitive), click / type / select (sensitive), `close_window` (sensitive); registry `browser.close_window` risk dangerous. |
| Local only | The agent listens on 127.0.0.1; the extension pairs with a code and checks the origin. A desktop screenshot preview (`local_preview`) is returned only to the local desktop app; screenshots for the chat are uploaded as attachments and only their id is returned. |
| Test-only hook | `globalThis.neurodeskHandle` in the extension service worker is reachable only through DevTools on that worker (used by the Chrome tests); web pages cannot reach it. |
