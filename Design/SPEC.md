# Mail App: Build Spec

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
- Filter tray, Ask tab, Morning Drop, Cleanup (subscriptions, old promos, large mail), Settings with Appearance
- Widget shelf on Inbox (in-app widgets, not Home Screen)
- Day and night themes (System / Day / Night)
- Push notifications for priority mail

**Later (don't build yet)**
- Later tab and Today tab screens beyond a basic version (section C2 describes them; no mockups yet)
- Home Screen and Lock Screen widgets (WidgetKit)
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
| `Account` | id, provider (gmail/icloud/outlook), nickname (optional, user-set), email, colorToken, unreadCount, lastSyncAt, status (ok/needsReauth). Identity is the id, never the provider: two Gmail accounts coexist. Display name = nickname, else the provider name if it's the only one of its kind, else the email's local part ("dan.work"). |
| `Folder` (server, not cached) | id (role name or Gmail label id), role (inbox/starred/snoozed/sent/drafts/archive/junk/trash, or none for a label), name, path, parentId, unread, total |
| `FavoriteFolder` (device) | scope (all / account id), folder; shown on the switcher's first page |
| `Message` | id, accountId, threadId, from (name, email), to, cc, subject, snippet, bodyPlain, bodyHTML, receivedAt, isRead, isPinned, snoozedUntil, hasAttachments, listUnsubscribe, classification (A3 JSON) |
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
| `swipeDelete` / `onSwipeDelete` | `#B5473A` / `#FFF8F3` | `#E0806E` / `#2A0F0B` | Delete swipe fill / its text and icon; `swipeDelete` also fills Empty Trash |
| `swipeArchive` / `onSwipeArchive` | `#E39A8C` / `#4A1710` | `#9C4A3F` / `#FFF1EC` | Archive swipe fill / text and icon |
| `swipeRead` / `onSwipeRead` | `#2F7D4F` / `#FFFAEE` | `#4AA372` / `#141514` | Read / Unread swipe fill / text and icon |
| `swipePin` / `onSwipePin` | `#D6A23A` / `#2E2105` | `#E0B454` / `#2A1E05` | Pin swipe fill / text and icon |
| `swipeSnooze` / `onSwipeSnooze` | `#4E6E99` / `#F7F9FC` | `#86A4CE` / `#0F1A2A` | Snooze swipe fill / text and icon |
| `swipeMove` / `onSwipeMove` | `#776C5C` / `#FFFCF5` | `#ABA08D` / `#1C1914` | Move swipe fill / text and icon |
| `swipeUnsubscribe` / `onSwipeUnsubscribe` | `#7B4E80` / `#FCF5FD` | `#B88CBD` / `#24122A` | Unsubscribe swipe fill / text and icon |
| `tintGreen` / `tintBlue` / `tintAmber` / `tintPurple` | `#C9E8D3` / `#D3E0F2` / `#F3DDC2` / `#E4D8F0` | `#2F7D4F` / `#3A5F8C` / `#8A5A2B` / `#6B4C8A` | Avatar and account badge fills |
| `onTint` | `#12331F` | `#F4EEDD` | Initials on tint fills |

- **Swipe tokens:** each fill/text pair meets WCAG 4.5:1 in both themes; keep it that way when adjusting. The text token colors both the label and the icon.
- **Sender avatars:** pick a tint by a stable hash of the sender's email address (4 tints).
- **Account colors** (fixed everywhere: switcher, settings, row tags): All mail = `primary` with `onPrimary` text; Gmail = `tintAmber`; iCloud = `tintBlue`; Outlook = `tintPurple`. Always shown with the account name; never color alone.
- **Unsubscribe button outline text** in night uses `link` (#72BE90) instead of `primary`.

**Verified contrast (WCAG):** ink/bg 11.8 day, 14.9 night · muted/bg 5.2 day · muted/card 5.9 day, 6.8 night · onPrimary/primary 4.8 day, 5.9 night · link/bg 6.0 day · link/card 6.7 night · softInk/soft 8.1 day, 8.3 night. All pass AA for body text.

## B2. Typography

**Fonts** (both free under the SIL Open Font License from Google Fonts): download and add to the app target, list in `Info.plist` → `UIAppFonts`.
- **Archivo Black** Regular (`ArchivoBlack-Regular.ttf`): all titles, headings, big numbers, initials.
- **Bitter** static files from the download's `static/` folder: Regular (400), Medium (500), SemiBold (600), Bold (700), ExtraBold (800). All body, labels, buttons.

Expose as `DS.Font.*`. Every style uses `Font.custom(_:size:relativeTo:)` so Dynamic Type scales it.

| Token | Font | Size / line height | Tracking | relativeTo | Used for |
|---|---|---|---|---|---|
| `displayXL` | Archivo Black | 44 / 44 | −1 | .largeTitle | Screen titles: Ask, Cleanup, Settings, "All clear" |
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
| `r18` | 18 | Menu items inside the avatar menu |
| `r22` | 22 | Ask source chip, settings rows, prompt chips, account dropdown rows |
| `r24` | 24 | Message rows, sender rows, tally tiles, suggestion box, question bubble |
| `r26` | 26 | Avatar menu, Cleanup segmented track |
| `r28` | 28 | Summary card, body card, settings groups, Appearance track |
| `r30` | 30 | Hero cards (Inbox AI card, Cleanup count card, Ask answer card), widgets, account dropdown panel |
| `r36` | 36 | Sheets, Morning Drop cards |
| `capsule` | height ÷ 2 | All buttons, chips, fields, tags, badges, tab bar, avatars (circles) |

**Spacing** (`DS.Space`): `screenH` 20 · `stack` 16 (between blocks on a screen; Message uses 18, Ask uses 14) · `rowGap` 8 · `chipGap` 8 · `tagGap` 6 · `inner` 12 · `cardPad` 20 (hero), 18 (answer/summary), 14×16 (rows), 22 (Drop card).

**Sizes** (`DS.Size`): `iconButton` 44 · `avatar` 44 (rows), 40 (source chip), 36 (settings) · `chip` 44 high · `field` 50 high (Inbox search), 56 (Ask input), 60 (reply bar) · `buttonL` 56 · `buttonM` 48 · `buttonS` 40–44 · `barItem` 64 (filter, compose, tab bar height) · `tabItem` 48 · `actionCircle` 64 (Drop) · `doneCheck` 104. Minimum hit target 44 everywhere.

**Borders:** 1.5 pt `line` on floating or card-on-card elements: tab bar, filter button, avatar menu, reply bar, Drop card, unselected filter chips, outline tags, outline buttons. 2 pt `primary` for: Ask input, Unsubscribe outline button. The account dropdown panel uses the 1.5 pt `line` border. **No shadows.**

**Bottom fade:** list screens draw a gradient behind the bottom bar: `bg` at 0% opacity → `bg` at 100% by 55% of its height. Height 130 (Inbox), 120 (Message), 190 (Ask, covers the input too). Not hit-testable.

**Icons:** SF Symbols, weight `.semibold`, sized as listed (22–26 in bars, 18–20 in buttons, 16 in labels):

| Use | Symbol |
|---|---|
| Inbox tab | `tray` |
| Ask tab / search | `magnifyingglass` |
| Later tab | `clock` |
| Today tab | `calendar` |
| Filter | `slider.horizontal.3` |
| Compose | `pencil` |
| Back / chevrons | `chevron.left`, `chevron.right`, `chevron.down` |
| Archive / Delete | `archivebox`, `trash` |
| AI label | `sparkles` |
| Mic | `mic` |
| Send | `arrow.up` |
| Add | `plus` |
| Settings | `gearshape` |
| Accounts | `person.crop.circle` |
| Drop actions | `arrow.left`, `arrow.up`, `arrow.down`, `arrow.right` |
| Done | `checkmark` |
| Close | `xmark` |

Motion tokens are in C11.


---

## B4. Components

Build these first as reusable SwiftUI views in `DesignSystem/` with previews in both themes.

| Component | Spec |
|---|---|
| **IconButton** | 44 circle, `card` fill, `ink` icon 20. Pressed: scale 0.97. Variants: `filled` (`primary` fill, `onPrimary` icon). |
| **Avatar** | Circle 44/40/36, tint fill by hash, initials (`initials` font, `onTint`). Selected (multi-select): `primary` ring 2 pt + `checkmark` replaces initials. |
| **Tag** | Capsule, padding 3×10, `micro`. `soft` variant: `soft` fill, `softInk` text. `outline` variant: 1.5 `line` border, `muted` text. Message view uses 4×12 padding and 13 pt. |
| **Chip** (selectable) | Capsule 44 high, padding 0×16, `body` ExtraBold. Off: `card` fill, 1.5 `line` border, `ink` text. On: `ink` fill and border, `bg` text. `aria-pressed` → `.accessibilityAddTraits(.isSelected)`. |
| **CountBadge** | Capsule min 28×28 (32 in switcher), padding 0×6, 13 pt ExtraBold. Default `soft`/`softInk`; selected `primary`/`onPrimary`. |
| **PrimaryButton** | Capsule 56 (L) or 48 (M), `primary` fill, `onPrimary` text 16/15 ExtraBold. |
| **OnPrimaryButton** (inside a hero card) | Capsule 48/40, `onPrimary` fill, `primaryDeep` text. Secondary: `onPrimarySoft` fill, `onPrimary` text. |
| **OutlineButton** | Capsule 44, 1.5 `line` border (or 2 `primary` for Unsubscribe), transparent fill. |
| **SearchField** | 50 high capsule, `card`, padding 0×18, `magnifyingglass` 20 `muted`, gap 10, placeholder "Search all mail" Bitter 16 `muted`. |
| **MessageRow** | Card `r24`, `card` fill, padding 14×16, HStack gap 12, top-aligned. Avatar 44. VStack gap 2: [sender `bodyStrong` 1 line … time `caption` SemiBold `muted`], subject `label` SemiBold 1 line, snippet `caption` `muted` 1 line, tag row (margin-top 4, gap 6: category Tag soft + account Tag outline). Rows stacked with gap 8. Unread: 8 pt `primary` dot left of sender name and sender in ExtraBold; read: sender Bold. |
| **HeroCard** | `r30`, `primary` fill, `onPrimary` text, padding 20/20/18, VStack gap 14. |
| **BottomBar** | HStack gap 8, insets 16 left/right, sits on the bottom safe area. [FilterButton 64 circle, `card`, 1.5 `line`, `slider.horizontal.3` 24, `ink`; active-count badge: min 24×24 capsule, `primary`, 12 pt ExtraBold `onPrimary`, 2 pt `bg` ring, offset top −2 / right −2] [TabPill: flex, 64 high capsule, `card`, 1.5 `line`, padding 0×4, 4 items spaced around; item 48 circle; active item `soft` fill + `softInk` icon; inactive `muted` icon 22] [ComposeButton 64 circle `primary`, `pencil` 26 `onPrimary`]. Hidden on Message, Cleanup, Settings, Morning Drop, Compose. |
| **FloatingSheet** | Custom sheet: inset 8 from screen edges (left, right, bottom), `r36`, `bg` fill; `scrim` behind; grabber 40×5 `line` capsule centered, 12 from top. Title `heading`. Use `.sheet` + `.presentationBackground(.clear)` and draw the inset card yourself, or a custom overlay; it must look floating, not edge-to-edge. |
| **SegmentedControl** | Track `sunken`, padding 4, gap 4, radius `r26`/`r28`. Items: capsules 44/48 high, equal width; active `ink` fill + `bg` text; inactive clear + `muted` text; Bitter ExtraBold 13 (Cleanup) / 15 (Settings). |
| **SettingsGroup** | `card` fill `r28` padding 6. Rows min 52–56, `r22`, padding 0×12/16, HStack gap 12, trailing value `label` `muted` + `chevron.right` 18 `muted`. Group label above: 14 ExtraBold `muted`, 6 pt left inset, 8 pt gap. |
| **Toast** | Capsule, `ink` fill, `bg` text 15 Bold, padding 12×18, 12 above the bottom bar, centered. "Archived · Undo" where Undo is `soft`-colored ExtraBold. 5 s (10 s for bulk). |
| **Menu** (avatar menu) | Anchored 106 from the top, 20 from the right, width 236, padding 8, `r26`, `card`, 1.5 `line`. Items 48 high, `r18`, padding 0×14, icon 20 + `bodyStrong` (700). |
| **Widget** | See C3.1. |

---

## B5. Screens

Each screen lists its blocks top to bottom. Screenshot names are in `screens/`.

### Inbox (`01-inbox-day.png`, `01-inbox-night.png`)

1. **Header row** (bottom-aligned, space-between): left VStack gap 4: subline `caption`-14 SemiBold `muted` "24 unread · Mon, Dec 7" (unread count of the current view; numbers roll on change); **AccountSwitcher** title: current view name in `displayL` + 32 pt `card` circle with `chevron.down` 18 (heavy), gap 8, min height 44. Tapping it unfolds the account dropdown in place (see "Account switcher dropdown" below and C2.2). Right: avatar button 44, `primary` fill, "DM" initials → avatar Menu (Cleanup with count badge, Settings).
2. **SearchField** (tap → switch to Ask tab with keyboard up).
3. **Widget shelf** (C3). Default page 1 = **Needs you (wide)**, which is the green HeroCard in the mockup: `sparkles` 18 + "Sorted 38 new emails overnight" 14 SemiBold; headline `titleS` "4 need you today"; chips row (`onPrimarySoft`, padding 7×14, 14 Bold): "2 to reply", "1 bill due", "1 to sign"; **OnPrimaryButton** 48 "Start Morning Drop" + inline CountBadge "5 cards" (`soft`). The button reads "Resume Morning Drop · 7 left" mid-session and disappears when there is nothing to triage.
4. **Section header**: "Priority" `section` + "See all" `link` 14 Bold.
5. **Message list** (MessageRow, gap 8), scrolls under the bottom bar with the bottom fade. When filters are active, a chip row of active filters ("Unread ×") sits between the search field and the shelf.
6. **BottomBar** with Inbox active.

### Account switcher dropdown (replaces `04-account-switcher-*.png`)
An inline dropdown that grows out of the Inbox title; no sheet. Panel: anchored to the title's top-leading corner, width = screen − 40, `card`, `r30`, 1.5 `line`, padding 8. Rows (current first): min 60, `r22`, padding 0×12, gap 12: AccountBadge 36, name in Archivo Black (24 pt), CountBadge 32; current row `soft` + `checkmark` 16 `softInk`; a trailing expander (`chevron.down` in a 32 `bg` circle, 44 target) unfolds that mailbox's folders under its row; favorite folders sit under their mailbox as 48 pt rows. "Manage accounts" row (48, `link`, `gearshape` 16, Bitter ExtraBold 15) 6 pt below. Content below the header dims under `scrim`, scales to 0.96 and blurs 2 pt (C11 speed rules). The `04-account-switcher` PNGs show the retired sheet; C2.2 wins. Full behavior in C2.2.

### Filter tray (`03-filter-tray-*.png`)
FloatingSheet, padding 12/20/20, gap 16. Header: "Filter and sort" `heading` + Reset (44 capsule, `card`, `link` 14 ExtraBold). Five groups, each: label 14 ExtraBold `muted`, gap 8, one horizontally scrolling row of Chips bleeding to the sheet edges (content inset 20): Sort by (Newest*, Priority, Oldest, Sender), Show only (Unread, Attachments, Pinned, VIPs), Accounts (Gmail, iCloud, Outlook), Category (Needs you, People, Bills, Receipts, Newsletters, Promos), Date (Any time*, Today, This week, This month). (*) = single-select default. PrimaryButton L "Show 24 emails" with the live count.

### Message (`message-view-mockup.png`; replaces `02-message-*.png`)
The email is shown exactly as it was sent (its own HTML, images, fonts, colors and layout, never restyled) under our own floating chrome: a header pill at the top and an action bar at the bottom. No tab bar. At rest the email sits slightly inset with barely rounded corners; scrolling grows it to full edge-to-edge width. All values are points relative to the safe area.

**Layers, back to front:** `bg` (full screen, ignoring safe areas) → the email (scrolling) → header pill (floating) → action bar (floating).

**Header pill, collapsed:** 8 below the top safe area, 12 from the sides, height 64, Capsule, `card` + 1.5 `line`, no shadow; padding 0×10, HStack gap 10, centered. Back button 44 circle `bg`, `chevron.left` 22 semibold `ink` (pops) · sender Avatar 36 (tint by address hash, initials Archivo Black 14) · text column (fills): sender Bitter ExtraBold 15 `ink`, subject Bitter Medium 13 `muted`, each 1 line, tail truncation · expand button 44 circle `bg`, `chevron.down` 20 bold. Tapping anywhere on the pill except Back expands it.

**Header pill, expanded:** the same pill grows downward in place into a card (`r30`, padding 10, same fill and border; matched-geometry background, spring 0.38 / 0.86). The chevron turns up. The email dims under `scrim`; tapping the scrim or the chevron collapses it. Below the header row (inner padding 4/6, gap 6): full subject Archivo Black 22, line height 1.15, tracking −0.3, no truncation (`messageSubject`) · detail rows with a 44 pt label column (Bitter SemiBold 14 `muted`) and value (Bitter SemiBold 14 `ink`): From (address), To, Cc (only if present), Date ("Today, 6:02 AM") · tags row: category Tag (soft) + account Tag (outline), as on inbox rows · 10 below: **Summary** card `r24`, `primary`, `onPrimary` text, padding 16, gap 10: `sparkles` 16 + "Summary" Archivo Black 16; text Bitter Medium 15 / 1.5; a row of 40 pt capsules: promos and newsletters get "Unsubscribe" (`onPrimary` fill, `primaryDeep` text) and "Archive all N" (`onPrimarySoft`); personal mail gets its 2 suggested replies. The summary comes from the AI summary source; a skeleton shows while it loads. If the card is taller than the screen, its contents scroll.

**Action bar:** 12 from the sides, directly on the bottom safe area, HStack gap 8, height 56. Archive 56 circle (`card`, 1.5 `line`, `archivebox`) · Delete (same, `trash`) · Reply fills the rest: 56 capsule `primary`, `onPrimary` `arrowshape.turn.up.left` 22 + "Reply" Bitter ExtraBold 16 · More 56 circle `ellipsis`. Toasts sit 12 above the bar.

**The email:** WKWebView, read-only, its own scrolling off, page scripts off, inside a SwiftUI ScrollView sized to the full content height so one native scroll drives everything. The original HTML loads untouched: no injected CSS, fonts or colors; remote images load so it looks as sent. (The only addition is a `width=device-width` viewport tag for HTML that has none, so its natural width can be measured.) The web view is pinned to light appearance on an opaque white page (`emailPaper`), so emails look as sent in Night too. **Fit to width:** after load, read `document.documentElement.scrollWidth` (usually 600) and set `pageZoom = screen width / natural width` (never above 1), then size the web view to the rendered height (and follow later height changes, e.g. images). **Plain-text mail** (no HTML part) is wrapped in a minimal page, the only content we style: white, padding 20, Bitter Regular 16 / 1.6, `ink`, links `link`, URLs linkified. Content insets: top = pill + 8 gaps (the email starts just under the pill at rest); bottom = bar + 16 (the end scrolls fully above the bar).

**Grow to edge (scroll-driven):** progress = clamp(scroll offset / 80, 0, 1). Side inset 14 × (1 − progress), corner radius 10 × (1 − progress) (.continuous, clipped), 1.5 `line` hairline at opacity (1 − progress). The web view is laid out once at full screen width; only its container is scaled (`(width − 2 × inset) / width`, anchored top) and clipped while scrolling, never re-laid out or re-zoomed. These follow the finger and reverse when scrolling back; no timed animation. At progress 1 the email is edge to edge and scrolls under the pill and the bar. Reduce Motion: the email is edge to edge from the start.

**Loading:** until the HTML has rendered and been fitted, a rounded placeholder (`card`, skeleton lines) sits where the email will be (it gets the same 14 inset and radius 10); the email then fades in over 150 ms. **Error** (body didn't download): inside the placeholder, "This email didn't load" (Bitter ExtraBold 16) and a "Try again" `primary` capsule.

### Ask (`05-ask-*.png`)
Gap 14. 1) subline "Searches Gmail, iCloud and Outlook" + "Ask" `displayXL`. 2) Question bubble: trailing-aligned, max width 290, padding 14×18, `r24`, `ink` fill, `bg` text 16 SemiBold/22.4. 3) **Answer card**: `card` `r30`, padding 18, gap 12: `sparkles` 16 + "Answer from 1 email" 13 ExtraBold `link`; answer `titleM`; explanation 15 `muted` /22.5; **source chip** (`sunkenSoft` `r22`, padding 10×12, gap 12: Avatar 40, subject 14 ExtraBold 1 line + meta 13 `muted` "Gmail · Dec 2", `chevron.right` 18 `muted`); actions: PrimaryButton S 44 ("Remind me Jan 15"), OutlineButton 44 "Open email". 4) "Try asking" label (14 ExtraBold `muted`) + prompt buttons (min 44, `r22`, `card`, padding 10×16, leading text 14 Bold). 5) **Ask input** fixed 100 above the bottom (just above the bar): 56 capsule `card` with 2 pt `primary` border, padding 0×8/0×18, placeholder "Ask your inbox anything" 16, mic button 40 circle `soft`/`softInk`. 6) BottomBar, Ask active. Bottom fade 190.

