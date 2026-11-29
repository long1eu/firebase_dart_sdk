import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:secure_flow/secure_flow.dart';

import '../auth_exception.dart';
import '../secure_flow_errors.dart';
import '../secure_random.dart';
import 'oauth_loopback.dart';

/// Signs the user in to [provider] in the system browser and returns the provider's tokens with a
/// ready credential (RFC 8252, "OAuth 2.0 for Native Apps"). VM only: on the web it throws an
/// [UnsupportedError].
///
/// 1. An [OAuthFlow] of `package:secure_flow` carries the request: an authorization code request
///    with PKCE (S256), a random `state` and, with [OAuthLoopbackProvider.useNonce], a nonce. It
///    runs with [presenter], or without one with the presenter of [environment]
///    ([SecureEnvironment.current] when null) that it ranks best: a [ProviderAppPresenter]
///    registered for [OAuthLoopbackProvider.providerId], the system browser, an in-app browser,
///    the console (the URL on stderr). A web view is refused. On Flutter mobile pass a
///    [CallbackPresenter] of your own (`url_launcher`'s `launchUrl`).
///
///    A provider app returns the provider's tokens itself ([OAuthTokens]): no server and no code
///    exchange. With a nonce, its ID token must carry the nonce claim, and the claim must be the
///    hash that was sent; an access token without an ID token is accepted only with
///    [OAuthLoopbackProvider.acceptAccessTokenOnly]. The credential carries the raw nonce when
///    [OAuthLoopbackProvider.sendNonceToFirebase] is set. The other presenters
///    are shown a one-time launch address on a one-shot HTTP server bound to 127.0.0.1 (never to
///    another interface), on [OAuthLoopbackProvider.port] (any free port by default); the server
///    redirects the browser from it to the authorization URL, and the provider's redirect comes
///    back to the same server.
/// 2. The first GET on the redirect path whose `Host` header is `127.0.0.1:<port>` and whose
///    `state` is the one sent (compared in constant time) ends the wait. A request with another
///    host, a missing or wrong state, or a query that does not parse gets a 400 and does not end
///    the wait; requests to other paths get a 404. Then an `error` of the provider is reported, or
///    the code is exchanged at the token endpoint or by the provider's `exchangeCode` (see
///    [OAuthLoopbackProvider]), each with a 30 second limit. The browser gets a short page that
///    says whether it worked.
/// 3. The server is closed in every case: success, error, [timeout] (default five minutes) or a
///    presenter that throws.
///
/// [httpClient] is used for the code exchange and is not closed; without it one is created and
/// closed.
///
/// Throws a [FirebaseAuthException]:
///
/// | Code | When |
/// | --- | --- |
/// | `timeout` | the sign-in did not complete within [timeout]: no redirect of this sign-in came back, or the code exchange (which runs within it) did not finish |
/// | `user-cancelled` | the provider answered `access_denied` (the user refused) |
/// | `invalid-oauth-response` | the provider answered another `error` ([FirebaseAuthException.serverCode]), no code, or no token; a provider app returned only an access token without [OAuthLoopbackProvider.acceptAccessTokenOnly] |
/// | `missing-or-invalid-nonce` | the ID token carries another nonce than the one sent, or an ID token of a provider app carries none; or the provider app's own check found so (a `ProviderAppException` of kind `nonceMismatch`) |
/// | `invalid-credential` | the token endpoint or `exchangeCode` refused the code ([FirebaseAuthException.serverCode] is its `error`) |
/// | `network-request-failed` | the token endpoint could not be reached, or it or `exchangeCode` did not answer within 30 seconds |
/// | `operation-not-supported-in-this-environment` | no presenter was passed and the environment offers none (Android, iOS); [FirebaseAuthException.cause] is the [SecureFlowNoPresenter] |
/// | `argument-error` | the flow refuses [presenter] (a web view, a provider app for another provider); [FirebaseAuthException.cause] is the [SecureFlowRefused]; or the provider app refused the request (a `ProviderAppException` of kind `invalidRequest`) |
/// | `internal-error` | the provider app failed otherwise (a `ProviderAppException` of kind `other`); [FirebaseAuthException.cause] is it |
/// | `operation-not-allowed` | [provider] signs in through a provider app only ([OAuthLoopbackProvider.facebook]) and [presenter] is not one for its provider, or, without [presenter], [environment] registers none (refused before anything is shown); or such a provider app returned a redirect, whose code would need a client secret to exchange (refused before any request) |
///
/// Any other error of [presenter] itself is rethrown as it is.
/// Nothing of the flow is logged; the tokens are never part of an exception message.
///
/// The ID token is not verified here: its signature, issuer and audience are checked by Firebase
/// when the credential signs in. Do not trust its claims before that.
///
/// On a machine shared with other accounts (sign-in, link and reauthentication alike): the browser
/// is opened with the launch address, so the state, the PKCE challenge and the nonce are in no
/// process's arguments. On Linux (with a readable `/proc/net`) and macOS (with `/usr/sbin/lsof`)
/// the server accepts connections of this program's own user id (or of root) only, and one of
/// another account, or from an address that is not 127.0.0.1 or ::1, ends the flow. An answer is
/// taken no sooner than 3 seconds after the launch address was fetched. Windows relies on per-user process protection; an administrator can see
/// everything. Android and iOS have no check: the browser is opened through the system and apps
/// are sandboxed from each other. Anywhere else, or when that lookup fails, the answer is held until 15 seconds after
/// the launch and a second fetch of the launch address ends the flow. A flow that is ended this way
/// throws `argument-error` (the `cause` is the `SecureFlowRefused`). A program that runs as the same
/// account is not kept out; see "What it does not protect against" in the `secure_flow` README.
///
///
/// With [requireAccountCheck] (`SecureFlowAccountCheck.runWithAccountCheck` of `secure_flow`) the flow runs on the loopback
/// server only where the system tells which account of the computer a connection belongs to, and
/// throws `operation-not-supported-in-this-environment` before anything is shown where it cannot
/// (the `cause` is the `SecureFlowRefused`, whose `accountCheckUnavailable` is true). Pass true
/// when you link the result to the signed-in user yourself (`linkWithCredential`); the `link...`
/// methods of `FirebaseUserAuth` always do. It changes nothing for a provider app.
///
/// ```dart
/// final OAuthLoopbackResult result = await authorizeWithOAuthLoopback(
///   OAuthLoopbackProvider.google(clientId: clientId, clientSecret: clientSecret),
/// );
/// await auth.signInWithCredential(result.credential);
/// ```
Future<OAuthLoopbackResult> authorizeWithOAuthLoopback(
  OAuthLoopbackProvider provider, {
  SecurePresenter? presenter,
  SecureEnvironment? environment,
  Duration timeout = const Duration(minutes: 5),
  http.Client? httpClient,
  bool requireAccountCheck = false,
}) async {
  if (isProviderAppOnly(provider)) {
    presenter = _providerApp(provider, presenter, environment);
  }
  final String state = randomUnreservedString();
  final Pkce pkce = Pkce.generate();
  final String codeVerifier = pkce.verifier;
  final String? rawNonce = provider.useNonce ? randomUnreservedString() : null;
  final String? hashedNonce = rawNonce == null ? null : _sha256Hex(rawNonce);

  final OAuthFlow flow = OAuthFlow.authorization(
    providerId: provider.providerId,
    scopes: provider.scopes,
    rawNonce: rawNonce,
    hashedNonce: hashedNonce,
    authorizationUrl: (String redirectUri) =>
        provider.authorizationEndpoint.replace(
          queryParameters: <String, String>{
            ...provider.authorizationEndpoint.queryParameters,
            ...provider.customParameters,
            'client_id': provider.clientId,
            'redirect_uri': redirectUri,
            'response_type': 'code',
            'scope': provider.scopes.join(' '),
            'state': state,
            'code_challenge': pkce.challenge,
            'code_challenge_method': 'S256',
            'nonce': ?hashedNonce,
          },
        ),
    state: state,
    redirectPath: provider.redirectPath,
    port: provider.port,
    donePage: const SecurePage.message(
      title: 'Signed in',
      text:
          'You are signed in. You can close this window and return to the app.',
    ),
  );
  return runSecureFlow<OAuthLoopbackResult>(
    flow.map(
      (OAuthResult result) => switch (result) {
        OAuthRedirect() when isProviderAppOnly(provider) =>
          throw _providerAppOnlyError(provider),
        OAuthRedirect(
          :final Map<String, String> parameters,
          :final String redirectUri,
        ) =>
          _complete(
            provider,
            parameters,
            codeVerifier: codeVerifier,
            redirectUrl: redirectUri,
            rawNonce: rawNonce,
            hashedNonce: hashedNonce,
            httpClient: httpClient,
          ),
        OAuthTokens(:final String? idToken, :final String? accessToken) =>
          _fromTokens(
            provider,
            idToken: idToken,
            accessToken: accessToken,
            rawNonce: rawNonce,
            hashedNonce: hashedNonce,
          ),
      },
    ),
    presenter: presenter,
    environment: environment,
    timeout: timeout,
    requireAccountCheck: requireAccountCheck,
    timeoutMessage:
        'The sign-in did not complete within ${timeout.inSeconds} seconds: no sign-in '
        'redirect came back, or the code exchange did not finish in time.',
  );
}

