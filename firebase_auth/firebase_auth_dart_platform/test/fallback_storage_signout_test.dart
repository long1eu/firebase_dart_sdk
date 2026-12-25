// A sign-out the storage of the app refuses, behind FallbackStorage: it is thrown, never reported as done, and
// the session of another account is not left in the storage by a write that stayed in memory.
//
// Everything is real but the store: FirebaseAuth of `firebase_auth` over this package (so the errors are the ones
// its `guard` lets through), the real client, the real FallbackStorage that `forApp` builds, and the fake backend
// of the other tests. The store is the part under test, so it is the one fake: a map with a switch per operation.
// Where a real storage can be made to fail it is used instead: a FileAuthStorage in a directory made read-only.
// The default storage with its marker (the real SecureDefaultStorage over a fake of the plugin's channel) has
// its storage cases in secure_default_storage_test.dart, and the ones that need the client in the last groups
// here.
//
// A restart is a deleted app and a new one of the same name: a new client and a new FallbackStorage over the same
// store. It happens inside one process, so the client's order of the storage calls per key (a static of the
// client) outlives it; a real restart starts with none. That is harmless here: the new FallbackStorage is a new
// item for the client, so nothing it knew about the old one applies.
//
// The tabs of a browser are clients on one storage key over one store that reports the writes of the others, each
// with its own FallbackStorage, as each tab's `forApp` builds it.

import 'dart:async';
import 'dart:io';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_dart_platform/src/secure_default_storage.dart';
import 'package:firebase_auth_dart_platform/src/storage.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthPersistence, AuthStorage, FileAuthStorage, ObservableAuthStorage;
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    as dart_auth
    show FirebaseAuth, User;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

import 'fake_backend.dart';
import 'fake_secure_store.dart';

import 'fakes.dart';

const String _apiKey = 'AIzaApiKeyKeptOutOfTheLogs';
const String _uidAnon = 'anon-user';
const String _uidA = 'uid-of-a@example.com';
const String _uidB = 'uid-of-b@example.com';
const String _uidC = 'uid-of-c@example.com';

const FirebaseOptions _options = FirebaseOptions(
  apiKey: _apiKey,
  appId: '1:1:web:1',
  messagingSenderId: '1',
  projectId: 'demo-unit',
);

/// What the fake store throws: not a FileSystemException, so `guard` passes it on as it is.
class _Refused implements Exception {
  const _Refused(this.operation);

  final String operation;

  @override
  String toString() => 'refused $operation, with a secret: refresh:$_uidA';
}

/// The store: a map, the calls it received (`read`, `write`, `delete`), a switch per operation that makes it
/// throw without storing anything, and a hold for the next call.
class _Store implements AuthStorage {
  final Map<String, String> values = <String, String>{};
  final List<String> calls = <String>[];
  bool failWrites = false;
  bool failDeletes = false;

  Completer<void>? _hold;
  Completer<void>? _entered;

  /// Holds the next call until the returned completer completes; [entered] completes when it arrived.
  Completer<void> holdNext() {
    _entered = Completer<void>();
    return _hold = Completer<void>();
  }

  Future<void> get entered => _entered!.future;

  int count(String call) => calls.where((String c) => c == call).length;

  /// The uid of the stored session of [key], or null.
  String? uidOf(String key) {
    final String? value = values[key];
    if (value == null) {
      return null;
    }
    for (final String uid in <String>[_uidA, _uidB, _uidAnon]) {
      if (value.contains('"uid":"$uid"')) {
        return uid;
      }
    }
    return '?';
  }

  @override
  Future<String?> read(String key) async {
    calls.add('read');
    return values[key];
  }

  @override
  Future<void> write(String key, String? value) async {
    calls.add(value == null ? 'delete' : 'write');
    final Completer<void>? hold = _hold;
    if (hold != null) {
      _hold = null;
      _entered!.complete();
      await hold.future;
    }
    if (value == null) {
      if (failDeletes) {
        throw const _Refused('delete');
      }
      values.remove(key);
      return;
    }
    if (failWrites) {
      throw const _Refused('write');
    }
    values[key] = value;
  }
}

/// [_Store] as a storage of a browser: [changed] tells the listeners that something else wrote the key, and
/// [tab] gives one tab's view of it, which tells the other tabs about its own writes.
class _BrowserStore extends _Store {
  final List<_Tab> _tabs = <_Tab>[];

  _Tab tab() {
    final _Tab tab = _Tab(this);
    _tabs.add(tab);
    return tab;
  }

  /// Another tab (not one of [tab]) stored [value] under [key].
  void changed(String key, String? value) {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
    _tell(null, key);
  }

  void _tell(_Tab? writer, String key) {
    for (final _Tab tab in _tabs) {
      if (!identical(tab, writer)) {
        tab._changes.add(key);
      }
    }
  }
}

class _Tab implements ObservableAuthStorage {
  _Tab(this._store);

  final _BrowserStore _store;
  final StreamController<String> _changes = StreamController<String>.broadcast(
    sync: true,
  );

  /// The change events this tab was sent.
  int events = 0;

  @override
  Future<String?> read(String key) => _store.read(key);

  @override
  Future<void> write(String key, String? value) async {
    await _store.write(key, value);
    _store._tell(this, key);
  }

  @override
  Future<({bool written, String? existing})> writeIf(
    String key,
    String value,
    bool Function(String? existing) replaces,
  ) => writeIfByReadThenWrite(this, key, value, replaces);

  @override
  Stream<void> changes(String key) => _changes.stream
      .where((String changed) => changed == key)
      .map((_) => events++);
}

final Map<String, AuthStorage> _storageOf = <String, AuthStorage>{};
final FakeBackend _backend = FakeBackend();
int _apps = 0;

String _keyOf(String name) => 'firebase_auth_providers_dart:$_apiKey:$name';

/// A FirebaseAuth of a new app (or of the next run of the app [name]) over [storage], after its restore.
Future<FirebaseAuth> _start(AuthStorage storage, {String? name}) async {
  final String appName = name ?? 'signout${_apps++}';
  _storageOf[appName] = storage;
  final FirebaseApp app = await Firebase.initializeApp(
    name: appName,
    options: _options,
  );
  final FirebaseAuth auth = FirebaseAuth.instanceFor(app: app);
  await auth.authStateChanges().first;
  return auth;
}

/// The next run of the app of [auth]: a new client and a new FallbackStorage over the same store.
Future<FirebaseAuth> _restart(FirebaseAuth auth) async {
  final String name = auth.app.name;
  final AuthStorage storage = _storageOf[name]!;
  await auth.app.delete();
  return _start(storage, name: name);
}

/// From now on the backend answers a token refresh with a new refresh token, so that the client stores the
/// session again (a refresh that keeps the refresh token writes nothing).
void _rotateRefreshTokens() {
  int serial = 1000;
  _backend.override = (http.Request request) {
    if (request.url.host != 'securetoken.googleapis.com') {
      return null;
    }
    final String uid = request.bodyFields['refresh_token']!.split(':')[1];
    serial++;
    return jsonResponse(<String, Object?>{
      'id_token': idToken(uid, serial: serial),
      'refresh_token': 'refresh:$uid:$serial',
      'expires_in': '3600',
      'user_id': uid,
    });
  };
}