### Morning Drop (`06-morning-drop-*.png`)
Full screen, no tab bar. Padding top (safe area + 8) / 20 sides / 32 bottom, gap 16. 1) Header: close IconButton (`xmark`), centered "Morning Drop" `section`, counter capsule 44 high `card` "1 of 5" 14 ExtraBold. 2) Progress: 8 high capsule `sunken`, `primary` fill = done ÷ total. 3) **Card stack** (fills remaining space): two cards peek behind (inset 12 and 24 from the sides, offset 16 and 32 down, `stack1`/`stack2`, `r36`). Top card: `card`, 1.5 `line`, `r36`, padding 22, gap 14: Avatar 44 + sender `bodyStrong` + "Gmail · 6:02 AM" `caption` `muted`; subject `titleS`; summary `bodyL` (1.55); **Suggestion box** pinned to the card bottom: `soft` `r24`, padding 14×16, gap 6, `softInk`: `sparkles` + "Suggested: Archive" 15 ExtraBold; reason 14/19.6. 4) **Action row**: 4 equal columns, gap 8, 8 above: circle 64, `card` + 1.5 `line` (suggested: `primary` fill, `onPrimary` icon), arrow icon 24; label under (gap 6) 13 ExtraBold: Archive, Snooze, Reply, Keep. **Done state** (replaces 3–4, centered, gap 18): 104 circle `primary` + `checkmark` 52; "All clear" `displayXL`; "5 emails in 1:48" 17 SemiBold `muted`; 4 tally tiles (grid gap 8, `card` `r24`, padding 14×4: number `titleS`, label 13 Bold `muted`: Archived, Kept, Snoozed, Replied); streak capsule `soft` padding 8×16 15 ExtraBold "6-day streak"; PrimaryButton L "Back to inbox". (The mockup's "Run it again" link is prototype-only; don't build it.)

