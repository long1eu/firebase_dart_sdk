// The gates of 5.7: which failures close them, for how long, and how the two gates and their
// generations keep a burst, a late success and the other kind of exchange apart.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_check_dart/src/gate.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

const Duration _refusedCap = Duration(hours: 4);
const Duration _unreachableCap = Duration(minutes: 5);
const Duration _deadline = Duration(seconds: 7);

/// Ends [call] in fake time ([after] of it first) and returns what it threw.
FirebaseAppCheckException _failureOf(
  FakeAsync async,
  Future<Object?> call, {
  Duration after = Duration.zero,
}) {
  Object? error;
  bool done = false;
  unawaited(
    call.then<void>(
      (Object? _) => done = true,
      onError: (Object e) {
        error = e;
        done = true;
      },
    ),
  );
  async.elapse(after);
  async.flushMicrotasks();
  expect(done, isTrue, reason: 'the call did not end');
  expect(error, isA<FirebaseAppCheckException>());
  return error! as FirebaseAppCheckException;
}

/// Ends [call] in fake time and returns its value.
T _valueOf<T>(FakeAsync async, Future<T> call) {
  T? value;
  Object? error;
  bool done = false;
  unawaited(
    call.then<void>(
      (T v) {
        value = v;
        done = true;
      },
      onError: (Object e) {
        error = e;
        done = true;
      },
    ),
  );
  async.flushMicrotasks();
  expect(done, isTrue, reason: 'the call did not end');
  expect(error, isNull);
  return value as T;
}

/// The wait of failure [n] with `random` 0.5: `min(2^(n-1) s, cap)`.
Duration _waitAtHalf(int n, Duration cap) {
  final Duration wait = Duration(seconds: 1 << (n - 1));
  return wait > cap ? cap : wait;
}

/// The window [failure] set, read from its `retryAfter` against the wall clock now.
Duration _windowOf(FirebaseAppCheckException failure, FakeClocks clocks) {
  final DateTime? retryAfter = failure.retryAfter;
  expect(retryAfter, isNotNull, reason: 'a failure carries retryAfter');
  return retryAfter!.difference(clocks.wallNow());
}

/// The waits of failures 1 to 16 of one gate with a fixed [random].
List<Duration> _waits(double random, {required bool refused}) {
  final ExchangeGate gate = ExchangeGate(
    clocks: FakeClocks().clocks,
    random: fixedRandom(random),
  );
  return <Duration>[
    for (int n = 1; n <= 16; n++) gate.failed(gate.begin(), refused: refused)!,
  ];
}

List<Duration> _seconds(List<num> values) => <Duration>[
  for (final num value in values)
    Duration(milliseconds: (value * 1000).round()),
];

/// Sixteen failures in a row of one kind, each provoked by [arm] and taking [takes]: each has
/// [code] and a window of `min(2^(n-1) s, cap)`, and a call inside the window is refused with
/// `throttled` without reaching the provider ([reached] counts the provider runs).
void _sixteenFailures(
  FakeAsync async,
  AppCheckRig rig, {
  required String code,
  required Duration cap,
  required void Function() arm,
  required int Function() reached,
  Duration takes = Duration.zero,
}) {
  for (int n = 1; n <= 16; n++) {
    arm();
    final int before = reached();
    final FirebaseAppCheckException failure = _failureOf(
      async,
      rig.appCheck.getToken(),
      after: takes,
    );
    expect(failure.code, code, reason: 'failure $n');
    expect(reached(), before + 1, reason: 'failure $n ran the provider');
    final Duration window = _windowOf(failure, rig.clocks);
    expect(window, _waitAtHalf(n, cap), reason: 'window of failure $n');

    final FirebaseAppCheckException refused = _failureOf(
      async,
      rig.appCheck.getToken(),
    );
    expect(refused.code, 'throttled', reason: 'inside window $n');
    expect(reached(), before + 1, reason: 'the closed gate ran no provider');
    async.elapse(window);
  }
}

