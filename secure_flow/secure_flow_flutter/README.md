# secure_flow_flutter

Native presenters for [`secure_flow`](https://github.com/long1eu/firebase_dart_sdk/tree/main/secure_flow/secure_flow) in Flutter apps: the provider's own SDK signs the person in
and hands its tokens to an `OAuthFlow`, with no browser and no loopback server. The first one is
**Sign in with Apple** on iOS and macOS (`AppleSignInPresenter`). It is not affiliated with or endorsed by Apple,
Google or Firebase.

Apple does not accept loopback redirect URLs, so the browser flow of `secure_flow` cannot sign in with Apple
(see [docs/auth_client_assessment.md](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/auth_client_assessment.md)). On Apple platforms the system sheet
can, and returns an ID token that Firebase accepts with the raw nonce.

> **Status: 0.1.0, the first release.** Unit-tested with `flutter test` against a fake of the plugin's method
> channel, and with XCTest on macOS and the iOS simulator against the native mappings. The example app builds for
> macOS and the iOS simulator. The owner ran a real Sign in with Apple with the example: on macOS on 2026-11-28 (an
> ID token, the name on the first authorization, and the Firebase sign-in with the raw nonce), and on an iPhone on
> 2026-11-29 (the Apple sign-in works). Needs Flutter 3.44 or later.

## What it supports

| Platform | Sign in with Apple |
|---|---|
| iOS 15 or later | yes, native sheet |
| macOS 10.15 or later | yes, native sheet |
| iPadOS, and iPad apps on Apple silicon Macs | yes (they report iOS) |
| Android, web | no: `canSignIn` is false. Use Firebase's web flow, or a Services ID with a return URL you host |
| Windows, Linux, command line tools | no: no Apple SDK, and Apple refuses loopback redirects |

Older iOS and macOS versions report `canSignIn('apple.com') == false`; so does any platform the native side is
missing on. With the Xcode used to test this package, apps themselves need iOS 15 and macOS 12 at least.

## How to use it

```yaml
dependencies:
  crypto: ^3.0.3                       # the SHA-256 of the raw nonce
  firebase_auth_providers_dart: ^0.7.0 # the Firebase sign-in
  secure_flow: ^0.5.0                  # OAuthFlow
  secure_flow_flutter: ^0.1.0
```

```dart
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow_flutter/secure_flow_flutter.dart';

Future<void> signInWithApple(FirebaseAuth auth) async {
  final AppleSignInPresenter apple = await AppleSignInPresenter.create();
  if (!apple.canSignIn(AppleSignInPresenter.providerId)) {
    return; // not iOS 15+ or macOS 10.15+
  }
  // The raw nonce goes to Firebase only; Apple gets its SHA-256 hash.
  final String rawNonce = base64Url.encode(
    List<int>.generate(32, (_) => Random.secure().nextInt(256)),
  );
  final String hashedNonce = sha256.convert(utf8.encode(rawNonce)).toString();

  final OAuthResult result = await OAuthFlow.authorization(
    providerId: AppleSignInPresenter.providerId,
    authorizationUrl: (String _) => throw UnsupportedError('native only'),
    state: base64Url.encode(List<int>.generate(16, (_) => Random.secure().nextInt(256))),
    scopes: const <String>['email', 'name'],
    rawNonce: rawNonce,
    hashedNonce: hashedNonce,
  ).run(presenter: apple);
  final AppleOAuthTokens tokens = result as AppleOAuthTokens;

  final AppleFullName? name = tokens.details.fullName;
  await auth.signInWithCredential(
    AppleAuthProvider.credentialWithIdToken(tokens.idToken, rawNonce),
  );
  // Only on the first sign-in, and never again: keep it now.
  if (name?.displayName != null && (auth.currentUser?.displayName ?? '').isEmpty) {
    await auth.updateProfile(displayName: name!.displayName);
  }
}
```

The `authorizationUrl` of the flow is never called: a provider app completes the flow itself. The presenter can
also be registered (`SecureEnvironment.current(registered: [apple])`), and `OAuthFlow` then picks it first for
`apple.com`.

### What the presenter does

- **Nonce.** It sends `OAuthAppRequest.hashedNonce` as `request.nonce` and never sends `rawNonce`. A request with
  no hashed nonce, with one that is not 64 lowercase hex digits, or, when the raw nonce is in the request, with one
  that is not the SHA-256 of the raw nonce, fails before the sheet opens. When the token comes back, its `nonce` claim must be the hashed nonce, or the sign-in fails with
  `nonceMismatch`. Firebase then checks the signature and that the raw nonce hashes to that claim.
- **Scopes.** `email` asks for `.email`; `name` (Apple's web scope) or `fullName` asks for `.fullName`; `openid`
  is dropped. Any other scope fails the request (`invalidRequest`).
- **Result.** An `AppleOAuthTokens`, a subclass of `OAuthTokens(idToken:)` with Apple's identity token. `OAuthTokens`
  has no field for the rest, so `tokens.details` is an `AppleSignInDetails`: the stable user identifier, the
  authorization code, and, on the first sign-in only, the email and the name. `OAuthFlow.run` returns an
  `OAuthResult`: match it with `if (result case AppleOAuthTokens(:final details))`. The details are part of that one
  result object, so a late answer of an earlier run cannot be mistaken for the current one.
- **Availability.** `apple.availability` is a `ProviderAppAvailability`: `available`, or why not
  (`unsupportedPlatform`, `unsupportedVersion`, `pluginMissing`); `canSignIn('apple.com')` is true only for
  `available`.
- **Window.** The sheet opens on the window of the Flutter view, when it is in a foreground-active scene (iOS) or
  visible (macOS); otherwise on the key window of a foreground-active scene (iOS) or the main or key window
  (macOS). With none, the sign-in fails with `noWindow` rather than present on a window that may not show.

### Errors

| What happened | What `run` throws |
|---|---|
| The person closed the sheet (`ASAuthorizationError.canceled`) | `SecureFlowCancelled` ("The person cancelled Sign in with Apple.") |
| The app called `cancelPending()` | `SecureFlowCancelled` ("The app cancelled Sign in with Apple.") |
| The run's `cancel` future or timeout came first | `SecureFlowCancelled` or `SecureFlowTimeout` (from `secure_flow`) |
| Not available here, or a provider other than `apple.com` | `SecureFlowRefused` |
| Anything else | `ProviderAppSignInException` (a `ProviderAppException` of `secure_flow`, whose coarse `kind` `firebase_auth_providers_dart` maps to `missing-or-invalid-nonce`, `argument-error` or `internal-error`), with a `reason` (`invalidRequest`, `invalidResponse`, `nonceMismatch`, `notHandled`, `failed`, `notInteractive`, `busy`, `noWindow`, `missingPlugin`, `unknown`) and the numeric `nativeCode` of the `ASAuthorizationError` when there was one |

The messages are written by this package from the reason. The text of the native error is never passed on, and no
message holds a token, a nonce or the authorization code. A missing entitlement, or a device signed in to no
Apple Account, comes back from Apple as `unknown` (native code 1000).

### Timeouts and cancels

When `run`'s timeout or `cancel` future ends the run, the presenter cancels the native sign-in itself (through
`OAuthAppRequest.abandoned` of `secure_flow`, which completes before `run` throws); `apple.cancelPending()` does
the same on demand.

- **iOS 16 and macOS 13 and later:** the cancel closes the sheet (`ASAuthorizationController.cancel()`). The native
  side answers the cancel once the controller reports the sheet gone, and a new sign-in of the same presenter
  waits for that answer instead of meeting a `busy` while the sheet is still closing. The wait is bounded (two
  seconds): if Apple never reports the sheet gone, `cancelPending()` completes all the same, the sign-in counts as
  released, and the native side answers `busy` until the sheet is gone, as on iOS 15.
- **iOS 15 and macOS 12:** Apple has no API for it. The sheet may stay visible until the person closes it (or, if
  Apple never calls back, until the app restarts), and until then a new sign-in fails with `busy` instead of
  opening a second sheet beside it.

What stops a late answer: each method call has its own reply, so the answer of an abandoned sign-in goes to that
call, which `run` no longer listens to; it can never complete a newer sign-in. What the generation number of each
sign-in (in Dart one counter per presenter, started at a random value, and in Swift one per engine) stops is a cancel closing the wrong sheet. A cancel by
`cancelPending()` that arrives after Apple's answer keeps the credential: the sign-in returns it. A run's own
timeout or cancel is different: once `run` has thrown, a result that comes later is dropped.

### The name and the email come once

Apple sends the name and the email **only on the first sign-in of a person to the app**. Later sign-ins have
neither: `fullName` and `email` are null, and the name is not in the ID token. Firebase does not store the name
from the credential either (`AppleAuthProvider.credentialWithIdToken` keeps it on the credential without sending
it). Save it right after the first sign-in, as above with `updateProfile`. To get it again while testing, remove the
app under Settings, Apple Account, Sign in with Apple (or appleid.apple.com, Sign in with Apple) and sign in again.

The email may be a private relay address (`...@privaterelay.appleid.com`).

### Account deletion

Apple requires apps that offer Sign in with Apple and account creation to revoke the tokens when the person deletes
their account. That is the only use of the authorization code (`tokens.details.authorizationCode`): a credential,
single-use, that expires in about five minutes, so never store it. At account deletion, reauthenticate with Apple (the
two-step path: run the `OAuthFlow` with `AppleSignInPresenter` again, then `reauthenticateWithCredential` with the
new ID token and raw nonce) to get a fresh code, call `FirebaseAuth.revokeTokenWithAuthorizationCode(code)` of
`firebase_auth_providers_dart` at once, then delete the user. For a code from iOS or macOS, the app's bundle ID must
be among the bundle IDs of the Apple provider in Firebase (Authentication, Sign-in method, Apple). Do not log or send
the code elsewhere. `AppleSignInDetails.toString()`, `AppleOAuthTokens.toString()`
and every error of this package leave out the code and the identity token.

## Setup

### Apple Developer

1. **App ID.** An explicit App ID for the app's bundle identifier (for example `com.example.app`) with the
   **Sign in with Apple** capability enabled, as a primary App ID. A macOS app with the same bundle identifier uses
   the same App ID.
2. **Entitlement, iOS.** In Xcode, Runner target, Signing & Capabilities, add **Sign in with Apple**. It writes
   `com.apple.developer.applesignin = [Default]` to the target's `.entitlements` file.
3. **Entitlement, macOS.** The same capability in `macos/Runner`, in both `DebugProfile.entitlements` and
   `Release.entitlements`. A sandboxed app also needs `com.apple.security.network.client` to reach Firebase.
4. **Signing.** The entitlement needs a build signed by your team (Apple Development, or a distribution profile).
   An ad-hoc ("Sign to Run Locally") macOS build cannot carry it; Xcode refuses to build one.

Native Sign in with Apple needs **no Services ID, no return URL, no key and no domain verification**. Those are for
the web flow (and for Android). The ID token's audience is the bundle identifier.

### Firebase

1. Authentication, Sign-in method: enable **Apple**. The Services ID, team ID, key ID and private key fields can
   stay empty for native sign-in on Apple platforms. Fill them only for the web flow or for token revocation from a
   server.
2. Register an Apple app (iOS+) in the Firebase project for the bundle identifier, so that Firebase accepts ID
   tokens whose audience is that bundle identifier.
3. The app needs the project's Web API key at run time (for `FirebaseAuth(apiKey:)`). Do not commit it with
   the example; pass it with `--dart-define`.

## The example

`example/` runs an `OAuthFlow` with `AppleSignInPresenter` and signs in to Firebase with the ID token and the raw
nonce through `firebase_auth_providers_dart`, then keeps the name of a first sign-in as the display name. It also has
a **Continue with Facebook** button for `FacebookSignInPresenter` of
[`secure_flow_flutter_facebook`](https://github.com/long1eu/firebase_dart_sdk/tree/main/secure_flow/secure_flow_flutter_facebook) (iOS and Android) when run with
`--dart-define=FACEBOOK_LOGIN=true`; without the flag it needs no Facebook configuration. That package's README has the
setup. The example needs Flutter 3.44 or later and iOS 15 or later. Its bundle
identifier is `dev.upcode.secureFlowFlutterExample` on both platforms; use your own when you run it under another
team. It names no team.

```sh
cd example
flutter build ios --simulator --no-codesign   # builds without a team
flutter build macos                           # ad-hoc signed, without the entitlement
```

Both builds work without a team, and neither can sign in: the macOS build leaves the entitlement out (see
`macos/Runner/Configs/AppInfo.xcconfig`), and an iOS build that is not signed has none.

### Running a real sign-in

What it takes, on either platform:

1. A team in the Apple Developer Program whose App ID for the bundle identifier has Sign in with Apple enabled
   (see [Apple Developer](#apple-developer)), and a Firebase project with the Apple provider enabled and an Apple
   app for that bundle identifier.
2. A device or Mac signed in to an Apple Account (Settings, or System Settings, Apple Account). For the
   simulator, sign in to an Apple Account in the simulator's Settings first; without one, Apple answers `unknown`.
   A real iPhone is the more reliable target.
3. **iOS.** Write `example/ios/Flutter/Signing.local.xcconfig` (ignored by git):

   ```
   DEVELOPMENT_TEAM = <your team id>
   ```

   or pick the team in Xcode (Runner target, Signing & Capabilities). `Runner/Runner.entitlements` already holds
   the Sign in with Apple entitlement. Then:

   ```sh
   flutter run -d <iphone or simulator> --dart-define=FIREBASE_API_KEY=<web api key>
   ```

4. **macOS.** Write `example/macos/Runner/Configs/Signing.local.xcconfig` (ignored by git):

   ```
   DEVELOPMENT_TEAM = <your team id>
   CODE_SIGN_STYLE = Automatic
   CODE_SIGN_IDENTITY = Apple Development
   SIGN_IN_WITH_APPLE_ENTITLEMENTS = -SignInWithApple
   ```

   The last line switches to `DebugProfile-SignInWithApple.entitlements` and `Release-SignInWithApple.entitlements`,
   which add the entitlement. Xcode makes a development profile for the Mac on first build (the Mac must be
   registered to the team, which automatic signing does). Then:

   ```sh
   flutter run -d macos --dart-define=FIREBASE_API_KEY=<web api key>
   ```

5. Tap **Sign in with Apple**. The first time, share the name and choose an email; the page shows the Firebase
   uid and the display name. Sign in again: the name is not sent, and the display name stays.
6. Optional, against the Auth emulator: add `--dart-define=AUTH_EMULATOR_HOST=127.0.0.1:9099`.
7. Owed from the real run: which native code Apple returns on a device or simulator signed in to no Apple
   Account. The package assumes `unknown` (1000); if Apple sends `canceled` (1001), that case reads as the person's
   cancel. Also to watch: the sheet after backgrounding the app, and a timeout on iOS 15 or macOS 12 (the sheet
   stays, later sign-ins are `busy` until it is closed).

Without `FIREBASE_API_KEY` the app stops after the Apple step and says whether an ID token came back.

## How it is tested

- `flutter test`: the presenter against a fake of its method channel (`secure_flow_flutter/apple`): `canSignIn`
  per platform and version; the hashed nonce sent and the raw nonce never; the nonce pairing and the nonce check
  of the returned token; the scope mapping; the error mapping (the person's and the app's cancel, refusal, every
  reason, the coarse kind); no token, code or native text in any error; the busy guard; the native cancel of a
  timed-out or cancelled run, and `cancelPending`; one generation per sign-in, random per presenter, and a
  cancel naming the right one; a cancel after the result; an abandon signal after the answer; a late native answer
  that must not free a newer sign-in's slot; a new sign-in waiting for the previous cancel, and opening no sheet
  when it is cancelled during that wait; a native cancel never answered, released after two seconds; a hot
  restart; the iOS 15 `busy`; the details of a first and a later sign-in.
- XCTest (`example/ios/RunnerTests` and `example/macos/RunnerTests`, the same file): the scope and error mappings;
  the nonce check; the answer for a credential; the refusals of the channel before any sheet opens (each case
  otherwise valid, so the nonce and scope checks are reached); `busy` and `noWindow`; with a controller attached
  but never presented: on the iOS 15 path a cancel keeps the plugin busy (no second controller) until the delegate
  fires and releases it, on the iOS 16 path the cancel is answered once the delegate reports the close; a cancel
  of another generation; one answer per request; a late delegate callback dropped; `systemClose` where Apple has
  `cancel()`; the anchor preferring a usable Flutter window and falling back otherwise. CI requires at least 21
  passed tests of the class on each platform.
- CI builds the example for macOS and the iOS simulator and runs the XCTests on both (`secure-flow-flutter-apple`).

The native side logs nothing: no `print`, `NSLog` or `os_log`.

## License

Apache 2.0; see `LICENSE` and `NOTICE`.
