// The HTTP client of the OAuth calls of the sign-in: the code exchange, the
// refresh, the revoke, and the two direct calls to Google that check what an
// exchange returned (userinfo, and Google's signing keys). Not exported: an
// implementation detail of the package.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// Why a call of [GoogleTokenClient] failed.
enum TokenClientFailure {
  /// The server answered with a status other than 200. When it is a 400, a
  /// 401 or a 403 whose body named an OAuth error code that this package
  /// knows, [TokenClientException.error] has it.
  rejected,

  /// The server answered with a redirect (a 3xx status). It is never
  /// followed: the request carries the code or a token.
  redirect,

  /// No complete answer came within the timeout of the call.
  timeout,

  /// The answer was larger than the size cap.
  tooLarge,

  /// The request could not be sent, or the answer broke off.
  network,

  /// A 200 whose body is not a token response: not a JSON object, without an
  /// access token or a lifetime, or with a value that no token response has
  /// (see [TokenResponse]).
  malformed,
}

/// What a [GoogleTokenClient.revoke] that completed did.
enum RevokeOutcome {
  /// Google revoked the token, and with it the grant.
  revoked,

  /// Google does not know the token (a 400 with the error `invalid_token`).
  ///
  /// For a refresh token the grant is gone: revoked before, or expired. For
  /// an access token it says nothing of the grant: Google answers the same
  /// for one that merely expired, while the grant and its refresh token
  /// live on. The caller decides what to tell the user.
  tokenUnknown,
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
  /// [GoogleTokenClient.knownErrors] and the status is 400, 401 or 403; null
  /// otherwise. Only ever set for [TokenClientFailure.rejected].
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
///
/// Every value was checked for its shape, so that none can break a header or
/// a log line later: the tokens are visible ASCII without a space, the ID
/// token has the three segments of a JWT. Nothing was checked for its
/// meaning: the ID token is not validated here.
class TokenResponse {
  const TokenResponse._({
    required this.accessToken,
    required this.requestedAt,
    required this.expiresIn,
    required this.refreshToken,
    required this.idToken,
    required this.scopes,
  });

  /// The access token: one or more visible ASCII characters, no space.
  final String accessToken;

  /// When the request was sent (UTC), before the answer: [expiresAt] counts
  /// from it, so that a slow answer never makes the token look fresher than
  /// it is.
  final DateTime requestedAt;

  /// The lifetime of [accessToken]: at least a second and at most a day.
  final Duration expiresIn;

  /// When [accessToken] expires at the latest: [requestedAt] plus
  /// [expiresIn].
  DateTime get expiresAt => requestedAt.add(expiresIn);

  /// The refresh token, when the answer has one (same characters as
  /// [accessToken]). A refresh usually has none: the one that was sent stays
  /// valid.
  final String? refreshToken;

  /// The ID token of THIS answer, not validated beyond its three base64url
  /// segments. Null when the answer has none, which a refresh may do: the
  /// client keeps no token between calls, so an earlier ID token is never
  /// handed back in its place. A sign-in must refuse an exchange without
  /// one.
  final String? idToken;

  /// The granted scopes (the `scope` of the answer, split at spaces), or
  /// null when the answer has no `scope`. An empty `scope` is an empty list.
  final List<String>? scopes;

