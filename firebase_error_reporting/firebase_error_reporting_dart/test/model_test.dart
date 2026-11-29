import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:firebase_error_reporting_dart/src/wire.dart';
import 'package:test/test.dart';

void main() {
  final ErrorEvent full = ErrorEvent(
    eventTime: DateTime.utc(2026, 11, 28, 10),
    message: 'StateError: Bad state\n    at main (package:a/main.dart:1:1)',
    reportLocation: const SourceLocation(
      filePath: 'package:a/main.dart',
      lineNumber: 1,
      functionName: 'main',
    ),
    user: 'user-1',
    httpRequest: HttpRequestContext(
      method: 'GET',
      url: Uri.parse('https://example.com/a'),
      responseStatusCode: 500,
    ),
    fatal: true,
  );

  test('the report JSON is a ReportedErrorEvent', () {
    expect(
      reportJson(full, service: 'svc', version: '1.0.0'),
      <String, Object?>{
        'eventTime': '2026-11-28T10:00:00.000Z',
        'serviceContext': <String, Object?>{
          'service': 'svc',
          'version': '1.0.0',
        },
        'message': full.message,
        'context': <String, Object?>{
          'user': 'user-1',
          'httpRequest': <String, Object?>{
            'method': 'GET',
            'url': 'https://example.com/a',
            'responseStatusCode': 500,
          },
          'reportLocation': <String, Object?>{
            'filePath': 'package:a/main.dart',
            'lineNumber': 1,
            'functionName': 'main',
          },
        },
      },
    );
  });

  test(
    'no resourceType, no context when there is none, no version when null',
    () {
      final ErrorEvent bare = ErrorEvent(
        eventTime: DateTime.utc(2026),
        message: 'm',
      );
      final Map<String, Object?> json = reportJson(bare, service: 'svc');
      expect(
        json.keys,
        unorderedEquals(<String>['eventTime', 'serviceContext', 'message']),
      );
      expect(json['serviceContext'], <String, Object?>{'service': 'svc'});
    },
  );

  test('the store JSON round-trips', () {
    expect(eventFromStoreJson(storeJson(full)), full);
    final ErrorReportingState state = ErrorReportingState(
      user: 'u',
      collectionEnabled: false,
      queue: <ErrorEvent>[full],
    );
    final ErrorReportingState back = ErrorReportingState.fromJson(
      state.toJson(),
    );
    expect(back.user, 'u');
    expect(back.collectionEnabled, isFalse);
    expect(back.queue, <ErrorEvent>[full]);
  });

  test('stored events that cannot be read are skipped', () {
    final ErrorReportingState state = ErrorReportingState.fromJson(
      <String, Object?>{
        'queue': <Object?>[
          42,
          const <String, Object?>{'message': 'no time'},
          const <String, Object?>{'eventTime': 'not a date', 'message': 'm'},
          storeJson(full),
        ],
      },
    );
    expect(state.queue, <ErrorEvent>[full]);
    expect(() => ErrorReportingState.fromJson('nope'), throwsFormatException);
  });

  test('copyWith replaces fields, and the without methods remove them', () {
    final ErrorEvent scrubbed = full
        .copyWith(message: 'x')
        .withoutUser()
        .withoutHttpRequest();
    expect(scrubbed.message, 'x');
    expect(scrubbed.user, isNull);
    expect(scrubbed.httpRequest, isNull);
    expect(scrubbed.reportLocation, full.reportLocation);
    expect(scrubbed.fatal, isTrue);
    expect(scrubbed.eventTime, full.eventTime);
    expect(full.withoutReportLocation().reportLocation, isNull);
    expect(full.withoutReportLocation().user, full.user);
    // A null argument keeps the value.
    expect(full.copyWith(user: null).user, full.user);
  });

  test('toString shows the header only', () {
    expect(full.toString(), 'ErrorEvent(StateError: Bad state)');
  });

  test('HttpRequestContext has value semantics and a short toString', () {
    final HttpRequestContext a = HttpRequestContext(
      method: 'GET',
      url: Uri.parse('https://example.com/a'),
      responseStatusCode: 500,
    );
    final HttpRequestContext b = HttpRequestContext(
      method: 'GET',
      url: Uri.parse('https://example.com/a'),
      responseStatusCode: 500,
    );
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a, isNot(const HttpRequestContext(method: 'POST')));
    expect(
      a.toString(),
      'HttpRequestContext(GET https://example.com/a, status: 500)',
    );
  });

  test('HttpRequestContext.toString leaves out the query and fragment', () {
    expect(
      HttpRequestContext(
        method: 'GET',
        url: Uri.parse('https://example.com/a?token=secret#frag'),
      ).toString(),
      'HttpRequestContext(GET https://example.com/a, status: -)',
    );
    expect(
      HttpRequestContext(
        url: Uri.parse('https://example.com/a#x?y'),
      ).toString(),
      'HttpRequestContext(- https://example.com/a, status: -)',
    );
  });

  test('ErrorReportingState has value semantics and a short toString', () {
    final ErrorReportingState a = ErrorReportingState(
      user: 'u',
      collectionEnabled: true,
      queue: <ErrorEvent>[full],
    );
    final ErrorReportingState b = ErrorReportingState(
      user: 'u',
      collectionEnabled: true,
      queue: <ErrorEvent>[full],
    );
    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a, isNot(ErrorReportingState(user: 'u')));
    expect(a, isNot(ErrorReportingState(user: 'u', collectionEnabled: true)));
    expect(
      a.toString(),
      'ErrorReportingState(collectionEnabled: true, 1 queued)',
    );
    expect(ErrorReportingState.empty, ErrorReportingState());
    expect(
      () => a.queue.add(full),
      throwsUnsupportedError,
      reason: 'the queue is unmodifiable',
    );
    final List<ErrorEvent> source = <ErrorEvent>[full];
    final ErrorReportingState copied = ErrorReportingState(queue: source);
    source.clear();
    expect(copied.queue, hasLength(1));
  });
}
