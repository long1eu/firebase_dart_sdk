## 0.2.1

- Documentation: a write issued in a listener of the plugin's `authStateChanges()`, `idTokenChanges()` or
  `userChanges()` can still be queued for the previous user, when the event reaches the listener before the
  plugin's `idTokenChanges()` event reaches the provider (the auth-state event came first, or the listener was
  registered before the provider). `await FlutterFireBridge.waitForCurrentUser()` at the start of such a listener;
  waiting for `authStateChanges()` is not enough. No change of behaviour in this package.
- Requires `cloud_firestore_dart` 0.4.5, which has the fix for requests made in an auth listener.

## 0.2.0

- **Breaking, security:** a `FlutterFireAuthTokenProvider` made for a `FirebaseAuth` has the identity of its app,
  or it is not made (#485). Until now a provider whose app gave no identity was made anyway and "did not use the
  identity": it kept serving after its app was deleted, with the user of the next app of the name.
  - The constructor, `FlutterFireBridge.firestore` and the default user of `useAuthForAdapters` throw a
    `FirebaseException` with the code `unsupported-core` when `firebase_core` has the app but its `app()` returns a
    new object at each call and there is no JavaScript app of the name (a fake of `FirebasePlatform`: return the
    same object for as long as the app lives), or when the app that identifies the name has another name or other
    options than the app `Firebase.app` returns.
  - A `FirebaseAuth` whose `app` cannot be read is refused with its own error. Drive the provider from a fake with
    `FlutterFireAuthTokenProvider.fromSource`.
  - A `FirebaseAuth` whose app no longer exists is refused with `no-app`. Until now the provider was made, closed
    from the start.
  - `FlutterFireBridge.firestore` closes the provider it finds in an existing `firebase_app_dart` app when the
    FlutterFire app of that provider has other options than when the provider was made. This check runs at the
    next `FlutterFireBridge.firestore`, not at the next token: a provider that nothing passes there again is
    checked by the identity of its app only.
  - `FlutterFireBridge.firestore` throws a `StateError` when the provider it finds was made for another FlutterFire
    app: two apps whose names differ only in surrounding spaces, or a later call with another `auth:`. Until now it
    returned a Firestore that ran as the user of the first app.
  - `FlutterFireBridge.app`, `FlutterFireBridge.waitForCurrentUser` and `dartAppFor` throw a `StateError` in the
    same case. `firebase_app_dart` keeps a name without leading and trailing white space, so the FlutterFire apps
    "x" and " x" map to one `firebase_app_dart` app: it belongs to the app it was first asked for through this
    package, and a call for the other one is refused, by these three and by `FlutterFireBridge.firestore` (also
    with the `auth:` of the first app). Until now `FlutterFireBridge.app(app: spaced)` returned the app of "x" with
    its token provider, and `waitForCurrentUser(app: spaced)` waited for the user of "x". When the
    `firebase_app_dart` app was not made by this package and both FlutterFire apps exist, the calls are refused for
    both: nothing says which of them it serves.
  - A provider from `fromSource` is not checked in either way.
  - Requires firebase_core ^5.1.0, firebase_core_platform_interface ^8.1.1 and firebase_auth ^7.0.1 (was 3.x to
    5.x, 5.x to 8.x, 5.x to 7.x).
  - Not closed: two apps of one name with equal options in two cores cannot be told apart.

  Nothing is made in the refused cases. The cores of FlutterFire and of this repository are not affected.
- `FlutterFireBridge.firestore` disposes the provider it made when the `firebase_app_dart` app then cannot be
  created (options without an app id, for example). Until now that provider went on listening to the
  `FirebaseAuth`.
- The identity of an app comes from the new internal package `_flutterfire_app_binding`, which
  `firebase_auth_dart_platform` uses too; the copy this package had is gone.

## 0.1.9

- `FlutterFireAuthTokenProvider.getAccessToken` returns an `IdTokenResult`, the new name of `GetTokenResult` in
  `firebase_app_dart` 0.3.0.
- Requires firebase_app_dart ^0.3.0.

## 0.1.8

- Requires cloud_firestore_dart >=0.4.0 <0.5.0.

## 0.1.7

- README: the status line no longer names a version; the CHANGELOG lists what each version changed.

## 0.1.6

- `FlutterFireBridge.useAuthForAdapters()`: one call at the start of `main` makes the user of the official
  `firebase_auth` the default user of the Firestore, Storage and Realtime Database platform packages of this
  repository (it registers with `HostAuth` of `firebase_app_dart`; needs the release that has it). No
  `tokenProviderFor` is needed then. `shareUserWithAdapters` opts a FlutterFire app out; the opt-outs of all
  registrations add up (an app that `FirebaseAuthDart.use(shareUserWithAdapters: ...)` opted out stays out).
- `FlutterFireAuthTokenProvider.getAccessToken` waits for the first report of the plugin (`ready`, up to
  `userChangeTimeout`) while nobody is signed in yet, instead of throwing `FirebaseNoSignedInUserException` at
  once: on the web the stored session is restored only then, and a request issued at start went out without the
  user. A source that never reports delays that first answer by `userChangeTimeout`; later calls do not wait
  again.

## 0.1.5

- **0.1.4 was retracted on pub.dev.** Its check on the web could create a `FirebaseAuth` while
  `FirebaseApp.delete()` was under way, which the next apps of the name then inherited (#346, below), and its
  first line claimed more than it did. Use 0.1.5.
- **A provider never asks a `FirebaseAuth` that `firebase_auth` has disposed, on any platform.** Before each use
  of the `FirebaseAuth`, a provider bound to its app (see below) also checks, with the lookup that creates
  nothing, that its `FirebaseAuth` is still the one `firebase_auth` keeps for the app name; when it is not, the
  provider is closed. Until now only the web did this. Off the web a provider used while `FirebaseApp.delete()`
  disposed the services of its app (the app still there) read `currentUser` of the disposed object, which set it
  up again for the app being deleted: with the pure-Dart Auth of this repository that made an Auth client for
  that app, which the next app of the name then used, with the API key of the deleted app. When the lookup
  cannot tell, the identity of the app decides, as before. Cost: a provider made on a fake `FirebaseAuth` whose
  `app` names a real app (one that the `firebase_core` implementation returns as the same object each time) is
  closed off the web too, as it already was on the web: the fake is not the object `firebase_auth` keeps.
- **Correction of 0.1.4.** Its first line said that a `FlutterFireAuthTokenProvider` that outlives its
  `FirebaseApp` no longer gives tokens. That was not true in every case, and 0.1.4 itself made one case worse
  (#346):
  - On the web, the check that 0.1.4 added asked `FirebaseAuth.instanceFor(app: Firebase.app(name))`. Run while
    `FirebaseApp.delete()` was still under way (when `uid`, `isClosed` or `getAccessToken` was read, when a
    provider was built, or when the stream of an idle provider ended), it made `firebase_auth` create a
    `FirebaseAuth` for the app being deleted. `firebase_auth` keeps that object for the name: the next app of
    the name gets it as its own, and so does the one after. With the pure-Dart Auth of this repository,
    `FirebaseAuth.instanceFor` of the third app then showed the user of the second; with the official
    `firebase_auth_web`, a provider made in the second app kept that user's uid in the third. 0.1.4 listed this
    as a known gap and said the provider was closed all the same; the harm was to the apps after it.
  - Whoever made such a `FirebaseAuth` (the check, the bridge, or app code), a provider made on it in the
    second app stayed open in the third: it kept the uid of the second app's user and, with the pure-Dart Auth,
    gave the token of the third app's user. Off the web the provider was only closed when `idTokenChanges()`
    ended, which this object's stream does not do.
- **Nothing in this package creates a `FirebaseAuth` any more, except the bridge for the current app.** The
  check asks `firebase_auth` for the object it keeps with an app that answers its name once and throws at
  anything after it: `firebase_auth` (5.0.0 to 7.x, read in their source) returns the kept object, or throws
  before it stores a new one. Once per process, before the first lookup, the package checks that the installed
  `firebase_auth` behaves so (twice, under a name no app can have). When it does not, or a lookup does
  something else, nothing is concluded from it: such an answer never closes a provider.
- **A provider is bound to the platform app of its name**, on every platform: the object of the
  `firebase_core` implementation when two lookups return the same object (the native plugins, the Dart cores of
  this repository, also on the web), otherwise the JavaScript app of `firebase_core_web` (`getApp(name)`,
  compared with `===`). Before each use of the `FirebaseAuth`, at each event and when the stream ends, the
  provider is closed when the app of that name is gone or is another one: a provider made in the second app is
  closed in the third, whoever made its `FirebaseAuth`. A provider made when no app of the name exists is closed
  from the start, without asking the `FirebaseAuth`. When `auth.app` cannot be read (a fake `FirebaseAuth`) or no
  lookup gives the same object twice (a fake `firebase_core`), the identity is not used and the rules of 0.1.4
  apply, with the lookup that creates nothing; on the web, when that lookup is not usable either, the end of the
  stream closes the provider.
- Off the web a provider closed because its app is gone or replaced cancels its subscription to
  `idTokenChanges()`. On the web it still drops it.
- `FlutterFireBridge.firestore` makes a `FirebaseAuth` only for the app of the name that exists now
  (`Firebase.app(name)`), and throws a `StateError` when no app of the name of `app` exists, or when the one
  that exists has other options (`app` was deleted and another created under its name).
- Adds the dependency `firebase_core_platform_interface` (`>=5.0.0 <9.0.0`).
- Tests: the delete window on the VM (both phases of a delete, a core that removes the app first and one that
  removes it last, a provider used in the same turn as `delete()`; the next app of the name must have a
  `FirebaseAuth` and an Auth client made for it) with the pure-Dart Auth, and in Chrome with `firebase_core_web` and either the official
  `firebase_auth_web` or the pure-Dart Auth (`test/web`, run with `--platform chrome`; it loads the JS SDK
  from gstatic).
- **Limits that remain.**
  - When app code (or another plugin) first uses `FirebaseAuth` while `FirebaseApp.delete()` runs, that object
    is still the `FirebaseAuth` of the next apps of the name; this package cannot see that use when it happens.
    With the pure-Dart Auth, `FirebaseAuth.instanceFor` of the third app then still shows the user of the
    second. The fix belongs to `firebase_auth_dart_platform` (A1 of the design for #346) and is still open.
    With the official `firebase_auth_web` that object follows the current app of the name.
  - The bridge cannot see that `app` is being deleted while its services are disposed (the app is still
    there then): called in that moment, it creates the `FirebaseAuth` described above.
  - A `FirebaseAuth` of a deleted app that app code keeps and uses still shows the current user of the app of
    that name, as in `firebase_auth`. Unchanged.
  - The close still comes with the next use of the provider, not at the moment of the delete.

## 0.1.4

- **Security: a `FlutterFireAuthTokenProvider` that outlives its `FirebaseApp` no longer gives tokens.** After
  `FirebaseApp.delete()`, `firebase_auth` (checked with 6.7.1 and later) attaches the disposed `FirebaseAuth` object to the next
  app of the same name, and fetches the ID token of whoever is signed in there. A provider that was still in use
  (a `firebase_app_dart` app kept after the delete, or the default app after a delete that failed) could so send
  the Firestore requests of its last user with the token of another user, or wait 10 seconds and time out. Now:
  - The provider is closed for good when `idTokenChanges()` ends, which is what the plugin does when the app is
    deleted, and when `dispose()` is called. A closed provider has no `uid`, `onTokenChanged` emits a sign-out
    and ends, and `getAccessToken` and `waitForCurrentUser` throw the new `FlutterFireAuthProviderClosedError`
    (a `StateError`) at once. The new `isClosed` tells. A provider that is closed while nobody is signed in
    keeps answering "no user" (`FirebaseNoSignedInUserException`), so requests that need no user still work.
  - On the web the end of `idTokenChanges()` does not close the provider: `firebase_auth_web` also ends that
    stream when other listeners of `idTokenChanges()` and `userChanges()` cancel, with the app alive. There the
    provider listens again (Firestore can hear one extra token-refresh event then), and is closed when its
    `FirebaseAuth` is no longer the one of its app: no FlutterFire app of that name exists, or
    `FirebaseAuth.instanceFor` returns another object for it, as it does after a delete and a new
    `initializeApp` with the same name. The provider looks before each use of the `FirebaseAuth` (`uid`,
    `isClosed`, `getAccessToken`, `waitForCurrentUser`, the end of the stream) and never asks one that was
    replaced: on the web, that would cut the listeners of the new app off `authStateChanges()`,
    `idTokenChanges()` and `userChanges()`. Known gaps on the web: the close comes with the next of those calls,
    not at the moment of the delete (`firebase_auth_web` sends nothing then); older versions of `firebase_auth`
    (6.7.1 and later were checked) can keep the `FirebaseAuth` object across a delete, and the provider is then
    not closed by a delete and a new app of the same name; and a check that runs while `FirebaseApp.delete()` is
    still under way makes `firebase_auth` create a `FirebaseAuth` for the app that is being deleted (the
    provider is closed all the same).
  - On the web the provider never cancels its subscription to `idTokenChanges()`, also in `dispose()`: it
    drops it and ignores its events. The cancel handler of `firebase_auth_web` would close the streams of a new
    app of that name, and with the app alive it can throw an uncaught `Unexpected null value`. What is
    left behind is one listener chain on the plugin's stream per disposed (or closed) provider, per app name.
    `fromSource` still cancels in `dispose()` on every platform: on the web, do not pass it
    `FirebaseAuth.idTokenChanges()`.
  - A token is only returned for the user it names. The provider compares the `sub` claim of the ID token with
    its `uid` instead of trusting `FirebaseAuth.currentUser`; a token of another user is dropped, and a token
    of `firebase_auth` that names no user throws a `StateError`. With `fromSource`, a token that is not a JWT
    passes as before.
- Changed, for tests: a mock of `FirebaseAuth` given to the `FlutterFireAuthTokenProvider` constructor must
  return ID tokens that are JWTs with a `sub` (or `user_id`) claim equal to the uid of the user, as the plugin
  and the Auth emulator do. An opaque string such as `'token'` now gets a `StateError` from `getAccessToken`.
  Use `FlutterFireAuthTokenProvider.fromSource` for such a mock. On the web (tests that run in Chrome), a
  mock of `FirebaseAuth` given to the constructor is closed from the start, because it is never the object
  that `FirebaseAuth.instanceFor` returns: use `fromSource` there too.
- Changed: after `dispose()`, `getAccessToken` throws instead of answering for the last user.
- `FlutterFireBridge.firestore` throws a `StateError` for a `firebase_app_dart` app whose provider is closed:
  delete that app and call it again.

## 0.1.3

- `FlutterFireLimitedUseAppCheckProvider`: the bridge with `getLimitedUseToken`. It extends
  `FlutterFireAppCheckProvider`, implements `LimitedUseAppCheckTokenProvider` of `firebase_app_dart` and takes
  `FirebaseAppCheck.instance.getLimitedUseToken` as a third argument. A null or empty answer, or a throw, is
  reported with the placeholder token. `FlutterFireAppCheckProvider` itself gives no limited-use token, and
  nothing sends the session token in its place.
- Changed: when the plugin throws or returns no token, `getToken` reports the failure with the placeholder token,
  so the request carries the placeholder in `X-Firebase-AppCheck` where it carried no header before. A backend
  that enforces App Check rejects both; one that does not accepts both.
- Changed: a null (or empty) token on `onTokenChange` is no longer forwarded. The stream carries new tokens only.
- Requires `firebase_app_dart` 0.2.3.

## 0.1.2

No code change. A shorter package description (it was 190 characters, which pub.dev scores as too long).

## 0.1.1

No code change. The constraint on `cloud_firestore_dart` is `>=0.2.0 <0.4.0` instead of `^0.2.0`, so that the
package can be used with `cloud_firestore_dart` 0.3.0. It compiles against 0.2.0 and 0.3.0.

## 0.1.0

First version, built against the 0.2 API of `cloud_firestore_dart` and `firebase_app_dart`.

- `FlutterFireBridge.firestore()`: a `cloud_firestore_dart` `FirebaseFirestore` instance for a FlutterFire app
  (default `Firebase.app()`) and the user of its `FirebaseAuth`, in one call.
  `FlutterFireBridge.app()` returns the `firebase_app_dart` app alone, and
  `FlutterFireBridge.waitForCurrentUser()` waits until Firestore follows the plugin's current
  user after a sign-in or a sign-out.
- `firebaseOptionsFromFlutterFire` and `dartAppFor`: the `firebase_app_dart` options (every field
  but `recaptchaSiteKey`) and app for the options and the name of a FlutterFire app.
- `FlutterFireAuthTokenProvider`: an `AuthTokenProvider` of `firebase_app_dart`, backed by
  `firebase_auth`. It follows `idTokenChanges()` (sign-in, sign-out, user switch, token refresh),
  forwards `forceRefresh` to `User.getIdToken`, throws `FirebaseNoSignedInUserException` when
  nobody is signed in, and drops a token fetched for a user that was replaced meanwhile.
- `FlutterFireAppCheckProvider`: an `AppCheckTokenProvider` of `firebase_app_dart`, from the
  `getToken` and `onTokenChange` of `firebase_app_check` (passed in; this package does not
  depend on `firebase_app_check`).
- Requires Dart 3.8 and Flutter 3.32 or later; `firebase_core` 3 to 5 and `firebase_auth` 5 to 7.

Verified with unit tests and fakes of the plugins only. Nothing was run in a Flutter app with
the real plugins or against a real Firebase project.
