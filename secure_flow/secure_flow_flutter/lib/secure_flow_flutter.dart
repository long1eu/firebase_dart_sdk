/// Native presenters for `secure_flow` in Flutter apps: the provider's own SDK signs in and returns
/// its tokens to an `OAuthFlow`, without a browser or a loopback server.
///
/// * [AppleSignInPresenter]: Sign in with Apple on iOS 13+ and macOS 10.15+, a
///   `ProviderAppPresenter` of kind `providerApp` for `apple.com`.
///
/// Every presenter fails the same way: a cancel by the person is a `SecureFlowCancelled`, a
/// presenter that cannot run here is a `SecureFlowRefused`, and anything else is a
/// [ProviderAppSignInException]. None of their messages holds a token or a nonce.
///
/// @docImport 'src/apple_sign_in_presenter.dart';
/// @docImport 'src/provider_app_exception.dart';
library;

export 'src/apple_sign_in_presenter.dart'
    show
        AppleFullName,
        AppleOAuthTokens,
        AppleSignInDetails,
        AppleSignInPresenter;
export 'src/provider_app_availability.dart';
export 'src/provider_app_exception.dart';
