# Paper Mail: Build Spec

Personal iOS mail client for Dan's iCloud, Gmail and Outlook accounts, with AI sorting, Ask your inbox, Morning Drop and Cleanup.

Status: v5, handoff-ready · Dec 7, 2026

---

## 0. Read this first (for Claude Code)

**What's in this folder**

| Path | What it is | How to use it |
|---|---|---|
| `SPEC.md` (this file) | The source of truth: architecture, AI, design tokens, every component and screen with measurements, all behavior, build order | Follow it. If something here conflicts with a screenshot, this file wins. |
| `screens/*.png` | Pixel renders of all 8 screens in day and night (16 images, 390×844 pt @1x) | Match these visually. Open the matching one before building each screen. |
| `design-reference/*.html` | The HTML source the screenshots were rendered from | Use for exact values (hex, sizes, copy) when this file doesn't state one. Not runnable outside the design tool; read only. |
| `CLAUDE.md` | Short standing instructions | Copy to the repo root. |

**Ground rules for the build**

1. **Units:** the designs are drawn at 390×844, which is iPhone 15/16 size in points. Every number in this spec is in **points** and maps 1:1 to SwiftUI.
2. **Top and bottom insets:** the mockups reserve 56 pt at the top for the status bar. In SwiftUI, respect the safe area and add **8 pt** below it. Don't draw a fake status bar.
3. **Don't invent.** If something isn't specified, follow Apple's HIG and leave a `// TODO(spec):` comment instead of improvising visuals.
4. **Tokens, not literals.** All colors, fonts, radii and spacing come from the `DS` design-system enums in section B. No hex values or font names in view code.
5. **No shadows anywhere.** The look is flat: separation comes from fill color and 1.5 pt hairline borders only.
6. **Everything is rounded.** Use `RoundedRectangle(cornerRadius:style: .continuous)` and `Capsule()`. No square corners on any surface, button, chip, field or image.
7. **Build in the milestone order in Part D,** and stop at the end of each milestone for Dan to review on device.

---

# Part A: Product and architecture

## A1. Scope

**v1 (build now)**
- Unified inbox for 3 personal accounts: Gmail, iCloud, Outlook.com
- Inbox with account switcher, AI hero card, message list, swipe actions, long-press menu, multi-select
- Message view with AI summary and suggested replies; compose and reply
- On-device fraud warnings in the message reader, with sender authentication and phishing domain checks (C5.1)
- Filter tray, Ask tab, Morning Drop, Cleanup (subscriptions, old promos, large mail), Settings with Appearance
- Widget shelf on Inbox and wide Mailbox and Ask widgets for the iPhone Home Screen
- Day and night themes (System / Day / Night)
- Push notifications for priority mail

**Later (don't build yet)**
- Later tab and Today tab screens beyond a basic version (section C2 describes them; no mockups yet)
- Other Home Screen widgets and Lock Screen widgets (WidgetKit)
- Promise Tracker, Money Radar, saved filters, iPad layout
- Work/company Microsoft 365 or Google Workspace accounts (these need tenant admin consent and may break employer policy; keep them out)

## A2. Architecture

```
┌──────────── iPhone app (SwiftUI) ────────────┐      ┌──────────── Backend (Python, FastAPI) ────────────┐
│ Views ← ViewModels (@Observable)             │      │ Auth: Sign in with Apple → app JWT                │
│ Local cache: SwiftData (messages, threads,   │ HTTPS│ Token vault: Gmail + Graph OAuth refresh tokens,   │
│   accounts, classifications, UI state)       │◀────▶│   iCloud app-specific password (encrypted)        │
│ APIClient (REST + JSON, async/await)         │      │ Sync workers:                                     │
│ Optional: Apple Foundation Models (on-device)│      │   Gmail API + Pub/Sub watch (push)                │
│ APNs for push                                │      │   Microsoft Graph + change notifications          │
└──────────────────────────────────────────────┘      │   iCloud IMAP + IDLE (imap.mail.me.com)           │
                                                      │ AI service (Anthropic API, key in server secrets)  │
                                                      │ Postgres (+ full-text search), job queue          │
                                                      │ APNs sender                                       │
                                                      └───────────────────────────────────────────────────┘
```

- **Why a backend:** iOS won't let an app sync three mailboxes or run AI in the background reliably. Priority push, widgets that are current when you open the app, and bulk Cleanup all need a server. Host on Azure Container Apps or AWS (Dan's choice); Postgres managed.
- **App ↔ backend:** REST/JSON. The app never talks to Gmail/Graph/IMAP directly and never holds provider tokens or the Anthropic key.
- **Offline:** the app reads from SwiftData. Actions are queued locally and replayed when online (C13).

### Provider details

| Account | API | Auth | Push | Notes |
|---|---|---|---|---|
| Gmail | Gmail API | OAuth via Dan's own Google Cloud project | `users.watch` → Pub/Sub → backend | Set the OAuth consent screen to **In production** (not Testing) or refresh tokens expire every 7 days. Accept the "unverified app" screen; fine for <100 users. Delete = move to Trash label. |
| Outlook.com | Microsoft Graph `/me/messages` | Azure/Entra app registration, personal Microsoft accounts | Graph change notifications (webhook) | Delete = move to Deleted Items. |
| iCloud | IMAP `imap.mail.me.com:993`, SMTP `smtp.mail.me.com:587` | App-specific password generated at appleid.apple.com | IMAP IDLE worker on backend | No Apple mail API exists. Use `aioimaplib` or `imapclient` server-side. Delete = move to Trash folder. |

**Unsubscribe:** parse `List-Unsubscribe` and `List-Unsubscribe-Post` headers. If RFC 8058 one-click is present, the backend sends the POST. Otherwise use a `mailto:` unsubscribe if present, else the AI finds the link in the body and the app opens it in an in-app Safari sheet.

## A3. AI: how it's integrated

**Decision: Claude through the backend is the main engine; Apple's on-device model is a helper.**

**Why not "Sign in with Claude":** as far as we know there's no way for a third-party app to log in with a Claude.ai subscription and spend it. Claude.ai plans and the Anthropic API are billed separately. For a personal app, the simplest and safest setup is one **Anthropic API key stored only in the backend's secrets** (from console.anthropic.com, pay-as-you-go). Nothing to sign into on the phone, and the key never ships in the app. Expected cost for one inbox: a few dollars a month.

**Why not Apple Intelligence only:** Apple's Foundation Models framework (on-device, iOS 26+, Apple Intelligence-capable iPhones) is free, private and fast. But it's a small model with a short context, and it only runs while the app is open. It can't classify an email that arrives at 3 a.m. so the push and widgets are right. It also can't search and reason across thousands of emails for Ask. Use it where it shines: instant, offline, single-email tasks.

| Task | Where it runs | Model | When |
|---|---|---|---|
| Classify new mail: category, priority, needs-reply, 1-line summary, suggested Morning Drop action + reason | Backend | Claude Haiku (`claude-haiku-5-5`) | On arrival, once per message |
| Message Summary card + 2 suggested replies | Backend, cached on the message | Claude Haiku | First open of a message |
| Same, when offline or backend unreachable | On-device | Apple Foundation Models (`LanguageModelSession` with `@Generable` output) | Fallback only |
| Ask your inbox | Backend | Claude Sonnet (`claude-sonnet-5-5`) with tool use | Per question |
| Draft a reply / compose assist ("make friendlier", "from bullet points") | Backend | Claude Sonnet | On tap |
| Quick rewrite of a short draft (shorten, fix tone) | On-device first, backend fallback | Foundation Models | On tap |
| Cleanup suggestions | Backend, **SQL, not AI** | — | Nightly: sender volume, open rate, last opened, has List-Unsubscribe |
| Find unsubscribe link in body (no header) | Backend | Claude Haiku | On tap of Unsubscribe |

Model IDs live in backend config (`AI_MODEL_FAST`, `AI_MODEL_SMART`) so they can be swapped without an app release.

### Classification contract (backend → stored per message)

```json
{
  "category": "needs_reply | people | bills | receipts | newsletters | promos | other",
  "priority": "urgent | high | normal | low",
  "needs_action": "reply | pay | sign | none",
  "summary": "≤ 90 chars, plain sentence",
  "drop_suggestion": "archive | keep | snooze | reply",
  "drop_reason": "≤ 70 chars, e.g. You haven't opened this sender in 3 months.",
  "snooze_until": "ISO date or null",
  "draft_reply": "string or null (only when drop_suggestion = reply)"
}
```

- Use Claude's structured output / a strict JSON schema; reject and retry once on invalid JSON.
- Send headers + the first ~4,000 characters of plain-text body only. Strip quoted replies and signatures first.
- **Deterministic rules run before the model.** Per-sender rules Dan has taught (C10 Learning, C8 categories) override the model and skip the call.
- Include the sender's history in the prompt: open rate, how often Dan replied, and his past overrides for that sender.

### Ask your inbox: agent design

Claude Sonnet runs with these tools, implemented by the backend:

| Tool | Does |
|---|---|
| `search_mail(query, accounts?, from?, to?, after?, before?, has_attachment?, category?)` | Postgres full-text search over synced mail, returns ≤ 20 hits (id, from, subject, date, snippet) |
| `get_message(id)` | Full plain-text body + headers |
| `sum_amounts(message_ids)` | Extracts and totals currency amounts (for "how much did I spend") |

Response contract to the app:

```json
{ "kind": "answer | results | not_found",
  "answer": "Jan 31, 2027", "explanation": "Per your renewal notice. Renewal opens 90 days before.",
  "sources": [{"message_id": "...", "subject": "...", "account": "gmail", "date": "2026-12-02"}],
  "action": {"label": "Remind me Jan 15", "type": "reminder | open | reply | list", "payload": {}} }
```

- **No source, no answer.** If `sources` is empty, `kind` must be `not_found` and the app shows closest matches.
- Plain keyword queries skip the model and return `results` straight from `search_mail`.
- Stream the answer; show the skeleton within 100 ms (C9).

### Cost and privacy guardrails
- Classify each message once; never re-run on re-sync.
- Prompt caching for system prompts; truncate bodies; Haiku for anything high-volume.
- Monthly spend cap in backend config with a kill switch. When it trips, AI features show "Sorting paused" and fall back to unread counts (C13).
- Log tokens per feature to a `ai_usage` table.
- Message bodies encrypted at rest. Check Anthropic's current commercial data terms for API retention before launch.
- Only personal accounts (A1).

## A4. Data model (SwiftData on device, mirrored in Postgres)

| Entity | Key fields |
|---|---|
| `Account` | id, provider (gmail/icloud/outlook), nickname (optional, user-set), email, colorToken, unreadCount, lastSyncAt, status (ok/needsReauth). Identity is the id, never the provider: two Gmail accounts coexist. Display name = nickname, else the provider name if it's the only one of its kind, else the email's local part ("dan.work"). The display name is what the switcher, row and message tags, filter chips, compose's From menu, Morning Drop and widgets show. **Settings → the account → Nickname** (Dec 10): an inline field in its own group (the whole 52 pt row is the field, `bodyStrong`, placeholder = the provider name, words capitalised, no autocorrect, a clear button while typing), with the note "Shown in the switcher, on every email and in widgets. Leave it empty to use “Gmail”." Return or leaving the field saves it (trimmed, up to 64 characters; unchanged = no request). Optimistic: the new name shows everywhere at once; if the backend refuses, the old name and the field's old text come back with "Couldn't rename the account". Replaces the earlier Name row + alert. |
| `Folder` (server, not cached) | id (role name or Gmail label id), role (inbox/starred/snoozed/sent/drafts/archive/junk/trash, or none for a label), name, path, parentId, unread, total |
| `FavoriteFolder` (device) | scope (all / account id), folder; shown on the switcher's first page |
| `Message` | id, accountId, threadId, from (name, email), to, cc, subject, snippet, bodyPlain, bodyHTML, authentication (optional SPF, DKIM and DMARC results, C5.1), receivedAt, isRead, isPinned, snoozedUntil, hasAttachments, listUnsubscribe, classification (A3 JSON) |
| `Sender` | email, displayName, messageCount, openRate, lastOpenedAt, lastRepliedAt, isVIP, rule (always category X / always archive / never suggest) |
| `UserAction` | id, type, messageIds, inverse, createdAt, undoExpiresAt (drives Undo, C11 Toasts) |
| `FilterState` | sort, dateRange, show[], accounts[], categories[] (C2.1) |
| `WidgetConfig` | pages[[widgetType, size]] (C3) |
| `DropSession` | date, messageIds, cursor, tallies, startedAt, finishedAt, streakCount (C10) |
| `AskTurn` | question, response JSON, createdAt (on-device only) |

---

# Part B: Design system

## B1. Color tokens

Create these as Color Set assets (Any / Dark appearance) in `Assets.xcassets/Colors`, exposed as `DS.Color.*`. Appearance is driven by Settings (System/Day/Night) via `.preferredColorScheme`.

| Token | Day | Night | Used for |
|---|---|---|---|
| `bg` | `#EFE9DD` | `#1A1B1A` | Screen background, sheet background |
| `card` | `#F9F6F1` | `#262826` | Cards, rows, icon buttons, fields, tab bar |
| `sunken` | `#E9E1CB` | `#202220` | Segmented-control tracks, progress track |
| `sunkenSoft` | `#F1EAD6` | `#202220` | Source chip inside the Ask answer card |
| `ink` | `#12331F` | `#F4EEDD` | Primary text, selected chip fill |
| `muted` | `#55665A` | `#ADB0AA` | Secondary text, inactive icons |
| `line` | `#E3D9C0` | `#383B37` | 1.5 pt borders, grabbers |
| `primary` | `#2F7D4F` | `#4AA372` | Hero cards, primary buttons, active states |
| `onPrimary` | `#FFFAEE` | `#141514` | Text/icons on `primary`; fill of buttons sitting on a primary card |
| `primaryDeep` | `#1B4B2F` | `#F4EEDD` | Text on an `onPrimary`-filled button (e.g. "Start Morning Drop") |
| `onPrimarySoft` | `#FFFAEE` @ 18% | `#141514` @ 16% | Chips and secondary buttons on a primary card |
| `soft` | `#D6EDDD` | `#28432F` | Tags, active tab item, selected rows, count badges |
| `softInk` | `#1B4B2F` | `#C9E8D3` | Text on `soft` |
| `link` | `#266540` | `#72BE90` | Text links, "See all", Reset |
| `scrim` | `#12331F` @ 35% | `#000000` @ 55% | Behind sheets and menus |
| `stack1` / `stack2` | `#E7DFC8` / `#DCD3BA` | `#2E302D` / `#232523` | Morning Drop cards peeking behind |
| `swipeDelete` / `onSwipeDelete` | `#8C2B20` / `#FFF3EC` | `#B8402F` / `#FFF3EC` | Delete swipe fill / its text and icon; `swipeDelete` also fills Empty Trash |
| `swipeArchive` / `onSwipeArchive` | `#2A6E46` / `#FFFAEE` | `#2F7A4E` / `#F3FBF4` | Archive swipe fill / text and icon |
| `swipeRead` / `onSwipeRead` | `#CFE7D6` / `#1B4B2F` | `#2A4632` / `#CFEBD8` | Read / Unread swipe fill / text and icon |
| `swipePin` / `onSwipePin` | `#F0D58E` / `#3B2B05` | `#4B3E1C` / `#F3DB97` | Pin swipe fill / text and icon |
| `swipeSnooze` / `onSwipeSnooze` | `#3F5D84` / `#F5F8FD` | `#46668F` / `#F3F7FD` | Snooze swipe fill / text and icon |
| `swipeMove` / `onSwipeMove` | `#6B6253` / `#FFFCF5` | `#6E6657` / `#FFFCF5` | Move swipe fill / text and icon |
| `swipeUnsubscribe` / `onSwipeUnsubscribe` | `#5F3F68` / `#FBF3FC` | `#7A5285` / `#FBF3FC` | Unsubscribe swipe fill / text and icon |
| `tintGreen` / `tintBlue` / `tintAmber` / `tintPurple` | `#C9E8D3` / `#D3E0F2` / `#F3DDC2` / `#E4D8F0` | `#2F7D4F` / `#3A5F8C` / `#8A5A2B` / `#6B4C8A` | Avatar and account badge fills |
| `onTint` | `#12331F` | `#F4EEDD` | Initials on tint fills |
| `oatChai` / `onOatChai` | `#DCC29A` / `#2B1E10` | `#D2B88F` / `#1E1710` | Accent: warm fill for large surfaces |
| `fernwood` / `onFernwood` | `#1C4534` / `#F4EEDD` | `#2F6650` / `#F4EEDD` | Accent: deep green for weighty, calm surfaces |
| `pop` / `onPop` | `#C43A64` / `#FFFAEE` | `#E8678F` / `#1A1013` | Raspberry, green's complement: rare highlights only |

