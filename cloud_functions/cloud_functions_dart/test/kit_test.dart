// The production verification kit (tool/verify_production.dart) without a network: usage errors
// that must stop it before anything is created, and the clean-up after Ctrl-C against a fake
// Functions emulator on the loopback interface.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import '../tool/verify_production.dart' as kit;

const String _emulatorVariable = 'FIREBASE_FUNCTIONS_EMULATOR_HOST';

const String _regionMessage =
    '--region must be one region name such as us-central1.';

const String _hostMessage =
    '$_emulatorVariable is not a host:port of an emulator.';

/// Options of a production run that would sign up a user if it got that far. Not real values.
const List<String> _production = <String>[
  '--backend=production',
  '--yes',
  '--project-id=demo-kit-test',
  '--app-id=1:0:web:kittest',
  '--api-key=FAKE-KIT-API-KEY',
];

/// This process's environment without any Firebase variable.
Map<String, String> _cleanEnvironment() =>
    Map<String, String>.of(Platform.environment)
      ..removeWhere((String key, String _) => key.startsWith('FIREBASE_'));

/// Runs the kit as `dart run` does, with [environment] on top of [_cleanEnvironment].
Future<ProcessResult> _runProcess(
  List<String> arguments, [
  Map<String, String> environment = const <String, String>{},
]) {
  return Process.run(
    Platform.resolvedExecutable,
    <String>['run', 'tool/verify_production.dart', ...arguments],
    environment: <String, String>{..._cleanEnvironment(), ...environment},
    includeParentEnvironment: false,
  );
}

/// The apps the kit creates are named `verify-functions-<run id>`.
Iterable<String> _kitApps() => Firebase.apps
    .map((FirebaseApp app) => app.name)
    .where((String name) => name.startsWith('verify-functions-'));

/// Runs the kit in this process with [arguments] and [environment]; returns its exit code and
/// what it wrote.
Future<({int exitCode, String output, int results})> _runInProcess(
  List<String> arguments, [
  Map<String, String> environment = const <String, String>{},
]) async {
  final StringBuffer out = StringBuffer();
  final kit.KitRun run = await kit.runKit(
    arguments,
    out: out,
    environment: environment,
  );
  return (exitCode: run.exitCode, output: '$out', results: run.results.length);
}

/// A sink whose writes throw once [broken] is set: the pipe of `| tee` after its reader died.
final class _DyingSink implements StringSink {
  final StringBuffer written = StringBuffer();
  bool broken = false;
  int failedWrites = 0;

  void _write(void Function() write) {
    if (broken) {
      failedWrites++;
      throw const FileSystemException('Broken pipe');
    }
    write();
  }

  @override
  void write(Object? object) => _write(() => written.write(object));

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      _write(() => written.writeAll(objects, separator));

  @override
  void writeCharCode(int charCode) =>
      _write(() => written.writeCharCode(charCode));

  @override
  void writeln([Object? object = '']) => _write(() => written.writeln(object));
}

/// A Functions emulator on the loopback interface that accepts requests and never answers.
final class _SilentEmulator {
  _SilentEmulator._(this._server) {
    _server.listen((HttpRequest request) {
      requests.add(request);
    });
  }

  static Future<_SilentEmulator> start() async {
    final _SilentEmulator emulator = _SilentEmulator._(
      await HttpServer.bind(InternetAddress.loopbackIPv4, 0),
    );
    addTearDown(() => emulator._server.close(force: true));
    return emulator;
  }

  final HttpServer _server;
  final List<HttpRequest> requests = <HttpRequest>[];

  String get host => '127.0.0.1:${_server.port}';
}

