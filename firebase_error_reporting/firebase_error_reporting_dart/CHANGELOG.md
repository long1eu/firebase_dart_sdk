## Unreleased

- **A saved state that cannot be read keeps the reporter off** (decided 2026-12-25). Before, a failed load started
  empty with the default (on), and the next save wrote over a saved opt-out.
  - The load is tried once more. When it fails again, nothing is recorded, sent or saved over the unread state, and
    `isCollectionEnabled` is false whatever `collectionEnabledByDefault`, until `setCollectionEnabled` is called.
    That call reads once more (a state that can be read then keeps its user and queue) and saves the choice.
  - Calls of `setCollectionEnabled` made while that read runs share it, and the last one is the one applied and
    saved, whatever the store answers first; the saved queue is read back once. `recordError`, `setUser`, `flush`
    and `close` follow the calls made before them, as with a state that was read: an error recorded after
    `setCollectionEnabled(true)` is kept, one recorded after `setCollectionEnabled(false)` is not.
  - A reporter closed before that read answers (the app was deleted, or `close` timed out) is not turned on and
    saves no queue, so it cannot write over what a newer reporter saved on the same store; turning it off is still
    saved. `setCollectionEnabled(true)` on a closed reporter whose state was never read does nothing.
  - One diagnostic, `ReporterDiagnosticKind.stateNotRead`, says so and names `setCollectionEnabled`.
  - A saved `collectionEnabled` that is not a boolean is no longer read as "never set":
    `ErrorReportingState.fromJson` throws a `FormatException` for it, so the reporter stays off. Queued events or a
    user that cannot be decoded are still left out without turning collection off.
  - `FileErrorReportingStore.load` no longer asks `existsSync`, which answers false for a file that is there and
    cannot be reached: only a path the system reports as not found is a first run, which starts with the default.
    A file that cannot be opened, read or decoded, or is larger than `maxFileBytes`, makes the load throw.
  - A store of your own must throw from `load`, not answer `ErrorReportingState.empty`, for a state it could not
    read. In a browser that refuses `localStorage`, `ErrorReportingStore.localStorage` throws, so the reporter is off
    there until `setCollectionEnabled` is called in each run.

## 0.1.6

- Fixed: through a relay, a report that was still queued when another user signed in (the send delay, an outage, a
  restart with a store) went with the new user's ID token, so a relay that sets the user from the verified token
  filed it under the wrong user. The reporter now keeps, with each queued report, the `uid` of the app's auth
  provider when the error was recorded, and the relay transport adds the ID token only when the provider answers
  that `uid` right before and right after it gives the token. Otherwise the report goes without `Authorization`:
  after a sign-out or a change of user, for a report recorded while nobody was signed in, and for a provider whose
  `uid` is null.
- The stored JSON of an event has a new optional field, `authUid` (never part of an `ErrorEvent` or of the body
  sent; not written with the direct and structured-log transports). A store written by an older version is read as
  before; its queued reports carry no `uid`, go without an ID token, and are dropped when a relay that requires
  sign-in answers them with 401 or 403.
- Known limit: an error recorded at start-up, before the auth provider has restored its session, is recorded for
  nobody (the provider's `uid` is null, and `AuthTokenProvider` cannot tell "nobody" from "not known yet", nor a
  restored session from a new sign-in). It goes without an ID token, and a relay that requires sign-in makes the
  reporter drop it; before this version it went with the token of whoever was signed in when it was sent.
- Through a relay, a 401 or 403 for a report sent without an ID token because its user is not the one signed in
  drops that report, instead of pausing the queue for five minutes a try, so it does not hold up the reports behind
  it. Every other 401 or 403 pauses the queue as before.
- The relay sends no ID token with a `TransportContext` a program makes itself: only with the one the reporter
  gives a transport.
- README: "The user of a report sent through a relay".

## 0.1.5

- No change in the API: the relay transport reads the `IdTokenResult` of `firebase_app_dart` 0.3.0 (was
  `GetTokenResult`).
- Requires firebase_app_dart ^0.3.0.

## 0.1.4

- Accepts `firebase_auth_providers_dart` 0.5.x (`^0.5.0`); 0.4.x is no longer allowed.

## 0.1.3

- README: the status line no longer names a version; the CHANGELOG lists what each version changed.

## 0.1.2

- README: the status line names the current version. No code change.

## 0.1.1

- The app's `FirebaseOptions.apiKeyHeaders` (an API key limited to an Android or Apple app) are sent with the API key
  by `directWithApiKey` when its key is the app's. The answer
  of a refused event is not shown then: it may name the app. Nothing is sent by a browser build.
- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.3`.
- Docs: an app in users' hands reports with `directWithApiKey` and the API key of its Firebase options.

## 0.1.0

- First version: a pure-Dart reporter of Dart errors to Google Cloud Error Reporting, for the project of a Firebase
  app. It is not Crashlytics: Dart errors only, no native crashes, no crash-free users.
- `ErrorReporter`: `runGuarded`, `recordError`, `recordErrorText`, `watchIsolate`, `beforeSend`, collection on and off,
  a rate limit for similar errors, and a queue that a store keeps across restarts.
- Transports: `relay` (an app in users' hands, through a server of yours that checks App Check and the user),
  `structuredLog` (Cloud Run, Cloud Run functions, GKE, App Engine), `directWithCredentials` and `directWithApiKey`.
- URLs are sent without query, fragment and user info, the answer of a refused event is redacted, and a token goes to
  `https` or loopback only.
- A reporter closes itself when its `firebase_app_dart` app is deleted, and saves what was not sent.
