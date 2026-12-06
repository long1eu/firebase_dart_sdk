# firebase_remote_config_dart_platform

An unofficial implementation of the platform interface of the official
[`firebase_remote_config`](https://pub.dev/packages/firebase_remote_config) Flutter plugin, on top of
[`firebase_remote_config_dart`](https://pub.dev/packages/firebase_remote_config_dart) and
[`firebase_installations_dart`](https://pub.dev/packages/firebase_installations_dart), pure-Dart clients of the
Remote Config and Installations REST APIs. Your app keeps the official API (`fetchAndActivate()`, `getString(...)`,
`onConfigUpdated`, ...), and the Dart clients do the work underneath, without the native Firebase SDKs.

You need it for a Flutter app on Linux desktop, where `firebase_remote_config` and `firebase_core` have no
implementation of their own: add it to `pubspec.yaml` and it registers itself. On Windows and macOS a direct
dependency on it also registers itself, in place of FlutterFire's native plugin, and gives realtime updates and
persistence through the same clients. On Android, iOS and the web it is an opt-in through
`FirebaseRemoteConfigDart.use()`. It is not affiliated with or endorsed by
Google or Firebase.

> **Status:** Run in Linux desktop builds (x86_64 Ubuntu 26.04, with this code; an earlier build on arm64
> Debian 13) against a real project: fetch, typed values, a percentile condition and a realtime update
> ([example](https://github.com/long1eu/firebase_dart_sdk/tree/main/examples/flutterfire_remote_config_on_linux)). Not yet on Windows or macOS desktop builds.

## How to enable it

The adapter needs Dart ^3.12 and Flutter >=3.44. Add it next to the official package:

```shell
flutter pub add firebase_core firebase_remote_config firebase_remote_config_dart_platform
```

or in `pubspec.yaml`:

```yaml
dependencies:
  firebase_core: ^5.1.0
  firebase_remote_config: ^7.1.0
  firebase_remote_config_dart_platform: ^0.2.0   # registers itself on Linux, Windows and macOS
```

It builds on the clients [`firebase_remote_config_dart`](https://pub.dev/packages/firebase_remote_config_dart) and
[`firebase_installations_dart`](https://pub.dev/packages/firebase_installations_dart), which pub fetches for you.

**On Linux** nothing else is needed: Flutter calls `FirebaseRemoteConfigDart.registerWith()` before `main()`. Pass
the options to `Firebase.initializeApp` (there is no native configuration file to read them from):

```dart
await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
final FirebaseRemoteConfig remoteConfig = FirebaseRemoteConfig.instance;
await remoteConfig.fetchAndActivate();
print(remoteConfig.getString('welcome_message'));
```

**On Windows and macOS** nothing else is needed either, as long as the app lists this package as a direct
dependency (as above): the Flutter tool then prefers it over the native implementation inside
`firebase_remote_config` (which should then leave the build) and calls `FirebaseRemoteConfigDart.registerWith()` before `main()`. `firebase_core` stays native. (Proven on Windows 11 with
the Realtime Database package of this repository, which declares Windows the same way; not run on macOS yet.) Call
`use()` there too when you want to pass arguments; it replaces the configuration of the automatic registration.

**On Android, iOS and the web**, call `FirebaseRemoteConfigDart.use()` at the start of `main()`, before the first use
of `Firebase` or `FirebaseRemoteConfig`. There `firebase_core` keeps its native implementation, and the native Remote
Config SDK is still built into the app, unused.

```dart
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  FirebaseRemoteConfigDart.use();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  runApp(const MyApp());
}
```

### Options of `use`

| Argument | Default | What it does |
| --- | --- | --- |
| `store` | one store per isolate (below) | Keeps the installation and the Remote Config records of every app. |
| `httpClient` | each client creates its own | The `http.Client` of the requests of both Installations and Remote Config (tests, proxies). |
| `languageCode` | the platform's locale | The language the template's conditions see. |
| `useDartCore` | Linux only | Installs a small pure-Dart `firebase_core` in place of its method-channel implementation; a core another package installed is kept, also with `true`. Pass `true` for any platform (tests), `false` to never do it. |

| `analyticsFor` | none | The A/B testing connector of each app ([below](#ab-testing)). |

`use()` throws a `StateError` once an instance has created its clients, because the configuration is read then:
`setDefaults` and `setConfigSettings` create them too.

### A/B Testing

A Remote Config experiment counts a user only when Analytics knows the user's variant. After an activate that
changes the template, Remote Config hands the experiments of the active template to a connector: one user property
per experiment (`firebase` followed by the experiment id, valued with the variant id), then the event
`set_firebase_experiment_state`. Without a connector (the default) nothing is handed over. This package depends on no
Analytics package; with `firebase_analytics_dart_platform` the app writes the connector:

```dart
final class AbtConnector implements RemoteConfigAnalytics {
  AbtConnector(this.app);
  final FirebaseApp app;
  @override
  Future<void> setUserProperties(Map<String, String?> properties) async =>
      (await FirebaseAnalyticsDart.clientFor(app)).setExperimentProperties(properties);
  @override
  Future<void> logEvent(String name) async =>
      (await FirebaseAnalyticsDart.clientFor(app)).logEvent(name: name);
}

FirebaseRemoteConfigDart.use(analyticsFor: (FirebaseApp app) => AbtConnector(app));
```

Over the gtag transport, also pass the app's installation id, which the Firebase JavaScript SDK sends to Analytics
as `_fid`: `AnalyticsTransport.gtag(measurementId: ..., firebaseInstallationId: () =>
FirebaseRemoteConfigDart.installationIdFor(Firebase.app()))`.

`analyticsFor` is called once per app, when its clients are created. Tested against a fake backend only; no
experiment has been run end to end with a real Analytics stream yet.

### An API key limited to the app

On Android, `use()` has `Firebase.initializeApp` first read the running app's package name and signing SHA-1 through
[`firebase_app_identity`](https://pub.dev/packages/firebase_app_identity) and pass them to
`FirebaseOptions.setAndroidApp` of `firebase_app_dart`, so the requests carry them and an API key limited to the
Android app accepts them; on iOS and macOS the `iosBundleId` of the options is sent. Nothing to call: only call
`use()` before `Firebase.initializeApp`, as above. When the read fails, one line is printed and the requests go without
the values ([guide](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/guides/api_keys.md)).

### The default store

Without `use(store: ...)`, every app shares one store per isolate; each app's records are kept under a key of its
own. If the lookup of the application support directory fails, the store tries it again at its next call; the client
built on it does not (see Limits).

- **Linux, Windows, macOS:** a `FileKeyValueStore` in the `firebase_dart` directory under the application support
  directory (`getApplicationSupportDirectory()` of `path_provider`). A store directory belongs to one process. A
  second process of the same desktop app gets the error `internal` with the message "the store directory is in use by
  another process"; to run several processes, give each its own directory:

  ```dart
  // Needs firebase_installations_dart and path_provider in your pubspec.yaml.
  import 'package:firebase_installations_dart/io.dart';
  import 'package:path_provider/path_provider.dart';

  final Directory support = await getApplicationSupportDirectory();
  FirebaseRemoteConfigDart.use(
    store: FileKeyValueStore('${support.path}/firebase_dart_$processName'),
  );
  ```

  (`FileKeyValueStore` comes from `package:firebase_installations_dart/io.dart`; `Directory` from `dart:io`.) On Windows, after a hot restart
  the new isolate can report the same error until the app is fully restarted, because the old isolate still holds
  the lock.

  The default store is one per isolate, not per process. Two isolates or Flutter engines of one process that both
  use it are not kept apart (on POSIX the lock belongs to the process, so neither gets the error) and can, for
  example, each create an installation. Give each of them its own directory with `use(store: ...)`.
- **Web:** the IndexedDB database `firebase_dart_kv`, shared by the tabs of the origin.
- **Tests:** pass `MemoryKeyValueStore()`, which this package re-exports.

### `firebase_core` on Linux

`firebase_core` has no Linux implementation either. This package installs a small one (apps in memory,
`initializeApp` needs `options`) only while `firebase_core` still has its default implementation. The other platform
packages of this repository do the same with their own, so they can be in one app: whichever registers first provides
`firebase_core`, and the others keep it. Under `flutter test`, the registration on Linux leaves `firebase_core` alone,
so that `setupFirebaseCoreMocks` keeps working; call `use()` to choose otherwise.

## What is implemented

| Official API | Underneath | Notes |
| --- | --- | --- |
| `FirebaseRemoteConfig.instanceFor(app:)` | one `FirebaseInstallations` and one `FirebaseRemoteConfig` per app | created on first use |
| `fetch`, `fetchAndActivate` | the client's `fetch` and `fetchAndActivate` | with the timeout and minimum fetch interval of `settings` |
| `activate`, `ensureInitialized` | the client's | `ensureInitialized` completes when the stored state is loaded |
| `setConfigSettings`, `settings` | kept by this package | 60 s and 12 h before the first call; a negative fetch timeout or interval throws `invalid-argument` (a zero timeout is kept, as the client accepts it); `settings` returns a copy; then waits for the stored state |
| `setDefaults` | kept by this package | values kept as `toString()`, as Android does; a `List<int>` as its bytes decoded as UTF-8; a null value is left out; then waits for the stored state |
| `getValue`, `getString`, `getBool`, `getInt`, `getDouble`, `getAll` | the client's active values, then the defaults | FlutterFire's conversions (below) |
| `lastFetchTime`, `lastFetchStatus` | the client's `info` | the epoch (UTC) before a successful fetch |
| `setCustomSignals` | the client's | a signal over a limit throws `invalid-argument` |
| `onConfigUpdated` | the client's realtime stream | run on Linux; the same code on Windows and macOS, not run there |

The reads in the `getValue` and `lastFetchTime` rows never throw. While the clients cannot be created (the app's
options lack the project id, API key or app id, for example), they answer from the defaults (else empty static
values), the epoch and `noFetchYet`, and the cause is logged once with `debugPrint`; the other calls throw it, except
`setDefaults` and `setConfigSettings`, which keep their value and complete.

The clients belong to the FlutterFire app and the options it had when they were created. Deleting the app closes
them, on every platform; trying to delete the default app off the web, which throws, leaves them open. While a
delete runs (or after it failed), no new clients are created: the reads answer from the defaults, and the other calls
throw `internal`, except `setDefaults` and `setConfigSettings`, which keep their value and complete (an instance first
created during the delete can create clients then, and closes them at its next use). After the delete, the calls that
need the clients throw `firebase_core`'s `no-app`, as `Firebase.app` does, and nothing is created. If an app of
the same name is created again with the same options, the next use creates new clients. With other options it gets new clients too. The clients are on a `firebase_app_dart` app of this package's own, so the order in which an app first uses the Firebase products does not matter.

Deleting an app doesn't clear Remote Config: the config, the custom signals and the installation id stay for an app created again with the same options. Clear your custom signals at sign-out.

## How it differs from the native plugins

- **Realtime updates** come through the same stream as on the web: run on Linux, the same code on Windows and macOS (not run there).
- **Value conversions** are FlutterFire's: `getBool` is true only for `true` (any case) and `1`; `getInt` and
  `getDouble` give 0 for text that does not parse. The pure-Dart client used directly follows Android's rules
  instead (`yes`, `on`, ... are true).
- **Throttling fails fast**, as on Android: inside a backoff window `fetch` throws `throttled` without sending.
- **The store** is a file store under the application support directory, owned by one process (above).

## Limits

Observed in test runs on macOS, unless noted.

- Reads before any `await` answer from the defaults: await `ensureInitialized()` first (awaiting `setDefaults` or `setConfigSettings` also restores the activated values, waiting at most 2 s).
- A store directory that cannot be written, or that another process holds, makes `ensureInitialized`, `fetch`, `activate`, `fetchAndActivate` and `setCustomSignals` fail until the app restarts.
- Damaged store files are ignored, and the next fetch recovers.
- On disk: the store directory is `0700`, and its plain JSON files hold the installation id and its tokens (the installation's, not a user's).
- After an app is deleted and created again under one name, the old app's defaults and settings stay (what else is kept is described above).
- An `onConfigUpdated` stream does not survive a delete; after a fatal error, listen again.
- A 503 reports `throttled`; 400, 404 and 500 report `remote-config-server-error`.
- `lastFetchTime` is UTC.
- Records are keyed by app name and `appId`, not by project.
- Not run as an app on Windows or macOS; only Linux was (an x86_64 Ubuntu runner and an arm64 Debian 13 container, both under a virtual display).

## Errors

Errors are `FirebaseException`s of `firebase_core` with the plugin `firebase_remote_config`.

On Linux, Windows and macOS the codes are those the platform interface documents:

| Code | When |
| --- | --- |
| `network-error` | the server could not be reached, or the fetch timed out (also while getting the installation) |
| `throttled` | inside a backoff window, after a 429, or after a status that starts one (502, 503, 504) |
| `forbidden` | the server answered 403 (for example, the Remote Config API is disabled for the project) |
| `remote-config-server-error` | the server answered another error status |
| `invalid-argument` | `setCustomSignals` with a signal over a limit; `setConfigSettings` with a negative duration |
| `internal` | anything else: a store failure, an Installations failure, a malformed response, a realtime failure, an app that is being deleted (above); after the delete, `firebase_core`'s `no-app`. A failure of Installations carries the Installations message (for example the store's); the others carry the client's or this package's |

`onConfigUpdated` reports an error through the stream it returns; it does not throw when it is called. Like the
official plugin it has one stream for updates and errors: the Dart client keeps the problems it recovers from on a
stream of their own (`onRealtimeWarning`), and the adapter delivers them here as error events, after which the stream
goes on. A fatal error of the Dart client (a refused request or an Installations refusal) is delivered here too, and
the stream stays open, as before; only `realtime-unavailable` (realtime is off for the app) ends it.

On the web the client's codes pass through, as the official plugin passes the JS SDK's: `fetch-client-network`,
`fetch-timeout`, `fetch-throttle`, `fetch-client-parse`, `fetch-status`, `stream-error`, `realtime-unavailable`,
`update-message-invalid`, `update-not-fetched` and `invalid-app-config`, plus three of this SDK's own:
`installations-error` (getting the installation id or token failed), `storage-error` (the store failed) and
`remote-config-closed` (the app was deleted). The errors of this package itself (an app being deleted, an
unexpected failure) are `internal` there too, and a deleted app is `no-app`.
