# Form Automation + Email Module Audit

Audit date: 2026-11-23/24. Method: the files named below were read; behaviour claims come from reading them or from the test runs listed in
the QA report (`docs/FORM_EMAIL_QA_REPORT.md`). Anything not read is listed under "Not inspected".

## 1. Current architecture (as found)

| Layer | Where | Notes |
|---|---|---|
| Mobile / desktop apps | `neurodesk_mobile/lib`, `neurodesk_desktop/lib`, `neurodesk_web/lib` | Chat is the main surface; Tools screens call REST. Form review and questions are chat messages with buttons. |
| API | `neurodesk-backend/app/api/*` | FastAPI, SQLAlchemy, Alembic (`app/database/alembic/versions`, now 0014). |
| Chat pipeline | `app/services/orchestrator.py`, `conversation_service.py`, `form_service.handle`, `email_chat.handle`, `email_digest_chat.maybe_handle` | One chat pipeline; form and email handlers are called from it. |
| Tool registry / planner | `app/tools/registry.py`, `app/agents/tool_planner.py` | Validated tool definitions; the model never runs raw code. |
| Permission engine | `app/security/permission_service.py`, `app/api/permissions.py` | Categories incl. `email`; modes ask / always_allow / deny. |
| Browser automation | `neurodesk_browser_extension/*` (`form_ops.js`, `page_ops.js`, `background.js`), agent `/browser/op` | Extension in the user's own browser profile, not Playwright. |
| WebSocket | `app/websocket/manager.py`, `protocol.py` | `form.*` and `email_summary.*` events, ids and status only. |
| Agent (PC) | `neurodesk_agent/agent/*` | `form_files.py` (PC file checks), `mail_bridge.py`, `email_tool.py`. |

## 2. Form automation audit

| Component | File / class | State | Verdict |
|---|---|---|---|
| URL validation, SSRF, redirects | `form_service.validate_url` | Working (http/https, no private/loopback/metadata, redirects rechecked). | Reuse |
| Discovery / scraping / option extraction | `form_ops.js` + `form_service._discovered` | Working for native inputs, ARIA groups, Google-style lists, split dates. Real options only. Calendar-popup dates are manual. | Reuse |
| Field mapping | `form_values.py`, `form_service.match_field/parse_answers` | Working, confidence scored, low confidence flagged. | Reuse |
| Chat data collection | `_ask_field`, `_answer_question` | One field at a time with option buttons; skip rules. | Reuse |
| File upload | `form_files.py`, `form_service.add_attachment` | PC path, chat file, CV search; type/size allowlist. | Reuse |
| Conditional fields | re-read after fill (`_readback`) | Working; field list is refreshed from the page, not reused stale. | Reuse |
| **Multi-page navigation** | `_readback` -> `form_nav` | **Gap found:** after filling a middle page it clicked Next automatically; the user never reviewed or confirmed a page. | **Fixed** (section 6) |
| Per-page review | none before this change | Missing | **Added** |
| Final review, versioned approval, submit, verify | `_review`, `approve`, `submit`, `_submitted` | Working: hash-bound one-time approval (30 min), re-read before click, RESULT_UNKNOWN never retried. | Reuse |
| History | `form_sessions`, `form_fields`, `form_attachments`, `form_approvals` (migration 0007) | Working | Reuse |

State machine already persisted (`form_sessions.workflow_status`). Added `WAITING_FOR_PAGE_CONFIRMATION` and `NAVIGATING_NEXT_PAGE`.

## 3. Email audit

Three separate send paths existed, each with its own sender notion:

