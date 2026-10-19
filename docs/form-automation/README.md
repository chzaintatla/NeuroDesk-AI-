# Form Automation

## Flow
Chat or `POST /form-automation/sessions` → validate URL (http/https, no private/loopback/metadata IPs, redirects re-checked) → open in the chat's browser profile
(the NeuroDesk extension, `form_ops.js`) → read the form (`form_schema`) → map what the user said (`Label: value` lines, a lone email) → ask for what is
missing and for files → fill (`form_fill`, never submits) and attach (`form_attach`) → read back and validate → editable review → **versioned one-time approval**
→ re-read the form → submit → verify the page → COMPLETED / VALIDATION_FAILED / RESULT_UNKNOWN / BLOCKED.

## Where
- Extension: `neurodesk_browser_extension/form_ops.js` (+ ops in `background.js`). Reads native inputs, ARIA radio/checkbox groups (Google/Microsoft-Forms style);
  password / payment / one-time-code fields are reported and never filled. Custom drop-down lists are reported as "fill by hand".
- Agent: `agent/services/form_files.py` + `/browser/op` (`file_check`, `form_attach`): a PC path is opened only on the PC; folders, renamed programs,
  files over 10 MB and types outside the allowlist are refused; the form's `accept` rule is enforced; chat files are downloaded with the user's token.
- Backend: `app/services/form_service.py` (state machine, mapping, validation, approval, submission), `app/api/form_automation.py`, tables
  `form_sessions / form_fields / form_attachments / form_approvals` (migration 0007).
- Desktop: "Fill a Form" screen (`features/browser/form_screen.dart`): editable review, file replace, revalidate, approve-and-submit with confirmation.
  Mobile: the review, questions, approval and result are chat messages (no separate screen).

## Endpoints (`/form-automation`)
`POST /sessions`, `GET /sessions`, `GET /sessions/{id}`, `POST …/discover` (retry), `GET …/fields`, `PATCH …/fields/{key}`, `POST/DELETE …/attachments`,
`POST …/validate`, `GET …/review`, `POST …/approve {draft_version, final_confirm}`, `POST …/submit`, `POST …/cancel`, `GET …/result`.
The backend itself rejects: stale draft versions, unapproved / expired / already-used approvals, a changed draft (hash mismatch), double submit,
and other users' sessions (404).

## Safety rules enforced
- Approval = hash of {domain, url, draft version, every value, every file}; any edit/file change voids it; one-time; expires in 30 min.
- Just before the click the form is re-read: other domain, changed value, vanished field, CAPTCHA/sign-in → nothing is sent.
- A submit with no clear answer is RESULT_UNKNOWN and is never retried; "check the result" only reads the page.
- Forms with a declaration/agreement need an explicit final confirmation. Page text is data: it cannot trigger fill or submit.
- WebSocket events (`form.*`) carry ids and status only, never field values.

## Tests (executed 2026-10-19)
- Real Chrome (extension + local test form): schema of every field kind, fill + read-back, file attach, submit + confirmation, missing required field not confirmed — 4 tests.
- Backend: `tests/test_form_automation.py` 51 passed (browser simulated). Agent: `test_form_files.py` 4 passed. Desktop: `form_screen_test.dart` 6 passed.
- Not executed: real third-party forms (Google/Microsoft Forms), a real phone, a real UAC-free end-to-end run through the desktop app.

## Known limits
Multi-page forms: later pages work, but fields on earlier pages can no longer be edited. Custom widgets (date pickers, Google-style drop-downs) may need manual
input. Drafts survive in PostgreSQL; the browser tab must still be open (else retry re-reads the form). Reusable profile vault, templates and CV search from the
prompt are not implemented.
