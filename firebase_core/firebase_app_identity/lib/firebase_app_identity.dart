import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// The identity of the running app, read on the device as the native Firebase SDKs read it: the
/// package name and the SHA-1 of the signing certificate on Android, the bundle ID on iOS and
/// macOS. An API key limited to the app accepts the requests that carry them.
///
/// Elsewhere (web, Linux, Windows) there is nothing to read, and each call leaves things as they
/// are.
abstract final class AppIdentity {
  static const MethodChannel _channel = MethodChannel('firebase_app_identity');
  static Future<Map<String, String?>>? _read;

  /// [options] with the running app's values in place of `androidPackageName` and
  /// `androidCertSha1` (Android) or `iosBundleId` (iOS, macOS).
  static Future<FirebaseOptions> apply(FirebaseOptions options) async {
    final Map<String, String?> app = await _values();
    final String? package = app['androidPackageName'];
    final String? cert = app['androidCertSha1'];
    final bool android = package != null && cert != null;
    return options.copyWith(
      androidPackageName: android ? package : null,
      androidCertSha1: android ? cert : null,
      iosBundleId: app['iosBundleId'],
    );
  }

  /// The headers that name the running app to the API key, for a client that takes headers
  /// rather than [FirebaseOptions] (such as `FirebaseUserAuth(apiKeyHeaders:)`).
  static Future<Map<String, String>> apiKeyHeaders() async => (await apply(
    const FirebaseOptions(apiKey: '', appId: '-'),
  )).apiKeyHeaders;

  /// On Android, passes the running app's values to [FirebaseOptions.setAndroidApp], for options
  /// that come from FlutterFire and have no Android values. Call it at the start of `main()`,
  /// before the first Firebase call.
  static Future<void> setAndroidApp() async {
    final Map<String, String?> app = await _values();
    final String? package = app['androidPackageName'];
    final String? cert = app['androidCertSha1'];
    if (package != null && cert != null) {
      FirebaseOptions.setAndroidApp(packageName: package, certSha1: cert);
    }
  }

  static Future<Map<String, String?>> _values() => _read ??= _load();

  static Future<Map<String, String?>> _load() async {
    final bool native =
        !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS ||
            defaultTargetPlatform == TargetPlatform.macOS);
    if (!native) {
      return const <String, String?>{};
    }
    final Map<String, String?>? values = await _channel
        .invokeMapMethod<String, String?>('read');
    return values ?? const <String, String?>{};
  }
}