/// Waits, in steps of 10 ms for at most 30 s, until [condition] holds.
Future<void> _until(bool Function() condition) async {
  for (int step = 0; step < 3000 && !condition(); step++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(condition(), isTrue, reason: 'the condition never held');
}

void main() {
  group('a bad --region stops the kit before any sign-up', () {
    test('--region=US exits 2 (process)', () async {
      final ProcessResult result = await _runProcess(<String>[
        ..._production,
        '--region=US',
      ]);
      final String output = '${result.stdout}${result.stderr}';
      expect(result.exitCode, 2, reason: output);
      expect(output, contains(_regionMessage));
      expect(output, isNot(contains('Signing up')));
      expect(output, isNot(contains('throwaway user')));
      expect(output, isNot(contains('FAKE-KIT-API-KEY')));
    }, timeout: const Timeout(Duration(minutes: 2)));

    test('other bad regions exit 2 and create nothing', () async {
      for (final String region in <String>[
        'us_central1',
        'US-Central1',
        'https://x.example',
        'a/b',
        'r' * 64,
        '',
      ]) {
        final ({int exitCode, String output, int results}) run =
            await _runInProcess(<String>[..._production, '--region=$region']);
        expect(run.exitCode, 2, reason: region);
        expect(run.results, 0, reason: region);
        expect(run.output, contains(_regionMessage), reason: region);
        expect(run.output, isNot(contains('Signing up')), reason: region);
        expect(_kitApps(), isEmpty, reason: region);
      }
    });

    test('a bad region is also refused in emulator mode', () async {
      final ({int exitCode, String output, int results}) run =
          await _runInProcess(
            <String>['--backend=emulator', '--region=US'],
            <String, String>{_emulatorVariable: '127.0.0.1:9501'},
          );
      expect(run.exitCode, 2);
      expect(run.output, contains(_regionMessage));
      expect(_kitApps(), isEmpty);
    });
  });

  group('a bad emulator host exits 2', () {
    test(
      'host with user info (process); the value is not repeated',
      () async {
        final ProcessResult result = await _runProcess(
          <String>['--backend=emulator'],
          <String, String>{
            _emulatorVariable: 'user:FAKE-HOST-SECRET@127.0.0.1:9501',
          },
        );
        final String output = '${result.stdout}${result.stderr}';
        expect(result.exitCode, 2, reason: output);
        expect(output, contains(_hostMessage));
        expect(output, isNot(contains('FAKE-HOST-SECRET')));
      },
      timeout: const Timeout(Duration(minutes: 2)),
    );

    test('other bad hosts, and none at all', () async {
      for (final String host in <String>[
        'http://127.0.0.1:9501',
        'foo.cloudfunctions.net:443',
        'user:FAKE-HOST-SECRET@localhost:9501',
      ]) {
        final ({int exitCode, String output, int results}) run =
            await _runInProcess(
              <String>['--backend=emulator'],
              <String, String>{_emulatorVariable: host},
            );
        expect(run.exitCode, 2, reason: host);
        expect(run.output, contains(_hostMessage), reason: host);
        expect(run.output, isNot(contains('FAKE-HOST-SECRET')), reason: host);
        expect(_kitApps(), isEmpty, reason: host);
      }
      for (final Map<String, String> environment in <Map<String, String>>[
        <String, String>{},
        <String, String>{_emulatorVariable: '   '},
      ]) {
        final ({int exitCode, String output, int results}) run =
            await _runInProcess(<String>['--backend=emulator'], environment);
        expect(run.exitCode, 2);
        expect(run.output, contains('$_emulatorVariable is not set'));
      }
    });
  });

  test(
    'a stdout whose reader died does not stop the exit (process)',
    () async {
      // The reader goes away before the kit writes (`| head` that already exited): every write
      // fails, and the run still ends with its exit code instead of hanging in the flush.
      final Process process = await Process.start(
        Platform.resolvedExecutable,
        <String>[
          'run',
          'tool/verify_production.dart',
          ..._production,
          '--region=US',
        ],
        environment: _cleanEnvironment(),
        includeParentEnvironment: false,
      );
      await process.stdout.listen(null).cancel();
      final Future<List<int>> stderr = process.stderr.fold<List<int>>(
        <int>[],
        (List<int> all, List<int> chunk) => all..addAll(chunk),
      );
      final int exitCode = await process.exitCode.timeout(
        const Duration(seconds: 90),
        onTimeout: () {
          process.kill(ProcessSignal.sigkill);
          return -1;
        },
      );
      expect(exitCode, 2, reason: String.fromCharCodes(await stderr));
    },
    timeout: const Timeout(Duration(minutes: 2)),
  );

  test('production without --yes does nothing and exits 2', () async {
    final ({int exitCode, String output, int results}) run =
        await _runInProcess(
          _production.where((String option) => option != '--yes').toList(),
        );
    expect(run.exitCode, 2);
    expect(run.results, 0);
    expect(run.output, contains('Nothing was done.'));
    expect(run.output, isNot(contains('FAKE-KIT-API-KEY')));
    expect(_kitApps(), isEmpty);
  });

  group('Ctrl-C during a check (fake emulator on loopback)', () {
    test('stops the run, cleans up and exits 130', () async {
      final _SilentEmulator emulator = await _SilentEmulator.start();
      final StreamController<Object?> interrupts = StreamController<Object?>();
      addTearDown(interrupts.close);
      final StringBuffer out = StringBuffer();
      final Future<kit.KitRun> running = kit.runKit(
        <String>['--backend=emulator', '--only=K1'],
        out: out,
        environment: <String, String>{_emulatorVariable: emulator.host},
        interrupts: interrupts.stream,
      );
      await _until(() => emulator.requests.isNotEmpty);
      expect(_kitApps(), hasLength(1));
      interrupts.add(null);
      final kit.KitRun run = await running.timeout(const Duration(seconds: 30));
      expect(run.exitCode, 130, reason: '$out');
      expect(run.results, isEmpty);
      expect(
        '$out',
        contains('Interrupted: the run was stopped and cleaned up.'),
      );
      expect('$out', isNot(contains('[K1] PASS')));
      expect(_kitApps(), isEmpty, reason: 'the clean-up deletes the app');
    });

    test(
      'a dead output (`| tee` after Ctrl-C) does not stop the clean-up',
      () async {
        final _SilentEmulator emulator = await _SilentEmulator.start();
        final StreamController<Object?> interrupts =
            StreamController<Object?>();
        addTearDown(interrupts.close);
        final _DyingSink out = _DyingSink();
        final Future<kit.KitRun> running = kit.runKit(
          <String>['--backend=emulator', '--only=K1'],
          out: out,
          environment: <String, String>{_emulatorVariable: emulator.host},
          interrupts: interrupts.stream,
        );
        await _until(() => emulator.requests.isNotEmpty);
        // The reader of the pipe dies with the same Ctrl-C.
        out.broken = true;
        interrupts.add(null);
        final kit.KitRun run = await running.timeout(
          const Duration(seconds: 30),
        );
        expect(run.exitCode, 130);
        expect(
          out.failedWrites,
          greaterThan(0),
          reason: 'the kit kept writing',
        );
        expect(_kitApps(), isEmpty, reason: 'the clean-up deletes the app');
      },
    );
  });
}
