// The conditional write of an update (`writeIf`) through the shim (`FallbackStorage`): passed on
// to the storage of the app, made in memory once memory is in use, and a failure is thrown without
// a switch to memory.

import 'dart:async';

import 'package:firebase_auth_dart_platform/src/storage.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show AuthStorage, ObservableAuthStorage;
import 'package:flutter_test/flutter_test.dart';

const String _key = 'key';

String _session(String uid, [String token = 't']) =>
    '{"uid":"$uid","refreshToken":"$token"}';

class _Refused implements Exception {
  const _Refused();
}

/// A storage of the web: it counts its calls and refuses them on demand.
class _Store implements ObservableAuthStorage {
  String? value;
  final List<String> calls = <String>[];
  bool failWrites = false;
  bool failWriteIf = false;
  final StreamController<void> _changes = StreamController<void>.broadcast(
    sync: true,
  );

  void changeElsewhere(String? to) {
    value = to;
    _changes.add(null);
  }

  @override
  Future<String?> read(String key) async {
    calls.add('read');
    return value;
  }

  @override
  Future<void> write(String key, String? value) async {
    calls.add(value == null ? 'delete' : 'write');
    if (failWrites) {
      throw const _Refused();
    }
    this.value = value;
  }

  @override
  Future<({bool written, String? existing})> writeIf(
    String key,
    String value,
    bool Function(String? existing) replaces,
  ) async {
    calls.add('writeIf');
    if (failWriteIf) {
      throw const _Refused();
    }
    final String? existing = this.value;
    if (!replaces(existing)) {
      return (written: false, existing: existing);
    }
    this.value = value;
    return (written: true, existing: existing);
  }

  @override
  Stream<void> changes(String key) => _changes.stream;
}

void main() {
  late _Store store;
  late ObservableAuthStorage shim;

  setUp(() {
    store = _Store();
    shim = FallbackStorage(store) as ObservableAuthStorage;
  });

  test('is passed on to the storage of the app as one call', () async {
    store.value = _session('a');
    final ({bool written, String? existing}) result = await shim.writeIf(
      _key,
      _session('a', 'rotated'),
      (String? existing) => existing == _session('a'),
    );
    expect(result, (written: true, existing: _session('a')));
    expect(store.value, _session('a', 'rotated'));
    expect(store.calls, <String>['writeIf']);
  });

  test('answers what the storage found when it did not write', () async {
    store.value = _session('b');
    final ({bool written, String? existing}) result = await shim.writeIf(
      _key,
      _session('a', 'rotated'),
      (String? existing) => false,
    );
    expect(result, (written: false, existing: _session('b')));
    expect(store.value, _session('b'));
    expect(store.calls, <String>['writeIf']);
  });

  test('a failure is thrown and does not switch to memory', () async {
    store
      ..value = _session('a')
      ..failWriteIf = true;
    await expectLater(
      shim.writeIf(_key, _session('a', 'rotated'), (String? _) => true),
      throwsA(isA<_Refused>()),
    );
    store.failWriteIf = false;

    // Still on the storage of the app: a read, the next update and the changes of other tabs.
    expect(await shim.read(_key), _session('a'));
    int changes = 0;
    final StreamSubscription<void> following = shim
        .changes(_key)
        .listen((_) => changes++);
    store.changeElsewhere(_session('a', 'elsewhere'));
    expect(changes, 1);
    await following.cancel();
    final ({bool written, String? existing}) again = await shim.writeIf(
      _key,
      _session('a', 'rotated'),
      (String? _) => true,
    );
    expect(again.written, isTrue);
    expect(store.value, _session('a', 'rotated'));
  });

  test('once memory is in use, the look and the write are made '
      'there', () async {
    store
      ..value = _session('a')
      ..failWrites = true;
    // A sign-in the storage refuses: the shim keeps it in memory from here on.
    await shim.write(_key, _session('b'));
    store
      ..failWrites = false
      ..calls.clear();

    final ({bool written, String? existing}) kept = await shim.writeIf(
      _key,
      _session('b', 'rotated'),
      (String? existing) => existing == _session('b'),
    );
    expect(kept, (written: true, existing: _session('b')));
    expect(await shim.read(_key), _session('b', 'rotated'));
    final ({bool written, String? existing}) refused = await shim.writeIf(
      _key,
      _session('c'),
      (String? existing) => false,
    );
    expect(refused, (written: false, existing: _session('b', 'rotated')));
    expect(await shim.read(_key), _session('b', 'rotated'));
    // Nothing of it reached the storage of the app.
    expect(store.calls, isNot(contains('writeIf')));
    expect(store.calls, isNot(contains('write')));
  });

  test('a storage that does not report changes has no conditional '
      'write', () {
    expect(FallbackStorage(_Plain()), isNot(isA<ObservableAuthStorage>()));
  });
}

class _Plain implements AuthStorage {
  @override
  String? read(String key) => null;

  @override
  void write(String key, String? value) {}
}
