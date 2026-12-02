// A write of the client that is in flight when it is disposed (the app was deleted) must land before the calls of
// the next client of the app, although forApp gives each client its own FallbackStorage over the one stored item.
// The store below does not order its calls (a held call lands when released, after the calls behind it): the
// control shows that, so the tests pass because of the client's order, not the store's.

import 'dart:async';

import 'package:firebase_auth_dart_platform/src/storage.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage, FirebaseUserAuth;
import 'package:flutter_test/flutter_test.dart';

import 'fake_backend.dart';

const String _key = 'firebase_auth_providers_dart:test-key:[DEFAULT]';
const String _uidA = 'anon-user';
const String _uidB = 'uid-of-b@example.com';

/// The stored item: its calls can be held one by one, in the order they arrive.
class _HeldStore implements AuthStorage {
  final Map<String, String> values = <String, String>{};
  final List<String> calls = <String>[];
  final Map<int, Completer<void>> _holds = <int, Completer<void>>{};
  final Map<int, Completer<void>> _entered = <int, Completer<void>>{};

  Completer<void> holdNext() {
    _entered[calls.length] = Completer<void>();
    return _holds[calls.length] = Completer<void>();
  }

  Future<void> enteredLast() => _entered[_entered.keys.last]!.future;

  Future<void> _wait(int n) async {
    final Completer<void>? hold = _holds[n];
    if (hold != null) {
      _entered[n]!.complete();
      await hold.future;
    }
  }

  @override
  Future<String?> read(String key) async {
    final int n = calls.length;
    calls.add('read');
    await _wait(n);
    return values[key];
  }

  @override
  Future<void> write(String key, String? value) async {
    final int n = calls.length;
    calls.add(value == null ? 'delete' : 'write');
    await _wait(n);
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }

  String? get storedUid {
    final String? value = values[_key];
    if (value == null) {
      return null;
    }
    return value.contains(_uidB)
        ? _uidB
        : (value.contains(_uidA) ? _uidA : '?');
  }
}

void main() {
  late FakeBackend backend;
  late _HeldStore store;
  final List<FirebaseUserAuth> clients = <FirebaseUserAuth>[];

  setUp(() {
    backend = FakeBackend();
    store = _HeldStore();
  });

  tearDown(() async {
    for (final FirebaseUserAuth client in clients) {
      await client.dispose();
    }
    clients.clear();
  });

  /// A client as forApp builds it: a new FallbackStorage over the stored item.
  FirebaseUserAuth client() {
    final FirebaseUserAuth auth = FirebaseUserAuth(
      apiKey: 'test-key',
      storage: FallbackStorage(store),
      storageKey: _key,
      httpClient: backend.client,
    );
    clients.add(auth);
    return auth;
  }

  Future<void> nextClientSignsInB(
    FirebaseUserAuth one,
    Completer<void> release,
  ) async {
    await store.enteredLast();
    await one.dispose();
    final FirebaseUserAuth two = client();
    final Future<void> restoring = two.restore()..ignore();
    final Future<Object?> signIn = two.signInWithEmailAndPassword(
      email: 'b@example.com',
      password: 'pw',
    );
    await Future<void>.delayed(Duration.zero);
    release.complete();
    await restoring.then((_) {}, onError: (Object _) {});
    await signIn;
    expect(two.uid, _uidB);
    expect(store.storedUid, _uidB);
    final FirebaseUserAuth three = client();
    await three.restore();
    expect(three.uid, _uidB);
  }

  test('control: the store does not order its calls', () async {
    final Completer<void> release = store.holdNext();
    final Future<void> first = store.write(_key, _uidA);
    await store.enteredLast();
    await store.write(_key, _uidB);
    release.complete();
    await first;
    expect(store.storedUid, _uidA);
  });

  test('the sign-in write of A in flight at dispose', () async {
    final FirebaseUserAuth one = client();
    final Completer<void> release = store.holdNext();
    final Future<Object?> signIn = one.signInAnonymously()..ignore();
    await nextClientSignsInB(one, release);
    await signIn.then((_) {}, onError: (Object _) {});
    expect(store.calls.where((String c) => c == 'write'), hasLength(2));
  });

  test('the sign-out delete of A in flight at dispose', () async {
    final FirebaseUserAuth one = client();
    await one.signInAnonymously();
    final Completer<void> release = store.holdNext();
    final Future<void> signOut = one.signOut()..ignore();
    await nextClientSignsInB(one, release);
    await signOut.then((_) {}, onError: (Object _) {});
    expect(
      store.calls,
      containsAllInOrder(<String>['write', 'delete', 'write']),
    );
  });
}