/// A debug rig that runs the sixteen failures of [step].
void _debugCase(
  String code,
  Duration cap,
  ScriptStep Function() step, {
  Duration takes = Duration.zero,
}) {
  fakeAsync((FakeAsync async) {
    final AppCheckRig rig = AppCheckRig.debug(
      fakeTime: async,
      useStore: false,
      autoRefresh: false,
    );
    _sixteenFailures(
      async,
      rig,
      code: code,
      cap: cap,
      arm: () => rig.client.add(step()),
      reached: () => rig.client.requests.length,
      takes: takes,
    );
    rig.tearDownInFake(async);
  });
}

/// A custom rig whose callback fails as [answer] does, sixteen times.
void _customCase(
  String code,
  Future<AppCheckToken> Function(FakeClocks clocks) answer, {
  Duration takes = Duration.zero,
}) {
  fakeAsync((FakeAsync async) {
    int calls = 0;
    late final AppCheckRig rig;
    rig = AppCheckRig.custom(
      fakeTime: async,
      useStore: false,
      autoRefresh: false,
      getToken: ({required bool limitedUse, required bool forceRefresh}) {
        calls++;
        return answer(rig.clocks);
      },
    );
    _sixteenFailures(
      async,
      rig,
      code: code,
      cap: _unreachableCap,
      arm: () {},
      reached: () => calls,
      takes: takes,
    );
    rig.tearDownInFake(async);
  });
}

ScriptStep _token([String token = fakeAppCheckToken]) =>
    ScriptStep.token(token);

