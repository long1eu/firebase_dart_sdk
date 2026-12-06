import 'dart:math';

/// What one start of the app does, from `--dart-define` values and the
/// arguments of the program (`flutter run --dart-entrypoint-args`, or the
/// arguments of the built binary).
class Settings {
  const Settings({
    required this.apiKey,
    required this.appId,
    required this.projectId,
    required this.senderId,
    required this.measurementId,
    required this.runId,
    this.exitWhenDone = false,
    this.reportPath,
    this.debugMode = false,
  });

  /// Reads the options of the web app from `--dart-define` (`API_KEY`,
  /// `APP_ID`, `PROJECT_ID`, `SENDER_ID`, `MEASUREMENT_ID`; the argument
  /// `--measurement-id=G-...` also works), and the arguments `--run-id=<id>`,
  /// `--exit-when-done`, `--report=<path>` and `--debug-mode`. Throws an
  /// [ArgumentError] for an argument it does not know, or a missing value.
  factory Settings.parse(
    List<String> args, {
    Map<String, String> defines = const <String, String>{
      'API_KEY': String.fromEnvironment('API_KEY'),
      'APP_ID': String.fromEnvironment('APP_ID'),
      'PROJECT_ID': String.fromEnvironment('PROJECT_ID'),
      'SENDER_ID': String.fromEnvironment('SENDER_ID'),
      'MEASUREMENT_ID': String.fromEnvironment('MEASUREMENT_ID'),
    },
  }) {
    String measurementId = defines['MEASUREMENT_ID'] ?? '';
    String? runId;
    bool exitWhenDone = false;
    bool debugMode = false;
    String? reportPath;
    for (final String arg in args) {
      if (arg == '--exit-when-done') {
        exitWhenDone = true;
      } else if (arg == '--debug-mode') {
        debugMode = true;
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
              '--report=<path>, --debug-mode',
        );
      }
    }
    final List<String> missing = <String>[
      for (final String name in <String>['API_KEY', 'APP_ID', 'PROJECT_ID'])
        if ((defines[name] ?? '').isEmpty) name,
      if (measurementId.isEmpty) 'MEASUREMENT_ID',
    ];
    if (missing.isNotEmpty) {
      throw ArgumentError(
        'Pass the options of a web app of the project and its GA4 stream: '
        '${missing.map((String m) => '--dart-define=$m=...').join(' ')}',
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
      apiKey: defines['API_KEY']!,
      appId: defines['APP_ID']!,
      projectId: defines['PROJECT_ID']!,
      senderId: defines['SENDER_ID'] ?? '',
      measurementId: measurementId,
      runId: runId ?? newRunId(),
      exitWhenDone: exitWhenDone,
      reportPath: reportPath,
      debugMode: debugMode,
    );
  }

  /// `apiKey` of the web app. It must not be limited to HTTP referrers:
  /// the app sends none.
  final String apiKey;

  /// `appId` of the web app, `1:<project number>:web:<id>`: the app the
  /// experiment targets.
  final String appId;

  /// `projectId` of the project.
  final String projectId;

  /// `messagingSenderId`, the project number.
  final String senderId;

  /// The `G-…` id of the GA4 web data stream of that web app.
  final String measurementId;

  /// Sent with every event (`run_id`) and as the user property `linux_run`.
  final String runId;

  /// Whether the app ends once the events were sent, with exit code 0 when
  /// the run succeeded and 1 otherwise.
  final bool exitWhenDone;

  /// Where to write the report of the run as JSON, if anywhere.
  final String? reportPath;

  /// Whether `linux_abt_variant` carries `debug_mode`, so that the device
  /// shows in DebugView with its user properties.
  final bool debugMode;

  /// The form of a run id: also a valid user property value.
  static final RegExp runIdPattern = RegExp(r'^[A-Za-z0-9_-]{1,36}$');

  /// A new run id, `local-` and six random letters and digits.
  static String newRunId() {
    const String chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
    final Random random = Random.secure();
    return 'local-${List<String>.generate(6, (_) => chars[random.nextInt(chars.length)]).join()}';
  }
}
