## 0.2.4

- No change in the API: the adapter maps the renamed `RemoteConfigFetchStatus.throttle` and
  `ValueSource.valueRemote` of `firebase_remote_config_dart` 0.2.0.
- Requires firebase_app_dart ^0.3.0 and firebase_remote_config_dart ^0.2.0.

## 0.2.3

- A/B Testing: `use(analyticsFor: ...)` gives each app a `RemoteConfigAnalytics` connector (now exported), passed to
  its `FirebaseRemoteConfig` as `analytics`. After an activate that changes the template, the connector receives the
  experiment variants (user properties `firebase<experimentId>`) and the event `set_firebase_experiment_state`; the
  README shows one built on `firebase_analytics_dart_platform`. Without it (the default) nothing changes: the
  experiments reach no Analytics.
- `FirebaseRemoteConfigDart.installationIdFor(app)` answers the Firebase installation id the app's fetches send as
  `app_instance_id`, for the `firebaseInstallationId` of `firebase_analytics_dart`'s gtag transport, which sends it
  as `_fid` as the Firebase JavaScript SDK does.

## 0.2.2

- `useDartCore: true` no longer replaces a `firebase_core` implementation that is already in place: like the
  default, it installs the pure-Dart core only over the method-channel one. Before, it replaced any core but this
  package's own, so with two adapters of this repository in one app (Firestore and Storage, say) the second
  `use(useDartCore: true)` dropped the first one's core and the apps made on it. Every FlutterFire adapter of this
  repository now follows the same rule: the first to install a core keeps it, and all of them see the same apps.
- The read of the app's identity at `Firebase.initializeApp` (Android) is `readAppIdentityAtInitializeApp` of
  `firebase_app_identity` (`^0.1.2`), not a copy in this package; the behaviour is unchanged.

## 0.2.1

- README: the status line no longer names a version; the CHANGELOG lists what each version changed.

## 0.2.0

- **Breaking:** registers itself on Windows and macOS too (a `dartPluginClass` for both). Listed as a direct
  dependency, it replaces the native implementation inside `firebase_remote_config`, which should leave the build (proven on Windows only; not yet run on macOS), with no code in
  `main()`; `firebase_core` stays native. As a transitive dependency the native one still wins, and the app calls
  `use()` as before. Not run on macOS yet.
- On Android, `use()` has `Firebase.initializeApp` first read the app's package name and signing SHA-1 through
  `firebase_app_identity` (new dependency) and pass them to `FirebaseOptions.setAndroidApp`, once, so that an API key
  limited to the app accepts the requests. The app no longer calls `AppIdentity.setAndroidApp()` itself; it calls
  `use()` before `Firebase.initializeApp`. Nothing changes on other platforms or under `flutter test`.

## 0.1.0

- First version: an implementation of `FirebaseRemoteConfigPlatform` (the platform interface of the official
  `firebase_remote_config` plugin) on top of `firebase_remote_config_dart` and `firebase_installations_dart`, so that
  an app keeps the official API: `fetch`, `activate`, `fetchAndActivate`, `ensureInitialized`, the getters, `getAll`,
  `setConfigSettings`, `setDefaults`, `setCustomSignals`, `lastFetchTime`, `lastFetchStatus` and `onConfigUpdated`
  (realtime, on every platform).
- Registers itself on Linux; `FirebaseRemoteConfigDart.use()` selects it on any other platform. Under `flutter test`
  the registration leaves `firebase_core` alone.
- A small pure-Dart `firebase_core` implementation, installed on Linux only while `firebase_core` has no other one.
- One Installations and one Remote Config client per app, sharing one store per isolate by default (a file store
  under the application support directory on the VM, IndexedDB on the web); `use(store:)` replaces it, and
  `use(httpClient:)` serves both clients.
- The clients are on a `firebase_app_dart` app of the package's own, without a token or App Check provider (Remote
  Config sends neither). The app with the FlutterFire app's name, which the Firestore, Storage and Realtime Database
  platform packages use, is never created, used or changed by the Remote Config calls, so the order in which an app
  first uses the products does not matter. (The `firebase_core` implementation above deletes it with the FlutterFire
  app, as that of the other packages does.)
- Deleting the FlutterFire app closes the clients and ends `onConfigUpdated`, on every platform. While the delete
  runs, calls that need the clients throw `internal`, except `setDefaults` and `setConfigSettings`, and except on an
  instance first created in that window; after it, `firebase_core`'s `no-app`. An app created again under
  the name, also with other options, gets new clients. With the same options it keeps the stored config, custom
  signals and installation id.
- `setDefaults` and `setConfigSettings` complete once the state stored by an earlier run is loaded, so the getters
  after them answer with the activated values. They wait at most two seconds in all, and a store that fails or hangs
  does not make them fail. A read before any await answers from the defaults.
- Every error that leaves the adapter is a `FirebaseException` of the plugin `firebase_remote_config` with an
  interface code (anything unclassified is `internal`), except `no-app` of `firebase_core`. `onConfigUpdated` reports
  errors through its stream, which stays open after them; only `realtime-unavailable` and the client's close end it.
