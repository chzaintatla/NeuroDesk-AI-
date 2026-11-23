# Form + Email QA report (2026-11-24)

All numbers below are from runs in this repository on this PC. Nothing was run against real Gmail or real third-party forms.

| Area | Status | Evidence |
|---|---|---|
| Existing implementation audit | Completed (depth stated in doc) | `docs/FORM_EMAIL_MODULE_AUDIT.md` |
| Per-page form review/confirm | Completed and verified (simulated browser) | `tests/test_form_automation.py`, `test_form_extras.py`: 72 passed |
| Form scraping / options / multi-page / final approval | Existing; re-run | same 72 tests; earlier real-Chrome local-page runs in `docs/form-automation/README.md` |
| Real third-party forms | Not run | no access |
| Gmail connection (OAuth) | Implemented, not verified against Google | `tests/test_phase6_gmail_oauth.py` (simulated Google); no credentials here |
| Other provider | Not implemented | see audit section 5 |
| Outlook UI removal | Completed and verified | `test_mail_draft.py::test_outlook_is_no_longer_a_way_to_send`; grep of `lib/` shows only a release-note line and an unreachable agent op |
| Unified From / composer / send | Completed and verified (simulated Gmail) | `tests/test_email_composer.py` 16 passed, `test_mail_draft.py` |
| Duplicate-send, unknown result, stale version, other-user isolation | Completed and verified | same file |
| Reply / forward | Completed and verified (simulated) | same file |
| Inbox / search / read | Completed and verified (simulated) | same file |
| AI Email Summary, date ranges, timezone, schedules | Existing; re-run | `tests/test_email_digest.py` (63 passed with labels) |
| Folder / label summaries | Completed and verified (simulated) | `tests/test_email_labels.py` |
| Mobile UI (workspace, inbox, composer) | Implemented; widget-tested | `test/email_workspace_test.dart` 3 passed; `flutter analyze lib/features/tools`: 1 pre-existing info |
| Desktop UI | Implemented; widget-tested | `test/email_workspace_test.dart` 3 passed; full desktop suite 171 passed (route included in light/dark/Urdu/narrow smoke test) |
| Real device / real window visual check | Not done | no screenshots taken |
| Database migration | Added, run via tests' create_all; alembic upgrade not executed | `0014_email_composer.py` |
| Backend suite | 980 passed, 1 skipped (run before the inbox/label additions); the 4 email files + digest re-run after: 95 passed | `pytest tests` |
| Mobile suite | 316 passed, 2 failed | failures are `splash_*_320` overflow in the splash screen, unrelated to this work |