Future<OAuthLoopbackResult> _complete(
  OAuthLoopbackProvider provider,
  Map<String, String> response, {
  required String codeVerifier,
  required String redirectUrl,
  required String? rawNonce,
  required String? hashedNonce,
  required http.Client? httpClient,
}) async {
  final String? error = response['error'];
  if (error != null) {
    // The value comes from the address bar: only a short code goes into the exception.
    final String? serverCode = _shortText(error);
    throw FirebaseAuthException(
      code: error == 'access_denied'
          ? 'user-cancelled'
          : 'invalid-oauth-response',
      serverCode: serverCode,
      message: error == 'access_denied'
          ? 'The user did not grant the requested permissions.'
          : 'The provider answered with an error'
                '${serverCode == null ? '' : ' ($serverCode)'}.',
    );
  }
  final String? code = response['code'];
  if (code == null || code.isEmpty) {
    throw const FirebaseAuthException(
      code: 'invalid-oauth-response',
      message: 'The sign-in redirect carried no authorization code.',
    );
  }

  final http.Client client = httpClient ?? http.Client();
  final Map<String, Object?> tokens;
  try {
    tokens = await _exchange(
      provider,
      client,
      code: code,
      codeVerifier: codeVerifier,
      redirectUrl: redirectUrl,
    );
  } finally {
    if (httpClient == null) {
      client.close();
    }
  }

  final String? idToken = _nonEmptyString(tokens['id_token']);
  final String? accessToken = _nonEmptyString(tokens['access_token']);
  if (idToken == null && accessToken == null) {
    throw const FirebaseAuthException(
      code: 'invalid-oauth-response',
      message:
          'The code exchange returned neither an ID token nor an access token.',
    );
  }
  _checkNonce(idToken, hashedNonce);
  final Object? scope = tokens['scope'];
  return OAuthLoopbackResult(
    credential: provider.credentialFor(
      idToken: idToken,
      accessToken: accessToken,
      rawNonce: rawNonce,
    ),
    idToken: idToken,
    accessToken: accessToken,
    refreshToken: _nonEmptyString(tokens['refresh_token']),
    expiresIn: _expiresIn(tokens['expires_in']),
    grantedScopes: scope is String
        ? scope.split(RegExp('[ ,]')).where((String s) => s.isNotEmpty).toList()
        : null,
    rawNonce: rawNonce,
  );
}

