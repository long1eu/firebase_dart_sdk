## Unreleased

- Security, through `firebase_auth_secure_storage_flutter`: a sign-out is no longer undone at the next start when
  neither the old session file nor the marker of the secure store can be written (both in a read-only directory).
  The secure store then keeps an entry that names the copy that was signed out (its SHA-256); see that package's
  changelog. Moving a session out of the old file reads the store once more.
- Fixed: on the web, a sign-in whose session the browser's storage refuses (a full `sessionStorage` or
  `localStorage`, a storage the browser blocks) is kept in memory, as documented. Before, the sign-in failed with the
  browser's error: `FallbackStorage` caught only a Dart `Exception`, and what a browser throws is a JS object that is
  neither an `Exception` nor an `Error`. A Dart `Error` of the storage is still thrown.
- `useAuthEmulator` keeps the scheme of a host that starts with `http://` or `https://`, as `firebase_auth_web` does:
  `useAuthEmulator('https://my-proxy.example', 443)` for an emulator behind an HTTPS proxy. Before, it failed with
  `argument-error`. A host with user info, a path, a query or a fragment still does.

## 0.6.0

- The web storage follows `firebase_auth_providers_dart` (see that package's changelog): with the
  default `BestWebAuthStorage` a busy IndexedDB at start no longer moves the app to `localStorage`,
  and a sign-in or sign-out made meanwhile is kept under a marker instead of in memory.
  `FallbackStorage` passes the conditional write of an `ObservableAuthStorage` on.
  - Breaking: a token refresh whose new refresh token cannot be stored because IndexedDB is busy
    now throws the error of the storage each time, until IndexedDB answers; the first refresh
    after that stores it. Before, the
    storage went to memory for the rest of the run and stopped following other tabs.
- **Breaking, security:** every auth instance has the identity of its app, or it is not made (#346). Until now a
  core that gave no identity kept "the earlier behaviour", one client per name until `FirebaseAuth` was disposed:
  the next app of the name, also one with other options, was served with the user and the API key of the earlier
  one. That fallback is gone:
  - `FirebaseAuth.instanceFor(app: app)` (at its first call), `userAuthFor(app)`, `validatePassword(app, ...)`,
    `DartFirebaseAuth.forApp(app)` and the default user of the product adapters throw a `FirebaseException` with the
    new code `unsupported-core` when `firebase_core` has the app but its `app()` returns a new object at each call
    and there is no JavaScript app of the name. That is a fake of `FirebasePlatform` in a test (return the same
    object from `app()` for as long as the app lives), or a `firebase_core_web` that no longer publishes the
    JavaScript SDK the way 2.18 to 4.3.0 do: the web then fails at the first auth call, it does not sign anybody in.
  - When `Firebase.app(name)` throws something other than `no-app` or `not-initialized`, that error is rethrown as
    it is (the instance was built from the passed `app` before), and the instance there was for the name is retired
    when its own lookup of the app fails too.
  - A lookup that fails once while an instance is being made fails that call; the instance no longer lives on
    without an identity.
  - The identity must be of the app `Firebase.app(name)` returned, the one the client is built from: the app that
    identifies it (the app of `FirebasePlatform.instance`, on the web the JavaScript app) must have the same name
    and options (the JavaScript app: the same API key and app id, where one its config does not have is the empty
    string, as `firebase_core_web` reads it), else `unsupported-core`. Until now, when
    `FirebasePlatform.instance` was replaced after `Firebase` first used another core and both had the name, or
    when a fake core ran in a page that had a JavaScript app of the name, the identity followed that other app,
    stayed current while the app of `Firebase` was deleted and made again, and the next app got the earlier client.
  - An instance is reused only for an app with the options its client was built from (a copy kept when it was made,
    not the options of the app object read again). This check runs in `DartFirebaseAuth.forApp` only, that is at
    `userAuthFor`, `validatePassword`, the default user of the product adapters and the first
    `FirebaseAuth.instanceFor` of an app: an instance whose identity is still current and whose app has other
    options by then is retired there, a new one is made, and the retired one throws `no-app` from then on. A
    `FirebaseAuth` of `firebase_auth` that already holds its instance does not pass there: it is checked by the
    identity only, at each call, and keeps its user until one of the calls above is made for the name.
  - Not closed: two apps of one name with equal options in two cores (a replaced `FirebasePlatform.instance`, or a
    fake core next to a JavaScript app with the same API key and app id) cannot be told apart. The identity then
    follows the other app: while that one lives, the instance survives a delete of the app of `Firebase` that did
    not go through `FirebaseApp.delete()`, until the options check above meets an app with other options.

  In each case nothing is made or cached, and `storageFor` and `oauthProvidersFor` are not called. The cores of
  FlutterFire (method channel, web) and of this repository are not affected.
- The identity code moved to the new internal package `_flutterfire_app_binding`, which
  `cloud_firestore_dart_flutterfire` uses too (#485). No change of behaviour.

## 0.5.0

- The web reCAPTCHA verifier builds its request with `RecaptchaRequest.v2` of the next `secure_flow` release (the
  unnamed constructor is gone there), so this release needs that `secure_flow`. A site key from the server that is
  not made of letters, digits, `-` and `_` is now refused before the widget is rendered. No change in the API.
- Breaking: `useAuthEmulator` goes through the error conversion of the other members and completes once the client has
  read the storage again for the emulator. Once the instance was used (a request, `signOut`, `setPersistence`) it
  throws `emulator-config-failed`; a bad host is `argument-error` (it was a raw `ArgumentError`). A stored session is
  bound to the backend that issued it (see the CHANGELOG of `firebase_auth_providers_dart`): with an emulator session
  stored, `useAuthEmulator` right after `FirebaseAuth.instanceFor` completes signed in as that user; a session of the
  real service is not restored for the emulator, not sent to it and stays stored. Call `useAuthEmulator` first, before
  any `await`.

## 0.4.0

- Linux: a keyring prompt nobody answers no longer freezes the app at the first use of the default storage. The fix is
  the keyring gate of `firebase_auth_secure_storage_flutter` (see its CHANGELOG): the probe of the default storage
  waits for it at most 60 s, and a gate that times out, finds the keyring locked, meets a dismissed prompt or fails
  is an unavailable store, so the run keeps its sessions in memory with the one line (code `KeyringTimeout`,
  `KeyringLocked`, `KeyringUnreachable` or `KeyringGateFailed`). The rules of the default storage are unchanged: a
  sign-in in such a run marks nothing, a sign-out marks `sign-out`. New way into a known residual: a user who answers
  the prompt later than 60 s is signed out for that run although the keyring holds his session; if another account
  signs in during it and nobody signs out, the next start restores the earlier session. Over an app's own
  `SecureAuthStorage`, a first read now waits for the gate too (the prompt, or 60 s and then an error in
  `authStateReady()`), and a sign-out that meets the timeout throws and is retried as before. Requires
  firebase_auth_secure_storage_flutter ^0.1.6.
- Renamed `FirebaseUserAuth` to `FirebaseAuth` (matching FlutterFire).
- Security: no change in this package; the fixes are in `firebase_auth_providers_dart` (see its CHANGELOG:
  a refused write of `setPersistence`, a sign-out after a refused write, what is known of each storage,
  `User.delete()` in flight at `FirebaseApp.delete()`). Their cases are tested here behind `FallbackStorage`.
  Known, and left as it is: when the store refused the session (it is kept in memory) and the Firebase app is
  deleted while `User.delete()` is in flight, the delete that follows goes to the store and also removes a
  session that another instance or tab has stored there since.
- `FirebaseAuthDart.userAuthFor` returns a `FirebaseAuth` of `firebase_auth_providers_dart` 0.6.0 (was
  `FirebaseUserAuth`).
- Requires firebase_app_dart ^0.3.0 and firebase_auth_providers_dart ^0.6.0.

## 0.3.3

- Security: the marker of the default storage now exists on Android and iOS, and a sign-out is recorded in it
  before the secure store is asked, on every platform but the web.
  - Android and iOS: the marker file is `<application support directory>/firebase_auth_dart_platform/`
    `sessions.json.secure` (new dependency: `path_provider`). Until now a sign-out that the store refused threw
    there, and the session came back when the app ended before a retry succeeded; a sign-out in a run where the
    store could not be opened was not recorded at all. Now `signOut()` returns normally once the mark is written,
    and the next start deletes the session before anything is read. It also holds when the app is killed right
    after `signOut()` returned (Android reports the delete as done before it is on disk).
  - A `sign-out` mark now stays until the next session is written: every read deletes the session again. The next
    sign-in deletes the stored session, then marks `secure`, then writes; nothing else replaces a `sign-out` mark.
  - **Changed on Linux, macOS and Windows too:** in a run where the secure store was not used (unavailable, or its
    probe threw), a sign-in no longer marks anything and no longer deletes the app's entry from the old session
    file; only a delete marks (`signOut()`, `User.delete()`, `setPersistence` away from `LOCAL`). The session the
    store holds is restored at the next start with the store, also when another user signed in during the run
    without it and did not sign out. Before, such a sign-in signed the earlier user out for good, which on a phone
    happened in every background start while locked. Do not call `signOut()` or `setPersistence(NONE)` at every
    start: it marks.
  - A session the store refuses after a good probe marks nothing by itself; `FallbackStorage` deletes the stored
    session (and so marks it) unless it is known to be the same user's.
  - The marker reads its whole file at every use and keeps nothing in memory. A damaged file (empty, not JSON, an
    unknown value) counts as `sign-out` for every app and is replaced by `{"*":"sign-out"}`: the users sign in
    again once. A marker that cannot be read, or whose path cannot be found, fails the restore (signed out, nothing
    read or deleted) and keeps a sign-in of that run in memory.
  - Not covered, see the README: the marker directory deleted by the app after a sign-out, a second isolate on the
    default storage, an iOS reinstall (the Keychain keeps a session without a mark), a store that loses both a
    delete and the next write.

## 0.3.2

- `useDartCore: true` no longer replaces a `firebase_core` implementation that is already in place: like the
  default, it installs the pure-Dart core only over the method-channel one. Before, it replaced any core but this
  package's own, so with two adapters of this repository in one app (Firestore and Storage, say) the second
  `use(useDartCore: true)` dropped the first one's core and the apps made on it. Every FlutterFire adapter of this
  repository now follows the same rule: the first to install a core keeps it, and all of them see the same apps.
- Security: a sign-out that the storage refuses is no longer reported as done. Until now the storage wrapper of
  this package (`FallbackStorage`) treated the delete of a sign-out like a failed write of a session: it kept the
  "signed out" in memory, `signOut()` returned normally, and the session stayed in the storage, so the next start
  of the app signed the user in again. After any failed write the sign-out did not reach the storage at all. Now:
  - The delete of `signOut()` and of `setPersistence` away from `LOCAL` always goes to the storage, also after a
    failed write. When the storage refuses it, the call throws what the storage threw (a
    `SecureAuthStorageException` with operation `delete` from the default storage, `internal-error` for the
    `FileSystemException` of a `FileAuthStorage`, the storage's own exception otherwise). The user is signed out
    in memory by then and the streams have emitted null; `setPersistence` leaves the user signed in. The delete is
    tried again at the next `signOut()` or `setPersistence`, and nothing is loaded from that storage in this run
    before it succeeds. **Catch the error of `signOut()` and offer a retry: when the app ends before a retry
    succeeds, the next start restores the session.**
  - The default storage on Linux, macOS and Windows records the sign-out in its marker file and completes it at
    the next read or the next start, so there `signOut()` still returns normally. It throws only when the mark
    could not be written either. On Android and iOS there is no marker: this is the case above, and the gap in bold
    is open there until a durable mark exists for them. Also there, and older than this change: when the secure store cannot be opened at
    the start of a run, a sign-in and sign-out in that run live in memory only, `signOut()` returns normally, and the
    session the store holds (perhaps another account's) returns at the next run that can open it.
  - A sign-in or token refresh whose write fails is still kept in memory and still succeeds. The storage may then
    hold an older session; unless it is known to hold one of the same user, that older session is deleted, so that
    the next start does not restore another account (it starts signed out instead). When this delete fails too,
    the printed line says that the next start may restore the earlier session, and the delete is tried again at
    each later write of the session in this run. An older session of the same user is left alone, so a failed
    token-refresh write in one browser tab does not sign out the others.
  - A sign-out the backend forces (`user-token-expired`, `user-disabled`) keeps throwing that error when the
    storage refuses the delete; the delete is retried as above. Needs `firebase_auth_providers_dart` 0.5, which the
    constraint now requires.
- Security: with the same release of `firebase_auth_providers_dart`, two `signOut()` calls issued together both
  throw when the storage refuses the delete (the second returned normally until now). A tab whose refused sign-out
  was followed by another account's sign-in in another tab follows a fresh sign-in of the first account again.
- Security: `useAuthEmulator(host, port)` passes the host to `firebase_auth_providers_dart` 0.5, whose one emulator
  host rule refuses production hosts of Google or Firebase, names with `_`, IPv6 zone ids and IPv4 addresses not
  written as four decimal parts (see its CHANGELOG). Such a host now throws an `ArgumentError` whose message does not
  repeat it.
- The read of the app's identity at `Firebase.initializeApp` (Android) is `readAppIdentityAtInitializeApp` of
  `firebase_app_identity` (`^0.1.2`), not a copy in this package; the behaviour is unchanged.

## 0.3.1

- `setPersistence` calls the new `setPersistence` of the client (`AuthPersistence` of `firebase_auth_providers_dart`)
  instead of choosing the storage itself; the storages behind each `Persistence` are the same as before. The client is
  created with the app's storage, the tab's `sessionStorage` on the web without `storageFor`, and the persistence a
  reloaded tab starts on.

## 0.3.0

- **Breaking:** registers itself on Windows and macOS too (a `dartPluginClass` for both). Listed as a direct
  dependency, it replaces the native implementation inside `firebase_auth`, which should leave the build (proven on Windows only; not yet run on macOS), with no code in
  `main()`; `firebase_core` stays native. As a transitive dependency the native one still wins, and the app calls
  `use()` as before. Not run on macOS yet.
- On Android, `use()` has `Firebase.initializeApp` first read the app's package name and signing SHA-1 through
  `firebase_app_identity` (new dependency) and pass them to `FirebaseOptions.setAndroidApp`, once, so that an API key
  limited to the app accepts the requests. The app no longer calls `AppIdentity.setAndroidApp()` itself; it calls
  `use()` before `Firebase.initializeApp`. Nothing changes on other platforms or under `flutter test`.
- Needs Flutter 3.38 (that of `firebase_app_identity`).
- **The signed-in user is the default user of the Firestore, Storage and Realtime Database platform packages.**
  `use()` registers this package as the source of the user (`HostAuth` of `firebase_app_dart`): a product package
  that was given no `tokenProviderFor` sends its requests as the user of `FirebaseAuth.instanceFor(app: app)`,
  also when the product is used before `FirebaseAuth`. `tokenProviderFor: (app) =>
  FirebaseAuthDart.userAuthFor(app)` is no longer needed. Opt out per FlutterFire app with
  `use(shareUserWithAdapters: (app) => ...)`; the opt-outs of all registrations add up, so a later
  `FlutterFireBridge.useAuthForAdapters()` does not give the user back to such an app. `use()` now also throws a `StateError` once one of those products was
  used. Requests issued while the stored session is read wait for it (`firebase_auth_providers_dart`); a Firestore
  write issued before the restore ends is still queued for no user: await `authStateChanges().first` before the
  first write of a start. Needs the `firebase_app_dart` release that has `HostAuth`.
- **Security, breaking:** the default storage never writes a session to a file. When the probe finds the secure
  store unavailable (no plugin, no Secret Service, a locked keyring, a macOS build without the keychain entitlement,
  Windows without an interactive logon, no services binding), the session is kept in memory until the program ends
  and the user signs in again at the next start. Before, such a run kept the refresh token in plaintext in
  `sessions.json` (`defaultSessionFile()`). To keep a session file, pass one:
  `FirebaseAuthDart.use(storageFor: (app) => FileAuthStorage(defaultSessionFile()!))`.
- An app that has a `sessions.json` of an earlier version: with the secure store available the session still moves
  into the store and is deleted from the file. With the store unavailable the file is no longer read, and the app's
  entry is deleted from it at the first sign-in or sign-out.
- A sign-in or sign-out that does not reach the secure store (the store is unavailable, its probe failed, or it
  refused the write) is recorded in the marker for every session, not only for one the store already held, and the
  entry of the old file is deleted even when the marker cannot be written: the older session does not come back at
  the next start. A marker that cannot be written no longer fails the write.
- With the secure store available, a marker that cannot be written no longer keeps a session in the old file: after
  a move into the store, and at a sign-out, the app's entry is deleted from the file all the same (a line is
  printed). Before, the plaintext copy stayed, and after a sign-out it moved back into the store at the next start.
- When the secure store already holds a session and the old file still has a copy, the store's is returned and the
  file's copy is now deleted at that read. Before, the file was left alone until the next sign-in or sign-out.
- Not tested on a real locked keyring (TB8 of the design note): the Secret Service job in CI runs the pure Dart
  packages, and the Flutter plugin's native Linux code needs a built Linux app, so the error shapes of a locked
  keyring are taken from the plugin's source.
- One line per process says that the secure store is unavailable, with the platform, the operation, the error code
  and the remedy of the `SecureAuthStorageException`, not its full text.
- No printed line contains the session key any more (it contains the API key), and none prints the text of an
  exception of the plugin or of the app's own storage: the lines about the marker, the old session file, a failed
  move out of it and a failed write show the type of the error, or the text of a file system error.
- Internal names: `SecureDefaultStorage.usesMemory` (was `usesFallback`) and `legacyFile` (was `fallback` and
  `fallbackFile`).
- **Security: an auth client serves only the app it was made for.** Once the app of its name is deleted or made
  again, the client, the user objects and the token provider from it have no user and give no token, at their next
  use. This is about what a client holds in memory: the client of a new app restores, like any new client, the
  session stored under the app's API key and name, as after a restart. The client of a new app of that name is built from the new app's options and storage. When `FirebaseAuth` of
  an app was first used while that app was being deleted, `firebase_auth` keeps that object for the name; it then
  throws `no-app` for every later app of that name until the process restarts.
  The same holds when an app of a name is made while the delete of the earlier app of that name has not returned:
  `firebase_auth` keeps the `FirebaseAuth` of the new app, which serves that app and throws `no-app` for every
  later app of the name until the process restarts. `FirebaseAuthDart.userAuthFor(app)` is not held back by this:
  it returns a new client for each new app. A new client never takes over what an earlier client held in memory;
  like any new client, it restores the session stored under the app's API key and name, as after a restart. Sign
  out before deleting an app whose next user must not be the same.
- **Correction to 0.2.2.** 0.2.2 said that the client of `userAuthFor(app)` is disposed once the app is deleted.
  That held only when the app's `FirebaseAuth` had been used and was disposed with the app. A client of an app
  that only called `userAuthFor`, or one made while an app of that name was being deleted, kept its user.
- A `FirebaseAuth` object kept from a deleted app follows its name to the next app, as with the official
  implementations, and to that one only: after that app is deleted too, every call on the kept object throws
  `no-app`. Ask `FirebaseAuth.instanceFor(app: app)` again for each new app.
- `FirebaseAuth.instanceFor(app: app)` and `userAuthFor(app)` build the client from the app that `firebase_core`
  has under the name of `app` now (its options, `storageFor`, `oauthProvidersFor`), also when `app` is an object
  kept from an earlier app of that name with other options.
- **Breaking:** `FirebaseAuth.instanceFor(app: app)` (at its first call), `userAuthFor(app)` and
  `DartFirebaseAuth.forApp(app)` throw a `FirebaseException` with the code `no-app` when `firebase_core` has no app
  of that name: the app was deleted, or `app` is a fake that was never registered in the core (a test that passes
  such a fake now gets `no-app`). `tenantId` of an instance whose app is gone throws `no-app` too.
- The app an instance was made for is the object `firebase_core` returns for the name; on the official
  `firebase_core_web`, whose Dart objects are new at each call, it is the JavaScript app. A core that offers
  neither (a test fake whose `app()` returns a new object at each call), or whose `Firebase.app(name)` throws
  something other than `no-app` or `not-initialized`, keeps the earlier behaviour: one client per name until
  `FirebaseAuth` is disposed. When `FirebasePlatform.instance` was replaced after `Firebase` first used another
  core and does not have the app, the calls above throw `no-app`: set the core before the first use of `Firebase`
  (in a test, set `Firebase.delegatePackingProperty` too).

## 0.2.3

- Needs `firebase_auth_providers_dart` 0.4.4, which runs the storage calls of every client on one storage key in
  the order they were issued: a write of a client that was in flight when its app was deleted lands before the
  calls of the next client of the app, although each client has its own `FallbackStorage` over the one stored item.

## 0.2.2

- **Security:** needs `firebase_auth_providers_dart` 0.4.3, whose disposed client gives no token. The client that
  `FirebaseAuthDart.userAuthFor(app)` returned has no user and throws from `getAccessToken` once `app` is
  deleted, so a token provider that outlives the app fails its requests instead of sending them for the old
  session. Ask `userAuthFor` again for the new app.
- The `iosBundleId` of the app's options is sent as `X-Ios-Bundle-Identifier` with the API key to Google (an API key
  limited to an Apple app then works), not to the emulator and not by a browser build. For a key limited to an
  Android app, call `FirebaseOptions.setAndroidApp` of `firebase_app_dart` first.
- The constraint on `firebase_app_dart` is `^0.2.4` instead of `^0.2.3`.

## 0.2.1

- Needs `firebase_auth_providers_dart` 0.4.1 and `secure_flow` 0.4.0, the version that adds `ProviderAppException`.
  Through them, the timeout of an OAuth loopback sign-in now bounds the code exchange too, and the `timeout` error
  says that the redirect did not come back or the exchange did not finish. The re-exported `RecaptchaFlow` and
  `InPageRecaptchaPresenter` are unchanged.

## 0.2.0

- Breaking: the package re-exports `secure_flow`, which is now 0.2.0 (new enum values). Needs
  `firebase_auth_providers_dart` 0.4.0 and `firebase_auth_secure_storage_flutter` 0.1.1.

- The id of a `MultiFactorResolver.session` is opaque (`sign-in-<n>`) instead of the backend's pending credential,
  so printing or logging the session shows no secret. `verifyPhoneNumber(multiFactorSession:)` with it still sends
  the SMS of the sign-in through the client's resolver, whose new `session` carries the credential.
- `initializeRecaptchaConfig` reads the project's reCAPTCHA Enterprise configuration through the client
  (it threw `unimplemented`); the requests the project protects then carry a token of the new
  `recaptchaEnterprise` source of `FirebaseAuthDart.use`, by default reCAPTCHA Enterprise in the app's page on
  the web and none elsewhere.
- On the web the `RecaptchaVerifier` renders the reCAPTCHA v2 widget in the page (`InPageRecaptchaPresenter` of
  `secure_flow`): `container`, `size`, `theme`, `onSuccess`, `onError` and `onExpired` map onto it, `render`,
  `verify` and `clear` work, and `signInWithPhoneNumber` and `User.linkWithPhoneNumber` take its token unless
  `use` got an `appVerification`. Elsewhere it still renders nothing.
- Exports `RecaptchaEnterpriseVerification`, `RecaptchaEnterpriseRequest`, `RecaptchaClientType`, `RecaptchaFlow`
  and `InPageRecaptchaPresenter`; depends on `secure_flow` directly.
- On the web the tabs follow each other's sign-outs and sign-ins: the storage wrapper passes on the changes of a
  storage that reports them (`ObservableAuthStorage` of `firebase_auth_providers_dart`, which the default
  IndexedDB/`localStorage` storage and `sessionStorage` are) to the client, and ignores them once a failed write
  moved the session to memory. In front of a storage that does not report changes (the secure store on the other
  platforms) the wrapper is a plain storage, so the client does not read it before storing an update. Needs the
  next release of `firebase_auth_providers_dart`.
- The OAuth credentials the shim hands out (`UserCredential.credential`, `FirebaseAuthException.credential`) no
  longer print their access token: their `toString` shows only the provider and the sign-in method. The platform
  interface's `toString` printed the token. `asMap()` is unchanged.

## 0.1.1

- `User.refreshToken`: the client's refresh token while that user is signed in, null for a `User` kept after a
  sign-out or a switch of user. FlutterFire's own `User.toString()` prints it, as on the native platforms.
- Phone sign-in through the client: `verifyPhoneNumber` (`codeSent` with the verification id,
  `verificationFailed`, `codeAutoRetrievalTimeout` after `timeout`; never `verificationCompleted`, since there is
  no instant verification or SMS auto-retrieval outside Android), `signInWithPhoneNumber` and
  `User.linkWithPhoneNumber` (a `ConfirmationResult` whose `confirm` takes the code), `User.updatePhoneNumber`, and
  phone credentials in `signInWithCredential`, `linkWithCredential` and `reauthenticateWithCredential`. Every error
  of `verifyPhoneNumber` reaches `verificationFailed` (`internal-error` for one that is not a
  `FirebaseAuthException`). `linkWithPhoneNumber` throws `provider-already-linked` before any SMS when the user has
  a phone number. The `credential` of `credential-already-in-use` signs in to the account that has the number.
- `FirebaseAuthDart.use(appVerification:)`: the proof of the phone requests, by default the reCAPTCHA v2 page of
  the client, shown by the `presenter` of `use` (the system browser on a desktop without one). With the Auth emulator, or after
  `setSettings(appVerificationDisabledForTesting: true)` (no longer ignored), no proof is sent. `use` also
  registers a `RecaptchaVerifier` factory, so that `signInWithPhoneNumber` without a verifier works; it renders
  nothing, and `RecaptchaVerifier.verify` throws `unimplemented`.
- SMS second factors: `verifyPhoneNumber` with the session of `User.multiFactor.getSession()` (enrolment) or of a
  `MultiFactorResolver` (sign-in), `PhoneMultiFactorGenerator.getAssertion`, and `MultiFactor.enroll` and
  `MultiFactorResolver.resolveSignIn` with the assertion.
- The real-project harness has `phone` and `sms` steps for a test phone number of the console
  (`AUTH_HARNESS_PHONE_NUMBER`, `AUTH_HARNESS_PHONE_CODE`; skipped without them).
- Tested with unit tests against a fake backend; the emulator tests and the harness steps are written but were not
  run.
- On the web the default storage of the sessions is `BestWebAuthStorage` of `firebase_auth_providers_dart`
  (IndexedDB, else `localStorage`, else memory) instead of memory, so the user stays signed in after a reload. A
  session an app kept in `localStorage` under the same key moves to IndexedDB at the first read.
- `setPersistence` on the web: `LOCAL` and `INDEXED_DB` keep the session in the storage of the app (that default, or
  `storageFor`). `SESSION` keeps it in the tab's `sessionStorage` (`WebAuthStorage.session`) when the app passed no
  `storageFor`, and a reloaded tab restores it from there (a `setPersistence(SESSION)` at start keeps it); with
  `storageFor`, `SESSION` is memory as before. `NONE` is memory. Elsewhere nothing changes (`SESSION` is memory).
  `FirebaseAuthDart.use(storageFor: ...)` still replaces the default. The web wiring is unit-tested on the VM with
  fakes; the shim has not been run in a browser.

## 0.1.0

- First version: an implementation of `FirebaseAuthPlatform` (the platform interface of the official `firebase_auth`
  plugin) on top of `FirebaseUserAuth` of `firebase_auth_providers_dart`, so that an app keeps the official API.
- Registers itself on Linux; `FirebaseAuthDart.use()` selects it on any other platform. Under `flutter test` the
  registration keeps the sessions in memory and leaves `firebase_core` alone.
- A small pure-Dart `firebase_core` implementation, installed on Linux only while `firebase_core` has no other one,
  so that it can be in one app with `cloud_firestore_dart_platform`.
- Sign-in anonymously, with email and password, a custom token, an email link and the credentials of federated
  providers; account management, action codes, `tenantId`, `languageCode`, the three streams, `useAuthEmulator`,
  and the session kept by one storage object for all apps (`setPersistence` moves it to memory and back; when the
  storage cannot be written, the session stays in memory for the run).
- `FirebaseAuthDart.userAuthFor(app)`: the client behind an app, also a token provider for `cloud_firestore_dart`.
- Not implemented (`FirebaseAuthException` with the code `unimplemented`): provider, popup and redirect flows, phone
  sign-in, multi-factor authentication, token revocation, Play Games and Game Center credentials.
- Multi-factor with an authenticator app (TOTP): `User.multiFactor.getSession`, `enroll`, `unenroll` and
  `getEnrolledFactors`, `TotpMultiFactorGenerator.generateSecret`, `getAssertionForEnrollment` and
  `getAssertionForSignIn`, and `TotpSecret.generateQrCodeUrl`. `MultiFactorResolver.resolveSignIn` finishes a
  sign-in or a reauthentication with a TOTP assertion. `enroll` with a TOTP assertion and no `displayName` throws
  `argument-error`; `TotpSecret.openInOtpApp` and `PhoneMultiFactorGenerator.getAssertion` throw `unimplemented`.
- `signInWithProvider`, `User.linkWithProvider` and `User.reauthenticateWithProvider` run the loopback OAuth flow
  with the providers passed to `FirebaseAuthDart.use(oauthProviders:)`; the scopes and custom parameters of the
  FlutterFire provider are added to the request. `presenter` on `use()` (a `SecurePresenter` of `secure_flow`)
  runs the browser part; it is needed on Android and iOS (without it the calls throw
  `operation-not-supported-in-this-environment`, where they threw `unimplemented` before), and defaults to the
  system browser elsewhere (the URL on stderr over SSH or without a display). A presenter the flow refuses (a web
  view) is `argument-error`. A provider id that was not passed, and the web, throw `unimplemented`. The
  library exports `OAuthLoopbackProvider`, `OAuthAuthorizationCode`, `OAuthCodeExchange`, `SecurePresenter`,
  `SystemBrowserPresenter`, `ConsolePresenter` and `CallbackPresenter`.
- `revokeAccessToken` and `revokeTokenWithAuthorizationCode`.
- An error from the backend is a `DartFirebaseAuthException`, a `FirebaseAuthException` that also has `serverCode`
  and `httpStatus`. Multi-factor errors do not keep them, because `firebase_auth` builds its own class for those.
- `FirebaseAuthDart.validatePassword(app, password)` checks a password against the policy of the project or the
  tenant, also on the emulator. `FirebaseAuth.validatePassword` of `firebase_auth` does not go through the platform
  interface: it asks the production backend itself.
- An `UnsupportedError` of the client is a `FirebaseAuthException` with the code `unimplemented`, and a call after
  the instance was disposed one with `app-deleted`.
- `setPersistence` moves the session with the client's `setStorage`. The session is still kept in memory when the
  storage of the app cannot be written.
- `FirebaseAuthDart.use(oauthProvidersFor:)`: the loopback providers of one app, added to `oauthProviders`; a
  provider with the same id replaces the shared one for that app. Exports `OAuthProvidersFactory`.
- The default storage of the sessions is the secure store of the platform, `SecureAuthStorage` of
  `firebase_auth_secure_storage_flutter` (new dependency), on every platform but the web, which keeps memory. Linux
  builds now need `libsecret-1-dev`, Windows builds the ATL libraries, and the macOS keychain the
  `keychain-access-groups` entitlement.
- A session in the session file (`defaultSessionFile()`) moves to the secure store at its first read (read back and
  compared before the file loses it); when both hold one, the secure store's wins and the file is left alone.
- Before the first operation of a run, a probe writes, reads back and deletes `<namespace>/.probe` in the secure store
  (concurrent callers wait for it). When a step fails with `SecureAuthStorageException.isUnavailable` (no plugin, no
  Secret Service, a locked keyring, a missing macOS entitlement, Windows without an interactive logon), or there is no
  services binding, the run keeps the
  sessions in the session file instead (memory on Android and iOS), and one line per process says so. Other probe
  errors are thrown and the next operation probes again; other errors of the store are thrown and never answered from
  the file; a failed write still ends in memory through `FallbackStorage`.
- The marker of the secure store, `<session file>.secure` (session key to `secure` or `sign-out`, never a token),
  records the apps whose session lives in the store. A marked session is never read from or written to the session
  file: in a run where the store cannot be used (any reason, a locked keyring and Windows DPAPI refusing access
  included) it is kept in memory only, and a sign-in or sign-out there, or a write the store refuses later in a run,
  marks it `sign-out`; the next run that can use the store deletes it there before anything reads it. A copy left in
  the file by a crash during the move is deleted, never restored.
- `storageFor` replaces the default entirely; returning a `FileAuthStorage(defaultSessionFile()!)` keeps the file.