Future<void> _settle() async {
  for (int i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Matcher get _throwsRefusedDelete => throwsA(
  isA<_Refused>().having((_Refused e) => e.operation, 'operation', 'delete'),
);

Matcher _throwsAuthCode(String code) => throwsA(
  isA<FirebaseAuthException>().having(
    (FirebaseAuthException e) => e.code,
    'code',
    code,
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> printed;
  late DebugPrintCallback savedDebugPrint;

  setUpAll(() {
    FirebaseAuthDart.use(
      storageFor: (FirebaseApp app) => _storageOf[app.name]!,
      httpClient: _backend.client,
      useDartCore: true,
    );
  });

  setUp(() {
    _backend.override = null;
    printed = <String>[];
    savedDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => printed.add('$message');
  });

  tearDown(() {
    debugPrint = savedDebugPrint;
    expect(_backend.unhandled, isEmpty);
  });

  void expectNoSecretPrinted() {
    for (final String line in printed) {
      expect(line, isNot(contains('refresh:')));
      expect(line, isNot(contains(_apiKey)));
      expect(line, isNot(contains('secret')));
    }
  }

  group('path A: the storage refuses the delete of a sign-out', () {
    test(
      'signOut throws the error of the storage with the user signed out in memory; a second signOut '
      'deletes',
      () async {
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        final String key = _keyOf(auth.app.name);
        await auth.signInAnonymously();
        expect(store.uidOf(key), _uidAnon);
        final List<String?> states = <String?>[];
        final StreamSubscription<User?> s = auth
            .authStateChanges()
            .skip(1)
            .listen((User? user) => states.add(user?.uid));

        store.failDeletes = true;
        await expectLater(auth.signOut(), _throwsRefusedDelete);
        await _settle();
        expect(auth.currentUser, isNull);
        expect(states, <String?>[null]);
        expect(store.uidOf(key), _uidAnon, reason: 'the store kept it');
        expect(
          printed,
          isEmpty,
          reason: 'not the line of a kept-in-memory write',
        );

        // Still refused: it throws again, with nobody signed in.
        await expectLater(auth.signOut(), _throwsRefusedDelete);

        store.failDeletes = false;
        await auth.signOut();
        expect(store.uidOf(key), isNull);
        final int calls = store.calls.length;
        await auth.signOut();
        expect(store.calls, hasLength(calls), reason: 'settled');

        expect((await _restart(auth)).currentUser, isNull);
        await s.cancel();
      },
    );

    test(
      'two signOut calls at once: both throw, and neither reports the sign-out as done',
      () async {
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        final String key = _keyOf(auth.app.name);
        await auth.signInAnonymously();

        store.failDeletes = true;
        final Future<void> first = auth.signOut();
        final Future<void> second = auth.signOut();
        await Future.wait(<Future<void>>[
          expectLater(first, _throwsRefusedDelete),
          expectLater(second, _throwsRefusedDelete),
        ]);
        expect(auth.currentUser, isNull);
        expect(store.uidOf(key), _uidAnon, reason: 'the store kept it');

        store.failDeletes = false;
        await auth.signOut();
        expect(store.uidOf(key), isNull);
      },
    );

    test(
      'a signOut issued while the delete of another is held in the store throws with it',
      () async {
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        final String key = _keyOf(auth.app.name);
        await auth.signInAnonymously();

        store.failDeletes = true;
        final Completer<void> release = store.holdNext();
        final Future<void> first = auth.signOut();
        await store.entered;
        final Future<void> second = auth.signOut();
        await _settle();
        release.complete();
        await Future.wait(<Future<void>>[
          expectLater(first, _throwsRefusedDelete),
          expectLater(second, _throwsRefusedDelete),
        ]);
        expect(store.uidOf(key), _uidAnon);

        store.failDeletes = false;
        await auth.signOut();
        expect(store.uidOf(key), isNull);
      },
    );

    test(
      'restore on the same client deletes instead of loading (while it fails: throws and loads '
      'nothing)',
      () async {
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        final String key = _keyOf(auth.app.name);
        await auth.signInAnonymously();
        store.failDeletes = true;
        await expectLater(auth.signOut(), _throwsRefusedDelete);

        final dart_auth.FirebaseAuth client = FirebaseAuthDart.userAuthFor(
          auth.app,
        );
        await expectLater(client.restore(), _throwsRefusedDelete);
        expect(auth.currentUser, isNull);

        store.failDeletes = false;
        await client.restore();
        expect(auth.currentUser, isNull);
        expect(store.uidOf(key), isNull);
      },
    );

    test(
      'the store recovers while the delete is held in it: the sign-out is done',
      () async {
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        final String key = _keyOf(auth.app.name);
        await auth.signInAnonymously();
        store.failDeletes = true;
        final Completer<void> release = store.holdNext();
        // The delete is in the store, held, when the storage recovers: it still fails or not by what the store
        // says when it lands, and the outcome is told as it is.
        final Future<void> signOut = auth.signOut();
        await store.entered;
        store.failDeletes = false;
        release.complete();
        await signOut;
        expect(auth.currentUser, isNull);
        expect(store.uidOf(key), isNull);
      },
    );

    test(
      'KNOWN GAP: the app ends before a retry succeeds, and the next start restores the session',
      () async {
        // Nothing outside the store remembers the sign-out (no marker here; the default storage on Linux, macOS
        // and Windows has one). A durable mark for the other storages would turn this into "signed out".
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        await auth.signInAnonymously();
        store.failDeletes = true;
        await expectLater(auth.signOut(), _throwsRefusedDelete);
        store.failDeletes = false;
        expect((await _restart(auth)).currentUser?.uid, _uidAnon);
      },
    );

    test(
      'a real FileAuthStorage in a directory made read-only: internal-error, then a restart signed out',
      () async {
        final Directory dir = Directory.systemTemp.createTempSync(
          'fallback_signout',
        );
        void chmod(String mode) => expect(
          Process.runSync('chmod', <String>[mode, dir.path]).exitCode,
          0,
        );
        addTearDown(() {
          chmod('700');
          dir.deleteSync(recursive: true);
        });
        final String path = '${dir.path}/sessions.json';
        final FirebaseAuth auth = await _start(FileAuthStorage(path));
        final String key = _keyOf(auth.app.name);
        await auth.signInAnonymously();
        expect(await FileAuthStorage(path).read(key), contains(_uidAnon));

        chmod('500');
        await expectLater(auth.signOut(), _throwsAuthCode('internal-error'));
        expect(auth.currentUser, isNull);
        expect(await FileAuthStorage(path).read(key), contains(_uidAnon));

        chmod('700');
        await auth.signOut();
        expect(await FileAuthStorage(path).read(key), isNull);
        expect((await _restart(auth)).currentUser, isNull);
      },
      // No chmod on Windows; root writes to a read-only directory.
      skip: Platform.isWindows || Platform.environment['USER'] == 'root',
    );
  });

  group('path B: after a write that stayed in memory', () {
    test(
      'a failed token-refresh write of the same user deletes nothing; the sign-out then reaches the '
      'store',
      () async {
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        final String key = _keyOf(auth.app.name);
        await auth.signInAnonymously();
        final String stored = store.values[key]!;

        _rotateRefreshTokens();
        store.failWrites = true;
        await auth.currentUser!.getIdToken(true);
        expect(printed, hasLength(1));
        expect(printed.single, contains('kept in memory'));
        expect(printed.single, isNot(contains('earlier session')));
        expect(
          store.count('delete'),
          0,
          reason: 'the store holds the same user',
        );
        expect(store.values[key], stored);

        store.failWrites = false;
        await auth.signOut();
        expect(store.count('delete'), 1);
        expect(store.uidOf(key), isNull);
        expect((await _restart(auth)).currentUser, isNull);
        expectNoSecretPrinted();
      },
    );

    test(
      'in memory mode the store refuses the delete too: signOut throws, and a second one deletes',
      () async {
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        final String key = _keyOf(auth.app.name);
        await auth.signInAnonymously();
        _rotateRefreshTokens();
        store.failWrites = true;
        await auth.currentUser!.getIdToken(true);

        store.failDeletes = true;
        await expectLater(auth.signOut(), _throwsRefusedDelete);
        expect(auth.currentUser, isNull);
        expect(store.uidOf(key), _uidAnon);

        store.failDeletes = false;
        await auth.signOut();
        expect(store.uidOf(key), isNull);
        expect((await _restart(auth)).currentUser, isNull);
      },
    );

    test(
      'another account signs in and its write fails: the stored account is deleted, and does not come '
      'back',
      () async {
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        final String key = _keyOf(auth.app.name);
        await auth.signInWithEmailAndPassword(
          email: 'a@example.com',
          password: 'pw',
        );
        expect(store.uidOf(key), _uidA);

        store.failWrites = true;
        await auth.signInWithEmailAndPassword(
          email: 'b@example.com',
          password: 'pw',
        );
        expect(auth.currentUser?.uid, _uidB);
        expect(store.uidOf(key), isNull, reason: 'A was deleted');
        expect(printed, hasLength(1));
        expect(printed.single, isNot(contains('earlier session')));

        // Nothing is left to delete: the later writes of B do not call the store.
        final int calls = store.calls.length;
        _rotateRefreshTokens();
        await auth.currentUser!.getIdToken(true);
        expect(store.calls, hasLength(calls));

        store.failWrites = false;
        expect((await _restart(auth)).currentUser, isNull, reason: 'not A');
        expectNoSecretPrinted();
      },
    );

    test(
      'the delete of the stored account fails too: one line says so, and each later write tries '
      'again',
      () async {
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        final String key = _keyOf(auth.app.name);
        await auth.signInWithEmailAndPassword(
          email: 'a@example.com',
          password: 'pw',
        );

        store
          ..failWrites = true
          ..failDeletes = true;
        await auth.signInWithEmailAndPassword(
          email: 'b@example.com',
          password: 'pw',
        );
        expect(auth.currentUser?.uid, _uidB, reason: 'the sign-in succeeds');
        expect(store.uidOf(key), _uidA);
        expect(printed, hasLength(1));
        expect(printed.single, contains('kept in memory'));
        expect(printed.single, contains('next start may restore it'));
        expect(store.count('delete'), 1);

        // One try per write, no timer, and no second line.
        _rotateRefreshTokens();
        await auth.currentUser!.getIdToken(true);
        expect(store.count('delete'), 2);
        expect(store.uidOf(key), _uidA);
        await _settle();
        expect(store.count('delete'), 2);

        // The store deletes again (it still refuses a session): the next write of B removes A.
        store.failDeletes = false;
        await auth.currentUser!.getIdToken(true);
        expect(store.count('delete'), 3);
        expect(store.uidOf(key), isNull);
        await auth.currentUser!.getIdToken(true);
        expect(store.count('delete'), 3, reason: 'settled');
        expect(printed, hasLength(1));

        store.failWrites = false;
        expect((await _restart(auth)).currentUser, isNull, reason: 'not A');
        expectNoSecretPrinted();
      },
    );

    test(
      'a refused sign-out of A, then B signs in while the store refuses everything: the write the '
      'wrapper swallowed does not settle the delete of A',
      () async {
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        final String key = _keyOf(auth.app.name);
        await auth.signInWithEmailAndPassword(
          email: 'a@example.com',
          password: 'pw',
        );
        store.failDeletes = true;
        await expectLater(auth.signOut(), _throwsRefusedDelete);

        store.failWrites = true;
        await auth.signInWithEmailAndPassword(
          email: 'b@example.com',
          password: 'pw',
        );
        expect(auth.currentUser?.uid, _uidB);
        expect(store.uidOf(key), _uidA);
        expect(printed.single, contains('next start may restore it'));

        store.failDeletes = false;
        _rotateRefreshTokens();
        await auth.currentUser!.getIdToken(true);
        expect(
          store.uidOf(key),
          isNull,
          reason: 'retried at the next write of B',
        );

        store.failWrites = false;
        expect((await _restart(auth)).currentUser, isNull, reason: 'not A');
      },
    );

    test(
      'the same user signs in again after a refused sign-out and the write fails: the older session '
      'is deleted (what the store holds after a failed delete counts as not known)',
      () async {
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        final String key = _keyOf(auth.app.name);
        await auth.signInAnonymously();
        store.failDeletes = true;
        await expectLater(auth.signOut(), _throwsRefusedDelete);
        store
          ..failDeletes = false
          ..failWrites = true;
        await auth.signInAnonymously();
        expect(auth.currentUser?.uid, _uidAnon);
        expect(store.uidOf(key), isNull);
      },
    );
  });

  group('setPersistence', () {
    test(
      'LOCAL to NONE with a store that refuses the delete throws; a second call deletes',
      () async {
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        final String key = _keyOf(auth.app.name);
        await auth.signInAnonymously();

        store.failDeletes = true;
        await expectLater(
          auth.setPersistence(Persistence.NONE),
          _throwsRefusedDelete,
        );
        expect(auth.currentUser?.uid, _uidAnon, reason: 'still signed in');
        expect(store.uidOf(key), _uidAnon);

        store.failDeletes = false;
        await auth.setPersistence(Persistence.NONE);
        expect(store.uidOf(key), isNull);
        expect(auth.currentUser?.uid, _uidAnon);
        expect((await _restart(auth)).currentUser, isNull);
      },
    );
  });

  group('a sign-out the backend forced keeps its own error', () {
    Future<void> owedThenRetried(FirebaseAuth auth, _Store store) async {
      final String key = _keyOf(auth.app.name);
      expect(auth.currentUser, isNull);
      expect(store.uidOf(key), _uidAnon, reason: 'the delete was refused');
      // Owed: nothing is loaded again in this run, and the next signOut deletes.
      await expectLater(
        FirebaseAuthDart.userAuthFor(auth.app).restore(),
        _throwsRefusedDelete,
      );
      expect(auth.currentUser, isNull);
      store.failDeletes = false;
      await auth.signOut();
      expect(store.uidOf(key), isNull);
    }

    test(
      'a refresh of a revoked user: user-token-expired, not the error of the storage',
      () async {
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        await auth.signInAnonymously();
        final User user = auth.currentUser!;
        _backend.override = (http.Request request) =>
            request.url.host == 'securetoken.googleapis.com'
            ? errorResponse('TOKEN_EXPIRED')
            : null;
        store.failDeletes = true;
        await expectLater(
          user.getIdToken(true),
          _throwsAuthCode('user-token-expired'),
        );
        await owedThenRetried(auth, store);
      },
    );

    test(
      'reload of a disabled user: user-disabled, not the error of the storage',
      () async {
        final _Store store = _Store();
        final FirebaseAuth auth = await _start(store);
        await auth.signInAnonymously();
        final User user = auth.currentUser!;
        _backend.override = (http.Request request) =>
            request.url.path.endsWith('accounts:lookup')
            ? errorResponse('USER_DISABLED')
            : null;
        store.failDeletes = true;
        await expectLater(user.reload(), _throwsAuthCode('user-disabled'));
        await owedThenRetried(auth, store);
      },
    );
  });

  group('a sign-out during a refresh write that fails', () {
    Future<(FirebaseAuth, _Store, Future<String?>, Completer<void>)>
    refreshWriteHeld() async {
      final _Store store = _Store();
      final FirebaseAuth auth = await _start(store);
      await auth.signInAnonymously();
      _rotateRefreshTokens();
      store.failWrites = true;
      final Completer<void> release = store.holdNext();
      final Future<String?> refresh = auth.currentUser!.getIdToken(true)
        ..ignore();
      await store.entered;
      return (auth, store, refresh, release);
    }

    test(
      'the delete runs after the write, clears memory and reaches the store',
      () async {
        final (
          FirebaseAuth auth,
          _Store store,
          Future<String?> refresh,
          Completer<void> release,
        ) = await refreshWriteHeld();
        final String key = _keyOf(auth.app.name);
        final Future<void> signOut = auth.signOut();
        await _settle();
        expect(store.calls.last, 'write', reason: 'the delete waits its turn');
        release.complete();
        await signOut;
        await refresh.then((_) {}, onError: (Object _) {});

        expect(store.calls.sublist(store.calls.length - 2), <String>[
          'write',
          'delete',
        ]);
        expect(auth.currentUser, isNull);
        expect(store.uidOf(key), isNull);
        // Memory holds nothing either: a restore on the same client finds nobody.
        await FirebaseAuthDart.userAuthFor(auth.app).restore();
        expect(auth.currentUser, isNull);
        store.failWrites = false;
        expect((await _restart(auth)).currentUser, isNull);
      },
    );

    test(
      'and the delete is refused as well: signOut throws, and the retry deletes',
      () async {
        final (
          FirebaseAuth auth,
          _Store store,
          Future<String?> refresh,
          Completer<void> release,
        ) = await refreshWriteHeld();
        final String key = _keyOf(auth.app.name);
        store.failDeletes = true;
        final Future<void> signOut = auth.signOut();
        final Future<void> thrown = expectLater(signOut, _throwsRefusedDelete);
        await _settle();
        release.complete();
        await thrown;
        await refresh.then((_) {}, onError: (Object _) {});
        expect(auth.currentUser, isNull);
        expect(store.uidOf(key), _uidAnon);

        store.failDeletes = false;
        await auth.signOut();
        expect(store.uidOf(key), isNull);
      },
    );
  });

  group('the tabs of a browser', () {
    const String key = 'firebase_auth_providers_dart:$_apiKey:tabs';
    final List<dart_auth.FirebaseAuth> clients = <dart_auth.FirebaseAuth>[];

    tearDown(() async {
      for (final dart_auth.FirebaseAuth client in clients) {
        await client.dispose();
      }
      clients.clear();
    });

    /// A tab as `forApp` builds its client: its own FallbackStorage over the storage of the browser.
    Future<(dart_auth.FirebaseAuth, _Tab)> openTab(_BrowserStore store) async {
      final _Tab tab = store.tab();
      final FallbackStorage storage = FallbackStorage(tab);
      expect(storage, isA<ObservableAuthStorage>());
      final dart_auth.FirebaseAuth client = dart_auth.FirebaseAuth(
        apiKey: _apiKey,
        storage: storage,
        storageKey: key,
        httpClient: _backend.client,
      );
      clients.add(client);
      await client.restore();
      return (client, tab);
    }

    String sessionOf(String uid, String refreshToken) =>
        '{"version":2,"uid":"$uid","refreshToken":"$refreshToken"}';

    test(
      'after a refused sign-out the changes of other tabs still arrive, and the session is not taken '
      'back',
      () async {
        final _BrowserStore store = _BrowserStore();
        final (dart_auth.FirebaseAuth client, _Tab tab) = await openTab(store);
        await client.signInAnonymously();
        store.failDeletes = true;
        await expectLater(client.signOut(), _throwsRefusedDelete);
        expect(client.currentUser, isNull);
        final List<dart_auth.User?> states = <dart_auth.User?>[];
        final StreamSubscription<dart_auth.User?> s = client
            .authStateChanges()
            .skip(1)
            .listen(states.add);
        final int deletes = store.count('delete');

        // Another tab stores its token refresh of the same user.
        store.changed(key, sessionOf(_uidAnon, 'refresh:$_uidAnon:other-tab'));
        await _settle();
        expect(
          tab.events,
          1,
          reason: 'a failed delete does not stop the changes',
        );
        expect(client.currentUser, isNull);
        expect(states, isEmpty);
        expect(store.count('delete'), deletes + 1, reason: 'tried again, once');

        store.failDeletes = false;
        store.changed(
          key,
          sessionOf(_uidAnon, 'refresh:$_uidAnon:other-tab-2'),
        );
        await _settle();
        expect(client.currentUser, isNull);
        expect(store.values[key], isNull, reason: 'the owed delete was made');
        expect(states, isEmpty);
        await s.cancel();
      },
    );

    test(
      'after a refused sign-out of A, another tab signs in B and then A afresh: this tab follows '
      'both',
      () async {
        final _BrowserStore store = _BrowserStore();
        final (dart_auth.FirebaseAuth one, _) = await openTab(store);
        await one.signInWithEmailAndPassword(
          email: 'a@example.com',
          password: 'pw',
        );
        final (dart_auth.FirebaseAuth two, _) = await openTab(store);
        expect(two.uid, _uidA);

        store.failDeletes = true;
        await expectLater(one.signOut(), _throwsRefusedDelete);
        expect(one.currentUser, isNull);
        expect(store.uidOf(key), _uidA);
        // Owed: the session left in the storage is not taken back.
        store.changed(key, sessionOf(_uidA, 'refresh:$_uidA:other-tab'));
        await _settle();
        expect(one.currentUser, isNull);

        // B signs in in the other tab: the storage holds B, nothing of A is left to delete.
        await two.signInWithEmailAndPassword(
          email: 'b@example.com',
          password: 'pw',
        );
        await _settle();
        expect(store.uidOf(key), _uidB);
        expect(one.uid, _uidB);

        // A fresh sign-in of A in the other tab is followed.
        await two.signInWithEmailAndPassword(
          email: 'a@example.com',
          password: 'pw',
        );
        await _settle();
        expect(store.uidOf(key), _uidA);
        expect(one.uid, _uidA);
      },
    );

    test('a change let through just before memory is in use, then a refused sign-out: the read of the empty '
        'memory does not settle the owed delete', () async {
      final _BrowserStore store = _BrowserStore();
      final (dart_auth.FirebaseAuth client, _Tab tab) = await openTab(store);
      await client.signInWithEmailAndPassword(
        email: 'a@example.com',
        password: 'pw',
      );
      expect(store.uidOf(key), _uidA);

      // The write of a sign-in is held in the store, which will refuse it. (The write of an update that the
      // store refuses is thrown and does not turn to memory; only a sign-in does.)
      store.failWrites = true;
      final Completer<void> release = store.holdNext();
      final Future<void> refresh = client
          .signInWithEmailAndPassword(email: 'a@example.com', password: 'pw')
          .then<void>((_) {}, onError: (Object _) {});
      await store.entered;

      // Another tab reports a change: memory is not in use yet, so it passes. The client waits for its write
      // before it reads.
      store.changed(key, sessionOf(_uidA, 'refresh:$_uidA:other-tab'));
      expect(tab.events, 1);

      // The sign-out queues behind the write. The write fails (memory from now on), then the delete is refused.
      store.failDeletes = true;
      final Future<void> thrown = expectLater(
        client.signOut(),
        _throwsRefusedDelete,
      );
      await _settle();
      final int reads = store.count('read');
      release.complete();
      await thrown;
      await refresh;
      await _settle();
      expect(client.currentUser, isNull);
      expect(
        store.uidOf(key),
        _uidA,
        reason: 'the store still holds the session',
      );
      expect(
        store.count('read'),
        reads,
        reason:
            'the read after the change was answered from memory, which is empty',
      );

      // Still owed: the next signOut reaches the store and deletes.
      store.failDeletes = false;
      final int deletes = store.count('delete');
      await client.signOut();
      expect(store.count('delete'), deletes + 1);
      expect(store.uidOf(key), isNull);
    });

    test('memory is in use, the sign-out is refused, then another tab reports a change: it is not passed on, '
        'and the next signOut still sends the delete', () async {
      final _BrowserStore store = _BrowserStore();
      final (dart_auth.FirebaseAuth client, _) = await openTab(store);
      await client.signInWithEmailAndPassword(
        email: 'a@example.com',
        password: 'pw',
      );

      // The write of a sign-in is refused: memory from now on. (The write of an update that the store refuses
      // is thrown and does not turn to memory.) Every delete is refused too: the one of the stored session
      // that follows the refused write, and the one of the sign-out.
      store.failWrites = true;
      store.failDeletes = true;
      await client.signInWithEmailAndPassword(
        email: 'a@example.com',
        password: 'pw',
      );
      expect(printed.single, contains('kept in memory'));
      await expectLater(client.signOut(), _throwsRefusedDelete);
      expect(store.uidOf(key), _uidA);

      // A change of another tab. Passed on, its read would be answered from memory, which is empty, and the
      // client would take that for a sign-out elsewhere and drop the delete it owes.
      store.changed(key, sessionOf(_uidA, 'refresh:$_uidA:other-tab'));
      await _settle();
      expect(client.currentUser, isNull);
      expect(store.uidOf(key), _uidA);

      store.failDeletes = false;
      final int deletes = store.count('delete');
      await client.signOut();
      expect(
        store.count('delete'),
        deletes + 1,
        reason: 'the delete is still owed',
      );
      expect(store.uidOf(key), isNull);
    });

    test(
      'a token-refresh write that fails in one tab is thrown, does not turn that tab to memory and does not '
      'sign out the others',
      () async {
        final _BrowserStore store = _BrowserStore();
        final (dart_auth.FirebaseAuth one, _) = await openTab(store);
        await one.signInAnonymously();
        final (dart_auth.FirebaseAuth two, _Tab tabTwo) = await openTab(store);
        expect(two.uid, _uidAnon);
        final String stored = store.values[key]!;

        // The quota of the storage: it refuses a new value and still deletes.
        _rotateRefreshTokens();
        store.failWrites = true;
        // The error of the storage, each time, with the new token in use.
        await expectLater(
          one.getAccessToken(forceRefresh: true),
          throwsA(
            isA<_Refused>().having(
              (_Refused e) => e.operation,
              'operation',
              'write',
            ),
          ),
        );
        await _settle();

        expect(printed, isEmpty, reason: 'memory is not in use');
        expect(store.count('delete'), 0);
        expect(store.values[key], stored);
        expect(tabTwo.events, 0);
        expect(two.uid, _uidAnon, reason: 'the other tab is untouched');
        expect(one.uid, _uidAnon);

        // The storage takes writes again: the next refresh stores the session, and the other tab hears it.
        store.failWrites = false;
        await one.getAccessToken(forceRefresh: true);
        await _settle();
        expect(store.values[key], isNot(stored));
        expect(store.uidOf(key), _uidAnon);
        expect(two.uid, _uidAnon);

        // The sign-out reaches the storage, and so the other tab.
        await one.signOut();
        await _settle();
        expect(store.values[key], isNull);
        expect(two.currentUser, isNull);
      },
    );

    test(
      'another account whose write fails in one tab: the stored account is deleted, here and in the '
      'other tab',
      () async {
        final _BrowserStore store = _BrowserStore();
        final (dart_auth.FirebaseAuth one, _) = await openTab(store);
        await one.signInWithEmailAndPassword(
          email: 'a@example.com',
          password: 'pw',
        );
        final (dart_auth.FirebaseAuth two, _) = await openTab(store);
        expect(two.uid, _uidA);

        store.failWrites = true;
        await one.signInWithEmailAndPassword(
          email: 'b@example.com',
          password: 'pw',
        );
        await _settle();
        expect(one.uid, _uidB);
        expect(store.values[key], isNull);
        expect(two.currentUser, isNull);
      },
    );

    test(
      'Persistence.SESSION: the sessionStorage of the tab behind its own FallbackStorage refuses the '
      'delete',
      () async {
        final _Store tab = _Store();
        final _Store local = _Store();
        final FallbackStorage session = sessionStorageFor(
          web: true,
          customStorage: false,
          sessionStorage: () => tab,
        )!;
        final dart_auth.FirebaseAuth client = dart_auth.FirebaseAuth(
          apiKey: _apiKey,
          storage: FallbackStorage(local),
          sessionStorage: session,
          persistence: AuthPersistence.session,
          storageKey: key,
          httpClient: _backend.client,
        );
        clients.add(client);
        await client.restore();
        await client.signInAnonymously();
        expect(tab.uidOf(key), _uidAnon);
        expect(local.values, isEmpty);

        tab.failDeletes = true;
        await expectLater(client.signOut(), _throwsRefusedDelete);
        expect(client.currentUser, isNull);
        expect(tab.uidOf(key), _uidAnon);

        tab.failDeletes = false;
        await client.signOut();
        expect(tab.uidOf(key), isNull);
      },
    );
  });

  // design_auth_own_write_signout_2026-12-06.md, behind the FallbackStorage that `forApp` builds: a sign-out, or a
  // move of the session, that overtakes a write of the same client deletes what the store holds, or throws.
  group('a sign-out that overtakes a write of this client', () {
    const String key = 'firebase_auth_providers_dart:$_apiKey:overtaken';
    final List<dart_auth.FirebaseAuth> clients = <dart_auth.FirebaseAuth>[];

    tearDown(() async {
      for (final dart_auth.FirebaseAuth client in clients) {
        await client.dispose();
      }
      clients.clear();
    });

    dart_auth.FirebaseAuth open(AuthStorage storage, {AuthStorage? session}) {
      final dart_auth.FirebaseAuth client = dart_auth.FirebaseAuth(
        apiKey: _apiKey,
        storage: FallbackStorage(storage),
        sessionStorage: session,
        storageKey: key,
        httpClient: _backend.client,
      );
      clients.add(client);
      return client;
    }

    Future<void> signIn(dart_auth.FirebaseAuth client, String who) => client
        .signInWithEmailAndPassword(email: '$who@example.com', password: 'pw');

    Future<void> until(bool Function() test) async {
      for (int i = 0; i < 80 && !test(); i++) {
        await Future<void>.delayed(Duration.zero);
      }
      expect(test(), isTrue);
    }

    /// B signed in and stored, a token-refresh write of B held inside [store], and A signed in: the write of A
    /// waits its turn behind the held one. Returns the release.
    Future<Completer<void>> writeOfAWaits(
      dart_auth.FirebaseAuth client,
      _Store store,
    ) async {
      await client.restore();
      await signIn(client, 'b');
      _rotateRefreshTokens();
      final Completer<void> release = store.holdNext();
      client.getAccessToken(forceRefresh: true).ignore();
      await store.entered;
      signIn(client, 'a').ignore();
      await until(() => client.uid == _uidA);
      expect(store.uidOf(key), _uidB, reason: 'control: A is not stored yet');
      return release;
    }

    test(
      'P1: signOut before the write of the sign-in has its turn deletes the earlier session',
      () async {
        final _Store store = _Store();
        final dart_auth.FirebaseAuth client = open(store);
        final Completer<void> release = await writeOfAWaits(client, store);
        final Future<void> signOut = client.signOut();
        await _settle();
        release.complete();
        await signOut;
        await _settle();
        expect(client.uid, isNull);
        expect(store.uidOf(key), isNull);
        expect(store.calls.last, 'delete');
        // The next start: a new client and a new FallbackStorage over the same store.
        final dart_auth.FirebaseAuth next = open(store);
        await next.restore();
        expect(next.uid, isNull);
      },
    );

    test(
      'P1, then dispose() after signOut has issued its delete: the delete still goes ahead',
      () async {
        final _Store store = _Store();
        final dart_auth.FirebaseAuth client = open(store);
        final Completer<void> release = await writeOfAWaits(client, store);
        final Future<void> signOut = client.signOut();
        await _settle();
        await client.dispose();
        release.complete();
        await signOut;
        await _settle();
        expect(store.uidOf(key), isNull);
        expect(store.calls.last, 'delete');
      },
    );

    test(
      'P1 with the delete refused: signOut throws, and a second signOut deletes',
      () async {
        final _Store store = _Store();
        final dart_auth.FirebaseAuth client = open(store);
        final Completer<void> release = await writeOfAWaits(client, store);
        store.failDeletes = true;
        final Future<void> thrown = expectLater(
          client.signOut(),
          _throwsRefusedDelete,
        );
        await _settle();
        release.complete();
        await thrown;
        expect(client.uid, isNull);
        expect(store.uidOf(key), _uidB, reason: 'control: the store kept it');

        store.failDeletes = false;
        await client.signOut();
        expect(store.uidOf(key), isNull);
      },
    );

    test('P1 with the delete refused, then another tab reports a change while the earlier session is '
        'still stored: the next signOut deletes it', () async {
      final _BrowserStore store = _BrowserStore();
      final dart_auth.FirebaseAuth client = open(store.tab());
      final Completer<void> release = await writeOfAWaits(client, store);
      store.failDeletes = true;
      final Future<void> thrown = expectLater(
        client.signOut(),
        _throwsRefusedDelete,
      );
      await _settle();
      release.complete();
      await thrown;
      // Another tab refreshed the tokens of B. This tab takes the stored session over meanwhile, as before
      // this change (the delete is owed for A, the user who signed out).
      store.changed(
        key,
        '{"version":2,"uid":"$_uidB","refreshToken":"refresh:$_uidB:elsewhere"}',
      );
      await _settle();

      store.failDeletes = false;
      await client.signOut();
      await _settle();
      expect(client.uid, isNull);
      expect(store.uidOf(key), isNull);
    });

    test(
      'P1 through the delete of the account (a sign-out the client makes itself)',
      () async {
        final _Store store = _Store();
        final dart_auth.FirebaseAuth client = open(store);
        final Completer<void> release = await writeOfAWaits(client, store);
        final http.Response? Function(http.Request)? rotate = _backend.override;
        _backend.override = (http.Request request) =>
            request.url.path.endsWith('accounts:delete')
            ? jsonResponse(<String, Object?>{})
            : rotate!(request);
        final Future<void> deleted = client.deleteCurrentUser();
        await _settle();
        release.complete();
        await deleted;
        await _settle();
        expect(client.uid, isNull);
        expect(store.uidOf(key), isNull);
        expect(store.calls.last, 'delete');
      },
    );

    group('setPersistence(session) while another tab signs out', () {
      /// B signed in on the local storage of the browser, and the move to the sessionStorage of the tab held
      /// at its write there. Then another tab signs out, and this client follows.
      Future<(dart_auth.FirebaseAuth, _Store, Future<void>, Completer<void>)>
      movedWhileSignedOutElsewhere() async {
        final _BrowserStore local = _BrowserStore();
        final _Store tab = _Store();
        final dart_auth.FirebaseAuth client = open(
          local.tab(),
          session: sessionStorageFor(
            web: true,
            customStorage: false,
            sessionStorage: () => tab,
          ),
        );
        await client.restore();
        await signIn(client, 'b');
        final Completer<void> release = tab.holdNext();
        final Future<void> moved = client.setPersistence(
          AuthPersistence.session,
        )..ignore();
        await tab.entered;
        local.changed(key, null);
        await _settle();
        expect(client.uid, isNull, reason: 'control: this tab followed');
        return (client, tab, moved, release);
      }

      test(
        'P2: the sessionStorage is empty when setPersistence returns',
        () async {
          final (
            dart_auth.FirebaseAuth client,
            _Store tab,
            Future<void> moved,
            Completer<void> release,
          ) = await movedWhileSignedOutElsewhere();
          release.complete();
          await moved;
          expect(tab.calls.where((String c) => c != 'read'), <String>[
            'write',
            'delete',
          ]);
          expect(tab.uidOf(key), isNull);
          await client.signOut();
          expect(tab.uidOf(key), isNull);
        },
      );

      test(
        'P2 with the delete refused: setPersistence throws, and the next signOut deletes',
        () async {
          final (
            dart_auth.FirebaseAuth client,
            _Store tab,
            Future<void> moved,
            Completer<void> release,
          ) = await movedWhileSignedOutElsewhere();
          tab.failDeletes = true;
          release.complete();
          await expectLater(moved, _throwsRefusedDelete);
          expect(tab.uidOf(key), _uidB, reason: 'control: the store kept it');

          tab.failDeletes = false;
          await client.signOut();
          expect(tab.uidOf(key), isNull);
        },
      );
    });
  });

  group('FallbackStorage alone', () {
    const String key = 'k';
    String sessionOf(String uid) =>
        '{"version":2,"uid":"$uid","refreshToken":"r"}';

    test(
      'a store it never read counts as holding another user: a failed first write deletes',
      () async {
        final _Store store = _Store()..values[key] = sessionOf(_uidA);
        final FallbackStorage storage = FallbackStorage(store);
        store.failWrites = true;
        await storage.write(key, sessionOf(_uidA));
        expect(store.values[key], isNull);
        expect(await storage.read(key), sessionOf(_uidA), reason: 'in memory');
      },
    );

    test(
      'a stored value that is not a session of the client counts as another user',
      () async {
        final _Store store = _Store()..values[key] = 'not a session';
        final FallbackStorage storage = FallbackStorage(store);
        expect(await storage.read(key), 'not a session');
        store.failWrites = true;
        await storage.write(key, sessionOf(_uidA));
        expect(store.values[key], isNull);
      },
    );

    test(
      'a read that a write overtook does not say what the store holds',
      () async {
        final _Store store = _Store()..values[key] = sessionOf(_uidA);
        final FallbackStorage storage = FallbackStorage(store);
        // The read took A; before it answers, B is written. What the store holds is B.
        final Future<String?> read = Future<String?>.value(storage.read(key));
        await storage.write(key, sessionOf(_uidB));
        expect(await read, sessionOf(_uidA));
        store.failWrites = true;
        await storage.write(key, sessionOf(_uidB));
        expect(store.count('delete'), 0, reason: 'the same user as the store');
        expect(store.values[key], sessionOf(_uidB));
      },
    );

    test(
      'an Error of the store on a delete passes through, and memory is cleared',
      () async {
        final _ErrorOnDelete store = _ErrorOnDelete();
        final FallbackStorage storage = FallbackStorage(store);
        expect(await storage.read(key), isNull);
        store.failWrites = true;
        await storage.write(key, sessionOf(_uidA));
        await expectLater(
          Future<void>.sync(() => storage.write(key, null)),
          throwsStateError,
        );
        expect(await storage.read(key), isNull);
      },
    );

    test('a store that throws neither an Exception nor an Error (what a '
        'browser throws): the sign-in is kept in memory', () async {
      final _ObjectThrown store = _ObjectThrown();
      final FallbackStorage storage = FallbackStorage(store);
      await storage.write(key, sessionOf(_uidA));
      expect(await storage.read(key), sessionOf(_uidA));
      // The delete of what the store may hold was tried, and failed the same way.
      expect(store.calls, <String>['write', 'delete']);
    });

    test('after a delete in memory mode it stays on memory', () async {
      final _Store store = _Store();
      final FallbackStorage storage = FallbackStorage(store);
      expect(await storage.read(key), isNull);
      store.failWrites = true;
      await storage.write(key, sessionOf(_uidA));
      store.failWrites = false;
      await storage.write(key, null);
      expect(store.count('delete'), 1);
      await storage.write(key, sessionOf(_uidB));
      expect(store.values, isEmpty);
      expect(await storage.read(key), sessionOf(_uidB));
    });
  });

  // The default storage (the real SecureDefaultStorage with its marker file,
  // over a fake of the plugin's channel) behind the real FallbackStorage and
  // client: cases 11, 13 and 14 of the design note of 2026-12-06, section 9.
  for (final bool desktop in <bool>[false, true]) {
    group('the default storage with its marker, '
        '${desktop ? 'desktop' : 'mobile'} wiring:', () {
      late FakeSecureStore store;
      late Directory dir;
      late String sessionFile;
      late String markerFile;

      setUp(() {
        store = FakeSecureStore();
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(secureStoreChannel, store.handle);
        dir = Directory.systemTemp.createTempSync('fallback_marker');
        sessionFile =
            '${dir.path}/app/firebase_auth_dart_platform/sessions.json';
        markerFile = desktop
            ? '$sessionFile.secure'
            : '${dir.path}/support/firebase_auth_dart_platform/'
                  'sessions.json.secure';
      });

      tearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(secureStoreChannel, null);
        dir.deleteSync(recursive: true);
      });

      /// What `defaultStorage` builds in a new process.
      SecureDefaultStorage storage() {
        resetMemoryAnnouncement();
        return desktop
            ? secureDefaultStorage(sessionFile)
            : secureDefaultStorage(null, markerFile: () => markerFile);
      }

      /// A run of the app [name], after the run [after] ended.
      Future<FirebaseAuth> run(
        String name, {
        FirebaseAuth? after,
        AuthStorage? over,
      }) async {
        await after?.app.delete();
        return _start(over ?? storage(), name: name);
      }

      Future<void> signIn(FirebaseAuth auth, String who) =>
          auth.signInWithEmailAndPassword(
            email: '$who@example.com',
            password: 'pw',
          );

      /// The uid of the session the store holds for [key], or null.
      String? uidIn(String key) {
        final String? value = store.valueOf(key);
        if (value == null) {
          return null;
        }
        for (final String uid in <String>[_uidA, _uidB, _uidC]) {
          if (value.contains('"uid":"$uid"')) {
            return uid;
          }
        }
        return '?';
      }

      Object? mark(String key) => marksIn(markerFile)?[key];
      String markerText() => File(markerFile).readAsStringSync();

      PlatformException refused() => PlatformException(code: 'refused');

      /// Run 1: A signs in, and the store holds A.
      Future<(FirebaseAuth, String)> withA() async {
        final String name = 'marker${_apps++}';
        final FirebaseAuth auth = await run(name);
        await signIn(auth, 'a');
        expect(uidIn(_keyOf(name)), _uidA);
        expect(mark(_keyOf(name)), 'secure');
        return (auth, name);
      }

      /// Every call of the store fails, the probe's too: with an error that
      /// says nothing about the run ([throws]: an iPhone that is locked for
      /// now), or as a store that is unavailable for the run (no plugin).
      void breakStore({required bool throws}) {
        for (final String method in <String>['read', 'write', 'delete']) {
          store.failures[method] = throws
              ? refused()
              : MissingPluginException(method);
        }
      }

      void markerReadOnly() {
        final String folder = File(markerFile).parent.path;
        chmod('500', folder);
        addTearDown(() => chmod('700', folder));
      }

      void markerWritable() => chmod('700', File(markerFile).parent.path);

      group('11, R4 (the store refuses a session after a good probe):', () {
        test('the same user: nothing is deleted, the mark is unchanged, and '
            'the next start restores that user', () async {
          final (FirebaseAuth first, String name) = await withA();
          final String key = _keyOf(name);
          final FirebaseAuth second = await run(name, after: first);
          expect(second.currentUser!.uid, _uidA);

          final List<String> deletes = <String>[];
          store.onCall = (String method, String sessionKey) {
            if (method == 'delete' && sessionKey == key) {
              deletes.add(sessionKey);
            }
          };
          store.writeFailures[key] = refused();
          _rotateRefreshTokens();
          await second.currentUser!.getIdToken(true);
          await _settle();
          expect(
            printed.where((String line) => line.contains('kept in memory')),
            hasLength(1),
          );
          expect(deletes, isEmpty);
          expect(uidIn(key), _uidA);
          expect(mark(key), 'secure');
          expectNoSecretPrinted();

          store.writeFailures.clear();
          final FirebaseAuth third = await run(name, after: second);
          expect(third.currentUser!.uid, _uidA);
        });

        test('another user (also the guard of 14: a run that restored A): '
            'the stored session is deleted through R1, the mark is '
            'sign-out, and the next start is signed out', () async {
          final (FirebaseAuth first, String name) = await withA();
          final String key = _keyOf(name);
          final FirebaseAuth second = await run(name, after: first);
          expect(second.currentUser!.uid, _uidA);

          store.writeFailures[key] = refused();
          await signIn(second, 'b');
          expect(second.currentUser!.uid, _uidB);
          expect(uidIn(key), isNull);
          expect(mark(key), 'sign-out');

          store.writeFailures.clear();
          final FirebaseAuth third = await run(name, after: second);
          expect(third.currentUser, isNull);
        });

        test('a user not known (a FallbackStorage that has read nothing): '
            'as another user', () async {
          const String key = 'k';
          String sessionOf(String uid) =>
              '{"version":2,"uid":"$uid","refreshToken":"r"}';
          store.seed(key, sessionOf(_uidA));
          final FallbackStorage app = FallbackStorage(storage());
          store.writeFailures[key] = refused();
          await app.write(key, sessionOf(_uidA));
          expect(await app.read(key), sessionOf(_uidA), reason: 'in memory');
          expect(store.valueOf(key), isNull);
          expect(mark(key), 'sign-out');
        });
      });

      for (final bool throws in <bool>[true, false]) {
        final String mode = throws
            ? 'the probe throws'
            : 'the store is unavailable';
        group('13, R6 (run 2: $mode):', () {
          test('B signs in: no mark, no delete of A; A is restored', () async {
            final (FirebaseAuth first, String name) = await withA();
            final String key = _keyOf(name);
            final String before = markerText();

            breakStore(throws: throws);
            final FirebaseAuth second = await run(name, after: first);
            expect(second.currentUser, isNull);
            await signIn(second, 'b');
            expect(second.currentUser!.uid, _uidB);
            expect(markerText(), before);
            expect(uidIn(key), _uidA);
            // The session is written again: still nothing.
            _rotateRefreshTokens();
            await second.currentUser!.getIdToken(true);
            await _settle();
            expect(markerText(), before);
            expectNoSecretPrinted();

            store.failures.clear();
            final FirebaseAuth third = await run(name, after: second);
            expect(third.currentUser!.uid, _uidA);
            expect(mark(key), 'secure');
          });

          test('B signs in and signs out: signOut returns normally, the file '
              'says sign-out, and the next start deletes A', () async {
            final (FirebaseAuth first, String name) = await withA();
            final String key = _keyOf(name);
            if (desktop) {
              await FileAuthStorage(sessionFile).write(key, 'old copy');
            }

            breakStore(throws: throws);
            final FirebaseAuth second = await run(name, after: first);
            await signIn(second, 'b');
            if (desktop) {
              expect(await FileAuthStorage(sessionFile).read(key), 'old copy');
            }
            await second.signOut();
            expect(second.currentUser, isNull);
            expect(mark(key), 'sign-out');
            expect(uidIn(key), _uidA);
            if (desktop) {
              expect(await FileAuthStorage(sessionFile).read(key), isNull);
            }

            store.failures.clear();
            final FirebaseAuth third = await run(name, after: second);
            expect(third.currentUser, isNull);
            expect(uidIn(key), isNull);
          });

          test(
            throws
                ? 'nobody signs in, signOut(): the file says sign-out, and '
                      'the next start deletes A (the table of deletes)'
                : 'nobody signs in, signOut(): nothing is written, and A is '
                      'restored',
            () async {
              final (FirebaseAuth first, String name) = await withA();
              final String key = _keyOf(name);
              final String before = markerText();

              breakStore(throws: throws);
              final FirebaseAuth second = await run(name, after: first);
              expect(second.currentUser, isNull);
              await second.signOut();

              store.failures.clear();
              if (throws) {
                expect(mark(key), 'sign-out');
                final FirebaseAuth third = await run(name, after: second);
                expect(third.currentUser, isNull);
                expect(uidIn(key), isNull);
              } else {
                expect(markerText(), before);
                final FirebaseAuth third = await run(name, after: second);
                expect(third.currentUser!.uid, _uidA);
              }
            },
          );

          test('B signs in and deletes the account: marked, and the next '
              'start deletes A', () async {
            final (FirebaseAuth first, String name) = await withA();
            final String key = _keyOf(name);

            breakStore(throws: throws);
            final FirebaseAuth second = await run(name, after: first);
            await signIn(second, 'b');
            _backend.override = (http.Request request) =>
                request.url.path.endsWith('accounts:delete')
                ? jsonResponse(<String, Object?>{})
                : null;
            await second.currentUser!.delete();
            expect(second.currentUser, isNull);
            expect(mark(key), 'sign-out');

            store.failures.clear();
            final FirebaseAuth third = await run(name, after: second);
            expect(third.currentUser, isNull);
            expect(uidIn(key), isNull);
          });

          test('setPersistence(NONE) with nobody signed in: marked, and the '
              'next start deletes A', () async {
            final (FirebaseAuth first, String name) = await withA();
            final String key = _keyOf(name);

            breakStore(throws: throws);
            final FirebaseAuth second = await run(name, after: first);
            expect(second.currentUser, isNull);
            await second.setPersistence(Persistence.NONE);
            expect(mark(key), 'sign-out');

            store.failures.clear();
            final FirebaseAuth third = await run(name, after: second);
            expect(third.currentUser, isNull);
            expect(uidIn(key), isNull);
          });

          test('the mark of the sign-out fails twice, then the directory is '
              'writable and C signs in: the file says sign-out for the key, '
              'and A is not restored', () async {
            final (FirebaseAuth first, String name) = await withA();
            final String key = _keyOf(name);

            breakStore(throws: throws);
            final FirebaseAuth second = await run(name, after: first);
            await signIn(second, 'b');
            markerReadOnly();
            if (throws) {
              // Neither the store nor the mark: R1 rethrows.
              await expectLater(second.signOut(), throwsA(anything));
            } else {
              await second.signOut();
            }
            expect(second.currentUser, isNull);
            expect(mark(key), 'secure');
            expect(
              printed.where(
                (String line) =>
                    line.contains('could not be recorded in the marker'),
              ),
              isNotEmpty,
            );

            markerWritable();
            await signIn(second, 'c');
            expect(second.currentUser!.uid, _uidC);
            expect(mark(key), 'sign-out');
            expectNoSecretPrinted();

            store.failures.clear();
            final FirebaseAuth third = await run(name, after: second);
            expect(third.currentUser, isNull);
            expect(uidIn(key), isNull);
          }, skip: noReadOnly);
        });
      }

      group('13, R6 (run 2: the probe throws, then works):', () {
        test('the probe works again at the write of B: B is stored, and '
            'restored', () async {
          final (FirebaseAuth first, String name) = await withA();
          final String key = _keyOf(name);

          breakStore(throws: true);
          final FirebaseAuth second = await run(name, after: first);
          expect(second.currentUser, isNull);
          store.failures.clear();
          await signIn(second, 'b');
          expect(uidIn(key), _uidB);
          expect(mark(key), 'secure');
          expect(printed, isEmpty);

          final FirebaseAuth third = await run(name, after: second);
          expect(third.currentUser!.uid, _uidB);
        });

        test('two Firebase apps on one default storage: B signs in on X '
            'while the probe throws, the probe then succeeds through Y, and '
            'X writes its session again: no delete and no mark for the key '
            'of X; A is restored on X', () async {
          final (FirebaseAuth first, String x) = await withA();
          final String keyX = _keyOf(x);
          final String y = 'marker${_apps++}';
          final String before = markerText();

          breakStore(throws: true);
          final SecureDefaultStorage shared = storage();
          final FirebaseAuth second = await run(x, after: first, over: shared);
          final FirebaseAuth other = await run(y, over: shared);
          await signIn(second, 'b');
          expect(markerText(), before);

          // The store answers again, and Y is the one that finds out.
          store.failures.clear();
          await signIn(other, 'c');
          expect(uidIn(_keyOf(y)), _uidC);
          expect(shared.storeNotUsedInThisRun, isFalse);

          final List<String> deletes = <String>[];
          store.onCall = (String method, String sessionKey) {
            if (method == 'delete' && sessionKey == keyX) {
              deletes.add(sessionKey);
            }
          };
          _rotateRefreshTokens();
          await second.currentUser!.getIdToken(true);
          await _settle();
          expect(deletes, isEmpty);
          expect(uidIn(keyX), _uidA);
          expect(mark(keyX), 'secure');
          expectNoSecretPrinted();

          await other.app.delete();
          final FirebaseAuth third = await run(x, after: second);
          expect(third.currentUser!.uid, _uidA);
        });
      });

      group('13, R6 (a sign-out before the write that goes to memory):', () {
        test('the restore throws, a sign-out fails with its mark, B signs in '
            'while the probe still throws: the key is not spared, and the '
            'next write of B marks sign-out; A is not restored', () async {
          final (FirebaseAuth first, String name) = await withA();
          final String key = _keyOf(name);

          breakStore(throws: true);
          final FirebaseAuth second = await run(name, after: first);
          expect(second.currentUser, isNull);
          markerReadOnly();
          await expectLater(second.signOut(), throwsA(anything));
          expect(mark(key), 'secure');

          await signIn(second, 'b');
          await _settle();
          expect(second.currentUser!.uid, _uidB);
          expect(mark(key), 'secure');
          expect(uidIn(key), _uidA);

          // The marker can be written again: the session of B stays in
          // memory, and its next write tries the delete again, which marks.
          markerWritable();
          _rotateRefreshTokens();
          await second.currentUser!.getIdToken(true);
          await _settle();
          expect(mark(key), 'sign-out');
          expectNoSecretPrinted();

          store.failures.clear();
          final FirebaseAuth third = await run(name, after: second);
          expect(third.currentUser, isNull);
          expect(uidIn(key), isNull);
        }, skip: noReadOnly);
      });

      group('14, the guards of R6:', () {
        test('the probe threw at the read and then succeeded (B stored); B '
            'signs out with the delete refused and the mark failing twice; '
            'C signs in and the write is refused: marked, and B is never '
            'restored', () async {
          final (FirebaseAuth first, String name) = await withA();
          final String key = _keyOf(name);

          breakStore(throws: true);
          final FirebaseAuth second = await run(name, after: first);
          store.failures.clear();
          await signIn(second, 'b');
          expect(uidIn(key), _uidB);

          store.deleteFailures[key] = refused();
          markerReadOnly();
          await expectLater(second.signOut(), throwsA(anything));
          expect(mark(key), 'secure');

          markerWritable();
          store.writeFailures[key] = refused();
          await signIn(second, 'c');
          expect(second.currentUser!.uid, _uidC);
          expect(mark(key), 'sign-out');

          store.deleteFailures.clear();
          store.writeFailures.clear();
          final FirebaseAuth third = await run(name, after: second);
          expect(third.currentUser, isNull);
          expect(uidIn(key), isNull);
        }, skip: noReadOnly);

        test('the same with the marker still not writable when C signs in '
            '(FallbackStorage alone): the store is asked whether it was '
            'used at that write, not earlier, so B is deleted through '
            'R1', () async {
          const String key = 'k';
          String sessionOf(String uid) =>
              '{"version":2,"uid":"$uid","refreshToken":"r"}';
          store.seed(key, sessionOf(_uidA));

          breakStore(throws: true);
          final SecureDefaultStorage sds = storage();
          final FallbackStorage app = FallbackStorage(sds);
          await expectLater(
            Future<String?>.sync(() => app.read(key)),
            throwsA(isA<Exception>()),
          );
          expect(sds.storeNotUsedInThisRun, isTrue);

          store.failures.clear();
          await app.write(key, sessionOf(_uidB));
          expect(store.valueOf(key), sessionOf(_uidB));
          expect(sds.storeNotUsedInThisRun, isFalse);

          store.deleteFailures[key] = refused();
          markerReadOnly();
          await expectLater(
            Future<void>.sync(() => app.write(key, null)),
            throwsA(isA<Exception>()),
          );
          expect(mark(key), 'secure');

          store.deleteFailures.clear();
          store.writeFailures[key] = refused();
          await app.write(key, sessionOf(_uidC));
          expect(await app.read(key), sessionOf(_uidC), reason: 'in memory');
          expect(store.valueOf(key), isNull);

          markerWritable();
          store.writeFailures.clear();
          expect(await storage().read(key), isNull);
        }, skip: noReadOnly);
      });
    });
  }
}

/// A store whose writes and deletes throw an object that is neither an Exception nor an Error.
class _ObjectThrown extends _Store {
  @override
  Future<void> write(String key, String? value) async {
    calls.add(value == null ? 'delete' : 'write');
    // ignore: only_throw_errors
    throw 'refused';
  }
}

/// A store whose delete throws an Error, which FallbackStorage never catches.
class _ErrorOnDelete extends _Store {
  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      throw StateError('delete');
    }
    return super.write(key, value);
  }
}
