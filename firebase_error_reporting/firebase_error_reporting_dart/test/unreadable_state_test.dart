// A saved state that cannot be read may hold an opt-out (decided 2026-12-25): the load is tried once more,
// then the reporter stays off, and saves nothing over the unread state, until setCollectionEnabled is called.

import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:test/test.dart';

import 'fakes.dart';

/// A store whose loads can fail.
class _Store implements ErrorReportingStore {
  ErrorReportingState state = ErrorReportingState.empty;

  /// How many of the next loads throw; null for all of them.
  int? failingLoads = 0;
  int loads = 0;
  int saves = 0;

  @override
  Future<ErrorReportingState> load() async {
    loads++;
    final int? left = failingLoads;
    if (left == null) {
      throw StateError('busy');
    }
    if (left > 0) {
      failingLoads = left - 1;
      throw StateError('busy');
    }
    return state;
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

  ErrorReporter create({bool enabledByDefault = true}) => ErrorReporter(
    newApp(),
    service: 'notes',
    transport: ErrorReportingTransport.directWithApiKey('some-api-key'),
    store: store,
    httpClient: server.client,
    onDiagnostic: diagnostics.add,
    options: ErrorReporterOptions(collectionEnabledByDefault: enabledByDefault),
  );

  /// One run of the app: [body], then an error, a flush and a close.
  Future<void> run(
    String error, [
    Future<void> Function(ErrorReporter)? body,
  ]) async {
    final ErrorReporter reporter = create();
    await body?.call(reporter);
    await reporter.recordError(StateError(error), appStack);
    await reporter.flush();
    await reporter.close();
  }

  List<String> get sent => <String>[
    for (final Received r in server.requests) r.message.split('\n').first,
  ];

  Iterable<ReporterDiagnostic> get notRead => diagnostics.where(
    (ReporterDiagnostic d) => d.kind == ReporterDiagnosticKind.stateNotRead,
  );
}

void main() {
  test('a first run, with nothing saved, starts with the default', () async {
    final _Rig rig = _Rig();
    await rig.run('first');
    expect(rig.sent, <Matcher>[contains('Bad state: first')]);
    expect(rig.store.loads, 1);
    expect(rig.diagnostics, isEmpty);

    final _Rig off = _Rig();
    final ErrorReporter reporter = off.create(enabledByDefault: false);
    await reporter.ready;
    expect(reporter.isCollectionEnabled, isFalse);
    await reporter.close();
    expect(off.diagnostics, isEmpty);
  });

  group('a load that fails once', () {
    test('is tried again: the saved opt-out is read', () async {
      final _Rig rig = _Rig()
        ..store.state = ErrorReportingState(collectionEnabled: false)
        ..store.failingLoads = 1;
      await rig.run('a');
      expect(rig.store.loads, 2);
      expect(rig.sent, isEmpty);
      expect(rig.store.state.collectionEnabled, isFalse);
      expect(rig.diagnostics, isEmpty);
    });

    test(
      'is tried again: a reporter that collects goes on as before',
      () async {
        final _Rig rig = _Rig()
          ..store.state = ErrorReportingState(
            user: 'u1',
            collectionEnabled: true,
          )
          ..store.failingLoads = 1;
        await rig.run('a');
        expect(rig.sent, hasLength(1));
        expect(
          (rig.server.requests.single.body['context']!
              as Map<String, Object?>)['user'],
          'u1',
        );
        expect(rig.diagnostics, isEmpty);
      },
    );
  });

  group('a load that keeps failing', () {
    for (final bool? saved in <bool?>[false, true, null]) {
      test('records, sends and saves nothing (saved switch: $saved)', () async {
        final _Rig rig = _Rig()
          ..store.state = ErrorReportingState(
            user: 'alice',
            collectionEnabled: saved,
          )
          ..store.failingLoads = null;
        final ErrorReportingState before = rig.store.state;
        final ErrorReporter reporter = rig.create();
        await reporter.ready;
        expect(reporter.isCollectionEnabled, isFalse);
        await reporter.setUser('bob');
        await reporter.recordError(StateError('private'), appStack);
        await reporter.recordError(StateError('fatal'), appStack, fatal: true);
        expect(reporter.pendingCount, 0);
        await reporter.flush();
        await reporter.close();
        expect(rig.store.loads, 2);
        expect(rig.sent, isEmpty);
        expect(rig.store.saves, 0);
        expect(rig.store.state, same(before));
        // One diagnostic, which says how to recover and quotes nothing of the error.
        expect(rig.notRead, hasLength(1));
        expect(
          rig.notRead.single.message,
          allOf(
            contains('(StateError)'),
            contains('opt-out'),
            contains('setCollectionEnabled'),
            isNot(contains('busy')),
          ),
        );
        expect(rig.diagnostics, hasLength(1));

        // After a restart, with a store that works: the saved choice, untouched.
        rig.store.failingLoads = 0;
        await rig.run('later');
        expect(rig.sent, hasLength(saved == false ? 0 : 1));
        expect(rig.store.state.collectionEnabled, saved);
      });
    }

    test('stays off also when the store works again within the run', () async {
      final _Rig rig = _Rig()
        ..store.state = ErrorReportingState(collectionEnabled: false)
        ..store.failingLoads = 2;
      await rig.run('a', (ErrorReporter r) => r.setUser('u'));
      expect(rig.sent, isEmpty);
      expect(rig.store.saves, 0);
      expect(rig.store.state.collectionEnabled, isFalse);
    });

    test('setCollectionEnabled(true) is the way back, and is saved', () async {
      final _Rig rig = _Rig()
        ..store.state = ErrorReportingState(collectionEnabled: false)
        ..store.failingLoads = null;
      await rig.run('a', (ErrorReporter r) async {
        await r.setCollectionEnabled(true);
        expect(r.isCollectionEnabled, isTrue);
      });
      expect(rig.sent, hasLength(1));
      expect(rig.store.state.collectionEnabled, isTrue);
      expect(rig.notRead, hasLength(1));

      rig.store.failingLoads = 0;
      await rig.run('b');
      expect(rig.sent, hasLength(2));
    });

    test(
      'setCollectionEnabled(false) is saved, and holds after a restart',
      () async {
        final _Rig rig = _Rig()
          ..store.state = ErrorReportingState(collectionEnabled: true)
          ..store.failingLoads = null;
        await rig.run('a', (ErrorReporter r) => r.setCollectionEnabled(false));
        expect(rig.sent, isEmpty);
        expect(rig.store.state.collectionEnabled, isFalse);

        rig.store.failingLoads = 0;
        await rig.run('b');
        expect(rig.sent, isEmpty);
      },
    );

    test('setCollectionEnabled reads once more, and keeps the saved user and '
        'queue when that works', () async {
      // A queue saved by an earlier run.
      final _Rig rig = _Rig();
      final ErrorReporter first = ErrorReporter(
        newApp(),
        service: 'notes',
        transport: ErrorReportingTransport.directWithApiKey('some-api-key'),
        store: rig.store,
        httpClient: Server(<int>[503]).client,
        onDiagnostic: (_) {},
      );
      await first.setUser('alice');
      await first.recordError(StateError('queued'), appStack);
      await first.close();
      expect(rig.store.state.queue, hasLength(1));

      rig.store.failingLoads = 2;
      final ErrorReporter second = rig.create();
      await second.ready;
      expect(second.pendingCount, 0);
      await second.setCollectionEnabled(true);
      expect(second.pendingCount, 1);
      await second.recordError(StateError('new'), appStack);
      await second.flush();
      await second.close();
      expect(rig.sent, <Matcher>[
        contains('Bad state: queued'),
        contains('Bad state: new'),
      ]);
      expect(
        (rig.server.requests.last.body['context']!
            as Map<String, Object?>)['user'],
        'alice',
      );
      expect(rig.store.state.user, 'alice');

      // A user set while the state was unread wins over the saved one.
      rig.store.failingLoads = 2;
      final ErrorReporter third = rig.create();
      await third.setUser('bob');
      await third.setCollectionEnabled(true);
      await third.close();
      expect(rig.store.state.user, 'bob');
    });
  });

  group('a saved state that is not valid', () {
    test('a switch that is not a boolean is not "never set"', () {
      for (final Object? value in <Object?>['no', 0, 'false', <Object?>[]]) {
        expect(
          () => ErrorReportingState.fromJson(<String, Object?>{
            'version': 1,
            'collectionEnabled': value,
            'queue': const <Object?>[],
          }),
          throwsFormatException,
          reason: '$value',
        );
      }
    });

    test(
      'other parts that cannot be read do not turn collection off',
      () async {
        final ErrorReportingState state = ErrorReportingState.fromJson(
          const <String, Object?>{
            'version': 1,
            'user': 7,
            'collectionEnabled': true,
            'queue': <Object?>[
              'not an event',
              <String, Object?>{'eventTime': 12},
            ],
          },
        );
        expect(state.collectionEnabled, isTrue);
        expect(state.user, isNull);
        expect(state.queue, isEmpty);
        expect(
          ErrorReportingState.fromJson(const <String, Object?>{
            'version': 1,
            'queue': 'none',
          }).collectionEnabled,
          isNull,
        );

        final _Rig rig = _Rig()..store.state = state;
        await rig.run('a');
        expect(rig.sent, hasLength(1));
        expect(rig.diagnostics, isEmpty);
      },
    );
  });
}
