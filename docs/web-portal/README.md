# NeuroDesk Ai Web Portal

Flutter Web portal (`neurodesk_web/`) on top of the existing FastAPI backend (`neurodesk-backend/`). It adds a public website, a customer portal and an admin / support portal. It reuses the existing users, devices, notifications, JWT sign-in and e-mail OTP; nothing was duplicated.

## 1. Repository audit (what existed, what was added)

| Area | Found | Done |
|---|---|---|
| Auth | `/auth/*` (register + e-mail OTP, login, forgot/reset, JWT bearer, 30-day token) | Reused as is. Added a `suspended` check to login and `get_current_user`. |
| Users / devices | `users`, `devices` tables, `/devices/*` (register, list, revoke, pairing) | Reused. Added `users.role` and `users.status`. |
| Notifications | `notifications` table, `/notifications/*` | Reused for payment, subscription, support and announcement notices. |
| Support | `/support/messages` (JSON-lines file, no tickets) | Kept for the apps. New ticket system alongside it. |
| Subscriptions / payments | none | New (below). |
| Roles / admin | none | New: roles + `ADMIN_EMAILS` bootstrap. |
| Migrations | Alembic, `0001`–`0010` | `0011_web_portal` (additive only). |
| Theme | Mobile palette in `neurodesk_mobile/lib/core/theme.dart`, `app_colors.dart` | Web uses the app's real dark palette (`#0B0A22`, `#17153B`, `#6D4AFF`, `#8B5CF6`, `#B9A6FF`), not the placeholder colours of the brief. |
| State management | Riverpod (mobile) | Riverpod (web), only for the session. |

## 2. Payment model (bank transfer + receipt)

No card gateway. The customer pays by bank transfer and uploads a picture of the receipt; an admin compares it with the bank account.

1. Customer picks a plan and period (`POST /portal/subscription/payments`, multipart: `plan_id`, `billing_cycle`, `receipt` picture, optional `transaction_ref`, `payer_name`).
2. The amount is taken from the plan on the server. The request cannot set it.
3. The receipt is checked by its bytes (JPEG/PNG, 5 MB), stored under `MEDIA_DIR/portal/receipts/<random>`, and hashed. The same picture cannot be submitted twice (unless the first was rejected).
4. Status is `pending`. **Nothing is activated.** The customer sees "activated within 24 to 48 hours".
5. An admin opens Admin > Payments, sees the receipt, and **Approves** or **Rejects (with a reason)**.
6. Approve: subscription starts (or renews, or switches plan), an invoice number `ND-YYYY-NNNNN` is created, the customer is notified. Approving twice returns 409, so a double click cannot add two periods.
7. Reject: the reason is shown to the customer, who can upload a new receipt.

Bank account details shown to customers: **Admin > Payments > Bank account details** (stored in `portal_settings`). The code default is `DEFAULT_BANK` in `app/services/portal_service.py`.

### Subscription rules
- Statuses: `pending, trialing, active, past_due, cancelled, expired, suspended`.
- Each subscription stores a snapshot of the plan terms (`plan_snapshot_json`). Editing a plan raises its `version` and only affects new subscriptions.
- Same plan paid again = renewal (period added after the current end). A different plan replaces the current one.
- Customer cancel = `cancel_at_period_end` (plan stays until the paid period ends); resume undoes it.
- Expiry is applied when the subscription is read (no background job needed).
- Admin can grant a complimentary plan, extend, or cancel — each needs a reason and is audited. There is no endpoint that edits a payment's status.
- Entitlements (`GET /portal/me`, `GET /portal/subscription`): devices, AI requests, tasks, storage, browser automation, support level. **Enforced today:** the device limit on `POST /devices/register` for subscribers. The other limits are stored and reported but not yet enforced by the AI / task code.

### Plans (seeded on first start, editable in Admin > Plans)
Monthly only. **Pro $10** (the plan the mobile paywall sells, slug `pro`), **Plus $15** and **Business $20** (website only). Migration `0013` retires the old Starter plan on existing databases. Limits are placeholders, not commercial decisions. The mobile paywall reads the Pro plan's price, features and the bank details from the server, so an admin edits them in the portal and the app follows.

### First administrator
The first verified account that signs in to the **web portal** while no administrator exists becomes the super administrator (once; recorded in the audit log). **Sign in to the portal yourself right after the first deploy, before anyone else.** `ADMIN_EMAILS` still works as a fixed alternative.

### Feedback
Star ratings, bug reports and messages from the mobile app, the desktop app (Settings > Advanced > Send feedback) and the web Support page are stored and listed in Admin > Feedback with the average rating.

## 3. Roles

| Role | Can |
|---|---|
| `user` | Own profile, subscription, payments, devices, tickets |
| `support` | Ticket queue only (reply, internal notes, status, assign) |
| `admin` | Everything in `/portal/admin/*` except changing roles |
| `superadmin` | Also changes roles |

- The role is read from the database on every request (`app/api/portal_deps.py`). The browser's menu is cosmetic.
- First admin: put the e-mail in `ADMIN_EMAILS` (comma separated). That verified account is always super administrator. Others are promoted from Admin > Users.
- Suspended users cannot sign in or call the API.
- Admins cannot suspend or demote themselves; only a super admin can act on a super admin.

