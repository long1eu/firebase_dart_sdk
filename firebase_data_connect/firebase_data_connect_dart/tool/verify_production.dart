// The production verification kit of firebase_data_connect_dart: a command line tool that measures,
// against a real Firebase project or the local emulator, what docs/data_connect_decisions.md lists
// under "Facts still to be measured".
//
//     dart run tool/verify_production.dart --stage b --emulator=127.0.0.1:9531
//     dart run tool/verify_production.dart --stage a --project-id=... --app-id=... --api-key=...   # the plan
//     dart run tool/verify_production.dart --stage a --yes ...
//
// See tool/verify_production_data_connect/README.md (repository root) for the fixture it needs, the
// commands and how to read the report.
//
// It never prints a token, the API key, an email address, a value of a response or an entity id:
// values and ids are printed as digests under a key made for the run. In production mode stage B
// signs up two throwaway users and deletes them, and every row they made, at the end, also after
// Ctrl-C.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show EmulatorHost, isLoopbackHost;
import 'package:args/args.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';

import 'verify_production/checks.dart';
import 'verify_production/kit.dart';
import 'verify_production/report.dart';
import 'verify_production/wire.dart';

const String projectVariable = 'FIREBASE_TEST_PROJECT_ID';
const String appIdVariable = 'FIREBASE_TEST_APP_ID';
const String apiKeyVariable = 'FIREBASE_API_KEY';

const String _productionHost = 'firebasedataconnect.googleapis.com';

ArgParser _parser() => ArgParser()
  ..addOption(
    'stage',
    help:
        'a: requests to a service that does not exist. b: the deployed fixture.',
  )
  ..addFlag(
    'yes',
    negatable: false,
    help: 'Run against the real project; without it the plan is printed.',
  )
  ..addOption(
    'emulator',
    help: 'host:port of a local emulator, instead of a real project.',
  )
  ..addOption('project-id', help: 'Or $projectVariable.')
  ..addOption('app-id', help: 'Or $appIdVariable.')
  ..addOption('api-key', help: 'The Web API key. Or $apiKeyVariable.')
  ..addOption('location', defaultsTo: 'us-central1')
  ..addOption('service', defaultsTo: 'dart-verify-kit')
  ..addOption(
    'connector',
    defaultsTo: 'kit-cache',
    help: 'The connector with clientCache.',
  )
  ..addOption(
    'plain-connector',
    defaultsTo: 'kit-plain',
    help: 'The connector without clientCache.',
  )
  ..addOption(
    'second-connector',
    defaultsTo: 'kit-cache-two',
    help: 'Another connector with clientCache.',
  )
  ..addOption(
    'push-wait',
    defaultsTo: '15',
    help: 'Seconds P2 waits for a push.',
  )
  ..addFlag('help', abbr: 'h', negatable: false);

/// The command line or the environment is not usable. The message never repeats a value.
class UsageError implements Exception {
  const UsageError(this.message);

  final String message;
}

String? _nonBlank(String? value) {
  final String? trimmed = value?.trim();
  return trimmed == null || trimmed.isEmpty ? null : trimmed;
}

Settings _settingsOf(ArgResults args, Map<String, String> env) {
  if (args.rest.isNotEmpty) {
    throw const UsageError('The kit takes options only, no other arguments.');
  }
  final String? stage = args.option('stage');
  if (stage != 'a' && stage != 'b') {
    throw const UsageError('--stage=a or --stage=b is required.');
  }
  final int? wait = int.tryParse(args.option('push-wait')!);
  if (wait == null || wait < 1 || wait > 120) {
    throw const UsageError('--push-wait is a number of seconds, 1 to 120.');
  }
  final String? emulator = args.option('emulator');
  final Endpoint endpoint = emulator == null
      ? _production(args, env)
      : _emulator(args, emulator);
  ConnectorConfig connector(String option) => ConnectorConfig(
    location: args.option('location')!,
    serviceId: args.option('service')!,
    connector: args.option(option)!,
  );
  final Settings settings = Settings(
    stage: stage!,
    endpoint: endpoint,
    emulator: emulator != null,
    confirmed: args.flag('yes'),
    cached: connector('connector'),
    plain: connector('plain-connector'),
    second: connector('second-connector'),
    pushWait: Duration(seconds: wait),
  );
  try {
    settings.cached.check();
    settings.plain.check();
    settings.second.check();
  } on ArgumentError {
    throw const UsageError(
      '--location, --service, --connector, --plain-connector and --second-connector are names of a-z, 0-9 and -.',
    );
  }
  if (<String>{
        settings.cached.connector,
        settings.plain.connector,
        settings.second.connector,
      }.length !=
      3) {
    throw const UsageError(
      '--connector, --plain-connector and --second-connector must differ.',
    );
  }
  return settings;
}

