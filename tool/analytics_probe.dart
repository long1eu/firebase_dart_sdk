// The Analytics reporting probe. It answers one question before the Analytics
// client is built: does Google Analytics report events that carry a client_id
// generated outside gtag.js? See tool/analytics_probe.md and
// docs/analytics_protocol.md, sections 5 and 10.
//
// It sends a handful of events and one user property to a GA4 web stream:
// first to the validation server (/debug/mp/collect, which records nothing),
// then to the collection endpoint (/mp/collect). With --control-client-id it
// also sends the same events under a client_id taken from gtag.js, so that a
// negative result can be told apart from a wrong secret or stream. It sends
// nothing without --yes. The API secret comes from the environment and is
// never printed: server text is redacted before it is shown.
//
// From the repository root:
//
//   export GA_MEASUREMENT_ID=G-XXXXXXXXXX
//   read -rs GA_API_SECRET && export GA_API_SECRET
//   dart tool/analytics_probe.dart              # prints the plan, sends nothing
//   dart tool/analytics_probe.dart --yes        # sends
//   dart tool/analytics_probe.dart --yes --validate-only   # records nothing
//
// Only dart: libraries, so it runs with a plain `dart` and no pub get. Its unit
// tests, with a fake validation server, are in tool/analytics_probe_test.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

const String _usage = '''
Usage: dart tool/analytics_probe.dart [--yes] [--control-client-id=ID]
                                      [--region=global|eu] [--print]
                                      [--validate-only]

Environment:
  GA_MEASUREMENT_ID  the Measurement ID of a GA4 web data stream (G-...)
  GA_API_SECRET      a Measurement Protocol API secret of that stream

--control-client-id  a client id that gtag.js used on that stream (the _ga
                     cookie of a page tagged with it); the same events are
                     sent under it as a positive control
--validate-only      stops before /mp/collect: only the validation server is
                     asked, and nothing is recorded
Without --yes it prints what it would send and sends nothing.
--print prints the request bodies and exits; it needs no secret.''';

final RegExp _measurementIdPattern = RegExp(r'^G-[A-Z0-9]{4,20}$');
final RegExp _controlClientIdPattern = RegExp(
  r'^(GA1\.\d+\.)?[1-9]\d{0,19}\.[1-9]\d{0,19}$',
);

/// The largest response body read; anything longer is cut.
const int _maxResponseBytes = 64 * 1024;

