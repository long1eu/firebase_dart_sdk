// Through a relay, the ID token of a request is that of the user the event was recorded for, or none: an event
// that waits in the queue while the signed-in user changes is not sent with the new user's token.

import 'dart:async';
import 'dart:convert';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_error_reporting_dart/firebase_error_reporting_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

import 'fakes.dart';

/// An auth provider whose user the test changes. Its token names the user and the [generation], which a
/// refresh raises.
class _Auth extends AuthTokenProvider {
  String? user;
  int generation = 1;
  int calls = 0;

  /// When set, `getAccessToken` answers only once it completes.
  Completer<void>? gate;

  /// When set, the token given, whoever is signed in.
  String? fixedToken;

  static String tokenOf(String user, [int generation = 1]) =>
      'token-of-$user-$generation';

  @override
  Future<IdTokenResult> getAccessToken({required bool forceRefresh}) async {
    calls++;
    await gate?.future;
    final String? fixed = fixedToken;
    if (fixed != null) {
      return IdTokenResult(fixed);
    }
    final String? current = user;
    if (current == null) {
      throw const FirebaseNoSignedInUserException('No user.');
    }
    return IdTokenResult(tokenOf(current, generation));
  }

  @override
  String? get uid => user;

  final StreamController<AuthTokenChange> changes =
      StreamController<AuthTokenChange>.broadcast();

  @override
  Stream<AuthTokenChange> get onTokenChanged => changes.stream;
}

/// A relay that takes only requests with an ID token: without one it answers [refusal].
class _SignInRelay {
  _SignInRelay({this.refusal = 401});

  final int refusal;
  final List<Received> requests = <Received>[];

  late final http.Client client = MockClient((http.Request request) async {
    requests.add(
      Received(
        request.url,
        request.headers,
        jsonDecode(request.body) as Map<String, Object?>,
      ),
    );
    return request.headers.containsKey('authorization')
        ? http.Response('{}', 200)
        : http.Response('sign in first', refusal);
  });
}

/// A store that keeps the state as the text of its JSON, as a file or `localStorage` does, through the public
/// API only.
class _TextStore implements ErrorReportingStore {
  String? text;

  /// How many of the next loads throw.
  int failingLoads = 0;

  @override
  Future<ErrorReportingState> load() async {
    if (failingLoads > 0) {
      failingLoads--;
      throw StateError('busy');
    }
    final String? saved = text;
    return saved == null
        ? ErrorReportingState.empty
        : ErrorReportingState.fromJson(jsonDecode(saved));
  }

  @override
  Future<void> save(ErrorReportingState state) async {
    text = jsonEncode(state.toJson());
  }
}

final Uri _relayUrl = Uri.parse('https://relay.example/report');

String? _authorization(Received request) => request.headers['authorization'];

String _header(Received request) => request.message.split('\n').first;

String? _contextUser(Received request) =>
    (request.body['context'] as Map<String, Object?>?)?['user'] as String?;

/// A token in the shape of a Firebase ID token (not signed) for [sub].
String _firebaseIdToken(String sub) {
  String part(Map<String, Object?> json) =>
      base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');
  return '${part(<String, Object?>{'alg': 'RS256'})}.'
      '${part(<String, Object?>{
        'sub': sub,
        'firebase': <String, Object?>{'sign_in_provider': 'password'},
      })}.'
      'c2lnbmF0dXJl';
}

