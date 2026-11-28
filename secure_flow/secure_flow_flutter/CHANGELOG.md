## 0.1.0-dev.1

- First version, not published: `AppleSignInPresenter`, a `ProviderAppPresenter` of `secure_flow` (kind
  `providerApp`) that runs native Sign in with Apple (`ASAuthorizationAppleIDProvider`) on iOS 13+ and macOS 10.15+.
  It sends the hashed nonce of the `OAuthFlow`, never the raw one, checks that the ID token carries it, and returns
  `OAuthTokens(idToken:)`. The authorization code, the user identifier, the email and the name (first sign-in only)
  come from `AppleSignInPresenter.detailsOf(tokens)`. Cancelling the sheet is a `SecureFlowCancelled`; other failures
  are a `ProviderAppSignInException` whose message carries no token or nonce.