/// The provider app to run for a provider that signs in through one only
/// ([isProviderAppOnly]): [presenter] when it is one that can sign in with the provider, otherwise
/// (without [presenter]) the first such presenter registered in [environment]. Anything else
/// throws `operation-not-allowed` before anything is shown: a browser would end in a code
/// exchange that needs a client secret.
SecurePresenter _providerApp(
  OAuthLoopbackProvider provider,
  SecurePresenter? presenter,
  SecureEnvironment? environment,
) {
  if (presenter != null) {
    if (presenter is ProviderAppPresenter &&
        presenter.canSignIn(provider.providerId)) {
      return presenter;
    }
    throw _providerAppOnlyError(provider);
  }
  for (final SecurePresenter registered
      in (environment ?? SecureEnvironment.current()).registered) {
    if (registered is ProviderAppPresenter &&
        registered.canSignIn(provider.providerId)) {
      return registered;
    }
  }
  throw _providerAppOnlyError(provider);
}

FirebaseAuthException _providerAppOnlyError(
  OAuthLoopbackProvider provider,
) => FirebaseAuthException(
  code: 'operation-not-allowed',
  message:
      '${provider.providerId} signs in through its provider app only (pass one that can sign '
      'in as presenter): its code exchange would need a client secret, which must not ship '
      'with an app.',
);

