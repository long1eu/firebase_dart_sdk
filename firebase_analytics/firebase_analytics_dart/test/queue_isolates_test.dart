// Two isolates on one store directory are not kept apart: they write over each other's queue and state, and
// one can undo the other's reset. What still holds is that an event goes only under the client id it was
// logged under.

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_analytics_dart/io.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

int _n = 0;

FirebaseAnalytics _make(
  String name,
  Directory directory,
  Future<http.Response> Function(http.Request) answer,
) => FirebaseAnalytics.test(
  FirebaseApp.withOptions(
    const FirebaseOptions(apiKey: 'k', appId: '1:1:web:a', projectId: 'p'),
    name: name,
  ),
  measurementId: 'G-TEST1234',
  transport: AnalyticsTransport.relay(Uri.parse('https://r.example/c')),
  store: FileAnalyticsStore(directory),
  onWarning: (AnalyticsWarning _) {},
  options: const AnalyticsOptions(batchDelay: Duration(hours: 1)),
  httpClient: MockClient(answer),
);

/// The other isolate: (directory, app name, port, ms before it exits, whether it writes after the wait).
Future<void> _other((String, String, SendPort, int, bool) message) async {
  final FirebaseAnalytics b = _make(
    message.$2,
    Directory(message.$1),
    (_) async => http.Response('', 503),
  );
  await b.logEvent(name: 'pre_reset_of_b');
  message.$3.send('logged');
  await Future<void>.delayed(Duration(milliseconds: message.$4));
  if (message.$5) {
    // After the reset of the main isolate: writes B's old state back, and a late event.
    await b.logEvent(name: 'late_of_b');
    await b.setUserId(id: 'b-user');
    await Future<void>.delayed(const Duration(milliseconds: 1300));
  }
  Isolate.exit();
}

void main() {
  late Directory dir;

  setUp(() => dir = Directory.systemTemp.createTempSync('analytics_isolates_'));
  tearDown(() => dir.deleteSync(recursive: true));

  String disk() => dir
      .listSync(recursive: true)
      .whereType<File>()
      .where((File f) => f.path.endsWith('.json'))
      .map((File f) => f.readAsStringSync())
      .join('\n');

  // The other isolate exits before the main one's reset is saved, or after it; with and without writes of
  // its own after the reset.
  for (final int exitAfter in <int>[300, 900, 1800]) {
    for (final bool late in <bool>[false, true]) {
      for (final bool mainLogsAfter in <bool>[false, true]) {
        test('a reset in one isolate, the other exits after $exitAfter ms'
            '${late ? ' and writes after the reset' : ''}'
            '${mainLogsAfter ? '; the first logs after its reset' : ''}: no '
            'event goes under an id it was not logged under', () async {
          final String name = 'iso-${_n++}';
          int status = 503;
          final List<String> sent = <String>[];
          Future<http.Response> answer(http.Request request) async {
            if (status == 204) {
              sent.add(request.body);
            }
            return http.Response('', status);
          }

          final FirebaseAnalytics a = _make(name, dir, answer);
          await a.logEvent(name: 'pre_reset_of_a');
          final String oldId = (await a.appInstanceId)!;
          final ReceivePort port = ReceivePort();
          final ReceivePort done = ReceivePort();
          await Isolate.spawn(_other, (
            dir.path,
            name,
            port.sendPort,
            exitAfter,
            late,
          ), onExit: done.sendPort);
          await port.first;
          await a.resetAnalyticsData();
          final String newId = (await a.appInstanceId)!;
          expect(newId, isNot(oldId));
          if (mainLogsAfter) {
            await a.logEvent(name: 'post_reset_of_a');
          }
          await done.first;
          await a.close();
          await a.app.delete();

          // The next run sends what is stored, whichever isolate wrote last.
          final String storedId = RegExp(
            '"clientId":"([^"]+)"',
          ).firstMatch(disk())!.group(1)!;
          expect(storedId, anyOf(oldId, newId));
          status = 204;
          final FirebaseAnalytics z = _make(name, dir, answer);
          addTearDown(z.app.delete);
          await z.flush();
          expect(await z.appInstanceId, storedId);
          await z.close();
          final Map<String, String> logged = <String, String>{
            'pre_reset_of_a': oldId,
            'pre_reset_of_b': oldId,
            'late_of_b': oldId,
            'post_reset_of_a': newId,
          };
          for (final String body in sent) {
            final Map<String, Object?> json =
                jsonDecode(body) as Map<String, Object?>;
            expect(json['client_id'], storedId);
            for (final Object? event in json['events']! as List<Object?>) {
              final String event0 =
                  (event! as Map<String, Object?>)['name']! as String;
              expect(
                logged[event0],
                json['client_id'],
                reason: '$event0 went under an id it was not logged under',
              );
            }
          }
        });
      }
    }
  }
}
