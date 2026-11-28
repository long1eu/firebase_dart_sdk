// Two instances of one app over two IndexedDbKeyValueStores on one database, as two tabs have
// (spec 5.10, 5.16): the second answers from the first's record, and a forced refresh in one
// reaches the other through store.changes.
@TestOn('browser')
@Tags(<String>['browser'])
library;

import 'dart:async';
import 'dart:js_interop';

import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_check_dart/src/token_record.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_installations_dart/web.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import '../support/fakes.dart';
import '../support/rig.dart';

const String _first = 'fake-two-tabs-token-1';
const String _second = 'fake-two-tabs-token-2';

int _databases = 0;

/// A database name that no other test file or earlier run in the same profile uses.
String _databaseName() =>
    'app_check_two_tabs_test_${DateTime.now().microsecondsSinceEpoch}_'
    '${_databases++}';

Future<void> _deleteDatabase(String name) {
  final Completer<void> done = Completer<void>();
  final web.IDBOpenDBRequest request = web.window.indexedDB.deleteDatabase(
    name,
  );
  request.onsuccess = ((web.Event _) => done.complete()).toJS;
  request.onerror = ((web.Event _) => done.complete()).toJS;
  return done.future;
}

/// Polls [store] until [key] has a value: the instance's write is not awaited by anyone.
Future<void> _untilStored(IndexedDbKeyValueStore store, String key) async {
  for (int i = 0; i < 200; i++) {
    if (await store.read(key) != null) {
      return;
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  fail('The record was never written.');
}

/// Two "tabs": one app, one instance installed with its store and client, one private instance
/// with its own store on the same database and a client with an empty script. Both read
/// [clocks].
final class _Tabs {
  _Tabs(this.clocks) {
    final String name = _databaseName();
    firstStore = IndexedDbKeyValueStore(databaseName: name);
    secondStore = IndexedDbKeyValueStore(databaseName: name);
    app = FirebaseApp.withOptions(fakeOptions(), name: uniqueAppName());
    first = FirebaseAppCheck(
      app,
      provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
      store: firstStore,
      autoRefresh: false,
      httpClient: firstClient,
      clock: clocks.wallNow,
      elapsed: clocks.elapsedNow,
      random: fixedRandom(0.5),
    );
    second = FirebaseAppCheck(
      app,
      provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
      store: secondStore,
      autoRefresh: false,
      install: false,
      httpClient: secondClient,
      clock: clocks.wallNow,
      elapsed: clocks.elapsedNow,
      random: fixedRandom(0.5),
    );
    key = recordKey(app);
    addTearDown(() async {
      await first.close();
      await second.close();
      await app.delete();
      await firstStore.close();
      await secondStore.close();
      await _deleteDatabase(name);
    });
  }

  final FakeClocks clocks;
  final ScriptedClient firstClient = ScriptedClient(<ScriptStep>[
    ScriptStep.token(_first),
    ScriptStep.token(_second),
  ]);
  final ScriptedClient secondClient = ScriptedClient();
  late final IndexedDbKeyValueStore firstStore;
  late final IndexedDbKeyValueStore secondStore;
  late final FirebaseApp app;
  late final FirebaseAppCheck first;
  late final FirebaseAppCheck second;
  late final String key;
}

void main() {
  test(
    'the second instance answers from the first one\'s record with no request',
    () async {
      final _Tabs tabs = _Tabs(FakeClocks());

      expect((await tabs.first.getToken()).token, _first);
      await _untilStored(tabs.secondStore, tabs.key);

      final AppCheckToken token = await tabs.second.getToken();
      expect(token.token, _first);
      expect(tabs.secondClient.requests, isEmpty);
      expect(tabs.firstClient.requests, hasLength(1));
    },
  );

  test(
    'a forced refresh in one instance reaches the other through store.changes',
    () async {
      final FakeClocks clocks = FakeClocks();
      final _Tabs tabs = _Tabs(clocks);
      expect((await tabs.first.getToken()).token, _first);
      await _untilStored(tabs.secondStore, tabs.key);
      expect((await tabs.second.getToken()).token, _first);

      final Future<AppCheckToken> reached = tabs.second.onTokenChanged
          .firstWhere((AppCheckToken token) => token.token == _second);
      clocks.advance(const Duration(seconds: 31));
      expect((await tabs.first.getToken(forceRefresh: true)).token, _second);

      // A bound, not a wait: the change arrives as soon as IndexedDB commits.
      expect(
        (await reached.timeout(const Duration(seconds: 10))).token,
        _second,
      );
      expect((await tabs.second.getToken()).token, _second);
      expect(tabs.secondClient.requests, isEmpty);
      expect(tabs.firstClient.requests, hasLength(2));
    },
  );
}