/// The result of the tokens a provider app returned ([OAuthTokens]): no code exchange. Nothing
/// but the nonce ties these tokens to this request, so with a nonce the ID token must carry it,
/// and an access token alone needs [OAuthLoopbackProvider.acceptAccessTokenOnly].
OAuthLoopbackResult _fromTokens(
  OAuthLoopbackProvider provider, {
  required String? idToken,
  required String? accessToken,
  required String? rawNonce,
  required String? hashedNonce,
}) {
  final String? id = _nonEmptyString(idToken);
  final String? access = _nonEmptyString(accessToken);
  // OAuthTokens holds at least one token: without an ID token there is an access token.
  if (id == null && !provider.acceptAccessTokenOnly) {
    throw FirebaseAuthException(
      code: 'invalid-oauth-response',
      message:
          'The provider app returned an access token without an ID token, which nothing ties '
          'to this sign-in. Set acceptAccessTokenOnly on the OAuthLoopbackProvider of '
          '${provider.providerId} to accept it.',
    );
  }
  _checkNonce(id, hashedNonce, required: true);
  if (id != null && provider.sendNonceToFirebase && rawNonce == null) {
    // Fail closed: the provider's ID token needs the raw nonce at Firebase (Facebook's Limited
    // Login token does), and without one the credential would be refused or unbound.
    throw const FirebaseAuthException(
      code: 'missing-or-invalid-nonce',
      message:
          'The provider app returned an ID token, but this sign-in has no raw nonce to send '
          'with it. Use a provider with useNonce.',
    );
  }
  return OAuthLoopbackResult(
    credential: provider.credentialFor(
      idToken: id,
      accessToken: access,
      rawNonce: rawNonce,
    ),
    idToken: id,
    accessToken: access,
    rawNonce: rawNonce,
  );
}

/// Throws `missing-or-invalid-nonce` when [idToken] has a `nonce` claim that is not
/// [hashedNonce], or, when [required], none. Without [required] (a token from the code exchange,
/// which PKCE ties to this request) a token without the claim passes: Firebase checks the raw
/// nonce of the credential (as the JS SDK leaves the check to the backend).
void _checkNonce(
  String? idToken,
  String? hashedNonce, {
  bool required = false,
}) {
  if (idToken == null || hashedNonce == null) {
    return;
  }
  final Object? nonce = _claimsOf(idToken)?['nonce'];
  if (nonce == null && required) {
    throw const FirebaseAuthException(
      code: 'missing-or-invalid-nonce',
      message:
          'The ID token of the provider app carries no nonce, but one was sent.',
    );
  }
  if (nonce != null && !constantTimeEquals('$nonce', hashedNonce)) {
    throw const FirebaseAuthException(
      code: 'missing-or-invalid-nonce',
      message: 'The ID token carries another nonce than the one sent.',
    );
  }
}

