// ErrorReportingTransport.structuredLog: the JSON line, against the formats Google documents for
//
// * structured logs on standard output, the special fields `severity`, `message`, `time`,
//   `logging.googleapis.com/trace`, `logging.googleapis.com/spanId`, `logging.googleapis.com/trace_sampled` and
//   `logging.googleapis.com/labels`: https://docs.cloud.google.com/logging/docs/structured-logging
// * a log entry that Error Reporting takes as a `ReportedErrorEvent`: the `@type`
//   `type.googleapis.com/google.devtools.clouderrorreporting.v1beta1.ReportedErrorEvent`, with `message`,
//   `serviceContext` (service required), `eventTime` and `context` (`user`, `httpRequest`, `reportLocation`):
//   https://docs.cloud.google.com/error-reporting/docs/formatting-error-messages
//
// and the reporter's queue on this transport. Nothing here uses the network.
@TestOn('vm')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:firebase_error_reporting_dart/io.dart';
import 'package:firebase_error_reporting_dart/src/transport.dart';
import 'package:http/http.dart' as http;
import 'package:test/test.dart';

import 'fakes.dart';

final DateTime _time = DateTime.utc(2026, 11, 29, 10);

const String _message =
    'StateError: Bad state: no element\n'
    '    at NoteRepository.load (package:notes/src/repository.dart:42:7)';

ErrorEvent _event({bool fatal = false, TraceContext? trace}) => ErrorEvent(
  eventTime: _time,
  message: _message,
  fingerprint: 'k',
  reportLocation: const SourceLocation(
    filePath: 'package:notes/src/repository.dart',
    lineNumber: 42,
    functionName: 'NoteRepository.load',
  ),
  user: 'user-7f3a',
  httpRequest: const HttpRequestContext(
    method: 'GET',
    url: '/notes/42',
    responseStatusCode: 500,
  ),
  fatal: fatal,
  trace: trace,
);

final TraceContext _trace = TraceContext(
  traceId: '4bf92f3577b34da6a3ce929d0e0e4736',
  spanId: '00f067aa0ba902b7',
  sampled: true,
);

/// What the transport writes for [event] with the app's [projectId].
Future<String> _written(
  ErrorEvent event, {
  String? projectId = 'demo-test',
  Map<String, String> labels = const <String, String>{},
  String version = '1.4.0',
}) async {
  final StringBuffer out = StringBuffer();
  final ErrorReportingTransport transport =
      ErrorReportingTransport.structuredLog(sink: out, labels: labels);
  final SendResult result = await transport.send(
    http.Client(),
    newApp(projectId: projectId),
    event.toReportJson(service: 'notes-api', version: version),
    event: event,
  );
  expect(result, isA<Delivered>());
  return out.toString();
}

