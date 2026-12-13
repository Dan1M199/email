# Paper Mail: from my phone to the App Store

Written Dec 13, 2026. Phases run in order; each ends with something that works. Costs are rough and
should be checked when you get there.

Where we are: the app runs on Dan's real Gmail, Outlook and iCloud. The backend (FastAPI, Postgres, a
worker) runs on the Mac as launch agents, and since Dec 13 the iPhone reaches it through a fixed ngrok
domain (Phase 0, working on the phone). The backend is a **personal server**: the first person to sign in owns it, nobody else can
(`backend/app/security.py`). Push notifications are built but waiting on the paid Apple account.

---

## Phase 0. Use it on my phone every day (this week, free)

Goal: build from Xcode and the phone just works, with nothing to babysit.

- [x] **Fixed address with ngrok** (Dec 13): `https://polygon-revolving-deflector.ngrok-free.dev`, free
      static domain. Replaced the Cloudflare quick tunnel. (Tailscale is the private alternative.)
- [x] **Backend starts by itself.** Launch agents for the API, worker and ngrok: start at login, restart
      on crash, logs in `~/Library/Logs/PaperMail/` (see `backend/README.md` → A real iPhone).
- [x] **Point the app at it.** Phone Debug builds default to the ngrok domain (`PM_SERVER_URL`), the
      simulator to localhost. A server typed in Developer → Server still wins.
- [x] **`PUBLIC_BASE_URL`** in `backend/.env` set to the ngrok domain.
- [x] **Free-team signing** (Dec 13): `PM_ENTITLEMENTS_VARIANT=-personal` leaves out Push, Communication
      and Time Sensitive so the app builds to the phone without the paid program (undo in Phase 1).
- [x] **Working on the iPhone** (Dec 13): signed in through the ngrok domain, real accounts syncing.
- [ ] **Redirect URIs.** Add `<domain>/oauth/google/callback` and `/oauth/microsoft/callback` in Google
      and Microsoft (only needed to connect new accounts).
- [ ] **Keep the Mac awake on power.** System Settings → Battery → Options → "Prevent automatic sleeping
      on power adapter when the display is off".

Limit: the phone syncs only while the Mac is awake. Otherwise it shows cached mail.

Note on the free Apple team: apps installed from Xcode on a free team expire after 7 days. Rebuild weekly
until Phase 1.

## Phase 1. Apple Developer Program ($99/year)

- [ ] Enroll (individual is fastest; as an organization needs a D-U-N-S number, and shows the company as
      seller on the App Store, so decide now if you plan to form an LLC).
- [ ] Do "Connect push notifications" in SPEC D3, including setting `PM_ENTITLEMENTS_VARIANT` to empty.
- [ ] Add the Sign in with Apple capability. Developer sign-in stays Debug-only.
- [ ] Builds no longer expire after 7 days. TestFlight becomes available.

## Phase 2. Personal production: works with the Mac off (about $30–60/month)

Goal: still just for Dan, but hosted, so it is always on.

- [ ] **Host.** Azure Container Apps or AWS (ECS Fargate or App Runner) from the existing `Dockerfile`:
      one API service, one worker service, same image.
- [ ] **Database.** Managed Postgres (Azure Flexible Server or RDS) with automatic backups and
      point-in-time restore. Test a restore once.
- [ ] **Secrets.** Key Vault or Secrets Manager for `JWT_SECRET`, `TOKEN_VAULT_KEY`, Google and Microsoft
      client secrets, the Anthropic key and the APNs .p8. Nothing in the image or the repo.
- [ ] **Domain.** Buy one (for example `api.papermail.app`), HTTPS through the host. Update
      `PUBLIC_BASE_URL`, the OAuth redirect URIs and the Release default server.
- [ ] **Real-time mail.** Gmail Pub/Sub (pull, already supported) and Outlook Graph webhooks (needs the
      public URL; today Outlook polls every 20 s).
