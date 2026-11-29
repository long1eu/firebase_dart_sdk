## Unreleased

- `AppleSignInDetails` and `AppleFullName` have `==` and `hashCode` (their `toString` still leaves out every
  personal field).
- Doc-only references use `@docImport` instead of imports.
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
