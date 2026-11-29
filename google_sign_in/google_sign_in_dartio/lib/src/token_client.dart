// The HTTP client of the OAuth calls of the sign-in: the code exchange, the
// refresh and the revoke. Not exported: an implementation detail of the
// package.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

/// Why a call of [GoogleTokenClient] failed.
enum TokenClientFailure {
  /// The server answered with a status other than 200. When its body named an
  /// OAuth error code that this package knows,
  /// [TokenClientException.error] has it.
  rejected,

  /// The server answered with a redirect (a 3xx status). It is never
  /// followed: the request carries the code or a token.
  redirect,

  /// No complete answer came within the timeout.
  timeout,

  /// The answer was larger than the size cap.
  tooLarge,

  /// The request could not be sent, or the answer broke off.
  network,

  /// A 200 whose body is not a token response.
  malformed,
}

/// The failure of a call of [GoogleTokenClient].
///
/// It carries a [failure], the HTTP status and at most one of a fixed list of
/// OAuth error codes. Nothing else of the server's answer is kept: neither
/// `error_description` nor the body, which a server (or whoever answers in
/// its place) fills as it likes, and nothing of the request, which carries
/// the code, the tokens and the client secret.
class TokenClientException implements Exception {
  /// Creates the failure of a call.
  const TokenClientException(this.failure, {this.statusCode, this.error});

  /// Why the call failed.
  final TokenClientFailure failure;

  /// The HTTP status of the answer, for [TokenClientFailure.rejected],
  /// [TokenClientFailure.redirect] and [TokenClientFailure.malformed].
  final int? statusCode;

  /// The OAuth `error` code of the answer when it is one of
  /// [GoogleTokenClient.knownErrors], null otherwise. Only ever set for
  /// [TokenClientFailure.rejected].
  final String? error;

  @override
  String toString() {
    final StringBuffer buffer = StringBuffer('TokenClientException(')
      ..write(failure.toString().split('.').last);
    if (statusCode != null) {
      buffer.write(', status $statusCode');
    }
    if (error != null) {
      buffer.write(', $error');
    }
    buffer.write(')');
    return buffer.toString();
  }
}

/// The tokens of a code exchange or of a refresh.
class TokenResponse {
  const TokenResponse._({
    required this.accessToken,
    required this.expiresIn,
    required this.refreshToken,
    required this.idToken,
    required this.scopes,
  });

  /// The access token. Never empty.
  final String accessToken;

  /// The lifetime of [accessToken], counted from the answer. More than zero
  /// and at most a year.
  final Duration expiresIn;

  /// The refresh token, when the answer has one. A refresh usually has none:
  /// the one that was sent stays valid.
  final String? refreshToken;

  /// The ID token of THIS answer, not validated. Null when the answer has
  /// none, which a refresh may do: the client keeps no token between calls,
  /// so an earlier ID token is never handed back in its place.
  final String? idToken;

  /// The granted scopes (the `scope` of the answer, split), or null when the
  /// answer does not say.
  final List<String>? scopes;

  /// Without the tokens.
  @override
  String toString() {
    return 'TokenResponse(expiresIn: ${expiresIn.inSeconds}s, '
        'refreshToken: ${refreshToken != null}, idToken: ${idToken != null}, '
        'scopes: $scopes)';
  }
}

