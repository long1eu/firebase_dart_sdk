## Unreleased

- **Events that an earlier version had queued and not yet sent are dropped at the first run after the upgrade**
  (`StoredEventsDropped` to `onWarning`): a stored event is sent only when it names the client id of the stored
  state, and those of an earlier version name none. See the changelog of `firebase_analytics_dart`.
- **Breaking: a `firebase_analytics_dart` client of your own on the same app and store as this package's.** Only one
  client at a time reads and writes a stored queue. While yours is in use, the calls of `FirebaseAnalytics.instance`
  throw a `FirebaseException` with the plugin `firebase_analytics` and the code `client-in-use`; while this
  package's is in use, yours throws `client-in-use`, and its `close(flush: false)` fails with `queue-not-dropped`
  and drops nothing. Close yours, or give it another store. This package keeps one client per app and closes it
  itself, so an app that uses only `FirebaseAnalytics.instance` sees no difference.
- A program's own `FileAnalyticsStore` on the directory of the default store is another store object: the two
  clients are not kept apart and lose each other's events (never under another user's token or client id).
- `tokenProviderFor` is called once for each FlutterFire app, and again only for an app created again under the
  name. The user of an event and the token of its request come from that one provider
  (`AnalyticsEventUser.of`, in place of the `signedIn` of the first draft of this change).
- A stored event's user is its `uid` string: with Identity Platform tenants or a provider that is not this
  project's Firebase Auth, two accounts with the same uid string are one user to the queue.
- `useDartCore: true` no longer replaces a `firebase_core` implementation that is already in place: like the
  default, it installs the pure-Dart core only over the method-channel one. Before, it replaced any core but this
  package's own, so with two adapters of this repository in one app (Firestore and Storage, say) the second
  `use(useDartCore: true)` dropped the first one's core and the apps made on it. Every FlutterFire adapter of this
  repository now follows the same rule: the first to install a core keeps it, and all of them see the same apps.
- **Breaking: a relay request carries the user's ID token only with `tokenProviderFor`.** The provider it returns
  now goes to this package's client and is no longer put on the shared `firebase_app_dart` app, and the client no
  longer reads the provider of that app. Before, the ID token of whatever provider another platform package had
  installed went to the relay, also when `configure` was given no `tokenProviderFor`; with the signed-in user as
  the default of the Firestore, Storage and Realtime Database packages that would have been every app. A
  `tokenProviderFor` that returns null throws a `StateError`. Needs the `firebase_analytics_dart` that has
  `authProvider`.
