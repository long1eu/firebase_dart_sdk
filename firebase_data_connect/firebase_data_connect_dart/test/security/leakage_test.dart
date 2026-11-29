// Departure 7 of docs/data_connect_decisions.md, repeated on `DataConnectException`: no exception text,
// `serverMessage`, `cause` or log line holds the API key of the REST URL, an ID token or an App
// Check token; a transport or token failure has a null `cause`; the `cause` is only what the
// application's own `decode` threw.
//
// Every secret holds SENTINEL, so a partial copy is caught too. None is a real token or key. Each
// scenario first checks that the secrets were really in play (in the request, or in the error the
// fake raised), so the assertions can fail.
import 'dart:async';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart';
import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart/src/transport/rest/rest_transport.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import '../support/fake_tokens.dart';
import '../support/mock_rest.dart';

const String _marker = 'SENTINEL';
const String _apiKey = 'SENTINEL-API-KEY';
const String _authToken = 'SENTINEL-AUTH-TOKEN';
const String _appCheckToken = 'SENTINEL-APPCHECK-TOKEN';

const ConnectorConfig _connector = ConnectorConfig(
  location: 'us-central1',
  serviceId: 'items',
  connector: 'default',
);

/// An error whose text quotes every secret, as a careless provider's or client's would.
final class _LeakyError implements Exception {
  const _LeakyError();

  @override
  String toString() =>
      '_LeakyError: $_authToken $_appCheckToken '
      'https://firebasedataconnect.googleapis.com/v1/x?key=$_apiKey';
}

/// The runtime name of [_LeakyError], as the message may carry it (minified under dart2js).
final String _leakyType = '${const _LeakyError().runtimeType}';

/// An app with the sentinel API key and sentinel token providers.
FirebaseApp _app({FakeAuthProvider? auth, FakeAppCheckProvider? appCheck}) {
  final FirebaseApp app = newTestApp(apiKey: _apiKey);
  installAuth(app, auth ?? FakeAuthProvider(_authToken));
  app.appCheckProvider = appCheck ?? FakeAppCheckProvider(_appCheckToken);
  return app;
}

/// Everything a caller can print of [error], with the [logs].
List<String> _textsOf(Object? error, List<String> logs) => <String>[
  '$error',
  ...logs,
  if (error is DataConnectException) ...<String>[
    '${error.message}',
    '${error.serverMessage}',
    '${error.cause}',
  ],
  if (error is DataConnectOperationException) ...<String>[
    for (final GraphqlError graphqlError in error.errors) '$graphqlError',
  ],
];

void _expectClean(String scenario, Object? error, List<String> logs) {
  for (final String text in _textsOf(error, logs)) {
    expect(text, isNot(contains(_marker)), reason: scenario);
  }
}

/// The error [future] fails with.
Future<Object> _errorOf(Future<Object?> future) async {
  try {
    await future;
  } on Object catch (error) {
    return error;
  }
  fail('expected the call to fail');
}

Matcher _isFailure(String code) => isA<DataConnectException>()
    .having((e) => e.code, 'code', code)
    .having((e) => e.cause, 'cause', isNull)
    .having((e) => e.serverMessage, 'serverMessage', isNull);

/// Checks that the request of a REST scenario carried every secret.
void _expectSecretsSent(RecordedRequest request) {
  expect(request.url.queryParameters['key'], _apiKey);
  expect(request.header('x-firebase-auth-token'), _authToken);
  expect(request.header('x-firebase-appcheck'), _appCheckToken);
}