- **Accents** (Dec 10, Dan). Green (`primary`) stays the main color; these sit beside it.
  - **Oat chai** is a fill for large surfaces only: a card, a badge, an illustration, a page tint. By day it is 1.4:1 against `bg` and 1.6:1 against `card`, so it never carries a button, a line, an outline or a small mark on paper (tried as `primary` on Dec 10 and reverted for exactly that). By night it reads well (9:1 on `bg`). Text on it is always `onOatChai` (9.4:1).
  - **Fernwood** is the deep green: weightier and calmer than `primary`, for a surface that should feel grounded (a hero card that isn't asking for action, an empty-state panel). By night it lifts to `#2F6650`, a fill at 2.6:1 against `bg`, so use it for large areas, not hairlines or small marks. Text on it is `onFernwood` (9.3:1 day, 5.8:1 night).
  - **Pop** is raspberry, opposite green on the color wheel, so it jumps out of an all-green-and-paper screen. Rule: at most one small pop element on a screen, and most screens have none. It's for a single "look here" moment (a new-feature dot, a streak milestone, a one-time highlight), never a large fill, never body text on `bg` (4.2:1), and never for errors or destructive actions (those stay `swipeDelete`). Text on it is `onPop` (4.9:1 day, 6.0:1 night).
  - Where they live now (Dec 10, Dan): **Paper stack** is always oat chai (`WidgetFill.oat`, `onOatChai` text, in any slot; warm paper for a widget about paper). The **"Nothing needs you"** all-clear card (C3.5) is fernwood with `onFernwood` text and its check in a 44 `onFernwood` circle with a `fernwood` checkmark. **Pop** is the 8 pt `NewDot` (`DS.Size.newDot`, VoiceOver "New"): on Settings → Widgets after the title while the catalog has a widget you haven't met, and beside each such widget's name in the gallery (one kind of marker on that screen, which counts as its one pop moment). The Components screen (Settings → Developer) shows all four as swatches.
- **Swipe tokens:** each fill/text pair meets WCAG 4.5:1 in both themes; keep it that way when adjusting. The text token colors both the label and the icon.
- **Swipe palette tone** (Dec 10, Dan): weight follows consequence. Delete is the darkest, most saturated fill (oxblood), so it reads as serious; Unsubscribe (plum) is the other one-way action. Archive (app green, a shade under `primary`), Snooze (slate blue) and Move (warm taupe) are routine, mid-depth inks. Read / Unread and Pin are quick toggles, so they get soft light fills (`soft`-family mint, butter) with dark text, the quietest swipe on the screen. Night keeps the same order: toggles become dark tints with light text; Delete stays the brightest red.
- **Sender avatars:** pick a tint by a stable hash of the sender's email address (4 tints).
- **Account colors** (fixed everywhere a color stands for an account, e.g. Paper stack envelopes): All mail = `primary` with `onPrimary` text; Gmail = `tintAmber`; iCloud = `tintBlue`; Outlook = `tintPurple`. Always shown with the account name; never color alone.
- **Provider logos** (Dec 10, Dan): a real account's badge is its provider's own mark, not a letter: Google's G (Gmail), Microsoft's four squares (Outlook), Apple's logo (iCloud; the system `apple.logo` in `ink`, as Apple asks for a single-color mark). Drawn at 0.46 of the badge (`DS.Size.badgeLogoRatio`) on a `bg` circle with a 1.5 `line` hairline, so the brand colors stay true in Day and Night. All mail keeps its `primary` badge with the account count. Google and Microsoft are vector SVGs in `Assets.xcassets/Logos` with their brand colors baked in. Every account tag on a mail row and in the message header leads with a 12 pt logo (`DS.Size.tagLogo`), so a nicknamed account ("Work") still shows its provider. `ProviderLogo` draws all three.
- **Unsubscribe button outline text** in night uses `link` (#72BE90) instead of `primary`.

**Verified contrast (WCAG):** ink/bg 11.8 day, 14.9 night · muted/bg 5.2 day · muted/card 5.9 day, 6.8 night · onPrimary/primary 4.8 day, 5.9 night · link/bg 6.0 day · link/card 6.7 night · softInk/soft 8.1 day, 8.3 night. All pass AA for body text.

## B2. Typography

**Fonts** (both free under the SIL Open Font License from Google Fonts): download and add to the app target, list in `Info.plist` → `UIAppFonts`.
- **Archivo Black** Regular (`ArchivoBlack-Regular.ttf`): all titles, headings, big numbers, initials.
- **Bitter** static files from the download's `static/` folder: Regular (400), Medium (500), SemiBold (600), Bold (700), ExtraBold (800). All body, labels, buttons.

Expose as `DS.Font.*`. Every style uses `Font.custom(_:size:relativeTo:)` so Dynamic Type scales it.

| Token | Font | Size / line height | Tracking | relativeTo | Used for |
|---|---|---|---|---|---|
| `displayXL` | Archivo Black | 44 / 44 | −1 | .largeTitle | "All clear" (Morning Drop finish). Page titles moved to `pageTitle` Dec 10. |
| `displayL` | Archivo Black | 40 / 40 | −1 | .largeTitle | Inbox account title ("All mail") |
| `displayNum` | Archivo Black | 48 / 48 | −1 | .largeTitle | Cleanup count ("1,206") |
| `titleL` | Archivo Black | 30 / 32 | −0.5 | .title | Message subject (balanced wrap) |
| `titleM` | Archivo Black | 28 / 29 | −0.5 | .title | Ask answer |
| `titleS` | Archivo Black | 26 / 29 | −0.3 | .title2 | Hero headline ("4 need you today"), Drop card subject, tally numbers |
| `heading` | Archivo Black | 24 / 28 | 0 | .title2 | Sheet titles ("Filter and sort") |
| `section` | Archivo Black | 20 / 24 | 0 | .title3 | Section headers ("Priority"), Morning Drop header |
| `cardTitle` | Archivo Black | 16 / 20 | 0 | .headline | "Summary" label on the summary card |
| `bodyL` | Bitter Regular | 16 / 25.6 | 0 | .body | Email body, Drop summary (line height 1.55–1.6) |
| `bodyStrong` | Bitter ExtraBold | 16 / 22 | 0 | .body | Sender names, row titles, primary button labels |
| `body` | Bitter SemiBold/Bold | 15 / 22 | 0 | .callout | Summary text (Medium 500), buttons (ExtraBold), chips (ExtraBold) |
| `label` | Bitter SemiBold/Bold/ExtraBold | 14 / 20 | 0 | .subheadline | Subject line in rows (600), group labels (800, muted), links (700/800) |
| `caption` | Bitter Regular/SemiBold | 13 / 18 | 0 | .footnote | Snippets, metadata, times, counts |
| `micro` | Bitter Bold | 12 / 16 | 0 | .caption | Row tags |
| `initials` | Archivo Black | 15 (44 avatars), 14 (40), 17 (switcher badges) | 0 | — | Avatar initials (don't scale) |

Sentence case everywhere. No all-caps labels.

## B3. Shape, spacing, borders, motion

**Radii** (`DS.Radius`, always `.continuous`):

| Token | Value | Used for |
|---|---|---|
| `r18` | 18 | (spare; the avatar menu is a native Menu now) |
| `r22` | 22 | Ask source chip, settings rows, prompt chips, account dropdown rows |
| `r24` | 24 | Message rows, sender rows, tally tiles, suggestion box, question bubble |
| `r26` | 26 | Avatar menu, Cleanup segmented track |
| `r28` | 28 | Summary card, body card, settings groups, Appearance track |
| `r30` | 30 | Hero cards (Inbox AI card, Cleanup count card, Ask answer card), widgets, account dropdown panel |
| `r36` | 36 | Sheets, Morning Drop cards |
| `capsule` | height ÷ 2 | All buttons, chips, fields, tags, badges, tab bar, avatars (circles) |

**Spacing** (`DS.Space`; Dec 9, from `design_rules.md`). One scale for every gap, padding and margin: **4 · 8 · 12 · 16 · 24 · 32**, nothing else (`s4`…`s32`). Structure (screen margins, gaps between blocks, card padding) is a multiple of 8; 4 and 12 only for tight gaps inside a group (title + subtitle, icon + label, a control's own padding). Related things sit close (4–12), separate blocks further apart (16–24). Bigger text gets more padding.
- Roles: `screenH` 16 · `stack` 16 (between blocks, every screen) · `section` 24 (above a section heading; between Settings groups) · `rowGap` / `chipGap` / `tagGap` 8 · `inner` 12 · `tight` 4 · `topInset` 8 · `cardPadHero` 24 (cards with display or title text: hero, Ask answer, Drop card, empty states) · `cardPadAnswer` 16 (body-text cards: Message summary, widgets) · rows 12×16 · `groupInset` 4 (grouped container to its rows) · `sheet` 24 top, 16 sides and bottom.
- Section headings ("Pinned", "Priority", "Everything else") take 24 above and 8 below, so they head their rows.
- **Date groups** (Dec 10, Dan): a list in date order (sort Newest or Oldest) breaks into runs by when mail arrived: Today, Yesterday, Last few days (2–6 days ago), Last week (7–13), "Earlier in December" (rest of this month), then month names ("November"; "November 2025" in an earlier year). This covers the inbox's Latest / Everything else list, filtered lists and server folders; Pinned and Priority stay whole. The space does most of the grouping: each group after the first gets 16 extra above it (24 between groups vs. 8 between rows), and a quiet `DateGroupLabel` (`label` Bold, `muted`, inset 16 to the row content, VoiceOver header) sits 8 above its rows. Other sorts (Priority, Sender, Unread first) stay ungrouped. The label fades in and out as groups appear or empty.
- The Inbox subline (count and date) fades out with the avatar while the account switcher is open, and back in once it closes, so the date never shows through the panel.
- Each screen's structure uses at most three sizes, normally 8 · 16 · 24; 4 and 12 appear only inside components.
- These replace the earlier 20 / 18 / 14 / 22 / 10 / 6 values wherever the screenshots show them; the screenshots are still the reference for everything else.

**Sizes** (`DS.Size`): `iconButton` 44 · `avatar` 44 (rows), 40 (source chip), 36 (settings) · `chip` 44 high · `field` 50 high (Inbox search), 56 (Ask input), 60 (reply bar) · `buttonL` 56 · `buttonM` 48 · `buttonS` 40–44 · `barItem` 64 (filter, compose, tab bar height) · `tabItem` 48 · `actionCircle` 64 (Drop) · `doneCheck` 104. Minimum hit target 44 everywhere.

**Borders:** 1.5 pt `line` on floating or card-on-card elements: tab bar, filter button, reply bar, Drop card, unselected filter chips, outline tags, outline buttons. 2 pt `primary` for: Ask input, Unsubscribe outline button. The account dropdown panel uses the 1.5 pt `line` border. **No shadows.**

**Bottom bar glass:** no fade behind the bar on Inbox; the list scrolls under it. The filter button and tab pill are frosted (`ultraThinMaterial` under `card` at 55%, keeping the 1.5 `line` border), so rows show through blurred; Compose stays solid `primary`. The bar shrinks to 0.88 (anchored at the bottom, `standard`) while scrolling down the Inbox past the title, or after a tap elsewhere on the screen; scrolling up, returning near the top, switching tabs or touching the bar restores it (the touched control still acts). Reduce Motion: no scale, the shrunk bar dims to 85%. (`DS.Bar`)

**Bottom fade (Ask only):** `bg` at 0% → 100% by 55% of its height, 190 high (covers the input too), continuing through the home-indicator area. Not hit-testable.

**Icons:** the Paper Mail icon set (`Design/Paper-Mail-Icons`, preview in `preview.png`): 24 pt grid, 2 pt round stroke. `Scripts/import_icons.py` turns the SVGs into image sets under `Assets.xcassets/Icons`; re-run it after adding an icon. In code: `PMIcon` (one case per key) and `PMIconView(_:size:style:)`; models that hand icons to views carry a `Glyph` (`.pm(PMIcon)` or a kept `.sf(String)`). Icons are hidden from VoiceOver: the control around them carries the label; menu items use `Label(_:pm:)` so text and icon read as one.

- **Line** (`pm.<key>`, template, tinted by the foreground style): the default. Toolbars, menus, context menus, swipe-action reveals, list and Settings rows, the compose toolbar, the filter tray, the attach panel.
- **Duotone** (`pm.<key>.duo`, original colors, day and night variants): selected / active states only. The active bottom-bar tab, the filter button while filters are on, the current folder in the account switcher, a selected Aa / attach / camera / photos button in the compose toolbar, onboarding illustrations, empty-state art.
- Never mix the two styles inside one control.

**Sizes** (`DS.Icon`): bottom-bar tabs 28 · filter circle 30 · compose circle 30 (a Paper Mail icon's drawing fills about 18 of its 24 pt frame, so the bar draws them larger to read like the old 22 / 24 / 26 pt symbols) · swipe reveals and the Message view's bar 28 (kept SF Symbols there, such as Restore, stay 22) · header and icon buttons, sheet rows 26 (kept SF Symbols 20) · switcher folders and the selection bar 24 (kept SF Symbols 18) · Ask examples 18 · inline with text 16 · empty-state art 28. Menu items: the icon is pre-drawn at 26 so it reads like the SF Symbols beside it.

| Group | Keys |
|---|---|
| Navigate | `inbox` (Mailbox tab), `ask` (Search tab, search fields), `later`, `today`, `compose`, `filter`, `accounts`, `person`, `settings` |
| Mail actions | `archive`, `delete`, `unread`, `read`, `pin` (Pin / Unpin, favorites), `snooze`, `move`, `unsubscribe`, `reply`, `replyall`, `forward`, `send`, `undo`, `junk`, `mute`, `block`, `more` |
| Compose | `attach`, `camera`, `photos`, `scan`, `file` (also Drafts), `format` (Aa), `link`, `signature` |
| AI | `aiwrite` (Write with AI), `sparkle` (AI labels), `summary` (Summary headers), `drop` (Morning Drop), `cleanup` |
| Categories | `needsreply`, `people`, `bills`, `newsletter`, `promos`, `travel`, `package`, `vip` |
| System | `bell`, `remind`, `sync` (sync actions), `offline`, `lock`, `check` (success, done) |

**Kept as SF Symbols** (`.semibold`): `chevron.left/right/up/down`, `xmark`, `plus`, `minus`, `checkmark` (the small tick in selected rows and the done ticks inside their own circles), the four Morning Drop action arrows (`arrow.left/up/down/right`), and `ProviderLogo`'s `apple.logo`. Notification actions keep SF Symbols (`UNNotificationActionIcon(systemImageName:)` can't take asset images). Symbols the set has no match for stay SF Symbols until it gains one: `mic`, `arrow.up.left` (fill the search field), `pause.circle`, `exclamationmark` / `exclamationmark.circle(.fill)` (errors), `arrow.down.circle` (Not important), `arrow.uturn.backward` (Restore), `tray.and.arrow.down` (Not junk), `tag` / `tag.slash` (labels), `sunrise` / `sofa` (snooze times), `calendar.badge.clock` (Pick…), `xmark.circle.fill` (clear field), `arrow.up.right.square` (opens Safari).

Motion tokens are in C11.


---

## B4. Components

Build these first as reusable SwiftUI views in `DesignSystem/` with previews in both themes.

| Component | Spec |
|---|---|
| **IconButton** | 44 circle, `card` fill, `ink` icon 20. Pressed: scale 0.97. Variants: `filled` (`primary` fill, `onPrimary` icon). |
| **Avatar** | Circle 44/40/36, tint fill by hash, initials (`initials` font, `onTint`). Selected (multi-select): `primary` ring 2 pt + `checkmark` replaces initials. |
| **Tag** | Capsule, padding 4×8, `micro`. `soft` variant: `soft` fill, `softInk` text. `outline` variant: 1.5 `line` border, `muted` text. Message view uses 4×12 padding and 13 pt. |
| **Chip** (selectable) | Capsule 44 high, padding 0×16, `body` ExtraBold. Off: `card` fill, 1.5 `line` border, `ink` text. On: `ink` fill and border, `bg` text. `aria-pressed` → `.accessibilityAddTraits(.isSelected)`. |
| **CountBadge** | Capsule min 28×28 (32 in switcher), padding 0×6, 13 pt ExtraBold. Default `soft`/`softInk`; selected `primary`/`onPrimary`. |
| **PrimaryButton** | Capsule 56 (L) or 48 (M), `primary` fill, `onPrimary` text 16/15 ExtraBold. |
| **OnPrimaryButton** (inside a hero card) | Capsule 48/40, `onPrimary` fill, `primaryDeep` text. Secondary: `onPrimarySoft` fill, `onPrimary` text. |
| **OutlineButton** | Capsule 44, 1.5 `line` border (or 2 `primary` for Unsubscribe), transparent fill. |
| **SearchField** | 50 high capsule, `card`, padding 0×16, `magnifyingglass` 20 `muted`, gap 12, placeholder "Search all mail" Bitter 16 `muted`. |
| **MessageRow** | Card `r24`, `card` fill, padding 12×16, HStack gap 12, top-aligned. Avatar 44. Center sender and trailing timestamp in a 24 pt line with tabular time digits. The 20 pt subject line completes the avatar height. Use 20 pt for the snippet. These are minimums. Allow taller text with Dynamic Type and stack time below the sender at accessibility sizes. VStack gap 0: [sender `bodyStrong` 1 line … time `caption` SemiBold `muted`], subject `label` SemiBold 1 line, snippet `caption` `muted` 1 line, tag row (margin-top 8, gap 8: category Tag soft + account Tag outline). Rows stacked with gap 8. Unread mail uses a 22 pt `primary` circle with a 12 pt `onPrimary` envelope and a 2 pt cutout on the avatar’s top trailing corner. The sender is ExtraBold and the subject Bold. Read senders stay Bold. The text column stays aligned across both states. VoiceOver announces unread before the sender. |
| **HeroCard** | `r30`, `primary` fill, `onPrimary` text, padding 24, VStack gap 16. Summary variant: `r28`, padding 16, gap 8. |
| **BottomBar** | HStack gap 8, insets 16 left/right, sits on the bottom safe area. Center the visible artwork of all four icons on one horizontal axis in both states while keeping the 64 pt targets. [FilterButton 64 circle, `card`, 1.5 `line`, `slider.horizontal.3` 24, `ink`; active-count badge: min 24×24 capsule, `primary`, 12 pt ExtraBold `onPrimary`, 2 pt `bg` ring, offset top −2 / right −2] [TabPill: hugs its items (Dec 10), centered between Filter and Compose, 64 high capsule, `card`, 1.5 `line`, padding 0×4, 2 items (Mailbox, Search), each a 64 pt slot; item 48 circle; active item `soft` fill + `softInk` icon; inactive `muted` icon 22] [ComposeButton 64 circle `primary`, `pencil` 26 `onPrimary`]. Hidden on Message, Cleanup, Settings, Morning Drop, Compose. |
| **Sheet** | Native `.sheet` (Move, Snooze, Cleanup review): `.presentationDetents([.medium, .large])`, system grabber, `.presentationCornerRadius(36)`, `.presentationBackground(.ultraThinMaterial)`, content inset `sheet` (24 top, 16). Title `heading`; the primary button sits last, in the thumb zone. (`dsSheetPresentation()`) |
| **FloatingSheet** | Only the Filter tray (it grows out of the filter button, C2.1). Custom sheet: inset 8 from screen edges (left, right, bottom), `r36`, `bg` fill; `scrim` behind; grabber 40×5 `line` capsule centered, 12 from top. Title `heading`. Use `.sheet` + `.presentationBackground(.clear)` and draw the inset card yourself, or a custom overlay; it must look floating, not edge-to-edge. |
| **SegmentedControl** | Track `sunken`, padding 4, gap 4, radius `r26`/`r28`. Items: capsules 44/48 high, equal width; active `ink` fill + `bg` text; inactive clear + `muted` text; Bitter ExtraBold 13 (Cleanup) / 15 (Settings). |
| **SettingsGroup** | `card` fill `r28` padding 4. Rows min 52–56, `r24`, padding 0×12, HStack gap 12, trailing value `label` `muted` + `chevron.right` 18 `muted`. Group label above: 14 ExtraBold `muted`, 16 pt left inset (lines up with the row text), 8 pt gap. Groups sit 24 apart; a note under a group sits 8 below it. |
| **Toast** | Capsule, `ink` fill, `bg` text 15 Bold, padding 12×16, gap 8, 12 above the bottom bar, centered. "Archived · Undo" where Undo is `soft`-colored ExtraBold. 5 s (10 s for bulk). |
| **Menu** (avatar menu) | Native SwiftUI `Menu` anchored to the avatar button, fixed order: Cleanup (`archivebox`, subtitle "1,206 to clear" when there's something to clear), Settings (`gearshape`). (`AvatarMenu`) |
| **Navigation bar** (pushed screens) | System bar, no background or visible title: native Back button and edge swipe, tinted by `AccentColor` (= `primary`). The screen draws its `pageTitle` title below (page-title grid, B5); once it scrolls away a `cardTitle` copy fades into the bar's center. Message hides the bar (its header pill holds Back). (`ScreenHeader`) |
| **Widget** | See C3.1. |

---

## B5. Screens

Each screen lists its blocks top to bottom. Screenshot names are in `screens/`.

**Page-title grid (Dec 10, Dan; strict).** Every page title, on tabs (Inbox, Ask, parked Later/Today) and pushed screens (Settings, Cleanup), follows one grid so titles sit on the same line from screen to screen:
- Title in `pageTitle` (= `displayL`, Archivo Black 40/40, −1), one line (scales down to 0.6 to fit), in a **44 pt row** starting at safe area + 8. The Inbox title row is the AccountSwitcher's 44 pt button; everywhere else `PageTitleText`.
- At most one secondary line, **under** the title, 4 pt below: `pageSubline` (Bitter Bold 16) `muted`. Never above the title. (Inbox: "24 unread · Thu, Dec 10"; Ask: "your inbox anything, or just search"; Inbox multi-select: "Select all in view" in `link`.)
- Trailing items (avatar, Done, Clear) align to the title row, not the bottom of the block.
- Titles are sentence case ("All mail", not "All Mail"), like every other label in the app.
- Code: `PageTitleText`, `PageSublineText`, `TabTitle`, `ScreenHeader` (`Shared.swift`); tokens `DS.TextStyle.pageTitle` / `pageSubline`. Verified on the iPhone 18 Pro Max simulator: "All mail" and "Ask" start on the same pixel row, as do their sublines.

### Inbox (`01-inbox-day.png`, `01-inbox-night.png`)

1. **Header row** (page-title grid below): the AccountSwitcher title, chevron and profile circle share one vertical center in a row at least 44 pt tall. Place the subline 4 pt below the row, using `pageSubline` `muted` "24 unread · Mon, Dec 7" under it (unread count of the current view; numbers roll on change; moved under the title Dec 10). AccountSwitcher title: current view name in `displayL` + 32 pt `card` circle with `chevron.down` 18 (heavy), gap 8, min height 44. Tapping it unfolds the account dropdown in place (see "Account switcher dropdown" below and C2.2). Right: avatar button 44, `primary` fill, "DM" initials → avatar Menu (Cleanup with count badge, Settings).
2. ~~SearchField~~ removed Dec 10 (Dan): it duplicated the Search tab, which opens Ask with the keyboard up. The shelf now sits right under the title. (The SearchField component stays in the design system.)
3. **Widget shelf** (C3). Default page 1 = **Needs you (wide)**, which is the green HeroCard in the mockup: `sparkles` 18 + "Sorted 38 new emails overnight" 14 SemiBold; headline `titleS` "4 need you today"; chips row (`onPrimarySoft`, padding 8×12, 14 Bold): "2 to reply", "1 bill due", "1 to sign"; **OnPrimaryButton** 48 "Start Morning Drop" + inline CountBadge "5 cards" (`soft`). The button reads "Resume Morning Drop · 7 left" mid-session and disappears when there is nothing to triage.
4. **Section header**: "Priority" `section` + "See all" `link` 14 Bold.
5. **Message list** (MessageRow, gap 8), scrolls under the bottom bar with the bottom fade. When filters are active, a chip row of active filters ("Unread ×") sits between the title and the shelf.
6. **BottomBar** with Inbox active.

### Account switcher dropdown (replaces `04-account-switcher-*.png`)
An inline dropdown that grows out of the Inbox title; no sheet. Panel: anchored to the title's top-leading corner, width = screen − 40, `card`, `r30`, 1.5 `line`, padding 8. Rows (current first): min 60, `r22`, padding 0×12, gap 12: AccountBadge 36, name in Archivo Black (24 pt), CountBadge 32; current row `soft` with a 1.5 `primary` border (no checkmark; the highlight is the selection mark); an unfolded mailbox's folders start 6 below its row, so two highlighted rows never touch; a trailing expander (`chevron.down` in a 32 `bg` circle, 44 target) unfolds that mailbox's folders under its row; favorite folders sit under their mailbox as 48 pt rows. "Manage accounts" row (48, `link`, `gearshape` 16, Bitter ExtraBold 15) 6 pt below. Behind the opaque switcher, the inbox dims, scales to 0.96, fades to 65% opacity and blurs 5 pt (C2.2). The `04-account-switcher` PNGs show the retired sheet; C2.2 wins. Full behavior in C2.2.

### Filter tray (`03-filter-tray-*.png`)
FloatingSheet, padding 12/20/20, gap 16. Header: "Filter and sort" `heading` + Reset (44 capsule, `card`, `link` 14 ExtraBold). Five groups, each: label 14 ExtraBold `muted`, gap 8, one horizontally scrolling row of Chips bleeding to the sheet edges (content inset 16). **Three choices up front** (Dec 9, "three choices" rule). A round + (32 circle, 44 touch) at the end of each group's label line unfolds a second row with the finer choices. Sort by (Newest*, Priority, Oldest · More: Sender, Unread first), Show only (Unread, Attachments, VIPs · More: Pinned, High priority), Accounts (the first 3 accounts; More only past 3), Category (Needs you, People, Bills · More: To reply, To pay, To sign, Receipts, Newsletters, Promos), Date (Any time*, Today, This week · More: Yesterday, This month, Before this month). (*) = single-select default. PrimaryButton L "Show 24 emails" with the live count.

### Message (`message-view-mockup.png`; replaces `02-message-*.png`)
Show the original email with its HTML, fonts, images and colors intact. At rest a header pill sits above the inset email and an action bar floats over the bottom. The first upward swipe opens the email full screen. The next swipe scrolls it. Respect both safe areas in all three states (standard, details and reading).

**Header pill, collapsed:** 8 below the top safe area, 16 from the sides, height 64, Capsule, `card` + 1.5 `line`, no shadow; padding 8, HStack gap 12, centered. Back button 44 circle `bg`, `chevron.left` 22 semibold `ink` (pops) · sender Avatar 36 (tint by address hash, initials Archivo Black 14) · text column (fills): sender Bitter ExtraBold 15 `ink`, subject Bitter Medium 13 `muted`, each 1 line, tail truncation · expand button 44 circle `bg`, `chevron.down` 20 bold. Tapping anywhere on the pill except Back expands it.

**Header pill, expanded.** The pill grows into a card (`r30`, padding 8, a continuous fill and stroke, `pillMorph`). The sender stays in the top row. The chevron turns up and the full subject replaces the one-line preview below the row. The expanding card pushes the email down with it, leaving the body bright and interactive. Keep the action bar in place. The header toggles the details closed. Below the row (inner padding 4/8, gap 4) show the full subject Archivo Black 22, line height 1.15, tracking −0.3, no truncation (`messageSubject`) · detail rows with a 44 pt label column (Bitter SemiBold 14 `muted`) and value (Bitter SemiBold 14 `ink`): From (address), To, Cc (only if present), Date ("Today, 6:02 AM") · tags row: category Tag (soft) + account Tag (outline), as on inbox rows · 8 below: **Summary** card `r24`, `primary`, `onPrimary` text, padding 16, gap 10: `sparkles` 16 + "Summary" Archivo Black 16; text Bitter Medium 15 / 1.5; a row of 40 pt capsules: promos and newsletters get "Unsubscribe" (`onPrimary` fill, `primaryDeep` text) and "Archive all N" (`onPrimarySoft`); personal mail gets its 2 suggested replies. Show the available summary immediately. Tall details scroll inside the card, with room for the beginning of the email below.

**Action bar:** 16 from the sides, directly on the bottom safe area, HStack gap 8, height 56. Archive 56 circle (`card`, 1.5 `line`, `archivebox`) · Delete (same, `trash`) · Reply fills the rest: 56 capsule `primary`, `onPrimary` `arrowshape.turn.up.left` 22 + "Reply" Bitter ExtraBold 16 · More 56 circle `ellipsis`. Toasts sit 12 above the bar.

**The email:** WKWebView, read-only, its own scrolling off, page scripts off, inside one UIScrollView that pans and zooms the fitted page up to 4×. The original HTML loads untouched: no injected CSS, fonts or colors; remote images load so it looks as sent. (The only addition is a `width=device-width` viewport tag for HTML that has none, so its natural width can be measured.) The web view is pinned to light appearance on an opaque white page (`emailPaper`), so emails look as sent in Night too. **Fit to width:** after load, read `document.documentElement.scrollWidth` (usually 600) and set `pageZoom = screen width / natural width` (never above 1), then size the web view to the rendered height (and follow later height changes, e.g. images). **Plain-text mail** (no HTML part) is wrapped in a minimal page, the only content we style: white, padding 16, Bitter Regular 16 / 1.6, `ink`, links `link`, URLs linkified. Content insets: top = pill + 8 gaps (the email starts just under the pill at rest); bottom = bar + 16 (the end scrolls fully above the bar).

**Full-screen reading.** At rest, use 16 pt side insets, 10 pt continuous corners and a 1.5 pt hairline. An upward swipe on the email removes those insets, corners and border, folds away the header and hides the action bar. Keep the web view fitted to the same width throughout. Consume that whole first swipe, including momentum, without advancing the text. Subsequent swipes scroll normally. Tap the page or swipe down 24 pt anywhere at normal zoom to restore Search in the header and Reply in the action bar. A single pull from full screen never closes a message. When controls return partway through a message, keep the paper full width to preserve the current paragraph. Reduce Motion uses a fade and keeps the email full width.

**Loading:** until the HTML has rendered and been fitted, a rounded placeholder (`card`, skeleton lines) sits where the email will be (it gets the same 16 inset and radius 10); the email then fades in over 150 ms. **Error** (body didn't download): inside the placeholder, "This email didn't load" (Bitter ExtraBold 16) and a "Try again" `primary` capsule.

### Ask (`05-ask-*.png`)
Gap 14. 1) "Ask" `pageTitle` (page-title grid), with the line under it finishing the sentence: "your inbox anything, or just search", Bitter Bold 16 `muted`, 4 pt below (Dec 10, Dan; replaces the "Searches Gmail, iCloud and Outlook" subline). **Empty state** (nothing asked, nothing typed): one **"Things you can ask" card** (`card` `r30`, padding 16, gap 8; header `sparkles` 16 `link` + "Things you can ask" `cardTitle`) with four rows, one per Ask power, divided by `line` hairlines inset past the icon: icon 40 circle `soft`/`softInk` 18 · question 14 Bold `ink` + hint `caption` `muted` · trailing `arrow.up.left` 16 `muted`. Rows: registration date ("Finds the date inside a notice"), Amazon total ("Adds up receipts, after refunds"), package ("Tracks orders across accounts"), "uber receipts" ("Or type a few words to search"). Tapping a row fills the input (not sent) and the card fades out; it returns when the input is cleared. Until M7 the examples are fixed (TODO(spec): build from recent mail). With the keyboard up, the bottom fade shrinks to the input band (input height + 32) so it doesn't wash out the card. 2) Question bubble: trailing-aligned, max width 290, padding 14×18, `r24`, `ink` fill, `bg` text 16 SemiBold/22.4. 3) **Answer card**: `card` `r30`, padding 18, gap 12: `sparkles` 16 + "Answer from 1 email" 13 ExtraBold `link`; answer `titleM`; explanation 15 `muted` /22.5; **source chip** (`sunkenSoft` `r22`, padding 10×12, gap 12: Avatar 40, subject 14 ExtraBold 1 line + meta 13 `muted` "Gmail · Dec 2", `chevron.right` 18 `muted`); actions: PrimaryButton S 44 ("Remind me Jan 15"), OutlineButton 44 "Open email". 4) "Try asking" label (14 ExtraBold `muted`) + prompt buttons (min 44, `r22`, `card`, padding 10×16, leading text 14 Bold). 5) **Ask input** fixed 100 above the bottom (just above the bar): 56 capsule `card` with 2 pt `primary` border, padding 0×8/0×18, placeholder "Ask or search…" 16 (Dec 10), mic button 40 circle `soft`/`softInk`. With nonblank input, the mic moves to the left inside the capsule and a 40 pt `primary` circle with an `arrow.up` in `onPrimary` appears at the right. Each has a 44 pt hit area. The completion menu sits 8 pt above the input with `card` fill, `r22` corners, a `line` hairline and up to four rows (C9). **Collapse button** (Dec 10, Dan): while the input is focused, a 56 circle (`card`, 1.5 `line`, `chevron.down` 18 `ink`) sits left of the input, 8 apart; tap puts the keyboard away and the bottom bar returns, so you can switch tabs or just read. It scales in from 0.6 with a fade and leaves the same way (`standard`). VoiceOver: "Hide keyboard". Tapping empty space or scrolling still dismisses too. 6) BottomBar, Ask active. Bottom fade 190.

### Morning Drop (`06-morning-drop-*.png`)
Full screen, no tab bar. Padding top (safe area + 8) / 20 sides / 32 bottom, gap 16. 1) Header: close IconButton (`xmark`), centered "Morning Drop" `section`, counter capsule 44 high `card` "1 of 5" 14 ExtraBold. 2) Progress: 8 high capsule `sunken`, `primary` fill = done ÷ total. 3) **Card stack** (fills remaining space): two cards peek behind (inset 12 and 24 from the sides, offset 16 and 32 down, `stack1`/`stack2`, `r36`). Top card: `card`, 1.5 `line`, `r36`, padding 22, gap 14: Avatar 44 + sender `bodyStrong` + "Gmail · 6:02 AM" `caption` `muted`; subject `titleS`; summary `bodyL` (1.55); **Suggestion box** pinned to the card bottom: `soft` `r24`, padding 14×16, gap 6, `softInk`: `sparkles` + "Suggested: Archive" 15 ExtraBold; reason 14/19.6. 4) **Action row**: 4 equal columns, gap 8, 8 above: circle 64, `card` + 1.5 `line` (suggested: `primary` fill, `onPrimary` icon), arrow icon 24; label under (gap 6) 13 ExtraBold: Archive, Snooze, Reply, Keep. **Done state** (replaces 3–4, centered, gap 18): 104 circle `primary` + `checkmark` 52; "All clear" `displayXL`; "5 emails in 1:48" 17 SemiBold `muted`; 4 tally tiles (grid gap 8, `card` `r24`, padding 14×4: number `titleS`, label 13 Bold `muted`: Archived, Kept, Snoozed, Replied); streak capsule `soft` padding 8×16 15 ExtraBold "6-day streak"; PrimaryButton L "Back to inbox". (The mockup's "Run it again" link is prototype-only; don't build it.)

### Cleanup (`07-cleanup-*.png`)
Pushed from the avatar menu; system Back (navigation bar); no tab bar. Gap 16. 1) "Cleanup" `pageTitle`. 2) **Count card**: HeroCard padding 24 gap 16: "1,206" `displayNum`; "emails you can clear, from 31 senders you never open" 15 SemiBold; two OnPrimaryButtons 48, equal width, gap 8: "Archive all" (filled), "Review first" (secondary). 3) SegmentedControl: Subscriptions / Old promos / Large. 4) **Sender rows**: `card` `r24`, padding 12/16/12/12, gap 12: Avatar 44 (15 pt initials, matching the inbox), name `bodyStrong` 1 line + meta `caption` `muted` ("212 emails · never opened", may wrap to 2 lines), Unsubscribe OutlineButton (44, 2 pt `primary`, `primary`/night `link` text 14 ExtraBold). Done state: `soft` fill, `softInk` text "Unsubscribed", no border.

