// The localStorage store: no item is a first run; an item that is not a state is not (decided 2026-12-25).
@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:test/test.dart';

import 'fakes.dart';

@JS('localStorage')
external _Storage get _localStorage;

extension type _Storage(JSObject _) implements JSObject {
  external String? getItem(String key);
  external void setItem(String key, String value);
  external void removeItem(String key);
}

int _keys = 0;

void main() {
  late String key;
  late Server server;
  late List<ReporterDiagnostic> diagnostics;

  setUp(() {
    key = 'er_unreadable_${_keys++}';
    _localStorage.removeItem(key);
    server = Server();
    diagnostics = <ReporterDiagnostic>[];
  });

  tearDown(() => _localStorage.removeItem(key));

  Future<void> run(
    String error, [
    Future<void> Function(ErrorReporter)? body,
  ]) async {
    final ErrorReporter reporter = ErrorReporter(
      newApp(),
      service: 'notes',
      transport: ErrorReportingTransport.directWithApiKey('some-api-key'),
      store: ErrorReportingStore.localStorage(key: key),
      httpClient: server.client,
      onDiagnostic: diagnostics.add,
    );
    await body?.call(reporter);
    await reporter.recordError(StateError(error), appStack, typeName: 'E');
    await reporter.flush();
    await reporter.close();
  }

  test('a first run, with no item, starts with the default', () async {
    await run('first');
    expect(server.requests, hasLength(1));
    expect(diagnostics, isEmpty);
  });

  test('a saved opt-out is read', () async {
    await run('a', (ErrorReporter r) => r.setCollectionEnabled(false));
    await run('b');
    expect(server.requests, isEmpty);
    expect(_localStorage.getItem(key), contains('"collectionEnabled":false'));
  });

  for (final String text in <String>[
    '{not json',
    '[]',
    '{"version":1,"collectionEnabled":"no","queue":[]}',
  ]) {
    test('an item that is not a state stays as it is: $text', () async {
      _localStorage.setItem(key, text);
      await run('a', (ErrorReporter r) => r.setUser('u'));
      expect(server.requests, isEmpty);
      expect(_localStorage.getItem(key), text);
      expect(
        diagnostics.map((ReporterDiagnostic d) => d.kind),
        <ReporterDiagnosticKind>[ReporterDiagnosticKind.stateNotRead],
      );

      await run('b');
      expect(server.requests, isEmpty);
      expect(_localStorage.getItem(key), text);

      // The way back.
      await run('c', (ErrorReporter r) => r.setCollectionEnabled(true));
      expect(server.requests, hasLength(1));
      await run('d');
      expect(server.requests, hasLength(2));
    });
  }
}
