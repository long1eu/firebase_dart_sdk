// One stored session belongs to one account: a sign-in as another account, a failed sign-in, a
// refresh and a save that ends in the middle must never leave the tokens of one account next to
// the profile, the refresh token or the scopes of another. Loopback sockets and an in-memory
// fake of the exchange endpoint and of Google's userinfo only.
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'support/sign_in_harness.dart';

const String _past = '2020-01-01T00:00:00.000';

/// The token answer for [user] (`A` or `B`).
Map<String, Object> _tokensOf(
  String user, {
  bool refreshToken = true,
  bool idToken = true,
  String scope = 'openid email',
}) {
  return <String, Object>{
    'access_token': 'AT_$user',
    if (idToken) 'id_token': 'IDT_$user',
    if (refreshToken) 'refresh_token': 'RT_$user',
    'expires_in': 3600,
    'scope': scope,
  };
}

/// A store that holds the session of [user] as the package wrote it.
MapStore _storedSession(
  String user, {
  bool expired = true,
  bool refreshToken = true,
  String scope = 'openid email',
  String? idToken,
}) {
  return MapStore()
    ..values.addAll(<String, String>{
      key('idToken'): idToken ?? 'IDT_$user',
      key('accessToken'): 'AT_$user',
      if (refreshToken) key('refreshToken'): 'RT_$user',
      key('scope'): scope,
      key('expiresAt'): expired
          ? _past
          : DateTime.now().add(const Duration(hours: 1)).toIso8601String(),
      key('id'): 'sub-$user',
      key('name'): 'User $user',
      key('email'): '${user.toLowerCase()}@example.com',
    });
}

/// The exchange endpoint and Google's userinfo. [exchange] answers a code exchange (the body has
/// a `code`) or a refresh (the body has a `refreshToken`).
MockClient _backend(
  http.Response Function(Map<String, dynamic> body) exchange, {
  http.Response Function(http.Request request) userinfo = userinfoOf,
}) {
  return MockClient((http.Request request) async {
    if (isUserinfo(request)) {
      return userinfo(request);
    }
    expect(isExchange(request), isTrue);
    return exchange(jsonDecode(request.body) as Map<String, dynamic>);
  });
}

http.Response _json(Object body, [int status = 200]) =>
    http.Response(jsonEncode(body), status);

/// The user whose values the store holds next to each other, when the session can still be used
/// (it has an expiry time or a refresh token); empty for a session that needs a new sign-in.
Set<String> _usersOfLiveSession(MapStore store) {
  final Map<String, String> values = store.values;
  if (values[key('expiresAt')] == null && values[key('refreshToken')] == null) {
    return <String>{};
  }
  return <String>{
    for (final String field in <String>[
      'refreshToken',
      'accessToken',
      'idToken',
      'id',
    ])
      if (values[key(field)] != null)
        values[key(field)]!.substring(values[key(field)]!.length - 1),
    if (values[key('email')] != null)
      values[key('email')]!.substring(0, 1).toUpperCase(),
  };
}

