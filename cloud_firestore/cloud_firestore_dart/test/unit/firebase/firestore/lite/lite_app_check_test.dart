// Test 9 of the App Check design (design_firestore_app_check_2026-12-05): tests 1, 2 and 8 against Firestore Lite,
// which reads the App Check provider of the app at each request. Lite has no explicit provider parameter, so test 3
// has no Lite form. Lite talks gRPC to the in-process server of test/util/app_check_test_server.dart.

import 'package:cloud_firestore_dart/lite.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import '../../../../util/app_check_test_server.dart';

const String appCheckHeader = 'x-firebase-appcheck';

class _Provider implements AppCheckTokenProvider {
  _Provider(this.token);

  final String token;
  int calls = 0;

  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async {
    calls++;
    return AppCheckTokenResult(token);
  }

  @override
  Stream<AppCheckTokenResult> get onTokenChanged =>
      const Stream<AppCheckTokenResult>.empty();
}

int _apps = 0;

void main() {
  late AppCheckTestServer server;
  late FirebaseApp app;
  late FirebaseFirestore db;

  setUp(() async {
    server = await AppCheckTestServer.start();
    addTearDown(server.shutdown);
    app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'key',
        appId: '1:1234567890:web:0123456789abcdef',
        projectId: 'lite-app-check',
      ),
      dependencies: null,
      name: 'lite-app-check-${_apps++}',
    );
    addTearDown(app.delete);
    db = FirebaseFirestore.instanceFor(
      app: app,
      settings: Settings().withEmulator('127.0.0.1', server.port),
    );
    addTearDown(db.terminate);
  });

  Future<ServerCall> request() async {
    final int before = server.callsOf('BatchGetDocuments').length;
    expect((await db.doc('c/d').get()).exists, isFalse);
    final List<ServerCall> calls = server.callsOf('BatchGetDocuments');
    expect(calls, hasLength(before + 1));
    return calls.last;
  }

  test('9/1. Lite, late provider: set after the first use, used from the next '
      'request', () async {
    expect((await request()).metadata.containsKey(appCheckHeader), isFalse);
    final _Provider provider = _Provider('late-token');
    app.appCheckProvider = provider;
    expect((await request()).appCheck, 'late-token');
    expect(provider.calls, 1);
  });

  test(
    '9/2. Lite, provider replaced: B from the swap on, A not asked again',
    () async {
      final _Provider a = _Provider('token-a');
      final _Provider b = _Provider('token-b');
      app.appCheckProvider = a;
      expect((await request()).appCheck, 'token-a');
      app.appCheckProvider = b;
      expect((await request()).appCheck, 'token-b');
      expect((await request()).appCheck, 'token-b');
      expect(a.calls, 1);
      expect(b.calls, 2);
    },
  );

  test('9/8. Lite, no provider: no header key, and the slot is read at each '
      'request', () async {
    expect((await request()).metadata.keys, isNot(contains(appCheckHeader)));
    expect((await request()).metadata.keys, isNot(contains(appCheckHeader)));
    final _Provider provider = _Provider('now');
    app.appCheckProvider = provider;
    expect(provider.calls, 0);
    expect((await request()).appCheck, 'now');
  });
}
