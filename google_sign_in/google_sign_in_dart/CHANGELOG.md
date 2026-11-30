## 0.4.0 (unreleased)

* **First version under the name `google_sign_in_dart`; it replaces `google_sign_in_dartio`, which
  is discontinued.** To migrate, change the dependency and the import:
  ```yaml
  dependencies:
    google_sign_in_dart: ^0.4.0  # was google_sign_in_dartio
  ```
  ```dart
  import 'package:google_sign_in_dart/google_sign_in_dart.dart';
  // was package:google_sign_in_dartio/google_sign_in_dartio.dart
  ```
  The class names (`GoogleSignInDart`, `Store`) are the same. The entries below 0.4.0 are the
  history of `google_sign_in_dartio`.

A rewrite of the sign-in on `secure_flow`. **Breaking**; read the whole entry.

* **Authorization code with PKCE only.** The implicit flow (`response_type=code token id_token`,
  tokens in a loopback URL) is gone. The sign-in runs on `secure_flow`'s `OAuthFlow`: a loopback
  server on `127.0.0.1` that answers only its own redirect (exact `Host`, the state compared in
  constant time, one answer, a 404 for anything else), never takes an answer after a timeout, and
  shows the browser a launch address instead of Google's URL.
* **The ID token is checked** on every exchange and refresh: `iss`, `aud` (a string, the client
  id), `azp`, `exp`, the nonce of the sign-in, `sub`, and `hd` when `init(hostedDomain:)` asks for
  one. The profile comes from Google's userinfo answer, whose `sub` must match, and the account must
  have an email with `email_verified: true`; otherwise `sign_in_failed`. An exchange without an ID
  token is refused. Nothing is stored or changed in memory before every check passed.
* **`register` breaks**: it now needs exactly one of
  * `clientSecret:` (new), the secret of your **Desktop app** OAuth client: the exchange and the
    refresh go straight to Google. Google does not treat a Desktop client's secret as
    confidential. Never pass the secret of a Web application client.
  * `exchangeEndpoint:`, your server that holds the secret (the JSON contract of 0.3). It must be
    `https`. The ID token comes through your server, so its RS256 signature is verified against
    Google's keys.

  `register(clientId: ...)` alone throws an `ArgumentError`, and so do both together.
* **Android and iOS are no longer supported**: `register` throws an `UnsupportedError` there, and
  the package no longer lists them as plugin platforms. Use `google_sign_in` on mobile.
* **The session is kept in the secret store of the system**, refresh token included: the login
  keychain on macOS, the Secret Service (libsecret) on Linux, files encrypted with DPAPI for the
  user on Windows (`%LOCALAPPDATA%\google_sign_in_dart`), through `secure_flow_store` (pure Dart,
  `dart:ffi`). One value per client id, service `google_sign_in_dart`, account
  `<namespace>/<clientId>`; the namespace is a hash of the program's path, since the store is shared
  by every program of the user. Nothing of the session is written to shared_preferences, which
  keeps only a non-secret mark per client (`DataStorage___<clientId>__secureSession`).
  * The store is probed (a write, read and delete of a probe entry, off the UI isolate) at the
    plugin's first call, never at `register`.
  * No secret store in a run (no libsecret or Secret Service, DPAPI refusing to protect): the
    session lives in memory for that run, and the store is never written or deleted, sign-out
    included. One printed line says so.
  * A store that is there but cannot be read now (a locked keychain or collection, a Secret
    Service that does not answer, a probe that misbehaves): `signInSilently` gives
    `sign_in_failed`, never `sign_in_required`, and nothing stored is changed. The next call asks
    again. An interactive sign-in works, in memory.
  * A sign-out, a disconnect or a sign-in made in a run without the store is recorded in the mark;
    the next start that can open the store deletes the stored session before reading anything. So
    a session you signed out of, or replaced, never comes back.
  * `signOut` records the sign-out first, then deletes. A delete that fails completes with one
    printed line, and the next start finishes it. `signOut` throws `sign_in_failed` only when
    neither worked: the session may then come back.
  * A custom `store:` keeps the plaintext layout below and never receives the refresh token, which
    then lives in memory only (the session outlives the app as long as its access token).
* **Sessions of 0.3** (the per-field keys of shared_preferences) are never read as a session: their
  ID tokens came from the implicit flow and were never checked. At the first start:
  * **macOS and Windows**: a 0.3 refresh token (with its user id) is moved into the secret store,
    read back, and only then deleted from shared_preferences. The first use refreshes it, bound to
    the same account; nothing is revoked and the user stays signed in.
  * **Linux**: the shared_preferences file was world-readable (0644), so the token may have been
    copied. It is revoked (best effort) and deleted, nothing is moved, and **the user signs in
    once**.
  * In a run without a secret store, on any platform, the token is revoked and deleted. In a run
    whose store cannot be read, the keys stay until a start that can move them.
  * The 0.3 access and ID tokens and their expiry and scopes are deleted, never moved; the 0.3 user
    id stays as the login hint. A custom `store:` revokes and deletes the 0.3 refresh token on
    every platform. `signOut` and `disconnect` delete these keys too.