Endpoint _emulator(ArgResults args, String value) {
  for (final String option in <String>['project-id', 'app-id', 'api-key']) {
    if (args.wasParsed(option)) {
      throw UsageError('--$option is for a real project, not for --emulator.');
    }
  }
  final EmulatorHost host;
  try {
    host = EmulatorHost.parse(value);
  } on ArgumentError {
    throw const UsageError('--emulator is not a host:port.');
  }
  if (!isLoopbackHost(host.host)) {
    throw const UsageError(
      '--emulator must be on this machine (127.0.0.1, localhost or [::1]).',
    );
  }
  return Endpoint(
    host: host.host,
    port: host.port,
    secure: false,
    projectId: 'demo-test',
    appId: '1:0:web:verifydataconnectkit',
    apiKey: 'fake-api-key',
  );
}

Endpoint _production(ArgResults args, Map<String, String> env) {
  String? read(String option, String variable) =>
      _nonBlank(args.option(option)) ?? _nonBlank(env[variable]);
  final String? projectId = read('project-id', projectVariable);
  final String? appId = read('app-id', appIdVariable);
  final String? apiKey = read('api-key', apiKeyVariable);
  if (projectId == null || appId == null || apiKey == null) {
    throw const UsageError(
      'A real project needs --project-id, --app-id and --api-key (or $projectVariable, '
      '$appIdVariable, $apiKeyVariable).',
    );
  }
  if (!RegExp(r'^[a-z0-9:.-]+$').hasMatch(projectId)) {
    throw const UsageError('--project-id is not a project id.');
  }
  return Endpoint(
    host: _productionHost,
    port: 443,
    secure: true,
    projectId: projectId,
    appId: appId,
    apiKey: apiKey,
  );
}

String _email(String runId, String user) =>
    'data-connect-verify-$runId-${user.toLowerCase()}@example.com';

void _writePlan(Settings settings, String runId, StringSink sink) {
  final Endpoint endpoint = settings.endpoint;
  final bool a = settings.stage == 'a';
  sink
    ..writeln(
      'Data Connect production verification kit, stage ${settings.stage}',
    )
    ..writeln(
      '  target:     ${settings.emulator ? 'the emulator at ${endpoint.host}:${endpoint.port}' : 'the REAL project'}',
    )
    ..writeln('  project:    ${endpoint.projectId}')
    ..writeln('  app id:     ${endpoint.appId}')
    ..writeln('  location:   ${settings.cached.location}')
    ..writeln(
      a
          ? '  service:    kit-no-such-service (it must not exist; nothing is written)'
          : '  service:    ${settings.cached.serviceId}, connectors '
                '${settings.cached.connector} and ${settings.second.connector} (clientCache), '
                '${settings.plain.connector} (without)',
    );
  if (!a) {
    sink
      ..writeln(
        settings.emulator
            ? '  users:      two unsigned emulator tokens'
            : '  users:      signs up ${_email(runId, 'a')} and ${_email(runId, 'b')}, '
                  'deletes both at the end',
      )
      ..writeln(
        '  rows:       writes about 20 rows with run id $runId, deletes them at the end',
      );
  }
  sink.writeln(
    '  items:      ${_selected(settings).map((Check c) => c.id).join(', ')}',
  );
}

Iterable<Check> _selected(Settings settings) => checks.where(
  (Check check) => check.run != null && check.stages.contains(settings.stage),
);

String _randomPassword() {
  final math.Random secure = math.Random.secure();
  const String alphabet =
      'abcdefghijkmnopqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789';
  return <String>[
    for (int i = 0; i < 32; i++) alphabet[secure.nextInt(alphabet.length)],
  ].join();
}

