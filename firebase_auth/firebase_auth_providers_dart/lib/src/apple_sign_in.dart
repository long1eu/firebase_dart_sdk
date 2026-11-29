import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:secure_flow/secure_flow.dart';

import 'auth_constants.dart';
import 'auth_credential.dart';
import 'auth_exception.dart';
import 'secure_flow_errors.dart';
import 'secure_random.dart';

/// The message of `operation-not-supported-in-this-environment` when Sign in with Apple cannot run.
const String _unsupportedMessage =
    'Sign in with Apple needs Apple\'s native sign-in (iOS, macOS) or a relay the app supplies '
    '(AppleRelay) on Windows, Linux and the command line. Without a relay it is not available '
    'here. See docs/guides/authentication.md#sign-in-with-apple-on-desktops.';

/// Whether Sign in with Apple can run here, without contacting anything: true when [presenter]
/// (or, without one, a presenter of [environment], [SecureEnvironment.current] when null) is a
/// provider app that can sign in with `apple.com` (the native sheet on iOS and macOS), or when
/// [relay] is given and it is a system browser or a console presenter. False otherwise: then
/// every Apple entry point of this package throws `operation-not-supported-in-this-environment`
/// before anything is shown. Use it to hide the button.
bool canSignInWithApple({
  AppleRelay? relay,
  SecurePresenter? presenter,
  SecureEnvironment? environment,
}) {
  bool fits(SecurePresenter p) =>
      _isNative(p) ||
      (relay != null &&
          p is LoopbackPresenter &&
          (p.kind == SecurePresenterKind.systemBrowser ||
              p.kind == SecurePresenterKind.console));
  if (presenter != null) {
    return fits(presenter);
  }
  return (environment ?? SecureEnvironment.current()).presenters.any(fits);
}

bool _isNative(SecurePresenter presenter) =>
    presenter is ProviderAppPresenter && presenter.canSignIn(ProviderId.apple);

/// What [authorizeWithApple] returns: Apple's tokens and the [credential] for
/// `FirebaseUserAuth.signInWithCredential`, `linkWithCredential` or `reauthenticateWithCredential`.
/// The app can also send [idToken] (with [rawNonce]) to a backend of its own instead.
///
/// [toString] leaves out the tokens, the code and the nonce.
final class AppleSignInResult {
  /// A result. The package makes them; this is for tests.
  const AppleSignInResult({
    required this.credential,
    required this.idToken,
    required this.rawNonce,
    this.authorizationCode,
    this.redirectUri,
    this.user,
    this.providerAppTokens,
  });

  /// `AppleAuthProvider.credentialWithIDToken(idToken, rawNonce)`, with the name of [user] when
  /// Apple sent one.
  final OAuthCredential credential;

  /// Apple's ID token. Secret. What was checked depends on the path, and never includes the
  /// signature:
  ///
  /// * through the relay: its issuer, audience, expiry and nonce;
  /// * through a provider app (the native sheet): only its `nonce` claim, against the nonce of this
  ///   sign-in. Its issuer, audience and expiry were not checked here.
  ///
  /// Whoever accepts the token (Firebase, or a backend of the app) must verify the signature, and
  /// with it the issuer, the audience and the expiry.
  final String idToken;

  /// The nonce whose SHA-256 is in [idToken]: Firebase, or a backend, needs it with the token.
  final String rawNonce;

  /// Apple's authorization code from the relay, or null (none sent, or the native sheet: read that
  /// one with `AppleOAuthTokens.details` of `providerAppTokens` in `secure_flow_flutter`). For
  /// `FirebaseUserAuth.revokeToken(code, redirectUri: redirectUri)` right after a fresh sign-in;
  /// never store it. Secret.
  final String? authorizationCode;

  /// The redirect URI the relay's code was issued for (the relay's return URL); null for the
  /// native sheet, whose code has none.
  final Uri? redirectUri;

  /// The name and email Apple sent through the relay on a first authorization, or null.
  final AppleWebUser? user;

  /// The tokens of the provider app (the native sheet), or null for the relay: from the presenter of
  /// `secure_flow_flutter` they are an `AppleOAuthTokens`, whose `details` hold the authorization code, the
  /// name and the email it returned.
  final OAuthTokens? providerAppTokens;

  @override
  String toString() =>
      'AppleSignInResult(idToken: present, authorizationCode: '
      '${authorizationCode == null ? 'none' : 'present'}, user: ${user == null ? 'none' : 'present'}, '
      'via: ${providerAppTokens == null ? 'relay' : 'provider app'})';
}

