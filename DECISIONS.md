# Decisions & Open Questions

This build ran autonomously. Wherever a choice came up, I executed my own
recommendation so the work could finish. This document lists those calls so you can
review them. Each has: **what I chose**, **why**, the **alternative**, and whether it
**needs your decision**.

Legend: ✅ = decided & implemented (change only if you disagree) · ⚠️ = worth a look ·
❓ = genuinely your call before going further.

---

## Architecture

**A1. Reuse the existing backend, don't rebuild it.** ✅
Added a bearer-token REST API (`/api/v1/*`) to the existing Next.js app instead of a
separate backend. One database, one source of truth, web + mobile share it.
*Alternative:* a standalone backend (Dart/Node/Go) — rejected: duplicates the tested
recurrence/stats logic and doubles maintenance.

**A2. New mobile API as a parallel "service layer"; web Server Actions untouched.** ✅
`src/lib/services/*` mirror each action's logic but take an explicit `userId` and throw
`ApiError`. The 1450+ existing web tests keep passing with **zero risk** because I
didn't edit the actions.
*Trade-off:* the CRUD wrapper logic is duplicated between actions and services (the hard
domain logic in `recurrence.ts`/`habitStats.ts`/`goalStats.ts` is **not** duplicated —
both call it). See ⚠️ O1.

**A3. Backend changes live in the existing repo on branch `feat/mobile-api`.** ✅
Not committed (your convention: commit only when you ask). The Flutter app is a **new
sibling repo** `Focus_Flow_Mobile`, matching your `*_Backend`/`*_Mobile` layout.

---

## Backend / API

**B1. Auth = JWT access + refresh tokens (HS256 via `jose`, signed with `NEXTAUTH_SECRET`).** ✅
Access token TTL **30 days**, refresh **90 days**. Independent of the NextAuth cookie
session (the two coexist). Verified end-to-end against live Postgres.
*Why long TTLs:* personal single-user app; avoids frequent re-login. *Alternative:* short
access (15 min) — unnecessary friction here. **Change the TTLs in `src/lib/apiAuth.ts`
if you prefer.**

**B2. Date handling matches the web app exactly.** ✅
All-day due/start dates are sent as bare `yyyy-MM-dd` and stored at the **server's local
midnight** (same as the web Server Actions already do). Reminders are absolute instants
sent as **UTC ISO-8601**. Habit check-ins/goal deadlines use UTC-midnight keying, as on
the web.

**B3. Single-timezone assumption.** ⚠️
The app assumes the **server and the phone are in the same timezone** (the web app
already assumes one app-local TZ). If you'll use the phone in a different TZ than the
server, all-day dates could shift by a day. *Recommendation:* keep single-TZ for now;
revisit only if you travel across zones with the app. **❓ Your call if that matters.**

**B4. `jose` is mocked in the Jest tests.** ✅
`jose` ships an ESM-only build Jest can't parse. Tests mock it with an
issuer/audience-enforcing stub (so token-scope logic is still tested); **real HS256
crypto was verified by a live smoke test** (register → task → recurrence → habits →
goals → refresh, all green) and by `next build`.

**B5. No auth rate-limiting / lockout.** ⚠️
Login/register have no brute-force protection. Fine on a LAN / behind a VPN. **❓ If you
expose the backend to the public internet, add rate-limiting** (e.g. a middleware or a
reverse-proxy rule).

**B6. Stats computed server-side.** ✅
`GET /habits` returns each habit with a `stats` block; `GET /goals` returns `progress`.
The app renders these directly instead of re-implementing streak/percent math — keeps
one source of truth.

---

## Flutter app

**F1. State management: Riverpod (`flutter_riverpod`), no codegen.** ✅
`StateNotifier` + `Provider`/`StateProvider`/`FutureProvider`, hand-written `fromJson`.
*Why:* stable, no `build_runner` step, and (since Flutter wasn't installable in the
build environment) maximally compile-safe. *Alternatives:* Bloc, or Riverpod with
codegen — both add moving parts without benefit here.

**F2. No `go_router` — a simple `AuthGate` + `Navigator`.** ✅
The root swaps Login ↔ app shell on auth state; sub-screens use `Navigator.push`.
*Why:* `go_router`'s API shifts across versions; Navigator 1.0 is rock-stable and I
couldn't compile-check here. *Alternative:* `go_router` (nicer deep links) — add later
if you want deep links / widget shortcuts.

