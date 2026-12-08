import 'dart:async';
import 'dart:convert';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:firebase_app_check_dart/src/app_check_token.dart';
import 'package:firebase_app_check_dart/src/clocks.dart';
import 'package:firebase_app_check_dart/src/exception.dart';
import 'package:firebase_app_check_dart/src/ttl.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

final RegExp _apiKeyPattern = RegExp(r'^A[A-Za-z0-9_-]{38}$');

/// The shape of an app id and of a project id (or number): a letter or digit, then up to 127
/// letters, digits, ".", "_", ":" or "-". An app id must also hold a ":".
final RegExp _idPattern = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$');
final RegExp _serverStatusPattern = RegExp(r'^[A-Z_]{1,64}$');

/// The code points, beyond the controls, that are removed from a server message before the
/// credential of the request is looked for, as inclusive ranges: Unicode's Default_Ignorable_Code_Point set (from
/// DerivedCoreProperties.txt), plus the line and paragraph separators and the interlinear
/// annotation marks, which print nothing either.
const List<(int, int)> _ignorableRanges = <(int, int)>[
  (0x00ad, 0x00ad), // soft hyphen
  (0x034f, 0x034f), // combining grapheme joiner
  (0x061c, 0x061c), // Arabic letter mark
  (0x115f, 0x1160), // Hangul choseong and jungseong fillers
  (0x17b4, 0x17b5), // Khmer inherent vowels
  (0x180b, 0x180f), // Mongolian variation selectors and vowel separator
  (0x200b, 0x200f), // zero-width characters and directional marks
  (0x2028, 0x202e), // line and paragraph separators, directional embeddings
  (0x2060, 0x206f), // word joiner, invisible operators, directional isolates
  (0x3164, 0x3164), // Hangul filler
  (0xfe00, 0xfe0f), // variation selectors 1 to 16
  (0xfeff, 0xfeff), // byte order mark
  (0xffa0, 0xffa0), // halfwidth Hangul filler
  (0xfff0, 0xfffb), // unassigned specials and interlinear annotation marks
  (0x1bca0, 0x1bca3), // shorthand format controls
  (0x1d173, 0x1d17a), // musical symbol format controls
  (0xe0000, 0xe0fff), // tags and variation selectors 17 to 256
];

/// The cap on a 2xx body, and the bytes kept of any other body.
const int _bodyCap = 16384;

/// The provider deadline: the time one exchange may take, from the send to the end of the body,
/// and the time a custom provider's callback may take. With the 8 s of the seam and the 10 s of
/// the callers it is one set that changes together.
@internal
const Duration providerDeadline = Duration(seconds: 7);

/// The kind of credential an exchange trades for an App Check token: the method of the endpoint
/// and the field of the request body that carries the credential.
@internal
enum ExchangeKind {
  /// A debug token.
  debug('exchangeDebugToken', 'debug_token'),

  /// A reCAPTCHA Enterprise token.
  recaptchaEnterprise(
    'exchangeRecaptchaEnterpriseToken',
    'recaptcha_enterprise_token',
  );

  const ExchangeKind(this.method, this.field);

  /// The method after the `:` of the request path.
  final String method;

  /// The name of the body field that holds the credential.
  final String field;
}

/// Sends the token exchange: one HTTPS POST that trades a credential (a debug token, a reCAPTCHA
/// token) for an App Check token.
///
/// The credential travels only in the body of that request and the API key only in its
/// `X-Goog-Api-Key` header, both only to the origin given to the constructor. Neither appears in
/// an exception.
@internal
final class ExchangeClient {
  /// A client that posts to [origin] for the app of [projectId] and [appId], with [apiKey].
  ///
  /// [origin] must pass `checkOrigin`. An empty [projectId], [appId] or [apiKey] is accepted here
  /// and refused by [exchange]; a malformed one is an [ArgumentError], as in [checkOptions].
  /// [apiKeyHeaders] name the app to a restricted [apiKey].
  /// [client] is not closed by this class. Completing [closed] aborts a request in flight.
  ExchangeClient({
    required http.Client client,
    required Uri origin,
    required String projectId,
    required String appId,
    required String apiKey,
    Map<String, String> apiKeyHeaders = const <String, String>{},
    required Clocks clocks,
    required Future<void> closed,
  }) : _client = client,
       _origin = checkOrigin(origin),
       _projectId = projectId,
       _appId = appId,
       _apiKey = apiKey,
       _apiKeyHeaders = apiKeyHeaders,
       _clocks = clocks,
       _closed = closed {
    _checkWellFormed(apiKey: apiKey, appId: appId, projectId: projectId);
    closed.whenComplete(() => _isClosed = true).ignore();
  }

