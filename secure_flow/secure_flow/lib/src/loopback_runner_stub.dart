import 'package:secure_flow/src/flow.dart';
import 'package:secure_flow/src/presenter.dart';

/// The loopback server needs `dart:io`; on this platform it throws an [UnsupportedError].
Future<T> runOnLoopback<T>(
  SecureFlow<T> flow,
  LoopbackPresenter presenter, {
  required Duration timeout,
  Duration? reportedTimeout,
  Future<void>? cancel,
  Duration? hold,
}) async => throw UnsupportedError(_needsIo);

/// The check of the account needs `dart:io` too.
Future<void> ensureAccountCheck() async => throw UnsupportedError(_needsIo);

const String _needsIo =
    'The loopback server of secure_flow needs dart:io (desktop and command line).';
