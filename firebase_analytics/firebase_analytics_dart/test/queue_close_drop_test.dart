// A close that was asked to drop the queue and completes normally has dropped it: the next client on the
// store, used at once and whatever the timing, neither reads nor sends those events. And the next client
// reads what the client before it is still writing only once it is written.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const String _id = 'G-TEST1234';
int _n = 0;

class _MapStore implements AnalyticsStore {
  _MapStore(this.values);

  final Map<String, String> values;

  /// How long a write takes; null for a write that is done in the turn it is asked.
  Duration? delay;

  /// A write of a key that ends with this waits for [gate], and completes [held] when it starts to wait.
  String? hold;
  Completer<void> gate = Completer<void>();
  Completer<void> held = Completer<void>();

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async {
    if (hold != null && key.endsWith(hold!)) {
      hold = null;
      held.complete();
      await gate.future;
    }
    if (delay != null) {
      await Future<void>.delayed(delay!);
    }
    value == null ? values.remove(key) : values[key] = value;
  }
}

FirebaseApp _app(String name) => FirebaseApp.withOptions(
  const FirebaseOptions(apiKey: 'k', appId: '1:1:web:a', projectId: 'p'),
  name: name,
);

/// The names of the events of each request.
List<String> _events(http.Request request) => <String>[
  for (final Object? e
      in (jsonDecode(request.body) as Map<String, Object?>)['events']!
          as List<Object?>)
    (e! as Map<String, Object?>)['name']! as String,
];

bool _isNotDropped(Object e) =>
    e is FirebaseAnalyticsException &&
    e.errorCode == AnalyticsErrorCode.queueNotDropped;

/// `ok`, `queue-not-dropped`, or the type of another error.
Future<String> _outcome(Future<void> call) => call.then(
  (_) => 'ok',
  onError: (Object e) =>
      _isNotDropped(e) ? 'queue-not-dropped' : '${e.runtimeType}',
);

