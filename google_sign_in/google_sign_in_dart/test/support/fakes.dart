// Fakes of the flow tests: Google's endpoints behind the token client's test
// HTTP client, a browser that follows the loopback server's launch address,
// and a session store.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:google_sign_in_dart/src/session_store.dart';
import 'package:http/http.dart' as http;

import 'test_keys.dart';

const String clientId = '1234-abc.apps.googleusercontent.com';
const String clientSecret = 'desktop-client-secret';
final Uri relay = Uri.parse('https://relay.example.com/exchange');

/// A request the fake saw.
final class Recorded {
  Recorded(this.method, this.url, this.headers, this.body);

  final String method;
  final Uri url;
  final Map<String, String> headers;
  final String body;

  /// The endpoint, by name: token, userinfo, certs, revoke or relay.
  String get endpoint => switch (url.toString()) {
    'https://oauth2.googleapis.com/token' => 'token',
    'https://openidconnect.googleapis.com/v1/userinfo' => 'userinfo',
    'https://www.googleapis.com/oauth2/v3/certs' => 'certs',
    'https://oauth2.googleapis.com/revoke' => 'revoke',
    _ when url == relay => 'relay',
    _ => 'other',
  };

  /// The form or JSON fields of the body.
  Map<String, String> get fields => body.startsWith('{')
      ? (jsonDecode(body) as Map<String, dynamic>).cast<String, String>()
      : Uri.splitQueryString(body);

  bool get isRefresh =>
      fields['grant_type'] == 'refresh_token' ||
      fields.containsKey('refreshToken');
}

/// An answer of the fake.
final class FakeAnswer {
  FakeAnswer(this.status, this.body, {this.headers = const <String, String>{}});

  FakeAnswer.json(
    Object? json, {
    this.status = 200,
    this.headers = const <String, String>{},
  }) : body = jsonEncode(json);

  final int status;
  final String body;
  final Map<String, String> headers;
}

typedef Responder = Future<FakeAnswer> Function(Recorded request);

/// Google's token, userinfo, certs and revoke endpoints, and an app's relay.
final class FakeGoogle {
  final Stopwatch clock = Stopwatch()..start();
  final List<Recorded> requests = <Recorded>[];

  /// When each per-call HTTP client was closed, from [clock].
  final List<Duration> closedAt = <Duration>[];

  /// Replaces the answer of an endpoint (by [Recorded.endpoint]; a refresh
  /// is `token` or `relay` too).
  final Map<String, Responder> overrides = <String, Responder>{};

  String subject = 'sub-1';
  String? refreshSubject;
  String email = 'ada@example.com';
  Object? emailVerified = true;

  /// The nonce and the scope of the last authorization URL (the browser sets
  /// them).
  String? nonce;
  String? scope;

  /// The nonce of each run, by the code its redirect carried.
  final Map<String, String> nonces = <String, String>{};

  int expiresIn = 3600;
  int idTokenLifetime = 3600;
  bool exchangeIdToken = true;
  bool refreshIdToken = true;
  String? refreshTokenOfExchange = 'refresh-token-1';

  /// Endpoint mode: tokens signed with [signingKey] under [kid]; [jwks] is
  /// what the certs endpoint serves.
  TestRsaKey? signingKey;
  String kid = 'kA';
  String alg = 'RS256';
  List<Map<String, Object?>> jwks = <Map<String, Object?>>[testKeyA.jwk('kA')];

  /// Changes the claims of the ID tokens.
  Map<String, Object?> Function(Map<String, Object?> claims)? editClaims;

  int _counter = 0;

  /// The test HTTP client factory of the token client.
  http.Client client() => _FakeClient(this);

  Iterable<Recorded> at(String endpoint) =>
      requests.where((Recorded r) => r.endpoint == endpoint);

  String idToken({required bool forRefresh, String? code}) {
    final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    Map<String, Object?> claims = <String, Object?>{
      'iss': 'https://accounts.google.com',
      'aud': clientId,
      'azp': clientId,
      'sub': forRefresh ? (refreshSubject ?? subject) : subject,
      'email': email,
      'iat': now - 1,
      'exp': now + idTokenLifetime,
      if (!forRefresh) 'nonce': nonces[code] ?? nonce,
    };
    if (editClaims != null) {
      claims = editClaims!(claims);
    }
    return signedJwt(
      <String, Object?>{'alg': alg, 'kid': kid},
      claims,
      key: signingKey,
    );
  }

  /// The answer to [request], overrides included.
  Future<FakeAnswer> answerFor(Recorded request) => _answer(request);

  Future<FakeAnswer> _answer(Recorded request) async {
    final Responder? override = overrides[request.endpoint];
    if (override != null) {
      return override(request);
    }
    switch (request.endpoint) {
      case 'token' || 'relay':
        final bool refresh = request.isRefresh;
        _counter++;
        return FakeAnswer.json(<String, Object?>{
          'access_token': 'ya29.access-$_counter',
          'expires_in': expiresIn,
          'token_type': 'Bearer',
          'scope': scope,
          if (!refresh && refreshTokenOfExchange != null)
            'refresh_token': refreshTokenOfExchange,
          if (refresh ? refreshIdToken : exchangeIdToken)
            'id_token': idToken(
              forRefresh: refresh,
              code: request.fields['code'],
            ),
        });
      case 'userinfo':
        return FakeAnswer.json(<String, Object?>{
          'sub': subject,
          'email': email,
          'email_verified': emailVerified,
          'name': 'Ada Lovelace',
          'picture': 'https://example.com/ada.png',
        });
      case 'certs':
        return FakeAnswer.json(
          <String, Object?>{'keys': jwks},
          headers: <String, String>{'cache-control': 'public, max-age=3600'},
        );
      case 'revoke':
        return FakeAnswer(200, '');
      default:
        return FakeAnswer(404, '');
    }
  }
}

