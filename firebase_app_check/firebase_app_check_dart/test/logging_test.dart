// The log lines of 5.9: L1 with a debug provider only, nothing printed without a logger, L2 for a
// token of this instance's own exchange, the L3 and L4 texts, and a logger that throws changing
// nothing (every line goes through safeLog).
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_check_dart/src/app_check_token.dart';
import 'package:firebase_app_check_dart/src/token_record.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

String _l1(String app) =>
    'App Check debug provider in use for app $app. A debug token is a secret: '
    'do not ship it in a distributed build.';

String _l2(String app, int seconds) =>
    'App Check token received for app $app; next refresh in $seconds s.';

String _l3(String app, String detail, int seconds) =>
    'App Check token request failed for app $app: $detail; '
    'next attempt in $seconds s.';

String _l4(String app, int seconds) =>
    'App Check token requests for app $app are paused for $seconds s.';

String _l5(String app) =>
    'FirebaseAppCheck for app $app was closed; services that were created '
    'before this close now send no App Check token.';

/// What a call ended with, once it ended.
final class _Ended<T> {
  bool done = false;
  T? value;
  Object? error;
}

/// Ends [call] in fake time and returns how it ended.
_Ended<T> _end<T>(FakeAsync async, Future<T> call) {
  final _Ended<T> ended = _Ended<T>();
  unawaited(
    call.then<void>(
      (T v) {
        ended.value = v;
        ended.done = true;
      },
      onError: (Object e) {
        ended.error = e;
        ended.done = true;
      },
    ),
  );
  async.flushMicrotasks();
  expect(ended.done, isTrue, reason: 'the call did not end');
  return ended;
}

T _valueOf<T>(FakeAsync async, Future<T> call) {
  final _Ended<T> ended = _end(async, call);
  expect(ended.error, isNull);
  return ended.value as T;
}

String _codeOf(FakeAsync async, Future<Object?> call) {
  final _Ended<Object?> ended = _end(async, call);
  expect(ended.error, isA<FirebaseAppCheckException>());
  return (ended.error! as FirebaseAppCheckException).code;
}

/// The lines of [logger] whose message is [message].
int _count(RecordingLogger logger, String message) =>
    logger.messages.where((String line) => line == message).length;

