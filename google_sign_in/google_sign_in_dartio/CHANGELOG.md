## 0.3.3

- No change in the API. Requires secure_flow ^0.5.0.

## 0.3.2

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
