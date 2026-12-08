// The official cloud_functions API through this package, against a fake
// callable server: calls, URLs, the emulator, tokens, options, errors and
// streams.

import 'dart:async';
import 'dart:io' show Platform;

import 'package:cloud_firestore_dart_flutterfire/cloud_firestore_dart_flutterfire.dart'
    show FlutterFireLimitedUseAppCheckProvider;
import 'package:cloud_functions/cloud_functions.dart';
import 'package:cloud_functions_dart_platform/cloud_functions_dart_platform.dart';
import 'package:cloud_functions_platform_interface/cloud_functions_platform_interface.dart'
    show FirebaseFunctionsPlatform;
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_test/flutter_test.dart';

import 'fake_server.dart';
import 'harness.dart';

/// Without `useFunctionsEmulator` the variable sends the calls to the
/// emulator, so the tests of the production URLs do not apply.
final Object? _productionSkip =
    Platform.environment.containsKey('FIREBASE_FUNCTIONS_EMULATOR_HOST')
    ? 'FIREBASE_FUNCTIONS_EMULATOR_HOST is set'
    : null;

void main() {
  registerForTests();

  late FirebaseApp app;

  setUp(() async {
    app = await newApp();
  });

  group('calls', () {
    test('the data goes in the body and the result comes back', () async {
      final HttpsCallableResult<Map<String, dynamic>> result =
          await functionsOf(
            app,
          ).httpsCallable('echo').call<Map<String, dynamic>>(<String, Object?>{
            'a': 1,
            'b': <Object?>[true, null, 'x', 1.5],
            'c': <String, Object?>{'d': 'e'},
          });

      expect(result.data, <String, Object?>{
        'a': 1,
        'b': <Object?>[true, null, 'x', 1.5],
        'c': <String, Object?>{'d': 'e'},
      });
      final Recorded request = server.requests.single;
      expect(request.request.method, 'POST');
      expect(request.header('content-type'), startsWith('application/json'));
      expect(request.data, result.data);
    });

    test('no data is null, and a scalar result is returned as it is', () async {
      server.answers['f'] = const Returns(42);
      final HttpsCallableResult<int> result = await functionsOf(
        app,
      ).httpsCallable('f').call<int>();

      expect(result.data, 42);
      expect(server.requests.single.data, isNull);
    });

    test('typed lists are sent as lists', () async {
      final HttpsCallableResult<Object?> result = await functionsOf(app)
          .httpsCallable('echo')
          .call(<String, Object?>{
            'bytes': <int>[1, 2],
          });
      expect(result.data, <String, Object?>{
        'bytes': <int>[1, 2],
      });
    });

    test('FirebaseFunctions.instanceFor gives one platform instance per app '
        'and region', () {
      final FirebaseFunctionsPlatform first =
          FirebaseFunctionsPlatform.instanceFor(
            app: app,
            region: 'us-central1',
          );
      expect(
        FirebaseFunctionsPlatform.instanceFor(app: app, region: 'us-central1'),
        same(first),
      );
      expect(
        FirebaseFunctionsPlatform.instanceFor(app: app, region: 'europe-west1'),
        isNot(same(first)),
      );
      expect(first, isA<DartFirebaseFunctions>());
    });

    test('app names and regions with a | do not share an instance', () async {
      final FirebaseApp piped = await Firebase.initializeApp(
        name: 'p|q',
        options: options,
      );
      final FirebaseApp plain = await Firebase.initializeApp(
        name: 'p',
        options: options,
      );
      expect(
        FirebaseFunctionsPlatform.instanceFor(app: piped, region: 'r'),
        isNot(
          same(
            FirebaseFunctionsPlatform.instanceFor(app: plain, region: 'q|r'),
          ),
        ),
      );
    });
  });

  group('URLs', () {
    test('the default region', () async {
      await functionsOf(app).httpsCallable('echo').call();
      expect(
        server.requests.single.url,
        Uri.parse('https://us-central1-$projectId.cloudfunctions.net/echo'),
      );
    }, skip: _productionSkip);

    test('another region', () async {
      await functionsOf(app, 'europe-west1').httpsCallable('echo').call();
      expect(
        server.requests.single.url,
        Uri.parse('https://europe-west1-$projectId.cloudfunctions.net/echo'),
      );
    }, skip: _productionSkip);

    test('a region that is a URL is a custom domain, as on Android and the '
        'web', () async {
      await functionsOf(
        app,
        'https://fn.example.com/api/',
      ).httpsCallable('echo').call();
      expect(
        server.requests.single.url,
        Uri.parse('https://fn.example.com/api/echo'),
      );
    }, skip: _productionSkip);

    test(
      'httpsCallableFromUrl and httpsCallableFromUri call the URL',
      () async {
        await functionsOf(
          app,
        ).httpsCallableFromUrl('https://f-abc-uc.a.run.app/').call();
        await functionsOf(
          app,
        ).httpsCallableFromUri(Uri.parse('https://g-abc-uc.a.run.app')).call();
        expect(server.requests.map((Recorded r) => '${r.url}'), <String>[
          'https://f-abc-uc.a.run.app/',
          'https://g-abc-uc.a.run.app',
        ]);
      },
    );

    test('an invalid region, custom domain or name fails the call with '
        'invalid-argument', () async {
      await expectLater(
        functionsOf(app, 'not a region').httpsCallable('echo').call(),
        throwsFunctionsCode('invalid-argument'),
      );
      await expectLater(
        functionsOf(app, 'ftp://fn.example.com').httpsCallable('echo').call(),
        throwsFunctionsCode('invalid-argument'),
      );
      await expectLater(
        functionsOf(app).httpsCallable('a/b').call(),
        throwsFunctionsCode('invalid-argument'),
      );
      await expectLater(
        functionsOf(app).httpsCallableFromUrl('http://example.com/f').call(),
        throwsFunctionsCode('invalid-argument'),
        reason: 'tokens never go in clear text to another host',
      );
      expect(server.requests, isEmpty);
    });
  });

  group('the emulator', () {
    test('useFunctionsEmulator sends the calls to the emulator, with the '
        'project and region in the path', () async {
      final FirebaseFunctions functions = functionsOf(app, 'europe-west1')
        ..useFunctionsEmulator('127.0.0.1', 5001);
      await functions.httpsCallable('echo').call();
      expect(
        server.requests.single.url,
        Uri.parse('http://127.0.0.1:5001/$projectId/europe-west1/echo'),
      );
    });

    test('an IPv6 host', () async {
      final FirebaseFunctions functions = functionsOf(app)
        ..useFunctionsEmulator('::1', 5001);
      await functions.httpsCallable('echo').call();
      expect(
        server.requests.single.url,
        Uri.parse('http://[::1]:5001/$projectId/us-central1/echo'),
      );
    });

    test('a custom domain gives way to the emulator, with the default '
        'region', () async {
      final FirebaseFunctions functions = functionsOf(
        app,
        'https://fn.example.com',
      )..useFunctionsEmulator('localhost', 5001);
      await functions.httpsCallable('echo').call();
      expect(
        server.requests.single.url,
        Uri.parse('http://localhost:5001/$projectId/us-central1/echo'),
      );
    });

    test('the emulator gets the tokens of the app', () async {
      tokens[app.name] = 'emulator-user';
      final FirebaseFunctions functions = functionsOf(app)
        ..useFunctionsEmulator('127.0.0.1', 5001);
      await functions.httpsCallable('echo').call();
      expect(server.requests.single.bearer, 'emulator-user');
    });

    test('a callable made before useFunctionsEmulator keeps its target, as '
        'in cloud_functions', () async {
      final FirebaseFunctions functions = functionsOf(app, 'asia-east1');
      final HttpsCallable before = functions.httpsCallable('echo');
      functions.useFunctionsEmulator('127.0.0.1', 5001);
      await before.call();
      await functions.httpsCallable('echo').call();
      expect(server.requests.last.url.host, '127.0.0.1');
      expect(server.requests.first.url.host, isNot('127.0.0.1'));
    }, skip: _productionSkip);
  });

  group('tokens', () {
    test(
      'the ID token of the provider goes as Authorization: Bearer',
      () async {
        tokens[app.name] = 'id-token-1';
        await functionsOf(app).httpsCallable('echo').call();
        expect(server.requests.single.bearer, 'id-token-1');
      },
    );

    test('without a signed-in user the call goes without the header', () async {
      await functionsOf(app).httpsCallable('echo').call();
      expect(server.requests.single.header('authorization'), isNull);
    });

    test('the FCM token of messagingTokenFor goes as '
        'Firebase-Instance-ID-Token', () async {
      messagingTokens[app.name] = 'fcm-token-1';
      await functionsOf(app).httpsCallable('echo').call();
      expect(
        server.requests.single.header('firebase-instance-id-token'),
        'fcm-token-1',
      );
    });

    test('without an FCM token the call goes without the header', () async {
      await functionsOf(app).httpsCallable('echo').call();
      expect(
        server.requests.single.header('firebase-instance-id-token'),
        isNull,
      );
    });

    test('the App Check token of firebase_app_check goes as '
        'X-Firebase-AppCheck', () async {
      final FirebaseApp checked = await newApp();
      appChecks[checked.name] = flutterFireAppCheck('app-check-1');
      await functionsOf(checked).httpsCallable('echo').call();
      expect(
        server.requests.single.header('x-firebase-appcheck'),
        'app-check-1',
      );
    });

    test('limitedUseAppCheckToken asks the provider for a limited-use '
        'token', () async {
      final FirebaseApp checked = await newApp();
      appChecks[checked.name] = LimitedUseAppCheck('session', 'limited');
      final FirebaseFunctions functions = functionsOf(checked);
      await functions.httpsCallable('echo').call();
      await functions
          .httpsCallable(
            'echo',
            options: HttpsCallableOptions(limitedUseAppCheckToken: true),
          )
          .call();
      expect(
        server.requests.map((Recorded r) => r.header('x-firebase-appcheck')),
        <String?>['session', 'limited'],
      );
    });

    test('FlutterFireLimitedUseAppCheckProvider gives the limited-use token '
        'of firebase_app_check, and its failure never becomes the session '
        'token', () async {
      final FirebaseApp checked = await newApp();
      int limitedCalls = 0;
      bool failLimited = false;
      appChecks[checked.name] = FlutterFireLimitedUseAppCheckProvider(
        getToken: (bool forceRefresh) async => 'session-token',
        onTokenChange: const Stream<String?>.empty(),
        getLimitedUseToken: () async {
          limitedCalls++;
          if (failLimited) {
            throw StateError('attestation failed');
          }
          return 'limited-$limitedCalls';
        },
      );
      final FirebaseFunctions functions = functionsOf(checked);
      final HttpsCallableOptions limited = HttpsCallableOptions(
        limitedUseAppCheckToken: true,
      );
      await functions.httpsCallable('echo', options: limited).call();
      await functions.httpsCallable('echo', options: limited).call();
      await functions.httpsCallable('echo').call();
      failLimited = true;
      await functions.httpsCallable('echo', options: limited).call();

      final List<String?> sent = server.requests
          .map((Recorded r) => r.header('x-firebase-appcheck'))
          .toList();
      expect(sent.take(3), <String?>[
        'limited-1',
        'limited-2',
        'session-token',
      ]);
      expect(sent.last, isNot('session-token'));
      expect(limitedCalls, 3);
    });

    test(
      'without an App Check provider there is no App Check header',
      () async {
        await functionsOf(app).httpsCallable('echo').call();
        expect(server.requests.single.header('x-firebase-appcheck'), isNull);
      },
    );
  });

  group('errors', () {
    const Map<String, (String, int)> codes = <String, (String, int)>{
      'cancelled': ('CANCELLED', 499),
      'unknown': ('UNKNOWN', 500),
      'invalid-argument': ('INVALID_ARGUMENT', 400),
      'deadline-exceeded': ('DEADLINE_EXCEEDED', 504),
      'not-found': ('NOT_FOUND', 404),
      'already-exists': ('ALREADY_EXISTS', 409),
      'permission-denied': ('PERMISSION_DENIED', 403),
      'resource-exhausted': ('RESOURCE_EXHAUSTED', 429),
      'failed-precondition': ('FAILED_PRECONDITION', 400),
      'aborted': ('ABORTED', 409),
      'out-of-range': ('OUT_OF_RANGE', 400),
      'unimplemented': ('UNIMPLEMENTED', 501),
      'internal': ('INTERNAL', 500),
      'unavailable': ('UNAVAILABLE', 503),
      'data-loss': ('DATA_LOSS', 500),
      'unauthenticated': ('UNAUTHENTICATED', 401),
    };

    test(
      'an HttpsError arrives as FlutterFire\'s FirebaseFunctionsException '
      'with its code, message and details, for each of the 16 codes',
      () async {
        for (final MapEntry<String, (String, int)> entry in codes.entries) {
          final (String status, int httpStatus) = entry.value;
          server.answers['f'] = Fails(
            status,
            httpStatus,
            'msg ${entry.key}',
            <String, Object?>{'why': entry.key},
          );
          try {
            await functionsOf(app).httpsCallable('f').call();
            fail('${entry.key}: the call completed');
          } on FirebaseFunctionsException catch (e) {
            expect(e.code, entry.key);
            expect(e.plugin, 'firebase_functions');
            expect(e.message, 'msg ${entry.key}');
            expect(e.details, <String, Object?>{'why': entry.key});
          }
        }
      },
    );

    test('a timeout is deadline-exceeded', () async {
      server.answers['slow'] = const Hangs();
      await expectLater(
        functionsOf(app)
            .httpsCallable(
              'slow',
              options: HttpsCallableOptions(
                timeout: const Duration(milliseconds: 50),
              ),
            )
            .call(),
        throwsFunctionsCode('deadline-exceeded'),
      );
    });

    test('the timeout is read at each call', () async {
      server.answers['slow'] = const Hangs();
      final HttpsCallable callable = functionsOf(app).httpsCallable('slow');
      callable.delegate.options.timeout = const Duration(milliseconds: 20);
      await expectLater(
        callable.call(),
        throwsFunctionsCode('deadline-exceeded'),
      );
    });

    test('a zero timeout or a value the protocol cannot carry is '
        'invalid-argument', () async {
      await expectLater(
        functionsOf(app)
            .httpsCallable(
              'echo',
              options: HttpsCallableOptions(timeout: Duration.zero),
            )
            .call(),
        throwsFunctionsCode('invalid-argument'),
      );
      await expectLater(
        functionsOf(app).httpsCallable('echo').call(double.nan),
        throwsFunctionsCode('invalid-argument'),
      );
      expect(server.requests, isEmpty);
    });

    test('a deleted app is firebase_core\'s no-app', () async {
      final FirebaseApp gone = await newApp();
      final FirebaseFunctions functions = functionsOf(gone);
      await gone.delete();
      await expectLater(
        functions.httpsCallable('echo').call(),
        throwsA(
          isA<FirebaseException>().having(
            (FirebaseException e) => e.code,
            'code',
            'no-app',
          ),
        ),
      );
    });
  });

  group('streams', () {
    test('chunks, then the result, as Chunk and Result', () async {
      server.answers['s'] = Streams(
        <Object?>[1, 'two'],
        result: <String, Object?>{'final': true},
      );
      final List<StreamResponse<Object?, Object?>> events =
          await functionsOf(app).httpsCallable('s').stream<Object?, Object?>(
            <String, Object?>{'n': 3},
          ).toList();

      expect(events, hasLength(3));
      expect((events[0] as Chunk<Object?, Object?>).partialData, 1);
      expect((events[1] as Chunk<Object?, Object?>).partialData, 'two');
      expect(
        (events[2] as Result<Object?, Object?>).result.data,
        <String, Object?>{'final': true},
      );
      final Recorded request = server.requests.single;
      expect(request.header('accept'), 'text/event-stream');
      expect(request.data, <String, Object?>{'n': 3});
    });

    test('an error answer ends the stream with its code', () async {
      server.answers['s'] = const Fails('PERMISSION_DENIED', 403, 'no', 7);
      await expectLater(
        functionsOf(app).httpsCallable('s').stream<Object?, Object?>().toList(),
        throwsA(
          isFunctionsCode(
            'permission-denied',
          ).having((FirebaseFunctionsException e) => e.details, 'details', 7),
        ),
      );
    });

    test('nothing is sent before the stream is listened to', () async {
      final Stream<Object?> stream = functionsOf(
        app,
      ).httpsCallable('s').stream<Object?, Object?>();
      await pumpEventQueue();
      expect(server.requests, isEmpty);
      await stream.toList();
      expect(server.requests, hasLength(1));
    });

    test('webAbortSignal Abort ends the stream with cancelled before '
        'anything is sent', () async {
      final HttpsCallable callable = functionsOf(app).httpsCallable(
        's',
        options: HttpsCallableOptions(webAbortSignal: Abort('left')),
      );
      await expectLater(
        callable.stream<Object?, Object?>().toList(),
        throwsFunctionsCode('cancelled'),
      );
      expect(server.requests, isEmpty);
    });

    test('webAbortSignal TimeLimit ends the stream with cancelled while '
        'chunks still arrive', () async {
      final Streams live = Streams(<Object?>['first'], live: true);
      server.answers['s'] = live;
      final HttpsCallable callable = functionsOf(app).httpsCallable(
        's',
        options: HttpsCallableOptions(
          webAbortSignal: Any(<AbortSignal>[
            TimeLimit(const Duration(seconds: 30)),
            TimeLimit(const Duration(milliseconds: 200)),
          ]),
        ),
      );
      final List<Object?> chunks = <Object?>[];
      final Completer<Object> failed = Completer<Object>();
      callable.stream<Object?, Object?>().listen(
        (StreamResponse<Object?, Object?> event) =>
            chunks.add((event as Chunk<Object?, Object?>).partialData),
        onError: failed.complete,
      );
      for (int i = 0; i < 3; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        send(live, i);
      }
      expect(await failed.future, isFunctionsCode('cancelled'));
      expect(chunks, <Object?>['first', 0, 1, 2]);
    });

    test('after a cancel of the subscription nothing more arrives and no '
        'error, but the request goes on: cloud_functions listens through '
        'asBroadcastStream() without onCancel', () async {
      final Streams live = Streams(<Object?>['first'], live: true);
      server.answers['s'] = live;
      final List<Object?> events = <Object?>[];
      final Completer<void> first = Completer<void>();
      final StreamSubscription<StreamResponse<Object?, Object?>> subscription =
          functionsOf(app).httpsCallable('s').stream<Object?, Object?>().listen(
            (StreamResponse<Object?, Object?> event) {
              events.add(event);
              first.complete();
            },
            onError: (Object e) => fail('error $e'),
          );
      await first.future;
      await subscription.cancel();
      send(live, 'late');
      await pumpEventQueue();
      expect(events, hasLength(1));
      expect(
        live.body!.hasListener,
        isTrue,
        reason:
            'the response is still read: the cancel did not reach the '
            'platform stream',
      );
      finish(live, 'end');
    });

    test('an invalid name ends the stream with invalid-argument', () async {
      await expectLater(
        functionsOf(
          app,
        ).httpsCallable('a b').stream<Object?, Object?>().toList(),
        throwsFunctionsCode('invalid-argument'),
      );
    });
  });
}
