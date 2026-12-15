# Paper Mail: Product Requirements (v1)

Written Dec 14, 2026 · Owner: Dan · Status: Draft for review

This PRD says **what** Paper Mail must do and **why**. `SPEC.md` says **how** (measurements, motion, tokens) and stays the build source of truth; section references below (e.g. C9) point into it. `LAUNCH_PLAN.md` covers hosting and distribution.

---

## 1. Problem statement

People with more than one personal email account (a Gmail, an iCloud, an old Outlook) live in apps that are either **plain but slow to work through** (Apple Mail, Gmail, Outlook) or **powerful but overwhelming** (Superhuman-style keyboard tools, rule builders, label systems). Casual users drown in promos and newsletters and can't find "that one email" with keyword search; slightly more capable users want quick triage, a cross-account view and real answers ("when does my registration expire?") without learning a system. The cost of not solving it is the status quo: overflowing inboxes, missed bills and replies, and an app people open out of duty rather than because it's pleasant.

**Evidence today:** the founder's own daily use across three providers (Gmail, Outlook, iCloud now syncing on device since Dec 12–13) and the design research behind SPEC.md. **Gap:** no outside user research yet; see Open Questions.

## 2. Product principles (tie-breakers for every requirement)

1. **Calm by default, power on request.** Every surface shows a small default set; more lives one step away ("Three, then +" in the filter tray, C2.1; long-press menus, C4.3). No settings needed to get value.
2. **Instant.** Feedback within 100 ms, a full response within 400 ms; nothing waits for the network to change the screen (C11 Speed rules).
3. **Undo, never "Are you sure?"** (C1).
4. **AI shows its work.** Every AI answer cites an email; every suggestion says why. Never a guess (A3, C9).
5. **Beautiful is a feature.** Warm paper look, flat, rounded, Day and Night (Part B). Delight is earned at peak moments (Drop finish, Cleanup to zero), not sprinkled everywhere.

## 3. Target users

| Persona | Who | What they want | What overwhelms them |
|---|---|---|---|
| **Casual Cara** (primary) | 2–3 personal accounts, 30–150 emails/day, mostly promos, receipts, a few people | See what matters, clear the junk, find things, enjoy opening the app | Rules, labels, keyboard shortcuts, dense toolbars |
| **Light-power Leo** (secondary) | 3+ accounts (maybe two Gmails), uses filters and labels, triages daily, likes widgets | Fast triage, cross-account filters, folders and labels, Home Screen glanceability, answers over search | Being forced into a "workflow" or a mode; losing native iOS feel |

**Out of segment for v1:** work accounts (Microsoft 365 / Google Workspace tenants), heavy power users who want keyboard-first or rule engines, shared/team inboxes.

## 4. Goals

User goals

| # | Goal | Target (success / stretch) |
|---|---|---|
| G1 | **Faster daily triage.** A user clears overnight mail quickly. | Median Morning Drop finish ≤ 2:30 for ≤ 15 cards (stretch ≤ 2:00) |
| G2 | **Find it or get the answer on the first try.** | ≥ 70% of Ask sessions end with an opened source or result without rephrasing (stretch 80%) |
| G3 | **Lighter inbox.** Cleanup removes noise people didn't want. | Users who open Cleanup archive or unsubscribe ≥ 100 emails in the first week; < 5% of bulk actions undone |
| G4 | **Feels instant.** | p95 tap-to-feedback ≤ 100 ms and tap-to-content ≤ 400 ms on iPhone 15-class hardware; cold launch to cached inbox ≤ 1 s |

Business goals

| # | Goal | Target |
|---|---|---|
| G5 | **Habit.** The app becomes the user's default mail app. | Week-4 retention ≥ 50% of TestFlight users (stretch 65%); ≥ 5 opens/day median |
| G6 | **Sustainable AI cost.** | AI spend ≤ $3 per active user per month at median volume; spend cap never breached silently |

## 5. Non-goals (v1)

