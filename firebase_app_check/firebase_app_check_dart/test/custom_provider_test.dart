// The custom provider (spec 5.3): the result rules, the 7 s deadline, late answers, the
// forceRefresh flag, the same token on a forced call, and the gate after a throw.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

const Duration _hour = Duration(hours: 1);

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

_Call<T> _run<T>(FakeAsync async, Future<T> future) {
  final _Call<T> call = _Call<T>(future);
  async.flushMicrotasks();
  return call;
}

Matcher _appCheckError(String code, {String? message}) {
  Matcher matcher = isA<FirebaseAppCheckException>().having(
    (FirebaseAppCheckException e) => e.code,
    'code',
    code,
  );
  if (message != null) {
    matcher = allOf(
      matcher,
      isA<FirebaseAppCheckException>().having(
        (FirebaseAppCheckException e) => e.message,
        'message',
        message,
      ),
    );
  }
  return matcher;
}

/// A scripted custom callback: each call takes the next answer and is recorded.
final class _Callback {
  final List<({bool limitedUse, bool forceRefresh})> calls =
      <({bool limitedUse, bool forceRefresh})>[];
  final List<Future<AppCheckToken> Function()> _answers =
      <Future<AppCheckToken> Function()>[];

  /// Queues the answer of the next call.
  void then(Future<AppCheckToken> Function() answer) => _answers.add(answer);

  Future<AppCheckToken> call(AppCheckTokenRequest request) {
    calls.add((
      limitedUse: request.limitedUse,
      forceRefresh: request.forceRefresh,
    ));
    if (_answers.isEmpty) {
      throw StateError('No answer scripted for call ${calls.length}.');
    }
    return _answers.removeAt(0)();
  }
}

/// A token that expires [life] after the wall clock's now (read when called).
AppCheckToken _token(
  FakeClocks clocks,
  String token, [
  Duration life = _hour,
]) => AppCheckToken(token: token, expireTime: clocks.wallNow().add(life));

/// What a test callback throws; its text must never reach a message.
final class _CallbackFailure implements Exception {
  const _CallbackFailure(this.text);

  final String text;

  @override
  String toString() => text;
}

const String _secretText = 'fake-callback-secret-text';

AppCheckRig _rig(FakeAsync async, _Callback callback, {bool auto = false}) =>
    AppCheckRig.custom(
      getToken: callback.call,
      fakeTime: async,
      useStore: false,
      autoRefresh: auto,
    );

