## Unreleased

- **Security: `close(flush: false)` no longer reports a drop that did not happen.** With a call still pending on
  the client (a `logEvent`, `sessionId` or `setUserId` that was not awaited), a `close(flush: false)` that was not
  awaited and a next client on the same store used right away, the close completed normally while the next client
  read the stored queue and sent the events that were to be dropped (under their own client id and with their own
  user's token). The close now answers who owns the queue and drops it in one step, so the next client reads
  nothing of it. `close(keepUnsent: false)` is as before: when the next client takes the queue while the close
  still sends, the close fails with `queue-not-dropped`.
- Docs: `resetAnalyticsData` states its limit (another isolate, process or store object on the same storage can
  bring the earlier client id back); `close`, the README and the guide say that a next client that starts while a
  close or an app delete has a request in the air sends the events of that request a second time;
  `client-in-use` is in the table of `FirebaseAnalyticsException`.
- **gtag transport: the parameters the Firebase JavaScript SDK adds.** Every event now carries `ep.origin=firebase`
  (an event with an `origin` parameter of its own keeps that one), and `AnalyticsTransport.gtag` takes an optional
  `firebaseInstallationId` provider whose FID goes as `_fid` with each request, as the JavaScript SDK sends its
  `firebase_id`. A capture of the JavaScript SDK 12.8.0 and 13.4.0 for a user in a Remote Config experiment shows
  both (docs/analytics_gtag.md, section 3, and `test/fixtures/gtag_firebase_capture.json`); they are what the
  client lacked next to it for A/B Testing. Pass the FID Remote Config fetches with.
- **Breaking: one client at a time for an app, a measurement id and a store.** The first client that is used
  owns the stored queue and state, and is never dispossessed while it is in use. A second client for the same app,
  measurement id and store object reads and writes nothing: its calls throw a `FirebaseAnalyticsException` with
  the new code `AnalyticsErrorCode.clientInUse` (`client-in-use`), `flush` and `setAppActive` do nothing, and
  `close(flush: false)` and `close(keepUnsent: false)` fail with `queueNotDropped`. Each call asks again, so it
  works once the first is closed (or its app deleted). Which of two wins is decided by the first call, not by the
  constructor. **Code that makes a client per call, or whose construction runs again (a hot reload, a rebuilt
  widget), now gets `client-in-use` on the second client**: keep one client, or `close()` it before the next one is
  used. Before, the second client took the queue from the first, which then lost what it logged, and a
  `resetAnalyticsData`, an opt-out or a denial of consent on one could be written over by the other.
- A client that is let go without `close()` gives the queue back when it is collected. That is a way out of a
  lock-out, not a replacement for `close()`: collection has no deadline, and a client is not collected while
  something of its own is pending. With an event waiting for the default batch delay and a working endpoint, the
  next client was let in after about 6.6 seconds; while a request is in the air, not before its answer; **with an
  endpoint that fails (503, no network) never, as the retries go on**. A client that was collected is not closed
  when its app is deleted, so the drop of the stored queue at delete does not happen for it; the events still go
  only for their own user and client id. The app no longer keeps its clients alive: hold the client you use.
- **Stored events of an earlier version are dropped at the first run after the upgrade.** Each stored event now
  names the client id it was logged under, and is sent only when that is the client id of the stored state. Every
  other stored event is dropped, removed from the store and reported (`StoredEventsDropped`): an event without the
  label, which is every event that an earlier version had queued and not yet sent (a batch delay's worth on a
  device that is online; up to the queue limit after a long time offline), the whole queue under the earlier key
  `queue`, an event of another client id, and every event when the state is gone. The same happens after a
  downgrade and an upgrade. Nobody can say under which client id those events were logged; before, events from
  before a `resetAnalyticsData` could go out under the new id when another writer put them back.
- **`FileAnalyticsStore(directory)` answers the same object for the same directory**, whatever the spelling of the
  path (a trailing separator, `.` and `..`, a link), so that two clients on one directory in an isolate know of each
  other. A relative path is taken from the current directory when the store is made, and `directory` is absolute.
  Use a directory from one process and one isolate at a time: two that share it are not kept apart, lose events
  and can undo each other's reset (never under another user's token or another client id). Two spellings that
  differ only in case, before the directory exists on a volume that ignores case, and a link pointed elsewhere
  later, still give two objects.
