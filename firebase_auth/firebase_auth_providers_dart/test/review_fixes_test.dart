// The session in the storage after a takeover from another tab, a client that stops being current, and a restore
// that overlaps a sign-in or fails:
// * a session another tab stored, taken over here, is deleted by this tab's signOut and its refreshed session is
//   written (the other tab's write does not go through an instance of this process);
// * a client that is no longer current stores nothing and deletes nothing, also for a call under way;
// * a listener that makes the client stale while a token event fires does not stop the dispose;
// * a sign-in that fails during the restore does not drop the restored user;
// * a signOut after a restore whose read failed deletes the stored session.

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart'
    show AuthTokenChange, IdTokenResult;
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'fakes.dart';
import 'harness.dart';

const String key = 'firebase_auth_providers_dart:$apiKey';
const String uidA = 'anon-user';
const String uidB = 'uid-of-b@example.com';

/// The storage of the tabs of one browser: one map, and a change event in every other tab after a write.
class Browser {
  final Map<String, String> values = <String, String>{};
  final List<Tab> tabs = <Tab>[];

  Tab tab() {
    final Tab tab = Tab(this);
    tabs.add(tab);
    return tab;
  }
}

class Tab implements ObservableAuthStorage {
  Tab(this.browser);

  final Browser browser;
  final Set<MultiStreamController<void>> _listeners =
      <MultiStreamController<void>>{};

  @override
  FutureOr<String?> read(String key) => browser.values[key];

  @override
  FutureOr<void> write(String key, String? value) {
    if (value == null) {
      browser.values.remove(key);
    } else {
      browser.values[key] = value;
    }
    for (final Tab tab in browser.tabs) {
      if (!identical(tab, this)) {
        for (final MultiStreamController<void> c in tab._listeners.toList()) {
          c.add(null);
        }
      }
    }
  }

  @override
  Future<({bool written, String? existing})> writeIf(
    String key,
    String value,
    bool Function(String? existing) replaces,
  ) => writeIfByReadThenWrite(this, key, value, replaces);

  @override
  Stream<void> changes(String key) =>
      Stream<void>.multi((MultiStreamController<void> c) {
        _listeners.add(c);
        c.onCancel = () => _listeners.remove(c);
      });
}

/// Records the writes (`write`, `delete`); [failRead] makes every read throw.
class Recording extends InMemoryAuthStorage {
  final List<String> writes = <String>[];
  bool failRead = false;

  @override
  String? read(String key) {
    if (failRead) {
      throw StateError('locked');
    }
    return super.read(key);
  }

  @override
  void write(String key, String? value) {
    writes.add(value == null ? 'delete' : 'write');
    super.write(key, value);
  }
}

/// Holds the reads until [readGate] completes.
class HeldReads implements AuthStorage {
  final InMemoryAuthStorage inner = InMemoryAuthStorage();
  Completer<void>? readGate;

  @override
  Future<String?> read(String key) async {
    await readGate?.future;
    return inner.read(key);
  }

  @override
  Future<void> write(String key, String? value) async =>
      inner.write(key, value);
}

Future<void> settle() async {
  for (int i = 0; i < 10; i++) {
    await pump();
  }
}

