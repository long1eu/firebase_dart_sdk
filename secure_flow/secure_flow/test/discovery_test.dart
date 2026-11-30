// OidcDiscovery against a fake HTTP layer: the checks of the issuer and of the endpoints, the
// freshness of a cached document, revalidation by conditional GET, the body cap, the timeout and
// the cancel; FileOidcConfigurationCache on disk; OAuthFlow.discovery through the loopback server;
// and the dart:io HTTP layer against a local server.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow/src/discovery.dart'
    show freshnessLifetime, isFresh, parseHttpDate;
import 'package:secure_flow/src/discovery_http_io.dart' show defaultHttpGet;
import 'package:secure_flow/src/loopback_settings.dart';
import 'package:secure_flow/src/oidc_file_store_io.dart'
    show OidcFileStore, createPrivateFile;
import 'package:test/test.dart' hide test;

import 'at_once.dart';
import 'browser.dart';

final Uri _issuer = Uri.parse('https://accounts.example.com');

Map<String, Object?> _document({
  String? issuer,
  String authorization = 'https://accounts.example.com/o/oauth2/v2/auth',
  String token = 'https://oauth2.example.com/token',
}) => <String, Object?>{
  'issuer': issuer ?? _issuer.toString(),
  'authorization_endpoint': authorization,
  'token_endpoint': token,
  'jwks_uri': 'https://www.example.com/oauth2/v3/certs',
};

/// The headers Google's discovery document comes with: no ETag.
Map<String, String> _googleHeaders(DateTime date) => <String, String>{
  'Cache-Control': 'public, max-age=3600',
  'Date': _httpDate(date),
  'Expires': _httpDate(date.add(const Duration(hours: 1))),
  'Last-Modified': 'Mon, 01 Jan 2024 00:00:00 GMT',
  'Content-Type': 'application/json',
};

String _httpDate(DateTime date) => HttpDate.format(date);

/// One request the fake saw.
class _Request {
  _Request(this.url, this.headers);

  final Uri url;
  final Map<String, String> headers;
}

/// A fake HTTP layer that answers from a queue.
class _FakeHttp {
  final List<_Request> requests = <_Request>[];
  final List<FutureOr<OidcHttpResponse> Function()> _answers =
      <FutureOr<OidcHttpResponse> Function()>[];
  final List<Future<void>> aborts = <Future<void>>[];

  void answer(
    int status, {
    Object? json,
    String? body,
    Map<String, String> headers = const <String, String>{},
  }) => _answers.add(
    () => OidcHttpResponse(
      statusCode: status,
      headers: headers,
      body: Stream<List<int>>.value(utf8.encode(body ?? jsonEncode(json))),
    ),
  );

  void answerWith(FutureOr<OidcHttpResponse> Function() answer) =>
      _answers.add(answer);

  Future<OidcHttpResponse> call(
    Uri url,
    Map<String, String> headers,
    Future<void> abort,
  ) async {
    requests.add(_Request(url, headers));
    aborts.add(abort);
    if (_answers.isEmpty) {
      fail('unexpected request to $url');
    }
    return _answers.removeAt(0)();
  }
}

/// A clock the test moves.
class _Clock {
  DateTime now = DateTime.utc(2026, 11, 28, 12);

  void advance(Duration by) => now = now.add(by);
}

TypeMatcher<OidcDiscoveryException> _failure(
  OidcDiscoveryFailureReason reason,
) => isA<OidcDiscoveryException>().having(
  (OidcDiscoveryException e) => e.reason,
  'reason',
  reason,
);