  final http.Client _client;
  final Uri _origin;
  final String _projectId;
  final String _appId;
  final String _apiKey;
  final Map<String, String> _apiKeyHeaders;
  final Clocks _clocks;
  final Future<void> _closed;
  bool _isClosed = false;

  /// Throws an [ArgumentError] when `apiKey`, `appId` or `projectId` of [options] is missing,
  /// empty or malformed. The error names the option and never its value.
  static void checkOptions(FirebaseOptions options) {
    final String? missing = options.apiKey.isEmpty
        ? 'apiKey'
        : options.appId.isEmpty
        ? 'appId'
        : (options.projectId ?? '').isEmpty
        ? 'projectId'
        : null;
    if (missing != null) {
      throw ArgumentError(
        'is missing; this App Check provider needs it.',
        'FirebaseOptions.$missing',
      );
    }
    _checkWellFormed(
      apiKey: options.apiKey,
      appId: options.appId,
      projectId: options.projectId ?? '',
    );
  }

  /// Exchanges [credential], a credential of [kind], for a session token, or with [limitedUse]
  /// for a limited-use token. The request may take [deadline], from the send to the end of the
  /// body: the provider deadline, or what is left of it when the provider spent a part before the
  /// exchange.
  ///
  /// The result is issued at the readings both clocks gave before the request was sent, so a token
  /// is never believed to live longer than it does.
  ///
  /// Throws a [StateError] before any request when an option is missing or empty. Throws a
  /// [FirebaseAppCheckException] without `retryAfter`: `fetch-network-error`, `fetch-timeout`,
  /// `fetch-status-error`, `fetch-parse-error`, or `app-check-closed` when the close signal
  /// completed before or during the request.
  Future<SessionToken> exchange({
    required ExchangeKind kind,
    required String credential,
    required bool limitedUse,
    Duration deadline = providerDeadline,
  }) async {
    _checkPresent();
    if (_isClosed) {
      throw appCheckClosed();
    }
    // Whole milliseconds, as a stored record keeps them: two copies of one token then compare
    // equal by issue time on every platform.
    final DateTime issuedWall = DateTime.fromMillisecondsSinceEpoch(
      _clocks.wallNow().millisecondsSinceEpoch,
      isUtc: true,
    );
    final Duration issuedMono = _clocks.monoNow();
    final CappedResponse response = await _send(
      kind,
      credential,
      limitedUse,
      deadline,
    );
    if (response.statusCode != 200) {
      throw _statusError(response, credential);
    }
    final ({String token, Duration ttl}) answer = _parseAnswer(
      response.body,
      credential,
    );
    return SessionToken(
      token: answer.token,
      issuedWall: issuedWall,
      issuedMono: issuedMono,
      ttl: answer.ttl,
    );
  }

  void _checkPresent() {
    final String? missing = _apiKey.isEmpty
        ? 'apiKey'
        : _appId.isEmpty
        ? 'appId'
        : _projectId.isEmpty
        ? 'projectId'
        : null;
    if (missing != null) {
      throw StateError(
        'FirebaseOptions.$missing is missing; this App Check provider needs it.',
      );
    }
  }

  Future<CappedResponse> _send(
    ExchangeKind kind,
    String credential,
    bool limitedUse,
    Duration deadline,
  ) async {
    final Uri url = _origin.replace(
      pathSegments: <String>[
        'v1',
        'projects',
        _projectId,
        'apps',
        '$_appId:${kind.method}',
      ],
    );
    final List<int> body = utf8.encode(
      jsonEncode(<String, Object>{
        kind.field: credential,
        if (limitedUse) 'limited_use': true,
      }),
    );
    try {
      return await sendCapped(
        _client,
        (Future<void> abort) =>
            http.AbortableRequest('POST', url, abortTrigger: abort)
              // So that an API key limited to the app works.
              ..headers.addAll(_apiKeyHeaders)
              ..headers['Content-Type'] = 'application/json'
              ..headers[FirebaseHeaders.apiKey] = _apiKey
              ..bodyBytes = body,
        successCap: _bodyCap,
        errorCap: _bodyCap,
        deadline: deadline,
        cancel: _closed,
      );
    } on TransportException catch (error) {
      // The transport's exception is not kept as a cause: none of its types may reach a caller.
      throw _transportError(error.failure);
    } on TimeoutException {
      throw fetchTimeout();
    } on CapExceededException {
      throw fetchParseError(ParseProblem.oversizedBody);
    }
  }

