import 'dart:math';

/// What one start of the app does, from `--dart-define` values and the
/// arguments of the program (`flutter run --dart-entrypoint-args`, or the
/// arguments of the built binary).
class Settings {
  const Settings({
    required this.measurementId,
    required this.runId,
    this.exitWhenDone = false,
    this.reportPath,
  });

  /// Reads the settings: `--dart-define=MEASUREMENT_ID=G-...` (or the argument
  /// `--measurement-id=G-...`), and the arguments `--run-id=<id>`,
  /// `--exit-when-done` and `--report=<path>`. Throws an [ArgumentError] for
  /// an argument it does not know, or when there is no measurement id.
  factory Settings.parse(List<String> args) {
    String measurementId = const String.fromEnvironment('MEASUREMENT_ID');
    String? runId;
    bool exitWhenDone = false;
    String? reportPath;
    for (final String arg in args) {
      if (arg == '--exit-when-done') {
        exitWhenDone = true;
      } else if (arg.startsWith('--measurement-id=')) {
        measurementId = arg.substring('--measurement-id='.length);
      } else if (arg.startsWith('--run-id=')) {
        runId = arg.substring('--run-id='.length);
      } else if (arg.startsWith('--report=')) {
        reportPath = arg.substring('--report='.length);
      } else {
        throw ArgumentError.value(
          arg,
          'args',
          'Known: --measurement-id=G-..., --run-id=<id>, --exit-when-done, '
              '--report=<path>',
        );
      }
    }
    if (measurementId.isEmpty) {
      throw ArgumentError(
        'Pass the measurement id of a GA4 web data stream: '
        '--dart-define=MEASUREMENT_ID=G-...',
      );
    }
    if (runId != null && !runIdPattern.hasMatch(runId)) {
      throw ArgumentError.value(
        runId,
        '--run-id',
        'Use 1 to 36 letters, digits, "-" or "_" (a user property value has '
            'at most 36 characters)',
      );
    }
    return Settings(
      measurementId: measurementId,
      runId: runId ?? newRunId(),
      exitWhenDone: exitWhenDone,
      reportPath: reportPath,
    );
  }

  /// The `G-…` id of the GA4 web data stream the events go to. It is public:
  /// gtag.js puts it in every web page that uses the stream.
  final String measurementId;

  /// Sent with every event (`run_id`) and as the user property `linux_run`,
  /// so that this run's events can be told apart in Google Analytics.
  final String runId;

  /// Whether the app ends once the events were sent (for CI), with exit code 0
  /// when every request was accepted and 1 otherwise.
  final bool exitWhenDone;

  /// Where to write the report of the run as JSON, if anywhere.
  final String? reportPath;

  /// The form of a run id: also a valid user property value.
  static final RegExp runIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,36}$');

  /// A new run id, `local-` and six random letters and digits.
  static String newRunId() {
    const String chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final Random random = Random.secure();
    return 'local-${List<String>.generate(6, (_) => chars[random.nextInt(chars.length)]).join()}';
  }
}