### Cleanup (`07-cleanup-*.png`)
Pushed from the avatar menu; back button; no tab bar. Gap 16. 1) back IconButton, gap 10, "Cleanup" `displayXL`. 2) **Count card**: HeroCard padding 20 gap 14: "1,206" `displayNum`; "emails you can clear, from 31 senders you never open" 15 SemiBold; two OnPrimaryButtons 48, equal width, gap 8: "Archive all" (filled), "Review first" (secondary). 3) SegmentedControl: Subscriptions / Old promos / Large. 4) **Sender rows**: `card` `r24`, padding 12/12/12/14, gap 12: Avatar 44 (14 pt initials), name `bodyStrong` 1 line + meta `caption` `muted` ("212 emails · never opened", may wrap to 2 lines), Unsubscribe OutlineButton (44, 2 pt `primary`, `primary`/night `link` text 14 ExtraBold). Done state: `soft` fill, `softInk` text "Unsubscribed", no border.

### Settings (`08-settings-*.png`)
Pushed from the avatar menu; no tab bar. Gap 16. Back + "Settings" `displayXL`. Sections: **Appearance**: SegmentedControl 48 high, `r28`: System / Day / Night (default System); applies instantly app-wide. **Accounts**: SettingsGroup rows with account badge 36, name 16 ExtraBold, label 13 `muted`, chevron; last row "+ Add account" (36 `soft` circle with `plus`, `link` 16 ExtraBold). **Inbox**: rows Swipe actions ("Archive, Read"), Widgets ("2 squares"), Notifications ("Priority only"), AI sorting ("On"), Morning Drop (nudge time). Each opens a detail screen using SettingsGroup rows and Chips.

