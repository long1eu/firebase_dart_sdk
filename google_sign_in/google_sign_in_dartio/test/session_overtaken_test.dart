// A sign-out, a disconnect or a sign-in that happens while another request for the session is
// running wins: the answer of the overtaken request is not stored. And after a save that fails,
// the plugin answers from what the store holds. Loopback sockets and in-memory fakes only.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/sign_in_harness.dart';

const String _past = '2020-01-01T00:00:00.000';

Map<String, Object> _tokensOf(String user, {bool refreshToken = true}) {
  return <String, Object>{
    'access_token': 'AT_$user',
    'id_token': 'IDT_$user',
    if (refreshToken) 'refresh_token': 'RT_$user',
    'expires_in': 3600,
    'scope': 'openid email',
  };
}

/// A store with the session of [user] as the package wrote it.
MapStore _storedSession(
  String user, {
  bool expired = true,
  bool refreshToken = true,
  bool profile = true,
}) {
  return MapStore()
    ..values.addAll(<String, String>{
      if (profile) key('idToken'): 'IDT_$user',
      key('accessToken'): 'AT_$user',
      if (refreshToken) key('refreshToken'): 'RT_$user',
      key('scope'): 'openid email',
      key('expiresAt'): expired
          ? _past
          : DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
      key('id'): 'sub-$user',
      key('name'): 'User $user',
      if (profile) key('email'): '${user.toLowerCase()}@example.com',
    });
}

http.Response _json(Object body) => http.Response(jsonEncode(body), 200);

final Matcher _throwsFailedToRecover = throwsA(
  isA<PlatformException>().having(
    (PlatformException e) => e.code,
    'code',
    'failed_to_recover_auth',
  ),
);

