// The two clocks of 5.5.1: gate windows and the forced floor run on the monotonic source only; a
// token's age is the larger of the two elapsed times since its issue.
import 'dart:async';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

const String _secondToken = 'fake-app-check-token-2';

/// Ends [call] in fake time and returns what it threw.
FirebaseAppCheckException _failureOf(FakeAsync async, Future<Object?> call) {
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

void main() {
  test('a clock set back does not extend a cached token', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[
          ScriptStep.token(fakeAppCheckToken),
          ScriptStep.respond(503),
          ScriptStep.respond(503),
        ],
      );
      expect(_valueOf(async, rig.appCheck.getToken()).token, fakeAppCheckToken);

      // 50 minutes on both clocks, then the wall clock goes back an hour: by the wall the token
      // is 10 minutes from being issued.
      async.elapse(const Duration(minutes: 50));
      rig.clocks.advanceWall(const Duration(hours: -1));
      expect(_valueOf(async, rig.appCheck.getToken()).token, fakeAppCheckToken);
      expect(rig.client.requests, hasLength(1));

      // 56 minutes on the monotonic source: no longer usable, so the call exchanges; the
      // exchange fails and the unexpired token is the answer of a call that is not forced.
      async.elapse(const Duration(minutes: 6));
      expect(_valueOf(async, rig.appCheck.getToken()).token, fakeAppCheckToken);
      expect(rig.client.requests, hasLength(2));

      // 61 minutes on the monotonic source (1 minute on the wall): expired.
      async.elapse(const Duration(minutes: 5));
      expect(
        _failureOf(async, rig.appCheck.getToken()).code,
        'fetch-status-error',
      );
      expect(rig.client.requests, hasLength(3));
      final AppCheckTokenResult seam = _valueOf(
        async,
        rig.appCheck.tokenProvider.getToken(forceRefresh: false),
      );
      expect(seam.token, AppCheckTokenResult.placeholderToken);
      expect(seam.error, isA<FirebaseAppCheckException>());
      rig.tearDownInFake(async);
    });
  });

  test('a monotonic source that stands still: the token expires on the wall '
      'clock', () {
    fakeAsync((FakeAsync async) {
      // Manual clocks: fake time drives the timers, the readings move only by hand.
      final FakeClocks clocks = FakeClocks();
      final AppCheckRig rig = AppCheckRig.debug(
        clocks: clocks,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[
          ScriptStep.token(fakeAppCheckToken),
          ScriptStep.token(_secondToken),
          ScriptStep.respond(503),
        ],
      );
      expect(_valueOf(async, rig.appCheck.getToken()).token, fakeAppCheckToken);

      // A suspended machine: the wall clock moves 56 minutes, the monotonic source does not.
      clocks.advanceWall(const Duration(minutes: 56));
      expect(_valueOf(async, rig.appCheck.getToken()).token, _secondToken);
      expect(rig.client.requests, hasLength(2));

      // 61 minutes more on the wall alone: the second token has expired.
      clocks.advanceWall(const Duration(minutes: 61));
      expect(
        _failureOf(async, rig.appCheck.getToken()).code,
        'fetch-status-error',
      );
      expect(rig.client.requests, hasLength(3));
      rig.tearDownInFake(async);
    });
  });

  test('a forward jump ends no window', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[
          ScriptStep.token(fakeAppCheckToken),
          ScriptStep.respond(503),
          ScriptStep.token(_secondToken),
        ],
      );
      expect(_valueOf(async, rig.appCheck.getToken()).token, fakeAppCheckToken);

      // Inside the forced floor (10 s after issue) the wall clock jumps 20 minutes, which leaves
      // the token usable: a forced call still gets the cached token.
      async.elapse(const Duration(seconds: 10));
      rig.clocks.advanceWall(const Duration(minutes: 20));
      expect(
        _valueOf(async, rig.appCheck.getToken(forceRefresh: true)).token,
        fakeAppCheckToken,
      );
      expect(rig.client.requests, hasLength(1));

      // 31 s after issue on the monotonic source the floor is over: the forced call exchanges
      // (and the exchange fails, which opens a window of 1 s).
      async.elapse(const Duration(seconds: 21));
      expect(
        _failureOf(async, rig.appCheck.getToken(forceRefresh: true)).code,
        'fetch-status-error',
      );
      expect(rig.client.requests, hasLength(2));

      // Inside that window the wall clock jumps a day: the window holds.
      rig.clocks.advanceWall(const Duration(days: 1));
      expect(_failureOf(async, rig.appCheck.getToken()).code, 'throttled');
      expect(rig.client.requests, hasLength(2));

      async.elapse(const Duration(seconds: 1));
      expect(_valueOf(async, rig.appCheck.getToken()).token, _secondToken);
      expect(rig.client.requests, hasLength(3));
      rig.tearDownInFake(async);
    });
  });

  test('a wall clock a day ahead expires the cached token, inside the forced '
      'floor too', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = AppCheckRig.debug(
        fakeTime: async,
        useStore: false,
        autoRefresh: false,
        script: <ScriptStep>[
          ScriptStep.token(fakeAppCheckToken),
          ScriptStep.token(_secondToken),
        ],
      );
      expect(_valueOf(async, rig.appCheck.getToken()).token, fakeAppCheckToken);

      // A token's age is the larger of the two: a day by the wall. The floor needs a usable
      // token, so even 10 s after issue the forced call exchanges.
      async.elapse(const Duration(seconds: 10));
      rig.clocks.advanceWall(const Duration(days: 1));
      expect(
        _valueOf(async, rig.appCheck.getToken(forceRefresh: true)).token,
        _secondToken,
      );
      expect(rig.client.requests, hasLength(2));
      rig.tearDownInFake(async);
    });
  });

  test(
    'a wall clock set back inside a gate window: the window ends on time',
    () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          fakeTime: async,
          useStore: false,
          autoRefresh: false,
          script: <ScriptStep>[
            ScriptStep.respond(503),
            ScriptStep.token(fakeAppCheckToken),
          ],
        );
        expect(
          _failureOf(async, rig.appCheck.getToken()).code,
          'fetch-status-error',
        );

        rig.clocks.advanceWall(const Duration(hours: -1));
        async.elapse(const Duration(milliseconds: 999));
        expect(_failureOf(async, rig.appCheck.getToken()).code, 'throttled');
        expect(rig.client.requests, hasLength(1));

        async.elapse(const Duration(milliseconds: 1));
        expect(
          _valueOf(async, rig.appCheck.getToken()).token,
          fakeAppCheckToken,
        );
        expect(rig.client.requests, hasLength(2));
        rig.tearDownInFake(async);
      });
    },
  );
}