### Later and Today (not mocked yet; build with the same components)
- **Later**: `displayXL` "Later"; SegmentedControl Waiting on / Snoozed / Pinned; MessageRows. "Waiting on" rows show "No reply in 4 days" as the tag and a "Nudge" OnPrimary-style capsule that opens a drafted follow-up.
- **Today**: `displayXL` "Today"; one card per event (`card` `r24`, padding 14×16): time in Archivo 16, title `bodyStrong`, source account Tag; invites get Accept (PrimaryButton S) and Decline (OutlineButton) inline. Read-only otherwise. Flag both screens for Dan's review before polishing.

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

Bottom bar, left to right: **[Filter]  [ Inbox · Ask · Later · Today ]  [Compose]**

```
Filter button (round, left)  → opens the Filter tray (C2.1)
Tab bar (floating pill)
├── Inbox      ← home
│   ├── Widgets (top)
│   ├── Title = account switcher ("All mail ▾", "Gmail ▾"…)
│   ├── AI "needs you today" card ──"Start Morning Drop"──▶ Morning Drop (C10)
│   └── Message list ──tap──▶ Message view
├── Ask        ("Ask your inbox": search plus direct answers across all three accounts; C9)
├── Later      (snoozed, pinned, and sent mail waiting on a reply, with AI nudges: "No reply from Marcus in 4 days")
└── Today      (today's meetings and invites pulled from mail across accounts; accept/decline inline)
Compose button (round, right)

Avatar button (top right of Inbox) → menu
├── Cleanup    (badge shows clearable count) ──▶ Cleanup screen (pushed, back button, no tab bar)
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
| **Trigger** | Tap filter button → bottom sheet rises (spring, `standard`). Also: swipe up from the filter button. |
| **Badge** | When anything is active, the button shows a green count badge (e.g. "3"). This is how you know a filtered view isn't your whole inbox. |
| **Sort by** (pick one) | Newest · Priority · Oldest · Sender |
| **Show only** (pick any) | Unread · Attachments · Pinned · VIPs |
| **Accounts** (pick any) | Gmail · iCloud · Outlook (none picked = all; picking here overrides the title switcher, which then reads "2 accounts ▾") |
| **Category** (pick any) | Needs you · People · Bills · Receipts · Newsletters · Promos |
| **Date** (pick one) | Any time · Today · This week · This month |
| **Live count** | The main button reads "Show 9 emails" and updates as you tap chips, so you never apply a filter that returns nothing. If the count hits 0, the button reads "No emails match" and is disabled. |
| **Reset** | Clears everything back to Newest / Any time. Undo toast. |
| **Dismiss** | Tap main button, tap the dimmed background, or swipe the sheet down. All three keep the filters. |
| **Persistence** | Filters stay until you clear them or re-tap the active tab twice. When filters are on, a slim chip row appears under the Inbox title ("Unread × · Bills ×") so you can remove one without reopening the tray. |
| **Long press filter button** | Saved filters: "Work accounts unread", "Bills this month", etc. Save the current filter from the tray with a "Save as…" link (v1.1). |
| **Rows scroll sideways** | Each chip row scrolls horizontally, so the tray stays ~600 pt tall regardless of option count. |

### C2.2 Account switcher (mailboxes and folders)

Built for more than three accounts (e.g. two Gmails plus work Outlook), so it can't be a row of pills. The Inbox title *is* the switcher: it always names what you're looking at ("All mail ▾", "Gmail ▾", "Outlook ▾"), and the line above it shows that view's unread count.

**Concept.** The title ("All mail ▾") is the origin. Tapping it unfolds a panel downward from the title: the current mailbox becomes the panel's first row and the other mailboxes slide out from underneath it. Picking a row sends that row's name back up into the title spot, the panel folds back into the title, and the inbox content slides over to that mailbox. No sheet, no navigation push, nothing comes from the bottom of the screen.

**Open panel layout**
- Anchored to the title's top-leading corner. Width = screen width − 40 (20 pt side insets). `card` fill, `r30` (.continuous), 1.5 pt `line` border, padding 8, no shadow.
- Rows: the current mailbox first, then the rest in account order (All mail, then each connected account in connection order; data-driven, any number, two of the same provider allowed). The order is fixed from the moment the panel opens until it next opens.
- Row: min height 60, `r22`, horizontal padding 12, HStack gap 12: AccountBadge 36 (account color; All mail shows the account count, accounts "G" / "i" / "O"), name in Archivo Black (the title's 40 pt Text drawn at 0.6 = 24 pt), trailing CountBadge (unread), or a "Sign in again" outline Tag when the account needs it. Current row: `soft` fill + `checkmark` 16 `softInk` before the count (count `primary`).
- **Split row.** Tapping the row opens that mailbox's Inbox. A trailing expander (32 pt `bg` circle, 44 × 60 target) unfolds the mailbox's **folders** directly under its row; long-pressing the row (0.4 s) does the same. One mailbox is unfolded at a time.
- **Expanders** (mailbox rows and parent labels) all follow the title chevron: `chevron.down` while folded, rotating 180° to point up while open, on the same spring as the unfold. Reduce Motion: the rotation snaps with the 150 ms cross-fade.
- **Favorites.** Under each mailbox, its favorite folders: 48 pt rows indented 16, folder icon, name at 0.45 (18 pt), count. Tap opens the folder; context menu "Remove from favorites".
- Last row "Manage accounts": `gearshape` 16 + Bitter ExtraBold 15, `link`, height 48, 6 pt above it. Opens Settings → Accounts (adding and managing accounts live only there).
- Behind the panel, everything below the header row stays in place under the `scrim` (0 → 100%), scales to 0.96 anchored at the top and blurs 2 pt. The bottom bar and its fade dim with it.
- The chevron (32 pt `card` circle) stays on top of the panel and rotates 0° → 180° open, back when closed.

**Unfolded folders** (inline accordion; no second page): the folder list is revealed from the top edge down while every row below it is pushed down and the card grows, all on `folderExpand` (spring 0.46 / 0.94), so the reveal edge, the pushed rows and the card edge move as one. Folding reverses it. Rows are not faded, only revealed (Reduce Motion: 150 ms cross-fade). The unfolded mailbox's favorites are hidden (they're in the list). If the panel then needs to scroll, it scrolls the mailbox row to the top.
- Folder rows sit one indent (16) in from the mailbox row.
- Role folders in fixed order: Inbox, Starred, Snoozed, Sent, Drafts, Archive, Junk, Trash. Row 48 pt, `r22`: icon 16 `muted` in a 36 column, name in Archivo Black at 0.45, count trailing (unread for Inbox / Junk / labels, total for Drafts / Snoozed, none for Sent / Archive / Trash). Current folder: `soft` fill + checkmark.
- **All mail** shows the same roles, each combining every account (counts summed, lists merged newest first; each row keeps its account tag). Labels are per account, so All mail has none.
- An account then shows a "Labels" GroupLabel and its Gmail labels as a tree (child labels "Work/Clients" indent 16 per level; a parent gets a chevron that folds its children). Last row "+ New label" (`link`).
- Long lists scroll inside the card; the card stops 120 pt above the bottom of the screen (measured from where the title sits). Swipe up to close works whenever the rows don't scroll.
- Context menu on a folder: Add to / Remove from favorites (not on Inbox). On a label also: New label inside…, Rename… (children move with it), Delete label (confirmation: "Its mail stays in your other folders. Labels inside it stay too."). System folders can't be renamed or deleted. Name clashes show "A label with that name already exists".
- Loading labels: spinner + "Loading labels"; failure: the error + "Try again".
- Picking a folder: its row name flies into the title (the title becomes "Sent", the subline "Gmail · 12 unread" / "All mail · 3 drafts"); Inbox shows the mailbox name instead, so it cross-fades. The panel reopens with that mailbox unfolded while a non-Inbox folder is showing.

**Folder views.** Inbox and Snoozed come from the local cache. Every other folder is read from the server when opened (`GET /v1/folders/{folder}/messages`, 50 per page, loads more as the end scrolls into view): skeleton rows first, then the list under "N emails"; an empty folder shows its own empty state (e.g. Junk "No junk. Nothing suspicious got through."); a failed page keeps what's shown and offers Try again. Pull to refresh reloads the folder and its counts. Outside the Inbox: no widget shelf, no hero card, no Priority section. Row actions follow the folder (C4.2 "Folder-aware actions").

**The morph.** One `@Namespace`: `"box.<scope>"` ties each mailbox row's name to the title and `"folder.<scope>.<folder>"` each folder or favorite row's; `"accountPanel"` ties the panel background to the title's hit area. Every name is the same Text at the title size (Archivo Black 40); rows lay it out at 0.6. The visible text scales to fill its frame, so matched geometry interpolates scale and position; fonts never swap or cross-fade.

**Open** (tap the title): `.selection` haptic → the panel background grows from the title's frame to its full frame and the current mailbox's name moves from the title into row 1 (40 → 24), both on `accountMorph`. Other rows start at row 1's position, 12 pt higher, transparent, and slide down into their slots, 30 ms apart. Scrim, 0.96 scale and blur over 120 ms ease-out (`dim`). About 350 ms total, all interruptible.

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
- The shelf can have **multiple pages** (swipe horizontally, page dots below). Default: 1 page. Max: 3.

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
| All clear | Positive empty message, e.g. "Nothing needs you" with a check; card turns soft green |
| Stale (sync > 15 min old) | Small "Updated 20 min ago" line; tap refreshes |
| Error (account disconnected) | "Gmail needs you to sign in again" + Reconnect button |

*Later:* the same widget definitions can power iOS Home Screen / Lock Screen widgets via WidgetKit.

---

## C4. Message list (Inbox, Ask results, Later, filtered views)

### C4.1 Tap

- **Tap row** → open Message view (push transition; row card expands into the page, 300 ms).
- **Tap avatar** → select the row (enters multi-select, see 4.4). Gives a fast, discoverable selection path.
- Pressed state: row card darkens slightly and scales to 0.98 immediately on touch-down.

### C4.2 Swipe actions

Two directions, two stages each. **Short swipe** reveals the buttons; **full swipe** runs the outermost one.

| Direction | Short (reveal), edge inward | Full swipe (run) |
|---|---|---|
| **Right →** (leading) | Unread (Read on unread mail) · Pin | **Read / Unread** |
| **← Left** (trailing) | Archive · Snooze · Move | **Archive** |

- Every slot is **customizable in Settings → Swipe actions** (options: Delete, Archive, Read / Unread, Pin, Snooze, Move, Unsubscribe). Delete and Unsubscribe are off by default but always in the long-press menu.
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
Reply                 Forward
Archive               Delete
Mark unread           Pin
Snooze ▸ (Later today / Tomorrow / This weekend / Next week / Pick…)
Move to ▸
Mute thread
Unsubscribe           (only when the email has List-Unsubscribe)
Block sender
Not important / Important   (feeds the AI)
Select
```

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
| Pull down | Refresh all accounts. Custom rounded indicator; haptic when it triggers. Shows "Updated just now" for 2 s. |
| Scroll down | Large title shrinks to inline; widgets collapse to strip (3.4); account pills stay pinned. |
| Tap status bar | Scroll to top (system behavior). |
| Horizontal swipe on account pills | Scroll pills (when more accounts are added). |

