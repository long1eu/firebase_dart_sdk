// A session is bound to the backend that issued it (the real service, or one Auth emulator origin), and the
// emulator configuration of an instance is fixed once the instance was used:
//
// * useAuthEmulator with another configuration throws emulator-config-failed after a request was started, after
//   signOut, updateCurrentUser, setStorage and setPersistence, and on an instance of forApp;
// * before that, it leaves the instance as a new one constructed with that emulatorHost would be;
// * the stored session of another backend is not loaded, not deleted, and its refresh token is sent nowhere.
//
// The storage is the real FileAuthStorage (one file per test). The wrappers around it only delay or fail its reads
// and report the writes of "another tab"; the stored strings are those the package writes, except where a test
// names the format by hand.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'fakes.dart';
import 'harness.dart';

const String _key = 'firebase_auth_providers_dart:$apiKey';
const String _emulator = '127.0.0.1:9099';
const String _emulatorOrigin = 'http://127.0.0.1:9099';
const String _email = 'a@x.com';
const String _uid = 'uid-of-a@x.com';

class _Refused implements Exception {
  const _Refused();

  @override
  String toString() => 'the storage refused the read';
}

/// The real storage, whose reads can be held and then let through or failed, one by one.
class _Slow implements AuthStorage {
  _Slow(this.inner);

  final AuthStorage inner;

  /// While set, a read waits in [pending].
  bool hold = false;
  final List<Completer<bool>> pending = <Completer<bool>>[];
  int reads = 0;
  int deletes = 0;
  bool failDeletes = false;

  /// Called once, when the next read has its value and before it returns it.
  void Function()? afterRead;

  @override
  Future<String?> read(String key) async {
    reads++;
    if (hold) {
      final Completer<bool> gate = Completer<bool>();
      pending.add(gate);
      if (!await gate.future) {
        throw const _Refused();
      }
    }
    final String? value = await inner.read(key);
    final void Function()? hook = afterRead;
    afterRead = null;
    hook?.call();
    return value;
  }

  @override
  Future<void> write(String key, String? value) async {
    if (value == null) {
      deletes++;
      if (failDeletes) {
        throw const _Refused();
      }
    }
    await inner.write(key, value);
  }

  /// Lets the oldest held read through, or fails it.
  void release({bool fail = false}) => pending.removeAt(0).complete(!fail);
}

/// The real storage as that of one tab of a browser: it reports the writes of the other tabs.
class _Tab implements ObservableAuthStorage {
  _Tab(this.inner);

  final AuthStorage inner;
  final StreamController<String> _changes = StreamController<String>.broadcast(
    sync: true,
  );

  Future<void> writeElsewhere(String key, String? value) async {
    await inner.write(key, value);
    _changes.add(key);
  }

  @override
  FutureOr<String?> read(String key) => inner.read(key);

  @override
  FutureOr<void> write(String key, String? value) => inner.write(key, value);

  @override
  Future<({bool written, String? existing})> writeIf(
    String key,
    String value,
    bool Function(String? existing) replaces,
  ) => writeIfByReadThenWrite(this, key, value, replaces);

  @override
  Stream<void> changes(String key) =>
      _changes.stream.where((String changed) => changed == key);
}

class _AppCheck implements AppCheckTokenProvider {
  _AppCheck(this._getToken);

  final Future<AppCheckTokenResult> Function() _getToken;

  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) =>
      _getToken();

  @override
  Stream<AppCheckTokenResult> get onTokenChanged =>
      const Stream<AppCheckTokenResult>.empty();
}

/// Real time: the storage is a file.
Future<void> _settle() =>
    Future<void>.delayed(const Duration(milliseconds: 60));

Future<void> _ignoring(Future<Object?> Function() action) async {
  try {
    await action();
  } on Object {
    // Only that the call was made matters.
  }
}