### Settings (`08-settings-*.png`)
Pushed from the avatar menu; no tab bar. Groups 24 apart. System Back + "Settings" `pageTitle`. Sections: **Appearance**: SegmentedControl 48 high, `r28`: System / Day / Night (default System); applies instantly app-wide. **Accounts**: SettingsGroup rows with account badge 36 (provider logo), name 16 ExtraBold, label 13 `muted`, chevron; last row "+ Add account" (36 `soft` circle with `plus`, `link` 16 ExtraBold). **Inbox**: rows Swipe actions ("Archive, Read / Unread"; opens the two-choice page, C4.2), Widgets ("2 pages", or "Hidden" once the last page is removed; C3.6), Notifications ("Priority only"), AI sorting ("On"), Morning Drop (nudge time). Each opens a detail screen using SettingsGroup rows and Chips. **Add account → iCloud** (M4) pushes a page of its own, since Apple has no sign-in page for other mail apps: a SettingsGroup "Your iCloud Mail" with the address and app-specific password as 52-high field rows, a note that it's an app-specific password kept encrypted on the server, an "Open Apple Account" row (account.apple.com) with how to make one, and PrimaryButton "Connect iCloud" (disabled until both are filled; "Connecting…" while the server checks). A refused password shows the server's message as an error toast. "Sign in to iCloud again" opens the same page with the address fixed. Gmail and Outlook use their provider's page in a browser sheet. TODO(spec): no mockup for the iCloud page.

### Later and Today (not mocked yet; build with the same components)
- **Later**: `pageTitle` "Later"; SegmentedControl Waiting on / Snoozed / Pinned; MessageRows. "Waiting on" rows show "No reply in 4 days" as the tag and a "Nudge" OnPrimary-style capsule that opens a drafted follow-up.
- **Today**: `pageTitle` "Today"; one card per event (`card` `r24`, padding 14×16): time in Archivo 16, title `bodyStrong`, source account Tag; invites get Accept (PrimaryButton S) and Decline (OutlineButton) inline. Read-only otherwise. Flag both screens for Dan's review before polishing.

---

# Part C: Behavior

## C1. Ground rules

1. **One thumb.** Every frequent action is reachable in the bottom two-thirds of the screen. Top of screen is for reading (widgets, titles), not for doing.
2. **Undo, never "Are you sure?"** Archive, delete, unsubscribe, move and bulk actions all happen instantly and show an Undo toast. The only confirm dialog in the app is "Empty Trash."
3. **Every gesture has a visible twin.** Swipe actions also live in the long-press menu and the message toolbar. Nobody has to discover a gesture to use a feature.
4. **The finger leads, the UI follows.** Rows, cards and sheets track the finger 1:1 during a drag, then settle with a spring. Nothing animates *after* release that didn't start during the drag.
5. **Haptics mean something.** A small fixed vocabulary (C11). No haptic on ordinary taps.
6. **Same action, same name.** "Archive" button → "Archived" toast. "Unsubscribe" → "Unsubscribed."

---

## C2. Screen map

Bottom bar, left to right: **[Filter]  [ Mailbox · Search ]  [Compose]**

**Dec 10 (Dan):** the bar carries only Mailbox and Search. Later and Today are parked, not deleted: their views stay in `Screens/LaterToday/`, unwired. Snoozed mail is reached from the switcher's Snoozed folder, pinned mail from Starred. The Later/Today branches below describe the parked screens.

