# Paper Mail backend (M4)

FastAPI + Postgres. Holds the provider tokens and the iCloud password (encrypted), syncs Gmail, Outlook and
iCloud, and serves the app over REST. The app never talks to a mail provider directly (SPEC A2).

```
app/
  main.py          API (uvicorn app.main:app)
  worker.py        sync worker (python -m app.worker): Gmail push via Pub/Sub, iCloud IMAP IDLE,
                   polling per provider, snooze wake-ups, watch renewal
  security.py      Sign in with Apple → app JWT; one owner per server
  crypto.py        token vault (Fernet); message bodies are encrypted at rest too
  gmail/oauth.py   Google OAuth (web flow through this server, PKCE)
  gmail/client.py  Gmail REST client + an in-memory fake for tests/dev
  gmail/parse.py   headers → row fields; MIME → body as sent (cid: images inlined)
  gmail/sync.py    first sync, history sync, actions, body, send (Gmail is label-based)
  providers.py     picks the engine per account: Gmail's, or the folder engine below
  folder_sync.py   folder engine for Outlook and iCloud (one message, one folder) over a Mailbox adapter
  remote.py        the Mailbox protocol the folder engine drives
  common.py        shared errors, account lock, token refresh, MIME building
  outlook/         Microsoft OAuth, Graph client (+ fake), OutlookMailbox
  icloud/          IMAP connection pool (+ fake server), parsing, ICloudMailbox, SMTP send
  routes/          /v1/auth, /v1/accounts, /oauth/{google,microsoft}/callback, /v1/sync, /v1/messages
alembic/           migrations
tests/             pytest against a real Postgres (mail_test) with the fake Gmail
```

## Run it on the Mac

Already done once on this Mac: Homebrew `python@3.12` + `postgresql@17` (running as a service),
databases `mail` and `mail_test`, `.venv`, `.env` with generated secrets, migrations applied.

```bash
cd backend
.venv/bin/uvicorn app.main:app --host 0.0.0.0 --port 8000   # API
.venv/bin/python -m app.worker                              # worker (second terminal)
.venv/bin/python -m pytest -q                               # tests
.venv/bin/alembic upgrade head                              # after pulling schema changes
```

From scratch on another machine: `brew install python@3.12 postgresql@17`, `brew services start postgresql@17`,
`createdb mail && createdb mail_test`, `python3.12 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt`,
copy `.env.example` to `.env` and fill it in, `alembic upgrade head`.

**Signing in from the app.** Sign in with Apple needs the paid Apple Developer Program (then add the
*Sign in with Apple* capability to the app target in Xcode). Until then, Debug builds show
**Developer sign-in**: enter `DEV_LOGIN_CODE` from `.env`. It only works while `APP_ENV=dev`.

## Connect real Gmail (SPEC D3)

1. **Google Cloud project** → APIs & Services → enable **Gmail API** (and **Cloud Pub/Sub API** for push).
2. **OAuth consent screen**: External, add your Gmail address as a test user, scope
   `https://www.googleapis.com/auth/gmail.modify`, then **Publish app → In production**.
   In *Testing*, Google expires refresh tokens after 7 days. You'll see an "unverified app" warning
   when connecting; that's expected for a personal app (<100 users).
3. **Credentials → Create OAuth client ID → Web application.** Authorized redirect URIs:
   - `http://localhost:8000/oauth/google/callback` (simulator)
   - `https://<your tunnel host>/oauth/google/callback` (iPhone, see below)
4. Put the client ID and secret in `.env` as `GOOGLE_CLIENT_ID` / `GOOGLE_CLIENT_SECRET`. Restart the API.
5. In the app: Settings → Add account → Gmail. Google's page opens; after you allow access, the sheet
   closes and the inbox fills (the first sync pulls the newest 500 inbox emails).

### Push (Gmail → server within seconds)

Without this, the worker polls every 20 s (`GMAIL_POLL_SECONDS`), which is fine for development.

```bash
gcloud pubsub topics create gmail-push
gcloud pubsub topics add-iam-policy-binding gmail-push \
  --member=serviceAccount:gmail-api-push@system.gserviceaccount.com --role=roles/pubsub.publisher
gcloud pubsub subscriptions create gmail-push-worker --topic=gmail-push
```

`.env`:
```
GMAIL_PUBSUB_TOPIC=projects/<project-id>/topics/gmail-push
GMAIL_PUBSUB_SUBSCRIPTION=projects/<project-id>/subscriptions/gmail-push-worker
```

The worker reads the subscription by *pull*, so it needs no public URL. It authenticates with
Application Default Credentials: `gcloud auth application-default login` on the Mac, or a service
account with **Pub/Sub Subscriber** (`GOOGLE_APPLICATION_CREDENTIALS=/path/key.json`) on a server.
The worker renews each mailbox's `users.watch` a day before it expires.