void main() {
  late FakeBackend backend;
  late Directory root;
  late FileAuthStorage file;
  final List<FirebaseAuth> created = <FirebaseAuth>[];

  /// The refresh tokens the fake hands out for the emulator start with `emu:`, those of the real service with
  /// `refresh:`, for the same uid.
  Future<http.Response> answer(http.Request request) async {
    final http.Response response = await backend.answer(request);
    if (request.url.host != '127.0.0.1') {
      return response;
    }
    return http.Response(
      response.body.replaceAll('"refresh:', '"emu:'),
      response.statusCode,
      headers: response.headers,
    );
  }

  FirebaseAuth create({String? emulatorHost, AuthStorage? storage}) {
    final FirebaseAuth auth = backend.create(
      emulatorHost: emulatorHost,
      storage: storage ?? file,
    );
    created.add(auth);
    return auth;
  }

  /// Signs [email] in on an instance of the backend and returns what it stored: the string the package writes.
  Future<String> storeSession({
    String? emulatorHost,
    String email = _email,
  }) async {
    final FirebaseAuth auth = create(emulatorHost: emulatorHost);
    await auth.signInWithEmailAndPassword(email: email, password: 'secret');
    await auth.dispose();
    backend.requests.clear();
    return (await file.read(_key))!;
  }

  /// The refresh tokens that were sent, by the host they were sent to.
  List<(String, String)> sentRefreshTokens() => <(String, String)>[
    for (final http.Request r in backend.requests)
      if (r.url.pathSegments.last == 'token')
        (r.url.host, r.bodyFields['refresh_token']!),
  ];

  void expectUnchanged(FirebaseAuth auth) {
    expect(
      () => auth.useAuthEmulator(_emulator),
      throwsAuth('emulator-config-failed'),
    );
    expect(auth.emulatorConfig, isNull);
    expect(auth.emulatorHost, isNull);
  }

  setUp(() {
    backend = FakeBackend();
    backend.handler = answer;
    root = Directory.systemTemp.createTempSync('emulator_binding_');
    file = FileAuthStorage('${root.path}/session.json');
  });

  tearDown(() async {
    for (final FirebaseAuth auth in created) {
      await auth.dispose();
    }
    created.clear();
    root.deleteSync(recursive: true);
  });

  group('the latch: useAuthEmulator after the instance was used', () {
    final Map<String, Future<void> Function(FirebaseAuth auth)> uses =
        <String, Future<void> Function(FirebaseAuth auth)>{
          'a sign-in': (FirebaseAuth auth) => auth.signInAnonymously(),
          'a sign-in that failed': (FirebaseAuth auth) {
            backend.on(
              'accounts:signUp',
              (_) => errorResponse('OPERATION_NOT_ALLOWED'),
            );
            return _ignoring(auth.signInAnonymously);
          },
          'getRecaptchaSiteKey': (FirebaseAuth auth) =>
              _ignoring(auth.getRecaptchaSiteKey),
          'validatePassword': (FirebaseAuth auth) =>
              _ignoring(() => auth.validatePassword('secret')),
          'signOut': (FirebaseAuth auth) => auth.signOut(),
          'updateCurrentUser(null)': (FirebaseAuth auth) =>
              auth.updateCurrentUser(null),
          'setStorage': (FirebaseAuth auth) =>
              auth.setStorage(InMemoryAuthStorage()),
          'setPersistence': (FirebaseAuth auth) =>
              auth.setPersistence(AuthPersistence.session),
        };

    for (final MapEntry<String, Future<void> Function(FirebaseAuth auth)> use
        in uses.entries) {
      test(
        '${use.key}: another configuration throws, nothing changes',
        () async {
          final FirebaseAuth auth = create();
          await use.value(auth);
          expectUnchanged(auth);
          // A refused value is an ArgumentError first, as before.
          expect(
            () => auth.useAuthEmulator('user@host:1'),
            throwsArgumentError,
          );
        },
      );

      test('${use.key}: the configuration it has is a no-op', () async {
        final FirebaseAuth auth = create(emulatorHost: _emulator);
        await use.value(auth);
        final AuthEmulatorConfig? before = auth.emulatorConfig;
        auth.useAuthEmulator(_emulator);
        expect(auth.emulatorConfig, same(before));
        expect(
          () => auth.useAuthEmulator('127.0.0.1:9100'),
          throwsAuth('emulator-config-failed'),
        );
        expect(
          () => auth.useAuthEmulator(
            _emulator,
            options: const AuthEmulatorOptions(disableWarnings: true),
          ),
          throwsAuth('emulator-config-failed'),
        );
        expect(auth.emulatorConfig, same(before));
      });
    }

    test('getAccessToken with a restored session', () async {
      await storeSession();
      final FirebaseAuth auth = create();
      await auth.restore();
      await auth.getAccessToken(forceRefresh: true);
      expectUnchanged(auth);
      expect(auth.currentUser!.uid, _uid);
      expect(sentRefreshTokens(), <(String, String)>[
        ('securetoken.googleapis.com', 'refresh:$_uid'),
      ]);
    });

    test('an App Check provider that never answers: the sign-in that waits '
        'for it has fixed the configuration', () async {
      final FirebaseAuth auth = FirebaseAuth(
        apiKey: apiKey,
        storage: file,
        appCheck: _AppCheck(() => Completer<AppCheckTokenResult>().future),
        httpClient: MockClient((http.Request request) {
          backend.requests.add(request);
          return backend.handler(request);
        }),
      );
      created.add(auth);
      unawaited(_ignoring(auth.signInAnonymously));
      expectUnchanged(auth);
      await _settle();
      expectUnchanged(auth);
      expect(backend.requests, isEmpty);
    });

    test('signOut, then useAuthEmulator without waiting: refused, and the '
        'sign-out deletes the stored session', () async {
      await storeSession();
      final FirebaseAuth auth = create();
      await auth.restore();
      expect(auth.currentUser!.uid, _uid);
      final Future<void> signedOut = auth.signOut();
      expectUnchanged(auth);
      await signedOut;
      expect(auth.currentUser, isNull);
      expect(await file.read(_key), isNull);
      expect(backend.requests, isEmpty);
    });

    test('setStorage and setPersistence fix it in the call, not when the move '
        'runs', () async {
      for (final Future<void> Function(FirebaseAuth) move
          in <Future<void> Function(FirebaseAuth)>[
            (FirebaseAuth a) => a.setStorage(InMemoryAuthStorage()),
            (FirebaseAuth a) => a.setPersistence(AuthPersistence.none),
          ]) {
        final FirebaseAuth auth = create();
        final Future<void> moved = move(auth);
        expectUnchanged(auth);
        await moved;
      }
    });

    test('updateCurrentUser with the user of another instance, not awaited: '
        'the configuration is fixed in the call', () async {
      final FirebaseAuth source = create(storage: InMemoryAuthStorage());
      final User user = await source.signInWithEmailAndPassword(
        email: _email,
        password: 'secret',
      );
      backend.requests.clear();
      final FirebaseAuth auth = create();
      final Future<void> updated = auth.updateCurrentUser(user);
      expectUnchanged(auth);
      await updated;
      expect(auth.currentUser!.uid, _uid);
      expectUnchanged(auth);
      await auth.getAccessToken(forceRefresh: true);
      expect(sentRefreshTokens(), <(String, String)>[
        ('securetoken.googleapis.com', 'refresh:$_uid'),
      ]);
    });

    test('a disposed instance throws FirebaseAuthDisposedError; a refused '
        'value is an ArgumentError first', () async {
      final FirebaseAuth auth = create();
      await auth.dispose();
      expect(() => auth.useAuthEmulator('user@host:1'), throwsArgumentError);
      expect(
        () => auth.useAuthEmulator(_emulator),
        throwsA(isA<FirebaseAuthDisposedError>()),
      );
      expect(auth.emulatorConfig, isNull);
    });

    group('forApp', () {
      late FirebaseApp app;
      const String appKey = '$_key:binding';

      setUp(() {
        app = FirebaseApp.withOptions(
          const FirebaseOptions(apiKey: apiKey, appId: 'app'),
          name: 'binding',
        );
        addTearDown(app.delete);
      });

      Future<FirebaseAuth> forApp({
        String? emulatorHost,
        AuthStorage? storage,
      }) async {
        final FirebaseAuth auth = await FirebaseAuth.forApp(
          app,
          storage: storage ?? file,
          emulatorHost: emulatorHost,
          httpClient: MockClient((http.Request request) {
            backend.requests.add(request);
            return backend.handler(request);
          }),
        );
        created.add(auth);
        return auth;
      }

      test('signed out: throws with the app name, nothing changes', () async {
        final FirebaseAuth auth = await forApp();
        expect(auth.currentUser, isNull);
        expect(
          () => auth.useAuthEmulator(_emulator),
          throwsA(
            isA<FirebaseAuthException>()
                .having(
                  (FirebaseAuthException e) => e.code,
                  'code',
                  'emulator-config-failed',
                )
                .having(
                  (FirebaseAuthException e) => e.appName,
                  'appName',
                  'binding',
                ),
          ),
        );
        expect(auth.emulatorConfig, isNull);
        expect(backend.requests, isEmpty);
      });

      test('signed in from the storage: throws, the user stays', () async {
        await file.write(appKey, await storeSession());
        final FirebaseAuth auth = await forApp();
        expect(auth.currentUser!.uid, _uid);
        expectUnchanged(auth);
        expect(auth.currentUser!.uid, _uid);
        expect(backend.requests, isEmpty);
      });

      test('after a forApp whose restore threw', () async {
        final _Slow slow = _Slow(file)..hold = true;
        final Future<FirebaseAuth> starting = forApp(storage: slow);
        final Future<void> failed = expectLater(
          starting,
          throwsA(isA<_Refused>()),
        );
        await pump();
        slow.release(fail: true);
        await failed;
        final FirebaseAuth auth = app.authProvider as FirebaseAuth;
        created.add(auth);
        expectUnchanged(auth);
      });

      test('with the emulator: the same configuration is a no-op', () async {
        final FirebaseAuth auth = await forApp(emulatorHost: _emulator);
        auth.useAuthEmulator(_emulator);
        expect(
          () => auth.useAuthEmulator('localhost:9099'),
          throwsAuth('emulator-config-failed'),
        );
        expect(auth.emulatorHost, _emulator);
      });
    });
  });

  group('a stored session of another backend', () {
    test('of the real service, on an instance constructed with an emulator: '
        'not loaded, not deleted, nothing sent', () async {
      final String stored = await storeSession();
      expect(
        (jsonDecode(stored) as Map<String, Object?>)['backend'],
        'production',
      );
      final FirebaseAuth auth = create(emulatorHost: _emulator);
      await auth.restore();
      expect(auth.currentUser, isNull);
      await expectLater(
        auth.getAccessToken(forceRefresh: true),
        throwsA(anything),
      );
      await auth.signOut();
      expect(await file.read(_key), stored);
      expect(backend.requests, isEmpty);
    });

    test('of an emulator, on an instance of the real service', () async {
      final String stored = await storeSession(emulatorHost: _emulator);
      expect(
        (jsonDecode(stored) as Map<String, Object?>)['backend'],
        _emulatorOrigin,
      );
      final FirebaseAuth auth = create();
      await auth.restore();
      expect(auth.currentUser, isNull);
      await auth.signOut();
      expect(await file.read(_key), stored);
      expect(backend.requests, isEmpty);
    });

    test('of another emulator origin (localhost is not 127.0.0.1)', () async {
      final String stored = await storeSession(emulatorHost: _emulator);
      for (final String other in <String>['localhost:9099', '127.0.0.1:9100']) {
        final FirebaseAuth auth = create(emulatorHost: other);
        await auth.restore();
        expect(auth.currentUser, isNull, reason: other);
        await auth.signOut();
      }
      expect(await file.read(_key), stored);
      expect(backend.requests, isEmpty);
    });

    test(
      'a later sign-in writes over it, with the backend of the instance',
      () async {
        await storeSession();
        final FirebaseAuth auth = create(emulatorHost: _emulator);
        await auth.restore();
        await auth.signInWithEmailAndPassword(
          email: 'b@x.com',
          password: 'secret',
        );
        final Map<String, Object?> now =
            jsonDecode((await file.read(_key))!) as Map<String, Object?>;
        expect(now['version'], 3);
        expect(now['backend'], _emulatorOrigin);
        expect(now['uid'], 'uid-of-b@x.com');
        expect(now['refreshToken'], 'emu:uid-of-b@x.com');
        expect(
          backend.requests.every((http.Request r) => r.url.host == '127.0.0.1'),
          isTrue,
        );
      },
    );

    test('updateCurrentUser refuses the user of an instance of another '
        'backend', () async {
      final FirebaseAuth production = create(storage: InMemoryAuthStorage());
      final FirebaseAuth emulator = create(
        emulatorHost: _emulator,
        storage: InMemoryAuthStorage(),
      );
      final User ofProduction = await production.signInWithEmailAndPassword(
        email: _email,
        password: 'secret',
      );
      final User ofEmulator = await emulator.signInWithEmailAndPassword(
        email: 'b@x.com',
        password: 'secret',
      );
      await expectLater(
        emulator.updateCurrentUser(ofProduction),
        throwsAuth('invalid-user-token'),
      );
      await expectLater(
        production.updateCurrentUser(ofEmulator),
        throwsAuth('invalid-user-token'),
      );
      expect(emulator.currentUser!.uid, 'uid-of-b@x.com');
      expect(production.currentUser!.uid, _uid);
      await emulator.getAccessToken(forceRefresh: true);
      await production.getAccessToken(forceRefresh: true);
      expect(sentRefreshTokens(), <(String, String)>[
        ('127.0.0.1', 'emu:uid-of-b@x.com'),
        ('securetoken.googleapis.com', 'refresh:$_uid'),
      ]);
    });
  });

  group('a permitted switch is a new instance with that emulatorHost', () {
    /// How long the storage holds a read, in turns of the event loop, before and after the switch.
    const List<(int, int)> delays = <(int, int)>[
      (0, 0),
      (1, 0),
      (0, 1),
      (3, 2),
    ];

    Future<void> turns(int count) async {
      for (int i = 0; i < count; i++) {
        await pump();
      }
    }

    Future<void> releaseAll(_Slow slow) async {
      slow.hold = false;
      for (int i = 0; i < 6; i++) {
        while (slow.pending.isNotEmpty) {
          slow.release();
        }
        await _settle();
      }
    }

    for (final (int before, int after) in delays) {
      test('the session of the emulator is stored, the switch comes while the '
          'restore reads ($before, $after)', () async {
        final String stored = await storeSession(emulatorHost: _emulator);
        final FirebaseAuth fresh = create(emulatorHost: _emulator);
        await fresh.restore();

        final _Slow slow = _Slow(file)..hold = true;
        final FirebaseAuth auth = create(storage: slow);
        final List<User?> states = <User?>[];
        final Future<void> first = auth.restore();
        // A listener that comes while the first restore reads, before the switch.
        auth.authStateChanges().listen(states.add);
        await turns(before);
        auth.useAuthEmulator(_emulator);
        await turns(after);
        await releaseAll(slow);
        await first;
        await auth.authStateReady();
        expect(auth.currentUser, fresh.currentUser);
        expect(auth.currentUser!.uid, _uid);
        expect(auth.emulatorHost, _emulator);
        expect(await file.read(_key), stored);
        expect(backend.requests, isEmpty);
        await pump();
        // As on a new instance of the emulator: no "nobody" between the two restores.
        expect(states, <User?>[fresh.currentUser]);

        await auth.getAccessToken(forceRefresh: true);
        expect(sentRefreshTokens(), <(String, String)>[
          ('127.0.0.1', 'emu:$_uid'),
        ]);
      });

      test('the session of the real service is stored, the switch comes while '
          'the restore reads ($before, $after)', () async {
        final String stored = await storeSession();
        final _Slow slow = _Slow(file)..hold = true;
        final FirebaseAuth auth = create(storage: slow);
        final List<User?> states = <User?>[];
        auth.authStateChanges().listen(states.add);
        final Future<void> first = auth.restore();
        await turns(before);
        auth.useAuthEmulator(_emulator);
        await turns(after);
        await releaseAll(slow);
        await first;
        await auth.authStateReady();
        expect(auth.currentUser, isNull);
        expect(states.whereType<User>(), isEmpty);
        await auth.signOut();
        expect(await file.read(_key), stored);
        expect(slow.deletes, 0);
        expect(backend.requests, isEmpty);

        await auth.signInWithEmailAndPassword(
          email: 'b@x.com',
          password: 'secret',
        );
        expect(
          backend.requests.every((http.Request r) => r.url.host == '127.0.0.1'),
          isTrue,
        );
        expect(
          (jsonDecode((await file.read(_key))!)
              as Map<String, Object?>)['backend'],
          _emulatorOrigin,
        );
      });
    }

    test('the session of the emulator is stored, the switch comes after the '
        'restore: signed in, as a new instance', () async {
      final String stored = await storeSession(emulatorHost: _emulator);
      final FirebaseAuth fresh = create(emulatorHost: _emulator);
      await fresh.restore();

      final FirebaseAuth auth = create();
      await auth.restore();
      expect(auth.currentUser, isNull);
      auth.useAuthEmulator(_emulator);
      await auth.authStateReady();
      expect(auth.currentUser, fresh.currentUser);
      expect(auth.currentUser!.uid, _uid);
      expect(await file.read(_key), stored);
      expect(backend.requests, isEmpty);
    });

    test(
      'the session of the real service is stored, the switch comes after '
      'the restore: signed out in memory, the stored session stays',
      () async {
        final String stored = await storeSession();
        final _Slow slow = _Slow(file);
        final FirebaseAuth auth = create(storage: slow);
        await auth.restore();
        expect(auth.currentUser!.uid, _uid);
        final List<User?> states = <User?>[];
        auth.authStateChanges().listen(states.add);
        await pump();
        auth.useAuthEmulator(_emulator);
        expect(auth.currentUser, isNull);
        await auth.authStateReady();
        await _settle();
        expect(auth.currentUser, isNull);
        expect(states, <Matcher>[isNotNull, isNull]);
        await auth.signOut();
        expect(await file.read(_key), stored);
        expect(slow.deletes, 0);
        expect(backend.requests, isEmpty);

        await auth.signInWithEmailAndPassword(
          email: _email,
          password: 'secret',
        );
        await auth.getAccessToken(forceRefresh: true);
        expect(sentRefreshTokens(), <(String, String)>[
          ('127.0.0.1', 'emu:$_uid'),
        ]);
        final Map<String, Object?> now =
            jsonDecode((await file.read(_key))!) as Map<String, Object?>;
        expect(now['backend'], _emulatorOrigin);
        expect(now['refreshToken'], 'emu:$_uid');
      },
    );

    test('without a restore before it, the switch reads nothing', () async {
      await storeSession(emulatorHost: _emulator);
      final _Slow slow = _Slow(file);
      final FirebaseAuth auth = create(storage: slow);
      auth.useAuthEmulator(_emulator);
      await _settle();
      expect(slow.reads, 0);
      expect(auth.currentUser, isNull);
      // Not used yet: a second switch is permitted too.
      auth.useAuthEmulator('127.0.0.1:9100');
      expect(auth.emulatorHost, '127.0.0.1:9100');
      await auth.restore();
      expect(auth.currentUser, isNull);
      auth.useAuthEmulator(_emulator);
      await auth.authStateReady();
      expect(auth.currentUser!.uid, _uid);
    });

    test(
      'the read of the first restore fails after the switch: the instance '
      'does not take the storage for unknown, a signOut deletes nothing',
      () async {
        final String stored = await storeSession();
        final _Slow slow = _Slow(file)..hold = true;
        final FirebaseAuth auth = create(storage: slow);
        final Future<void> first = auth.restore();
        final Future<void> firstFailed = expectLater(
          first,
          throwsA(isA<_Refused>()),
        );
        await pump();
        auth.useAuthEmulator(_emulator);
        await pump();
        // The read of the first restore fails; every later one succeeds.
        slow.release(fail: true);
        await firstFailed;
        await releaseAll(slow);
        await auth.authStateReady();
        expect(auth.currentUser, isNull);
        await auth.signOut();
        expect(await file.read(_key), stored);
        expect(slow.deletes, 0);
        expect(backend.requests, isEmpty);
      },
    );

    test('the read of the restore the switch started fails, after the read of '
        'the first restore (the reads of a key run one after the other): '
        'useAuthEmulator does not throw, authStateReady does', () async {
      await storeSession();
      final _Slow slow = _Slow(file)..hold = true;
      final FirebaseAuth auth = create(storage: slow);
      final Future<void> first = auth.restore();
      await pump();
      auth.useAuthEmulator(_emulator);
      final Future<void> readyFailed = expectLater(
        auth.authStateReady(),
        throwsA(isA<_Refused>()),
      );
      await pump();
      // One read at a time: that of the first restore succeeds, then that of the second fails.
      expect(slow.pending, hasLength(1));
      slow.release();
      await _settle();
      slow.release(fail: true);
      await first;
      await readyFailed;
      slow.hold = false;
      expect(auth.currentUser, isNull);
      // What the storage holds is not known to this instance: if in doubt, signOut deletes.
      await auth.signOut();
      expect(slow.deletes, 1);
      expect(await file.read(_key), isNull);
      expect(backend.requests, isEmpty);
    });

    for (int depth = 0; depth <= 3; depth++) {
      test(
        'the switch comes in a microtask after the read of the restore '
        '(depth $depth): no stream ends on the user of the real service',
        () async {
          final String stored = await storeSession();
          final _Slow slow = _Slow(file);
          final FirebaseAuth auth = create(storage: slow);
          final Map<String, List<User?>> events = <String, List<User?>>{
            'authStateChanges': <User?>[],
            'idTokenChanges': <User?>[],
            'userChanges': <User?>[],
          };
          auth.authStateChanges().listen(events['authStateChanges']!.add);
          auth.idTokenChanges().listen(events['idTokenChanges']!.add);
          auth.userChanges().listen(events['userChanges']!.add);
          bool switched = false;
          void later(int left) {
            if (left == 0) {
              auth.useAuthEmulator(_emulator);
              switched = true;
            } else {
              scheduleMicrotask(() => later(left - 1));
            }
          }

          slow.afterRead = () => later(depth);
          await auth.restore();
          await auth.authStateReady();
          await _settle();
          expect(switched, isTrue);
          expect(auth.emulatorHost, _emulator);
          expect(auth.currentUser, isNull);
          // The switch lands before the restore has announced its user (no user in any stream) or after it (the
          // user, then the sign-out of the switch). Never a user as the last event of an instance without one.
          for (final MapEntry<String, List<User?>> of in events.entries) {
            expect(
              of.value.lastOrNull,
              isNull,
              reason: '${of.key}: ${of.value}',
            );
          }
          expect(events['authStateChanges'], isNotEmpty);
          await auth.signOut();
          expect(await file.read(_key), stored);
          expect(backend.requests, isEmpty);
        },
      );
    }
  });

  group('a move with nobody signed in', () {
    final Map<String, Future<void> Function(FirebaseAuth auth)> moves =
        <String, Future<void> Function(FirebaseAuth auth)>{
          'setStorage': (FirebaseAuth auth) =>
              auth.setStorage(InMemoryAuthStorage()),
          'setPersistence(session)': (FirebaseAuth auth) =>
              auth.setPersistence(AuthPersistence.session),
        };

    for (final MapEntry<String, Future<void> Function(FirebaseAuth auth)> move
        in moves.entries) {
      test('${move.key} on an emulator instance leaves the stored session of '
          'the real service', () async {
        final String stored = await storeSession();
        final _Slow slow = _Slow(file);
        final FirebaseAuth auth = create(
          emulatorHost: _emulator,
          storage: slow,
        );
        await auth.restore();
        await move.value(auth);
        expect(await file.read(_key), stored);
        expect(slow.deletes, 0);
        // Without a restore before it, too.
        final FirebaseAuth other = create(
          emulatorHost: _emulator,
          storage: slow,
        );
        await move.value(other);
        expect(await file.read(_key), stored);
        expect(slow.deletes, 0);
        expect(backend.requests, isEmpty);
      });

      test('${move.key} on an instance of the real service leaves the stored '
          'session of the emulator', () async {
        final String stored = await storeSession(emulatorHost: _emulator);
        final _Slow slow = _Slow(file);
        final FirebaseAuth auth = create(storage: slow);
        await auth.restore();
        await move.value(auth);
        expect(await file.read(_key), stored);
        expect(slow.deletes, 0);
      });

      test('${move.key} leaves a value this package did not write', () async {
        await file.write(_key, 'not a session');
        final _Slow slow = _Slow(file);
        final FirebaseAuth auth = create(storage: slow);
        await auth.restore();
        await move.value(auth);
        expect(await file.read(_key), 'not a session');
        expect(slow.deletes, 0);
      });

      test('${move.key} after a restore whose read failed empties the storage '
          'it could not read', () async {
        await storeSession();
        final _Slow slow = _Slow(file)..hold = true;
        final FirebaseAuth auth = create(
          emulatorHost: _emulator,
          storage: slow,
        );
        final Future<void> failed = expectLater(
          auth.restore(),
          throwsA(isA<_Refused>()),
        );
        await pump();
        slow.release(fail: true);
        await failed;
        slow.hold = false;
        await move.value(auth);
        expect(await file.read(_key), isNull);
      });

      test('${move.key} with a delete owed in the storage it leaves makes that '
          'delete', () async {
        final _Slow slow = _Slow(file);
        final FirebaseAuth auth = create(storage: slow);
        await auth.signInWithEmailAndPassword(
          email: _email,
          password: 'secret',
        );
        slow.failDeletes = true;
        await expectLater(auth.signOut(), throwsA(isA<_Refused>()));
        expect(auth.currentUser, isNull);
        expect(await file.read(_key), isNotNull);
        slow.failDeletes = false;
        await move.value(auth);
        expect(await file.read(_key), isNull);
      });

      test('${move.key} with a user signed in still empties the storage it '
          'leaves', () async {
        await storeSession();
        final FirebaseAuth auth = create();
        await auth.restore();
        expect(auth.currentUser!.uid, _uid);
        await move.value(auth);
        expect(await file.read(_key), isNull);
        expect(auth.currentUser!.uid, _uid);
      });
    }

    // The storage moved TO. It is wrapped (a new object over the file), as a new process sees it: the lane of
    // this process knows what the file itself holds from the sign-in of storeSession, and skips deletes there.
    final Map<
      String,
      ({
        FirebaseAuth Function(String? emulatorHost, AuthStorage target) make,
        Future<void> Function(FirebaseAuth auth, AuthStorage target) move,
      })
    >
    movesTo =
        <
          String,
          ({
            FirebaseAuth Function(String? emulatorHost, AuthStorage target)
            make,
            Future<void> Function(FirebaseAuth auth, AuthStorage target) move,
          })
        >{
          'setStorage': (
            make: (String? emulatorHost, AuthStorage target) => create(
              emulatorHost: emulatorHost,
              storage: InMemoryAuthStorage(),
            ),
            move: (FirebaseAuth auth, AuthStorage target) =>
                auth.setStorage(target),
          ),
          'setPersistence(session)': (
            make: (String? emulatorHost, AuthStorage target) {
              final FirebaseAuth auth = backend.create(
                emulatorHost: emulatorHost,
                storage: InMemoryAuthStorage(),
                sessionStorage: target,
              );
              created.add(auth);
              return auth;
            },
            move: (FirebaseAuth auth, AuthStorage target) =>
                auth.setPersistence(AuthPersistence.session),
          ),
        };

    for (final String name in movesTo.keys) {
      final FirebaseAuth Function(String? emulatorHost, AuthStorage target)
      make = movesTo[name]!.make;
      final Future<void> Function(FirebaseAuth auth, AuthStorage target) to =
          movesTo[name]!.move;

      test('$name on an emulator instance to a storage that holds a session '
          'of the real service leaves it there', () async {
        final String stored = await storeSession();
        for (final bool restore in <bool>[true, false]) {
          final _Slow target = _Slow(file);
          final FirebaseAuth auth = make(_emulator, target);
          if (restore) {
            await auth.restore();
          }
          await to(auth, target);
          expect(auth.currentUser, isNull);
          expect(await file.read(_key), stored, reason: 'restore: $restore');
          expect(target.deletes, 0);
          // Nor when it moves away again, nor at a sign-out.
          await auth.signOut();
          await auth.setStorage(InMemoryAuthStorage());
          expect(await file.read(_key), stored, reason: 'restore: $restore');
          expect(target.deletes, 0);
        }
        expect(backend.requests, isEmpty);
      });

      test('$name on an instance of the real service to a storage that holds '
          'a session of an emulator leaves it there', () async {
        final String stored = await storeSession(emulatorHost: _emulator);
        final _Slow target = _Slow(file);
        final FirebaseAuth auth = make(null, target);
        await auth.restore();
        await to(auth, target);
        expect(await file.read(_key), stored);
        expect(target.deletes, 0);
      });

      test('$name to a storage that holds a value this package did not write '
          'leaves it there', () async {
        await file.write(_key, 'not a session');
        final _Slow target = _Slow(file);
        final FirebaseAuth auth = make(_emulator, target);
        await auth.restore();
        await to(auth, target);
        expect(await file.read(_key), 'not a session');
        expect(target.deletes, 0);
        expect(target.reads, 0);
      });

      test('$name to a storage, a sign-in there, and a move away: the session '
          'moves on and the storage is emptied', () async {
        final _Slow target = _Slow(file);
        final FirebaseAuth auth = make(null, target);
        await to(auth, target);
        expect(target.deletes, 0);
        await auth.signInWithEmailAndPassword(
          email: _email,
          password: 'secret',
        );
        expect(await file.read(_key), isNotNull);
        await auth.setStorage(InMemoryAuthStorage());
        expect(await file.read(_key), isNull);
        expect(auth.currentUser!.uid, _uid);
      });
    }

    test('a storage moved to with nobody signed in was not looked at: the '
        'move away from it deletes a session of this backend there, and '
        'leaves that of another', () async {
      final String stored = await storeSession();
      final _Slow target = _Slow(file);
      final FirebaseAuth auth = create(storage: InMemoryAuthStorage());
      await auth.setStorage(target);
      expect(await file.read(_key), stored);
      expect(target.reads, 0);
      await auth.setStorage(InMemoryAuthStorage());
      expect(await file.read(_key), isNull);
      expect(target.deletes, 1);

      final String again = await storeSession();
      final _Slow second = _Slow(file);
      final FirebaseAuth emulator = create(
        emulatorHost: _emulator,
        storage: InMemoryAuthStorage(),
      );
      await emulator.setStorage(second);
      await emulator.setStorage(InMemoryAuthStorage());
      expect(await file.read(_key), again);
      expect(second.deletes, 0);
      expect(backend.requests, isEmpty);
    });

    test('a move that emptied the storage it left has not looked at the one '
        'it moved to: the next move away looks there', () async {
      // The restore cannot read the storage, so the move away empties it (a write, not to the new storage).
      final _Slow unreadable = _Slow(InMemoryAuthStorage())..hold = true;
      final FirebaseAuth auth = create(storage: unreadable);
      final Future<void> failed = expectLater(
        auth.restore(),
        throwsA(isA<_Refused>()),
      );
      await pump();
      unreadable.release(fail: true);
      await failed;
      await storeSession();
      final _Slow target = _Slow(file);
      await auth.setStorage(target);
      expect(unreadable.deletes, 1);
      expect(await file.read(_key), isNotNull);
      expect(target.reads, 0);
      await auth.setStorage(InMemoryAuthStorage());
      expect(await file.read(_key), isNull);
      expect(target.deletes, 1);
    });

    test('a move that wrote to the storage it moved to (the session, then '
        'its delete after a sign-out in another tab) has seen it: the next '
        'move away does not look, a session stored there since stays', () async {
      final InMemoryAuthStorage shared = InMemoryAuthStorage();
      final _Tab tab = _Tab(shared);
      final FirebaseAuth auth = create(storage: tab);
      await auth.signInWithEmailAndPassword(email: _email, password: 'secret');
      // Another tab signs out; its event is not delivered before the move, which looks once more as it leaves.
      shared.write(_key, null);
      final _Slow target = _Slow(file);
      await auth.setStorage(target);
      expect(auth.currentUser, isNull);
      expect(await file.read(_key), isNull);
      expect(target.deletes, 1);
      // Another process signs in on the file.
      final String stored = await storeSession();
      final int reads = target.reads;
      await auth.setStorage(InMemoryAuthStorage());
      expect(await file.read(_key), stored);
      expect(target.reads, reads);
      expect(target.deletes, 1);
    });

    // The storage moved AWAY from, never read by the instance (the constructor, no restore): wrapped as above.
    for (final MapEntry<String, Future<void> Function(FirebaseAuth auth)> move
        in moves.entries) {
      test('${move.key} without a restore deletes the session of its own '
          'backend from the storage it leaves', () async {
        await storeSession();
        final _Slow slow = _Slow(file);
        final FirebaseAuth auth = create(storage: slow);
        await move.value(auth);
        expect(auth.currentUser, isNull);
        expect(await file.read(_key), isNull);
        expect(slow.deletes, 1);
        expect(backend.requests, isEmpty);

        // The same on an emulator instance over a session of that emulator.
        await storeSession(emulatorHost: _emulator);
        final _Slow second = _Slow(file);
        final FirebaseAuth emulator = create(
          emulatorHost: _emulator,
          storage: second,
        );
        await move.value(emulator);
        expect(await file.read(_key), isNull);
        expect(second.deletes, 1);
      });

      test('${move.key} and restore() in one turn, the move first: the '
          'restored session moves, it is not deleted unread', () async {
        await storeSession();
        final FirebaseAuth auth = create(storage: _Slow(file));
        final Future<void> moving = move.value(auth);
        final Future<void> restoring = auth.restore();
        await Future.wait(<Future<void>>[moving, restoring]);
        expect(auth.currentUser!.uid, _uid);
        expect(await file.read(_key), isNull);
        expect(backend.requests, isEmpty);
      });

      test('${move.key}, and restore() some microtasks behind it: the session '
          'never stays in the storage that is left', () async {
        for (int behind = 1; behind <= 8; behind++) {
          await storeSession();
          final _Slow slow = _Slow(file);
          final FirebaseAuth auth = create(storage: slow);
          final Future<void> moving = move.value(auth);
          final Completer<void> restored = Completer<void>();
          void later(int microtasks) => scheduleMicrotask(
            () => microtasks > 1
                ? later(microtasks - 1)
                : restored.complete(auth.restore()),
          );
          later(behind);
          await Future.wait(<Future<void>>[moving, restored.future]);
          await _settle();
          // Moved with its user (the restore read before the switch), or deleted by the look of the move.
          expect(await file.read(_key), isNull, reason: '$behind behind');
          expect(slow.deletes, 1, reason: '$behind behind');
          await auth.dispose();
        }
        expect(backend.requests, isEmpty);
      });

      test('${move.key} without a restore leaves the session of another '
          'backend and a value this package did not write', () async {
        final String stored = await storeSession(emulatorHost: _emulator);
        final _Slow slow = _Slow(file);
        await move.value(create(storage: slow));
        expect(await file.read(_key), stored);
        expect(slow.deletes, 0);
        // Of another emulator origin.
        final _Slow other = _Slow(file);
        await move.value(
          create(emulatorHost: 'localhost:9099', storage: other),
        );
        expect(await file.read(_key), stored);
        expect(other.deletes, 0);

        await file.write(_key, 'not a session');
        final _Slow foreign = _Slow(file);
        await move.value(create(storage: foreign));
        expect(await file.read(_key), 'not a session');
        expect(foreign.deletes, 0);
        expect(backend.requests, isEmpty);
      });

      test('${move.key} without a restore, the storage it leaves cannot be '
          'read: emptied', () async {
        await storeSession(emulatorHost: _emulator);
        final _Slow slow = _Slow(file)..hold = true;
        final FirebaseAuth auth = create(storage: slow);
        final Future<void> moving = move.value(auth);
        await pump();
        slow.release(fail: true);
        await moving;
        expect(await file.read(_key), isNull);
      });

      test('${move.key} without a restore, the delete is refused: owed, and '
          'made by the next move', () async {
        await storeSession();
        final _Slow slow = _Slow(file)..failDeletes = true;
        final FirebaseAuth auth = create(storage: slow);
        await expectLater(move.value(auth), throwsA(isA<_Refused>()));
        expect(await file.read(_key), isNotNull);
        slow.failDeletes = false;
        await auth.setStorage(InMemoryAuthStorage());
        expect(await file.read(_key), isNull);
      });

      test('${move.key} after a restore that read the storage does not look '
          'again: a session stored there since stays', () async {
        final _Slow slow = _Slow(file);
        final FirebaseAuth auth = create(storage: slow);
        await auth.restore();
        expect(auth.currentUser, isNull);
        // Another process signs in on the same file.
        final String stored = await storeSession();
        final int reads = slow.reads;
        await move.value(auth);
        expect(await file.read(_key), stored);
        expect(slow.reads, reads);
        expect(slow.deletes, 0);
      });

      test('${move.key} after a sign-in and a sign-out, without a restore, '
          'does not look again: a session stored there since stays', () async {
        final _Slow slow = _Slow(file);
        final FirebaseAuth auth = create(storage: slow);
        await auth.signInWithEmailAndPassword(
          email: _email,
          password: 'secret',
        );
        await auth.signOut();
        expect(await file.read(_key), isNull);
        expect(slow.deletes, 1);
        // Another process signs in on the same file.
        final String stored = await storeSession();
        final int reads = slow.reads;
        await move.value(auth);
        expect(await file.read(_key), stored);
        expect(slow.reads, reads);
        expect(slow.deletes, 1);
      });

      test('${move.key} without a restore leaves the session a live instance '
          'of this process keeps in the same storage', () async {
        final FirebaseAuth live = create();
        await live.signInWithEmailAndPassword(
          email: _email,
          password: 'secret',
        );
        final String stored = (await file.read(_key))!;
        // On the file itself: the lane knows whose it is.
        await move.value(create());
        expect(await file.read(_key), stored);
        expect(live.currentUser!.uid, _uid);
      });
    }

    test('AuthPersistence.none empties the local storage whatever it holds: '
        'setPersistence and the constructor, on an emulator instance over a '
        'session of the real service', () async {
      await storeSession();
      final FirebaseAuth auth = create(emulatorHost: _emulator);
      await auth.restore();
      expect(auth.currentUser, isNull);
      await auth.setPersistence(AuthPersistence.none);
      expect(await file.read(_key), isNull);

      await storeSession();
      final FirebaseAuth second = backend.create(
        emulatorHost: _emulator,
        storage: file,
        persistence: AuthPersistence.none,
      );
      created.add(second);
      await second.restore();
      expect(second.currentUser, isNull);
      expect(await file.read(_key), isNull);
      expect(backend.requests, isEmpty);
    });
  });

  group('the stored format', () {
    String handWritten(Map<String, Object?> head) =>
        jsonEncode(<String, Object?>{
          ...head,
          'uid': _uid,
          'email': _email,
          'refreshToken': 'refresh:$_uid',
        });

    Future<String?> restoredOn(String? emulatorHost, String stored) async {
      await file.write(_key, stored);
      final FirebaseAuth auth = create(emulatorHost: emulatorHost);
      await auth.restore();
      final String? uid = auth.currentUser?.uid;
      if (uid == null) {
        // Nobody signed in: the sign-out deletes nothing.
        await auth.signOut();
        expect(await file.read(_key), stored);
      }
      await auth.dispose();
      return uid;
    }

    final Map<String, Map<String, Object?>>
    ofProduction = <String, Map<String, Object?>>{
      'no version (0.2)': <String, Object?>{},
      'version 1': <String, Object?>{'version': 1},
      'version 2': <String, Object?>{'version': 2},
      'version 3 of the real service': <String, Object?>{
        'version': 3,
        'backend': 'production',
      },
      // A version 1 or 2 value never had a backend: the key is not read there.
      'no version, with a backend key': <String, Object?>{
        'backend': _emulatorOrigin,
      },
      'version 1 with a backend key': <String, Object?>{
        'version': 1,
        'backend': _emulatorOrigin,
      },
      'version 2 with a backend key': <String, Object?>{
        'version': 2,
        'backend': _emulatorOrigin,
      },
    };
    for (final MapEntry<String, Map<String, Object?>> entry
        in ofProduction.entries) {
      test('${entry.key}: a session of the real service', () async {
        final String stored = handWritten(entry.value);
        expect(await restoredOn(null, stored), _uid);
        expect(await restoredOn(_emulator, stored), isNull);
        expect(backend.requests, isEmpty);
      });
    }

    final Map<String, Map<String, Object?>> foreign =
        <String, Map<String, Object?>>{
          'version 3 without a backend': <String, Object?>{'version': 3},
          'version 3 with an empty backend': <String, Object?>{
            'version': 3,
            'backend': '',
          },
          'version 3 with a number as backend': <String, Object?>{
            'version': 3,
            'backend': 9099,
          },
          'version 3 with null as backend': <String, Object?>{
            'version': 3,
            'backend': null,
          },
          'version 4': <String, Object?>{'version': 4, 'backend': 'production'},
          'version 4 of the emulator': <String, Object?>{
            'version': 4,
            'backend': _emulatorOrigin,
          },
          'version null': <String, Object?>{'version': null},
          'version "3"': <String, Object?>{
            'version': '3',
            'backend': 'production',
          },
          'version 0': <String, Object?>{'version': 0},
        };
    for (final MapEntry<String, Map<String, Object?>> entry
        in foreign.entries) {
      test(
        '${entry.key}: not loaded and not deleted, on either backend',
        () async {
          final String stored = handWritten(entry.value);
          expect(await restoredOn(null, stored), isNull);
          expect(await restoredOn(_emulator, stored), isNull);
          expect(backend.requests, isEmpty);
        },
      );
    }

    test(
      'version 3 of an emulator is restored by that emulator only',
      () async {
        final String stored = handWritten(<String, Object?>{
          'version': 3,
          'backend': _emulatorOrigin,
        });
        expect(await restoredOn(_emulator, stored), _uid);
        expect(await restoredOn(null, stored), isNull);
        expect(await restoredOn('localhost:9099', stored), isNull);
        // The origin, not the text of the host.
        expect(await restoredOn('http://127.0.0.1:9099', stored), _uid);
      },
    );
  });

  group('a storage that reports the writes of other tabs', () {
    test('signed out on the emulator: the session of the real service another '
        'tab stores is ignored', () async {
      final String ofProduction = await storeSession();
      await file.write(_key, null);
      final _Tab tab = _Tab(file);
      final FirebaseAuth auth = create(emulatorHost: _emulator, storage: tab);
      await auth.restore();
      final List<User?> states = <User?>[];
      auth.authStateChanges().listen(states.add);
      await tab.writeElsewhere(_key, ofProduction);
      await _settle();
      expect(auth.currentUser, isNull);
      expect(states.whereType<User>(), isEmpty);
      await auth.signOut();
      expect(await file.read(_key), ofProduction);
      expect(backend.requests, isEmpty);
    });

    test('signed in on the emulator: the session of the same uid on the real '
        'service is not taken over, its refresh token is not sent', () async {
      final String ofProduction = await storeSession();
      final _Tab tab = _Tab(file);
      final FirebaseAuth auth = create(emulatorHost: _emulator, storage: tab);
      await auth.signInWithEmailAndPassword(email: _email, password: 'secret');
      backend.requests.clear();
      await tab.writeElsewhere(_key, ofProduction);
      await _settle();
      if (auth.currentUser != null) {
        expect(auth.currentUser!.uid, _uid);
        await auth.getAccessToken(forceRefresh: true);
      }
      expect(
        sentRefreshTokens().where(
          ((String, String) sent) => sent.$2 != 'emu:$_uid',
        ),
        isEmpty,
      );
      expect(
        backend.requests.where((http.Request r) => r.url.host != '127.0.0.1'),
        isEmpty,
      );
    });

    test('signed in on the real service: the session of the same uid on the '
        'emulator is not taken over', () async {
      final String ofEmulator = await storeSession(emulatorHost: _emulator);
      final _Tab tab = _Tab(file);
      final FirebaseAuth auth = create(storage: tab);
      await auth.signInWithEmailAndPassword(email: _email, password: 'secret');
      backend.requests.clear();
      await tab.writeElsewhere(_key, ofEmulator);
      await _settle();
      if (auth.currentUser != null) {
        await auth.getAccessToken(forceRefresh: true);
      }
      expect(
        sentRefreshTokens().where(
          ((String, String) sent) => sent.$2 != 'refresh:$_uid',
        ),
        isEmpty,
      );
      expect(
        backend.requests.where((http.Request r) => r.url.host == '127.0.0.1'),
        isEmpty,
      );
    });
  });

  test('the same uid on both backends, two instances on one storage key: no '
      'request carries the refresh token of the other backend', () async {
    final _Tab tab = _Tab(file);
    final FirebaseAuth production = create(storage: tab);
    final FirebaseAuth emulator = create(emulatorHost: _emulator, storage: tab);
    await production.restore();
    await emulator.restore();

    Future<void> refreshBoth() async {
      for (final FirebaseAuth auth in <FirebaseAuth>[production, emulator]) {
        if (auth.currentUser != null) {
          await _ignoring(() => auth.getAccessToken(forceRefresh: true));
        }
      }
    }

    Future<void> tell() async {
      // Each instance hears of the write of the other, as two tabs do.
      await tab.writeElsewhere(_key, await file.read(_key));
      await _settle();
    }

    await production.signInWithEmailAndPassword(
      email: _email,
      password: 'secret',
    );
    await tell();
    await refreshBoth();
    await emulator.signInWithEmailAndPassword(
      email: _email,
      password: 'secret',
    );
    await tell();
    await refreshBoth();
    await production.restore();
    await emulator.restore();
    await refreshBoth();
    // A third and a fourth instance start on what is stored now (the session of the emulator).
    final FirebaseAuth laterProduction = create(storage: tab);
    final FirebaseAuth laterEmulator = create(
      emulatorHost: _emulator,
      storage: tab,
    );
    await laterProduction.restore();
    await laterEmulator.restore();
    expect(laterProduction.currentUser, isNull);
    expect(laterEmulator.currentUser!.uid, _uid);
    await laterEmulator.getAccessToken(forceRefresh: true);
    await production.signInWithEmailAndPassword(
      email: _email,
      password: 'secret',
    );
    await tell();
    await refreshBoth();
    await _ignoring(() => laterEmulator.getAccessToken(forceRefresh: true));

    final List<(String, String)> sent = sentRefreshTokens();
    expect(sent, isNotEmpty);
    for (final (String host, String token) in sent) {
      expect(
        token,
        host == '127.0.0.1' ? 'emu:$_uid' : 'refresh:$_uid',
        reason: 'sent to $host',
      );
    }
    expect(sent.map(((String, String) s) => s.$1).toSet(), hasLength(2));
  });
}