* Refresh: one at a time, with a 60 s margin on the access token; an ID token is handed out only
  while it has more than 60 s left, and `getTokens` refreshes for a new one. Every refresh is
  bound to the account again: through its ID token, or (without one) through userinfo, whose
  `sub` must be the session's and whose email must be verified. `invalid_grant` ends the session
  (`sign_in_required`); another refusal keeps it (`sign_in_failed`). A network error is
  `network_error` and never opens the browser.
* A sign-in, a refresh, `signOut`, `disconnect` and `clearAuthCache` change the session one at a
  time: a result that a sign-out or another sign-in overtook is dropped, never written. A dropped
  sign-in whose code was already exchanged (refused, timed out, overtaken, not saved, or for the
  wrong account) has its new grant revoked, unless it is the grant of the account signed in.
* The browser recovery of `getTokens` must sign in the same account as the session; another
  account is `sign_in_failed`. A token response without `scope` grants only `openid`.
* `signOut` removes this client's session only (0.3.2 removed every client's) and revokes nothing.
  `disconnect` clears the session and the user id first, then revokes the refresh token (or a
  still valid access token) with a POST, also when the store could not be changed. It throws
  `revoke_unconfirmed` (`revokeUnconfirmedError`) when no session was known, when no valid token
  was left, or when only an access token was left and Google did not confirm. A store that cannot
  delete gives `sign_in_failed`. Either way the plugin is signed out; `GoogleSignIn` keeps its
  `currentUser` after a platform call throws, so call `signOut()` again. `clearAuthCache` drops
  the access token only and no longer revokes.
* `requestScopes` runs a full sign-in for the granted and the new scopes with `prompt=consent`
  (Google has no incremental authorization for installed apps) and refuses another account.
  `canAccessScopes` is implemented. `openid email profile` are always requested.
* Errors carry only fixed text, the HTTP status and an allow-listed OAuth error code, never a
  token or the server's `error_description`. The redirect's `access_denied` is
  `sign_in_canceled`.
* `UrlPresenter` is `FutureOr<void> Function(Uri)` and is awaited. A custom presenter receives the
  launch address on `127.0.0.1` and must open it unchanged. Each sign-in waits at least 3 s after
  the browser opened the page (15 s where the system cannot tell which account a connection
  belongs to, such as a sandboxed macOS app).
* `init` and `requestScopes` throw an `ArgumentError` for a scope with a space; `init` also for
  another client id or a malformed `hostedDomain` (it used `assert`).
* Endpoint mode caches Google's keys by `max-age` (5 minutes to a day), fetches them once for
  concurrent callers, and refetches for an unknown key at most once a minute.
* `google_sign_in` is no longer a dependency of the package (the app depends on it).

## 0.3.2 (unreleased)

* Fix: `signOut` removed every value of the app's shared preferences. It now removes only the
  package's own keys (`DataStorage___...`, the same layout in every release, so values written
  by older versions go too). A custom `Store` should do the same in `clearAll`.
* pub.dev now lists Windows and Linux besides Android, iOS and macOS: the package declares itself
  a Dart-only plugin for those five platforms (not web: it needs `dart:io`). Flutter's automatic
  registration calls the new `GoogleSignInDart.registerWith`, which does nothing; the app still
  calls `GoogleSignInDart.register(clientId: ...)`. The library no longer imports
  `package:google_sign_in`, whose platform list hid Windows and Linux; the error codes are the same.
* README: which OAuth client type to create (Desktop app), why Android and iOS client IDs fail
  with `Error 400: invalid_request`, what the `exchangeEndpoint` is, and a setup checklist.

## 0.3.1

* Security: the sign-in no longer prints the token endpoint's response (access and refresh tokens) to the console.

* Moved into the [firebase_dart_sdk](https://github.com/long1eu/firebase_dart_sdk) monorepo, under
  `google_sign_in/google_sign_in_dartio`. No change to the API.

## 0.3.0

* Add ability to create own `Store` to save credentials.

## 0.2.3

* Update `google_sign_in` and `http` dependencies

## 0.2.2+1
* Add pubspec.lock to .gitignore
* Update dependencies

## 0.2.2
* changed discounted shared_preferences_macos to shared_preferences_foundation thanks to https://github.com/TimYusR

## 0.2.1
* Add the option to specify a port for the local server.

## 0.2.0
BREAKING CHANGE:
* added `prompt` argument `select_account`, that forces the users to select user account they want to use

## 0.1.0
* migrate to null-safety

## 0.0.8
* add linux example app
* sign out when the userinfo endpoint returns 401
* if the user info is null but we have a valid token we try to fetch the user again

## 0.0.7

* add requestScopes

Note: `GoogleSignInTokenData` exposes `serverAuthCode` field that should
contain the exchange code from the authorization request. This will
always be null when using this package because we already allow you to
provide a code exchange endpoint witch exposes the code and code
verifier in a trusted environment and encourages not to do the code
exchange on the client.

## 0.0.6

* changed the name from `GoogleSignInPlatform` to `GoogleSignInDart` to match other packages

## 0.0.5

* fix passing the scopes when present 

## 0.0.4+1

* fix logic bug 

## 0.0.4

* add default scopes `openid`, `email`, `profile` 

## 0.0.3

* remove `isDesktop` 

## 0.0.2+1

* update readme 

## 0.0.2

* update readme 
* rename from `google_sign_in_dart` to `google_sign_in_dartio` due to the fact that the name was not available in pub

## 0.0.1

* Initial release.
