// The file store: a file that is not there is a first run; one that is there and cannot be read is not
// (decided 2026-12-25).
@TestOn('vm')
library;

import 'dart:io';

import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:firebase_error_reporting_dart/io.dart';
import 'package:test/test.dart';

import 'fakes.dart';

void main() {
  late Directory root;
  late Directory directory;
  late Server server;
  late List<ReporterDiagnostic> diagnostics;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('er_unreadable_');
    directory = Directory('${root.path}/store')..createSync();
    server = Server();
    diagnostics = <ReporterDiagnostic>[];
  });

  tearDown(() async {
    if (!Platform.isWindows) {
      await Process.run('chmod', <String>['-R', 'u+rwx', root.path]);
    }
    await root.delete(recursive: true);
  });

  File file() => File('${directory.path}/firebase_error_reporting.json');

  ErrorReporter create() => ErrorReporter(
    newApp(),
    service: 'notes',
    transport: ErrorReportingTransport.directWithApiKey('some-api-key'),
    store: FileErrorReportingStore(directory),
    httpClient: server.client,
    onDiagnostic: diagnostics.add,
  );

  Future<void> run(
    String error, [
    Future<void> Function(ErrorReporter)? body,
  ]) async {
    final ErrorReporter reporter = create();
    await body?.call(reporter);
    await reporter.recordError(StateError(error), appStack);
    await reporter.flush();
    await reporter.close();
  }

  Future<void> optOut() async {
    final ErrorReporter reporter = create();
    await reporter.setCollectionEnabled(false);
    await reporter.close();
    expect(file().readAsStringSync(), contains('"collectionEnabled":false'));
  }

  /// Whether this user is refused what the permissions refuse (root is not).
  bool refused(void Function() read) {
    try {
      read();
      return false;
    } on FileSystemException {
      return true;
    }
  }

  test('a first run, with no file, starts with the default', () async {
    expect(
      await FileErrorReportingStore(directory).load(),
      ErrorReportingState.empty,
    );
    await run('first');
    expect(server.requests, hasLength(1));
    expect(diagnostics, isEmpty);
  });

  test('a file that cannot be opened is not a first run', () async {
    await optOut();
    final String saved = file().readAsStringSync();
    await Process.run('chmod', <String>['000', file().path]);
    if (!refused(() => file().readAsStringSync())) {
      markTestSkipped('this user reads files without permission');
      return;
    }
    await expectLater(
      FileErrorReportingStore(directory).load(),
      throwsA(isA<FileSystemException>()),
    );
    await run('a');
    expect(server.requests, isEmpty);
    expect(
      diagnostics.map((ReporterDiagnostic d) => d.kind),
      <ReporterDiagnosticKind>[ReporterDiagnosticKind.stateNotRead],
    );

    // The next run, when the file can be read again: the opt-out holds.
    await Process.run('chmod', <String>['600', file().path]);
    expect(file().readAsStringSync(), saved);
    await run('b');
    expect(server.requests, isEmpty);
  }, testOn: '!windows');

  test('a directory that cannot be searched is not a first run', () async {
    // Here `File.existsSync` answers false for a file that is there.
    await optOut();
    final String saved = file().readAsStringSync();
    await Process.run('chmod', <String>['000', directory.path]);
    if (!refused(() => directory.listSync())) {
      markTestSkipped('this user reads directories without permission');
      return;
    }
    expect(file().existsSync(), isFalse);
    await expectLater(
      FileErrorReportingStore(directory).load(),
      throwsA(isA<FileSystemException>()),
    );
    await run('a');
    expect(server.requests, isEmpty);
    expect(
      diagnostics.map((ReporterDiagnostic d) => d.kind),
      <ReporterDiagnosticKind>[ReporterDiagnosticKind.stateNotRead],
    );

    await Process.run('chmod', <String>['700', directory.path]);
    expect(file().readAsStringSync(), saved);
    await run('b');
    expect(server.requests, isEmpty);
  }, testOn: '!windows');

  for (final String text in <String>[
    '{not json',
    '[]',
    '{"version":1,"collectionEnabled":"no","queue":[]}',
  ]) {
    test('a file that is not a state stays as it is: $text', () async {
      file().writeAsStringSync(text);
      await run('a', (ErrorReporter r) => r.setUser('u'));
      expect(server.requests, isEmpty);
      expect(file().readAsStringSync(), text);
      expect(diagnostics, hasLength(1));

      await run('b');
      expect(server.requests, isEmpty);
      expect(file().readAsStringSync(), text);

      // The way back.
      await run('c', (ErrorReporter r) => r.setCollectionEnabled(true));
      expect(server.requests, hasLength(1));
      expect(file().readAsStringSync(), contains('"collectionEnabled":true'));
      await run('d');
      expect(server.requests, hasLength(2));
    });
  }

  test(
    'queued events that cannot be decoded do not turn collection off',
    () async {
      file().writeAsStringSync(
        '{"version":1,"collectionEnabled":true,"queue":[{"eventTime":1},7]}',
      );
      await run('a');
      expect(server.requests, hasLength(1));
      expect(diagnostics, isEmpty);
    },
  );
}
