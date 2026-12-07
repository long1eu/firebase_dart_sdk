import 'dart:async';

/// What the keyring gate of Linux found: the answer of [KeyringGate].
///
/// For tests: `SecureAuthStorage.keyringGateOverride` takes a [KeyringGate]
/// that answers one of these, throws, or never answers.
enum KeyringGateResult {
  /// A probe item was written to the default collection, read back and
  /// deleted: the collection exists and is unlocked, so the plugin's own calls
  /// do not prompt.
  passed,

  /// There is no D-Bus session bus (or no libsecret): no prompt can open, and
  /// the plugin fails at once with its own error.
  noSessionBus,

  /// The keyring is locked, and was not unlocked (a dismissed unlock prompt,
  /// no prompter).
  locked,

  /// The Secret Service did not answer as asked: no Secret Service on the bus,
  /// a dismissed "new keyring" prompt, any other D-Bus error.
  unreachable,
}

/// Asks the keyring, away from the platform thread, whether it opens. The
/// probe items' account names start with [accountPrefix].
typedef KeyringGate = Future<KeyringGateResult> Function(String accountPrefix);

/// Why the keyring gate refused a call of the plugin.
enum KeyringGateRefusal {
  /// No answer within the timeout: a prompt may be waiting.
  timeout,

  /// [KeyringGateResult.locked].
  locked,

  /// [KeyringGateResult.unreachable].
  unreachable,

  /// The gate threw (a misbehaving store, a failed isolate, anything else).
  failed,
}

/// The cause of a `SecureAuthStorageException` when the keyring gate of Linux
/// refused the call: the plugin was not called, so nothing was read from or
/// written to the keyring.
class KeyringGateException implements Exception {
  /// A refusal for [refusal]; [timeout] is the time waited, [error] what the
  /// gate threw.
  const KeyringGateException(this.refusal, {required this.timeout, this.error});

  /// Why the call was refused.
  final KeyringGateRefusal refusal;

  /// How long the gate waits for the keyring.
  final Duration timeout;

  /// What the gate threw, for [KeyringGateRefusal.failed].
  final Object? error;

  /// The code of `SecureAuthStorageException.code`: `KeyringTimeout`,
  /// `KeyringLocked` (the code of the plugin for a locked keyring),
  /// `KeyringUnreachable` or `KeyringGateFailed`.
  String get code => switch (refusal) {
    KeyringGateRefusal.timeout => 'KeyringTimeout',
    KeyringGateRefusal.locked => 'KeyringLocked',
    KeyringGateRefusal.unreachable => 'KeyringUnreachable',
    KeyringGateRefusal.failed => 'KeyringGateFailed',
  };

  @override
  String toString() => switch (refusal) {
    KeyringGateRefusal.timeout =>
      '$code: the keyring did not answer within ${timeout.inSeconds} s',
    KeyringGateRefusal.locked => '$code: the keyring is locked',
    KeyringGateRefusal.unreachable =>
      '$code: the Secret Service did not answer as asked',
    KeyringGateRefusal.failed => '$code: the keyring check failed ($error)',
  };
}

/// Whether a gate of this isolate found the plugin safe to call: it passed,
/// or there is no session bus. Later calls skip the gate.
///
/// The state below is per isolate (statics): a background isolate that uses
/// `SecureAuthStorage` runs a gate of its own, which is just as safe.
bool _settled = false;

/// The answer of the gate in flight: null when none runs. After a timeout it
/// is the timeout until the gate ends, so that later calls fail at once
/// without a second helper.
Future<KeyringGateException?>? _pending;

/// Bumped by [resetKeyringGate], so that a gate of an earlier test changes
/// nothing when it ends.
int _generation = 0;

/// Waits for the keyring gate: null when the plugin may be called, else why
/// not. Never throws.
///
/// One gate per isolate: the first call starts [gate] and waits for it at
/// most [timeout]; calls made meanwhile wait for the same answer. When it
/// passed (or found no session bus) every later call returns null at once.
/// Any other end clears it, so the next call starts a new gate. While a gate
/// that timed out still runs (it cannot be cancelled), calls get the timeout
/// at once.
Future<KeyringGateException?> passKeyringGate(
  KeyringGate gate, {
  required String accountPrefix,
  required Duration timeout,
}) {
  if (_settled) {
    return Future<KeyringGateException?>.value();
  }
  return _pending ??= _start(gate, accountPrefix, timeout);
}

Future<KeyringGateException?> _start(
  KeyringGate gate,
  String accountPrefix,
  Duration timeout,
) {
  final int generation = _generation;
  final Future<KeyringGateException?> answer =
      Future<KeyringGateResult>.sync(() => gate(accountPrefix)).then(
        (KeyringGateResult result) {
          switch (result) {
            case KeyringGateResult.passed:
            case KeyringGateResult.noSessionBus:
              if (generation == _generation) {
                _settled = true;
              }
              return null;
            case KeyringGateResult.locked:
              return KeyringGateException(
                KeyringGateRefusal.locked,
                timeout: timeout,
              );
            case KeyringGateResult.unreachable:
              return KeyringGateException(
                KeyringGateRefusal.unreachable,
                timeout: timeout,
              );
          }
        },
        onError: (Object error) => KeyringGateException(
          KeyringGateRefusal.failed,
          timeout: timeout,
          error: error,
        ),
      );
  late final Future<KeyringGateException?> timed;
  unawaited(
    answer.whenComplete(() {
      if (generation == _generation && identical(_pending, timed)) {
        _pending = null;
      }
    }),
  );
  timed = answer.timeout(
    timeout,
    onTimeout: () =>
        KeyringGateException(KeyringGateRefusal.timeout, timeout: timeout),
  );
  return timed;
}

/// The gate to wait for on Linux: [override] when a test set one, else none
/// under `flutter test` ([underFlutterTest]: the unit tests must not touch the
/// developer's keyring), else [real].
KeyringGate? keyringGateFor({
  required KeyringGate? override,
  required bool underFlutterTest,
  required KeyringGate real,
}) => override ?? (underFlutterTest ? null : real);

/// Forgets the gate of this isolate, for tests.
void resetKeyringGate() {
  _generation++;
  _settled = false;
  _pending = null;
}