```
Filter button (round, left)  → opens the Filter tray (C2.1)
Tab bar (floating pill)
├── Inbox      ← home
│   ├── Widgets (top)
│   ├── Title = account switcher ("All mail ▾", "Gmail ▾"…)
│   ├── AI "needs you today" card ──"Start Morning Drop"──▶ Morning Drop (C10)
│   └── Message list ──tap──▶ Message view
├── Ask        (Search tab; "Ask your inbox": search plus direct answers across all three accounts; C9)
├── (parked) Later (snoozed, pinned, and sent mail waiting on a reply, with AI nudges: "No reply from Marcus in 4 days")
└── (parked) Today (today's meetings and invites pulled from mail across accounts; accept/decline inline)
Compose button (round, right)

Avatar button (top right of Inbox) → native Menu
├── Cleanup    (subtitle shows clearable count) ──▶ Cleanup screen (pushed, back button, no tab bar)
└── Settings   (Appearance: System / Day / Night, accounts, swipe actions, widgets, notifications, AI)
```

- Tab bar is always visible on top-level screens; it slides down out of view in Message view, Cleanup and Compose.
- Tapping the active tab again scrolls to top; a second re-tap clears all filters.
- AI categories (Needs you, People, Bills, Receipts, Newsletters, Promos) are no longer a tab. They live in the Filter tray and in widgets.
- **Today scope guard:** Today shows meetings and invites *that came through mail* plus a read-only agenda. It is not a calendar editor.

### C2.1 Filter tray

The filter button sits at the bottom-left of every list screen (Inbox, Search results, Later), always in thumb reach.

| Part | Behavior |
|---|---|
| **Trigger** | Tap filter button → the button's circle grows into the tray: a clip morphs from the button's frame (radius 32) to the floating card (`r36`), and closing folds it back the same way. Inside the clip, bottom to top: a `card` fill, the tray, the button's icon; plus the button's 1.5 `line` hairline drawn inside the outline. Opening, the icon and hairline fade off and the tray fades in over the fill; closing, the tray fades off first (`DS.Tray.copyFade`, 0.12 s ease-out), so what shrinks is the button itself and it lands looking like the button (its glass renders within a few levels of `card`). The morph runs on `DS.Tray.morph` (smooth spring, 0.35 s, no overshoot, `morphFrequent` 0.24 s after 2 opens), so it eases into the button and stops there. Every layer (clip, fill, hairline, icon) is drawn from one progress value per frame: an animatable clip shape runs on its own track and trailed the hairline by several frames (Dec 10 fix). The real filter button hides, instantly, while the tray covers it (open or folding back) and reappears the moment the fold lands; it pulses (`pulse`) right then, never earlier, and its count badge rolls to the new number (`.numericText()`). Placement: the button's frame is recorded only at rest (bar full size, tray closed); the card's own global frame is measured on the card (outside its drag offset), so the fold lands on the button exactly; the sheet layer is held at full screen by an empty view, so the card's place never shifts as the scrim comes and goes (it used to jump by the bar's inset). The tray stays mounted while closed, so opening needs no layout. Chips pulse (`pulse`) with a `.selection` haptic when turned on; "Show N emails" gives `.success` and the filter button pulses as the tray lands in it. Reduce Motion: cross-fade. Also: swipe up from the filter button. |
| **Badge** | When anything is active, the button shows a green count badge (e.g. "3"). This is how you know a filtered view isn't your whole inbox. |
| **Three, then +** | Each group shows 3 choices. A **+** at the trailing end of its label line (32 `card` circle, 1.5 `line`, `plus` 16 Bold `ink`; 44 touch) unfolds a second chip row under the first with the group's finer choices (`standard`; the row fades in from 8 pt above; the card grows upward). Open, the + turns 45° into × on an `ink` fill. One group open at a time, so the tray stays one screen tall. Closed with a finer choice turned on, the + fills `primary` (the filter badge's green) so it's never invisible. `.selection` haptic. Every open of the tray starts with all groups folded. A group with 3 or fewer choices has no +. |
| **Sort by** (pick one) | Newest · Priority · Oldest · More: Sender · Unread first |
| **Show only** (pick any) | Unread · Attachments · VIPs · More: Pinned · High priority (urgent or high) |
| **Accounts** (pick any) | Gmail · iCloud · Outlook (none picked = all; picking here overrides the title switcher, which then reads "2 accounts ▾"). More appears only with a 4th account. |
| **Category** (pick any) | Needs you · People · Bills · More: To reply · To pay · To sign · Receipts · Newsletters · Promos ("To …" narrow Needs you to one action) |
| **Date** (pick one) | Any time · Today · This week · More: Yesterday · This month · Before this month |
| **Live count** | The main button reads "Show 9 emails" and updates as you tap chips, so you never apply a filter that returns nothing. If the count hits 0, the button reads "No emails match" and is disabled. |
| **Reset** | Clears everything back to Newest / Any time. Undo toast. |
| **Dismiss** | Tap main button, tap the dimmed background, or swipe the sheet down. All three keep the filters. The swipe follows the finger 1:1 from where it lands (no jump when the drag is recognized); past 120 pt, or flicked past 300 pt, it folds back into the button on the same spring as the close, so it never bounces up first (`DS.Sheet`). |
| **Persistence** | Filters stay until you clear them or re-tap the active tab twice. When filters are on, a slim chip row appears under the Inbox title ("Unread × · Bills ×") so you can remove one without reopening the tray. |
| **Long press filter button** | Saved filters: "Work accounts unread", "Bills this month", etc. Save the current filter from the tray with a "Save as…" link (v1.1). |
| **Rows scroll sideways** | Each chip row scrolls horizontally, so the tray stays ~600 pt tall regardless of option count. |

### C2.2 Account switcher (mailboxes and folders)

Built for more than three accounts (e.g. two Gmails plus work Outlook), so it can't be a row of pills. The Inbox title *is* the switcher: it always names what you're looking at ("All mail ▾", "Gmail ▾", "Outlook ▾"), and the line above it shows that view's unread count.

**Concept.** The title ("All mail ▾") is the origin. Tapping it unfolds a panel downward from the title: the current mailbox becomes the panel's first row and the other mailboxes slide out from underneath it. Picking a row sends that row's name back up into the title spot, the panel folds back into the title, and the inbox content slides over to that mailbox. No sheet, no navigation push, nothing comes from the bottom of the screen.

**Open panel layout**
- Center each name on its badge and expander. Use the same optically centered single line for the title, mailbox rows and folder rows. Apply the 1 pt Archivo Black correction at the 40 pt title size before scaling the name.
- Anchored to the title's top-leading corner. Width = screen width − 40 (20 pt side insets). `card` fill, `r30` (.continuous), 1.5 pt `line` border, padding 8, no shadow.
- Rows: the current mailbox first, then the rest in account order (All mail, then each connected account in connection order; data-driven, any number, two of the same provider allowed). The order is fixed from the moment the panel opens until it next opens.
- Row: min height 60, `r22`, horizontal padding 12, HStack gap 12: AccountBadge 36 (All mail: `primary` with the account count; accounts: their provider logo, B1), name in Archivo Black (the title's 40 pt Text drawn at 0.6 = 24 pt), trailing CountBadge (unread), or a "Sign in again" outline Tag when the account needs it. Current row: `soft` fill + `checkmark` 16 `softInk` before the count (count `primary`).
- **Split row.** Tapping the row opens that mailbox's Inbox. A trailing expander (32 pt `bg` circle, 44 × 60 target) unfolds the mailbox's **folders** directly under its row; long-pressing the row (0.4 s) does the same. One mailbox is unfolded at a time.
- **Expanders** (mailbox rows and parent labels) use `chevron.down` while folded, rotating 180° to point up while open, on the same spring as the unfold. Reduce Motion: the rotation snaps with the 150 ms cross-fade.
- **Favorites.** Under each mailbox, its favorite folders: 48 pt rows indented 16, folder icon, name at 0.45 (18 pt), count. Tap opens the folder; context menu "Remove from favorites".
- Last row "Manage accounts": `gearshape` 16 + Bitter ExtraBold 15, `link`, height 48, 6 pt above it. Opens Settings → Accounts (adding and managing accounts live only there).
- Keep the panel solid. Below the header, fade the inbox and bottom bar to 65% opacity under the existing scrim. Scale the inbox to 0.96 from the top and diffuse it with a 5 pt blur. Reduce Motion skips the scale and blur. Reduce Transparency skips the blur.
- Reserve the title chevron’s 32 pt circle in both states. Hide it when the panel opens and keep it behind the solid card as it closes. Only the row expanders appear inside the card.

**Unfolded folders** (inline accordion; no second page): the folder list is revealed from the top edge down while every row below it is pushed down and the card grows, all on `folderExpand` (spring 0.46 / 0.94), so the reveal edge, the pushed rows and the card edge move as one. Folding reverses it. Rows are not faded, only revealed (Reduce Motion: 150 ms cross-fade). The unfolded mailbox's favorites are hidden (they're in the list). If the panel then needs to scroll, it scrolls the mailbox row to the top.
- Folder rows sit one indent (16) in from the mailbox row.
- Role folders in fixed order: Inbox, Starred, Snoozed, Sent, Drafts, Archive, Junk, Trash. Row 48 pt, `r22`: icon 16 `muted` in a 36 column, name in Archivo Black at 0.45, count trailing (unread for Inbox / Junk / labels, total for Drafts / Snoozed, none for Sent / Archive / Trash). Current folder: `soft` fill + checkmark.
- **All mail** shows the same roles, each combining every account (counts summed, lists merged newest first; each row keeps its account tag). Labels are per account, so All mail has none.
- An account then shows a "Labels" GroupLabel and its Gmail labels as a tree (child labels "Work/Clients" indent 16 per level; a parent gets a chevron that folds its children). Last row "+ New label" (`link`).
- Long lists scroll inside the card; the card stops 120 pt above the bottom of the screen (measured from where the title sits). Swipe up to close works whenever the rows don't scroll.
- Context menu on a folder: Add to / Remove from favorites (not on Inbox). On a label also: New label inside…, Rename… (children move with it), Delete label (confirmation: "Its mail stays in your other folders. Labels inside it stay too."). System folders can't be renamed or deleted. Name clashes show "A label with that name already exists".
- Outlook and iCloud have folders, not labels: the same rows read "Folders", "+ New folder", "New folder inside…", "Delete folder". Delete confirmations: Outlook "Outlook moves it, the folders inside it and their mail to Deleted Items."; iCloud "iCloud only deletes an empty folder. Move its mail out first." (a non-empty one is refused with that message). Move's "New label" reads "New folder" for them too.
- Loading labels: spinner + "Loading labels"; failure: the error + "Try again".
- Picking a folder: its row name flies into the title (the title becomes "Sent", the subline "Gmail · 12 unread" / "All mail · 3 drafts"); Inbox shows the mailbox name instead, so it cross-fades. The panel reopens with that mailbox unfolded while a non-Inbox folder is showing.

**Folder views.** Inbox and Snoozed come from the local cache. Every other folder is read from the server when opened (`GET /v1/folders/{folder}/messages`, 50 per page, loads more as the end scrolls into view): skeleton rows first, then the list under "N emails"; an empty folder shows its own empty state (e.g. Junk "No junk. Nothing suspicious got through."); a failed page keeps what's shown and offers Try again. Pull to refresh reloads the folder and its counts. Outside the Inbox: no widget shelf, no hero card, no Priority section. Row actions follow the folder (C4.2 "Folder-aware actions").

**The morph.** One `@Namespace`: `"box.<scope>"` ties each mailbox row's name to the title and `"folder.<scope>.<folder>"` each folder or favorite row's; `"accountPanel"` ties the panel background to the title's hit area. Every name is the same Text at the title size (Archivo Black 40); rows lay it out at 0.6. The visible text scales to fill its frame, so matched geometry interpolates scale and position; fonts never swap or cross-fade.

**Open** (tap the title): `.selection` haptic → the panel background grows from the title's frame to its full frame and the current mailbox's name moves from the title into row 1 (40 → 24), both on `accountMorph`. Other rows start at row 1's position, 12 pt higher, transparent, and slide down into their slots, 30 ms apart. Scrim, 0.96 scale, opacity and blur over 120 ms ease-out (`dim`). About 350 ms total, all interruptible.

**Pick a row**: `.selection` haptic; the row presses to 0.97. Its name flies up into the title and scales 24 → 40 while the other rows fold back up toward the title (bottom first, 20 ms apart, −12 pt, fading) and the background shrinks into the title. At the same moment the mailbox switches: the filter applies immediately from the local cache (no spinner); the message list slides 24 pt + fades in from the trailing edge if the new mailbox is later in the order, the leading edge if earlier; the subline and hero-card numbers roll (`.numericText()`). The selection persists, so the app reopens on the last mailbox.

**Close without changing**: tap the title or chevron again, tap the scrim, swipe up on the panel (≥ 40 pt or an upward fling), or the VoiceOver escape gesture. Exact reverse of opening; the mailbox doesn't change.

**Other ways in**
- **Long-press the Inbox tab**: the Inbox scrolls to the top, then the same dropdown opens. Tapping the compact (scrolled) title does the same.
- **Swipe the title** left/right (no dropdown): next / previous mailbox, keeping a system folder (Sent → the next mailbox's Sent; a label falls back to that mailbox's Inbox). The title name slides out and in (24 pt + opacity), the list slides the same way, `.selection` haptic per step.
- **Several accounts at once**: the Filter tray's Accounts chips; the title reads "2 accounts ▾" using the same title slide.
- A widget tap that targets one account switches the title too, so the header never lies about what's shown.

**Rules**: every animation is state-driven and interruptible (tapping mid-animation reverses, never snaps or queues); staggers are per-row animation delays, not timers. Input is never blocked; rows are tappable as soon as they're visible. **Reduce Motion**: no scale, offset or matched-geometry movement; the panel, rows and the content swap cross-fade in 150 ms; haptics stay. **Dynamic Type**: rows grow; at accessibility sizes the name gets its own line with badge and count below. **VoiceOver**: the title reads "Showing All mail, 24 unread" (in a folder: "Showing Sent in Gmail, 0 unread") with the hint "Double-tap to switch mailbox or folder."; opening announces "Mailboxes, menu" and moves focus to the current row; rows are buttons (the current one also selected) with a "Show folders" / "Hide folders" action; the expander reads "<name> folders, collapsed/expanded"; the escape gesture folds an unfolded mailbox first, then closes.

**Account colors**: each account keeps one badge color everywhere (dropdown, settings, the account tag on rows), always with its name beside it, never color alone.

### C2.3 Appearance

Day/night is set once in **Settings → Appearance: System / Day / Night** (default System, which follows iOS). There is no toggle on everyday screens.

### C2.4 Getting to Cleanup without a tab

Cleanup is a periodic job, so it comes to you instead of sitting in the bar:

1. **Avatar menu → Cleanup**, with a badge showing how many emails are clearable.
2. **Cleanup ready widget**, which only appears when it's worth it (100+ clearable or a new noisy sender).
3. **Filter tray → Category → Newsletters/Promos**: results list shows a "Clean up 212" button at the top.
4. **Long press any newsletter** → Unsubscribe or "Archive all from this sender," so small cleanups never need the Cleanup screen.

---

## C3. Mailbox widgets (the signature feature)

The top of Inbox holds a **widget shelf**: either **two squares side by side** or **one wide rectangle**. Each widget shows something worth knowing at a glance without opening anything.

### C3.1 Layouts

| Layout | Size (on 390pt-wide phone) | Use |
|---|---|---|
| 2 × square | ~169 × 169 pt each, 12 pt gap | Two separate stats |
| 1 × wide | 350 × 169 pt | One richer widget (a priority email, a list) |

- Corner radius 30 to match the AI card. Flat fills: one widget may use primary green, the other uses card cream (or night card), so the pair never looks like two identical tiles.
- The shelf can have **multiple pages** (swipe horizontally, page dots below). Default and maximum are 3 pages. Saved layouts keep their chosen pages.

**Widget visuals:** squares 169×169, wide 350×169, both `r30`, padding 18, gap 12 between squares. In a pair, the first square uses `primary` fill (`onPrimary` text) and the second `card` fill (`ink` text), so they never look like twins. Inside: label 14 Bold (`sparkles` 16 for AI widgets), main number `displayXL`, supporting chips or rows below in `caption`. Page dots: 6 pt circles, gap 6, 8 below the shelf, active = `ink`, inactive = `line`. The mockup's green "4 need you today" card **is** the Needs you (wide) widget.

### C3.2 Widget catalog (v1)

| Widget | Square shows | Wide shows | Tap goes to |
|---|---|---|---|
| **Needs you** | Big number + "to reply / pay / sign" chips | Same + the top 2 senders | Inbox filtered to Needs you |
| **Unread by account** | Total unread + 3 mini bars (Gmail/iCloud/Outlook) | Per-account rows with counts | Inbox filtered to that account (tap the row) |
| **Bills due** | Next due amount + date | Next 3 bills with dates | Inbox filtered to Bills |
| **Priority spotlight** | Sender avatar + subject (2 lines) | Sender, subject, 1-line AI summary, Reply / Archive buttons | Message view |
| **Cleanup ready** | Count of clearable emails | Count + top 3 noisy senders | Cleanup screen |
| **From VIPs** | Avatars of VIPs with unread mail | Latest message from each VIP | Inbox filtered to VIPs |

### C3.3 Priority takeover (the rule that makes it special)

When a message the AI rates **priority = urgent** arrives:

1. **Trigger:** new mail sync + classifier returns urgent (or sender is a VIP and the AI flags it as needing a reply).
2. **Rules:**
   - The shelf temporarily swaps to a **wide Priority spotlight** for that message, on page 1.
   - Your normal widgets slide to page 2 (they're not lost).
   - The spotlight stays until you open, reply to, archive or dismiss that message, or after 12 hours.
   - Several urgent messages → spotlight shows the newest, with "+2 more" chip that opens the Needs-you list.
   - Never more than one takeover at a time; it never covers the account pills or the list.
3. **Feedback:** card arrives with one spring drop-in (scale 0.96 → 1, 350 ms) and a single `.success`-weight haptic *only if the app is open*. Otherwise the push notification carries it.
4. **Dismiss:** swipe the spotlight up, or long-press → "Not urgent" (which also teaches the classifier).

### C3.4 Widget interactions

| Gesture | Result |
|---|---|
| Tap | Open the filtered view or message (table above). Widget scales to 0.97 while pressed. |
| Tap a sub-part (chip, account row, button) | Goes straight to that thing (e.g. tapping "1 bill due" opens that bill). |
| Long press | Context menu: **Swap widget**, **Make wide / Make square**, **Edit shelf**, **Hide shelf**. |
| Swipe left/right on shelf | Change shelf page. |
| **Edit shelf** mode | Widgets jiggle-free (no wobble); each shows a − badge, a "+ Add" tile appears, drag to reorder, tap Done. This is the only "mode" in the app and has a clear Done button. |
| Scroll the inbox down | Shelf collapses into a slim summary strip (e.g. "4 need you · 23 unread") that pins under the title. Scrolling back to top expands it. |

### C3.5 Widget states

| State | Look |
|---|---|
| Loading | Rounded skeleton blocks in the widget's own shape, no spinner |
| Normal | Data |
| All clear | Positive empty message, e.g. "Nothing needs you" with a check; the card turns fernwood (B1 accents) |
| Stale (sync > 15 min old) | Small "Updated 20 min ago" line; tap refreshes |
| Error (account disconnected) | "Gmail needs you to sign in again" + Reconnect button |

Mailbox and the Ask shortcut also ship as medium WidgetKit widgets.

---

### C3.6 Widgets pane and signature widgets (Dec 10, Dan)

**Shelf model.** `ShelfLayout` (stored as JSON in `Prefs.shelfLayout`): 1 to 3 pages, each `.wide(widget)` or `.squares(a, b)`; every widget is one row high. Default: page 1 Needs you (wide), page 2 New since you looked + Paper stack, page 3 Inbox mix. Preserve existing custom layouts. Squares take their fill from position (first `primary`, second `card`); wide widgets choose their own. Every widget is exactly 169 pt high (squares 169×169) and never stretches to match a neighbour; only accessibility text sizes let it grow. Pages keep their own height and the shelf follows the page on screen (`standard` spring), so the taller Needs you hero doesn't stretch the widget pages. Page dots only show with 2+ pages. A widget shows once: placing one that's already on the shelf swaps the two (when the outgoing one fits the other slot). TODO(spec): Priority takeover (C3.3) isn't built yet; when it is, it takes page 1 and page 3 drops out while it's up, so there's never a 4th page.

**Settings → Widgets** (redone Dec 10, Dan: "follow how Apple handles widgets on their home screen"). The page is the shelf itself, edited like the Home Screen in edit mode; nothing else on it. The shelf pages swipe exactly as on the Inbox (page dots under them; pages 32 apart here so the next page's badge stays off screen), each widget at its own row height. Each page rocks gently as one unit, neighbours out of step (`DS.Widget.jiggleAngle` 0.6°, `DS.Widget.jiggle` 0.14 s ease-in-out; still under Reduce Motion), with a "−" badge on its top-left corner: 32 `ink` circle, `bg` minus, 44 hit area, centred just inside the corner curve. "−" takes that page off; on the last page it hides the shelf (`Prefs.showShelf` false) and the page shows a dashed `line` r30 slot, "No widgets on your Inbox". Tap any widget to change it. Below: a centred "+ Add widget" capsule (`soft` fill, `softInk`, 44 high), hidden at 3 pages, then one `caption` `muted` line: "Tap a widget to change it." (adds "The shelf holds 3 pages." when full; "Widgets sit above your mail on the Inbox." when hidden). No Show/Hide chips, no "1 wide / 2 squares" chips, no page labels: the gallery decides a page's shape. **Gallery** (large sheet, "Add a widget" or "Change widget"): Signature then Everyday; in each, wide widgets across the sheet then squares two to a row, the real widget drawn with your mail and its name (`label` ExtraBold) and one line (`caption` `muted`) centred under it, as in Apple's widget gallery. Widgets that come in both sizes (A line from a letter, Unread by account) show in both. Picking a wide one makes that page wide; picking a square for a wide page makes it two squares with an unused partner; same size swaps as before (`ShelfLayout.put`). Adding puts the pick on a new last page (a square brings an unused partner) and scrolls to it (`ShelfLayout.add`); widgets already on the shelf show dimmed with "On page N" and can't be added again. The slot's current widget has an `ink` 2 pt ring and "On the shelf here". Up next and Waiting on a reply show dimmed at 50%, "Arrives with AI sorting", not pickable. **New widgets**: a widget is new until the gallery has shown it once or it sits on the shelf (`SeenWidgets`, `Prefs.seenWidgets`; the launch set of Needs you, New since, Paper stack, Tide, Unread, Bills due, Up next and Waiting on counts as met, so only later additions ever read as new). New ones get the `pop` NewDot before their name for that visit; closing the gallery marks the whole catalog seen, which also clears the dot on the Settings → Widgets row.

**Catalog now:** Signature: Inbox mix (wide) · Paper stack (square) · Tide (wide) · A line from a letter (square or wide) · Arrival clock (square). Everyday: Top senders (wide) · Recent files (square) · Needs you (wide) · New since you looked · Unread by account (square or wide) · Bills due · Snoozed, coming back · Quieted (all square unless noted). Coming: Up next, Waiting on a reply (M5 and sent-mail sync). Parked: Mail weather, Postmarks.

| Widget | What it draws |
|---|---|
| **Mailbox** (wide, oat chai) | The unread inbox count for the selected accounts, excluding snoozed mail. Raise the flag and stack envelopes at 1, 2, 3, 5, 8, 13, 21, 34 and 55 unread. Keep the front envelope seated on the lip. New letters slide up behind it and pack closer together as they fill the arch. Keep counting past the last envelope. At zero lower the flag, clear the opening and show “All read”. Tap for unread mail. The Home Screen shows all accounts using only the last count shared by the app. |
| **Inbox mix** (wide) | A ring chart of the last 30 calendar days of cached inbox mail for the selected accounts, excluding snoozed mail. The center shows total messages. Show the three largest categories, then the remaining messages combined. Use the backend category first, including explicit Other. For unclassified mail, try the subject then the snippet for receipts, bills, promos or newsletters in that order. Fall back to Mailing lists, People (same sender rules as A line from a letter), With files, then Unsorted. These hints are local to the report. Rank by count, then name for ties. Tap for the full breakdown and expand a group to open its messages. |
| **Top senders** (wide) | Rank sender addresses over the same 30 days. Show the leading three with avatars, counts and proportional bars. Tap for all senders and their messages. |
| **Recent files** (square) | The newest inbox email with an attachment in those 30 days. Tap for every matching message, newest first. |
| **New since you looked** | "New", the count in `displayXL` (or "Nothing new" `section`), then "since 9:14 AM" / "since yesterday" / "since Monday" (`caption`), and up to 3 newest distinct senders as 28 pt overlapping avatars with a 2 pt ring in the card's color. "Looked" = the last time the app went to the background (`Prefs.lastLooked`); never looked = since midnight ("today"). |
| **Paper stack** | "Unread", the count in `displayXL`, and the newest unread mail (up to 6) as a loose stack of flat envelopes: 72×48, r8, the mail's account fill, `onTint` hairline edge and flap V, each 9 higher than the one below, tilted ±5° and nudged ±4 alternately. A new letter drops in from above; reading or archiving one slides the top envelope off up and to the right (`standard`; Reduce Motion: fade). Zero: `envelope.open` + "All read". Tap: Inbox filtered to Unread. |
| **Tide** (wide, `card`) | "This week's tide", "3 unread" `titleS` + "of 43 this week" `caption` `muted` (or "All read" / "Calm all week"). A 56 pt band over the last 7 days at four points a day, lightly smoothed: everything that arrived as `soft` water under a 2 pt `primary` line, what's still unread as `primary` water inside it, so reading mail visibly lowers the tide; an 8 pt `ink` dot marks now on the `line` baseline. Day names under each day (`micro` `muted`), the last reading "Today". Levels animate with `standard` (none under Reduce Motion). A week rather than today, so a quiet morning still shows a real shape. VoiceOver: "This week's tide: 43 arrived, 3 still unread, busiest on Monday". |
| **Snoozed, coming back** | "Snoozed", the count in `displayXL`, "next back at 6 PM" / "tomorrow, 8 AM" / "Mon, 8 AM" (`caption`), and the next one's sender (28 pt avatar + name). Zero: `moon.zzz` + "Nothing snoozed". Tap: the Snoozed folder in the current scope. |
| **Quieted** | Senders you've unsubscribed from (row swipe, long-press or Cleanup), stored on the phone as sender → email count (`Prefs.quieted`; Undo takes it back off). "Quieted", the count in `displayXL`, "senders unsubscribed", then "They'd sent you 225 emails". Zero: "No one yet" + "Unsubscribe from a sender and they'll count here." Tap: Cleanup. |
| **A line from a letter** (square `primary`/`card` by position; wide `card`) | The opening of the newest inbox email from a person, set in `letter` (Bitter Regular 18/26) after an opening quote mark, 4 lines square / 3 wide, then the sender's 28 pt avatar, name and time. "A person" until M5 classifies mail: no List-Unsubscribe header, no automated local part (noreply, support, info, orders…), a 2–3 word capitalised name with no company words, not named for its own domain, and not from a company domain that writes from 2+ addresses. TODO(spec): replace with the `people` category in M5; the guess still lets some brands through. Empty: "No letters lately". Tap: opens that email. |
| **Arrival clock** | "Arrivals" with an 84 pt 24-hour dial on the right: midnight at the top, each hour a 3 pt round-capped bar from a 20 pt empty middle out to its share of the busiest hour, over a faint full-length track (`line` on card, `onPrimarySoft` on primary); bars `primary` (or `onPrimary`), and a 2 pt hand plus 8 pt dot at now in `ink` (or `onPrimary`). Under it "Busiest" (`caption`) and the busiest two hours, "9–11 AM" (`section`). Counts the cached inbox. Not tappable. |

## C4. Message list (Inbox, Ask results, Later, filtered views)

### C4.1 Tap

- **Tap row** → open Message view (standard navigation push).
- **Tap avatar** → select the row (enters multi-select, see 4.4). Gives a fast, discoverable selection path.
- Pressed state: row card darkens slightly and scales to 0.98 immediately on touch-down.

### C4.2 Swipe actions

Two directions, two stages each. **Short swipe** reveals the buttons; **full swipe** runs the outermost one.

| Direction | Short (reveal), edge inward | Full swipe (run) |
|---|---|---|
| **Right →** (leading) | Unread (Read on unread mail) · Pin | **Read / Unread** |
| **← Left** (trailing) | Archive · Snooze · Move | **Archive** |

- Every slot is **customizable in Settings → Swipe actions** (options: Delete, Archive, Read / Unread, Pin, Snooze, Move, Unsubscribe). Delete and Unsubscribe are off by default but always in the long-press menu.
- **Settings → Swipe actions is a visual example** (Dec 10, Dan): two left-swipe sets stacked 8 apart, each its own `sunkenSoft` r30 tile (padding 12). In each, a read sample message (`MessageRow`, "Northwind Air · Your boarding pass is ready", clipped to r24) rests swiped left at 0.54 of its width (just under the 55% full-swipe threshold) on that set's three buttons, full-swipe one at the right edge as in the Inbox; a 32 selection circle sits on the right (empty: 2 pt `line` ring; chosen: `primary` fill + `checkmark` `onPrimary`, and the tile gets a 2 pt `primary` border). The whole tile is one button (`PressableStyle` 0.98); choosing it writes all three left slots. Sets (`SwipeLeftPreset`): **Archive first** = Archive · Snooze · Move (default) and **Delete first** = Delete · Archive · Snooze (TODO(spec): the second set is a proposal). Each tile has a faint caption above it (`caption` style, `muted`, inset 16, 8 above the tile, hidden from VoiceOver since the tile's label says the same): "The tidy one: a long swipe tucks it into Archive" / "The no-nonsense one: a long swipe sends it to Trash"; sets are 16 apart. No per-button text options here. Below, a "Pick each button" group with one "More customization" row (subtitle "Swipe right: Read / Unread, Pin", or "Custom: …" when the left slots match neither set) that pushes the full five-slot page (`SettingsPage.swipeCustomize`).
- **Pin** keeps a message at the top of the mailbox until it's unpinned (Dec 10): the unfiltered inbox gets a "Pinned" section (newest first) above Priority, and the next heading becomes "Everything else". Filtered lists and other folders keep the chosen sort. Pin is the provider's star (Gmail STARRED), so it syncs. The pill icon names what it will do: `star` to pin, `star.slash` to unpin.
- One `SwipeAction` enum (delete, archive, toggleRead, pin, snooze, move, unsubscribe) owns each action's `fill`, `textColor`, `icon` and `label`; swipe rows, Settings and the long-press menu all read from it.

| Action | Fill / text tokens (B1) | Icon (SF Symbol, .semibold) | Label |
|---|---|---|---|
| Delete | `swipeDelete` / `onSwipeDelete` (brick red) | `trash` | Delete |
| Archive | `swipeArchive` / `onSwipeArchive` (soft rose) | `archivebox` | Archive |
| Read / Unread | `swipeRead` / `onSwipeRead` (green) | `envelope.open` (mark read) / `envelope.badge` (mark unread) | Read / Unread, per the message's state |
| Pin | `swipePin` / `onSwipePin` (gold) | `star` | Pin / Unpin |
| Snooze | `swipeSnooze` / `onSwipeSnooze` (slate blue) | `clock` | Snooze |
| Move | `swipeMove` / `onSwipeMove` (taupe) | `folder` | Move |
| Unsubscribe | `swipeUnsubscribe` / `onSwipeUnsubscribe` (plum) | `nosign` | Unsubscribe |

- Thresholds: reveal at 25% of row width; full-swipe commit at 55%. Crossing 55% fires a `.selection` haptic, scales the icon to 1.15 and extends the fill to the full row width behind the card. Dropping back under 55% reverses it with another `.selection` tick.
- The revealed area is a capsule behind the card in the action's fill. Content: icon 22 pt + label (Bitter ExtraBold 15), gap 8, inset 20 pt from the edge it was revealed from. The label hides when the revealed width is under 80 pt; the icon stays.
- On commit: row slides out, list closes the gap (250 ms), **Undo toast** appears above the tab bar for 5 s.
- Swiping one row closes any other open row.
- Swipe on the Priority spotlight widget = same actions as a row.

**Folder-aware actions.** The Archive slot (swipe, message bar, long-press menu) means "take it out of here", so it changes with the folder. Undo always restores the exact previous labels.

| Folder | Archive slot becomes | Delete | Snooze | Row leaves the list? |
|---|---|---|---|---|
| Inbox, Starred | Archive | Trash | yes | yes (Starred: only when unstarred) |
| Sent, Drafts, Archive | Archive only if the mail is also in the Inbox | Trash | yes | Archive: no; Trash: yes |
| Label | Remove label (`tag.slash`) | Trash | yes | yes |
| Junk | Not junk (back to Inbox) | Trash | no | yes |
| Trash | Restore (back to Inbox) | hidden: no "Delete forever" | no | yes |
| Snoozed | hidden (Unsnooze is in the menu) | Trash | Snooze again | yes |

Move from a folder removes that folder's label (from a label: that label; from Junk/Trash: out of it). In Sent and Drafts rows show the recipient instead of the sender. TODO(spec): "Delete forever" and "Empty trash" need Gmail's full-access scope; not offered.

### C4.3 Long press ("hold for more")

Hold 0.4 s → haptic (`.impact(.medium)`) → background blurs, row lifts into a **preview card** showing the first ~10 lines of the email plus the AI summary, with a menu under it:

```
Open                  (lists only)
Reply                 Forward
Archive               Delete
Mark unread           Pin
Snooze ▸ (Later today / Tomorrow / This weekend / Next week / Pick…)
Move to…
Select
More ▸
  Not important / Important   (feeds the AI)
  Mute thread
  Unsubscribe           (only when the email has List-Unsubscribe)
  ───
  Block sender
```

- **Hick's law (Dec 9):** the top level keeps the frequent actions (three paired rows, Snooze, Move, Select); the occasional ones fold into More, so the first look offers a handful of choices instead of thirteen.

- **Tap the preview** → opens the full message.
- Drag finger onto a menu item and release → runs it (one continuous gesture).
- Built with SwiftUI `.contextMenu(menuItems:preview:)`, so it gets native lift, blur and haptic.

### C4.4 Multi-select

Entry points: tap an avatar, or long-press → Select.

- Selected rows: primary-green ring + checkmark replaces the avatar.
- Drag one finger down the avatar column to select a run of rows.
- Bottom bar (replaces the tab bar): **Archive · Delete · Read · Move · More**. Title shows "4 selected", and a **Select all in view** button.
- Done / tap empty space exits.

### C4.5 List-level gestures

| Gesture | Result |
|---|---|
| Pull down | A smiling note peeks out of a green envelope as the list moves. At 64 pt, refresh all accounts once per drag with a light impact. The note bobs while checking, then confirms success with a haptic, a pulsing check and “Updated just now” for 2 s. On failure, show the connection or update error. The capsule scrolls with the list. New inbox rows slide down 24 pt and fade in during the refresh. Reduce Motion keeps the note still and crossfades the states and arrivals. |
| Scroll down | The large title tracks the scroll: it fades and shrinks to 0.9 toward its leading edge over the first 56 pt. Past that, a compact bar pins under the status bar: the title centered (Archivo Black 16 + chevron, tap to switch mailbox) over the summary line ("4 need you · 23 unread", 14 `muted`). The title condenses in from the large title's corner (scale 1.3, offset −36/+10, 4 pt blur → identity, `standard`); the bar's `bg` fades in separately, ending in `r30` bottom corners feathered 8 pt. Reduce Motion: fades only. Sides of the bar (Dec 10): leading, today's date on two lines ("Thu" / "Dec 10"); trailing, "Updated" / the last clean sync's time ("10:45 AM"), both 14 `muted`. The stamp shows each time the bar appears and fades (with a 2 pt blur) after 5 s (`DS.CompactHeader.stampHold`); background polls don't bring it back. No sync yet this session: no stamp. Hidden in multi-select. |
| Tap status bar | Scroll to top (system behavior). |
| Horizontal swipe on account pills | Scroll pills (when more accounts are added). |

---

## C5. Message view

| Gesture / control | Result |
|---|---|
| Swipe from the left edge | Back to the list (system back, never overridden). |
| With controls visible at normal zoom, pull down at the top of the email past 100 pt, then let go | Back to the list. |
| **Swipe left / right on the header pill** | Next / previous message in the list it was opened from (cross-fade; the email scrolls back to its top). `.selection` haptic per page, `.impact(.rigid)` at the end of the list. VoiceOver: "Next message" / "Previous message" actions on the pill. |
| Tap the sender or chevron | Toggle the inline details (subject, From / To / Cc / Date, tags, Summary). The email moves down or up with the card. |
| Swipe up on the email | First swipe enters full-screen reading without scrolling. Subsequent swipes scroll. |
| Tap in full screen or swipe down 24 pt at normal zoom | Restore the header and actions. From the standard view, pull 100 pt at the top to return to the list. |
| Back button | Pops the view. |
| Archive / Delete (bar) | Runs the action with the Undo toast, then goes to the **next** message (previous if it was the last, back to the list if none are left). Undo brings the message back on screen. |
| Reply (bar) | Opens the compose sheet as a reply (To the sender, "Re: subject"). Never overwrites a draft in progress. |
| More (bar) | The same menu as long-pressing a row (C4.3), minus Open / Select; Reply there also opens compose. |
| Summary buttons | Promos/newsletters: Unsubscribe; Archive all N (this sender's mail). Personal: suggested replies open compose pre-filled and **never send automatically**. |
| Message removed while open (More, Summary, elsewhere) | Moves to the next message, or back to the list; no error. |
| Tap a link | Opens in SFSafariViewController (non-web links, e.g. `mailto:` / `tel:`, open their app). |
| Long press a link | System link preview; committing it opens the link like a tap. |
| Long press body text | Native text selection inside the web view. |
| Long press an attachment | Quick Look preview + Save / Share. TODO(spec): attachments arrive with M3. |
| VoiceOver | Pill reads "Outdoor Supply Co., Winter layers, 30% off for 48 hours" with the hint "Double-tap for details."; bar buttons are Archive, Delete, Reply, More; the email's own content stays accessible inside the web view. |

### C5.1. Likely fraud warning

**What the reader sees.** When a check flags the open message, show **Likely fraud** with one specific reason, such as “Pressures you to send money now.” Place the native banner below the header and above the sender’s content. Keep it visible in full-screen reading. On a swipe to another message, discard the previous warning and ignore late results for that message. The warning leaves the message, actions and link behavior unchanged. An unflagged message can still be fraudulent.

**Appearance.** Use `DS.Color.swipeDelete` with `onSwipeDelete` foreground, `DS.Radius.r22` continuous corners and the `exclamationmark.shield.fill` symbol at `DS.Icon.buttonIcon`. Use `cardTitle` and `caption` with `DS.Space.tight` between them. Use `DS.Space.inner` for the icon gap and vertical padding, and `DS.Space.screenH` for horizontal padding. Keep the reason on one line where it fits and wrap rather than truncate at larger text sizes. VoiceOver reads the title and reason together.

**When checks run.** On open, the iPhone checks the sender name, From address, subject and snippet. Once WebKit renders the body, the reader reassesses the message using visible text, resolved links, password fields and any cached authentication results. The first matching rule supplies the reason. If no rule fires, the reader checks domain reputation. These checks run without an AI call.

| Evidence | How the reader uses it |
|---|---|
| Sender identity | Compare recognizable company and support names with known company domains and their subdomains. Check for lookalike letters, substituted digits and misleading domain suffixes. A company can use several addresses. A familiar From address alone cannot establish identity. |
| Scam tactics | Look for English phrases that pressure the reader to transfer funds or buy gift cards, request passwords or codes, change payment details, demand fees to release winnings, or request remote access for a refund. Urgency alone does not trigger the banner. |
| Deceptive links | Compare displayed and resolved hosts, inspect explicit redirect destinations, and check for misleading password resets, lookalike sites and disguised hosts. Long links alone are insufficient. The scanner does not follow links or inspect attachments. |
| Sender authentication | The backend reads the receiving provider’s `Authentication-Results` trace when fetching a Gmail, Outlook or iCloud body. A sensitive request with DMARC failure triggers a warning. Under pressure, a sensitive request also triggers one if both SPF and DKIM fail and DMARC has no pass. A lone SPF failure is insufficient. A pass never overrides other evidence. |
| Domain reputation | Compare exact sender, link and redirect hostnames against the locally cached PhishDestroy DNS-active list. A match can trigger a warning on its own. The device downloads the public list in bulk without sending message content or queried domains. |

**Coverage and offline behavior.** The backend caches provider-reported outcomes alongside the body. It does not independently verify signatures. Missing or unrecognized results and older cached bodies without results count as unknown. The reader examines up to 32,000 characters of rendered text and 100 web links, with up to three explicit redirects per link. On use, refresh the domain list after 24 hours and retry failed downloads after one hour. With no list or one at least seven days old, skip reputation checks and continue with available local evidence. See [backend setup, data source and tests](../backend/README.md#message-fraud-checks).

---

## C6. Cleanup

| Element | Interaction |
|---|---|
| **Archive all** (big card) | Instant, runs on the backend; card turns into a progress state "Archiving 1,206…" with a bar; completes with "1,206 archived" + Undo for 10 s. |
| **Review first** | Opens a sheet grouped by sender, everything pre-checked; uncheck to keep. |
| Segmented tabs | Tap or swipe horizontally between Subscriptions / Old promos / Large. |
| **Unsubscribe button** | One tap → button morphs to "Unsubscribed" (soft green) with a light haptic. Uses RFC 8058 one-click when available; otherwise the AI-found link opens in an in-app browser sheet. |
| Swipe left on a sender row | Archive all from this sender |
| Swipe right on a sender row | Keep (hides it from Cleanup suggestions) |
| Long press sender row | Preview their last 5 emails + Unsubscribe / Archive all / Delete all / Always keep |
| Tap sender row | List of that sender's emails |

Peak moment: after a big cleanup, the count card animates down to 0 and shows "Inbox lighter by 1,206 emails." That's the moment worth designing well.

---

## C7. Compose

New message, reply, reply all and forward are one full-screen compose screen in six states, whose controls change with context. Visual reference: `Design/Paper-Mail-compose.png` (day only; night uses the existing night tokens, and the email body stays white). Built in `email/Screens/Compose/` with tokens in `DS+Compose.swift`; the body is a TextKit 2 `UITextView` (see "State 2").

### Principle
Only one set of tools is on screen at a time, and it follows what you're doing:
- addressing → address fields + contact suggestions
- writing → collapsed header + toolbar above the keyboard
- Aa → Format panel instead of the keyboard
- clip → Attach panel instead of the keyboard
- Write with AI → prompt card
Transitions use the standard spring (response 0.32, dampingFraction 0.86), interruptible, and respect Reduce Motion (150 ms cross-fades).

### Presentation
- Full-screen cover over the current screen, background DS.Color.bg.
- Header, 8 pt below the top safe area, 16 pt side insets:
  - left: close button (44 pt circle, card fill, 1.5 line border, xmark)
  - center: title in Archivo Black 18: "New message", "Reply" or "Forward"
  - right: Send button, a 44 pt capsule with PMIcon.send 18 + "Send" in Bitter ExtraBold 15
- Send states:
  - enabled (primary fill, onPrimary text) when there's at least one valid recipient and either body text or an attachment
  - otherwise disabled (sunken fill, muted text), but still tappable: tapping shows a short inline hint under the To row ("Add a recipient")
- Close never asks. If there's any content, save the draft and show the toast "Saved to Drafts · Undo"; Undo reopens compose with everything intact. If there's no content, just close.

### State 1 — Addressing (fields card)
- 16 pt below the header: a card (radius 24, card fill, 1.5 line border) with rows separated by 1 pt line rules.
- Each row: min height 48, label column 52 pt (Bitter SemiBold 14, muted), then the content.
- Rows:
  - From: an account chip (30 pt capsule, 1.5 line border, account badge 22 + "Gmail · dan@gmail.com" in Bitter Bold 14 + chevron.down). Tapping it opens a menu of connected accounts and their send-as addresses. New messages default to the account currently shown in the Inbox (All mail → last used). Replies default to the account that received the message.
  - To: recipient tokens + a text field.
  - Cc and Bcc are separate 44 pt buttons at the trailing edge of To. Tapping one focuses only that field. Empty optional fields collapse on blur. Keep populated rows visible when addressing a reply, editing a saved draft or returning from the body. Return never opens Bcc.
  - Subject.
- Recipient tokens:
  - 30 pt capsule, soft fill, softInk text, Bitter Bold 14, with a 22 pt avatar.
  - Created on return, comma, space after a valid address, or when picking a suggestion.
  - Invalid address: same token with a 1.5 pt swipeDelete border, plus an inline "Check this address" under the row.
  - Tapping a token selects it; backspace on a selected token removes it; long-press shows Copy, Edit, Remove.
- Suggestions while typing in To/Cc/Bcc:
  - a "Suggestions" label (Bitter ExtraBold 13, muted), then a card list directly under the fields card
  - rows 56 pt: avatar 36 with 14 pt initials like the message header + name (Bitter ExtraBold 15) + address (Bitter Medium 13, muted)
  - source: device contacts plus recent correspondents from the backend, ranked by how often and how recently you've emailed them
  - Warm recent correspondents and already-authorized device addresses independently on app activation and compose entry. Keep the search index in memory for the signed-in session. Refresh recent results after five minutes on the next activation or compose entry, and invalidate device results on contact or permission changes. Request access only when typing.
  - max 4 rows, scrollable when space above the keyboard is limited
- Focus order: To → Subject → body. New messages start in To. Replies and forwards start in the body.

### State 2 — Writing (body + toolbar)
- When the body gets focus, the fields card collapses into a summary pill: 56 pt, radius 28, card fill, 1.5 line border.
  - contents: first recipient's avatar 36 (or stacked avatars for more), "To Priya Shah" (or "To Priya + 2") in Bitter ExtraBold 14, the subject below it (Bitter Medium 13, muted, 1 line), and a 40 pt chevron.down circle
  - If the first recipient is in Cc or Bcc, use that field name in the summary.
  - use matchedGeometryEffect on the fill and stroke together so the card morphs into the pill
  - tapping the pill expands the fields again and moves focus to To
- Body, 16 pt below the pill, 16 pt side insets: white (#FFFFFF), radius 10, 1.5 line hairline, inner padding 16. It must look like a real email:
  - default text: Helvetica 16, line height 1.55, color #111111, in both day and night (the body stays white in night mode, like the message view)
  - placeholder "Message" in #9A9A9A
  - the signature for the From account is inserted below two blank lines; it updates if From changes
  - replies/forwards: the quoted original sits below the signature as a collapsed row inside the body ("Show quoted text", Bitter Bold 13, link color). Tapping expands it as standard email quoting.
- Rich text editing: use a UITextView (TextKit 2) wrapped in UIViewRepresentable, backed by NSAttributedString, so formatting, selection and the custom keyboard panels work reliably. (If the SwiftUI TextEditor + AttributedString rich text on our minimum iOS covers all of this, you may use it instead; tell me which you chose and why.)
- Toolbar: the text view's inputAccessoryView, a row 16 pt from each side, gap 8:
  - Aa (44 pt circle, Archivo Black 17)
  - attach, camera, photos (44 pt circles, card fill, 1.5 line border)
  - "Write with AI": flexible-width 44 pt capsule, soft fill, softInk, PMIcon.aiwrite 16 + Bitter ExtraBold 14
  - the active button turns ink-filled with a bg-colored icon (duotone icon allowed)
- The toolbar is visible whenever the body is focused. It's hidden while addressing.

### State 3 — Format panel (tap Aa)
- Replace the keyboard by setting the text view's inputView to the panel; the toolbar stays on top. Height = the last keyboard height (default 336).
- Panel: bg fill, 1.5 line top border, padding 16, gap 12:
  - header: "Format" (Archivo Black 18) + "Done" (Bitter ExtraBold 15, link color), which brings the keyboard back
  - row 1: B, I, U, S toggles (48 pt tall, radius 16, equal width). Active = ink fill, bg text. They reflect the formatting at the cursor/selection.
  - row 2: font menu (Helvetica, Georgia, Times New Roman, Courier, System) + size stepper (− 16 +, steps 12/14/16/18/22/28)
  - row 3: 5 color swatches, 36 pt circles: #111111, #2F7D4F, #2E5AAC, #B5473A, #7A7F86. Selected gets a 2 pt bg ring + 2 pt ink ring.
  - row 4: bullet list, numbered list, outdent, indent, quote (48 pt buttons)
- Formatting applies to the selection, or to new typing if there's no selection. Undo/redo via the system shake and three-finger gestures.

### State 4 — Attach panel (tap the clip)
- Same inputView mechanism and height. Header "Attach" + "Done".
- One row of 4 recent photos from PhotoKit (radius 14, square). Use display-sized thumbnails. A tap immediately adds a 3 pt primary ring and a numbered badge. A second tap cancels the selection. Send waits for selected photos to finish attaching. If photo access is limited or denied, hide this row; "All photos" still works through PHPicker with no permission needed.
- 2×2 grid of 52 pt buttons (radius 18, card fill, 1.5 line border, icon 20 + label in Bitter ExtraBold 15):
  - All photos → PHPickerViewController (multi-select)
  - Take photo → camera
  - Scan document → VNDocumentCameraViewController, saved as a multi-page PDF named "Scan <date>.pdf"
  - Files → UIDocumentPickerViewController
- The camera and photos buttons in the toolbar are shortcuts for "Take photo" and "All photos".
- Attachments appear inside the white body, after the text, as rows:
  - radius 14, fill #F4F4F2, padding 8 vertically and 12 leading
  - 36 pt thumbnail (images) or a file-type tile (e.g. PDF in #B5473A on #F4E1DD)
  - name (Helvetica SemiBold 13) + size line (Helvetica 13, #777777)
  - xmark to remove
- Images:
  - a size line like "2.1 MB · will send at 640 KB"
  - tapping the row picks Small / Medium / Large / Actual size (default Medium)
  - convert HEIC to JPEG on send
- If the total exceeds the provider limit (25 MB for Gmail, around 20 MB for Outlook and iCloud), show an inline warning under the attachments and keep Send enabled; the server reports the exact error if it fails.

### State 5 — Write with AI (prompt card)
- Tapping "Write with AI" turns the toolbar into a prompt card above the keyboard (matchedGeometryEffect from the button):
  - radius 26, card fill, 2 pt primary border, padding 16, gap 8
  - header: PMIcon.aiwrite 16 + "Write with AI" (Archivo Black 16) + close xmark
  - a multi-line text field, Bitter Medium 16, auto-growing, max 5 lines, placeholder "Say what you want to write"
  - tone chips (36 pt capsules, single select): Friendly (default), Formal, Short, Detailed
  - footer: context note (Bitter SemiBold 12, muted) + a "Write it" button (44 pt primary capsule with PMIcon.sparkle 15)
  - context note, for replies/forwards: "Uses Priya's email for context". For new mail: "Uses your recipients and subject".
- Send POST /compose/draft with { prompt, tone, from_account, recipients, subject, thread_message_ids, existing_body } and stream the result.

### State 6 — AI draft in place
- The keyboard hides. The draft streams straight into the white body, replacing the placeholder (or the existing text if the prompt said to rewrite it).
- While a draft is "pending", the body gets a 2 pt primary outline (instead of the hairline) and a "Drafted by AI" tag on its top edge:
  - tag: 26 pt capsule, primary fill, onPrimary, PMIcon.sparkle 13 + Bitter ExtraBold 12, 16 pt from the left, centered on the top border
- The draft is normal, editable text. Editing it is allowed and doesn't remove the tag.
- Bar 32 pt above the bottom safe area:
  - a row of refine chips (36 pt soft capsules): Shorter, Warmer, Formal, Edit prompt. Each re-runs with that instruction in place; Edit prompt reopens the card with the previous prompt.
  - "Try again" (48 pt outline capsule) + "Use this draft" (48 pt primary capsule, flexible width)
- "Use this draft" removes the outline and tag and returns to State 2. Closing the prompt card without using a draft restores the body exactly as it was before.
- The AI never sends. If the user hits Send while the draft is still pending, treat that as accepting it.
- Errors: if generation fails, show inline in the card ("Couldn't write that. Try again.") and keep the prompt.

### Sending, drafts, undo
- Build a multipart/alternative message: HTML from the attributed string (inline styles only, no external CSS) plus a plain-text part. Attachments go as standard MIME parts; inline images are cid-referenced.
- Send: the cover slides down, a bottom card leaves the rest of the screen interactive. A paper note folds into an envelope and flies to a mailbox above a 12 pt progress bar and a full-width 56 pt Undo Send button. Reduce Motion keeps the illustration still. The countdown runs for 5 s independently of other toasts, then the backend sends via the From account's provider. The message only goes to the server after the undo window. On failure: the toast "Didn't send · Open" reopens compose with everything intact.
- Drafts: autosave locally 2 s after the last change. Sync to the provider's Drafts (Gmail drafts API, Graph drafts, IMAP APPEND to Drafts) every 15 s and on close. Reopening a draft restores fields, body, formatting and attachments.
- Haptics: .selection when a recipient token is created; .success when sending is confirmed.

### Accessibility
- Every toolbar and panel button has a label (Format, Attach, Camera, Photos, Write with AI, Bold, …) and the selected trait when active.
- Dynamic Type scales the app's UI. The email body keeps the size you set (that's the actual email), but the text view supports pinch-to-zoom.
- VoiceOver announces "Draft written by AI, editable" when a draft lands.

---

## C8. AI categories

(Formerly the Sorted tab; now reached through the Filter tray and widgets.)

- Categories: Needs you, People, Bills, Receipts, Newsletters, Promos.
- Picking one in the Filter tray shows that list with the same row gestures as Inbox.
- Long press a category chip in the tray → Rename / Hide / Auto-archive after N days.
- Moving a message to a different category is a training signal for the AI; toast says "Moved to Receipts. I'll sort these here from now on" with Undo.

---

## C9. Ask your inbox (the Ask tab)

**Ask your inbox on the Home Screen** (medium). A field labeled “Ask or search…” opens the Ask tab and focuses its input. All typing happens inside the app. The widget contains no mail or question history.

Search and question-answering in one place, across Gmail, iCloud and Outlook at once.

| Part | Behavior |
|---|---|
| **Input** | The empty field shows a mic on the right. With nonblank text the mic moves left and a submit arrow appears on the right. The arrow and keyboard Search or Send key submit the same text. While a request is pending, prevent duplicate submission. The mic currently points to keyboard dictation. The separate collapse button dismisses the keyboard and suggestions. |
| **Autocomplete** | After a 150 ms pause with 2–100 characters, offer up to four local suggestions. Reuse the positions of up to 500 newest eligible inbox messages. Match sender names, addresses and subjects without loading bodies, calling an API or invoking AI. Use question words, punctuation and follow-up context to recognize questions. Question suggestions fill the field for review. |
| **Search suggestions** | For “apple”, offer a matching sender with the address shown, a subject filter if relevant, regular inbox search and an editable question about the sender when available. Sender and subject selections immediately list matches across the full local inbox with current filters and sort order. Sender selections match the exact address. Regular search uses the usual ranked search path with cloud AI disabled. |
| **Two kinds of query, one box** | Keywords ("priya databricks") return a ranked email list. Questions ("When does my car registration expire?") return an **answer card**. The app decides; a "Show all matching emails" link is always under the answer. |
| **Answer card** | Big direct answer (Archivo Black), one-line explanation, and the **source email chip** it came from (tap to open). Every answer cites at least one email; if it can't, it says "I couldn't find that in your mail" and shows the closest matches instead. Never a guess. |
| **Action button** | Each answer offers the obvious next step: "Remind me Jan 15", "See all 9 orders", "Reply: Thursday works". Replies open a draft; nothing sends on its own. |
| **Math questions** | Totals ("How much did I spend on Amazon in November?") show the figure plus "Across 9 orders, after refunds" and list the orders behind it, so the number can be checked. |
| **Try asking** | Empty screen: the "Things you can ask" card (B5 Ask). After an answer: suggestion chips under it, built from your recent mail (bills, trips, packages, people you're waiting on). |
| **Follow-ups** | Ask a follow-up and it keeps context ("and October?"). Thread clears when you leave the tab or tap Clear. |
| **Filter button** | Still works here: narrows what Ask searches (e.g. only Outlook, only this month). |
| **Privacy** | Questions run against your own synced mail through your backend. Ask for consent before sending questions and excerpts to Anthropic. Settings → AI sorting → Claude for Ask changes that choice. History stays on-device and can be cleared in Settings. |
| **States** | Thinking (answer card shows a shimmering skeleton within 100 ms), answered, no answer found, partial answer ("Found 2 of 3 receipts"), offline ("Ask needs a connection; searching downloaded mail instead"). |

## C10. Morning Drop

A once-a-day triage ritual: overnight mail as a stack of cards you flick through in about two minutes.

| Part | Behavior |
|---|---|
| **Entry** | "Start Morning Drop · N cards" button on the Inbox AI card, a Morning Drop widget, or the morning notification ("12 new since last night. Drop takes ~2 min"). Available any time there are 3+ untriaged emails; "morning" is just the default nudge time (set in Settings). |
| **Screen** | Full-screen, no tab bar. Close (×) top-left, "3 of 12" top-right, progress bar under the header. One card at a time with the next two peeking behind it. |
| **Card** | Sender, account and time; subject in Archivo Black; 1–2 line AI summary; a green **Suggested** box with the action and *why* ("You haven't opened this sender in 3 months"). |
| **Gestures** | Swipe **left = Archive**, **up = Snooze**, **down = Reply**, **right = Keep**. Card follows the finger and tilts slightly; the action's label fades in as you pass the commit threshold (35% of width / 25% of height), with a selection haptic. |
| **Buttons** | Four round buttons under the stack do the same four actions; the suggested one is filled green. Tap and swipe are equal citizens (VoiceOver uses the buttons). |
| **Snooze** | Uses the suggested time ("Dec 15, three days before it's due"); long-press the Snooze button for other times. |
| **Reply** | Opens a half-height sheet with the AI draft already filled in; Send returns you to the stack, Cancel puts the card back on top. |
| **Undo** | Shake or tap the "Undo" pill that appears for 3 s after each card: the last card flies back. |
| **Finish (the peak moment)** | "All clear", time taken ("5 emails in 1:48"), a tally (Archived / Kept / Snoozed / Replied) and the streak chip ("6-day streak"). One spring animation, one success haptic. Button: Back to inbox. |
| **Learning** | When you override the suggestion, the AI learns per sender. After a week, suggestions should be right ~9 times in 10; the Settings screen shows the current hit rate. |
| **Leaving early** | × saves progress; the button on the Inbox card changes to "Resume Morning Drop · 7 left". |
| **Streak rules** | A day counts if you finish a Drop. Missing a day resets quietly. No guilt messages, no push nagging. |

## C11. Feedback vocabulary

### Haptics

| Moment | Haptic |
|---|---|
| Swipe crosses commit threshold (either direction) | `.selection` tick |
| Long press opens menu | system (from `.contextMenu`) |
| Pull to refresh triggers | `.impact(.light)` |
| Archive / delete commit | none (the row leaving is feedback enough) |
| Unsubscribe success | `.success` |
| Priority takeover arrives (app open) | `.success` |
| Error (send failed, sync failed) | `.error` |
| Confirmation toast without Undo (label created, renamed, account named) | `.success`, with the toast icon's pulse |
| End of list when paging messages | `.impact(.rigid)` soft |

### Motion tokens

| Token | Value | Use |
|---|---|---|
| `tap` | spring(response 0.16, damping 0.8), scale 0.97–0.98, on touch-down | Pressed state |
| `quick` | spring(response 0.25, damping 0.9) | Toasts, chips, toggles |
| `standard` | spring(response 0.32, damping 0.86) | Row exit, card expand, sheets |
| `emphasis` | spring(response 0.35, damping 0.7) | Priority takeover drop-in, cleanup count-down |
| `accountMorph` | spring(response 0.34, damping 0.86); rows stagger 30 ms opening, 20 ms closing (reverse order) | Account dropdown: title ⇄ panel morph, row slides, mailbox content swap |
| `folderExpand` | spring(response 0.35, damping 0.94) | Switcher: a mailbox's folders (or a label's children) unfolding and folding, with the card edge and expander chevrons |
| `dim` | 120 ms ease-out | Scrim and 0.96 scale. Use 5 pt blur behind the account switcher and 2 pt behind sheets |
| `pulse` | spring(response 0.35, damping 0.6), scale 1 → 1.15 → 1 | Success: toast icon, refresh checkmark |
| `iconSwap` | 200 ms ease-out, `.symbolEffect(.replace)` / `.blurReplace` | Any icon that changes (bar buttons, swipe pills, refresh letter → result) |
| `frequent` | spring(response 0.18, damping 0.95) | A sheet or menu after its first 2 opens |
| `shimmer` | 1.1 s sweep, repeating; static under Reduce Motion | Skeleton placeholders |
| `accountFades` | Rows below row 1 fade in 180 ms after a 60 ms delay (+ the 30 ms stagger), once clear of row 1; row 1's fill and badge wait 150 ms so the travelling name passes first. Closing: fills, badges, counts and non-travelling names fade out together in 60 ms; the card stays solid while it shrinks and fades over its last 160 ms. Hero-card chips snap to place; only a new chip fades in. | Keeps the dropdown free of overlapping text at any frame rate |

- **Reduce Motion on:** springs become 150 ms cross-fades; no scaling; page-turns become fades.

### Speed rules (Dec 9; from `Speed.md`)

The app should feel instant. Every tap shows feedback within 100 ms and a full response within 400 ms; nothing waits for the network to change the screen.
- **Motion budget:** every animation is a spring of 0.35 s or less (pure opacity fades may ease out); nothing linear; nothing blocks the main thread.
- **Touch-down:** press feedback starts on touch-down everywhere (`PressableStyle`). Controls outside scroll views act on touch-down too (`PressDownButton`: the tab bar). A tap so quick that the touch-down isn't reported acts on release instead, never twice (Dec 10 fix: a quick tap on Mailbox from Ask did nothing). Leaving the Ask tab always dismisses its keyboard. In lists the tap still opens on lift, but touch-down starts prefetching what it will open.
- **Optimistic:** mail actions, favorites, label create / rename / delete and account names change on screen at once; the server confirms in the background and a failure restores the previous state with an error toast.
- **Success pulse:** confirmations pulse their icon (`pulse`) with `.success`; errors use `showError` (warning icon + `.error`).
- **No spinners for content:** loading content shows skeletons in its final layout with `shimmer` (message rows, folder pages and their next page, label rows in the switcher, Move sheet labels, message body, Ask). The pull-to-refresh capsule uses the paper letter in C4.5.
- **Cached first:** show skeleton rows until cached mail appears or the first sync attempt finishes. The inbox opens from the SwiftData cache; folder lists (with counts) are cached on disk; folder pages are cached for the session; a reload keeps the cached rows on screen instead of showing a skeleton.
- **Prefetch:** message bodies download as rows come into view (latest 10, two at a time) and immediately on touch-down; a folder's first page starts loading when a finger lands on it in the switcher; folder pages request the next page 8 rows before the end.
- **Message navigation:** use a standard push so pinching to fit cannot dismiss the reader.
- **Icons:** icon changes blur-replace (`iconSwap`), never hard-swap.
- **Reveals:** unfolding content is revealed with a mask from its top edge, not faded (switcher folders, label children).
- **Stage focus:** the switcher, the filter tray and native sheets step the screen back instantly (`dim`): 0.96 scale with 5 pt blur for the switcher (C2.2) and 2 pt for native sheets (`stagedFocus`), except the filter tray, which scales without the blur (a full-screen blur costs an offscreen pass on every frame the tray moves or is dragged); the switcher and filter tray add `scrim`, native sheets get the system dim. What's behind doesn't take taps; tap outside or swipe down to dismiss. The avatar Menu uses the system's own menu presentation.
- **Rubber band:** scrolling keeps its bounce; a sheet dragged upward gives a little and springs back (`DS.Motion.rubberBand`) instead of stopping dead.
- **Frequency of use:** the filter tray uses its full spring for the first 2 opens, then `frequent` (native sheets and menus keep the system's timing). TODO(spec): the switcher keeps its full morph every time (it carries meaning: where the name goes).
- **Fitts:** every target is at least 44 pt (the toast's Undo included); tab slots are full-width targets.
- **Native where it doesn't erase the identity (Dec 9, `design_rules.md` §7):** system navigation bar Back and edge swipe on pushed screens, a native `Menu` for the avatar menu, native sheets with detents for Move / Snooze / Cleanup review, SF Symbols only, one tint (`AccentColor` = `primary`). Kept custom on purpose, because they are the app's signature: the Filter · Tabs · Compose bottom bar, the filter tray that grows out of its button, the account switcher morph, the Message header pill, and the Settings card groups (already grouped sections).
- N/A today: remote images (avatars are initials; email images live in the email's web view) and as-you-type search (Ask answers on submit; a second question can't start until the first is answered, so there are no stale results).
- **Frame rate:** the app opts in to 120 Hz on ProMotion iPhones (`CADisableMinimumFrameDurationOnPhone`). Per-frame values (scroll offset, pull distance, row frames) live outside view state so scrolling and gestures never re-render whole screens.

### Toasts

- Rounded pill above the tab bar, ink background with cream text (inverted per theme).
- Format: "Archived · Undo". One at a time; a new one replaces the old (old action stays done).
- 5 s default; 10 s for bulk actions.
- A leading icon: `checkmark.circle.fill` (`soft`) that pulses once on success, `exclamationmark.circle.fill` on errors. Undo is a 44 pt target.

---

## C12. States checklist

| Thing | States to design |
|---|---|
| Message row | default, pressed, unread (bold + dot), read, selected, swiping (reveal / armed), pinned, snoozed, sending, failed to send |
| Widget | loading, normal, all clear, stale, error, edit mode, takeover |
| Inbox list | loading (skeleton rows), normal, empty ("Inbox zero" positive state), offline (banner + cached mail), filtered-empty ("No iCloud mail") |
| Folder list | loading (skeleton rows), normal, loading more (skeleton rows), empty (per-folder copy), failed (Try again card / footer) |
| Switcher | mailboxes, folders, labels loading, labels failed, account needs sign-in (Tag), label create / rename / delete (alert, confirmation, error toast) |
| Message view | loading body, loaded, images blocked (tap to load), attachment downloading |
| Unsubscribe button | idle, working, done, failed ("Couldn't unsubscribe — open the link instead") |
| Cleanup card | suggestions, running (progress), done (celebration), nothing to clean |

---

## C13. Edge cases

- Swipe archive on a message that's already been archived on another device → row just disappears, no error.
- Undo after the app goes to background → ordinary undo window ends. Undo Send keeps its original deadline.
- Delete in iCloud (IMAP) = move to Trash folder; Gmail = trash label; Outlook = Deleted Items. Same UI word "Delete" everywhere.
- Offline: actions queue locally, row shows a tiny clock; they sync when online. Pull to refresh shows "You're offline."
- Server not answering (Dec 12): when the phone has internet but the backend doesn't answer (wrong address, stopped server, expired tunnel; Cloudflare 521/523/530 count too), it's handled like offline (actions wait in the outbox) but worded "Can't reach the server": pull to refresh, Settings → Sync now (error toast), folder pages ("Can't reach the server. Sent loads when it answers.") and the sign-in screen. Debug builds: **Settings → Developer → Server** opens a system alert with the address; Change signs out and opens sign-in with the new address filled in. TODO(spec): no mockup for that alert.
- A thread with mixed accounts can't happen (threads are per-account), but the unified list can show two threads with the same subject from different accounts; the account tag disambiguates.
- Very long sender names and subjects truncate after one line. At accessibility text sizes, subjects get two lines and tags stack. Widgets never wrap numbers.
- AI unavailable: widgets that need AI (Needs you, Priority) show "Sorting paused" and fall back to unread counts; nothing else breaks.

---

## C14. Accessibility

- Every swipe action is also a VoiceOver **custom action** on the row (`.accessibilityAction(named:)`), in the same order as the swipe slots.
- Widgets read as one element with a summary label ("Needs you: 4. 2 to reply, 1 bill, 1 to sign. Button.").
- Dynamic Type: rows grow in height; widgets switch from 2 squares to stacked wide widgets at accessibility sizes.
- Touch targets ≥ 44 pt (all current buttons are 44–68).
- Contrast verified for both themes (muted text ≥ 4.5:1).

---

## C15. SwiftUI implementation notes

| Feature | Approach |
|---|---|
| Swipe actions | Custom `DragGesture` rows in a `LazyVStack` (decided, D1). Reveal pill is a Capsule behind the card in the action color; card offset follows the finger 1:1, spring back with `standard`. |
| Long press menu + preview | `.contextMenu(menuItems:preview:)` |
| Multi-select | Custom selection state on the `LazyVStack`; tap avatar to toggle; drag down the avatar column to range-select. (Two-finger pan select is a `List` feature; skip it since rows aren't in a `List`.) |
| Haptics | `.sensoryFeedback(_:trigger:)` |
| Widget shelf paging | `ScrollView(.horizontal)` + `.scrollTargetBehavior(.paging)` |
| Shelf collapse on scroll | `onScrollGeometryChange` driving a 0→1 collapse value |
| Message paging | `TabView(.page)` or paging `ScrollView` over the current list's IDs |
| Sheets | Native `.sheet` + `dsSheetPresentation()` (B4 Sheet) for Move, Snooze and Cleanup review; FloatingSheet only for the Filter tray. Compose and Reply use the standard `.sheet` with `.presentationDetents([.large])` and `.presentationCornerRadius(36)`. |
| Undo | One `UndoCenter` observable: holds the last action + its inverse, drives the toast, and delays server calls (e.g. send) until the window closes |
| Theme | Color assets with Any/Dark variants from the canvas tokens; Archivo Black + Bitter bundled as custom fonts |

---

# Part D: Build plan

## D1. Decisions already made (so nothing stalls)

| Question | Decision |
|---|---|
| Native `List` swipe actions vs custom rows | **Custom** `DragGesture` rows in a `LazyVStack`: the rounded pill reveal and card look aren't possible with `.swipeActions`. Implement thresholds and haptics per C4.2. |
| Default full swipe left | **Archive** (Delete stays in the long-press menu and Settings). Archive uses the soft rose `swipeArchive` and Delete the brick red `swipeDelete`, so the two are distinguishable at a glance. |
| Default widgets on first launch | Page 1: **Needs you (wide)**. Page 2: **Unread by account** + **Bills due** (2 squares). |
| Priority takeover for VIPs | Only when the AI also marks the message `needs_action ≠ none`. |
| Message paging gesture | Swipe on the **header area only** (subject + sender), so wide HTML emails can still scroll sideways. |
| Home Screen widgets | Mailbox and Ask your inbox. |
| Minimum iOS | iOS 26 (Foundation Models + current SwiftUI scroll APIs). Build with the current Xcode SDK. |
| Architecture pattern | SwiftUI + `@Observable` view models + SwiftData + one `APIClient`. No third-party UI libraries. |
| Backend language | Python 3.12, FastAPI, SQLAlchemy, Postgres, a worker process for sync/IDLE/classification. |

## D2. Milestones

Stop after each milestone for Dan to review on a real iPhone in both themes.

| # | Milestone | Done when |
|---|---|---|
| M0 | **Design system**: color assets, fonts registered, `DS` tokens, every component in B4 with SwiftUI previews in day and night | A "Components" debug screen shows all components and matches the screenshots side by side |
| M1 | **Static screens**: all 8 screens built from mock JSON (use the mockup copy), navigation wired, BottomBar, sheets, avatar menu, Appearance setting | Each screen matches its PNG in both themes at 390 pt wide; nothing clips at the iPhone SE width (375) or Pro Max (440) |
| M2 | **Gestures and feedback**: swipe rows, long-press preview menu, multi-select, pull to refresh, toasts with Undo, haptics, motion tokens, Reduce Motion | Every row in C4 works on device; VoiceOver custom actions present |
| M3 | **Backend + Gmail**: auth, token vault, Gmail sync + push, REST endpoints, app reading real Gmail into SwiftData; archive/delete/read/snooze round-trip | Real Gmail inbox in the app; actions reflect in Gmail web within 5 s |
| M4 | **Outlook + iCloud**: Graph and IMAP sync, account switcher and Accounts settings live | All 3 accounts in All mail; switcher counts correct |
| M5 | **AI classification**: Haiku pipeline, hero card and widgets from real data, Summary card + suggested replies, per-sender rules, spend cap | New mail gets a category within 10 s of arrival; hero card counts match |
| M6 | **Morning Drop** end to end, with streaks and resume | Can triage a real morning's mail; overrides change the next day's suggestions |
| M7 | **Ask** agent with tools, citations, streaming, not-found handling | The 3 example questions in the mockup work against real mail, each citing a source |
| M8 | **Cleanup**: sender stats job, unsubscribe (one-click, mailto, link), Archive all with progress + Undo | Unsubscribing from a real newsletter works; Archive all of 100+ emails completes and can be undone |
| M9 | **Push + polish**: APNs for priority mail, priority takeover, empty/error/offline states (C12, C13), compose | All states in C12 reachable and designed |

## D3. Things only Dan can do (needs his accounts)

- Apple Developer Program membership (paid) for push notifications and TestFlight.
- Google Cloud project: enable Gmail API + Pub/Sub, OAuth consent screen **In production**, create an iOS + web OAuth client.
- Microsoft Entra app registration for personal accounts with `Mail.ReadWrite`, `Mail.Send`, `User.Read` (reads the address), `offline_access`. Steps in `backend/README.md` → Connect Outlook.
- iCloud app-specific password (account.apple.com → Sign-In and Security → App-Specific Passwords), typed into Settings → Add account → iCloud.
- Anthropic API key from console.anthropic.com, stored only in the backend's secret store.
- A host for the backend (Azure Container Apps or AWS) and a managed Postgres.
- The launch path (hosting, multi-user, Google and Microsoft verification, App Store) is in `Design/LAUNCH_PLAN.md`.
- **Connect push notifications (to do, later).** The code is built (see Notifications); these steps turn it on. Full backend steps are in `backend/NOTIFICATIONS.md`.
  1. Apple Developer portal → Identifiers: explicit App IDs `com.emaildan.dan`, `com.emaildan.dan.PaperMailNotificationService` and `com.emaildan.dan.PaperMailNotificationContent`.
  2. Create the App Group `group.com.emaildan.dan` and assign it to all three. Turn on Keychain Sharing for all three.
  3. Turn on Push Notifications for the app, and Communication Notifications and Time Sensitive Notifications for the app and the service extension. Regenerate profiles (or let Xcode's automatic signing do it).
  4. In Xcode, set the project build setting `PM_ENTITLEMENTS_VARIANT` to empty (it is `-personal` now). That switches the app and service extension from `PushConfig/*-personal.entitlements`, which leave out Push, Communication and Time Sensitive for the free personal team, to the full entitlement files.
  5. Keys → create an APNs key (.p8). Note the Key ID and Team ID. It downloads once; never commit it or put it in the app.
  6. Backend host: mount the .p8 read-only in the **worker** at `/run/secrets/paper-mail-apns.p8` (mode 0400). Set `APPLE_BUNDLE_ID`, `APNS_KEY_FILE`, `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_REGULAR_SOUND=default` and `APNS_PRIORITY_SOUND=default`.
  7. `pip install -r requirements.txt`, `alembic upgrade head`, restart the API and worker. Allow outbound HTTPS to `api.push.apple.com` and `api.sandbox.push.apple.com`.
  8. Check on a real iPhone: the three lock-screen alerts, both long-press previews, and an action from the lock screen.

## D4. Build status (updated Dec 14, 2026)

**On-device rewrites and scans (Dec 14).** A3's "quick rewrite: on-device first, backend fallback" is built: the Shorter, Warmer and Formal chips (C7 state 6) rewrite a draft of up to 2,000 characters with Apple's on-device model (`OnDeviceWriter`, Foundation Models), when Apple Intelligence is on and NaturalLanguage finds the draft in a supported language. Any failure or an empty answer falls back to `/v1/compose/draft`. The model is prewarmed when a draft lands. Full drafts stay on Claude. Scanned documents become a PDF off the main thread, about 200 dpi JPEG pages instead of raw camera bitmaps. `Tests/OnDevice/check.sh` runs a real rewrite on a Mac with Apple Intelligence. On the iPhone: tap Shorter in flight mode (should still work) and attach a 3-page scan (should be a few MB at most).

**Fraud warnings (Dec 14).** C5.1 is implemented. The simulator build and automated checks passed. On a real iPhone, compare a synthetic urgent transfer request with a routine receipt, page between them, and check that only the flagged message keeps its warning in full-screen reading. Verify Day, Night, large text and VoiceOver. Check authentication coverage on newly fetched Gmail, Outlook and iCloud messages and reopen cached mail offline.

**Where we are:** M0–M3 are done and the app runs on Dan's real Gmail through the backend (`backend/`, see its README). On Dec 9 we paused before M4 for a UX and logic pass: the mailbox switcher became a full mailbox and folder navigator (multi-account, folders, labels, favorites), and the whole app got a speed pass (C11 "Speed rules"). Mock data (`Resources/MockData.json`) feeds SwiftUI previews and the Components screen only. No AI calls yet. Verified on the iPhone 17 and 18 Pro Max simulators (iOS 27.2): Day and Night against the fake Gmail, Day against real Gmail; not yet reviewed on a real iPhone.

**Next:** M4 is built (Dec 10) and, since Dec 12, runs on Dan's real Gmail, Outlook and iCloud in the simulator (Entra registration and iCloud app-specific password done). It needs a device review on a real iPhone. Then M5.

**Widget sizing fix (Dec 13):** widgets could stretch past their 169 pt row (the hero's height was forced onto every page, and without the hero a grow-only measurement locked the shelf tall after one oversized layout pass). Widgets are now fixed to the row, the shelf follows the current page, and Unread by account fits three accounts in one row (wide: total left, tappable rows right; square: three mini lines). Settings → Widgets uses the same sizes.

**Device console fixes (Dec 13):** plain-text emails embed their font instead of loading from the app bundle (iOS refused the bundle read on device: "Could not create a sandbox extension"); WebKit's networking process starts at launch with the web view prewarm, so the first email doesn't wait ~1.3 s; the App Group defaults are created once.

**On the iPhone (Dec 13):** the app now runs on Dan's iPhone against the Mac's backend. The API, worker and an ngrok tunnel run as launch agents at a fixed domain; phone Debug builds default to it (`PM_SERVER_URL`), the simulator to localhost (`backend/README.md` → A real iPhone). Signing uses the free personal team (`PM_ENTITLEMENTS_VARIANT=-personal`, see D3). The path from here to hosting and an App Store launch is `Design/LAUNCH_PLAN.md`. Next: UI tweaks from device review.

| # | Status | Notes |
|---|---|---|
| M0 | **Done** | Tokens, fonts, every B4 component; Components debug screen (Settings → Developer → Components), now with one swipe row per action. |
| M1 | **Done** | All 8 screens from mock JSON, navigation, BottomBar, sheets, avatar menu, Appearance. Later/Today are basic versions (B5). |
| M2 | **Done** | Swipe rows, long-press preview menu, multi-select (avatar tap + range drag), pull to refresh, UndoCenter toasts, haptics, motion tokens, Reduce Motion, VoiceOver custom actions. |
| M3 | **Done** | Backend (FastAPI, Postgres, Alembic): owner-only auth (Sign in with Apple + dev sign-in), Fernet token vault, Gmail OAuth via the backend, first + history sync, Pub/Sub pull push with polling fallback, `/v1/sync` change-number deltas, actions, body, labels, send, snooze wake-ups. App: Keychain session, sign-in screen, SwiftData cache + offline outbox (`Model/Live/`), Settings connect/disconnect, real Move labels, Gmail send with Undo. Running on real Gmail since Dec 9. 19 backend tests on Postgres with a fake Gmail. |
| Dec 9 pass | **Built, awaiting Dan's device review** | Mailboxes and folders (C2.2, C4.2) and the speed pass (C11). Details below. |
| M4 | **Built, on real accounts (Dec 12), awaiting device review** | Backend: provider dispatcher (`providers.py`) with Gmail's label engine and a shared folder engine (`folder_sync.py`) for Outlook (Graph v1.0, immutable IDs, inbox delta sync, polled every 20 s) and iCloud (IMAP via `imapclient`, UID re-keying through `COPYUID`, `UIDVALIDITY` resets, IDLE in the worker, SMTP send + Sent copy). Snooze uses a `Snoozed` folder on both. Microsoft OAuth (personal accounts, PKCE); iCloud connect checks the app-specific password once and stores it encrypted. Migration `3d5b8e1c2a77`. 44 backend tests (fake Graph and fake IMAP server included). App: Outlook signs in through the browser sheet like Gmail; iCloud has its own page (address + app-specific password, link to account.apple.com); "Sign in again" for either; switcher and Move say "folder" for Outlook and iCloud, "label" for Gmail, with per-provider delete wording. Outlook push (Graph webhooks) waits for a hosted backend. |
| M5–M8 | Not started | |
| M9 push | **Built (Dec 13), not connected** | Push notifications as in Notifications: service and content extensions, PaperMailShared framework, Settings → Notifications, `/devices` routes, APNs push worker, migration `91ae128cc0ff`. Verified in the simulator with local test alerts. Waits on "Connect push notifications" in D3. The rest of M9 (priority takeover, states, polish) is not started. |

**Design changes made after M2** (all reflected in this spec):
- **Tokens:** new Day `bg` / `card`; 14 swipe fill/text tokens replace `destructive`; one `SwipeAction` enum owns each action's color, icon and label (B1, C4.2, D1).
- **Account switcher:** the bottom sheet is replaced by an inline dropdown that morphs out of the Inbox title (B5 Inbox, C2.2, C11 `accountMorph` / `dim` / `accountFades`). Code: `Features/Inbox/AccountSwitcher.swift`.
- **Mailboxes and folders (Dec 9; C2.2, C4.2, C12, A4):**
  - Split mailbox rows: tap = that mailbox's Inbox; the expander (`chevron.down` → up) or a long press unfolds its folders **inline, under the row**, pushing the rows below down (accordion, one at a time, `folderExpand`). An earlier two-page version (folders sliding in as a second page) was replaced the same day at Dan's request.
  - Folders: Inbox, Starred, Snoozed, Sent, Drafts, Archive, Junk, Trash with counts; Gmail labels as a collapsible tree; "New label". All mail combines every account's system folders (counts summed, lists merged newest first).
  - Label actions from the context menu: New label inside, Rename (children follow), Delete (mail stays). Favorites: any folder can be pinned under its mailbox on the switcher's first page.
  - Folder views: read from the server with paging (`/v1/folders/{folder}/messages`), skeleton first, per-folder empty states, pull to refresh. Outside the Inbox the widget shelf, hero card and Priority section are hidden; the subline reads "Gmail · 3 drafts".
  - Folder-aware actions: Archive becomes Restore (Trash), Not junk (Junk), Remove label (labels); no "Delete forever" (Gmail's modify scope can't). Sent/Drafts rows show the recipient.
  - Accounts are identified by id, not provider: two Gmails can coexist; nicknames in Settings → account → Nickname; Accounts settings offers "Add another".
  - Title swipe keeps a system folder across mailboxes (Sent → next mailbox's Sent).
  - Backend: `GET/POST/PATCH/DELETE /v1/accounts/{id}/folders`, `GET /v1/folders/{folder}/messages`, `PATCH /v1/accounts/{id}` (nickname), actions carry `from_label_id`; migration `7c1e2f9a4b10`; 6 new tests.
- **Speed pass (Dec 9; C11 "Speed rules", from `Speed.md`):**
  - Every spring ≤ 0.35 s, nothing linear (`accountMorph` 0.34, `folderExpand` 0.35, `dim` 120 ms); new tokens `pulse`, `iconSwap`, `frequent`, `shimmer`, `DS.Focus`.
  - Touch-down: press feedback everywhere; tabs switch on touch-down (`PressDownButton`); rows start prefetching on touch-down.
  - Prefetch: message bodies as rows appear (latest 10, two at a time) and on touch-down, shared with the open so nothing downloads twice; folder pages on touch-down in the switcher; next folder page 8 rows early.
  - Skeletons with shimmer instead of spinners (folder pages, load-more, switcher labels, Move sheet, body, Ask). Ask's artificial 700 ms delay removed.
  - Cached first: folder lists and counts saved on disk; folder pages cached per session; reloads keep rows on screen.
  - Feedback: toasts get a pulsing check (or warning icon via `showError`) and a `.success` haptic for confirmations; icon changes blur-replace; refresh spinner blurs into its result.
  - Stage focus: scrim + 0.96 scale + 2 pt blur behind the switcher, sheets and the avatar menu; sheets and the avatar menu speed up after their first 2 opens; sheets rubber-band when dragged up.
  - Optimistic label create / rename / delete and account nicknames, rolled back with an error toast on failure. Toast Undo is a 44 pt target.
- **Backend fix (Dec 9):** Gmail throttles with `403 rateLimitExceeded` / "Quota exceeded … per minute per user", which wasn't retried, so a big first sync failed and restarted every poll. Requests are now paced per mailbox (35/s, under the 250 units/s quota) and quota 403s back off and retry; the first sync on real Gmail completes.
- **Message view:** rebuilt to `message-view-mockup.png`: the email renders as sent in a fitted, light-pinned WKWebView under a floating header pill (expands into details + Summary) and a floating action bar; it grows to the screen edges as you scroll (B5 Message, C5). Reply now opens the compose sheet; the inline reply bar is gone.
- **Performance:** 120 Hz opt-in (`CADisableMinimumFrameDurationOnPhone`); per-frame scroll values live outside view state; email web views are pre-warmed and reused (C11).

**M3 decisions** (Dan, Dec 8): Sign in with Apple is built but needs the paid Developer Program + capability; Debug builds have a developer sign-in meanwhile. Backend runs on the Mac first (Dockerfile ready for Azure/AWS). Mock data is dropped from the live app.
- Gmail has no snooze API: snoozed mail moves to the `Mail app/Snoozed` label and the worker returns it (unread) when due. Pin = Gmail star.
- Server actions run immediately; Undo sends the inverse (unarchive, untrash, unmove). Send alone waits out the Undo window.
- Until M5 classifies mail, rows have no category tag and the hero card shows "Sorting paused · N unread" (C13).
- Long-press "Move to…" opens the Move sheet (labels load from the server).
- The app polls `/v1/sync` every 30 s while open; push to the phone is M9.

**Stand-ins still local** (each marked `TODO(spec)` in code): Mute, Block and Unsubscribe archive the mail (real unsubscribe is M8); Important / Not important and Ask are local until M5 / M7.

**Dec 9 changes to check on device:**
- Switcher: tap a mailbox (Inbox), its expander (folders unfold below, chevron turns up), long press (same); a parent label's expander; Sent / Junk / Trash counts against Gmail; All mail → Junk has each account's tag.
- Folder actions round-trip in Gmail web: Restore from Trash (and Undo), Not junk, Remove label; label create inside a label, rename, delete, duplicate name error.
- Favorites (long-press a folder → Add to favorites), a second Gmail (Settings → Accounts → Gmail "Add another"), a nickname.
- Speed: tabs switch on touch; a new message opens with its body already there; the filter tray is faster by its third open; smiling letter → pulsing check; Reduce Motion, VoiceOver and large text in the switcher.

**Known open items:**
- A real iPhone needs a fresh Cloudflare tunnel URL in `PUBLIC_BASE_URL` and Google's redirect URIs each run (quick tunnels rename); a named tunnel would fix it.
- Folder pages other than Inbox/Snoozed are cached for the session only, not on disk.
- "Delete forever" / "Empty trash" need Gmail's full-access scope; not offered (TODO(spec)).
- Review on a real iPhone: haptics, 120 Hz feel, swipe and range-select feel, VoiceOver with the screen reader running, Reduce Motion.
- Undo window is 5 s; testers sometimes miss it.
- iOS 26.x simulators couldn't run interactive sessions, so iOS 26 is build-verified only; iPhone SE width (375) not re-checked since M1.
- Priority spotlight widget, widget edit mode and shelf collapse strip (C3) are not built (M5 / M9).

## Notifications

Use style C in `Design/Paper-Mail-notifications.png`. The system supplies the communication avatar badge, stack, lock screen and action buttons. Group by account. The app, PaperMailNotificationService and PaperMailNotificationContent share PaperMailShared, its design tokens, icons, fonts, API client, the group.com.emaildan.dan container and an App ID prefix–scoped Keychain group. Never bundle the APNs signing key.

**Permission and preferences.** Ask only after “Turn on alerts for priority mail” during onboarding or a deliberate action in Settings → Notifications. Denial shows “Notifications are off for Paper Mail” and Open Settings. Refresh APNs registration each authorized launch. POST /devices registers the installation over HTTPS and PATCH /devices/{id} syncs device preferences. Default to Priority only, all accounts enabled, Always notify VIPs on, Time Sensitive on and Needs you badge. Offer All new mail, Off, account switches, VIP email add/remove, Unread count and Off badges. Explain “Urgent mail can break through Focus.” Use system Notification settings for Focus and quiet hours. No separate schedule.

**Delivery.** Only classified new inbox mail is eligible. Off and disabled accounts take precedence. Newsletters and promos require All new mail. Priority includes urgent and high, plus enabled VIPs. Urgent or actionable VIP mail may be time-sensitive when enabled. Receipts and shipping otherwise use passive delivery. Others are active. Relevance scores for urgent, high, normal and low are 1, 0.7, 0.4 and 0.1. Use default sounds until custom regular and priority .caf files ship. Set the badge from unread actionable mail, all unread mail, or zero. On read, archive or deletion send background content-available with pm.remove IDs and the updated badge. Locate delivered notifications by both request identifier and pm.message_id.

**Privacy.** The worker signs APNs requests with ES256. The mutable alert outside the ciphertext reads “Paper Mail” and “New email”. Set aps.category and aps.thread-id. Include only the routing identifiers and enc inside pm. Each installation generates an AES-256 key once, stores it in the shared Keychain and uploads it at enrollment for encrypted storage. The envelope is base64(nonce || ciphertext || tag), authenticated against message_id:account_id:category. Encrypt sender, recipient, optional avatar URL, account name, subject, summary, priority, recipient count, reason, preview up to 600 characters, up to two suggested replies, reminder date and unsubscribe availability. Respect the 4096-byte APNs limit.

**Service.** Set the sender as the title. Communication notifications don't show a subtitle, so the body opens with one “Account · subject” line, trimmed to `DS.Alert.headingCharacters`. The next line is the priority/needs-reply summary or the plain preview. Also set the account summary argument and thread, category, reply suggestions and reminder metadata. Use a contact thumbnail, then an HTTPS avatar within two seconds, then a 300 pt initials rendering with the inbox tint hash. Donate INSendMessageIntent with the sender, recipient and Paper Mail service name. Fall back to the generic alert on failure or expiry. Hidden preview is “New email”. Request “%u more from %@” where supported.

**Long press.** Hide default content and enable interaction for all six categories at initial ratio 1.0. Use a continuous r28 day/night background, 16 pt padding and 12 pt gaps. Header has a 40 pt avatar, 16 pt extra-bold sender, muted 13 pt recipient/time line and outline account tag. Subject is Archivo Black 22 with 1.12 line height and −0.3 tracking. For priority and needs-reply mail show a green r22 summary, 14 pt padding, sparkle icon and up to two 38 pt reply capsules. For newsletters and promos show a soft reason card. Follow with Bitter Regular 15 at 1.55 line height for the preview. Unlocked suggested replies send once and show a check and Sent for 0.8 seconds. When locked, hand off to the app with the chosen reply prefilled after unlock. The preview follows Settings → Appearance, which the app writes to the App Group. The time shows as a fixed narrow relative value such as “8m ago”, not a live timer.

| Category | First system action | Second system action |
|---|---|---|
| NEEDS_REPLY | Reply | Archive |
| PEOPLE | Reply | Mark as Read |
| BILL (including deadlines) | Remind me | Mark as Read |
| RECEIPT (including shipping) | Archive | Mark as Read |
| NEWSLETTER (including promos) | Archive | Unsubscribe |
| DEFAULT | Archive | Mark as Read |

Use system action icons. Require authentication for typed Reply and destructive Unsubscribe. Reply uses the receiving account, signature and quoted original. Remind me uses snooze, with the date shown in the body. Use a category-wide reply placeholder. Background actions reconcile the cache, badge and delivered alerts. Report failure with a local retry notice. Tapping the alert opens its message in the receiving account. Debug builds expose “Send test notification…” in Notifications with six encrypted fixtures in Tests/Push.
