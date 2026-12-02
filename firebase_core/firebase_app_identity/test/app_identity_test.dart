import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_app_identity/firebase_app_identity.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'on Android, the values read on the device name the app to the key',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('firebase_app_identity'),
            (MethodCall call) async => <String, String?>{
              'androidPackageName': 'dev.example.app',
              'androidCertSha1': 'B81623E43BC26C5C7ECD82AEEF8837152F032A2A',
            },
          );

      final FirebaseOptions options = await AppIdentity.apply(
        const FirebaseOptions(apiKey: 'key', appId: 'app'),
      );
      expect(options.androidPackageName, 'dev.example.app');
      expect(await AppIdentity.apiKeyHeaders(), <String, String>{
        'X-Android-Package': 'dev.example.app',
        'X-Android-Cert': 'B81623E43BC26C5C7ECD82AEEF8837152F032A2A',
      });
    },
  );
}
