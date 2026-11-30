import 'dart:async';

import 'package:secure_flow_store/secure_flow_store.dart';

/// A [SecretStore] in memory that records its calls and fails on demand.
class FakeSecretStore implements SecretStore {
  /// The secrets by account.
  final Map<String, String> secrets = <String, String>{};

  /// The calls, as `read <account>`, `write <account>` or `delete <account>`.
  final List<String> calls = <String>[];

  /// Thrown by the next calls of that operation (`read`, `write`, `delete`)
  /// while set.
  final Map<String, Exception> failures = <String, Exception>{};

  /// What a read returns instead of the stored secret, while set.
  String? Function(String? stored)? readFilter;

  /// Awaited by every read before it looks at [secrets], while set.
  Future<void> Function()? beforeRead;

  @override
  Future<String?> read(String account) async {
    calls.add('read $account');
    _fail('read');
    final Future<void> Function()? gate = beforeRead;
    if (gate != null) {
      await gate();
    }
    final String? stored = secrets[account];
    final String? Function(String? stored)? filter = readFilter;
    return filter == null ? stored : filter(stored);
  }

  @override
  Future<void> write(String account, String secret) async {
    calls.add('write $account');
    _fail('write');
    secrets[account] = secret;
  }

  @override
  Future<void> delete(String account) async {
    calls.add('delete $account');
    _fail('delete');
    secrets.remove(account);
  }

  void _fail(String operation) {
    final Exception? failure = failures[operation];
    if (failure != null) {
      throw failure;
    }
  }
}