---

## C5. Message view

| Gesture / control | Result |
|---|---|
| Swipe from the left edge | Back to the list (system back, never overridden). |
| Pull down at the top of the email past 100 pt, then let go | Back to the list. |
| **Swipe left / right on the header pill** | Next / previous message in the list it was opened from (cross-fade; the email scrolls back to its top). `.selection` haptic per page, `.impact(.rigid)` at the end of the list. VoiceOver: "Next message" / "Previous message" actions on the pill. |
| Tap the pill (not Back) | Expands into the details card (subject, From / To / Cc / Date, tags, Summary). Tap the scrim or the up chevron to collapse. |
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

- Compose button → sheet from bottom (large detent). Swipe down to dismiss → saves draft automatically, toast "Draft saved."
- From field = pill showing account; tap to switch Gmail/iCloud/Outlook.
- Send → sheet flies off upward; "Sending…" toast with **Undo send** for 5 s (actual send waits for that window).
- AI assist button in the toolbar: "Shorten", "More formal", "Make friendlier", "Draft from bullet points." Always shows a diff/preview before replacing text.

---

## C8. AI categories

(Formerly the Sorted tab; now reached through the Filter tray and widgets.)

- Categories: Needs you, People, Bills, Receipts, Newsletters, Promos.
- Picking one in the Filter tray shows that list with the same row gestures as Inbox.
- Long press a category chip in the tray → Rename / Hide / Auto-archive after N days.
- Moving a message to a different category is a training signal for the AI; toast says "Moved to Receipts. I'll sort these here from now on" with Undo.

