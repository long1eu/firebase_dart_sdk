## Unreleased

- **Breaking (unreleased API):** the package was never published, so these changes carry no migration for pub.dev users.
  - `FacebookLoginKind` (`limited`, `classic`) is `FacebookTokenKind` (`idToken`, `accessToken`), named by what comes
    back, and `FacebookSignInPresenter.login` is `tokenKind`.
  - `isConfigured` is replaced by `availability`, a `ProviderAppAvailability` (`available`, `unsupportedPlatform`,
    `pluginMissing`, `notConfigured`; also exported here). Migration: `isConfigured` is
    `availability == ProviderAppAvailability.available`; `login == null` is `tokenKind == null`.
  - Each presenter has its own `ProviderAppChannel`, as `AppleSignInPresenter` does, instead of one shared by every
    presenter of the isolate. The native side still has one sign-in slot per engine and answers `busy` to a second
    sign-in, whichever presenter asked. A cancel by the app has the same text as a cancel by the person.
- `FacebookTokenKind` ends its doc with the closed-set line, verbatim: new values may be added in any minor release,
  so a `switch` over it needs a `default` (or wildcard) branch. No change in behaviour.
- Doc-only references use `@docImport` instead of an import.
- A `cancel` by the app answers the pending sign-in with the documented code `appCanceled` on iOS and Android (it
  was `canceled`, the person's code). Nothing changes in Dart: both are a `SecureFlowCancelled` with the same text.
- Tests: the logout after a late success of a cancelled login is pinned on both platforms (the XCTest and the JVM
  test of a cancelled login assert it), so a dropped token is never kept by the SDK.

## 0.1.0-dev.1

- First version, not published: `FacebookSignInPresenter`, a `ProviderAppPresenter` of `secure_flow` (kind
  `providerApp`) for `facebook.com` through Meta's Facebook SDK 19 (iOS 15 or later; on iOS 19.0.1+ from Swift
  Package Manager, 19.0.0+ from CocoaPods, which has no 19.0.1). On iOS it runs Limited Login with the hashed nonce
  of the `OAuthFlow`, never the raw one, checks that the ID token carries it, and returns
  `OAuthTokens(idToken:)`. On Android it runs the classic login and returns `OAuthTokens(accessToken:)`, only when the
  app opts in with `FacebookSignInPresenter.create(acceptAccessTokenOnly: true)`; without it `canSignIn` is false and
  `signIn` throws a `SecureFlowRefused`.
- Built on `package:secure_flow_flutter/provider_app.dart`: one sign-in at a time per engine, a run that times out or
  is cancelled cancels the native sign-in (`cancelPending()` does it on demand), a cancel by the person is a
  `SecureFlowCancelled`, and other failures are a `ProviderAppSignInException` whose message carries no token, nonce
  or native text.
- The SDK starts on the first sign-in only. App Events, the advertising id and automatic logging are off unless the app
  opts in: on Android through the plugin's manifest, on iOS by requiring explicit `Info.plist` entries.
- iOS shows the login over the Flutter view's window or a foreground-active scene, and fails with `noWindow` otherwise.
- After a successful login the plugin logs out of the SDK, so the SDK keeps no session of its own. On iOS only
  `fb<app id>` URLs are forwarded to the SDK; on Android, activity results only while a login is on screen.
- Use `OAuthLoopbackProvider.facebook` of `firebase_auth_providers_dart` with `signInWithOAuthLoopback`: it sends the
  raw nonce that the Limited Login ID token needs.
