// The storage of the web behind the shim (`FallbackStorage`) while IndexedDB is busy: a sign-in
// and a sign-out made then are kept, an update that cannot be stored is reported and tried again,
// and the shim keeps memory for a browser where nothing can be written.
//
//   flutter test --platform chrome test/web/busy_storage_shim_web_test.dart
//
// The real `FallbackStorage` in front of the real `BestWebAuthStorage`, under the real
// `FirebaseAuth` of firebase_auth_providers_dart, as `DartFirebaseAuth.forApp` wires them on the
// web. The only fakes are the backend and a real `readwrite` transaction of another connection
// that is kept open on the store, which is what a busy IndexedDB is. The names T17 to T19 and G3
// are those of the design of this change.

@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';

import 'package:firebase_auth_dart_platform/src/storage.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show
        AuthStorage,
        BestWebAuthStorage,
        FirebaseAuth,
        IndexedDbAuthStorage,
        ObservableAuthStorage,
        WebAuthStorageKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const String _p = 'busy_storage_shim_web_test:';
const String _key = 'session';
const Duration _short = Duration(milliseconds: 200);

@JS('eval')
external JSAny? _eval(JSString code);

@JS('__shimTestIdb.hold')
external JSPromise<JSFunction> _hold(JSString name);

@JS('__shimTestIdb.get')
external JSPromise<JSAny?> _get(JSString name, JSString key);

@JS('__shimTestIdb.del')
external JSPromise<JSAny?> _delete(JSString name);

@JS('__shimTestIdb.keys')
external JSString _localStorageKeys(JSString prefix);

@JS('__shimTestIdb.clear')
external void _clearLocalStorage(JSString prefix);

String _encode(Object json) =>
    base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');

/// An unsigned ID token for [uid], in the shape of the Auth emulator's.
String _idToken(String uid, int serial) {
  final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  return '${_encode(<String, Object?>{'alg': 'none', 'typ': 'JWT'})}.'
      '${_encode(<String, Object?>{
        'user_id': uid,
        'sub': uid,
        'auth_time': now,
        'iat': now,
        'exp': now + 3600,
        'serial': serial,
        'firebase': <String, Object?>{'sign_in_provider': 'password'},
      })}.';
}

http.Response _json(Object body) => http.Response(
  jsonEncode(body),
  200,
  headers: <String, String>{'content-type': 'application/json'},
);

/// The backend: a password sign-in, the lookup that follows it, and the refresh. The fake backend
/// of the other tests imports files of another package, which a web test cannot compile. Never
/// contacts a real project.
class _Backend {
  int _serial = 0;

  /// Whether a refresh gives a new refresh token (`...:rotated-<n>`).
  bool rotate = false;
  int rotations = 0;

  late final MockClient client = MockClient((http.Request request) async {
    final String method = request.url.pathSegments.last;
    if (method == 'token') {
      final String uid = request.bodyFields['refresh_token']!.split(':')[1];
      return _json(<String, Object?>{
        'id_token': _idToken(uid, ++_serial),
        'refresh_token': rotate
            ? 'refresh:$uid:rotated-${++rotations}'
            : request.bodyFields['refresh_token'],
        'expires_in': '3600',
        'user_id': uid,
      });
    }
    final Map<String, Object?> body =
        jsonDecode(request.body) as Map<String, Object?>;
    switch (method) {
      case 'accounts:signInWithPassword':
        final String uid = 'uid-of-${body['email']}';
        return _json(<String, Object?>{
          'localId': uid,
          'email': body['email'],
          'idToken': _idToken(uid, ++_serial),
          'refreshToken': 'refresh:$uid',
          'expiresIn': '3600',
        });
      case 'accounts:lookup':
        final String token = body['idToken']! as String;
        final Map<String, Object?> claims =
            jsonDecode(
                  utf8.decode(
                    base64Url.decode(base64Url.normalize(token.split('.')[1])),
                  ),
                )
                as Map<String, Object?>;
        return _json(<String, Object?>{
          'users': <Object?>[
            <String, Object?>{'localId': claims['sub']},
          ],
        });
    }
    throw StateError('no answer for ${request.url.path}');
  });
}

