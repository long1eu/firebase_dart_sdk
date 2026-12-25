// The file store and a state file that exists but cannot be read: not a first run (decided 2026-12-25).
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_analytics_dart/io.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

int _apps = 0;

void main() {
  late Directory root;
  late FirebaseApp app;
  late List<String> sent;
  late List<AnalyticsWarning> warnings;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('analytics_unreadable_');
    app = FirebaseApp.withOptions(
      const FirebaseOptions(apiKey: 'k', appId: '1:1:web:a', projectId: 'p'),
      name: 'unreadable-file-${_apps++}',
    );
    sent = <String>[];
    warnings = <AnalyticsWarning>[];
  });

  tearDown(() async {
    if (!Platform.isWindows) {
      await Process.run('chmod', <String>['-R', 'u+rwx', root.path]);
    }
    await root.delete(recursive: true);
  });

  FirebaseAnalytics create() => FirebaseAnalytics(
    app,
    measurementId: 'G-TEST1234',
    transport: AnalyticsTransport.direct(apiSecret: 'secret'),
    store: FileAnalyticsStore(Directory('${root.path}/store')),
    options: const AnalyticsOptions(batchDelay: Duration.zero),
    onWarning: warnings.add,
    httpClient: MockClient((http.Request request) async {
      final Map<String, Object?> body =
          jsonDecode(request.body) as Map<String, Object?>;
      for (final Object? event in body['events']! as List<Object?>) {
        sent.add((event! as Map<String, Object?>)['name']! as String);
      }
      return http.Response('', 204);
    }),
  );

  File stateFile() => Directory('${root.path}/store')
      .listSync()
      .whereType<File>()
      .singleWhere((File f) => f.readAsStringSync().contains('"v":1'));

  test('a first run, with no directory yet, collects', () async {
    final FirebaseAnalytics analytics = create();
    await analytics.logEvent(name: 'first');
    await analytics.flush();
    await analytics.close();
    expect(sent, <String>['first']);
    expect(warnings, isEmpty);
  });

  for (final String call in <String>['setConsent(adUserData)', 'reset']) {
    test(
      'a state file that cannot be opened is not a first run: $call',
      () async {
        final FirebaseAnalytics first = create();
        await first.setAnalyticsCollectionEnabled(false);
        await first.close();
        final File file = stateFile();
        final String stored = file.readAsStringSync();
        await Process.run('chmod', <String>['000', file.path]);
        try {
          file.readAsStringSync();
          markTestSkipped('this user reads files without permission');
          return;
        } on FileSystemException {
          // As it must be.
        }

        final FirebaseAnalytics second = create();
        if (call == 'reset') {
          await second.resetAnalyticsData();
        } else {
          await second.setConsent(adUserData: ConsentStatus.denied);
        }
        await second.logEvent(name: 'a');
        await second.flush();
        await second.close();
        expect(sent, isEmpty);
        expect(
          warnings.whereType<StoreReadFailed>().map(
            (StoreReadFailed w) => w.item,
          ),
          contains(StoredItem.state),
        );

        // The next run, when the file can be read again: the opt-out holds.
        await Process.run('chmod', <String>['600', file.path]);
        if (call == 'reset') {
          expect(
            (jsonDecode(file.readAsStringSync())
                as Map<String, Object?>)['collectionEnabled'],
            false,
          );
        } else {
          expect(file.readAsStringSync(), stored);
        }
        final FirebaseAnalytics third = create();
        await third.logEvent(name: 'b');
        await third.flush();
        await third.close();
        expect(sent, isEmpty);
      },
      testOn: '!windows',
    );
  }
}