- Docs and example: an app in users' hands uses `AnalyticsTransport.gtag` (still experimental: an undocumented endpoint), and `relay` is for who wants App Check or sign-in in front.
- **Security: an event belongs to the user signed in when the app called.** `logEvent`, `logScreenView` and the calls made of them read the user before their first await, also while a client is closing; before, an event that waited (up to the 30 seconds of a flush) went out for whoever was signed in by then. The parameters are taken as they were at the call too. A call that waits when its FlutterFire app is deleted and created again fails with `no-app` and is not done for the new app, and calls that wait keep their order (a `setUserId` no longer overtakes an event made before it).
- **Breaking: a token provider whose `uid` is null (`OAuthTokenProvider`, a service account) no longer authenticates events**: see the changelog of `firebase_analytics_dart`. A relay with `REQUIRE_USER=true`, or on Cloud Run for authenticated callers only, refuses them.
- **Security: the delete of a FlutterFire app also removes a queue that `setSessionTimeoutDuration` left in the store**, while it closes the client or after it did. A queue of an earlier run for which no call of this run made a client stays.
- After a sign-in with `firebase_auth`, the token provider of the bridge answers the user before until the plugin's event arrives: an event logged in that gap is recorded for the user before. Await `waitForCurrentUser()` first.
- The warning `IdTokenOfAnotherUser` of `firebase_analytics_dart` is exported.
- The warnings `EventsHeldForUser` and `UserUnreadable` of `firebase_analytics_dart` are exported. Events of another user that the Dart client holds (#349) are dropped from the store with the rest of the queue when the FlutterFire app is deleted or another app takes its name, also when the client had already closed with its `firebase_app_dart` app.
- **Security: the delete of a FlutterFire app removes the saved queue.** `firebase_analytics_dart` read the keys of the store from the deleted `firebase_app_dart` app, which throws, so a queue that was saved (a second after an event) stayed and went out for the next app of the name. When the store refuses the removal, the next client does not read the old events and removes them later; analytics stays usable.
- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.3`, the version this package is developed and tested with.
- **Security: a FlutterFire app created again under a name no longer inherits the token provider of the app deleted before it.** A `firebase_app_dart` app, its token and App Check providers and the clients on it now serve only the FlutterFire app they were made for. Before, a first event while `FirebaseApp.delete()` of its app ran (or a use by another platform package of this repository in that time) left a `firebase_app_dart` app, or a provider on an app set up from outside, that the next app of the name went on using: its requests could carry the ID token of the earlier app's user. Now the app this package creates carries the FlutterFire app as its `host`, and so does a provider it installs on an app it finds (`firebase_app_dart` 0.2.4). The first call for an app created again deletes an app that outlived its host, which closes the clients on it, and creates a new one; it removes a provider that outlived its host; and it asks `tokenProviderFor` and `appCheckProviderFor` for the new app. When a factory throws, the app created for that call is deleted and the next call asks the factories again.
- The client is used only for the FlutterFire app it was created for. When that app was deleted, also when the client was created while the delete ran, the next call closes it and creates a new one for the app that holds the name now; calls that arrive meanwhile wait for the close and share the new client. An app created again with other options is refused with a `StateError` in that case too (before, a client created while the delete ran served it). Deleting the FlutterFire app closes the client also when its `firebase_app_dart` app was set up from outside and is kept.
- Deleting a `firebase_app_dart` app that outlived its FlutterFire app closes, once, the clients that other packages still have on it; the platform packages of this repository create new ones at their next use. `cloud_firestore_dart` has one instance per app and database, so terminating it ends the listeners of everybody who holds that instance.
- Limits of the above. Code that reads the `firebase_app_dart` app directly (not through a platform package of this repository), between the end of a delete and the first call of any of these packages for the app created again, still gets the earlier app, or the provider installed while the delete ran: nothing runs at the end of a delete for a service that `firebase_core` has forgotten. And the `firebase_app_dart` app of the default FlutterFire app outside the web has no host, and the providers installed for it have none: `delete()` of that app always fails, so its app is never replaced and nothing is taken back from it. It keeps its providers after such a delete; one that the delete disposed (that of `firebase_auth`) gives no token from then on, so its requests fail closed instead of going as another user. A `firebase_app_dart` app set up from outside (without a host) is not deleted either: the first call for the app created again removes the provider installed while the delete ran and installs one made for the new app, which a client of the earlier app still held on that app may read. `FirebaseApp.delete()` awaits the closing of the clients made for the app, so a flush that hangs delays it. `tokenProviderFor` and `appCheckProviderFor` must return a live provider made for the app they are given, not one kept from an earlier app of the name.
- The client of an earlier FlutterFire app that the next call replaces is closed without sending: its queued events are dropped, from the store too (kept there, the new client would send them), as they would go with the providers its `firebase_app_dart` app has now, which may answer for the new app's user. The delete of the FlutterFire app still sends the queue before it closes the client; what that send does not deliver is dropped, from the store too, instead of being kept for the next app of the name, which may have another user. (With `appCheckProviderFor`, on a `firebase_app_dart` app set up from outside: the App Check provider this package installed there is taken back when the delete starts, so on such an app nothing is sent and the queue is dropped. The token provider is the client's own and is not installed on the app.)
- A client of an earlier FlutterFire app of the name that is still held (`FirebaseAnalyticsDart.clientFor`) on a `firebase_app_dart` app that is kept sends nothing once the token or App Check provider of that app, or its host, is not the one the client was made with: another package's first call for the app created again installs a provider made for the new app there, and the client reads the provider at each request. Its requests fail and its events stay queued. While the FlutterFire app of the client exists, a provider installed since is used.
- Deleting a FlutterFire app deletes the `firebase_app_dart` app that this package created for it, on every platform, as the Firestore platform package does: the client closes, and an app created again under the same name gets a new client on a new `firebase_app_dart` app with the providers of `tokenProviderFor` and `appCheckProviderFor` asked again. An app that another package set up is not deleted, and neither is that of the default app outside the web. The first call after the FlutterFire app was deleted throws `firebase_core`'s `no-app` and creates nothing; before, it created a `firebase_app_dart` app for the deleted app. When the FlutterFire app was created again with other options, the earlier `FirebaseApp` object throws a `StateError` instead of getting an app with the old options. An existing `firebase_app_dart` app without a token provider gets the one of `tokenProviderFor`; before, relay requests on it went without a user.
- While `FirebaseApp.delete()` runs, a call that needs the `firebase_app_dart` app throws `firebase_core`'s `no-app`, as it does once the delete is done, and creates nothing: `firebase_core` has disposed the services of the app by then, and an app created in that time would not be deleted with the FlutterFire app. Two limits: a package's first call for the app that comes while the delete runs still creates one when there is none of the name (the first call for a FlutterFire app created again under the name deletes it, see above); and after a delete of another app than the default one failed, the calls throw `no-app` until a delete succeeds.
- A call that was not awaited before `setSessionTimeoutDuration` goes to the new client. The Dart client now refuses a call made once `close()` is called with a `StateError`, so such a call (`setUserId`, `setConsent`, `setUserProperty`, `setDefaultEventParameters`, `setAnalyticsCollectionEnabled` and the others) would otherwise fail when it reached the closed client. Behaviour stays as before: it succeeds.
- The Dart client now closes when its `firebase_app_dart` app is deleted. When another package of this repository deleted that shared app and the FlutterFire app still exists, the next call creates a new client with a new `firebase_app_dart` app. When the FlutterFire app was deleted too, the call throws `firebase_core`'s `no-app` exception, as FlutterFire does, and creates nothing. A call that finds a closed client three times in a row throws a `FirebaseException` with the code `unavailable` instead of a `StateError`.
- `dartAppFor` finds the `firebase_app_dart` app of a FlutterFire app whose name has leading or trailing white space, which `firebase_app_dart` keeps without it; before, the second call for that app threw a `DuplicateAppException`.

### Breaking (unreleased API)

The package has never been published (`publish_to: none`).

- `FirebaseAnalyticsDart.configure` and `DartAnalyticsConfig` take the client's `options:` (an `AnalyticsOptions`: `sessionTimeout`, `collectionEnabledByDefault`, `batchDelay`, `maxQueuedEvents`) instead of four separate arguments, and no longer take `region:`. Migration: `configure(sessionTimeout: x)` becomes `configure(options: AnalyticsOptions(sessionTimeout: x))`; for the EU endpoint use `AnalyticsTransport.direct(apiSecret: ..., region: AnalyticsRegion.eu)`.
- `onWarning` receives an `AnalyticsWarning` instead of a `String`. The package re-exports `AnalyticsOptions`, `AnalyticsWarning` and its subclasses, and `DeviceCategory`.

## 0.1.0-dev.1

Not released.

- First version: an implementation of `FirebaseAnalyticsPlatform` (the platform interface of the official
  `firebase_analytics` plugin) on top of `firebase_analytics_dart`, so that an app keeps the official API on Windows
  and Linux, where `firebase_analytics` has no implementation.
- Registers itself on Windows and Linux; `FirebaseAnalyticsDart.configure()` sets the transport, the measurement id,
  the store and the HTTP client, and selects the package on any other platform. Under `flutter test` the registration
  leaves `firebase_core` alone.
- A small pure-Dart `firebase_core` implementation, installed on Linux only while `firebase_core` has no other one.
- One client per FlutterFire app, created on first use, with one store per isolate by default (a `FileAnalyticsStore`
  in `firebase_dart_analytics` under the application support directory on the VM, memory on the web).
- Every method of the platform interface is mapped as `docs/analytics_parity.md` lists it. `logScreenView` is sent as
  `page_view`; `setSessionTimeoutDuration` works before the first event and throws a `StateError` after it;
  `logTransaction` and `initiateOnDeviceConversionMeasurement` throw `UnimplementedError`; `ad_impression` and
  `in_app_purchase` are refused with `reserved-name`.
- The rules of the client surface as `FirebaseException`s of `firebase_core` with the plugin `firebase_analytics` and
  the client's code.
- `AppLifecycleListener` tells the client when the app is in use, from the first call after the binding exists.
