# firebase_remote_config_dart

Unofficial pure-Dart client of Firebase Remote Config: fetch, activate, reset, typed reads (also as bytes
and JSON, by key prefix and by source), custom signals, realtime updates, an activate stream and a
rollouts state stream, on the Dart VM (macOS, Windows, Linux, servers, command-line tools) and the web
(dart2js and dart2wasm). It talks to the Remote Config REST API and gets its installation id and token
from [`firebase_installations_dart`](../../firebase_installations/firebase_installations_dart).

Status: 0.1.0, first release, not published yet. There is no emulator for Remote Config; the tests use a fake
server. The wire format was measured with probe requests against a test project on 2026-11-27; the client itself has not run against production yet. The production verification kit
(`tool/verify_production_remote_config/`) checks a real project.

## Install

Only `firebase_app_dart` is on pub.dev. Depend on the other two from this repository:

```yaml
dependencies:
  firebase_app_dart: ^0.2.0
  firebase_installations_dart:
    git:
      url: https://github.com/long1eu/firebase_dart_sdk
      ref: main
      path: firebase_installations/firebase_installations_dart
  firebase_remote_config_dart:
    git:
      url: https://github.com/long1eu/firebase_dart_sdk
      ref: main
      path: firebase_remote_config/firebase_remote_config_dart
dependency_overrides:
  firebase_installations_dart:
    git:
      url: https://github.com/long1eu/firebase_dart_sdk
      ref: main
      path: firebase_installations/firebase_installations_dart
```

The `ref: main` lines assume the packages have landed on `main` with this change (until then, use the branch
that carries them).

The `dependency_overrides` entry is needed because `firebase_remote_config_dart` asks pub.dev for
`firebase_installations_dart ^0.1.0`, which does not exist there yet; pub refuses one package from two sources.

Once both are published, `dart pub add firebase_remote_config_dart firebase_installations_dart firebase_app_dart`
does the same, and the override goes away.

The app options come from a web app (or any app) registered in your Firebase project; the console has no desktop
app type, so desktop and server programs use the same options.

## Set up

Remote Config needs a `FirebaseInstallations` for the same app, and Installations needs a store. The
store keeps the installation and the Remote Config records (fetched template, active template, fetch
state, throttle, custom signals, the experiments handed to Analytics), so the choice decides what survives a restart:

| Platform | Store | Notes |
|---|---|---|
| VM | `FileKeyValueStore('<directory>')` from `package:firebase_installations_dart/io.dart` | one process per directory; a directory of the user (on Linux and macOS it must be private to the user) |
| Web | `IndexedDbKeyValueStore()` from `package:firebase_installations_dart/web.dart` | shared by the tabs of an origin |
| Tests | `MemoryKeyValueStore()` | a new installation at every start |

```dart
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_remote_config_dart/firebase_remote_config_dart.dart';

final FirebaseApp app = FirebaseApp.withOptions(
  const FirebaseOptions(
    apiKey: '<the API key of the app, 39 characters>',
    appId: '1:1234567890:web:0123456789abcdef',
    projectId: 'my-project',
  ),
);
final FirebaseInstallations installations = FirebaseInstallations(
  app,
  store: MemoryKeyValueStore(),
);
final FirebaseRemoteConfig remoteConfig = await FirebaseRemoteConfig.create(
  app,
  installations: installations,
  defaults: <String, Object>{'welcome_message': 'Hello', 'max_items': 20},
);
```

`create` sends nothing; it completes when the stored records are loaded, so every read answers from them. The
plain constructor `FirebaseRemoteConfig(...)` returns at once and loads in the background (`ensureInitialized()`
completes when the records are loaded; reads answer from the defaults until then). Settings are fixed at
construction: `minimumFetchInterval` (12 hours), `fetchTimeout` (60 seconds), `languageCode` (the language of
the process or browser; `en` when empty or blank), `httpClient` and `logger`. `fetch` takes its own
`minimumFetchInterval` and `fetchTimeout` per call.

