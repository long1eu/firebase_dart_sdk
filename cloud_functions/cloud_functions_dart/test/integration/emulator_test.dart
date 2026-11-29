/// The client against the fixture functions of tool/functions_emulator/functions, run by the Functions
/// emulator (tool/start_functions_emulator.sh). Skipped unless FIREBASE_FUNCTIONS_EMULATOR_HOST is set.
@TestOn('vm')
@Tags(<String>['emulator'])
library;

import 'dart:async';
import 'dart:convert';

import 'package:cloud_functions_dart/cloud_functions_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

final ({String host, int port})? _emulator =
    FirebaseFunctions.emulatorFromEnvironment;

/// An unsigned JWT for [uid]: the emulator decodes it without checking a signature.
String unsignedJwt(String uid) {
  String part(Map<String, Object?> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part(<String, Object?>{'alg': 'none', 'typ': 'JWT'})}.'
      '${part(<String, Object?>{'sub': uid, 'user_id': uid, 'iss': 'https://securetoken.google.com/demo-functions', 'aud': 'demo-functions'})}.';
}

class _UnsignedUser extends AuthTokenProvider {
  _UnsignedUser(this._uid);

  final String _uid;

  @override
  Future<GetTokenResult> getAccessToken({required bool forceRefresh}) async =>
      GetTokenResult(unsignedJwt(_uid));

  @override
  String? get uid => _uid;

  @override
  Stream<AuthTokenChange> get onTokenChanged =>
      const Stream<AuthTokenChange>.empty();
}

class _FakeAppCheck extends AppCheckTokenProvider {
  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async =>
      const AppCheckTokenResult('fake-app-check-token');

  @override
  Stream<AppCheckTokenResult> get onTokenChanged =>
      const Stream<AppCheckTokenResult>.empty();
}

/// Every code a function can throw with its HTTP status (P's table).
const Map<String, int> _statusOfCode = <String, int>{
  'cancelled': 499,
  'unknown': 500,
  'invalid-argument': 400,
  'deadline-exceeded': 504,
  'not-found': 404,
  'already-exists': 409,
  'permission-denied': 403,
  'resource-exhausted': 429,
  'failed-precondition': 400,
  'aborted': 409,
  'out-of-range': 400,
  'unimplemented': 501,
  'internal': 500,
  'unavailable': 503,
  'data-loss': 500,
  'unauthenticated': 401,
};