void main() {
  group('the line', () {
    test('golden: every field', () async {
      expect(
        await _written(
          _event(trace: _trace),
          labels: const <String, String>{'env': 'prod'},
        ),
        '${r'{"severity":"ERROR",'
            r'"message":"StateError: Bad state: no element\n    at NoteRepository.load (package:notes/src/repository.dart:42:7)",'
            r'"@type":"type.googleapis.com/google.devtools.clouderrorreporting.v1beta1.ReportedErrorEvent",'
            r'"eventTime":"2026-11-29T10:00:00.000Z",'
            r'"serviceContext":{"service":"notes-api","version":"1.4.0"},'
            r'"context":{"user":"user-7f3a","httpRequest":{"method":"GET","url":"/notes/42","responseStatusCode":500},'
            r'"reportLocation":{"filePath":"package:notes/src/repository.dart","lineNumber":42,"functionName":"NoteRepository.load"}},'
            r'"time":"2026-11-29T10:00:00.000Z",'
            r'"logging.googleapis.com/trace":"projects/demo-test/traces/4bf92f3577b34da6a3ce929d0e0e4736",'
            r'"logging.googleapis.com/spanId":"00f067aa0ba902b7",'
            r'"logging.googleapis.com/trace_sampled":true,'
            r'"logging.googleapis.com/labels":{"env":"prod"}}'}\n',
      );
    });

    test('golden: the fewest fields', () async {
      final ErrorEvent event = ErrorEvent(
        eventTime: _time,
        message: 'StateError: Bad state: no element',
        fingerprint: 'k',
      );
      final StringBuffer out = StringBuffer();
      await ErrorReportingTransport.structuredLog(sink: out).send(
        http.Client(),
        newApp(),
        event.toReportJson(service: 'notes-api'),
        event: event,
      );
      expect(
        out.toString(),
        '${r'{"severity":"ERROR",'
            r'"message":"StateError: Bad state: no element",'
            r'"@type":"type.googleapis.com/google.devtools.clouderrorreporting.v1beta1.ReportedErrorEvent",'
            r'"eventTime":"2026-11-29T10:00:00.000Z",'
            r'"serviceContext":{"service":"notes-api"},'
            r'"time":"2026-11-29T10:00:00.000Z"}'}\n',
      );
    });

    test('a fatal error is CRITICAL', () async {
      final Map<String, Object?> line =
          jsonDecode(await _written(_event(fatal: true)))
              as Map<String, Object?>;
      expect(line['severity'], 'CRITICAL');
      expect(
        (jsonDecode(await _written(_event()))
            as Map<String, Object?>)['severity'],
        'ERROR',
      );
    });

    test('a message with line breaks stays one line', () async {
      final String text = await _written(_event());
      expect(text.indexOf('\n'), text.length - 1);
      expect((jsonDecode(text) as Map<String, Object?>)['message'], _message);
    });

    test('without a trace, or without a projectId, no trace fields', () async {
      final Map<String, Object?> noTrace =
          jsonDecode(await _written(_event())) as Map<String, Object?>;
      expect(
        noTrace.keys.where(
          (String k) => k.startsWith('logging.googleapis.com/'),
        ),
        isEmpty,
      );
      final Map<String, Object?> noProject =
          jsonDecode(await _written(_event(trace: _trace), projectId: null))
              as Map<String, Object?>;
      expect(
        noProject.keys.where(
          (String k) => k.contains('trace') || k.contains('span'),
        ),
        isEmpty,
      );
    });

    test(
      'a trace without a span or sampling has only the trace field',
      () async {
        final Map<String, Object?> line =
            jsonDecode(
                  await _written(
                    _event(
                      trace: TraceContext(
                        traceId: '4BF92F3577B34DA6A3CE929D0E0E4736',
                      ),
                    ),
                  ),
                )
                as Map<String, Object?>;
        expect(
          line['logging.googleapis.com/trace'],
          'projects/demo-test/traces/4bf92f3577b34da6a3ce929d0e0e4736',
        );
        expect(line.containsKey('logging.googleapis.com/spanId'), isFalse);
        expect(
          line.containsKey('logging.googleapis.com/trace_sampled'),
          isFalse,
        );
      },
    );

    test(
      'stdout and stderr are never flushed, so the program\'s own writes keep working',
      () async {
        // While a flush of stdout is pending, the program's own stdout.writeln throws "StreamSink is bound to a
        // stream"; their writes are synchronous, so there is nothing to wait for.
        final _FakeStdout out = _FakeStdout();
        final SendResult result =
            await ErrorReportingTransport.structuredLog(sink: out).send(
              http.Client(),
              newApp(),
              _event().toReportJson(service: 'notes-api'),
              event: _event(),
            );
        expect(result, isA<Delivered>());
        expect(out.lines, hasLength(1));
        expect(out.flushes, 0);
      },
    );

    test(
      'traceProjectId names the trace when the program runs in another project',
      () async {
        final StringBuffer out = StringBuffer();
        final ErrorEvent event = _event(trace: _trace);
        await ErrorReportingTransport.structuredLog(
          sink: out,
          traceProjectId: 'run-project',
        ).send(
          http.Client(),
          newApp(projectId: null),
          event.toReportJson(service: 'notes-api'),
          event: event,
        );
        expect(
          (jsonDecode(out.toString())
              as Map<String, Object?>)['logging.googleapis.com/trace'],
          'projects/run-project/traces/4bf92f3577b34da6a3ce929d0e0e4736',
        );
        expect(
          () => ErrorReportingTransport.structuredLog(
            traceProjectId: 'Not a project',
          ),
          throwsArgumentError,
        );
      },
    );

    test(
      'an IOSink is flushed after the line, and a failed flush is retried, not delivered',
      () async {
        final _Consumer consumer = _Consumer();
        final IOSink sink = IOSink(consumer);
        final SendResult ok =
            await ErrorReportingTransport.structuredLog(sink: sink).send(
              http.Client(),
              newApp(),
              _event().toReportJson(service: 'notes-api'),
              event: _event(),
            );
        expect(ok, isA<Delivered>());
        expect(utf8.decode(consumer.bytes), endsWith('}\n'));
        expect(consumer.streams, 1);

        final IOSink broken = IOSink(_Consumer(fail: true));
        final SendResult failed =
            await ErrorReportingTransport.structuredLog(sink: broken).send(
              http.Client(),
              newApp(),
              _event().toReportJson(service: 'notes-api'),
              event: _event(),
            );
        expect(failed, isA<RetryLater>());
        unawaited(broken.done.catchError((Object _) {}));
      },
    );

    test(
      'a report on stderr does not break the program\'s own writes to it',
      () async {
        // While a flush of stdout or stderr is pending, a write to it throws "StreamSink is bound to a stream".
        final ErrorReporter reporter = ErrorReporter(
          newApp(),
          service: 'notes-api',
          transport: ErrorReportingTransport.structuredLog(sink: stderr),
        );
        final Future<void> recorded = reporter.recordError(
          StateError('raced'),
          StackTrace.current,
        );
        // Write at every turn of the microtask queue until the report is out, so a write lands while a flush
        // would be pending.
        bool done = false;
        unawaited(recorded.whenComplete(() => done = true));
        for (int i = 0; !done && i < 10000; i++) {
          stderr.write(
            i % 100 == 0 ? 'the program writes its own line $i\n' : '',
          );
          await Future<void>.microtask(() {});
        }
        await recorded;
        await reporter.close();
      },
    );

    test('labels are copied, not kept by reference', () async {
      final Map<String, String> labels = <String, String>{'env': 'prod'};
      final StructuredLogTransport transport =
          ErrorReportingTransport.structuredLog(
                sink: StringBuffer(),
                labels: labels,
              )
              as StructuredLogTransport;
      labels['env'] = 'changed';
      expect(transport.labels, <String, String>{'env': 'prod'});
      expect(() => transport.labels['x'] = 'y', throwsUnsupportedError);
    });

    test('a sink that throws is a failure to retry, not a delivery', () async {
      final SendResult result =
          await ErrorReportingTransport.structuredLog(
            sink: _ThrowingSink(),
          ).send(
            http.Client(),
            newApp(),
            _event().toReportJson(service: 'notes-api'),
            event: _event(),
          );
      expect(result, isA<RetryLater>());
    });
  });

  group('TraceContext', () {
    test(
      'X-Cloud-Trace-Context: the decimal span id becomes 16 hex digits',
      () {
        final TraceContext trace = TraceContext.tryParseCloudTraceContext(
          '105445aa7843bc8bf206b12000100000/1;o=1',
        )!;
        expect(trace.traceId, '105445aa7843bc8bf206b12000100000');
        expect(trace.spanId, '0000000000000001');
        expect(trace.sampled, isTrue);
        expect(
          TraceContext.tryParseCloudTraceContext(
            '105445aa7843bc8bf206b12000100000/18446744073709551615;o=0',
          )!.spanId,
          'ffffffffffffffff',
        );
        final TraceContext bare = TraceContext.tryParseCloudTraceContext(
          '105445aa7843bc8bf206b12000100000',
        )!;
        expect(bare.spanId, isNull);
        expect(bare.sampled, isNull);
      },
    );

    test('a bad span id or options keep the trace and drop only that part', () {
      for (final String header in <String>[
        '105445aa7843bc8bf206b12000100000/0;o=1',
        '105445aa7843bc8bf206b12000100000/18446744073709551616;o=1',
        '105445aa7843bc8bf206b12000100000/123456789012345678901;o=1',
        '105445aa7843bc8bf206b12000100000/abc;o=1',
      ]) {
        final TraceContext trace = TraceContext.tryParseCloudTraceContext(
          header,
        )!;
        expect(
          trace.traceId,
          '105445aa7843bc8bf206b12000100000',
          reason: header,
        );
        expect(trace.spanId, isNull, reason: header);
        expect(trace.sampled, isTrue, reason: header);
      }
      final TraceContext other = TraceContext.tryParseCloudTraceContext(
        '105445aa7843bc8bf206b12000100000/7;o=3',
      )!;
      expect(other.spanId, '0000000000000007');
      expect(other.sampled, isNull);
      expect(
        TraceContext.tryParseCloudTraceContext(
          '105445aa7843bc8bf206b12000100000/7;o=0',
        )!.sampled,
        isFalse,
      );
    });

    test('traceparent', () {
      final TraceContext trace = TraceContext.tryParseTraceparent(
        '00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01',
      )!;
      expect(trace, _trace);
      expect(
        TraceContext.tryParseTraceparent(
          '00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-00',
        )!.sampled,
        isFalse,
      );
    });

    test('anything else is null, and the constructor refuses it', () {
      for (final String? header in <String?>[
        null,
        '',
        'not a trace',
        '105445aa7843bc8bf206b1200010000/1;o=1', // 31 digits
        '00000000000000000000000000000000/1', // all zero
        '105445aa7843bc8bf206b12000100000/1;o=1\n{"severity":"DEBUG"}',
      ]) {
        expect(
          TraceContext.tryParseCloudTraceContext(header),
          isNull,
          reason: header,
        );
      }
      for (final String? header in <String?>[
        null,
        'ff-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01',
        '00-00000000000000000000000000000000-00f067aa0ba902b7-01',
        '00-4bf92f3577b34da6a3ce929d0e0e4736-0000000000000000-01',
        '00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7',
      ]) {
        expect(
          TraceContext.tryParseTraceparent(header),
          isNull,
          reason: header,
        );
      }
      expect(() => TraceContext(traceId: 'x'), throwsArgumentError);
      expect(
        () => TraceContext(
          traceId: '4bf92f3577b34da6a3ce929d0e0e4736',
          spanId: '"}',
        ),
        throwsArgumentError,
      );
    });

    test(
      'the store keeps it; a broken stored value is dropped, not the event',
      () {
        final ErrorEvent event = _event(trace: _trace);
        expect(ErrorEvent.fromStoreJson(event.toStoreJson()), event);
        final Map<String, Object?> json = event.toStoreJson()
          ..['trace'] = <String, Object?>{'traceId': 'bad'};
        expect(ErrorEvent.fromStoreJson(json).trace, isNull);
        expect(event.copyWith(clearTrace: true).trace, isNull);
      },
    );
  });

  group('the reporter on this transport', () {
    test('writes an error at once, without the send delay, with its trace', () {
      fakeAsync((FakeAsync async) {
        final StringBuffer out = StringBuffer();
        final ErrorReporter reporter = ErrorReporter(
          newApp(),
          service: 'notes-api',
          version: '1.4.0',
          transport: ErrorReportingTransport.structuredLog(sink: out),
          clock: () => _time.add(async.elapsed),
        );
        reporter.recordError(
          StateError('no element'),
          StackTrace.current,
          trace: _trace,
        );
        async.flushMicrotasks();
        async.elapse(Duration.zero);
        final List<String> lines = const LineSplitter().convert(out.toString());
        expect(lines, hasLength(1));
        final Map<String, Object?> line =
            jsonDecode(lines.single) as Map<String, Object?>;
        expect(line['severity'], 'ERROR');
        expect(
          line['message'],
          startsWith('StateError: Bad state: no element'),
        );
        expect(line['serviceContext'], <String, Object?>{
          'service': 'notes-api',
          'version': '1.4.0',
        });
        expect(
          line['logging.googleapis.com/trace'],
          'projects/demo-test/traces/4bf92f3577b34da6a3ce929d0e0e4736',
        );
        expect(reporter.pendingCount, 0);
        reporter.recordError(
          StateError('boom'),
          StackTrace.current,
          fatal: true,
        );
        async.flushMicrotasks();
        async.elapse(Duration.zero);
        expect(
          (jsonDecode(const LineSplitter().convert(out.toString()).last)
              as Map<String, Object?>)['severity'],
          'CRITICAL',
        );
        reporter.close();
        async.flushMicrotasks();
      });
    });

    test(
      'recordError completes only once the line is written, fatal or not',
      () async {
        final StringBuffer out = StringBuffer();
        final ErrorReporter reporter = ErrorReporter(
          newApp(),
          service: 'notes-api',
          transport: ErrorReportingTransport.structuredLog(sink: out),
        );
        await reporter.recordError(
          StateError('fatal'),
          StackTrace.current,
          fatal: true,
        );
        // A program may call exit(1) now: the line is out.
        expect(const LineSplitter().convert(out.toString()), hasLength(1));
        expect(out.toString(), contains('"severity":"CRITICAL"'));
        await reporter.recordError(StateError('not fatal'), StackTrace.current);
        expect(const LineSplitter().convert(out.toString()), hasLength(2));
        expect(reporter.pendingCount, 0);
        await reporter.close();
      },
    );

    test(
      'a queue saved by a run that crashed is written on start, in order',
      () {
        fakeAsync((FakeAsync async) {
          final ErrorReportingStore store = ErrorReportingStore.memory();
          store.save(
            ErrorReportingState(
              queue: <ErrorEvent>[
                ErrorEvent(
                  eventTime: _time,
                  message: 'first',
                  fingerprint: 'a',
                ),
                ErrorEvent(
                  eventTime: _time.add(const Duration(seconds: 1)),
                  message: 'second',
                  fingerprint: 'b',
                  fatal: true,
                ),
              ],
            ),
          );
          async.flushMicrotasks();
          final StringBuffer out = StringBuffer();
          final ErrorReporter reporter = ErrorReporter(
            newApp(),
            service: 'notes-api',
            transport: ErrorReportingTransport.structuredLog(sink: out),
            store: store,
            clock: () =>
                _time.add(const Duration(minutes: 5)).add(async.elapsed),
          );
          async.flushMicrotasks();
          async.elapse(Duration.zero);
          final List<Map<String, Object?>> lines = <Map<String, Object?>>[
            for (final String l in const LineSplitter().convert(out.toString()))
              jsonDecode(l) as Map<String, Object?>,
          ];
          expect(
            <Object?>[for (final l in lines) l['message']],
            <String>['first', 'second'],
          );
          // Each keeps the time it was recorded at, not the time of the restart.
          expect(lines.first['time'], '2026-11-29T10:00:00.000Z');
          expect(lines.last['severity'], 'CRITICAL');
          expect(reporter.pendingCount, 0);
          reporter.close();
          async.flushMicrotasks();
        });
      },
    );

    test('a queue left in a file is written by the next process', () async {
      final Directory directory = await Directory.systemTemp.createTemp(
        'structured_log_test',
      );
      addTearDown(() => directory.delete(recursive: true));
      // The run that crashed: its transport never delivers, so the events stay in the file.
      final ErrorReporter crashed = ErrorReporter(
        newApp(),
        service: 'notes-api',
        transport: ErrorReportingTransport.structuredLog(sink: _ThrowingSink()),
        store: FileErrorReportingStore(directory),
        onDiagnostic: (_) {},
      );
      await crashed.recordError(StateError('one'), StackTrace.current);
      await crashed.recordError(FormatException('two'), StackTrace.current);
      await crashed.ready;
      expect(crashed.pendingCount, 2);
      // Nothing closes it: like a process that ended, it leaves its file behind.

      final StringBuffer out = StringBuffer();
      final ErrorReporter next = ErrorReporter(
        newApp(),
        service: 'notes-api',
        transport: ErrorReportingTransport.structuredLog(sink: out),
        store: FileErrorReportingStore(directory),
      );
      await next.flush();
      final List<String> messages = <String>[
        for (final String l in const LineSplitter().convert(out.toString()))
          (jsonDecode(l) as Map<String, Object?>)['message']! as String,
      ];
      expect(messages, hasLength(2));
      expect(messages[0], startsWith('StateError: Bad state: one'));
      expect(messages[1], startsWith('FormatException: two'));
      await next.close();
    });

    test(
      'a failed write is retried with the backoff, and the event is kept',
      () {
        fakeAsync((FakeAsync async) {
          final _FlakySink sink = _FlakySink(failures: 1);
          final List<String> logs = <String>[];
          final ErrorReporter reporter = ErrorReporter(
            newApp(),
            service: 'notes-api',
            transport: ErrorReportingTransport.structuredLog(sink: sink),
            clock: () => _time.add(async.elapsed),
            onDiagnostic: logs.add,
          );
          reporter.recordError(StateError('no element'), StackTrace.current);
          async.flushMicrotasks();
          async.elapse(Duration.zero);
          expect(sink.lines, isEmpty);
          expect(reporter.pendingCount, 1);
          expect(logs.last, contains('writing the log line failed'));
          async.elapse(const Duration(minutes: 2));
          expect(sink.lines, hasLength(1));
          expect(reporter.pendingCount, 0);
          reporter.close();
          async.flushMicrotasks();
        });
      },
    );
  });
}

