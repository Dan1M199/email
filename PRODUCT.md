# Product

<!-- impeccable:product-schema 1 -->

## Platform

ios

## Users

Today, one person: the owner (Dan). He has three personal mail accounts (Gmail, iCloud and Outlook.com) and reads them on an iPhone, mostly in short sessions: first thing in the morning, between other things during the day, one-handed. His job is to keep up with mail across all three without checking three apps, find things buried in old mail, and clear out the bulk mail that piles up.

**Later, possibly others** (confirmed Dec 10, 2026). The app stays owner-only for now, but decisions should not close the door on friends or the public using it later. That means no hard-coded owner name in user-facing copy, account and identity handled generically (it already supports any number of accounts, identified by id), and a sign-in path that doesn't assume one person. Onboarding for strangers, marketing surfaces and multi-user features are not being built yet.

## Product Purpose

Paper Mail is a personal iPhone mail client that brings Gmail, iCloud and Outlook.com into one inbox. AI sorts mail as it arrives and helps triage it, answers plain-language questions about your own mail, and clears out subscriptions and old bulk mail.

Success means: one app replaces three; the inbox is handled in a few minutes a day; nothing important is missed; and the app always feels instant.

## Positioning

**Calm, fast, one inbox** (the core promise, confirmed Dec 10, 2026). When ideas compete, the one that keeps the inbox calmer and the app faster wins. AI works in the background: it sorts, summarizes and suggests, but it is never the centerpiece of the screen and never adds noise. Morning Drop, Ask and Cleanup are ways to reach a calm inbox, not features to show off.

What a neighboring app couldn't truthfully copy: three personal providers merged through its own backend (including iCloud, which has no mail API), AI answers that always cite the email they came from, and a speed discipline written into the spec (C11) and checked on device.

## Operating Context

- **Daily rituals:** Morning Drop, a once-a-day card stack of overnight mail (archive, keep, snooze, reply) that takes about two minutes and keeps a streak. Cleanup: periodic bulk unsubscribe and archive.
- **In-between moments:** scanning the unified inbox, swipes and long-press actions, multi-select, the mailbox and folder switcher, the filter tray.
- **Finding things:** Ask (the Search tab) takes a question ("When does my car registration expire?") or keywords and returns an answer card with its source email, or a list of matching emails.
- **Environment:** iPhone, iOS 26+, mostly one-handed, often in poor light (Day and Night themes, System default). Real mail renders as it was sent, on white, even in Night.
- **Build process:** the build spec `Design/SPEC.md` is the source of truth, with screen renders in `Design/screens/` and the HTML mockups in `Design/design-reference/`. Work follows the milestones in SPEC Part D, and Dan reviews each one on device.

## Capabilities and Constraints

- **Architecture:** SwiftUI app with a SwiftData cache and an offline outbox, talking only to its own backend (FastAPI, Postgres). The backend holds provider OAuth tokens and the iCloud app-specific password, and calls the AI. The app never holds provider tokens, OAuth secrets or the Anthropic API key (SPEC A2, A3).
- **AI:** Claude through the backend (Haiku for classifying and summarizing, Sonnet for Ask and drafting). Apple's on-device Foundation Models are an offline helper only. A monthly spend cap with a kill switch: when it trips, the app shows "Sorting paused" and falls back to unread counts.
- **Ask rule:** no source, no answer. If an answer can't cite an email, it says it couldn't find it and shows the closest matches. It never guesses.
- **Nothing sends on its own.** AI drafts open for review; Send waits out an Undo window.
- **Scope:** personal accounts only. Work Microsoft 365 and Google Workspace accounts are out (tenant consent, employer policy).
- **Speed rules (SPEC C11, `Speed.md`, `design_rules.md`):** feedback within 100 ms and a full response within 400 ms; optimistic updates with rollback; skeletons, never spinners; cached data first; prefetch on appear and on touch-down; springs of 0.35 s or less; frequent actions animate less; 120 Hz.
- **Status (Dec 10, 2026):** M0–M3 done and running on real Gmail. Not built yet: Outlook and iCloud sync (M4), AI classification (M5), live Ask answers (M7), Morning Drop on real data (M6), unsubscribe (M8), push (M9). The bottom bar has Mailbox and Search only; the Later and Today screens are parked, not deleted.
- **Undecided:** hosting (Azure or AWS); whether and how others would onboard; Sign in with Apple waits on the paid Developer Program (Debug builds use a developer sign-in until then).

## Brand Commitments

- **Name:** Paper Mail.
- **Visual authority:** `Design/SPEC.md` (tokens, components and screens) and the `DS` design-system enums in code. Binding rules from `CLAUDE.md`: everything comes from DS tokens (no literal colors, fonts or spacing in view code); flat, with no shadows; every surface rounded with continuous corners or capsules; spacing only from the 4 · 8 · 12 · 16 · 24 · 32 scale; respect safe areas; follow Apple's HIG and leave `TODO(spec)` where something isn't specified.
- **Voice:** plain, short, sentence case, no guilt ("Missing a day resets quietly. No guilt messages, no push nagging."). Copy names the action or the number ("Archive all 12", "4 need you today").

## Evidence on Hand

- The build spec, screen renders (Day and Night for all 8 screens) and HTML mockups in `Design/`.
- `Ask-Your-Inbox-Design.md`: the retrieval and answer design for Ask.
- `site/index.html` and `site/privacy.html`: the public page and privacy policy that Google OAuth verification needs. They state the app is private and owner-only, with no sign-ups; keep that true until it changes.
- No users other than the owner, and no testimonials, metrics or press. Don't invent any.

## Product Principles

1. **Calm over clever.** An AI feature earns its place by removing a step or some noise, not by being visible.
2. **Instant, always.** Every touch answers within 100 ms; the network never blocks the screen.
3. **Never guess with someone's mail.** Answers cite a source, destructive actions can be undone, and nothing sends without a tap.
4. **One inbox, many accounts.** Accounts are peers identified by id, not by provider; nothing assumes one account or one person.
5. **Native where it doesn't erase the identity.** System navigation, sheets, menus and SF Symbols, with a few deliberate signature pieces (the bottom bar, the filter tray, the switcher morph, the Message header pill).

## Accessibility & Inclusion

- Body text meets WCAG AA (4.5:1) in both themes; the verified ratios are in SPEC B1 and must be kept when tokens change.
- Dynamic Type through `Font.custom(_:size:relativeTo:)`; Reduce Motion swaps movement for cross-fades and keeps haptics; VoiceOver labels, hints and custom actions are specified per screen.
- Touch targets are at least 44 pt.
