// The port of a run that ended without an answer: it stays bound, so that no other program can
// take it and receive an answer that comes late (for Sign in with Apple, the ID token and the
// code); what a request to it gets; and when it is released. "Another program" is a real process
// (test/support/bind_port.dart).
//
// A presenter is shown the launch address, not the URL of the flow: where a test needs the URL
// (its state, to answer the run), the simulated browser fetches the launch address first.

@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow/src/loopback_server.dart'
    show maxHeldPorts, runOnLoopback;
import 'package:secure_flow/src/loopback_settings.dart';
import 'package:test/test.dart' hide test;

import 'at_once.dart';
import 'browser.dart';

/// Whether another process can bind [port] on [address].
Future<bool> _anotherProcessCanBind(
  int port, {
  String address = '127.0.0.1',
  bool shared = false,
}) async {
  final ProcessResult result = await Process.run(
    Platform.resolvedExecutable,
    <String>[
      'test/support/bind_port.dart',
      address,
      '$port',
      if (shared) 'shared',
    ],
  ).timeout(const Duration(seconds: 60));
  final String printed = (result.stdout as String).trim();
  if (printed == 'BOUND') {
    return true;
  }
  if (printed.startsWith('TAKEN')) {
    return false;
  }
  fail('bind_port.dart: "$printed" ${result.stderr}');
}

/// A port that was free a moment ago, for a flow with a fixed port.
Future<int> _freePort() async {
  final ServerSocket socket = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final int port = socket.port;
  await socket.close();
  return port;
}

final AppleRelay _relay = AppleRelay(
  servicesId: 'com.example.app.web',
  returnUrl: Uri.parse('https://apple-relay.example.com/apple'),
);

AppleWebFlow _apple() => AppleWebFlow(relay: _relay, hashedNonce: 'ab' * 32);

/// The form the relay's page posts for the authorization URL [shown] once the person is done at
/// Apple: to the port and the path of the state, with its secret.
Future<Answer> _relayPosts(Uri shown) {
  final List<String> state = shown.queryParameters['state']!.split('.');
  return postForm(
    Uri.parse('http://127.0.0.1:${state[0]}/${state[1]}'),
    <String, String>{
      'state': state[2],
      'id_token': 'THE.ID.TOKEN',
      'code': 'the-code',
    },
    origin: _relay.origin,
  );
}

int _portOf(Uri appleUrl) =>
    int.parse(appleUrl.queryParameters['state']!.split('.').first);

/// A flow whose authorization URL is its own redirect: a GET of it answers the run.
OAuthFlow _oauth({
  int port = 0,
  bool pkce = false,
  String extra = '',
  String state = 'the-state',
}) => OAuthFlow.authorization(
  providerId: 'oidc.fake',
  authorizationUrl: (String redirectUri) =>
      Uri.parse('$redirectUri/?state=$state$extra'),
  state: state,
  port: port,
  pkce: pkce,
);

/// Long enough for the simulated browser to fetch the launch address before the run gives up
/// (on macOS the check of the account starts `lsof`).
const Duration _givesUp = Duration(seconds: 2);

String? _refusal(Answer answer) =>
    answer.headers.value('x-secure-flow-refusal');

/// The error [future] ends with.
Future<Object> _errorOf(Future<Object?> future) => future.then<Object>(
  (Object? value) => fail('expected an error, got $value'),
  onError: (Object e) => e,
);

/// The statuses of [count] requests to a path of the port of [url] that no run answers: 404 from
/// a running flow, 400 from a hold.
Future<List<int>> _statuses(Uri url, {int count = 20}) async => <int>[
  for (int i = 0; i < count; i++)
    (await send('GET', url.replace(path: '/another', query: ''))).status,
];

/// A run on [port] that times out and leaves the port held for [hold], in the isolate it is
/// called in.
Future<void> _abandon(int port, Duration hold) async {
  try {
    await runOnLoopback<OAuthResult>(
      _oauth(port: port, state: 'state-of-another-isolate'),
      CallbackPresenter((Uri url) {}),
      timeout: const Duration(milliseconds: 100),
      hold: hold,
    );
  } on SecureFlowTimeout {
    // As expected.
  }
}

