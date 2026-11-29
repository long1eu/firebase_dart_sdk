## Unreleased

- Deleting a FlutterFire app deletes the `firebase_app_dart` app that this package created for it, on every platform, as the Firestore platform package does: the client closes, and an app created again under the same name gets a new client on a new `firebase_app_dart` app with the providers of `tokenProviderFor` and `appCheckProviderFor` asked again. An app that another package set up is not deleted, and neither is that of the default app outside the web. The first call after the FlutterFire app was deleted throws `firebase_core`'s `no-app` and creates nothing; before, it created a `firebase_app_dart` app for the deleted app. When the FlutterFire app was created again with other options, the earlier `FirebaseApp` object throws a `StateError` instead of getting an app with the old options. An existing `firebase_app_dart` app without a token provider gets the one of `tokenProviderFor`; before, relay requests on it went without a user.
- While `FirebaseApp.delete()` runs, a call that needs the `firebase_app_dart` app throws `firebase_core`'s `no-app`, as it does once the delete is done, and creates nothing: `firebase_core` has disposed the services of the app by then, and an app created in that time would not be deleted with the FlutterFire app. Two limits: a package whose first call for the app comes while the delete runs, after the app of another package was deleted, still creates one, which the FlutterFire app created again takes over: that package's next call for the name uses it and deletes it with that app, and the app keeps the providers it was created with, those of the deleted app; and after a delete of another app than the default one failed, the calls throw `no-app` until a delete succeeds.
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
