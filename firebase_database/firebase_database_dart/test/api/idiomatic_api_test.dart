// The non-breaking additions of the idiomatic-Dart round: FirebaseDatabase.emulator and
// emulatorFromEnvironment, isClosed, Query.startKeepingSynced and stopKeepingSynced, the sealed
// Transaction, and the public constructors of DatabaseEvent and TransactionResult. The deprecated
// members they replace are checked to delegate to them.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart';
import 'package:test/test.dart';

import 'support/fake_time.dart';
import 'support/harness.dart';

const String _child = 'test/api/support/print_emulator_from_environment.dart';

/// What the child process prints: the databaseUrl of `emulatorFromEnvironment`, null, or the
/// ArgumentError it threw.
Future<Object?> _readInChild(String? value) async {
  final ProcessResult result = await Process.run(
    Platform.resolvedExecutable,
    <String>[_child],
    environment: <String, String>{'FIREBASE_DATABASE_EMULATOR_HOST': ?value},
    includeParentEnvironment: false,
  );
  expect(result.exitCode, 0, reason: '${result.stderr}');
  return jsonDecode((result.stdout as String).trim());
}

String _url(FirebaseDatabase db) => db.databaseUrl.toString();

void main() {
  group('FirebaseDatabase.emulator', () {
    test('connects to host and port, with the namespace of the URL', () {
      fakeTime((FakeTime time) {
        final FirebaseDatabase db = FirebaseDatabase.emulator(
          newTestApp(),
          host: '10.0.2.2',
          port: 9000,
          databaseUrl: 'http://localhost:9000?ns=demo',
        );
        expect(_url(db), 'http://10.0.2.2:9000?ns=demo');
      });
    });

    test(
      'host defaults to localhost, the namespace to the default database',
      () {
        fakeTime((FakeTime time) {
          final FirebaseDatabase db = FirebaseDatabase.emulator(
            newTestApp(),
            port: 9100,
          );
          expect(
            _url(db),
            'http://localhost:9100?ns=test-project-default-rtdb',
          );
        });
      },
    );

    test('an IPv6 host is given without brackets, or with them', () {
      fakeTime((FakeTime time) {
        expect(
          _url(
            FirebaseDatabase.emulator(newTestApp(), host: '::1', port: 9000),
          ),
          'http://[::1]:9000?ns=test-project-default-rtdb',
        );
        expect(
          _url(
            FirebaseDatabase.emulator(newTestApp(), host: '[::1]', port: 9000),
          ),
          'http://[::1]:9000?ns=test-project-default-rtdb',
        );
      });
    });

    test('the same target as the deprecated emulatorHost', () {
      fakeTime((FakeTime time) {
        expect(
          _url(
            // ignore: deprecated_member_use_from_same_package
            FirebaseDatabase(newTestApp(), emulatorHost: '127.0.0.1:9100'),
          ),
          _url(
            FirebaseDatabase.emulator(
              newTestApp(),
              host: '127.0.0.1',
              port: 9100,
            ),
          ),
        );
      });
    });

    test('a port out of range or a bad host throws an ArgumentError', () {
      fakeTime((FakeTime time) {
        Matcher refused(String name) =>
            throwsA(isA<ArgumentError>().having((e) => e.name, 'name', name));
        expect(
          () => FirebaseDatabase.emulator(newTestApp(), port: 0),
          refused('port'),
        );
        expect(
          () => FirebaseDatabase.emulator(newTestApp(), port: 65536),
          refused('port'),
        );
        expect(
          () => FirebaseDatabase.emulator(newTestApp(), host: '', port: 9000),
          refused('host'),
        );
        expect(
          () => FirebaseDatabase.emulator(
            newTestApp(),
            host: 'localhost:9000',
            port: 9000,
          ),
          refused('host'),
        );
        expect(
          () =>
              FirebaseDatabase.emulator(newTestApp(), host: 'a b', port: 9000),
          refused('host'),
        );
      });
    });

    test('takes a mock user token; an empty one throws', () {
      fakeTime((FakeTime time) {
        final FirebaseApp app = newTestApp();
        expect(
          () => FirebaseDatabase.emulator(
            app,
            port: 9000,
            mockUserToken: mockUserTokenFor('ada', projectId: 'test-project'),
          ),
          returnsNormally,
        );
        expect(
          () => FirebaseDatabase.emulator(app, port: 9000, mockUserToken: ''),
          throwsA(
            isA<ArgumentError>().having((e) => e.name, 'name', 'mockUserToken'),
          ),
        );
      });
    });
  });

  group('FirebaseDatabase.emulatorFromEnvironment', () {
    test('reads FIREBASE_DATABASE_EMULATOR_HOST', () async {
      expect(
        await _readInChild('127.0.0.1:9000'),
        'http://127.0.0.1:9000?ns=demo-env-default-rtdb',
      );
      expect(
        await _readInChild(' [::1]:9100 '),
        'http://[::1]:9100?ns=demo-env-default-rtdb',
      );
    });

    test('is null when the variable is not set or blank', () async {
      expect(await _readInChild(null), isNull);
      expect(await _readInChild('  '), isNull);
    });

    test(
      'throws an ArgumentError naming the variable for a value that is not host:port',
      () async {
        expect(
          await _readInChild('localhost'),
          'ArgumentError(FIREBASE_DATABASE_EMULATOR_HOST)',
        );
      },
    );
  });

  group('isClosed', () {
    test('turns true at close', () {
      fakeTime((FakeTime time) {
        final FirebaseDatabase db = FirebaseDatabase.emulator(
          newTestApp(),
          port: 9000,
        );
        expect(db.isClosed, isFalse);
        final Future<void> closing = db.close();
        expect(db.isClosed, isTrue);
        expect(db.close(), same(closing));
        time.flushMicrotasks();
      });
    });

    test('counts a deleted app at once', () {
      fakeTime((FakeTime time) {
        final FirebaseApp app = newTestApp();
        final FirebaseDatabase db = FirebaseDatabase.emulator(app, port: 9000);
        app.delete();
        expect(db.isClosed, isTrue);
        time.flushMicrotasks();
      });
    });
  });

  group('startKeepingSynced and stopKeepingSynced', () {
    void scenario(String name, void Function(Harness h) body) {
      test(name, () {
        fakeTime((FakeTime time) => body(Harness(time)));
      });
    }

    scenario('start sends one listen, stop removes it', (Harness h) {
      h.ref('a').startKeepingSynced();
      h.ref('a').startKeepingSynced();
      h.settle();
      expect(h.server.requests.where((String r) => r == 'q /a'), hasLength(1));
      h.ref('a').stopKeepingSynced();
      h.settle();
      expect(h.server.requests.last, 'n /a');
    });

    scenario('the deprecated keepSynced delegates to them', (Harness h) {
      // ignore: deprecated_member_use_from_same_package
      h.ref('a').keepSynced(true);
      h.settle();
      expect(h.server.requests.last, 'q /a');
      // ignore: deprecated_member_use_from_same_package
      h.ref('a').keepSynced(false);
      h.settle();
      expect(h.server.requests.last, 'n /a');
    });

    scenario('a .info path throws at the call, naming the member', (Harness h) {
      Matcher names(String method) => throwsA(
        isA<ArgumentError>().having(
          (ArgumentError e) => e.message,
          'message',
          "$method() can't be called on .info paths.",
        ),
      );
      expect(
        () => h.ref('.info/connected').startKeepingSynced(),
        names('startKeepingSynced'),
      );
      expect(
        () => h.ref('.info/connected').stopKeepingSynced(),
        names('stopKeepingSynced'),
      );
    });
  });

  group('Transaction', () {
    test('success and abort are the two subtypes', () {
      String describe(Transaction t) => switch (t) {
        TransactionSuccess(:final Object? value, :final Object? priority) =>
          'success $value $priority',
        TransactionAbort() => 'abort',
      };
      expect(
        describe(const Transaction.success(1, priority: 2)),
        'success 1 2',
      );
      expect(describe(const TransactionSuccess(3)), 'success 3 null');
      expect(describe(const Transaction.abort()), 'abort');
      expect(const Transaction.abort(), same(const TransactionAbort()));
    });

    test('a TransactionSuccess commits and a TransactionAbort does not', () {
      fakeTime((FakeTime time) {
        final Harness h = Harness(time);
        h.listenAnswered('S', h.ref('a').onValue, 'a', 1);
        h.log.clear();
        h.trackTransaction(
          'T',
          h
              .ref('a')
              .runTransaction(
                (Object? value) => TransactionSuccess((value! as int) + 1),
              ),
        );
        h.settle();
        h.server.ackLastWrite();
        h.settle();
        expect(h.named('T'), <String>['T:committed(2)']);
        h.trackTransaction(
          'U',
          h
              .ref('a')
              .runTransaction((Object? value) => const TransactionAbort()),
        );
        h.settle();
        expect(h.named('U'), <String>['U:aborted(2)']);
      });
    });
  });

  group('public constructors', () {
    test('DatabaseEvent and TransactionResult keep their fields', () {
      fakeTime((FakeTime time) {
        final Harness h = Harness(time);
        DataSnapshot? snapshot;
        h.ref('a').onValue.listen((DatabaseEvent e) => snapshot = e.snapshot);
        h.settle();
        h.server.answerListen('/a', 1);
        h.settle();
        final DataSnapshot s = snapshot!;
        final DatabaseEvent event = DatabaseEvent(
          type: DatabaseEventType.childAdded,
          snapshot: s,
          previousChildKey: 'z',
        );
        expect(event.type, DatabaseEventType.childAdded);
        expect(event.snapshot, same(s));
        expect(event.previousChildKey, 'z');
        expect(
          DatabaseEvent(
            type: DatabaseEventType.value,
            snapshot: s,
          ).previousChildKey,
          isNull,
        );
        final TransactionResult result = TransactionResult(
          committed: true,
          snapshot: s,
        );
        expect(result.committed, isTrue);
        expect(result.snapshot, same(s));
      });
    });
  });
}