/// Adds the user [name] to [kit]: a throwaway user of the project, or an emulator token.
Future<void> _addUser(Kit kit, String name) async {
  final Endpoint endpoint = kit.settings.endpoint;
  final FirebaseApp app = FirebaseApp.withOptions(
    FirebaseOptions(
      apiKey: endpoint.apiKey,
      appId: endpoint.appId,
      projectId: endpoint.projectId,
    ),
    name: 'verify-data-connect-${kit.runId}-$name',
  );
  if (kit.settings.emulator) {
    final String uid = 'kit-${kit.runId}-$name';
    app.authProvider = TokenProvider(
      uid,
      ({required bool forceRefresh}) async => emulatorToken(uid),
    );
    kit.users.add(KitUser(name, app, null, uid));
    kit.redactor.addSecret(uid, 'uid $name');
    return;
  }
  final FirebaseAuth auth = await FirebaseAuth.forApp(app);
  final String email = _email(kit.runId, name);
  final String password = _randomPassword();
  kit.redactor
    ..addSecret(email, 'email $name')
    ..addSecret(password, 'password $name');
  try {
    final UserCredential created = await auth.createUserWithEmailAndPassword(
      email: email,
      password: password,
    );
    // Added before anything else can fail: the clean-up deletes the users in this list.
    kit.users.add(KitUser(name, app, auth, created.uid));
    kit.redactor.addSecret(created.uid, 'uid $name');
  } on Object catch (error) {
    await auth.dispose();
    await app.delete();
    throw _StartFailure(
      'Signing up user $name failed: ${describe(error)}. If $email exists in the project, delete it '
      'by hand (Authentication > Users in the console).',
    );
  }
  kit.redactor.addSecret(await kit.users.last.token(), 'token $name');
}

class _StartFailure implements Exception {
  const _StartFailure(this.message);

  final String message;
}

/// Deletes the rows, then the users, then closes everything. Runs once.
class CleanUp {
  CleanUp(this._kit, this._sink);

  final Kit _kit;
  final StringSink _sink;
  Future<void>? _done;

  /// Whether something the kit made is still in the project.
  bool leftovers = false;

  bool finished = false;

  Future<void> call() => _done ??= _run();

  /// What to delete by hand when the clean-up could not.
  void writeByHand() {
    _sink.writeln(
      'Delete by hand: the rows with run_id ${_kit.runId} in the tables kit_book and kit_author '
      '(deleting the Cloud SQL instance deletes them too)'
      '${_kit.settings.emulator ? '' : ', and the users ${_email(_kit.runId, 'a')} and ${_email(_kit.runId, 'b')} '
                '(Authentication > Users in the console)'}.',
    );
  }

  Future<void> _run() async {
    // The deletions come before any write: the output may be a closed pipe.
    final List<String> lines = <String>[];
    if (_kit.users.isNotEmpty) {
      final String? problem = await _kit.deleteRows();
      if (!_kit.wroteRows) {
        lines.add('No row was written.');
      }
      leftovers = problem != null;
      if (_kit.wroteRows) {
        lines.add(
          problem == null
              ? 'Every row of the run was deleted; a query of each user finds none.'
              : 'Deleting the rows FAILED: $problem.',
        );
      }
    }
    for (final KitUser user in _kit.users) {
      final FirebaseAuth? auth = user.auth;
      if (auth == null) {
        continue;
      }
      try {
        await auth.deleteCurrentUser().timeout(const Duration(seconds: 30));
        lines.add('User ${user.name} was deleted.');
      } on Object catch (error) {
        leftovers = true;
        lines.add('Deleting user ${user.name} FAILED: ${describe(error)}.');
      }
    }
    lines.forEach(_sink.writeln);
    if (leftovers) {
      writeByHand();
    }
    await _step(() => _kit.close().timeout(const Duration(seconds: 15)));
    for (final KitUser user in _kit.users) {
      await _step(() async => user.auth?.dispose());
      await _step(user.app.delete);
    }
    finished = true;
  }

  Future<void> _step(Future<void> Function() step) async {
    try {
      await step();
    } on Object catch (error) {
      _sink.writeln('Closing the kit failed: ${describe(error)}.');
    }
  }
}

/// The Ctrl-C presses and other signals: the first stops the checks, a second Ctrl-C during the
/// clean-up stops waiting for it. SIGHUP and SIGTERM never do that: a terminal that closes, or a
/// system that shuts down, sends several.
class Interrupts {
  final Completer<void> first = Completer<void>();
  final Completer<void> forced = Completer<void>();
  bool cleaning = false;

  /// 128 and the number of the first signal, as a shell reports it.
  int exitCode = 130;