/// The client of Google's OAuth endpoints for a native app: the code exchange
/// (with PKCE), the refresh and the revoke.
///
/// There are two ways to reach the token endpoint:
///
/// * [GoogleTokenClient.direct]: a form POST to Google's token endpoint, with
///   the client secret when the client has one. Only the secret of a
///   "Desktop app" client may be given: Google does not treat that one as a
///   secret. The secret of a Web client is confidential and must never ship
///   with an app.
/// * [GoogleTokenClient.endpoint]: a JSON POST to a server of the app that
///   holds the client secret, makes the call and answers with Google's JSON.
///
/// The revoke always goes to Google directly: it needs no secret.
///
/// Every call is defended the same way, because its request carries the code,
/// a token or the secret and its answer is not trusted:
///
/// * a redirect is never followed ([TokenClientFailure.redirect]);
/// * the whole call, the body included, is bound by a timeout
///   ([TokenClientFailure.timeout]);
/// * the answer is read up to a size cap ([TokenClientFailure.tooLarge]);
/// * of an error answer only an OAuth code of [knownErrors] is kept (see
///   [TokenClientException]).
///
/// The client keeps nothing between calls. Each call makes its HTTP client
/// with `http.Client()` and closes it, so a test replaces it with
/// `http.runWithClient`.
class GoogleTokenClient {
  /// A client that calls Google's token endpoint itself.
  ///
  /// [clientSecret] is the secret of a "Desktop app" OAuth client, or null
  /// for a client without one. Never the secret of a Web client.
  ///
  /// [timeout] bounds each call. A sign-in gives its exchange a timeout
  /// shorter than what is left of the run, so that the call cannot outlive
  /// it. [maxResponseBytes] is the size cap of an answer.
  ///
  /// Throws an [ArgumentError] for an empty [clientId] or [clientSecret], and
  /// for a [timeout] or [maxResponseBytes] that is not more than zero.
  factory GoogleTokenClient.direct({
    required String clientId,
    String? clientSecret,
    Duration timeout = defaultTimeout,
    int maxResponseBytes = defaultMaxResponseBytes,
  }) {
    if (clientSecret != null && clientSecret.isEmpty) {
      throw ArgumentError.value('', 'clientSecret', 'must not be empty');
    }
    return GoogleTokenClient._(
      clientId: clientId,
      clientSecret: clientSecret,
      exchangeEndpoint: null,
      timeout: timeout,
      maxResponseBytes: maxResponseBytes,
    );
  }

  /// A client that sends the code exchange and the refresh to
  /// [exchangeEndpoint], a server of the app that holds the client secret.
  ///
  /// The contract is the one of version 0.3. The request is a POST whose body
  /// is a JSON object (sent as `text/plain`, as before): `code`,
  /// `codeVerifier`, `clientId` and `redirectUrl` for an exchange,
  /// `refreshToken` and `clientId` for a refresh. A 200 answers with the JSON
  /// of Google's token endpoint; an error answers with another status and,
  /// if it can, with Google's error JSON.
  ///
  /// [exchangeEndpoint] must be an `https` URL with a host: the request
  /// carries the code and the refresh token. Anything else throws an
  /// [ArgumentError], as do the values that [GoogleTokenClient.direct]
  /// refuses.
  factory GoogleTokenClient.endpoint({
    required String clientId,
    required Uri exchangeEndpoint,
    Duration timeout = defaultTimeout,
    int maxResponseBytes = defaultMaxResponseBytes,
  }) {
    if (!exchangeEndpoint.isScheme('https') || exchangeEndpoint.host.isEmpty) {
      throw ArgumentError.value(
        exchangeEndpoint,
        'exchangeEndpoint',
        'must be an https URL',
      );
    }
    return GoogleTokenClient._(
      clientId: clientId,
      clientSecret: null,
      exchangeEndpoint: exchangeEndpoint,
      timeout: timeout,
      maxResponseBytes: maxResponseBytes,
    );
  }

