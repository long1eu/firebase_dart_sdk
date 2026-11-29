## Unreleased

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
  - The generation counter is per `ProviderAppChannel` (random start in 2^31) instead of static, and
    `ProviderAppChannel.restartGenerations()` is removed. A hot restart still makes new channels with new starting
    numbers, and a test shows that a request left alive natively cannot complete or be cancelled by a new sign-in.
  - `ProviderAppAvailability` and `ProviderAppMessages` are new.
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
  `secure_flow` 0.4.0 (not published yet), and Flutter 3.38.0 or later (the anchor uses the plugin registrar's
  `viewController`, which older Flutter versions do not have).