- **What a client was asked before `close()` is stored before the next client reads.** A
  `setAnalyticsCollectionEnabled(false)`, `setConsent` or `resetAnalyticsData()` that was not awaited before
  `close()` (or before the delete of the app) completed, but the next client could read the state from before it
  and collect, or keep the old client id. The next client now waits for those calls.
- `setDefaultEventParameters` reads the keys to remove when it is called, like the values: a map changed before the
  call came to its turn no longer changes what is removed.
- The label of an event's user is the `uid` string and nothing else, so **uid strings must be unique within one
  store, app name and measurement id**. They are for the users of one Firebase project. With Identity Platform
  tenants (uids are unique per tenant only), or a provider that is not this project's Firebase Auth, two accounts
  can have the same uid string, and then the stored events of one go with the token of the other.
- `FirebaseAnalytics(app, authProvider: ...)`: whose ID token a relay request carries, instead of `app.authProvider`
  (still the default). For host bindings that share the app with other products. The user of an event is read
  from the same provider as the token of its request.
- Docs and example: an app in users' hands uses `AnalyticsTransport.gtag` (still experimental: an undocumented endpoint), a server `direct`, and
  `relay` is for who wants App Check or sign-in in front.
- **Security: the events of one user never go with another user's ID token (#349).** Each queued event records the
  Firebase user signed in when it was logged (the `uid` of the client's provider, or nobody), in the store too. Over a relay
  that carries ID tokens, a request holds the events of one user. Those of nobody go without an `Authorization`
  header, also while a user is signed in (App Check still goes); those of another user than the one signed in wait,
  across restarts, until that user signs in again or they are 72 hours old. A request whose token turns out to be
  another user's is not sent (`IdTokenOfAnotherUser`). Other transports carry no ID token and send everything as
  before. The user is read when `logEvent` or `logScreenView` is called, so an event that is not awaited before a
  sign-in stays its caller's. It is what the provider answers then: after a sign-in with FlutterFire Auth, whose
  bridge answers the user before until its event arrives, await `waitForCurrentUser()` before logging.
- **Breaking: a provider whose `uid` is null no longer authenticates events.** That is every provider without users:
  a service account, `OAuthTokenProvider`. Its requests carry no `Authorization` header. A relay behind Cloud Run
  that allows authenticated callers only (IAM), or with `REQUIRE_USER=true`, answers 401 or 403 to all of them: the
  events stay queued and are dropped when they are 72 hours old. There is no way to opt in yet. Use a relay that
  takes anonymous requests (App Check still goes), or `AnalyticsTransport.direct` on a server.
- A request token must be of the provider's user both just before it is asked for and at once after it came. A user
  who comes and goes inside the provider's own `getAccessToken` shows only in a token that names its user (the `sub`
  of a Firebase ID token), not in an opaque one.
- **One user's events no longer hold back another's.** Users whose token is refused, or is not theirs, are retried
  each with their own backoff. A refused request of one user next to a delivered one of another stopped the retries
  (`SendingStopped(ArgumentError)`); it no longer does.
- **A client that is over does not touch the queue and the state of the client after it.** The stored queue belongs
  to the client that read it last, and only that one writes or drops it; a client that takes over (from one that is
  closed or closing, never from one in use) waits for the calls made on that one before its close, and for a write
  on its way. A client that read nothing does not read the store when it is closed while another is in use or was
  created later.
- A request body stays below 128,000 bytes of UTF-8 JSON instead of 130,000: Google's validation server accepted
  128,084 bytes and refused 128,358. An event larger than that is refused by `logEvent`, and one already queued is
  dropped with `StoredEventTooLarge`; the others go on. The gtag transport has the same cap, not measured there.
