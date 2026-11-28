## 0.1.0-dev.1

- First version, not published: `AppleSignInPresenter`, a `ProviderAppPresenter` of `secure_flow` (kind
  `providerApp`) that runs native Sign in with Apple (`ASAuthorizationAppleIDProvider`) on iOS 13+ and macOS 10.15+.
  It sends the hashed nonce of the `OAuthFlow`, never the raw one, checks that the ID token carries it, and returns
  `OAuthTokens(idToken:)`. The authorization code, the user identifier, the email and the name (first sign-in only)
  come from `AppleSignInPresenter.detailsOf(tokens)`. Cancelling the sheet is a `SecureFlowCancelled`; other failures
  are a `ProviderAppSignInException` (a `ProviderAppException` of `secure_flow`) whose message carries no token or
  nonce. When `SecureFlow.run` times out or is cancelled, the presenter cancels the sheet (iOS 16+, macOS 13+), and
  `cancelPending()` does it on demand; each sign-in carries a generation on both sides, so a late answer never
  completes a newer one. Needs the unreleased `secure_flow` after 0.3.0.
