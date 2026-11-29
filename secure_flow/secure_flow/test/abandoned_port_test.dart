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

import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow/src/loopback_server.dart' show runOnLoopback;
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

  group('the end of a hold', () {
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
