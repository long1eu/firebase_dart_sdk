// Functions specification v3, §5.4 (tokens) with §0.4 rows 1-5: which token headers a call
// carries, how provider failures become exception codes, the forced Auth refresh after a bare
// 401, and the warnings.
@TestOn('vm')
library;

import 'dart:async';

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:cloud_functions_dart/src/firebase_functions.dart'
    show callEngineOf;
import 'package:cloud_functions_dart/src/https_callable.dart' show newCallable;
import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';

const String _remoteEmulatorWarning =
    'Tokens are sent in clear text to the emulator host, which is not this machine.';
const String _sentWithout = 'the request was sent without an App Check token.';
const String _providerFailedPrefix =
    'Could not get the ID token of the signed-in user';

/// An error a broken provider throws.
final class _ProviderBroke implements Exception {
  const _ProviderBroke();
}

/// An instance over [server] for [app], recording warnings in [warnings].
FirebaseFunctions _functions(
  FirebaseApp app,
  FakeServer server, {
  List<String>? warnings,
  String? emulatorHost,
  Uri? customDomain,
  Duration Function()? elapsed,
}) {
  return FirebaseFunctions.test(
    app,
    httpClient: server,
    emulatorHost: emulatorHost,
    customDomain: customDomain,
    onWarning: warnings == null ? (String _) {} : warnings.add,
    elapsed: elapsed,
  );
}

/// [_functions] closed when the test ends; outside `fakeAsync` only.
FirebaseFunctions _open(
  FirebaseApp app,
  FakeServer server, {
  List<String>? warnings,
  String? emulatorHost,
  Uri? customDomain,
}) {
  final FirebaseFunctions functions = _functions(
    app,
    server,
    warnings: warnings,
    emulatorHost: emulatorHost,
    customDomain: customDomain,
  );
  addTearDown(functions.close);
  return functions;
}

/// The exception [future] fails with.
Future<FirebaseFunctionsException> _failure(Future<Object?> future) async {
  try {
    await future;
  } on FirebaseFunctionsException catch (error) {
    return error;
  }
  fail('expected a FirebaseFunctionsException');
}

/// The exception a [Probe] holds.
FirebaseFunctionsException _probeFailure(Probe<Object?> probe) =>
    probe.error as FirebaseFunctionsException;

/// Checks an error the client made itself (a token failure, a deadline, a cancel): [code] and
/// [message], and no status, no details, no cause.
void _expectClientError(
  FirebaseFunctionsException error, {
  required String code,
  required String message,
}) {
  expect(error.code, code);
  expect(error.message, message);
  expect(error.plugin, 'firebase_functions');
  expect(error.details, isNull);
  expect(error.httpStatus, isNull);
}

FakeServer _okServer() => FakeServer(answer: ScriptedAnswer.result('ok'));

/// Closes [functions] and deletes [app] inside the fake zone without awaiting, then checks that
/// no timer of the call is left behind.
void _endAndCheckTimers(
  FakeAsync async,
  FirebaseFunctions functions,
  FirebaseApp app,
) {
  unawaited(functions.close());
  unawaited(app.delete());
  async.flushMicrotasks();
  expect(async.pendingTimers, isEmpty, reason: '${async.pendingTimers}');
}

