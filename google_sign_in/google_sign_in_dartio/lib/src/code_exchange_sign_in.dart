// File created by
// Lung Razvan <long1eu>
// on 02/03/2020

part of '../google_sign_in_dartio.dart';

/// Creates an authentication Uri and listens on the local web server for the
/// authorization response.
///
/// Once the auth code comes back it make a post to [exchangeEndpoint] for
/// to obtain the access and refresh tokens.
Future<Map<String, dynamic>> _codeExchangeSignIn({
  required String clientId,
  required String exchangeEndpoint,
  required String scope,
  required UrlPresenter presenter,
  String? hostedDomains,
  String? uid,
}) async {
  final String state = _generateSecureRandomString();
  final String codeVerifier = _generateSecureRandomString();
  final String codeVerifierChallenge =
      _deriveCodeVerifierChallenge(codeVerifier);

  final InternetAddress address = InternetAddress.loopbackIPv4;
  final HttpServer server = await HttpServer.bind(address, 0);
  final int port = server.port;
  final String redirectUrl = 'http://${address.host}:$port';

  final Map<String, String> queryParameters = <String, String>{
    'client_id': clientId,
    'redirect_uri': redirectUrl,
    'response_type': 'code',
    'scope': scope,
    'code_challenge': codeVerifierChallenge,
    'code_challenge_method': 'S256',
    'state': state,
    'access_type': 'offline',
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
    landingHtml: _verifyQueryHtml,
    timeout: signInTimeoutOverride ?? const Duration(minutes: 2),
    present: () => presenter(authenticationUri),
    accept: (Map<String, String> response) async {
      final String? error = response['error'];
      final String? code = response['code'];
      if (error != null) {
        throw _SignInException(_authorizationErrorMessage(error));
      } else if (code == null || code.isEmpty) {
        throw const _SignInException(
            'Invalid response from server (no code transmitted).');
      }

      return _exchangeCode(
        exchangeEndpoint: exchangeEndpoint,
        redirectUrl: redirectUrl,
        clientId: clientId,
        code: code,
        codeVerifier: codeVerifier,
      );
    },
  );
}

Future<Map<String, dynamic>> _exchangeCode({
  required String exchangeEndpoint,
  required String redirectUrl,
  required String clientId,
  required String code,
  required String codeVerifier,
}) async {
  final Response response = await post(
    Uri.parse(exchangeEndpoint),
    body: json.encode(<String, String>{
      'code': code,
      'codeVerifier': codeVerifier,
      'clientId': clientId,
      'redirectUrl': redirectUrl,
    }),
  );
  return _tokenAnswer(response, 'The code exchange');
}
