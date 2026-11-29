// The shape of the public API: a transport a program writes itself, the options value, the typed diagnostics and
// the URLs sent without their secrets.

import 'package:fake_async/fake_async.dart';
import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:test/test.dart';

import 'fakes.dart';

/// A transport written against the public API only: it answers from [answers] in turn and keeps what it got.
final class _ListTransport implements ErrorReportingTransport {
  _ListTransport(this.answers);

  final List<SendResult> answers;
  final List<(ErrorEvent, TransportContext)> calls =
      <(ErrorEvent, TransportContext)>[];

  @override
  Future<SendResult> send(ErrorEvent event, TransportContext context) async {
    calls.add((event, context));
    if (!context.wanted) {
      return const Cancelled();
    }
    return answers[(calls.length - 1).clamp(0, answers.length - 1)];
  }
}

void main() {
  test(
    'a transport of the program gets each event with its context, and its results drive the queue',
    () {
      fakeAsync((FakeAsync async) {
        final _ListTransport transport = _ListTransport(<SendResult>[
          const RetryLater('busy'),
          const Delivered(),
        ]);
        final List<ReporterDiagnostic> diagnostics = <ReporterDiagnostic>[];
        final ErrorReporter reporter = ErrorReporter.forTesting(
          newApp(),
          service: 'notes',
          version: '1.0.0',
          transport: transport,
          clock: () => DateTime.utc(2026, 11, 29).add(async.elapsed),
          onDiagnostic: diagnostics.add,
        );
        reporter.recordError(StateError('no element'), appStack);
        async.elapse(const Duration(seconds: 2));
        expect(transport.calls, hasLength(1));
        final (ErrorEvent event, TransportContext context) =
            transport.calls.single;
        expect(event.message, startsWith('StateError: Bad state: no element'));
        expect(context.service, 'notes');
        expect(context.version, '1.0.0');
        expect(context.wanted, isTrue);
        expect(reporter.pendingCount, 1);
        expect(diagnostics.single.kind, ReporterDiagnosticKind.sendFailed);
        expect(diagnostics.single.toString(), diagnostics.single.message);
        async.elapse(const Duration(minutes: 2));
        expect(transport.calls, hasLength(2));
        expect(reporter.pendingCount, 0);
        reporter.close();
        async.flushMicrotasks();
      });
    },
  );

  test('a Dropped result removes the event and says so', () {
    fakeAsync((FakeAsync async) {
      final List<ReporterDiagnostic> diagnostics = <ReporterDiagnostic>[];
      final ErrorReporter reporter = ErrorReporter.forTesting(
        newApp(),
        service: 'notes',
        transport: _ListTransport(<SendResult>[const Dropped(400, 'bad')]),
        clock: () => DateTime.utc(2026, 11, 29).add(async.elapsed),
        onDiagnostic: diagnostics.add,
      );
      reporter.recordError(StateError('x'), appStack);
      async.elapse(const Duration(seconds: 2));
      expect(reporter.pendingCount, 0);
      expect(diagnostics.single.kind, ReporterDiagnosticKind.eventRefused);
      reporter.close();
      async.flushMicrotasks();
    });
  });

  test('ErrorReporterOptions is a value, and its limits are checked', () {
    const ErrorReporterOptions a = ErrorReporterOptions(maxQueueLength: 10);
    expect(a, const ErrorReporterOptions(maxQueueLength: 10));
    expect(a.hashCode, const ErrorReporterOptions(maxQueueLength: 10).hashCode);
    expect(a.copyWith(maxQueueLength: 20).maxQueueLength, 20);
    expect(a.copyWith(maxQueueLength: 20).sendDelay, a.sendDelay);
    expect(
      const ErrorReporterOptions(libraryFramePrefixes: <String>{'a', 'b'}),
      const ErrorReporterOptions(libraryFramePrefixes: <String>{'b', 'a'}),
    );
    expect(
      () => ErrorReporter(
        newApp(),
        service: 'notes',
        transport: _ListTransport(<SendResult>[const Delivered()]),
        options: const ErrorReporterOptions(maxEventsPerMinute: 0),
      ),
      throwsArgumentError,
    );
  });

  test(
    'the request URL and referrer go without their query, fragment and user info',
    () {
      fakeAsync((FakeAsync async) {
        final _ListTransport transport = _ListTransport(<SendResult>[
          const Delivered(),
        ]);
        final ErrorReporter reporter = ErrorReporter.forTesting(
          newApp(),
          service: 'notes',
          transport: transport,
          clock: () => DateTime.utc(2026, 11, 29).add(async.elapsed),
        );
        reporter.recordError(
          StateError('x'),
          appStack,
          httpRequest: HttpRequestContext(
            method: 'GET',
            url: Uri.parse(
              'https://user:pass@api.example.com:8443/notes/42?token=secret#frag',
            ),
            referrer: Uri.parse('https://app.example.com/list?session=abc'),
          ),
        );
        async.elapse(const Duration(seconds: 2));
        final HttpRequestContext sent = transport.calls.single.$1.httpRequest!;
        expect(sent.url.toString(), 'https://api.example.com:8443/notes/42');
        expect(sent.referrer.toString(), 'https://app.example.com/list');
        expect(
          HttpRequestContext(url: Uri.parse('/notes/42?x=1')).toString(),
          'HttpRequestContext(- /notes/42, status: -)',
        );
        reporter.close();
        async.flushMicrotasks();
      });
    },
  );

  test(
    'an event made with the public constructor has no fingerprint, and equal events are equal',
    () {
      final ErrorEvent a = ErrorEvent(
        eventTime: DateTime.utc(2026),
        message: 'm',
      );
      expect(a, ErrorEvent(eventTime: DateTime.utc(2026), message: 'm'));
      expect(a.withoutTrace(), a);
    },
  );
}
