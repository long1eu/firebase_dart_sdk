import 'dart:io';
import 'dart:math';

import 'package:secure_flow_store/src/failure.dart';
import 'package:secure_flow_store/src/secret_store.dart';

/// Whether a [SecretStore] can be used in this run, as [probeSecretStore]
/// found it. This is what a caller branches on.
///
/// [available] and [deletesUnverified] let a caller read a missing secret as
/// "no secret" (a sandboxed store's reads are still checked). Only
/// [unavailable] lets it keep its data elsewhere (in memory) for the run.
/// [locked] and [unreachable] mean the store may hold a secret that cannot
/// be read now: fail the operation, and do not delete or replace anything.
/// [deletesUnverified] is a store that can be read and written: use it, and
/// expect its deletes to fail.
enum SecretStoreAvailability {
  /// The probe value was written, read back the same and deleted.
  available,

  /// The probe value was written and read back the same, but its delete
  /// failed: on Linux, a delete whose check could not be made or found
  /// something ([SecretStoreError.outcome]; always so where libsecret may
  /// use its file backend, in a Flatpak or a snap), or any other failure of
  /// the delete. The store can be read and written: it is the store to use,
  /// and nothing may be kept elsewhere because of this. Its deletes (a
  /// sign-out) fail, and their secrets must be taken to be there still. The
  /// probe entry may be left behind.
  deletesUnverified,

  /// A step failed with a [SecretStoreFailure.unavailable] error: the store
  /// cannot be reached at all in this run.
  unavailable,

  /// A step failed with a [SecretStoreFailure.locked] error: the store is
  /// there but locked, and may hold secrets that cannot be read now.
  locked,

  /// A step failed with a [SecretStoreFailure.unreachable] error (Linux):
  /// the Secret Service did not answer as asked, and may hold secrets.
  unreachable,
}

/// The result of [probeSecretStore].
final class SecretStoreProbe {
  /// A store that could be used.
  const SecretStoreProbe.available()
    : availability = SecretStoreAvailability.available,
      operation = null,
      error = null;

  /// A store that is [availability]: [operation] failed with [error].
  ///
  /// Throws an [ArgumentError] for [SecretStoreAvailability.available].
  SecretStoreProbe.failed({
    required this.availability,
    required String this.operation,
    required Exception this.error,
  }) {
    if (availability == SecretStoreAvailability.available) {
      throw ArgumentError.value(
        availability,
        'availability',
        'a failed probe is not available',
      );
    }
  }

  /// What the probe found.
  final SecretStoreAvailability availability;

  /// The step that failed (`write`, `read` or `delete`; always `delete` for
  /// [SecretStoreAvailability.deletesUnverified]); null when the store is
  /// available.
  final String? operation;

  /// The exception of the store at that step; null when the store is
  /// available.
  final Exception? error;

  /// Whether this store is the one to use: the probe value was written and
  /// read back. True also for [SecretStoreAvailability.deletesUnverified]
  /// (a sandbox), whose deletes then throw instead of reporting success.
  bool get isAvailable =>
      availability == SecretStoreAvailability.available ||
      availability == SecretStoreAvailability.deletesUnverified;
}

/// A step of [probeSecretStore] failed with an exception that
/// [classifySecretStoreFailure] reports as [SecretStoreFailure.other], or
/// the probe value read back different: the store is there but misbehaves.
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
/// out whether the store can be used in this run. Branch on the
/// [SecretStoreProbe.availability] of the result (see
/// [SecretStoreAvailability]), and read a missing secret as "no secret" only
/// after a probe of this run said available.
///
/// The account is `<accountPrefix>-<pid>-<random>`: the process ID and 8
/// random hexadecimal digits, so that processes of one program that probe at
/// the same time do not read each other's value. [accountPrefix] must not be
/// empty, and no real account may start with it: a write replaces the item
/// of the same name (on macOS, "update, else add"). Use one in the namespace
/// of the program that no real account starts with, for example
/// `com.example.tool/.probe`.
///
/// * Every step succeeds and the value reads back the same: available.
/// * The write and the read succeed and the value reads back the same, but
///   the delete fails, with any exception: deletesUnverified. A delete does
///   not decide whether the store can be used.
/// * A step fails with an exception that [classifySecretStoreFailure] (for
///   [platform], by default the running system) reports as unavailable,
///   locked or unreachable: that result, with the step and the exception.
/// * Any other exception of a step, or a value that reads back different,
///   throws a [SecretStoreProbeException]: the store is there but
///   misbehaves, and a fallback would hide that.
///
/// Once the write has started, the probe entry is deleted at the end
/// whatever happens (a failed or timed-out write that may have reached the
/// store, a failed read, an [Error], a failed final delete, which is tried
/// once more), except after a write that failed as unavailable, which stores
/// nothing. A failure of that clean-up is not reported over the result. No
/// probe value is put in an exception.
Future<SecretStoreProbe> probeSecretStore(
  SecretStore store, {
  required String accountPrefix,
  String? platform,
}) async {
  if (accountPrefix.isEmpty) {
    throw ArgumentError.value(accountPrefix, 'accountPrefix', 'is empty');
  }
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
          SecretStoreFailure.unreachable => SecretStoreAvailability.unreachable,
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

  bool cleanUp = true;
  try {
    try {
      await store.write(account, value);
    } on Exception catch (e) {
      cleanUp =
          classifySecretStoreFailure(e, platform: platform) !=
          SecretStoreFailure.unavailable;
      return failed('write', e);
    }
    final String? back;
    try {
      back = await store.read(account);
    } on Exception catch (e) {
      return failed('read', e);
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
    try {
      await store.delete(account);
    } on Exception catch (e) {
      return SecretStoreProbe.failed(
        availability: SecretStoreAvailability.deletesUnverified,
        operation: 'delete',
        error: e,
      );
    }
    cleanUp = false;
    return const SecretStoreProbe.available();
  } finally {
    if (cleanUp) {
      await _deleteQuietly(store, account);
    }
  }
}

/// Deletes the probe entry after a step failed. That failure is what the
/// probe reports, so a failure here is not thrown over it.
Future<void> _deleteQuietly(SecretStore store, String account) async {
  try {
    await store.delete(account);
  } on Object {
    return;
  }
}
