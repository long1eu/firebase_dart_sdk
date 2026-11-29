// Runs a Dart program in a child VM, for the tests that need a fresh isolate (the timeline, or
// whether the isolate exits).

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'find_up.dart';

/// What a child VM printed, how it exited, and how long it ran after it printed a marker line.
class ChildProbeResult {
  ChildProbeResult(this.exitCode, this.output, this.afterMarker);

  /// The exit code, or null when the child did not exit in time and was killed.
  final int? exitCode;

  /// Its stdout and stderr.
  final String output;

  /// The time from the first line of stdout that contains the marker to the exit, or null.
  final Duration? afterMarker;
}

/// Runs [source] in a child VM with the packages of this package and [args]. Waits up to
/// [timeout] for it to exit, then kills it.
Future<ChildProbeResult> runChildProbe(
  String source,
  List<String> args, {
  required String marker,
  Duration timeout = const Duration(seconds: 90),
}) async {
  final Directory temp = await Directory.systemTemp.createTemp(
    'grpc_transport_probe_',
  );
  try {
    final File probe = File('${temp.path}/probe.dart')
      ..writeAsStringSync(source);
    final String packages = findUp('.dart_tool/package_config.json').path;
    final Process process = await Process.start(
      Platform.resolvedExecutable,
      <String>['--packages=$packages', probe.path, ...args],
    );
    final Stopwatch sinceMarker = Stopwatch();
    final StringBuffer output = StringBuffer();
    final Future<void> stdoutDone = process.stdout
        .transform(utf8.decoder)
        .transform(const LineSplitter())
        .forEach((String line) {
          output.writeln(line);
          if (line.contains(marker) && !sinceMarker.isRunning) {
            sinceMarker.start();
          }
        });
    final Future<void> stderrDone = process.stderr
        .transform(utf8.decoder)
        .forEach(output.write);
    final int? exitCode = await process.exitCode
        .then<int?>((int code) => code)
        .timeout(
          timeout,
          onTimeout: () {
            process.kill(ProcessSignal.sigkill);
            return null;
          },
        );
    final Duration? afterMarker = sinceMarker.isRunning
        ? sinceMarker.elapsed
        : null;
    await Future.wait(<Future<void>>[
      stdoutDone,
      stderrDone,
    ]).timeout(const Duration(seconds: 5), onTimeout: () => <void>[]);
    return ChildProbeResult(exitCode, output.toString(), afterMarker);
  } finally {
    await temp.delete(recursive: true);
  }
}