void main() {
  late FirebaseApp app;
  late FirebaseFunctions functions;
  final List<String> warnings = <String>[];

  setUp(() {
    warnings.clear();
    app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'fake-api-key',
        appId: '1:123:dart:abc',
        projectId: 'demo-functions',
      ),
      name: 'functions-it-${DateTime.now().microsecondsSinceEpoch}',
    );
    final ({String host, int port})? emulator = _emulator;
    functions = emulator == null
        ? FirebaseFunctions(app, onWarning: warnings.add)
        : FirebaseFunctions.emulator(
            app,
            host: emulator.host,
            port: emulator.port,
            onWarning: warnings.add,
          );
  });

  tearDown(() async {
    await functions.close();
    await app.delete();
  });

  Future<Object?> call(String name, [Object? data]) async =>
      (await functions.httpsCallable(name).call(data: data)).data;

  Future<FirebaseFunctionsException> failure(
    Future<Object?> Function() action,
  ) async {
    try {
      await action();
    } on FirebaseFunctionsException catch (e) {
      return e;
    }
    throw TestFailure('The call completed; it should have failed.');
  }

  Future<List<CallableStreamEvent>> events(
    HttpsCallable callable, [
    Object? data,
  ]) => callable.stream(data: data).toList();

  group(
    'unary calls',
    skip: _emulator == null
        ? 'FIREBASE_FUNCTIONS_EMULATOR_HOST is not set'
        : false,
    () {
      test('echo returns every value type', () async {
        final Map<String, Object?> values = <String, Object?>{
          'null': null,
          'true': true,
          'false': false,
          'int': 42,
          'negative int': -7,
          'zero': 0,
          'fractional': 1.5,
          'exponent': 1e300,
          'empty string': '',
          'unicode': 'héllo \u{1F600}\nline2',
          'empty list': <Object?>[],
          'empty map': <String, Object?>{},
          'nested': <String, Object?>{
            'a': <Object?>[
              1,
              'two',
              null,
              <Object?>[3, 4],
              <String, Object?>{'k': 'v'},
            ],
          },
        };
        for (final MapEntry<String, Object?> entry in values.entries) {
          expect(
            await call('echo', entry.value),
            entry.value,
            reason: entry.key,
          );
        }
      });

      test('a whole double comes back as a number equal to it', () async {
        final Object? result = await call('echo', <Object?>[2.0, -0.0]);
        expect(result, <Object?>[2, 0]);
      });

      test('a call without data reaches the function as null', () async {
        final HttpsCallableResult result = await functions
            .httpsCallable('context')
            .call();
        final Map<String, Object?> seen = result.data! as Map<String, Object?>;
        expect(seen['dataIsNull'], isTrue);
        expect(seen['dataUndefined'], isFalse);
        expect(seen['dataType'], 'object');
      });

      test('echoTypes shows how the server decodes each value', () async {
        final Object? result = await call('echoTypes', <String, Object?>{
          'int': 42,
          'whole': 2.0,
          'negativeZero': -0.0,
          'fraction': 1.5,
          'huge': 1e21,
          'int64': 9223372036854775807,
          'string': 'x',
          'bool': true,
          'null': null,
          'list': <Object?>[1, 2],
          'map': <String, Object?>{'a': 1},
        });
        expect(result, <String, Object?>{
          'int': 'number:42',
          'whole': 'number:2',
          'negativeZero': 'number:0',
          'fraction': 'number:1.5',
          'huge': 'number:1e+21',
          // JSON.parse on the server rounds an integer beyond 2^53 to a double.
          'int64': 'number:9223372036854776000',
          'string': 'string:x',
          'bool': 'boolean:true',
          'null': 'object:null',
          'list': 'object:1,2',
          'map': 'object:[object Object]',
        });
      });

      test('a 64-bit wrapper in the response becomes an int', () async {
        final Object? result = await call('wrappedInt64');
        expect(result, <String, Object?>{'v': 9223372036854775807});
      });

      test('a UInt64 wrapper beyond Int64 is an internal error', () async {
        final FirebaseFunctionsException error = await failure(
          () => call('wrappedUInt64Max'),
        );
        expect(error.code, 'internal');
        expect(error.httpStatus, 200);
      });

      test('a wrapper with an unknown @type is returned unchanged', () async {
        final Object? result = await call('wrappedUnknownType');
        expect(result, <String, Object?>{
          'other': <String, Object?>{'@type': 'x', 'value': '1'},
        });
      });

      test('no provider: the function sees no user and no App Check', () async {
        final Map<String, Object?> seen =
            (await call('context'))! as Map<String, Object?>;
        expect(seen['auth'], isNull);
        expect(seen['app'], isNull);
        expect(seen['instanceIdToken'], isNull);
        expect(seen['acceptsStreaming'], isFalse);
      });

      test('an unsigned JWT makes the function see the user', () async {
        app.authProvider = _UnsignedUser('user123');
        final Map<String, Object?> seen =
            (await call('context'))! as Map<String, Object?>;
        final Map<String, Object?> auth = seen['auth']! as Map<String, Object?>;
        expect(auth['uid'], 'user123');
        expect(seen['app'], isNull);
      });

      test('a fake App Check token gives the function an app', () async {
        app.appCheckProvider = _FakeAppCheck();
        final Map<String, Object?> seen =
            (await call('context')) as Map<String, Object?>;
        expect(seen['app'], isA<Map<String, Object?>>());
        expect(seen['auth'], isNull);
      });

      for (final MapEntry<String, int> entry in _statusOfCode.entries) {
        test('fail with ${entry.key}', () async {
          final FirebaseFunctionsException error = await failure(
            () => call('fail', <String, Object?>{
              'code': entry.key,
              'message': 'because',
              'details': <String, Object?>{
                'n': 1,
                'list': <Object?>['a'],
              },
            }),
          );
          expect(error.code, entry.key);
          expect(error.message, 'because');
          expect(error.httpStatus, entry.value);
          expect(error.details, <String, Object?>{
            'n': 1,
            'list': <Object?>['a'],
          });
        });
      }

      test('a function error without details has none', () async {
        final FirebaseFunctionsException error = await failure(
          () => call('fail', <String, Object?>{'code': 'not-found'}),
        );
        expect(error.code, 'not-found');
        expect(error.message, 'msg for not-found');
        expect(error.details, isNull);
      });

      // The fixture refuses a code outside the 16 canonical ones (firebase-functions would log
      // its text, D27); the client's mapping of an unknown status is pinned in unary_test.
      test('the fixture refuses a code the server does not know', () async {
        final FirebaseFunctionsException error = await failure(
          () => call('fail', <String, Object?>{'code': 'bogus'}),
        );
        expect(error.code, 'invalid-argument');
        expect(error.message, 'fail: not a canonical code');
        expect(error.httpStatus, 400);
      });

      test('slow with a timeout of 1 s is deadline-exceeded', () async {
        final Stopwatch watch = Stopwatch()..start();
        final FirebaseFunctionsException error = await failure(
          () => functions
              .httpsCallable(
                'slow',
                options: const HttpsCallableOptions(
                  timeout: Duration(seconds: 1),
                ),
              )
              .call(),
        );
        expect(error.code, 'deadline-exceeded');
        expect(watch.elapsed, lessThan(const Duration(seconds: 4)));
      });

      test('an unknown function is not-found', () async {
        final FirebaseFunctionsException error = await failure(
          () => call('doesNotExist'),
        );
        expect(error.code, 'not-found');
        expect(error.httpStatus, 404);
      });

      test(
        'a streaming function called with call() returns its result',
        () async {
          expect(await call('stream'), <String, Object?>{
            'final': true,
            'accepts': false,
          });
        },
      );
    },
  );

  group(
    'streaming calls',
    skip: _emulator == null
        ? 'FIREBASE_FUNCTIONS_EMULATOR_HOST is not set'
        : false,
    () {
      test('stream emits the chunks, then the result', () async {
        final List<CallableStreamEvent> all = await events(
          functions.httpsCallable('stream'),
        );
        expect(all, hasLength(4));
        expect((all[0] as CallableMessage).data, <String, Object?>{'n': 1});
        expect((all[1] as CallableMessage).data, 'two');
        expect((all[2] as CallableMessage).data, 3);
        expect((all[3] as CallableResult).data, <String, Object?>{
          'final': true,
          'accepts': true,
        });
      });

      test('chunks with a map, a null and an empty frame', () async {
        final List<CallableStreamEvent> all = await events(
          functions.httpsCallable('streamTypes'),
        );
        expect(all.whereType<CallableMessage>().map((m) => m.data), <Object?>[
          <String, Object?>{
            'a': 1,
            'n': null,
            's': 'é\nline2',
            'd': <Object?>[1, 2],
          },
          null,
        ]);
        expect((all.last as CallableResult).data, <String, Object?>{
          'r': <Object?>[1, 2],
        });
      });

      test(
        'an error in the middle follows the chunks sent before it',
        () async {
          final List<Object?> seen = <Object?>[];
          Object? error;
          await functions
              .httpsCallable('streamFailMid')
              .stream()
              .handleError((Object e) => error = e)
              .forEach(
                (CallableStreamEvent event) =>
                    seen.add(event is CallableMessage ? event.data : 'result'),
              );
          expect(seen, <Object?>['c1', 'c2']);
          final FirebaseFunctionsException e =
              error! as FirebaseFunctionsException;
          expect(e.code, 'failed-precondition');
          expect(e.message, 'mid fail');
          expect(e.details, <String, Object?>{'at': 2});
          expect(e.httpStatus, 200);
        },
      );

      test('heartbeats keep a 7 s gap alive under a 5 s timeout', () async {
        final List<CallableStreamEvent> all = await events(
          functions.httpsCallable(
            'streamHb',
            options: const HttpsCallableOptions(timeout: Duration(seconds: 5)),
          ),
        );
        expect(all.map((e) => (e as dynamic).data), <Object?>[
          'first',
          'late',
          'end',
        ]);
        expect(all.last, isA<CallableResult>());
      });

      test(
        'a silence of 12 s under a 5 s timeout is deadline-exceeded',
        () async {
          final List<Object?> seen = <Object?>[];
          Object? error;
          await functions
              .httpsCallable(
                'streamSlow',
                options: const HttpsCallableOptions(
                  timeout: Duration(seconds: 5),
                ),
              )
              .stream()
              .handleError((Object e) => error = e)
              .forEach(
                (CallableStreamEvent event) =>
                    seen.add((event as CallableMessage).data),
              );
          expect(seen, <Object?>['a']);
          expect(
            (error! as FirebaseFunctionsException).code,
            'deadline-exceeded',
          );
        },
      );

      test(
        'a streaming function that sends no chunk gives only the result',
        () async {
          final List<CallableStreamEvent> all = await events(
            functions.httpsCallable('streamNoChunks'),
          );
          expect(all, hasLength(1));
          expect((all.single as CallableResult).data, 'just result');
        },
      );

      test('an error before the first chunk is thrown by the stream', () async {
        final FirebaseFunctionsException error = await failure(
          () => functions
              .httpsCallable('fail')
              .stream(data: <String, Object?>{'code': 'permission-denied'})
              .toList(),
        );
        expect(error.code, 'permission-denied');
      });

      test('cancelling the subscription stops the stream', () async {
        final Completer<void> first = Completer<void>();
        final List<CallableStreamEvent> events = <CallableStreamEvent>[];
        final List<Object> errors = <Object>[];
        bool done = false;
        final StreamSubscription<CallableStreamEvent> subscription = functions
            .httpsCallable('streamSlow')
            .stream()
            .listen(
              (CallableStreamEvent event) {
                events.add(event);
                if (!first.isCompleted) {
                  first.complete();
                }
              },
              onError: errors.add,
              onDone: () => done = true,
            );
        await first.future.timeout(const Duration(seconds: 30));
        await subscription.cancel().timeout(const Duration(seconds: 10));
        // streamSlow sends its next chunk 12 s later; none reaches a cancelled subscription.
        await Future<void>.delayed(const Duration(seconds: 3));
        expect(events, hasLength(1));
        expect(events.single, isA<CallableMessage>());
        expect(errors, isEmpty);
        expect(done, isFalse);
      });

      test('an unknown streaming function is not-found', () async {
        final FirebaseFunctionsException error = await failure(
          () => events(functions.httpsCallable('doesNotExist')),
        );
        expect(error.code, 'not-found');
      });

      test('abortTrigger cancels a running stream', () async {
        final Completer<void> abort = Completer<void>();
        final List<Object?> seen = <Object?>[];
        Object? error;
        final Future<void> done = functions
            .httpsCallable('streamSlow')
            .stream(data: null, abortTrigger: abort.future)
            .handleError((Object e) => error = e)
            .forEach((CallableStreamEvent event) {
              seen.add((event as CallableMessage).data);
              abort.complete();
            });
        await done;
        expect(seen, <Object?>['a']);
        expect((error! as FirebaseFunctionsException).code, 'cancelled');
      });
    },
  );
}