- Added `AnalyticsEventUser` and `user:` of `logEvent` and `logScreenView`, for integrations that wait between their
  caller's call and the client's. `AnalyticsEventUser.of(provider)` reads the label from the provider the client
  was given (in place of the `signedIn(app)` of the first draft of this change, which read the app's).
- Limit: a drop that the store refused is known to the clients on that store object in that process only. Another
  store object on the same directory, or a restart, reads the events again; they still go for their own user alone.
- The queue is stored under `queue2` instead of `queue`, so that an earlier version does not send these events with
  whichever user is signed in. A queue of an earlier version is not sent: it is dropped and its key removed (above).
- Added the warnings `EventsHeldForUser`, `IdTokenOfAnotherUser` (the ID token is not of the user the provider names) and `UserUnreadable` (the provider's `uid` throws: events go without an ID
  token). A `switch` over the sealed `AnalyticsWarning` needs a case for each.
- A relay's 401 or 403 no longer holds back the events of the other users (nobody among them) in the same pass.
- **Security: the drop of the queue when the app is deleted reaches the store.** The store's keys and a relay's
  headers were read from the deleted app, which throws: the queue was neither sent nor removed, and the next client
  on the store sent it. Both are now read when the client is created. The client of an app that outlived its host (`FirebaseApp.outlivedHost`) drops its queue then.
  `close(flush: false)` and `close(keepUnsent: false)` drop the stored queue also when the client already closed by
  itself, and when the stored state or queue could not be read. They fail with
  `AnalyticsErrorCode.queueNotDropped` when the store refuses; called again, they retry. Until the store has taken
  the drop, no client on that store object in the process reads the old events, and the next one removes them.
- Added `close(flush: false)`: closes without sending. The queued events are dropped, from the store too, so that
  the next instance on that store does not send them, and a request whose tokens are being read does not leave; the
  rest of the state is saved. For a caller that knows the events no longer belong to the user the app's providers
  now answer for. `close()` still sends the queue first.
- Added `close(keepUnsent: false)`: sends the queue as `close()` does, then drops what a failed request did not
  deliver, from the store too, instead of keeping it for the next instance on that store.
- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.3`, the version this package is developed and
  tested with.
- The loopback rule of a relay over http and of the tokens is the transport's: `127.x.y.z` with each part at most
  255 and without a leading zero, `localhost`, and `::1` in any spelling. `127.999.1.1` is no longer loopback.
- Added `AnalyticsErrorCode` and `FirebaseAnalyticsException.errorCode`, the typed form of `code`.
- `errorCode` and `kind` are new members of `FirebaseAnalyticsException`; a class that implements it must add them.
- Added `FirebaseAnalytics.test` for the clock and random hooks (and the HTTP client). `httpClient` stays supported on the main constructor (a proxy or custom TLS).
- Added `copyWith` to `AnalyticsDevice` and `AnalyticsUserLocation`.
- Added the experimental `AnalyticsTransport.gtag(measurementId:, region:)` and `GtagTransport`: events go to
  gtag.js's undocumented `/g/collect` without an API secret (docs/analytics_gtag.md). `AnalyticsTransport` is
  sealed, so a `switch` over it needs a `GtagTransport` case. The state now counts sessions, and a queued event
  keeps where it stands in its session; both are read back from stores written by earlier versions.
- The gtag transport sends `gcd` and `dma_cps`, so a denied `ad_user_data` reaches Google; an event queued before
  `ad_storage` was kept is sent with the `ad_storage` in force now; `seg` follows an approximation of the
  engaged-session rule of Google Analytics 4, kept across runs; `purchase` carries `_c=1`; an event whose query
  would pass 8,000 bytes goes in the body. A stored event whose session facts or `ad_storage` cannot be read is
  sent with them unknown instead of being dropped.
- Added the warning `EventNotEncoded`. Over the gtag transport, an event the encoder cannot encode is dropped with
  it (its name and the error type only), and the rest of its batch is sent, instead of the batch being retried
  until it expired and holding back every later event. The 130,000-byte cap of a gtag request is checked on the
  body as sent, after percent-encoding, which can split a batch into more requests; an event too large for a
  request of its own once encoded is dropped with `StoredEventTooLarge`. The first event of a new session counts
  towards `seg` the engagement since the app last started or became active, when that came after the previous
  event, so a resumed session is no longer undercounted. `AnalyticsWarning` is sealed: a `switch` over it needs
  an `EventNotEncoded` case.

### Breaking (unreleased API)

The package has never been published (`publish_to: none`), so these change the API without a deprecation period.

- `FirebaseAnalyticsException` takes a `kind` (an `AnalyticsErrorCode`) instead of a `code` string, and `code` is derived from it; `errorCode` is the same value. The constructor is no longer public: only the package creates them. Migration: branch on `e.kind` instead of `e.code`; code that built one, for example a test double, throws its own exception instead.
- `setConsent` takes `ConsentStatus` (`granted` or `denied`) instead of `bool`, and `getConsent()` reads the `ConsentState` back. Migration: `setConsent(analyticsStorage: false)` becomes `setConsent(analyticsStorage: ConsentStatus.denied)`.
- `region` moved from the `FirebaseAnalytics` constructor to `AnalyticsTransport.direct(apiSecret:, region:)`, and `DirectTransport.region` reads it. Migration: pass `region:` to `AnalyticsTransport.direct`; a relay never had a use for it.
- `sessionTimeout`, `collectionEnabledByDefault`, `batchDelay` and `maxQueuedEvents` moved into one immutable `AnalyticsOptions` passed as `options:`, and the matching fields of `FirebaseAnalytics` are now `analytics.options`. Migration: `FirebaseAnalytics(app, sessionTimeout: x)` becomes `FirebaseAnalytics(app, options: AnalyticsOptions(sessionTimeout: x))`.
- `onWarning` receives an `AnalyticsWarning`, a sealed type with one subclass per case (`RequestRejected`, `StoreReadFailed`, `StoreWriteFailed`, `QueueOverflow` and others), instead of a `String`. `warning.message` is the text, and `warning.toString()` the text with the `Analytics: ` prefix the client used to add. Adding a warning type is a breaking change and ships only in a major release. The sender (`AnalyticsSender`, `SendOutcome`) moved to `sender.dart`, a part of `transport.dart`, so the API secret of `DirectTransport` stays private to that library; neither was exported.
- `AnalyticsLimits` keeps only what a caller checks values against: `maxParametersPerEvent` is now 23 (the parameters of the caller, default parameters included; it was 25, counting the two the client adds, which the `logEvent` doc already gave as 23), and `maxEventsPerRequest`, `maxBodyBytes`, `maxEventAge` and `maxCustomItemParameters` are no longer public. Migration: none for `maxUserProperties` and the length limits.
- `AnalyticsDevice.category` is a `DeviceCategory` (`desktop`, `tablet`, `mobile`, `smartTv`) instead of a `String`, and `AnalyticsDevice.merge` is gone. Migration: `AnalyticsDevice(category: 'desktop')` becomes `AnalyticsDevice(category: DeviceCategory.desktop)`; `a.merge(b)` becomes `a.copyWith(model: b.model, ...)`.
- The deprecated `clock` and `random` parameters of the main `FirebaseAnalytics` constructor are removed. Migration: use `FirebaseAnalytics.test(...)` in tests.
- A missing `measurementId` (none given and none in `app.options`) throws `ArgumentError.notNull`; it no longer goes through an empty string.
- `FirebaseAnalytics.isClosed` reports whether `close()` was called. A second `close()` returns the future of the first instead of a new one, and a call made while `close()` is still sending throws a `StateError`, as a call after it did; calls made before `close()` still complete. Migration: await the calls you need before `close()`, or check `isClosed`. `flush` and `setAppActive` do nothing once `close()` was called, also while it is still sending: they do not throw.
- Deleting the app closes the instance, as the other clients do, and `isClosed` is true once the app is deleted, also before its `onDeleteApp` event; a call made then throws a `StateError` and starts the close (which sends what is queued). Migration: create a new `FirebaseAnalytics` for a new app.

## 0.1.0-dev.1

Not released.

- The client core: `FirebaseAnalytics` with `logEvent`, `logScreenView` (as `page_view`), user id, user
  properties, default parameters, consent, the collection switch, `resetAnalyticsData`, `appInstanceId`,
  `sessionId`, `setAppActive`, `flush` and `close`.
- Validation of names, values and limits of the GA4 Measurement Protocol before an event is queued.
- Sessions and engagement time on every event; batches of up to 25 events and 130,000 bytes; retries with
  exponential backoff on network errors, 401, 403, 408, 429 and 5xx (any other 4xx drops the batch);
  events older than 72 hours dropped.
- Two transports: a relay that carries the App Check and ID tokens, and a direct one with the API secret.
- `AnalyticsStore.memory()` and `FileAnalyticsStore` (`io.dart`).
- `setExperimentProperties`, for integrations: the `firebase_exp_<id>` user properties of Remote Config's
  A/B testing hand-off, outside the rules of `setUserProperty`. Whether a web stream keeps them is not
  verified yet.
- `AnalyticsDevice` and `AnalyticsUserLocation`, sent only when passed to the constructor.