/// A sink whose writes fail, like a closed standard output.
final class _ThrowingSink implements StringSink {
  @override
  void write(Object? object) => throw StateError('closed');

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      throw StateError('closed');

  @override
  void writeCharCode(int charCode) => throw StateError('closed');

  @override
  void writeln([Object? object = '']) => throw StateError('closed');
}

/// A sink whose first [failures] lines fail.
final class _FlakySink implements StringSink {
  _FlakySink({required this.failures});

  int failures;
  final List<String> lines = <String>[];

  @override
  void write(Object? object) => writeln(object);

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      writeln(objects.join(separator));

  @override
  void writeCharCode(int charCode) => writeln(String.fromCharCode(charCode));

  @override
  void writeln([Object? object = '']) {
    if (failures > 0) {
      failures--;
      throw StateError('busy');
    }
    lines.add('$object');
  }
}

/// A consumer for an [IOSink]: keeps the bytes, counts the streams it was given, or fails them.
final class _Consumer implements StreamConsumer<List<int>> {
  _Consumer({this.fail = false});

  final bool fail;
  final List<int> bytes = <int>[];
  int streams = 0;

  @override
  Future<void> addStream(Stream<List<int>> stream) async {
    streams++;
    await for (final List<int> chunk in stream) {
      if (fail) {
        throw const FileSystemException('Broken pipe');
      }
      bytes.addAll(chunk);
    }
  }

  @override
  Future<void> close() async {}
}

/// A [Stdout] that keeps its lines and counts flushes.
final class _FakeStdout implements Stdout {
  final List<String> lines = <String>[];
  int flushes = 0;

  @override
  void writeln([Object? object = '']) => lines.add('$object');

  @override
  Future<void> flush() async {
    flushes++;
  }

  @override
  Object? noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