Future<void> main(List<String> args) async {
  var yes = false;
  var printOnly = false;
  var validateOnly = false;
  var region = 'global';
  String? controlClientId;
  for (final arg in args) {
    if (arg == '--yes') {
      yes = true;
    } else if (arg == '--validate-only') {
      validateOnly = true;
    } else if (arg == '--print') {
      printOnly = true;
    } else if (arg == '--region=eu' || arg == '--region=global') {
      region = arg.substring('--region='.length);
    } else if (arg.startsWith('--control-client-id=')) {
      controlClientId = arg.substring('--control-client-id='.length);
    } else if (arg == '--help' || arg == '-h') {
      stdout.writeln(_usage);
      return;
    } else {
      // Only the option's name: a secret passed here by mistake stays hidden.
      final what = arg.startsWith('--')
          ? 'Unknown option ${arg.split('=').first}'
          : 'An argument that is not an option';
      stderr.writeln('$what.\n\n$_usage');
      exitCode = 64;
      return;
    }
  }
  if (controlClientId != null &&
      !_controlClientIdPattern.hasMatch(controlClientId)) {
    stderr.writeln(
      '--control-client-id must be a client id from gtag.js: the value of the '
      '_ga cookie (GA1.1.123.456) or its last two numbers (123.456).',
    );
    exitCode = 64;
    return;
  }

  final host = region == 'eu'
      ? 'region1.google-analytics.com'
      : 'www.google-analytics.com';
  final random = Random.secure();
  // Every event is dated within the two minutes before now, so a clock that
  // runs a little fast still dates them in the past, and the session starts
  // at the first of them.
  final start = DateTime.now().toUtc().subtract(const Duration(minutes: 2));
  final run = ProbeRun(
    // The documented client_id format: two positive numbers joined by a
    // period (docs/analytics_protocol.md, section 3). The second one is the
    // time of first use in seconds, as in gtag.js.
    clientId: '${1 + random.nextInt(0x7fffffff)}.${_seconds(start)}',
    controlClientId: controlClientId,
    sessionId: _seconds(start),
    tag: List<String>.generate(
      6,
      (_) => 'abcdefghjkmnpqrstuvwxyz23456789'[random.nextInt(31)],
    ).join(),
    start: start,
  );
  final control = run.controlClientId;

  if (printOnly) {
    stdout.writeln('Validation body:\n${_pretty(run.validationBody())}\n');
    stdout.writeln('DebugView body:\n${_pretty(run.debugBody())}\n');
    stdout.writeln('Reporting body:\n${_pretty(run.reportingBody())}');
    if (control != null) {
      stdout.writeln('\nControl body:\n${_pretty(run.controlBody())}');
    }
    stdout.writeln(
      '\nValidation-only checks (titles and sizes; bodies not shown):',
    );
    for (final check in run.informationalChecks()) {
      final size = utf8.encode(jsonEncode(check.body)).length;
      stdout.writeln('  ${check.title}: $size bytes');
    }
    stdout.writeln('  $searchTitle: bodies built during the run');
    return;
  }

  final measurementId = Platform.environment['GA_MEASUREMENT_ID'] ?? '';
  final apiSecret = Platform.environment['GA_API_SECRET'] ?? '';
  if (!_measurementIdPattern.hasMatch(measurementId)) {
    stderr.writeln(
      'GA_MEASUREMENT_ID must be the Measurement ID of a web data stream '
      '(G- followed by letters and digits).',
    );
    exitCode = 64;
    return;
  }
  if (apiSecret.length < 8 || apiSecret.contains(RegExp('[\\s&#?/"\']'))) {
    stderr.writeln(
      'GA_API_SECRET must be set to a Measurement Protocol API secret of that '
      'stream (Admin > Data streams > the stream > Measurement Protocol API '
      'secrets), without spaces or quotes.',
    );
    exitCode = 64;
    return;
  }
  final redact = Redactor(apiSecret);

  final controlLine = control == null
      ? 'none: a negative result will be inconclusive'
      : '$control   (from gtag.js)';
  final controlStep = control == null
      ? ''
      : '\n  4. /mp/collect, the same 3 events under the control client_id;';
  final collectSteps = validateOnly
      ? 'Nothing goes to /mp/collect (--validate-only).'
      : '  2. /mp/collect, ${run.debugEventNames.length} events with debug_mode, for DebugView;\n'
            '  3. /mp/collect, ${run.reportingEventNames.length} events without debug_mode, for Realtime and the reports;$controlStep\n'
            'with the user property probe_kind=measurement_protocol.';
  stdout.writeln('''
Analytics reporting probe
  stream       $measurementId
  endpoint     https://$host/mp/collect (validation: /debug/mp/collect)
  api secret   from GA_API_SECRET (not shown)
  client_id    ${run.clientId}   (generated here, never used by gtag.js)
  control      $controlLine
  session_id   ${run.sessionId}
  run tag      ${run.tag}   (the probe_run parameter of every event)

It sends:
  1. the validation server, strict mode: nothing is recorded;
  1b-1r. the validation server again, for the open questions of protocol section 10 (informational; see
     tool/analytics_probe.md):
     1b device block (question 6); 1c firebase_exp_1 (question 7);
     1d-1f, 1k-1m page_location of 100, 101, 1000, 300, 420 and 999 characters (question 3);
     1g, 1h, 1n-1p text of 101 ASCII and of 100, 50, 34 and 33 ă (question 4);
     1i, 1j, 1q bodies of 130,000, 133,120 and 129,999 bytes, and 1r a search for the
     largest accepted body, at most $maxSearchRequests requests (question 5);
     then a summary of the answers;
$collectSteps''');

  if (!yes) {
    stdout.writeln(
      '\nNothing was sent. Run again with --yes to send. '
      '--print shows the request bodies.',
    );
    exitCode = 2;
    return;
  }

  final client = HttpClient()
    ..connectionTimeout = const Duration(seconds: 15)
    ..userAgent = 'firebase_dart_sdk-analytics-probe';
  Uri endpoint(String path) => Uri.https(host, path, <String, String>{
    'measurement_id': measurementId,
    'api_secret': apiSecret,
  });
  var reachedCollect = false;
  try {
    stdout.writeln('\n1. Validation server');
    final toValidate = <Map<String, Object?>>[
      run.validationBody(),
      if (control != null) run.controlBody(validation: true),
    ];
    for (final body in toValidate) {
      final validation = await _post(
        client,
        endpoint('/debug/mp/collect'),
        body,
        recordsData: false,
      );
      if (validation == null) {
        return;
      }
      final messages = validation.status == 200
          ? validationMessages(validation.body, redact)
          : null;
      if (messages == null) {
        stderr.writeln(
          '   HTTP ${validation.status} (${redact(validation.contentType)}), '
          'not a validation response. Stopping before /mp/collect.',
        );
        exitCode = 1;
        return;
      }
      if (messages.isNotEmpty) {
        stderr.writeln(
          '   The validation server refused the body. Stopping before '
          '/mp/collect.',
        );
        for (final message in messages) {
          stderr.writeln('   - $message');
        }
        exitCode = 1;
        return;
      }
    }
    stdout.writeln('   HTTP 200, no validation messages.');

    // Informational: the validation server records nothing, and these never stop the run. Each answers a
    // question of docs/analytics_protocol.md, section 10.
    await runValidationChecks(
      run,
      (body) => _post(
        client,
        endpoint('/debug/mp/collect'),
        body,
        recordsData: false,
      ),
      redact,
      stdout,
    );

    if (validateOnly) {
      stdout.writeln('\nStopped before /mp/collect: nothing was recorded.');
      return;
    }

    final steps = <(String, Map<String, Object?>)>[
      ('2. /mp/collect, for DebugView', run.debugBody()),
      ('3. /mp/collect, for Realtime and the reports', run.reportingBody()),
      if (control != null)
        ('4. /mp/collect, under the control client_id', run.controlBody()),
    ];
    for (final (title, body) in steps) {
      stdout.writeln('\n$title');
      final response = await _post(
        client,
        endpoint('/mp/collect'),
        body,
        recordsData: true,
      );
      if (response == null) {
        // Sent but unanswered: it may have been recorded.
        reachedCollect = _maybeRecorded;
        break;
      }
      reachedCollect = true;
      if (!_ok(response, redact)) {
        break;
      }
    }
  } finally {
    client.close(force: true);
  }

  // Printed whenever /mp/collect may have recorded something, also after a
  // later step failed, so the run is checked before anyone runs it again.
  if (reachedCollect) {
    stdout.writeln(_whatToLookFor(run, measurementId, DateTime.now().toUtc()));
  }
}

