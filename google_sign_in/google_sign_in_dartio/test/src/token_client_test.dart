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
  }) : chunks = Stream<List<int>>.value(utf8.encode(body)),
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
    final http.Request copy =
        http.Request(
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
  String? idToken = _id1,
  String? refreshToken = 'REFRESH-1',
  Object? expiresIn = 3599,
}) {
  return jsonEncode(<String, Object?>{
    'access_token': 'ACCESS-1',
    'expires_in': expiresIn,
    'scope': 'openid email',
    'token_type': 'Bearer',
    'id_token': ?idToken,
    'refresh_token': ?refreshToken,
  });
}

/// Runs [body] with [client] as the HTTP client of the token clients made by
/// the helpers of `main`: their test factory reads it from the zone of the
/// call.
Future<T> _with<T>(http.Client client, Future<T> Function() body) {
  return runZoned(body, zoneValues: <Object, Object>{#client: client});
}

http.Client _zoneClient() => Zone.current[#client] as http.Client;

const String _id1 = 'aGVhZA.Ym9keQ.SUQx';
const String _id2 = 'aGVhZA.Ym9keQ.SUQy';
const String _idOld = 'aGVhZA.Ym9keQ.T0xE';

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
      httpClientFactory: _zoneClient,
    );
  }

  GoogleTokenClient relay() {
    return GoogleTokenClient.endpoint(
      clientId: _clientId,
      exchangeEndpoint: _endpoint,
      httpClientFactory: _zoneClient,
    );
  }

  Future<TokenResponse> exchange(
    GoogleTokenClient client, {
    Duration timeout = const Duration(seconds: 5),
  }) {
    return client.exchangeCode(
      code: 'CODE-1',
      codeVerifier: 'VERIFIER-1',
      redirectUri: 'http://127.0.0.1:4321',
      timeout: timeout,
    );
  }

  group('code exchange', () {
    test(
      'direct: a form POST to Google with the PKCE verifier, no secret',
      () async {
        final _FakeClient fake = _FakeClient((_) => _Answer(200, _tokens()));

        final TokenResponse tokens = await _with(
          fake,
          () => exchange(direct()),
        );

        expect(fake.seen, hasLength(1));
        final _Seen seen = fake.seen.single;
        expect(seen.request.method, 'POST');
        expect(
          seen.request.url,
          Uri.parse('https://oauth2.googleapis.com/token'),
        );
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
        expect(tokens.idToken, _id1);
        expect(tokens.refreshToken, 'REFRESH-1');
        expect(tokens.expiresIn, const Duration(seconds: 3599));
        expect(tokens.scopes, <String>['openid', 'email']);
        expect(fake.closed, isTrue);
      },
    );

    test(
      'direct: the client secret of a Desktop client goes in the body',
      () async {
        final _FakeClient fake = _FakeClient((_) => _Answer(200, _tokens()));

        await _with(fake, () => exchange(direct(clientSecret: 'SECRET-1')));

        expect(fake.seen.single.form['client_secret'], 'SECRET-1');
        expect(fake.seen.single.request.url.query, isEmpty);
      },
    );

    test('endpoint: the JSON contract of 0.3, without a secret', () async {
      final _FakeClient fake = _FakeClient((_) => _Answer(200, _tokens()));

      final TokenResponse tokens = await _with(fake, () => exchange(relay()));

      final _Seen seen = fake.seen.single;
      expect(seen.request.method, 'POST');
      expect(seen.request.url, _endpoint);
      expect(seen.request.followRedirects, isFalse);
      // The 0.3 endpoints parse the text themselves: not application/json.
      expect(seen.request.headers['content-type'], startsWith('text/plain'));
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
      expect('$tokens', isNot(contains(_id1)));
      expect('$tokens', isNot(contains('openid')));
      expect('$tokens', contains('scopes: 2'));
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
        '{"access_token": "ACCESS-1", "expires_in": 0.99}',
        '{"access_token": "ACCESS-1", "expires_in": 86401}',
        '{"access_token": "ACCESS-1", "expires_in": 86400.5}',
        '{"access_token": "ACCESS-1", "expires_in": "3599"}',
        '{"access_token": "ACCESS-1", "expires_in": null}',
        '{"access_token": "ACCESS-1", "expires_in": true}',
        '{"access_token": "ACCESS-1", "expires_in": -5}',
      ]) {
        final _FakeClient fake = _FakeClient((_) => _Answer(200, body));

        final TokenClientException e = await _failure(
          _with(fake, () => exchange(direct())),
        );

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
        'https://user:PASSWORD-1@example.com/authHandler',
        'https://user@example.com/authHandler',
        'https://example.com/authHandler#fragment',
        'https://example.com/authHandler#',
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
      expect(() => GoogleTokenClient.direct(clientId: ''), throwsArgumentError);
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
        'redirect_uri_mismatch',
        'unsupported_grant_type',
        'deleted_client',
        'disabled_client',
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

        final TokenClientException e = await _failure(
          _with(fake, () => exchange(direct())),
        );

        expect(e.failure, TokenClientFailure.rejected);
        expect(e.error, code);
        expect(e.statusCode, 400);
        expect('$e', contains(code));
        expect('$e', isNot(contains('SENSITIVE-DETAIL')));
        expect('$e', isNot(contains('Malformed')));
      }
    });

    test('an error code is believed at 400, 401 and 403 only', () async {
      const String body = '{"error": "invalid_grant"}';
      for (final int status in <int>[400, 401, 403]) {
        final _FakeClient fake = _FakeClient((_) => _Answer(status, body));

        final TokenClientException e = await _failure(
          _with(fake, () => direct().refresh('REFRESH-0')),
        );

        expect(e.failure, TokenClientFailure.rejected);
        expect(e.error, 'invalid_grant', reason: '$status');
      }
      for (final int status in <int>[
        201, 204, 402, 404, 429, 499, 500, 502, 503, 504, 599, //
      ]) {
        final _FakeClient fake = _FakeClient((_) => _Answer(status, body));

        final List<TokenClientException> errors = <TokenClientException>[
          await _failure(_with(fake, () => direct().refresh('REFRESH-0'))),
          await _failure(_with(fake, () => relay().refresh('REFRESH-0'))),
          await _failure(_with(fake, () => exchange(direct()))),
        ];

        for (final TokenClientException e in errors) {
          expect(e.failure, TokenClientFailure.rejected);
          expect(e.statusCode, status);
          expect(e.error, isNull, reason: '$status');
          expect('$e', isNot(contains('invalid_grant')));
        }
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

        final TokenClientException e = await _failure(
          _with(fake, () => exchange(direct())),
        );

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

      final TokenClientException e = await _failure(
        _with(fake, () => exchange(direct())),
      );

      expect(e.failure, TokenClientFailure.network);
      expect('$e', isNot(contains('SENSITIVE-DETAIL')));
    });
  });

  group('redirects', () {
    test('a redirect answer is not followed', () async {
      for (final int status in <int>[
        300, 301, 302, 303, 304, 305, 307, 308, 399, //
      ]) {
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
      final HttpServer server = await HttpServer.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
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
      const Duration short = Duration(milliseconds: 50);
      final GoogleTokenClient client = direct(timeout: short);

      // The exchange's own timeout wins over the client's (5 s by default
      // here): the remaining time of the run.
      final Stopwatch clock = Stopwatch()..start();
      final TokenClientException e = await _failure(
        _with(fake, () => exchange(direct(), timeout: short)),
      );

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
      final GoogleTokenClient slow = direct();
      expect(
        (await _failure(
          _with(fake, () => slow.refresh('R', timeout: short)),
        )).failure,
        TokenClientFailure.timeout,
      );
      expect(
        (await _failure(
          _with(fake, () => slow.revoke('R', timeout: short)),
        )).failure,
        TokenClientFailure.timeout,
      );
      expect(clock.elapsed, lessThan(const Duration(seconds: 3)));
    });

    test('a budget that is spent sends nothing', () async {
      final _FakeClient fake = _FakeClient((_) => _Answer(200, _tokens()));
      final GoogleTokenClient client = direct();

      for (final Duration spent in <Duration>[
        Duration.zero,
        const Duration(seconds: -3),
      ]) {
        final List<TokenClientException> errors = <TokenClientException>[
          await _failure(_with(fake, () => exchange(client, timeout: spent))),
          await _failure(
            _with(fake, () => client.refresh('R', timeout: spent)),
          ),
          await _failure(_with(fake, () => client.revoke('R', timeout: spent))),
        ];
        for (final TokenClientException e in errors) {
          expect(e.failure, TokenClientFailure.timeout);
        }
      }
      expect(fake.seen, isEmpty);
    });

    test('an answer that comes after the timeout is dropped unread', () async {
      final Completer<_Answer> late = Completer<_Answer>();
      bool listened = false;
      bool cancelled = false;
      final StreamController<List<int>> body = StreamController<List<int>>(
        onListen: () => listened = true,
        onCancel: () => cancelled = true,
      );
      final _FakeClient fake = _FakeClient((_) => late.future);

      final TokenClientException e = await _failure(
        _with(
          fake,
          () => exchange(direct(), timeout: const Duration(milliseconds: 50)),
        ),
      );
      expect(e.failure, TokenClientFailure.timeout);

      body.add(utf8.encode(_tokens()));
      late.complete(_Answer.stream(200, body.stream));
      await Future<void>.delayed(const Duration(milliseconds: 50));

      // Listened to only to be cancelled: the connection is not left open.
      expect(listened, isTrue);
      expect(cancelled, isTrue);
    });

    test('no timer is left after a call, whatever its end', () async {
      final List<_Answer Function()> answers = <_Answer Function()>[
        () => _Answer(200, _tokens()),
        () => _Answer(400, '{"error": "invalid_grant"}'),
        () => _Answer(302, ''),
        () => _Answer(200, _tokens(refreshToken: 'x' * 100000)),
        () => throw const SocketException('down'),
      ];
      for (final _Answer Function() answer in answers) {
        final _TimerZone timers = _TimerZone();
        final _FakeClient fake = _FakeClient((_) => answer());

        await timers.run(() async {
          try {
            await _with(fake, () => exchange(direct()));
          } on TokenClientException {
            // The end of the call does not matter here.
          }
        });

        expect(timers.created, greaterThan(0));
        expect(timers.active, 0);
      }
    });

    test('a body that stalls ends with a timeout and is dropped', () async {
      bool cancelled = false;
      final StreamController<List<int>> body = StreamController<List<int>>(
        onCancel: () => cancelled = true,
      );
      body.add(utf8.encode('{"access_token": "ACCESS-1", '));
      final _FakeClient fake = _FakeClient(
        (_) => _Answer.stream(200, body.stream),
      );

      final TokenClientException e = await _failure(
        _with(
          fake,
          () => exchange(direct(), timeout: const Duration(milliseconds: 50)),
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
      expect(() => direct(timeout: Duration.zero), throwsArgumentError);
    });
  });

  group('size cap', () {
    test(
      'an answer that declares more than the cap is refused and dropped',
      () async {
        bool cancelled = false;
        final List<List<int>> read = <List<int>>[];
        final _FakeClient fake = _FakeClient((_) {
          final String body = _tokens(refreshToken: 'x' * 2000);
          return _Answer(200, body);
        });
        final _FakeClient declared = _FakeClient((_) async {
          final _Answer inner = _Answer(200, _tokens(refreshToken: 'x' * 2000));
          final StreamController<List<int>> body = StreamController<List<int>>(
            onCancel: () => cancelled = true,
          );
          body.add(utf8.encode('x' * 2000));
          return _DeclaredAnswer(
            inner.contentLength!,
            body.stream.map((List<int> chunk) {
              read.add(chunk);
              return chunk;
            }),
          );
        });

        for (final _FakeClient client in <_FakeClient>[fake, declared]) {
          final TokenClientException e = await _failure(
            _with(client, () => exchange(direct(maxResponseBytes: 1024))),
          );

          expect(e.failure, TokenClientFailure.tooLarge);
          expect('$e', isNot(contains('ACCESS-1')));
          expect(client.closed, isTrue);
        }
        await Future<void>.delayed(Duration.zero);
        expect(cancelled, isTrue);
        expect(read, isEmpty);
      },
    );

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
      final _FakeClient fake = _FakeClient(
        (_) => _Answer.stream(200, body.stream),
      );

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
        (_) => _Answer(200, _tokens(idToken: _id2, refreshToken: null)),
      );

      final TokenResponse tokens = await _with(
        fake,
        () => direct(clientSecret: 'SECRET-1').refresh('REFRESH-0'),
      );

      final _Seen seen = fake.seen.single;
      expect(seen.request.method, 'POST');
      expect(
        seen.request.url,
        Uri.parse('https://oauth2.googleapis.com/token'),
      );
      expect(seen.form, <String, String>{
        'grant_type': 'refresh_token',
        'refresh_token': 'REFRESH-0',
        'client_id': _clientId,
        'client_secret': 'SECRET-1',
      });
      expect(tokens.idToken, _id2);
      expect(tokens.refreshToken, isNull);
    });

    test('endpoint: the JSON contract of 0.3', () async {
      final _FakeClient fake = _FakeClient((_) => _Answer(200, _tokens()));

      await _with(fake, () => relay().refresh('REFRESH-0'));

      final _Seen seen = fake.seen.single;
      expect(seen.request.url, _endpoint);
      expect(seen.request.headers['content-type'], startsWith('text/plain'));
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
          return _Answer(200, _tokens(idToken: _idOld));
        }
        return _Answer(200, _tokens(idToken: null, refreshToken: null));
      });

      // The same client saw an ID token in the exchange and in a refresh.
      expect((await _with(fake, () => exchange(client))).idToken, _idOld);
      final TokenResponse tokens = await _with(
        fake,
        () => client.refresh('REFRESH-1'),
      );

      expect(tokens.idToken, isNull);
      expect(tokens.refreshToken, isNull);
      expect(tokens.accessToken, 'ACCESS-1');
    });

    test('a null id_token or refresh_token is none', () async {
      final _FakeClient fake = _FakeClient(
        (_) => _Answer(
          200,
          '{"access_token": "ACCESS-1", "expires_in": 3599, '
          '"id_token": null, "refresh_token": null, "scope": null, '
          '"token_type": null}',
        ),
      );

      final TokenResponse tokens = await _with(
        fake,
        () => relay().refresh('REFRESH-1'),
      );

      expect(tokens.idToken, isNull);
      expect(tokens.refreshToken, isNull);
      expect(tokens.scopes, isNull);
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
        final TokenClientException e = await _failure(
          _with(fake, () => client.refresh('REFRESH-0')),
        );

        expect(e.failure, TokenClientFailure.rejected);
        expect(e.error, 'invalid_grant');
        expect('$e', isNot(contains('REFRESH-0')));
        expect('$e', isNot(contains('revoked')));
      }
    });
  });

  group('userinfo', () {
    test('a GET to Google with the token in the header only, in both '
        'modes', () async {
      for (final GoogleTokenClient client in <GoogleTokenClient>[
        direct(clientSecret: 'SECRET-1'),
        relay(),
      ]) {
        final _FakeClient fake = _FakeClient(
          (_) => _Answer(200, '{"sub": "s1", "email_verified": true}'),
        );

        final Map<String, Object?> info = await _with(
          fake,
          () => client.userinfo('ACCESS-1'),
        );

        expect(info, <String, Object?>{'sub': 's1', 'email_verified': true});
        final _Seen seen = fake.seen.single;
        expect(seen.request.method, 'GET');
        expect(
          seen.request.url,
          Uri.parse('https://openidconnect.googleapis.com/v1/userinfo'),
        );
        expect(seen.request.headers['authorization'], 'Bearer ACCESS-1');
        expect(seen.request.followRedirects, isFalse);
        expect(seen.body, isEmpty);
        expect(fake.closed, isTrue);
      }
    });

    test('a 401 is a rejection; a body that is not an object is '
        'malformed', () async {
      final TokenClientException rejected = await _failure(
        _with(
          _FakeClient((_) => _Answer(401, '{"error": "invalid_token"}')),
          () => direct().userinfo('ACCESS-1'),
        ),
      );
      expect(rejected.failure, TokenClientFailure.rejected);
      expect(rejected.error, 'invalid_token');

      final TokenClientException malformed = await _failure(
        _with(
          _FakeClient((_) => _Answer(200, '[1]')),
          () => direct().userinfo('ACCESS-1'),
        ),
      );
      expect(malformed.failure, TokenClientFailure.malformed);
    });

    test('a token with a space or a CR/LF is refused before sending', () {
      for (final String token in <String>['', 'a b', 'a\r\nX: y']) {
        expect(() => direct().userinfo(token), throwsArgumentError);
      }
    });
  });

  group('signing keys', () {
    test('a GET to Google; the keys and the max-age are read', () async {
      final _FakeClient fake = _FakeClient(
        (_) => _Answer(
          200,
          '{"keys": [{"kid": "a"}, 7, {"kid": "b"}]}',
          headers: <String, String>{
            'cache-control': 'public, max-age=21600, must-revalidate',
          },
        ),
      );

      final SigningKeySet set = await _with(fake, () => relay().signingKeys());

      expect(set.keys, <Map<String, Object?>>[
        <String, Object?>{'kid': 'a'},
        <String, Object?>{'kid': 'b'},
      ]);
      expect(set.maxAge, const Duration(hours: 6));
      final _Seen seen = fake.seen.single;
      expect(seen.request.method, 'GET');
      expect(
        seen.request.url,
        Uri.parse('https://www.googleapis.com/oauth2/v3/certs'),
      );
      expect(seen.request.followRedirects, isFalse);
    });

    test('no max-age, and a body without keys', () async {
      final SigningKeySet set = await _with(
        _FakeClient((_) => _Answer(200, '{"keys": []}')),
        () => relay().signingKeys(),
      );
      expect(set.maxAge, isNull);

      final TokenClientException e = await _failure(
        _with(
          _FakeClient((_) => _Answer(200, '{"nokeys": []}')),
          () => relay().signingKeys(),
        ),
      );
      expect(e.failure, TokenClientFailure.malformed);
    });

    test('viaEndpoint tells the modes apart', () {
      expect(direct().viaEndpoint, isFalse);
      expect(relay().viaEndpoint, isTrue);
    });
  });

  group('revoke', () {
    test(
      'a POST to Google with the token in the body, in both modes',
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
      },
    );

    test('a 200 with any body is revoked', () async {
      for (final String body in <String>['', 'ok', '{}']) {
        final _FakeClient fake = _FakeClient((_) => _Answer(200, body));

        expect(
          await _with(fake, () => direct().revoke('REFRESH-0')),
          RevokeOutcome.revoked,
        );
      }
    });

    test('a 400 invalid_token is tokenUnknown, not revoked', () async {
      final _FakeClient fake = _FakeClient(
        (_) => _Answer(
          400,
          '{"error": "invalid_token", "error_description": "Token expired or '
          'revoked"}',
        ),
      );

      final RevokeOutcome outcome = await _with(
        fake,
        () => direct().revoke('ACCESS-0'),
      );

      expect(outcome, RevokeOutcome.tokenUnknown);
      expect(fake.seen, hasLength(1));
    });

    test('any other answer is a failure without the token', () async {
      final Map<_Answer Function(), String?> answers =
          <_Answer Function(), String?>{
            () => _Answer(400, '{"error": "invalid_request"}'):
                'invalid_request',
            () => _Answer(401, '{"error": "invalid_token"}'): 'invalid_token',
            () => _Answer(403, '{"error": "invalid_token"}'): 'invalid_token',
            () => _Answer(500, '{"error": "invalid_token"}'): null,
            () => _Answer(400, 'invalid_token'): null,
            () => _Answer(400, '{"error": "invalid_token REFRESH-0"}'): null,
            () => _Answer(503, 'REFRESH-0'): null,
          };
      for (final MapEntry<_Answer Function(), String?> entry
          in answers.entries) {
        final _FakeClient fake = _FakeClient((_) => entry.key());

        final TokenClientException e = await _failure(
          _with(fake, () => direct().revoke('REFRESH-0')),
        );

        expect(e.failure, TokenClientFailure.rejected);
        expect(e.error, entry.value);
        expect('$e', isNot(contains('REFRESH-0')));
      }
    });

    test('offline, the failure has no token', () async {
      final _FakeClient fake = _FakeClient(
        (_Seen seen) => throw SocketException('no route ${seen.body}'),
      );

      final TokenClientException e = await _failure(
        _with(fake, () => direct().revoke('REFRESH-0')),
      );

      expect(e.failure, TokenClientFailure.network);
      expect('$e', isNot(contains('REFRESH-0')));
    });
  });

  group('token response shape', () {
    Future<Object> shape(String json) async {
      final _FakeClient fake = _FakeClient((_) => _Answer(200, json));
      try {
        return await _with(fake, () => exchange(direct()));
      } on TokenClientException catch (e) {
        return e;
      }
    }

    String body(Map<String, Object?> extra) {
      return jsonEncode(<String, Object?>{
        'access_token': 'ACCESS-1',
        'expires_in': 3599,
        ...extra,
      });
    }

    void expectMalformed(Object result, String reason) {
      expect(result, isA<TokenClientException>(), reason: reason);
      final TokenClientException e = result as TokenClientException;
      expect(e.failure, TokenClientFailure.malformed, reason: reason);
      expect('$e', isNot(contains('SECRET')), reason: reason);
    }

    test(
      'a token with a CR, LF, space or other character is malformed',
      () async {
        const List<String> bad = <String>[
          'ya29.SECRET\r\nX-Injected: 1',
          'ya29.SECRET\n',
          '\rya29.SECRET',
          'ya29 SECRET',
          ' ya29.SECRET',
          'ya29.SECRET\t',
          'ya29.SECRET\u0000',
          'ya29.SECRET\u007f',
          'ya29.SECRÉT',
          'ya29.SECRET ',
          '',
        ];
        for (final String token in bad) {
          expectMalformed(
            await shape(
              jsonEncode(<String, Object?>{
                'access_token': token,
                'expires_in': 3599,
              }),
            ),
            'access_token ${jsonEncode(token)}',
          );
          expectMalformed(
            await shape(body(<String, Object?>{'refresh_token': token})),
            'refresh_token ${jsonEncode(token)}',
          );
        }
        for (final Object wrong in <Object>[
          7,
          true,
          <String>['a'],
          <String, String>{},
        ]) {
          expectMalformed(
            await shape(body(<String, Object?>{'refresh_token': wrong})),
            'refresh_token $wrong',
          );
        }
      },
    );

    test('every visible ASCII character is accepted in a token', () async {
      final String all = String.fromCharCodes(
        List<int>.generate(0x7E - 0x21 + 1, (int i) => 0x21 + i),
      );

      final Object result = await shape(
        jsonEncode(<String, Object?>{
          'access_token': all,
          'expires_in': 3599,
          'refresh_token': '1//$all',
        }),
      );

      expect(result, isA<TokenResponse>());
      expect((result as TokenResponse).accessToken, all);
      expect(result.refreshToken, '1//$all');
    });

    test(
      'an id_token that is not three base64url segments is malformed',
      () async {
        for (final Object bad in <Object>[
          '',
          'SECRET',
          'aaa.bbb',
          'aaa.bbb.',
          'aaa..ccc',
          '.bbb.ccc',
          'aaa.bbb.ccc.ddd',
          'aaa.bbb.ccc\n',
          'aaa.bbb.ccc\r\nX-Injected: 1',
          'aaa.b b.ccc',
          'aaa.bbb.cc=',
          'aaa.bbb.cc+',
          'aaa.bbb.cc/',
          7,
          <String, String>{},
        ]) {
          expectMalformed(
            await shape(body(<String, Object?>{'id_token': bad})),
            'id_token ${jsonEncode(bad)}',
          );
        }

        final Object good = await shape(
          body(<String, Object?>{'id_token': 'eyJ-_09.eyJ-_09.sig-_09AZaz'}),
        );
        expect((good as TokenResponse).idToken, 'eyJ-_09.eyJ-_09.sig-_09AZaz');
      },
    );

    test('a token_type other than Bearer is malformed', () async {
      for (final Object bad in <Object>['mac', 'Bearer ', '', 'bearer2', 7]) {
        expectMalformed(
          await shape(body(<String, Object?>{'token_type': bad})),
          'token_type ${jsonEncode(bad)}',
        );
      }
      for (final String good in <String>['Bearer', 'bearer', 'BEARER']) {
        expect(
          await shape(body(<String, Object?>{'token_type': good})),
          isA<TokenResponse>(),
          reason: good,
        );
      }
      expect(await shape(body(<String, Object?>{})), isA<TokenResponse>());
    });

    test('expires_in is taken from one second to one day', () async {
      final Map<String, int> good = <String, int>{
        '1': 1,
        '1.9': 1,
        '3599': 3599,
        '3599.0': 3599,
        '86400': 86400,
      };
      for (final MapEntry<String, int> entry in good.entries) {
        final Object result = await shape(
          '{"access_token": "ACCESS-1", "expires_in": ${entry.key}}',
        );

        expect(result, isA<TokenResponse>(), reason: entry.key);
        expect(
          (result as TokenResponse).expiresIn,
          Duration(seconds: entry.value),
          reason: entry.key,
        );
      }
    });

    test('the expiry counts from before the request', () async {
      final _FakeClient fake = _FakeClient((_) async {
        await Future<void>.delayed(const Duration(milliseconds: 80));
        return _Answer(200, _tokens());
      });

      final DateTime before = DateTime.now().toUtc();
      final TokenResponse tokens = await _with(fake, () => exchange(direct()));
      final DateTime after = DateTime.now().toUtc();

      expect(tokens.requestedAt.isUtc, isTrue);
      expect(tokens.requestedAt.isBefore(before), isFalse);
      expect(
        after.difference(tokens.requestedAt),
        greaterThanOrEqualTo(const Duration(milliseconds: 70)),
      );
      expect(
        tokens.expiresAt,
        tokens.requestedAt.add(const Duration(seconds: 3599)),
      );
    });

    test('the scope is split at spaces, and may be empty', () async {
      final Map<String, List<String>> good = <String, List<String>>{
        'openid': <String>['openid'],
        'openid email': <String>['openid', 'email'],
        '  openid   email ': <String>['openid', 'email'],
        'https://www.googleapis.com/auth/drive.file openid': <String>[
          'https://www.googleapis.com/auth/drive.file',
          'openid',
        ],
        '': <String>[],
        '   ': <String>[],
      };
      for (final MapEntry<String, List<String>> entry in good.entries) {
        final Object result = await shape(
          body(<String, Object?>{'scope': entry.key}),
        );

        expect(result, isA<TokenResponse>(), reason: entry.key);
        expect((result as TokenResponse).scopes, entry.value);
      }

      final Object none = await shape(body(<String, Object?>{}));
      expect((none as TokenResponse).scopes, isNull);
    });

    test(
      'a scope of the wrong type or with other characters is malformed',
      () async {
        for (final Object bad in <Object>[
          7,
          true,
          <String>['openid'],
          <String, String>{},
          'openid\nemail',
          'openid\temail',
          'openid\r\n',
          'open"id',
          r'open\id',
          'opénid',
          'openid\u0000',
        ]) {
          expectMalformed(
            await shape(body(<String, Object?>{'scope': bad})),
            'scope ${jsonEncode(bad)}',
          );
        }
      },
    );
  });

  group('arguments', () {
    test(
      'an empty code, verifier, redirect or token is refused unsent',
      () async {
        final _FakeClient fake = _FakeClient((_) => _Answer(200, _tokens()));
        const Duration t = Duration(seconds: 5);
        for (final GoogleTokenClient client in <GoogleTokenClient>[
          direct(),
          relay(),
        ]) {
          final List<Future<Object?> Function()> calls =
              <Future<Object?> Function()>[
                () => client.exchangeCode(
                  code: '',
                  codeVerifier: 'V',
                  redirectUri: 'R',
                  timeout: t,
                ),
                () => client.exchangeCode(
                  code: 'C',
                  codeVerifier: '',
                  redirectUri: 'R',
                  timeout: t,
                ),
                () => client.exchangeCode(
                  code: 'C',
                  codeVerifier: 'V',
                  redirectUri: '',
                  timeout: t,
                ),
                () => client.refresh(''),
                () => client.revoke(''),
              ];
          for (final Future<Object?> Function() call in calls) {
            await expectLater(_with(fake, call), throwsArgumentError);
          }
        }
        expect(fake.seen, isEmpty);
      },
    );

    test('a refused endpoint is named by its scheme and host only', () {
      try {
        GoogleTokenClient.endpoint(
          clientId: _clientId,
          exchangeEndpoint: Uri.parse(
            'http://user:PASSWORD-1@example.com/path-1?key=KEY-1#frag-1',
          ),
        );
        fail('accepted');
      } on ArgumentError catch (e) {
        expect('$e', contains('http://example.com'));
        expect('$e', isNot(contains('PASSWORD-1')));
        expect('$e', isNot(contains('KEY-1')));
        expect('$e', isNot(contains('path-1')));
        expect('$e', isNot(contains('frag-1')));
      }
    });
  });

  group('http client', () {
    test('the client of http.runWithClient is not used, nor closed', () async {
      final _FakeClient ambient = _FakeClient((_) => _Answer(200, _tokens()));
      // Without a test factory. Nothing listens on port 1 of the loopback, so
      // the real dart:io client fails at once.
      final GoogleTokenClient client = GoogleTokenClient.endpoint(
        clientId: _clientId,
        exchangeEndpoint: Uri.parse('https://127.0.0.1:1/authHandler'),
      );

      final TokenClientException e = await _failure(
        http.runWithClient(
          () => client.exchangeCode(
            code: 'CODE-1',
            codeVerifier: 'VERIFIER-1',
            redirectUri: 'http://127.0.0.1:4321',
            timeout: const Duration(seconds: 5),
          ),
          () => ambient,
        ),
      );

      expect(e.failure, TokenClientFailure.network);
      expect(ambient.seen, isEmpty);
      expect(ambient.closed, isFalse);
    });

    test('each call makes its own client and closes it', () async {
      final List<_FakeClient> made = <_FakeClient>[];
      final GoogleTokenClient client = GoogleTokenClient.direct(
        clientId: _clientId,
        httpClientFactory: () {
          final _FakeClient fake = _FakeClient((_) => _Answer(200, _tokens()));
          made.add(fake);
          return fake;
        },
      );

      await exchange(client);
      await client.refresh('REFRESH-0');
      await client.revoke('REFRESH-0');

      expect(made, hasLength(3));
      for (final _FakeClient fake in made) {
        expect(fake.seen, hasLength(1));
        expect(fake.closed, isTrue);
      }
    });

    test('a factory or a send that throws is a network error', () async {
      final GoogleTokenClient broken = GoogleTokenClient.direct(
        clientId: _clientId,
        timeout: const Duration(seconds: 5),
        httpClientFactory: () => throw StateError('SENSITIVE-DETAIL'),
      );
      final _ThrowingClient thrower = _ThrowingClient();
      final GoogleTokenClient throwing = GoogleTokenClient.direct(
        clientId: _clientId,
        timeout: const Duration(seconds: 5),
        httpClientFactory: () => thrower,
      );

      final Stopwatch clock = Stopwatch()..start();
      for (final GoogleTokenClient client in <GoogleTokenClient>[
        broken,
        throwing,
      ]) {
        final TokenClientException e = await _failure(exchange(client));

        expect(e.failure, TokenClientFailure.network);
        expect('$e', isNot(contains('SENSITIVE-DETAIL')));
      }
      expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
      expect(thrower.closed, isTrue);
    });

    test('an answer that cannot be read is a network error, at once', () async {
      final GoogleTokenClient client = GoogleTokenClient.direct(
        clientId: _clientId,
        timeout: const Duration(seconds: 5),
        httpClientFactory: () => _BrokenResponseClient(),
      );

      final Stopwatch clock = Stopwatch()..start();
      final TokenClientException e = await _failure(exchange(client));

      expect(e.failure, TokenClientFailure.network);
      expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
    });
  });

  group('size cap boundary', () {
    Future<Object> streamed(int cap, int length) async {
      final String json = _tokens(refreshToken: null);
      final List<int> bytes = utf8.encode(json + ' ' * (length - json.length));
      final _FakeClient fake = _FakeClient(
        (_) => _Answer.stream(
          200,
          Stream<List<int>>.fromIterable(<List<int>>[
            bytes.sublist(0, 10),
            bytes.sublist(10, length - 1),
            bytes.sublist(length - 1),
          ]),
        ),
      );
      try {
        return await _with(fake, () => exchange(direct(maxResponseBytes: cap)));
      } on TokenClientException catch (e) {
        return e.failure;
      }
    }

    test(
      'a stream of exactly the cap passes, one byte more does not',
      () async {
        expect(await streamed(1024, 1023), isA<TokenResponse>());
        expect(await streamed(1024, 1024), isA<TokenResponse>());
        expect(await streamed(1024, 1025), TokenClientFailure.tooLarge);
      },
    );
  });
}

