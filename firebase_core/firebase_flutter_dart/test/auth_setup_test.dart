// What happens when the stored session cannot be read; the storage the web takes is tested in
// web/initialize_web_test.dart, since it needs a browser.
import 'package:firebase_flutter_dart/firebase_flutter_dart.dart';
import 'package:firebase_flutter_dart/src/auth_setup.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

/// A storage whose read fails, as IndexedDB does while another tab holds it.
class _BusyStorage implements AuthStorage {
  bool busy = true;
  final List<String> writes = <String>[];

  @override
  Future<String?> read(String key) async =>
      busy ? throw StateError('busy: $key') : null;

  @override
  Future<void> write(String key, String? value) async => writes.add(key);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FirebaseApp app;
  late List<String> printed;
  late DebugPrintCallback savedDebugPrint;

  setUp(() {
    printed = <String>[];
    savedDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => printed.add('$message');
    app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'key',
        appId: '1:1:web:1',
        projectId: 'demo-setup',
      ),
      name: 'setup',
    );
  });

  tearDown(() async {
    debugPrint = savedDebugPrint;
    await app.delete();
  });

  test(
    'on the web a session that cannot be read leaves the app signed out',
    () async {
      final _BusyStorage storage = _BusyStorage();
      final FirebaseAuth auth = await createAuth(
        app,
        null,
        web: true,
        storage: storage,
      );
      expect(auth.currentUser, isNull);
      expect(app.authProvider, same(auth));
      // What is stored stays, and the key (it has the API key) is not printed.
      expect(storage.writes, isEmpty);
      expect(printed, hasLength(1));
      expect(printed.single, isNot(contains('busy')));

      storage.busy = false;
      await auth.restore();
      expect(auth.currentUser, isNull);
    },
  );

  test('elsewhere an unknown error of the storage is thrown', () async {
    await expectLater(
      createAuth(app, null, web: false, storage: _BusyStorage()),
      throwsStateError,
    );
  });

  test('on the web an error before the instance exists is thrown', () async {
    await expectLater(
      createAuth(
        app,
        'not a host:port',
        web: true,
        storage: InMemoryAuthStorage(),
      ),
      throwsArgumentError,
    );
    expect(app.authProvider, isNot(isA<FirebaseAuth>()));
  });

  test('an app that already has an Auth instance is refused', () async {
    await createAuth(app, null, web: true, storage: InMemoryAuthStorage());
    await expectLater(
      createAuth(app, null, web: true, storage: InMemoryAuthStorage()),
      throwsA(
        isA<FirebaseAuthException>().having(
          (FirebaseAuthException e) => e.code,
          'code',
          'already-initialized',
        ),
      ),
    );
  });
}
