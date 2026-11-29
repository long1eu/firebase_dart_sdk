// Calls made after `app.delete()` is called but before the close it starts has run (one event
// later, through onDeleteApp) find the instance closed already: Futures fail with
// database-closed, streams end with done, goOnline and goOffline do nothing, and nothing reaches
// the server. A call made before the deletion behaves as at any close.

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_database_dart/firebase_database_dart.dart';
import 'package:firebase_database_dart/testing.dart';
import 'package:test/test.dart';

import 'support/fake_time.dart';
import 'support/harness.dart';

/// Runs [body] on a harness that is online; time is fake.
void _connected(String name, void Function(Harness h) body) {
  test(name, () => fakeTime((FakeTime time) => body(Harness(time))));
}

void main() {
  _connected(
    'a call after app.delete() fails with database-closed and sends nothing',
    (Harness h) {
      final List<String> before = h.server.requests;
      unawaited(h.app.delete());

      h
        ..track('set', h.ref('a').set(1))
        ..track('update', h.ref('a').update(<String, Object?>{'b': 1}))
        ..track('remove', h.ref('a').remove())
        ..trackValue('get', h.ref('a').get())
        ..trackEvent('once', h.ref('a').once())
        ..trackTransaction(
          'transaction',
          h
              .ref('a')
              .runTransaction(h.handler((Object? v) => Transaction.success(1))),
        )
        ..track('keep', h.ref('k').startKeepingSynced())
        ..track('unkeep', h.ref('k').stopKeepingSynced())
        ..track('onDisconnect', h.ref('d').onDisconnect.set(1))
        ..listen('value', h.ref('v').onValue);
      h.settle();

      expect(
        h.log,
        unorderedEquals(<String>[
          'set:E(database-closed)',
          'update:E(database-closed)',
          'remove:E(database-closed)',
          'get:E(database-closed)',
          'once:E(database-closed)',
          'transaction:E(database-closed)',
          'keep:E(database-closed)',
          'unkeep:E(database-closed)',
          'onDisconnect:E(database-closed)',
          'value:done',
        ]),
      );
      expect(h.server.requests, before);
    },
  );

  _connected(
    'a call made before app.delete() fails with database-closed at the close',
    (Harness h) {
      h.track('set', h.ref('a').set(1));
      h.settle();
      expect(h.server.requests, contains('p /a'));

      unawaited(h.app.delete());
      h.settle();

      expect(h.log, <String>['set:E(database-closed)']);
    },
  );

  test(
    'creating a database on an app already deleted throws app-deleted',
    () async {
      final FirebaseApp app = newTestApp();
      await app.delete();
      final Matcher appDeleted = throwsA(
        isA<AppDeletedException>().having(
          (AppDeletedException e) => e.code,
          'code',
          'app-deleted',
        ),
      );

      expect(() => FirebaseDatabase(app), appDeleted);
      expect(() => FirebaseDatabase.emulator(app, port: 9000), appDeleted);
      expect(
        () => databaseWithFakeServer(app, FakeDatabaseServer()),
        appDeleted,
      );
    },
  );

  test('an app outside the registry is never taken for deleted', () {
    fakeTime((FakeTime time) {
      final FakeDatabaseServer server = FakeDatabaseServer();
      final FirebaseDatabase db = databaseWithFakeServer(
        _UnregisteredApp(newTestApp()),
        server,
      );
      final List<String> log = <String>[];
      db
          .ref('a')
          .set(1)
          .then(
            (_) => log.add('set:ok'),
            onError: (Object e) => log.add('set:${errorText(e)}'),
          );
      time.elapse(Duration.zero);

      expect(db.isClosed, isFalse);
      expect(log, isNot(contains('set:E(database-closed)')));
      expect(server.requests, contains(startsWith('p /a')));
      unawaited(db.close());
      time.elapse(Duration.zero);
    });
  });
}

/// An app that is not in the `Firebase` registry, as a test double that implements FirebaseApp
/// is; it forwards what the database reads to a registered app.
final class _UnregisteredApp implements FirebaseApp {
  _UnregisteredApp(this._real);

  final FirebaseApp _real;

  @override
  String get name => 'not-registered';

  @override
  FirebaseOptions get options => _real.options;

  @override
  Stream<String> get onDeleteApp => _real.onDeleteApp;

  @override
  AuthTokenProvider get authProvider => _real.authProvider;

  @override
  AppCheckTokenProvider? get appCheckProvider => _real.appCheckProvider;

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