/// Set when a request to an endpoint that records data was sent but got no
/// answer.
var _maybeRecorded = false;

/// One probe run: the identifiers it reports under and the bodies it sends.
class ProbeRun {
  ProbeRun({
    required this.clientId,
    required this.controlClientId,
    required this.sessionId,
    required this.tag,
    required this.start,
  });

  final String clientId;
  final String? controlClientId;
  final int sessionId;
  final String tag;

  /// The time of the first event and the start of the session.
  final DateTime start;

  final List<String> debugEventNames = const <String>[
    'probe_start',
    'page_view',
    'level_up',
  ];

  final List<String> reportingEventNames = const <String>[
    'probe_report',
    'page_view',
    'select_content',
  ];

  Map<String, Object?> _event(
    String name,
    int offsetMs,
    String arm, {
    required bool debug,
    Map<String, Object?> extra = const <String, Object?>{},
  }) {
    final at = start.add(Duration(milliseconds: offsetMs));
    return <String, Object?>{
      'name': name,
      'timestamp_micros': at.microsecondsSinceEpoch,
      'params': <String, Object?>{
        'session_id': sessionId,
        'engagement_time_msec': 1000 + offsetMs % 1000,
        'probe_run': tag,
        'probe_arm': arm,
        if (debug) 'debug_mode': true,
        ...extra,
      },
    };
  }

  List<Map<String, Object?>> _events({
    required bool debug,
    String arm = 'generated',
  }) {
    final base = debug ? 0 : 5000;
    return <Map<String, Object?>>[
      _event(debug ? 'probe_start' : 'probe_report', base, arm, debug: debug),
      _event(
        'page_view',
        base + 1200,
        arm,
        debug: debug,
        extra: <String, Object?>{
          'page_title': 'Probe home',
          'page_location': 'app://analytics-probe/home',
          'screen_class': 'ProbeScreen',
        },
      ),
      if (debug)
        _event(
          'level_up',
          base + 2500,
          arm,
          debug: debug,
          extra: <String, Object?>{'level': 3, 'character': 'probe'},
        )
      else
        _event(
          'select_content',
          base + 2500,
          arm,
          debug: debug,
          extra: <String, Object?>{
            'content_type': 'probe',
            'content_id': 'probe-1',
          },
        ),
    ];
  }

  Map<String, Object?> _body(
    String id,
    List<Map<String, Object?>> events, {
    bool validation = false,
  }) => <String, Object?>{
    'client_id': id,
    'user_properties': <String, Object?>{
      'probe_kind': <String, Object?>{'value': 'measurement_protocol'},
    },
    // No `device`: in strict mode the validation server requires fields of it
    // that a program cannot read (model, browser), and refuses a partial one.
    'events': events,
    if (validation) 'validation_behavior': 'ENFORCE_RECOMMENDATIONS',
  };

  /// Both batches of the generated client_id in one body, in strict mode,
  /// for the validation server.
  Map<String, Object?> validationBody() => _body(
    clientId,
    <Map<String, Object?>>[..._events(debug: true), ..._events(debug: false)],
    validation: true,
  );

