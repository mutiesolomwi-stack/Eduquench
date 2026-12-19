# Eduquench (MVP build)

Next.js 16 (App Router) + Supabase + Daraja. Build plan: week 1 trust layer, week 2 payments, week 3 attendance, week 4 polish.

## Run it
```bash
npm install
cp .env.example .env.local      # fill in Supabase and Daraja sandbox values
supabase start && supabase db reset   # applies supabase/schemas/*.sql in order
npm run dev
```
Tests: `npm test` (logic, no network) and `npm run test:db` (spins up a throwaway Postgres, applies the schema, runs policy tests).

## What exists
| Area | Where | Verified how |
| --- | --- | --- |
| Schema, row-level security, hash-chained audit log, `compute_attendance`, `confirm_payment` | `supabase/schemas/01-09` | Postgres 16 tests (`npm run test:db`) |
| Meeting links hidden from the Data API, single-use join tokens, device binding and approval | `09_gateway_and_rpc.sql` | Postgres tests |
| Invitations, join-request approval, free-access grants (reason required; late payment system-admin only) | `10_onboarding.sql` | Postgres tests |
| Sign-up profile rules, guardian consent at enrolment, notification outbox with retries, connection-problem claims, access-link and code redemption, class / fee plan / holiday / timetable setup (skips holidays, EAT, idempotent), session cancel | `11_mvp_additions.sql` | Postgres tests (50+ checks) |
| Rotating code, challenge planner, Daraja callback checks, credentials, outbox retry rules, CSV, six report builders, PDF, admin-MFA rule | `lib/` | `npm test` (74 tests, no network) |
| Join gateway, code, heartbeat, checks, window open/close, override, devices, claims, invitations, exemptions, STK push and callback, reports (CSV and PDF), push subscribe, jobs | `app/api/` | Written; exercised by the Playwright specs, **not yet run** |
| Pages: sign-up, sign-in, join link with consent, student dashboard (join, pay, live code and checks, claims, push set-up), notifications, access link + QR, access code, classes, class setup (fees, timetable, join link, reports), approvals, reviews (claims and devices), reports, school overview, audit viewer, admin MFA | `app/` | Written, **not yet rendered** |
| Phone one-time codes (Africa's Talking SMS, hashed codes, 3 per hour, 5 tries, 10 min expiry; joining a class needs a verified phone), pasted M-Pesa SMS lookup (look-up only, never grants access), bulk CSV invitations (500 per file, one shared 14-day link, email or SMS), Google Meet creation (OAuth, encrypted refresh token, no attendees invited), live roster and Realtime Broadcast on private channels | `12_phone_receipts_imports_google_live.sql`, `lib/sms`, `lib/phone`, `lib/import`, `lib/google`, `lib/realtime`, `lib/crypto-box.ts` | Postgres tests (`07_*`) and 25 more Node tests with injected fetch; the live Google, Africa's Talking and Realtime services were NOT called here |
| Student device screen (list, request this device, cancel a pending request; readable device names), Paybill payments from the M-Pesa menu (personal account reference per student and class, Daraja validation and confirmation callbacks, unsigned-callback defences, held-payment queue with match and refund flag for admins) | `13_devices_and_c2b.sql`, `lib/payments/c2b.ts`, `lib/device*.ts`, `app/(student)/devices`, `app/(school)/unmatched`, `app/api/daraja/[secret]/c2b` | Postgres tests (`08_*`), 7 more Node tests, e2e spec written but not run; Daraja C2B was NOT called |
| Refund workflow (request by payer, teacher, school admin or system admin; teacher first approval; system admin final approval by a different person; payout recorded with the M-Pesa reference; ledger reversal; access revoked on a full refund; partial refunds; held Paybill money paid back) | `14_refunds.sql`, `lib/refunds.ts`, `app/(student)/refunds` | Postgres tests (`09_*`), 1 more Node test, e2e spec written but not run |
| Parent portal (school admin issues a one-time 7-day link per child under 18, up to 4 parents per child; parent signs up, confirms phone, sees read-only attendance by class, recent and upcoming lessons and receipts; access ends when the child turns 18; admin can remove a parent) | `15_parent_portal.sql`, `app/(parent)/parent`, `app/(public)/guardian-join`, `app/(public)/guardian-sign-up`, `app/(school)/guardians` | Postgres tests (`10_*`), e2e spec written but not run |
| Certificates with QR check (teacher or school admin issues one to an approved student who meets a chosen attendance rate of 50 to 100%; 12-character public code; PDF with QR; public check page shows only name, class, school and date, shortened name for under-18s; withdrawal with a reason; audited) | `16_certificates.sql`, `lib/certificates`, `app/(public)/verify`, `app/(student)/certificates`, `app/(teacher)/classes/[id]/certificates`, `app/api/certificates` | Postgres tests (`11_*`), 1 more Node test, e2e spec written but not run; the PDF was NOT generated here (`pdf-lib` and `qrcode` are not installed) |
| School analytics (students, classes, sessions held, overall and per-class attendance, 8-week trend, money collected, refunded and net for 6 months, learners under 60% after 3 lessons; school admins see their school, system admins any) | `17_analytics.sql`, `app/(school)/analytics` | Postgres tests (`12_*`), e2e spec written but not run |
| Excel (.xlsx) download for all six class reports, beside CSV and PDF (own dependency-free writer: bold frozen header, column widths, text stored as text so names can never run as formulas, numbers stay numbers; every export audited) | `lib/reports/xlsx.ts`, `app/api/reports/[kind]` | 3 Node tests including a read-back with a real spreadsheet reader (openpyxl); not opened in Excel itself |
| Class chat (teacher and school-admin announcements, class discussion, 2000-character limit, 10 messages a minute per person, students shown to each other as first name and last initial; moderators hide a message with a reason and mute or unmute a student; live nudge plus 8-second polling; every hide and mute audited) | `18_class_chat.sql`, `app/(student)/chat`, `components/chat-refresh.tsx` | Postgres tests (`13_*`), e2e spec written but not run |
| Private messages (a thread per student and class: the student writes to the class teachers, any teacher replies; school admins can read for safeguarding, the screen says so and each admin opening of a thread is audited (once a day per admin and thread); unread counts for staff and student; 2000 characters, 10 a minute) | `19_private_messages.sql`, `app/(student)/chat/[classId]/messages` | Postgres tests (`14_*`), e2e spec written but not run |
| Automatic refund payout (Daraja B2C): after both approvals a system admin presses one button; one attempt at a time; clear refusal can be retried; no answer or network error is held as "unknown" and never re-sent until an admin checks the statement and says so; result marks the refund paid only from a listed Safaricom address with the matching amount; a late success after a manual record is flagged as a possible double payment; manual "record the reference" still works and is the default until B2C is configured) | `20_auto_payout.sql`, `lib/payments/b2c.ts`, `app/api/daraja/[secret]/b2c`, `app/(student)/refunds` | Postgres tests (`15_*`), 5 Node tests (certificate encryption round trip, outcome classes, result parsing); NEVER sent a real or sandbox payout |
| Chat file attachments (pictures PNG/JPEG/WebP and PDF, 4 MB at most; type decided by the file's first bytes, SVG and Office files refused; private Storage bucket, bytes served through the app only to people who may read that class chat; a hidden message hides its file; uploads limited to 10 an hour; unattached files cleaned up daily) | `21_chat_files.sql`, `lib/files/chat-file.ts`, `app/api/chat-files/[id]`, chat page and action | Postgres tests (`16_*`), 2 Node tests for the type check and names, e2e spec written but not run; never uploaded to real Supabase Storage |
| End-to-end flows: payment and join, attendance and override, onboarding, security | `tests/e2e/`, `supabase/seed.sql` | Seed validated on Postgres; specs syntax-checked, **not yet run** |

## Run the browser tests
```bash
supabase start && supabase db reset      # loads supabase/seed.sql (test accounts, password Passw0rd!test)
npx playwright install chromium
npm run e2e
```
Set `DARAJA_CALLBACK_SECRET`, `SUPABASE_SERVICE_ROLE_KEY` and the public Supabase variables in `.env.local` first. The flows never call Daraja: they post the callback themselves.

## New settings (see `.env.example`)
`AT_USERNAME`, `AT_API_KEY` (use `AT_SANDBOX=1` and username `sandbox` to test), `OTP_PEPPER`, `GOOGLE_CLIENT_ID`, `GOOGLE_CLIENT_SECRET`, `TOKEN_ENC_KEY`. `OTP_TEST_MODE=1` fixes every code to 123456 for local and browser tests and is ignored in production. In Supabase, turn on Realtime and keep "Allow public access" for channels OFF so only the policies in migration 12 apply. In Google Cloud, enable the Calendar API and add `APP_URL/api/google/callback` as a redirect URI. Meet links made this way may put students in the lobby: the teacher admits them, or sets the meeting to open access in Google.

## Paybill notes
Enable C2B on the shortcode with Safaricom, then run the register job once after each deploy. Money that cannot be matched (wrong amount, unknown account number, student no longer approved, or a callback from an address not in `SAFARICOM_IPS`) is held, the student is told, and a school admin matches it or flags a refund at `/unmatched`. Payments with an unknown account number can be matched by a system admin only. Safaricom's real C2B payloads and source addresses must be confirmed in the sandbox before go-live.

## WhatsApp notifications (Meta Cloud API)
Off until `WHATSAPP_*` is set (see `.env.example`). Opt-in only: a person turns it on in Notifications, and only with a verified phone. Changing the phone number switches it off; replying STOP switches it off and is audited. Only payment receipts, held payments and refund updates go out, at most 10 a day per person, as an approved template (`{{1}}: {{2}}`). Access packs, links and codes are never sent on WhatsApp. Webhook: `APP_URL/api/whatsapp/webhook` (subscribe to "messages"); every POST must carry a valid `X-Hub-Signature-256`.

## Virus scanning of chat files
Off until `FILE_SCAN_ENABLED=1` and `VT_API_KEY` are set. Then every new file starts as "pending" and nobody can open it, not even the sender, until a scan (run each minute by `/api/jobs/scan-files`) says clean. A file flagged by one engine as malicious (or three as suspicious) is never served, its bytes are deleted, the sender is told and the event is audited. A file the scanner cannot judge after many tries stays blocked. **Privacy:** VirusTotal shares files it has not seen before with security vendors; the app looks the file's hash up first and uploads only unknown files. Files uploaded before scanning was switched on are not scanned. A teacher or admin can press "Check again" on a file stuck in "error" (audited).

## Blocked words in chat
School admins keep a word list under "Blocked words". A student message containing a listed word (whole word, any case, up to 40 characters, 200 words per school) is refused in class chat and in private messages, without saying which word. Teachers and admins are never blocked. Changes are audited. It is a basic net: spelling tricks (l33t, spaced letters) get through.

## Platform reconciliation (Google Meet)
After a Meet lesson made through Eduquench ends, a job (`/api/jobs/reconcile`, every 10 minutes, up to 3 days back) reads who joined from the Google Meet REST API using the teacher's own Google connection. Teachers who connected before this feature must reconnect Google once (new scope `meetings.space.readonly`); they are notified. Participants are matched to students **only by Google account** (the account's email equals the student's Eduquench email, or a Google account the teacher confirmed earlier), never by name. Unmatched participants appear on the session's "Who was in the meeting" page, where the teacher picks the student and can tick "Remember this Google account". A match writes platform join/leave events and raises the record's confidence. Platform data never makes a student present by itself. Differences are flagged (`not_in_meeting`, `short_stay`, `platform_only`) and the record waits as pending review until the teacher marks the flag as checked; nobody is flagged when no participant at all could be matched. Not built: Microsoft Teams and Zoom (same tables, different fetcher).

## Still not built
Nothing on the original list. Ideas: Teams and Zoom reports, optional selfie check (sensitive data, needs a consent design), a self-hosted scanner instead of VirusTotal, holding flagged messages for a teacher instead of refusing them.

## Known trade-offs
- Attachments are not virus-scanned. The type check, the 4 MB cap, serving through the app with a sandboxing header and the ban on SVG and Office files reduce the risk, but a school that needs scanning should add it before the bucket is used.
- Automatic payout needs a Safaricom B2C shortcode, initiator and certificate, and a sandbox run (including the callback shape and source addresses) before real money. `DARAJA_B2C_ENABLED` stays off until then.
- The certificate code is public by design (printed on the certificate) and the check page is open to anyone. Put a Vercel Firewall rate limit on `/verify` so codes cannot be guessed in bulk (12 characters is about 60 bits).
- The parent link is shown once to the school admin on screen (it sits in that page's address, so it can reach browser history). Only its hash is stored, it works once and expires in 7 days. Sending it by SMS to the guardian number on file is a possible follow-up.
- The access code and link appear in the beneficiary's own notification and email so they can be used; the database stores only their hashes. Joining still needs the student's own login and registered device.
- Per-student rate-limit counters are per server instance. Put Vercel Firewall rules in front of sign-in, join, code entry and payment endpoints.
- Dependencies `qrcode`, `web-push`, `pdf-lib` and `@playwright/test` were added to `package.json`; only `pdf-lib` was exercised here.

## Before go-live
Apply for Safaricom go-live now. Confirm the Safaricom IP list in `lib/payments/daraja.ts`. Put the Vercel Firewall rate limits in front of sign-in, join and code entry (the in-code counters are per-instance only). Lawyer review of consent and cross-border storage (PRD section 14).