/// An answer that declares a length that its body need not have.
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

/// A client whose `send` throws instead of returning a future.
class _ThrowingClient extends http.BaseClient {
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    throw StateError('SENSITIVE-DETAIL');
  }

  @override
  void close() => closed = true;
}

/// A client whose answer throws when its body is listened to.
class _BrokenResponseClient extends http.BaseClient {
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final Stream<List<int>> body = Stream<List<int>>.value(<int>[0x7b]);
    // A single-subscription stream that already has its listener.
    body.listen((_) {});
    return http.StreamedResponse(body, 200);
  }
}

/// Counts the timers made in a zone and those that are still to fire.
class _TimerZone {
  int created = 0;
  int active = 0;

  Future<void> run(Future<void> Function() body) {
    return runZoned(
      body,
      zoneSpecification: ZoneSpecification(
        createTimer:
            (
              Zone self,
              ZoneDelegate parent,
              Zone zone,
              Duration duration,
              void Function() callback,
            ) {
              created++;
              active++;
              bool over = false;
              void end() {
                if (!over) {
                  over = true;
                  active--;
                }
              }

              final Timer timer = parent.createTimer(zone, duration, () {
                end();
                callback();
              });
              return _TrackedTimer(timer, end);
            },
      ),
    );
  }
}

class _TrackedTimer implements Timer {
  _TrackedTimer(this._inner, this._onCancel);

  final Timer _inner;
  final void Function() _onCancel;

  @override
  void cancel() {
    _onCancel();
    _inner.cancel();
  }

  @override
  bool get isActive => _inner.isActive;

  @override
  int get tick => _inner.tick;
}