  Map<String, Object?> debugBody() => _body(clientId, _events(debug: true));

  Map<String, Object?> reportingBody() =>
      _body(clientId, _events(debug: false));

  /// One body per open question of docs/analytics_protocol.md, section 10, for the validation server only,
  /// in strict mode. Each title says what it asks; its `id` is its step (1b, 1c, ...). Step 1r, the
  /// search for the largest body, depends on the answers and is run by [runValidationChecks].
  List<ProbeCheck> informationalChecks() {
    Map<String, Object?> one(
      String arm, {
      String name = 'probe_report',
      Map<String, Object?> extra = const <String, Object?>{},
    }) => _body(clientId, <Map<String, Object?>>[
      _event(name, 0, arm, debug: false, extra: extra),
    ], validation: true);

    ProbeCheck location(String id, int length) => (
      id: id,
      title: '$id. Question 3: a page_location of $length characters',
      body: one(
        'location_$length',
        name: 'page_view',
        extra: <String, Object?>{
          'page_title': 'Probe',
          'page_location': pageLocation(length),
        },
      ),
    );

    ProbeCheck nonAscii(String id, int count) {
      final bytes = utf8.encode('ă' * count).length;
      final encoded = Uri.encodeComponent('ă' * count).length;
      return (
        id: id,
        title:
            '$id. Question 4: a text value of $count non-ASCII characters (ă), $bytes UTF-8 bytes, '
            '$encoded percent-encoded',
        body: one(
          'non_ascii_$count',
          extra: <String, Object?>{'probe_text': 'ă' * count},
        ),
      );
    }

    ProbeCheck size(String id, int bytes) => (
      id: id,
      title: '$id. Question 5: a body of exactly $bytes bytes',
      body: sizedBody(bytes),
    );

    return <ProbeCheck>[
      (
        id: '1b',
        title: '1b. Question 6: a complete device block (all nine fields)',
        body: <String, Object?>{
          ...one('device_check'),
          'device': <String, Object?>{
            'category': 'desktop',
            'language': _language(),
            'screen_resolution': '1920x1080',
            'operating_system': _operatingSystem(),
            'operating_system_version': '1.0',
            'model': 'Probe',
            'brand': 'Probe',
            'browser': 'Probe',
            'browser_version': '1.0',
          },
        },
      ),
      (
        id: '1c',
        title: '1c. Question 7: the A/B testing user property firebase_exp_1',
        body: () {
          final body = one('experiment_check');
          return <String, Object?>{
            ...body,
            'user_properties': <String, Object?>{
              ...body['user_properties']! as Map<String, Object?>,
              'firebase_exp_1': <String, Object?>{'value': '1'},
            },
          };
        }(),
      ),
      location('1d', 100),
      location('1e', 101),
      location('1f', 1000),
      (
        id: '1g',
        title:
            '1g. Question 4, control: a text value of 101 ASCII characters (expected: refused)',
        body: one(
          'ascii_101',
          extra: <String, Object?>{'probe_text': 'a' * 101},
        ),
      ),
      nonAscii('1h', 100),
      size('1i', 130000),
      size('1j', 133120),
      // The follow-ups of the run of 2026-11-29 (docs/analytics_protocol.md, section 10).
      location('1k', 300),
      location('1l', 420),
      location('1m', 999),
      nonAscii('1n', 50),
      nonAscii('1o', 34),
      nonAscii('1p', 33),
      size('1q', 129999),
    ];
  }

  /// The steps of question 3 and their page_location lengths.
  static const Map<String, int> pageLocationSteps = <String, int>{
    '1d': 100,
    '1e': 101,
    '1k': 300,
    '1l': 420,
    '1m': 999,
    '1f': 1000,
  };

  /// The steps of question 4 and their numbers of `ă`.
  static const Map<String, int> nonAsciiSteps = <String, int>{
    '1h': 100,
    '1n': 50,
    '1o': 34,
    '1p': 33,
  };

  /// A page_location of exactly [length] characters.
  static String pageLocation(int length) {
    const prefix = 'https://probe.example/';
    return prefix + 'a' * (length - prefix.length);
  }