---

## C9. Ask your inbox (the Ask tab)

Search and question-answering in one place, across Gmail, iCloud and Outlook at once.

| Part | Behavior |
|---|---|
| **Input** | Pill at the bottom of the screen, just above the tab bar (thumb zone), with a mic button for voice. Tapping the Ask tab focuses it immediately. |
| **Two kinds of query, one box** | Keywords ("priya databricks") return a ranked email list. Questions ("When does my car registration expire?") return an **answer card**. The app decides; a "Show all matching emails" link is always under the answer. |
| **Answer card** | Big direct answer (Archivo Black), one-line explanation, and the **source email chip** it came from (tap to open). Every answer cites at least one email; if it can't, it says "I couldn't find that in your mail" and shows the closest matches instead. Never a guess. |
| **Action button** | Each answer offers the obvious next step: "Remind me Jan 15", "See all 9 orders", "Reply: Thursday works". Replies open a draft; nothing sends on its own. |
| **Math questions** | Totals ("How much did I spend on Amazon in November?") show the figure plus "Across 9 orders, after refunds" and list the orders behind it, so the number can be checked. |
| **Try asking** | Suggestion chips under the answer, built from your recent mail (bills, trips, packages, people you're waiting on). |
| **Follow-ups** | Ask a follow-up and it keeps context ("and October?"). Thread clears when you leave the tab or tap Clear. |
| **Filter button** | Still works here: narrows what Ask searches (e.g. only Outlook, only this month). |
| **Privacy** | Questions run against your own synced mail through your backend; history is kept on-device and can be cleared in Settings. |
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
| `dim` | 120 ms ease-out | Scrim, 0.96 scale and 2 pt blur behind the switcher, sheets and the avatar menu |
| `pulse` | spring(response 0.35, damping 0.6), scale 1 → 1.15 → 1 | Success: toast icon, refresh checkmark |
| `iconSwap` | 200 ms ease-out, `.symbolEffect(.replace)` / `.blurReplace` | Any icon that changes (bar buttons, swipe pills, refresh spinner → result) |
| `frequent` | spring(response 0.18, damping 0.95) | A sheet or menu after its first 2 opens |
| `shimmer` | 1.1 s sweep, repeating; static under Reduce Motion | Skeleton placeholders |
| `accountFades` | Rows below row 1 fade in 180 ms after a 60 ms delay (+ the 30 ms stagger), once clear of row 1; row 1's fill and badge wait 150 ms so the travelling name passes first. Closing: fills, badges, counts and non-travelling names fade out together in 60 ms; the card stays solid while it shrinks and fades over its last 160 ms. Hero-card chips snap to place; only a new chip fades in. | Keeps the dropdown free of overlapping text at any frame rate |

- **Reduce Motion on:** springs become 150 ms cross-fades; no scaling; page-turns become fades.

### Speed rules (Dec 9; from `Speed.md`)

The app should feel instant. Every tap shows feedback within 100 ms and a full response within 400 ms; nothing waits for the network to change the screen.
- **Motion budget:** every animation is a spring of 0.35 s or less (pure opacity fades may ease out); nothing linear; nothing blocks the main thread.
- **Touch-down:** press feedback starts on touch-down everywhere (`PressableStyle`). Controls outside scroll views act on touch-down too (`PressDownButton`: the tab bar). In lists the tap still opens on lift, but touch-down starts prefetching what it will open.
- **Optimistic:** mail actions, favorites, label create / rename / delete and account names change on screen at once; the server confirms in the background and a failure restores the previous state with an error toast.
- **Success pulse:** confirmations pulse their icon (`pulse`) with `.success`; errors use `showError` (warning icon + `.error`).
- **No spinners for content:** loading content shows skeletons in its final layout with `shimmer` (message rows, folder pages and their next page, label rows in the switcher, Move sheet labels, message body, Ask). The pull-to-refresh capsule keeps its spinner (it reports a process, not content) and blurs it into the result icon.
- **Cached first:** the inbox opens from the SwiftData cache; folder lists (with counts) are cached on disk; folder pages are cached for the session; a reload keeps the cached rows on screen instead of showing a skeleton.
- **Prefetch:** message bodies download as rows come into view (latest 10, two at a time) and immediately on touch-down; a folder's first page starts loading when a finger lands on it in the switcher; folder pages request the next page 8 rows before the end.
- **Shared element:** a row zooms into its message (`matchedTransitionSource` + `.zoom`).
- **Icons:** icon changes blur-replace (`iconSwap`), never hard-swap.
- **Reveals:** unfolding content is revealed with a mask from its top edge, not faded (switcher folders, label children).
- **Stage focus:** the switcher, sheets and the avatar menu dim the screen under `scrim` instantly (`dim`), scale it to 0.96 and blur it 2 pt; what's behind doesn't take taps; tap outside or swipe to dismiss.
- **Rubber band:** scrolling keeps its bounce; a sheet dragged upward gives a little and springs back (`DS.Motion.rubberBand`) instead of stopping dead.
- **Frequency of use:** sheets and the avatar menu use their full spring for the first 2 opens, then `frequent`. TODO(spec): the switcher keeps its full morph every time (it carries meaning: where the name goes).
- **Fitts:** every target is at least 44 pt (the toast's Undo included); tab slots are full-width targets.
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
| Folder list | loading (skeleton rows), normal, loading more (spinner footer), empty (per-folder copy), failed (Try again card / footer) |
| Switcher | mailboxes, folders, labels loading, labels failed, account needs sign-in (Tag), label create / rename / delete (alert, confirmation, error toast) |
| Message view | loading body, loaded, images blocked (tap to load), attachment downloading |
| Unsubscribe button | idle, working, done, failed ("Couldn't unsubscribe — open the link instead") |
| Cleanup card | suggestions, running (progress), done (celebration), nothing to clean |

---

## C13. Edge cases

- Swipe archive on a message that's already been archived on another device → row just disappears, no error.
- Undo after the app goes to background → undo window ends; action stays done.
- Delete in iCloud (IMAP) = move to Trash folder; Gmail = trash label; Outlook = Deleted Items. Same UI word "Delete" everywhere.
- Offline: actions queue locally, row shows a tiny clock; they sync when online. Pull to refresh shows "You're offline."
- A thread with mixed accounts can't happen (threads are per-account), but the unified list can show two threads with the same subject from different accounts; the account tag disambiguates.
- Very long sender names / subjects: single line, ellipsis. Widgets never wrap numbers.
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
| Sheets | FloatingSheet (B4): inset 8, radius 36. Compose and Reply use the standard `.sheet` with `.presentationDetents([.medium, .large])` and `.presentationCornerRadius(36)`. |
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
| Home Screen widgets | Later (after v1). |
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
- Microsoft Entra app registration for personal accounts with `Mail.ReadWrite`, `Mail.Send`, `offline_access`.
- iCloud app-specific password (appleid.apple.com → Sign-In and Security).
- Anthropic API key from console.anthropic.com, stored only in the backend's secret store.
- A host for the backend (Azure Container Apps or AWS) and a managed Postgres.

## D4. Build status (updated Dec 8, 2026)

The app runs on real mail through the backend (`backend/`, see its README). Mock data (`Resources/MockData.json`) now feeds SwiftUI previews and the Components screen only. No AI calls yet. M0–M2 verified on the iPhone 18 Pro Max simulator (iOS 27.2) in Day and Night; not yet reviewed on a real iPhone.

| # | Status | Notes |
|---|---|---|
| M0 | **Done** | Tokens, fonts, every B4 component; Components debug screen (Settings → Developer → Components), now with one swipe row per action. |
| M1 | **Done** | All 8 screens from mock JSON, navigation, BottomBar, sheets, avatar menu, Appearance. Later/Today are basic versions (B5). |
| M2 | **Done** | Swipe rows, long-press preview menu, multi-select (avatar tap + range drag), pull to refresh, UndoCenter toasts, haptics, motion tokens, Reduce Motion, VoiceOver custom actions. |
| M3 | **Built, awaiting Dan's Google setup** | Backend (FastAPI, Postgres, Alembic): owner-only auth (Sign in with Apple + dev sign-in), Fernet token vault, Gmail OAuth via the backend, first + history sync, Pub/Sub pull push with polling fallback, `/v1/sync` change-number deltas, actions, body, labels, send, snooze wake-ups; 13 tests on Postgres with a fake Gmail. App: Keychain session, sign-in screen, SwiftData cache + offline outbox (`Model/Live/`), Settings connect/disconnect, real Move labels, Gmail send with Undo. Verified in the simulator against the fake Gmail (sign-in, sync, remote changes, offline launch). Not yet run against real Gmail (needs D3 Google Cloud items). |
| M4–M9 | Not started | |

**Design changes made after M2** (all reflected in this spec):
- **Tokens:** new Day `bg` / `card`; 14 swipe fill/text tokens replace `destructive`; one `SwipeAction` enum owns each action's color, icon and label (B1, C4.2, D1).
- **Account switcher:** the bottom sheet is replaced by an inline dropdown that morphs out of the Inbox title (B5 Inbox, C2.2, C11 `accountMorph` / `dim` / `accountFades`). Code: `Features/Inbox/AccountSwitcher.swift`.
- **Speed pass (Dec 9):** C11 "Speed rules": tighter springs, touch-down tabs, body and folder prefetch, skeletons for every content load, cached folder lists, success pulse + blurred icon swaps, focus staging (0.96 + blur) behind sheets and menus, rubber-band sheets, use-based animation, optimistic label and account edits.
- **Mailboxes and folders (Dec 9):** the switcher gains a folders page per mailbox (split row: tap = Inbox, › or long press = folders), combined All mail folders, Gmail labels as a tree with create / rename / delete, favorite folders on page one, folder views read from the server with paging, folder-aware actions (C4.2), account nicknames (Settings → account → Name), and several accounts per provider (accounts are identified by id). Backend: `/v1/accounts/{id}/folders` (+ POST/PATCH/DELETE), `/v1/folders/{folder}/messages`, `PATCH /v1/accounts/{id}`, actions carry `from_label_id`; migration `7c1e2f9a4b10`.
- **Message view:** rebuilt to `message-view-mockup.png`: the email renders as sent in a fitted, light-pinned WKWebView under a floating header pill (expands into details + Summary) and a floating action bar; it grows to the screen edges as you scroll (B5 Message, C5). Reply now opens the compose sheet; the inline reply bar is gone.
- **Performance:** 120 Hz opt-in (`CADisableMinimumFrameDurationOnPhone`); per-frame scroll values live outside view state; email web views are pre-warmed and reused (C11).

**M3 decisions** (Dan, Dec 8): Sign in with Apple is built but needs the paid Developer Program + capability; Debug builds have a developer sign-in meanwhile. Backend runs on the Mac first (Dockerfile ready for Azure/AWS). Mock data is dropped from the live app.
- Gmail has no snooze API: snoozed mail moves to the `Mail app/Snoozed` label and the worker returns it (unread) when due. Pin = Gmail star.
- Server actions run immediately; Undo sends the inverse (unarchive, untrash, unmove). Send alone waits out the Undo window.
- Until M5 classifies mail, rows have no category tag and the hero card shows "Sorting paused · N unread" (C13).
- Long-press "Move to…" opens the Move sheet (labels load from the server).
- The app polls `/v1/sync` every 30 s while open; push to the phone is M9.

**Stand-ins still local** (each marked `TODO(spec)` in code): Mute, Block and Unsubscribe archive the mail (real unsubscribe is M8); Important / Not important and Ask are local until M5 / M7.

**Known open items:**
- Review on a real iPhone: haptics, 120 Hz feel, swipe and range-select feel, VoiceOver with the screen reader running, Reduce Motion.
- Undo window is 5 s; testers sometimes miss it.
- iOS 26.x simulators couldn't run interactive sessions, so iOS 26 is build-verified only; iPhone SE width (375) not re-checked since M1.
- Priority spotlight widget, widget edit mode and shelf collapse strip (C3) are not built (M5 / M9).