/// Raw IndexedDB, as another tab's connection: nothing of the storage under test.
void _installRawIndexedDb() => _eval(
  '''
window.__shimTestIdb = {
  open: (name) => new Promise((resolve, reject) => {
    const request = indexedDB.open(name, ${IndexedDbAuthStorage.databaseVersion});
    request.onupgradeneeded = () =>
        request.result.createObjectStore('${IndexedDbAuthStorage.objectStoreName}');
    request.onsuccess = () => resolve(request.result);
    request.onerror = () => reject(request.error);
  }),
  // A readwrite transaction that stays active until the function it answers is called.
  hold: async (name) => {
    const db = await window.__shimTestIdb.open(name);
    const tx = db.transaction('${IndexedDbAuthStorage.objectStoreName}', 'readwrite');
    const store = tx.objectStore('${IndexedDbAuthStorage.objectStoreName}');
    let held = true;
    const spin = () => { if (held) store.get('.hold').onsuccess = spin; };
    spin();
    tx.oncomplete = () => db.close();
    return () => { held = false; };
  },
  get: async (name, key) => {
    const db = await window.__shimTestIdb.open(name);
    return new Promise((resolve, reject) => {
      const request = db.transaction('${IndexedDbAuthStorage.objectStoreName}', 'readonly')
          .objectStore('${IndexedDbAuthStorage.objectStoreName}').get(key);
      request.onsuccess = () => { db.close(); resolve(request.result ?? null); };
      request.onerror = () => { db.close(); reject(request.error); };
    });
  },
  del: (name) => new Promise((resolve) => {
    const request = indexedDB.deleteDatabase(name);
    request.onsuccess = request.onerror = request.onblocked = () => resolve(null);
  }),
  keys: (prefix) => JSON.stringify(Object.keys(localStorage).filter((k) => k.startsWith(prefix))),
  clear: (prefix) => Object.keys(localStorage).filter((k) => k.startsWith(prefix))
      .forEach((k) => localStorage.removeItem(k)),
};'''
      .toJS,
);

Future<String?> _raw(String name) async =>
    (await _get(name.toJS, _key.toJS).toDart as JSString?)?.toDart;

