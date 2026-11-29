/// Facebook Login for `secure_flow` in Flutter apps: Meta's SDK signs in and returns its token to
/// an `OAuthFlow`, without a browser or a loopback server.
///
/// * [FacebookSignInPresenter]: a `ProviderAppPresenter` of kind `providerApp` for `facebook.com`,
///   with Limited Login on iOS (an ID token bound to the nonce) and classic login on Android (an
///   access token, only with `acceptAccessTokenOnly`).
///
/// It fails as the presenters of `secure_flow_flutter` do: a cancel by the person is a
/// `SecureFlowCancelled`, a presenter that cannot run here is a `SecureFlowRefused`, and anything
/// else is a `ProviderAppSignInException` (exported here). None of their messages holds a token or
/// a nonce.
///
/// @docImport 'package:secure_flow_flutter_facebook/src/facebook_sign_in_presenter.dart';
library;

export 'package:secure_flow_flutter/secure_flow_flutter.dart'
    show
        ProviderAppAvailability,
        ProviderAppFailureReason,
        ProviderAppSignInException;
export 'package:secure_flow_flutter_facebook/src/facebook_sign_in_presenter.dart'
    show FacebookSignInPresenter, FacebookTokenKind;