### A real iPhone

The phone reaches the Mac through a fixed ngrok domain, `https://polygon-revolving-deflector.ngrok-free.dev`
(free plan, one static domain). Three launch agents in `~/Library/LaunchAgents` start at login and restart on
crash: `com.papermail.api`, `com.papermail.worker` and `com.papermail.ngrok`. Logs: `~/Library/Logs/PaperMail/`.

```bash
launchctl kickstart -k gui/$(id -u)/com.papermail.api      # restart the API (after .env or code changes)
launchctl kickstart -k gui/$(id -u)/com.papermail.worker   # restart the worker
launchctl bootout gui/$(id -u)/com.papermail.api           # stop one (bootstrap … <plist> starts it again)
```

`PUBLIC_BASE_URL` in `.env` is the ngrok domain. Phone Debug builds use it by default (`PM_SERVER_URL`), the
simulator uses localhost. The OAuth redirect URIs include `https://polygon-revolving-deflector.ngrok-free.dev/oauth/google/callback`
and `/oauth/microsoft/callback`. In a browser, ngrok's free plan shows a one-time "Visit Site" warning page;
the app's API calls don't see it. The Mac has to be awake.

## Connect Outlook (SPEC D3)

1. **portal.azure.com → Microsoft Entra ID → App registrations → New registration.** Name it Paper Mail;
   *Supported account types*: **Personal Microsoft accounts only**.
   A personal Microsoft account needs a directory of its own first: sign up at azure.microsoft.com/free
   (otherwise the portal says the account "does not exist in tenant 'Microsoft Services'").
   If the app was made with another account type, fix it in **Manifest**, in two saves: first
   `api.requestedAccessTokenVersion` → `2`, then `signInAudience` → `PersonalMicrosoftAccount`. Until then
   Microsoft's page answers `unauthorized_client: … not enabled for consumers`.
2. **Redirect URI**, platform **Web**:
   - `http://localhost:8000/oauth/microsoft/callback` (simulator)
   - `https://<your tunnel host>/oauth/microsoft/callback` (iPhone)
3. **Certificates & secrets → New client secret.** Copy the *Value* (shown once).
4. **API permissions → Microsoft Graph → Delegated:** `Mail.ReadWrite`, `Mail.Send`, `User.Read`,
   `offline_access`. Personal accounts need no admin consent.
5. In `.env`: `MICROSOFT_CLIENT_ID=<Application (client) ID>` and `MICROSOFT_CLIENT_SECRET=<secret value>`.
   Restart the API.
6. In the app: Settings → Add account → Outlook. Microsoft's page opens; after you allow access the inbox
   fills (newest 500 inbox emails first).

Outlook is polled every 20 s (`OUTLOOK_POLL_SECONDS`) with Graph delta queries, which are cheap when
nothing changed. Graph push (webhooks) needs a public HTTPS address that stays up, so it waits until the
backend is hosted. TODO(spec): subscribe to `/me/mailFolders('inbox')/messages` once hosted.

## Connect iCloud (SPEC D3)

Apple has no mail API or sign-in page for other apps: iCloud Mail is IMAP + SMTP with an
**app-specific password**.

1. account.apple.com → Sign-In and Security → **App-Specific Passwords** → make one called Paper Mail.
2. In the app: Settings → Add account → iCloud. Type your iCloud address and paste the password. The
   server checks it with iCloud once and keeps it encrypted; the phone never stores it.
3. Revoking the password at account.apple.com disconnects the app; the account then shows
   "Needs sign-in" and Settings offers "Sign in to iCloud again".

The worker keeps one IMAP IDLE connection per iCloud account (renewed every 25 minutes), so new mail
arrives within seconds; a full poll every 2 minutes (`ICLOUD_POLL_SECONDS`) catches flag and folder
changes made elsewhere. Nothing to configure: hosts and ports are in `config.py`.

## How things map to Gmail