  FirebaseAppCheckException _transportError(TransportFailure failure) {
    switch (failure) {
      case TransportFailure.network:
      case TransportFailure.redirected:
        return fetchNetworkError();
      case TransportFailure.cancelled:
        // An abort the close signal did not cause (a client that reports one by itself) is a
        // failure of the network like any other.
        return _isClosed ? appCheckClosed() : fetchNetworkError();
    }
  }

  /// The `fetch-status-error` for [response], whose body is read leniently: a body of another
  /// shape than `{"error": {"status", "message"}}` gives nulls.
  FirebaseAppCheckException _statusError(
    CappedResponse response,
    String credential,
  ) {
    final Object? error = _errorObject(response.body);
    final Object? status = error is Map ? error['status'] : null;
    final Object? message = error is Map ? error['message'] : null;
    return fetchStatusError(
      httpStatus: response.statusCode,
      serverStatus: status is String && _serverStatusPattern.hasMatch(status)
          ? status
          : null,
      serverMessage: message is String
          ? _redactedMessage(message, credential)
          : null,
    );
  }

  static Object? _errorObject(List<int> body) {
    try {
      final Object? decoded = decodeGuardedBytes(body);
      return decoded is Map ? decoded['error'] : null;
    } on FormatException {
      // Not JSON (or cut at the cap): the status alone is reported.
      return null;
    }
  }

  /// [message] with control and invisible characters removed, every verbatim occurrence of
  /// [credential] (ignoring case) replaced by `<redacted>`, cut to 1 KiB. An encoded, split or
  /// look-alike spelling of the credential is not found.
  ///
  /// The removal goes first so that no such character can split an echoed token and make it
  /// escape the match; the cut comes last so that it cannot leave the start of a token.
  static String _redactedMessage(String message, String credential) {
    final String plain = String.fromCharCodes(
      message.runes.where((int rune) => !_isUnprinted(rune)),
    );
    final RegExp echoed = RegExp(
      RegExp.escape(credential),
      caseSensitive: false,
    );
    return sanitizeServerText(plain.replaceAll(echoed, '<redacted>'));
  }

  /// True for the characters that print nothing and could hide inside an echoed token: C0, DEL
  /// and C1 controls, the line and paragraph separators, the interlinear annotation marks, and
  /// every code point of Unicode's Default_Ignorable_Code_Point set (see [_ignorableRanges]).
  static bool _isUnprinted(int rune) {
    if (rune < 0x20 || (rune >= 0x7f && rune <= 0x9f)) {
      return true;
    }
    for (final (int first, int last) in _ignorableRanges) {
      if (rune >= first && rune <= last) {
        return true;
      }
    }
    return false;
  }

  /// The token and lifetime of a 200 [body]. A `token` that holds the request's [credential]
  /// anywhere, ignoring case, is refused like any invalid token: the secret must never be cached,
  /// stored or sent to a backend as an App Check token, alone or inside a longer string.
  static ({String token, Duration ttl}) _parseAnswer(
    List<int> body,
    String credential,
  ) {
    final Object? decoded;
    try {
      decoded = decodeGuardedBytes(body);
    } on FormatException {
      throw fetchParseError(ParseProblem.notJson);
    }
    final Map<Object?, Object?> fields = decoded is Map
        ? decoded
        : const <Object?, Object?>{};
    final Object? token = fields['token'];
    if (token is! String) {
      throw fetchParseError(ParseProblem.noToken);
    }
    if (!isTokenText(token) ||
        token.toLowerCase().contains(credential.toLowerCase())) {
      throw fetchParseError(ParseProblem.invalidToken);
    }
    final Duration? ttl = parseTtl(fields['ttl']);
    if (ttl == null) {
      throw fetchParseError(ParseProblem.invalidTtl);
    }
    return (token: token, ttl: ttl);
  }

  static void _checkWellFormed({
    required String apiKey,
    required String appId,
    required String projectId,
  }) {
    if (apiKey.isNotEmpty && !_apiKeyPattern.hasMatch(apiKey)) {
      throw ArgumentError(
        'is not a Firebase API key: "A" and 38 letters, digits, "_" or "-"',
        'FirebaseOptions.apiKey',
      );
    }
    if (appId.isNotEmpty &&
        !(_idPattern.hasMatch(appId) && appId.contains(':'))) {
      throw ArgumentError(
        'is not a Firebase app id: 1 to 128 letters, digits, ".", "_", ":" or '
            '"-", with at least one ":"',
        'FirebaseOptions.appId',
      );
    }
    if (projectId.isNotEmpty && !_idPattern.hasMatch(projectId)) {
      throw ArgumentError(
        'is not a project id: 1 to 128 letters, digits, ".", "_", ":" or "-"',
        'FirebaseOptions.projectId',
      );
    }
  }

  @override
  String toString() => 'ExchangeClient(${_origin.host})';
}
