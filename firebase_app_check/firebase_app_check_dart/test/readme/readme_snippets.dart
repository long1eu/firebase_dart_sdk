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

// README.md:37
Future<void> appCheckReadmeLine37() async {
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
      provider: DebugAppCheckProvider.fromProcessEnvironment(),
      logger: (AppCheckLogLevel level, String message) => print('[${level.name}] $message'),
    );
    final AppCheckToken token = await appCheck.getToken();
    print('token of ${token.token.length} characters, expires ${token.expireTime}');
    await appCheck.close();
  }
}

// README.md:85
Future<void> appCheckReadmeLine85() async {
  final String debugToken = DebugAppCheckProvider.generateDebugToken();
}

// README.md:96
Future<void> appCheckReadmeLine96() async {
  Future<String> mintTokenOnMyServer({required bool limitedUse}) async {
    // Ask your own server; it decides who gets a token.
    return 'a-token-from-your-server';
  }

  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: CustomAppCheckProvider(
      getToken: (AppCheckTokenRequest request) async {
        final String token = await mintTokenOnMyServer(limitedUse: request.limitedUse);
        return AppCheckToken(
          token: token,
          expireTime: DateTime.now().toUtc().add(const Duration(hours: 1)),
        );
      },
    ),
  );
}

// README.md:136
Future<void> appCheckReadmeLine136() async {
  final AppCheckToken limitedUse = await appCheck.getLimitedUseToken();
}

// ../../docs/guides/app_check.md:52
Future<void> appCheckGuideLine52() async {
  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: DebugAppCheckProvider(debugToken: '00000000-0000-4000-8000-000000000000'),
  );
}

// ../../docs/guides/app_check.md:72
Future<void> appCheckGuideLine72() async {
  final String debugToken = DebugAppCheckProvider.generateDebugToken();
}

// ../../docs/guides/app_check.md:88
Future<void> appCheckGuideLine88() async {
  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: DebugAppCheckProvider.fromProcessEnvironment(),
    logger: (AppCheckLogLevel level, String message) => print('[${level.name}] $message'),
  );
  final AppCheckToken token = await appCheck.getToken();
  print('token of ${token.token.length} characters, expires ${token.expireTime}');
}

// ../../docs/guides/app_check.md:122
Future<void> appCheckGuideLine122() async {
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
        final Map<String, Object?> body = jsonDecode(response.body) as Map<String, Object?>;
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

// ../../docs/guides/app_check.md:193
Future<void> appCheckGuideLine193() async {
  final AppCheckToken limitedUse = await appCheck.getLimitedUseToken();
}

// ../../docs/guides/app_check.md:217
Future<void> appCheckGuideLine217() async {
  final StreamSubscription<AppCheckToken> subscription = appCheck.onTokenChanged.listen(
    (AppCheckToken token) => print('new token, expires ${token.expireTime}'),
  );
  await subscription.cancel();
}

// ../../docs/guides/app_check.md:232
Future<void> appCheckGuideLine232() async {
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

// ../../docs/guides/app_check.md:269
Future<void> appCheckGuideLine269() async {
  // On the VM, a FileKeyValueStore of firebase_installations_dart; in a browser, an IndexedDbKeyValueStore.
  final KeyValueStore store = MemoryKeyValueStore();
  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: DebugAppCheckProvider(debugToken: '00000000-0000-4000-8000-000000000000'),
    store: store,
  );
}
