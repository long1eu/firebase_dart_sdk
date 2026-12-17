// Copyright 2026, the Firebase Dart SDK project authors.
// Use of this source code is governed by a BSD-style license that can be
// found in the LICENSE file.

// The cases of the code review of "announce a session change before the storage is entered": what a listener that
// disposes the instance inside the sign-out event leaves stored, what an instance that is no longer the current
// one announces, and a storage call asked for from another error zone.

@TestOn('vm')
library;

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart' show AuthTokenChange;
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:test/test.dart';

import 'harness.dart';

import 'fakes.dart';

const String _key = 'firebase_auth_providers_dart:$apiKey';

/// A store that reports its changes when told to, and records its calls.
class _Store implements ObservableAuthStorage {
  final Map<String, String> values = <String, String>{};
  final List<String> calls = <String>[];
  bool failReads = false;
  final StreamController<void> changed = StreamController<void>.broadcast(
    sync: true,
  );

  String? get uid => values[_key] == null
      ? null
      : RegExp('"uid":"([^"]*)"').firstMatch(values[_key]!)?[1] ?? '?';

  @override
  Future<({bool written, String? existing})> writeIf(
    String key,
    String value,
    bool Function(String? existing) replaces,
  ) => writeIfByReadThenWrite(this, key, value, replaces);

  @override
  Stream<void> changes(String key) => changed.stream;

  @override
  FutureOr<String?> read(String key) {
    calls.add('read');
    if (failReads) {
      throw StateError('read refused');
    }
    return values[key];
  }

  @override
  FutureOr<void> write(String key, String? value) {
    calls.add(value == null ? 'delete' : 'write');
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

Future<void> _settle() async {
  for (int i = 0; i < 30; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<String> _outcome(Future<Object?> call) => call
    .then<String>((_) => 'completed', onError: (Object e) => 'error: $e')
    .timeout(const Duration(seconds: 2), onTimeout: () => 'hangs');

void main() {
  group('dispose() from a listener, inside the sign-out event', () {
    test('of signOut(): the stored session is deleted all the same, and the '
        'next start restores nobody', () async {
      final FakeBackend backend = FakeBackend();
      final _Store store = _Store();
      final FirebaseAuth auth = backend.create(storage: store);
      await auth.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
      expect(store.uid, isNotNull);
      auth.onTokenChanged.listen((AuthTokenChange change) {
        if (change.token.isEmpty) {
          unawaited(auth.dispose());
        }
      });
      store.calls.clear();
      await auth.signOut();
      await _settle();
      expect(store.calls, <String>['delete']);
      expect(store.uid, isNull);
      final FirebaseAuth next = backend.create(storage: store);
      await next.restore();
      expect(next.uid, isNull);
      await next.dispose();
    });

    test(
      'of a sign-out the backend forced (TOKEN_EXPIRED): the same',
      () async {
        final FakeBackend backend = FakeBackend();
        final _Store store = _Store();
        final FirebaseAuth auth = backend.create(storage: store);
        await auth.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
        auth.onTokenChanged.listen((AuthTokenChange change) {
          if (change.token.isEmpty) {
            unawaited(auth.dispose());
          }
        });
        backend.on('token', (_) => errorResponse('TOKEN_EXPIRED'));
        store.calls.clear();
        await expectLater(
          auth.getAccessToken(forceRefresh: true),
          throwsA(anything),
        );
        await _settle();
        expect(store.calls, <String>['delete']);
        expect(store.uid, isNull);
        final FirebaseAuth next = backend.create(storage: store);
        await next.restore();
        expect(next.uid, isNull);
        await next.dispose();
      },
    );
  });

  test(
    'an instance that is no longer the current one is signed out when another '
    'tab stores a user: it does not announce that user',
    () async {
      final FakeBackend backend = FakeBackend();
      final _Store store = _Store();
      bool current = true;
      final FirebaseAuth auth = backend.create(
        storage: store,
        isCurrent: () => current,
      );
      await auth.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
      final _Store other = _Store();
      final FirebaseAuth tab = backend.create(storage: other);
      await tab.signInWithEmailAndPassword(email: 'b@x.com', password: 'pw');
      final List<String> tokens = <String>[];
      auth.onTokenChanged.listen(
        (AuthTokenChange change) => tokens.add(change.token),
      );
      final List<String?> users = <String?>[];
      final List<String?> states = <String?>[];
      auth.userChanges().listen((User? user) => users.add(user?.uid));
      auth.authStateChanges().listen((User? user) => states.add(user?.uid));
      await _settle();
      users.clear();
      states.clear();
      current = false;
      store.values[_key] = other.values[_key]!;
      store.changed.add(null);
      await _settle();
      expect(tokens, <String>['']);
      expect(users, everyElement(isNull));
      expect(states, everyElement(isNull));
      expect(auth.uid, isNull);
      await tab.dispose();
    },
  );

  test('a restore asked for from a listener in another error zone, with a read '
      'that fails: the calls that wait for it complete', () async {
    final FakeBackend backend = FakeBackend();
    final _Store seed = _Store();
    final FirebaseAuth first = backend.create(storage: seed);
    await first.signInWithEmailAndPassword(email: 'a@x.com', password: 'pw');
    await first.dispose();
    final _Store store = _Store()..values[_key] = seed.values[_key]!;
    final FirebaseAuth auth = backend.create(storage: store);
    final List<Object> inner = <Object>[];
    final List<Object> outer = <Object>[];
    String? inListener;
    String? ready;
    String? signedOut;
    await runZonedGuarded(() async {
      // The listener lives in its own error zone.
      runZonedGuarded(() {
        auth.onTokenChanged.listen((AuthTokenChange change) {
          if (change.token.isNotEmpty) {
            store.failReads = true;
            // Signs out and owes a restore, whose read is asked for inside this event.
            auth.useAuthEmulator('localhost:9099');
            unawaited(
              _outcome(
                auth.authStateReady(),
              ).then((String result) => inListener = result),
            );
          }
        });
      }, (Object e, StackTrace _) => inner.add(e));
      await auth.restore();
      ready = await _outcome(auth.authStateReady());
      signedOut = await _outcome(auth.signOut());
    }, (Object e, StackTrace _) => outer.add(e));
    await _settle();
    // The error of the read reaches the call that waited in the zone of the listener, and no zone as uncaught.
    expect(inListener, 'error: Bad state: read refused');
    expect(ready, 'completed');
    expect(signedOut, 'completed');
    expect(inner, isEmpty);
    expect(outer, isEmpty);
  });
}