**F3. `DropdownButtonFormField` uses `initialValue:` (not `value:`).** ✅
Reversed. The original reason — `initialValue:` only exists on very recent SDKs — stopped
applying once the project settled on Flutter 3.44, and by then `value:` was a deprecation
that `flutter analyze` fails on under its default `--fatal-infos`. That would have taken
the release workflow down before it ever reached the signing step, and looked like a CI
fault rather than a lint. The rename is behaviour-preserving: the constructor forwards
`initialValue ?? value` to `FormField` and `didUpdateWidget` compares the resolved field,
so the three call sites that fall back to null while a list is still loading (F5's
refresh-based freshness) keep updating on rebuild exactly as before.

**F4. Offline-capable, at the HTTP boundary — no local database.** ✅
Superseded the original "online-first" position in two steps: successful GETs are cached
to disk and replayed when the network fails, and the four task WRITES are queued
durably and replayed with idempotency keys. Neither step added SQLite. The app holds
everything in memory and filters in Dart, so a local database would have bought a query
capability nothing uses, in exchange for a schema, on-device migrations and (for Drift)
the codegen F1 rules out. Caching one layer lower covers every endpoint at once; queueing
one layer lower covers every write the same way. See F7 for exactly what is queued.

**F5. Cross-entity freshness is refresh-based, not reactive.** ✅
Completing a task doesn't instantly re-derive a linked goal's percent in the UI; data
refreshes on **tab switch** and **pull-to-refresh**. *Why:* avoids tight cross-provider
coupling. *Alternative:* invalidate goals/dashboard on every task mutation — snappier but
more coupling/flicker. Easy to add if you want it.

**F6. App identity:** package `com.focusflow.mobile`, name "FocusFlow Mobile", version
`1.0.0+1`. ✅
Settled, because the first Play upload is the last moment it is free: an applicationId is
permanent once a bundle is published. Was `com.focusflow.focusflow_mobile`, the stock
Flutter value, which stuttered. `namespace` moved with it, so the two Kotlin sources now
live under `com/focusflow/mobile/`; the manifest refers to them relatively (`.MainActivity`,
`.FocusFlowWidgetProvider`) and the widget uses `context.packageName` at runtime, so nothing
had a copy of the old id to leave stale.

**F6b. Cleartext is NOT narrowed by build type — the network security config does not reach dart:io.** ⚠️
`android:usesCleartextTraffic="true"` was replaced by a per-build-type network security config
(release: loopback and `10.0.2.2` only) in the belief that it narrowed WHERE a shipped build can
send a bearer token. Verified on a device 2026-09-06: a release build carrying that config still
sent the login POST and bearer-token GETs over plain http to a host the config forbids. Android
enforces `cleartextTrafficPermitted` in its own HTTP stack and WebView only; Dio uses `dart:io`
sockets, and Flutter's Dart-side mirror of the policy was reverted in 2.2. The config files stay
as belt-and-braces for platform components the app does not use; they are not a control, and
nothing needs adding to them to self-host over http.

*What is still true, and is now the whole story:* a bearer token on plain http is readable by
anyone on the same network. **Only terminating TLS in front of the backend protects it**, and
until that happens the tracked task stays open. Settings says so on the Server URL row,
`docs/PRIVACY.md` no longer claims a release-build refusal, and the Data safety answer to
"encrypted in transit" is No.

**F6c. The API client does not follow redirects.** ✅
`/api/v1/*` is a JSON API that never legitimately redirects. Following one meant anything that
could answer for the backend could reply `302 Location: http://…` and the app would fetch that
other host and hand its body back as the backend's answer — measured, with no error raised
anywhere. The bearer token does NOT cross that hop (dart:io strips `Authorization` between
hosts; `test/api_redirect_test.dart` measures both facts rather than assuming either), so this
was response spoofing, not credential theft — an empty task list presented as authoritative.
The one real cost is that a proxy upgrading http to https now fails instead of silently
working, with an error naming the target and pointing at Settings.

---