  /// A strict-mode body of exactly [bytes] bytes of UTF-8 JSON: `view_item_list` events whose items carry
  /// the padding, at most 200 items an event.
  Map<String, Object?> sizedBody(int bytes) {
    Map<String, Object?> build(int items, int extra) {
      final events = <Map<String, Object?>>[];
      var left = extra;
      for (var first = 0; first < items || events.isEmpty; first += 200) {
        events.add(
          _event(
            'view_item_list',
            events.length,
            'size_$bytes',
            debug: false,
            extra: <String, Object?>{
              'items': <Map<String, Object?>>[
                for (var i = first; i < items && i < first + 200; i++)
                  () {
                    final grow = left < 50 ? left : 50;
                    left -= grow;
                    return <String, Object?>{
                      'item_id': 'p${i.toString().padLeft(4, '0')}',
                      'item_name': 'n' * (50 + grow),
                    };
                  }(),
              ],
            },
          ),
        );
      }
      return _body(clientId, events, validation: true);
    }

    int size(Map<String, Object?> body) => utf8.encode(jsonEncode(body)).length;

    // An estimate from the size of one item, then a few steps to the largest count that fits.
    final empty = size(build(0, 0));
    final perItem = size(build(1, 0)) - empty;
    var items = (bytes - empty) ~/ perItem;
    while (items > 0 && size(build(items, 0)) > bytes) {
      items--;
    }
    while (size(build(items + 1, 0)) <= bytes) {
      items++;
    }
    final body = build(items, bytes - size(build(items, 0)));
    final actual = size(body);
    if (actual != bytes) {
      throw StateError('Could not build a body of $bytes bytes (got $actual).');
    }
    return body;
  }

  /// The reporting events again, under the client_id from gtag.js.
  Map<String, Object?> controlBody({bool validation = false}) => _body(
    controlClientId!,
    _events(debug: false, arm: 'control'),
    validation: validation,
  );
}

class ProbeResponse {
  ProbeResponse(this.status, this.contentType, this.body);

  final int status;
  final String contentType;
  final String body;
}

/// A validation-only step: its id (1b, 1c, ...), the title printed before it and the body it sends.
typedef ProbeCheck = ({String id, String title, Map<String, Object?> body});

/// Sends [body] to the validation server and returns its answer, or null when none came.
typedef PostValidation =
    Future<ProbeResponse?> Function(Map<String, Object?> body);

/// The bounds of step 1r, the search for the largest body the validation server accepts.
const int searchLow = 60000;
const int searchHigh = 129999;
const int searchTolerance = 512;
const int maxSearchRequests = 10;
const String searchTitle =
    '1r. Question 5: a search for the largest accepted body between $searchLow and $searchHigh bytes, '
    'to within $searchTolerance bytes';

/// Runs the validation-only steps 1b to 1r through [post], prints each answer to [out], then a summary of
/// questions 3, 4 and 5. None of them stops the run. Returns the messages of each step by id: null when no
/// validation answer came, empty when the body was accepted.
Future<Map<String, List<String>?>> runValidationChecks(
  ProbeRun run,
  PostValidation post,
  Redactor redact,
  StringSink out,
) async {
  Future<List<String>?> check(String title, Map<String, Object?> body) async {
    out.writeln('\n$title');
    final answer = await post(body);
    final messages = answer == null || answer.status != 200
        ? null
        : validationMessages(answer.body, redact);
    if (messages == null) {
      out.writeln(
        answer == null
            ? '   No answer; continuing.'
            : '   HTTP ${answer.status}, not a validation response; continuing.',
      );
    } else if (messages.isEmpty) {
      out.writeln('   Accepted, no validation messages.');
    } else {
      out.writeln('   Refused, with these messages:');
      for (final message in messages) {
        out.writeln('   - $message');
      }
      final max = statedMax(messages);
      if (max != null) {
        out.writeln('   Stated maximum: $max');
      }
    }
    return messages;
  }

  final results = <String, List<String>?>{};
  for (final step in run.informationalChecks()) {
    results[step.id] = await check(step.title, step.body);
  }

  out.writeln('\n$searchTitle');
  final search = await searchBodySize(
    at129999: results['1q'],
    at130000: results['1i'],
    probe: (bytes, n) => check(
      '1r.$n. Question 5, search: a body of exactly $bytes bytes',
      run.sizedBody(bytes),
    ),
  );
  out.writeln('   ${search.summary}');

  out.writeln('''

Summary of the validation-only steps
   Question 3 (page_location): ${pageLocationReading({for (final MapEntry(:key, :value) in ProbeRun.pageLocationSteps.entries) value: results[key]})}
   Question 4 (non-ASCII): ${nonAsciiReading({for (final MapEntry(:key, :value) in ProbeRun.nonAsciiSteps.entries) value: results[key]}, control: results['1g'])}
   Question 5 (body size): ${search.summary}''');
  return results;
}

/// The maximum a validation message states, such as the 100 of "longer than max characters [100]", or
/// null when none of [messages] states one.
int? statedMax(List<String> messages) {
  final pattern = RegExp(
    r'max(?:imum)?[a-z ]{0,30}\[(\d+)\]',
    caseSensitive: false,
  );
  for (final message in messages) {
    final match = pattern.firstMatch(message);
    if (match != null) {
      return int.parse(match.group(1)!);
    }
  }
  return null;
}

