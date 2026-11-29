// GENERATED from the README files by test/readme_snippets_test.dart. Do not edit: change the
// README and regenerate (see that file).
//
// This file is only analyzed, never run.

// ignore_for_file: type=lint, unused_local_variable, unused_import, unnecessary_import
// ignore_for_file: unused_element

import 'dart:async';
import 'dart:convert';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;

late FirebaseApp app;

late FirebaseAppCheck appCheck;

// README.md:66
Future<void> appCheckReadmeLine66() async {
  Future<void> main() async {
    final FirebaseApp app = await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: 'AIzaXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX',
        appId: '1:1234567890:web:0123456789abcdef',
        projectId: 'my-project',
      ),
    );
    final FirebaseAppCheck appCheck = FirebaseAppCheck(
      app,
      provider: DebugAppCheckProvider.fromEnvironment(),
      logger: (AppCheckLogLevel level, String message) =>
          print('[${level.name}] $message'),
    );
    final AppCheckToken token = await appCheck.getToken();
    print(
      'token of ${token.token.length} characters, expires ${token.expireTime}',
    );
    await appCheck.close();
  }
}

// README.md:114
Future<void> appCheckReadmeLine114() async {
  final String debugToken = DebugAppCheckProvider.generateDebugToken();
}

// README.md:125
Future<void> appCheckReadmeLine125() async {
  Future<String> mintTokenOnMyServer({required bool limitedUse}) async {
    // Ask your own server; it decides who gets a token.
    return 'a-token-from-your-server';
  }

  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: CustomAppCheckProvider(
      getToken: (AppCheckTokenRequest request) async {
        final String token = await mintTokenOnMyServer(
          limitedUse: request.limitedUse,
        );
        return AppCheckToken(
          token: token,
          expireTime: DateTime.now().toUtc().add(const Duration(hours: 1)),
        );
      },
    ),
  );
}

// README.md:163
Future<void> appCheckReadmeLine163() async {
  final AppCheckToken limitedUse = await appCheck.getLimitedUseToken();
}

// ../../docs/guides/app_check.md:53
Future<void> appCheckGuideLine53() async {
  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: DebugAppCheckProvider(
      debugToken: '00000000-0000-4000-8000-000000000000',
    ),
  );
}

// ../../docs/guides/app_check.md:73
Future<void> appCheckGuideLine73() async {
  final String debugToken = DebugAppCheckProvider.generateDebugToken();
}

// ../../docs/guides/app_check.md:89
Future<void> appCheckGuideLine89() async {
  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: DebugAppCheckProvider.fromEnvironment(),
    logger: (AppCheckLogLevel level, String message) =>
        print('[${level.name}] $message'),
  );
  final AppCheckToken token = await appCheck.getToken();
  print(
    'token of ${token.token.length} characters, expires ${token.expireTime}',
  );
}

// ../../docs/guides/app_check.md:123
Future<void> appCheckGuideLine123() async {
  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: CustomAppCheckProvider(
      getToken: (AppCheckTokenRequest request) async {
        final http.Response response = await http.post(
          Uri.https('example.com', '/app-check-token', <String, String>{
            if (request.limitedUse) 'limitedUse': 'true',
            if (request.forceRefresh) 'forceRefresh': 'true',
          }),
        );
        final Map<String, Object?> body =
            jsonDecode(response.body) as Map<String, Object?>;
        return AppCheckToken(
          token: body['token']! as String,
          expireTime: DateTime.fromMillisecondsSinceEpoch(
            body['expireTimeMillis']! as int,
            isUtc: true,
          ),
        );
      },
    ),
  );
}

// ../../docs/guides/app_check.md:186
Future<void> appCheckGuideLine186() async {
  final AppCheckToken limitedUse = await appCheck.getLimitedUseToken();
}

// ../../docs/guides/app_check.md:210
Future<void> appCheckGuideLine210() async {
  final StreamSubscription<AppCheckToken> subscription = appCheck.onTokenChanged
      .listen(
        (AppCheckToken token) =>
            print('new token, expires ${token.expireTime}'),
      );
  await subscription.cancel();
}

// ../../docs/guides/app_check.md:225
Future<void> appCheckGuideLine225() async {
  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: CustomAppCheckProvider(
      getToken: (AppCheckTokenRequest request) async {
        return AppCheckToken(
          token: 'a-token-from-your-server',
          expireTime: DateTime.now().toUtc().add(const Duration(hours: 1)),
        );
      },
    ),
    autoRefresh: false,
  );
  try {
    final AppCheckToken token = await appCheck.getToken();
    print('expires ${token.expireTime}');
  } finally {
    await appCheck.close();
  }
}

// ../../docs/guides/app_check.md:262
Future<void> appCheckGuideLine262() async {
  // On the VM, a FileKeyValueStore of firebase_installations_dart; in a browser, an IndexedDbKeyValueStore.
  final KeyValueStore store = MemoryKeyValueStore();
  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: DebugAppCheckProvider(
      debugToken: '00000000-0000-4000-8000-000000000000',
    ),
    store: store,
  );
}