`close()` ends `onConfigUpdated`, aborts requests and closes the HTTP client if the instance created it;
it does not close the Installations instance or the store. Both close themselves when the app is
deleted. A second `close()` returns the future of the first, and `isClosed` tells whether it ran. After it,
`fetch`, `activate`, `fetchAndActivate`, `reset` and `setCustomSignals` throw a `StateError`; reads keep
answering from memory.

## Fetch and activate

`fetch()` stores the server's template as the fetched record and says what happened; `activate()` makes
it the one reads use.

```dart
final FetchResult result = await remoteConfig.fetch();
switch (result) {
  case FetchResult.updated:
    print('A template arrived.');
  case FetchResult.unchanged:
    print('The stored template is current.');
  case FetchResult.cached:
    print('No request: the last fetch is younger than the minimum interval.');
}
final bool activated = await remoteConfig.activate();
print('activated: $activated');
```

`fetchAndActivate()` does both and returns what `activate()` returns. `activate()` returns false when there
is nothing new to activate: the fetched record has the same fetch time as the active one, or the active record is kept. It is kept only when both records have a template version, the active one is higher, its fetch time is not in the future, and it was fetched at most 24 hours before the fetched record, so a tampered template version blocks `activate()` for at most a day. Otherwise the fetched record replaces it; a record without a version replaces any other fetch. A `NO_TEMPLATE` or `EMPTY_CONFIG` answer stores a record with no values, keeping the template version and ETag when the server sends them. The fetched record is the newer of the stored one and the one in memory (the higher version when both have one, else the later fetch time), except that a stored record with a fetch time in the future loses to a different template in memory (a different version, or the stored one has none); memory with the same version counts as the same record, clamped to now when it was loaded. Calls made while a fetch is in flight share it, unless custom signals or the installation changed since that request was built; a realtime retry, which sends no `If-None-Match`, never joins a request that sends one.

`onActivated` emits after each `activate()` that returned true:

```dart
final StreamSubscription<void> activations = remoteConfig.onActivated.listen((_) {
  print('New values are active.');
});
```

`reset()` clears the fetched and active templates, the fetch state in `info` and the throttle, in memory and
in the store. The defaults, the custom signals and the realtime backoff stay. It waits for a fetch in flight,
and fetches started meanwhile wait for it. An open realtime stream stays open; its next connect asks
for the server's current template, which is fetched but not activated. With an `analytics` connector, it
also clears the experiment user properties it set (see A/B testing).

```dart
await remoteConfig.reset();
print(remoteConfig.info.lastFetchStatus); // RemoteConfigFetchStatus.noFetchYet
```

## Values

Reads are synchronous and never fail. A key's value comes from the active template, else the defaults,
else it is the static value (`''`, source `ValueSource.none`). Before the stored records are
loaded, reads answer from the defaults.

```dart
final String message = remoteConfig.getString('welcome_message');
final int maxItems = remoteConfig.getInt('max_items');
final RemoteConfigValue value = remoteConfig.getValue('welcome_message');
print('$message, $maxItems, from ${value.source.name}');
```

```dart
final List<String> themeKeys = remoteConfig.getKeysByPrefix('theme_');
final RemoteConfigValue fromDefaults = remoteConfig.getValueFrom(
  'welcome_message',
  ValueSource.defaults,
);
final Object? layout = remoteConfig.getValue('layout').asJson();
final List<int> bytes = remoteConfig.getValue('welcome_message').asBytes();
print('$themeKeys, ${fromDefaults.text}, $layout, ${bytes.length}');
```

- `getKeysByPrefix(prefix)`: the keys of the active template and the defaults that start with the prefix,
  sorted; an empty prefix gives every key.
- `getValueFrom(key, source)`: the active value only (`remote`) or the default only (`defaults`);
  the empty `none` value when that source lacks the key, and always for `none`.
- `asJson`: the decoded JSON, or null when the text is not JSON, nests deeper than 32 levels or is over
  16 MiB; it never throws.
- `asBytes`: the UTF-8 bytes of the text.

The conversions follow the Android SDK:

- `asBool`: `1`, `true`, `t`, `yes`, `y`, `on` are true; `0`, `false`, `f`, `no`, `n`, `off` and the empty
  text are false (any case, around whitespace); anything else is null.
- `asInt`: a decimal integer with an optional sign, within 64 bits on the VM and within ±(2^53 − 1) on
  the web; else null.
- `asDouble`: a finite number; else null (`Infinity` and `NaN` are refused).
- A value with the source `none` converts to null.

`getBool`, `getInt` and `getDouble` use the active value if it converts, else the default if it converts,
else `false`, `0`, `0.0`. A remote value that is not a number therefore falls back to your default.

Remote Config values are public (anyone with the app's API key can fetch them) and untrusted: never put
secrets in them, and check them like any input.

## Custom signals

```dart
await remoteConfig.setCustomSignals(<String, Object?>{
  'subscription_tier': 'pro',
  'app_build': 412,
  'old_signal': null, // removes it
});
```

Values are `String`, `int` or finite `double`, stored and sent as text (`1.0` becomes `"1"`). Limits: at most
100 signals, keys of 1-250 characters, strings of at most 500 characters; a violation throws an
`ArgumentError` and stores nothing. A change makes the next `fetch` skip the cache.

Signals have no effect until the template has a condition that uses them: in the Firebase console, add a
"Custom signal" condition to a parameter. Without one, they are sent and ignored.

Never put emails, names or account ids in signals: they are stored unencrypted and sent on every fetch.

## Realtime updates

Listening to `onConfigUpdated` opens a stream to the server, which announces each newly published
template. The client fetches it (it does not activate it) and the event names the keys that differ from
the active template.

```dart
final StreamSubscription<RemoteConfigUpdate> subscription = remoteConfig.onConfigUpdated.listen(
  (RemoteConfigUpdate update) async {
    print('Updated: ${update.updatedKeys}');
    await remoteConfig.activate();
  },
  onError: (Object error) => print('Realtime stopped: $error'),
);
final StreamSubscription<FirebaseRemoteConfigException> warnings = remoteConfig.onRealtimeWarning.listen(
  (FirebaseRemoteConfigException warning) => print('Realtime: ${warning.code}'),
);
```

- The stream is open while it has a listener and the app is in the foreground. Cancelling the last
  subscription closes the connection.
- `onConfigUpdated` carries updates only, so `await for` runs until it is over. An error event is fatal and is
  followed by the end of the stream: `realtime-unavailable` (the server disabled realtime) or `stream-error` (a
  refused request that retrying will not change, a configuration error). Listen again to try again.
- The problems it recovers from go to `onRealtimeWarning` instead (a broadcast stream that never has an error
  event): `stream-error` after eight failures in a row, `update-message-invalid` and `update-not-fetched`.
- Feed the app's background and network events (`onBackgroundChange` and `onNetworkConnectedChange` of
  `PlatformDependencies`); by default the app never goes to the background and is always connected. A change of
  the network from `false` to `true` clears the failure backoff and reconnects at once, still after the 1 s floor and
  after any pause the server asked for with `retryIntervalSeconds`; a `true` that follows a `true` does nothing.
- On failures the client backs off (seconds for network failures, at most about 7 minutes; minutes for
  server throttling) and keeps trying; after eight failures in a row it reports one `stream-error` on `onRealtimeWarning`. A connection with
  no byte from the server for 330 seconds, counted from sending the request, is closed and reopened.
- After an announcement the client fetches in one chain at a time, until it holds the announced version. An answer
  of "no change" below that version counts as stale. If a chain ends without an up-to-date template (its attempts
  ran out, or a fetch failed or was throttled), the next chain waits 60 seconds. A chain is up to date only when the client holds the announced version.
- The failure counts and the backoff ends are stored (the `realtime` record), so a restarted process keeps
  waiting; a connection that stays open for 60 seconds clears them.
- Realtime needs the project number: an `appId` of the form `1:<number>:...`, or `messagingSenderId`.

## Rollouts state