void main() {
  group('every failure class', () {
    test('fetch-status-error is refused: up to 4 h', () {
      _debugCase(
        'fetch-status-error',
        _refusedCap,
        () => ScriptStep.respond(503),
      );
    });

    test('fetch-parse-error is refused: up to 4 h', () {
      _debugCase(
        'fetch-parse-error',
        _refusedCap,
        () => ScriptStep.respond(200, body: 'not json'),
      );
    });

    test('fetch-network-error is unreachable: up to 5 min', () {
      _debugCase(
        'fetch-network-error',
        _unreachableCap,
        () => ScriptStep.fail(http.ClientException('fake network failure')),
      );
    });

    test('a refused redirect is fetch-network-error: up to 5 min', () {
      _debugCase(
        'fetch-network-error',
        _unreachableCap,
        () => ScriptStep.respond(
          302,
          headers: <String, String>{'location': 'https://elsewhere.invalid/'},
        ),
      );
    });

    test('fetch-timeout is unreachable: up to 5 min', () {
      _debugCase(
        'fetch-timeout',
        _unreachableCap,
        ScriptStep.pending,
        takes: _deadline,
      );
    });

    test('provider-error (a throw) is unreachable: up to 5 min', () {
      _customCase(
        'provider-error',
        (FakeClocks _) =>
            Future<AppCheckToken>.error(Exception('fake provider failure')),
      );
    });

    test('provider-error (a broken rule) is unreachable: up to 5 min', () {
      _customCase(
        'provider-error',
        (FakeClocks clocks) => Future<AppCheckToken>.value(
          AppCheckToken(
            token: 'fake token with spaces',
            expireTime: clocks.wallNow().add(const Duration(hours: 1)),
          ),
        ),
      );
    });

    test('provider-timeout is unreachable: up to 5 min', () {
      _customCase(
        'provider-timeout',
        (FakeClocks _) => Completer<AppCheckToken>().future,
        takes: _deadline,
      );
    });
  });

  test('404 backs off', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[
          ScriptStep.respond(404),
          ScriptStep.respond(404),
          _token(),
        ],
      );

      final FirebaseAppCheckException first = _failureOf(
        async,
        rig.appCheck.getToken(),
      );
      expect(first.code, 'fetch-status-error');
      expect(first.httpStatus, 404);
      expect(_windowOf(first, rig.clocks), const Duration(seconds: 1));

      async.elapse(const Duration(seconds: 1));
      final FirebaseAppCheckException second = _failureOf(
        async,
        rig.appCheck.getToken(),
      );
      expect(second.code, 'fetch-status-error');
      expect(_windowOf(second, rig.clocks), const Duration(seconds: 2));

      async.elapse(const Duration(seconds: 2));
      expect(_valueOf(async, rig.appCheck.getToken()).token, fakeAppCheckToken);
      expect(rig.client.requests, hasLength(3));
      rig.tearDownInFake(async);
    });
  });

  group('the waits of failures 1 to 16', () {
    test('random 0.5, refused', () {
      expect(
        _waits(0.5, refused: true),
        _seconds(<num>[
          1,
          2,
          4,
          8,
          16,
          32,
          64,
          128,
          256,
          512,
          1024,
          2048,
          4096,
          8192,
          14400,
          14400,
        ]),
      );
    });

    test('random 0.5, unreachable', () {
      expect(
        _waits(0.5, refused: false),
        _seconds(<num>[
          1,
          2,
          4,
          8,
          16,
          32,
          64,
          128,
          256,
          300,
          300,
          300,
          300,
          300,
          300,
          300,
        ]),
      );
    });

    test('random 0, refused', () {
      expect(
        _waits(0, refused: true),
        _seconds(<num>[
          0.5,
          1,
          2,
          4,
          8,
          16,
          32,
          64,
          128,
          256,
          512,
          1024,
          2048,
          4096,
          8192,
          14400,
        ]),
      );
    });

    test('random 0, unreachable', () {
      expect(
        _waits(0, refused: false),
        _seconds(<num>[
          0.5,
          1,
          2,
          4,
          8,
          16,
          32,
          64,
          128,
          256,
          300,
          300,
          300,
          300,
          300,
          300,
        ]),
      );
    });

    test('the cap applies after the jitter: no wait is longer than it', () {
      final List<Duration> refused = _waits(0.99, refused: true);
      final List<Duration> unreachable = _waits(0.99, refused: false);

      for (final Duration wait in refused) {
        expect(wait, lessThanOrEqualTo(_refusedCap));
      }
      for (final Duration wait in unreachable) {
        expect(wait, lessThanOrEqualTo(_unreachableCap));
      }
      // 2^13 s × 1.49 is under 4 h; 2^14 s × 1.49 is over it and is cut to 4 h.
      expect(refused[13].inMilliseconds, 12206080);
      expect(refused[14], _refusedCap);
      // 2^7 s × 1.49 is under 5 min; 2^8 s × 1.49 is over it and is cut to 5 min.
      expect(unreachable[7].inMilliseconds, 190720);
      expect(unreachable[8], _unreachableCap);
    });
  });

  test('fifteen concurrent failures count once', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[
          for (int i = 0; i < 15; i++) ScriptStep.respond(503),
          _token(),
        ],
      );

      final List<Future<AppCheckToken>> calls = <Future<AppCheckToken>>[
        for (int i = 0; i < 15; i++) rig.appCheck.getLimitedUseToken(),
      ];
      // Read one by one below; mark them handled now so the ones not yet read are not
      // unhandled errors when they fail. Each still delivers its error to the later listener.
      for (final Future<AppCheckToken> call in calls) {
        call.ignore();
      }
      for (final Future<AppCheckToken> call in calls) {
        expect(_failureOf(async, call).code, 'fetch-status-error');
      }
      expect(rig.client.requests, hasLength(15));

      // One window of 1 s: failures is 1, not 15.
      final FirebaseAppCheckException refused = _failureOf(
        async,
        rig.appCheck.getLimitedUseToken(),
      );
      expect(refused.code, 'throttled');
      expect(_windowOf(refused, rig.clocks), const Duration(seconds: 1));

      // The session gate is open.
      expect(_valueOf(async, rig.appCheck.getToken()).token, fakeAppCheckToken);
      expect(rig.client.requests, hasLength(16));

      // The next limited-use failure is the second one: 2 s.
      async.elapse(const Duration(seconds: 1));
      rig.client.add(ScriptStep.respond(503));
      final FirebaseAppCheckException next = _failureOf(
        async,
        rig.appCheck.getLimitedUseToken(),
      );
      expect(next.code, 'fetch-status-error');
      expect(_windowOf(next, rig.clocks), const Duration(seconds: 2));
      rig.tearDownInFake(async);
    });
  });

  test('a late success does not clear a newer window', () {
    fakeAsync((FakeAsync async) {
      final PendingStep slow = PendingStep();
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[slow, ScriptStep.respond(503)],
      );

      final Future<AppCheckToken> early = rig.appCheck.getLimitedUseToken();
      final FirebaseAppCheckException failure = _failureOf(
        async,
        rig.appCheck.getLimitedUseToken(),
      );
      expect(failure.code, 'fetch-status-error');

      slow.completer.complete(
        ScriptedClient.responseFor(
          slow.request!,
          200,
          body: '{"token":"fake-app-check-token-late","ttl":"3600s"}',
        ),
      );
      expect(_valueOf(async, early).token, 'fake-app-check-token-late');

      final FirebaseAppCheckException refused = _failureOf(
        async,
        rig.appCheck.getLimitedUseToken(),
      );
      expect(refused.code, 'throttled');
      expect(rig.client.requests, hasLength(2));
      rig.tearDownInFake(async);
    });
  });

  test('first failure keeps its code', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[
          ScriptStep.respond(
            503,
            body: '{"error":{"code":503,"status":"UNAVAILABLE"}}',
          ),
        ],
      );

      final FirebaseAppCheckException first = _failureOf(
        async,
        rig.appCheck.getToken(),
      );
      expect(first.code, 'fetch-status-error');
      expect(first.httpStatus, 503);
      expect(first.serverStatus, 'UNAVAILABLE');
      final DateTime expectedEnd = rig.clocks.wallNow().add(
        const Duration(seconds: 1),
      );
      expect(first.retryAfter, expectedEnd);

      async.elapse(const Duration(milliseconds: 400));
      final FirebaseAppCheckException then = _failureOf(
        async,
        rig.appCheck.getToken(),
      );
      expect(then.code, 'throttled');
      expect(then.retryAfter, expectedEnd);
      expect(then.httpStatus, 503);
      expect(rig.client.requests, hasLength(1));
      rig.tearDownInFake(async);
    });
  });

  test('limited-use failures leave the session gate open', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[ScriptStep.respond(503), _token()],
      );

      expect(
        _failureOf(async, rig.appCheck.getLimitedUseToken()).code,
        'fetch-status-error',
      );
      expect(_valueOf(async, rig.appCheck.getToken()).token, fakeAppCheckToken);
      expect(
        _failureOf(async, rig.appCheck.getLimitedUseToken()).code,
        'throttled',
      );
      expect(rig.client.requests, hasLength(2));
      rig.tearDownInFake(async);
    });
  });

  test('session failures leave the limited-use gate open', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[
          ScriptStep.respond(503),
          _token('fake-app-check-token-limited'),
        ],
      );

      expect(
        _failureOf(async, rig.appCheck.getToken()).code,
        'fetch-status-error',
      );
      expect(
        _valueOf(async, rig.appCheck.getLimitedUseToken()).token,
        'fake-app-check-token-limited',
      );
      expect(_failureOf(async, rig.appCheck.getToken()).code, 'throttled');
      expect(rig.client.requests, hasLength(2));
      rig.tearDownInFake(async);
    });
  });

  test('Retry-After on a 429 is ignored', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[
          ScriptStep.respond(
            429,
            headers: <String, String>{'retry-after': '3600'},
          ),
          _token(),
        ],
      );

      final FirebaseAppCheckException failure = _failureOf(
        async,
        rig.appCheck.getToken(),
      );
      expect(failure.code, 'fetch-status-error');
      expect(failure.httpStatus, 429);
      expect(_windowOf(failure, rig.clocks), const Duration(seconds: 1));

      async.elapse(const Duration(seconds: 1));
      expect(_valueOf(async, rig.appCheck.getToken()).token, fakeAppCheckToken);
      expect(rig.client.requests, hasLength(2));
      rig.tearDownInFake(async);
    });
  });
}