## 4. Frontend routes

Public: `/`, `/features`, `/pricing`, `/documentation`, `/documentation/:slug` (shortcuts `getting-started`, `installation`, `commands`, `security`, `troubleshooting` redirect to the real articles), `/faq`, `/contact`, `/login`, `/register`, `/forgot-password`, `/privacy`, `/terms`.
Customer (`/app`): `/app`, `/app/subscription`, `/app/billing`, `/app/devices`, `/app/support`, `/app/support/new`, `/app/support/:id`, `/app/notifications`, `/app/profile`.
Admin (`/admin`): `/admin`, `/users`, `/plans`, `/subscriptions`, `/payments`, `/tickets`, `/tickets/:id`, `/docs`, `/announcements`, `/system`, `/audit`.

## 5. API (prefix `/portal`)

Public: `GET /plans`, `/docs`, `/docs/search?q=`, `/docs/{slug}`, `POST /docs/{slug}/feedback`, `GET /faqs`, `/announcements`.
Signed in: `GET /me`, `/dashboard`, `/payment-info`, `/subscription`, `POST /subscription/payments|cancel|resume|trial`, `GET /payments`, `/payments/{id}/receipt|invoice`, `POST /change-password`, tickets: `POST|GET /tickets`, `GET /tickets/{id}`, `POST /tickets/{id}/messages|reopen|rate`, `GET /tickets/attachments/{message_id}`.
Staff (`/portal/admin`): tickets `GET /tickets`, `GET /tickets/{id}`, `POST /tickets/{id}/messages` (`internal=true` = internal note), `PATCH /tickets/{id}`, `GET /staff`.
Admin (`/portal/admin`): `GET /stats|system|audit`, users (`GET /users`, `/users/{id}`, `POST /users/{id}/suspend|reactivate|revoke-devices|reset-password`), `PUT /users/{id}/role` (super), plans (`GET|POST /plans`, `PUT /plans/{id}`, `POST /plans/{id}/archive`), subscriptions (`GET /subscriptions`, `POST /subscriptions/grant`, `/{id}/extend`, `/{id}/cancel`), payments (`GET /payments`, `/payments/{id}/receipt`, `POST /payments/{id}/approve|reject`), `GET|PUT /settings/bank`, docs CMS (`GET /docs`, `GET /docs/articles/{id}`, `POST /docs/categories`, `POST|PUT /docs/articles`), `GET|POST /faqs`, `PUT|DELETE /faqs/{id}`, announcements (`GET|POST /announcements`, `PUT|DELETE /announcements/{id}`).
Lists are paginated (`page`, `page_size`). Uploads, payments, tickets and password changes are rate limited (in memory, per process).

## 6. Run and deploy

Backend (adds nothing to `requirements.txt`; migration `0011` runs on start):
```powershell
$env:ADMIN_EMAILS = "you@example.com"
$env:CORS_ORIGINS = "https://portal.example.com"   # the web portal's address
```
Web:
```powershell
cd neurodesk_web
flutter build web --release --dart-define=API_BASE_URL=https://your-backend
```
Host `build/web` on any static host with a fallback to `index.html` (so `/pricing` works on reload). Uploaded receipts and ticket pictures live in `MEDIA_DIR` (`media/portal/...`); on a host with a throw-away disk (e.g. Render free tier) mount a persistent disk or move them to object storage before real use.

## 7. Tests run

- Backend: `neurodesk-backend/tests/test_portal.py` (26 tests: plans, payment → approval, double approval, duplicate receipt, receipt validation, server-side amount, ownership of receipts and tickets, plan snapshots, cancel/resume/expiry, device limit, grants needing a reason, role protection, suspension, `ADMIN_EMAILS`, internal notes hidden, ticket lifecycle, docs CMS + sanitising, announcements, bank details, password change). Full backend suite: 862 passed, 1 skipped.
- Web: `flutter analyze` (info-level notes only), `flutter test` (6 tests: signed-out redirect, user kept out of `/admin`, support limited to tickets, docs shortcuts, tables become cards on a phone, helpers), `flutter build web`.
- Manual in the browser against a local backend: sign in, dashboard, subscribe dialog with the bank details, admin payments list, receipt picture loads, approve → the customer's subscription became active with an invoice number.

## 8. Known limitations

- The receipt/ticket file **picker was not driven in the browser** (a native file dialog); the upload endpoints are covered by backend tests.
- Sign-in token is a bearer token kept in the browser's storage (the backend's existing design, no cookies). HTTP-only cookies + CSRF would need backend changes. No MFA for admins yet.
- No payment gateway, webhooks or refunds: by design, payments are verified by hand. The amount cannot be matched against the bank automatically.
- Entitlements other than the device limit are reported but not enforced in the AI / task paths.
- Device rename is not offered (the backend has no rename endpoint); revoke works.
- Profile picture upload is only in the mobile app. Documentation images (upload) are not built; articles are Markdown text.
- System page shows API, database, device and queue figures; WebSocket / background-job status is not reported by the server.
- Rate limits are per process (use a shared store if you run several workers).
- The Privacy and Terms pages are templates and need legal review.
