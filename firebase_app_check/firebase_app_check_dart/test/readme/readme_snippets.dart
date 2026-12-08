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

// README.md#use/1
Future<void> appCheckReadme_use_1() async {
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

// README.md#the-debug-provider/1
Future<void> appCheckReadme_the_debug_provider_1() async {
  final String debugToken = DebugAppCheckProvider.generateDebugToken();
}

// README.md#the-recaptcha-enterprise-provider-web/1
Future<void> appCheckReadme_the_recaptcha_enterprise_provider_web_1() async {
  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: RecaptchaEnterpriseAppCheckProvider(siteKey: '6LcXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX'),
  );
}

// README.md#the-custom-provider/1
Future<void> appCheckReadme_the_custom_provider_1() async {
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

// README.md#limited-use-tokens/1
Future<void> appCheckReadme_limited_use_tokens_1() async {
  final AppCheckToken limitedUse = await appCheck.getLimitedUseToken();
}

// ../../docs/guides/app_check.md#choosing-a-provider/1
Future<void> appCheckGuide_choosing_a_provider_1() async {
  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: DebugAppCheckProvider(debugToken: '00000000-0000-4000-8000-000000000000'),
  );
}

// ../../docs/guides/app_check.md#debug-tokens-step-by-step/1
Future<void> appCheckGuide_debug_tokens_step_by_step_1() async {
  final String debugToken = DebugAppCheckProvider.generateDebugToken();
}

// ../../docs/guides/app_check.md#debug-tokens-step-by-step/2
Future<void> appCheckGuide_debug_tokens_step_by_step_2() async {
  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: DebugAppCheckProvider.fromProcessEnvironment(),
    logger: (AppCheckLogLevel level, String message) => print('[${level.name}] $message'),
  );
  final AppCheckToken token = await appCheck.getToken();
  print('token of ${token.token.length} characters, expires ${token.expireTime}');
}

// ../../docs/guides/app_check.md#a-custom-provider-with-a-server/1
Future<void> appCheckGuide_a_custom_provider_with_a_server_1() async {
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

// ../../docs/guides/app_check.md#limited-use-tokens/1
Future<void> appCheckGuide_limited_use_tokens_1() async {
  final AppCheckToken limitedUse = await appCheck.getLimitedUseToken();
}

// ../../docs/guides/app_check.md#lifetime-and-close/1
Future<void> appCheckGuide_lifetime_and_close_1() async {
  final StreamSubscription<AppCheckToken> subscription = appCheck.onTokenChange.listen(
    (AppCheckToken token) => print('new token, expires ${token.expireTime}'),
  );
  await subscription.cancel();
}

// ../../docs/guides/app_check.md#lifetime-and-close/2
Future<void> appCheckGuide_lifetime_and_close_2() async {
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

// ../../docs/guides/app_check.md#keeping-the-token-across-restarts/1
Future<void> appCheckGuide_keeping_the_token_across_restarts_1() async {
  // On the VM, a FileKeyValueStore of firebase_installations_dart; in a browser, an IndexedDbKeyValueStore.
  final KeyValueStore store = MemoryKeyValueStore();
  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: DebugAppCheckProvider(debugToken: '00000000-0000-4000-8000-000000000000'),
    store: store,
  );
}