  GoogleTokenClient._({
    required String clientId,
    required String? clientSecret,
    required Uri? exchangeEndpoint,
    required Duration timeout,
    required int maxResponseBytes,
  })  : _clientId = clientId,
        _clientSecret = clientSecret,
        _exchangeEndpoint = exchangeEndpoint,
        _timeout = timeout,
        _maxResponseBytes = maxResponseBytes {
    if (clientId.isEmpty) {
      throw ArgumentError.value(clientId, 'clientId', 'must not be empty');
    }
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'must be more than zero');
    }
    if (maxResponseBytes <= 0) {
      throw ArgumentError.value(
        maxResponseBytes,
        'maxResponseBytes',
        'must be more than zero',
      );
    }
  }

  /// The timeout of a call when none is given: 30 seconds. Shorter than a
  /// sign-in run, which lasts five minutes by default.
  static const Duration defaultTimeout = Duration(seconds: 30);

  /// The size cap of an answer when none is given: 64 KiB. A token response
  /// of Google is a few kilobytes.
  static const int defaultMaxResponseBytes = 64 * 1024;

  /// The OAuth error codes that [TokenClientException.error] may have. Any
  /// other `error` of an answer is dropped.
  static const Set<String> knownErrors = <String>{
    'invalid_grant',
    'invalid_client',
    'invalid_request',
    'invalid_scope',
    'unauthorized_client',
    'access_denied',
    'invalid_token',
  };

  /// A lifetime no token response has: a year, in seconds.
  static const int _maxExpiresIn = 365 * 24 * 60 * 60;

  static final Uri _tokenEndpoint =
      Uri.parse('https://oauth2.googleapis.com/token');
  static final Uri _revokeEndpoint =
      Uri.parse('https://oauth2.googleapis.com/revoke');

  final String _clientId;
  final String? _clientSecret;
  final Uri? _exchangeEndpoint;
  final Duration _timeout;
  final int _maxResponseBytes;

  /// Exchanges the authorization [code] for tokens.
  ///
  /// [codeVerifier] is the PKCE verifier of the authorization request and
  /// [redirectUri] its `redirect_uri`.
  ///
  /// The ID token of the result is not validated here.
  ///
  /// Throws a [TokenClientException].
  Future<TokenResponse> exchangeCode({
    required String code,
    required String codeVerifier,
    required String redirectUri,
  }) async {
    final Uri? endpoint = _exchangeEndpoint;
    final _Answer answer = endpoint != null
        ? await _postJson(endpoint, <String, String>{
            'code': code,
            'codeVerifier': codeVerifier,
            'clientId': _clientId,
            'redirectUrl': redirectUri,
          })
        : await _postForm(_tokenEndpoint, <String, String>{
            'grant_type': 'authorization_code',
            'code': code,
            'code_verifier': codeVerifier,
            'client_id': _clientId,
            if (_clientSecret != null) 'client_secret': _clientSecret!,
            'redirect_uri': redirectUri,
          });
    return _tokens(answer);
  }

  /// Gets a new access token with [refreshToken].
  ///
  /// The result has the ID token and the refresh token of this answer only,
  /// each null when the answer has none: see [TokenResponse.idToken].
  ///
  /// Throws a [TokenClientException]. A refresh token that is expired or
  /// revoked gives [TokenClientFailure.rejected] with the error
  /// `invalid_grant`.
  Future<TokenResponse> refresh(String refreshToken) async {
    final Uri? endpoint = _exchangeEndpoint;
    final _Answer answer = endpoint != null
        ? await _postJson(endpoint, <String, String>{
            'refreshToken': refreshToken,
            'clientId': _clientId,
          })
        : await _postForm(_tokenEndpoint, <String, String>{
            'grant_type': 'refresh_token',
            'refresh_token': refreshToken,
            'client_id': _clientId,
            if (_clientSecret != null) 'client_secret': _clientSecret!,
          });
    return _tokens(answer);
  }

  /// Revokes [token], a refresh token or an access token, and with it the
  /// grant it belongs to.
  ///
  /// A POST to Google with the token in the form body, never in the URL.
  /// Completes when the token is revoked, which includes a token that Google
  /// no longer knows (a 400 with the error `invalid_token`: expired or
  /// revoked before).
  ///
  /// Throws a [TokenClientException], which never has the token.
  Future<void> revoke(String token) async {
    final _Answer answer =
        await _postForm(_revokeEndpoint, <String, String>{'token': token});
    if (answer.statusCode == 200) {
      return;
    }
    final TokenClientException error = _rejection(answer);
    if (error.failure == TokenClientFailure.rejected &&
        error.statusCode == 400 &&
        error.error == 'invalid_token') {
      return;
    }
    throw error;
  }

  Future<_Answer> _postForm(Uri url, Map<String, String> fields) {
    return _send(http.Request('POST', url)..bodyFields = fields);
  }

  Future<_Answer> _postJson(Uri url, Map<String, String> fields) {
    // No content type is set, so the body goes as text/plain: the endpoints
    // written for 0.3 parse the text themselves (`JSON.parse(req.body)`), and
    // a server that parses application/json for them would break that.
    return _send(http.Request('POST', url)..body = jsonEncode(fields));
  }

  /// Sends [request] and reads the answer, within the timeout and up to the
  /// size cap. Nothing of an error of the HTTP stack is kept: its text may
  /// have the URL or what the server sent.
  Future<_Answer> _send(http.Request request) {
    // Never followed: a redirect would send the code, the token or the
    // secret again to wherever the answer points.
    request.followRedirects = false;
    request.headers['accept'] = 'application/json';

    final http.Client client = http.Client();
    final Completer<_Answer> completer = Completer<_Answer>();
    StreamSubscription<List<int>>? subscription;
    Timer? timer;

    void finish({_Answer? answer, TokenClientFailure? failure}) {
      if (completer.isCompleted) {
        return;
      }
      timer?.cancel();
      // Dropping the body and closing the client ends the connection, so
      // nothing more is read after a timeout or past the cap.
      subscription?.cancel().catchError((Object _) {});
      try {
        client.close();
      } catch (_) {
        // Nothing to do about a client that cannot be closed.
      }
      if (answer != null) {
        completer.complete(answer);
      } else {
        completer.completeError(
          TokenClientException(failure!),
          StackTrace.current,
        );
      }
    }

    timer = Timer(
      _timeout,
      () => finish(failure: TokenClientFailure.timeout),
    );

    Future<http.StreamedResponse>.sync(() => client.send(request)).then(
      (http.StreamedResponse response) {
        if (completer.isCompleted) {
          // Too late: the timeout came first. Drop the body.
          response.stream.listen(null).cancel().catchError((Object _) {});
          return;
        }
        final int? declared = response.contentLength;
        if (declared != null && declared > _maxResponseBytes) {
          finish(failure: TokenClientFailure.tooLarge);
          return;
        }
        final BytesBuilder body = BytesBuilder(copy: false);
        subscription = response.stream.listen(
          (List<int> chunk) {
            if (body.length + chunk.length > _maxResponseBytes) {
              finish(failure: TokenClientFailure.tooLarge);
            } else {
              body.add(chunk);
            }
          },
          onError: (Object _) => finish(failure: TokenClientFailure.network),
          onDone: () => finish(
            answer: _Answer(response.statusCode, body.takeBytes()),
          ),
          cancelOnError: true,
        );
      },
      onError: (Object _) => finish(failure: TokenClientFailure.network),
    );

    return completer.future;
  }

  TokenResponse _tokens(_Answer answer) {
    if (answer.statusCode != 200) {
      throw _rejection(answer);
    }
    final Map<String, dynamic>? json = answer.json;
    final String? accessToken = _string(json, 'access_token');
    final dynamic expiresIn = json == null ? null : json['expires_in'];
    if (accessToken == null ||
        expiresIn is! num ||
        !expiresIn.isFinite ||
        expiresIn < 1 ||
        expiresIn > _maxExpiresIn) {
      throw TokenClientException(
        TokenClientFailure.malformed,
        statusCode: answer.statusCode,
      );
    }
    final String? scope = _string(json, 'scope');
    return TokenResponse._(
      accessToken: accessToken,
      expiresIn: Duration(seconds: expiresIn.floor()),
      refreshToken: _string(json, 'refresh_token'),
      idToken: _string(json, 'id_token'),
      scopes: scope == null
          ? null
          : List<String>.unmodifiable(
              scope.split(' ').where((String s) => s.isNotEmpty),
            ),
    );
  }

  /// The failure of an answer that is not a 200. Only the status and an
  /// allow-listed error code leave this function.
  static TokenClientException _rejection(_Answer answer) {
    final int statusCode = answer.statusCode;
    if (statusCode >= 300 && statusCode < 400) {
      return TokenClientException(
        TokenClientFailure.redirect,
        statusCode: statusCode,
      );
    }
    final String? error = _string(answer.json, 'error');
    return TokenClientException(
      TokenClientFailure.rejected,
      statusCode: statusCode,
      error: knownErrors.contains(error) ? error : null,
    );
  }

  /// The value of [key] when it is a string that is not empty.
  static String? _string(Map<String, dynamic>? json, String key) {
    final dynamic value = json == null ? null : json[key];
    return value is String && value.isNotEmpty ? value : null;
  }
}

/// The status and the body of an answer, at most the size cap long.
class _Answer {
  _Answer(this.statusCode, this._body);

  final int statusCode;
  final Uint8List _body;

  /// The body as a JSON object, or null when it is not one.
  Map<String, dynamic>? get json {
    try {
      final dynamic value = jsonDecode(utf8.decode(_body));
      return value is Map<String, dynamic> ? value : null;
    } on FormatException {
      return null;
    }
  }
}