  /// Without the tokens, and without the scopes: they are the server's text.
  @override
  String toString() {
    return 'TokenResponse(expiresIn: ${expiresIn.inSeconds}s, '
        'refreshToken: ${refreshToken != null}, idToken: ${idToken != null}, '
        'scopes: ${scopes?.length})';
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
/// * the request goes through an HTTP client that this class makes for the
///   call (a `dart:io` one) and closes after it. Never through the client an
///   app installed with `http.runWithClient`: such a client (a logging
///   wrapper, a native stack) would see the code, the tokens and the secret,
///   need not honour what follows, and is not this class's to close;
/// * a redirect is never followed ([TokenClientFailure.redirect]);
/// * the whole call, the body included, is bound by a timeout, which each
///   call can shorten ([TokenClientFailure.timeout]);
/// * the answer is read up to a size cap ([TokenClientFailure.tooLarge]);
/// * of an error answer only an OAuth code of [knownErrors] is kept (see
///   [TokenClientException]);
/// * of a token response only values of the expected shape are taken (see
///   [TokenResponse]).
///
/// What stays with the process: the `dart:io` client is made under the
/// current `HttpOverrides`. An app that installs one that accepts any
/// certificate gives up the TLS check that the direct mode relies on.
///
/// The client keeps nothing between calls.
class GoogleTokenClient {
  /// A client that calls Google's token endpoint itself.
  ///
  /// [clientSecret] is the secret of a "Desktop app" OAuth client, or null
  /// for a client without one. Never the secret of a Web client.
  ///
  /// [timeout] bounds each call that does not give its own.
  /// [maxResponseBytes] is the size cap of an answer.
  ///
  /// [httpClientFactory] is for tests only: it replaces the `dart:io` client
  /// of each call. The plugin never passes it.
  ///
  /// Throws an [ArgumentError] for an empty [clientId] or [clientSecret], and
  /// for a [timeout] or [maxResponseBytes] that is not more than zero.
  factory GoogleTokenClient.direct({
    required String clientId,
    String? clientSecret,
    Duration timeout = defaultTimeout,
    int maxResponseBytes = defaultMaxResponseBytes,
    @visibleForTesting http.Client Function()? httpClientFactory,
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
      httpClientFactory: httpClientFactory,
    );
  }

  /// A client that sends the code exchange and the refresh to
  /// [exchangeEndpoint], a server of the app that holds the client secret.
  ///
  /// The contract is the one of version 0.3. The request is a POST whose body
  /// is a JSON object (sent as `text/plain`, as before): `code`,
  /// `codeVerifier`, `clientId` and `redirectUrl` for an exchange,
  /// `refreshToken` and `clientId` for a refresh. A 200 answers with the JSON
  /// of Google's token endpoint. An error answers with a 400, a 401 or a 403
  /// and Google's error JSON (`{"error": "invalid_grant", ...}`); an error
  /// in any other form (plain text, another status) is a rejection without a
  /// code.
  ///
  /// [exchangeEndpoint] must be an `https` URL with a host, without user
  /// info (it would be sent as a Basic authorization) and without a
  /// fragment: the request carries the code and the refresh token. Anything
  /// else throws an [ArgumentError] that names the scheme and the host only
  /// (a query may hold a key), as do the values that
  /// [GoogleTokenClient.direct] refuses.
  factory GoogleTokenClient.endpoint({
    required String clientId,
    required Uri exchangeEndpoint,
    Duration timeout = defaultTimeout,
    int maxResponseBytes = defaultMaxResponseBytes,
    @visibleForTesting http.Client Function()? httpClientFactory,
  }) {
    if (!exchangeEndpoint.isScheme('https') ||
        exchangeEndpoint.host.isEmpty ||
        exchangeEndpoint.userInfo.isNotEmpty ||
        exchangeEndpoint.hasFragment) {
      throw ArgumentError.value(
        '${exchangeEndpoint.scheme}://${exchangeEndpoint.host}',
        'exchangeEndpoint',
        'must be an https URL without user info and without a fragment',
      );
    }
    return GoogleTokenClient._(
      clientId: clientId,
      clientSecret: null,
      exchangeEndpoint: exchangeEndpoint,
      timeout: timeout,
      maxResponseBytes: maxResponseBytes,
      httpClientFactory: httpClientFactory,
    );
  }

  GoogleTokenClient._({
    required String clientId,
    required String? clientSecret,
    required Uri? exchangeEndpoint,
    required Duration timeout,
    required int maxResponseBytes,
    required http.Client Function()? httpClientFactory,
  }) : _clientId = clientId,
       _clientSecret = clientSecret,
       _exchangeEndpoint = exchangeEndpoint,
       _timeout = timeout,
       _maxResponseBytes = maxResponseBytes,
       _httpClientFactory = httpClientFactory ?? _ioClient {
    if (clientId.isEmpty) {
      throw ArgumentError.value('', 'clientId', 'must not be empty');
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

  /// The timeout of a call that gives none: 30 seconds.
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
    'redirect_uri_mismatch',
    'unsupported_grant_type',
    'deleted_client',
    'disabled_client',
  };

  /// The statuses whose `error` code is believed. A 5xx that says
  /// `invalid_grant` is an outage, not a reason to drop a session.
  static const Set<int> _errorStatuses = <int>{400, 401, 403};

  /// The longest lifetime taken from a token response: a day, in seconds.
  /// Google's access tokens live an hour.
  static const int _maxExpiresIn = 24 * 60 * 60;

  /// An access or refresh token: visible ASCII, no space, no control
  /// character. So it can go into a header as it is (RFC 6750 allows less).
  static final RegExp _token = RegExp(r'^[\x21-\x7E]+$');

  /// A JWT in compact form: three base64url segments.
  static final RegExp _jwt = RegExp(
    r'^[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+$',
  );

  /// A scope: the NQCHAR of RFC 6749 (visible ASCII without `"` and `\`).
  static final RegExp _scope = RegExp(r'^[\x21\x23-\x5B\x5D-\x7E]+$');

  static final Uri _tokenEndpoint = Uri.parse(
    'https://oauth2.googleapis.com/token',
  );
  static final Uri _revokeEndpoint = Uri.parse(
    'https://oauth2.googleapis.com/revoke',
  );
  static final Uri _userinfoEndpoint = Uri.parse(
    'https://openidconnect.googleapis.com/v1/userinfo',
  );
  static final Uri _signingKeysEndpoint = Uri.parse(
    'https://www.googleapis.com/oauth2/v3/certs',
  );

  /// `max-age` of a `Cache-Control` header.
  static final RegExp _maxAge = RegExp(
    r'(?:^|,)\s*max-age\s*=\s*(\d{1,9})\s*(?:,|$)',
    caseSensitive: false,
  );

  final String _clientId;
  final String? _clientSecret;
  final Uri? _exchangeEndpoint;
  final Duration _timeout;
  final int _maxResponseBytes;
  final http.Client Function() _httpClientFactory;

  /// Whether the code exchange and the refresh go to the app's exchange
  /// endpoint ([GoogleTokenClient.endpoint]) rather than to Google directly.
  /// The ID token of such an answer came through a relay, so its signature
  /// must be verified.
  bool get viaEndpoint => _exchangeEndpoint != null;

  /// A `dart:io` client of this class's own, whatever `http.Client()` gives
  /// in this zone.
  static http.Client _ioClient() => IOClient();

  /// Exchanges the authorization [code] for tokens.
  ///
  /// [codeVerifier] is the PKCE verifier of the authorization request and
  /// [redirectUri] its `redirect_uri`.
  ///
  /// [timeout] is required: it is what is left of the sign-in run (less a
  /// margin, and shared with the calls that follow the exchange), so that the
  /// exchange cannot outlive the run. It replaces the timeout of the
  /// constructor, and one that is zero or less fails with
  /// [TokenClientFailure.timeout] without sending anything. Even so the
  /// answer can arrive just as the run ends: the sign-in stores the tokens
  /// only after its run returned them, or behind its generation guard, never
  /// from here.
  ///
  /// The ID token of the result is not validated here, and may be missing.
  ///
  /// Throws a [TokenClientException], or an [ArgumentError] for an empty
  /// argument.
  Future<TokenResponse> exchangeCode({
    required String code,
    required String codeVerifier,
    required String redirectUri,
    required Duration timeout,
  }) async {
    _notEmpty(code, 'code');
    _notEmpty(codeVerifier, 'codeVerifier');
    _notEmpty(redirectUri, 'redirectUri');
    final DateTime requestedAt = DateTime.now().toUtc();
    final Uri? endpoint = _exchangeEndpoint;
    final _Answer answer = endpoint != null
        ? await _postJson(endpoint, timeout, <String, String>{
            'code': code,
            'codeVerifier': codeVerifier,
            'clientId': _clientId,
            'redirectUrl': redirectUri,
          })
        : await _postForm(_tokenEndpoint, timeout, <String, String>{
            'grant_type': 'authorization_code',
            'code': code,
            'code_verifier': codeVerifier,
            'client_id': _clientId,
            'client_secret': ?_clientSecret,
            'redirect_uri': redirectUri,
          });
    return _tokens(answer, requestedAt);
  }

  /// Gets a new access token with [refreshToken].
  ///
  /// [timeout] replaces the timeout of the constructor for this call, as in
  /// [exchangeCode].
  ///
  /// The result has the ID token and the refresh token of this answer only,
  /// each null when the answer has none: see [TokenResponse.idToken].
  ///
  /// Throws a [TokenClientException], or an [ArgumentError] for an empty
  /// [refreshToken]. A refresh token that is expired or revoked gives
  /// [TokenClientFailure.rejected] with the error `invalid_grant`.
  Future<TokenResponse> refresh(
    String refreshToken, {
    Duration? timeout,
  }) async {
    _notEmpty(refreshToken, 'refreshToken');
    final DateTime requestedAt = DateTime.now().toUtc();
    final Uri? endpoint = _exchangeEndpoint;
    final _Answer answer = endpoint != null
        ? await _postJson(endpoint, timeout, <String, String>{
            'refreshToken': refreshToken,
            'clientId': _clientId,
          })
        : await _postForm(_tokenEndpoint, timeout, <String, String>{
            'grant_type': 'refresh_token',
            'refresh_token': refreshToken,
            'client_id': _clientId,
            'client_secret': ?_clientSecret,
          });
    return _tokens(answer, requestedAt);
  }

  /// Asks Google to revoke [token], a refresh token or an access token, and
  /// with it the grant it belongs to.
  ///
  /// A POST to Google with the token in the form body, never in the URL.
  /// [timeout] replaces the timeout of the constructor for this call.
  ///
  /// Completes with [RevokeOutcome.revoked], or with
  /// [RevokeOutcome.tokenUnknown] when Google does not know the token, which
  /// for an access token does not mean that the grant is gone: read
  /// [RevokeOutcome.tokenUnknown] before calling that a success.
  ///
  /// Throws a [TokenClientException], which never has the token, or an
  /// [ArgumentError] for an empty [token].
  Future<RevokeOutcome> revoke(String token, {Duration? timeout}) async {
    _notEmpty(token, 'token');
    final _Answer answer = await _postForm(
      _revokeEndpoint,
      timeout,
      <String, String>{'token': token},
    );
    if (answer.statusCode == 200) {
      return RevokeOutcome.revoked;
    }
    final TokenClientException error = _rejection(answer);
    if (error.failure == TokenClientFailure.rejected &&
        error.statusCode == 400 &&
        error.error == 'invalid_token') {
      return RevokeOutcome.tokenUnknown;
    }
    throw error;
  }

  /// Google's userinfo answer for [accessToken]: a GET to Google's OpenID
  /// Connect userinfo endpoint, always direct (never through the exchange
  /// endpoint), with the token in the `Authorization` header.
  ///
  /// [timeout] replaces the timeout of the constructor for this call, as in
  /// [exchangeCode]. A 200 whose body is not a JSON object fails with
  /// [TokenClientFailure.malformed].
  ///
  /// Throws a [TokenClientException], or an [ArgumentError] (with the name
  /// only) for an [accessToken] that is empty or has characters a token
  /// response could not have given.
  Future<Map<String, Object?>> userinfo(
    String accessToken, {
    Duration? timeout,
  }) async {
    if (!_token.hasMatch(accessToken)) {
      throw ArgumentError.value('', 'accessToken', 'is not an access token');
    }
    final _Answer answer = await _send(
      http.Request('GET', _userinfoEndpoint)
        ..headers['authorization'] = 'Bearer $accessToken',
      timeout,
    );
    if (answer.statusCode != 200) {
      throw _rejection(answer);
    }
    final Map<String, dynamic>? json = answer.json;
    if (json == null) {
      throw TokenClientException(
        TokenClientFailure.malformed,
        statusCode: answer.statusCode,
      );
    }
    return Map<String, Object?>.unmodifiable(json);
  }

  /// Google's signing keys (the JWK Set of `jwks_uri` in Google's discovery
  /// document), for the check of an ID token that came through the exchange
  /// endpoint. A GET to Google, always direct.
  ///
  /// [timeout] replaces the timeout of the constructor for this call. A 200
  /// whose body is not a JSON object with a `keys` array fails with
  /// [TokenClientFailure.malformed]; entries of the array that are not
  /// objects are left out (the verifier judges the rest).
  ///
  /// Throws a [TokenClientException].
  Future<SigningKeySet> signingKeys({Duration? timeout}) async {
    final _Answer answer = await _send(
      http.Request('GET', _signingKeysEndpoint),
      timeout,
    );
    if (answer.statusCode != 200) {
      throw _rejection(answer);
    }
    final dynamic keys = answer.json?['keys'];
    if (keys is! List<dynamic>) {
      throw TokenClientException(
        TokenClientFailure.malformed,
        statusCode: answer.statusCode,
      );
    }
    final RegExpMatch? maxAge = answer.cacheControl == null
        ? null
        : _maxAge.firstMatch(answer.cacheControl!);
    return SigningKeySet._(
      List<Map<String, Object?>>.unmodifiable(
        keys.whereType<Map<String, dynamic>>().map(
          Map<String, Object?>.unmodifiable,
        ),
      ),
      maxAge == null ? null : Duration(seconds: int.parse(maxAge.group(1)!)),
    );
  }

  /// The name only: the value may be a secret.
  static void _notEmpty(String value, String name) {
    if (value.isEmpty) {
      throw ArgumentError.value('', name, 'must not be empty');
    }
  }

  Future<_Answer> _postForm(
    Uri url,
    Duration? timeout,
    Map<String, String> fields,
  ) {
    return _send(http.Request('POST', url)..bodyFields = fields, timeout);
  }

  Future<_Answer> _postJson(
    Uri url,
    Duration? timeout,
    Map<String, String> fields,
  ) {
    // No content type is set, so the body goes as text/plain: the endpoints
    // written for 0.3 parse the text themselves (`JSON.parse(req.body)`), and
    // a server that parses application/json for them would break that.
    return _send(http.Request('POST', url)..body = jsonEncode(fields), timeout);
  }

  /// Sends [request] and reads the answer, within [timeout] (the one of the
  /// constructor when null) and up to the size cap. Nothing of an error of
  /// the HTTP stack is kept: its text may have the URL or what the server
  /// sent.
  Future<_Answer> _send(http.Request request, Duration? timeout) {
    // The caller's trace: the failures below happen in timers and callbacks.
    final StackTrace stackTrace = StackTrace.current;
    timeout ??= _timeout;
    if (timeout <= Duration.zero) {
      // Nothing is left of the caller's budget: nothing is sent.
      return Future<_Answer>.error(
        const TokenClientException(TokenClientFailure.timeout),
        stackTrace,
      );
    }

    // Never followed: a redirect would send the code, the token or the
    // secret again to wherever the answer points.
    request.followRedirects = false;
    request.headers['accept'] = 'application/json';

    final Completer<_Answer> completer = Completer<_Answer>();
    http.Client? client;
    StreamSubscription<List<int>>? subscription;
    Timer? timer;

    void drop(Stream<List<int>> body) {
      try {
        body.listen(null).cancel().catchError((Object _) {});
      } catch (_) {
        // A body that cannot be listened to has nothing to drop.
      }
    }

    void finish({_Answer? answer, TokenClientFailure? failure}) {
      if (completer.isCompleted) {
        return;
      }
      timer?.cancel();
      // Dropping the body and closing the client ends the connection, so
      // nothing more is read after a timeout or past the cap. The client is
      // this call's own.
      try {
        subscription?.cancel().catchError((Object _) {});
        client?.close();
      } catch (_) {
        // Nothing to do about a client that cannot be closed.
      }
      if (answer != null) {
        completer.complete(answer);
      } else {
        completer.completeError(TokenClientException(failure!), stackTrace);
      }
    }

    timer = Timer(timeout, () => finish(failure: TokenClientFailure.timeout));

    void onResponse(http.StreamedResponse response) {
      if (completer.isCompleted) {
        // Too late: the timeout came first. The answer is dropped unread.
        drop(response.stream);
        return;
      }
      final int? declared = response.contentLength;
      if (declared != null && declared > _maxResponseBytes) {
        finish(failure: TokenClientFailure.tooLarge);
        drop(response.stream);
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
          answer: _Answer(
            response.statusCode,
            body.takeBytes(),
            response.headers['cache-control'],
          ),
        ),
        cancelOnError: true,
      );
    }

    try {
      client = _httpClientFactory();
      client.send(request).then((http.StreamedResponse response) {
        try {
          onResponse(response);
        } catch (_) {
          finish(failure: TokenClientFailure.network);
        }
      }, onError: (Object _) => finish(failure: TokenClientFailure.network));
    } catch (_) {
      // The factory or `send` threw before giving a future.
      finish(failure: TokenClientFailure.network);
    }

    return completer.future;
  }

  TokenResponse _tokens(_Answer answer, DateTime requestedAt) {
    if (answer.statusCode != 200) {
      throw _rejection(answer);
    }
    final TokenResponse? tokens = _parse(answer.json, requestedAt);
    if (tokens == null) {
      throw TokenClientException(
        TokenClientFailure.malformed,
        statusCode: answer.statusCode,
      );
    }
    return tokens;
  }

  /// The token response in [json], or null when it is not one. A value that
  /// is present must have its shape: one of the wrong type or with other
  /// characters is not skipped, the whole answer is refused.
  static TokenResponse? _parse(
    Map<String, dynamic>? json,
    DateTime requestedAt,
  ) {
    if (json == null) {
      return null;
    }
    final dynamic accessToken = json['access_token'];
    final dynamic expiresIn = json['expires_in'];
    final dynamic refreshToken = json['refresh_token'];
    final dynamic idToken = json['id_token'];
    final dynamic tokenType = json['token_type'];
    final dynamic scope = json['scope'];

    if (accessToken is! String || !_token.hasMatch(accessToken)) {
      return null;
    }
    if (expiresIn is! num ||
        !expiresIn.isFinite ||
        expiresIn < 1 ||
        expiresIn > _maxExpiresIn) {
      return null;
    }
    if (refreshToken != null &&
        (refreshToken is! String || !_token.hasMatch(refreshToken))) {
      return null;
    }
    if (idToken != null && (idToken is! String || !_jwt.hasMatch(idToken))) {
      return null;
    }
    // The tokens are used as Bearer tokens: another type is not understood.
    if (tokenType != null &&
        (tokenType is! String || tokenType.toLowerCase() != 'bearer')) {
      return null;
    }
    List<String>? scopes;
    if (scope != null) {
      if (scope is! String) {
        return null;
      }
      scopes = scope.split(' ').where((String s) => s.isNotEmpty).toList();
      if (!scopes.every(_scope.hasMatch)) {
        return null;
      }
    }
    return TokenResponse._(
      accessToken: accessToken,
      requestedAt: requestedAt,
      expiresIn: Duration(seconds: expiresIn.floor()),
      refreshToken: refreshToken as String?,
      idToken: idToken as String?,
      scopes: scopes == null ? null : List<String>.unmodifiable(scopes),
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
    String? error;
    if (_errorStatuses.contains(statusCode)) {
      final Map<String, dynamic>? json = answer.json;
      final dynamic value = json == null ? null : json['error'];
      if (value is String && knownErrors.contains(value)) {
        error = value;
      }
    }
    return TokenClientException(
      TokenClientFailure.rejected,
      statusCode: statusCode,
      error: error,
    );
  }
}

/// Google's signing keys, as [GoogleTokenClient.signingKeys] read them.
final class SigningKeySet {
  const SigningKeySet._(this.keys, this.maxAge);

  /// The objects of the `keys` array, for `verifyRs256Jwt`.
  final List<Map<String, Object?>> keys;

  /// The `max-age` of the answer's `Cache-Control`, or null without one.
  final Duration? maxAge;

  @override
  String toString() =>
      'SigningKeySet(${keys.length} keys, maxAge: ${maxAge?.inSeconds})';
}

/// The status and the body of an answer, at most the size cap long.
class _Answer {
  _Answer(this.statusCode, this._body, this.cacheControl);

  final int statusCode;
  final Uint8List _body;

  /// The `Cache-Control` header, for the signing keys.
  final String? cacheControl;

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
