// The token manager through the public API (spec 5.5): the usable margin, one exchange for
// concurrent callers, the forced floor, the forced-join exception, the outcomes after a failure,
// token events, limited-use tokens, and no provider run after close().
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

const String _tokenA = 'fake-app-check-token-a';
const String _tokenB = 'fake-app-check-token-b';

/// The outcome of a future, readable synchronously once fake time has run it.
final class _Call<T> {
  _Call(Future<T> future) {
    future.then<void>(
      (T value) {
        _value = value;
        done = true;
      },
      onError: (Object error) {
        this.error = error;
        done = true;
      },
    );
  }

  bool done = false;
  T? _value;
  Object? error;

  T get value {
    if (!done || error != null) {
      throw StateError('Not a value: done $done, error $error');
    }
    return _value as T;
  }
}

/// Starts [future] and runs the microtasks, which is enough for every scripted answer.
_Call<T> _run<T>(FakeAsync async, Future<T> future) {
  final _Call<T> call = _Call<T>(future);
  async.flushMicrotasks();
  return call;
}

/// A 503 answer of the exchange endpoint.
ScriptStep _unavailable() => ScriptStep.respond(
  503,
  body: '{"error":{"code":503,"status":"UNAVAILABLE"}}',
);

Matcher _appCheckError(String code) => isA<FirebaseAppCheckException>().having(
  (FirebaseAppCheckException e) => e.code,
  'code',
  code,
);

/// One call of a custom provider's callback, answered when the test completes `answer`.
typedef _CustomCall = ({
  bool limitedUse,
  bool forceRefresh,
  Completer<AppCheckToken> answer,
});

AppCheckToken _customToken(FakeClocks clocks, String token) =>
    AppCheckToken(token: token, expireTime: clocks.wallNow().add(_hour));

const Duration _hour = Duration(hours: 1);