void main() {
  test('firebaseAppCheckExceptionCodes is the exact list of 5.9, in order', () {
    expect(firebaseAppCheckExceptionCodes, <String>[
      'fetch-network-error',
      'fetch-timeout',
      'fetch-status-error',
      'fetch-parse-error',
      'throttled',
      'provider-error',
      'provider-timeout',
      'app-check-closed',
    ]);
  });

  group('L1', () {
    test('once with a logger and a debug provider', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        expect(rig.logger.lines, hasLength(1));
        expect(rig.logger.lines.single.level, AppCheckLogLevel.warning);
        expect(rig.logger.lines.single.message, _l1(rig.app.name));

        _valueOf(async, rig.appCheck.getToken());
        _valueOf(async, rig.appCheck.getToken());
        expect(_count(rig.logger, _l1(rig.app.name)), 1);
        rig.tearDownInFake(async);
      });
    });

    test('nothing with a custom provider', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.custom(
          fakeTime: async,
          useStore: false,
          getToken: ({required bool limitedUse, required bool forceRefresh}) =>
              Completer<AppCheckToken>().future,
        );
        expect(rig.logger.lines, isEmpty);
        rig.tearDownInFake(async);
      });
    });
  });

  test('with no logger nothing is printed', () {
    final List<String> printed = <String>[];
    runZoned(
      () {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = FirebaseApp.withOptions(
            fakeOptions(),
            name: uniqueAppName(),
          );
          final FakeClocks clocks = FakeClocks.following(async);
          // A store that holds a refused record (L7) and fails its removal and writes (L6).
          final ScriptedStore store = ScriptedStore()
            ..failures[StoreOp.update] = Exception('fake store failure')
            ..failures[StoreOp.write] = StateError('fake store failure');
          store.values[recordKey(app)] = 'not a record';
          final ScriptedClient client = ScriptedClient(<ScriptStep>[
            ScriptStep.token(fakeAppCheckToken),
            ScriptStep.respond(503),
          ]);
          final FirebaseAppCheck appCheck = FirebaseAppCheck(
            app,
            provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
            store: store,
            httpClient: client,
            clock: clocks.wallNow,
            elapsed: clocks.elapsedNow,
            random: fixedRandom(0.5),
          );

          _valueOf(async, appCheck.getToken());
          async.elapse(const Duration(seconds: 31));
          expect(
            _codeOf(async, appCheck.getToken(forceRefresh: true)),
            'fetch-status-error',
          );
          expect(
            _codeOf(async, appCheck.getToken(forceRefresh: true)),
            'throttled',
          );
          unawaited(appCheck.close());
          async.flushMicrotasks();
          _valueOf(async, appCheck.tokenProvider.getToken(forceRefresh: false));
          expect(client.requests, hasLength(2));
          unawaited(app.delete());
          async.flushMicrotasks();
        });
      },
      zoneSpecification: ZoneSpecification(
        print: (Zone self, ZoneDelegate parent, Zone zone, String line) =>
            printed.add(line),
      ),
    );
    expect(printed, isEmpty);
  });

  group('L2', () {
    test('a one-hour token with the lead at zero: next refresh in 2100 s', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          random: fixedRandom(0),
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        _valueOf(async, rig.appCheck.getToken());

        expect(rig.logger.at(AppCheckLogLevel.debug), <String>[
          _l2(rig.app.name, 2100),
        ]);
        rig.tearDownInFake(async);
      });
    });

    test('none with auto-refresh off', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          autoRefresh: false,
          random: fixedRandom(0),
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        _valueOf(async, rig.appCheck.getToken());

        expect(rig.logger.at(AppCheckLogLevel.debug), isEmpty);
        rig.tearDownInFake(async);
      });
    });

    test('none for a loaded token', () {
      fakeAsync((FakeAsync async) {
        final ScriptedStore store = ScriptedStore();
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          store: store,
          random: fixedRandom(0),
        );
        store.values[recordKey(rig.app)] = encodeRecord(
          SessionToken(
            token: 'fake-app-check-token-stored',
            issuedWall: rig.clocks.wallNow().subtract(
              const Duration(minutes: 1),
            ),
            issuedMono: Duration.zero,
            ttl: const Duration(hours: 1),
          ),
        );

        expect(
          _valueOf(async, rig.appCheck.getToken()).token,
          'fake-app-check-token-stored',
        );
        expect(rig.client.requests, isEmpty);
        expect(rig.logger.at(AppCheckLogLevel.debug), isEmpty);
        rig.tearDownInFake(async);
      });
    });

    test('none for a limited-use token', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        _valueOf(async, rig.appCheck.getLimitedUseToken());

        expect(rig.logger.at(AppCheckLogLevel.debug), isEmpty);
        rig.tearDownInFake(async);
      });
    });
  });

  group('L3', () {
    test('the texts, with and without the HTTP status and server status', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          script: <ScriptStep>[
            ScriptStep.respond(
              503,
              body:
                  '{"error":{"code":503,"status":"UNAVAILABLE",'
                  '"message":"fake server text"}}',
            ),
            ScriptStep.respond(503),
            ScriptStep.respond(200, body: 'not json'),
          ],
        );
        final String app = rig.app.name;

        expect(_codeOf(async, rig.appCheck.getToken()), 'fetch-status-error');
        async.elapse(const Duration(seconds: 1));
        expect(_codeOf(async, rig.appCheck.getToken()), 'fetch-status-error');
        async.elapse(const Duration(seconds: 2));
        expect(_codeOf(async, rig.appCheck.getToken()), 'fetch-parse-error');

        expect(rig.logger.at(AppCheckLogLevel.warning), <String>[
          _l1(app),
          _l3(app, 'fetch-status-error (HTTP 503, UNAVAILABLE)', 1),
          _l3(app, 'fetch-status-error (HTTP 503)', 2),
          _l3(app, 'fetch-parse-error', 4),
        ]);
        expect(rig.logger.text, isNot(contains('fake server text')));
        rig.tearDownInFake(async);
      });
    });

    test('the wait is rounded up to whole seconds', () {
      fakeAsync((FakeAsync async) {
        // With random 0 the first window is 0.5 s.
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          random: fixedRandom(0),
          script: <ScriptStep>[ScriptStep.respond(503)],
        );
        expect(_codeOf(async, rig.appCheck.getToken()), 'fetch-status-error');

        expect(
          rig.logger.messages.last,
          _l3(rig.app.name, 'fetch-status-error (HTTP 503)', 1),
        );
        rig.tearDownInFake(async);
      });
    });
  });

  group('L4', () {
    test('the text, once per window, on the first refused call', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          script: <ScriptStep>[
            ScriptStep.respond(503),
            ScriptStep.respond(503),
          ],
        );
        final String app = rig.app.name;

        expect(_codeOf(async, rig.appCheck.getToken()), 'fetch-status-error');
        expect(_codeOf(async, rig.appCheck.getToken()), 'throttled');
        expect(rig.logger.messages.last, _l4(app, 1));
        async.elapse(const Duration(milliseconds: 600));
        expect(_codeOf(async, rig.appCheck.getToken()), 'throttled');
        expect(_codeOf(async, rig.appCheck.getToken()), 'throttled');
        expect(_count(rig.logger, _l4(app, 1)), 1, reason: 'one per window');

        // A new window (the second failure: 2 s) logs again, once.
        async.elapse(const Duration(milliseconds: 400));
        expect(_codeOf(async, rig.appCheck.getToken()), 'fetch-status-error');
        expect(_codeOf(async, rig.appCheck.getToken()), 'throttled');
        expect(_codeOf(async, rig.appCheck.getToken()), 'throttled');
        expect(_count(rig.logger, _l4(app, 2)), 1);
        expect(
          rig.logger.messages.where((String m) => m.contains('are paused')),
          hasLength(2),
        );
        rig.tearDownInFake(async);
      });
    });

    test('the limited-use gate logs its own window', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          script: <ScriptStep>[
            ScriptStep.respond(503),
            ScriptStep.respond(503),
          ],
        );
        final String app = rig.app.name;

        expect(_codeOf(async, rig.appCheck.getToken()), 'fetch-status-error');
        expect(_codeOf(async, rig.appCheck.getToken()), 'throttled');
        expect(
          _codeOf(async, rig.appCheck.getLimitedUseToken()),
          'fetch-status-error',
        );
        expect(_codeOf(async, rig.appCheck.getLimitedUseToken()), 'throttled');
        expect(_codeOf(async, rig.appCheck.getLimitedUseToken()), 'throttled');

        expect(_count(rig.logger, _l4(app, 1)), 2, reason: 'one per gate');
        rig.tearDownInFake(async);
      });
    });
  });

  group('every logger call goes through safeLog', () {
    for (final Object thrown in <Object>[
      Exception('fake logger failure'),
      StateError('fake logger failure'),
    ]) {
      test('a logger that throws ${thrown.runtimeType} changes nothing', () {
        fakeAsync((FakeAsync async) {
          final FirebaseApp app = FirebaseApp.withOptions(
            fakeOptions(),
            name: uniqueAppName(),
          );
          final FakeClocks clocks = FakeClocks.following(async);
          final RecordingLogger logger = RecordingLogger()..throwing = thrown;
          final ScriptedStore store = ScriptedStore()
            ..failures[StoreOp.read] = Exception('fake store failure');
          final ScriptedClient client = ScriptedClient(<ScriptStep>[
            ScriptStep.token(fakeAppCheckToken),
            ScriptStep.respond(503),
            ScriptStep.respond(503),
          ]);

          final FirebaseAppCheck appCheck = FirebaseAppCheck(
            app,
            provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
            store: store,
            httpClient: client,
            logger: logger.log,
            clock: clocks.wallNow,
            elapsed: clocks.elapsedNow,
            random: fixedRandom(0.5),
          );
          expect(app.appCheckProvider, same(appCheck.tokenProvider));

          expect(_valueOf(async, appCheck.getToken()).token, fakeAppCheckToken);
          async.elapse(const Duration(seconds: 31));
          expect(
            _codeOf(async, appCheck.getToken(forceRefresh: true)),
            'fetch-status-error',
          );
          expect(
            _codeOf(async, appCheck.getToken(forceRefresh: true)),
            'throttled',
          );
          expect(
            _codeOf(async, appCheck.getLimitedUseToken()),
            'fetch-status-error',
          );
          expect(_codeOf(async, appCheck.getLimitedUseToken()), 'throttled');
          expect(
            _valueOf(
              async,
              appCheck.tokenProvider.getToken(forceRefresh: false),
            ).token,
            fakeAppCheckToken,
          );

          unawaited(appCheck.close());
          async.flushMicrotasks();
          final AppCheckTokenResult closed = _valueOf(
            async,
            appCheck.tokenProvider.getToken(forceRefresh: false),
          );
          expect(closed.token, isEmpty);
          expect(closed.error, isA<StateError>());

          final String name = app.name;
          expect(
            logger.messages,
            containsAll(<String>[
              _l1(name),
              _l2(name, 34 * 60),
              _l3(name, 'fetch-status-error (HTTP 503)', 1),
              _l4(name, 1),
              _l5(name),
              'App Check token store failed for app $name (read); '
                  'continuing in memory.',
            ]),
          );
          unawaited(app.delete());
          async.flushMicrotasks();
        });
      });
    }

    test('a throwing logger at L7 and at L6 (remove) changes nothing', () {
      fakeAsync((FakeAsync async) {
        final ScriptedStore store = ScriptedStore()
          ..failures[StoreOp.update] = Exception('fake store failure');
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          store: store,
          autoRefresh: false,
          script: <ScriptStep>[ScriptStep.token(fakeAppCheckToken)],
        );
        store.values[recordKey(rig.app)] = 'fake value that is not JSON';
        rig.logger.throwing = StateError('fake logger failure');

        expect(
          _valueOf(async, rig.appCheck.getToken()).token,
          fakeAppCheckToken,
        );
        final String name = rig.app.name;
        expect(
          rig.logger.messages,
          containsAll(<String>[
            'Stored App Check token for app $name ignored: not JSON.',
            'App Check token store failed for app $name (remove); '
                'continuing in memory.',
          ]),
        );
        expect(rig.client.requests, hasLength(1));
        expect(store.callsOf(StoreOp.write), hasLength(1));
        rig.tearDownInFake(async);
      });
    });

    test('a logger that returns a failing future changes nothing', () {
      fakeAsync((FakeAsync async) {
        int calls = 0;
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          script: <ScriptStep>[ScriptStep.respond(503)],
        );
        final FirebaseAppCheck asyncLogged = FirebaseAppCheck(
          rig.app,
          provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
          install: false,
          httpClient: rig.client,
          logger: (AppCheckLogLevel level, String message) async {
            calls++;
            throw StateError('fake logger failure');
          },
          clock: rig.clocks.wallNow,
          elapsed: rig.clocks.elapsedNow,
          random: fixedRandom(0.5),
        );

        expect(_codeOf(async, asyncLogged.getToken()), 'fetch-status-error');
        expect(_codeOf(async, asyncLogged.getToken()), 'throttled');
        async.elapse(const Duration(seconds: 1));
        // L1, L3 and L4; an error left unhandled would fail this test.
        expect(calls, 3);

        unawaited(asyncLogged.close());
        rig.tearDownInFake(async);
      });
    });
  });
}