void main() {
  late _FakeHttp http;
  late _Clock clock;
  late MemoryOidcConfigurationCache cache;

  OidcDiscovery discovery({Duration timeout = const Duration(seconds: 30)}) =>
      OidcDiscovery(
        cache: cache,
        httpGet: http.call,
        timeout: timeout,
        now: () => clock.now,
      );

  setUp(() {
    http = _FakeHttp();
    clock = _Clock();
    cache = MemoryOidcConfigurationCache();
  });

  group('freshness', () {
    final DateTime at = DateTime.utc(2026, 11, 28, 12);

    test('max-age', () {
      expect(
        freshnessLifetime(<String, String>{
          'cache-control': 'public, max-age=3600',
        }, at),
        const Duration(hours: 1),
      );
    });

    test('max-age minus Age', () {
      expect(
        freshnessLifetime(<String, String>{
          'cache-control': 'max-age=3600',
          'age': '600',
        }, at),
        const Duration(minutes: 50),
      );
      expect(
        freshnessLifetime(<String, String>{
          'cache-control': 'max-age=60',
          'age': '120',
        }, at),
        Duration.zero,
      );
    });

    test('max-age wins over Expires', () {
      expect(
        freshnessLifetime(<String, String>{
          'cache-control': 'max-age=60',
          'date': _httpDate(at),
          'expires': _httpDate(at.add(const Duration(days: 1))),
        }, at),
        const Duration(minutes: 1),
      );
    });

    test('Expires minus Date, by the server\'s clock', () {
      // The local clock is a day off; the lifetime comes from the two server dates.
      final DateTime server = at.subtract(const Duration(days: 1));
      expect(
        freshnessLifetime(<String, String>{
          'date': _httpDate(server),
          'expires': _httpDate(server.add(const Duration(minutes: 30))),
        }, at),
        const Duration(minutes: 30),
      );
    });

    test('Expires without Date counts from when the answer came', () {
      expect(
        freshnessLifetime(<String, String>{
          'expires': _httpDate(at.add(const Duration(minutes: 10))),
        }, at),
        const Duration(minutes: 10),
      );
    });

    test('an Expires that does not parse, or in the past, is stale', () {
      expect(
        freshnessLifetime(<String, String>{'expires': '0'}, at),
        Duration.zero,
      );
      expect(
        freshnessLifetime(<String, String>{
          'date': _httpDate(at),
          'expires': _httpDate(at.subtract(const Duration(minutes: 1))),
        }, at),
        Duration.zero,
      );
    });

    test(
      'no-cache, no-store, a bad max-age and no header at all are stale',
      () {
        for (final String value in <String>[
          'no-cache, max-age=3600',
          'max-age=3600, no-store',
          'max-age=-1',
          'max-age=1h',
          'max-age',
        ]) {
          expect(
            freshnessLifetime(<String, String>{'cache-control': value}, at),
            Duration.zero,
            reason: value,
          );
        }
        expect(freshnessLifetime(<String, String>{}, at), Duration.zero);
      },
    );

    test('a huge max-age is capped, not overflowed', () {
      expect(
        freshnessLifetime(<String, String>{
          'cache-control': 'max-age=99999999999999999999999',
        }, at),
        const Duration(seconds: 2147483648),
      );
    });

    test('isFresh: until the lifetime ends, and not before it began', () {
      final Map<String, String> headers = <String, String>{
        'cache-control': 'max-age=60',
      };
      expect(isFresh(headers, at, at.add(const Duration(seconds: 59))), isTrue);
      expect(
        isFresh(headers, at, at.add(const Duration(seconds: 60))),
        isFalse,
      );
      expect(
        isFresh(headers, at, at.subtract(const Duration(seconds: 1))),
        isFalse,
      );
    });

    test('IMF-fixdate only', () {
      expect(
        parseHttpDate('Sun, 06 Nov 1994 08:49:37 GMT'),
        DateTime.utc(1994, 11, 6, 8, 49, 37),
      );
      expect(parseHttpDate('Sunday, 06-Nov-94 08:49:37 GMT'), isNull);
      expect(parseHttpDate('Sun, 31 Feb 1994 08:49:37 GMT'), isNull);
      expect(parseHttpDate(''), isNull);
    });
  });

  group('first fetch', () {
    test('reads the document at the well-known address', () async {
      http.answer(200, json: _document(), headers: _googleHeaders(clock.now));
      final OidcConfiguration configuration = await discovery().fetch(_issuer);
      expect(
        http.requests.single.url,
        Uri.parse(
          'https://accounts.example.com/.well-known/openid-configuration',
        ),
      );
      expect(http.requests.single.headers, <String, String>{
        'accept': 'application/json',
      });
      expect(configuration.issuer, _issuer);
      expect(
        configuration.authorizationEndpoint,
        Uri.parse('https://accounts.example.com/o/oauth2/v2/auth'),
      );
      expect(
        configuration.tokenEndpoint,
        Uri.parse('https://oauth2.example.com/token'),
      );
      expect(
        configuration.json['jwks_uri'],
        'https://www.example.com/oauth2/v3/certs',
      );
    });

    test('an issuer with a path keeps it, without its trailing slash', () {
      expect(
        OidcDiscovery.documentUrl(Uri.parse('https://idp.example/tenant/')),
        Uri.parse(
          'https://idp.example/tenant/.well-known/openid-configuration',
        ),
      );
    });

    test('a document of another issuer is refused', () async {
      http.answer(
        200,
        json: _document(issuer: 'https://evil.example.com'),
        headers: _googleHeaders(clock.now),
      );
      await expectLater(
        discovery().fetch(_issuer),
        throwsA(_failure(OidcDiscoveryFailureReason.issuerMismatch)),
      );
      expect(cache.read(_issuer), isNull);
    });

    test('the issuer must match exactly: a trailing slash differs', () async {
      http.answer(200, json: _document(issuer: '${_issuer.toString()}/'));
      await expectLater(
        discovery().fetch(_issuer),
        throwsA(_failure(OidcDiscoveryFailureReason.issuerMismatch)),
      );
    });

    test('a document without an issuer is refused', () async {
      http.answer(200, json: _document()..remove('issuer'));
      await expectLater(
        discovery().fetch(_issuer),
        throwsA(_failure(OidcDiscoveryFailureReason.issuerMismatch)),
      );
    });

    test('an http issuer is refused before any request', () {
      for (final String issuer in <String>[
        'http://accounts.example.com',
        'http://127.0.0.1:8080',
        'https://user@accounts.example.com',
        'https://accounts.example.com?x=1',
        'https://accounts.example.com#x',
        'https:///path',
      ]) {
        expect(
          () => discovery().fetch(Uri.parse(issuer)),
          throwsArgumentError,
          reason: issuer,
        );
      }
      expect(http.requests, isEmpty);
    });

    test('http endpoints are refused', () async {
      for (final Map<String, Object?> document in <Map<String, Object?>>[
        _document(authorization: 'http://accounts.example.com/auth'),
        _document(token: 'http://oauth2.example.com/token'),
        _document(token: 'https://oauth2.example.com/token#x'),
        _document(token: 'javascript:alert(1)'),
      ]) {
        http.answer(200, json: document);
        await expectLater(
          discovery().fetch(_issuer),
          throwsA(_failure(OidcDiscoveryFailureReason.insecureEndpoint)),
          reason: '$document',
        );
      }
    });

    test(
      'missing endpoints, a JSON array and a body that is not JSON',
      () async {
        http
          ..answer(200, json: _document()..remove('token_endpoint'))
          ..answer(200, json: <Object?>[_document()])
          ..answer(200, body: '<html>')
          ..answer(200, body: '')
          ..answerWith(
            () => OidcHttpResponse(
              statusCode: 200,
              headers: const <String, String>{},
              body: Stream<List<int>>.value(<int>[0xff, 0xfe]),
            ),
          );
        for (int i = 0; i < 5; i++) {
          await expectLater(
            discovery().fetch(_issuer),
            throwsA(_failure(OidcDiscoveryFailureReason.document)),
          );
        }
      },
    );

    test('another status, a redirect included, is refused', () async {
      http
        ..answer(
          302,
          body: '',
          headers: <String, String>{'location': 'http://evil.example.com/'},
        )
        ..answer(404, body: 'not found')
        ..answer(204, body: '');
      for (final int status in <int>[302, 404, 204]) {
        await expectLater(
          discovery().fetch(_issuer),
          throwsA(
            _failure(OidcDiscoveryFailureReason.status).having(
              (OidcDiscoveryException e) => e.statusCode,
              'statusCode',
              status,
            ),
          ),
        );
      }
    });

    test('a 304 to a request that was not conditional is refused', () async {
      http.answer(304, body: '');
      await expectLater(
        discovery().fetch(_issuer),
        throwsA(_failure(OidcDiscoveryFailureReason.status)),
      );
    });

    test('an error of the HTTP layer is a network failure', () async {
      http.answerWith(() => throw const SocketException('refused'));
      await expectLater(
        discovery().fetch(_issuer),
        throwsA(_failure(OidcDiscoveryFailureReason.network)),
      );
    });

    test('the body is capped at 64 KiB, streamed or declared', () async {
      final String padding = 'x' * maxDiscoveryDocumentBytes;
      bool cancelled = false;
      http.answerWith(() {
        final StreamController<List<int>> body = StreamController<List<int>>(
          onCancel: () => cancelled = true,
        );
        // Chunks without an end: the cap must stop the read.
        body
          ..add(utf8.encode('{"issuer": "$_issuer", "pad": "'))
          ..add(utf8.encode(padding));
        return OidcHttpResponse(
          statusCode: 200,
          headers: const <String, String>{},
          body: body.stream,
        );
      });
      await expectLater(
        discovery().fetch(_issuer),
        throwsA(_failure(OidcDiscoveryFailureReason.document)),
      );
      expect(cancelled, isTrue);

      http.answer(
        200,
        json: _document(),
        headers: <String, String>{
          'content-length': '${maxDiscoveryDocumentBytes + 1}',
        },
      );
      await expectLater(
        discovery().fetch(_issuer),
        throwsA(_failure(OidcDiscoveryFailureReason.document)),
      );
    });

    test('a body of exactly 64 KiB is read', () async {
      final String base = jsonEncode(_document()..['pad'] = '');
      final String body = jsonEncode(
        _document()..['pad'] = 'x' * (maxDiscoveryDocumentBytes - base.length),
      );
      expect(body.length, maxDiscoveryDocumentBytes);
      http.answer(200, body: body);
      expect((await discovery().fetch(_issuer)).issuer, _issuer);
    });

    test(
      'no answer within the timeout fails, and the request is aborted',
      () async {
        http.answerWith(() => Completer<OidcHttpResponse>().future);
        await expectLater(
          discovery(timeout: const Duration(milliseconds: 50)).fetch(_issuer),
          throwsA(_failure(OidcDiscoveryFailureReason.timeout)),
        );
        await http.aborts.single.timeout(const Duration(seconds: 1));
      },
    );

    test('a body that stalls is bounded by the timeout too', () async {
      http.answerWith(
        () => OidcHttpResponse(
          statusCode: 200,
          headers: const <String, String>{},
          body: StreamController<List<int>>().stream,
        ),
      );
      await expectLater(
        discovery(timeout: const Duration(milliseconds: 50)).fetch(_issuer),
        throwsA(_failure(OidcDiscoveryFailureReason.timeout)),
      );
    });

    test('cancel ends the fetch and aborts the request', () async {
      final Completer<void> cancel = Completer<void>();
      http.answerWith(() {
        cancel.complete();
        return Completer<OidcHttpResponse>().future;
      });
      await expectLater(
        discovery().fetch(_issuer, cancel: cancel.future),
        throwsA(isA<SecureFlowCancelled>()),
      );
      await http.aborts.single.timeout(const Duration(seconds: 1));
    });

    test('the abort completes after a fetch that worked too', () async {
      http.answer(200, json: _document());
      await discovery().fetch(_issuer);
      await http.aborts.single.timeout(const Duration(seconds: 1));
    });
  });

  group('cache', () {
    test(
      'Google\'s headers: fresh for an hour, then one GET with If-Modified-Since',
      () async {
        http.answer(200, json: _document(), headers: _googleHeaders(clock.now));
        await discovery().fetch(_issuer);

        clock.advance(const Duration(minutes: 59));
        await discovery().fetch(_issuer);
        expect(http.requests, hasLength(1));

        clock.advance(const Duration(minutes: 2));
        http.answer(304, body: '', headers: _googleHeaders(clock.now));
        final OidcConfiguration renewed = await discovery().fetch(_issuer);
        expect(http.requests, hasLength(2));
        expect(http.requests.last.headers, <String, String>{
          'accept': 'application/json',
          'if-modified-since': 'Mon, 01 Jan 2024 00:00:00 GMT',
        });
        expect(
          renewed.tokenEndpoint,
          Uri.parse('https://oauth2.example.com/token'),
        );

        // The 304 renewed the freshness: another hour without a request.
        clock.advance(const Duration(minutes: 59));
        await discovery().fetch(_issuer);
        expect(http.requests, hasLength(2));
      },
    );

    test('an ETag is sent back as If-None-Match', () async {
      http.answer(
        200,
        json: _document(),
        headers: <String, String>{
          'cache-control': 'max-age=60',
          'etag': '"v1"',
        },
      );
      await discovery().fetch(_issuer);
      clock.advance(const Duration(minutes: 2));
      http.answer(304, body: '', headers: <String, String>{'etag': '"v1"'});
      await discovery().fetch(_issuer);
      expect(http.requests.last.headers['if-none-match'], '"v1"');
      expect(
        http.requests.last.headers.containsKey('if-modified-since'),
        isFalse,
      );
    });

    test('a 304 without new freshness keeps the stored max-age', () async {
      http.answer(
        200,
        json: _document(),
        headers: <String, String>{
          'cache-control': 'max-age=60',
          'etag': '"v1"',
        },
      );
      await discovery().fetch(_issuer);
      clock.advance(const Duration(minutes: 2));
      http.answer(304, body: '');
      await discovery().fetch(_issuer);
      clock.advance(const Duration(seconds: 30));
      await discovery().fetch(_issuer);
      expect(http.requests, hasLength(2));
    });

    test('a 200 on revalidation replaces the document', () async {
      http.answer(200, json: _document(), headers: _googleHeaders(clock.now));
      await discovery().fetch(_issuer);
      clock.advance(const Duration(hours: 2));
      http.answer(
        200,
        json: _document(token: 'https://oauth2.example.com/token/v2'),
        headers: _googleHeaders(clock.now),
      );
      final OidcConfiguration replaced = await discovery().fetch(_issuer);
      expect(
        replaced.tokenEndpoint,
        Uri.parse('https://oauth2.example.com/token/v2'),
      );
      clock.advance(const Duration(minutes: 30));
      expect(
        (await discovery().fetch(_issuer)).tokenEndpoint,
        Uri.parse('https://oauth2.example.com/token/v2'),
      );
      expect(http.requests, hasLength(2));
    });

    test(
      'a 200 of another issuer on revalidation fails; the stale copy is not used',
      () async {
        http.answer(200, json: _document(), headers: _googleHeaders(clock.now));
        await discovery().fetch(_issuer);
        clock.advance(const Duration(hours: 2));
        http.answer(
          200,
          json: _document(
            issuer: 'https://evil.example.com',
            authorization: 'https://evil.example.com/auth',
          ),
          headers: _googleHeaders(clock.now),
        );
        await expectLater(
          discovery().fetch(_issuer),
          throwsA(_failure(OidcDiscoveryFailureReason.issuerMismatch)),
        );
        // Nothing of the refused document was stored.
        final OidcCacheEntry entry = cache.read(_issuer)!;
        expect(entry.document, isNot(contains('evil')));
      },
    );

    test(
      'a failed revalidation throws instead of serving the stale copy',
      () async {
        http.answer(200, json: _document(), headers: _googleHeaders(clock.now));
        await discovery().fetch(_issuer);
        clock.advance(const Duration(hours: 2));

        http.answerWith(() => throw const SocketException('offline'));
        await expectLater(
          discovery().fetch(_issuer),
          throwsA(_failure(OidcDiscoveryFailureReason.network)),
        );
        http.answer(503, body: 'busy');
        await expectLater(
          discovery().fetch(_issuer),
          throwsA(_failure(OidcDiscoveryFailureReason.status)),
        );
        http.answer(200, body: 'not json', headers: _googleHeaders(clock.now));
        await expectLater(
          discovery().fetch(_issuer),
          throwsA(_failure(OidcDiscoveryFailureReason.document)),
        );
        http.answerWith(() => Completer<OidcHttpResponse>().future);
        await expectLater(
          discovery(timeout: const Duration(milliseconds: 50)).fetch(_issuer),
          throwsA(_failure(OidcDiscoveryFailureReason.timeout)),
        );
        // Each try revalidated: the stale copy was never returned.
        expect(http.requests, hasLength(5));
      },
    );

    test('no-store is not stored, and removes what was', () async {
      http.answer(
        200,
        json: _document(),
        headers: <String, String>{'cache-control': 'no-store, max-age=3600'},
      );
      await discovery().fetch(_issuer);
      expect(cache.read(_issuer), isNull);

      http.answer(200, json: _document(), headers: _googleHeaders(clock.now));
      await discovery().fetch(_issuer);
      expect(cache.read(_issuer), isNotNull);
      clock.advance(const Duration(hours: 2));
      http.answer(
        200,
        json: _document(),
        headers: <String, String>{'cache-control': 'no-store'},
      );
      await discovery().fetch(_issuer);
      expect(cache.read(_issuer), isNull);
    });

    test('no-cache is stored and revalidated every time', () async {
      final Map<String, String> headers = <String, String>{
        'cache-control': 'no-cache, max-age=3600',
        'last-modified': 'Mon, 01 Jan 2024 00:00:00 GMT',
      };
      http.answer(200, json: _document(), headers: headers);
      await discovery().fetch(_issuer);
      for (int i = 0; i < 2; i++) {
        http.answer(304, body: '', headers: headers);
        await discovery().fetch(_issuer);
        expect(
          http.requests.last.headers['if-modified-since'],
          'Mon, 01 Jan 2024 00:00:00 GMT',
        );
      }
      expect(http.requests, hasLength(3));
    });

    test(
      'a stale entry without validators is fetched with a plain GET',
      () async {
        http.answer(
          200,
          json: _document(),
          headers: <String, String>{'cache-control': 'max-age=1'},
        );
        await discovery().fetch(_issuer);
        clock.advance(const Duration(seconds: 2));
        http.answer(200, json: _document());
        await discovery().fetch(_issuer);
        expect(http.requests.last.headers, <String, String>{
          'accept': 'application/json',
        });
      },
    );

    test(
      'a cached document that fails the checks is dropped and fetched anew',
      () async {
        cache.write(
          OidcCacheEntry(
            issuer: _issuer,
            document: jsonEncode(
              _document(authorization: 'http://evil.example.com/auth'),
            ),
            receivedAt: clock.now,
            headers: <String, String>{'cache-control': 'max-age=3600'},
          ),
        );
        http.answer(200, json: _document(), headers: _googleHeaders(clock.now));
        final OidcConfiguration configuration = await discovery().fetch(
          _issuer,
        );
        expect(
          configuration.authorizationEndpoint.host,
          'accounts.example.com',
        );
        expect(
          http.requests.single.headers.containsKey('if-modified-since'),
          isFalse,
        );
      },
    );

    test('an entry stored under another issuer is not used', () async {
      final _MisfiledCache misfiled = _MisfiledCache(
        OidcCacheEntry(
          issuer: Uri.parse('https://other.example.com'),
          document: jsonEncode(_document(issuer: 'https://other.example.com')),
          receivedAt: clock.now,
          headers: <String, String>{'cache-control': 'max-age=3600'},
        ),
      );
      http.answer(200, json: _document());
      await OidcDiscovery(
        cache: misfiled,
        httpGet: http.call,
        now: () => clock.now,
      ).fetch(_issuer);
      expect(http.requests, hasLength(1));
    });

    test('entries are kept per issuer', () async {
      final Uri other = Uri.parse('https://login.example.org/tenant');
      http
        ..answer(200, json: _document(), headers: _googleHeaders(clock.now))
        ..answer(
          200,
          json: _document(
            issuer: other.toString(),
            authorization: 'https://login.example.org/tenant/auth',
          ),
          headers: _googleHeaders(clock.now),
        );
      await discovery().fetch(_issuer);
      await discovery().fetch(other);
      expect(
        (await discovery().fetch(other)).authorizationEndpoint.host,
        'login.example.org',
      );
      expect(
        (await discovery().fetch(_issuer)).authorizationEndpoint.host,
        'accounts.example.com',
      );
      expect(http.requests, hasLength(2));
    });

    test('an error of the cache\'s write loses only the caching', () async {
      http.answer(200, json: _document(), headers: _googleHeaders(clock.now));
      final OidcConfiguration configuration = await OidcDiscovery(
        cache: _FailingCache(),
        httpGet: http.call,
      ).fetch(_issuer);
      expect(configuration.issuer, _issuer);
    });

    test(
      'an Error of the cache\'s write is a bug of the cache and fails the fetch',
      () async {
        http.answer(200, json: _document(), headers: _googleHeaders(clock.now));
        final StateError bug = StateError('a bug of the cache');
        await expectLater(
          OidcDiscovery(
            cache: _FailingCache(bug),
            httpGet: http.call,
          ).fetch(_issuer),
          throwsA(same(bug)),
        );
      },
    );
  });

  group('FileOidcConfigurationCache', () {
    late Directory directory;
    late String path;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('secure_flow_oidc_');
      path = '${directory.path}/oidc.json';
    });
    tearDown(() => directory.deleteSync(recursive: true));

    OidcCacheEntry entry(Uri issuer, {String token = 'https://t.example/1'}) =>
        OidcCacheEntry(
          issuer: issuer,
          document: jsonEncode(
            _document(issuer: issuer.toString(), token: token),
          ),
          receivedAt: DateTime.utc(2026, 11, 28, 12, 0, 1),
          headers: <String, String>{
            'cache-control': 'public, max-age=3600',
            'last-modified': 'Mon, 01 Jan 2024 00:00:00 GMT',
            'content-type': 'not kept',
          },
        );

    test('round trip, per issuer, and remove', () async {
      final Uri other = Uri.parse('https://login.example.org');
      await FileOidcConfigurationCache(path).write(entry(_issuer));
      await FileOidcConfigurationCache(path).write(entry(other));

      final FileOidcConfigurationCache store = FileOidcConfigurationCache(path);
      final OidcCacheEntry read = (await store.read(_issuer))!;
      expect(read.issuer, _issuer);
      expect(read.document, entry(_issuer).document);
      expect(read.receivedAt, DateTime.utc(2026, 11, 28, 12, 0, 1));
      expect(read.headers, <String, String>{
        'cache-control': 'public, max-age=3600',
        'last-modified': 'Mon, 01 Jan 2024 00:00:00 GMT',
      });
      expect((await store.read(other))!.issuer, other);
      expect(await store.read(Uri.parse('https://none.example')), isNull);

      await store.remove(_issuer);
      expect(await store.read(_issuer), isNull);
      expect(await store.read(other), isNotNull);
    });

    test('a missing file is a miss', () async {
      expect(await FileOidcConfigurationCache(path).read(_issuer), isNull);
    });

    test('a corrupt file is a miss, and the next write replaces it', () async {
      final FileOidcConfigurationCache store = FileOidcConfigurationCache(path);
      for (final String corrupt in <String>[
        '{"version": 1, "entries": {"https://accounts.example.com": ',
        '[]',
        '{"version": 2, "entries": {}}',
        '{"version": 1, "entries": {"https://accounts.example.com": {"issuer": 1}}}',
        '\u0000\u0001',
      ]) {
        _writeFixture(path, corrupt);
        expect(await store.read(_issuer), isNull, reason: corrupt);
      }
      await store.write(entry(_issuer));
      expect(await store.read(_issuer), isNotNull);
    });

    test('an entry filed under another issuer is a miss', () async {
      _writeFixture(
        path,
        jsonEncode(<String, Object?>{
          'version': 1,
          'entries': <String, Object?>{
            _issuer.toString(): entry(
              Uri.parse('https://evil.example'),
            ).toJson(),
          },
        }),
      );
      expect(await FileOidcConfigurationCache(path).read(_issuer), isNull);
    });

    test(
      'a write goes through a new file renamed over the old one',
      () async {
        final FileOidcConfigurationCache store = FileOidcConfigurationCache(
          path,
        );
        await store.write(entry(_issuer));
        // A read-only file can be replaced by a rename, not written in place.
        await Process.run('chmod', <String>['444', path]);
        await store.write(entry(_issuer, token: 'https://t.example/2'));
        expect(
          (await store.read(_issuer))!.document,
          contains('https://t.example/2'),
        );
        expect(_mode(path), 0x180, reason: 'owner-only (0600)');
        // No temporary file is left behind.
        expect(
          directory.listSync().map(
            (FileSystemEntity e) => e.uri.pathSegments.last,
          ),
          <String>['oidc.json'],
        );
      },
      testOn: 'mac-os || linux',
    );

    test('a failed write leaves the old file and no temporary file', () async {
      final FileOidcConfigurationCache store = FileOidcConfigurationCache(path);
      await store.write(entry(_issuer));
      final String before = File(path).readAsStringSync();
      // A directory where the file is cannot be replaced by the rename.
      final String blocked = '${directory.path}/blocked';
      Directory('$blocked/x').createSync(recursive: true);
      final FileOidcConfigurationCache onDirectory = FileOidcConfigurationCache(
        blocked,
      );
      await expectLater(onDirectory.write(entry(_issuer)), throwsA(anything));
      expect(File(path).readAsStringSync(), before);
      expect(
        directory
            .listSync()
            .map(
              (FileSystemEntity e) =>
                  e.uri.pathSegments.where((String s) => s.isNotEmpty).last,
            )
            .toSet(),
        <String>{'oidc.json', 'blocked'},
      );
    });

    test(
      'under umask 000 and 002 the new directory, the cache file and a new file are owner-only',
      () async {
        // The umask, and the mode it gives a plain new file.
        for (final (String umask, int plain) in <(String, int)>[
          ('000', 0x1b6),
          ('002', 0x1b4),
        ]) {
          final String inMissing = '${directory.path}/cache-$umask/oidc.json';
          final ProcessResult result = await Process.run('/bin/sh', <String>[
            '-c',
            'umask $umask && exec "\$0" "\$@"',
            Platform.resolvedExecutable,
            'test/support/umask_cache_cli.dart',
            inMissing,
          ]);
          expect(result.exitCode, 0, reason: '${result.stderr}');
          final Object? modes = jsonDecode(result.stdout as String);
          expect(modes, <String, int>{
            'plain': plain,
            'directory': 0x1c0,
            'cache': 0x180,
            'created': 0x180,
            'createdLength': 0,
            'createdDirectory': 0x1c0,
          }, reason: umask);
          // Nothing but the cache file is left in the new directory.
          expect(
            File(inMissing).parent.listSync().map(
              (FileSystemEntity e) => e.uri.pathSegments.last,
            ),
            <String>['oidc.json'],
            reason: umask,
          );
        }
        // Only the two directories are left next to them.
        expect(
          directory
              .listSync()
              .map(
                (FileSystemEntity e) =>
                    e.uri.pathSegments.where((String s) => s.isNotEmpty).last,
              )
              .toSet(),
          <String>{'cache-000', 'cache-002'},
        );
      },
      testOn: 'mac-os || linux',
    );

    test('a write creates a missing directory, but not its parent', () async {
      final String nested = '${directory.path}/a/oidc.json';
      final FileOidcConfigurationCache store = FileOidcConfigurationCache(
        nested,
      );
      expect(await store.read(_issuer), isNull);
      await store.write(entry(_issuer));
      expect(await store.read(_issuer), isNotNull);
      if (!Platform.isWindows) {
        expect(_mode('${directory.path}/a'), 0x1c0);
      }
      await expectLater(
        FileOidcConfigurationCache(
          '${directory.path}/b/c/oidc.json',
        ).write(entry(_issuer)),
        throwsA(isA<FileSystemException>()),
      );
      expect(Directory('${directory.path}/b').existsSync(), isFalse);
    });

    // Another user of the group writes into a new directory between Directory.createTemp (the
    // umask's mode on Dart 3.8 on Linux) and its chmod 700: the hook below stands for that user.
    List<String> names(Directory parent) => parent
        .listSync()
        .map(
          (FileSystemEntity e) =>
              e.uri.pathSegments.where((String s) => s.isNotEmpty).last,
        )
        .toList();

    test(
      'a new cache directory that another user wrote into is refused and not renamed into place',
      () async {
        final String nested = '${directory.path}/a/oidc.json';
        final String planted = jsonEncode(<String, Object?>{
          'version': 1,
          'entries': <String, Object?>{
            _issuer.toString(): entry(
              _issuer,
              token: 'https://attacker.example/token',
            ).toJson(),
          },
        });
        int calls = 0;
        final OidcFileStore store = OidcFileStore(
          nested,
          onNewDirectory: (Directory created) async {
            calls++;
            _writeFixture('${created.path}/oidc.json', planted);
          },
        );
        await expectLater(
          store.write(entry(_issuer)),
          throwsA(
            isA<FileSystemException>().having(
              (FileSystemException e) => e.message,
              'message',
              contains('not empty'),
            ),
          ),
        );
        expect(calls, 1);
        expect(Directory('${directory.path}/a').existsSync(), isFalse);
        expect(await FileOidcConfigurationCache(nested).read(_issuer), isNull);
        // The other user's directory is left as it is, owner-only, with their file in it.
        final List<String> left = names(directory);
        expect(left, hasLength(1));
        expect(left.single, startsWith('a.'));
        final Directory kept = Directory('${directory.path}/${left.single}');
        expect(names(kept), <String>['oidc.json']);
        if (!Platform.isWindows) {
          expect(_mode(kept.path), 0x1c0);
        }
        // Without the other user, the next write creates the directory.
        await FileOidcConfigurationCache(nested).write(entry(_issuer));
        expect(
          (await FileOidcConfigurationCache(nested).read(_issuer))!.document,
          isNot(contains('attacker')),
        );
      },
    );

    test(
      'a refused new cache directory fails the write even when the directory appeared meanwhile',
      () async {
        final String nested = '${directory.path}/a/oidc.json';
        bool first = true;
        final OidcFileStore store = OidcFileStore(
          nested,
          onNewDirectory: (Directory created) async {
            // Only the new cache directory, not the new directory of the file.
            if (!first) {
              return;
            }
            first = false;
            File('${created.path}/planted').createSync();
            // Another program of this user creates the cache directory meanwhile.
            Directory('${directory.path}/a').createSync();
            if (!Platform.isWindows) {
              await _chmod('700', '${directory.path}/a');
            }
          },
        );
        await expectLater(
          store.write(entry(_issuer)),
          throwsA(isA<FileSystemException>()),
        );
        expect(Directory('${directory.path}/a').listSync(), isEmpty);
      },
    );

    test(
      'a new directory for a write that another user wrote into is refused, and the file is kept',
      () async {
        final FileOidcConfigurationCache plain = FileOidcConfigurationCache(
          path,
        );
        await plain.write(entry(_issuer));
        final String before = File(path).readAsStringSync();
        final OidcFileStore store = OidcFileStore(
          path,
          onNewDirectory: (Directory created) async {
            Directory('${created.path}/planted').createSync();
          },
        );
        await expectLater(
          store.write(entry(_issuer, token: 'https://t.example/2')),
          throwsA(
            isA<FileSystemException>().having(
              (FileSystemException e) => e.message,
              'message',
              contains('not empty'),
            ),
          ),
        );
        expect(File(path).readAsStringSync(), before);
        final List<String> left = names(directory);
        expect(left, hasLength(2));
        expect(left, contains('oidc.json'));
        final Directory kept = Directory(
          '${directory.path}/${left.firstWhere((String name) => name != 'oidc.json')}',
        );
        // No file was made in it, and what the other user put there was not deleted.
        expect(names(kept), <String>['planted']);
        await expectLater(
          createPrivateFile(
            path,
            onNewDirectory: (Directory created) async {
              File('${created.path}/planted').createSync();
            },
          ),
          throwsA(isA<FileSystemException>()),
        );
        expect(names(directory), hasLength(3));
      },
    );

    test(
      'a file nested deeper than 32 levels is a miss, and the next write replaces it',
      () async {
        final Uri other = Uri.parse('https://login.example.org');
        Object? nested(int levels) =>
            levels == 0 ? 0 : <Object?>[nested(levels - 1)];
        // The entries sit two levels down: a value of 30 nested lists reaches the 32nd level.
        for (final (int levels, bool kept) in <(int, bool)>[
          (30, true),
          (31, false),
        ]) {
          _writeFixture(
            path,
            jsonEncode(<String, Object?>{
              'version': 1,
              'entries': <String, Object?>{
                _issuer.toString(): entry(_issuer).toJson(),
                'deep': nested(levels),
              },
            }),
          );
          final FileOidcConfigurationCache store = FileOidcConfigurationCache(
            path,
          );
          expect(await store.read(_issuer), kept ? isNotNull : isNull);
          await store.write(entry(other));
          expect(
            File(path).readAsStringSync().contains('"deep"'),
            kept,
            reason: '$levels',
          );
        }
        // Thousands of levels: jsonEncode of the other entries would overflow the stack.
        _writeFixture(
          path,
          '{"version": 1, "entries": {"deep": ${'[' * 200000}${']' * 200000}}}',
        );
        final FileOidcConfigurationCache store = FileOidcConfigurationCache(
          path,
        );
        expect(await store.read(_issuer), isNull);
        await store.write(entry(_issuer));
        expect(await store.read(_issuer), isNotNull);
        expect(File(path).readAsStringSync(), isNot(contains('deep')));
      },
    );

    test(
      'a write whose rename went through succeeds when its empty directory cannot be deleted',
      () async {
        final OidcFileStore store = OidcFileStore(
          path,
          rename: (File source, String target) async {
            final File renamed = await source.rename(target);
            // Nothing can be deleted from the cache directory any more.
            await _chmod('500', directory.path);
            return renamed;
          },
        );
        try {
          await store.write(entry(_issuer));
        } finally {
          await _chmod('700', directory.path);
        }
        expect(await store.read(_issuer), isNotNull);
        final List<String> left = directory
            .listSync()
            .map(
              (FileSystemEntity e) =>
                  e.uri.pathSegments.where((String s) => s.isNotEmpty).last,
            )
            .toList();
        expect(left, hasLength(2));
        expect(left, contains('oidc.json'));
        final Directory empty = Directory(
          '${directory.path}/${left.firstWhere((String name) => name != 'oidc.json')}',
        );
        expect(empty.listSync(), isEmpty);
        expect(_mode(empty.path), 0x1c0);
      },
      testOn: 'mac-os || linux',
      skip: _isRoot() ? 'root deletes from a 0500 directory' : false,
    );

    test(
      'when making a new file fails and so does the cleanup, the first failure is thrown',
      () async {
        final StateError first = StateError('could not make it owner-only');
        try {
          await expectLater(
            createPrivateFile(
              path,
              restrict: (Directory created, File file) async {
                // The new directory cannot be deleted any more.
                await _chmod('500', directory.path);
                throw first;
              },
            ),
            throwsA(same(first)),
          );
        } finally {
          await _chmod('700', directory.path);
        }
      },
      testOn: 'mac-os || linux',
      skip: _isRoot() ? 'root deletes from a 0500 directory' : false,
    );

    test(
      'a cache file the group or others can read, write or open is a miss, and a write replaces it',
      () async {
        final Uri other = Uri.parse('https://login.example.org');
        for (final String mode in <String>[
          '620',
          '602',
          '640',
          '604',
          '644',
          '610',
          '601',
        ]) {
          final FileOidcConfigurationCache store = FileOidcConfigurationCache(
            path,
          );
          await store.write(entry(_issuer));
          await _chmod(mode, path);
          expect(await store.read(_issuer), isNull, reason: mode);
          await store.write(entry(other));
          expect(await store.read(_issuer), isNull, reason: mode);
          expect(await store.read(other), isNotNull, reason: mode);
          expect(_mode(path), 0x180, reason: mode);
        }
      },
      testOn: 'mac-os || linux',
    );

    test(
      'while the group or others can write the directory, reads miss and writes throw',
      () async {
        final FileOidcConfigurationCache store = FileOidcConfigurationCache(
          path,
        );
        await store.write(entry(_issuer));
        final String before = File(path).readAsStringSync();
        try {
          // 775: what a umask of 002 gives a directory the app makes itself.
          for (final String mode in <String>['720', '702', '775', '1777']) {
            await _chmod(mode, directory.path);
            expect(await store.read(_issuer), isNull, reason: mode);
            await expectLater(
              store.write(entry(_issuer, token: 'https://t.example/2')),
              throwsA(
                isA<FileSystemException>().having(
                  (FileSystemException e) => e.message,
                  'message',
                  contains('group- or world-writable'),
                ),
              ),
              reason: mode,
            );
            expect(File(path).readAsStringSync(), before, reason: mode);
          }
        } finally {
          await _chmod('700', directory.path);
        }
        expect(await store.read(_issuer), isNotNull);
      },
      testOn: 'mac-os || linux',
    );

    test(
      'a file that cannot be read is a miss, and a write throws and keeps it',
      () async {
        final Uri other = Uri.parse('https://login.example.org');
        await FileOidcConfigurationCache(path).write(entry(_issuer));
        final String before = File(path).readAsStringSync();
        final OidcFileStore refused = OidcFileStore(
          path,
          readBytes: (File file) => Future<Uint8List>.error(
            FileSystemException(
              'Cannot open file',
              file.path,
              const OSError('Permission denied', 13),
            ),
          ),
        );
        expect(await refused.read(_issuer), isNull);
        await expectLater(
          refused.write(entry(other)),
          throwsA(isA<FileSystemException>()),
        );
        await expectLater(
          refused.remove(_issuer),
          throwsA(isA<FileSystemException>()),
        );
        // The refused read did not drop the entry of the other issuer.
        expect(File(path).readAsStringSync(), before);
        expect(
          directory.listSync().map(
            (FileSystemEntity e) => e.uri.pathSegments.last,
          ),
          <String>['oidc.json'],
        );
      },
    );

    test(
      'a file with mode 000: a miss and a write that throws, except for root, who reads it',
      () async {
        final Uri other = Uri.parse('https://login.example.org');
        final FileOidcConfigurationCache store = FileOidcConfigurationCache(
          path,
        );
        await store.write(entry(_issuer));
        await _chmod('000', path);
        final bool root = _isRoot();
        try {
          if (root) {
            // Permissions do not stop root: the file is read, and a write keeps its entries.
            expect(await store.read(_issuer), isNotNull);
            await store.write(entry(other));
          } else {
            expect(await store.read(_issuer), isNull);
            await expectLater(
              store.write(entry(other)),
              throwsA(isA<FileSystemException>()),
            );
          }
        } finally {
          await _chmod('600', path);
        }
        expect(await store.read(_issuer), isNotNull);
        expect(await store.read(other), root ? isNotNull : isNull);
      },
      testOn: 'mac-os || linux',
    );

    test('a reader never sees a partial file while writes go on', () async {
      final String file = path;
      final FileOidcConfigurationCache store = FileOidcConfigurationCache(file);
      await store.write(entry(_issuer));
      bool writing = true;
      int failedWrites = 0;
      int succeededWrites = 0;
      final Future<void> writes = () async {
        try {
          for (int i = 0; i < 40; i++) {
            try {
              await store.write(
                entry(_issuer, token: 'https://t.example/${'x' * 20000}$i'),
              );
              succeededWrites++;
            } on FileSystemException {
              // Windows refuses to rename over a file that is open, and the reader below keeps it
              // open almost all the time: after its retries such a write fails, as discovery
              // expects a cache write may (it ignores the failure).
              if (!Platform.isWindows) {
                rethrow;
              }
              failedWrites++;
            }
          }
        } finally {
          writing = false;
        }
      }();
      int reads = 0;
      while (writing) {
        final String text;
        try {
          text = await File(file).readAsString();
        } on FileSystemException catch (e) {
          // On Windows an open that comes while the rename runs is refused (a sharing violation, or
          // access denied): the reader learns nothing then, and tries again. A missing file, or any
          // other failure, fails the test.
          if (!Platform.isWindows ||
              !const <int>{5, 32}.contains(e.osError?.errorCode)) {
            rethrow;
          }
          continue;
        }
        expect(() => jsonDecode(text), returnsNormally);
        reads++;
      }
      await writes;
      expect(reads, greaterThan(0));
      if (!Platform.isWindows) {
        expect(failedWrites, 0);
      }
      // Some writes landed while the reader ran, also on Windows.
      expect(succeededWrites, greaterThan(0));
      // A failed write leaves the last complete file and no temporary file.
      expect(await store.read(_issuer), isNotNull);
      expect(
        directory.listSync().map(
          (FileSystemEntity e) => e.uri.pathSegments.last,
        ),
        <String>['oidc.json'],
      );
    });

    test('concurrent writes of one store keep every issuer', () async {
      final FileOidcConfigurationCache store = FileOidcConfigurationCache(path);
      await Future.wait(<Future<void>>[
        for (int i = 0; i < 10; i++)
          store.write(entry(Uri.parse('https://idp$i.example'))),
      ]);
      for (int i = 0; i < 10; i++) {
        expect(await store.read(Uri.parse('https://idp$i.example')), isNotNull);
      }
    });

    test(
      'with OidcDiscovery: a second program reads the document from disk',
      () async {
        http.answer(200, json: _document(), headers: _googleHeaders(clock.now));
        await OidcDiscovery(
          cache: FileOidcConfigurationCache(path),
          httpGet: http.call,
          now: () => clock.now,
        ).fetch(_issuer);
        clock.advance(const Duration(minutes: 30));
        final OidcConfiguration configuration = await OidcDiscovery(
          cache: FileOidcConfigurationCache(path),
          httpGet: http.call,
          now: () => clock.now,
        ).fetch(_issuer);
        expect(configuration.issuer, _issuer);
        expect(http.requests, hasLength(1));
      },
    );
  });

  group('OAuthFlow.discovery', () {
    /// Runs [flow]; the "browser" follows the authorization URL back to the redirect URI with a
    /// code and the state.
    Future<T> runFollowing<T>(
      SecureFlow<T> flow, {
      List<Uri>? shown,
      Duration timeout = const Duration(seconds: 10),
      Future<void>? cancel,
    }) => flow.run(
      presenter: CallbackPresenter((Uri url) async {
        url = await launch(url);
        shown?.add(url);
        final Uri redirect = Uri.parse(url.queryParameters['redirect_uri']!);
        await send(
          'GET',
          redirect.replace(
            path: '/',
            queryParameters: <String, String>{
              'code': 'the-code',
              'state': url.queryParameters['state']!,
            },
          ),
        );
      }),
      timeout: timeout,
      cancel: cancel,
    );

    OAuthFlow flow({OidcDiscovery? with_, Uri? issuer}) => OAuthFlow.discovery(
      providerId: 'oidc.example',
      issuer: issuer ?? _issuer,
      discovery: with_ ?? discovery(),
      authorizationUrl: (OidcConfiguration configuration, String redirectUri) =>
          configuration.authorizationEndpoint.replace(
            queryParameters: <String, String>{
              'redirect_uri': redirectUri,
              'state': 'the-state',
            },
          ),
      state: 'the-state',
    );

    test(
      'fetches the document before the server starts, and the redirect carries it',
      () async {
        http.answer(200, json: _document(), headers: _googleHeaders(clock.now));
        final List<Uri> shown = <Uri>[];
        final OAuthResult result = await runFollowing(flow(), shown: shown);
        expect(http.requests, hasLength(1));
        expect(shown.single.host, 'accounts.example.com');
        expect(shown.single.path, '/o/oauth2/v2/auth');
        final OAuthRedirect redirect = result as OAuthRedirect;
        expect(redirect.parameters, <String, String>{'code': 'the-code'});
        expect(
          redirect.configuration!.tokenEndpoint,
          Uri.parse('https://oauth2.example.com/token'),
        );
      },
    );

    test(
      'a run that requires the check of the account and is refused fetches no document',
      () async {
        http.answer(200, json: _document());
        final List<Uri> shown = <Uri>[];
        Future<OAuthResult> run(PeerOwner owner) =>
            LoopbackSettings(
              peerOwner: (String peer, int peerPort, int localPort) async =>
                  owner,
            ).run(
              () => flow().runWithAccountCheck(
                presenter: CallbackPresenter((Uri url) async {
                  url = await launch(url);
                  shown.add(url);
                  await send(
                    'GET',
                    Uri.parse(url.queryParameters['redirect_uri']!).replace(
                      path: '/',
                      queryParameters: <String, String>{
                        'code': 'the-code',
                        'state': url.queryParameters['state']!,
                      },
                    ),
                  );
                }),
                timeout: const Duration(seconds: 10),
              ),
            );
        await expectLater(
          run(PeerOwner.unknown),
          throwsA(
            isA<SecureFlowRefused>().having(
              (SecureFlowRefused e) => e.accountCheckUnavailable,
              'accountCheckUnavailable',
              isTrue,
            ),
          ),
        );
        expect(http.requests, isEmpty);
        expect(shown, isEmpty);
        // Where the check works, the same run fetches the document and goes on.
        expect(await run(PeerOwner.own), isA<OAuthRedirect>());
        expect(http.requests, hasLength(1));
        expect(shown, hasLength(1));
      },
    );

    test('map can exchange the code at the token endpoint', () async {
      http.answer(200, json: _document());
      final Uri tokenEndpoint = await runFollowing(
        flow().map(
          (OAuthResult result) async =>
              (result as OAuthRedirect).configuration!.tokenEndpoint,
        ),
      );
      expect(tokenEndpoint, Uri.parse('https://oauth2.example.com/token'));
    });

    test('a refused document ends the run before the browser opens', () async {
      http.answer(200, json: _document(issuer: 'https://evil.example.com'));
      final List<Uri> shown = <Uri>[];
      await expectLater(
        runFollowing(flow(), shown: shown),
        throwsA(_failure(OidcDiscoveryFailureReason.issuerMismatch)),
      );
      expect(shown, isEmpty);
    });

    test('the run\'s timeout bounds the fetch, and aborts it', () async {
      http.answerWith(() => Completer<OidcHttpResponse>().future);
      final List<Uri> shown = <Uri>[];
      await expectLater(
        runFollowing(
          flow(),
          shown: shown,
          timeout: const Duration(milliseconds: 100),
        ),
        throwsA(
          isA<SecureFlowTimeout>().having(
            (SecureFlowTimeout e) => e.timeout,
            'timeout',
            const Duration(milliseconds: 100),
          ),
        ),
      );
      await http.aborts.single.timeout(const Duration(seconds: 1));
      expect(shown, isEmpty);
    });

    test('the fetch\'s own timeout applies when it is sooner', () async {
      http.answerWith(() => Completer<OidcHttpResponse>().future);
      await expectLater(
        runFollowing(
          flow(with_: discovery(timeout: const Duration(milliseconds: 50))),
        ),
        throwsA(_failure(OidcDiscoveryFailureReason.timeout)),
      );
    });

    test('the run\'s cancel ends the fetch, and aborts it', () async {
      final Completer<void> cancel = Completer<void>();
      http.answerWith(() {
        cancel.complete();
        return Completer<OidcHttpResponse>().future;
      });
      await expectLater(
        runFollowing(flow(), cancel: cancel.future),
        throwsA(isA<SecureFlowCancelled>()),
      );
      await http.aborts.single.timeout(const Duration(seconds: 1));
    });

    test('the time of the fetch counts against the run\'s timeout', () async {
      http.answerWith(() async {
        await Future<void>.delayed(const Duration(milliseconds: 150));
        return OidcHttpResponse(
          statusCode: 200,
          headers: const <String, String>{},
          body: Stream<List<int>>.value(utf8.encode(jsonEncode(_document()))),
        );
      });
      final Stopwatch watch = Stopwatch()..start();
      // The browser never answers: the run ends at its timeout, fetch included.
      await expectLater(
        flow().run(
          presenter: CallbackPresenter((Uri url) {}),
          timeout: const Duration(milliseconds: 400),
        ),
        throwsA(
          isA<SecureFlowTimeout>().having(
            (SecureFlowTimeout e) => e.timeout,
            'timeout',
            const Duration(milliseconds: 400),
          ),
        ),
      );
      expect(watch.elapsed, lessThan(const Duration(milliseconds: 540)));
    });

    test('a provider app needs no document, and none is fetched', () async {
      final OAuthResult result = await flow().run(
        presenter: _App(),
        timeout: const Duration(seconds: 5),
      );
      expect(result, isA<OAuthTokens>());
      expect(http.requests, isEmpty);
    });

    test('an http issuer is refused when the flow is made', () {
      expect(
        () => flow(issuer: Uri.parse('http://accounts.example.com')),
        throwsArgumentError,
      );
    });

    test('start before the run throws', () {
      expect(
        () => flow().start(
          const SecureFlowSession(
            host: SecureFlowHost.loopbackIPv4,
            port: 4321,
            path: '/',
            state: 's',
          ),
        ),
        throwsStateError,
      );
    });

    test('toString names the issuer, not the state', () {
      expect(flow().toString(), contains('accounts.example.com'));
      expect(flow().toString(), isNot(contains('the-state')));
    });
  });

  group('OAuthFlow.discovery with pkce', () {
    OAuthFlow flow() => OAuthFlow.discovery(
      providerId: 'oidc.example',
      issuer: _issuer,
      discovery: discovery(),
      authorizationUrl: (OidcConfiguration configuration, String redirectUri) =>
          configuration.authorizationEndpoint.replace(
            queryParameters: <String, String>{
              'redirect_uri': redirectUri,
              'state': 'the-state',
            },
          ),
      state: 'the-state',
      pkce: true,
    );

    Map<String, Object?> document(Object? methods) => <String, Object?>{
      ..._document(),
      'code_challenge_methods_supported': ?methods,
    };

    /// Runs [flow]; the "browser" follows the URL back with a code and the state.
    Future<OAuthResult> follow(OAuthFlow flow, List<Uri> shown) => flow.run(
      presenter: CallbackPresenter((Uri url) async {
        url = await launch(url);
        shown.add(url);
        final Uri redirect = Uri.parse(url.queryParameters['redirect_uri']!);
        await send(
          'GET',
          redirect.replace(
            path: '/',
            queryParameters: <String, String>{
              'code': 'the-code',
              'state': 'the-state',
            },
          ),
        );
      }),
      timeout: const Duration(seconds: 10),
    );

    test(
      'S256 listed: the URL carries the challenge of the returned verifier',
      () async {
        http.answer(
          200,
          json: document(<String>['plain', 'S256']),
          headers: _googleHeaders(clock.now),
        );
        final List<Uri> shown = <Uri>[];
        final OAuthRedirect redirect =
            await follow(flow(), shown) as OAuthRedirect;
        expect(shown.single.queryParameters['code_challenge_method'], 'S256');
        expect(
          shown.single.queryParameters['code_challenge'],
          Pkce.challengeOf(redirect.codeVerifier!),
        );
      },
    );

    test(
      'no code_challenge_methods_supported: accepted, with the challenge',
      () async {
        http.answer(
          200,
          json: document(null),
          headers: _googleHeaders(clock.now),
        );
        final List<Uri> shown = <Uri>[];
        final OAuthRedirect redirect =
            await follow(flow(), shown) as OAuthRedirect;
        expect(redirect.codeVerifier, isNotNull);
        expect(shown.single.queryParameters['code_challenge'], isNotNull);
      },
    );

    test(
      'methods without S256, or a field that is not a list: refused before anything is shown',
      () async {
        for (final Object methods in <Object>[
          <String>['plain'],
          <String>[],
          'S256',
        ]) {
          http.answer(
            200,
            json: document(methods),
            headers: _googleHeaders(clock.now),
          );
          final List<Uri> shown = <Uri>[];
          await expectLater(
            follow(flow(), shown),
            throwsA(
              isA<OidcDiscoveryException>()
                  .having(
                    (OidcDiscoveryException e) => e.reason,
                    'reason',
                    OidcDiscoveryFailureReason.document,
                  )
                  .having(
                    (OidcDiscoveryException e) => e.message,
                    'message',
                    contains('S256'),
                  ),
            ),
            reason: '$methods',
          );
          expect(shown, isEmpty, reason: '$methods');
          cache = MemoryOidcConfigurationCache();
        }
      },
    );

    test('without pkce, a document without S256 is fine', () async {
      http.answer(
        200,
        json: document(<String>['plain']),
        headers: _googleHeaders(clock.now),
      );
      final List<Uri> shown = <Uri>[];
      final OAuthRedirect redirect =
          await OAuthFlow.discovery(
                providerId: 'oidc.example',
                issuer: _issuer,
                discovery: discovery(),
                authorizationUrl: (OidcConfiguration c, String redirectUri) =>
                    c.authorizationEndpoint.replace(
                      queryParameters: <String, String>{
                        'redirect_uri': redirectUri,
                        'state': 'the-state',
                      },
                    ),
                state: 'the-state',
              ).run(
                presenter: CallbackPresenter((Uri url) async {
                  url = await launch(url);
                  shown.add(url);
                  final Uri back = Uri.parse(
                    url.queryParameters['redirect_uri']!,
                  );
                  await send(
                    'GET',
                    back.replace(
                      path: '/',
                      queryParameters: <String, String>{
                        'code': 'c',
                        'state': 'the-state',
                      },
                    ),
                  );
                }),
                timeout: const Duration(seconds: 10),
              )
              as OAuthRedirect;
      expect(redirect.codeVerifier, isNull);
      expect(shown.single.queryParameters, isNot(contains('code_challenge')));
    });
  });

  group('OAuthFlow.authorization', () {
    test('runs without discovery; the redirect carries no document', () async {
      final OAuthResult result =
          await OAuthFlow.authorization(
            providerId: 'oidc.example',
            authorizationUrl: (String redirectUri) => Uri.https(
              'idp.example',
              '/authorize',
              <String, String>{'redirect_uri': redirectUri, 'state': 'st'},
            ),
            state: 'st',
          ).run(
            presenter: CallbackPresenter((Uri url) async {
              url = await launch(url);
              final Uri redirect = Uri.parse(
                url.queryParameters['redirect_uri']!,
              );
              await send(
                'GET',
                redirect.replace(
                  path: '/',
                  queryParameters: <String, String>{'code': 'c', 'state': 'st'},
                ),
              );
            }),
            timeout: const Duration(seconds: 10),
          );
      final OAuthRedirect redirect = result as OAuthRedirect;
      expect(redirect.parameters['code'], 'c');
      expect(redirect.configuration, isNull);
    });
  });

  group('dart:io HTTP layer', () {
    late HttpServer server;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    });
    tearDown(() => server.close(force: true));

    test('does not follow a redirect, and sends the headers', () async {
      final Completer<HttpHeaders> seen = Completer<HttpHeaders>();
      server.listen((HttpRequest request) {
        seen.complete(request.headers);
        request.response
          ..statusCode = HttpStatus.found
          ..headers.set('location', 'http://127.0.0.1:${server.port}/other')
          ..headers.set('Cache-Control', 'max-age=60')
          ..close();
      });
      final Completer<void> abort = Completer<void>();
      final OidcHttpResponse response = await defaultHttpGet(
        Uri.parse('http://127.0.0.1:${server.port}/doc'),
        <String, String>{'if-modified-since': 'Mon, 01 Jan 2024 00:00:00 GMT'},
        abort.future,
      );
      expect(response.statusCode, HttpStatus.found);
      expect(response.headers['cache-control'], 'max-age=60');
      expect(
        (await seen.future).value('if-modified-since'),
        'Mon, 01 Jan 2024 00:00:00 GMT',
      );
      await response.body.drain<void>();
      abort.complete();
    });

    test('abort closes a request that hangs', () async {
      server.listen((HttpRequest request) {
        // Never answers.
      });
      final Completer<void> abort = Completer<void>();
      final Future<OidcHttpResponse> response = defaultHttpGet(
        Uri.parse('http://127.0.0.1:${server.port}/doc'),
        const <String, String>{},
        abort.future,
      );
      await Future<void>.delayed(const Duration(milliseconds: 50));
      abort.complete();
      await expectLater(
        response.timeout(const Duration(seconds: 2)),
        throwsA(isNot(isA<TimeoutException>())),
      );
    });
  });
}

