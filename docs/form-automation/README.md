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

## Added later
- **Earlier pages of a multi-page form can be edited**: `set <field> to …` on an earlier page goes back page by page (`form_nav back`), writes only the
  changed value, reads each page back, comes forward again and returns to the review with a new draft version (the approval is void). If going back fails
  the session says so and asks for a manual fix + `revalidate`.
- **Custom widgets**: Google-style drop-downs (`role=listbox/option`, ARIA comboboxes) are read with their options and chosen by their own step (`form_pick`: open,
  click the option, read back); a date asked as Month / Day / Year boxes is one `date` field (YYYY-MM-DD). Verified in real Chrome on a local page.
- **Saved details** (`form_profile_items`): `save for forms: Phone number: …`, `show my saved form details`, `forget saved <label>`, `save my details` (after a form),
  `use saved <label>`; REST `/form-automation/profile`; desktop "Saved details" dialog. Non-sensitive items the user allowed are filled and marked
  "(from your saved details)"; ID numbers, bank details etc. are flagged sensitive, hidden, and only used when asked for each time.
- **Templates** (`form_templates`): `save this form as a template <name>` stores which labels the saved details answer and which documents (CV, cover letter…)
  the form asks for, never answers; the next form on the same site applies it, re-reads the form, and needs review and approval again.
- **CV / document search**: `find my CV` (also resume, cover letter, transcript, certificate) searches only Documents, Desktop and Downloads (depth 3) by file
  name, never inside files, lists candidates, and attaches only the one you number (`use 2`), after the normal PC file checks.

## Tests (executed 2026-10-19)
Real Chrome 13 (incl. custom drop-down + split date), backend 63 form tests (`test_form_automation.py`, `test_form_extras.py`), agent `test_form_files.py` 5, desktop `form_screen_test.dart` 7.

## Known limits
Date pickers that open a calendar popup (not three boxes or a text box) still need manual input. Custom lists whose options are only created while open may not
be read. Going back needs the form's own Back button. Templates match by site and label wording. Not tried on real Google/Microsoft Forms.

## Per-page review (added 2026-11-24)
On a multi-page form each page is now **filled, read back, and shown for review before the form's Next button is pressed**:
`VALIDATING_FORM` -> `WAITING_FOR_PAGE_CONFIRMATION` (card "Page N review", buttons *Confirm page N* / *Cancel the form*) -> `NAVIGATING_NEXT_PAGE` ->
`DISCOVERING_FIELDS` (next page read) -> ... -> final review and the existing hash-bound approval.
- Chat: `confirm page` (also `next`, `looks good`), `set <field> to …` refills the page and asks again, `cancel the form` never clicks Next.
- REST: `POST /form-automation/sessions/{id}/pages/confirm` (409 if nothing is waiting, or the page has problems), `GET …/pages` lists every page read so far.
- Events: `form.page.review_ready`, `form.page.validated`, `form.page.navigation_started`.
- Editing an earlier page (walking back and forward again) does not ask for each page again; it returns to the final review with a new draft version.
