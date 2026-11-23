# AI Email Summaries and Scheduled Digests

One pipeline (`neurodesk-backend/app/services/email_digest.py`) serves the chat, the Mail screen
(Tools → AI Email Summary) and Schedules (Schedules → New → Email Summary).

```
chat text / Mail screen / schedule
  -> email_digest_parser (period, filters, account hint, recurrence)
  -> resolve_accounts (asks when several; only the user's own)
  -> retrieve (paged, deduplicated, half-open period)
  -> build_threads -> chunked AI summary -> verify against the records
  -> format_digest -> deliver (persisted chat message) + email_summary.* WebSocket events
```

## What works with which account
| Account kind | Chat summary | Schedule |
|---|---|---|
| Gmail connected with Google sign-in (OAuth) | yes | yes (runs on the server) |
| Gmail tab in a browser profile (extension) | existing chat flow only | no (needs the PC online) |
| Outlook / Microsoft Graph | not implemented | not implemented |

## API (all need a signed-in user; other users' ids answer 404)
`GET /email/accounts`, `GET /email/accounts/{id}`, `POST /email/summarize`, `POST /email/summarize/preview`,
`GET|POST /email/digest-schedules`, `GET|PATCH|DELETE /email/digest-schedules/{id}`,
`POST .../pause|resume|run-now`, `GET .../executions`, `GET /email/digest-executions/{id}`.
Errors: `{"detail": {"code": "EMAIL_ACCOUNT_UNAUTHORIZED", "message": "..."}}`.

## Guarantees
- Read-only: only Gmail list/get calls; a test asserts no non-GET request is made.
- Periods are half-open `[start, end)` in the schedule's timezone (IANA name preferred, so daylight saving is right)
  and are resolved when the run happens, not when the schedule is created.
- `email_digest_executions.execution_key` is unique: a slot cannot be delivered twice after a retry or restart.
  A slot missed by more than 6 hours is recorded as `missed`; a run interrupted by a restart is closed as failed, not repeated.
- Email text is untrusted data: cleaned, redacted (card numbers, passwords, keys), wrapped in a marked block;
  the model's reply is parsed into fixed fields only. Emails containing instructions aimed at an AI are flagged in the summary.
- Coverage is reported (retrieved / AI-summarised / failed) and incomplete coverage is stated in the summary.
- Execution rows hold counts and structured summaries, never email bodies; they are purged after 90 days.

## Known limits
- Connecting Gmail requests `gmail.readonly` and `gmail.send` (the send scope belongs to the existing reply feature);
  summaries only use read endpoints.
- Attachment contents are not read; only names, types and sizes are listed.
- No cross-run summary cache is kept (so no cross-user leakage is possible).
