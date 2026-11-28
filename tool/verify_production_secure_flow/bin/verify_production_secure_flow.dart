// The command line of the secure_flow production verification kit. See ../README.md.
//
//     tool/verify_production_secure_flow/run.sh          # prints the plan, does nothing
//     tool/verify_production_secure_flow/run.sh --yes    # runs the checks whose variables are set
//
// Every credential comes from the environment (never from the command line, where other users can
// read it in the process list) and is never printed. Exit codes: 0 when no check failed, 1 when one
// is FAIL, 2 without --yes or with nothing to run, 64 for an unknown option, 130 after Ctrl-C.

// ignore_for_file: avoid_print

import 'dart:async';
import 'dart:io';

import 'package:args/args.dart';
import 'package:verify_production_secure_flow/verify_production_secure_flow.dart';

Future<void> main(List<String> arguments) async {
  final ArgParser parser = ArgParser()
    ..addFlag(
      'yes',
      negatable: false,
      help: 'Run the checks (without it the kit prints the plan and exits).',
    )
    ..addMultiOption(
      'only',
      allowed: checkIds,
      help: 'Run only these checks (comma-separated).',
    )
    ..addFlag('help', abbr: 'h', negatable: false, help: 'Print this help.');
  final ArgResults flags;
  try {
    flags = parser.parse(arguments);
  } on FormatException {
    // The parser's message can quote an argument; a secret typed there by mistake must not be printed back.
    stderr.writeln('The arguments could not be read.\n\n${parser.usage}');
    exitCode = 64;
    return;
  }
  if (flags['help'] as bool) {
    print(
      'Usage: tool/verify_production_secure_flow/run.sh [--yes] [--only=<check>,...]\n'
      'Credentials come from the environment; see the README.\n\n${parser.usage}',
    );
    return;
  }
  if (flags.rest.isNotEmpty) {
    stderr.writeln(
      'Unexpected arguments: the kit takes options only, and never a credential.',
    );
    exitCode = 64;
    return;
  }
  final List<String> only = flags['only'] as List<String>;
  final Set<String>? selected = only.isEmpty ? null : only.toSet();
  final KitConfig config = KitConfig.fromEnvironment(Platform.environment);
  planLines(config, only: selected).forEach(print);
  final bool anything = checks.any(
    (KitCheck c) =>
        (selected == null || selected.contains(c.id)) &&
        config.missingFor(c).isEmpty,
  );
  if (!anything) {
    stderr.writeln(
      '\nNo check can run: set the variables of one (see the README).',
    );
    exitCode = 2;
    return;
  }
  if (!(flags['yes'] as bool)) {
    stderr.writeln(
      '\nNothing was done. Run it again with --yes to run the checks.',
    );
    exitCode = 2;
    return;
  }
  print('');

  final Completer<void> interrupted = Completer<void>();
  void stop(ProcessSignal _) {
    if (!interrupted.isCompleted) {
      print('\nInterrupted: cleaning up.');
      interrupted.complete();
    }
  }

  final List<StreamSubscription<ProcessSignal>> signals =
      <StreamSubscription<ProcessSignal>>[
        for (final ProcessSignal signal in <ProcessSignal>[
          ProcessSignal.sigint,
          ProcessSignal.sighup,
          if (!Platform.isWindows) ProcessSignal.sigterm,
        ])
          signal.watch().listen(stop),
      ];
  final List<CheckResult> results;
  try {
    results = await runKit(config, only: selected, cancel: interrupted.future);
  } finally {
    for (final StreamSubscription<ProcessSignal> signal in signals) {
      await signal.cancel();
    }
  }
  if (interrupted.isCompleted) {
    // A loopback server of an interrupted sign-in waits for its own timeout: do not wait with it.
    exit(130);
  }
  exitCode = results.any((CheckResult r) => r.outcome == Outcome.fail) ? 1 : 0;
}
