// A smoke run of the official cloud_functions API through this package
// against the fixture functions of tool/functions_emulator/functions, run by
// the Functions emulator: a call, the user, an error, a stream, a timeout.
//
// Needs FIREBASE_FUNCTIONS_EMULATOR_HOST (for example 127.0.0.1:5001,
// started with tool/start_functions_emulator.sh from the repository root);
// skipped without it. The project is demo-functions, the fixture's.

import 'dart:convert';
import 'dart:io';

import 'package:cloud_functions/cloud_functions.dart';
import 'package:cloud_functions_dart_platform/cloud_functions_dart_platform.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart' as dart_app;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

final String? _emulator =
    Platform.environment['FIREBASE_FUNCTIONS_EMULATOR_HOST'];

const String _projectId = 'demo-functions';

/// An unsigned JWT for [uid]: the emulator decodes it without checking a
/// signature.
String _unsignedJwt(String uid) {
  String part(Map<String, Object?> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part(<String, Object?>{'alg': 'none', 'typ': 'JWT'})}.'
      '${part(<String, Object?>{'sub': uid, 'user_id': uid, 'iss': 'https://securetoken.google.com/$_projectId', 'aud': _projectId})}.';
}

class _UnsignedUser extends dart_app.AuthTokenProvider {
  _UnsignedUser(this._uid);

  final String _uid;

  @override
  Future<dart_app.GetTokenResult> getAccessToken({
    required bool forceRefresh,
  }) async => dart_app.GetTokenResult(_unsignedJwt(_uid));

  @override
  String? get uid => _uid;

  @override
  Stream<dart_app.AuthTokenChange> get onTokenChanged =>
      const Stream<dart_app.AuthTokenChange>.empty();
}

void main() {
  late FirebaseFunctions functions;

  setUpAll(() async {
    if (_emulator == null) {
      return;
    }
    // flutter_test replaces the HTTP client with one that answers 400.
    HttpOverrides.global = null;
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    FirebaseFunctionsDart.use(
      useDartCore: true,
      tokenProviderFor: (FirebaseApp app) => _UnsignedUser('adapter-user'),
    );
    final FirebaseApp app = await Firebase.initializeApp(
      options: const FirebaseOptions(
        apiKey: 'emulator-api-key',
        appId: '1:1:web:1',
        messagingSenderId: '1',
        projectId: _projectId,
      ),
    );
    final int colon = _emulator!.lastIndexOf(':');
    functions = FirebaseFunctions.instanceFor(app: app)
      ..useFunctionsEmulator(
        _emulator!.substring(0, colon),
        int.parse(_emulator!.substring(colon + 1)),
      );
  });

  tearDownAll(() {
    debugDefaultTargetPlatformOverride = null;
  });

  final Object? skip = _emulator == null
      ? 'Set FIREBASE_FUNCTIONS_EMULATOR_HOST to run the emulator tests'
      : null;

  group('through cloud_functions', skip: skip, () {
    test('echo returns the data', () async {
      final Map<String, Object?> data = <String, Object?>{
        'a': 1,
        'b': <Object?>['x', null, true, 1.5],
      };
      final HttpsCallableResult<Map<String, dynamic>> result = await functions
          .httpsCallable('echo')
          .call<Map<String, dynamic>>(data);
      expect(result.data, data);
    });

    test('the function sees the user of the token provider', () async {
      final HttpsCallableResult<Map<String, dynamic>> result = await functions
          .httpsCallable('context')
          .call<Map<String, dynamic>>();
      final Map<String, Object?> auth =
          result.data['auth']! as Map<String, Object?>;
      expect(auth['uid'], 'adapter-user');
    });

    test('an HttpsError arrives with its code, message and details', () async {
      try {
        await functions.httpsCallable('fail').call(<String, Object?>{
          'code': 'permission-denied',
          'message': 'nope',
          'details': <String, Object?>{'why': 'test'},
        });
        fail('the call completed');
      } on FirebaseFunctionsException catch (e) {
        expect(e.code, 'permission-denied');
        expect(e.message, 'nope');
        expect(e.details, <String, Object?>{'why': 'test'});
      }
    });

    test('a stream gives its chunks, then the result', () async {
      final List<StreamResponse<Object?, Object?>> events = await functions
          .httpsCallable('stream')
          .stream<Object?, Object?>()
          .toList();
      expect(
        events
            .whereType<Chunk<Object?, Object?>>()
            .map((Chunk<Object?, Object?> c) => c.partialData)
            .toList(),
        <Object?>[
          <String, Object?>{'n': 1},
          'two',
          3,
        ],
      );
      expect(
        (events.last as Result<Object?, Object?>).result.data,
        <String, Object?>{'final': true, 'accepts': true},
      );
    });

    test('an error in the middle of a stream ends it with its code', () async {
      final List<Object?> chunks = <Object?>[];
      Object? error;
      await functions
          .httpsCallable('streamFailMid')
          .stream<Object?, Object?>()
          .handleError((Object e) => error = e)
          .forEach((StreamResponse<Object?, Object?> event) {
            if (event is Chunk<Object?, Object?>) {
              chunks.add(event.partialData);
            }
          });
      expect(chunks, <Object?>['c1', 'c2']);
      expect(
        error,
        isA<FirebaseFunctionsException>()
            .having(
              (FirebaseFunctionsException e) => e.code,
              'code',
              'failed-precondition',
            )
            .having(
              (FirebaseFunctionsException e) => e.details,
              'details',
              <String, Object?>{'at': 2},
            ),
      );
    });

    test('the timeout of HttpsCallableOptions is deadline-exceeded', () async {
      await expectLater(
        functions
            .httpsCallable(
              'slow',
              options: HttpsCallableOptions(
                timeout: const Duration(seconds: 1),
              ),
            )
            .call(),
        throwsA(
          isA<FirebaseFunctionsException>().having(
            (FirebaseFunctionsException e) => e.code,
            'code',
            'deadline-exceeded',
          ),
        ),
      );
    });
  });
}