| Non-goal | Why |
|---|---|
| Work / company accounts (M365, Workspace) | Need tenant admin consent and may break employer policy (A1). |
| Rule builder, keyboard-first power mode, custom scripts | Directly conflicts with "not overwhelming"; light-power needs are covered by filters, labels and long-press. |
| Calendar editing / full Today tab, Later tab | Parked Dec 10 to keep the bar to two tabs; snoozed and starred are reachable as folders (C2). |
| iPad, Mac, Apple Watch, Lock Screen widgets | Prove the iPhone experience first; widget work is limited to Inbox shelf + two Home Screen widgets. |
| AI that acts on its own (auto-send, auto-archive) | Trust: AI suggests and drafts; the user always confirms (C9 "nothing sends on its own"). |
| Public App Store launch | Needs multi-user backend, Google CASA and Microsoft verification (LAUNCH_PLAN Phases 3–5). v1 targets **TestFlight, up to ~100 users**. |

## 6. User stories

Ordered by priority within each persona.

**Casual Cara**
1. As a casual user with three accounts, I want all my mail in one inbox with each email tagged by account, so that I don't switch apps or forget an account.
2. As a casual user, I want the app to tell me what needs me today (reply, pay, sign), so that I don't miss bills and people among promos.
3. As a casual user, I want to clear overnight mail in a two-minute card stack with a suggested action and a reason, so that triage feels like a quick ritual instead of a chore.
4. As a casual user, I want to ask a plain question and get a direct answer with the email it came from, so that I can trust it and check it.
5. As a casual user, I want to unsubscribe and archive whole noisy senders in one tap, so that my inbox gets lighter and stays that way.
6. As a casual user, I want to undo any action I just took, so that I can move fast without fear.
7. As a casual user, I want an inbox that looks warm and calm in Day and Night, so that I actually enjoy opening it.
8. As a casual user, I want to be warned when an email looks like fraud, so that I don't pay or click something I shouldn't (C5.1).

**Light-power Leo**
9. As a light-power user, I want to filter by unread, attachments, VIPs, account, category and date with a live result count, so that I never apply a filter that returns nothing.
10. As a light-power user with two Gmails and an Outlook, I want to jump between mailboxes, folders and labels from the inbox title, so that navigation stays in one place.
11. As a light-power user, I want to choose which widgets sit above my inbox and on my Home Screen, so that I see the numbers I care about at a glance.
12. As a light-power user, I want swipe actions I can configure, each also available on long-press and in the toolbar, so that power is fast but never hidden.
13. As a light-power user, I want AI to draft a reply in my voice that I can edit, so that I can answer routine mail in seconds.
14. As a light-power user, I want urgent mail to take over the widget shelf and notify me, so that I see it without checking constantly.

**Edge cases and states**
15. As any user offline, I want to read cached mail and have my actions queued and replayed, so that bad signal never blocks me (C13).
16. As any user whose account token expired, I want a clear "Sign in again" in place, so that I know why mail stopped.
17. As any user when AI is paused (spend cap or opted out), I want the app to fall back to unread counts and plain search, so that it still works.
18. As a new user with an empty or brand-new mailbox, I want positive empty states ("Nothing needs you"), so that the app never looks broken.

## 7. Requirements

### P0: must ship (v1 for TestFlight)

