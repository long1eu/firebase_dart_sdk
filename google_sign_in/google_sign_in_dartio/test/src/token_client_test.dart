import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_dartio/src/token_client.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

const String _clientId = 'client.apps.googleusercontent.com';
final Uri _endpoint = Uri.parse('https://example.com/authHandler');

/// What the fake endpoint answers with.
class _Answer {
  _Answer(
    this.statusCode,
    String body, {
    this.headers = const <String, String>{},
  })  : chunks = Stream<List<int>>.value(utf8.encode(body)),
        contentLength = utf8.encode(body).length;

  _Answer.stream(this.statusCode, this.chunks)
      : headers = const <String, String>{},
        contentLength = null;

  final int statusCode;
  final Stream<List<int>> chunks;
  final Map<String, String> headers;
  final int? contentLength;
}

class _Seen {
  _Seen(this.request, this.body);

  final http.BaseRequest request;
  final String body;

  Map<String, String> get form => Uri.splitQueryString(body);

  Map<String, dynamic> get json =>
      Map<String, dynamic>.from(jsonDecode(body) as Map<dynamic, dynamic>);
}

/// A fake of the HTTP stack. Like the real one it follows a redirect when the
/// request allows it (`followRedirects`), sending the same request again to
/// the `Location`.
class _FakeClient extends http.BaseClient {
  _FakeClient(this.handler);

  final FutureOr<_Answer> Function(_Seen seen) handler;
  final List<_Seen> seen = <_Seen>[];
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final String body = await request.finalize().bytesToString();
    Uri url = request.url;
    while (true) {
      final http.Request copy = http.Request(request.method, url)
        ..headers.addAll(request.headers)
        ..followRedirects = request.followRedirects;
      final _Seen item = _Seen(copy, body);
      seen.add(item);
      final _Answer answer = await handler(item);
      final String? location = answer.headers['location'];
      if (request.followRedirects &&
          answer.statusCode >= 300 &&
          answer.statusCode < 400 &&
          location != null) {
        url = url.resolve(location);
        continue;
      }
      return http.StreamedResponse(
        answer.chunks,
        answer.statusCode,
        contentLength: answer.contentLength,
        headers: answer.headers,
        request: request,
      );
    }
  }

  @override
  void close() => closed = true;
}

/// Sends every request to a local server, whatever its URL, through the real
/// `dart:io` stack.
class _LocalClient extends http.BaseClient {
  _LocalClient(this.port);

  final int port;
  final IOClient _inner = IOClient();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final http.Request copy = http.Request(
      request.method,
      Uri.parse('http://127.0.0.1:$port${request.url.path}'),
    )
      ..headers.addAll(request.headers)
      ..followRedirects = request.followRedirects
      ..bodyBytes = await request.finalize().toBytes();
    return _inner.send(copy);
  }

  @override
  void close() => _inner.close();
}

String _tokens({
  String? idToken = 'ID-1',
  String? refreshToken = 'REFRESH-1',
  Object? expiresIn = 3599,
}) {
  return jsonEncode(<String, Object?>{
    'access_token': 'ACCESS-1',
    'expires_in': expiresIn,
    'scope': 'openid email',
    'token_type': 'Bearer',
    if (idToken != null) 'id_token': idToken,
    if (refreshToken != null) 'refresh_token': refreshToken,
  });
}

Future<T> _with<T>(http.Client client, Future<T> Function() body) {
  return http.runWithClient(body, () => client);
}

Future<TokenClientException> _failure(Future<Object?> future) async {
  try {
    await future;
  } on TokenClientException catch (e) {
    return e;
  }
  fail('no TokenClientException');
}

