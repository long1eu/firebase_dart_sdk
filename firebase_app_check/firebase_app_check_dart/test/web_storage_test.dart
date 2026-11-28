// Without a store nothing is written in the browser (spec 5.12): an exchange leaves
// localStorage, sessionStorage and the list of IndexedDB databases as it found them. Compares
// before and after, so a profile that already holds data does not fail it.
@TestOn('browser')
@Tags(<String>['browser'])
library;

import 'dart:js_interop';

import 'package:test/test.dart';
import 'package:web/web.dart' as web;

import 'support/fakes.dart';
import 'support/rig.dart';

Map<String, String?> _snapshot(web.Storage storage) => <String, String?>{
  for (int i = 0; i < storage.length; i++)
    storage.key(i)!: storage.getItem(storage.key(i)!),
};

Future<Set<String>> _databaseNames() async {
  final JSArray<web.IDBDatabaseInfo> databases = await web.window.indexedDB
      .databases()
      .toDart;
  return <String>{
    for (final web.IDBDatabaseInfo info in databases.toDart) info.name,
  };
}

void main() {
  test(
    'with no store, an exchange leaves localStorage, sessionStorage and IndexedDB unchanged',
    () async {
      final Map<String, String?> local = _snapshot(web.window.localStorage);
      final Map<String, String?> session = _snapshot(web.window.sessionStorage);
      final Set<String> databases = await _databaseNames();

      final AppCheckRig rig = AppCheckRig.debug(
        useStore: false,
        script: <ScriptStep>[
          ScriptStep.token(fakeAppCheckToken),
          ScriptStep.token('fake-limited-use-token'),
        ],
      );
      addTearDown(rig.tearDown);
      expect((await rig.appCheck.getToken()).token, fakeAppCheckToken);
      expect(
        (await rig.appCheck.getLimitedUseToken()).token,
        'fake-limited-use-token',
      );
      await rig.appCheck.close();

      expect(_snapshot(web.window.localStorage), local);
      expect(_snapshot(web.window.sessionStorage), session);
      expect(await _databaseNames(), databases);
    },
  );
}