  void press(Object? signal) {
    if (!first.isCompleted) {
      if (signal is ProcessSignal) {
        exitCode = 128 + signal.signalNumber;
      }
      first.complete();
    } else if (cleaning &&
        signal != ProcessSignal.sighup &&
        signal != ProcessSignal.sigterm &&
        !forced.isCompleted) {
      forced.complete();
    }
  }
}

/// Drops the errors of writes: when the reader of a pipe died (`| tee` after Ctrl-C), a failing
/// write must not stop the clean-up.
class SafeSink implements StringSink {
  SafeSink(this._inner);

  final StringSink _inner;
  bool _broken = false;

  void _try(void Function() write) {
    if (_broken) {
      return;
    }
    try {
      write();
    } on Object {
      _broken = true;
    }
  }

  @override
  void write(Object? object) => _try(() => _inner.write(object));

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      _try(() => _inner.writeAll(objects, separator));

  @override
  void writeCharCode(int charCode) =>
      _try(() => _inner.writeCharCode(charCode));

  @override
  void writeln([Object? object = '']) => _try(() => _inner.writeln(object));
}

class KitRun {
  const KitRun(this.exitCode, this.results);

  /// 0: no item failed. 1: an item failed, or something of the kit is still in the project.
  /// 2: nothing ran (a missing option, no `--yes`, or the start failed). 64: an unknown option.
  /// 130: Ctrl-C; 129 and 143: SIGHUP and SIGTERM.
  final int exitCode;
  final Map<String, CheckResult> results;
}

const Map<String, CheckResult> _noResults = <String, CheckResult>{};

Future<CheckResult> _runCheck(Check check, Kit kit) async {
  try {
    return await check.run!(kit).timeout(
      const Duration(minutes: 5),
      onTimeout: () => const CheckResult(
        Status.inconclusive,
        'The item did not finish within 5 minutes.',
      ),
    );
  } on Object catch (error) {
    return CheckResult(Status.fail, 'Unexpected error: ${describe(error)}.');
  }
}

/// Creates the users and the rows of stage B.
Future<void> _start(Kit kit, Interrupts presses) async {
  for (final String name in <String>['A', 'B']) {
    await _addUser(kit, name);
    if (presses.first.isCompleted) {
      return;
    }
  }
  final Answer served = await kit.waitUntilServed();
  if (!served.ok) {
    throw _StartFailure(
      'The connector ${kit.cached.connector} does not answer RunRows: ${served.status}. Is the '
      'fixture deployed under the names above?',
    );
  }
  if (presses.first.isCompleted) {
    return;
  }
  try {
    await kit.createRows(kit.client(Via.grpc).client);
  } on Object catch (error) {
    if (!presses.first.isCompleted) {
      throw _StartFailure('Creating the rows failed: ${describe(error)}.');
    }
  }
}