void main() {
  group('rules of 5.3', () {
    test(
      'a callback that throws gives provider-error with the thrown object as cause',
      () {
        fakeAsync((FakeAsync async) {
          for (final bool synchronous in <bool>[true, false]) {
            final _Callback callback = _Callback();
            final AppCheckRig rig = _rig(async, callback);
            const _CallbackFailure thrown = _CallbackFailure(_secretText);
            callback.then(
              synchronous ? () => throw thrown : () async => throw thrown,
            );

            final Object? error = _run(async, rig.appCheck.getToken()).error;

            expect(
              error,
              _appCheckError(
                'provider-error',
                message: 'The custom App Check provider threw.',
              ),
              reason: 'synchronous: $synchronous',
            );
            final FirebaseAppCheckException failure =
                error! as FirebaseAppCheckException;
            expect(failure.cause, same(thrown));
            expect(failure.toString(), isNot(contains(_secretText)));
            expect(rig.logger.text, isNot(contains(_secretText)));
            rig.tearDownInFake(async);
          }
        });
      },
    );

    test('a token that breaks the token rule gives provider-error', () {
      fakeAsync((FakeAsync async) {
        final List<String> invalid = <String>[
          '',
          'fake token with spaces',
          'fake\ttoken',
          'fake-tökén',
          '!' * 8193,
        ];
        for (final String token in invalid) {
          final _Callback callback = _Callback();
          final AppCheckRig rig = _rig(async, callback);
          callback.then(() async => _token(rig.clocks, token));

          expect(
            _run(async, rig.appCheck.getToken()).error,
            _appCheckError(
              'provider-error',
              message:
                  'The custom App Check provider returned an invalid token.',
            ),
            reason: 'token of length ${token.length}',
          );
          rig.tearDownInFake(async);
        }

        for (final String token in <String>['!' * 8192, '~', 'a.b-c_d']) {
          final _Callback callback = _Callback();
          final AppCheckRig rig = _rig(async, callback);
          callback.then(() async => _token(rig.clocks, token));

          expect(
            _run(async, rig.appCheck.getToken()).value.token,
            token,
            reason: 'token of length ${token.length}',
          );
          rig.tearDownInFake(async);
        }
      });
    });

    test('a token that expires within 60 s gives provider-error', () {
      fakeAsync((FakeAsync async) {
        final _Callback tooSoon = _Callback();
        final AppCheckRig early = _rig(async, tooSoon);
        tooSoon.then(
          () async => _token(
            early.clocks,
            'fake-short-token',
            const Duration(milliseconds: 59999),
          ),
        );
        expect(
          _run(async, early.appCheck.getToken()).error,
          _appCheckError(
            'provider-error',
            message:
                'The custom App Check provider returned a token that expires '
                'within 60 s.',
          ),
        );
        early.tearDownInFake(async);

        final _Callback enough = _Callback();
        final AppCheckRig onTime = _rig(async, enough);
        enough.then(
          () async => _token(
            onTime.clocks,
            'fake-minute-token',
            const Duration(seconds: 60),
          ),
        );
        final AppCheckToken token = _run(
          async,
          onTime.appCheck.getToken(),
        ).value;
        expect(token.token, 'fake-minute-token');
        expect(
          token.expireTime,
          fakeWallStart.add(const Duration(seconds: 60)),
        );
        onTime.tearDownInFake(async);
      });
    });

    test('an expiry later than 7 days counts as 7 days, for caching too', () {
      fakeAsync((FakeAsync async) {
        final _Callback callback = _Callback();
        final AppCheckRig rig = _rig(async, callback);
        callback
          ..then(
            () async =>
                _token(rig.clocks, 'fake-long-token', const Duration(days: 30)),
          )
          ..then(() async => _token(rig.clocks, 'fake-next-token'));

        final AppCheckToken token = _run(async, rig.appCheck.getToken()).value;
        expect(token.expireTime, fakeWallStart.add(const Duration(days: 7)));

        final Duration usable =
            const Duration(days: 7) - const Duration(minutes: 5);
        async.elapse(usable - const Duration(milliseconds: 1));
        expect(
          _run(async, rig.appCheck.getToken()).value.token,
          'fake-long-token',
        );
        expect(callback.calls, hasLength(1));

        async.elapse(const Duration(milliseconds: 1));
        expect(
          _run(async, rig.appCheck.getToken()).value.token,
          'fake-next-token',
        );
        expect(callback.calls, hasLength(2));
        rig.tearDownInFake(async);
      });
    });

    test('the issue time is the moment the callback returns', () {
      fakeAsync((FakeAsync async) {
        final _Callback callback = _Callback();
        final AppCheckRig rig = _rig(async, callback);
        callback.then(() {
          // The expiry is read when the callback starts; it returns 3 s later.
          final AppCheckToken answer = _token(
            rig.clocks,
            'fake-slow-token',
            const Duration(days: 30),
          );
          return Future<AppCheckToken>.delayed(
            const Duration(seconds: 3),
            () => answer,
          );
        });

        final _Call<AppCheckToken> call = _Call<AppCheckToken>(
          rig.appCheck.getToken(),
        );
        async.elapse(const Duration(seconds: 3));

        expect(
          call.value.expireTime,
          fakeWallStart.add(const Duration(days: 7, seconds: 3)),
        );
        rig.tearDownInFake(async);
      });
    });

    test('the JWT is not parsed: its claims change nothing', () {
      fakeAsync((FakeAsync async) {
        final _Callback callback = _Callback();
        final AppCheckRig rig = _rig(async, callback);
        // The payload says {"exp":1,"iat":1}: expired since 1970 if it were read.
        const String jwt =
            'eyJhbGciOiJub25lIn0.eyJleHAiOjEsImlhdCI6MX0.fake-signature';
        callback.then(() async => _token(rig.clocks, jwt));

        final AppCheckToken token = _run(async, rig.appCheck.getToken()).value;
        expect(token.token, jwt);
        expect(token.expireTime, fakeWallStart.add(_hour));
        rig.tearDownInFake(async);
      });
    });

    test('no fallback between kinds and no HTTP request', () {
      fakeAsync((FakeAsync async) {
        final _Callback callback = _Callback();
        final AppCheckRig rig = _rig(async, callback);
        callback.then(() async => throw const _CallbackFailure(_secretText));

        expect(
          _run(async, rig.appCheck.getLimitedUseToken()).error,
          _appCheckError('provider-error'),
        );
        expect(callback.calls, <({bool limitedUse, bool forceRefresh})>[
          (limitedUse: true, forceRefresh: false),
        ]);
        expect(rig.client.requests, isEmpty);
        rig.tearDownInFake(async);
      });
    });
  });

  test('deadline', () {
    fakeAsync((FakeAsync async) {
      final _Callback callback = _Callback();
      final AppCheckRig rig = _rig(async, callback);
      callback.then(() => Completer<AppCheckToken>().future);

      final _Call<AppCheckToken> call = _Call<AppCheckToken>(
        rig.appCheck.getToken(),
      );
      async.elapse(const Duration(milliseconds: 6999));
      expect(call.done, isFalse);

      async.elapse(const Duration(milliseconds: 1));
      expect(
        call.error,
        _appCheckError(
          'provider-timeout',
          message: 'The custom App Check provider timed out.',
        ),
      );
      rig.tearDownInFake(async);
    });
  });

  test('a late session result is kept', () {
    fakeAsync((FakeAsync async) {
      final _Callback callback = _Callback();
      final AppCheckRig rig = _rig(async, callback);
      callback.then(
        () => Future<AppCheckToken>.delayed(
          const Duration(seconds: 9),
          () => _token(rig.clocks, 'fake-late-token'),
        ),
      );
      final List<String> events = <String>[];
      final List<String> seamEvents = <String>[];
      rig.appCheck.onTokenChanged.listen(
        (AppCheckToken token) => events.add(token.token),
      );
      rig.appCheck.tokenProvider.onTokenChanged.listen(
        (AppCheckTokenResult result) => seamEvents.add(result.token),
      );

      final _Call<AppCheckToken> first = _Call<AppCheckToken>(
        rig.appCheck.getToken(),
      );
      async.elapse(const Duration(seconds: 7));
      expect(first.error, _appCheckError('provider-timeout'));

      async.elapse(const Duration(seconds: 2));
      expect(events, <String>['fake-late-token']);
      expect(seamEvents, <String>['fake-late-token']);
      expect(
        _run(async, rig.appCheck.getToken()).value.token,
        'fake-late-token',
      );
      expect(callback.calls, hasLength(1));

      // The gate was reset as after a success: the next failure is counted as the first, with
      // its 1 s window (a second failure would wait 2 s).
      async.elapse(const Duration(minutes: 56));
      callback.then(() async => throw const _CallbackFailure(_secretText));
      final Object? error = _run(
        async,
        rig.appCheck.getToken(forceRefresh: true),
      ).error;
      expect(error, _appCheckError('provider-error'));
      expect(
        (error! as FirebaseAppCheckException).retryAfter,
        rig.clocks.wallNow().add(const Duration(seconds: 1)),
      );
      rig.tearDownInFake(async);
    });
  });

  test('a late limited-use result is dropped', () {
    fakeAsync((FakeAsync async) {
      final _Callback callback = _Callback();
      final AppCheckRig rig = _rig(async, callback);
      callback
        ..then(
          () => Future<AppCheckToken>.delayed(
            const Duration(seconds: 9),
            () => _token(rig.clocks, 'fake-late-limited-token'),
          ),
        )
        ..then(() async => _token(rig.clocks, 'fake-session-token'));
      final List<String> events = <String>[];
      rig.appCheck.onTokenChanged.listen(
        (AppCheckToken token) => events.add(token.token),
      );

      final _Call<AppCheckToken> limited = _Call<AppCheckToken>(
        rig.appCheck.getLimitedUseToken(),
      );
      async.elapse(const Duration(seconds: 7));
      expect(limited.error, _appCheckError('provider-timeout'));
      async.elapse(const Duration(seconds: 2));
      expect(events, isEmpty);

      expect(
        _run(async, rig.appCheck.getToken()).value.token,
        'fake-session-token',
      );
      expect(callback.calls, <({bool limitedUse, bool forceRefresh})>[
        (limitedUse: true, forceRefresh: false),
        (limitedUse: false, forceRefresh: false),
      ]);
      rig.tearDownInFake(async);
    });
  });

  test('a late result that breaks a rule is dropped', () {
    fakeAsync((FakeAsync async) {
      final _Callback callback = _Callback();
      final AppCheckRig rig = _rig(async, callback);
      callback
        ..then(
          () => Future<AppCheckToken>.delayed(
            const Duration(seconds: 9),
            () => _token(rig.clocks, 'fake late token with spaces'),
          ),
        )
        ..then(
          () => Future<AppCheckToken>.delayed(
            const Duration(seconds: 9),
            () => _token(
              rig.clocks,
              'fake-late-short-token',
              const Duration(seconds: 30),
            ),
          ),
        )
        ..then(() async => _token(rig.clocks, 'fake-good-token'));
      final List<String> events = <String>[];
      rig.appCheck.onTokenChanged.listen(
        (AppCheckToken token) => events.add(token.token),
      );

      for (int i = 0; i < 2; i++) {
        final _Call<AppCheckToken> call = _Call<AppCheckToken>(
          rig.appCheck.getToken(),
        );
        async.elapse(const Duration(seconds: 7));
        expect(call.error, _appCheckError('provider-timeout'));
        // The late answer at 9 s; the gate's window (1 s, then 2 s) is over by 10 s.
        async.elapse(const Duration(seconds: 3));
        expect(events, isEmpty);
      }

      expect(
        _run(async, rig.appCheck.getToken()).value.token,
        'fake-good-token',
      );
      expect(callback.calls, hasLength(3));
      rig.tearDownInFake(async);
    });
  });

  test('forceRefresh is passed only to a forced exchange', () {
    fakeAsync((FakeAsync async) {
      final _Callback callback = _Callback();
      final AppCheckRig rig = _rig(async, callback, auto: true);
      for (int i = 1; i <= 4; i++) {
        callback.then(() async => _token(rig.clocks, 'fake-token-$i'));
      }

      expect(_run(async, rig.appCheck.getToken()).value.token, 'fake-token-1');
      async.elapse(const Duration(seconds: 31));
      expect(
        _run(async, rig.appCheck.getToken(forceRefresh: true)).value.token,
        'fake-token-2',
      );
      expect(
        _run(async, rig.appCheck.getLimitedUseToken()).value.token,
        'fake-token-3',
      );
      // The refresher: 34 min after the issue of token 2 (35 min, less a lead of 1 min).
      async.elapse(const Duration(minutes: 34));
      expect(rig.appCheck.autoRefresh, isTrue);

      expect(callback.calls, <({bool limitedUse, bool forceRefresh})>[
        (limitedUse: false, forceRefresh: false),
        (limitedUse: false, forceRefresh: true),
        (limitedUse: true, forceRefresh: false),
        (limitedUse: false, forceRefresh: false),
      ]);
      rig.tearDownInFake(async);
    });
  });

  test(
    'the same token on a forced call gives provider-error; the seam keeps the usable token',
    () {
      fakeAsync((FakeAsync async) {
        const String fixed = 'fake-fixed-token';
        final _Callback callback = _Callback();
        final AppCheckRig rig = _rig(async, callback);
        for (int i = 0; i < 3; i++) {
          callback.then(() async => _token(rig.clocks, fixed));
        }
        expect(_run(async, rig.appCheck.getToken()).value.token, fixed);

        async.elapse(const Duration(seconds: 31));
        expect(
          _run(async, rig.appCheck.getToken(forceRefresh: true)).error,
          _appCheckError(
            'provider-error',
            message:
                'The custom App Check provider returned the token it was asked '
                'to replace.',
          ),
        );

        // Past the 1 s window: a service's forced call gets the cached token, which is usable.
        async.elapse(const Duration(seconds: 2));
        final AppCheckTokenResult result = _run(
          async,
          rig.appCheck.tokenProvider.getToken(forceRefresh: true),
        ).value;
        expect(result.token, fixed);
        expect(result.error, isNull);

        expect(callback.calls, <({bool limitedUse, bool forceRefresh})>[
          (limitedUse: false, forceRefresh: false),
          (limitedUse: false, forceRefresh: true),
          (limitedUse: false, forceRefresh: true),
        ]);
        rig.tearDownInFake(async);
      });
    },
  );

  // A callback that ignores `limitedUse` must not get the session token accepted as a limited-use
  // one: a backend that consumes it would burn the token of every later request.
  group('the session token as the answer to a limited-use request', () {
    const String sessionMessage =
        'The custom App Check provider returned the session token for a '
        'limited-use request.';

    test('is provider-error; the session token stays, and a token of its own '
        'is accepted', () {
      fakeAsync((FakeAsync async) {
        const String fixed = 'fake-fixed-token';
        final _Callback callback = _Callback();
        final AppCheckRig rig = _rig(async, callback);
        callback
          ..then(() async => _token(rig.clocks, fixed))
          ..then(() async => _token(rig.clocks, fixed))
          ..then(() async => _token(rig.clocks, 'fake-limited-use-token'));
        expect(_run(async, rig.appCheck.getToken()).value.token, fixed);

        expect(
          _run(async, rig.appCheck.getLimitedUseToken()).error,
          _appCheckError('provider-error', message: sessionMessage),
        );
        // The session token is untouched and needs no new call.
        expect(_run(async, rig.appCheck.getToken()).value.token, fixed);

        // Past the window of the limited-use gate.
        async.elapse(const Duration(seconds: 2));
        expect(
          _run(async, rig.appCheck.getLimitedUseToken()).value.token,
          'fake-limited-use-token',
        );
        expect(callback.calls, <({bool limitedUse, bool forceRefresh})>[
          (limitedUse: false, forceRefresh: false),
          (limitedUse: true, forceRefresh: false),
          (limitedUse: true, forceRefresh: false),
        ]);
        rig.tearDownInFake(async);
      });
    });

    test('is refused when the session token was cached while the callback '
        'ran', () {
      fakeAsync((FakeAsync async) {
        const String fixed = 'fake-fixed-token';
        final _Callback callback = _Callback();
        final AppCheckRig rig = _rig(async, callback);
        final Completer<AppCheckToken> limited = Completer<AppCheckToken>();
        callback
          ..then(() => limited.future)
          ..then(() async => _token(rig.clocks, fixed));
        final _Call<AppCheckToken> call = _run(
          async,
          rig.appCheck.getLimitedUseToken(),
        );
        expect(_run(async, rig.appCheck.getToken()).value.token, fixed);

        limited.complete(_token(rig.clocks, fixed));
        async.flushMicrotasks();
        expect(
          call.error,
          _appCheckError('provider-error', message: sessionMessage),
        );
        rig.tearDownInFake(async);
      });
    });

    test('is refused when the session token was replaced while the callback '
        'ran', () {
      fakeAsync((FakeAsync async) {
        const String first = 'fake-first-session-token';
        final _Callback callback = _Callback();
        final AppCheckRig rig = _rig(async, callback);
        final Completer<AppCheckToken> limited = Completer<AppCheckToken>();
        callback
          ..then(() async => _token(rig.clocks, first))
          ..then(() => limited.future)
          ..then(() async => _token(rig.clocks, 'fake-second-session-token'));
        expect(_run(async, rig.appCheck.getToken()).value.token, first);
        async.elapse(const Duration(seconds: 31));
        final _Call<AppCheckToken> call = _run(
          async,
          rig.appCheck.getLimitedUseToken(),
        );
        expect(
          _run(async, rig.appCheck.getToken(forceRefresh: true)).value.token,
          'fake-second-session-token',
        );

        limited.complete(_token(rig.clocks, first));
        async.flushMicrotasks();
        expect(
          call.error,
          _appCheckError('provider-error', message: sessionMessage),
        );
        rig.tearDownInFake(async);
      });
    });
  });

  // The other direction: the backend that got the limited-use token may have consumed it, so it
  // must not become the token every later request of the session sends.
  group('a limited-use token as the answer to a session request', () {
    const String limitedMessage =
        'The custom App Check provider returned, for a session request, a '
        'token it had given for a limited-use request.';

    test('is provider-error and is not cached; a token of its own is accepted '
        'afterwards', () {
      fakeAsync((FakeAsync async) {
        const String fixed = 'fake-fixed-token';
        final _Callback callback = _Callback();
        final AppCheckRig rig = _rig(async, callback);
        callback
          ..then(() async => _token(rig.clocks, fixed))
          ..then(() async => _token(rig.clocks, fixed))
          ..then(() async => _token(rig.clocks, 'fake-session-token'));
        // No session token yet: the limited-use answer is accepted.
        expect(
          _run(async, rig.appCheck.getLimitedUseToken()).value.token,
          fixed,
        );

        expect(
          _run(async, rig.appCheck.getToken()).error,
          _appCheckError('provider-error', message: limitedMessage),
        );
        // Past the window of the session gate: nothing was cached, so the callback is asked.
        async.elapse(const Duration(seconds: 2));
        expect(
          _run(async, rig.appCheck.getToken()).value.token,
          'fake-session-token',
        );
        expect(callback.calls, <({bool limitedUse, bool forceRefresh})>[
          (limitedUse: true, forceRefresh: false),
          (limitedUse: false, forceRefresh: false),
          (limitedUse: false, forceRefresh: false),
        ]);
        rig.tearDownInFake(async);
      });
    });

    test('is refused when the limited-use token was handed out while the '
        'callback ran', () {
      fakeAsync((FakeAsync async) {
        const String fixed = 'fake-fixed-token';
        final _Callback callback = _Callback();
        final AppCheckRig rig = _rig(async, callback);
        final Completer<AppCheckToken> session = Completer<AppCheckToken>();
        callback
          ..then(() => session.future)
          ..then(() async => _token(rig.clocks, fixed));
        final _Call<AppCheckToken> call = _run(async, rig.appCheck.getToken());
        expect(
          _run(async, rig.appCheck.getLimitedUseToken()).value.token,
          fixed,
        );

        session.complete(_token(rig.clocks, fixed));
        async.flushMicrotasks();
        expect(
          call.error,
          _appCheckError('provider-error', message: limitedMessage),
        );
        rig.tearDownInFake(async);
      });
    });

    test('a late session answer that is one is dropped, not cached', () {
      fakeAsync((FakeAsync async) {
        const String fixed = 'fake-fixed-token';
        final _Callback callback = _Callback();
        final AppCheckRig rig = _rig(async, callback);
        final Completer<AppCheckToken> session = Completer<AppCheckToken>();
        callback
          ..then(() => session.future)
          ..then(() async => _token(rig.clocks, fixed))
          ..then(() async => _token(rig.clocks, 'fake-session-token'));
        final _Call<AppCheckToken> call = _run(async, rig.appCheck.getToken());
        async.elapse(const Duration(seconds: 8));
        expect(call.error, _appCheckError('provider-timeout'));
        expect(
          _run(async, rig.appCheck.getLimitedUseToken()).value.token,
          fixed,
        );
        // The late answer of the session call.
        session.complete(_token(rig.clocks, fixed));
        async.flushMicrotasks();
        // Had it been kept, this call would give it without asking the callback.
        async.elapse(const Duration(minutes: 5));
        expect(
          _run(async, rig.appCheck.getToken()).value.token,
          'fake-session-token',
        );
        rig.tearDownInFake(async);
      });
    });

    test('is accepted once the limited-use token has expired, and only the '
        'last 16 are remembered', () {
      fakeAsync((FakeAsync async) {
        final _Callback callback = _Callback();
        final AppCheckRig rig = _rig(async, callback);
        callback.then(
          () async => _token(
            rig.clocks,
            'fake-short-token',
            const Duration(minutes: 2),
          ),
        );
        expect(
          _run(async, rig.appCheck.getLimitedUseToken()).value.token,
          'fake-short-token',
        );
        async.elapse(const Duration(minutes: 2, seconds: 1));
        // The same string with a new expiry: what was handed out has expired.
        callback.then(() async => _token(rig.clocks, 'fake-short-token'));
        expect(
          _run(async, rig.appCheck.getToken()).value.token,
          'fake-short-token',
        );
        rig.tearDownInFake(async);
      });
      fakeAsync((FakeAsync async) {
        final _Callback callback = _Callback();
        final AppCheckRig rig = _rig(async, callback);
        for (int i = 0; i < 17; i++) {
          callback.then(() async => _token(rig.clocks, 'fake-limited-$i'));
          expect(
            _run(async, rig.appCheck.getLimitedUseToken()).value.token,
            'fake-limited-$i',
          );
        }
        // The newest and the sixteenth newest are remembered.
        for (final int i in <int>[16, 1]) {
          callback.then(() async => _token(rig.clocks, 'fake-limited-$i'));
          expect(
            _run(async, rig.appCheck.getToken()).error,
            _appCheckError('provider-error', message: limitedMessage),
            reason: '$i',
          );
          async.elapse(const Duration(minutes: 10));
        }
        // The oldest of the seventeen is not.
        callback.then(() async => _token(rig.clocks, 'fake-limited-0'));
        expect(
          _run(async, rig.appCheck.getToken()).value.token,
          'fake-limited-0',
        );
        rig.tearDownInFake(async);
      });
    });
  });

  test('a throwing callback closes the gate', () {
    fakeAsync((FakeAsync async) {
      final _Callback callback = _Callback();
      final AppCheckRig rig = _rig(async, callback);
      callback
        ..then(() async => throw const _CallbackFailure(_secretText))
        ..then(() async => _token(rig.clocks, 'fake-after-window-token'));

      expect(
        _run(async, rig.appCheck.getToken()).error,
        _appCheckError('provider-error'),
      );
      final Object? refused = _run(async, rig.appCheck.getToken()).error;
      expect(refused, _appCheckError('throttled'));
      expect(
        (refused! as FirebaseAppCheckException).retryAfter,
        fakeWallStart.add(const Duration(seconds: 1)),
      );
      expect(callback.calls, hasLength(1));

      async.elapse(const Duration(seconds: 1));
      expect(
        _run(async, rig.appCheck.getToken()).value.token,
        'fake-after-window-token',
      );
      expect(callback.calls, hasLength(2));
      rig.tearDownInFake(async);
    });
  });
}
