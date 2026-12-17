## Unreleased

- Security: two FlutterFire apps whose names differ only in leading or trailing white space ("x" and " x") are
  refused with a `StateError` while both exist (#485). `firebase_app_dart` keeps a name without that white space, so
  the two shared one `firebase_app_dart` app, and the second to be used ran on the token providers of the first:
  its events went with the App Check provider of the first app (this package installs no user).

## 0.1.1

- No change in the API: `setUserId` passes the id to the named `setUserId(id:)` of `firebase_analytics_dart` 0.2.0.
- Requires firebase_analytics_dart ^0.2.0 and firebase_app_dart ^0.3.0.

## 0.1.0

First release: the official `firebase_analytics` API on Windows and Linux, where `firebase_analytics` has no
implementation, on top of `firebase_analytics_dart`.

- An implementation of `FirebaseAnalyticsPlatform` (the platform interface of the official `firebase_analytics`
  plugin). It registers itself on Windows and Linux; `FirebaseAnalyticsDart.configure()` sets the transport, the
  measurement id, the store, the client's `options:` (`AnalyticsOptions`) and the HTTP client, and selects the
  package on any other platform. Under `flutter test` the registration leaves `firebase_core` alone.
- A small pure-Dart `firebase_core` implementation, installed on Linux only while `firebase_core` has no other one.
  `useDartCore: true` installs the pure-Dart core only over the method-channel one, so the first adapter of this
  repository to install a core keeps it and all of them see the same apps.
- One client per FlutterFire app, created on first use, with one store per isolate by default (a
  `FileAnalyticsStore` in `firebase_dart_analytics` under the application support directory on the VM, memory on
  the web). `AppLifecycleListener` tells the client when the app is in use.
- Every method of the platform interface is mapped as `docs/analytics_parity.md` lists it. `logScreenView` is sent
  as `page_view`; `setSessionTimeoutDuration` works before the first event and throws a `StateError` after it;
  `logTransaction` and `initiateOnDeviceConversionMeasurement` throw `UnimplementedError`; `ad_impression` and
  `in_app_purchase` are refused with `reserved-name`. The rules of the client surface as `FirebaseException`s of
  `firebase_core` with the plugin `firebase_analytics` and the client's code.
- `onWarning` receives an `AnalyticsWarning`; the package re-exports `AnalyticsOptions`, `AnalyticsWarning` and its
  subclasses, and `DeviceCategory`.
- A relay request carries the user's ID token only with `tokenProviderFor`, which is called once for each
  FlutterFire app, and again only for an app created again under the name. The provider goes to this package's
  client and is not put on the shared `firebase_app_dart` app. A `tokenProviderFor` that returns null throws a
  `StateError`. The user of an event and the token of its request come from that one provider
  (`AnalyticsEventUser.of`). A stored event's user is its `uid` string.
- A FlutterFire app deleted and created again under a name does not inherit the token provider of the earlier one:
  the `firebase_app_dart` app this package creates carries the FlutterFire app as its host, is deleted with it, and
  the next first call creates a new client and asks `tokenProviderFor` and `appCheckProviderFor` again. The client
  of an earlier app that the next call replaces is closed without sending, its queued events dropped from the store
  too. The Dart client closing when its `firebase_app_dart` app is deleted is handled the same way; a call that
  finds a closed client three times in a row throws a `FirebaseException` with the code `unavailable`.
  `tokenProviderFor` and `appCheckProviderFor` must return a live provider made for the app they are given. Limits:
  code that reads the `firebase_app_dart` app directly between the end of a delete and the first call of a package
  for the app created again still gets the earlier app; the default app outside the web has no host and is never
  replaced.
- Only one `firebase_analytics_dart` client at a time reads and writes a stored queue. While a client of your own
  on the same app and store is in use, the calls of `FirebaseAnalytics.instance` throw a `FirebaseException` with
  the code `client-in-use`, and the other way round; close yours, or give it another store. A program's own
  `FileAnalyticsStore` on the directory of the default store is another store object: the two clients lose each
  other's events (never under another user's token or client id).
- `dartAppFor` finds the `firebase_app_dart` app of a FlutterFire app whose name has leading or trailing white
  space.
