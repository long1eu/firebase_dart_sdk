// FirebaseFlutter.initialize probes a SecureAuthStorage itself, so on Linux
// it goes through the keyring gate of firebase_auth_secure_storage_flutter:
// a fake gate through SecureAuthStorage.keyringGateOverride, the plugin and
// path_provider faked on their method channels. A gate that does not pass
// (a timeout, a locked keyring, a dismissed prompt, a failure) leaves the
// session in memory without a plugin call, where it used to freeze.

import 'dart:async';
import 'dart:io';

import 'package:firebase_auth_secure_storage_flutter/firebase_auth_secure_storage_flutter.dart'
    show KeyringGateResult, SecureAuthStorage;
import 'package:firebase_flutter_dart/firebase_flutter_dart.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const MethodChannel _secureStore = MethodChannel(
  'plugins.it_nomads.com/flutter_secure_storage',
);
const MethodChannel _pathProvider = MethodChannel(
  'plugins.flutter.io/path_provider',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late List<String> pluginCalls;
  late Map<String, String> values;
  late List<String> printed;
  late List<String> gateCalls;
  late Directory dir;
  late DebugPrintCallback savedDebugPrint;

  setUp(() {
    pluginCalls = <String>[];
    values = <String, String>{};
    printed = <String>[];
    gateCalls = <String>[];
    dir = Directory.systemTemp.createTempSync('firebase_flutter_gate');
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_secureStore, (MethodCall call) async {
      pluginCalls.add(call.method);
      final Map<Object?, Object?> args =
          call.arguments as Map<Object?, Object?>;
      final String key = args['key']! as String;
      switch (call.method) {
        case 'write':
          values[key] = args['value']! as String;
        case 'delete':
          values.remove(key);
        case 'read':
          return values[key];
      }
      return null;
    });
    messenger.setMockMethodCallHandler(
      _pathProvider,
      (MethodCall call) async => dir.path,
    );
    savedDebugPrint = debugPrint;
    debugPrint = (String? message, {int? wrapWidth}) => printed.add('$message');
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    SecureAuthStorage.resetKeyringGateForTesting();
    SecureAuthStorage.keyringGateTimeout = const Duration(milliseconds: 100);
  });

  tearDown(() {
    SecureAuthStorage.keyringGateOverride = null;
    SecureAuthStorage.keyringGateTimeout = const Duration(seconds: 60);
    SecureAuthStorage.resetKeyringGateForTesting();
    debugPrint = savedDebugPrint;
    debugDefaultTargetPlatformOverride = null;
    final TestDefaultBinaryMessenger messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(_secureStore, null);
    messenger.setMockMethodCallHandler(_pathProvider, null);
    dir.deleteSync(recursive: true);
  });

  void gateAnswers(FutureOr<KeyringGateResult> Function() answer) {
    SecureAuthStorage.keyringGateOverride = (String accountPrefix) async {
      gateCalls.add(accountPrefix);
      return answer();
    };
  }

  Future<FirebaseFlutter> initialize() => FirebaseFlutter.initialize(
    const FirebaseOptions(apiKey: 'demo-api-key', appId: '1:1:web:1'),
    name: 'gate-${DateTime.now().microsecondsSinceEpoch}',
  );

  Future<void> close(FirebaseFlutter firebase) async {
    await firebase.close();
    await firebase.app.delete();
    await firebase.dependencies.dispose();
  }

  final Map<String, (FutureOr<KeyringGateResult> Function(), String)>
  refusals = <String, (FutureOr<KeyringGateResult> Function(), String)>{
    'timeout': (() => Completer<KeyringGateResult>().future, 'KeyringTimeout'),
    'locked': (() => KeyringGateResult.locked, 'KeyringLocked'),
    'unreachable': (() => KeyringGateResult.unreachable, 'KeyringUnreachable'),
    'a failure of the gate': (
      () => throw StateError('helper died'),
      'KeyringGateFailed',
    ),
  };
  for (final MapEntry<String, (FutureOr<KeyringGateResult> Function(), String)>
      refusal
      in refusals.entries) {
    test('${refusal.key}: memory, no plugin call', () async {
      gateAnswers(refusal.value.$1);
      final FirebaseFlutter firebase = await initialize();
      addTearDown(() => close(firebase));

      expect(pluginCalls, isEmpty);
      expect(
        printed.where((String line) => line.contains('kept in memory only')),
        hasLength(1),
      );
      expect(printed.join('\n'), contains(refusal.value.$2));
      expect(firebase.auth.uid, isNull);
    });
  }

  test('passed: the secure store is probed and kept', () async {
    gateAnswers(() => KeyringGateResult.passed);
    final FirebaseFlutter firebase = await initialize();
    addTearDown(() => close(firebase));

    expect(pluginCalls, <String>['write', 'read', 'delete', 'read']);
    expect(values, isEmpty);
    expect(gateCalls, hasLength(1));
    expect(printed.where((String line) => line.contains('memory')), isEmpty);
  });
}