/// Whether [messages] refuse a body for its size, and for nothing else.
bool isSizeRefusal(List<String>? messages) =>
    messages != null &&
    messages.isNotEmpty &&
    messages.every((message) => message.toLowerCase().contains('request size'));

/// The result of step 1r: the largest size known to be accepted and the smallest known to be refused for
/// its size (either may be unknown), how many requests the search sent, and a line for the output.
typedef SizeSearch = ({
  int? accepted,
  int? refused,
  int requests,
  String summary,
});

/// Step 1r. Bisects between [low] and [high] bytes until the bracket is at most [tolerance] wide, with at
/// most [maxRequests] requests through [probe] (its second argument numbers the request from 1). [probe]
/// returns the validation messages, as [runValidationChecks] does. The search is skipped when step 1q
/// ([at129999]) already answers: accepted, the limit is 130,000; not refused for size, there is nothing to
/// search. [at130000] is step 1i.
Future<SizeSearch> searchBodySize({
  required List<String>? at129999,
  required List<String>? at130000,
  required Future<List<String>?> Function(int bytes, int request) probe,
  int low = searchLow,
  int high = searchHigh,
  int tolerance = searchTolerance,
  int maxRequests = maxSearchRequests,
}) async {
  String bytes(int n) =>
      n.toString().replaceAllMapped(RegExp(r'\B(?=(\d{3})+$)'), (_) => ',');
  if (at129999 != null && at129999.isEmpty) {
    final refused = isSizeRefusal(at130000) ? 130000 : null;
    return (
      accepted: 129999,
      refused: refused,
      requests: 0,
      summary: refused == null
          ? '129,999 bytes accepted (1q); no search was needed.'
          : '129,999 bytes accepted (1q) and 130,000 refused (1i): the limit is "under 130,000 bytes". '
                'No search was needed.',
    );
  }
  if (!isSizeRefusal(at129999)) {
    return (
      accepted: null,
      refused: null,
      requests: 0,
      summary:
          'Step 1q gave no refusal for size, so there was nothing to search.',
    );
  }
  var requests = 0;
  var hi = high;
  requests++;
  final atLow = await probe(low, requests);
  if (isSizeRefusal(atLow)) {
    return (
      accepted: null,
      refused: low,
      requests: requests,
      summary:
          '${bytes(low)} bytes refused for size too: the limit is below the search range.',
    );
  }
  if (atLow == null || atLow.isNotEmpty) {
    return (
      accepted: null,
      refused: hi,
      requests: requests,
      summary:
          'The ${bytes(low)}-byte body got no clean answer; the search stopped.',
    );
  }
  var lo = low;
  var stopped = '';
  while (hi - lo > tolerance && requests < maxRequests) {
    final mid = lo + (hi - lo) ~/ 2;
    requests++;
    final answer = await probe(mid, requests);
    if (answer != null && answer.isEmpty) {
      lo = mid;
    } else if (isSizeRefusal(answer)) {
      hi = mid;
    } else {
      stopped =
          ' The ${bytes(mid)}-byte body got no clean answer; the search stopped there.';
      break;
    }
  }
  final width = hi - lo <= tolerance
      ? ''
      : ' The bracket is wider than ${bytes(tolerance)} bytes.';
  return (
    accepted: lo,
    refused: hi,
    requests: requests,
    summary:
        'The largest accepted body is between ${bytes(lo)} (accepted) and ${bytes(hi)} bytes (refused for size), '
        'after $requests requests.$stopped$width',
  );
}

/// What steps 1d-1f and 1k-1m say about the page_location limit, from the messages by length.
String pageLocationReading(Map<int, List<String>?> byLength) {
  final lengths = byLength.keys.toList()..sort();
  final accepted = [
    for (final length in lengths)
      if (byLength[length]?.isEmpty ?? false) length,
  ];
  final refused = [
    for (final length in lengths)
      if (byLength[length]?.isNotEmpty ?? false) length,
  ];
  if (accepted.isEmpty && refused.isEmpty) {
    return 'no answers.';
  }
  final max = statedMax([for (final length in refused) ...byLength[length]!]);
  final parts = [
    if (accepted.isNotEmpty) 'accepted up to ${accepted.last} characters',
    if (refused.isNotEmpty) 'refused from ${refused.first}',
    max == null ? 'no maximum stated' : 'the server states a maximum of $max',
  ];
  final odd =
      accepted.isNotEmpty && refused.isNotEmpty && refused.first < accepted.last
      ? ' (not monotonic: refused at ${refused.first} but accepted at ${accepted.last}; read the messages)'
      : '';
  return '${parts.join('; ')}.$odd';
}