| ID | Requirement | Acceptance criteria | Spec / status |
|---|---|---|---|
| P0-1 | **Unified inbox** for Gmail, iCloud and Outlook.com, any number of accounts incl. two of one provider | - [ ] All accounts appear in All mail, newest first, each row tagged with account name + color<br>- [ ] Actions reflect at the provider within 5 s<br>- [ ] Account switcher counts match provider unread counts | A1, C2.2 · **Built**, awaiting device review |
| P0-2 | **Speed** | - [ ] Meets G4 on iPhone 15-class device<br>- [ ] No spinner for content; skeletons in final layout<br>- [ ] Inbox renders from cache before any network call | C11 · Built; needs on-device measurement |
| P0-3 | **Triage actions** with Undo | - [ ] Swipe, long-press and toolbar offer the same actions<br>- [ ] Every destructive or bulk action shows an Undo toast; only Empty Trash confirms<br>- [ ] Offline actions queue and replay | C1, C4 · Built |
| P0-4 | **Filters** | - [ ] Sort, Show only, Accounts, Category, Date; 3 choices visible, rest behind +<br>- [ ] Live "Show N emails" count; disabled at 0<br>- [ ] Active filters visible as removable chips + badge | C2.1 · Built (Category needs P0-5) |
| P0-5 | **AI classification** (category, priority, needs-action, summary) | - [ ] New mail classified within 10 s of arrival<br>- [ ] Each message classified once; per-sender rules override the model<br>- [ ] User can turn AI off; app still fully usable<br>- [ ] Consent shown before any mail goes to the AI provider | A3, C8 · **M5, not started** |
| P0-6 | **Ask your inbox** (search + answers in one box) | - [ ] Keywords return a ranked list; questions return an answer card<br>- [ ] Every answer cites ≥ 1 email; no source → "I couldn't find that" + closest matches<br>- [ ] Skeleton within 100 ms; streams<br>- [ ] Offline falls back to local search | C9 · Search + local autocomplete built; agent **M7** |
| P0-7 | **Message view** with AI summary, suggested replies and fraud warning | - [ ] Summary + 2 replies on first open (cached after)<br>- [ ] Fraud warning only on flagged mail, with the reason | C5, C5.1 · Fraud built; summary needs M5 |
| P0-8 | **Compose / reply** with Undo Send and AI draft | - [ ] Send from any account; Undo Send window<br>- [ ] "Write with AI" drafts in place; nothing sends without a tap | C7 · Built except AI draft (M5) |
| P0-9 | **Inbox widget shelf** | - [ ] 1–3 pages, wide or two squares, editable like the Home Screen<br>- [ ] Loading, all-clear, stale and error states<br>- [ ] Default layout useful with zero setup | C3 · Built |
| P0-10 | **Cleanup** | - [ ] Subscriptions / Old promos / Large tabs from nightly sender stats<br>- [ ] One-tap unsubscribe (RFC 8058, mailto, or link)<br>- [ ] Archive all of 100+ completes with progress and 10 s Undo | C6 · **M8** |
| P0-11 | **Day / Night / System** appearance, accessibility | - [ ] Every screen matches its Day and Night render<br>- [ ] VoiceOver labels and custom actions; Dynamic Type to accessibility sizes; Reduce Motion | C2.3, C14 · Built; full audit pending |
| P0-12 | **Privacy and safety** | - [ ] No provider tokens or API keys on device<br>- [ ] Bodies encrypted at rest; logs never contain mail content<br>- [ ] AI spend cap with "Sorting paused" fallback | A2, A3 · Built (spend cap: `ai_budget.py`) |

### P1: fast follows

| ID | Requirement | Acceptance criteria | Spec |
|---|---|---|---|
| P1-1 | **Morning Drop** card triage | - [ ] Four gestures + four buttons; suggested action with reason<br>- [ ] Resume after leaving; finish screen with time and tally<br>- [ ] Overrides change next day's suggestions | C10 · M6 |
| P1-2 | **Push for priority mail** | - [ ] Only urgent / VIP-needs-reply mail notifies by default<br>- [ ] Inline actions (Archive, Reply) | Notifications · Built, waits on paid Apple account |
| P1-3 | **Priority takeover** of the shelf | - [ ] Urgent mail takes page 1 for ≤ 12 h or until handled<br>- [ ] "Not urgent" dismiss teaches the classifier | C3.3 |
| P1-4 | **Home Screen widgets** (Mailbox, Ask) | - [ ] Mailbox count current within 15 min; Ask opens the field focused<br>- [ ] No mail content in the Ask widget | C3.5, C9 |
| P1-5 | **AI-powered widgets** (Up next, Waiting on a reply) | - [ ] Appear in gallery once M5 + sent-mail sync land | C3.6 |
| P1-6 | **Ask math and follow-ups** | - [ ] Totals list the orders behind them<br>- [ ] Follow-ups keep context until Clear | C9 |

### P2: future (design so these stay possible)