void main() {
  group('REST failures without a response', () {
    final Map<String, (void Function(MockRestClient), String)> scenarios =
        <String, (void Function(MockRestClient), String)>{
          'the client throws http.ClientException with the URL': (
            (MockRestClient client) => client.clientException(
              'Connection refused: $_authToken $_appCheckToken',
            ),
            'unavailable',
          ),
          'the client throws http.RequestAbortedException': (
            (MockRestClient client) => client.aborted(),
            'cancelled',
          ),
          'the client throws another error quoting the secrets': (
            (MockRestClient client) => client.throwError(const _LeakyError()),
            'unavailable',
          ),
          'a refused redirect to a URL with the key': (
            (MockRestClient client) => client.redirect(
              Uri.parse('https://elsewhere.test/v1/x?key=$_apiKey'),
            ),
            'unavailable',
          ),
          'a client that followed a redirect to another origin': (
            (MockRestClient client) => client.json(200, <String, Object?>{
              'data': <String, Object?>{'token': _authToken},
            }, url: Uri.parse('https://elsewhere.test/v1/x?key=$_apiKey')),
            'unavailable',
          ),
        };
    scenarios.forEach((
      String name,
      (void Function(MockRestClient), String) scenario,
    ) {
      test(name, () async {
        final MockRestClient client = MockRestClient();
        scenario.$1(client);
        final List<String> logs = <String>[];
        final DataConnect dc = DataConnect.test(
          _app(),
          connector: _connector,
          httpClient: client,
          logger: logs.add,
          transportFactory: RestTransport.new,
        );
        addTearDown(dc.close);

        final Object error = await _errorOf(dc.executeQuery('ListItems'));
        _expectSecretsSent(client.requests.single);
        expect(error, _isFailure(scenario.$2));
        _expectClean(name, error, logs);
      });
    });

    test('a REST call that runs out of time', () {
      fakeAsync((FakeAsync async) {
        final MockRestClient client = MockRestClient()..hold();
        final List<String> logs = <String>[];
        final DataConnect dc = DataConnect.test(
          _app(),
          connector: _connector,
          httpClient: client,
          logger: logs.add,
          requestTimeout: const Duration(seconds: 1),
          transportFactory: RestTransport.new,
          elapsed: () => async.elapsed,
        );

        Object? error;
        dc
            .executeQuery('ListItems')
            .then<void>((_) {}, onError: (Object e) => error = e);
        async.elapse(const Duration(seconds: 1));
        _expectSecretsSent(client.requests.single);
        expect(error, _isFailure('deadline-exceeded'));
        _expectClean('timeout', error, logs);
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });

    test('a real refused connection', () async {
      final List<String> logs = <String>[];
      // Nothing listens on port 1 of this machine; the transport makes its own client.
      final DataConnect dc = DataConnect.test(
        _app(),
        connector: _connector,
        emulator: DataConnectEmulator.parse('127.0.0.1:1'),
        logger: logs.add,
        transportFactory: RestTransport.new,
      );
      addTearDown(dc.close);

      final Object error = await _errorOf(dc.executeQuery('ListItems'));
      expect(error, _isFailure('unavailable'));
      _expectClean('refused connection', error, logs);
    }, testOn: 'vm');
  });

  test('gRPC: a real refused connection', () async {
    final List<String> logs = <String>[];
    // The default transport of the VM: gRPC, plaintext to the loopback emulator.
    final DataConnect dc = DataConnect(
      _app(),
      connector: _connector,
      emulator: DataConnectEmulator.parse('127.0.0.1:1'),
      logger: logs.add,
    );
    addTearDown(dc.close);

    final Object error = await _errorOf(dc.executeQuery('ListItems'));
    expect(error, _isFailure('unavailable'));
    _expectClean('gRPC refused connection', error, logs);
  }, testOn: 'vm');

  group('server text reaches the caller only as serverMessage', () {
    test('an error body quoting the secrets', () async {
      final MockRestClient client = MockRestClient()
        ..json(400, <String, Object?>{
          'error': <String, Object?>{
            'code': 400,
            'status': 'INVALID_ARGUMENT',
            'message': 'bad request with key $_apiKey',
          },
        });
      final List<String> logs = <String>[];
      final DataConnect dc = DataConnect.test(
        _app(),
        connector: _connector,
        httpClient: client,
        logger: logs.add,
        transportFactory: RestTransport.new,
      );
      addTearDown(dc.close);

      final Object error = await _errorOf(dc.executeQuery('ListItems'));
      expect(
        error,
        isA<DataConnectException>()
            .having((e) => e.code, 'code', 'invalid-argument')
            .having((e) => e.cause, 'cause', isNull)
            .having((e) => e.serverMessage, 'serverMessage', contains(_apiKey)),
      );
      final DataConnectException exception = error as DataConnectException;
      for (final String text in <String>[
        '$error',
        '${exception.message}',
        ...logs,
      ]) {
        expect(text, isNot(contains(_marker)));
      }
    });

    test('GraphQL errors quoting the secrets', () async {
      final MockRestClient client = MockRestClient()
        ..json(200, <String, Object?>{
          'data': null,
          'errors': <Object?>[
            <String, Object?>{
              'message': 'denied for $_authToken',
              'extensions': <String, Object?>{'code': 'PERMISSION_DENIED'},
            },
          ],
        });
      final List<String> logs = <String>[];
      final DataConnect dc = DataConnect.test(
        _app(),
        connector: _connector,
        httpClient: client,
        logger: logs.add,
        transportFactory: RestTransport.new,
      );
      addTearDown(dc.close);

      final Object error = await _errorOf(dc.executeQuery('ListItems'));
      expect(error, isA<DataConnectOperationException<Object?>>());
      expect(
        (error as DataConnectOperationException<Object?>).errors.single.message,
        contains(_authToken),
      );
      _expectClean('GraphQL errors', error, logs);
    });
  });

  group('token failures', () {
    for (final bool synchronous in <bool>[false, true]) {
      test(
        'an Auth provider error quoting the secrets leaves only its type name '
        '(${synchronous ? 'thrown' : 'failed future'})',
        () async {
          final FakeAuthProvider auth = FakeAuthProvider.answering(
            synchronous
                ? (bool _) => throw const _LeakyError()
                : (bool _) => Future<GetTokenResult>.error(const _LeakyError()),
          );
          final MockRestClient client = MockRestClient();
          final List<String> logs = <String>[];
          final DataConnect dc = DataConnect.test(
            _app(auth: auth),
            connector: _connector,
            httpClient: client,
            logger: logs.add,
            transportFactory: RestTransport.new,
          );
          addTearDown(dc.close);

          final Object error = await _errorOf(dc.executeQuery('ListItems'));
          expect(error, _isFailure('unauthenticated'));
          expect((error as DataConnectException).message, contains(_leakyType));
          expect(client.requests, isEmpty);
          _expectClean('Auth provider throws', error, logs);
        },
      );
    }

    final Map<String, (String, String)> badTokens = <String, (String, String)>{
      'an Auth token that is not token text': (
        '$_authToken\r\nX-Injected: $_marker',
        'unauthenticated',
      ),
      'an Auth token that is too long': (
        _authToken * (maxTokenLength ~/ _authToken.length + 1),
        'failed-precondition',
      ),
    };
    badTokens.forEach((String name, (String, String) bad) {
      test(name, () async {
        final MockRestClient client = MockRestClient();
        final List<String> logs = <String>[];
        final DataConnect dc = DataConnect.test(
          _app(auth: FakeAuthProvider(bad.$1)),
          connector: _connector,
          httpClient: client,
          logger: logs.add,
          transportFactory: RestTransport.new,
        );
        addTearDown(dc.close);

        final Object error = await _errorOf(dc.executeQuery('ListItems'));
        expect(error, _isFailure(bad.$2));
        expect(client.requests, isEmpty);
        _expectClean(name, error, logs);
      });
    });

    test('an Auth provider that times out, then answers with the secrets', () {
      fakeAsync((FakeAsync async) {
        final FakeAuthProvider auth = FakeAuthProvider()..holdCalls();
        final MockRestClient client = MockRestClient();
        final List<String> logs = <String>[];
        final DataConnect dc = DataConnect.test(
          _app(auth: auth),
          connector: _connector,
          httpClient: client,
          logger: logs.add,
          transportFactory: RestTransport.new,
          elapsed: () => async.elapsed,
        );

        Object? error;
        dc
            .executeQuery('ListItems')
            .then<void>((_) {}, onError: (Object e) => error = e);
        async.elapse(TokenSource.providerWait);
        auth.waiting.single.completeError(const _LeakyError());
        async.flushMicrotasks();
        expect(error, _isFailure('unavailable'));
        expect(client.requests, isEmpty);
        _expectClean('Auth timeout', error, logs);
        unawaited(dc.close());
        async.flushMicrotasks();
      });
    });

    test(
      'an App Check provider error: sent without the token, warning clean',
      () async {
        final MockRestClient client = MockRestClient();
        final List<String> logs = <String>[];
        final DataConnect dc = DataConnect.test(
          _app(appCheck: FakeAppCheckProvider.throwing(const _LeakyError())),
          connector: _connector,
          httpClient: client,
          logger: logs.add,
          transportFactory: RestTransport.new,
        );
        addTearDown(dc.close);

        await dc.executeQuery('ListItems');
        expect(client.requests.single.header('x-firebase-appcheck'), isNull);
        expect(logs, hasLength(1));
        expect(logs.single, contains(_leakyType));
        _expectClean('App Check provider throws', null, logs);
      },
    );

    test(
      'an App Check placeholder with an error: sent, warning clean',
      () async {
        final MockRestClient client = MockRestClient();
        final List<String> logs = <String>[];
        final DataConnect dc = DataConnect.test(
          _app(
            appCheck: FakeAppCheckProvider.answering(
              (bool _) async =>
                  AppCheckTokenResult.failure(const _LeakyError()),
            ),
          ),
          connector: _connector,
          httpClient: client,
          logger: logs.add,
          transportFactory: RestTransport.new,
        );
        addTearDown(dc.close);

        await dc.executeQuery('ListItems');
        expect(client.requests.single.header('x-firebase-appcheck'), isNotNull);
        expect(logs, hasLength(1));
        _expectClean('App Check placeholder', null, logs);
      },
    );
  });

  group('the cause follows 5.12 item 6', () {
    test('codec-failed keeps what the application\'s decode threw', () async {
      final MockRestClient client = MockRestClient()
        ..json(200, <String, Object?>{'data': <String, Object?>{}});
      final DataConnect dc = DataConnect.test(
        _app(),
        connector: _connector,
        httpClient: client,
        transportFactory: RestTransport.new,
      );
      addTearDown(dc.close);
      const _LeakyError thrown = _LeakyError();

      final Object error = await _errorOf(
        dc
            .query<Object?, Object?>(
              'ListItems',
              decode: (Map<String, Object?> _) => throw thrown,
            )
            .execute(),
      );
      expect(
        error,
        isA<DataConnectException>()
            .having((e) => e.code, 'code', 'codec-failed')
            .having((e) => e.cause, 'cause', same(thrown)),
      );
      expect('$error', isNot(contains(_marker)));
      expect((error as DataConnectException).message, isNot(contains(_marker)));
    });

    test('a transport failure never keeps the client\'s exception', () async {
      final http.ClientException clientError = http.ClientException(
        'refused',
        Uri.parse('https://firebasedataconnect.googleapis.com/?key=$_apiKey'),
      );
      final MockRestClient client = MockRestClient()..throwError(clientError);
      final DataConnect dc = DataConnect.test(
        _app(),
        connector: _connector,
        httpClient: client,
        transportFactory: RestTransport.new,
      );
      addTearDown(dc.close);

      expect('$clientError', contains(_apiKey));
      final Object error = await _errorOf(dc.executeQuery('ListItems'));
      expect(error, _isFailure('unavailable'));
    });
  });
}
