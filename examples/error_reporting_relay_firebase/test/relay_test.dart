import 'dart:async';
import 'dart:convert';

import 'package:error_reporting_relay_firebase/error_reporting_relay_firebase.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:relay_function/relay_function.dart' show BadSetting;
import 'package:relay_guard/relay_guard.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

const String secret = 'SECRETMARKER-token';

const Map<String, String> settings = <String, String>{
  'GCLOUD_PROJECT': 'demo-test',
  'PROJECT_NUMBER': '123',
  'SERVICES': 'notes-desktop',
};

final String event = jsonEncode(const <String, Object?>{
  'message': 'boom',
  'serviceContext': <String, Object?>{'service': 'notes-desktop'},
});

class FakeVerifier implements CallerVerifier {
  @override
  Future<String> appIdOf(String token) async =>
      token == 'app' ? '1:1:web:a' : throw const CallerRejected('no');

  @override
  Future<String> uidOf(String token) async =>
      token == 'user' ? 'u' : throw const CallerRejected('no');
}

/// What the server refuses the body for.
int? refused;

final List<String> logs = <String>[];
final List<http.Request> sent = <http.Request>[];
FutureOr<http.Response> Function(http.Request) upstream = (_) =>
    http.Response('', 204);

Handler relay({
  Map<String, String> extra = const <String, String>{},
  CallerVerifier? verifier,
  Future<String> Function({bool forceRefresh})? token,
}) => firebaseErrorRelay(
  environment: <String, String>{...settings, ...extra},
  accessToken: token ?? ({bool forceRefresh = false}) async => secret,
  verifier: (String _) => verifier ?? FakeVerifier(),
  log: logs.add,
  // Stands for the server's: the socket tests of relay_function have the real one.
  readBody: (Request request) async =>
      (bytes: refused == null ? utf8.encode(event) : null, refusal: refused),
  client: MockClient((http.Request request) async {
    sent.add(request);
    return upstream(request);
  }),
);

Request post({String? app = 'app', String? user = 'user'}) => Request(
  'POST',
  Uri.parse('http://localhost/errors'),
  headers: <String, String>{
    'content-type': 'application/json',
    'x-firebase-appcheck': ?app,
    'authorization': ?(user == null ? null : 'Bearer $user'),
  },
  // Nobody may read it here.
  body: Stream<List<int>>.error(StateError('read')),
);

Future<int> status(Handler handler, Request request) async =>
    (await handler(request)).statusCode;

Matcher bad(String name) =>
    throwsA(isA<BadSetting>().having((BadSetting e) => e.name, 'name', name));

void main() {
  setUp(() {
    refused = null;
    logs.clear();
    sent.clear();
    upstream = (_) => http.Response('', 204);
  });

  test('a request with both tokens is forwarded', () async {
    final Response answer = await relay()(post());
    expect(answer.statusCode, 204);
    expect(sent, hasLength(1));
  });

  test('by default both App Check and a user are required', () async {
    final Handler handler = relay();
    expect(await status(handler, post(app: null)), 401);
    expect(await status(handler, post(app: 'other')), 401);
    expect(await status(handler, post(user: null)), 401);
    expect(await status(handler, post(user: 'other')), 401);
    expect(sent, isEmpty);
  });

  test('REQUIRE_USER=false allows no user, never a wrong one', () async {
    final Handler handler = relay(
      extra: <String, String>{'REQUIRE_USER': 'false'},
    );
    expect(await status(handler, post(user: null)), 204);
    expect(await status(handler, post(user: 'other')), 401);
    expect(await status(handler, post(app: null)), 401);
  });

  test('nothing turns App Check off', () async {
    final Handler handler = relay(
      extra: <String, String>{
        'REQUIRE_APP_CHECK': 'false',
        'HOST': '127.0.0.1',
        'FUNCTIONS_EMULATOR': 'true',
      },
    );
    expect(await status(handler, post(app: null)), 401);
    expect(sent, isEmpty);
  });

  test('a missing or wrong setting names the variable', () {
    for (final String name in settings.keys) {
      expect(() => relay(extra: <String, String>{name: ' '}), bad(name));
    }
    for (final (String name, String value) in const <(String, String)>[
      ('PROJECT_NUMBER', 'x1'),
      ('REQUIRE_USER', 'no'),
      ('SERVICES', ','),
      ('APP_SERVICES', ''),
      ('APP_SERVICES', 'notes-desktop'),
      ('APP_SERVICES', 'a@b@c'),
      ('APP_SERVICES', '@b'),
    ]) {
      expect(() => relay(extra: <String, String>{name: value}), bad(name));
    }
  });

  test('APP_SERVICES holds', () async {
    final Handler other = relay(
      extra: <String, String>{'APP_SERVICES': 'notes-desktop@1:1:web:b'},
    );
    expect(await status(other, post()), 422);
    final Handler own = relay(
      extra: <String, String>{'APP_SERVICES': 'notes-desktop@1:1:web:a'},
    );
    expect(await status(own, post()), 204);
    expect(sent, hasLength(1));
  });

  test(
    'the access token goes to Google and to no answer or log line',
    () async {
      final List<Response> answers = <Response>[];
      final Handler handler = relay();
      answers.add(await handler(post()));
      expect(sent.single.headers['authorization'], 'Bearer $secret');
      upstream = (http.Request r) =>
          throw http.ClientException('${r.headers}', r.url);
      answers.add(await handler(post()));
      upstream = (http.Request r) {
        return http.Response(secret, 403);
      };
      answers.add(await handler(post()));
      answers.add(
        await relay(
          token: ({bool forceRefresh = false}) async =>
              throw StateError(secret),
        )(post()),
      );
      expect(answers.map((Response r) => r.statusCode), <int>[
        204,
        503,
        503,
        503,
      ]);
      for (final Response answer in answers) {
        expect(
          '${answer.headers} ${await answer.readAsString()}',
          isNot(contains('SECRETMARKER')),
        );
      }
      expect(logs.join('\n'), isNot(contains('SECRETMARKER')));
    },
  );

  test('a body the server refuses is never forwarded', () async {
    for (final int code in <int>[400, 408, 413, 504]) {
      refused = code;
      expect(await status(relay(), post()), code);
    }
    expect(sent, isEmpty);
  });
}
