// setCollectionEnabled on a state that could not be read reads it once more. These tests hold that read open:
// the calls made meanwhile share it, the last of them wins, and a reporter closed meanwhile saves nothing
// that turns collection on.

import 'dart:async';

import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:test/test.dart';

import 'fakes.dart';

/// A store whose first [failing] loads throw and whose later loads, while [held], wait in [waiting] for the
/// test to answer them: with a state, or with null to make them throw.
class _Store implements ErrorReportingStore {
  ErrorReportingState state = ErrorReportingState.empty;
  int failing = 0;
  bool held = false;
  final List<Completer<ErrorReportingState?>> waiting =
      <Completer<ErrorReportingState?>>[];
  int loads = 0;
  int saves = 0;

  @override
  Future<ErrorReportingState> load() async {
    loads++;
    if (failing > 0) {
      failing--;
      throw StateError('busy');
    }
    if (!held) {
      return state;
    }
    final Completer<ErrorReportingState?> answer =
        Completer<ErrorReportingState?>();
    waiting.add(answer);
    return await answer.future ?? (throw StateError('busy'));
  }

  @override
  Future<void> save(ErrorReportingState state) async {
    saves++;
    this.state = state;
  }
}

class _Rig {
  final _Store store = _Store();
  final Server server = Server();
  final List<ReporterDiagnostic> diagnostics = <ReporterDiagnostic>[];

  ErrorReporter create() => ErrorReporter(
    newApp(),
    service: 'notes',
    transport: ErrorReportingTransport.directWithApiKey('some-api-key'),
    store: store,
    httpClient: server.client,
    onDiagnostic: diagnostics.add,
  );

  /// A reporter whose state could not be read, on a store that holds its next loads.
  Future<ErrorReporter> unread() async {
    store.failing = 2;
    final ErrorReporter reporter = create();
    await reporter.ready;
    expect(reporter.isCollectionEnabled, isFalse);
    store.held = true;
    return reporter;
  }

  /// Saves a state with the user `alice`, the switch [enabled] and one queued event.
  Future<void> saveQueue({bool? enabled}) async {
    final ErrorReporter first = ErrorReporter(
      newApp(),
      service: 'notes',
      transport: ErrorReportingTransport.directWithApiKey('some-api-key'),
      store: store,
      httpClient: Server(<int>[503]).client,
      onDiagnostic: (_) {},
    );
    if (enabled != null) {
      await first.setCollectionEnabled(enabled);
    }
    await first.setUser('alice');
    await first.recordError(StateError('queued'), appStack);
    await first.close();
    expect(store.state.queue, hasLength(1));
    store.saves = 0;
  }

  List<String> get sent => <String>[
    for (final Received r in server.requests) r.message.split('\n').first,
  ];
}

