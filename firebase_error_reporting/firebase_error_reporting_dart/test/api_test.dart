// The shape of the public API: a transport a program writes itself, the options value, the typed diagnostics and
// the URLs sent without their secrets.

import 'dart:convert';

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
        final ErrorReporter reporter = ErrorReporter.test(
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
      final ErrorReporter reporter = ErrorReporter.test(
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

  Map<String, Object?> sentRequest(_ListTransport transport) {
    final (ErrorEvent event, TransportContext context) = transport.calls.last;
    final Map<String, Object?> body = context.reportedErrorEvent(event);
    return (body['context']! as Map<String, Object?>)['httpRequest']!
        as Map<String, Object?>;
  }

  test(
    'the request URL and referrer go without their query, fragment and user info',
    () {
      fakeAsync((FakeAsync async) {
        final _ListTransport transport = _ListTransport(<SendResult>[
          const Delivered(),
        ]);
        final ErrorReporter reporter = ErrorReporter.test(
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
        final Map<String, Object?> request = sentRequest(transport);
        expect(request['url'], 'https://api.example.com:8443/notes/42');
        expect(request['referrer'], 'https://app.example.com/list');
        expect(
          HttpRequestContext(url: Uri.parse('/notes/42?x=1')).toString(),
          'HttpRequestContext(- /notes/42, status: -)',
        );
        reporter.close();
        async.flushMicrotasks();
      });
    },
  );

  test('a beforeSend that puts a query back still sends none', () {
    fakeAsync((FakeAsync async) {
      final _ListTransport transport = _ListTransport(<SendResult>[
        const Delivered(),
      ]);
      final ErrorReporter reporter = ErrorReporter.test(
        newApp(),
        service: 'notes',
        transport: transport,
        clock: () => DateTime.utc(2026, 11, 29).add(async.elapsed),
        beforeSend: (ErrorEvent event) => event.copyWith(
          httpRequest: HttpRequestContext(
            url: Uri.parse('https://api.example.com/x?token=leaked#f'),
          ),
        ),
      );
      reporter.recordError(StateError('x'), appStack);
      async.elapse(const Duration(seconds: 2));
      expect(sentRequest(transport)['url'], 'https://api.example.com/x');
      reporter.close();
      async.flushMicrotasks();
    });
  });

  test('an event stored by an older version sends no query either', () {
    fakeAsync((FakeAsync async) {
      // A queue written before B2: the URL as a string with its query, and a fingerprint.
      final ErrorReportingStore store = ErrorReportingStore.memory();
      store.save(
        ErrorReportingState.fromJson(const <String, Object?>{
          'version': 1,
          'queue': <Object?>[
            <String, Object?>{
              'eventTime': '2026-11-29T10:00:00.000Z',
              'message': 'StateError: Bad state: old',
              'fingerprint': 'StateError|old|x',
              'httpRequest': <String, Object?>{
                'method': 'GET',
                'url': 'https://u:p@api.example.com/old?token=secret',
              },
            },
          ],
        }),
      );
      async.flushMicrotasks();
      final _ListTransport transport = _ListTransport(<SendResult>[
        const Delivered(),
      ]);
      final ErrorReporter reporter = ErrorReporter.test(
        newApp(),
        service: 'notes',
        transport: transport,
        store: store,
        clock: () => DateTime.utc(2026, 11, 29, 10, 5).add(async.elapsed),
      );
      async.flushMicrotasks();
      async.elapse(Duration.zero);
      expect(sentRequest(transport)['url'], 'https://api.example.com/old');
      reporter.close();
      async.flushMicrotasks();
    });
  });

  test(
    'the store never holds a query, fragment or user info, whatever set the URL',
    () {
      fakeAsync((FakeAsync async) {
        final ErrorReportingStore store = ErrorReportingStore.memory();
        final ErrorReporter reporter = ErrorReporter.test(
          newApp(),
          service: 'notes',
          // Never delivers, so the events stay in the store.
          transport: _ListTransport(<SendResult>[const RetryLater('down')]),
          store: store,
          clock: () => DateTime.utc(2026, 11, 29).add(async.elapsed),
          onDiagnostic: (_) {},
          beforeSend: (ErrorEvent event) => event.message.contains('put back')
              ? event.copyWith(
                  httpRequest: HttpRequestContext(
                    url: Uri.parse('https://api.example.com/b?token=back#t'),
                  ),
                )
              : event,
        );
        reporter.recordError(
          StateError('recorded'),
          appStack,
          httpRequest: HttpRequestContext(
            url: Uri.parse(
              'https://u:p@api.example.com/a?token=secret#access_token=x',
            ),
            referrer: Uri.parse('https://app.example.com/r?session=s'),
          ),
        );
        reporter.recordError(StateError('put back'), appStack);
        async.flushMicrotasks();
        ErrorReportingState? saved;
        store.load().then((ErrorReportingState s) => saved = s);
        async.flushMicrotasks();
        final String json = jsonEncode(saved!.toJson());
        expect(saved!.queue, hasLength(2));
        for (final String secret in <String>[
          'token',
          'secret',
          'access_token',
          'session',
          'u:p@',
          '#',
        ]) {
          expect(json, isNot(contains(secret)), reason: secret);
        }
        // What beforeSend saw was already stripped.
        expect(
          saved!.queue.first.httpRequest!.url.toString(),
          'https://api.example.com/a',
        );
        reporter.close();
        async.flushMicrotasks();
      });
    },
  );

  test('a URL longer than 2,048 characters once stripped is left out', () {
    final ErrorEvent event = ErrorEvent(
      eventTime: DateTime.utc(2026),
      message: 'm',
      httpRequest: HttpRequestContext(
        method: 'GET',
        url: Uri.parse('https://api.example.com/${'a' * 3000}'),
      ),
    );
    final Map<String, Object?> body = TransportContext(
      app: newApp(),
      client: Server().client,
      service: 'notes',
    ).reportedErrorEvent(event);
    final Map<String, Object?> request =
        (body['context']! as Map<String, Object?>)['httpRequest']!
            as Map<String, Object?>;
    expect(request.containsKey('url'), isFalse);
    expect(request['method'], 'GET');
  });

  test('the results are values', () {
    expect(const RetryLater('busy'), const RetryLater('busy'));
    expect(
      const RetryLater('busy', after: Duration(seconds: 3)),
      isNot(const RetryLater('busy')),
    );
    expect(const Dropped(400, 'x'), const Dropped(400, 'x'));
    expect(const Dropped(400, 'x').toString(), 'Dropped(HTTP 400)');
    expect(
      HttpRequestContext(method: 'GET').copyWith(responseStatusCode: 500),
      HttpRequestContext(method: 'GET', responseStatusCode: 500),
    );
    expect(
      HttpRequestContext(method: 'GET', remoteIp: '10.0.0.1').withoutRemoteIp(),
      HttpRequestContext(method: 'GET'),
    );
  });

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