`onRolloutsStateChanged` gives the rollouts assigned to this installation in the active template, as the
Android SDK gives them to Crashlytics: the current set when you listen, then a new set after each
`activate()` or `reset()` that changes it.

```dart
final StreamSubscription<Set<RolloutAssignment>> rollouts = remoteConfig.onRolloutsStateChanged.listen(
  (Set<RolloutAssignment> assignments) {
    for (final RolloutAssignment assignment in assignments) {
      print('${assignment.rolloutId}: ${assignment.variantId} (${assignment.parameterKey})');
    }
  },
);
```

Each `RolloutAssignment` holds the rollout id, the variant id, the first parameter key the rollout affects,
that key's value as `getString` reads it, and the active template version.

## A/B testing

Pass an `analytics` connector to the constructor and each `activate()` that returns true hands the
experiments of the new active template to it, as the JS SDK hands them to Firebase Analytics: one
`setUserProperties` call with `firebase<experimentId>` set to the variant id of each experiment, and to
null for each experiment handed over before that has ended, then `logEvent('set_firebase_experiment_state')`.
Nothing is sent when there is nothing to set or clear. `reset()` clears every experiment handed over.
This package depends on no Analytics package; the connector is an implementation of
`RemoteConfigAnalytics`. With `firebase_analytics_dart` (its `setExperimentProperties`, added in pull request #195):

```dart flutter
final class AnalyticsConnector implements RemoteConfigAnalytics {
  AnalyticsConnector(this.analytics);

  final FirebaseAnalytics analytics;

  @override
  Future<void> setUserProperties(Map<String, String?> properties) =>
      analytics.setExperimentProperties(properties);

  @override
  Future<void> logEvent(String name) => analytics.logEvent(name: name);
}

final FirebaseRemoteConfig remoteConfig = await FirebaseRemoteConfig.create(
  app,
  installations: installations,
  analytics: AnalyticsConnector(analytics),
);
```

The hand-off is best effort. Without a connector it is skipped with one warning. A connector that throws
does not fail `activate()`, which still returns true; nor does one that hangs: the two calls get
`fetchTimeout` (60 seconds unless you pass another) together, and a timeout counts as a failure. The failure is logged once per kind of error, without
values, and the next `activate()` sends every current variant again and clears what has ended by then.
Experiment ids have the form `_exp_<number>`, so the names are `firebase_exp_<number>`.
`setExperimentProperties` applies all or nothing: it refuses the whole map when a name does not match
`firebase_exp_` followed by 1-24 letters, digits or underscores, a value is longer than 36 characters, or
the 25-property limit would be passed. Whether a GA4 web stream keeps these properties is not documented:
[docs/analytics_protocol.md](../../docs/analytics_protocol.md), section 10, question 7 (probe step 1c).

## Offline start

Reads return the defaults until a fetch has succeeded once. `getId()` on the Installations instance works
offline. `fetch` throws `fetch-client-network`, or `installations-error` (with a `network-error` as `cause`)
when the installation is not registered yet; neither starts a throttle window.

## Restricted API keys

A key restricted to Android or iOS apps refuses a desktop program, which sends no package name or bundle id.
Use a key without an application restriction, or give `FirebaseInstallations` the matching `androidPackage` and `androidCert`, or
`iosBundleId` (sent as `X-Android-Package`, `X-Android-Cert` and `X-Ios-Bundle-Identifier`). Whatever
the restriction, the key must allow the Firebase Installations API, the Firebase Remote Config API and the
Firebase Remote Config Realtime API. A key restricted to HTTP referrers works on the web only. A page with a
Content-Security-Policy needs `https://firebaseinstallations.googleapis.com`,
`https://firebaseremoteconfig.googleapis.com` and `https://firebaseremoteconfigrealtime.googleapis.com` in
`connect-src`. The [guide](../../docs/guides/remote_config.md) has the details.

## Throttling

The client does not send a request while the last successful fetch is younger than the minimum interval
(it answers `FetchResult.cached`). After a 429, 502, 503 or 504 it refuses to fetch for 2 minutes, then 4,
8 and up to 256 minutes on repeated failures; inside that window `fetch` throws `fetch-throttle` at once
and sends nothing. `info.throttledUntil` says when it ends. The window is stored and survives restarts.

`fetch(minimumFetchInterval: Duration.zero)` always sends; avoid it in production, where many installations
fetching at once are throttled by the server.

## Errors

Errors are `FirebaseRemoteConfigException`s (a `FirebaseException` with plugin `firebase_remote_config`), a
sealed class: switch on its subtype for the fields that belong to one kind of failure, or on `errorCode`.

| Subtype | Fields | Codes |
|---|---|---|
| `RemoteConfigThrottledException` | `throttledUntil`, `httpStatus`, `serverStatus`, `serverMessage` | `fetch-throttle` |
| `RemoteConfigServerException` | `httpStatus`, `serverStatus`, `serverMessage`, `throttledUntil` | `fetch-status`, `stream-error` (a refused stream) |
| `RemoteConfigClientException` | `cause` | the others |

```dart
try {
  await remoteConfig.fetch();
} on RemoteConfigThrottledException catch (e) {
  print('Throttled until ${e.throttledUntil}');
} on RemoteConfigServerException catch (e) {
  print('HTTP ${e.httpStatus} ${e.serverStatus}');
} on FirebaseRemoteConfigException catch (e) {
  print('Failed: ${e.errorCode}');
}
```

| Code | When |
|---|---|
| `invalid-app-config` | the app options lack `projectId`, `apiKey` or `appId` |
| `installations-error` | the installation id or token could not be obtained; `cause` is the `FirebaseInstallationsException` |
| `fetch-client-network` | the request did not reach the server or the answer did not arrive |
| `fetch-timeout` | the call took longer than its timeout |
| `fetch-throttle` | inside a throttle window, or the server answered 429; see `throttledUntil` |
| `fetch-client-parse` | the answer is not the expected JSON, or is larger than 8 MiB |
| `fetch-status` | another HTTP status; `httpStatus`, `serverStatus`, `serverMessage` |
| `storage-error` | the store did not start, or a write that must persist failed |
| `stream-error` | realtime: a refused request or an Installations configuration error end `onConfigUpdated`; eight failures in a row go to `onRealtimeWarning` |
| `realtime-unavailable` | the server disabled realtime for the app; `onConfigUpdated` ends |
| `update-message-invalid` | a realtime message could not be read (`onRealtimeWarning`) |
| `update-not-fetched` | the fetch after a realtime update failed or did not get the new template (`onRealtimeWarning`) |
| `remote-config-closed` | the instance was closed while the call was in flight |

Messages never hold tokens, the API key, request bodies or signal values.

## Limits

- Custom signals: at most 100; key 1-250 characters; string value at most 500 characters.
- A stored record over 16 MiB is treated as absent.
- One process owns a VM store directory; a second process gets `storage-error`.
- Two tabs on one IndexedDB store share the installation and the records; each holds its own realtime
  stream, and sees another tab's `activate` only after a reload.
- No encryption at rest.
- An `http.Client` that does not request gzip receives no ETag: fetches work, but the server cannot answer
  "unchanged".

## Differences from FlutterFire

- Settings are constructor arguments, not `setConfigSettings`; defaults too, not `setDefaults`.
- `fetch()` returns a `FetchResult` (FlutterFire returns nothing).
- Values follow Android's conversions (FlutterFire's `asBool` knows only `true` and `1`).
- Realtime works on every platform; on the web no `fetchAndActivate` is needed before listening.
- `getKeysByPrefix`, `reset()`, `asJson`, `asBytes`, `getValueFrom`, `onActivated` and
  `onRolloutsStateChanged` are not in FlutterFire's API; the adapter does not expose them.
- The A/B testing hand-off goes to the `analytics` connector you pass (see A/B testing), not to a
  Firebase Analytics found at run time.
- Not provided: personalization events and the Analytics fields of the fetch body.

A FlutterFire adapter, `firebase_remote_config_dart_platform`, maps this client onto the
`firebase_remote_config` plugin.
