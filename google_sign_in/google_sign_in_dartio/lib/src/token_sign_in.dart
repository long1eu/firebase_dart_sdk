// File created by
// Lung Razvan <long1eu>
// on 02/03/2020

part of '../google_sign_in_dartio.dart';

/// Creates an authentication Uri and listens on the local web server for the
/// authorization response.
///
/// Using this implementation will not provide a refresh token, that means that
/// the user will need to login again after the access token expires (~1 hour)
Future<Map<String, dynamic>> _tokenSignIn({
  required String clientId,
  required String scope,
  required UrlPresenter presenter,
  String? hostedDomains,
  String? uid,
  int? port,
}) async {
  final String state = _generateSecureRandomString();
  final String nonce = _generateSecureRandomString();
  final String codeVerifier = _generateSecureRandomString();
  final String codeVerifierChallenge =
      _deriveCodeVerifierChallenge(codeVerifier);

  final InternetAddress address = InternetAddress.loopbackIPv4;
  final HttpServer server = await HttpServer.bind(address, port ?? 0);
  port = port ?? server.port;

  final Map<String, String> queryParameters = <String, String>{
    'client_id': clientId,
    'redirect_uri': 'http://${address.host}:$port',
    'response_type': 'code token id_token',
    'scope': scope,
    'code_challenge': codeVerifierChallenge,
    'code_challenge_method': 'S256',
    'nonce': nonce,
    'state': state,
    'include_granted_scopes': 'true',
    'prompt': 'select_account',
  };

  if (hostedDomains != null && hostedDomains.isNotEmpty) {
    queryParameters['hd'] = hostedDomains;
  }
  if (uid != null && uid.isNotEmpty) {
    queryParameters['login_hint'] = uid;
  }

  final Uri authenticationUri =
      Uri.https('accounts.google.com', '/o/oauth2/v2/auth', queryParameters);

  return _awaitAuthResponse(
    server: server,
    state: state,
    landingHtml: _verifyFragmentHtml,
    timeout: signInTimeoutOverride ?? const Duration(minutes: 1),
    present: () => presenter(authenticationUri),
    accept: (Map<String, String> response) =>
        _validateTokenResponse(response, clientId: clientId, nonce: nonce),
  );
}

/// The two values of `iss` in a Google ID token.
const Set<String> _googleIssuers = <String>{
  'https://accounts.google.com',
  'accounts.google.com',
};

/// Checks the parameters the browser handed over: an access token and an ID
/// token whose claims say it answers this sign-in.
///
/// Compared: `iss` (Google), `aud` and, when present, `azp` (this client),
/// `nonce` (this sign-in) and a non-empty `sub`.
///
/// Not compared: `exp` and `iat`. The token arrives seconds after Google
/// issued it, so a refusal could only come from a wrong clock on this
/// machine, and it would lock such a user out. Without a signature check the
/// times prove nothing either; the nonce is what ties the token to this
/// sign-in. For the same reason the signature is **not** verified here: these
/// checks reject a token of another sign-in or another app, not one that was
/// made up by whoever saw the request.
Future<Map<String, dynamic>> _validateTokenResponse(
  Map<String, String> response, {
  required String clientId,
  required String nonce,
}) async {
  final String? error = response['error'];
  final String? accessToken = response['access_token'];
  final String? idToken = response['id_token'];

  if (error != null) {
    throw _SignInException(_authorizationErrorMessage(error));
  } else if (accessToken == null || accessToken.isEmpty) {
    throw const _SignInException(
        'Invalid response from server (no accessToken transmitted).');
  } else if (idToken == null || idToken.isEmpty) {
    throw const _SignInException(
        'Invalid response from server (no idToken transmitted).');
  }

  final String? refusal = _idTokenRefusal(
    unverifiedJwtClaims(idToken),
    clientId: clientId,
    nonce: nonce,
  );
  if (refusal != null) {
    throw _SignInException(
        'Invalid response from server (ID token refused: $refusal).');
  }

  return response;
}

/// Which claim of [claims] does not match this sign-in, or null when all do.
String? _idTokenRefusal(
  Map<String, Object?>? claims, {
  required String clientId,
  required String nonce,
}) {
  if (claims == null) {
    return 'unreadable';
  }
  if (!_googleIssuers.contains(claims['iss'])) {
    return 'issuer';
  }
  // A string only: Google issues a single audience.
  if (claims['aud'] != clientId) {
    return 'audience';
  }
  if (claims.containsKey('azp') && claims['azp'] != clientId) {
    return 'authorizedParty';
  }
  final Object? claimedNonce = claims['nonce'];
  if (claimedNonce is! String || !constantTimeEquals(claimedNonce, nonce)) {
    return 'nonce';
  }
  final Object? subject = claims['sub'];
  if (subject is! String || subject.isEmpty) {
    return 'subject';
  }
  return null;
}
