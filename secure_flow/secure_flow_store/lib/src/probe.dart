import 'dart:io';
import 'dart:math';

import 'package:secure_flow_store/src/failure.dart';
import 'package:secure_flow_store/src/secret_store.dart';

/// Whether a [SecretStore] can be used in this run, as [probeSecretStore]
/// found it.
enum SecretStoreAvailability {
  /// The probe value was written, read back the same and deleted.
  available,

  /// A step failed with a [SecretStoreFailure.unavailable] error: the store
  /// cannot be used at all in this run.
  unavailable,

  /// A step failed with a [SecretStoreFailure.locked] error: the store is
  /// there but locked, and may hold secrets that cannot be read now.
  locked,
}

/// The result of [probeSecretStore].
final class SecretStoreProbe {
  /// A store that could be used.
  const SecretStoreProbe.available()
    : availability = SecretStoreAvailability.available,
      operation = null,
      error = null;

  /// A store that is [availability] (not
  /// [SecretStoreAvailability.available]): [operation] failed with [error].
  const SecretStoreProbe.failed({
    required this.availability,
    required String this.operation,
    required Exception this.error,
  });

  /// What the probe found.
  final SecretStoreAvailability availability;

  /// The step that failed (`write`, `read` or `delete`); null when the store
  /// is available.
  final String? operation;

  /// The exception of the store at that step; null when the store is
  /// available.
  final Exception? error;

  /// Whether the store can be used.
  bool get isAvailable => availability == SecretStoreAvailability.available;
}

/// A step of [probeSecretStore] failed with an exception that is neither
/// [SecretStoreFailure.unavailable] nor [SecretStoreFailure.locked], or the
/// probe value read back different: the store is there but misbehaves.
class SecretStoreProbeException implements Exception {
  /// A failure of [operation] (`write`, `read` or `delete`), caused by
  /// [cause].
  const SecretStoreProbeException({
    required this.operation,
    required this.cause,
    this.readBackDiffers = false,
  });

  /// The step that failed: `write`, `read` or `delete`.
  final String operation;

  /// The exception of the store; when [readBackDiffers], a
  /// [SecretStoreError] of this package that says so.
  final Exception cause;

  /// Whether the value read back differs from the one written (the read did
  /// not fail).
  final bool readBackDiffers;

  @override
  String toString() =>
      'SecretStoreProbeException: the probe could not $operation ($cause)';
}

final Random _random = Random.secure();

/// Writes a probe value to [store], reads it back and deletes it, to find
/// out whether the store can be used in this run.
///
/// The account is `<accountPrefix>-<pid>-<random>`: the process ID and 8
/// random hexadecimal digits, so that processes of one program that probe at
/// the same time do not read each other's value. Pass a prefix in the
/// namespace of the program, for example `com.example.tool/.probe`.
///
/// * Every step succeeds and the value reads back the same: available.
/// * A step fails with an exception that [classifySecretStoreFailure] (for
///   [platform], by default the running system) reports as
///   [SecretStoreFailure.unavailable] or [SecretStoreFailure.locked]: that
///   result, with the step and the exception. A locked store is not an empty
///   one.
/// * Any other exception of a step, or a value that reads back different,
///   throws a [SecretStoreProbeException]: the store is there but
///   misbehaves, and a fallback would hide that.
///
/// The probe entry is deleted in every case where it may have been written:
/// after a failed read, a failure of that delete is not reported over the
/// read's. No probe value is put in an exception.
Future<SecretStoreProbe> probeSecretStore(
  SecretStore store, {
  required String accountPrefix,
  String? platform,
}) async {
  final String unique = _random
      .nextInt(1 << 32)
      .toRadixString(16)
      .padLeft(8, '0');
  final String account = '$accountPrefix-$pid-$unique';
  final String value = 'probe ${DateTime.now().microsecondsSinceEpoch} $unique';

  SecretStoreProbe failed(String operation, Exception error) {
    final SecretStoreAvailability availability =
        switch (classifySecretStoreFailure(error, platform: platform)) {
          SecretStoreFailure.unavailable => SecretStoreAvailability.unavailable,
          SecretStoreFailure.locked => SecretStoreAvailability.locked,
          SecretStoreFailure.other => throw SecretStoreProbeException(
            operation: operation,
            cause: error,
          ),
        };
    return SecretStoreProbe.failed(
      availability: availability,
      operation: operation,
      error: error,
    );
  }

  // A failed write stores nothing: there is nothing to delete then.
  try {
    await store.write(account, value);
  } on Exception catch (e) {
    return failed('write', e);
  }
  final String? back;
  try {
    back = await store.read(account);
  } on Exception catch (e) {
    await _deleteAfterFailure(store, account);
    return failed('read', e);
  }
  try {
    await store.delete(account);
  } on Exception catch (e) {
    return failed('delete', e);
  }
  if (back != value) {
    throw const SecretStoreProbeException(
      operation: 'read',
      cause: SecretStoreError(
        function: 'probeSecretStore',
        message: 'the probe value read back differs from the one written',
      ),
      readBackDiffers: true,
    );
  }
  return const SecretStoreProbe.available();
}

/// Deletes the probe entry after its read failed. That failure is what the
/// probe reports, so a failure here is not thrown over it.
Future<void> _deleteAfterFailure(SecretStore store, String account) async {
  try {
    await store.delete(account);
  } on Exception {
    return;
  }
}