void main() {
  late FirebaseApp app;
  late _Auth auth;
  late List<ReporterDiagnostic> diagnostics;
  final List<ErrorReporter> reporters = <ErrorReporter>[];

  setUp(() {
    app = newApp();
    auth = _Auth();
    app.authProvider = auth;
    diagnostics = <ReporterDiagnostic>[];
  });

  tearDown(() async {
    for (final ErrorReporter reporter in reporters) {
      await reporter.close();
    }
    reporters.clear();
  });

  ErrorReporter reporterOn(
    http.Client client, {
    ErrorReportingStore? store,
    BeforeSend? beforeSend,
    ErrorReportingTransport? transport,
  }) {
    final ErrorReporter reporter = ErrorReporter(
      app,
      service: 'notes',
      transport: transport ?? ErrorReportingTransport.relay(_relayUrl),
      store: store,
      beforeSend: beforeSend,
      httpClient: client,
      // Nothing leaves before the test flushes.
      options: const ErrorReporterOptions(sendDelay: Duration(hours: 1)),
      onDiagnostic: diagnostics.add,
    );
    reporters.add(reporter);
    return reporter;
  }

  List<ReporterDiagnosticKind> kinds() => <ReporterDiagnosticKind>[
    for (final ReporterDiagnostic diagnostic in diagnostics) diagnostic.kind,
  ];

  group('the ID token of a queued event', () {
    test('an event waiting while another user signs in goes without a token, '
        "and the new user's event with theirs", () async {
      auth.user = 'uid-a';
      // The relay is down for the first attempt.
      final Server server = Server(<int>[503, 200]);
      final ErrorReporter reporter = reporterOn(server.client);
      await reporter.setUser('customer-a');
      await reporter.recordError(StateError('first'), appStack);
      await reporter.flush();
      expect(_authorization(server.requests.single), 'Bearer token-of-uid-a-1');
      expect(reporter.pendingCount, 1);

      auth.user = 'uid-b';
      await reporter.setUser('customer-b');
      await reporter.recordError(StateError('second'), appStack);
      await reporter.flush();

      expect(server.requests, hasLength(3));
      final Received first = server.requests[1];
      expect(_header(first), contains('first'));
      expect(_contextUser(first), 'customer-a');
      expect(first.headers.keys, isNot(contains('authorization')));
      final Received second = server.requests[2];
      expect(_header(second), contains('second'));
      expect(_contextUser(second), 'customer-b');
      expect(_authorization(second), 'Bearer token-of-uid-b-1');
      expect(reporter.pendingCount, 0);
    });

    test(
      'an event waiting while its user signs out goes without a token',
      () async {
        auth.user = 'uid-a';
        final Server server = Server(<int>[503, 200]);
        final ErrorReporter reporter = reporterOn(server.client);
        await reporter.recordError(StateError('first'), appStack);
        await reporter.flush();
        expect(
          _authorization(server.requests.single),
          'Bearer token-of-uid-a-1',
        );

        auth.user = null;
        final int asked = auth.calls;
        await reporter.flush();

        expect(server.requests, hasLength(2));
        expect(_header(server.requests[1]), contains('first'));
        expect(
          server.requests[1].headers.keys,
          isNot(contains('authorization')),
        );
        expect(auth.calls, asked, reason: 'no token is asked for the event');
        expect(reporter.pendingCount, 0);
      },
    );

    test('an event recorded while nobody was signed in goes without a token '
        'after a sign-in', () async {
      final Server server = Server();
      final ErrorReporter reporter = reporterOn(server.client);
      await reporter.recordError(StateError('first'), appStack);

      auth.user = 'uid-a';
      await reporter.recordError(StateError('second'), appStack);
      await reporter.flush();

      expect(server.requests, hasLength(2));
      expect(_header(server.requests[0]), contains('first'));
      expect(server.requests[0].headers.keys, isNot(contains('authorization')));
      expect(_header(server.requests[1]), contains('second'));
      expect(_authorization(server.requests[1]), 'Bearer token-of-uid-a-1');
    });

    test('an event recorded before the provider announces its first user '
        'goes without a token: the announcement is not taken for a restored '
        'session', () async {
      final Server server = Server();
      final ErrorReporter reporter = reporterOn(server.client);
      await reporter.recordError(StateError('first'), appStack);

      // The provider cannot say whether this user was restored or has just signed in.
      auth.user = 'uid-a';
      auth.changes.add(const AuthTokenChange('placeholder'));
      await Future<void>.delayed(Duration.zero);
      await reporter.flush();

      expect(_header(server.requests.single), contains('first'));
      expect(
        server.requests.single.headers.keys,
        isNot(contains('authorization')),
      );
    });

    test('the user is the one signed in when the error is recorded, not when '
        'the store has been read', () async {
      final Server server = Server();
      final ErrorReporter reporter = reporterOn(server.client);
      // Not awaited: the reporter still reads its store.
      final Future<void> recorded = reporter.recordError(
        StateError('first'),
        appStack,
      );
      auth.user = 'uid-a';
      await recorded;
      await reporter.flush();

      expect(
        server.requests.single.headers.keys,
        isNot(contains('authorization')),
      );
    });

    test('the same user after a token refresh sends the new token', () async {
      auth.user = 'uid-a';
      final Server server = Server(<int>[503, 200]);
      final ErrorReporter reporter = reporterOn(server.client);
      await reporter.recordError(StateError('first'), appStack);
      await reporter.flush();
      expect(_authorization(server.requests.single), 'Bearer token-of-uid-a-1');

      auth.generation = 2;
      await reporter.flush();

      expect(server.requests, hasLength(2));
      expect(_authorization(server.requests[1]), 'Bearer token-of-uid-a-2');
      expect(reporter.pendingCount, 0);
    });

    test(
      'the same user who signed out and in again sends their token',
      () async {
        auth.user = 'uid-a';
        final Server server = Server(<int>[503, 200]);
        final ErrorReporter reporter = reporterOn(server.client);
        await reporter.recordError(StateError('first'), appStack);
        await reporter.flush();

        auth.user = null;
        auth
          ..user = 'uid-a'
          ..generation = 3;
        await reporter.flush();

        expect(_authorization(server.requests[1]), 'Bearer token-of-uid-a-3');
      },
    );

    for (final (String name, String? fixed) in <(String, String?)>[
      ('the token of the new user', null),
      ('the token of the first user', 'token-of-uid-a-1'),
    ]) {
      test('a switch of user while the token is fetched: $name is not '
          'sent', () async {
        auth
          ..user = 'uid-a'
          ..gate = Completer<void>()
          ..fixedToken = fixed;
        final Server server = Server();
        final ErrorReporter reporter = reporterOn(server.client);
        await reporter.recordError(StateError('first'), appStack);
        final int asked = auth.calls;
        final Future<void> flushed = reporter.flush();
        while (auth.calls == asked) {
          await Future<void>.delayed(Duration.zero);
        }
        expect(server.requests, isEmpty);

        auth.user = 'uid-b';
        auth.gate!.complete();
        await flushed;

        expect(_header(server.requests.single), contains('first'));
        expect(
          server.requests.single.headers.keys,
          isNot(contains('authorization')),
        );
      });
    }

    test('a Firebase ID token that names another user is not sent', () async {
      auth
        ..user = 'uid-a'
        ..fixedToken = _firebaseIdToken('uid-b');
      final Server server = Server();
      final ErrorReporter reporter = reporterOn(server.client);
      await reporter.recordError(StateError('first'), appStack);
      await reporter.recordError(StateError('second'), appStack);
      await reporter.flush();
      expect(server.requests, hasLength(2));
      expect(server.requests[0].headers.keys, isNot(contains('authorization')));

      // And one that names the user is.
      final String own = _firebaseIdToken('uid-a');
      auth.fixedToken = own;
      await reporter.recordError(StateError('third'), appStack);
      await reporter.flush();
      expect(_authorization(server.requests[2]), 'Bearer $own');
    });

    test('a changed copy from beforeSend keeps the user it was recorded '
        'for', () async {
      auth.user = 'uid-a';
      final Server server = Server();
      final ErrorReporter reporter = reporterOn(
        server.client,
        beforeSend: (ErrorEvent event) =>
            event.copyWith(message: 'changed\n${event.message}'),
      );
      await reporter.recordError(StateError('first'), appStack);
      await reporter.recordError(StateError('second'), appStack);
      auth.user = 'uid-b';
      await reporter.recordError(StateError('third'), appStack);
      await reporter.flush();

      expect(
        <String?>[
          for (final Received request in server.requests)
            _authorization(request),
        ],
        <String?>[null, null, 'Bearer token-of-uid-b-1'],
      );
      expect(_header(server.requests[0]), 'changed');
    });

    test('a context a program makes itself carries no user: the relay sends '
        'no ID token with it', () async {
      auth.user = 'uid-a';
      final Server server = Server();
      final int asked = auth.calls;
      final SendResult result = await ErrorReportingTransport.relay(_relayUrl)
          .send(
            ErrorEvent(eventTime: DateTime.utc(2026, 12, 25), message: 'm'),
            TransportContext(app: app, client: server.client, service: 's'),
          );
      expect(result, isA<Delivered>());
      expect(
        server.requests.single.headers.keys,
        isNot(contains('authorization')),
      );
      expect(auth.calls, asked);
    });
  });

  group('the user of an event in the store', () {
    test('after a restart, an event goes with the token of the user it was '
        'recorded for when that user is signed in', () async {
      final _TextStore store = _TextStore();
      auth.user = 'uid-a';
      final Server down = Server(<int>[503]);
      final ErrorReporter first = reporterOn(down.client, store: store);
      await first.setUser('customer-a');
      await first.recordError(StateError('first'), appStack);
      await first.close();
      expect(_authorization(down.requests.single), 'Bearer token-of-uid-a-1');
      final Map<String, Object?> saved =
          jsonDecode(store.text!) as Map<String, Object?>;
      expect(
        ((saved['queue']! as List<Object?>).single!
            as Map<String, Object?>)['authUid'],
        'uid-a',
      );

      final Server server = Server();
      final ErrorReporter second = reporterOn(server.client, store: store);
      await second.flush();

      final Received request = server.requests.single;
      expect(_header(request), contains('first'));
      expect(_authorization(request), 'Bearer token-of-uid-a-1');
      expect(
        jsonEncode(request.body),
        isNot(anyOf(contains('uid-a'), contains('authUid'))),
        reason: 'the uid is kept beside the event, never sent in it',
      );
      expect(second.pendingCount, 0);
    });

    test('after a restart, an event goes without a token when another user '
        'is signed in', () async {
      final _TextStore store = _TextStore();
      auth.user = 'uid-a';
      final Server down = Server(<int>[503]);
      final ErrorReporter first = reporterOn(down.client, store: store);
      await first.recordError(StateError('first'), appStack);
      await first.close();
      expect(first.pendingCount, 1);

      auth.user = 'uid-b';
      final Server server = Server();
      final ErrorReporter second = reporterOn(server.client, store: store);
      await second.recordError(StateError('second'), appStack);
      await second.flush();

      expect(server.requests, hasLength(2));
      expect(_header(server.requests[0]), contains('first'));
      expect(server.requests[0].headers.keys, isNot(contains('authorization')));
      expect(_header(server.requests[1]), contains('second'));
      expect(_authorization(server.requests[1]), 'Bearer token-of-uid-b-1');
    });

    test('an event of a store written without users goes without a '
        'token', () async {
      // What a version that kept no user with its events wrote.
      final _TextStore store = _TextStore()
        ..text = jsonEncode(<String, Object?>{
          'version': 1,
          'user': 'customer-a',
          'queue': <Object?>[
            <String, Object?>{
              'eventTime': DateTime.now().toUtc().toIso8601String(),
              'message': 'StateError: Bad state: old\n$appStack',
              'user': 'customer-a',
            },
          ],
        });
      auth.user = 'uid-a';
      final Server server = Server();
      final ErrorReporter reporter = reporterOn(server.client, store: store);
      await reporter.recordError(StateError('new'), appStack);
      await reporter.flush();

      expect(server.requests, hasLength(2));
      expect(_header(server.requests[0]), contains('old'));
      expect(_contextUser(server.requests[0]), 'customer-a');
      expect(server.requests[0].headers.keys, isNot(contains('authorization')));
      expect(_header(server.requests[1]), contains('new'));
      expect(_authorization(server.requests[1]), 'Bearer token-of-uid-a-1');
    });

    test('a queue read back by setCollectionEnabled, after loads that failed, '
        'keeps the user of each event', () async {
      final _TextStore store = _TextStore();
      auth.user = 'uid-a';
      final ErrorReporter first = reporterOn(
        MockClient((_) async => http.Response('down', 503)),
        store: store,
      );
      await first.recordError(StateError('of a'), appStack);
      await first.close();
      expect(store.text, contains('"authUid":"uid-a"'));

      auth.user = 'uid-b';
      store.failingLoads = 2;
      final Server server = Server();
      final ErrorReporter second = reporterOn(server.client, store: store);
      await second.ready;
      expect(second.isCollectionEnabled, isFalse);
      await second.setCollectionEnabled(true);
      expect(store.text, contains('"authUid":"uid-a"'));
      await second.recordError(StateError('of b'), appStack);
      await second.flush();

      expect(server.requests, hasLength(2));
      expect(_header(server.requests[0]), contains('of a'));
      expect(_authorization(server.requests[0]), isNull);
      expect(_header(server.requests[1]), contains('of b'));
      expect(_authorization(server.requests[1]), 'Bearer token-of-uid-b-1');
    });

    test('the state keeps the user of each event through its JSON, and a '
        'state without them reads as before', () {
      final ErrorEvent event = ErrorEvent(
        eventTime: DateTime.utc(2026, 12, 25),
        message: 'm',
      );
      final Map<String, Object?> json = <String, Object?>{
        'version': 1,
        'queue': <Object?>[
          <String, Object?>{
            'eventTime': '2026-12-25T00:00:00.000Z',
            'message': 'm',
            'authUid': 'uid-a',
          },
          'not an event',
          <String, Object?>{
            'eventTime': '2026-12-25T00:00:00.000Z',
            'message': 'm',
          },
          <String, Object?>{
            'eventTime': '2026-12-25T00:00:00.000Z',
            'message': 'm',
            'authUid': 7,
          },
        ],
      };
      final ErrorReportingState state = ErrorReportingState.fromJson(json);
      expect(state.queue, <ErrorEvent>[event, event, event]);
      final List<Object?> written = state.toJson()['queue']! as List<Object?>;
      expect(
        <Object?>[
          for (final Object? item in written)
            (item! as Map<String, Object?>)['authUid'],
        ],
        <Object?>['uid-a', null, null],
      );
      expect(
        (written[1]! as Map<String, Object?>).containsKey('authUid'),
        isFalse,
      );
      expect(
        ErrorReportingState.fromJson(jsonDecode(jsonEncode(state.toJson()))),
        state,
      );
      expect(
        state,
        isNot(ErrorReportingState(queue: <ErrorEvent>[event, event, event])),
      );
      // Without users, the JSON is what it was.
      expect(
        ErrorReportingState(queue: <ErrorEvent>[event]).toJson(),
        <String, Object?>{
          'version': 1,
          'queue': <Object?>[
            <String, Object?>{
              'eventTime': '2026-12-25T00:00:00.000Z',
              'message': 'm',
            },
          ],
        },
      );
    });

    test(
      'the direct transport, which sends no ID token, stores no uid',
      () async {
        final _TextStore store = _TextStore();
        auth.user = 'uid-a';
        final Server down = Server(<int>[503]);
        final ErrorReporter reporter = reporterOn(
          down.client,
          store: store,
          transport: ErrorReportingTransport.directWithApiKey('some-api-key'),
        );
        await reporter.recordError(StateError('first'), appStack);
        await reporter.flush();

        expect(reporter.pendingCount, 1);
        expect(store.text, isNot(contains('uid-a')));
        expect(down.requests.single.url.queryParameters['key'], 'some-api-key');
        expect(
          down.requests.single.headers.keys,
          isNot(contains('authorization')),
        );
      },
    );
  });

  group('a relay that asks for sign-in', () {
    for (final int refusal in <int>[401, 403]) {
      test('a $refusal for an event whose user is gone drops it, and the '
          'events behind it are sent', () async {
        auth.user = 'uid-a';
        final _SignInRelay relay = _SignInRelay(refusal: refusal);
        final ErrorReporter reporter = reporterOn(relay.client);
        await reporter.recordError(StateError('first'), appStack);

        auth.user = 'uid-b';
        await reporter.recordError(StateError('second'), appStack);
        await reporter.recordError(StateError('third'), appStack);
        await reporter.flush();

        expect(
          <(String, String?)>[
            for (final Received request in relay.requests)
              (
                RegExp(r'Bad state: (\w+)').firstMatch(_header(request))![1]!,
                _authorization(request),
              ),
          ],
          <(String, String?)>[
            ('first', null),
            ('second', 'Bearer token-of-uid-b-1'),
            ('third', 'Bearer token-of-uid-b-1'),
          ],
        );
        expect(reporter.pendingCount, 0);
        expect(kinds(), <ReporterDiagnosticKind>[
          ReporterDiagnosticKind.eventRefused,
        ]);
        expect(diagnostics.single.message, contains('HTTP $refusal'));
        expect(diagnostics.single.message, contains('without an ID token'));
        expect(diagnostics.single.message, isNot(contains('uid-')));
      });
    }

    test('a 401 for an event recorded before the sign-in drops it, and the '
        "user's events are sent", () async {
      final _SignInRelay relay = _SignInRelay();
      final ErrorReporter reporter = reporterOn(relay.client);
      await reporter.recordError(StateError('first'), appStack);

      auth.user = 'uid-a';
      await reporter.recordError(StateError('second'), appStack);
      await reporter.flush();

      expect(relay.requests, hasLength(2));
      expect(relay.requests[0].headers.keys, isNot(contains('authorization')));
      expect(_authorization(relay.requests[1]), 'Bearer token-of-uid-a-1');
      expect(reporter.pendingCount, 0);
    });

    test('a 401 for an event whose user signed out drops it', () async {
      auth.user = 'uid-a';
      final _SignInRelay relay = _SignInRelay();
      final ErrorReporter reporter = reporterOn(relay.client);
      await reporter.recordError(StateError('first'), appStack);

      auth.user = null;
      await reporter.flush();

      expect(relay.requests, hasLength(1));
      expect(
        relay.requests.single.headers.keys,
        isNot(contains('authorization')),
      );
      expect(reporter.pendingCount, 0);
      expect(kinds(), <ReporterDiagnosticKind>[
        ReporterDiagnosticKind.eventRefused,
      ]);
    });

    test('a 401 while nobody was signed in at any time still pauses the '
        'queue', () async {
      final _SignInRelay relay = _SignInRelay();
      final ErrorReporter reporter = reporterOn(relay.client);
      await reporter.recordError(StateError('first'), appStack);
      await reporter.recordError(StateError('second'), appStack);
      await reporter.flush();

      expect(relay.requests, hasLength(1));
      expect(reporter.pendingCount, 2);
      expect(kinds(), <ReporterDiagnosticKind>[
        ReporterDiagnosticKind.sendFailed,
      ]);
    });

    test('a 401 for an event sent with the token of its user still pauses '
        'the queue', () async {
      auth.user = 'uid-a';
      final Server server = Server(<int>[401]);
      final ErrorReporter reporter = reporterOn(server.client);
      await reporter.recordError(StateError('first'), appStack);
      await reporter.recordError(StateError('second'), appStack);
      await reporter.flush();

      expect(server.requests, hasLength(1));
      expect(_authorization(server.requests.single), 'Bearer token-of-uid-a-1');
      expect(reporter.pendingCount, 2);
      expect(kinds(), <ReporterDiagnosticKind>[
        ReporterDiagnosticKind.sendFailed,
      ]);
    });
  });

  test('the App Check token goes with every event, whoever it was recorded '
      'for', () async {
    app.appCheckProvider = FakeAppCheck(
      const AppCheckTokenResult('app-check-token'),
    );
    auth.user = 'uid-a';
    final Server server = Server();
    final ErrorReporter reporter = reporterOn(server.client);
    await reporter.recordError(StateError('first'), appStack);
    auth.user = 'uid-b';
    await reporter.recordError(StateError('second'), appStack);
    await reporter.flush();

    expect(
      <String?>[
        for (final Received request in server.requests)
          request.headers['x-firebase-appcheck'],
      ],
      <String?>['app-check-token', 'app-check-token'],
    );
    expect(
      <String?>[
        for (final Received request in server.requests) _authorization(request),
      ],
      <String?>[null, 'Bearer token-of-uid-b-1'],
    );
  });
}
