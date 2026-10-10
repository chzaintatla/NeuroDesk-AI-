# Email: how NeuroDesk reaches Gmail

## Browser-session mode (default, no Google Cloud setup)

NeuroDesk uses the Gmail accounts already open in the user's Chrome / Edge profiles, through the **NeuroDesk Browser Email** extension (`neurodesk_browser_extension/`, installed to `{app}\browser_extension`).

Connect a profile (desktop app → Settings → Browser email shows these steps, the pairing code and per-profile status):
1. In that profile open `chrome://extensions` (Edge: `edge://extensions`), turn on Developer mode, **Load unpacked** → the `browser_extension` folder.
2. Click the extension, enter the pairing code from the desktop app, name the profile (Work, Personal…).
3. Open Gmail in that profile.

How it works:
- Extension ⇄ `ws://127.0.0.1:8002/ext` (Python agent). Accepted only from a `chrome-extension://` origin, to the loopback host, with the current pairing code (`%LOCALAPPDATA%\NeuroDesk\browser_pair_code.txt`).
- Discovery: the extension lists open `mail.google.com/mail/u/<n>` tabs. The address is taken from Gmail's own tab title; if it is not there the account is shown as **unverified** (browser + profile + tab title) and is never auto-selected.
- Server: each account becomes a `browser_email_sessions` row with NeuroDesk's own id. Choice cards in chat show `#id · browser · profile · address|unverified`; the reply is matched by id. The choice is stored on the conversation (`conversations.email_session_id`) and reused until "switch email account".
- Reading: Gmail's own search (`after:<unix> before:<unix>` from the user's local-day boundaries, `-in:sent -in:chats`), paging with "Older" up to 100 conversations, `complete=false` when it stopped early. Gmail lists conversations, so counts are per conversation (said in the summary).
- Replying: opens the thread, Gmail's Reply, types the text, Send; **verified** only when the sent message appears in the conversation, otherwise reported as unconfirmed.
- Never read, sent or stored: cookies, local/session storage, tokens. The manifest has no `cookies` permission; the agent drops every field except `account_index, email, verified, tab_title, signed_in`.
- Session gone (profile closed, tab closed, extension disconnected, a different account now at that index): the task fails with "reconnect", the session is marked unavailable, and NeuroDesk does **not** switch to another account.

Limits (honest): Gmail's web page is not a published API; selectors (`tr.zA`, `span.bog`, `div.adn`, Reply/Send buttons) can change, in which case the extension returns a clear "ui_changed" error and nothing is sent. Dates are parsed from Gmail's English tooltips; in other UI languages `received_at` may be missing. Untested against live Gmail in this environment.

## Google sign-in mode (optional)

If the server has `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET` (OAuth "Web application", redirect `https://neurodeskai-backend.onrender.com/gmail/oauth/callback`) and the user connected an account (`GET /gmail/connect`), email requests use the official Gmail API instead (scopes: gmail.readonly, gmail.send, email; tokens encrypted with Fernet). Not exercised against Google here; covered by simulated tests.

## Sending policy (both modes)

- **confirm** (default): the reply is shown; it is sent only after the user says "send it".
- **auto**: `PUT /email/policy` with allowed recipients/@domains, max per day (≤50), expiry (≤30 days). Anything outside → shown for confirmation. A general request for autonomy never changes this.
