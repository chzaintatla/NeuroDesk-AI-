# Email composer (one workflow for new mail, replies and forwards)

Code: `app/services/email_composer.py`, `app/api/email.py`, tables `email_drafts` / `email_send_records` (migration 0014).

## Rules
- **From** is the connected Google account's own address, set by the server. A `from` sent by a client is ignored.
- Every draft has an explicit `email_account_id` (one of the user's own). Changing it re-derives From. Nothing switches accounts silently.
- Sending needs `{"version": N, "approve": true}` for the version the user reviewed; any edit bumps the version, so an old approval cannot send a new text.
- One draft version is sent once (unique idempotency key). A dropped connection leaves `unknown`; it is **not** retried, and the user is told to check Sent.
- "Sent" is reported only after Gmail accepted the message; `verified` means Gmail's SENT label confirmed it.
- The permission category `email` set to `deny` blocks sending. Accounts connected without the `gmail.send` scope cannot send (re-connect asks for it).
- Attachments are the user's own chat files (max 5, 15 MB each, 24 MB total). Addresses are validated; line breaks in addresses/subject are rejected.

## API
`POST /email/drafts` · `GET /email/drafts` · `GET|PATCH /email/drafts/{id}` · `POST /email/drafts/{id}/cancel` · `POST /email/drafts/{id}/send` ·
`POST /email/messages/{message_id}/reply` · `POST /email/messages/{message_id}/forward` · `GET /email/send-records`.
Errors: `{"detail": {"code", "message", "recoverable", "retry_safe"}}` — codes include `ACCOUNT_REQUIRED`, `INVALID_RECIPIENT`, `APPROVAL_REQUIRED`,
`DRAFT_CHANGED`, `EMAIL_ACCOUNT_UNAUTHORIZED`, `EMAIL_RATE_LIMITED`, `SEND_REJECTED`, `SEND_RESULT_UNKNOWN`, `ATTACHMENT_UNAVAILABLE`, `PERMISSION_DENIED`.
`POST /email/send` (old) now only creates a draft and answers `"sent": false`.

## Chat
"Send an email to Ali …" shows **From / To / Subject / Body**, with *Approve and send*, *Cancel* and, when several accounts are connected,
*Use other@account* buttons. Typing a change ("make it shorter") rewrites the draft and asks again. When no Google account is connected the older
browser-Gmail and NeuroDesk-mail channels are used (From is shown for NeuroDesk mail as "replies go to you").

## Summaries and schedules
Unchanged and already built on the same accounts: `docs/email-digest.md` (today, yesterday, a date, week/month, custom range, unread, sender, keyword;
user timezone with DST; schedules with pause/resume/run-now; delivery into the chat; idempotent runs). Outlook is no longer supported anywhere.

## Apps
- Mobile: Tools > **Email Workspace** (accounts with Connect/Reconnect/Disconnect, Inbox with search and folder chips, reading screen with Reply / Reply all / Forward,
  composer with From fixed to the account, Cc/Bcc, attachments, Save draft, Review and send, result/uncertain-result screen) and Tools > **AI Email Summary**
  (now with a folder/label picker when one account is chosen; schedules keep the label).
- Desktop: sidebar **Email** (`/email`): same functions in a list + reading/composer layout, plus an AI Email Summary dialog.
- Connecting opens Google's own sign-in page in the system browser (`GET /gmail/connect` -> `auth_url`); the app refreshes the account list when it comes back.

## Inbox and labels API
`GET /email/accounts/{id}/messages?q=&label=&limit=&page_token=` (metadata only, newest first; `q` uses Gmail search syntax) ·
`GET /email/accounts/{id}/messages/{message_id}` (text + attachment names) · `GET /email/accounts/{id}/labels`.
Summaries accept `filters.label` (and schedules store it): `label:project-x` is added to the Gmail query; the value is stripped of quotes/operators first.