- [ ] **Monitoring.** Health checks, error alerts (Sentry or the host's own), a spend alert on Anthropic.
      Logs never contain email content or tokens.
- [ ] **Release build** via TestFlight to your own phone. `APP_ENV=prod`, so the dev sign-in and fake
      providers are off.

At the end of Phase 2 the app is production-quality **for one person**.

## Decision before Phase 3: who is the launch for?

| | A. Me + friends (TestFlight) | B. Public App Store |
|---|---|---|
| Users | Up to ~100 (Google's unverified-app cap) | Anyone |
| Backend | One server per person, or the multi-user work below | Multi-user (Phase 3) required |
| Google | Unverified-app warning screen, no audit | Verification + yearly security assessment |
| App Review | TestFlight beta review only | Full App Store review |
| Time | Days after Phase 2 | Months |

Recommended: ship A first, learn, then do B.

## Phase 3. Multi-user backend (required for B)

Today one user owns the server. For the public:

- [ ] Every table and query scoped by `user_id`, with tests proving one user can never read another's mail.
- [ ] Sign-up through Sign in with Apple. Remove `ALLOWED_APPLE_SUBS` and the first-user-owns rule.
- [ ] **Account deletion in the app** (App Store rule): deletes the user, their accounts, stored mail,
      tokens, devices, and revokes the Google and Microsoft grants.
- [ ] Per-user limits: AI spend cap, rate limits, sync worker fairness (one big mailbox must not starve
      others). Worker scales to more than one instance.
- [ ] Data retention: what is stored, for how long. Keep only what the app needs (headers, snippets,
      classifications); fetch bodies on demand where possible.
- [ ] Token vault key rotation and per-user encryption review.

## Phase 4. Provider approvals (required for B)

- [ ] **Google.** `gmail.modify` is a *restricted* scope. Public use needs OAuth app verification plus a
      yearly third-party security assessment (CASA) by an authorized lab, which costs money every year.
      Needs: privacy policy, homepage, domain verification, a demo video of the OAuth flow, and a written
      justification for each scope. Plan for weeks to months.
- [ ] **Microsoft.** Publisher verification (needs a Microsoft AI Cloud Partner Program ID) so users don't
      see "unverified". Same privacy policy and domain.
- [ ] **iCloud.** No approval; users create an app-specific password. Keep the in-app instructions clear.
- [ ] **Anthropic.** Production usage tier and a commercial agreement that covers processing users' email.
      Check data-retention terms.

## Phase 5. App Store submission

- [ ] **Privacy.** Privacy policy URL, App Store privacy "nutrition label", and a `PrivacyInfo.xcprivacy`
      manifest (the app has none yet) for the app and both extensions.
- [ ] **AI disclosure.** Say in the app, before first use, that email content is sent to an AI provider
      to sort and summarize, and get the user's agreement (App Review 5.1.2). Let users turn AI sorting off
      (already exists in Settings).
- [ ] **Encryption export.** The app uses standard encryption (HTTPS, AES-GCM via CryptoKit): set
      `ITSAppUsesNonExemptEncryption` accordingly in Info.plist and answer the export questions.
- [ ] **Business model.** AI costs grow with users, so a subscription via StoreKit (Apple takes 15–30%).
      Decide free tier limits. Paid apps need the Paid Apps agreement, tax and banking in App Store Connect.
- [ ] **Store page.** Name, subtitle, screenshots (6.9" and 6.5"), description, keywords, support URL,
      age rating.
- [ ] **Review notes.** A demo account App Review can sign in with, with sample mail connected, and an
      explanation of the Google and Microsoft sign-in.
- [ ] Accessibility pass (VoiceOver, Dynamic Type) and a full device review in Day and Night (SPEC C12–C14).

## Phase 6. Run it

- [ ] On-call basics: uptime alerts, error alerts, a status page or in-app notice for outages.
- [ ] Backups tested monthly. Database migrations run before each deploy.
- [ ] CI: backend tests and an iOS build on every push; TestFlight builds from `main`.
- [ ] Support email and a way to export or delete data on request.
- [ ] Yearly: Apple membership, Google security assessment, APNs key and secret rotation.

---

## Order at a glance

1. Phase 0 now (free, this week).
2. Phase 1 when ready to pay $99.
3. Phase 2 (hosted, just you).
4. Decide A or B. A: invite friends on TestFlight. B: Phases 3 → 4 → 5, with 4 started early because
   Google's review is the slowest step.