void main() {
  late FakeBackend backend;
  setUp(() => backend = FakeBackend());

  group('a session another tab stored, taken over here', () {
    late Browser browser;
    late FirebaseAuth one;

    /// Tab one signs in A; another tab (another isolate: its own lane) stores B, which tab one takes over.
    setUp(() async {
      browser = Browser();
      one = backend.create(storage: browser.tab());
      addTearDown(one.dispose);
      await one.signInAnonymously();
      await settle();
      // The other tab's session, made by an instance under another key so that nothing of it is in this key's lane.
      final InMemoryAuthStorage scratch = InMemoryAuthStorage();
      final FirebaseAuth maker = FirebaseAuth(
        apiKey: apiKey,
        storage: scratch,
        storageKey: 'other-tab',
        httpClient: MockClient((http.Request r) => backend.handler(r)),
      );
      addTearDown(maker.dispose);
      await maker.signInWithEmailAndPassword(
        email: 'b@example.com',
        password: 'p',
      );
      browser.tab().write(key, scratch.read('other-tab'));
      await settle();
      expect(one.uid, uidB, reason: 'control: tab one took B over');
    });

    test('signOut deletes it', () async {
      await one.signOut();
      await settle();
      expect(one.uid, isNull);
      expect(
        browser.values[key],
        isNull,
        reason: 'B stays stored after a signOut that succeeded',
      );
    });

    test('its refreshed session is written', () async {
      backend.on(
        'token',
        (Map<String, Object?> body) => jsonResponse(<String, Object?>{
          'id_token': idToken(
            uidB,
            expires: backend.clock.now.add(const Duration(hours: 1)),
          ),
          'refresh_token': 'refresh:$uidB:rotated',
          'expires_in': '3600',
        }),
      );
      await one.getAccessToken(forceRefresh: true);
      await settle();
      expect(one.refreshToken, 'refresh:$uidB:rotated');
      expect(
        browser.values[key],
        contains('refresh:$uidB:rotated'),
        reason: 'the rotated refresh token of B was not stored',
      );
    });
  });

  group('a client that stops being current', () {
    test(
      'during a sign-in: it throws the disposed error, nothing is stored',
      () async {
        bool current = true;
        final Recording storage = Recording();
        final FirebaseAuth auth = backend.create(
          storage: storage,
          isCurrent: () => current,
        );
        final Completer<void> lookup = Completer<void>();
        final Future<http.Response> Function(http.Request) answer =
            backend.handler;
        backend.handler = (http.Request r) async {
          if (r.url.pathSegments.last == 'accounts:lookup') {
            await lookup.future;
          }
          return answer(r);
        };
        final Future<UserCredential> signIn = auth.signInAnonymously();
        await settle();
        current = false;
        lookup.complete();
        await expectLater(signIn, throwsA(isA<FirebaseAuthDisposedError>()));
        await settle();
        expect(
          storage.read(key),
          isNull,
          reason: 'a stale client stored a session',
        );
        expect(storage.writes, isEmpty);
      },
    );

    test('a refresh that ends the session issues no delete', () async {
      bool current = true;
      final Recording storage = Recording();
      final FirebaseAuth auth = backend.create(
        storage: storage,
        isCurrent: () => current,
      );
      await auth.signInAnonymously();
      expect(storage.writes, <String>['write']);
      final Completer<void> refresh = Completer<void>();
      backend.on('token', (Map<String, Object?> body) async {
        await refresh.future;
        return errorResponse('TOKEN_EXPIRED');
      });
      final Future<IdTokenResult> token = auth.getAccessToken(
        forceRefresh: true,
      );
      token.ignore();
      await settle();
      current = false;
      refresh.complete();
      await settle();
      expect(storage.writes, <String>[
        'write',
      ], reason: 'a stale client deleted the stored session');
      expect(storage.read(key), isNotNull);
    });

    test(
      'inside a token listener that reads uid: the dispose finishes',
      () async {
        bool current = true;
        final FirebaseAuth auth = backend.create(isCurrent: () => current);
        await auth.signInAnonymously();
        final List<String> tokens = <String>[];
        bool tokenDone = false;
        bool stateDone = false;
        bool arm = false;
        String? seen = 'unset';
        auth.onTokenChanged.listen((AuthTokenChange c) {
          tokens.add(c.token.isEmpty ? '' : 'token');
          if (arm) {
            arm = false;
            current = false;
            seen = auth.uid;
          }
        }, onDone: () => tokenDone = true);
        auth.authStateChanges().listen((_) {}, onDone: () => stateDone = true);
        expect(auth.hasRefreshTimer, isTrue, reason: 'control');
        arm = true;
        await expectLater(
          auth.getAccessToken(forceRefresh: true),
          throwsA(isA<FirebaseAuthDisposedError>()),
        );
        await settle();
        expect(seen, isNull);
        expect(tokens.last, '', reason: 'no sign-out token');
        expect(tokenDone, isTrue, reason: 'onTokenChanged did not end');
        expect(stateDone, isTrue, reason: 'authStateChanges did not end');
        expect(auth.hasRefreshTimer, isFalse);
      },
    );
  });

  test(
    'a session write waiting in the lane is dropped when the client stops being current',
    () async {
      bool current = true;
      final HeldNextRead storage = HeldNextRead();
      // Another instance on the same key holds the lane with a read.
      final FirebaseAuth other = backend.create(storage: storage);
      addTearDown(other.dispose);
      final Completer<void> release = storage.holdNextRead();
      final Future<void> restoring = other.restore();
      final FirebaseAuth auth = backend.create(
        storage: storage,
        isCurrent: () => current,
      );
      final Future<UserCredential> signIn = auth.signInAnonymously();
      signIn.ignore();
      await settle();
      current = false;
      release.complete();
      await restoring;
      await expectLater(signIn, throwsA(isA<FirebaseAuthDisposedError>()));
      await settle();
      expect(
        storage.writes,
        isEmpty,
        reason: 'the write of a stale client landed',
      );
    },
  );

  group('restore', () {
    test(
      'a sign-in that fails during it does not drop the restored user',
      () async {
        final HeldReads storage = HeldReads();
        final FirebaseAuth first = backend.create(storage: storage);
        await first.signInAnonymously();
        await first.dispose();
        final FirebaseAuth auth = backend.create(storage: storage);
        addTearDown(auth.dispose);
        storage.readGate = Completer<void>();
        final Future<void> restoring = auth.restore();
        backend.on(
          'accounts:signInWithPassword',
          (Map<String, Object?> body) => errorResponse('INVALID_PASSWORD'),
        );
        await expectLater(
          auth.signInWithEmailAndPassword(
            email: 'b@example.com',
            password: 'x',
          ),
          throwsA(isA<FirebaseAuthException>()),
        );
        storage.readGate!.complete();
        await restoring;
        expect(
          auth.uid,
          uidA,
          reason: 'the restore was dropped for a failed sign-in',
        );
        await auth.signOut();
        expect(
          storage.inner.read(key),
          isNull,
          reason: 'signOut left the session stored',
        );
      },
    );

    test(
      'a signOut after a restore whose read failed deletes the stored session',
      () async {
        final Recording storage = Recording();
        final FirebaseAuth first = backend.create(storage: storage);
        await first.signInAnonymously();
        await first.dispose();
        final FirebaseAuth auth = backend.create(storage: storage);
        addTearDown(auth.dispose);
        storage.failRead = true;
        final Future<void> restoring = auth.restore();
        restoring.ignore();
        await auth.signOut();
        await expectLater(restoring, throwsA(isA<StateError>()));
        storage.failRead = false;
        expect(
          storage.read(key),
          isNull,
          reason: 'signOut succeeded with the session still stored',
        );
      },
    );

    test(
      'control: a signOut after a restore that read nothing deletes nothing',
      () async {
        final Recording storage = Recording();
        final FirebaseAuth auth = backend.create(storage: storage);
        addTearDown(auth.dispose);
        await auth.restore();
        await auth.signOut();
        expect(storage.writes, isEmpty);
      },
    );
  });
}

/// Holds the next read until the returned completer completes.
class HeldNextRead implements AuthStorage {
  final InMemoryAuthStorage inner = InMemoryAuthStorage();
  final List<String> writes = <String>[];
  Completer<void>? _gate;

  Completer<void> holdNextRead() => _gate = Completer<void>();

  @override
  Future<String?> read(String key) async {
    final Completer<void>? gate = _gate;
    _gate = null;
    await gate?.future;
    return inner.read(key);
  }

  @override
  void write(String key, String? value) {
    writes.add(value == null ? 'delete' : 'write');
    inner.write(key, value);
  }
}
