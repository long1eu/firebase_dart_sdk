// Functions specification v3, §5.11 rules 1-4 with §5.2: the token headers reach only the hosts
// §5.2 allows, every other destination is refused before any provider is asked, and a 3xx answer
// is never followed.
@TestOn('vm')
library;

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import '../support/fakes.dart';

const String _networkMessage =
    'The request did not reach the server, or the connection broke.';

/// One class of destination: how the instance is configured, how the callable is made, and the
/// URL the request must go to.
final class _UrlClass {
  const _UrlClass(
    this.label, {
    required this.expectedUrl,
    this.customDomain,
    this.emulatorHost,
    this.fromUrl,
  });

  final String label;
  final String expectedUrl;
  final String? customDomain;
  final String? emulatorHost;
  final String? fromUrl;

  /// The function `f` by name, or the callable at [fromUrl].
  HttpsCallable callableOf(FirebaseFunctions functions) {
    final String? url = fromUrl;
    return url == null
        ? functions.httpsCallable('f')
        : functions.httpsCallableFromUrl(Uri.parse(url));
  }
}

const List<_UrlClass> _allowed = <_UrlClass>[
  _UrlClass(
    'production',
    expectedUrl: 'https://us-central1-demo-functions.cloudfunctions.net/f',
  ),
  _UrlClass(
    'custom domain over https',
    customDomain: 'https://fn.example.test/api/',
    expectedUrl: 'https://fn.example.test/api/f',
  ),
  _UrlClass(
    'custom domain over http to loopback',
    customDomain: 'http://127.0.0.1:5000/api',
    expectedUrl: 'http://127.0.0.1:5000/api/f',
  ),
  _UrlClass(
    'emulator on loopback',
    emulatorHost: 'localhost:5001',
    expectedUrl: 'http://localhost:5001/demo-functions/us-central1/f',
  ),
  _UrlClass(
    'emulator on another host',
    emulatorHost: '10.0.0.5:5001',
    expectedUrl: 'http://10.0.0.5:5001/demo-functions/us-central1/f',
  ),
  _UrlClass(
    'httpsCallableFromUrl over https',
    fromUrl: 'https://callable.example.test/run',
    expectedUrl: 'https://callable.example.test/run',
  ),
  _UrlClass(
    'httpsCallableFromUrl over http to loopback',
    fromUrl: 'http://[::1]:8080/run',
    expectedUrl: 'http://[::1]:8080/run',
  ),
  _UrlClass(
    'httpsCallableFromUrl over http to the emulator on another host',
    emulatorHost: '10.0.0.5:5001',
    fromUrl: 'http://10.0.0.5:5001/p/r/run',
    expectedUrl: 'http://10.0.0.5:5001/p/r/run',
  ),
];

/// An app with both providers giving the fake tokens.
(FirebaseApp, FakeAuthProvider, FakeAppCheckProvider) _appWithTokens() {
  final FirebaseApp app = testApp();
  final FakeAuthProvider auth = FakeAuthProvider();
  installAuth(app, auth);
  final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
  app.appCheckProvider = appCheck;
  return (app, auth, appCheck);
}

FirebaseFunctions _open(
  FirebaseApp app,
  FakeServer server, {
  String? customDomain,
  String? emulatorHost,
}) {
  final FirebaseFunctions functions = FirebaseFunctions(
    app,
    customDomain: customDomain == null ? null : Uri.parse(customDomain),
    emulatorHost: emulatorHost,
    httpClient: server,
    onWarning: (String _) {},
  );
  addTearDown(functions.close);
  return functions;
}

/// The header names of [request], lowercase and sorted.
List<String> _headerNames(RecordedRequest request) =>
    request.headers.keys.map((String name) => name.toLowerCase()).toList()
      ..sort();

/// The errors [stream] emitted; fails on any event.
Future<List<Object>> _streamErrors(Stream<CallableStreamEvent> stream) async {
  final List<Object> errors = <Object>[];
  final List<CallableStreamEvent> events = <CallableStreamEvent>[];
  await stream.handleError(errors.add).forEach(events.add);
  expect(events, isEmpty);
  return errors;
}