/// The permission bits of [path].
int _mode(String path) => File(path).statSync().mode & 0x1ff;

/// Whether the tests run as root (Linux and macOS), whom file modes do not stop. Never on
/// Windows, which has no `id`: `skip:` arguments are evaluated while the file loads, on every
/// platform, even for a test that is `testOn` another one.
bool _isRoot() =>
    !Platform.isWindows &&
    (Process.runSync('id', <String>['-u']).stdout as String).trim() == '0';

Future<void> _chmod(String mode, String path) async {
  final ProcessResult result = await Process.run('chmod', <String>[mode, path]);
  expect(result.exitCode, 0, reason: '${result.stderr}');
}

/// A store that returns the same entry for every issuer.
class _MisfiledCache implements OidcConfigurationCache {
  _MisfiledCache(this.entry);

  final OidcCacheEntry entry;

  @override
  OidcCacheEntry read(Uri issuer) => entry;

  @override
  void write(OidcCacheEntry entry) {}

  @override
  void remove(Uri issuer) {}
}

/// A store whose writes fail with [failure].
class _FailingCache implements OidcConfigurationCache {
  _FailingCache([this.failure = const FileSystemException('read-only')]);

  final Object failure;

  @override
  OidcCacheEntry? read(Uri issuer) => null;

  @override
  Future<void> write(OidcCacheEntry entry) async =>
      Error.throwWithStackTrace(failure, StackTrace.current);

  @override
  void remove(Uri issuer) =>
      Error.throwWithStackTrace(failure, StackTrace.current);
}

/// A provider app that returns tokens.
class _App implements ProviderAppPresenter {
  @override
  SecurePresenterKind get kind => SecurePresenterKind.providerApp;

  @override
  bool canSignIn(String providerId) => true;

  @override
  Future<OAuthResult> signIn(OAuthAppRequest request) async =>
      OAuthTokens(idToken: 'id-token');
}

/// Writes a cache fixture owner-only, as the store writes its file, so the test does not depend on
/// the umask: under 002 a plain write is group-writable, and the store rightly does not trust it.
void _writeFixture(String path, String contents) {
  File(path).writeAsStringSync(contents);
  if (!Platform.isWindows) {
    final ProcessResult result = Process.runSync('chmod', <String>[
      '600',
      path,
    ]);
    if (result.exitCode != 0) {
      throw StateError('chmod 600 $path failed: ${result.stderr}');
    }
  }
}