/// What steps 1h and 1n-1p say about how a non-ASCII value is counted, from the messages by the number of
/// `ă` characters. [control] is step 1g, 101 ASCII characters, which must be refused for the others to mean
/// anything; its stated maximum (100 if none) is the limit.
///
/// Each `ă` is one code point, 2 bytes of UTF-8 and 6 characters percent-encoded (%C4%83). An accepted
/// count n says the server counts at most limit/n units an `ă`; a refused one, more than that. The
/// readings that fit every answer are named.
String nonAsciiReading(
  Map<int, List<String>?> byCount, {
  required List<String>? control,
}) {
  if (control == null) {
    return 'the control (1g) got no answer, so the other steps tell nothing.';
  }
  if (control.isEmpty) {
    return 'the control (1g, 101 ASCII characters) was accepted: strict mode did not check the length, so '
        'the other steps tell nothing.';
  }
  final limit = statedMax(control) ?? 100;
  var low = 0.0; // units per character: more than this
  var high = double.infinity; // and at most this
  for (final MapEntry(key: count, value: messages) in byCount.entries) {
    if (messages == null) {
      continue;
    }
    if (messages.isEmpty) {
      high = min(high, limit / count);
    } else {
      low = max(low, limit / count);
    }
  }
  const readings = <String, int>{
    'code points': 1,
    'UTF-8 bytes': 2,
    'the percent-encoded length': 6,
  };
  final fits = [
    for (final MapEntry(:key, :value) in readings.entries)
      if (value > low && value <= high) '$key ($value per ă)',
  ];
  final bracket =
      'each ă counts more than ${low.toStringAsFixed(2)}'
      '${high.isFinite ? ' and at most ${high.toStringAsFixed(2)}' : ''} units against a limit of $limit';
  if (fits.isEmpty) {
    return '$bracket: neither code points, bytes nor the percent-encoded length; something else.';
  }
  return '$bracket: consistent with ${fits.join(' or ')}.';
}

/// Removes the secret, in every form a server could echo it, and control
/// characters from text before it is printed.
class Redactor {
  Redactor(String secret)
    : _forms = <String>{
        secret,
        Uri.encodeQueryComponent(secret),
        Uri.encodeComponent(secret),
        Uri.encodeFull(secret),
        const HtmlEscape().convert(secret),
      }.where((form) => form.isNotEmpty).toList();

  final List<String> _forms;

  String call(String text) {
    var out = text;
    for (final form in _forms) {
      out = out.replaceAll(form, '<api secret>');
    }
    out = out.replaceAll(RegExp(r'[\x00-\x08\x0b-\x1f\x7f\x9b]'), '');
    // At most 300 characters, but the end survives: a validation message states its limit last ("longer
    // than max characters [100]"), so a long one loses its middle, not its tail.
    if (out.length <= maxTextLength) {
      return out;
    }
    final head = maxTextLength - keptTailLength - 1;
    return '${out.substring(0, head)}…${out.substring(out.length - keptTailLength)}';
  }

  /// The longest text [call] returns.
  static const int maxTextLength = 300;

  /// How many of the last characters of a longer text [call] keeps.
  static const int keptTailLength = 80;
}

/// Posts [body] as JSON and reads at most [_maxResponseBytes] of the answer.
/// Never prints the request URI, which holds the secret. Returns null after
/// printing what happened when the request failed. [recordsData] says whether
/// the endpoint keeps what it receives, which decides the advice after a
/// failure once the body has been sent.
Future<ProbeResponse?> _post(
  HttpClient client,
  Uri uri,
  Map<String, Object?> body, {
  required bool recordsData,
}) async {
  var sent = false;
  try {
    final request = await client.postUrl(uri);
    request.followRedirects = false;
    request.headers.contentType = ContentType.json;
    final bytes = utf8.encode(jsonEncode(body));
    request.contentLength = bytes.length;
    request.add(bytes);
    sent = true;
    final response = await request.close().timeout(const Duration(seconds: 30));
    final received = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(const Duration(seconds: 30))) {
      received.add(chunk);
      if (received.length >= _maxResponseBytes) {
        break;
      }
    }
    final text = const Utf8Decoder(
      allowMalformed: true,
    ).convert(received.takeBytes());
    return ProbeResponse(
      response.statusCode,
      response.headers.contentType?.mimeType ?? 'no content type',
      text,
    );
  } on Object catch (error) {
    // The message of a socket or HTTP error can quote the URL; print only the
    // type.
    if (!sent) {
      stderr.writeln(
        '   Could not connect (${error.runtimeType}). Nothing was sent in '
        'this step. Check the network and run again.',
      );
    } else if (recordsData) {
      stderr.writeln(
        '   The request was sent but no answer came (${error.runtimeType}). '
        'Google Analytics may have recorded it. Do not run the probe again '
        'yet: look in DebugView and Realtime first (the checklist below).',
      );
      _maybeRecorded = true;
    } else {
      stderr.writeln(
        '   The validation request was sent but no answer came '
        '(${error.runtimeType}). Nothing is recorded there; run again.',
      );
    }
    exitCode = 1;
    return null;
  }
}