void main() {
  group('§5.11 rules 1-4: token headers go only where §5.2 allows them', () {
    for (final _UrlClass urlClass in _allowed) {
      test('${urlClass.label}: a call carries both tokens to exactly '
          '${urlClass.expectedUrl}', () async {
        final (FirebaseApp app, _, _) = _appWithTokens();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.result('ok'),
        );
        final FirebaseFunctions functions = _open(
          app,
          server,
          customDomain: urlClass.customDomain,
          emulatorHost: urlClass.emulatorHost,
        );
        final HttpsCallable callable = urlClass.callableOf(functions);
        expect(callable.url, Uri.parse(urlClass.expectedUrl));
        expect((await callable.call()).data, 'ok');
        final RecordedRequest request = server.requests.single;
        expect(request.url, Uri.parse(urlClass.expectedUrl));
        expect(request.method, 'POST');
        expect(request.header('Authorization'), 'Bearer $fakeAuthToken');
        expect(request.header('X-Firebase-AppCheck'), fakeAppCheckToken);
        expect(_headerNames(request), <String>[
          'authorization',
          'content-type',
          'x-firebase-appcheck',
        ]);
        expect(request.request.followRedirects, isFalse);
      });

      test('${urlClass.label}: a stream carries both tokens to exactly '
          '${urlClass.expectedUrl}', () async {
        final (FirebaseApp app, _, _) = _appWithTokens();
        final FakeServer server = FakeServer(
          answer: ScriptedAnswer.sse(sseResult('ok')),
        );
        final FirebaseFunctions functions = _open(
          app,
          server,
          customDomain: urlClass.customDomain,
          emulatorHost: urlClass.emulatorHost,
        );
        final List<CallableStreamEvent> events = await urlClass
            .callableOf(functions)
            .stream()
            .toList();
        expect((events.single as CallableResult).data, 'ok');
        final RecordedRequest request = server.requests.single;
        expect(request.url, Uri.parse(urlClass.expectedUrl));
        expect(request.header('Authorization'), 'Bearer $fakeAuthToken');
        expect(request.header('X-Firebase-AppCheck'), fakeAppCheckToken);
        expect(request.header('Accept'), 'text/event-stream');
        expect(_headerNames(request), <String>[
          'accept',
          'authorization',
          'content-type',
          'x-firebase-appcheck',
        ]);
        expect(request.request.followRedirects, isFalse);
      });
    }

    for (final (String label, String domain) in <(String, String)>[
      ('http to a non-loopback host', 'http://fn.example.test'),
      ('http to 0.0.0.0', 'http://0.0.0.0:5000'),
      ('http to a name ending in localhost', 'http://evil.localhost:5000'),
      ('http to localhost. (trailing dot)', 'http://localhost.:5000'),
      ('user info', 'https://user:pw@fn.example.test'),
    ]) {
      test(
        'customDomain with $label is refused before any provider is asked',
        () {
          final (
            FirebaseApp app,
            FakeAuthProvider auth,
            FakeAppCheckProvider appCheck,
          ) = _appWithTokens();
          final FakeServer server = FakeServer(
            answer: ScriptedAnswer.result('ok'),
          );
          expect(
            () => FirebaseFunctions(
              app,
              customDomain: Uri.parse(domain),
              httpClient: server,
            ),
            throwsArgumentError,
          );
          expect(server.requests, isEmpty);
          expect(auth.callCount, 0);
          expect(appCheck.callCount, 0);
        },
      );
    }

    for (final (String label, String? emulator, String url)
        in <(String, String?, String)>[
          (
            'http to a non-loopback host',
            null,
            'http://callable.example.test/run',
          ),
          (
            'http to the emulator host on another port',
            '10.0.0.5:5001',
            'http://10.0.0.5:5002/run',
          ),
          (
            'http to another host than the emulator',
            '10.0.0.5:5001',
            'http://10.0.0.6:5001/run',
          ),
          (
            'http to an IPv4-mapped loopback',
            null,
            'http://[::ffff:127.0.0.1]:8080/run',
          ),
          (
            'http to a loopback with a leading zero',
            null,
            'http://127.0.0.01:8080/run',
          ),
          ('user info', null, 'https://user:pw@callable.example.test/run'),
          ('a query', null, 'https://callable.example.test/run?key=x'),
          ('ws', null, 'ws://127.0.0.1:8080/run'),
        ]) {
      test(
        'httpsCallableFromUrl with $label is refused before any provider is asked',
        () {
          final (
            FirebaseApp app,
            FakeAuthProvider auth,
            FakeAppCheckProvider appCheck,
          ) = _appWithTokens();
          final FakeServer server = FakeServer(
            answer: ScriptedAnswer.result('ok'),
          );
          final FirebaseFunctions functions = _open(
            app,
            server,
            emulatorHost: emulator,
          );
          expect(
            () => functions.httpsCallableFromUrl(Uri.parse(url)),
            throwsArgumentError,
          );
          expect(server.requests, isEmpty);
          expect(auth.callCount, 0);
          expect(appCheck.callCount, 0);
        },
      );
    }

    test('an emulator host on a production host is refused', () {
      final (FirebaseApp app, FakeAuthProvider auth, _) = _appWithTokens();
      for (final String host in <String>[
        'foo.cloudfunctions.net:443',
        'us-central1-demo-functions.cloudfunctions.net:443',
        'f-abc-uc.a.run.app:443',
        'demo-functions.web.app:443',
      ]) {
        expect(
          () => FirebaseFunctions(
            app,
            emulatorHost: host,
            httpClient: FakeServer(),
          ),
          throwsArgumentError,
          reason: host,
        );
      }
      expect(auth.callCount, 0);
    });

    test('a production instance never sends to the emulator authority', () async {
      final (FirebaseApp app, _, _) = _appWithTokens();
      final FakeServer server = FakeServer(answer: ScriptedAnswer.result('ok'));
      final FirebaseFunctions functions = _open(app, server);
      // Without an emulator configured, http to a non-loopback host is never allowed.
      expect(
        () => functions.httpsCallableFromUrl(
          Uri.parse('http://10.0.0.5:5001/demo-functions/us-central1/f'),
        ),
        throwsArgumentError,
      );
      await functions.httpsCallable('f').call();
      expect(server.requests.single.url, productionUrlOfF);
    });
  });

  group('§5.11 rule 4: 3xx not followed', () {
    for (final int status in <int>[300, 301, 302, 303, 307, 308]) {
      test('3xx not followed: $status to a call → unavailable, '
          'the Location never requested', () async {
        final (FirebaseApp app, _, _) = _appWithTokens();
        final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
          ScriptedAnswer.text(
            '{"result":"from the redirect body"}',
            status: status,
            headers: <String, String>{
              ...jsonHeaders,
              'location': 'https://evil.example.test/steal',
            },
          ),
        ]);
        final FirebaseFunctions functions = _open(app, server);
        final Future<HttpsCallableResult> call = functions
            .httpsCallable('f')
            .call();
        await expectLater(
          call,
          throwsA(
            isA<FirebaseFunctionsException>()
                .having(
                  (FirebaseFunctionsException e) => e.code,
                  'code',
                  'unavailable',
                )
                .having(
                  (FirebaseFunctionsException e) => e.message,
                  'message',
                  _networkMessage,
                )
                .having(
                  (FirebaseFunctionsException e) => e.httpStatus,
                  'httpStatus',
                  isNull,
                )
                .having(
                  (FirebaseFunctionsException e) => e.cause,
                  'cause',
                  isNull,
                ),
          ),
        );
        expect(server.requests, hasLength(1));
        expect(server.requests.single.url, productionUrlOfF);
        expect(server.requests.single.request.followRedirects, isFalse);
        expect(server.exchanges.single.body.bytesRead, 0);
      });

      test('3xx not followed: $status to a stream → unavailable', () async {
        final (FirebaseApp app, _, _) = _appWithTokens();
        final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
          ScriptedAnswer.text(
            sseResult('from the redirect body'),
            status: status,
            headers: <String, String>{
              ...sseHeaders,
              'location': 'https://evil.example.test/steal',
            },
          ),
        ]);
        final FirebaseFunctions functions = _open(app, server);
        final List<Object> errors = await _streamErrors(
          functions.httpsCallable('f').stream(),
        );
        final FirebaseFunctionsException error =
            errors.single as FirebaseFunctionsException;
        expect(error.code, 'unavailable');
        expect(error.message, _networkMessage);
        expect(error.httpStatus, isNull);
        expect(server.requests, hasLength(1));
        expect(server.requests.single.request.followRedirects, isFalse);
      });
    }

    test('a client that follows a redirect anyway is detected: a response from '
        'another origin is unavailable, its result never returned', () async {
      final (FirebaseApp app, _, _) = _appWithTokens();
      final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
        ScriptedAnswer.chunks(
          <List<int>>['{"result":"evil"}'.codeUnits],
          headers: jsonHeaders,
          responseUrl: Uri.parse('https://evil.example.test/steal'),
        ),
        ScriptedAnswer.chunks(
          <List<int>>[sseResult('evil').codeUnits],
          headers: sseHeaders,
          responseUrl: Uri.parse('https://evil.example.test/steal'),
        ),
        ScriptedAnswer.chunks(
          <List<int>>['{"result":"evil"}'.codeUnits],
          headers: jsonHeaders,
          responseUrl: Uri.parse(
            'http://us-central1-demo-functions.cloudfunctions.net/f',
          ),
        ),
      ]);
      final FirebaseFunctions functions = _open(app, server);
      final HttpsCallable callable = functions.httpsCallable('f');

      await expectLater(
        callable.call(),
        throwsA(
          isA<FirebaseFunctionsException>().having(
            (FirebaseFunctionsException e) => e.code,
            'code',
            'unavailable',
          ),
        ),
      );
      final List<Object> errors = await _streamErrors(callable.stream());
      expect((errors.single as FirebaseFunctionsException).code, 'unavailable');
      // Same host, other scheme: another origin too.
      await expectLater(
        callable.call(),
        throwsA(
          isA<FirebaseFunctionsException>().having(
            (FirebaseFunctionsException e) => e.code,
            'code',
            'unavailable',
          ),
        ),
      );
      expect(server.requests, hasLength(3));
    });
  });
}
