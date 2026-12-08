## 0.1.0

- First release: `AppleSignInPresenter`, native Sign in with Apple on iOS 15+ and macOS for an `OAuthFlow`.
  Requires `secure_flow` ^0.5.0 and Flutter 3.44 or later.

- The nonce check of an ID token (`checkedIdToken`, the Apple presenter) uses `unverifiedJwtClaims` and
  `constantTimeEquals` of `package:secure_flow/crypto.dart` (`secure_flow` 0.4.2), not copies in this package. A
  token whose header or payload is not base64url without padding, or whose header is not a JSON object, is an
  `invalidResponse`.
- `ProviderAppChannel.checkedIdTokenAndClaims` returns the checked ID token with the claims it read, so that a
  presenter parses the token once; `checkedIdToken` is unchanged.
- iOS 15.0 is the minimum, up from 13.0 (podspec, Package.swift and the availability check): Xcode 27 builds
  for iOS 15.0 and later only, and `secure_flow_flutter_facebook` already needed 15.0. iOS 13 and 14 report
  `unsupportedVersion`.
- **Breaking (unreleased API):** the package was never published, so these changes carry no migration for pub.dev users.
  - `AppleSignInPresenter.signIn` returns an `AppleOAuthTokens` (an `OAuthTokens` subclass with `details`, an
    `AppleSignInDetails`) and `detailsOf(tokens)` and its `Expando` are removed. Migration: `tokens.details`, or
    `if (result case AppleOAuthTokens(:final details))` on the `OAuthResult` of `OAuthFlow.run`. The authorization
    code stays redacted in every `toString` and is for revocation only. `OAuthTokens` of `secure_flow` 0.4.1 is a
    `base class` for this, so the package needs `secure_flow` 0.4.1.
  - `AppleSignInPresenter.isAvailable` is replaced by `availability`, a `ProviderAppAvailability` (`available`,
    `unsupportedPlatform`, `unsupportedVersion`, `pluginMissing`, `notConfigured`). Migration: `isAvailable` is
    `availability == ProviderAppAvailability.available`, or use `canSignIn`.
  - `provider_app.dart`: `ProviderAppChannel(providerId, channel, messages: ProviderAppMessages(...))` replaces the
    three message parameters; `providerAppFailure`, `checkedHashedNonce` and `checkedIdToken` are now methods of the
    channel (`failureOf`, `checkedHashedNonce(request)`, `checkedIdToken(token, hashedNonce)`) and no longer take the
    provider id; the three top-level functions are no longer exported.
  - The generation counter is per `ProviderAppChannel` (random start in 2^30) instead of static, and
    `ProviderAppChannel.restartGenerations()` is removed. A hot restart still makes new channels with new starting
    numbers, and a test shows that a request left alive natively cannot complete or be cancelled by a new sign-in.
  - `ProviderAppAvailability` and `ProviderAppMessages` are new.
- `AppleSignInDetails.user` and `AppleSignInDetails.email` are kept only when the ID token of the same result
  carries the same value (its `sub` and `email` claims); a value the token does not carry is null. Both cross the
  channel unsigned, and the docs now say that the token's own claims count only once its signature is verified.
- A new sign-in waits for every cancel that the native side has not answered yet, not only the last one: a third
  sign-in no longer meets a transient `busy` when the second was cancelled while it waited for the first sheet to
  close.
- Docs: the generation starts in a range of 2^30 (`provider_app.dart` said 2^31). Documented, not changed, on the
  native side: no cancel on a hot restart or when the engine goes away, a `cancel` that Apple never confirms on
  iOS 16 and macOS 13 is never answered natively (the Dart side stops waiting after two seconds), and the lifetime
  of a request inside `onFinished` holds by convention.
- `ProviderAppAvailability` ends its doc with the closed-set line, verbatim: new values may be added in any minor
  release, so a `switch` over it needs a `default` (or wildcard) branch. No change in behaviour.
- `AppleSignInDetails` and `AppleFullName` have `==` and `hashCode` (their `toString` still leaves out every
  personal field).
- Doc-only references use `@docImport` instead of imports.
- `ProviderAppChannel.checkedIdToken` compares the nonce claim without an early exit, as the other nonce
  checks of the repository do (it compares a public hash: consistency, no change in behaviour). A claim that is not a
  string is a `nonceMismatch`, as before.
- `ProviderAppSignInException` stays a `ProviderAppException` of `secure_flow` and is not a `SecureFlowException`
  (that sealed type keeps the four subtypes of `secure_flow` 0.3.0), so an `on SecureFlowException` clause does not
  catch it: catch it on its own, as the example does.

## 0.1.0-dev.1

- First version, not published: `AppleSignInPresenter`, a `ProviderAppPresenter` of `secure_flow` (kind
  `providerApp`) that runs native Sign in with Apple (`ASAuthorizationAppleIDProvider`) on iOS 13+ and macOS 10.15+.
  It sends the hashed nonce of the `OAuthFlow`, never the raw one, checks that the ID token carries it, and returns
  `OAuthTokens(idToken:)`. The authorization code, the user identifier, the email and the name (first sign-in only)
  come from `AppleSignInPresenter.detailsOf(tokens)`. Cancelling the sheet is a `SecureFlowCancelled`; other failures
  are a `ProviderAppSignInException` (a `ProviderAppException` of `secure_flow`) whose message carries no token or
  nonce. When `SecureFlow.run` times out or is cancelled, the presenter cancels the sheet (iOS 16+, macOS 13+), and
  `cancelPending()` does it on demand; each sign-in carries a generation on both sides, so a late answer never
  completes a newer one, and a cancel never closes another sign-in's sheet. A new sign-in waits for the cancel of the
  previous one on iOS 16 and macOS 13. `package:secure_flow_flutter/provider_app.dart` holds the parts presenter
  packages share (`ProviderAppChannel`, `providerAppFailure`, `checkedHashedNonce`, `checkedIdToken`). Needs
  `secure_flow` 0.4.0 (published), and Flutter 3.38.0 or later (the anchor uses the plugin registrar's
  `viewController`, which older Flutter versions do not have).