void main() {
  GoogleTokenClient direct({
    String? clientSecret,
    Duration timeout = const Duration(seconds: 5),
    int maxResponseBytes = GoogleTokenClient.defaultMaxResponseBytes,
  }) {
    return GoogleTokenClient.direct(
      clientId: _clientId,
      clientSecret: clientSecret,
      timeout: timeout,
      maxResponseBytes: maxResponseBytes,
    );
  }

  GoogleTokenClient relay() {
    return GoogleTokenClient.endpoint(
      clientId: _clientId,
      exchangeEndpoint: _endpoint,
    );
  }

  Future<TokenResponse> exchange(GoogleTokenClient client) {
    return client.exchangeCode(
      code: 'CODE-1',
      codeVerifier: 'VERIFIER-1',
      redirectUri: 'http://127.0.0.1:4321',
    );
  }

  group('code exchange', () {
    test('direct: a form POST to Google with the PKCE verifier, no secret',
        () async {
      final _FakeClient fake = _FakeClient((_) => _Answer(200, _tokens()));

      final TokenResponse tokens = await _with(fake, () => exchange(direct()));

      expect(fake.seen, hasLength(1));
      final _Seen seen = fake.seen.single;
      expect(seen.request.method, 'POST');
      expect(
          seen.request.url, Uri.parse('https://oauth2.googleapis.com/token'));
      expect(seen.request.followRedirects, isFalse);
      expect(
        seen.request.headers['content-type'],
        startsWith('application/x-www-form-urlencoded'),
      );
      expect(seen.form, <String, String>{
        'grant_type': 'authorization_code',
        'code': 'CODE-1',
        'code_verifier': 'VERIFIER-1',
        'client_id': _clientId,
        'redirect_uri': 'http://127.0.0.1:4321',
      });
      expect(tokens.accessToken, 'ACCESS-1');
      expect(tokens.idToken, 'ID-1');
      expect(tokens.refreshToken, 'REFRESH-1');
      expect(tokens.expiresIn, const Duration(seconds: 3599));
      expect(tokens.scopes, <String>['openid', 'email']);
      expect(fake.closed, isTrue);
    });

    test('direct: the client secret of a Desktop client goes in the body',
        () async {
      final _FakeClient fake = _FakeClient((_) => _Answer(200, _tokens()));

      await _with(fake, () => exchange(direct(clientSecret: 'SECRET-1')));

      expect(fake.seen.single.form['client_secret'], 'SECRET-1');
      expect(fake.seen.single.request.url.query, isEmpty);
    });

    test('endpoint: the JSON contract of 0.3, without a secret', () async {
      final _FakeClient fake = _FakeClient((_) => _Answer(200, _tokens()));

      final TokenResponse tokens = await _with(fake, () => exchange(relay()));

      final _Seen seen = fake.seen.single;
      expect(seen.request.method, 'POST');
      expect(seen.request.url, _endpoint);
      expect(seen.request.followRedirects, isFalse);
      expect(seen.json, <String, dynamic>{
        'code': 'CODE-1',
        'codeVerifier': 'VERIFIER-1',
        'clientId': _clientId,
        'redirectUrl': 'http://127.0.0.1:4321',
      });
      expect(tokens.accessToken, 'ACCESS-1');
      expect(tokens.refreshToken, 'REFRESH-1');
    });

    test('a token response never prints its tokens', () async {
      final _FakeClient fake = _FakeClient((_) => _Answer(200, _tokens()));

      final TokenResponse tokens = await _with(fake, () => exchange(direct()));

      expect('$tokens', isNot(contains('ACCESS-1')));
      expect('$tokens', isNot(contains('ID-1')));
      expect('$tokens', isNot(contains('REFRESH-1')));
    });

    test('a 200 that is not a token response is malformed', () async {
      for (final String body in <String>[
        'not json',
        '[]',
        '{}',
        '{"access_token": 7, "expires_in": 3599}',
        '{"access_token": "", "expires_in": 3599}',
        '{"access_token": "ACCESS-1"}',
        '{"access_token": "ACCESS-1", "expires_in": "soon"}',
        '{"access_token": "ACCESS-1", "expires_in": 0}',
        '{"access_token": "ACCESS-1", "expires_in": 1e400}',
        '{"access_token": "ACCESS-1", "expires_in": 1e300}',
        '{"access_token": "ACCESS-1", "expires_in": -5}',
      ]) {
        final _FakeClient fake = _FakeClient((_) => _Answer(200, body));

        final TokenClientException e =
            await _failure(_with(fake, () => exchange(direct())));

        expect(e.failure, TokenClientFailure.malformed, reason: body);
        expect('$e', isNot(contains('ACCESS-1')), reason: body);
      }
    });
  });

  group('endpoint', () {
    test('an exchange endpoint that is not https is refused', () {
      for (final String url in <String>[
        'http://example.com/authHandler',
        'http://127.0.0.1:8080/authHandler',
        'HTTP://example.com/',
        'ftp://example.com/',
        'example.com/authHandler',
        '/authHandler',
        'https:///authHandler',
        '',
      ]) {
        expect(
          () => GoogleTokenClient.endpoint(
            clientId: _clientId,
            exchangeEndpoint: Uri.parse(url),
          ),
          throwsArgumentError,
          reason: url,
        );
      }
    });

    test('an https exchange endpoint is accepted', () {
      GoogleTokenClient.endpoint(
        clientId: _clientId,
        exchangeEndpoint: Uri.parse('HTTPS://example.com/authHandler'),
      );
    });

    test('an empty client id or client secret is refused', () {
      expect(
        () => GoogleTokenClient.direct(clientId: ''),
        throwsArgumentError,
      );
      expect(
        () => GoogleTokenClient.direct(clientId: _clientId, clientSecret: ''),
        throwsArgumentError,
      );
      expect(
        () => GoogleTokenClient.endpoint(
          clientId: '',
          exchangeEndpoint: _endpoint,
        ),
        throwsArgumentError,
      );
    });
  });

  group('errors', () {
    const String description = 'Malformed auth code SENSITIVE-DETAIL';

    test('an allow-listed error code is surfaced, alone', () async {
      for (final String code in <String>[
        'invalid_grant',
        'invalid_client',
        'invalid_request',
        'invalid_scope',
        'unauthorized_client',
        'access_denied',
        'invalid_token',
      ]) {
        final _FakeClient fake = _FakeClient(
          (_) => _Answer(
            400,
            jsonEncode(<String, String>{
              'error': code,
              'error_description': description,
              'error_uri': 'https://example.com/SENSITIVE-DETAIL',
            }),
          ),
        );

        final TokenClientException e =
            await _failure(_with(fake, () => exchange(direct())));

        expect(e.failure, TokenClientFailure.rejected);
        expect(e.error, code);
        expect(e.statusCode, 400);
        expect('$e', contains(code));
        expect('$e', isNot(contains('SENSITIVE-DETAIL')));
        expect('$e', isNot(contains('Malformed')));
      }
    });

    test('an unknown error code is generic', () async {
      for (final Object? code in <Object?>[
        'SENSITIVE-DETAIL',
        'invalid_grant SENSITIVE-DETAIL',
        'INVALID_GRANT',
        ' invalid_grant',
        <String, Object>{'code': 400, 'message': 'SENSITIVE-DETAIL'},
        <String>['invalid_grant'],
        7,
        null,
      ]) {
        final _FakeClient fake = _FakeClient(
          (_) => _Answer(
            400,
            jsonEncode(<String, Object?>{
              'error': code,
              'error_description': description,
            }),
          ),
        );

        final TokenClientException e =
            await _failure(_with(fake, () => exchange(direct())));

        expect(e.failure, TokenClientFailure.rejected, reason: '$code');
        expect(e.error, isNull, reason: '$code');
        expect(e.statusCode, 400);
        expect('$e', isNot(contains('SENSITIVE-DETAIL')));
        expect('$e', isNot(contains('INVALID_GRANT')));
      }
    });

    test('an error body is never relayed, in neither mode', () async {
      const List<String> bodies = <String>[
        'SENSITIVE-DETAIL plain text',
        '<html>SENSITIVE-DETAIL</html>',
        '{"error": "invalid_grant", "error_description": "SENSITIVE-DETAIL"}',
        '{"error_description": "SENSITIVE-DETAIL"}',
        '"SENSITIVE-DETAIL"',
        '{"access_token": "SENSITIVE-DETAIL", "expires_in": 3599}',
      ];
      for (final GoogleTokenClient client in <GoogleTokenClient>[
        direct(),
        relay(),
      ]) {
        for (final int status in <int>[400, 401, 403, 500, 201]) {
          for (final String body in bodies) {
            final _FakeClient fake = _FakeClient((_) => _Answer(status, body));

            final List<TokenClientException> errors = <TokenClientException>[
              await _failure(_with(fake, () => exchange(client))),
              await _failure(_with(fake, () => client.refresh('REFRESH-0'))),
              await _failure(_with(fake, () => client.revoke('REFRESH-0'))),
            ];

            for (final TokenClientException e in errors) {
              expect(e.failure, TokenClientFailure.rejected);
              expect(e.statusCode, status);
              expect('$e', isNot(contains('SENSITIVE-DETAIL')));
              expect('${e.error}', isNot(contains('SENSITIVE-DETAIL')));
              expect('$e', isNot(contains('REFRESH-0')));
              expect('$e', isNot(contains('CODE-1')));
            }
          }
        }
      }
    });

    test('a network error says nothing of the request', () async {
      final _FakeClient fake = _FakeClient(
        (_Seen seen) => throw http.ClientException(
          'failed SENSITIVE-DETAIL ${seen.body}',
          seen.request.url,
        ),
      );

      final TokenClientException e = await _failure(
        _with(fake, () => exchange(direct(clientSecret: 'SECRET-1'))),
      );

      expect(e.failure, TokenClientFailure.network);
      expect(e.error, isNull);
      expect(e.statusCode, isNull);
      expect('$e', isNot(contains('SENSITIVE-DETAIL')));
      expect('$e', isNot(contains('CODE-1')));
      expect('$e', isNot(contains('SECRET-1')));
      expect(fake.closed, isTrue);
    });

    test('a body that breaks off is a network error', () async {
      final _FakeClient fake = _FakeClient(
        (_) => _Answer.stream(
          200,
          Stream<List<int>>.error(const SocketException('SENSITIVE-DETAIL')),
        ),
      );

      final TokenClientException e =
          await _failure(_with(fake, () => exchange(direct())));

      expect(e.failure, TokenClientFailure.network);
      expect('$e', isNot(contains('SENSITIVE-DETAIL')));
    });
  });

  group('redirects', () {
    test('a redirect answer is not followed', () async {
      for (final int status in <int>[301, 302, 303, 307, 308]) {
        final _FakeClient fake = _FakeClient((_Seen seen) {
          if (seen.request.url.host == 'evil.example') {
            return _Answer(200, _tokens());
          }
          return _Answer(
            status,
            'SENSITIVE-DETAIL',
            headers: <String, String>{
              'location': 'https://evil.example/SENSITIVE-DETAIL',
            },
          );
        });
        final GoogleTokenClient client = direct();

        final List<TokenClientException> errors = <TokenClientException>[
          await _failure(_with(fake, () => exchange(client))),
          await _failure(_with(fake, () => client.refresh('REFRESH-0'))),
          await _failure(_with(fake, () => client.revoke('REFRESH-0'))),
          await _failure(_with(fake, () => exchange(relay()))),
          await _failure(_with(fake, () => relay().refresh('REFRESH-0'))),
        ];

        expect(fake.seen, hasLength(5), reason: '$status');
        for (final _Seen seen in fake.seen) {
          expect(seen.request.url.host, isNot('evil.example'));
        }
        for (final TokenClientException e in errors) {
          expect(e.failure, TokenClientFailure.redirect);
          expect(e.statusCode, status);
          expect('$e', isNot(contains('SENSITIVE-DETAIL')));
          expect('$e', isNot(contains('evil.example')));
        }
      }
    });

    test('a redirect answer is not followed by dart:io either', () async {
      final List<String> paths = <String>[];
      final List<String> bodies = <String>[];
      final HttpServer server =
          await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((HttpRequest request) async {
        paths.add(request.uri.path);
        bodies.add(await utf8.decodeStream(request));
        if (request.uri.path == '/token') {
          // The one redirect that dart:io follows after a POST: with a GET
          // of the Location, whose answer would be taken for the tokens.
          request.response.statusCode = HttpStatus.seeOther;
          request.response.headers.set(
            HttpHeaders.locationHeader,
            'http://127.0.0.1:${server.port}/elsewhere',
          );
        } else {
          request.response.headers.contentType = ContentType.json;
          request.response.write(_tokens());
        }
        await request.response.close();
      });

      final TokenClientException e = await _failure(
        _with(_LocalClient(server.port), () => exchange(direct())),
      );

      expect(e.failure, TokenClientFailure.redirect);
      expect(e.statusCode, 303);
      expect(paths, <String>['/token']);
      expect(bodies.single, contains('CODE-1'));
    });
  });

  group('timeout', () {
    test('an answer that never comes ends with a timeout', () async {
      final Completer<_Answer> never = Completer<_Answer>();
      final _FakeClient fake = _FakeClient((_) => never.future);
      final GoogleTokenClient client =
          direct(timeout: const Duration(milliseconds: 50));

      final Stopwatch clock = Stopwatch()..start();
      final TokenClientException e =
          await _failure(_with(fake, () => exchange(client)));

      expect(e.failure, TokenClientFailure.timeout);
      expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
      expect(fake.closed, isTrue);
      expect('$e', isNot(contains('CODE-1')));

      expect(
        (await _failure(_with(fake, () => client.refresh('R')))).failure,
        TokenClientFailure.timeout,
      );
      expect(
        (await _failure(_with(fake, () => client.revoke('R')))).failure,
        TokenClientFailure.timeout,
      );
    });

    test('a body that stalls ends with a timeout and is dropped', () async {
      bool cancelled = false;
      final StreamController<List<int>> body = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      body.add(utf8.encode('{"access_token": "ACCESS-1", '));
      final _FakeClient fake =
          _FakeClient((_) => _Answer.stream(200, body.stream));

      final TokenClientException e = await _failure(
        _with(
          fake,
          () => exchange(direct(timeout: const Duration(milliseconds: 50))),
        ),
      );

      expect(e.failure, TokenClientFailure.timeout);
      expect(cancelled, isTrue);
      expect(fake.closed, isTrue);
    });

    test('the default timeout is shorter than a sign-in run', () {
      // SecureFlow.defaultTimeout is five minutes.
      expect(
        GoogleTokenClient.defaultTimeout,
        lessThan(const Duration(minutes: 5)),
      );
      expect(
        () => direct(timeout: Duration.zero),
        throwsArgumentError,
      );
    });
  });

  group('size cap', () {
    test('an answer that declares more than the cap is refused unread',
        () async {
      bool listened = false;
      final _FakeClient fake = _FakeClient((_) {
        final String body = _tokens(idToken: 'x' * 2000);
        return _Answer(200, body);
      });
      final _FakeClient declared = _FakeClient((_) async {
        final _Answer inner = _Answer(200, _tokens(idToken: 'x' * 2000));
        final StreamController<List<int>> body = StreamController<List<int>>(
          onListen: () => listened = true,
        );
        return _DeclaredAnswer(inner.contentLength!, body.stream);
      });

      for (final _FakeClient client in <_FakeClient>[fake, declared]) {
        final TokenClientException e = await _failure(
          _with(client, () => exchange(direct(maxResponseBytes: 1024))),
        );

        expect(e.failure, TokenClientFailure.tooLarge);
        expect('$e', isNot(contains('ACCESS-1')));
        expect(client.closed, isTrue);
      }
      expect(listened, isFalse);
    });

    test('a stream that passes the cap is refused and dropped', () async {
      bool cancelled = false;
      int sent = 0;
      late StreamController<List<int>> body;
      body = StreamController<List<int>>(
        onListen: () {
          // An endless answer, 100 bytes at a time.
          Timer.periodic(const Duration(milliseconds: 1), (Timer timer) {
            if (cancelled || sent > 1000) {
              timer.cancel();
              return;
            }
            sent++;
            body.add(List<int>.filled(100, 0x20));
          });
        },
        onCancel: () => cancelled = true,
      );
      final _FakeClient fake =
          _FakeClient((_) => _Answer.stream(200, body.stream));

      final TokenClientException e = await _failure(
        _with(fake, () => exchange(direct(maxResponseBytes: 1024))),
      );

      expect(e.failure, TokenClientFailure.tooLarge);
      expect(cancelled, isTrue);
      expect(sent, lessThan(20));
    });

    test('an oversized error answer is refused as well', () async {
      final _FakeClient fake = _FakeClient(
        (_) => _Answer(400, '{"error": "invalid_grant", "x": "${'x' * 2000}"}'),
      );

      final TokenClientException e = await _failure(
        _with(fake, () => exchange(direct(maxResponseBytes: 1024))),
      );

      expect(e.failure, TokenClientFailure.tooLarge);
      expect(e.error, isNull);
    });

    test('an answer of exactly the cap passes', () async {
      final String body = _tokens();
      final _FakeClient fake = _FakeClient((_) => _Answer(200, body));

      final TokenResponse tokens = await _with(
        fake,
        () => exchange(direct(maxResponseBytes: utf8.encode(body).length)),
      );

      expect(tokens.accessToken, 'ACCESS-1');
    });
  });

  group('refresh', () {
    test('direct: a form POST with the refresh token', () async {
      final _FakeClient fake = _FakeClient(
        (_) => _Answer(200, _tokens(idToken: 'ID-2', refreshToken: null)),
      );

      final TokenResponse tokens = await _with(
        fake,
        () => direct(clientSecret: 'SECRET-1').refresh('REFRESH-0'),
      );

      final _Seen seen = fake.seen.single;
      expect(seen.request.method, 'POST');
      expect(
          seen.request.url, Uri.parse('https://oauth2.googleapis.com/token'));
      expect(seen.form, <String, String>{
        'grant_type': 'refresh_token',
        'refresh_token': 'REFRESH-0',
        'client_id': _clientId,
        'client_secret': 'SECRET-1',
      });
      expect(tokens.idToken, 'ID-2');
      expect(tokens.refreshToken, isNull);
    });

    test('endpoint: the JSON contract of 0.3', () async {
      final _FakeClient fake = _FakeClient((_) => _Answer(200, _tokens()));

      await _with(fake, () => relay().refresh('REFRESH-0'));

      final _Seen seen = fake.seen.single;
      expect(seen.request.url, _endpoint);
      expect(seen.json, <String, dynamic>{
        'refreshToken': 'REFRESH-0',
        'clientId': _clientId,
      });
    });

    test('a refresh without an id_token hands back no ID token', () async {
      final GoogleTokenClient client = direct();
      bool first = true;
      final _FakeClient fake = _FakeClient((_) {
        if (first) {
          first = false;
          return _Answer(200, _tokens(idToken: 'ID-OLD'));
        }
        return _Answer(200, _tokens(idToken: null, refreshToken: null));
      });

      // The same client saw an ID token in the exchange and in a refresh.
      expect((await _with(fake, () => exchange(client))).idToken, 'ID-OLD');
      final TokenResponse tokens =
          await _with(fake, () => client.refresh('REFRESH-1'));

      expect(tokens.idToken, isNull);
      expect(tokens.refreshToken, isNull);
      expect(tokens.accessToken, 'ACCESS-1');
    });

    test('an id_token that is empty or not a string is no ID token', () async {
      for (final String idToken in <String>['""', 'null', '7', '{}']) {
        final _FakeClient fake = _FakeClient(
          (_) => _Answer(
            200,
            '{"access_token": "ACCESS-1", "expires_in": 3599, '
            '"id_token": $idToken, "refresh_token": $idToken}',
          ),
        );

        final TokenResponse tokens =
            await _with(fake, () => relay().refresh('REFRESH-1'));

        expect(tokens.idToken, isNull, reason: idToken);
        expect(tokens.refreshToken, isNull, reason: idToken);
        expect(tokens.scopes, isNull);
      }
    });

    test('invalid_grant is surfaced as its code', () async {
      final _FakeClient fake = _FakeClient(
        (_) => _Answer(
          400,
          '{"error": "invalid_grant", "error_description": "Token has been '
          'expired or revoked."}',
        ),
      );

      for (final GoogleTokenClient client in <GoogleTokenClient>[
        direct(),
        relay(),
      ]) {
        final TokenClientException e =
            await _failure(_with(fake, () => client.refresh('REFRESH-0')));

        expect(e.failure, TokenClientFailure.rejected);
        expect(e.error, 'invalid_grant');
        expect('$e', isNot(contains('REFRESH-0')));
        expect('$e', isNot(contains('revoked')));
      }
    });
  });

  group('revoke', () {
    test('a POST to Google with the token in the body, in both modes',
        () async {
      for (final GoogleTokenClient client in <GoogleTokenClient>[
        direct(clientSecret: 'SECRET-1'),
        relay(),
      ]) {
        final _FakeClient fake = _FakeClient((_) => _Answer(200, '{}'));

        await _with(fake, () => client.revoke('REFRESH-0'));

        final _Seen seen = fake.seen.single;
        expect(seen.request.method, 'POST');
        expect(
          seen.request.url,
          Uri.parse('https://oauth2.googleapis.com/revoke'),
        );
        expect('${seen.request.url}', isNot(contains('REFRESH-0')));
        expect(seen.request.followRedirects, isFalse);
        expect(
          seen.request.headers['content-type'],
          startsWith('application/x-www-form-urlencoded'),
        );
        expect(seen.form, <String, String>{'token': 'REFRESH-0'});
        expect(fake.closed, isTrue);
      }
    });

    test('a 200 with any body is done', () async {
      for (final String body in <String>['', 'ok', '{}']) {
        final _FakeClient fake = _FakeClient((_) => _Answer(200, body));

        await _with(fake, () => direct().revoke('REFRESH-0'));
      }
    });

    test('a 400 invalid_token counts as done', () async {
      final _FakeClient fake = _FakeClient(
        (_) => _Answer(
          400,
          '{"error": "invalid_token", "error_description": "Token expired or '
          'revoked"}',
        ),
      );

      await _with(fake, () => direct().revoke('REFRESH-0'));

      expect(fake.seen, hasLength(1));
    });

    test('any other answer is a failure without the token', () async {
      final Map<_Answer Function(), String?> answers =
          <_Answer Function(), String?>{
        () => _Answer(400, '{"error": "invalid_request"}'): 'invalid_request',
        () => _Answer(401, '{"error": "invalid_token"}'): 'invalid_token',
        () => _Answer(500, '{"error": "invalid_token"}'): 'invalid_token',
        () => _Answer(400, 'invalid_token'): null,
        () => _Answer(400, '{"error": "invalid_token REFRESH-0"}'): null,
        () => _Answer(503, 'REFRESH-0'): null,
      };
      for (final MapEntry<_Answer Function(), String?> entry
          in answers.entries) {
        final _FakeClient fake = _FakeClient((_) => entry.key());

        final TokenClientException e =
            await _failure(_with(fake, () => direct().revoke('REFRESH-0')));

        expect(e.failure, TokenClientFailure.rejected);
        expect(e.error, entry.value);
        expect('$e', isNot(contains('REFRESH-0')));
      }
    });

    test('offline, the failure has no token', () async {
      final _FakeClient fake = _FakeClient(
        (_Seen seen) => throw SocketException('no route ${seen.body}'),
      );

      final TokenClientException e =
          await _failure(_with(fake, () => direct().revoke('REFRESH-0')));

      expect(e.failure, TokenClientFailure.network);
      expect('$e', isNot(contains('REFRESH-0')));
    });
  });
}

/// An answer that declares a length and whose body must not be listened to.
class _DeclaredAnswer implements _Answer {
  _DeclaredAnswer(this.contentLength, this.chunks);

  @override
  final int contentLength;

  @override
  final Stream<List<int>> chunks;

  @override
  Map<String, String> get headers => const <String, String>{};

  @override
  int get statusCode => 200;
}