void main() {
  setUp(() => HttpOverrides.global = null);

  group('a refresh that is still running', () {
    late Completer<void> refreshStarted;
    late Completer<void> refreshMayAnswer;

    /// A refresh answers for A, after [refreshMayAnswer]; a code exchange answers for B.
    MockClient backend() {
      refreshStarted = Completer<void>();
      refreshMayAnswer = Completer<void>();
      return MockClient((http.Request request) async {
        if (isUserinfo(request)) {
          return userinfoOf(request);
        }
        final Map<String, dynamic> body =
            jsonDecode(request.body) as Map<String, dynamic>;
        if (body.containsKey('refreshToken')) {
          refreshStarted.complete();
          await refreshMayAnswer.future;
          return _json(_tokensOf('A', refreshToken: false));
        }
        return _json(_tokensOf('B'));
      });
    }

    test('does not bring the session back after signOut', () {
      // One client for the whole test: package:http asks for it at every request.
      final MockClient client = backend();
      return http.runWithClient(() async {
        final MapStore store = _storedSession('A');
        final SignInHarness harness = await SignInHarness.register(
          store: store,
          exchangeEndpoint: exchangeEndpoint,
        );
        final Future<void> silent = expectLater(
          harness.plugin.signInSilently(),
          throwsA(
            isA<PlatformException>().having(
              (PlatformException e) => e.code,
              'code',
              'sign_in_failed',
            ),
          ),
        );
        await refreshStarted.future;

        await harness.plugin.signOut();
        refreshMayAnswer.complete();
        await silent;

        expect(store.values, isEmpty);
        expect(await harness.plugin.isSignedIn(), isFalse);
      }, () => client);
    });

    test('does not bring the session back after disconnect', () {
      // One client for the whole test: package:http asks for it at every request.
      final MockClient client = backend();
      return http.runWithClient(() async {
        final MapStore store = _storedSession('A');
        final SignInHarness harness = await SignInHarness.register(
          store: store,
          exchangeEndpoint: exchangeEndpoint,
        );
        final Future<bool> signedIn = harness.plugin.isSignedIn();
        await refreshStarted.future;

        await harness.plugin.disconnect();
        refreshMayAnswer.complete();

        expect(await signedIn, isFalse);
        // The user id stays as a login hint for the next sign-in.
        expect(store.values.keys, <String>[key('id')]);
      }, () => client);
    });

    test('does not end or change the session of a sign-in as another account '
        'that completed first', () {
      // One client for the whole test: package:http asks for it at every request.
      final MockClient client = backend();
      return http.runWithClient(() async {
        final MapStore store = _storedSession('A');
        final SignInHarness harness = await SignInHarness.register(
          store: store,
          exchangeEndpoint: exchangeEndpoint,
        );
        final Future<void> tokens = expectLater(
          harness.plugin.getTokens(email: 'a@example.com'),
          _throwsFailedToRecover,
        );
        await refreshStarted.future;

        final Future<GoogleSignInUserData?> signIn = harness.plugin.signIn();
        await browserGet(
          SignInHarness.codeResponseUri(await harness.nextAuthUri()),
        );
        expect((await signIn)!.id, 'sub-B');
        refreshMayAnswer.complete();
        // The tokens were asked for A: no answer, and no browser for it.
        await tokens;

        expect(store.values[key('accessToken')], 'AT_B');
        expect(store.values[key('refreshToken')], 'RT_B');
        expect(store.values[key('id')], 'sub-B');
        expect(await harness.plugin.isSignedIn(), isTrue);
        expect((await harness.plugin.signInSilently())!.id, 'sub-B');
      }, () => client);
    });
  });

  group('a signOut while the browser is open', () {
    final MockClient google = MockClient((http.Request request) async {
      expect(isUserinfo(request), isTrue);
      return userinfoOf(request);
    });

    /// Starts [call], signs out once the browser is open, then lets the browser answer for A.
    Future<void> overtaken(
      MapStore store,
      Future<Object?> Function(GoogleSignInPlatform plugin) call,
    ) {
      return http.runWithClient(() async {
        final SignInHarness harness = await SignInHarness.register(
          store: store,
        );
        final Future<void> failed = expectLater(
          call(harness.plugin),
          _throwsFailedToRecover,
        );
        final Uri authUri = await harness.nextAuthUri();

        await harness.plugin.signOut();
        await browserGet(SignInHarness.tokenResponseUri(authUri));
        await failed;

        expect(store.values, isEmpty);
        expect(await harness.plugin.isSignedIn(), isFalse);
      }, () => google);
    }

    test('signIn stores nothing and fails', () {
      return overtaken(
        _storedSession('A', refreshToken: false),
        (GoogleSignInPlatform plugin) => plugin.signIn(),
      );
    });

    test('requestScopes stores nothing and fails', () {
      return overtaken(
        _storedSession('A', expired: false, refreshToken: false),
        (GoogleSignInPlatform plugin) =>
            plugin.requestScopes(<String>['drive']),
      );
    });

    test('the recovery of getTokens stores nothing and fails', () {
      return overtaken(
        _storedSession('A', refreshToken: false),
        (GoogleSignInPlatform plugin) =>
            plugin.getTokens(email: 'a@example.com'),
      );
    });
  });

  test('a signOut that arrives at any write of a save is not undone', () {
    final MockClient backend = MockClient((http.Request request) async {
      return isUserinfo(request) ? userinfoOf(request) : _json(_tokensOf('B'));
    });
    return http.runWithClient(() async {
      bool signedOut = true;
      for (int signOutAt = 1; signedOut; signOutAt++) {
        expect(signOutAt, lessThan(100));
        final MapStore store = _storedSession('A');
        final SignInHarness harness = await SignInHarness.register(
          store: store,
          exchangeEndpoint: exchangeEndpoint,
        );
        int writes = 0;
        signedOut = false;
        store.beforeWrite = () {
          if (++writes == signOutAt) {
            // The store runs the app's sign-out before this write returns.
            signedOut = true;
            unawaited(harness.plugin.signOut());
          }
        };

        final Future<bool> signIn = harness.plugin.signIn().then<bool>(
          (_) => true,
          onError: (Object _) => false,
        );
        await browserGet(
          SignInHarness.codeResponseUri(await harness.nextAuthUri()),
        );
        final bool completed = await signIn;
        store.beforeWrite = null;

        if (signedOut) {
          final String reason = 'signOut at write $signOutAt: ${store.values}';
          expect(completed, isFalse, reason: reason);
          expect(store.values, isEmpty, reason: reason);
          expect(await harness.plugin.isSignedIn(), isFalse, reason: reason);
        } else {
          expect(completed, isTrue);
          expect(store.values[key('id')], 'sub-B');
        }
      }
    }, () => backend);
  });

  test('after a save that fails, the plugin answers from the store, not from '
      'the session it held before', () {
    final MockClient google = MockClient((http.Request request) async {
      expect(isUserinfo(request), isTrue);
      return userinfoOf(request);
    });
    return http.runWithClient(() async {
      // A valid session of A stored without a profile, so that any account may answer.
      final MapStore store = _storedSession(
        'A',
        expired: false,
        refreshToken: false,
        profile: false,
      );
      final SignInHarness harness = await SignInHarness.register(store: store);
      final Future<void> request = expectLater(
        harness.plugin.requestScopes(<String>['drive']),
        throwsA(isA<StateError>()),
      );
      final Uri authUri = await harness.nextAuthUri();
      store.beforeWrite = () {
        // B's access token and scopes are written; the expiry time is not.
        if (store.values[key('accessToken')] == 'AT_B' &&
            store.values[key('scope')] != null) {
          throw StateError('the write failed');
        }
      };

      await browserGet(
        SignInHarness.tokenResponseUri(
          authUri,
          subject: 'sub-B',
          accessToken: 'AT_B',
        ),
      );
      await request;
      store.beforeWrite = null;

      // The store holds no usable session; the one of A in memory is gone with it.
      expect(store.values[key('expiresAt')], isNull);
      expect(await harness.plugin.isSignedIn(), isFalse);
      await expectLater(
        harness.plugin.getTokens(
          email: 'a@example.com',
          shouldRecoverAuth: false,
        ),
        throwsA(isA<PlatformException>()),
      );
    }, () => google);
  });
}