/// Signs the person in with Apple and returns Apple's tokens with a ready credential; it does not
/// sign in to Firebase (`FirebaseUserAuth.signInWithApple` does both).
///
/// * With a provider app that can sign in with `apple.com` ([presenter], or without one the first
///   such presenter of [environment]): the native sheet, through an `OAuthFlow`. No relay needed.
/// * Otherwise with [relay], through an [AppleWebFlow] in the system browser or on the console.
/// * Otherwise ([canSignInWithApple] is false) it throws `operation-not-supported-in-this-environment`
///   before anything is shown, and never opens a browser.
///
/// A raw nonce is made for each call; its hex SHA-256 goes to Apple, and the raw value is in the
/// result and the credential. [scopes] are `name` and `email` (the default), one of them, or none.
///
/// Throws a [FirebaseAuthException]: `user-cancelled` (the person cancelled at Apple or in the
/// sheet, or [cancel] completed), `timeout`, `missing-or-invalid-nonce` (the ID token does not carry
/// the nonce), `invalid-oauth-response` (no token, a token for another issuer or audience or one that
/// expired, or another Apple error; the `cause` is the [AppleWebFailure]), `argument-error` (the
/// flow refuses [presenter], or a scope that Apple does not know), and
/// `operation-not-supported-in-this-environment` as above.
///
/// With [requireAccountCheck] (`SecureFlowAccountCheck.runWithAccountCheck` of `secure_flow`) the relay path runs on the loopback
/// server only where the system tells which account of the computer a connection belongs to, and
/// throws `operation-not-supported-in-this-environment` before anything is shown where it cannot
/// (the `cause` is the `SecureFlowRefused`, whose `accountCheckUnavailable` is true). Pass true
/// when you link the result to the signed-in user yourself (`linkWithCredential`);
/// `FirebaseUserAuth.linkWithApple` always does. It changes nothing for the native sheet.
Future<AppleSignInResult> authorizeWithApple({
  AppleRelay? relay,
  List<String> scopes = const <String>['name', 'email'],
  SecurePresenter? presenter,
  SecureEnvironment? environment,
  Duration timeout = const Duration(minutes: 5),
  Future<void>? cancel,
  bool requireAccountCheck = false,
}) async {
  final SecureEnvironment env = environment ?? SecureEnvironment.current();
  if (!canSignInWithApple(
    relay: relay,
    presenter: presenter,
    environment: env,
  )) {
    throw const FirebaseAuthException(
      code: 'operation-not-supported-in-this-environment',
      message: _unsupportedMessage,
    );
  }
  for (final String scope in scopes) {
    if (scope != 'name' && scope != 'email') {
      throw FirebaseAuthException(
        code: 'argument-error',
        message:
            'Sign in with Apple takes the scopes name and email, not $scope.',
      );
    }
  }
  final String rawNonce = randomUnreservedString();
  final String hashedNonce = sha256.convert(utf8.encode(rawNonce)).toString();
  final SecurePresenter? native = presenter != null
      ? (_isNative(presenter) ? presenter : null)
      : env.presenters.where(_isNative).firstOrNull;
  if (native != null) {
    return _withProviderApp(
      native,
      scopes: scopes,
      rawNonce: rawNonce,
      hashedNonce: hashedNonce,
      timeout: timeout,
      cancel: cancel,
    );
  }
  final AppleWebResult result = await runSecureFlow<AppleWebResult>(
    AppleWebFlow(relay: relay!, hashedNonce: hashedNonce, scopes: scopes),
    presenter: presenter,
    environment: env,
    timeout: timeout,
    timeoutMessage:
        'Sign in with Apple did not complete within ${timeout.inSeconds} seconds: no answer came '
        'back from the relay. If the browser showed a "Return to the app" button, it was not '
        'pressed in time, or the browser blocked the step to 127.0.0.1.',
    cancel: cancel,
    requireAccountCheck: requireAccountCheck,
  );
  final AppleWebUser? user = result.user;
  return AppleSignInResult(
    credential: AppleAuthProvider.credentialWithIDToken(
      result.idToken,
      rawNonce,
      user == null || (user.firstName == null && user.lastName == null)
          ? null
          : AppleFullPersonName(
              givenName: user.firstName,
              familyName: user.lastName,
            ),
    ),
    idToken: result.idToken,
    rawNonce: rawNonce,
    authorizationCode: result.authorizationCode,
    redirectUri: result.redirectUri,
    user: user,
  );
}

Future<AppleSignInResult> _withProviderApp(
  SecurePresenter presenter, {
  required List<String> scopes,
  required String rawNonce,
  required String hashedNonce,
  required Duration timeout,
  required Future<void>? cancel,
}) async {
  final OAuthResult result = await runSecureFlow<OAuthResult>(
    OAuthFlow.authorization(
      providerId: ProviderId.apple,
      authorizationUrl: (String _) =>
          throw StateError('Sign in with Apple runs in the provider app here.'),
      state: randomUnreservedString(),
      scopes: scopes,
      rawNonce: rawNonce,
      hashedNonce: hashedNonce,
    ),
    presenter: presenter,
    environment: null,
    timeout: timeout,
    timeoutMessage:
        'Sign in with Apple did not complete within ${timeout.inSeconds} seconds.',
    cancel: cancel,
  );
  final String? idToken = result is OAuthTokens ? result.idToken : null;
  if (idToken == null || idToken.isEmpty) {
    throw const FirebaseAuthException(
      code: 'invalid-oauth-response',
      message: 'The provider app returned no Apple ID token.',
    );
  }
  final Object? nonce = _claimsOf(idToken)?['nonce'];
  if (nonce is! String || !constantTimeEquals(nonce, hashedNonce)) {
    throw const FirebaseAuthException(
      code: 'missing-or-invalid-nonce',
      message: 'The ID token does not carry the nonce of this sign-in.',
    );
  }
  return AppleSignInResult(
    credential: AppleAuthProvider.credentialWithIDToken(idToken, rawNonce),
    idToken: idToken,
    rawNonce: rawNonce,
    providerAppTokens: result as OAuthTokens,
  );
}

Map<String, Object?>? _claimsOf(String jwt) {
  final List<String> parts = jwt.split('.');
  if (parts.length != 3) {
    return null;
  }
  try {
    final Object? claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    return claims is Map<String, Object?> ? claims : null;
  } on FormatException {
    return null;
  }
}