| ID | Consideration | Design implication now |
|---|---|---|
| P2-1 | Saved filters (long-press filter button) | Keep `FilterState` serializable |
| P2-2 | Later / Today tabs | Bottom bar must accept up to 4 tabs without redesign |
| P2-3 | Lock Screen widgets, iPad | Widget data via the shared App Group, not view state |
| P2-4 | Multi-user public launch + subscription | Every backend table scoped by user; AI usage logged per feature (`ai_usage`) |
| P2-5 | Promise Tracker, Money Radar | Classification contract is versioned and extensible |

## 8. Success metrics

Measured with **privacy-preserving counts only**: no mail content, subjects or addresses leave the device for analytics. (How to collect is an open question.)

**Leading (first 2 weeks of TestFlight)**

| Metric | Target | How |
|---|---|---|
| Accounts connected per user | ≥ 2 median | Backend `accounts` count |
| Ask usage | ≥ 3 queries/user/week; ≥ 70% answered with a source | Backend Ask logs (kind + source count only) |
| Morning Drop completion | ≥ 60% of started Drops finished | `DropSession` finishedAt |
| AI suggestion acceptance | ≥ 80% week 1, ≥ 90% by week 3 (C10 target) | Overrides vs. suggestions |
| Undo rate on bulk actions | < 5% | `UserAction` undo events |
| Perf | G4 thresholds at p95 | MetricKit + signposts |

**Lagging (4–12 weeks)**

| Metric | Target |
|---|---|
| Week-4 retention | ≥ 50% (stretch 65%) |
| Paper Mail is the user's main mail app | ≥ 60% say yes in a week-4 survey |
| Inbox size trend for Cleanup users | Unread down ≥ 30% vs. day 1 |
| Satisfaction | "How would you feel if you couldn't use Paper Mail?" ≥ 40% "very disappointed" |
| AI cost per active user | ≤ $3/month median |

Evaluate at 1 week, 4 weeks and 12 weeks after the first TestFlight invite.

## 9. Open questions

| Question | Owner | Blocking? |
|---|---|---|
| How do we collect usage metrics without sending mail data (on-device aggregates uploaded daily? backend-only counts? opt-in)? | Engineering + legal | **Blocking for metrics**, not for build |
| Who are the first 10–20 testers, and can we run 5 short interviews before M6 to validate the personas? | Dan | Non-blocking, but needed before calling G5 a success |
| Is Morning Drop P0 for casual users, or does the hero card + Needs-you filter cover the job? | Design / Dan | Non-blocking (P1 today) |
| Free tier vs. subscription: what does a free user get once AI costs scale? | Stakeholder (Dan) | Blocking for public launch only |
| Does Anthropic's commercial data-retention policy satisfy what we tell users about their mail? | Legal | **Blocking before inviting anyone else** |
| Should search fall back to on-device Foundation Models for questions when offline? | Engineering | Non-blocking |
| Per-user hosted backend vs. multi-user backend for the ~100-user TestFlight? | Engineering | Blocking for Phase A invites (LAUNCH_PLAN) |

## 10. Timeline and phasing

No hard external deadline. Dependencies: paid Apple Developer account (push, TestFlight), hosted backend (Outlook webhooks, Mac-off operation), Anthropic commercial terms.

| Phase | Contents | Exit criteria |
|---|---|---|
| **1. Daily driver for one** (now) | Device review of M4; M5 AI classification; hosted backend (LAUNCH_PLAN Ph. 1–2) | Dan uses only Paper Mail for 2 weeks; G4 met on device |
| **2. Smart inbox** | M7 Ask agent, M8 Cleanup, AI summary + drafts, push | All P0s pass acceptance criteria |
| **3. Friends TestFlight** (≤ 100 users) | Consent + privacy copy, metrics collection, P1-1 Morning Drop, P1-3 takeover | Leading metrics measured for 2 weeks |
| **4. Decide public launch** | Review lagging metrics; if G5 is met, start Google verification early (slowest step) | Go / no-go on LAUNCH_PLAN Phases 3–5 |

**Scope rule:** anything added to a phase must replace something of equal size or move the exit date, in writing in this file.
