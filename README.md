# FocusFlow Mobile (Android · Flutter)

A native Android client for the self-hosted **FocusFlow** productivity app. It talks
to the existing Next.js backend over a bearer-token REST API (`/api/v1/*`) — the same
database and domain logic that powers the web app. Tasks (with smart-list date
horizons, subtasks, tags, reminders, recurrence), habits, goals, a dashboard, and
settings.

> The Android host project (`android/`) **is committed**, with the permissions and
> backup settings the app needs already applied. Do not regenerate it with
> `flutter create` unless you intend to redo those — see **Android host project**
> below for what was customised and why.

---

## Prerequisites

- **Flutter SDK** (stable, 3.24+ recommended) and the **Android SDK** (Android Studio
  or `sdkmanager`). Verify with `flutter doctor`.
- The **FocusFlow backend** running and reachable, on the `feat/mobile-api` branch
  (it adds the `/api/v1` mobile API). From the Next.js repo:
  ```bash
  git checkout feat/mobile-api
  npm install
  npm run dev          # serves http://localhost:3000
  ```

## Setup

The platform folders are committed, so there is nothing to generate:

```bash
cd Focus_Flow_Mobile
flutter pub get
flutter analyze     # expect only DropdownButtonFormField deprecation infos
flutter test
flutter run
```

## Android host project

`android/` is version-controlled rather than generated, because the app depends on
manifest changes that `flutter create` does not produce and would silently discard:

| Setting | Why |
| --- | --- |
| `INTERNET` | Every screen calls your backend. Without it the app builds and then fails every request with a connection error. |
| `POST_NOTIFICATIONS` | Android 13+ needs this declared before the runtime prompt can appear. Without it due reminders stay silent with no visible cause. |
| `SCHEDULE_EXACT_ALARM` | Rings for a reminder, and for the end of a focus session, on the second, with the screen off or the app closed. From Android 14 the user has to allow it; the focus screen asks, and so does the editor of a task with a reminder. |
| `RECEIVE_BOOT_COMPLETED` | Android forgets every alarm when the phone restarts. With this, the reminders and the end of a focus session still ring after that. |
| `ACCESS_NETWORK_STATE` | Lets `RefreshJob` wait until there is a network. Android refuses the job without it. |
| `RefreshJob` | What Android runs about once an hour with the app closed: it asks the server what has changed, and sets the reminders by that. |
| `ScheduledNotificationReceiver` | What Android wakes at that moment. Without it nothing happens, and nothing says so. |
| `networkSecurityConfig` | Replaces `usesCleartextTraffic="true"`, which permitted plain `http` to **every host on the internet** for the sake of one LAN backend. Now split by build type — see [Cleartext and TLS](#cleartext-and-tls). |
| `allowBackup="false"` | Tokens live in `flutter_secure_storage`, which is Keystore-backed and therefore device-bound. Android auto-backup would copy the encrypted blobs to a new device where the key does not exist, and that decryption failure is what used to pin the app on its splash screen forever. |

If you ever do re-run `flutter create .`, restore the tracked files afterwards with
`git checkout -- $(git diff --name-only)` and re-check the table above.

### Reminder notifications

The app raises a device notification when a task's reminder time arrives. The
permission is already declared (see the table above); Android asks for the grant
on first launch. Decline it and everything else keeps working — only reminders and
the end of a focus session go silent.

They come with the app closed as well, and after a restart of the phone, without a push
transport (FCM). The app hands Android an alarm for each reminder that it knows of, the
hundred soonest, and changes them with every change of a task. While it is closed,
`RefreshJob` asks the server about once an hour what has changed on the web, as far as
Android lets it: an app that is hardly opened may wait for a day.

> **What this cannot do.** Until the phone has asked, it does not know what happened
> elsewhere. It can ring for a task that was finished on the web a moment ago, or after it
> was signed out there, and not for a reminder that was set there for the next minutes. An
> open app asks every minute.
> Someone who stops the app in the settings of Android stops its alarms too, until the
> app is opened again.

Release builds are shrunk, and `android/app/proguard-rules.pro` keeps what the
notification plugin needs of that. Debug builds are not, so a mistake there shows
only in a release: try a session to its end in one before publishing.

## Point the app at your backend

The API origin is configurable (no rebuild needed):

- **Android emulator** → the host machine's `localhost` is `10.0.2.2`, so the default
  `http://10.0.2.2:3000` works out of the box.
- **Physical device** → use your computer's LAN IP, e.g. `http://192.168.1.20:3000`
  (phone and computer on the same network; the Next.js dev server must be reachable).

Set it from the **login screen** (server icon, top-right) or **Settings → Server URL**.
You can also bake in a default at build time:

```bash
flutter run --dart-define=FOCUSFLOW_BASE_URL=http://192.168.1.20:3000
```

### Releasing to Google Play

Signed release builds, the first (hand) upload, the service account, the GitHub
secrets, and the tag-driven workflow that uploads to the internal track are all
in [`docs/RELEASE.md`](docs/RELEASE.md), in the order they have to happen. The
privacy policy Play requires is [`docs/PRIVACY.md`](docs/PRIVACY.md).

### Cleartext and TLS

The honest summary: **a bearer token sent over plain `http` is readable by anyone
on the same network.** No setting in this app changes that. Only putting TLS in
front of the backend and using `https://` does.

`android:usesCleartextTraffic="true"` used to allow plain http to *any* host;
it is now a per-build-type network security config — but be clear about what
that governs. Android enforces that config in its own HTTP stack and in
WebView. This app's requests go through Dio on `dart:io` sockets, which Android
does not police and Flutter no longer does either (its Dart-side mirror of the
policy was reverted in Flutter 2.2). Verified on a device: a release build
carrying the strict config still sent the login request and bearer-token
requests over plain http to a host the config forbids. **A release build sends
plain http to whatever server address you set.**

| Build | Config | File |
| --- | --- | --- |
| debug, profile | permissive | `android/app/src/{debug,profile}/res/xml/network_security_config.xml` |
| release | strict (loopback and `10.0.2.2` only) — belt-and-braces for platform components this app does not use, not the control | `android/app/src/main/res/xml/network_security_config.xml` |

**Running a release build against your own `http://` backend** — the normal
self-hosted case — needs no change to any file: enter the address in Settings →
Server URL, or via the server icon on the sign-in screen. The only protection in
transit is `https://` on your server.

Settings → Server URL shows a warning whenever the configured origin is `http`.

Related, and independent of the manifest: the API client does **not** follow
redirects. `/api/v1/*` never legitimately redirects, and following one meant the
app would fetch whatever host the `Location` named and hand its body back as the
backend's answer. (The bearer token does not travel across that hop — dart:io
strips `Authorization` on a cross-host redirect, which `test/api_redirect_test.dart`
measures rather than assumes — so this was response spoofing, not credential
theft.) A proxy that upgrades http to https now surfaces as an error naming the
target, instead of silently working.

