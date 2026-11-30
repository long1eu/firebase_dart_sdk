## Unreleased

- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.3`, the version this package is developed and tested with.
- **Security: a FlutterFire app created again under a name no longer inherits the token provider of the app deleted before it.** A `firebase_app_dart` app, its token and App Check providers and the clients on it now serve only the FlutterFire app they were made for. Before, a first event while `FirebaseApp.delete()` of its app ran (or a use by another platform package of this repository in that time) left a `firebase_app_dart` app, or a provider on an app set up from outside, that the next app of the name went on using: its requests could carry the ID token of the earlier app's user. Now the app this package creates carries the FlutterFire app as its `host`, and so does a provider it installs on an app it finds (`firebase_app_dart` 0.2.4). The first call for an app created again deletes an app that outlived its host, which closes the clients on it, and creates a new one; it removes a provider that outlived its host; and it asks `tokenProviderFor` and `appCheckProviderFor` for the new app. When a factory throws, the app created for that call is deleted and the next call asks the factories again.
- The client is used only for the FlutterFire app it was created for. When that app was deleted, also when the client was created while the delete ran, the next call closes it and creates a new one for the app that holds the name now; calls that arrive meanwhile wait for the close and share the new client. An app created again with other options is refused with a `StateError` in that case too (before, a client created while the delete ran served it). Deleting the FlutterFire app closes the client also when its `firebase_app_dart` app was set up from outside and is kept.
- Deleting a `firebase_app_dart` app that outlived its FlutterFire app closes, once, the clients that other packages still have on it; the platform packages of this repository create new ones at their next use. `cloud_firestore_dart` has one instance per app and database, so terminating it ends the listeners of everybody who holds that instance.
- Limits of the above. Code that reads the `firebase_app_dart` app directly (not through a platform package of this repository), between the end of a delete and the first call of any of these packages for the app created again, still gets the earlier app, or the provider installed while the delete ran: nothing runs at the end of a delete for a service that `firebase_core` has forgotten. And the `firebase_app_dart` app of the default FlutterFire app outside the web has no host, and the providers installed for it have none: `delete()` of that app always fails, so its app is never replaced and nothing is taken back from it.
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