**F8. Releases go tag → CI → Play *internal* track; production stays a human click.** ✅
`.github/workflows/android-release.yml` runs on a `v*` tag: analyze, test, build a signed bundle,
**refuse it if it is debug-signed** (checked on the artifact with `jarsigner`, never inferred from
`key.properties`), keep the `.aab` as an artifact, upload to *internal*. *Why not production from
CI:* a tag must never be able to reach every user's phone by itself; Play Console's Promote button
gives staged rollout for free. *Why `versionCode = 100 + run number`:* monotonic without a file to
bump, and a re-run of a run that already uploaded is rejected by Play as a duplicate — a safe failure.
The hand-built first upload (the one thing Play's API cannot do for a new app) uses versionCode 1,
below the offset. *Why `r0adkll/upload-google-play` and not fastlane:* one action, no Ruby toolchain
to pin. The service account gets testing-track permissions only. Runbook: `docs/RELEASE.md`.

**F7. The offline write queue covers tasks, lists, focus sessions, goals and habits — and
nothing else, on purpose.** ✅
This list is a set of decisions, not a to-do list. Read the reason before "finishing" it:

| Operation | Verdict | Why |
|---|---|---|
| `POST /tasks` | **queued** | The only write carrying content the user cannot reconstruct. Idempotency-wrapped, and the key is mandatory: creating a row is the one inherently non-idempotent act. |
| `PATCH /tasks/:id` | **queued** | No idempotency support and none needed. Every field is an absolute assignment, tags and reminders are full replacements, and `completedAt` is `existing ?? now` — replaying the same body converges. It now also carries `expectedUpdatedAt`, the version the edit was based on: online the read-to-save gap is about a second and last-wins is invisible, but a queued edit can sit for 14 days and silently overwrite what was done from the web in between. The server answers 409 (no `Retry-After`, so terminal) and **Retry drops the precondition** — the version it names will never be current again, so "Try again" can only honestly mean "send it anyway". The UI says that before the user taps. |
| `POST /tasks/:id/complete` | **queued** | Key MANDATORY. For a recurring task the server rolls the row forward and increments `completedCount`, so a bare retry skips an occurrence the user never did. |
| `DELETE /tasks/:id` | **queued** | No key needed: the queue treats 404 as success. Ids are server cuids and never reused, so a 404 can only mean "already deleted". |
| `POST /tasks/reorder` | online-only | `newOrder` is an absolute position computed against a list the queue is about to change (`createTask` assigns `max(order)+10` server-side, invisible offline). It also has no caller anywhere in `lib/`, so refusing costs zero UX. |
| `POST /habits/:id/checkin`, `POST /goals/:id/progress` | **queued** | The last two, and the only DELTAS in the queue. The refusal was never about the wire — both are key-wrapped — it was that offline the tile did not move, so the user tapped again and produced two ops with two DIFFERENT keys. An idempotency key defends against retry duplication, never against duplicate intent our own UI manufactured. Three things had to be true first. **The overlay projects the arithmetic**, so the number moves on the first tap: a check-in recomputes `todayAmount` and `todayDone` exactly (`max(0, n + delta)` and `isSatisfied`) and nothing else — a streak walks a history this device is never sent. **Consecutive taps merge into one op** (see below), so five taps are one request that says `+5` rather than five queued behind each other. **A check-in freezes its DAY at enqueue**: the server defaults an absent `date` to its own today, so a tap at 23:50 that sends at 00:05 would credit tomorrow, leaving yesterday unchecked and breaking a streak the user did earn — the same defect the focus timer's frozen `startTime` exists to prevent. Both ops now DEPEND on a pending create rather than refusing one, so a habit made offline can be checked in immediately. **A check-in can also say what the day comes to** (`amount`), when that was typed: from a step counter one reads a total, and what this phone shows may be older than what the web has counted since. It carries the `delta` as well, for a server from before `amount`. Such a server counts no more than 1000 at a time and no parts, and refuses the rest: update the server first. |
| `POST /lists` | **queued** | Key mandatory, same argument as `POST /tasks`. This is the entity that opens the SECOND local-id namespace: a task filed into it carries `listId: 'local_…'`, which is why `listId` is in `kIdBearingBodyKeys` (substitution) AND in `_depsFor` (blocking). Substitution alone is not enough — without the dep edge the task could be dispatched before its list existed, and FIFO only happens to save that case. |
| `DELETE /lists/:id` | **queued** | No key needed; 404 counts as success for any delete. Note the blast radius: `onDelete: SetNull` at the DATABASE level re-parents every task in that list to the Inbox. That cascade appears nowhere in `listService.ts`, so anyone reading the service alone will miss it — which is why draining a list op refreshes tasks too. |
| `PATCH /lists/:id` | online-only | Not a contract objection: the wire is the safest of the lot, two absolute scalar assignments. `ListsController.update` simply has **no caller anywhere in the app**. Queueing it would build an offline path for something the UI cannot do online either. |
| `POST /goals`, `PATCH /goals/:id`, `DELETE /goals/:id`, `POST /goals/:id/status` | **queued** | Create carries a key (the route is wrapped); the rest need none — `goalService` writes `patch[k] = v[k]` over a fixed allowlist, so every field is an absolute assignment with no delta anywhere, and status is a validated SET. The overlay carries `progress`/`taskTotal`/`taskCompleted` through UNCHANGED rather than recomputing them: that would mean reimplementing goalStats.ts, and a tasks-derived percent depends on tasks the goal overlay cannot see. A goal's ACK is deliberately not folded into server truth — `createGoal`/`updateGoal` return the RAW row, so upserting one would blank the goal to 0%; the post-drain delta carries the properly serialised row instead. |
| `POST /habits`, `PATCH /habits/:id`, `DELETE /habits/:id`, `POST /habits/:id/archive` | **queued** | Create carries a key (the route is wrapped); the rest need none — `habitSchema.partial()` writes exactly the keys present, every one an absolute assignment, and archive is a bare boolean SET. Archive and unarchive are ONE op kind for that reason, and the overlay SETS the flag rather than removing the row: remove it and a queued archive undone by a queued restore would leave nothing to flip back, so the habit would stay hidden until the queue drained. The overlay carries `stats` through UNCHANGED — recomputing a streak means reimplementing habitStats.ts against up to 1200 check-in rows this device is never sent. A habit's ACK is deliberately not folded into server truth: `createHabit`/`updateHabit` return the RAW row and `Habit.fromJson` substitutes `HabitStats.empty()`, so upserting one would blank the streak to zero; the post-drain delta carries the properly serialised row instead. |
| Create/edit/delete tag, saved filter | online-only (later) | Tags have no POST at all — a tag is created as a side effect of writing a task's `tags` list, so tag creation is ALREADY covered and needs no op kind. A queued tag delete additionally fights any queued task write naming that tag, and the tag always wins. |
| `POST /sessions`, `/sessions/:id/complete`, `/sessions/:id/cancel` | **queued** | Unblocked: the server now accepts an optional client `startTime`, clamped forward to `now` and backward to 30 days. The instant is FROZEN at enqueue — without it a flight's pomodoros all landed when the wifi reconnected, putting hours of focus time on the wrong DAY in every chart. The create carries a key (the route is wrapped); complete and cancel do not, and their replay hits a bare 409 "Session is not running" which has no `Retry-After` and is therefore terminal rather than six wasted attempts. **The timer starts before anything touches the network** — it is local and deadline-anchored, so making it wait on a round trip only meant a user with no signal could not focus at all. |
| `POST /chat` | online-only | The response IS the request's purpose. |
| `POST /reminders/dispatch` | online-only | A server-side "I showed this" marker whose read half needs the network anyway. |
| Anything under `/auth` | **never** | Hard rule: nothing carrying credentials is written to the queue file, which is plaintext in the documents directory. |

Supporting rules, each preventing something specific:

- **A persisted op body is never rewritten.** Local ids are substituted at dispatch into a
  throwaway request. The server 422s a key reused with a different body hash, and throws it
  *before* the handler runs so the key is never released — a wedged write with no recovery.
  Never mutating what we stored makes that unreachable rather than unlikely.
- **Transport failures consume no retry budget**, only a widening delay. A fortnight at sea
  must not dead-letter a valid task. 5xx and 409 have separate bounded budgets; 409's exists
  because a server killed mid-request strands its key in `pending`. `idempotency.ts` hands such
  a key to a retry after two minutes, but a server older than that never releases it.
- **A fresh idempotency key is minted on 422 only.** For 400/403/404 the server already
  released the key, so reuse is legal and keeps the lost-response protection.
- **Nothing is ever auto-discarded.** Failures land in Settings → Unsent changes with the
  server's own message and a "Copy text" action, so a typed task is never silently lost.
- **Signing out RETAINS the queue** unless the user explicitly chooses to discard it. It is
  their own unsent work, not the server's cached data, and the two must not share a policy.
  The file stays scoped, and the flusher re-checks the signed-in user before every request.
- **A 409 is only retryable when it carries `Retry-After`.** Six endpoints answer 409 and
  exactly one — `idempotency.ts`, "still in progress" — sets that header. The other five are
  permanent conflicts: a tag or saved-view name already taken, an email already registered, a
  session that is not running. Retrying those burned the whole pending budget and then
  dead-lettered them as "we couldn't confirm this was saved", behind a Retry button that could
  never work.
- **A drained queue reconciles with ONE delta request, not a full GET per entity.**
  `GET /api/v1/sync?since=` also returns the deletions, which no list endpoint can
  express, and covers what a drain changes INDIRECTLY: deleting a list re-parents its
  tasks to the Inbox through a database cascade, and creating a task mints tags as a
  side effect. The cursor is a SERVER timestamp stored in the queue document — same
  file, so the same per-account scoping rather than a second mechanism to get wrong —
  and it is advanced only AFTER the delta has been applied, because storing it first
  and then failing would skip those changes permanently. A failed delta falls back to
  the old per-entity refreshes.
- **`goalId` joined the allowlist WITH the goal queue, not before it.** Until a goal could be
  created offline nothing could produce a local goal id, and an entry for it would have been
  protection that looked real and covered nothing.
- **Only a DELTA may be merged, and only into an op that has never been on the wire.**
  Everything else in the queue is an absolute assignment, where merging would gain nothing.
  For the two that are not, five taps on a `+1` button should be one request. The guards are
  each preventing something specific: `attempts == 0` (after even an unanswered send the
  server may already hold that check-in), NOT the op in flight (`attempts` is incremented
  when a send FAILS, so an op awaiting its answer still reads 0), a FRESH idempotency key
  (reusing one under a changed body is the 422 that wedges a write permanently — both merged
  keys were minted and never used, so abandoning them is free), and the same frozen `date`
  (two taps either side of midnight are two different days on the server). A typed total
  stays one through a merge: 7500 in all and then +1 is 7501 in all. A sum of zero
  annihilates the pair, the same way a create-then-delete never reaches the network.
- **A CHECK-IN's ack is folded into server truth; every other habit ack is not.** The
  difference is what the response contains. `POST /habits` and `PATCH /habits/:id` return the
  raw row and folding one blanks the streak. `POST /habits/:id/checkin` returns the habit
  fully scored — and here folding is not merely safe but REQUIRED: a check-in writes
  `HabitCheckIn`, never `Habit`, so the habit's own `updatedAt` does not move and the
  post-drain delta will not carry it back. Skip the fold and the tick the user just watched
  go on comes straight off again the moment the op leaves the queue.
- **`goalPercent` is duplicated in Dart, deliberately, and pinned by a test.** The goal
  overlay used to carry `progress` through untouched on the grounds that recomputing meant
  reimplementing goalStats.ts. That was too broad: `goalPercent` is a pure function of fields
  the client already holds, and carrying it meant a goal edited from 40% to 80% offline still
  showed 40%, and one created at 60% showed 0%. It is recomputed for rows a pending op
  TOUCHED — an untouched goal keeps the server's own figure, so a future divergence in the
  server's scoring is not silently overwritten by ours. `daysRemaining` is still carried:
  recomputing it means comparing a deadline to the phone's clock, which near midnight
  disagrees with the server by a whole day for no benefit.
- **`habitId` did NOT join `kIdBearingBodyKeys`, and that is the same rule as `goalId`.**
  Nothing in this API puts a habit id in a request BODY — every habit route names it in the
  path, which `resolve` substitutes through `op.target`. An entry would be protection that
  looks real and covers nothing.
- **A delta merge treats "archived" as a REMOVAL, not an update.** An archived habit (and an
  archived goal) is still a live row, so it gets no tombstone and arrives in `changed.*` like
  any edit — upserting it put a ghost on a board whose list endpoint filters it out, and a
  `full` sync replaced the whole list with one that included every archived row. Both
  controllers now filter on merge. This was a real defect shipped with the goal queue and
  found while building the habit one.
- **`taskId` joins `parentTaskId` and `listId` in `kIdBearingBodyKeys`.** A pomodoro can be
  attributed to a task created in the same offline stretch, so its body can carry a local task
  id — the third cross-entity reference, and the same rule applies: substitute at dispatch AND
  block until resolved, because substitution alone would let it be sent too early.
- **The on-disk format version is bumped whenever an `OpKind` is added.** Reading forward is
  safe; reading BACKWARD is not, because an older build hits the tolerant "drop one unreadable
  row" path and silently discards the user's work. An unknown version makes it set the whole
  file aside instead.

## Originally scoped out — all since shipped except where noted

- **R1. Reminder delivery / local notifications.** ✅ Shipped. Android rings by itself for the
  reminders that the phone knows of (`lib/providers/reminder_alarms.dart`), with the app closed
  as well. `lib/providers/reminder_poller.dart` asks for `/reminders/due` while the app is open:
  it tells the server what has rung, and shows what was set on the web just now.
  - **Alarms on the phone were rejected at first**, for reminders are edited on the web and a
    closed phone would ring for one that was deleted there. Without them it rang for none, which
    is worse. `RefreshJob` keeps that gap small: about once an hour, as Android allows, it asks
    `GET /sync` what has changed, and sets the alarms anew.
  - **The alarms follow from the tasks, and from nothing else** (`lib/core/reminders.dart`): from
    those of the server, with the waiting changes of this phone over them. The app and that job
    count in the same way, and neither remembers what it did before. Two designs that did were
    given up, for each review found more ways in which they lost a reminder: one in which the
    job left alone what had a change waiting, and one in which an app with an older list only
    set what had been changed on the phone, so that Undo brought nothing back.
  - **The app always has the newest list there is.** It can open without a signal on a list from
    yesterday, while the job has heard more. So the job leaves what it hears in a file of its
    own (`lib/core/news.dart`), and `alarms.json` says by news of when the alarms were set. When
    that is newer than its list, the app puts the news in first. The job writes to no file of
    the app, which can be running as well.
  - **Every device rings.** An alarm cannot ask whether the browser was faster. Showing a
    reminder twice on the *same* phone is what `alarms.json` prevents: Android does not say
    which alarms have rung. An alarm goes by its task and its time, and not by the id of the
    reminder: that stays the same when a repeating task goes on to its next day. Where it is
    not certain that one was heard, it is shown: rather twice than never.
  - **FCM is still not used.** It would close the gap for good, for the price of Google between
    a server at home and its phone.
- **R2. Focus / Pomodoro timer UI.** ✅ Shipped: `lib/features/focus/focus_screen.dart`.
- **R3. Calendar & Matrix task views.** ✅ Shipped: `lib/features/tasks/calendar_view.dart`,
  `lib/features/tasks/matrix_view.dart`, beside the list view and smart-list horizons.
- **R4. Saved filters and the AI assistant/chat.** ✅ Shipped (`lib/providers/saved_filters_provider.dart`,
  `lib/features/chat/`). Multi-provider AI settings remain web-only.
- **R5. Home-screen widget and share-to-app.** ✅ Shipped (`FocusFlowWidgetProvider`, `ACTION_SEND`
  text/plain). Deep links remain future.

---

## Open items that are genuinely your call

- **O1 (⚠️):** Consolidate the action/service duplication (A2) by refactoring the web
  Server Actions to call the new services. *Recommendation:* **later, low priority** — it
  touches 1450 tests for a code-tidiness win; the domain logic is already shared.
- **O2 (❓):** Offline-first (F4) — want it?
- **O3 (❓):** Public-internet exposure → add auth rate-limiting (B5) and consider HTTPS
  termination + shorter access-token TTL.

If you don't respond to the ❓ items, the ✅ defaults above stand and the app is fully
usable as built.

---

## Post-build adversarial review (applied)

Because Flutter couldn't be compiled in the build environment, a 6-lens review
(compile-correctness, contract match, backend security, backend fidelity, Dart logic —
each finding independently verified) ran over both codebases. **8 findings confirmed;
6 fixed, 2 kept as decisions:**

**Fixed:**
- ✅ Task editor crashed if a task's list **or** goal id wasn't in the loaded dropdown
  items (deleted list / archived goal / list still loading) — Flutter asserts the
  dropdown value matches exactly one item. Now guarded (falls back to Inbox / None).
- ✅ All-day dates could shift by a day on a phone in a different timezone than the
  server. Task due/start dates are now emitted by the API as bare `yyyy-MM-dd`
  (calendar day), and goal deadlines are keyed by UTC day on the client — both are now
  timezone-independent. (This resolves most of ⚠️ B3.)
- ✅ Cold-starting the app while offline / server-down wiped the session and forced
  re-login. Now only a real `401` signs you out; transient errors keep the session.
- ✅ The 401-refresh interceptor no longer signs you out on a network blip during
  refresh (only on an actual auth failure), and avoids a refresh "stampede" when many
  requests 401 at once.
- ✅ Login now spends the same bcrypt cost even when the email is unknown, closing a
  timing side-channel that could reveal whether an account exists.

**Kept as decisions (see items above):**
- Registration still returns a distinct "already exists" (409) for good UX — accepted
  for a personal app (⚠️ B5 covers the enumeration angle if you go public).
- Access/refresh token TTLs (30d/90d) and no server-side revocation stand (B1/O3) —
  fine for LAN/self-host; revisit for public exposure.

Backend re-verified after the fixes: `tsc` clean, **1650 Jest tests pass**, `next build`
compiles.