bool _ok(ProbeResponse response, Redactor redact) {
  if (response.status >= 200 && response.status < 300) {
    stdout.writeln(
      '   HTTP ${response.status}. Accepted for delivery; the endpoint '
      'answers 2xx even for data it does not process.',
    );
    return true;
  }
  stderr.writeln(
    '   HTTP ${response.status} (${redact(response.contentType)}). Stopping; '
    'the documentation says not to retry a refused request.',
  );
  exitCode = 1;
  return false;
}

/// The validation messages of a /debug/mp/collect response, as printable
/// lines, or null when [body] is not such a response.
List<String>? validationMessages(String body, Redactor redact) {
  Object? decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    return null;
  }
  if (decoded is! Map || decoded['validationMessages'] is! List) {
    return null;
  }
  return <String>[
    for (final message in decoded['validationMessages'] as List)
      if (message is Map)
        redact(
          '${message['validationCode']} at ${message['fieldPath']}: '
          '${message['description']}',
        )
      else
        redact('$message'),
  ];
}

String _whatToLookFor(ProbeRun run, String measurementId, DateTime sentAt) {
  final control = run.controlClientId;
  final controlNote = control == null
      ? '''
   No control was sent. If nothing appears, the result is inconclusive: the
   validation server does not check the secret or the stream, and /mp/collect
   answers 2xx either way. Run again with --control-client-id before
   recording a negative result.'''
      : '''
   The control client_id ($control) sent probe_report, page_view and
   select_content with probe_arm=control. If the control events appear and
   the generated ones (probe_arm=generated) do not, the generated client_id
   is the cause. If neither appears, check the secret and the stream.''';
  return '''

Sent at ${sentAt.toIso8601String()}. What to look for, in the property of $measurementId:

A. DebugView (Admin > DebugView), within a minute or two:
   a device appears; its events are ${run.debugEventNames.join(', ')},
   each with probe_run=${run.tag}, and the user property probe_kind.
   If the property has an active "Developer traffic" data filter, these
   events are kept out of the reports but still show here.

B. Realtime (Reports > Realtime), within a few minutes:
   "Event count by Event name" lists ${run.reportingEventNames.join(', ')}
   (and the DebugView events unless a filter removes them), and the
   user count is at least ${control == null ? 1 : 2}. Note which country the users appear in,
   if any: the probe sends no user_location and no ip_override.
$controlNote

C. Standard reports, 24 to 48 hours later:
   - Reports > Engagement > Events: probe_report and select_content.
   - Reports > Engagement > Pages and screens: the page title "Probe home".
   - Reports > Tech > Overview: whatever Google Analytics derives; the
     probe sends no device block.
   - Reports > User > Demographics: the country, or "(not set)".
   probe_run, probe_arm and probe_kind appear in reports only after they are
   registered as custom dimensions (event-scoped and user-scoped); DebugView
   shows them without that.

Record for docs/analytics_protocol.md, section 10:
   1. Did the events of the generated client_id appear in DebugView? In
      Realtime? In the standard reports? And those of the control?
   2. Which country, if any, was reported?
   3. The results of steps 1b to 1r, each under its question of section 10
      (3: page_location, 4: non-ASCII, 5: body size, 6: device, 7: firebase_exp_),
      and the summary printed after them.
   Also the date, the run tag ${run.tag}, and whether a data filter was active.''';
}

int _seconds(DateTime time) => time.millisecondsSinceEpoch ~/ 1000;

String _operatingSystem() => switch (Platform.operatingSystem) {
  'macos' => 'MacOS',
  'windows' => 'Windows',
  'linux' => 'Linux',
  final other => other,
};

/// The two-letter ISO 639-1 language of the locale, without its region, so
/// that the request carries no hint of a country; `en` when it cannot be read.
String _language() {
  final match = RegExp(
    r'^([a-zA-Z]{2})(?![a-zA-Z])',
  ).firstMatch(Platform.localeName);
  return match == null ? 'en' : match.group(1)!.toLowerCase();
}

String _pretty(Object? json) =>
    const JsonEncoder.withIndent('  ').convert(json);
