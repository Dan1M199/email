# Mail backend (M3)

FastAPI + Postgres. Holds the Gmail tokens (encrypted), syncs Gmail, and serves the app over REST.
The app never talks to Gmail directly (SPEC A2).

```
app/
  main.py          API (uvicorn app.main:app)
  worker.py        sync worker (python -m app.worker): Gmail push via Pub/Sub, polling fallback,
                   snooze wake-ups, watch renewal
  security.py      Sign in with Apple → app JWT; one owner per server
  crypto.py        token vault (Fernet); message bodies are encrypted at rest too
  gmail/oauth.py   Google OAuth (web flow through this server, PKCE)
  gmail/client.py  Gmail REST client + an in-memory fake for tests/dev
  gmail/parse.py   headers → row fields; MIME → body as sent (cid: images inlined)
  gmail/sync.py    first sync, history sync, actions, body, send
  routes/          /v1/auth, /v1/accounts, /oauth/google/callback, /v1/sync, /v1/messages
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

The phone can't reach `localhost`. Run a tunnel and use its HTTPS URL everywhere:

```bash
brew install cloudflared
cloudflared tunnel --url http://localhost:8000
```

Set `PUBLIC_BASE_URL=https://<random>.trycloudflare.com` in `.env` (restart the API), add
`https://<random>.trycloudflare.com/oauth/google/callback` to the OAuth client's redirect URIs, and enter
the same URL in the app's sign-in screen (Developer → Server). Quick tunnels get a new name each run; a
named Cloudflare tunnel keeps one.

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

## API

| Method | Path | |
|---|---|---|
| POST | `/v1/auth/apple` `{identity_token}` | → `{token, expires_at}` |
| POST | `/v1/auth/dev` `{code}` | dev only |
| GET | `/v1/accounts` | |
| POST | `/v1/accounts/gmail/connect` | → `{auth_url, callback_scheme}` for ASWebAuthenticationSession |
| GET | `/oauth/google/callback` | Google → here → `emaildan://oauth?status=ok` |
| DELETE | `/v1/accounts/{id}` | revoke + forget (Gmail untouched) |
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

## Fake Gmail (dev only)

`GMAIL_CLIENT=fake` (with `APP_ENV=dev`) swaps Gmail for an in-memory mailbox so the whole app can run
without Google. "Connect Gmail" then succeeds instantly, and `POST /dev/fake-gmail/deliver`
`{"to": "dan.fake@gmail.com", "sender": "...", "subject": "...", "text": "..."}` drops in new mail.
The mailbox lives in the API process, so run the API alone and use pull to refresh.