/// [_abandon] in an isolate that has ended when this completes.
Future<void> _abandonInAnotherIsolate(int port, Duration hold) =>
    Isolate.run(() => _abandon(port, hold));

/// Started as an isolate: a run on the port of [request] that goes on for its time, told to the
/// port of [request] with `shown` once its launch address is shown and `ended` when it is over.
Future<void> _runInAnotherIsolate(
  ({int port, Duration time, SendPort told}) request,
) async {
  try {
    await runOnLoopback<OAuthResult>(
      _oauth(port: request.port),
      CallbackPresenter((Uri url) => request.told.send('shown')),
      timeout: request.time,
      hold: Duration.zero,
    );
  } on SecureFlowTimeout {
    // As expected.
  }
  request.told.send('ended');
}

/// A flow on `localhost` and a fixed port, whose answer is a GET of its address with the state.
final class _LocalhostFlow extends SecureFlow<String> {
  const _LocalhostFlow(this._port);

  final int _port;

  @override
  SecureFlowPurpose get purpose => SecureFlowPurpose.codeEntry;

  @override
  List<SecurePresenterKind> get presenterKinds => SecurePresenterKind.values;

  @override
  SecureFlowHost get host => SecureFlowHost.localhost;

  @override
  int get port => _port;

  @override
  SecureAnswer get answer => const SecureAnswer.query(path: '/answer');

  @override
  Uri start(SecureFlowSession session) =>
      Uri.parse('${session.address}?state=${session.state}');

  @override
  String parse(Map<String, String> parameters, SecureFlowSession session) =>
      'done';
}

/// A flow whose failed page cannot be made: the hold of its port fails.
final class _NoFailedPageFlow extends SecureFlow<String> {
  const _NoFailedPageFlow();

  @override
  SecureFlowPurpose get purpose => SecureFlowPurpose.codeEntry;

  @override
  List<SecurePresenterKind> get presenterKinds => SecurePresenterKind.values;

  @override
  SecureFlowHost get host => SecureFlowHost.loopbackIPv4;

  @override
  SecureAnswer get answer => const SecureAnswer.form();

  @override
  Uri start(SecureFlowSession session) => Uri.parse(session.address);

  @override
  String parse(Map<String, String> parameters, SecureFlowSession session) => '';

  @override
  SecurePage get failedPage => throw StateError('no failed page');
}