void main() {
  group('§0.4 row 1: no header, the call proceeds', () {
    test('no provider', () async {
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(testApp(), server);
      final HttpsCallableResult result = await functions
          .httpsCallable('f')
          .call();
      expect(result.data, 'ok');
      final RecordedRequest request = server.requests.single;
      expect(request.header('Authorization'), isNull);
      expect(request.header('X-Firebase-AppCheck'), isNull);
      expect(
        request.headers.keys.map((String key) => key.toLowerCase()).toList(),
        <String>['content-type'],
      );
    });

    test('app as its own provider', () async {
      final FirebaseApp app = testApp();
      app.authProvider = app;
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      expect((await functions.httpsCallable('f').call()).data, 'ok');
      expect(server.requests.single.header('Authorization'), isNull);
    });

    test('no-user exception: no Authorization header', () async {
      final FirebaseApp app = testApp();
      final FakeAuthProvider auth = FakeAuthProvider.throwing(
        const FirebaseNoSignedInUserException('signed out'),
      );
      installAuth(app, auth);
      app.appCheckProvider = FakeAppCheckProvider();
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      expect((await functions.httpsCallable('f').call()).data, 'ok');
      expect(auth.calls, <bool>[false]);
      expect(server.requests.single.header('Authorization'), isNull);
      expect(
        server.requests.single.header('X-Firebase-AppCheck'),
        fakeAppCheckToken,
      );
    });

    test('API-not-available exception: no Authorization header', () async {
      final FirebaseApp app = testApp();
      installAuth(
        app,
        FakeAuthProvider.throwing(const FirebaseApiNotAvailableException()),
      );
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      expect((await functions.httpsCallable('f').call()).data, 'ok');
      expect(server.requests.single.header('Authorization'), isNull);
    });

    test(
      'API-not-available from App Check: no header and no warning',
      () async {
        final FirebaseApp app = testApp();
        installAuth(app, FakeAuthProvider());
        app.appCheckProvider = FakeAppCheckProvider.throwing(
          const FirebaseApiNotAvailableException(),
        );
        final List<String> warnings = <String>[];
        final FakeServer server = _okServer();
        final FirebaseFunctions functions = _open(
          app,
          server,
          warnings: warnings,
        );
        expect((await functions.httpsCallable('f').call()).data, 'ok');
        expect(server.requests.single.header('X-Firebase-AppCheck'), isNull);
        expect(
          server.requests.single.header('Authorization'),
          'Bearer $fakeAuthToken',
        );
        expect(warnings, isEmpty);
      },
    );

    test('empty token', () async {
      final FirebaseApp app = testApp();
      final FakeAuthProvider auth = FakeAuthProvider('');
      installAuth(app, auth);
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      expect((await functions.httpsCallable('f').call()).data, 'ok');
      expect(auth.callCount, 1);
      expect(server.requests.single.header('Authorization'), isNull);
    });

    test('a token is sent as Bearer with the App Check token', () async {
      final FirebaseApp app = testApp();
      installAuth(app, FakeAuthProvider());
      app.appCheckProvider = FakeAppCheckProvider();
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      await functions.httpsCallable('f').call();
      final RecordedRequest request = server.requests.single;
      expect(request.header('Authorization'), 'Bearer $fakeAuthToken');
      expect(request.header('X-Firebase-AppCheck'), fakeAppCheckToken);
    });
  });

  group('§0.4 row 1, §5.8: Auth failures fail the call', () {
    test('provider error fails the call', () async {
      final FirebaseApp app = testApp();
      installAuth(app, FakeAuthProvider.throwing(const _ProviderBroke()));
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      final FirebaseFunctionsException error = await _failure(
        functions.httpsCallable('f').call(),
      );
      _expectClientError(
        error,
        code: 'unauthenticated',
        message: '$_providerFailedPrefix (_ProviderBroke).',
      );
      expect(server.requests, isEmpty);
    });

    test('a provider that throws synchronously fails the call too', () async {
      final FirebaseApp app = testApp();
      installAuth(
        app,
        FakeAuthProvider.answering((bool _) => throw const _ProviderBroke()),
      );
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      final FirebaseFunctionsException error = await _failure(
        functions.httpsCallable('f').call(),
      );
      _expectClientError(
        error,
        code: 'unauthenticated',
        message: '$_providerFailedPrefix (_ProviderBroke).',
      );
      expect(server.requests, isEmpty);
    });

    test('a stream fails the same way and sends nothing', () async {
      final FirebaseApp app = testApp();
      installAuth(app, FakeAuthProvider.throwing(const _ProviderBroke()));
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      final List<Object> errors = <Object>[];
      await for (final CallableStreamEvent _
          in functions.httpsCallable('f').stream().handleError(errors.add)) {
        fail('no event expected');
      }
      _expectClientError(
        errors.single as FirebaseFunctionsException,
        code: 'unauthenticated',
        message: '$_providerFailedPrefix (_ProviderBroke).',
      );
      expect(server.requests, isEmpty);
    });

    test('an Auth token of 8193 characters → failed-precondition', () async {
      final FirebaseApp app = testApp();
      installAuth(app, FakeAuthProvider('a' * 8193));
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      final FirebaseFunctionsException error = await _failure(
        functions.httpsCallable('f').call(),
      );
      _expectClientError(
        error,
        code: 'failed-precondition',
        message: 'The ID token is longer than 8192 characters.',
      );
      expect(server.requests, isEmpty);
    });

    test('an Auth token of 8192 characters is sent', () async {
      final FirebaseApp app = testApp();
      installAuth(app, FakeAuthProvider('a' * 8192));
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      await functions.httpsCallable('f').call();
      expect(
        server.requests.single.header('Authorization'),
        'Bearer ${'a' * 8192}',
      );
    });

    test('CR/LF auth token fails the call', () async {
      for (final String token in <String>[
        'FAKE-AUTH\r\nX-Injected: 1',
        'FAKE-AUTH\nX-Injected: 1',
        'FAKE-AUTH\u0000',
        'FAKE AUTH',
      ]) {
        final FirebaseApp app = testApp();
        installAuth(app, FakeAuthProvider(token));
        final FakeServer server = _okServer();
        final FirebaseFunctions functions = _open(app, server);
        final FirebaseFunctionsException error = await _failure(
          functions.httpsCallable('f').call(),
        );
        _expectClientError(
          error,
          code: 'unauthenticated',
          message: '$_providerFailedPrefix.',
        );
        expect(server.requests, isEmpty, reason: token);
      }
    });

    test('CR/LF App Check token not sent', () async {
      final FirebaseApp app = testApp();
      installAuth(app, FakeAuthProvider());
      app.appCheckProvider = FakeAppCheckProvider('FAKE-AC\r\nX-Injected: 1');
      final List<String> warnings = <String>[];
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(
        app,
        server,
        warnings: warnings,
      );
      expect((await functions.httpsCallable('f').call()).data, 'ok');
      final RecordedRequest request = server.requests.single;
      expect(request.header('X-Firebase-AppCheck'), isNull);
      expect(request.header('Authorization'), 'Bearer $fakeAuthToken');
      for (final MapEntry<String, String> header in request.headers.entries) {
        expect(header.value, isNot(matches(RegExp(r'[\r\n\x00]'))));
        expect(header.key, isNot(matches(RegExp(r'[\r\n\x00]'))));
      }
      expect(warnings, <String>[
        'App Check: FakeAppCheckProvider gave no usable token; $_sentWithout',
      ]);
    });

    test('every token failure has cause null', () async {
      for (final FakeAuthProvider auth in <FakeAuthProvider>[
        FakeAuthProvider.throwing(const _ProviderBroke()),
        FakeAuthProvider.throwing(StateError('provider state')),
        FakeAuthProvider('a' * 8193),
        FakeAuthProvider('bad token'),
      ]) {
        final FirebaseApp app = testApp();
        installAuth(app, auth);
        final FirebaseFunctions functions = _open(app, _okServer());
        final FirebaseFunctionsException error = await _failure(
          functions.httpsCallable('f').call(),
        );
        expect(error.httpStatus, isNull, reason: error.message);
      }
    });
  });

  group('§5.9: the token wait and the call timeout', () {
    test('a call with a 2 s timeout whose Auth provider never answers → '
        'deadline-exceeded at 2 s and no request sent', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider()..holdCalls();
        installAuth(app, auth);
        final FakeServer server = _okServer();
        final FirebaseFunctions functions = _functions(
          app,
          server,
          elapsed: () => async.elapsed,
        );
        final Probe<HttpsCallableResult> probe = Probe<HttpsCallableResult>(
          functions
              .httpsCallable(
                'f',
                options: const HttpsCallableOptions(
                  timeout: Duration(seconds: 2),
                ),
              )
              .call(),
        );
        async.elapse(const Duration(milliseconds: 1999));
        expect(probe.isDone, isFalse);
        expect(auth.callCount, 1);
        async.elapse(const Duration(milliseconds: 1));
        _expectClientError(
          _probeFailure(probe),
          code: 'deadline-exceeded',
          message: 'The call did not finish within 2 s.',
        );
        // A late token is ignored: still nothing is sent.
        auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
        async.elapse(const Duration(seconds: 30));
        expect(server.requests, isEmpty);
        _endAndCheckTimers(async, functions, app);
      });
    });

    test('a call with a 5 s timeout is accepted', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider()..holdCalls();
        installAuth(app, auth);
        final FakeServer server = _okServer();
        final FirebaseFunctions functions = _functions(
          app,
          server,
          elapsed: () => async.elapsed,
        );
        final HttpsCallable callable = functions.httpsCallable(
          'f',
          options: const HttpsCallableOptions(timeout: Duration(seconds: 5)),
        );
        expect(callable.timeout, const Duration(seconds: 5));
        final Probe<HttpsCallableResult> probe = Probe<HttpsCallableResult>(
          callable.call(),
        );
        async.elapse(const Duration(seconds: 4));
        auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
        async.elapse(Duration.zero);
        expect(probe.value.data, 'ok');
        expect(
          server.requests.single.header('Authorization'),
          'Bearer $fakeAuthToken',
        );
        _endAndCheckTimers(async, functions, app);
      });
    });

    test('slow provider is unavailable', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        final FakeAuthProvider auth = FakeAuthProvider()..holdCalls();
        installAuth(app, auth);
        final FakeServer server = _okServer();
        final FirebaseFunctions functions = _functions(
          app,
          server,
          elapsed: () => async.elapsed,
        );
        expect(functions.timeout, const Duration(seconds: 70));
        final Probe<HttpsCallableResult> probe = Probe<HttpsCallableResult>(
          functions.httpsCallable('f').call(),
        );
        async.elapse(const Duration(milliseconds: 9999));
        expect(probe.isDone, isFalse);
        async.elapse(const Duration(milliseconds: 1));
        _expectClientError(
          _probeFailure(probe),
          code: 'unavailable',
          message: 'The auth token provider did not answer within 10 s.',
        );
        expect(server.requests, isEmpty);

        // The stuck provider is not asked again during its pause: the next call fails at once.
        final Probe<HttpsCallableResult> next = Probe<HttpsCallableResult>(
          functions.httpsCallable('f').call(),
        );
        async.elapse(Duration.zero);
        expect(_probeFailure(next).code, 'unavailable');
        expect(auth.callCount, 1);
        expect(server.requests, isEmpty);
        _endAndCheckTimers(async, functions, app);
      });
    });

    test(
      'a silent Auth provider at exactly a 10 s call timeout → unavailable',
      () {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = newTestApp();
          final FakeAuthProvider auth = FakeAuthProvider()..holdCalls();
          installAuth(app, auth);
          final FakeServer server = _okServer();
          final FirebaseFunctions functions = _functions(
            app,
            server,
            elapsed: () => async.elapsed,
          );
          final Probe<HttpsCallableResult> probe = Probe<HttpsCallableResult>(
            functions
                .httpsCallable(
                  'f',
                  options: const HttpsCallableOptions(
                    timeout: Duration(seconds: 10),
                  ),
                )
                .call(),
          );
          async.elapse(const Duration(milliseconds: 9999));
          expect(probe.isDone, isFalse);
          async.elapse(const Duration(milliseconds: 1));
          _expectClientError(
            _probeFailure(probe),
            code: 'unavailable',
            message: 'The auth token provider did not answer within 10 s.',
          );
          expect(server.requests, isEmpty);
          _endAndCheckTimers(async, functions, app);
        });
      },
    );

    test('App Check silence → no header after 10 s; the call goes on', () {
      fakeAsync((FakeAsync async) {
        final FirebaseApp app = newTestApp();
        installAuth(app, FakeAuthProvider());
        final FakeAppCheckProvider appCheck = FakeAppCheckProvider()
          ..holdCalls();
        app.appCheckProvider = appCheck;
        final List<String> warnings = <String>[];
        final FakeServer server = _okServer();
        final FirebaseFunctions functions = _functions(
          app,
          server,
          warnings: warnings,
          elapsed: () => async.elapsed,
        );
        final Probe<HttpsCallableResult> probe = Probe<HttpsCallableResult>(
          functions.httpsCallable('f').call(),
        );
        async.elapse(const Duration(milliseconds: 9999));
        expect(server.requests, isEmpty);
        async.elapse(const Duration(milliseconds: 1));
        expect(probe.value.data, 'ok');
        final RecordedRequest request = server.requests.single;
        expect(request.header('X-Firebase-AppCheck'), isNull);
        expect(request.header('Authorization'), 'Bearer $fakeAuthToken');
        expect(warnings, <String>[
          'App Check: FakeAppCheckProvider did not answer in 10 s; $_sentWithout',
        ]);
        _endAndCheckTimers(async, functions, app);
      });
    });
  });

  group('§0.4 row 1: App Check never fails a call', () {
    test('placeholder sent', () async {
      final FirebaseApp app = testApp();
      installAuth(app, FakeAuthProvider());
      app.appCheckProvider = FakeAppCheckProvider.placeholder();
      final List<String> warnings = <String>[];
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(
        app,
        server,
        warnings: warnings,
      );
      await functions.httpsCallable('f').call();
      await functions.httpsCallable('f').call();
      for (final RecordedRequest request in server.requests) {
        expect(
          request.header('X-Firebase-AppCheck'),
          AppCheckTokenResult.placeholderToken,
        );
        expect(request.header('Authorization'), 'Bearer $fakeAuthToken');
      }
      expect(server.requests, hasLength(2));
      expect(warnings, <String>[
        'App Check: FakeAppCheckProvider reported String together with a token; '
            'that token was sent.',
      ]);
    });

    test('App Check throw → no header', () async {
      final FirebaseApp app = testApp();
      installAuth(app, FakeAuthProvider());
      app.appCheckProvider = FakeAppCheckProvider.throwing(
        const _ProviderBroke(),
      );
      final List<String> warnings = <String>[];
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(
        app,
        server,
        warnings: warnings,
      );
      expect((await functions.httpsCallable('f').call()).data, 'ok');
      expect(server.requests.single.header('X-Firebase-AppCheck'), isNull);
      expect(
        server.requests.single.header('Authorization'),
        'Bearer $fakeAuthToken',
      );
      expect(warnings, <String>[
        'App Check: FakeAppCheckProvider threw _ProviderBroke; $_sentWithout',
      ]);
    });

    test('limited-use with a LimitedUseAppCheckTokenProvider: '
        'getLimitedUseToken called, getToken not', () async {
      final FirebaseApp app = testApp();
      final FakeLimitedUseProvider appCheck = FakeLimitedUseProvider();
      app.appCheckProvider = appCheck;
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      final HttpsCallable callable = functions.httpsCallable(
        'f',
        options: const HttpsCallableOptions(limitedUseAppCheckTokens: true),
      );
      await callable.call();
      await callable.call();
      expect(appCheck.limitedCalls, 2);
      expect(appCheck.callCount, 0);
      for (final RecordedRequest request in server.requests) {
        expect(request.header('X-Firebase-AppCheck'), fakeLimitedUseToken);
      }
    });

    test('without the option the session token is used', () async {
      final FirebaseApp app = testApp();
      final FakeLimitedUseProvider appCheck = FakeLimitedUseProvider();
      app.appCheckProvider = appCheck;
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      await functions.httpsCallable('f').call();
      expect(appCheck.limitedCalls, 0);
      expect(appCheck.calls, <bool>[false]);
      expect(
        server.requests.single.header('X-Firebase-AppCheck'),
        fakeAppCheckToken,
      );
    });

    test(
      'limited-use with a provider that does not implement it → no header',
      () async {
        final FirebaseApp app = testApp();
        final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
        app.appCheckProvider = appCheck;
        final List<String> warnings = <String>[];
        final FakeServer server = _okServer();
        final FirebaseFunctions functions = _open(
          app,
          server,
          warnings: warnings,
        );
        await functions
            .httpsCallable(
              'f',
              options: const HttpsCallableOptions(
                limitedUseAppCheckTokens: true,
              ),
            )
            .call();
        expect(appCheck.callCount, 0);
        expect(server.requests.single.header('X-Firebase-AppCheck'), isNull);
        expect(warnings, <String>[
          'App Check: FakeAppCheckProvider cannot mint limited-use tokens; '
              '$_sentWithout',
        ]);
      },
    );
  });

  test(
    'a provider set on the app after construction is used at the next call (E9)',
    () async {
      final FirebaseApp app = testApp();
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      final HttpsCallable callable = functions.httpsCallable('f');
      await callable.call();
      expect(server.requests.last.header('Authorization'), isNull);
      expect(server.requests.last.header('X-Firebase-AppCheck'), isNull);

      installAuth(app, FakeAuthProvider());
      app.appCheckProvider = FakeAppCheckProvider();
      await callable.call();
      expect(
        server.requests.last.header('Authorization'),
        'Bearer $fakeAuthToken',
      );
      expect(
        server.requests.last.header('X-Firebase-AppCheck'),
        fakeAppCheckToken,
      );

      installAuth(app, FakeAuthProvider('FAKE-AUTH-TOKEN-2'));
      app.appCheckProvider = null;
      await callable.call();
      expect(
        server.requests.last.header('Authorization'),
        'Bearer FAKE-AUTH-TOKEN-2',
      );
      expect(server.requests.last.header('X-Firebase-AppCheck'), isNull);
    },
  );

  group('§5.4 rule 6: bare 401 forces an Auth refresh on the next call', () {
    for (final (String label, ScriptedAnswer Function() bare)
        in <(String, ScriptedAnswer Function())>[
          (
            'HTML body',
            () => ScriptedAnswer.text(
              '<html><body>401 Unauthorized</body></html>',
              status: 401,
              headers: htmlHeaders,
            ),
          ),
          ('empty body', () => ScriptedAnswer.text('', status: 401)),
          (
            'JSON without an error object',
            () => ScriptedAnswer.json(<String, Object?>{
              'message': 'no',
            }, status: 401),
          ),
        ]) {
      test('bare 401 forces an Auth refresh on the next call ($label)', () {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = newTestApp();
          final FakeAuthProvider auth = FakeAuthProvider();
          installAuth(app, auth);
          final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
          app.appCheckProvider = appCheck;
          final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
            bare(),
            ScriptedAnswer.result(2),
            bare(),
            ScriptedAnswer.result(4),
            ScriptedAnswer.result(5),
          ]);
          final FirebaseFunctions functions = _functions(
            app,
            server,
            elapsed: () => async.elapsed,
          );
          final HttpsCallable callable = functions.httpsCallable('f');

          final Probe<HttpsCallableResult> first = Probe<HttpsCallableResult>(
            callable.call(),
          );
          async.elapse(Duration.zero);
          final FirebaseFunctionsException error = _probeFailure(first);
          expect(error.code, 'unauthenticated');
          expect(error.httpStatus, 401);
          expect(auth.calls, <bool>[false]);
          // The failed call is not resent.
          async.elapse(const Duration(seconds: 1));
          expect(server.requests, hasLength(1));

          final Probe<HttpsCallableResult> second = Probe<HttpsCallableResult>(
            callable.call(),
          );
          async.elapse(Duration.zero);
          expect(second.value.data, 2);
          expect(auth.calls, <bool>[false, true]);

          // Within 60 s of the forced refresh (made at 1 s) only once, even after another bare
          // 401.
          final Probe<HttpsCallableResult> third = Probe<HttpsCallableResult>(
            callable.call(),
          );
          async.elapse(Duration.zero);
          expect(_probeFailure(third).httpStatus, 401);
          async.elapse(const Duration(seconds: 59));
          final Probe<HttpsCallableResult> fourth = Probe<HttpsCallableResult>(
            callable.call(),
          );
          async.elapse(Duration.zero);
          expect(fourth.value.data, 4);
          expect(auth.calls, <bool>[false, true, false, false]);

          // 60 s after the forced refresh the debt is paid.
          async.elapse(const Duration(seconds: 1));
          final Probe<HttpsCallableResult> fifth = Probe<HttpsCallableResult>(
            callable.call(),
          );
          async.elapse(Duration.zero);
          expect(fifth.value.data, 5);
          expect(auth.calls, <bool>[false, true, false, false, true]);

          expect(server.requests, hasLength(5));
          // getToken(forceRefresh: true) of App Check is never called.
          expect(appCheck.calls, <bool>[false, false, false, false, false]);
          _endAndCheckTimers(async, functions, app);
        });
      });
    }

    test('a bare 401 to a stream forces the refresh too', () async {
      final FirebaseApp app = testApp();
      final FakeAuthProvider auth = FakeAuthProvider();
      installAuth(app, auth);
      final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
      app.appCheckProvider = appCheck;
      final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
        ScriptedAnswer.text(
          '<html>401</html>',
          status: 401,
          headers: htmlHeaders,
        ),
        ScriptedAnswer.result(1),
      ]);
      final FirebaseFunctions functions = _open(app, server);
      final List<Object> errors = <Object>[];
      await functions
          .httpsCallable('f')
          .stream()
          .handleError(errors.add)
          .drain<void>();
      expect((errors.single as FirebaseFunctionsException).httpStatus, 401);
      await functions.httpsCallable('f').call();
      expect(auth.calls, <bool>[false, true]);
      expect(appCheck.calls, <bool>[false, false]);
    });

    test('401 envelope does not', () async {
      final FirebaseApp app = testApp();
      final FakeAuthProvider auth = FakeAuthProvider();
      installAuth(app, auth);
      final FakeAppCheckProvider appCheck = FakeAppCheckProvider();
      app.appCheckProvider = appCheck;
      final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
        ScriptedAnswer.envelope(
          401,
          errorStatus: 'UNAUTHENTICATED',
          message: 'Unauthenticated',
        ),
        ScriptedAnswer.json(<Object?>[
          <String, Object?>{
            'error': errorEnvelopeBody('UNAUTHENTICATED', 'Unauthenticated'),
          },
        ], status: 401),
        ScriptedAnswer.sse(
          sseError(status: 'UNAUTHENTICATED', message: 'Unauthenticated'),
        ),
        ScriptedAnswer.result(4),
      ]);
      final FirebaseFunctions functions = _open(app, server);
      final HttpsCallable callable = functions.httpsCallable('f');

      final FirebaseFunctionsException envelope = await _failure(
        callable.call(),
      );
      expect(envelope.code, 'unauthenticated');
      expect(envelope.message, 'Unauthenticated');
      expect(envelope.httpStatus, 401);

      final FirebaseFunctionsException listForm = await _failure(
        callable.call(),
      );
      expect(listForm.code, 'unauthenticated');
      expect(listForm.httpStatus, 401);

      final List<Object> errors = <Object>[];
      await callable.stream().handleError(errors.add).drain<void>();
      final FirebaseFunctionsException frame =
          errors.single as FirebaseFunctionsException;
      expect(frame.code, 'unauthenticated');
      expect(frame.httpStatus, 200);

      await callable.call();
      expect(auth.calls, <bool>[false, false, false, false]);
      expect(appCheck.calls, <bool>[false, false, false, false]);
    });

    test('a 401 envelope too deep to decode is not a bare 401', () async {
      // Both bodies are 516 levels deep, one past the body scan's 515 (512 for the value plus
      // three for the deepest envelope): JSON a callable server sent, not a transport's 401.
      String nested(int depth) => '${'[' * depth}1${']' * depth}';
      for (final String body in <String>[
        '[{"error":{"status":"UNAUTHENTICATED","message":"m","details":${nested(513)}}}]',
        '{"error":{"status":"UNAUTHENTICATED","message":"m","details":${nested(514)}}}',
      ]) {
        final FirebaseApp app = testApp();
        final FakeAuthProvider auth = FakeAuthProvider();
        installAuth(app, auth);
        final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
          ScriptedAnswer.text(body, status: 401, headers: jsonHeaders),
          ScriptedAnswer.result(2),
        ]);
        final FirebaseFunctions functions = _open(app, server);
        final FirebaseFunctionsException error = await _failure(
          functions.httpsCallable('f').call(),
        );
        expect(error.code, 'internal', reason: body);
        expect(
          error.message,
          'Response is nested more than 512 levels deep.',
          reason: body,
        );
        expect(error.httpStatus, 401, reason: body);
        // The failed call is not resent.
        expect(server.requests, hasLength(1), reason: body);

        // The next call does not force an Auth refresh.
        expect((await functions.httpsCallable('f').call()).data, 2);
        expect(auth.calls, <bool>[false, false], reason: body);
        expect(server.requests, hasLength(2), reason: body);
      }
    });

    test('a bare 401 with no Auth token sent → no forced refresh', () async {
      final FirebaseApp app = testApp();
      final FakeAuthProvider auth = FakeAuthProvider('');
      installAuth(app, auth);
      final FakeServer server = FakeServer.answering(<ScriptedAnswer>[
        ScriptedAnswer.text('', status: 401),
        ScriptedAnswer.result(2),
      ]);
      final FirebaseFunctions functions = _open(app, server);
      final FirebaseFunctionsException error = await _failure(
        functions.httpsCallable('f').call(),
      );
      expect(error.httpStatus, 401);
      expect(server.requests.first.header('Authorization'), isNull);
      await functions.httpsCallable('f').call();
      expect(auth.calls, <bool>[false, false]);
    });
  });

  group('§5.2 rule 5: originChosenByApplication', () {
    test('httpsCallableFromUrl passes originChosenByApplication: true', () async {
      final FirebaseApp app = testApp();
      installAuth(app, FakeAuthProvider());
      app.appCheckProvider = FakeAppCheckProvider();
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      // An origin the instance did not declare: only the application's own choice allows it.
      final Uri url = Uri.parse('https://callable.example.test/run');
      expect((await functions.httpsCallableFromUrl(url).call()).data, 'ok');
      final RecordedRequest request = server.requests.single;
      expect(request.url, url);
      expect(request.header('Authorization'), 'Bearer $fakeAuthToken');
      expect(request.header('X-Firebase-AppCheck'), fakeAppCheckToken);
    });

    test('a callable made without that flag for an undeclared origin is '
        'refused: failed-precondition and nothing sent', () async {
      final FirebaseApp app = testApp();
      final FakeAuthProvider auth = FakeAuthProvider();
      installAuth(app, auth);
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(app, server);
      final HttpsCallable callable = newCallable(
        callEngineOf(functions),
        url: Uri.parse('https://callable.example.test/run'),
        options: const HttpsCallableOptions(),
        timeout: const Duration(seconds: 70),
        originChosenByApplication: false,
      );
      final FirebaseFunctionsException error = await _failure(callable.call());
      _expectClientError(
        error,
        code: 'failed-precondition',
        message: 'Tokens may not be sent to this URL.',
      );
      expect(server.requests, isEmpty);
      expect(auth.callCount, 0);
    });

    test('httpsCallable never needs it: production and custom domain carry '
        'tokens to their declared origins', () async {
      final FirebaseApp app = testApp();
      installAuth(app, FakeAuthProvider());
      final FakeServer server = _okServer();
      await _open(app, server).httpsCallable('f').call();
      await _open(
        app,
        server,
        customDomain: Uri.parse('https://example.test/api/'),
      ).httpsCallable('f').call();
      expect(server.requests.map((RecordedRequest r) => r.url).toList(), <Uri>[
        productionUrlOfF,
        Uri.parse('https://example.test/api/f'),
      ]);
      for (final RecordedRequest request in server.requests) {
        expect(request.header('Authorization'), 'Bearer $fakeAuthToken');
      }
    });
  });

  group('§0.4 row 5: warnings once each, with S\'s texts', () {
    test('the non-loopback emulator warning once', () async {
      final FirebaseApp app = testApp();
      installAuth(app, FakeAuthProvider());
      final List<String> warnings = <String>[];
      final FakeServer server = _okServer();
      final FirebaseFunctions functions = _open(
        app,
        server,
        warnings: warnings,
        emulatorHost: '10.0.0.5:5001',
      );
      await functions.httpsCallable('f').call();
      await functions.httpsCallable('g').call();
      expect(warnings, <String>[_remoteEmulatorWarning]);
      expect(
        server.requests.first.url,
        Uri.parse('http://10.0.0.5:5001/demo-functions/us-central1/f'),
      );
      expect(
        server.requests.first.header('Authorization'),
        'Bearer $fakeAuthToken',
      );
    });

    test('no emulator warning for a loopback emulator', () async {
      final FirebaseApp app = testApp();
      installAuth(app, FakeAuthProvider());
      final List<String> warnings = <String>[];
      final FakeServer server = _okServer();
      await _open(
        app,
        server,
        warnings: warnings,
        emulatorHost: '127.0.0.1:5001',
      ).httpsCallable('f').call();
      expect(warnings, isEmpty);
      expect(
        server.requests.single.header('Authorization'),
        'Bearer $fakeAuthToken',
      );
    });

    test('no emulator warning when no token is sent', () async {
      final List<String> warnings = <String>[];
      final FakeServer server = _okServer();
      await _open(
        testApp(),
        server,
        warnings: warnings,
        emulatorHost: '10.0.0.5:5001',
      ).httpsCallable('f').call();
      expect(warnings, isEmpty);
    });

    test('the sentPlaceholder warning once', () async {
      final FirebaseApp app = testApp();
      app.appCheckProvider = FakeAppCheckProvider.placeholder(
        const _ProviderBroke(),
      );
      final List<String> warnings = <String>[];
      final FirebaseFunctions functions = _open(
        app,
        _okServer(),
        warnings: warnings,
      );
      for (int i = 0; i < 3; i++) {
        await functions.httpsCallable('f').call();
      }
      expect(warnings, <String>[
        'App Check: FakeAppCheckProvider reported _ProviderBroke together with a token; '
            'that token was sent.',
      ]);
    });

    test('the default sink is not print: nothing reaches stdout', () async {
      final FirebaseApp app = testApp();
      app.appCheckProvider = FakeAppCheckProvider.placeholder();
      final List<String> printed = <String>[];
      await runZoned(
        () async {
          final FirebaseFunctions functions = FirebaseFunctions.test(
            app,
            httpClient: _okServer(),
          );
          await functions.httpsCallable('f').call();
          await functions.close();
        },
        zoneSpecification: ZoneSpecification(
          print: (Zone self, ZoneDelegate parent, Zone zone, String line) =>
              printed.add(line),
        ),
      );
      expect(printed, isEmpty);
    });
  });

  group('§5.9, rulings: aborts that land as the tokens arrive', () {
    // The abort lands after the token arrived, on the last two hops before the request would
    // reach the server (measured by TokenArrival.sendHop), so only the checks made after the token
    // wait can stop the send.
    for (final bool stream in <bool>[false, true]) {
      final String kind = stream ? 'stream' : 'call';

      test(
        'a cancel that lands as the tokens arrive → nothing sent ($kind)',
        () {
          final int sendHop = TokenArrival.sendHop(stream: stream);
          expect(sendHop, greaterThanOrEqualTo(2));
          for (final int hop in <int>[sendHop - 1, sendHop - 2]) {
            fakeAsync((FakeAsync async) {
              final TokenArrival arrival = TokenArrival(async, stream: stream);
              arrival.answerToken();
              afterHops(hop, () {
                expect(arrival.server.requests, isEmpty, reason: 'hop: $hop');
                arrival.abort();
              });
              async.elapse(Duration.zero);
              if (stream) {
                // A cancelled subscription receives nothing more.
                expect(arrival.recorder!.errors, isEmpty, reason: 'hop: $hop');
                expect(arrival.recorder!.events, isEmpty, reason: 'hop: $hop');
              } else {
                _expectClientError(
                  arrival.error as FirebaseFunctionsException,
                  code: 'cancelled',
                  message: 'The call was cancelled.',
                );
              }
              async.elapse(const Duration(seconds: 1));
              expect(arrival.server.requests, isEmpty, reason: 'hop: $hop');
              _endAndCheckTimers(async, arrival.functions, arrival.app);
            });
          }
        },
      );

      test(
        'close() that lands as the tokens arrive → nothing sent ($kind)',
        () {
          final int sendHop = TokenArrival.sendHop(stream: stream);
          expect(sendHop, greaterThanOrEqualTo(2));
          for (final int hop in <int>[sendHop - 1, sendHop - 2]) {
            fakeAsync((FakeAsync async) {
              final TokenArrival arrival = TokenArrival(async, stream: stream);
              Probe<void>? closed;
              arrival.answerToken();
              afterHops(hop, () {
                expect(arrival.server.requests, isEmpty, reason: 'hop: $hop');
                closed = Probe<void>(arrival.functions.close());
              });
              async.elapse(Duration.zero);
              _expectClientError(
                arrival.error as FirebaseFunctionsException,
                code: 'cancelled',
                message: 'This FirebaseFunctions was closed.',
              );
              if (stream) {
                expect(arrival.recorder!.events, isEmpty);
                expect(arrival.recorder!.done, isTrue);
              }
              expect(closed!.isDone, isTrue, reason: 'hop: $hop');
              async.elapse(const Duration(seconds: 1));
              expect(arrival.server.requests, isEmpty, reason: 'hop: $hop');
              _endAndCheckTimers(async, arrival.functions, arrival.app);
            });
          }
        },
      );
    }

    test(
      'an app deleted mid-call → cancelled "This FirebaseFunctions was closed."',
      () {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = newTestApp();
          final FakeAuthProvider auth = FakeAuthProvider()..holdCalls();
          installAuth(app, auth);
          final FakeServer server = _okServer();
          final FirebaseFunctions functions = _functions(
            app,
            server,
            elapsed: () => async.elapsed,
          );
          final HttpsCallable callable = functions.httpsCallable('f');
          final Probe<HttpsCallableResult> probe = Probe<HttpsCallableResult>(
            callable.call(),
          );
          async.elapse(Duration.zero);
          unawaited(app.delete());
          async.elapse(Duration.zero);
          _expectClientError(
            _probeFailure(probe),
            code: 'cancelled',
            message: 'This FirebaseFunctions was closed.',
          );
          auth.waiting.single.complete(GetTokenResult(fakeAuthToken));
          async.elapse(const Duration(seconds: 1));
          expect(server.requests, isEmpty);
          expect(() => callable.call(), throwsStateError);
          expect(() => functions.httpsCallable('f'), throwsStateError);
          expect(
            async.pendingTimers,
            isEmpty,
            reason: '${async.pendingTimers}',
          );
        });
      },
    );
  });
}