/// Exchanges [code] at the token endpoint (form, RFC 6749 section 4.1.3), or through the provider's
/// [OAuthLoopbackProvider.exchangeCode], and returns the decoded token response.
Future<Map<String, Object?>> _exchange(
  OAuthLoopbackProvider provider,
  http.Client client, {
  required String code,
  required String codeVerifier,
  required String redirectUrl,
}) async {
  final OAuthCodeExchange? exchangeCode = provider.exchangeCode;
  if (exchangeCode != null) {
    try {
      return await Future<Map<String, Object?>>.sync(
        () => exchangeCode(
          OAuthAuthorizationCode(
            code: code,
            codeVerifier: codeVerifier,
            redirectUri: redirectUrl,
            clientId: provider.clientId,
          ),
        ),
      ).timeout(_networkTimeout);
    } on FirebaseAuthException {
      rethrow;
    } on TimeoutException {
      throw const FirebaseAuthException(
        code: 'network-request-failed',
        message: 'The code exchange did not answer in time.',
      );
    } on Object catch (e) {
      // The text of the error is the app's own (it can name a URL, a secret or an answer of its
      // server), so only its type is in the message; the error itself is the cause.
      throw FirebaseAuthException(
        code: 'invalid-credential',
        message:
            'The code exchange failed: exchangeCode threw a ${e.runtimeType}.',
        cause: e,
      );
    }
  }
  final http.Response response;
  try {
    response = await client
        .post(
          provider.tokenEndpoint,
          headers: <String, String>{'accept': 'application/json'},
          body: <String, String>{
            'grant_type': 'authorization_code',
            'code': code,
            'redirect_uri': redirectUrl,
            'client_id': provider.clientId,
            'code_verifier': codeVerifier,
            'client_secret': ?provider.clientSecret,
          },
        )
        .timeout(_networkTimeout);
  } on TimeoutException {
    throw const FirebaseAuthException(
      code: 'network-request-failed',
      message: 'The token endpoint did not answer in time.',
    );
  } on http.ClientException catch (e) {
    throw FirebaseAuthException(
      code: 'network-request-failed',
      message: 'The code exchange failed: ${e.message}',
    );
  } on SocketException catch (e) {
    throw FirebaseAuthException(
      code: 'network-request-failed',
      message: 'The code exchange failed: ${e.message}',
    );
  }

  Object? body;
  try {
    body = jsonDecode(response.body);
  } on FormatException {
    body = null;
  }
  // GitHub answers a refused code with status 200 and an `error` field.
  final bool errorIn200 =
      body is Map<String, Object?> &&
      body['error'] is String &&
      body['access_token'] == null &&
      body['id_token'] == null;
  if (response.statusCode != 200 || errorIn200) {
    // An OAuth error ({"error": "invalid_grant", ...}) or some other text. Neither carries a token.
    final String? serverCode = body is Map<String, Object?>
        ? _nonEmptyString(body['error'])
        : _shortText(response.body);
    throw FirebaseAuthException(
      code: 'invalid-credential',
      serverCode: serverCode,
      httpStatus: response.statusCode,
      message:
          'The token endpoint refused the authorization code'
          '${serverCode == null ? '' : ' ($serverCode)'}.',
    );
  }
  if (body is! Map<String, Object?>) {
    throw FirebaseAuthException(
      code: 'invalid-oauth-response',
      httpStatus: response.statusCode,
      message: 'The code exchange did not return a JSON object.',
    );
  }
  return body;
}

/// The S256 code challenge of RFC 7636: the unpadded base64url of the SHA-256 of the verifier.
String _sha256Hex(String value) =>
    sha256.convert(utf8.encode(value)).toString();

/// The claims of a JWT, without checking its signature (the Firebase backend checks it), or null if it is not one.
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

/// How long a request of the code exchange may take before it fails with `network-request-failed`.
const Duration _networkTimeout = Duration(seconds: 30);

/// The `expires_in` of a token response (a number or a numeric string, in seconds), or null when it is missing or
/// not a sane duration (negative, not finite, or longer than a year).
Duration? _expiresIn(Object? value) {
  final num? seconds = value is num
      ? value
      : value is String
      ? num.tryParse(value)
      : null;
  if (seconds == null ||
      !seconds.isFinite ||
      seconds < 0 ||
      seconds > const Duration(days: 366).inSeconds) {
    return null;
  }
  return Duration(seconds: seconds.toInt());
}

String? _nonEmptyString(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

/// [text] if it looks like an error code (one short line), else null: an unexpected body is not put in a message.
String? _shortText(String text) {
  final String trimmed = text.trim();
  return trimmed.isNotEmpty &&
          trimmed.length <= 64 &&
          RegExp(r'^[\w.\-]+$').hasMatch(trimmed)
      ? trimmed
      : null;
}