void main() {
  test('margin', () {
    const List<(String, Duration)> lifetimes = <(String, Duration)>[
      ('3600s', Duration(minutes: 55)),
      ('1800s', Duration(minutes: 25)),
      ('240s', Duration(minutes: 2)),
    ];
    for (final (String ttl, Duration usableFor) in lifetimes) {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          autoRefresh: false,
          script: <ScriptStep>[
            ScriptStep.token(_tokenA, ttl: ttl),
            ScriptStep.token(_tokenB, ttl: ttl),
          ],
        );

        final AppCheckToken first = _run(async, rig.appCheck.getToken()).value;
        expect(first.token, _tokenA, reason: ttl);

        async.elapse(usableFor - const Duration(milliseconds: 1));
        expect(
          _run(async, rig.appCheck.getToken()).value.token,
          _tokenA,
          reason: '$ttl: still usable 1 ms before $usableFor',
        );
        expect(rig.client.requests, hasLength(1), reason: ttl);

        async.elapse(const Duration(milliseconds: 1));
        expect(
          _run(async, rig.appCheck.getToken()).value.token,
          _tokenB,
          reason: '$ttl: not usable at $usableFor',
        );
        expect(rig.client.requests, hasLength(2), reason: ttl);

        rig.tearDownInFake(async);
      });
    }
  });

  test('one exchange for ten concurrent callers, a forced one among them', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[ScriptStep.token(_tokenA)],
      );

      final List<_Call<AppCheckToken>> calls = <_Call<AppCheckToken>>[
        for (int i = 0; i < 10; i++)
          _Call<AppCheckToken>(rig.appCheck.getToken(forceRefresh: i == 4)),
      ];
      async.flushMicrotasks();

      for (final _Call<AppCheckToken> call in calls) {
        expect(call.value.token, _tokenA);
      }
      expect(rig.client.requests, hasLength(1));
      expect(rig.client.unscripted, isEmpty);

      rig.tearDownInFake(async);
    });
  });

  test('forced floor', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[
          ScriptStep.token(_tokenA),
          ScriptStep.token(_tokenB),
        ],
      );
      expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);

      async.elapse(const Duration(seconds: 29));
      expect(
        _run(async, rig.appCheck.getToken(forceRefresh: true)).value.token,
        _tokenA,
      );
      expect(rig.client.requests, hasLength(1));

      async.elapse(const Duration(seconds: 2));
      expect(
        _run(async, rig.appCheck.getToken(forceRefresh: true)).value.token,
        _tokenB,
      );
      expect(rig.client.requests, hasLength(2));

      rig.tearDownInFake(async);
    });
  });

  test(
    'forced floor: an unexpired token that is not usable is not the answer',
    () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          autoRefresh: false,
          script: <ScriptStep>[
            ScriptStep.token(_tokenA),
            ScriptStep.token(_tokenB),
          ],
        );
        expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);

        // 15 s on the monotonic clock (inside the floor), 57 min on the wall clock (a machine
        // that slept): the token is unexpired but no longer usable.
        async.elapse(const Duration(seconds: 15));
        rig.clocks.advanceWall(const Duration(minutes: 57));

        final AppCheckTokenResult result = _run(
          async,
          rig.appCheck.tokenProvider.getToken(forceRefresh: true),
        ).value;
        expect(result.token, _tokenB);
        expect(result.error, isNull);
        expect(rig.client.requests, hasLength(2));

        rig.tearDownInFake(async);
      });
    },
  );

  test(
    'a forced call that joined an unforced exchange and got the same token exchanges once more',
    () {
      fakeAsync((FakeAsync async) {
        final List<_CustomCall> calls = <_CustomCall>[];
        Future<AppCheckToken> callback({
          required bool limitedUse,
          required bool forceRefresh,
        }) {
          final Completer<AppCheckToken> answer = Completer<AppCheckToken>();
          calls.add((
            limitedUse: limitedUse,
            forceRefresh: forceRefresh,
            answer: answer,
          ));
          return answer.future;
        }

        final AppCheckRig rig = AppCheckRig.custom(
          getToken: callback,
          fakeTime: async,
          useStore: false,
          autoRefresh: false,
        );
        final _Call<AppCheckToken> first = _run(async, rig.appCheck.getToken());
        calls[0].answer.complete(_customToken(rig.clocks, _tokenA));
        async.flushMicrotasks();
        expect(first.value.token, _tokenA);

        // A is in its last minutes: an unforced call exchanges, and a forced one joins it.
        async.elapse(const Duration(minutes: 56));
        final _Call<AppCheckToken> unforced = _run(
          async,
          rig.appCheck.getToken(),
        );
        final _Call<AppCheckToken> forced = _run(
          async,
          rig.appCheck.getToken(forceRefresh: true),
        );
        expect(calls, hasLength(2), reason: 'one exchange in flight');
        expect(calls[1].forceRefresh, isFalse);

        // The unforced callback was not told the token was rejected and returns A again.
        calls[1].answer.complete(_customToken(rig.clocks, _tokenA));
        async.flushMicrotasks();
        expect(unforced.value.token, _tokenA);
        expect(forced.done, isFalse);
        expect(calls, hasLength(3));
        expect(calls[2].limitedUse, isFalse);
        expect(calls[2].forceRefresh, isTrue);

        calls[2].answer.complete(_customToken(rig.clocks, _tokenB));
        async.flushMicrotasks();
        expect(forced.value.token, _tokenB);

        rig.tearDownInFake(async);
      });
    },
  );

  test(
    'a failed forced refresh with a usable token gives that token to a forced seam call with no '
    'error, and makes the public forced call throw',
    () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          autoRefresh: false,
          script: <ScriptStep>[
            ScriptStep.token(_tokenA),
            _unavailable(),
            _unavailable(),
          ],
        );
        expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);

        async.elapse(const Duration(seconds: 31));
        final AppCheckTokenResult result = _run(
          async,
          rig.appCheck.tokenProvider.getToken(forceRefresh: true),
        ).value;
        expect(result.token, _tokenA);
        expect(result.error, isNull);
        expect(rig.client.requests, hasLength(2));

        // Past the gate's 1 s window: the public forced call asked for a new token and did not
        // get one.
        async.elapse(const Duration(seconds: 2));
        final _Call<AppCheckToken> forced = _run(
          async,
          rig.appCheck.getToken(forceRefresh: true),
        );
        expect(forced.error, _appCheckError('fetch-status-error'));
        expect(rig.client.requests, hasLength(3));

        rig.tearDownInFake(async);
      });
    },
  );

  test(
    'a failed refresh with a token in its last 5 minutes: getToken() gives that token, '
    'getToken(forceRefresh: true) throws',
    () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          autoRefresh: false,
          script: <ScriptStep>[
            ScriptStep.token(_tokenA),
            _unavailable(),
            _unavailable(),
          ],
        );
        expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);

        async.elapse(const Duration(minutes: 56));
        expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
        expect(rig.client.requests, hasLength(2));

        async.elapse(const Duration(seconds: 2));
        final _Call<AppCheckToken> forced = _run(
          async,
          rig.appCheck.getToken(forceRefresh: true),
        );
        expect(forced.error, _appCheckError('fetch-status-error'));
        expect(rig.client.requests, hasLength(3));

        rig.tearDownInFake(async);
      });
    },
  );

  test('constructor sends nothing', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        script: <ScriptStep>[ScriptStep.token(_tokenA)],
      );

      async.elapse(const Duration(days: 1));

      expect(rig.client.requests, isEmpty);
      expect(rig.scriptedStore.calls, isEmpty);
      expect(rig.scriptedStore.hasChangeListener, isFalse);

      rig.tearDownInFake(async);
    });
  });

  test('no error events', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[_unavailable(), _unavailable()],
      );
      final List<Object> errors = <Object>[];
      final List<Object> events = <Object>[];
      rig.appCheck.onTokenChanged.listen(events.add, onError: errors.add);
      rig.appCheck.tokenProvider.onTokenChanged.listen(
        events.add,
        onError: errors.add,
      );

      expect(
        _run(async, rig.appCheck.getToken()).error,
        _appCheckError('fetch-status-error'),
      );
      expect(
        _run(async, rig.appCheck.getLimitedUseToken()).error,
        _appCheckError('fetch-status-error'),
      );
      final AppCheckTokenResult seam = _run(
        async,
        rig.appCheck.tokenProvider.getToken(forceRefresh: false),
      ).value;
      expect(seam.error, _appCheckError('throttled'));
      async.elapse(const Duration(seconds: 1));

      expect(errors, isEmpty);
      expect(events, isEmpty);

      rig.tearDownInFake(async);
    });
  });

  test('no replay', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[
          ScriptStep.token(_tokenA),
          ScriptStep.token(_tokenB),
        ],
      );
      final List<String> early = <String>[];
      rig.appCheck.onTokenChanged.listen(
        (AppCheckToken token) => early.add(token.token),
      );
      expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
      async.flushMicrotasks();

      final List<String> late = <String>[];
      final List<String> lateSeam = <String>[];
      rig.appCheck.onTokenChanged.listen(
        (AppCheckToken token) => late.add(token.token),
      );
      rig.appCheck.tokenProvider.onTokenChanged.listen(
        (AppCheckTokenResult result) => lateSeam.add(result.token),
      );
      async.elapse(const Duration(seconds: 1));
      expect(late, isEmpty);
      expect(lateSeam, isEmpty);

      async.elapse(const Duration(seconds: 30));
      expect(
        _run(async, rig.appCheck.getToken(forceRefresh: true)).value.token,
        _tokenB,
      );
      async.flushMicrotasks();
      expect(early, <String>[_tokenA, _tokenB]);
      expect(late, <String>[_tokenB]);
      expect(lateSeam, <String>[_tokenB]);

      rig.tearDownInFake(async);
    });
  });

  test(
    'a limited-use token is not cached, not announced, and two concurrent calls send two '
    'requests',
    () {
      fakeAsync((FakeAsync async) {
        const String limitedOne = 'fake-limited-use-token-1';
        const String limitedTwo = 'fake-limited-use-token-2';
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          autoRefresh: false,
          script: <ScriptStep>[
            ScriptStep.token(limitedOne),
            ScriptStep.token(limitedTwo),
            ScriptStep.token(_tokenA),
          ],
        );
        final List<String> events = <String>[];
        final List<String> seamEvents = <String>[];
        rig.appCheck.onTokenChanged.listen(
          (AppCheckToken token) => events.add(token.token),
        );
        rig.appCheck.tokenProvider.onTokenChanged.listen(
          (AppCheckTokenResult result) => seamEvents.add(result.token),
        );

        final _Call<AppCheckToken> one = _Call<AppCheckToken>(
          rig.appCheck.getLimitedUseToken(),
        );
        final _Call<AppCheckToken> two = _Call<AppCheckToken>(
          rig.appCheck.getLimitedUseToken(),
        );
        async.flushMicrotasks();

        expect(
          <String>{one.value.token, two.value.token},
          <String>{limitedOne, limitedTwo},
        );
        expect(rig.client.requests, hasLength(2));
        expect(rig.client.jsonOf(0)['limited_use'], isTrue);
        expect(rig.client.jsonOf(1)['limited_use'], isTrue);
        expect(events, isEmpty);
        expect(seamEvents, isEmpty);

        // Not cached: the session token needs its own exchange.
        expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
        expect(rig.client.requests, hasLength(3));
        expect(rig.client.jsonOf(2).containsKey('limited_use'), isFalse);
        async.flushMicrotasks();
        expect(events, <String>[_tokenA]);
        expect(seamEvents, <String>[_tokenA]);

        // Not stored either.
        final List<StoreCall> writes = rig.scriptedStore.callsOf(StoreOp.write);
        expect(writes, hasLength(1));
        expect(writes.single.value, contains(_tokenA));
        expect(writes.single.value, isNot(contains('limited-use')));

        rig.tearDownInFake(async);
      });
    },
  );

  group('no provider run after close()', () {
    test('calls after close() reach neither provider', () {
      fakeAsync((FakeAsync async) {
        final List<bool> customCalls = <bool>[];
        final AppCheckRig custom = AppCheckRig.custom(
          getToken: ({required bool limitedUse, required bool forceRefresh}) {
            customCalls.add(limitedUse);
            return Future<AppCheckToken>.value(
              AppCheckToken(token: _tokenA, expireTime: DateTime.utc(2100)),
            );
          },
          fakeTime: async,
        );
        final AppCheckRig debug = AppCheckRig.debug(
          fakeTime: async,
          script: <ScriptStep>[ScriptStep.token(_tokenA)],
        );

        for (final AppCheckRig rig in <AppCheckRig>[custom, debug]) {
          unawaited(rig.appCheck.close());
          async.flushMicrotasks();

          expect(
            _run(async, rig.appCheck.getToken()).error,
            _appCheckError('app-check-closed'),
          );
          expect(
            _run(async, rig.appCheck.getToken(forceRefresh: true)).error,
            _appCheckError('app-check-closed'),
          );
          expect(
            _run(async, rig.appCheck.getLimitedUseToken()).error,
            _appCheckError('app-check-closed'),
          );
          final AppCheckTokenResult seam = _run(
            async,
            rig.appCheck.tokenProvider.getToken(forceRefresh: true),
          ).value;
          expect(seam.token, isEmpty);
          expect(seam.error, isA<StateError>());
          async.elapse(const Duration(minutes: 1));
        }

        expect(customCalls, isEmpty);
        expect(debug.client.requests, isEmpty);

        custom.tearDownInFake(async);
        debug.tearDownInFake(async);
      });
    });

    test('a forced call that joined an exchange starts none after close()', () {
      fakeAsync((FakeAsync async) {
        final List<_CustomCall> calls = <_CustomCall>[];
        Future<AppCheckToken> callback({
          required bool limitedUse,
          required bool forceRefresh,
        }) {
          final Completer<AppCheckToken> answer = Completer<AppCheckToken>();
          calls.add((
            limitedUse: limitedUse,
            forceRefresh: forceRefresh,
            answer: answer,
          ));
          return answer.future;
        }

        final AppCheckRig rig = AppCheckRig.custom(
          getToken: callback,
          fakeTime: async,
          useStore: false,
          autoRefresh: false,
        );
        final _Call<AppCheckToken> first = _run(async, rig.appCheck.getToken());
        calls[0].answer.complete(_customToken(rig.clocks, _tokenA));
        async.flushMicrotasks();
        expect(first.value.token, _tokenA);

        async.elapse(const Duration(minutes: 56));
        final _Call<AppCheckToken> unforced = _run(
          async,
          rig.appCheck.getToken(),
        );
        final _Call<AppCheckToken> forced = _run(
          async,
          rig.appCheck.getToken(forceRefresh: true),
        );
        expect(calls, hasLength(2));

        unawaited(rig.appCheck.close());
        async.flushMicrotasks();
        expect(unforced.error, _appCheckError('app-check-closed'));
        expect(forced.error, _appCheckError('app-check-closed'));

        // The callback answers the rejected token after the close: nothing runs again.
        calls[1].answer.complete(_customToken(rig.clocks, _tokenA));
        async.elapse(const Duration(seconds: 10));
        expect(calls, hasLength(2));

        rig.tearDownInFake(async);
      });
    });
  });
}