| App | Gmail |
|---|---|
| Archive / Undo | remove / add `INBOX` |
| Delete / Undo | `messages.trash` / `untrash` (+ `INBOX`) |
| Read / Unread | remove / add `UNREAD` |
| Pin | `STARRED` |
| Move | add the label, remove `INBOX` (the account's own labels) |
| Snooze | Gmail's API has no snooze: remove `INBOX`, add the `Mail app/Snoozed` label; the worker puts it back (unread) when due |
| Send / Reply | `messages.send`; replies carry In-Reply-To/References and stay in the thread |
| Mute, Block, Unsubscribe | archive for now (TODO(spec): real mute/filters later; real unsubscribe is M8) |
| Folders (switcher) | roles map to `INBOX`, `STARRED`, the snooze label, `SENT`, `DRAFT`, Archive = `-in:inbox -in:spam -in:trash -in:draft -in:sent -in:chats`, `SPAM`, `TRASH`; labels are the account's user labels ("Work/Clients" nests under "Work") |
| Restore / Not junk / Remove label | move with a source: `from_label_id` is removed (`TRASH` via untrash, `SPAM`, or the label), the target added |

## How things map to Outlook and iCloud

Both are folder-based: a message lives in one folder, so the folder engine moves it.

| App | Outlook (Graph) | iCloud (IMAP) |
|---|---|---|
| Archive / Undo | move to Archive / back to Inbox | move to `Archive` / back to `INBOX` |
| Delete / Undo | move to Deleted Items / back | move to `Deleted Messages` / back |
| Read / Unread | `isRead` | `\Seen` |
| Pin | flag (`flagStatus: flagged`) | `\Flagged` |
| Move | move to the folder | `MOVE` (or COPY + expunge) |
| Snooze | move to a `Snoozed` folder (made on first use); the worker moves it back unread when due | same |
| Send / Reply | `sendMail` with the MIME; Outlook saves it to Sent Items | SMTP `smtp.mail.me.com:587`, then a copy is appended to Sent |
| Delete folder | Outlook moves it and its contents to Deleted Items | only when empty (409 otherwise) |

**IDs.** Outlook uses immutable IDs, so a moved message keeps its ID. An IMAP message gets a new UID in
each mailbox: the server reads the new one from `COPYUID` and re-keys the row, and if a mailbox is
renumbered (`UIDVALIDITY` changes) its rows are matched again from scratch without duplicates.

**Quota.** Gmail allows 15,000 units a minute per user (a message read costs 5). The client paces each
mailbox to 35 requests a second and retries throttling 403s (`rateLimitExceeded`, "Quota exceeded") with
backoff, so a large first sync finishes instead of restarting every poll.

## API

| Method | Path | |
|---|---|---|
| POST | `/v1/auth/apple` `{identity_token}` | → `{token, expires_at}` |
| POST | `/v1/auth/dev` `{code}` | dev only |
| GET | `/v1/accounts` | |
| POST | `/v1/accounts/gmail/connect` | → `{auth_url, callback_scheme}` for ASWebAuthenticationSession |
| GET | `/oauth/google/callback` | Google → here → `emaildan://oauth?status=ok` |
| POST | `/v1/accounts/outlook/connect` | same as Gmail, Microsoft's page |
| GET | `/oauth/microsoft/callback` | Microsoft → here → `emaildan://oauth?status=ok` |
| POST | `/v1/accounts/icloud/connect` `{email, password}` | checks the app-specific password with iCloud → the account (422 if refused) |
| DELETE | `/v1/accounts/{id}` | revoke (Gmail) + forget; the mailbox itself is untouched |
| GET | `/v1/accounts/{id}/labels` | move destinations |
| PATCH | `/v1/accounts/{id}` `{nickname}` | display name; empty clears it |
| GET | `/v1/accounts/{id}/folders` | roles (inbox … trash) then labels: `{id, role, name, path, parent_id, unread, total}` |
| POST | `/v1/accounts/{id}/folders` `{name, parent_id?}` | create a label (409 if the name exists); returns the full list |
| PATCH | `/v1/accounts/{id}/folders/{label_id}` `{name}` | rename; child labels follow |
| DELETE | `/v1/accounts/{id}/folders/{label_id}` | delete the label (mail stays) |
| GET | `/v1/folders/{folder}/messages?account_id=&cursor=&limit=` | one page of a folder, read live from Gmail. A role without `account_id` merges every account newest first; a label needs `account_id` |
| GET | `/v1/sync?since=N` | changes after cursor N: `messages` (upserts), `removed`, `accounts`, `cursor`, `has_more` |
| POST | `/v1/sync/refresh` | pull to refresh: sync providers now (waits ≤ 20 s) |
| GET | `/v1/messages/{id}/body` | `{html, text}` as sent |
| POST | `/v1/messages/actions` `{op, ids, until?, label_id?, from_label_id?}` | archive, unarchive, trash, untrash, read, unread, pin, unpin, snooze, unsnooze, move, unmove |
| POST | `/v1/messages/send` | `{account_id, to, cc, subject, body, reply_to_id?}` |

The sync cursor is a Postgres sequence; writers hold a short transaction lock while numbering, so numbers
become visible in order and a cursor never skips a write that commits late.

## Fake providers (dev only)

With `APP_ENV=dev`, `GMAIL_CLIENT=fake`, `OUTLOOK_CLIENT=fake` and `ICLOUD_CLIENT=fake` each swap a provider
for an in-memory mailbox, so the whole app runs without Google, Microsoft or Apple. Connecting a fake
Gmail or Outlook succeeds instantly (`dan.fake@gmail.com`, `dan.fake@outlook.com`); a fake iCloud takes any
address with the password in `FakeImapServer.PASSWORD`. `POST /dev/fake/{gmail|outlook|icloud}/deliver`
`{"to": "...", "sender": "...", "subject": "...", "text": "..."}` drops in new mail.
The mailboxes live in the API process (the worker skips fake providers), so run the API alone and use
pull to refresh. Set `PUBLIC_BASE_URL=http://localhost:8000` while testing in the simulator, or the
fake sign-in sheets open your tunnel host instead.

### Ask your inbox

Run `.venv/bin/alembic upgrade head` after updating the checkout, then restart the API and worker as described above.
`POST /v1/ask` uses the app bearer token and returns server-sent events. Send `question`, optional `previous`,
`tz` (IANA), account UUIDs in `accounts`, optional ISO timestamps `after` and `before` (exclusive end),
and the app's `show` and `categories` filters. The app renders progress from `plan` and `sources` and
only displays an answer after the `final` event. An `error` event falls back to downloaded mail.

- Search covers the signed-in user's synced, unsnoozed Inbox. PostgreSQL ranks subjects, senders and
  snippets. The worker indexes overlapping passages of cached bodies in batches using keyed term hashes.
  Original bodies remain encrypted. Searches can miss body-only details until the body downloads and is indexed.
- Keyword searches bypass Claude. For questions the server reads up to eight candidates in parallel batches,
  using at most two passages per email. If ranking is ambiguous or returns nothing, the fast model can select
  sources or suggest a second query. Haiku handles routine answers. Sonnet handles comparisons, summaries and timelines.
  Source IDs, quotations and exact values are checked before display. These checks do not prove every inference.
- For spending questions the server reads up to 20 candidates, checks labeled receipt and refund amounts,
  deduplicates recognized order IDs, and sums with decimal arithmetic per currency. Dates use the email's
  receipt time. These are inbox subtotals, not an account ledger.
- Set `ANTHROPIC_API_KEY` only in the backend environment and `AI_CLIENT=anthropic` for generative answers.
  Ask requires explicit opt-in (`cloud_ai: true`) before selected excerpts and questions go to Anthropic.
  The app asks on first use and the choice can be changed in Settings → AI sorting → Claude for Ask.
  Background notification classification is disabled by default (`AI_PUSH_ENABLED=false`).
  The shared UTC calendar-month guard (`AI_MONTHLY_CENTS=500`) covers Ask, Compose and push classification.
  It reserves costs before each call and reconciles reported token usage against standard prices in
  `app/ai_budget.py`. Check prices when changing models. This local guard excludes taxes and other clients. Disable with `ASK_AI_ENABLED=false`.
  Without AI, search, labeled totals, explicit deadlines and simple sender quotations still work.
  `ASK_MONTHLY_TOKENS` defaults to 1,000,000 input plus output tokens (UTC month). Usage rows store model,
  feature, time and tokens only. Failed calls can retain their conservative reservation.
- The vector index, semantic embeddings, general extracted facts and response cache described in
  `Ask-Your-Inbox-Design.md` are not enabled. Test with `.venv/bin/python -m pytest tests/test_ask.py`
  against a dedicated disposable test database. Tests reset its schema and stub model calls.

## Message fraud checks

Migration `d13e716fc8ba` stores only SPF, DKIM and DMARC result strings with newly fetched bodies.
The optional `authentication` field in the body response comes from the receiving provider's
Authentication-Results trace. No new mailbox scope is needed. The parser uses trace position and
receiver names as heuristics under [RFC 8601](https://www.rfc-editor.org/rfc/rfc8601.html).
These are reported results, not independent signature checks. Missing, unrecognized and previously
cached headers remain unknown. Never use a pass to bypass other checks or authorize actions.

The iOS reader checks exact sender and link hosts locally against the
[PhishDestroy DNS-active dataset](https://phishdestroy.io/dataset) (CC0). First use downloads
the public JSON from GitHub. GitHub sees a normal download request, with no mailbox identifiers,
email content or searched domains. The device refreshes after 24 hours on use, retries failures
after one hour and stops using data older than seven days. Local message checks continue offline.
The scan examines up to 32,000 text characters and 100 web links, including up to three explicit
redirect destinations per link. It does not visit linked sites or inspect attachments.

Run `Tests/Fraud/check.sh` from the repository root. Optionally pass a downloaded active_domains.json
path to validate the feed. Backend coverage lives in tests/test_mail_auth.py and tests/test_flow.py.
