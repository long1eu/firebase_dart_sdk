// The token manager through the public API (spec 5.5): the usable margin, one exchange for
// concurrent callers, the forced floor, the forced-join exception, the outcomes after a failure,
// token events, limited-use tokens, no provider run after close(), the follow-ups of the test
// review (LC-4, gate N3, whole milliseconds) and the edges of the refresher, load and gates.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_check_dart/src/app_check_token.dart';
import 'package:firebase_app_check_dart/src/token_record.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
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

/// A custom callback that records each call in [calls]; the test answers it.
GetToken _recording(List<_CustomCall> calls) =>
    ({required bool limitedUse, required bool forceRefresh}) {
      final Completer<AppCheckToken> answer = Completer<AppCheckToken>();
      calls.add((
        limitedUse: limitedUse,
        forceRefresh: forceRefresh,
        answer: answer,
      ));
      return answer.future;
    };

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

  group('review follow-ups', () {
    test(
      'LC-4: a forced answer is checked against the token cached when the call began',
      () {
        fakeAsync((FakeAsync async) {
          final List<_CustomCall> calls = <_CustomCall>[];
          final AppCheckRig rig = AppCheckRig.custom(
            getToken: _recording(calls),
            fakeTime: async,
            autoRefresh: false,
          );
          final _Call<AppCheckToken> first = _run(
            async,
            rig.appCheck.getToken(),
          );
          calls[0].answer.complete(_customToken(rig.clocks, _tokenA));
          async.flushMicrotasks();
          expect(first.value.token, _tokenA);

          async.elapse(const Duration(seconds: 31));
          final _Call<AppCheckToken> forced = _run(
            async,
            rig.appCheck.getToken(forceRefresh: true),
          );
          expect(calls, hasLength(2));
          expect(calls[1].forceRefresh, isTrue);

          // While the callback runs, another instance stores B and the change event adopts it.
          final String key = recordKey(rig.app);
          rig.scriptedStore
            ..values[key] = encodeRecord(
              SessionToken(
                token: _tokenB,
                issuedWall: rig.clocks.wallNow(),
                issuedMono: Duration.zero,
                ttl: _hour,
              ),
            )
            ..emitChange(key);
          async.flushMicrotasks();

          // The callback returns A, the token it was asked to replace: still the same token.
          calls[1].answer.complete(_customToken(rig.clocks, _tokenA));
          async.flushMicrotasks();
          expect(forced.error, _appCheckError('provider-error'));
          expect(_run(async, rig.appCheck.getToken()).value.token, _tokenB);
          expect(calls, hasLength(2));
          rig.tearDownInFake(async);
        });
      },
    );

    test(
      'gate N3: a refresh makes no exchange when the token was replaced during its read',
      () {
        fakeAsync((FakeAsync async) {
          final AppCheckRig rig = AppCheckRig.debug(
            fakeTime: async,
            script: <ScriptStep>[
              ScriptStep.token(_tokenA),
              ScriptStep.token(_tokenB),
            ],
          );
          expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);

          // The refresh is due at 34 min; its store read is slow.
          final Completer<void> read = rig.scriptedStore.hold(StoreOp.read);
          async.elapse(const Duration(minutes: 34));
          expect(rig.scriptedStore.callsOf(StoreOp.read), hasLength(2));

          // Meanwhile a forced call replaces A.
          expect(
            _run(async, rig.appCheck.getToken(forceRefresh: true)).value.token,
            _tokenB,
          );
          read.complete();
          async.elapse(const Duration(seconds: 1));

          expect(rig.client.requests, hasLength(2));
          expect(rig.client.unscripted, isEmpty);
          expect(_run(async, rig.appCheck.getToken()).value.token, _tokenB);
          rig.tearDownInFake(async);
        });
      },
    );

    test(
      'tokens are issued on whole milliseconds, so a stored copy has the same expiry',
      () {
        fakeAsync((FakeAsync async) {
          final DateTime start = DateTime.utc(2026, 1, 1, 0, 0, 0, 0, 700);
          final DateTime expiry = DateTime.utc(2026, 1, 1, 1);

          final AppCheckRig debug = AppCheckRig.debug(
            fakeTime: async,
            clocks: FakeClocks.following(async, wall: start),
            autoRefresh: false,
            script: <ScriptStep>[ScriptStep.token(_tokenA)],
          );
          expect(
            _run(async, debug.appCheck.getToken()).value.expireTime,
            expiry,
          );
          // A second instance on the same store loads the record.
          final FirebaseAppCheck reader = FirebaseAppCheck(
            debug.app,
            provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
            store: debug.store,
            install: false,
            autoRefresh: false,
            httpClient: ScriptedClient(),
            clock: debug.clocks.wallNow,
            elapsed: debug.clocks.elapsedNow,
          );
          final AppCheckToken loaded = _run(async, reader.getToken()).value;
          expect(loaded.token, _tokenA);
          expect(loaded.expireTime, expiry);
          unawaited(reader.close());
          debug.tearDownInFake(async);

          final List<_CustomCall> calls = <_CustomCall>[];
          final AppCheckRig custom = AppCheckRig.custom(
            getToken: _recording(calls),
            fakeTime: async,
            clocks: FakeClocks.following(async, wall: start),
            useStore: false,
            autoRefresh: false,
          );
          final _Call<AppCheckToken> call = _run(
            async,
            custom.appCheck.getToken(),
          );
          calls.single.answer.complete(_customToken(custom.clocks, _tokenA));
          async.flushMicrotasks();
          expect(call.value.expireTime, expiry);
          custom.tearDownInFake(async);
        });
      },
      skip: DateTime.utc(2026, 1, 1, 0, 0, 0, 0, 700).microsecond == 700
          ? false
          : 'this platform has no sub-millisecond DateTime',
    );
    test('a late forced answer that repeats the rejected token is dropped', () {
      fakeAsync((FakeAsync async) {
        final List<_CustomCall> calls = <_CustomCall>[];
        final AppCheckRig rig = AppCheckRig.custom(
          getToken: _recording(calls),
          fakeTime: async,
          useStore: false,
          autoRefresh: false,
        );
        final _Call<AppCheckToken> first = _run(async, rig.appCheck.getToken());
        calls[0].answer.complete(_customToken(rig.clocks, _tokenA));
        async.flushMicrotasks();
        final DateTime firstExpiry = first.value.expireTime;

        async.elapse(const Duration(seconds: 31));
        final _Call<AppCheckToken> forced = _Call<AppCheckToken>(
          rig.appCheck.getToken(forceRefresh: true),
        );
        async.elapse(const Duration(seconds: 7));
        expect(forced.error, _appCheckError('provider-timeout'));

        // At 9 s the callback answers the string it was asked to replace, with a new expiry.
        async.elapse(const Duration(seconds: 2));
        calls[1].answer.complete(_customToken(rig.clocks, _tokenA));
        async.flushMicrotasks();

        final AppCheckToken cached = _run(async, rig.appCheck.getToken()).value;
        expect(cached.token, _tokenA);
        expect(
          cached.expireTime,
          firstExpiry,
          reason: 'the late answer was not kept',
        );
        expect(calls, hasLength(2));
        rig.tearDownInFake(async);
      });
    });
  });

  group('boundaries', () {
    test('the refresher retries 2 ms after the gate opens, not sooner', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          script: <ScriptStep>[
            ScriptStep.token(_tokenA),
            for (int i = 0; i < 6; i++) _unavailable(),
            ScriptStep.token(_tokenB),
          ],
        );
        expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);

        // Failures 1 to 5 set windows of 1 to 16 s: each retry waits the 30 s floor.
        async.elapse(const Duration(minutes: 34));
        for (int i = 0; i < 5; i++) {
          async.elapse(const Duration(seconds: 30));
        }
        expect(rig.client.requests, hasLength(7));

        // Failure 6 set a 32 s window: the retry comes at 32 s + 2 ms.
        async.elapse(const Duration(seconds: 32, milliseconds: 1));
        expect(rig.client.requests, hasLength(7));
        async.elapse(const Duration(milliseconds: 1));
        expect(rig.client.requests, hasLength(8));
        expect(_run(async, rig.appCheck.getToken()).value.token, _tokenB);
        rig.tearDownInFake(async);
      });
    });

    test('a token clamped to 7 days is refreshed on the 7-day schedule', () {
      fakeAsync((FakeAsync async) {
        final List<_CustomCall> calls = <_CustomCall>[];
        final AppCheckRig rig = AppCheckRig.custom(
          getToken: _recording(calls),
          fakeTime: async,
          useStore: false,
        );
        final _Call<AppCheckToken> first = _run(async, rig.appCheck.getToken());
        calls.single.answer.complete(
          AppCheckToken(
            token: _tokenA,
            expireTime: rig.clocks.wallNow().add(const Duration(days: 30)),
          ),
        );
        async.flushMicrotasks();
        expect(first.value.token, _tokenA);

        // 3.5 days + 5 min, less a lead of 1 min.
        const Duration due = Duration(days: 3, hours: 12, minutes: 4);
        async.elapse(due - const Duration(milliseconds: 1));
        expect(calls, hasLength(1));
        async.elapse(const Duration(milliseconds: 1));
        expect(calls, hasLength(2));
        expect(calls[1].forceRefresh, isFalse);
        rig.tearDownInFake(async);
      });
    });

    test(
      'calls that arrive during the load share its 500 ms from the start',
      () {
        fakeAsync((FakeAsync async) {
          final AppCheckRig rig = AppCheckRig.debug(
            fakeTime: async,
            autoRefresh: false,
            script: <ScriptStep>[ScriptStep.token(_tokenA)],
          );
          rig.scriptedStore.hold(StoreOp.read);

          final _Call<AppCheckToken> first = _run(
            async,
            rig.appCheck.getToken(),
          );
          async.elapse(const Duration(milliseconds: 300));
          final _Call<AppCheckTokenResult> second = _run(
            async,
            rig.appCheck.tokenProvider.getToken(forceRefresh: false),
          );
          async.elapse(const Duration(milliseconds: 199));
          expect(first.done, isFalse);
          expect(second.done, isFalse);

          async.elapse(const Duration(milliseconds: 1));
          expect(first.value.token, _tokenA);
          expect(second.value.token, _tokenA);
          expect(rig.client.requests, hasLength(1));
          expect(rig.scriptedStore.callsOf(StoreOp.read), hasLength(1));
          rig.tearDownInFake(async);
        });
      },
    );

    for (final (
          String kind,
          ScriptStep Function() failure,
          String code,
          Duration cap,
          int count,
        )
        in <(String, ScriptStep Function(), String, Duration, int)>[
          (
            'refused',
            _unavailable,
            'fetch-status-error',
            const Duration(hours: 4),
            16,
          ),
          (
            'unreachable',
            () => ScriptStep.fail(http.ClientException('fake network failure')),
            'fetch-network-error',
            const Duration(minutes: 5),
            11,
          ),
        ]) {
      test(
        '$kind: each gate window holds 1 ms before its end and opens at its end',
        () {
          fakeAsync((FakeAsync async) {
            final AppCheckRig rig = AppCheckRig.debug(
              fakeTime: async,
              useStore: false,
              autoRefresh: false,
            );
            for (int n = 1; n <= count; n++) {
              rig.client.add(failure());
              expect(
                _run(async, rig.appCheck.getToken()).error,
                _appCheckError(code),
                reason: 'failure $n',
              );
              expect(rig.client.requests, hasLength(n));

              final Duration doubled = Duration(seconds: 1 << (n - 1));
              final Duration window = doubled < cap ? doubled : cap;
              async.elapse(window - const Duration(milliseconds: 1));
              expect(
                _run(async, rig.appCheck.getToken()).error,
                _appCheckError('throttled'),
                reason: 'failure $n: 1 ms before the end of its $window window',
              );
              expect(rig.client.requests, hasLength(n));
              async.elapse(const Duration(milliseconds: 1));
            }
            rig.client.add(ScriptStep.token(_tokenA));
            expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
            rig.tearDownInFake(async);
          });
        },
      );
    }

    test('no timer is left after close() while the app is still alive', () {
      fakeAsync((FakeAsync async) {
        void expectNoTimerAfterClose(AppCheckRig rig, String reason) {
          // The seam's stream lives as long as the app: it ends only when the app is deleted.
          bool appDeleted = false;
          rig.appCheck.tokenProvider.onTokenChanged.listen(
            (AppCheckTokenResult _) {},
            onDone: () => appDeleted = true,
          );
          expect(async.pendingTimers, isNotEmpty, reason: reason);
          unawaited(rig.appCheck.close());
          async.flushMicrotasks();
          expect(async.pendingTimers, isEmpty, reason: reason);
          expect(appDeleted, isFalse, reason: '$reason: the app is alive');
          rig.tearDownInFake(async);
          expect(appDeleted, isTrue, reason: '$reason: the app was deleted');
        }

        final AppCheckRig refresher = AppCheckRig.debug(
          fakeTime: async,
          script: <ScriptStep>[ScriptStep.token(_tokenA)],
        );
        expect(_run(async, refresher.appCheck.getToken()).value.token, _tokenA);
        expectNoTimerAfterClose(refresher, 'the refresh timer');

        final AppCheckRig exchange = AppCheckRig.debug(
          fakeTime: async,
          script: <ScriptStep>[PendingStep()],
        );
        final _Call<AppCheckToken> waiting = _run(
          async,
          exchange.appCheck.getToken(),
        );
        final _Call<AppCheckTokenResult> seam = _run(
          async,
          exchange.appCheck.tokenProvider.getToken(forceRefresh: false),
        );
        expectNoTimerAfterClose(exchange, 'an exchange and a seam call');
        expect(waiting.error, _appCheckError('app-check-closed'));
        expect(seam.value.token, isEmpty);

        final List<_CustomCall> calls = <_CustomCall>[];
        final AppCheckRig custom = AppCheckRig.custom(
          getToken: _recording(calls),
          fakeTime: async,
        );
        _run(async, custom.appCheck.getToken());
        _run(async, custom.appCheck.getLimitedUseToken());
        expect(calls, hasLength(2));
        expectNoTimerAfterClose(custom, 'two callbacks');

        final AppCheckRig load = AppCheckRig.debug(fakeTime: async);
        load.scriptedStore.hold(StoreOp.read);
        _run(async, load.appCheck.getToken());
        expectNoTimerAfterClose(load, 'the first load');
      });
    });
  });
}