final class _FakeClient extends http.BaseClient {
  _FakeClient(this._google);

  final FakeGoogle _google;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final String body = await request.finalize().bytesToString();
    final Recorded recorded = Recorded(
      request.method,
      request.url,
      Map<String, String>.of(request.headers),
      body,
    );
    _google.requests.add(recorded);
    final FakeAnswer answer = await _google._answer(recorded);
    return http.StreamedResponse(
      Stream<List<int>>.value(utf8.encode(answer.body)),
      answer.status,
      headers: answer.headers,
      request: request,
    );
  }

  @override
  void close() => _google.closedAt.add(_google.clock.elapsed);
}

/// What a browser does with the launch address: one GET without following
/// the redirect, then (when [answer]) the redirect to the loopback server with
/// [code] and the state.
final class FakeBrowser {
  FakeBrowser(this.google);

  final FakeGoogle google;
  final List<Uri> shown = <Uri>[];

  /// The authorization URL the launch address redirected to.
  Uri? authorizationUrl;

  bool answer = true;
  String code = 'code-1';

  /// Instead of the code: `error=<value>`.
  String? error;

  /// Called before the redirect, with the redirect URI and the state.
  Future<void> Function(Uri redirectUri, String state)? before;

  int? redirectStatus;
  String? redirectBody;
  Future<void>? done;
  int _runs = 0;

  Future<void> present(Uri launch) async {
    shown.add(launch);
    done = _browse(launch);
  }

  Future<void> _browse(Uri launch) async {
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest request = await client.getUrl(launch);
      request.followRedirects = false;
      final HttpClientResponse response = await request.close();
      await response.drain<void>();
      final Uri location = Uri.parse(
        response.headers.value(HttpHeaders.locationHeader)!,
      );
      authorizationUrl = location;
      // The first run sends [code]; later runs of the same browser number it.
      final String runCode = _runs == 0 ? code : '$code-$_runs';
      _runs++;
      google.nonce = location.queryParameters['nonce'];
      google.nonces[runCode] = location.queryParameters['nonce']!;
      google.scope = location.queryParameters['scope'];
      if (!answer) {
        return;
      }
      final Uri redirectUri = Uri.parse(
        location.queryParameters['redirect_uri']!,
      );
      final String state = location.queryParameters['state']!;
      await before?.call(redirectUri, state);
      final (int, String) result = await get(
        redirectUri.replace(
          queryParameters: <String, String>{
            if (error != null) 'error': error! else 'code': runCode,
            'state': state,
          },
        ),
      );
      redirectStatus = result.$1;
      redirectBody = result.$2;
    } finally {
      client.close(force: true);
    }
  }

  /// A GET of [url]: its status and body.
  static Future<(int, String)> get(Uri url) async {
    final HttpClient client = HttpClient();
    try {
      final HttpClientRequest request = await client.getUrl(url);
      request.followRedirects = false;
      final HttpClientResponse response = await request.close();
      return (response.statusCode, await utf8.decodeStream(response));
    } finally {
      client.close(force: true);
    }
  }
}

/// A session store in memory that records its calls.
final class FakeSessionStore implements SessionStore {
  SessionStoreAvailability state = SessionStoreAvailability.available;
  StoredSession? value;
  bool failRead = false;
  bool failWrite = false;
  bool failDelete = false;
  bool failMark = false;
  final List<String> ops = <String>[];

  /// What [write] was given, as the plaintext store would write it.
  String? lastJson;

  /// When set, [write] waits for it (after recording the call).
  Completer<void>? writeGate;

  @override
  Future<SessionStoreAvailability> availability() async {
    ops.add('availability');
    return state;
  }

  @override
  Future<StoredSession?> read() async {
    ops.add('read');
    if (failRead) {
      throw StateError('locked');
    }
    return value;
  }

  @override
  Future<void> write(StoredSession session) async {
    ops.add('write');
    await writeGate?.future;
    if (failWrite) {
      throw StateError('cannot write');
    }
    // As a plaintext store keeps it: without the refresh token.
    lastJson = jsonEncode(session.toJson(includeRefreshToken: false));
    value = StoredSession.fromJson(jsonDecode(lastJson!));
  }

  @override
  Future<void> delete() async {
    ops.add('delete');
    if (failDelete) {
      throw StateError('cannot delete');
    }
    value = null;
  }

  @override
  Future<void> markSignedOut() async {
    ops.add('mark');
    if (failMark) {
      throw StateError('cannot mark');
    }
  }

  /// The calls that change the store.
  List<String> get changes =>
      ops.where((String op) => op == 'write' || op == 'delete').toList();
}
