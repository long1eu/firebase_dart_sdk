## 0.1.4 (unreleased)

- The constraint on `cloud_firestore_dart` is `>=0.2.0 <0.5.0` instead of `>=0.2.0 <0.4.0`, so that the package
  can be used with `cloud_firestore_dart` 0.4.0.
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