## Run

```bash
flutter run                      # on a connected device/emulator
# or build an installable APK:
flutter build apk --release
```

First launch: **Create an account** (or sign in with an existing FocusFlow account —
the mobile and web apps share the same user table).

---

## Architecture

```
lib/
  core/         config, Dio API client (bearer + 401-refresh), token storage,
                constants, theme, date/horizon helpers, JSON coercion
  models/       plain data classes with hand-written fromJson (no codegen)
  data/         repositories: one per resource, thin wrappers over the API client
  providers/    Riverpod: core wiring + StateNotifier controllers per resource
  features/     UI: auth, shell (bottom nav), tasks (+editor, drawer, card),
                habits (+editor), goals (+editor), dashboard, settings.
                The app opens on Today; the bar at the bottom leads to Today,
                Upcoming, Tasks, Habits and More (Goals, Overview, Focus timer,
                Settings).
  widgets/      shared UI (loading/error/empty, soft card, dialogs, server-url dialog)
```

- **State:** `flutter_riverpod` (StateNotifier + Provider/StateProvider/FutureProvider).
  No code generation — everything compiles as-is after `flutter pub get`.
- **Networking:** `dio` with an interceptor that attaches the access token and, on a
  `401`, transparently refreshes once (using the refresh token) and retries; if refresh
  fails it clears tokens and returns you to the login screen.
- **Auth:** email/password → a JWT **access + refresh** pair, stored in
  `flutter_secure_storage` (Android Keystore-backed).
- **Domain logic stays server-side:** habit streaks/rates and goal percentages are
  computed by the backend and returned as `stats` / `progress`, so the app never
  re-implements that (single source of truth).

## Feature coverage

- **Tasks:** smart-list date horizons (Today, Overdue, Next 7 Days, This/Next Month,
  This/Next Year, No Date, All) with live counts; lists (Inbox + custom) & tags in the
  drawer; create/edit with priority, due date, list, goal, tags, reminders, recurrence;
  subtask checklist; complete (recurring tasks roll forward); swipe-to-delete; search;
  sort; show/hide completed.
- **Habits:** daily / specific-days / N-times-per-week; "do it" or "amount" goals; one-tap
  check-in, or an amount typed in; streaks & this-month rate; archive/delete.
- **Goals:** manual / numeric / task-derived progress; ± adjust; achieve/reopen; deadline
  countdown; archive/delete.
- **Dashboard:** task counts, overdue/due-today, completions, focus minutes, active goals.
- **Settings:** account, server URL, sign out.

See [`DECISIONS.md`](DECISIONS.md) for the judgment calls made while building this and
which ones are worth your review.
