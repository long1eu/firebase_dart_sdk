// Calls made after `app.delete()` is called but before the close it starts has run (one event
// later, through onDeleteApp) find the instance closed already: Futures fail with
// database-closed, streams end with done, goOnline and goOffline do nothing, and nothing reaches
// the server. A call made before the deletion behaves as at any close.

import 'dart:async';

import 'package:firebase_database_dart/firebase_database_dart.dart';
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
}
