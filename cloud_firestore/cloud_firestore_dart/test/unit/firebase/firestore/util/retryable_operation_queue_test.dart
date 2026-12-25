// File created by
// Lung Razvan <long1eu>
// on 13/11/2026

import 'dart:async';

import 'package:cloud_firestore_dart/src/firebase/firestore/core/serial_queue.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/database.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/retryable_operation_queue.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/timer_task.dart';
import 'package:test/test.dart';

/// [RetryableOperationQueue] (the JS `AsyncQueue.enqueueRetryable`): operations run in order, one that fails with a
/// recoverable persistence error is retried with a backoff and holds back the ones after it.
void main() {
  late TaskScheduler scheduler;
  late SerialQueue serial;
  late RetryableOperationQueue queue;

  setUp(() {
    scheduler = TaskScheduler('retry-test');
    serial = SerialQueue();
    queue = RetryableOperationQueue(scheduler, serial);
  });

  tearDown(() => queue.stop());

  /// Runs the scheduled retry now (the backoff after a failure is at least half a second).
  Future<void> runRetry() async {
    scheduler.runUntil(TaskId.asyncQueueRetry);
    await pumpEventQueue();
  }

  test('runs an operation right away when nothing is pending', () async {
    final List<String> log = <String>[];
    await queue.enqueue(() async => log.add('a'));
    expect(log, <String>['a']);
    expect(queue.hasPendingOperations, isFalse);
    expect(scheduler.getTask(TaskId.asyncQueueRetry), isNull);
  });

  group('runOnQueue', () {
    test('runs the operation in the place of its caller on the queue, ahead '
        'of what was requested after the caller', () async {
      final List<String> log = <String>[];
      final Future<void> caller = serial.run<void>(() async {
        await pumpEventQueue(times: 3);
        await queue.runOnQueue(() async => log.add('retryable'));
        log.add('caller done');
      });
      unawaited(serial.run<void>(() async => log.add('later')));
      await caller;
      await pumpEventQueue();
      expect(log, <String>['retryable', 'caller done', 'later']);
      expect(queue.hasPendingOperations, isFalse);
    });

    test('runs behind the operations that are pending, in order', () async {
      final List<String> log = <String>[];
      await serial.run<void>(() async {
        // Their attempts are behind this operation on the queue.
        unawaited(queue.enqueue(() async => log.add('a')));
        unawaited(queue.enqueue(() async => log.add('b')));
        await queue.runOnQueue(() async => log.add('c'));
        log.add('caller done');
      });
      await pumpEventQueue();
      expect(log, <String>['a', 'b', 'c', 'caller done']);
      expect(queue.hasPendingOperations, isFalse);
    });

    test('waits behind an operation that fails with a recoverable error, and '
        'is retried with it', () async {
      bool failing = true;
      final List<String> log = <String>[];
      await queue.enqueue(() async {
        log.add('a');
        if (failing) {
          throw TransientDatabaseException('busy');
        }
      });
      await pumpEventQueue();
      await serial.run<void>(() => queue.runOnQueue(() async => log.add('b')));
      expect(log, isNot(contains('b')));
      expect(queue.hasPendingOperations, isTrue);

      failing = false;
      await runRetry();
      await pumpEventQueue();
      expect(log.last, 'b');
      expect(log.where((String e) => e == 'b'), hasLength(1));
      expect(queue.hasPendingOperations, isFalse);
    });

    test('its own recoverable failure is retried; another error is thrown '
        'to the caller', () async {
      bool failing = true;
      final List<String> log = <String>[];
      await serial.run<void>(
        () => queue.runOnQueue(() async {
          log.add('a');
          if (failing) {
            throw TransientDatabaseException('busy');
          }
        }),
      );
      expect(queue.hasPendingOperations, isTrue);
      failing = false;
      await runRetry();
      await pumpEventQueue();
      expect(queue.hasPendingOperations, isFalse);
      expect(log.length, greaterThan(1));

      Object? thrown;
      final SerialQueue other = SerialQueue();
      final RetryableOperationQueue otherQueue = RetryableOperationQueue(
        scheduler,
        other,
      );
      addTearDown(otherQueue.stop);
      await other.run<void>(() async {
        try {
          await otherQueue.runOnQueue(() async => throw StateError('no'));
        } on Object catch (error) {
          thrown = error;
        }
      });
      expect(thrown, isStateError);
      expect(otherQueue.hasPendingOperations, isFalse);
    });
  });

  group('runPendingOnQueue', () {
    test('does nothing when nothing is pending', () async {
      await serial.run<void>(queue.runPendingOnQueue);
      expect(queue.hasPendingOperations, isFalse);
      expect(scheduler.getTask(TaskId.asyncQueueRetry), isNull);
    });

    test('runs the pending operations in order, in the place of its caller, '
        'without waiting for the backoff', () async {
      bool failing = true;
      final List<String> log = <String>[];
      await queue.enqueue(() async {
        if (failing) {
          throw TransientDatabaseException('busy');
        }
        log.add('a');
      });
      await runRetry();
      await serial.run<void>(() => queue.runOnQueue(() async => log.add('b')));
      expect(log, isEmpty);

      failing = false;
      final Future<void> caller = serial.run<void>(() async {
        await queue.runPendingOnQueue();
        log.add('caller');
      });
      unawaited(serial.run<void>(() async => log.add('later')));
      await caller;
      await pumpEventQueue();
      expect(log, <String>['a', 'b', 'caller', 'later']);
      expect(queue.hasPendingOperations, isFalse);
    });

    test('stops at an operation that still fails, and leaves its scheduled '
        'retry and the backoff alone', () async {
      int attempts = 0;
      final List<String> log = <String>[];
      await queue.enqueue(() async {
        attempts++;
        throw TransientDatabaseException('busy');
      });
      // The retry without a delay; the next one waits for the backoff.
      await runRetry();
      await serial.run<void>(() => queue.runOnQueue(() async => log.add('b')));
      final TimerTask? scheduled = scheduler.getTask(TaskId.asyncQueueRetry);
      expect(scheduled, isNotNull);
      final int before = attempts;

      for (int i = 0; i < 4; i++) {
        await serial.run<void>(queue.runPendingOnQueue);
      }
      expect(attempts, before + 4);
      expect(log, isEmpty);
      expect(queue.hasPendingOperations, isTrue);
      expect(
        identical(scheduler.getTask(TaskId.asyncQueueRetry), scheduled),
        isTrue,
      );
    });

    test('an error that is not recoverable is thrown to the caller, and the '
        'operations behind it stay scheduled', () async {
      Object? failure = TransientDatabaseException('busy');
      final List<String> log = <String>[];
      await queue.enqueue(() async {
        final Object? error = failure;
        if (error != null) {
          // ignore: only_throw_errors
          throw error;
        }
      });
      await runRetry();
      await serial.run<void>(() => queue.runOnQueue(() async => log.add('b')));

      failure = StateError('no');
      await expectLater(
        serial.run<void>(queue.runPendingOnQueue),
        throwsStateError,
      );
      expect(serial.isFailed, isTrue);
      expect(queue.hasPendingOperations, isTrue);
      expect(scheduler.getTask(TaskId.asyncQueueRetry), isNotNull);
    });

    test('does nothing after stop', () async {
      final List<String> log = <String>[];
      await queue.enqueue(() async {
        log.add('a');
        throw TransientDatabaseException('busy');
      });
      queue.stop();
      log.clear();
      await serial.run<void>(queue.runPendingOnQueue);
      expect(log, isEmpty);
    });
  });

  test('retries a recoverable failure and keeps the order', () async {
    bool failing = true;
    final List<String> log = <String>[];

    await queue.enqueue(() async {
      log.add('a');
      if (failing) {
        throw TransientDatabaseException('busy');
      }
    });
    // The first retry has no delay and fails again; the next one waits for the backoff.
    await pumpEventQueue();
    await queue.enqueue(() async => log.add('b'));
    expect(log.where((String e) => e == 'b'), isEmpty);
    expect(queue.hasPendingOperations, isTrue);

    failing = false;
    await runRetry();
    // 'a' succeeded; 'b' follows after a reset backoff (no delay).
    await pumpEventQueue();
    expect(log.last, 'b');
    expect(log.where((String e) => e == 'a').length, greaterThan(1));
    expect(queue.hasPendingOperations, isFalse);
  });

  test(
    'an operation that fails with another error fails the queue, as in JS',
    () async {
      final List<String> log = <String>[];
      bool failing = true;
      await queue.enqueue(() async {
        if (failing) {
          throw TransientDatabaseException('busy');
        }
        log.add('a');
      });
      await pumpEventQueue();
      // While 'a' waits, 'b' and 'c' are queued behind it.
      unawaited(
        queue
            .enqueue(() async => throw StateError('fatal'))
            .catchError((Object _) {}),
      );
      await queue.enqueue(() async => log.add('c'));

      failing = false;
      final List<Object> uncaught = <Object>[];
      await runZonedGuarded(() async {
        await runRetry();
        await pumpEventQueue();
      }, (Object error, StackTrace _) => uncaught.add(error));

      // 'b' failed the queue: 'c' never runs.
      expect(log, <String>['a']);
      expect(uncaught.single, isA<StateError>());
      expect(serial.failure, isA<StateError>());
    },
  );

  test(
    'an operation enqueued by the running operation runs once, after it',
    () async {
      // RemoteStore does this: a retried acknowledgement restarts the network, the write pipeline fails to read the
      // next batch and enqueues a probe of the persistence.
      final List<String> log = <String>[];
      await queue.enqueue(() async {
        log.add('a');
        // As in JS, code on the queue does not wait for what it enqueues.
        unawaited(queue.enqueue(() async => log.add('b')));
        log.add('a done');
      });
      await runRetry();
      expect(log, <String>['a', 'a done', 'b']);
      expect(queue.hasPendingOperations, isFalse);
    },
  );

  test('an operation enqueued by a retried operation is not lost', () async {
    final List<String> log = <String>[];
    bool failing = true;
    await queue.enqueue(() async {
      log.add('a');
      if (failing) {
        throw TransientDatabaseException('busy');
      }
      unawaited(queue.enqueue(() async => log.add('b')));
    });
    await pumpEventQueue();
    failing = false;
    await runRetry();
    // 'b' follows after the reset backoff, which may still be a scheduled task.
    if (scheduler.getTask(TaskId.asyncQueueRetry) != null) {
      await runRetry();
    }
    expect(log.where((String e) => e == 'b'), hasLength(1));
    expect(log.last, 'b');
    expect(queue.hasPendingOperations, isFalse);
  });

  test('a recovery that leads straight into a new failure backs off', () async {
    // A persistence that reads but does not write: each probe succeeds, restarts the network, and the next
    // operation fails and enqueues a new probe. Without a growing backoff this loops without delay.
    int runs = 0;
    Future<void> probe() async {
      runs++;
      unawaited(queue.enqueue(probe));
    }

    await queue.enqueue(probe);
    // Real timers: a retry without delay would run again and again while the event queue is pumped.
    await pumpEventQueue(times: 200);
    expect(runs, lessThan(5));
    queue.stop();
  });

  test(
    'a recovery that comes back before it was confirmed waits for the backoff',
    () async {
      int probes = 0;
      await queue.enqueueRecovery(() async => probes++);
      expect(probes, 1, reason: 'the first recovery probes right away');

      // The probe succeeded, but nothing was stored since: the next recovery waits.
      await queue.enqueueRecovery(() async => probes++);
      expect(probes, 1);
      await runRetry();
      expect(probes, 2);

      // Once the persistence stored something, a recovery probes right away again.
      queue.confirmRecovery();
      expect(queue.hasUnconfirmedRecovery, isFalse);
      await queue.enqueueRecovery(() async => probes++);
      expect(probes, 3);
    },
  );

  test('throws an error that is not recoverable to the caller', () async {
    await expectLater(
      queue.enqueue(() async => throw StateError('fatal')),
      throwsStateError,
    );
    expect(queue.hasPendingOperations, isFalse);
    // As in JS, it also fails the queue.
    expect(serial.failure, isA<StateError>());
    await expectLater(
      queue.enqueue(() async {}),
      throwsA(isA<AssertionError>()),
    );
  });

  // The tests of `enqueueRetryable` in the JS SDK (packages/firestore/test/unit/util/async_queue.test.ts). The JS
  // `enqueueAndForget` / `enqueue` are runs on the [SerialQueue] the retryable operations share.
  group('JS async_queue.test.ts', () {
    TransientDatabaseException simulatedError() => TransientDatabaseException(
      'Simulated error',
      'Simulated retryable error',
    );

    test('Retries retryable operations', () async {
      final List<int> completedSteps = <int>[];
      await queue.enqueue(() async {
        completedSteps.add(1);
        if (completedSteps.length == 1) {
          throw simulatedError();
        }
      });
      await runRetry();
      expect(completedSteps, <int>[1, 1]);
    });

    test("Doesn't retry internal exceptions", () async {
      // As in JS, the queue fails for good: every later operation is rejected with the error.
      int attempts = 0;
      await expectLater(
        queue.enqueue(() async {
          attempts++;
          throw StateError('Simulated test failure');
        }),
        throwsStateError,
      );
      expect(scheduler.getTask(TaskId.asyncQueueRetry), isNull);
      await expectLater(
        serial.run<void>(() async {}),
        throwsA(
          isA<AssertionError>().having(
            (AssertionError e) => '${e.message}',
            'message',
            contains('Simulated test failure'),
          ),
        ),
      );
      expect(attempts, 1);
    });

    test('Schedules first retryable attempt with no delay', () async {
      final List<int> completedSteps = <int>[];
      final Future<void> done = queue.enqueue(
        () async => completedSteps.add(1),
      );
      expect(scheduler.getTask(TaskId.asyncQueueRetry), isNull);
      await done;
      expect(completedSteps, <int>[1]);
      expect(scheduler.getTask(TaskId.asyncQueueRetry), isNull);
    });

    test('Retries retryable operations with backoff', () async {
      final List<int> completedSteps = <int>[];
      await queue.enqueue(() async {
        completedSteps.add(1);
        if (completedSteps.length == 1) {
          throw simulatedError();
        }
      });

      // Verify that only one attempt has been made: the retry waits for its timer.
      expect(completedSteps, <int>[1]);
      expect(scheduler.getTask(TaskId.asyncQueueRetry), isNotNull);

      // Fast forward all operations.
      await runRetry();
      expect(completedSteps, <int>[1, 1]);
    });

    test('Retries retryable operations in order', () async {
      final List<int> completedSteps = <int>[];
      final Completer<void> blocking = Completer<void>();

      unawaited(
        queue.enqueue(() async {
          completedSteps.add(1);
          if (completedSteps.length == 1) {
            throw simulatedError();
          }
        }),
      );
      unawaited(
        queue.enqueue(() async {
          completedSteps.add(2);
          blocking.complete();
        }),
      );

      await blocking.future;
      expect(completedSteps, <int>[1, 1, 2]);
    });

    test('Does not delay retryable operations that succeed', () async {
      final List<int> completedSteps = <int>[];
      unawaited(queue.enqueue(() async => completedSteps.add(1)));
      unawaited(serial.run<void>(() async => completedSteps.add(2)));
      await serial.run<void>(() async => completedSteps.add(3));
      expect(completedSteps, <int>[1, 2, 3]);
    });

    test('Catches up when retryable operation fails', () async {
      final List<int> completedSteps = <int>[];
      final Completer<void> blocking = Completer<void>();

      unawaited(
        queue.enqueue(() async {
          completedSteps.add(1);
          if (completedSteps.length == 1) {
            throw simulatedError();
          }
        }),
      );
      unawaited(serial.run<void>(() async => completedSteps.add(2)));
      unawaited(
        queue.enqueue(() async {
          completedSteps.add(3);
          blocking.complete();
        }),
      );
      await blocking.future;

      // Once all existing retryable operations succeeded, they are scheduled in the order they are enqueued.
      unawaited(serial.run<void>(() async => completedSteps.add(4)));
      await serial.run<void>(() async => completedSteps.add(5));

      expect(completedSteps, <int>[1, 2, 1, 3, 4, 5]);
    });
  });
}