void main() {
  late Map<String, String> disk;
  late _MapStore store;
  late String name;
  late FirebaseApp app;

  /// While true, the endpoint answers 503.
  late bool failing;

  /// While set, a request waits for it before it is answered.
  Completer<void>? net;

  /// A client whose requests are added to [sent].
  FirebaseAnalytics make(List<String> sent) => FirebaseAnalytics.test(
    app,
    measurementId: _id,
    transport: AnalyticsTransport.relay(Uri.parse('https://r.example/c')),
    store: store,
    onWarning: (AnalyticsWarning _) {},
    options: const AnalyticsOptions(batchDelay: Duration(hours: 1)),
    httpClient: MockClient((http.Request request) async {
      sent.addAll(_events(request));
      final int status = failing ? 503 : 204;
      await net?.future;
      return http.Response('', status);
    }),
  );

  setUp(() {
    disk = <String, String>{};
    store = _MapStore(disk);
    name = 'close-drop-${_n++}';
    app = _app(name);
    failing = true;
    net = null;
    addTearDown(() async {
      final Completer<void>? waiting = net;
      if (waiting != null && !waiting.isCompleted) {
        waiting.complete();
      }
      try {
        await app.delete();
      } on Object {
        // Deleted by the test.
      }
    });
  });

  String queue() => disk['$name/$_id/queue2'] ?? '';

  /// A client with the event `old` in its queue and in the store: the endpoint is down, and a flush saves.
  Future<FirebaseAnalytics> withOld(List<String> sent) async {
    final FirebaseAnalytics x = make(sent);
    await x.logEvent(name: 'old');
    await x.flush();
    expect(queue(), contains('old'));
    sent.clear();
    return x;
  }

  // The turns of the microtask queue between the close and the first call of the next client: the close is
  // at another point of its work each time.
  const List<int> gaps = <int>[0, 1, 2, 3, 5, 8];
  // A write that is done at once, in a later turn, and after other timers ran.
  const List<Duration?> delays = <Duration?>[
    null,
    Duration.zero,
    Duration(milliseconds: 3),
  ];

  group('close(flush: false) with a call that is still pending, and the next '
      'client used at once: the close completes and the queue is dropped', () {
    for (final String pending in <String>[
      'none',
      'logEvent',
      'sessionId',
      'setUserId',
      'setUserProperty',
    ]) {
      for (final bool keepUnsent in <bool>[true, false]) {
        for (final Duration? delay in delays) {
          for (final int gap in gaps) {
            test('pending $pending, keepUnsent $keepUnsent, store delay '
                '$delay, gap $gap', () async {
              final List<String> sentByX = <String>[];
              final List<String> sentByY = <String>[];
              final FirebaseAnalytics x = await withOld(sentByX);
              store.delay = delay;
              Future<void>? call;
              switch (pending) {
                case 'logEvent':
                  call = x.logEvent(name: 'pending');
                case 'sessionId':
                  call = x.sessionId;
                case 'setUserId':
                  call = x.setUserId(id: 'u');
                case 'setUserProperty':
                  call = x.setUserProperty(name: 'p', value: 'v');
              }
              final Future<String> closed = _outcome(
                x.close(flush: false, keepUnsent: keepUnsent),
              );
              for (int i = 0; i < gap; i++) {
                await null;
              }
              final FirebaseAnalytics y = make(sentByY);
              failing = false;
              // The first call of the next client, before the close has completed.
              final Future<void> first = y.logEvent(name: 'next');
              expect(await closed, 'ok');
              await call;
              await first;
              expect(await y.queuedEventCount, 1, reason: 'its own event');
              await y.flush();
              expect(sentByY, <String>['next']);
              expect(sentByX, isEmpty);
              await y.close();
              expect(queue(), isEmpty);
            });
          }
        }
      }
    }
  });

  group('a client that was closed and kept its queue, then close(flush: '
      'false): the queue is dropped for the next client', () {
    for (final Duration? delay in delays) {
      // -1: the first call of the next client is made before the close that drops.
      for (final int gap in <int>[-1, ...gaps]) {
        test('store delay $delay, gap $gap', () async {
          final List<String> sentByX = <String>[];
          final List<String> sentByY = <String>[];
          final FirebaseAnalytics x = await withOld(sentByX);
          await x.close();
          expect(queue(), contains('old'));
          sentByX.clear();
          store.delay = delay;
          final FirebaseAnalytics y = make(sentByY);
          failing = false;
          Future<void>? first;
          if (gap < 0) {
            first = y.logEvent(name: 'next');
          }
          final Future<String> closed = _outcome(x.close(flush: false));
          for (int i = 0; i < gap; i++) {
            await null;
          }
          first ??= y.logEvent(name: 'next');
          expect(await closed, 'ok');
          await first;
          expect(await y.queuedEventCount, 1, reason: 'its own event');
          await y.flush();
          expect(sentByY, <String>['next']);
          expect(sentByX, isEmpty);
          await y.close();
          expect(queue(), isEmpty);
        });
      }
    }

    for (final int gap in gaps) {
      test('while the first close has a request in the air, gap $gap: the next '
          'client sends nothing of it', () async {
        final List<String> sentByX = <String>[];
        final List<String> sentByY = <String>[];
        final FirebaseAnalytics x = await withOld(sentByX);
        net = Completer<void>();
        final Future<String> kept = _outcome(x.close());
        while (sentByX.isEmpty) {
          await Future<void>.delayed(Duration.zero);
        }
        final Future<String> closed = _outcome(x.close(flush: false));
        for (int i = 0; i < gap; i++) {
          await null;
        }
        final FirebaseAnalytics y = make(sentByY);
        final Future<void> first = y.logEvent(name: 'next');
        await Future<void>.delayed(const Duration(milliseconds: 5));
        net!.complete();
        expect(await closed, 'ok');
        await kept;
        await first;
        // The request that was on its way is not called back; the next client did not send it again.
        expect(sentByX, <String>['old']);
        failing = false;
        expect(await y.queuedEventCount, 1, reason: 'its own event');
        await y.flush();
        expect(sentByY, <String>['next']);
        await y.close();
        expect(queue(), isEmpty);
      });
    }
  });

  group('whatever the close answers, a close that reports the drop is not '
      'followed by a next client that sends the events', () {
    for (final (bool flush, bool keepUnsent) in <(bool, bool)>[
      (false, true),
      (true, false),
    ]) {
      for (final bool used in <bool>[true, false]) {
        for (final int gap in gaps) {
          test('close(flush: $flush, keepUnsent: $keepUnsent) of a client '
              'that ${used ? 'has a call pending' : 'was never used'}, gap '
              '$gap', () async {
            final List<String> sentByX = <String>[];
            final List<String> sentByY = <String>[];
            await (await withOld(<String>[])).close();
            expect(queue(), contains('old'));
            // The queue of an earlier run, and a client that has not read it yet.
            final FirebaseAnalytics x = make(sentByX);
            final Future<void>? call = used
                ? x.logEvent(name: 'pending')
                : null;
            final Future<String> closed = _outcome(
              x.close(flush: flush, keepUnsent: keepUnsent),
            );
            for (int i = 0; i < gap; i++) {
              await null;
            }
            final FirebaseAnalytics y = make(sentByY);
            failing = false;
            await y.logEvent(name: 'next');
            final String answer = await closed;
            await call?.then<void>((_) {}, onError: (Object _) {});
            await y.flush();
            await y.close();
            expect(answer, anyOf('ok', 'queue-not-dropped'));
            if (answer == 'ok') {
              expect(sentByY, <String>['next']);
              expect(queue(), isEmpty);
            } else {
              // Said so: the next client had read the queue, and goes on with it.
              expect(sentByY, contains('next'));
            }
          });
        }
      }
    }
  });

  group('the next client reads the queue only once the last write of the '
      'client before it has landed', () {
    // How long the write of the closing client is held after the next client was used.
    for (final Duration? heldFor in <Duration?>[
      null,
      Duration.zero,
      Duration(milliseconds: 20),
    ]) {
      test('an event not yet saved when close is called, write held for '
          '$heldFor: the next client has it', () async {
        final List<String> sentByY = <String>[];
        final FirebaseAnalytics x = make(<String>[]);
        await x.logEvent(name: 'unsaved');
        expect(queue(), isEmpty, reason: 'the save waits for its delay');
        store.hold = '/queue2';
        final Future<void> closing = x.close();
        await store.held.future;
        // The close is writing the queue; the next client is used meanwhile.
        final FirebaseAnalytics y = make(sentByY);
        final Future<int> count = y.queuedEventCount;
        if (heldFor == null) {
          for (int i = 0; i < 20; i++) {
            await null;
          }
        } else {
          await Future<void>.delayed(heldFor);
        }
        expect(queue(), isEmpty);
        store.gate.complete();
        expect(await count, 1, reason: 'read after the write landed');
        await closing;
        failing = false;
        await y.flush();
        expect(sentByY, <String>['unsaved']);
        await y.close();
        expect(queue(), isEmpty);
      });
    }
  });
}