Future<void> _until(
  FutureOr<bool> Function() done,
  String what, {
  int seconds = 5,
}) async {
  final DateTime end = DateTime.now().add(Duration(seconds: seconds));
  while (!await done()) {
    if (DateTime.now().isAfter(end)) {
      fail('timed out waiting for $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// One load of a tab: the storage of the web, the shim in front of it, and the client.
class _Tab {
  _Tab(String name, http.Client client, {bool localStorage = true})
    : best = BestWebAuthStorage.forTesting(
        localStoragePrefix: _p,
        indexedDb: IndexedDbAuthStorage(
          databaseName: name,
          requestTimeout: _short,
        ),
        localStorageAvailable: localStorage ? null : () => false,
      ) {
    shim = FallbackStorage(best);
    auth = FirebaseAuth(
      apiKey: 'key',
      storage: shim,
      storageKey: _key,
      httpClient: client,
    );
  }

  final BestWebAuthStorage best;
  late final AuthStorage shim;
  late final FirebaseAuth auth;
  bool _closed = false;

  /// The tab is closed.
  Future<void> close() async {
    if (_closed) {
      return;
    }
    _closed = true;
    await auth.dispose();
    await best.close();
  }
}

void main() {
  late _Backend backend;
  late String name;
  final List<_Tab> tabs = <_Tab>[];
  final List<JSFunction> holds = <JSFunction>[];
  int databases = 0;

  _Tab load({bool localStorage = true}) {
    final _Tab tab = _Tab(name, backend.client, localStorage: localStorage);
    tabs.add(tab);
    return tab;
  }

  /// Keeps the store busy; the result ends that.
  Future<void Function()> holdStore() async {
    final JSFunction release = await _hold(name.toJS).toDart;
    holds.add(release);
    return () => release.callAsFunction();
  }

  /// A tab signs in [email], stores the session in IndexedDB and is closed.
  Future<String> seed(String email) async {
    final _Tab tab = load();
    await tab.auth.restore();
    await tab.auth.signInWithEmailAndPassword(email: email, password: 'pw');
    final String uid = tab.auth.uid!;
    await tab.close();
    expect(await _raw(name), contains(uid));
    return uid;
  }

  /// Every refresh from now on gives a new refresh token.
  void rotateTokens() => backend.rotate = true;

  List<String> ownKeys() =>
      (jsonDecode(_localStorageKeys(_p.toJS).toDart) as List<Object?>)
          .cast<String>();

  setUpAll(_installRawIndexedDb);

  setUp(() {
    backend = _Backend();
    name =
        'busy_storage_shim_web_test_${DateTime.now().microsecondsSinceEpoch}_${databases++}';
  });

  tearDown(() async {
    for (final JSFunction release in holds) {
      release.callAsFunction();
    }
    holds.clear();
    for (final _Tab tab in tabs) {
      await tab.close();
    }
    tabs.clear();
    _clearLocalStorage(_p.toJS);
    await _delete(name.toJS).toDart;
  });

  test('the shim in front of the storage of the web passes on changes and '
      'the conditional write', () async {
    final _Tab tab = load();
    expect(tab.shim, isA<ObservableAuthStorage>());
    expect(await tab.best.kind, WebAuthStorageKind.indexedDb);
  });

  // T17.
  test('T17 a sign-in at a busy start is kept through the shim: no memory '
      'mode, the other tabs are followed, a reload restores it', () async {
    final String uidU = await seed('u@example.com');
    final void Function() release = await holdStore();
    final _Tab tab = load();
    await expectLater(tab.auth.restore(), throwsA(anything));
    expect(tab.auth.currentUser, isNull);

    // Completes: the session is recorded in localStorage under the marker.
    await tab.auth.signInWithEmailAndPassword(
      email: 'v@example.com',
      password: 'pw',
    );
    final String uidV = tab.auth.uid!;
    expect(uidV, isNot(uidU));

    release();
    // Not in memory mode: the session reaches IndexedDB, and a later change is stored there.
    await _until(
      () async => (await _raw(name))?.contains(uidV) ?? false,
      'the sign-in to reach IndexedDB',
    );
    rotateTokens();
    await tab.auth.getAccessToken(forceRefresh: true);
    await _until(
      () async => (await _raw(name))?.contains('rotated-1') ?? false,
      'the rotated token to be stored',
    );

    final _Tab reloaded = load();
    await reloaded.auth.restore();
    expect(reloaded.auth.uid, uidV);

    // A sign-out of another tab is still followed.
    await reloaded.auth.signOut();
    await _until(
      () => tab.auth.currentUser == null,
      'the first tab to follow the sign-out',
    );
  });

  // T18, through the shim.
  for (final bool released in <bool>[true, false]) {
    test('T18 a sign-out while IndexedDB is busy completes through the shim '
        'and holds at the next load (the store is '
        '${released ? 'released' : 'never released'})', () async {
      final _Tab tab = load();
      await tab.auth.restore();
      await tab.auth.signInWithEmailAndPassword(
        email: 'u@example.com',
        password: 'pw',
      );
      expect(await _raw(name), contains(tab.auth.uid));
      final void Function() release = await holdStore();

      await tab.auth.signOut().timeout(const Duration(seconds: 2));
      expect(tab.auth.currentUser, isNull);
      await tab.close();
      if (released) {
        release();
      }

      final _Tab next = load();
      await next.auth.restore();
      expect(next.auth.currentUser, isNull);
      if (released) {
        await _until(
          () async => await _raw(name) == null,
          'the session to go from IndexedDB',
        );
      }
    });
  }

  // T19.
  test('T19 a rotated token while IndexedDB is busy: every refresh throws the '
      'storage error, no memory mode, the first refresh after stores '
      'it', () async {
    final _Tab tab = load();
    await tab.auth.restore();
    await tab.auth.signInWithEmailAndPassword(
      email: 'u@example.com',
      password: 'pw',
    );
    final String uid = tab.auth.uid!;
    rotateTokens();
    final void Function() release = await holdStore();

    await expectLater(
      tab.auth.getAccessToken(forceRefresh: true),
      throwsA(anything),
    );
    await expectLater(
      tab.auth.getAccessToken(forceRefresh: true),
      throwsA(anything),
    );
    expect(tab.auth.uid, uid);
    // Nothing went to localStorage: an update is never recorded under the marker.
    expect(ownKeys(), isEmpty);

    release();
    await tab.auth.getAccessToken(forceRefresh: true);
    final String newest = tab.auth.refreshToken!;
    expect(newest, contains('rotated-3'));
    // In memory mode nothing would arrive here.
    expect(await _raw(name), contains(newest));

    final _Tab reloaded = load();
    await reloaded.auth.restore();
    expect(reloaded.auth.uid, uid);
    expect(reloaded.auth.refreshToken, newest);
  });

  // G3, through the shim.
  test('G3 without localStorage a sign-in at a busy start turns the shim to '
      'memory, as before', () async {
    final String uidU = await seed('u@example.com');
    final void Function() release = await holdStore();
    final _Tab tab = load(localStorage: false);
    await tab.auth.restore().then<void>((_) {}, onError: (Object _) {});

    // The shim never fails a sign-in.
    await tab.auth.signInWithEmailAndPassword(
      email: 'v@example.com',
      password: 'pw',
    );
    final String uidV = tab.auth.uid!;
    expect(uidV, isNot(uidU));
    expect(ownKeys(), isEmpty);

    release();
    rotateTokens();
    // Memory mode: the update stays in memory, and the session never reaches IndexedDB.
    await tab.auth.getAccessToken(forceRefresh: true);
    await Future<void>.delayed(const Duration(milliseconds: 500));
    expect(await _raw(name), isNot(contains(uidV)));
    expect(tab.auth.uid, uidV);
  });
}
