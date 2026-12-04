// Test 11 of the App Check design (design_firestore_app_check_2026-12-05): the real stack. FirebaseAppCheck of
// firebase_app_check_dart with its debug provider, exchanging the debug token with a fake exchange server (an HTTP
// server on 127.0.0.1), installed on a real FirebaseApp; the real Firestore and Lite clients against the in-process
// gRPC server of test/util/app_check_test_server.dart, which records the headers. Checks the header on a listen, a
// write and a Lite get, with App Check created before the clients and after them.
//
// The design names the Firestore emulator behind the recording proxy for this test; the emulator ignores App Check,
// so the in-process server checks the same thing (what arrives on the wire) without it.

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:cloud_firestore_dart/lite.dart' as lite;
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import '../../../../util/app_check_test_server.dart';
import '../../../../util/test_hygiene.dart';

const String exchangedToken = 'exchanged-app-check-token';
const String debugToken = 'deb00000-0000-4000-8000-00000000dead';

int _apps = 0;

Future<void> eventually(bool Function() condition, String what) async {
  final Stopwatch watch = Stopwatch()..start();
  while (!condition()) {
    if (watch.elapsed > const Duration(seconds: 20)) {
      fail('Timed out waiting for $what');
    }
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  checkTestsLeaveNothingBehind();

  late AppCheckTestServer firestore;
  late HttpServer exchange;
  late List<String> exchangeBodies;

  setUp(() async {
    firestore = await AppCheckTestServer.start();
    addTearDown(firestore.shutdown);
    exchangeBodies = <String>[];
    exchange = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => exchange.close(force: true));
    exchange.listen((HttpRequest request) async {
      exchangeBodies.add(await utf8.decodeStream(request));
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType.json
        ..write(
          jsonEncode(<String, String>{'token': exchangedToken, 'ttl': '3600s'}),
        );
      await request.response.close();
    });
  });

  FirebaseApp newApp() {
    final FirebaseApp app = FirebaseApp.withOptions(
      FirebaseOptions(
        apiKey: 'AIzaFakeAppCheckApiKey'.padRight(39, '0'),
        appId: '1:1234567890:web:0123456789abcdef',
        projectId: 'demo-app-check',
      ),
      dependencies: null,
      name: 'real-stack-${_apps++}',
    );
    addTearDown(app.delete);
    return app;
  }

  FirebaseAppCheck newAppCheck(FirebaseApp app) {
    final FirebaseAppCheck appCheck = FirebaseAppCheck.test(
      app,
      provider: DebugAppCheckProvider(debugToken: debugToken),
      autoRefresh: false,
      serverOrigin: Uri.parse('http://127.0.0.1:${exchange.port}'),
    );
    addTearDown(appCheck.close);
    return appCheck;
  }

  for (final bool appCheckFirst in <bool>[true, false]) {
    test('11. listen, write and Lite get carry the exchanged token, App Check '
        'created ${appCheckFirst ? 'before' : 'after'} the clients', () async {
      final FirebaseApp app = newApp();
      if (appCheckFirst) {
        newAppCheck(app);
      }
      final FirebaseFirestore db = FirebaseFirestore.instanceFor(
        app: app,
        settings: Settings()
            .withEmulator('127.0.0.1', firestore.port)
            .copyWith(cacheSettings: const MemoryCacheSettings()),
      );
      addTearDown(db.terminate);
      final lite.FirebaseFirestore liteDb = lite.FirebaseFirestore.instanceFor(
        app: app,
        databaseId: 'lite-db',
        settings: lite.Settings().withEmulator('127.0.0.1', firestore.port),
      );
      addTearDown(liteDb.terminate);
      if (!appCheckFirst) {
        // The clients exist (and Lite has been used) before App Check.
        expect((await liteDb.doc('c/d').get()).exists, isFalse);
        expect(firestore.callsOf('BatchGetDocuments').single.appCheck, isNull);
        newAppCheck(app);
      }

      final StreamSubscription<DocumentSnapshot<Map<String, Object?>>> sub = db
          .doc('c/d')
          .snapshots()
          .listen((_) {});
      addTearDown(sub.cancel);
      await db.doc('c/e').set(<String, Object?>{'v': 1});
      expect((await liteDb.doc('c/d').get()).exists, isFalse);
      await eventually(
        () => firestore.callsOf('Listen').isNotEmpty,
        'the listen stream',
      );

      expect(firestore.callsOf('Listen').first.appCheck, exchangedToken);
      expect(firestore.callsOf('Write').first.appCheck, exchangedToken);
      expect(
        firestore.callsOf('BatchGetDocuments').last.appCheck,
        exchangedToken,
      );
      // One exchange, of the debug token, served all of them.
      expect(exchangeBodies, hasLength(1));
      expect(exchangeBodies.single, contains(debugToken));
    });
  }
}