/// Runs the kit. [out] and [environment] are for tests; [interrupts] emits when the run must stop
/// and clean up.
Future<KitRun> runKit(
  List<String> arguments, {
  StringSink? out,
  Map<String, String>? environment,
  Stream<Object?>? interrupts,
}) async {
  final StringSink sink = SafeSink(out ?? stdout);
  final Settings settings;
  try {
    final ArgResults args = _parser().parse(arguments);
    if (args.flag('help')) {
      sink.writeln(_parser().usage);
      return const KitRun(0, _noResults);
    }
    settings = _settingsOf(args, environment ?? Platform.environment);
  } on ArgParserException {
    // The text of the exception can repeat an argument, and with it a key.
    sink
      ..writeln('An option is unknown or has no value.')
      ..writeln(_parser().usage);
    return const KitRun(64, _noResults);
  } on UsageError catch (error) {
    sink
      ..writeln(error.message)
      ..writeln(_parser().usage);
    return const KitRun(2, _noResults);
  }
  final String stamp = DateTime.now()
      .toUtc()
      .toIso8601String()
      .replaceAll(RegExp('[^0-9]'), '')
      .substring(0, 14);
  final String runId =
      '$stamp${math.Random.secure().nextInt(1 << 20).toRadixString(36)}';
  _writePlan(settings, runId, sink);
  if (!settings.emulator && !settings.confirmed) {
    sink
      ..writeln()
      ..writeln(
        'Nothing was done. Pass --yes to run this against the real project above.',
      );
    return const KitRun(2, _noResults);
  }
  sink.writeln();
  final Interrupts presses = Interrupts();
  final StreamSubscription<Object?>? signals = interrupts?.listen(
    presses.press,
  );
  final Redactor redactor = Redactor()
    ..addSecret(settings.endpoint.apiKey, 'API key');
  final Kit kit = Kit(settings, runId, redactor, sink);
  final CleanUp cleanUp = CleanUp(kit, sink);
  final Map<String, CheckResult> results = <String, CheckResult>{};
  String? startFailure;
  try {
    if (settings.stage == 'b') {
      await _start(kit, presses);
    }
    await _runChecks(kit, presses.first, results, sink);
  } on _StartFailure catch (failure) {
    startFailure = failure.message;
  } on Object catch (error) {
    startFailure = 'Starting failed: ${describe(error)}.';
  } finally {
    presses.cleaning = true;
    await Future.any<void>(<Future<void>>[cleanUp(), presses.forced.future]);
    unawaited(signals?.cancel());
  }
  if (startFailure != null) {
    sink.writeln(startFailure);
  }
  if (!cleanUp.finished) {
    sink.writeln('Stopped by a second Ctrl-C before the clean-up finished.');
    if (kit.users.isNotEmpty) {
      cleanUp.writeByHand();
    }
  } else if (presses.first.isCompleted) {
    sink.writeln('Interrupted: the run was stopped and cleaned up.');
  }
  if (startFailure == null) {
    _writeSummary(settings, results, sink);
  }
  final bool failed =
      cleanUp.leftovers ||
      results.values.any((CheckResult r) => r.status == Status.fail);
  return KitRun(
    presses.first.isCompleted
        ? presses.exitCode
        : startFailure != null && !cleanUp.leftovers
        ? 2
        : failed
        ? 1
        : 0,
    results,
  );
}

Future<void> _runChecks(
  Kit kit,
  Completer<void> interrupted,
  Map<String, CheckResult> results,
  StringSink sink,
) async {
  for (final Check check in checks) {
    if (interrupted.isCompleted) {
      return;
    }
    final CheckResult? result;
    if (check.run == null) {
      result = CheckResult(Status.skipped, '${check.skipReason}.');
    } else if (!check.stages.contains(kit.settings.stage)) {
      result = const CheckResult(
        Status.skipped,
        'needs the deployed fixture: stage b.',
      );
    } else {
      sink.writeln('[${check.id}] ${check.name} ...');
      result = await Future.any<CheckResult?>(<Future<CheckResult?>>[
        _runCheck(check, kit),
        interrupted.future.then<CheckResult?>((_) => null),
      ]);
    }
    if (result == null) {
      return;
    }
    results[check.id] = result;
    sink
      ..writeln('[${check.id}] ${result.status.label}: ${result.summary}')
      ..writeln();
  }
}

void _writeSummary(
  Settings settings,
  Map<String, CheckResult> results,
  StringSink sink,
) {
  sink
    ..writeln()
    ..writeln(
      'Summary (stage ${settings.stage}, ${settings.emulator ? 'emulator' : 'production'}, '
      'project ${settings.endpoint.projectId}):',
    );
  for (final Check check in checks) {
    sink.writeln(
      '  ${check.id.padRight(7)}${(results[check.id]?.status.label ?? 'NOT RUN').padRight(13)}${check.name}',
    );
  }
}

/// Ctrl-C, SIGTERM and SIGHUP, as far as the platform has them (Windows has no SIGTERM).
Stream<ProcessSignal> stopSignals() {
  final StreamController<ProcessSignal> signals =
      StreamController<ProcessSignal>();
  for (final ProcessSignal signal in <ProcessSignal>[
    ProcessSignal.sigint,
    ProcessSignal.sigterm,
    ProcessSignal.sighup,
  ]) {
    try {
      signal.watch().listen(signals.add, onError: (Object _) {});
    } on SignalException {
      // Not on this platform.
    }
  }
  return signals.stream;
}

Future<void> main(List<String> arguments) async {
  // A closed stdout (the reader of a pipe died) reports its error here; it is dropped, so that it
  // never ends the process before the clean-up.
  stdout.done.ignore();
  final KitRun run = await runKit(arguments, interrupts: stopSignals());
  try {
    await stdout.flush().timeout(const Duration(seconds: 1), onTimeout: () {});
  } on Object {
    // The output is gone; the exit code still reports the run.
  }
  exit(run.exitCode);
}
