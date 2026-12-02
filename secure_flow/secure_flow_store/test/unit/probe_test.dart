import 'dart:async';
import 'dart:io';

import 'package:secure_flow_store/secure_flow_store.dart';
import 'package:test/test.dart';

import '../fake_store.dart';

const String _prefix = 'test-ns/.probe';

const SecretStoreError _storeDown = SecretStoreError(
  function: 'dlopen',
  message: 'not loaded',
);
const SecretStoreError _locked = SecretStoreError(
  function: 'secret_password_store_sync',
  status: 2,
  domain: 'secret-error',
  message: 'collection is locked',
);
const SecretStoreError _perValue = SecretStoreError(
  function: 'secret_password_lookup_sync',
  message: 'the stored secret is not UTF-8 text',
);

void main() {
  late FakeSecretStore store;

  setUp(() => store = FakeSecretStore());

  Future<SecretStoreProbe> probe() =>
      probeSecretStore(store, accountPrefix: _prefix, platform: 'linux');

  /// The probe account of the first call recorded by the fake store.
  String probeOf(List<String> calls) {
    final String first = calls.first;
    expect(first, startsWith('write $_prefix-'));
    return first.substring('write '.length);
  }

  test('writes, reads back and deletes the probe entry', () async {
    final SecretStoreProbe result = await probe();
    expect(result.isAvailable, isTrue);
    expect(result.availability, SecretStoreAvailability.available);
    expect(result.operation, isNull);
    expect(result.error, isNull);
    final String account = probeOf(store.calls);
    expect(account, matches(RegExp('^test-ns/\\.probe-$pid-[0-9a-f]{8}\$')));
    expect(store.calls, <String>[
      'write $account',
      'read $account',
      'delete $account',
    ]);
    expect(store.secrets, isEmpty);
  });

  test('each call probes under an account of its own', () async {
    await probe();
    final String first = probeOf(store.calls);
    store.calls.clear();
    await probe();
    expect(probeOf(store.calls), isNot(first));
  });

  test('two processes probing at once both succeed', () async {
    final Completer<void> bothWritten = Completer<void>();
    store.beforeRead = () => bothWritten.future;
    final Future<List<SecretStoreProbe>> results = Future.wait(
      <Future<SecretStoreProbe>>[probe(), probe()],
    );
    while (store.calls.where((String c) => c.startsWith('write')).length < 2) {
      await Future<void>.delayed(Duration.zero);
    }
    bothWritten.complete();
    expect((await results).map((SecretStoreProbe p) => p.isAvailable), <bool>[
      true,
      true,
    ]);
    expect(store.secrets, isEmpty);
  });

  test('unavailable at the write: nothing else is tried', () async {
    store.failures['write'] = _storeDown;
    final SecretStoreProbe result = await probe();
    expect(result.availability, SecretStoreAvailability.unavailable);
    expect(result.operation, 'write');
    expect(result.error, same(_storeDown));
    expect(store.calls, <String>['write ${probeOf(store.calls)}']);
  });

  test('unavailable at the read: the entry is deleted', () async {
    store.failures['read'] = _storeDown;
    final SecretStoreProbe result = await probe();
    expect(result.availability, SecretStoreAvailability.unavailable);
    expect(result.operation, 'read');
    expect(store.calls.last, 'delete ${probeOf(store.calls)}');
    expect(store.secrets, isEmpty);
  });

  test('locked is told apart from unavailable', () async {
    store.failures['write'] = _locked;
    final SecretStoreProbe result = await probe();
    expect(result.availability, SecretStoreAvailability.locked);
    expect(result.isAvailable, isFalse);
    expect(result.error, same(_locked));
  });

  test('another failure is thrown with its step', () async {
    store.failures['read'] = _perValue;
    final Object error = await _errorOf(probe());
    expect(error, isA<SecretStoreProbeException>());
    final SecretStoreProbeException e = error as SecretStoreProbeException;
    expect(e.operation, 'read');
    expect(e.cause, same(_perValue));
    expect(e.readBackDiffers, isFalse);
    expect(store.secrets, isEmpty);
  });

  test('a failed delete does not decide: deletesUnverified', () async {
    store.failures['delete'] = _storeDown;
    final SecretStoreProbe result = await probe();
    expect(result.availability, SecretStoreAvailability.deletesUnverified);
    expect(result.operation, 'delete');
    expect(result.error, same(_storeDown));
    expect(
      result.isAvailable,
      isTrue,
      reason: 'a sandboxed store stays the store',
    );
  });

  test('a sandbox: the delete cannot be verified, not unreachable', () async {
    // What the Linux store throws for every delete where libsecret may use
    // its file backend: before, the probe said unreachable, and a caller
    // that fell back on that kept its secrets in a plain file.
    const SecretStoreError unverified = SecretStoreError(
      function: 'secret_password_clear_sync',
      domain: 'g-io-error-quark',
      status: 15,
      message: 'the delete could not be checked',
      outcome: SecretStoreOutcome.unverified,
    );
    store.failures['delete'] = unverified;
    final SecretStoreProbe result = await probe();
    expect(result.availability, SecretStoreAvailability.deletesUnverified);
    expect(result.error, same(unverified));
  });

  test('a delete failing as other is deletesUnverified, not thrown', () async {
    store.failures['delete'] = _perValue;
    final SecretStoreProbe result = await probe();
    expect(result.availability, SecretStoreAvailability.deletesUnverified);
  });

  test('a probe that reads back different is thrown', () async {
    store.readFilter = (String? stored) => 'other';
    final Object error = await _errorOf(probe());
    final SecretStoreProbeException e = error as SecretStoreProbeException;
    expect(e.operation, 'read');
    expect(e.readBackDiffers, isTrue);
    expect('$e', isNot(matches(RegExp(r'probe [0-9]+ [0-9a-f]{8}'))));
    expect(store.secrets, isEmpty);
  });

  test('a failed delete after a failed read does not hide the read', () async {
    store.failures['read'] = _storeDown;
    store.failures['delete'] = _perValue;
    final SecretStoreProbe result = await probe();
    expect(result.availability, SecretStoreAvailability.unavailable);
    expect(result.operation, 'read');
  });

  test('unreachable is told apart, and the entry is cleaned up', () async {
    store.failures['write'] = const SecretStoreError(
      function: 'secret_password_store_sync',
      domain: 'g-dbus-error-quark',
      status: 12,
      message: 'timeout',
    );
    final SecretStoreProbe result = await probe();
    expect(result.availability, SecretStoreAvailability.unreachable);
    expect(result.isAvailable, isFalse);
    // A write that timed out may have reached the store.
    final String account = probeOf(store.calls);
    expect(store.calls, <String>['write $account', 'delete $account']);
  });

  test('a locked write is cleaned up too', () async {
    store.failures['write'] = _locked;
    await probe();
    expect(store.calls.last, 'delete ${probeOf(store.calls)}');
  });

  test('a failed final delete is tried once more', () async {
    store.failures['delete'] = _storeDown;
    await probe();
    final String account = probeOf(store.calls);
    expect(store.calls, <String>[
      'write $account',
      'read $account',
      'delete $account',
      'delete $account',
    ]);
  });

  test('an Error of the store still deletes the entry', () async {
    final _ErrorOnRead failing = _ErrorOnRead();
    await expectLater(
      probeSecretStore(failing, accountPrefix: _prefix),
      throwsStateError,
    );
    expect(failing.secrets, isEmpty);
    expect(failing.calls.last, startsWith('delete $_prefix-'));
  });

  test('an empty account prefix is refused', () {
    expect(
      () => probeSecretStore(store, accountPrefix: ''),
      throwsArgumentError,
    );
    expect(store.calls, isEmpty);
  });

  test('a failed probe cannot say available', () {
    expect(
      () => SecretStoreProbe.failed(
        availability: SecretStoreAvailability.available,
        operation: 'write',
        error: _storeDown,
      ),
      throwsArgumentError,
    );
  });
}

/// A store whose reads throw an [Error], not an [Exception].
class _ErrorOnRead extends FakeSecretStore {
  @override
  Future<String?> read(String account) async {
    calls.add('read $account');
    throw StateError('crashed');
  }
}

Future<Object> _errorOf(Future<Object?> future) async {
  try {
    await future;
  } on Object catch (e) {
    return e;
  }
  fail('expected an error');
}