void main() {
  group('setCollectionEnabled while the state is read again', () {
    for (final bool readable in <bool>[true, false]) {
      test('the last call wins, whichever read answers first '
          '(readable: $readable)', () async {
        final _Rig rig = _Rig();
        await rig.saveQueue(enabled: true);
        final ErrorReporter reporter = await rig.unread();
        final ErrorReportingState saved = rig.store.state;

        final Future<void> on = reporter.setCollectionEnabled(true);
        final Future<void> off = reporter.setCollectionEnabled(false);
        await pumpEventQueue();
        // The newest read first, then the older ones.
        for (final Completer<ErrorReportingState?> answer
            in rig.store.waiting.reversed.toList()) {
          answer.complete(readable ? saved : null);
          await pumpEventQueue();
        }
        await on;
        await off;

        expect(reporter.isCollectionEnabled, isFalse);
        expect(reporter.pendingCount, 0);
        expect(rig.store.state.collectionEnabled, isFalse);
        expect(rig.store.state.queue, isEmpty);
        await reporter.recordError(StateError('private'), appStack);
        await reporter.flush();
        await reporter.close();
        expect(rig.sent, isEmpty);
        expect(rig.store.state.collectionEnabled, isFalse);
      });
    }

    test('off, then on: on wins, and the calls share one read', () async {
      final _Rig rig = _Rig()
        ..store.state = ErrorReportingState(
          user: 'alice',
          collectionEnabled: false,
        );
      final ErrorReporter reporter = await rig.unread();
      final ErrorReportingState saved = rig.store.state;
      final int loads = rig.store.loads;

      final Future<void> off = reporter.setCollectionEnabled(false);
      final Future<void> on = reporter.setCollectionEnabled(true);
      await pumpEventQueue();
      expect(rig.store.loads, loads + 1);
      rig.store.waiting.single.complete(saved);
      await off;
      await on;

      expect(reporter.isCollectionEnabled, isTrue);
      expect(rig.store.state.collectionEnabled, isTrue);
      expect(rig.store.state.user, 'alice');
      await reporter.close();
    });

    test('two calls that turn it on queue each saved report once', () async {
      final _Rig rig = _Rig();
      await rig.saveQueue();
      final ErrorReporter reporter = await rig.unread();
      final ErrorReportingState saved = rig.store.state;

      final Future<void> one = reporter.setCollectionEnabled(true);
      final Future<void> two = reporter.setCollectionEnabled(true);
      await pumpEventQueue();
      for (final Completer<ErrorReportingState?> answer
          in rig.store.waiting.toList()) {
        answer.complete(saved);
        await pumpEventQueue();
      }
      await one;
      await two;

      await reporter.flush();
      await reporter.close();
      expect(rig.sent, <Matcher>[contains('Bad state: queued')]);
    });

    test('a reporter closed meanwhile does not turn collection on over the '
        'opt-out of a newer reporter', () async {
      final _Rig rig = _Rig();
      await rig.saveQueue(enabled: true);
      final ErrorReporter old = await rig.unread();
      final ErrorReportingState saved = rig.store.state;

      final Future<void> on = old.setCollectionEnabled(true);
      await pumpEventQueue();
      // The read does not answer: close gives up on it.
      await old.close(timeout: const Duration(milliseconds: 20));

      rig.store.held = false;
      final ErrorReporter newer = rig.create();
      await newer.setCollectionEnabled(false);
      expect(rig.store.state.collectionEnabled, isFalse);
      expect(rig.store.state.queue, isEmpty);
      final int saves = rig.store.saves;

      rig.store.waiting.single.complete(saved);
      await on;
      await pumpEventQueue();

      expect(old.isCollectionEnabled, isFalse);
      expect(old.pendingCount, 0);
      expect(rig.store.saves, saves);
      expect(rig.store.state.collectionEnabled, isFalse);
      expect(rig.store.state.queue, isEmpty);
      // Nor by a call after the close.
      await old.setCollectionEnabled(true);
      await old.setUser('bob');
      await old.recordError(StateError('late'), appStack);
      await old.flush();
      expect(rig.store.saves, saves);
      expect(rig.store.state.collectionEnabled, isFalse);
      expect(rig.sent, isEmpty);
      await newer.close();
    });

    test('an opt-out given before the close is still saved', () async {
      final _Rig rig = _Rig();
      await rig.saveQueue(enabled: true);
      final ErrorReporter reporter = await rig.unread();
      final ErrorReportingState saved = rig.store.state;

      final Future<void> off = reporter.setCollectionEnabled(false);
      await pumpEventQueue();
      await reporter.close(timeout: const Duration(milliseconds: 20));
      rig.store.waiting.single.complete(saved);
      await off;

      expect(rig.store.state.collectionEnabled, isFalse);
      expect(rig.store.state.queue, isEmpty);
      expect(rig.sent, isEmpty);
    });

    test('close waits for the read, so the choice before it is saved and the '
        'queue sent', () async {
      final _Rig rig = _Rig();
      await rig.saveQueue();
      final ErrorReporter reporter = await rig.unread();
      final ErrorReportingState saved = rig.store.state;

      final Future<void> on = reporter.setCollectionEnabled(true);
      final Future<void> closed = reporter.close();
      await pumpEventQueue();
      rig.store.waiting.single.complete(saved);
      await on;
      await closed;

      expect(rig.sent, <Matcher>[contains('Bad state: queued')]);
      expect(rig.store.state.collectionEnabled, isTrue);
      expect(rig.store.state.queue, isEmpty);
    });

    test('errors and the user follow the calls made before them', () async {
      final _Rig rig = _Rig();
      await rig.saveQueue();
      final ErrorReporter reporter = await rig.unread();
      final ErrorReportingState saved = rig.store.state;

      // Before any choice: not recorded, and it does not wait for one.
      await reporter.recordError(StateError('before'), appStack);
      final Future<void> on = reporter.setCollectionEnabled(true);
      final Future<void> kept = reporter.recordError(
        StateError('after on'),
        appStack,
      );
      final Future<void> user = reporter.setUser('bob');
      final Future<void> off = reporter.setCollectionEnabled(false);
      final Future<void> dropped = reporter.recordError(
        StateError('after off'),
        appStack,
      );
      final Future<void> onAgain = reporter.setCollectionEnabled(true);
      final Future<void> flushed = reporter.flush();
      await pumpEventQueue();
      rig.store.waiting.single.complete(saved);
      await Future.wait(<Future<void>>[
        on,
        kept,
        user,
        off,
        dropped,
        onAgain,
        flushed,
      ]);
      await reporter.flush();
      await reporter.close();

      expect(rig.sent, <Matcher>[
        contains('Bad state: queued'),
        contains('Bad state: after on'),
      ]);
      expect(rig.store.state.user, 'bob');
      expect(rig.store.state.collectionEnabled, isTrue);
      expect(
        rig.diagnostics.where(
          (ReporterDiagnostic d) =>
              d.kind == ReporterDiagnosticKind.stateNotRead,
        ),
        hasLength(1),
      );
    });
  });
}
