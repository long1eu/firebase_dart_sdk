// Starts the command that opens a URL in the default browser. Needs dart:io; not exported.

import 'dart:io';

import 'package:secure_flow/src/browser_command.dart';

/// Opens [url] with the [browserCommand] of [operatingSystem], started by [run] (`Process.run`
/// by default; replaced in tests). See `openInSystemBrowser` for what it throws; no message
/// contains [url].
Future<void> openWithBrowserCommand(
  Uri url, {
  required String operatingSystem,
  required Map<String, String> environment,
  required bool Function(String path) exists,
  Future<ProcessResult> Function(String executable, List<String> arguments)
      run =
      Process.run,
}) async {
  if (!(url.isScheme('http') || url.isScheme('https')) || url.host.isEmpty) {
    throw ArgumentError(
      'openInSystemBrowser opens http and https URLs with a host only.',
      'url',
    );
  }
  final ({String executable, List<String> arguments})? command = browserCommand(
    operatingSystem,
    url,
    environment: environment,
    exists: exists,
  );
  if (command == null) {
    throw UnsupportedError(
      'openInSystemBrowser works on macOS, Linux and Windows, not on '
      '$operatingSystem: pass a presenter that can show a URL there.',
    );
  }
  final ProcessResult result;
  try {
    result = await run(command.executable, command.arguments);
  } on ProcessException catch (e) {
    // Its message is the system's error text; its arguments (the URL) are not used.
    throw StateError(
      'Could not open the browser with ${command.executable}: ${e.message}',
    );
  }
  if (result.exitCode != 0) {
    throw StateError(
      'Could not open the browser: ${command.executable} exited with ${result.exitCode}.',
    );
  }
}
