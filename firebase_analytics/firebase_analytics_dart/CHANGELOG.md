## Unreleased

- **A stored state that cannot be read keeps the client off** (decided 2026-12-25). The read is tried once more at
  the start. When it fails again, nothing is collected, sent or saved over the unread state, which may hold an
  opt-out, until a later read works or the app sets the user's choice again:
  - `setAnalyticsCollectionEnabled` is that choice. It reads the state again and, when that still fails, writes a new
    state with its value.
  - `setConsent` and `resetAnalyticsData` read the state again and carry on from the stored state when that works.
    Before, either of them, with any argument, turned collection back on over an empty state, sent events and wrote
    over a stored opt-out.
  - When the read still fails, `setConsent` with `analyticsStorage` and `resetAnalyticsData` write a new state with
    the collection switch **off** (the unread switch may have been off; the reset is kept, so the old client id and
    user id do not come back), and `setAnalyticsCollectionEnabled(true)` is needed before anything is collected.
    Any other `setConsent` changes nothing in the store.
  - What the app sets while the state is unread (user id, user properties, default parameters, consents) is applied
    to the stored state when a later read works.
    The consents and the user id are kept as their last values, whatever the number of calls in between. The
    changes of the user properties, and those of the default parameters, are applied in order; after more than 256
    of either while unread, the values of this run replace the stored ones, so nothing the app removed comes back.
  - `appInstanceId` is null while the state is unread, instead of a new id that was never stored: the stored id is
    not known, and analytics storage may be denied in the unread state.
  - `StoreReadFailed` for the state is reported for each read that fails, and its message names the way back. A queue
    that cannot be read while the state was read does not turn collection off, as before.
  - An `AnalyticsStore` of your own must throw from `read`, not answer null, for a value that exists but cannot be
    read: null is a first run, which collects.

## 0.2.0

- `setUserId` takes the id as a named argument, `setUserId(id: ...)`; `setUserId()` clears it (matching FlutterFire).
- Requires firebase_app_dart ^0.3.0.

## 0.1.0

First release: a pure-Dart client of Google Analytics for Firebase over the GA4 Measurement Protocol and gtag.js's
`/g/collect`, for desktop apps, command-line tools and servers. It sends to a GA4 web data stream, with no
automatic events and no device block. See the README for what that leaves out.

- `FirebaseAnalytics` with `logEvent`, `logScreenView` (sent as `page_view`), user id, user properties, default
  parameters, consent (`setConsent` with `ConsentStatus`, `getConsent`), the collection switch,
  `resetAnalyticsData`, `appInstanceId`, `sessionId`, `setAppActive`, `flush` and `close`.
- Validation of names, values and limits before an event is queued; an invalid event throws a
  `FirebaseAnalyticsException` with a typed `kind` (`AnalyticsErrorCode`).
- Sessions and engagement time on every event. Batches of up to 25 events and 128,000 bytes of UTF-8 JSON (Google's
  validation server accepted 128,084 and refused 128,358). Retries with exponential backoff on network errors, 401,
  403, 408, 429 and 5xx; other 4xx drop the batch; events older than 72 hours are dropped.
- Three transports: `AnalyticsTransport.relay(Uri)` (carries the App Check and ID tokens to your own server),
  `AnalyticsTransport.direct(apiSecret:, region:)` (for servers), and the experimental
  `AnalyticsTransport.gtag(measurementId:, region:)` (no secret; an undocumented endpoint, see
  docs/analytics_gtag.md). `AnalyticsTransport` is sealed. Every gtag event carries `ep.origin=firebase` (an event
  with an `origin` parameter of its own keeps that one), and an optional `firebaseInstallationId` provider of
  `AnalyticsTransport.gtag` puts the FID in `_fid` of each request, as the Firebase JavaScript SDK does (a capture of
  12.8.0 and 13.4.0 is in `test/fixtures/gtag_firebase_capture.json`); pass the FID Remote Config fetches with, for
  A/B Testing.
- `AnalyticsStore.memory()` and `FileAnalyticsStore(directory)` (`io.dart`), which answers the same object for the
  same directory. The queue is stored per client id; stored events that do not name the client id of the stored
  state are dropped and reported (`StoredEventsDropped`).
- Settings in one immutable `AnalyticsOptions` (`sessionTimeout`, `collectionEnabledByDefault`, `batchDelay`,
  `maxQueuedEvents`); `AnalyticsDevice` and `AnalyticsUserLocation` are sent only when passed; `setExperimentProperties`
  for the Remote Config A/B hand-off.
- `onWarning` receives a sealed `AnalyticsWarning` (`RequestRejected`, `StoreReadFailed`, `StoreWriteFailed`,
  `QueueOverflow`, `EventNotEncoded`, `EventsHeldForUser`, `IdTokenOfAnotherUser`, `UserUnreadable` and others); a
  `switch` over it needs a case for each.
- One client at a time for an app, a measurement id and a store: a second client's calls throw a
  `FirebaseAnalyticsException` with `AnalyticsErrorCode.clientInUse` (`client-in-use`) until the first is closed.
  Keep one client, or `close()` it before the next one is used. A client that is let go without `close()` gives the
  queue back when it is collected, which can take long, and never while its retries go on.
- Events and user: each queued event records the Firebase user signed in when it was logged
  (`AnalyticsEventUser`, and `user:` of `logEvent` and `logScreenView` for integrations that wait between their
  caller's call and the client's). Over a relay that carries ID tokens, a request holds the events of one user, and
  a request whose token is another user's is not sent (`IdTokenOfAnotherUser`). A provider whose `uid` is null (a
  service account) authenticates no events: its requests carry no `Authorization` header. Uid strings must be
  unique within one store, app name and measurement id.
- `FirebaseAnalytics(app, authProvider: ...)`: whose ID token a relay request carries, instead of `app.authProvider`.
- `close(flush: false)` closes without sending and drops the queued events, from the store too; `close(keepUnsent:
  false)` sends, then drops what a failed request did not deliver. Both fail with `AnalyticsErrorCode.queueNotDropped`
  when the store refuses. Deleting the app closes the client and drops its queue.
- Each stored event names the client id it was logged under and is sent only when that is the client id of the
  stored state; any other is dropped and reported. The label of an event's user is its `uid` string alone.
- `close(flush: false)` answers who owns the queue and drops it in one step, so a next client on the same store
  used right away reads nothing of it. `resetAnalyticsData` cannot reach another isolate, process or store object on
  the same storage, which can bring the earlier client id back. A next client that starts while a close or an app
  delete has a request in the air sends the events of that request a second time.
- `FirebaseAnalytics.test` for the clock, random and HTTP client hooks of tests; `isClosed`.