void main() {
  setUp(() => HttpOverrides.global = null);

  group('a sign-in as another account', () {
    test('that fails at userinfo stores nothing, and the next sign-in is not '
        'answered from a half-saved session', () {
      bool userinfoFails = true;
      final MockClient backend = _backend(
        (_) => _json(_tokensOf('B', refreshToken: false)),
        userinfo: (http.Request request) => userinfoFails
            ? http.Response('unavailable', 503)
            : userinfoOf(request),
      );
      return http.runWithClient(() async {
        final MapStore store = _storedSession('A', refreshToken: false);
        final Map<String, String> before = Map<String, String>.of(store.values);
        final SignInHarness harness = await SignInHarness.register(
          store: store,
          exchangeEndpoint: exchangeEndpoint,
        );

        final Future<GoogleSignInUserData?> failing = harness.plugin.signIn();
        final Future<void> failed = expectLater(
          failing,
          throwsA(isA<PlatformException>()),
        );
        await browserGet(
          SignInHarness.codeResponseUri(await harness.nextAuthUri()),
        );
        await failed;
        expect(store.values, before);

        // Not answered from the store: the browser opens again.
        userinfoFails = false;
        final Future<GoogleSignInUserData?> signIn = harness.plugin.signIn();
        await browserGet(
          SignInHarness.codeResponseUri(await harness.nextAuthUri()),
        );
        final GoogleSignInUserData user = (await signIn)!;
        expect(user.id, 'sub-B');
        expect(user.email, 'b@example.com');
        expect(user.idToken, 'IDT_B');
      }, () => backend);
    });

    test('without a refresh token does not keep the refresh token of the '
        'account before', () {
      final List<String> refreshedWith = <String>[];
      final MockClient backend = _backend((Map<String, dynamic> body) {
        if (body['refreshToken'] != null) {
          // Google answers a refresh with the tokens of the refresh token's owner.
          refreshedWith.add(body['refreshToken'] as String);
          return _json(_tokensOf('A', refreshToken: false));
        }
        return _json(_tokensOf('B', refreshToken: false));
      });
      return http.runWithClient(() async {
        final MapStore store = _storedSession('A');
        final SignInHarness harness = await SignInHarness.register(
          store: store,
          exchangeEndpoint: exchangeEndpoint,
        );

        // The app's "Sign in" button; in the browser the user picks account B.
        final Future<GoogleSignInUserData?> signIn = harness.plugin.signIn();
        await browserGet(
          SignInHarness.codeResponseUri(await harness.nextAuthUri()),
        );
        expect((await signIn)!.email, 'b@example.com');
        expect(store.values[key('refreshToken')], isNull);

        // B's access token expires.
        store.set(key('expiresAt'), _past);
        await harness.plugin.init();

        await expectLater(
          harness.plugin.getTokens(
            email: 'b@example.com',
            shouldRecoverAuth: false,
          ),
          throwsA(isA<PlatformException>()),
        );
        expect(refreshedWith, isEmpty);
      }, () => backend);
    });

    test('without an ID token does not hand out the ID token of the account '
        'before', () {
      final MockClient backend = _backend(
        (_) => _json(_tokensOf('B', idToken: false)),
      );
      return http.runWithClient(() async {
        final MapStore store = _storedSession('A');
        final SignInHarness harness = await SignInHarness.register(
          store: store,
          exchangeEndpoint: exchangeEndpoint,
        );

        final Future<GoogleSignInUserData?> signIn = harness.plugin.signIn();
        await browserGet(
          SignInHarness.codeResponseUri(await harness.nextAuthUri()),
        );

        final GoogleSignInUserData user = (await signIn)!;
        expect(user.id, 'sub-B');
        expect(user.idToken, isNull);
        expect(store.values[key('idToken')], isNull);
        final GoogleSignInTokenData tokens = await harness.plugin.getTokens(
          email: 'b@example.com',
        );
        expect(tokens.accessToken, 'AT_B');
        expect(tokens.idToken, isNull);
      }, () => backend);
    });

    test('does not inherit the scopes of the account before', () {
      final MockClient backend = _backend(
        (_) => _json(_tokensOf('B', scope: 'openid email')),
      );
      return http.runWithClient(() async {
        final MapStore store = _storedSession('A', scope: 'openid email drive');
        final SignInHarness harness = await SignInHarness.register(
          store: store,
          exchangeEndpoint: exchangeEndpoint,
        );

        final Future<GoogleSignInUserData?> signIn = harness.plugin.signIn();
        await browserGet(
          SignInHarness.codeResponseUri(await harness.nextAuthUri()),
        );
        await signIn;

        expect(store.values[key('scope')], 'openid email');
        expect(_usersOfLiveSession(store), <String>{'B'});
      }, () => backend);
    });

    test('whose save ends at any write leaves a session of one account or '
        'none', () {
      final MockClient backend = _backend((_) => _json(_tokensOf('B')));
      return http.runWithClient(() async {
        bool saveCompleted = false;
        for (int failAt = 1; !saveCompleted; failAt++) {
          expect(failAt, lessThan(100));
          final MapStore store = _storedSession('A');
          final SignInHarness harness = await SignInHarness.register(
            store: store,
            exchangeEndpoint: exchangeEndpoint,
          );
          int writes = 0;
          store.beforeWrite = () {
            if (++writes == failAt) {
              throw StateError('the write failed');
            }
          };

          final Future<bool> signIn = harness.plugin.signIn().then<bool>(
            (_) => true,
            onError: (Object _) => false,
          );
          await browserGet(
            SignInHarness.codeResponseUri(await harness.nextAuthUri()),
          );
          saveCompleted = await signIn;
          store.beforeWrite = null;

          expect(
            _usersOfLiveSession(store),
            hasLength(lessThanOrEqualTo(1)),
            reason: 'the save ended at write $failAt: ${store.values}',
          );
        }
        expect(saveCompleted, isTrue);
      }, () => backend);
    });
  });

  test('a sign-in as the same account keeps its refresh token and merges '
      'the scopes', () {
    final MockClient backend = _backend(
      (_) => _json(_tokensOf('A', refreshToken: false, scope: 'openid email')),
    );
    return http.runWithClient(() async {
      final MapStore store = _storedSession('A', scope: 'openid email drive');
      final SignInHarness harness = await SignInHarness.register(
        store: store,
        exchangeEndpoint: exchangeEndpoint,
      );
      final Future<GoogleSignInUserData?> signIn = harness.plugin.signIn();
      await browserGet(
        SignInHarness.codeResponseUri(await harness.nextAuthUri()),
      );

      expect((await signIn)!.id, 'sub-A');
      expect(store.values[key('refreshToken')], 'RT_A');
      expect(
        store.values[key('scope')]!.split(' '),
        unorderedEquals(<String>['openid', 'email', 'drive']),
      );
    }, () => backend);
  });

  group('with the session of one account', () {
    final MockClient google = MockClient((http.Request request) async {
      expect(isUserinfo(request), isTrue);
      return userinfoOf(request);
    });

    test('requestScopes does not count the grant of another account chosen '
        'in the browser', () {
      return http.runWithClient(() async {
        final MapStore store = _storedSession(
          'A',
          expired: false,
          refreshToken: false,
        );
        final SignInHarness harness = await SignInHarness.register(
          store: store,
        );
        final Map<String, String> before = Map<String, String>.of(store.values);

        final Future<bool> granted = harness.plugin.requestScopes(<String>[
          'drive',
        ]);
        await browserGet(
          SignInHarness.tokenResponseUri(
            await harness.nextAuthUri(),
            subject: 'sub-B',
            accessToken: 'AT_B',
            scope: 'openid email drive',
          ),
        );

        expect(await granted, isFalse);
        expect(store.values, before);
      }, () => google);
    });

    test('getTokens does not answer with the tokens of another account chosen '
        'in the browser', () {
      return http.runWithClient(() async {
        final MapStore store = _storedSession('A', refreshToken: false);
        final SignInHarness harness = await SignInHarness.register(
          store: store,
        );
        final Map<String, String> before = Map<String, String>.of(store.values);

        final Future<GoogleSignInTokenData> tokens = harness.plugin.getTokens(
          email: 'a@example.com',
        );
        final Future<void> refused = expectLater(
          tokens,
          throwsA(isA<PlatformException>()),
        );
        await browserGet(
          SignInHarness.tokenResponseUri(
            await harness.nextAuthUri(),
            subject: 'sub-B',
            accessToken: 'AT_B',
          ),
        );

        await refused;
        expect(store.values, before);
      }, () => google);
    });
  });

  test('a refresh that answers for another account is not merged: the '
      'session is dropped', () {
    final MockClient backend = _backend(
      (_) => _json(_tokensOf('B', refreshToken: false)),
    );
    return http.runWithClient(() async {
      // The refresh token stored for A is one of B's.
      final MapStore store = _storedSession('A');
      final SignInHarness harness = await SignInHarness.register(
        store: store,
        exchangeEndpoint: exchangeEndpoint,
      );

      await expectLater(
        harness.plugin.signInSilently(),
        throwsA(isA<PlatformException>()),
      );

      expect(store.values.values, isNot(contains('AT_B')));
      expect(store.values.values, isNot(contains('IDT_B')));
      expect(_usersOfLiveSession(store), isEmpty);
      await expectLater(
        harness.plugin.signInSilently(),
        throwsA(
          isA<PlatformException>().having(
            (PlatformException e) => e.code,
            'code',
            'sign_in_required',
          ),
        ),
      );
    }, () => backend);
  });

  test('a stored session with the profile of one account and the ID token of '
      'another is dropped', () {
    final MockClient none = MockClient((http.Request request) async {
      fail('no request is expected');
    });
    return http.runWithClient(() async {
      // What an earlier version stored when userinfo failed after B's tokens were saved.
      final MapStore store =
          _storedSession('A', expired: false, refreshToken: false)
            ..values[key('accessToken')] = 'AT_B'
            ..values[key('idToken')] = jwt(<String, Object?>{'sub': 'sub-B'});
      final SignInHarness harness = await SignInHarness.register(store: store);

      await expectLater(
        harness.plugin.signInSilently(),
        throwsA(
          isA<PlatformException>().having(
            (PlatformException e) => e.code,
            'code',
            'sign_in_required',
          ),
        ),
      );
      expect(store.values[key('accessToken')], isNull);
      expect(store.values[key('idToken')], isNull);
    }, () => none);
  });

  group('an ID token and an access token of different accounts', () {
    test('from a sign-in are refused and nothing is stored', () {
      final MockClient backend = _backend(
        (_) => _json(<String, Object>{
          ..._tokensOf('B'),
          'id_token': jwt(<String, Object?>{'sub': 'sub-A'}),
        }),
      );
      return http.runWithClient(() async {
        final SignInHarness harness = await SignInHarness.register(
          exchangeEndpoint: exchangeEndpoint,
        );

        final Future<GoogleSignInUserData?> signIn = harness.plugin.signIn();
        final Future<void> refused = expectLater(
          signIn,
          throwsA(isA<PlatformException>()),
        );
        await browserGet(
          SignInHarness.codeResponseUri(await harness.nextAuthUri()),
        );

        await refused;
        expect(harness.store.values, isEmpty);
      }, () => backend);
    });

    test('from a refresh are not stored: the session is dropped', () {
      // The access token is A's, as the stored session; the ID token is B's.
      final String idTokenOfB = jwt(<String, Object?>{'sub': 'sub-B'});
      final MockClient backend = _backend(
        (_) => _json(<String, Object>{
          ..._tokensOf('A', refreshToken: false),
          'id_token': idTokenOfB,
        }),
      );
      return http.runWithClient(() async {
        final MapStore store = _storedSession('A');
        final SignInHarness harness = await SignInHarness.register(
          store: store,
          exchangeEndpoint: exchangeEndpoint,
        );

        await expectLater(
          harness.plugin.signInSilently(),
          throwsA(isA<PlatformException>()),
        );

        expect(store.values.values, isNot(contains(idTokenOfB)));
        expect(store.values[key('refreshToken')], isNull);
        expect(store.values[key('expiresAt')], isNull);
      }, () => backend);
    });

    test('in a session stored without a profile are dropped when the profile '
        'is fetched', () {
      final MockClient google = MockClient((http.Request request) async {
        expect(isUserinfo(request), isTrue);
        return userinfoOf(request);
      });
      return http.runWithClient(() async {
        // Tokens without a profile: the ID token is A's, the access token B's.
        final MapStore store = MapStore()
          ..values.addAll(<String, String>{
            key('idToken'): jwt(<String, Object?>{'sub': 'sub-A'}),
            key('accessToken'): 'AT_B',
            key('scope'): 'openid email',
            key('expiresAt'): DateTime.now()
                .add(const Duration(hours: 1))
                .toIso8601String(),
          });
        final SignInHarness harness = await SignInHarness.register(
          store: store,
        );

        await expectLater(
          harness.plugin.signIn(),
          throwsA(isA<PlatformException>()),
        );

        expect(store.values[key('accessToken')], isNull);
        expect(store.values[key('idToken')], isNull);
        expect(store.values[key('email')], isNull);
        expect(await harness.plugin.isSignedIn(), isFalse);
      }, () => google);
    });
  });

  group('what a failure passes on', () {
    test('a failed userinfo request: the status, not the body', () {
      final MockClient backend = _backend(
        (_) => _json(_tokensOf('B')),
        userinfo: (_) => http.Response('<b>USERINFO_BODY</b>', 500),
      );
      return http.runWithClient(() async {
        final SignInHarness harness = await SignInHarness.register(
          exchangeEndpoint: exchangeEndpoint,
        );
        final Future<Object> signIn = harness.plugin.signIn().then<Object>(
          (GoogleSignInUserData? user) => fail('the sign-in succeeded'),
          onError: (Object error) => error,
        );
        await browserGet(
          SignInHarness.codeResponseUri(await harness.nextAuthUri()),
        );

        final String message = ((await signIn) as PlatformException).message!;
        expect(message, isNot(contains('USERINFO_BODY')));
        expect(message, contains('500'));
      }, () => backend);
    });

    test('a refused refresh: the error code, not the body', () {
      final MockClient backend = _backend(
        (_) => http.Response(
          '{"error": "invalid_grant", "error_description": "DESCRIPTION"}',
          400,
        ),
      );
      return http.runWithClient(() async {
        final SignInHarness harness = await SignInHarness.register(
          store: _storedSession('A'),
          exchangeEndpoint: exchangeEndpoint,
        );

        final Object error = await harness.plugin.signInSilently().then<Object>(
          (GoogleSignInUserData? user) => fail('the sign-in succeeded'),
          onError: (Object error) => error,
        );

        final String message = (error as PlatformException).message!;
        expect(message, contains('invalid_grant'));
        expect(message, isNot(contains('DESCRIPTION')));
      }, () => backend);
    });
  });
}
