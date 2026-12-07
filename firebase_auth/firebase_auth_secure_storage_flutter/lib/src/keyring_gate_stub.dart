import 'keyring_gate.dart';

/// No `dart:io`, no `FLUTTER_TEST` to read.
bool runningUnderFlutterTest() => false;

/// Never called: the gate runs on Linux only.
Future<KeyringGateResult> probeKeyring(String accountPrefix) =>
    throw UnsupportedError('the keyring gate runs on Linux only');
