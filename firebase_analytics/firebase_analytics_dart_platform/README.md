# firebase_analytics_dart_platform

An unofficial implementation of the platform interface of the official
[`firebase_analytics`](https://pub.dev/packages/firebase_analytics) Flutter plugin, on top of
[`firebase_analytics_dart`](../firebase_analytics_dart), a pure-Dart client of Google Analytics 4. Your app keeps the official API (`logEvent(...)`, `logLogin()`, `setUserId(...)`, ...), and
the client sends the events to a GA4 web data stream, without the native Firebase SDKs.

It is meant for Flutter apps on Windows and Linux, where `firebase_analytics` has no implementation. On Android,
iOS, macOS and the web, keep FlutterFire's own implementation: it collects automatic events, install attribution
and device data that the Measurement Protocol cannot produce. It is not affiliated with or endorsed by Google or
Firebase.

> **Status: in development, not released.** The package has `publish_to: none`. Google's documentation says a web
> event is valid only with a `client_id` that gtag.js has already used, and the client makes its own. Such
> events were seen in Realtime; whether they reach the standard reports is not checked yet (see
> [docs/analytics_spec.md](../../docs/analytics_spec.md), section 10). Do not rely on it yet.

The [Analytics guide](../../docs/guides/analytics.md) covers the client and this adapter.

Read [the client's README](../firebase_analytics_dart/README.md) first: the transports, the web stream, the
throwing validation and the missing automatic events apply here unchanged.

## How to enable it

The adapter needs Dart ^3.12 and Flutter >=3.44. Neither it nor the client is on pub.dev, so depend on them from
this repository:

```yaml
dependencies:
  firebase_core: ^5.1.0
  firebase_analytics: ^13.1.0
  firebase_analytics_dart_platform:
    git:
      url: https://github.com/long1eu/firebase_dart_sdk
      ref: main
      path: firebase_analytics/firebase_analytics_dart_platform
dependency_overrides:
  firebase_analytics_dart:
    git:
      url: https://github.com/long1eu/firebase_dart_sdk
      ref: main
      path: firebase_analytics/firebase_analytics_dart
```

On Windows and Linux Flutter registers the package before `main()`. Call `FirebaseAnalyticsDart.configure()` at
the start of `main()`, before `Firebase.initializeApp`, to say where the events go. There is no default transport:
the first `FirebaseAnalytics` call without one throws a `StateError` that says so.

```dart
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FirebaseAnalyticsDart.configure(
    // ignore: experimental_member_use
    transport: AnalyticsTransport.gtag(measurementId: 'G-XXXXXXXXXX'),
  );
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  await FirebaseAnalytics.instance.logLogin(loginMethod: 'password');
  runApp(const MyApp());
}
```

The measurement id comes from `FirebaseOptions.measurementId` (the `G-…` id of a **web** data stream), unless
`configure(measurementId:)` gives another. On Linux pass the options to `Firebase.initializeApp`: there is no native
configuration file to read them from.

On another platform, the same `configure()` call also replaces FlutterFire's implementation.

### Options of `configure`

| Argument | Default | What it does |
| --- | --- | --- |
| `transport` | none; required | `AnalyticsTransport.gtag(measurementId:)` for an app in users' hands: experimental: an undocumented endpoint, a format from one capture, and size limits (docs/analytics_protocol.md) that were measured on the Measurement Protocol's validation server, not on gtag. It needs no secret, and anyone with the public measurement id can send events, as to any web site. `AnalyticsTransport.relay(uri)` for who wants App Check or sign-in in front: a server you run checks the request and adds the API secret. `AnalyticsTransport.direct(apiSecret:)` carries the secret, which anyone can extract from a shipped app: servers only. |
| `measurementId` | `FirebaseOptions.measurementId` | The GA4 web data stream. |
| `store` | one store per isolate (below) | Keeps the client id, the user id, user properties, default parameters, consent, the collection switch and unsent events. |
| `httpClient` | each client creates its own | The `http.Client` of the requests (tests, proxies). |
| `tokenProviderFor` | none | Per FlutterFire app, the provider of the ID token a relay request carries, so the relay can check it (for example `(app) => FirebaseAuthDart.userAuthFor(app)`). Without it no ID token is sent, also when the Firestore, Storage and Realtime Database platform packages send the signed-in user by default. It must not return null, and it is called once for each app. Each event goes with the ID token of the user signed in when it was logged, or without one; a provider whose `uid` is null (`OAuthTokenProvider`, a service account) authenticates nothing. The provider of FlutterFire Auth answers the user before until the event of the sign-in arrives: await its `waitForCurrentUser()` before you log for the new user. A user is the `uid` string alone, which must be unique within the store: with Identity Platform tenants it is not. |
| `appCheckProviderFor` | none | Per FlutterFire app, the provider of the App Check token a relay request carries. An existing `firebase_app_dart` app of the same name (created by another platform package of this repository) gets it only when it has none. |
| `options` | `AnalyticsOptions()` | The sessions, batching and queue: `sessionTimeout` (30 minutes: a new session starts after this long without events), `collectionEnabledByDefault` (`true`: whether events are collected before `setAnalyticsCollectionEnabled` is first called), `batchDelay` (5 s: how long a batch waits for more events) and `maxQueuedEvents` (1,000: the most events kept unsent). The EU endpoint of a direct transport is `AnalyticsTransport.direct(apiSecret:, region: AnalyticsRegion.eu)`. |
| `device`, `userLocation` | none | Sent with every request when set. |
| `onWarning` | `dart:developer` log | Receives what the client cannot throw (a store that fails, a refused request) as an `AnalyticsWarning`, a sealed type. |
| `useDartCore` | Linux only | Installs a small pure-Dart `firebase_core` in place of its method-channel implementation; a core another package installed is kept, also with `true`. Pass `true` for any platform (tests), `false` to never do it. |

`configure()` throws a `StateError` once a client was created, because the configuration is read then.

### The default store

Without `configure(store: ...)`, every app shares one store per isolate; the client keeps each app's records under
keys of its own.

- **Windows, Linux, macOS:** a `FileAnalyticsStore` (from `package:firebase_analytics_dart/io.dart`) in the
  `firebase_dart_analytics` directory under the application support directory (`getApplicationSupportDirectory()`
  of `path_provider`). If the directory cannot be found, the client collects nothing until it can, reports it to
  `onWarning`, and the next call tries again.
- **Web:** memory. The package does not register itself on the web; pass a store if you select it there.
- **Tests:** pass `AnalyticsStore.memory()`.

One process and one isolate use a store directory at a time. Two that share it (a second engine, a background
isolate that also logs) are not kept apart: they lose each other's events and can undo each other's
`resetAnalyticsData`, though no event goes with another user's token or under another client id. A
`firebase_analytics_dart` client of your own on the same app and store as this package's is refused, or refuses
this package's calls, with `client-in-use` for as long as the other is in use.

### `firebase_core` on Linux

`firebase_core` has no Linux implementation. This package installs a small one (apps in memory, `initializeApp`
needs `options`) only while `firebase_core` still has its default implementation. The other platform packages of
this repository do the same, so they can be in one app: whichever registers first provides `firebase_core`. On
Windows `firebase_core` keeps its own implementation. Under `flutter test` the registration leaves `firebase_core`
alone, so that `setupFirebaseCoreMocks` keeps working; call `configure()` to choose otherwise.

## What is implemented

| Official API | Underneath |
| --- | --- |
| `FirebaseAnalytics.instance` | one `firebase_analytics_dart` client per app, created on first use (FlutterFire allows other apps on the web only) |
| `isSupported()` | `true` |
| `appInstanceId`, `getSessionId()` | the client's `appInstanceId` and `sessionId` |
| `logEvent(name:, parameters:, callOptions:)` and every typed helper (`logLogin`, `logPurchase`, ...) | the client's `logEvent`; `callOptions` is ignored |
| `logScreenView(screenName:, screenClass:, parameters:)` | the client's `logScreenView`, sent as `page_view` |
| `setUserId`, `setUserProperty` | mapped; `callOptions` is ignored |
| `setAnalyticsCollectionEnabled`, `resetAnalyticsData`, `setDefaultEventParameters` | mapped |
| `setConsent(...)` | below |
| `setSessionTimeoutDuration` | below |
| `logTransaction`, `initiateOnDeviceConversionMeasurementWith…` | throw `UnimplementedError` |

**Consent.** Over the relay and direct transports, `adUserDataConsentGranted` and
`adPersonalizationSignalsConsentGranted` are sent as the `consent` of later requests (`GRANTED` or `DENIED`);
until one of them is set, no `consent` is sent. `adStorageConsentGranted` is kept and changes nothing there, since
the Measurement Protocol has no field for it. Over the experimental gtag transport, the consents go in `gcs`,
`gcd`, `npa` and `dma_cps`, as gtag.js sends them. While `analyticsStorageConsentGranted` is false nothing is
queued or sent, and `appInstanceId` and `getSessionId()` are null. The client collects no advertising identifier.
The three web storage flags (`functionality…`, `personalization…`, `security…`) are accepted and ignored.

**App lifecycle.** The package listens to Flutter's `AppLifecycleListener` and tells the client when the app is in
use (`resumed`) or not (any other state): engagement time counts only while it is, and leaving it sends the queue.
The listener starts with the first call after the binding exists, so calls made before
`WidgetsFlutterBinding.ensureInitialized()` work too.

**Sending now.** The official API has no `flush`. `FirebaseAnalyticsDart.clientFor(app)` returns the client, whose
`flush()` sends the queue and `close()` sends it and releases the client.

## How it differs from the native plugins

These throw, or behave differently, where the native plugins do not:

- **Invalid events throw** a `FirebaseException` of `firebase_core` with the plugin `firebase_analytics` and the
  client's code (`invalid-event-name`, `reserved-name`, `invalid-parameter`, `too-many-parameters`,
  `invalid-user-property`, `too-many-user-properties`, `invalid-user-id`, `event-too-large`). The native SDKs drop
  them and log a line; the Measurement Protocol accepts invalid data without an error and never reports it.
- **`client-in-use`** is thrown the same way while a `firebase_analytics_dart` client of your own, on the same app
  and store, is in use: close it, or give it another store.
- **`logAdImpression` throws `reserved-name`**: `ad_impression` is for app streams only. So does `logInAppPurchase`
  where it reaches the package (`in_app_purchase`); on Windows and Linux `FirebaseAnalytics` itself throws
  `UnimplementedError` for it before that, as it does for `logTransaction` and the on-device conversion methods.
- **`logTransaction` and `initiateOnDeviceConversionMeasurement`** throw `UnimplementedError` with a message that
  says why: StoreKit transactions and on-device conversion measurement exist in the native iOS and macOS SDKs only.
- **`setSessionTimeoutDuration` works only before the first event.** The client takes the timeout as configuration,
  so the call creates the client again with the new timeout, keeping its state. After the first `logEvent` or
  `logScreenView` of the app in this process (a refused one counts), it throws a `StateError`; set the timeout at
  start-up, or with `configure(options: AnalyticsOptions(sessionTimeout: ...))`.
- **`logScreenView` sends `page_view`**, with `page_title` set to the screen name, `page_location` set to
  `app://<app id>/<screen name>` and the class in `screen_class`, because `screen_view` is for app streams only. It
  needs a `screenName`: without one it throws `invalid-parameter`.
- **No automatic events** (`first_open`, `session_start`, `user_engagement`, screen tracking), no install
  attribution, no audiences. Sessions are carried by `session_id` and `engagement_time_msec` on every event.
- **The data shows as web traffic** of the web data stream.

The full comparison is in [docs/analytics_parity.md](../../docs/analytics_parity.md).

## Tests

`flutter test` drives the official `firebase_analytics` API against a fake relay (`MockClient`): nothing reaches
Google Analytics.
