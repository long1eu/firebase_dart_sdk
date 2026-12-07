## 0.2.0

- Renamed `RemoteConfigFetchStatus.throttled` to `throttle` and the `ValueSource` values `none`, `defaults` and `remote`
  to `valueStatic`, `valueDefault` and `valueRemote` (matching FlutterFire).
- Requires firebase_app_dart ^0.3.0.

## 0.1.2

- README: the status line no longer names a version; the CHANGELOG lists what each version changed.

## 0.1.1

- The app's `FirebaseOptions.apiKeyHeaders` (an API key limited to an Android or Apple app) are sent with the API key
  with every request, through the `headers` of the
  `FirebaseInstallations`, whose own parameters win over them. Nothing is sent by a browser build.
- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.3`, the version this package is developed and
  tested with.
- Needs `firebase_installations_dart` 0.1.1.

## 0.1.0

- `FirebaseRemoteConfig` for a `FirebaseApp` and a `FirebaseInstallations`, with settings fixed at
  construction (defaults, minimum fetch interval, fetch timeout, language, HTTP client, logger) and
  `close()`.
- `fetch()` returning `FetchResult` (`updated`, `unchanged`, `cached`), `activate()` and
  `fetchAndActivate()`; concurrent fetches share one request; the ETag is sent as `If-None-Match`.
- Typed reads (`getValue`, `getAll`, `getString`, `getBool`, `getInt`, `getDouble`) with Android's
  conversions and fall-through to the defaults; reads answer from the defaults before initialization.
- `info`: last fetch status, last successful fetch time, throttle end, active and fetched template
  versions.
- An empty template (`NO_TEMPLATE`, `EMPTY_CONFIG`) keeps the template version and ETag the server sends; `If-None-Match`
  uses the fetched ETag, else the active one; `languageCode` is `en` when empty.
- Throttling after 429, 502, 503 and 504, persisted and shared with realtime fetches.
- Custom signals with the JS SDK's limits; a change makes the next fetch skip the cache.
- Realtime updates on `onConfigUpdated` on every platform: automatic fetch of newer templates, updated
  keys, backoff, `featureDisabled`, reconnection after an installation id change.
- Fetched and active templates, fetch state, throttle and signals stored in the Installations store;
  corrupt records are ignored.
- Response size caps, refused redirects, bounded numbers and redacted messages.
- Depends on the internal `_firebase_transport_dart` for bounded numbers, guarded JSON, server text, the
  one-time log and the capped send, in place of copies of them. The one-time log now remembers at most 256
  message ids.
- A redirect is refused before its body is read: the `fetch-status` or `stream-error` keeps the 3xx status
  and has no server status or message. An answer from another origin (a client that followed a redirect)
  is refused the same way, with its status. For a fetch it is `fetch-status` whatever the status (a
  foreign 429 is not `fetch-throttle`), with the transport's `redirected` refusal as its `cause`, and it
  opens no throttle window (a foreign 429 or 503 does not delay the next fetch); a refusal without a
  status is `fetch-client-network`. A fetch's `fetch-client-network` cause is the transport's
  failure, with the request's URL and header values redacted from its text; `close()` ends a fetch in
  flight at once, also with a client that ignores the abort.
- A realtime or fetch transport failure's text has the FID redacted, also where the client's message quotes
  only the body field that carries it.
- A server origin over `http` must be a loopback host by the shared rule: an IPv4 part with a leading zero
  (`127.0.0.01`) is refused, and every spelling of `::1` is accepted and kept as `[::1]`.
- `RemoteConfigErrorCode` and `FirebaseRemoteConfigException.errorCode`: the codes as an enum, with `unknown`
  for a code the package does not know.
- `FirebaseRemoteConfig.test(...)` takes the origin, clock, random and delay seams for tests.
- `FirebaseRemoteConfig.create(...)`: creates the instance and completes when the stored records are loaded.
- `onRealtimeWarning`: the realtime problems the stream recovers from (see Breaking).
- Documentation: section numbers and provenance notes are gone from the public doc comments; every stream
  says whether it is broadcast and whether it replays; `RemoteConfigValue` explains why `as*` return null
  where the typed getters of `FirebaseRemoteConfig` fall back to a default.
- `reset()` clears the fetched and active templates, the fetch state and the throttle, in memory and in the
  store; defaults, custom signals and the realtime backoff stay.
- `onActivated`: a broadcast stream that emits after each `activate()` that returned true.
- `onRolloutsStateChanged`: the active rollout assignments (`RolloutAssignment`), the current set on
  listen and a new set after each change.
- `getKeysByPrefix(prefix)` and `getValueFrom(key, source)`.
- `RemoteConfigValue.asBytes()` and `RemoteConfigValue.asJson()`.
- The realtime failure counts and backoff ends are stored in a `realtime` record and restored at start.
- A/B testing hand-off: an optional `analytics` constructor argument (`RemoteConfigAnalytics`) receives
  the experiment user properties (`firebase<experimentId>` = variant id, null for an ended experiment)
  and the `set_firebase_experiment_state` event after each `activate()` that returns true; `reset()`
  clears them. The ids handed over are kept in an `experiments` record.

### Breaking (unreleased API)

The package has never been published, so these change the API of 0.1.0 before its release.

- `FirebaseRemoteConfigException` is a sealed class with the subtypes `RemoteConfigClientException`,
  `RemoteConfigThrottledException` and `RemoteConfigServerException`. `throttledUntil` (non-null) is on the
  throttled one and, nullable, on the server one (a 502, 503 or 504 starts a window and keeps `fetch-status`);
  `httpStatus`, `serverStatus` and `serverMessage` are on those two only. `fetch-client-parse` no longer carries
  `httpStatus: 200`. Migration: `on RemoteConfigThrottledException catch (e)` and read `e.throttledUntil`, or
  switch on the sealed family.
- The exception constructor and `withThrottle` are gone; the package creates its exceptions (tests use
  `remoteConfigError` from `src/exception.dart`). `code` and `errorCode` keep their values.
- `firebaseRemoteConfigExceptionCodes` is removed. Migration: `RemoteConfigErrorCode.values`.
- The deprecated `serverOrigin`, `realtimeOrigin`, `clock`, `random` and `delay` parameters of the
  `FirebaseRemoteConfig` constructor are removed. Migration: `FirebaseRemoteConfig.test`.
- `ValueSource.valueStatic`, `valueDefault` and `valueRemote` are now `ValueSource.none`, `defaults` and `remote`.
- `fetch` and `fetchAndActivate` take `fetchTimeout` per call, as the constructor does (it was `timeout`).
- `onConfigUpdated` carries updates only. An error event is fatal (`realtime-unavailable`, or a `stream-error`
  that stopped the stream) and is followed by the end of the stream, where it used to leave the stream open
  after a `stream-error`. The problems the stream recovers from (`stream-error` after eight failures,
  `update-message-invalid`, `update-not-fetched`) moved to the new `onRealtimeWarning`. Migration: listen to both
  where you listened to `onError`; `cancelOnError` is safe on `onConfigUpdated` now.
- The `FirebaseInstallations` constructor argument `headers` is replaced by `androidPackage`, `androidCert` and
  `iosBundleId` (see `firebase_installations_dart`), and `KeyValueStore` has `remove` (a store you implement must
  add it).
- `FirebaseRemoteConfig.isClosed` reports whether `close()` ran. `fetch`, `activate`, `fetchAndActivate`, `reset`
  and `setCustomSignals` called after `close()` throw a `StateError` instead of failing with `remote-config-closed`,
  which now means only a call in flight when the instance closed; reads keep answering. A second `close()` returns
  the future of the first. Migration: catch `StateError` (or check `isClosed`) where code matched
  `remote-config-closed` on a call made after `close()`. `isClosed` is also true once the app is deleted, before its
  `onDeleteApp` event, and a call made then throws the `StateError` and closes the instance.
- `FetchResult` and `RemoteConfigFetchStatus` may gain values in a minor release: a `switch` over them needs a
  `default` (or wildcard) branch.