1. `mail_draft` + browser Gmail compose page (presses the page's Send button).
2. `mail_draft` "neurodesk" (server SMTP/Brevo, "<name> via NeuroDesk").
3. `mail_draft` "outlook" (PowerShell COM) and the Outlook summary tool.
4. `email_chat._oauth_reply/_oauth_send` (Gmail API, replies only).
5. `POST /email/send` — **a stub that wrote a log row and returned `"status": "sent"` without sending anything.**

Reading was already unified for Gmail OAuth accounts (`email_digest.py`: periods, IANA timezone, schedules, executions, idempotency key,
pause/resume/run-now, `email_summary.*` events). The mobile Tools screen already has "AI Email Summary" and schedules.

| Requirement | Found | Action |
|---|---|---|
| Composer and sending are one workflow | No (3 channels) | New `email_composer.py` + `email_drafts` / `email_send_records`; chat routes through it when a send-capable Google account exists |
| From = connected account | Not shown anywhere; neurodesk path used a shared address | Server sets From from the account row; client `from` ignored; draft card shows From |
| Same account reads and sends | Digest used `account_ids`; sends used a different path | Draft carries explicit `email_account_id`; account switch is an explicit button, never silent |
| Cc/Bcc/attachments | Not supported | Supported (validated, header-injection safe, own chat files only, size caps) |
| Reply/forward | Reply only (chat) | REST reply/forward drafts; reply keeps thread headers |
| Provider-verified send, no duplicates | Reply path verified; others did not | Unique idempotency key per draft version; uncertain result stored as `unknown`, never retried |
| Remove Outlook | Visible in Tools send-choice, quick action card, public site text, `outlook.read_mail` tool, chat route | Removed (section 6). No DB data referenced Outlook. |

Security findings: `/email/send` falsely reported success (**fixed**); Gmail tokens are Fernet-encrypted (`gmail_service`) and never returned by
`account_out`; email text is already fenced as untrusted data in `email_agent` / `email_digest`.

## 4. Existing endpoints relevant to this work

Form: `/form-automation/sessions…` (see `docs/form-automation/README.md`). Email: `/email/accounts`, `/email/summarize`, `/email/digest-schedules…`,
`/email/digest-executions/{id}`, `/email/browser-sessions`, `/email/policy`, `/gmail/connect|status|oauth/callback`, `DELETE /gmail/accounts/{id}`.
Mapping to the requested names: `/api/email/accounts` = `/email/accounts`; `/api/email/summaries` = `/email/summarize`; `/api/email/schedules` = `/email/digest-schedules`
(existing naming kept; no duplicate routes added).

## 5. Missing / not done (updated 2026-11-24)

- **Done since the first pass:** native composer, inbox/search, reading pane, reply/forward and Connect/Disconnect Gmail on mobile
  (`neurodesk_mobile/lib/features/tools/views/email_workspace.dart`) and desktop (`neurodesk_desktop/lib/features/email/views/email_workspace_screen.dart`,
  route `/email`, sidebar "Email"); folder/label summaries (`label` filter, `GET /email/accounts/{id}/labels`, chat wording "in the Clients label");
  inbox API (`GET /email/accounts/{id}/messages[/{mid}]`).
- **Second provider: not implemented, on purpose.** The only other realistic options are IMAP/SMTP (needs the user's password or an app password, which this
  project forbids) and Microsoft Graph (Outlook, which was requested to be removed). A provider is added only with real OAuth credentials and a live test;
  neither exists here. The adapter seam is `gmail_service` + `email_composer.can_send`; nothing in the UI hardcodes Gmail beyond the account kind `gmail_oauth`.
- **Real Gmail / real third-party forms: never run.** Google credentials are not configured in this environment; every Gmail call in the tests is simulated
  at `gmail_service._http`. Form tests use a simulated page plus the earlier real-Chrome local-page runs recorded in `docs/form-automation/README.md`.
- Attachment picking on mobile/desktop uploads through `/files/upload` (5 files, 15 MB each). Forward does not copy the original's attachments.
- "Mark important" and per-message "Summarize thread" buttons are not added.
- `outlook_mail` handler code in `app_chat.py`, `app_inventory_service.py` and the agent is unreachable (no tool, no chat route); left in place to avoid touching the agent.
- Known unrelated failure: mobile `test/visual/screens_shot_test.dart` `splash_*_320` (splash screen overflows by 15 px at 320 px width); not touched by this work.

Not inspected in depth: `schedules.py`, `background.js` internals.

## 6. Changes made

1. Form: `WAITING_FOR_PAGE_CONFIRMATION`/`NAVIGATING_NEXT_PAGE` states, `form_page_review` chat card, `confirm_page()`, chat phrase `confirm page`,
   `POST /form-automation/sessions/{id}/pages/confirm`, `GET …/pages`, events `form.page.review_ready|validated|navigation_started`.
   Editing the page while it waits refills and asks again; cancel never clicks Next.
2. Email: `email_composer.py`, `app/api/email.py` rewritten (drafts, send, reply, forward, send-records), migration `0014_email_composer.py`,
   `gmail_service.send_message/build_mime` (Cc/Bcc/attachments), `mail_draft.py` unified path with From line.
3. Outlook removed from: send choices, quick-action card, `outlook.read_mail` tool, chat route (now explains it is unsupported), UI labels and public text.
4. `/email/send` no longer claims to send.

## 7. Migration requirements

`0014` is additive (two tables). Rollback drops them. No Outlook data existed in the schema, so no retention plan is needed.

## 8. Recommended next steps

Native composer screens on mobile/desktop (Cc/Bcc/attach pickers), folder/label summaries, a second provider only once its OAuth and API are real.