void main() {
  test('the hold is long enough for a page left open: one hour', () {
    expect(SecureFlow.abandonedPortHold, const Duration(hours: 1));
  });

  group('Sign in with Apple, after the app gave up', () {
    test(
      'timeout: no other program can bind the port, and the late answer is refused',
      () async {
        late Uri launchAddress;
        late Uri shown;
        await expectLater(
          _apple().run(
            presenter: CallbackPresenter((Uri url) async {
              launchAddress = url;
              shown = await launch(url);
            }),
            timeout: _givesUp,
          ),
          throwsA(isA<SecureFlowTimeout>()),
        );
        expect(await _anotherProcessCanBind(_portOf(shown)), isFalse);
        // `shared: true`, which the server and the hold bind with, shares inside one process only.
        expect(
          await _anotherProcessCanBind(_portOf(shown), shared: true),
          isFalse,
        );
        expect(launchAddress.port, _portOf(shown));
        // The person finishes at Apple: the relay's form reaches the app, not another program.
        final Answer late = await _relayPosts(shown);
        expect(late.status, 400);
        expect(late.body, contains('Sign-in failed'));
        expect(late.body, isNot(contains('THE.ID.TOKEN')));
        expect(late.headers.value('cache-control'), 'no-store');
        expect(late.headers.value('x-frame-options'), 'DENY');
        expect(late.headers.value('content-security-policy'), isNotNull);
        // Still held after that request, and for every other one.
        expect(await _anotherProcessCanBind(_portOf(shown)), isFalse);
        final Answer other = await send(
          'GET',
          Uri.parse('http://127.0.0.1:${_portOf(shown)}/favicon.ico'),
        );
        expect(other.status, 400);
        // The launch address of the ended run is not answered either: no redirect, no state.
        final Answer relaunched = await send('GET', launchAddress);
        expect(relaunched.status, 400);
        expect(relaunched.headers.value(HttpHeaders.locationHeader), isNull);
        expect(
          relaunched.body,
          isNot(contains(shown.queryParameters['state']!.split('.').last)),
        );
      },
    );

    test(
      'a launch address that was never fetched is not answered after the run ended',
      () async {
        late Uri launchAddress;
        await expectLater(
          _apple().run(
            presenter: CallbackPresenter((Uri url) => launchAddress = url),
            timeout: const Duration(milliseconds: 200),
          ),
          throwsA(isA<SecureFlowTimeout>()),
        );
        expect(await _anotherProcessCanBind(launchAddress.port), isFalse);
        final Answer late = await send('GET', launchAddress);
        expect(late.status, 400);
        expect(late.body, contains('Sign-in failed'));
        expect(late.headers.value(HttpHeaders.locationHeader), isNull);
      },
    );

    test('cancel: the same', () async {
      late Uri shown;
      final Completer<void> cancel = Completer<void>();
      await expectLater(
        _apple().run(
          presenter: CallbackPresenter((Uri url) async {
            shown = await launch(url);
            cancel.complete();
          }),
          cancel: cancel.future,
        ),
        throwsA(isA<SecureFlowCancelled>()),
      );
      expect(await _anotherProcessCanBind(_portOf(shown)), isFalse);
      final Answer late = await _relayPosts(shown);
      expect(late.status, 400);
      expect(late.body, contains('Sign-in failed'));
    });

    test('a large late answer gets the page too', () async {
      late Uri shown;
      await expectLater(
        _apple().run(
          presenter: CallbackPresenter(
            (Uri url) async => shown = await launch(url),
          ),
          timeout: _givesUp,
        ),
        throwsA(isA<SecureFlowTimeout>()),
      );
      final List<String> state = shown.queryParameters['state']!.split('.');
      final Answer late = await postForm(
        Uri.parse('http://127.0.0.1:${state[0]}/${state[1]}'),
        <String, String>{'state': state[2], 'id_token': 'x' * 200000},
        origin: _relay.origin,
      );
      expect(late.status, 400);
      expect(late.body, contains('Sign-in failed'));
    });
  });

  group('a run that a request ended', () {
    test(
      'a second fetch of the launch address: the port is held, and the answer is not taken',
      () async {
        late Uri launchAddress;
        late Uri answer;
        await expectLater(
          _oauth().run(
            presenter: CallbackPresenter((Uri url) async {
              launchAddress = url;
              answer = await launch(url);
              await send('GET', url);
            }),
            timeout: const Duration(seconds: 10),
          ),
          throwsA(isA<SecureFlowRefused>()),
        );
        expect(await _anotherProcessCanBind(launchAddress.port), isFalse);
        final Answer late = await send('GET', answer);
        expect(late.status, 400);
        expect(late.body, contains('Sign-in failed'));
        final Answer relaunched = await send('GET', launchAddress);
        expect(relaunched.status, 400);
        expect(relaunched.headers.value(HttpHeaders.locationHeader), isNull);
      },
    );
  });

  group('a run that ended with an answer, or showed nothing', () {
    test('a result: the port is free at once', () async {
      late Uri shown;
      final OAuthResult result = await _oauth().run(
        presenter: CallbackPresenter((Uri url) {
          shown = url;
          unawaited(launch(url).then((Uri target) => send('GET', target)));
        }),
        timeout: const Duration(seconds: 10),
      );
      expect(result, isA<OAuthRedirect>());
      expect(await _anotherProcessCanBind(shown.port), isTrue);
    });

    test('an answer that fails for good: the port is free at once', () async {
      late Uri shown;
      await expectLater(
        _apple().run(
          presenter: CallbackPresenter((Uri url) {
            shown = url;
            unawaited(launch(url).then(_relayPosts));
          }),
          timeout: const Duration(seconds: 10),
        ),
        // 'THE.ID.TOKEN' is not a JWT of Apple.
        throwsA(isA<AppleWebFailure>()),
      );
      expect(await _anotherProcessCanBind(shown.port), isTrue);
    });

    test(
      'a URL that could not be built: nothing was shown, nothing is held',
      () async {
        final int port = await _freePort();
        await expectLater(
          _oauth(port: port, pkce: true, extra: '&code_challenge=mine').run(
            presenter: CallbackPresenter((Uri url) => fail('shown')),
            timeout: const Duration(seconds: 10),
          ),
          throwsArgumentError,
        );
        expect(await _anotherProcessCanBind(port), isTrue);
      },
    );
  });

  group('two runs on one fixed port', () {
    test('at once: the second fails at once with the error of a second bind, and the '
        'first completes with every request its own', () async {
      final int port = await _freePort();
      final Completer<Uri> shown = Completer<Uri>();
      final Future<OAuthResult> first = _oauth(port: port).run(
        presenter: CallbackPresenter(shown.complete),
        timeout: const Duration(seconds: 30),
      );
      // Started in the same turn as the first one, before it has bound anything.
      final Stopwatch watch = Stopwatch()..start();
      final Object atOnce = await _errorOf(
        _oauth(port: port, state: 'state-of-run-2').run(
          presenter: CallbackPresenter((Uri url) => fail('shown $url')),
          timeout: const Duration(seconds: 30),
        ),
      );
      final Uri launchAddress = await shown.future;
      // And one that starts while the first one waits for its answer.
      final Object later = await _errorOf(
        _oauth(port: port, state: 'state-of-run-3').run(
          presenter: CallbackPresenter((Uri url) => fail('shown $url')),
          timeout: const Duration(seconds: 30),
        ),
      );
      expect(watch.elapsed, lessThan(const Duration(seconds: 5)));
      // What a bind without `shared` of a port this process has bound throws.
      final Object plain = await _errorOf(
        ServerSocket.bind(InternetAddress.loopbackIPv4, port),
      );
      for (final Object error in <Object>[atOnce, later]) {
        expect(
          error,
          isA<SocketException>()
              .having((SocketException e) => e.port, 'port', port)
              .having(
                (SocketException e) => e.osError?.message,
                'message',
                (plain as SocketException).osError!.message,
              ),
        );
      }
      // Nothing of the port went to another server: the first run answers every request.
      expect(await _statuses(launchAddress), everyElement(404));
      await send('GET', await launch(launchAddress));
      expect(await first, isA<OAuthRedirect>());
      // The port is free for the next run, in this process and in any other.
      expect(await _anotherProcessCanBind(port), isTrue);
      final OAuthResult next = await _oauth(port: port).run(
        presenter: CallbackPresenter((Uri url) {
          unawaited(launch(url).then((Uri target) => send('GET', target)));
        }),
        timeout: const Duration(seconds: 30),
      );
      expect(next, isA<OAuthRedirect>());
    });

    test(
      'a run of another isolate has the port: the bind fails, and that run goes '
      'on',
      () async {
        final int port = await _freePort();
        final ReceivePort told = ReceivePort();
        final StreamIterator<Object?> messages = StreamIterator<Object?>(told);
        await Isolate.spawn(_runInAnotherIsolate, (
          port: port,
          time: const Duration(seconds: 6),
          told: told.sendPort,
        ));
        expect(await messages.moveNext(), isTrue);
        expect(messages.current, 'shown');
        final Object error = await _errorOf(
          _oauth(port: port).run(
            presenter: CallbackPresenter((Uri url) => fail('shown $url')),
            timeout: const Duration(seconds: 30),
          ),
        );
        expect(
          error,
          isA<SocketException>().having(
            (SocketException e) => e.port,
            'port',
            port,
          ),
        );
        // The run of the other isolate still answers everything.
        expect(
          await _statuses(Uri.parse('http://127.0.0.1:$port/')),
          everyElement(404),
        );
        expect(await messages.moveNext(), isTrue);
        expect(messages.current, 'ended');
        told.close();
      },
    );
  });

  group('what is not held', () {
    test(
      'a presenter that fails before anything fetched the launch address: nothing was '
      'shown',
      () async {
        late Uri shown;
        final Object error = await _errorOf(
          _oauth().run(
            presenter: CallbackPresenter((Uri url) {
              shown = url;
              throw StateError('no opener');
            }),
            timeout: const Duration(seconds: 10),
          ),
        );
        expect(error, isStateError);
        expect(await _anotherProcessCanBind(shown.port), isTrue);
      },
    );

    test('a presenter that fails after the launch address was fetched is '
        'held', () async {
      late Uri shown;
      final Object error = await _errorOf(
        _oauth().run(
          presenter: CallbackPresenter((Uri url) async {
            shown = url;
            await launch(url);
            throw StateError('the browser broke');
          }),
          timeout: const Duration(seconds: 10),
        ),
      );
      expect(error, isStateError);
      expect(await _anotherProcessCanBind(shown.port), isFalse);
      expect((await send('GET', shown)).status, 400);
    });

    test(
      'a hold that fails: the run ends with its own error, and the server is '
      'closed',
      () async {
        late Uri shown;
        final Object error = await _errorOf(
          const _NoFailedPageFlow().run(
            presenter: CallbackPresenter((Uri url) => shown = url),
            timeout: const Duration(milliseconds: 200),
          ),
        );
        // Not the StateError of the failed page.
        expect(error, isA<SecureFlowTimeout>());
        expect(await _anotherProcessCanBind(shown.port), isTrue);
      },
    );

    test('more than $maxHeldPorts abandoned runs: the oldest hold is '
        'released', () async {
      expect(maxHeldPorts, 4);
      final List<int> ports = <int>[];
      for (int i = 0; i <= maxHeldPorts; i++) {
        await expectLater(
          runOnLoopback<OAuthResult>(
            _oauth(),
            CallbackPresenter((Uri url) => ports.add(url.port)),
            timeout: const Duration(milliseconds: 100),
            hold: const Duration(minutes: 1),
          ),
          throwsA(isA<SecureFlowTimeout>()),
        );
        // The newest is held, whatever was held before.
        expect(await _anotherProcessCanBind(ports.last), isFalse);
      }
      expect(await _anotherProcessCanBind(ports.first), isTrue);
      for (final int port in ports.skip(1)) {
        expect(await _anotherProcessCanBind(port), isFalse, reason: '$port');
      }
    });
  });

  group('the page of a held port', () {
    test(
      'takes a late redirect out of the history, with a nonce of its own for '
      'each response',
      () async {
        late Uri shown;
        await expectLater(
          _oauth().run(
            presenter: CallbackPresenter((Uri url) => shown = url),
            timeout: const Duration(milliseconds: 200),
          ),
          throwsA(isA<SecureFlowTimeout>()),
        );
        final Uri late = shown.replace(
          path: '/',
          queryParameters: <String, String>{'code': 'c', 'state': 'the-state'},
        );
        final RegExp nonce = RegExp("script-src 'nonce-([^']+)'");
        final List<String> nonces = <String>[];
        for (int i = 0; i < 2; i++) {
          final Answer answer = await send('GET', late);
          expect(answer.status, 400);
          final String policy = answer.headers.value(
            'content-security-policy',
          )!;
          final String used = nonce.firstMatch(policy)!.group(1)!;
          expect(
            answer.body,
            contains(
              '<script nonce="$used">'
              'history.replaceState(null,"",location.pathname)</script>',
            ),
          );
          expect(answer.body, contains('<style nonce="$used">'));
          nonces.add(used);
        }
        expect(nonces.first, isNot(nonces.last));
        // Without a query there is nothing to take out, and no script.
        final Answer plain = await send(
          'GET',
          Uri.parse('http://127.0.0.1:${shown.port}/'),
        );
        expect(plain.status, 400);
        expect(plain.body, isNot(contains('<script')));
        expect(
          plain.headers.value('content-security-policy'),
          isNot(contains('script-src')),
        );
        // Nor for a form that comes late.
        final Answer posted = await postForm(late, <String, String>{'a': 'b'});
        expect(posted.body, isNot(contains('<script')));
      },
    );
  });

  group('the end of a hold', () {
    test('a hold of an isolate that has ended stops answering once a new run has the '
        'port, and keeps the port bound', () async {
      final int port = await _freePort();
      const Duration hold = Duration(seconds: 20);
      await _abandonInAnotherIsolate(port, hold);
      final Uri held = Uri.parse('http://127.0.0.1:$port/');
      expect(await _statuses(held, count: 3), everyElement(400));
      expect(await _anotherProcessCanBind(port), isFalse);

      late List<int> statuses;
      final OAuthResult result = await _oauth(port: port).run(
        presenter: CallbackPresenter((Uri url) async {
          statuses = await _statuses(url);
          await send('GET', await launch(url));
        }),
        timeout: const Duration(seconds: 30),
      );
      // Every request went to the new run: none to the hold, which would answer 400.
      expect(statuses, everyElement(404));
      expect(result, isA<OAuthRedirect>());
      // The hold did not give the port up: it is bound for the rest of its time.
      expect(await _anotherProcessCanBind(port), isFalse);
    });

    test('a request that asks a hold to stop answering frees nothing', () async {
      late Uri shown;
      await expectLater(
        runOnLoopback<OAuthResult>(
          _oauth(),
          CallbackPresenter((Uri url) => shown = url),
          timeout: const Duration(milliseconds: 100),
          hold: const Duration(seconds: 20),
        ),
        throwsA(isA<SecureFlowTimeout>()),
      );
      final Answer asked = await send(
        'GET',
        shown.replace(path: '/'),
        headers: <String, String>{'x-secure-flow-takeover': '1'},
      );
      expect(asked.status, 400);
      expect(asked.headers.value('x-secure-flow-hold'), isNotNull);
      expect(asked.headers.value(HttpHeaders.locationHeader), isNull);
      // Still bound, for another process as before; nothing answers there any more.
      expect(await _anotherProcessCanBind(shown.port), isFalse);
      expect(
        await _errorOf(send('GET', shown).timeout(const Duration(seconds: 1))),
        isA<TimeoutException>(),
      );
      expect(await _anotherProcessCanBind(shown.port), isFalse);
    });

    test('a localhost flow on a machine without ::1 releases the hold it takes over '
        'too', () async {
      final int port = await _freePort();
      // Something else has ::1 of the port, so only 127.0.0.1 can be bound, as on a machine
      // without an IPv6 loopback (which the setting stands in for).
      ServerSocket? other;
      if (await hasIPv6()) {
        other = await ServerSocket.bind(
          InternetAddress.loopbackIPv6,
          port,
          v6Only: true,
        );
      }
      try {
        await const LoopbackSettings(ipv6Loopback: false).run(() async {
          late Uri first;
          await expectLater(
            _LocalhostFlow(port).run(
              presenter: CallbackPresenter((Uri url) => first = url),
              timeout: const Duration(milliseconds: 200),
            ),
            throwsA(isA<SecureFlowTimeout>()),
          );
          expect(first.host, 'localhost');
          final Uri address = first.replace(host: '127.0.0.1');
          expect(await _statuses(address, count: 3), everyElement(400));
          late List<int> statuses;
          final String result = await _LocalhostFlow(port).run(
            presenter: CallbackPresenter((Uri url) async {
              statuses = await _statuses(url.replace(host: '127.0.0.1'));
              final Uri target = await send(
                'GET',
                url,
                address: '127.0.0.1',
              ).then((Answer a) => Uri.parse(a.headers.value('location')!));
              await send('GET', target, address: '127.0.0.1');
            }),
            timeout: const Duration(seconds: 30),
          );
          expect(statuses, everyElement(404));
          expect(result, 'done');
        });
        // The hold is gone: the run ended with an answer, and the port is free.
        expect(await _anotherProcessCanBind(port), isTrue);
      } finally {
        await other?.close();
      }
    });

    test('after its time the port is free again', () async {
      late Uri shown;
      await expectLater(
        runOnLoopback<OAuthResult>(
          _oauth(),
          CallbackPresenter((Uri url) => shown = url),
          timeout: const Duration(milliseconds: 100),
          hold: const Duration(seconds: 2),
        ),
        throwsA(isA<SecureFlowTimeout>()),
      );
      final Stopwatch held = Stopwatch()..start();
      expect((await send('GET', shown)).status, 400);
      expect(held.elapsed, lessThan(const Duration(seconds: 2)));
      await Future<void>.delayed(const Duration(seconds: 3) - held.elapsed);
      expect(await _anotherProcessCanBind(shown.port), isTrue);
    });

    test('a new run on the same fixed port takes every request from then on, with a launch address '
        'and a state of its own: nothing of the ended run reaches it', () async {
      final int port = await _freePort();
      late Uri oldLaunch;
      late Uri oldAnswer;
      await expectLater(
        _oauth(port: port, state: 'state-of-run-1').run(
          presenter: CallbackPresenter((Uri url) async {
            oldLaunch = url;
            oldAnswer = await launch(url);
          }),
          timeout: _givesUp,
        ),
        throwsA(isA<SecureFlowTimeout>()),
      );
      expect(await _anotherProcessCanBind(port), isFalse);
      // Held: the answer of the ended run is not taken.
      expect((await send('GET', oldAnswer)).status, 400);

      final List<int> statuses = <int>[];
      late Uri newLaunch;
      late Answer staleLaunchBefore;
      late Answer staleAnswerBefore;
      late Answer staleLaunchAfter;
      late Answer staleAnswerAfter;
      final OAuthResult
      result = await _oauth(port: port, state: 'state-of-run-2').run(
        presenter: CallbackPresenter((Uri url) async {
          newLaunch = url;
          // The held port answers 400 to everything; the new run's server 404 to another
          // path.
          for (int i = 0; i < 20; i++) {
            statuses.add(
              (await send('GET', url.replace(path: '/another'))).status,
            );
          }
          // The launch address and the answer of the ended run, before the new run's
          // launch address was fetched and after.
          staleLaunchBefore = await send('GET', oldLaunch);
          staleAnswerBefore = await send('GET', oldAnswer);
          final Uri target = await launch(url);
          staleLaunchAfter = await send('GET', oldLaunch);
          staleAnswerAfter = await send('GET', oldAnswer);
          await send('GET', target);
        }),
        timeout: const Duration(seconds: 20),
      );
      expect(statuses, everyElement(404));
      expect(newLaunch.port, oldLaunch.port);
      expect(newLaunch.path, isNot(oldLaunch.path));
      // The old launch address is no address of the new run: no redirect, and it neither uses
      // up the new launch address nor ends the run as a second fetch would.
      for (final Answer stale in <Answer>[
        staleLaunchBefore,
        staleLaunchAfter,
      ]) {
        expect(stale.status, 404);
        expect(stale.headers.value(HttpHeaders.locationHeader), isNull);
        expect(_refusal(stale), isNull);
        expect(stale.body, isNot(contains('state-of-run-2')));
      }
      // The old answer does not carry the state of the new run.
      expect(staleAnswerBefore.status, 400);
      expect(staleAnswerAfter.status, 400);
      expect(_refusal(staleAnswerAfter), 'state');
      // The new run took its own answer.
      expect(result, isA<OAuthRedirect>());
      // That run ended with an answer, and the hold of the first one is gone.
      expect(await _anotherProcessCanBind(port), isTrue);
    });

    test('a localhost flow holds ::1 as well', () async {
      if (!await hasIPv6()) {
        markTestSkipped('no IPv6 loopback on this machine');
        return;
      }
      late Uri shown;
      await expectLater(
        RecaptchaFlow(siteKey: '6LcTestSiteKey-for_the_loopback_page_0001').run(
          presenter: CallbackPresenter((Uri url) => shown = url),
          timeout: const Duration(milliseconds: 200),
        ),
        throwsA(isA<SecureFlowTimeout>()),
      );
      expect(await _anotherProcessCanBind(shown.port), isFalse);
      expect(await _anotherProcessCanBind(shown.port, address: '::1'), isFalse);
      final Answer late = await send('GET', shown, address: '::1');
      expect(late.status, 400);
    });

    test(
      'a command line tool exits when its main returns, though the port is held',
      () async {
        final Stopwatch watch = Stopwatch()..start();
        final ProcessResult tool = await Process.run(
          Platform.resolvedExecutable,
          <String>['test/support/timed_out_cli.dart'],
        ).timeout(const Duration(seconds: 60));
        expect(tool.exitCode, 0, reason: '${tool.stderr}');
        final String printed = (tool.stdout as String).trim();
        expect(printed, startsWith('TIMEOUT '));
        expect(watch.elapsed, lessThan(const Duration(seconds: 60)));
        // The process is gone, and its port with it.
        expect(
          await _anotherProcessCanBind(int.parse(printed.split(' ')[1])),
          isTrue,
        );
      },
    );
  });
}
