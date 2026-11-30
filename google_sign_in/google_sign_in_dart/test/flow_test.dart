// The sign-in of 0.4.0 end to end: secure_flow's real OAuthFlow and loopback
// server, a fake browser that follows the launch address, and fakes of
// Google's endpoints behind the token client's test HTTP client. The numbers
// are those of the design's test list (design_gsi_on_secure_flow, section 5);
// the store tests 14-16 and 19 (BL1, the migration) belong to the store PR.
//
// No test here initialises the Flutter test binding: its HttpOverrides would
// answer the fake browser's requests to the loopback server with a 400.

import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_dart/google_sign_in_dart.dart';
import 'package:google_sign_in_dart/src/session_store.dart';
import 'package:google_sign_in_dart/src/token_client.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
// The test hook that skips the 3 s hold of an answer and the peer lookup.
// ignore: implementation_imports
import 'package:secure_flow/src/loopback_settings.dart';

import 'support/fakes.dart';
import 'support/test_keys.dart';

/// [body] as a test whose loopback runs take an answer at once.
void flowTest(String name, Future<void> Function() body) {
  test(
    name,
    () => LoopbackSettings(
      launchHold: Duration.zero,
      peerOwner: (String peer, int peerPort, int localPort) async =>
          PeerOwner.own,
    ).run(body),
  );
}

Matcher platformError(String code) =>
    throwsA(isA<PlatformException>().having((e) => e.code, 'code', code));

final class Harness {
  Harness({
    bool endpoint = false,
    SessionStore? sessionStore,
    Store? store,
    int? port,
    Duration runTimeout = const Duration(seconds: 20),
    Duration? deadlineMargin,
  }) {
    google = FakeGoogle();
    browser = FakeBrowser(google);
    if (endpoint) {
      google.signingKey = testKeyA;
    }
    final GoogleTokenClient tokens = endpoint
        ? GoogleTokenClient.endpoint(
            clientId: clientId,
            exchangeEndpoint: relay,
            httpClientFactory: google.client,
          )
        : GoogleTokenClient.direct(
            clientId: clientId,
            clientSecret: clientSecret,
            httpClientFactory: google.client,
          );
    final SessionStore? fake = store == null
        ? (sessionStore ?? FakeSessionStore())
        : null;
    this.store = fake is FakeSessionStore ? fake : null;
    plugin = GoogleSignInDart.forTesting(
      clientId: clientId,
      tokenClient: tokens,
      sessionStore: fake,
      store: store,
      presenter: browser.present,
      port: port,
      runTimeout: runTimeout,
      deadlineMargin: deadlineMargin ?? const Duration(milliseconds: 500),
    );
  }

  late final FakeGoogle google;
  late final FakeBrowser browser;
  late final GoogleSignInDart plugin;

  /// The fake session store, when the test uses one.
  FakeSessionStore? store;

  Future<GoogleSignInUserData?> signIn() async {
    try {
      return await plugin.signIn();
    } finally {
      await browser.done;
    }
  }

  /// Expects [call] to fail with [code], and that the store and memory are
  /// as they were.
  Future<void> expectRefused(
    Future<Object?> Function() call,
    Object code,
  ) async {
    final List<String> before = List<String>.of(store!.changes);
    final StoredSession? stored = store!.value;
    await expectLater(
      call(),
      throwsA(isA<PlatformException>().having((e) => e.code, 'code', code)),
    );
    await browser.done;
    expect(store!.changes, before, reason: 'nothing written or deleted');
    expect(store!.value, same(stored));
  }
}

extension on Harness {
  /// The tokens revoked so far, once the best-effort revokes had time to go.
  Future<List<String>> revoked() async {
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return <String>[
      for (final Recorded r in google.at('revoke')) r.fields['token']!,
    ];
  }
}

String? query(Uri? url, String name) => url?.queryParameters[name];

void main() {
  group('flow', () {
    flowTest(
      '1: the launch address leads to a code request with PKCE, '
      'state and nonce; the presenter sees only the launch address',
      () async {
        final Harness h = Harness();
        await h.plugin.init(scopes: <String>['https://example.com/scope']);

        final GoogleSignInUserData? user = await h.signIn();

        expect(user!.id, 'sub-1');
        expect(user.email, 'ada@example.com');
        final Uri launch = h.browser.shown.single;
        expect(launch.host, '127.0.0.1');
        expect(launch.toString(), isNot(contains('accounts.google.com')));
        final Uri auth = h.browser.authorizationUrl!;
        expect(auth.host, 'accounts.google.com');
        expect(query(auth, 'response_type'), 'code');
        expect(query(auth, 'code_challenge_method'), 'S256');
        expect(query(auth, 'code_challenge'), isNotEmpty);
        expect(query(auth, 'state'), hasLength(greaterThanOrEqualTo(32)));
        expect(query(auth, 'nonce'), hasLength(greaterThanOrEqualTo(32)));
        expect(query(auth, 'access_type'), 'offline');
        expect(query(auth, 'prompt'), 'select_account');
        expect(
          query(auth, 'scope')!.split(' '),
          containsAll(<String>[
            'openid',
            'email',
            'profile',
            'https://example.com/scope',
          ]),
        );
        expect(h.browser.redirectStatus, 200);
        // The exchange sent the verifier, the secret and the redirect URI.
        final Map<String, String> exchange = h.google.at('token').single.fields;
        expect(exchange['grant_type'], 'authorization_code');
        expect(exchange['code'], 'code-1');
        expect(exchange['code_verifier'], isNotEmpty);
        expect(exchange['client_secret'], clientSecret);
        expect(exchange['redirect_uri'], query(auth, 'redirect_uri'));
      },
    );

    flowTest('2: a stray request and a wrong state do not end the run; the '
        'right redirect does', () async {
      final Harness h = Harness();
      final List<int> strays = <int>[];
      h.browser.before = (Uri redirect, String state) async {
        strays.add(
          (await FakeBrowser.get(redirect.resolve('/favicon.ico'))).$1,
        );
        strays.add(
          (await FakeBrowser.get(
            redirect.replace(
              queryParameters: <String, String>{
                'code': 'evil',
                'state': 'wrong',
              },
            ),
          )).$1,
        );
      };

      final GoogleSignInUserData? user = await h.signIn();

      expect(user!.id, 'sub-1');
      expect(strays[0], 404);
      expect(strays[1], isNot(200));
      expect(h.google.at('token').single.fields['code'], 'code-1');
    });

    flowTest('3: after a timeout a late redirect gets the failed page and no '
        'exchange is made; a new sign-in on the same port succeeds', () async {
      final ServerSocket probe = await ServerSocket.bind(
        InternetAddress.loopbackIPv4,
        0,
      );
      final int port = probe.port;
      await probe.close();
      final Harness h = Harness(
        port: port,
        runTimeout: const Duration(seconds: 1),
      );
      h.browser.answer = false;

      await expectLater(h.signIn(), platformError('sign_in_failed'));
      final Uri auth = h.browser.authorizationUrl!;
      final (int, String) late = await FakeBrowser.get(
        Uri.parse(query(auth, 'redirect_uri')!).replace(
          queryParameters: <String, String>{
            'code': 'late',
            'state': query(auth, 'state')!,
          },
        ),
      );
      expect(late.$1, 400);
      expect(h.google.requests, isEmpty);

      final Harness again = Harness(port: port);
      expect((await again.signIn())!.id, 'sub-1');
      expect(
        Uri.parse(query(again.browser.authorizationUrl, 'redirect_uri')!).port,
        port,
      );
    });

    flowTest('access_denied in the redirect is sign_in_canceled; nothing is '
        'exchanged', () async {
      final Harness h = Harness()..browser.error = 'access_denied';

      await h.expectRefused(h.plugin.signIn, 'sign_in_canceled');
      expect(h.google.requests, isEmpty);
    });
  });

  group('the ID token and userinfo (nothing stored, memory unchanged)', () {
    Future<void> refusedWith(
      Map<String, Object?> Function(Map<String, Object?>) edit, {
      bool endpoint = false,
    }) async {
      final Harness h = Harness(endpoint: endpoint)..google.editClaims = edit;
      await h.expectRefused(h.plugin.signIn, 'sign_in_failed');
      // Validate comes before userinfo.
      expect(h.google.at('userinfo'), isEmpty);
      // The grant of the refused exchange is revoked.
      expect(await h.revoked(), <String>['refresh-token-1']);
      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_required'),
      );
    }

    flowTest('5: a wrong nonce', () async {
      await refusedWith((c) => c..['nonce'] = 'other');
    });
    flowTest('5: a missing nonce', () async {
      await refusedWith((c) => c..remove('nonce'));
    });
    flowTest('5: a wrong aud, and aud as an array', () async {
      await refusedWith((c) => c..['aud'] = 'other.apps.googleusercontent.com');
      await refusedWith(
        (c) => c..['aud'] = <String>[clientId, 'other.example'],
      );
    });
    flowTest('5: a wrong azp and a wrong iss', () async {
      await refusedWith((c) => c..['azp'] = 'other');
      await refusedWith((c) => c..['iss'] = 'https://evil.example.com');
    });
    flowTest('5: an expired exp and a missing exp', () async {
      await refusedWith((c) => c..['exp'] = (c['iat']! as int) - 3600);
      await refusedWith((c) => c..remove('exp'));
    });

    flowTest('5: a wrong hd, and hd=* without a claim', () async {
      Future<void> withDomain(String domain, Object? hd) async {
        final Harness h = Harness();
        h.google.editClaims = (c) => hd == null ? c : (c..['hd'] = hd);
        await h.plugin.init(hostedDomain: domain);
        await h.expectRefused(h.plugin.signIn, 'sign_in_failed');
        expect(query(h.browser.authorizationUrl, 'hd'), domain);
      }

      await withDomain('example.com', 'evil.com');
      await withDomain('*', null);
    });

    flowTest('6: a userinfo sub that differs from the token\'s', () async {
      final Harness h = Harness();
      h.google.overrides['userinfo'] = (_) async =>
          FakeAnswer.json(<String, Object?>{
            'sub': 'someone-else',
            'email': 'x@example.com',
            'email_verified': true,
          });

      await h.expectRefused(h.plugin.signIn, 'sign_in_failed');
    });

    flowTest('email_verified that is not true, or no email, is '
        'sign_in_failed', () async {
      for (final Object? verified in <Object?>[false, 'true', null]) {
        final Harness h = Harness()..google.emailVerified = verified;
        await h.expectRefused(h.plugin.signIn, 'sign_in_failed');
      }
      final Harness h = Harness();
      h.google.overrides['userinfo'] = (_) async => FakeAnswer.json(
        <String, Object?>{'sub': 'sub-1', 'email_verified': true},
      );
      await h.expectRefused(h.plugin.signIn, 'sign_in_failed');
    });

    flowTest('an exchange without an id_token is refused before '
        'userinfo', () async {
      final Harness h = Harness()..google.exchangeIdToken = false;

      await h.expectRefused(h.plugin.signIn, 'sign_in_failed');
      expect(h.google.at('token'), hasLength(1));
      expect(h.google.at('userinfo'), isEmpty);
    });

    flowTest('9: an error body and its error_description reach neither the '
        'exception nor the browser page', () async {
      final Harness h = Harness();
      h.google.overrides['token'] = (_) async =>
          FakeAnswer.json(<String, Object?>{
            'error': 'invalid_grant',
            'error_description': 'SECRET-DESCRIPTION',
          }, status: 400);

      Object? error;
      try {
        await h.signIn();
      } catch (e) {
        error = e;
      }
      expect(error, isA<PlatformException>());
      final PlatformException e = error! as PlatformException;
      expect(e.code, 'sign_in_failed');
      expect(e.message, contains('invalid_grant'));
      expect('${e.message}${e.details}', isNot(contains('SECRET')));
      expect(h.browser.redirectBody, isNot(contains('SECRET')));
      expect(h.browser.redirectStatus, isNot(200));
    });
  });

  group('7: endpoint mode verifies the signature', () {
    flowTest('a good token passes; the exchange goes to the relay and the '
        'keys are cached', () async {
      final Harness h = Harness(endpoint: true);

      expect((await h.signIn())!.id, 'sub-1');
      final Recorded exchange = h.google.at('relay').single;
      expect(exchange.fields['code'], 'code-1');
      expect(exchange.fields['codeVerifier'], isNotEmpty);
      expect(h.google.at('token'), isEmpty);
      expect(h.google.at('certs'), hasLength(1));

      await h.plugin.signOut();
      expect((await h.signIn())!.id, 'sub-1');
      expect(h.google.at('certs'), hasLength(1));
    });

    flowTest('a bad signature is refused', () async {
      final Harness h = Harness(endpoint: true)..google.signingKey = testKeyB;
      await h.expectRefused(h.plugin.signIn, 'sign_in_failed');
      expect(h.google.at('userinfo'), isEmpty);
    });

    flowTest('alg none, and an unsigned token, are refused', () async {
      final Harness none = Harness(endpoint: true)..google.alg = 'none';
      await none.expectRefused(none.plugin.signIn, 'sign_in_failed');
      final Harness unsigned = Harness(endpoint: true)
        ..google.signingKey = null;
      await unsigned.expectRefused(unsigned.plugin.signIn, 'sign_in_failed');
    });

    flowTest('an unknown kid is refused; a refetch within a minute of the '
        'last fetch is not made (google_keys_test has the rotation)', () async {
      final Harness stale = Harness(endpoint: true)..google.kid = 'kZ';
      await stale.expectRefused(stale.plugin.signIn, 'sign_in_failed');
      expect(stale.google.at('certs'), hasLength(1));
    });
  });

  group('the deadline of the run', () {
    Future<void> stalls(String endpoint, {bool relayMode = false}) async {
      final Harness h = Harness(
        endpoint: relayMode,
        runTimeout: const Duration(seconds: 3),
      );
      h.google.overrides[endpoint] = (_) => Completer<FakeAnswer>().future;
      final Duration start = h.google.clock.elapsed;

      // The call's own deadline (network_error) or the run's (sign_in_failed).
      await h.expectRefused(
        h.plugin.signIn,
        anyOf('network_error', 'sign_in_failed'),
      );
      // The stalled call was abandoned within the run, not after the token
      // client's own 30 s.
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(h.google.at(endpoint), hasLength(1));
      // Every call's client was closed, the stalled one included.
      expect(h.google.closedAt, hasLength(h.google.requests.length));
      // Within the run's remaining time less the margin: before the run's
      // own 3 s end, not at it.
      expect(
        h.google.closedAt.last - start,
        lessThan(const Duration(milliseconds: 2800)),
      );
    }

    flowTest('a stalled exchange ends with the run', () => stalls('token'));
    flowTest('a stalled userinfo ends with the run', () => stalls('userinfo'));
    flowTest(
      'stalled keys end with the run',
      () => stalls('certs', relayMode: true),
    );

    flowTest('a late exchange answer is never stored', () async {
      final Harness h = Harness(runTimeout: const Duration(seconds: 2));
      final Completer<void> release = Completer<void>();
      h.google.overrides['userinfo'] = (_) async {
        await release.future;
        return FakeAnswer.json(<String, Object?>{
          'sub': 'sub-1',
          'email': 'ada@example.com',
          'email_verified': true,
        });
      };

      await h.expectRefused(
        h.plugin.signIn,
        anyOf('network_error', 'sign_in_failed'),
      );
      release.complete();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(h.store!.changes, isEmpty);
      // The exchange had been made: its grant is revoked.
      expect(await h.revoked(), <String>['refresh-token-1']);
      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_required'),
      );
    });
  });

  group('refresh', () {
    /// A signed-in harness whose access token is already too old to hand out
    /// (expires_in 30 s is inside the 60 s skew), so the next call refreshes.
    Future<Harness> signedInStale({bool endpoint = false}) async {
      final Harness h = Harness(endpoint: endpoint)..google.expiresIn = 30;
      await h.signIn();
      return h;
    }

    flowTest('signInSilently refreshes an old access token and keeps the '
        'refresh token', () async {
      final Harness h = await signedInStale();
      h.google.expiresIn = 3600;

      final GoogleSignInUserData? user = await h.plugin.signInSilently();

      expect(user!.id, 'sub-1');
      final Recorded refresh = h.google.at('token').last;
      expect(refresh.fields['grant_type'], 'refresh_token');
      expect(refresh.fields['refresh_token'], 'refresh-token-1');
      final GoogleSignInTokenData tokens = await h.plugin.getTokens(
        email: 'ada@example.com',
      );
      expect(tokens.accessToken, 'ya29.access-2');
    });

    flowTest(
      '8: a refresh for another sub is refused; the session stays',
      () async {
        final Harness h = await signedInStale();
        h.google.refreshSubject = 'someone-else';
        final StoredSession before = h.store!.value!;

        await h.expectRefused(h.plugin.signInSilently, 'sign_in_failed');
        expect(h.store!.value, same(before));
      },
    );

    flowTest(
      '8: a refresh without an ID token hands out no expired one',
      () async {
        // The first ID token is usable for less than the 60 s margin.
        final Harness h = Harness()
          ..google.expiresIn = 30
          ..google.idTokenLifetime = 30;
        await h.signIn();
        h.google.refreshIdToken = false;
        h.google.expiresIn = 3600;

        final GoogleSignInUserData? user = await h.plugin.signInSilently();

        expect(h.google.at('token').last.isRefresh, isTrue);
        expect(user!.id, 'sub-1');
        expect(user.idToken, isNull);
        expect(
          (await h.plugin.getTokens(email: 'ada@example.com')).idToken,
          isNull,
        );
      },
    );

    flowTest('8: a refreshed ID token is validated again (endpoint mode: '
        'its signature too)', () async {
      final Harness h = await signedInStale(endpoint: true);
      h.google.signingKey = testKeyB;

      await h.expectRefused(h.plugin.signInSilently, 'sign_in_failed');
    });

    flowTest('10: concurrent getTokens make one refresh', () async {
      final Harness h = await signedInStale();
      h.google.expiresIn = 3600;

      await Future.wait(<Future<Object?>>[
        h.plugin.getTokens(email: 'ada@example.com'),
        h.plugin.getTokens(email: 'ada@example.com'),
        h.plugin.signInSilently(),
      ]);

      expect(
        h.google.at('token').where((Recorded r) => r.isRefresh),
        hasLength(1),
      );
    });

    flowTest('10: invalid_grant clears the session and gives '
        'sign_in_required', () async {
      final Harness h = await signedInStale();
      h.google.overrides['token'] = (_) async => FakeAnswer.json(
        <String, Object?>{'error': 'invalid_grant'},
        status: 400,
      );

      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_required'),
      );
      expect(h.store!.value, isNull);
      expect(h.store!.changes.last, 'delete');
      expect(await h.plugin.isSignedIn(), isFalse);
    });

    flowTest('10: a network error opens no browser', () async {
      final Harness h = await signedInStale();
      h.google.overrides['token'] = (_) async =>
          throw const SocketException('offline');

      await expectLater(
        h.plugin.getTokens(email: 'ada@example.com'),
        platformError('network_error'),
      );
      expect(h.browser.shown, hasLength(1));
      expect(await h.plugin.isSignedIn(), isTrue);
    });

    flowTest('18: a sign-out during a refresh in flight: its result is '
        'written neither to the store nor to memory', () async {
      final Harness h = await signedInStale();
      final Completer<void> release = Completer<void>();
      final Completer<void> reached = Completer<void>();
      FakeAnswer normal(Recorded r) => FakeAnswer.json(<String, Object?>{
        'access_token': 'ya29.late',
        'expires_in': 3600,
        'token_type': 'Bearer',
      });
      h.google.overrides['token'] = (Recorded r) async {
        reached.complete();
        await release.future;
        return normal(r);
      };

      final Future<GoogleSignInUserData?> silent = h.plugin.signInSilently();
      await reached.future;
      await h.plugin.signOut();
      final List<String> afterSignOut = List<String>.of(h.store!.changes);
      release.complete();

      await expectLater(silent, platformError('sign_in_required'));
      expect(h.store!.changes, afterSignOut);
      expect(h.store!.changes.last, 'delete');
      expect(h.store!.value, isNull);
      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_required'),
      );
    });

    flowTest('18: a sign-out during a sign-in in flight: its result is '
        'dropped', () async {
      final Harness h = Harness();
      final Completer<void> release = Completer<void>();
      final Completer<void> reached = Completer<void>();
      h.google.overrides['userinfo'] = (_) async {
        reached.complete();
        await release.future;
        return FakeAnswer.json(<String, Object?>{
          'sub': 'sub-1',
          'email': 'ada@example.com',
          'email_verified': true,
        });
      };

      final Future<GoogleSignInUserData?> signIn = h.signIn();
      await reached.future;
      await h.plugin.signOut();
      release.complete();

      await expectLater(signIn, platformError('sign_in_failed'));
      expect(h.store!.changes, <String>['delete']);
      expect(await h.plugin.isSignedIn(), isFalse);
      expect(await h.revoked(), <String>['refresh-token-1']);
    });
    flowTest('18: a sign-out while the sign-in is being written comes after '
        'it: signed out, and the store ends empty', () async {
      final Harness h = Harness();
      final Completer<void> gate = Completer<void>();
      h.store!.writeGate = gate;

      final Future<GoogleSignInUserData?> signIn = h.signIn();
      while (!h.store!.ops.contains('write')) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final Future<void> signOut = h.plugin.signOut();
      gate.complete();
      await signOut;

      expect((await signIn)!.id, 'sub-1');
      expect(h.store!.changes, <String>['write', 'delete']);
      expect(h.store!.value, isNull);
      expect(await h.plugin.isSignedIn(), isFalse);
    });
  });

  group('11: disconnect', () {
    flowTest('clears locally first, then POSTs the refresh token in the body; '
        'the user id is dropped', () async {
      final Harness h = Harness();
      await h.signIn();
      h.google.overrides['revoke'] = (Recorded r) async {
        // Already cleared when Google is asked.
        expect(h.store!.value, isNull);
        return FakeAnswer(200, '');
      };

      await h.plugin.disconnect();

      final Recorded revoke = h.google.at('revoke').single;
      expect(revoke.method, 'POST');
      expect(revoke.url.query, isEmpty);
      expect(revoke.fields, <String, String>{'token': 'refresh-token-1'});
      expect(h.store!.changes.last, 'delete');
      await h.signIn();
      expect(query(h.browser.authorizationUrl, 'login_hint'), isNull);
    });

    flowTest(
      'offline: local state is cleared and the error has no token',
      () async {
        final Harness h = Harness();
        await h.signIn();
        h.google.overrides['revoke'] = (_) async =>
            throw const SocketException('offline');

        Object? error;
        try {
          await h.plugin.disconnect();
        } catch (e) {
          error = e;
        }
        expect(error, isA<PlatformException>());
        expect((error! as PlatformException).code, 'network_error');
        expect('$error', isNot(contains('refresh-token-1')));
        expect(h.store!.value, isNull);
        expect(await h.plugin.isSignedIn(), isFalse);
      },
    );

    flowTest('a 400 invalid_token for the refresh token is success', () async {
      final Harness h = Harness();
      await h.signIn();
      h.google.overrides['revoke'] = (_) async => FakeAnswer.json(
        <String, Object?>{'error': 'invalid_token'},
        status: 400,
      );

      await h.plugin.disconnect();
    });

    flowTest('with only an access token, tokenUnknown is not called '
        'success', () async {
      // The session of an earlier run: no refresh token (memory only).
      final Harness first = Harness();
      await first.signIn();
      final Harness h = Harness(sessionStore: first.store);
      h.google.overrides['revoke'] = (_) async => FakeAnswer.json(
        <String, Object?>{'error': 'invalid_token'},
        status: 400,
      );

      await expectLater(
        h.plugin.disconnect(),
        platformError(revokeUnconfirmedError),
      );
      expect(h.google.at('revoke').single.fields['token'], 'ya29.access-1');
      expect(h.store!.value, isNull);
    });

    flowTest('a revoked access token of an earlier run is success', () async {
      final Harness first = Harness();
      await first.signIn();
      final Harness h = Harness(sessionStore: first.store);

      await h.plugin.disconnect();
      expect(h.google.at('revoke').single.fields['token'], 'ya29.access-1');
    });
  });

  group('the store (the secure store and BL1 come in the store PR)', () {
    flowTest('12: after a sign-in the store holds one value for the client, '
        'without the refresh token', () async {
      final _MapStore map = _MapStore();
      final Harness h = Harness(store: map);

      await h.signIn();

      expect(map.values.keys, <String>['DataStorage___${clientId}__session']);
      final String value = map.values.values.single;
      expect(value, isNot(contains('refresh-token-1')));
      expect(value, contains('ya29.access-1'));
      expect(await h.plugin.isSignedIn(), isTrue);
    });

    flowTest('a new run reads the session back; with no refresh token it '
        'needs a sign-in once the access token is old', () async {
      final _MapStore map = _MapStore();
      final Harness first = Harness(store: map)..google.expiresIn = 30;
      await first.signIn();

      final Harness h = Harness(store: map);
      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_required'),
      );
      expect(h.google.requests, isEmpty);

      final _MapStore fresh = _MapStore();
      await Harness(store: fresh).signIn();
      final GoogleSignInUserData? user = await Harness(
        store: fresh,
      ).plugin.signInSilently();
      expect(user!.id, 'sub-1');
    });

    flowTest('a 0.3 session (per-field keys) is not read', () async {
      final _MapStore map = _MapStore()
        ..set('DataStorage___${clientId}__accessToken', 'old')
        ..set('DataStorage___${clientId}__idToken', 'old')
        ..set('DataStorage___${clientId}__expiresAt', '2999-01-01T00:00:00Z')
        ..set('DataStorage___${clientId}__id', 'old-sub')
        ..set('DataStorage___${clientId}__email', 'old@example.com');
      final Harness h = Harness(store: map);

      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_required'),
      );
    });

    flowTest('13: signOut removes this client only, keeps the app\'s keys, '
        'and is complete when it returns', () async {
      final _MapStore map = _MapStore()
        ..set('DataStorage___other.apps.googleusercontent.com__session', 'x')
        ..set('app_setting', 'kept');
      final Harness h = Harness(store: map);
      await h.signIn();

      await h.plugin.signOut();

      expect(map.values, <String, String>{
        'DataStorage___other.apps.googleusercontent.com__session': 'x',
        'app_setting': 'kept',
      });
      // The user id stays as the login hint.
      await h.signIn();
      expect(query(h.browser.authorizationUrl, 'login_hint'), 'sub-1');
    });

    flowTest('17: a store that fails without being unavailable gives '
        'sign_in_failed, and nothing is written or deleted', () async {
      final FakeSessionStore failing = FakeSessionStore()..failRead = true;
      final Harness h = Harness(sessionStore: failing);

      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_failed'),
      );
      await h.signIn();
      await h.plugin.signOut();
      expect(failing.changes, isEmpty);

      final FakeSessionStore failed = FakeSessionStore()
        ..state = SessionStoreAvailability.failed;
      final Harness h2 = Harness(sessionStore: failed);
      await expectLater(
        h2.plugin.signInSilently(),
        platformError('sign_in_failed'),
      );
      expect(failed.ops, <String>['availability']);
    });

    flowTest('memory-only: the store is never read, written or deleted, '
        'sign-out included', () async {
      final FakeSessionStore memoryOnly = FakeSessionStore()
        ..state = SessionStoreAvailability.memoryOnly;
      final Harness h = Harness(sessionStore: memoryOnly);

      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_required'),
      );
      await h.signIn();
      expect((await h.plugin.signInSilently())!.id, 'sub-1');
      await h.plugin.signOut();
      await h.signIn();
      await h.plugin.disconnect();
      expect(memoryOnly.ops, <String>['availability']);
    });

    flowTest('clearAuthCache drops the access token only', () async {
      final Harness h = Harness();
      await h.signIn();

      await h.plugin.clearAuthCache(token: 'ya29.access-1');

      expect(h.store!.value!.accessToken, isNull);
      expect(h.google.at('revoke'), isEmpty);
      final GoogleSignInTokenData tokens = await h.plugin.getTokens(
        email: 'ada@example.com',
      );
      expect(tokens.accessToken, 'ya29.access-2');
      expect(h.google.at('token').last.isRefresh, isTrue);
    });
  });

  group('20: scopes', () {
    const String extra = 'https://www.googleapis.com/auth/drive.file';

    flowTest('requestScopes asks for the union with prompt=consent and the '
        'user as login_hint; canAccessScopes answers', () async {
      final Harness h = Harness();
      await h.signIn();
      expect(await h.plugin.canAccessScopes(<String>[extra]), isFalse);
      expect(await h.plugin.canAccessScopes(<String>['email']), isTrue);

      expect(await h.plugin.requestScopes(<String>[extra]), isTrue);
      await h.browser.done;

      final Uri auth = h.browser.authorizationUrl!;
      expect(query(auth, 'prompt'), 'consent');
      expect(query(auth, 'login_hint'), 'sub-1');
      expect(
        query(auth, 'scope')!.split(' '),
        containsAll(<String>['openid', 'email', 'profile', extra]),
      );
      expect(await h.plugin.canAccessScopes(<String>[extra]), isTrue);
    });

    flowTest(
      'requestScopes refuses another account; the session stays',
      () async {
        final Harness h = Harness();
        await h.signIn();
        final StoredSession before = h.store!.value!;
        h.google.subject = 'someone-else';

        await expectLater(
          h.plugin.requestScopes(<String>[extra]),
          platformError('sign_in_failed'),
        );
        await h.browser.done;
        expect(h.store!.value, same(before));
        expect((await h.plugin.signInSilently())!.id, 'sub-1');
        expect(await h.plugin.canAccessScopes(<String>[extra]), isFalse);
      },
    );

    flowTest(
      'granted scopes are those of the token response, replaced',
      () async {
        final Harness h = Harness();
        await h.signIn();
        h.google.overrides['token'] = (Recorded r) async =>
            FakeAnswer.json(<String, Object?>{
              'access_token': 'ya29.narrow',
              'expires_in': 3600,
              'token_type': 'Bearer',
              'scope': 'openid',
              'id_token': h.google.idToken(forRefresh: false),
            });

        await h.plugin.signOut();
        await h.signIn();
        expect(await h.plugin.canAccessScopes(<String>['email']), isFalse);
      },
    );
  });

  group('M1: commits do not interleave', () {
    /// Stalls the next refresh at the token endpoint; exchanges go through.
    (Completer<void> reached, Completer<void> release) stallRefresh(Harness h) {
      final Completer<void> reached = Completer<void>();
      final Completer<void> release = Completer<void>();
      h.google.overrides['token'] = (Recorded r) async {
        if (!r.isRefresh) {
          return _default(h, r);
        }
        reached.complete();
        await release.future;
        return FakeAnswer.json(<String, Object?>{
          'access_token': 'ya29.stale-refresh',
          'expires_in': 3600,
          'token_type': 'Bearer',
          'scope': 'openid email profile',
        });
      };
      return (reached, release);
    }

    flowTest('a refresh of A overtaken by a sign-in as B is dropped: memory '
        'and store hold B', () async {
      final Harness h = Harness()..google.expiresIn = 30;
      await h.signIn();
      final (Completer<void> reached, Completer<void> release) = stallRefresh(
        h,
      );
      final Future<GoogleSignInUserData?> silent = h.plugin.signInSilently();
      await reached.future;
      h.google
        ..subject = 'sub-B'
        ..expiresIn = 3600;
      // The stalled refresh's own userinfo still answers for A.
      h.google.overrides['userinfo'] = (Recorded r) async =>
          r.headers['authorization'] == 'Bearer ya29.stale-refresh'
          ? FakeAnswer.json(<String, Object?>{
              'sub': 'sub-1',
              'email': 'ada@example.com',
              'email_verified': true,
            })
          : _default(h, r);

      expect((await h.signIn())!.id, 'sub-B');
      release.complete();

      await expectLater(silent, platformError('sign_in_required'));
      expect(h.store!.value!.subject, 'sub-B');
      expect(h.store!.value!.accessToken, isNot('ya29.stale-refresh'));
      expect((await h.plugin.signInSilently())!.id, 'sub-B');
    });

    flowTest('a sign-in overtaken by a sign-in that completed first is '
        'dropped and its grant revoked', () async {
      final Harness h = Harness();
      final Completer<void> gate = Completer<void>();
      h.store!.writeGate = gate;
      final Future<GoogleSignInUserData?> first = h.plugin.signIn();
      while (!h.store!.ops.contains('write')) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      // The second run starts while the first one's write is under way.
      h.google
        ..subject = 'sub-B'
        ..refreshTokenOfExchange = 'refresh-token-B';
      final Future<GoogleSignInUserData?> second = h.plugin.signIn();
      while (h.google.at('userinfo').length < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      gate.complete();

      expect((await first)!.id, 'sub-1');
      await expectLater(second, platformError('sign_in_failed'));
      await h.browser.done;
      expect(h.store!.value!.subject, 'sub-1');
      expect((await h.plugin.signInSilently())!.id, 'sub-1');
      expect(await h.revoked(), <String>['refresh-token-B']);
    });

    flowTest('a disconnect during a refresh: the refresh is dropped', () async {
      final Harness h = Harness()..google.expiresIn = 30;
      await h.signIn();
      final (Completer<void> reached, Completer<void> release) = stallRefresh(
        h,
      );
      final Future<GoogleSignInUserData?> silent = h.plugin.signInSilently();
      await reached.future;

      await h.plugin.disconnect();
      release.complete();

      await expectLater(silent, platformError('sign_in_required'));
      expect(h.store!.changes.last, 'delete');
      expect(h.store!.value, isNull);
      expect(await h.plugin.isSignedIn(), isFalse);
    });

    flowTest('a disconnect during a sign-in: the sign-in is dropped and its '
        'grant revoked', () async {
      final Harness h = Harness();
      final Completer<void> reached = Completer<void>();
      final Completer<void> release = Completer<void>();
      h.google.overrides['userinfo'] = (_) async {
        reached.complete();
        await release.future;
        return FakeAnswer.json(<String, Object?>{
          'sub': 'sub-1',
          'email': 'ada@example.com',
          'email_verified': true,
        });
      };
      final Future<GoogleSignInUserData?> signIn = h.signIn();
      await reached.future;

      await expectLater(
        h.plugin.disconnect(),
        platformError(revokeUnconfirmedError),
      );
      release.complete();

      await expectLater(signIn, platformError('sign_in_failed'));
      expect(h.store!.changes, <String>['delete']);
      expect(await h.revoked(), <String>['refresh-token-1']);
    });

    flowTest('clearAuthCache during a commit works on the committed '
        'session', () async {
      final Harness h = Harness()..google.expiresIn = 30;
      await h.signIn();
      final DateTime before = h.store!.value!.accessTokenExpiry;
      h.google.expiresIn = 3600;
      final Completer<void> gate = Completer<void>();
      h.store!.writeGate = gate;
      final int writes = h.store!.ops.where((String o) => o == 'write').length;
      final Future<GoogleSignInUserData?> silent = h.plugin.signInSilently();
      while (h.store!.ops.where((String o) => o == 'write').length == writes) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      final Future<void> clear = h.plugin.clearAuthCache(token: 'x');
      gate.complete();
      await silent;
      await clear;

      final StoredSession stored = h.store!.value!;
      expect(stored.accessToken, isNull);
      expect(stored.accessTokenExpiry.isAfter(before), isTrue);
    });
  });

  group('M2: getTokens recovers the same account only', () {
    flowTest('after a restart, a recovery that picks B is refused; A stays and '
        'B\'s grant is revoked', () async {
      final Harness first = Harness()..google.expiresIn = 30;
      await first.signIn();
      // A new run: the stored session has no refresh token.
      final Harness h = Harness(sessionStore: first.store);
      h.google
        ..subject = 'sub-B'
        ..refreshTokenOfExchange = 'refresh-token-B';
      final StoredSession before = h.store!.value!;

      await expectLater(
        h.plugin.getTokens(email: 'ada@example.com'),
        platformError('sign_in_failed'),
      );
      await h.browser.done;

      expect(query(h.browser.authorizationUrl, 'login_hint'), 'sub-1');
      expect(h.browser.redirectStatus, isNot(200));
      expect(h.store!.value, same(before));
      expect(await h.revoked(), <String>['refresh-token-B']);
    });

    flowTest('the same account is accepted', () async {
      final Harness first = Harness()..google.expiresIn = 30;
      await first.signIn();
      final Harness h = Harness(sessionStore: first.store);

      final GoogleSignInTokenData tokens = await h.plugin.getTokens(
        email: 'ada@example.com',
      );
      await h.browser.done;
      expect(tokens.accessToken, 'ya29.access-1');
      expect(h.store!.value!.subject, 'sub-1');
    });

    flowTest('getTokens refreshes when only the ID token is no longer '
        'usable', () async {
      final Harness h = Harness()..google.idTokenLifetime = 30;
      await h.signIn();

      await h.plugin.getTokens(email: 'ada@example.com');

      expect(h.google.at('token').last.isRefresh, isTrue);
    });
  });

  group('M3: failures of the store in signOut and disconnect', () {
    flowTest('a delete that throws in disconnect: Google is still asked, the '
        'error is a PlatformException, and the plugin is signed out', () async {
      final Harness h = Harness();
      await h.signIn();
      h.store!.failDelete = true;

      Object? error;
      try {
        await h.plugin.disconnect();
      } catch (e) {
        error = e;
      }
      expect(error, isA<PlatformException>());
      expect((error! as PlatformException).code, 'sign_in_failed');
      expect(await h.revoked(), <String>['refresh-token-1']);
      expect(await h.plugin.isSignedIn(), isFalse);
    });

    flowTest('a delete that throws in signOut: a PlatformException, and the '
        'plugin is signed out', () async {
      final Harness h = Harness();
      await h.signIn();
      h.store!.failDelete = true;

      await expectLater(h.plugin.signOut(), platformError('sign_in_failed'));
      expect(await h.plugin.isSignedIn(), isFalse);
      expect(h.google.at('revoke'), isEmpty);
    });

    flowTest('a write that fails: sign_in_failed, not signed in, and the new '
        'grant revoked', () async {
      final Harness h = Harness();
      h.store!.failWrite = true;

      await expectLater(h.signIn(), platformError('sign_in_failed'));
      expect(await h.plugin.isSignedIn(), isFalse);
      expect(await h.revoked(), <String>['refresh-token-1']);
    });

    flowTest(
      'disconnect with no session reports that nothing was revoked',
      () async {
        final Harness h = Harness();
        await expectLater(
          h.plugin.disconnect(),
          platformError(revokeUnconfirmedError),
        );
        expect(h.google.at('revoke'), isEmpty);
      },
    );
  });

  group('M4: the plaintext keys of 0.3', () {
    _MapStore legacyStore() => _MapStore()
      ..set('DataStorage___${clientId}__refreshToken', 'old-refresh')
      ..set('DataStorage___${clientId}__accessToken', 'old-access')
      ..set('DataStorage___${clientId}__idToken', 'old.id.token')
      ..set('DataStorage___${clientId}__expiresAt', '2999-01-01T00:00:00Z')
      ..set('DataStorage___${clientId}__scope', 'openid')
      ..set('DataStorage___${clientId}__id', 'old-sub')
      ..set('app_setting', 'kept');

    flowTest('the first read revokes the old refresh token and deletes the '
        'token keys; the old user id is the login hint', () async {
      final _MapStore map = legacyStore();
      final Harness h = Harness(store: map);

      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_required'),
      );

      expect(h.google.at('revoke').single.fields, <String, String>{
        'token': 'old-refresh',
      });
      expect(map.values.keys.toSet(), <String>{
        'DataStorage___${clientId}__id',
        'app_setting',
      });
      await h.signIn();
      expect(query(h.browser.authorizationUrl, 'login_hint'), 'old-sub');
    });

    flowTest('signOut and disconnect remove them too', () async {
      final _MapStore map = _MapStore();
      final Harness h = Harness(store: map);
      await h.signIn();
      map.set('DataStorage___${clientId}__accessToken', 'old-access');

      await h.plugin.signOut();
      expect(map.values.keys, isNot(contains(endsWith('__accessToken'))));

      await h.signIn();
      map.set('DataStorage___${clientId}__refreshToken', 'old-refresh');
      await h.plugin.disconnect();
      expect(map.values, isEmpty);
      expect(
        h.google.at('revoke').map((Recorded r) => r.fields['token']),
        containsAll(<String>['old-refresh', 'refresh-token-1']),
      );
    });

    flowTest('a stored value that cannot be read is deleted and read as no '
        'session', () async {
      final _MapStore map = _MapStore()
        ..set('DataStorage___${clientId}__session', '{not json');
      final Harness h = Harness(store: map);

      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_required'),
      );
      expect(map.values, isEmpty);
    });
  });

  group('M6 and the refresh', () {
    Future<Harness> stale() async {
      final Harness h = Harness()..google.expiresIn = 30;
      await h.signIn();
      h.google.refreshIdToken = false;
      return h;
    }

    flowTest('a refresh without an ID token whose userinfo is another account '
        'is refused; the session stays', () async {
      final Harness h = await stale();
      h.google.overrides['userinfo'] = (_) async =>
          FakeAnswer.json(<String, Object?>{
            'sub': 'someone-else',
            'email': 'x@example.com',
            'email_verified': true,
          });

      await h.expectRefused(h.plugin.signInSilently, 'sign_in_failed');
      expect(await h.plugin.isSignedIn(), isTrue);
    });

    flowTest('a refresh without an ID token whose email is not verified is '
        'refused', () async {
      final Harness h = await stale();
      h.google.emailVerified = false;

      await h.expectRefused(h.plugin.signInSilently, 'sign_in_failed');
    });

    flowTest('two refreshes one after the other make two requests', () async {
      final Harness h = await stale();

      await h.plugin.signInSilently();
      await h.plugin.signInSilently();

      expect(
        h.google.at('token').where((Recorded r) => r.isRefresh),
        hasLength(2),
      );
    });

    flowTest(
      'a rejected refresh other than invalid_grant keeps the session',
      () async {
        final Harness h = await stale();
        h.google.overrides['token'] = (_) async => FakeAnswer.json(
          <String, Object?>{'error': 'invalid_client'},
          status: 401,
        );

        await h.expectRefused(h.plugin.signInSilently, 'sign_in_failed');
        expect(await h.plugin.isSignedIn(), isTrue);
      },
    );

    flowTest('a token response without scope grants only openid', () async {
      final Harness h = Harness();
      h.google.overrides['token'] = (Recorded r) async =>
          FakeAnswer.json(<String, Object?>{
            'access_token': 'ya29.noscope',
            'expires_in': 3600,
            'token_type': 'Bearer',
            'id_token': h.google.idToken(
              forRefresh: false,
              code: r.fields['code'],
            ),
          });

      await h.signIn();
      expect(await h.plugin.canAccessScopes(<String>['openid']), isTrue);
      expect(await h.plugin.canAccessScopes(<String>['email']), isFalse);
    });

    flowTest('a store that failed is asked again at the next call', () async {
      final Harness first = Harness();
      await first.signIn();
      final FakeSessionStore store = first.store!..failRead = true;
      final Harness h = Harness(sessionStore: store);

      await expectLater(
        h.plugin.signInSilently(),
        platformError('sign_in_failed'),
      );
      store.failRead = false;
      expect((await h.plugin.signInSilently())!.id, 'sub-1');
    });
  });

  group('M5: requestScopes for another account', () {
    flowTest('the browser gets the failed page and the new grant is '
        'revoked', () async {
      final Harness h = Harness();
      await h.signIn();
      h.google
        ..subject = 'someone-else'
        ..refreshTokenOfExchange = 'refresh-token-B';

      await expectLater(
        h.plugin.requestScopes(<String>['https://example.com/x']),
        platformError('sign_in_failed'),
      );
      await h.browser.done;
      expect(h.browser.redirectStatus, isNot(200));
      expect(await h.revoked(), <String>['refresh-token-B']);
      expect(await h.plugin.isSignedIn(), isTrue);
    });

    flowTest('a dropped grant of the account signed in is not revoked: that '
        'would end its session', () async {
      final Harness h = Harness(runTimeout: const Duration(seconds: 2));
      await h.signIn();
      h.google.overrides['userinfo'] = (_) => Completer<FakeAnswer>().future;

      await expectLater(
        h.plugin.requestScopes(<String>['https://example.com/x']),
        throwsA(isA<PlatformException>()),
      );
      await h.browser.done;
      expect(await h.revoked(), isEmpty);
      expect(await h.plugin.isSignedIn(), isTrue);
    });

    flowTest('a scope with a space is refused before anything runs', () async {
      final Harness h = Harness();
      await h.signIn();
      expect(
        () => h.plugin.requestScopes(<String>['a b']),
        throwsArgumentError,
      );
    });
  });

  group('re-check of 1c71446b', () {
    FakeAnswer userinfoOf(String sub) => FakeAnswer.json(<String, Object?>{
      'sub': sub,
      'email': 'ada@example.com',
      'email_verified': true,
    });

    flowTest('1: clearAuthCache in memory-only mode never writes', () async {
      final FakeSessionStore memoryOnly = FakeSessionStore()
        ..state = SessionStoreAvailability.memoryOnly;
      final Harness h = Harness(sessionStore: memoryOnly);
      await h.signIn();

      await h.plugin.clearAuthCache(token: 'x');

      expect(memoryOnly.ops, <String>['availability']);
      final GoogleSignInTokenData tokens = await h.plugin.getTokens(
        email: 'ada@example.com',
      );
      expect(tokens.accessToken, isNot('ya29.access-1'));
    });

    flowTest(
      '2: an exchange that ends after its run has its grant revoked',
      () async {
        // A negative margin lets the exchange outlive the 1 s run.
        final Harness h = Harness(
          runTimeout: const Duration(seconds: 1),
          deadlineMargin: const Duration(seconds: -3),
        );
        h.google.overrides['token'] = (Recorded r) async {
          await Future<void>.delayed(const Duration(milliseconds: 1500));
          return _default(h, r);
        };

        await expectLater(h.signIn(), platformError('sign_in_failed'));
        await Future<void>.delayed(const Duration(milliseconds: 1000));
        expect(await h.revoked(), <String>['refresh-token-1']);
        expect(h.store!.changes, isEmpty);
      },
    );

    flowTest('3: a refresh with an ID token whose userinfo is another account '
        'is refused', () async {
      final Harness h = Harness()..google.expiresIn = 30;
      await h.signIn();
      h.google.overrides['userinfo'] = (_) async => userinfoOf('someone-else');

      await h.expectRefused(h.plugin.signInSilently, 'sign_in_failed');
      expect(h.google.at('token').last.isRefresh, isTrue);
    });

    flowTest('4: a late invalid_grant of A\'s old refresh does not end the '
        'newer session B', () async {
      final Harness h = Harness()..google.expiresIn = 30;
      await h.signIn();
      final Completer<void> reached = Completer<void>();
      final Completer<void> release = Completer<void>();
      h.google.overrides['token'] = (Recorded r) async {
        if (!r.isRefresh) {
          return _default(h, r);
        }
        reached.complete();
        await release.future;
        return FakeAnswer.json(<String, Object?>{
          'error': 'invalid_grant',
        }, status: 400);
      };
      final Future<GoogleSignInUserData?> silent = h.plugin.signInSilently();
      await reached.future;
      h.google
        ..subject = 'sub-B'
        ..expiresIn = 3600;

      expect((await h.signIn())!.id, 'sub-B');
      release.complete();

      await expectLater(silent, platformError('sign_in_required'));
      expect(h.store!.value!.subject, 'sub-B');
      expect(h.store!.changes.last, 'write');
      expect((await h.plugin.signInSilently())!.id, 'sub-B');
    });

    flowTest('5: a refresh started before a sign-in is not handed to a caller '
        'after it', () async {
      final Harness h = Harness()..google.expiresIn = 30;
      await h.signIn();
      final Completer<void> reached = Completer<void>();
      final Completer<void> release = Completer<void>();
      bool first = true;
      h.google.overrides['token'] = (Recorded r) async {
        if (r.isRefresh && first) {
          first = false;
          reached.complete();
          await release.future;
        }
        return _default(h, r);
      };
      final Future<GoogleSignInUserData?> old = h.plugin.signInSilently();
      await reached.future;
      // B signs in; its access token is old at once too.
      h.google.subject = 'sub-B';
      expect((await h.signIn())!.id, 'sub-B');

      final GoogleSignInUserData? user = await h.plugin.signInSilently();
      release.complete();

      expect(user!.id, 'sub-B');
      await expectLater(old, throwsA(isA<PlatformException>()));
      expect(
        h.google.at('token').where((Recorded r) => r.isRefresh),
        hasLength(2),
      );
    });

    flowTest('6: a slow exchange leaves less time to a stalled userinfo: it '
        'ends before the run does', () async {
      final Harness h = Harness(runTimeout: const Duration(seconds: 3));
      h.google.overrides['token'] = (Recorded r) async {
        await Future<void>.delayed(const Duration(milliseconds: 1500));
        return _default(h, r);
      };
      h.google.overrides['userinfo'] = (_) => Completer<FakeAnswer>().future;
      final Duration start = h.google.clock.elapsed;

      await expectLater(h.signIn(), throwsA(isA<PlatformException>()));
      await Future<void>.delayed(const Duration(milliseconds: 500));

      expect(h.google.closedAt, hasLength(h.google.requests.length));
      expect(
        h.google.closedAt.last - start,
        lessThan(const Duration(milliseconds: 2800)),
      );
    });

    flowTest('7: clearAuthCache with a failing write: sign_in_failed, and the '
        'access token stays', () async {
      final Harness h = Harness();
      await h.signIn();
      h.store!.failWrite = true;

      await expectLater(
        h.plugin.clearAuthCache(token: 'x'),
        platformError('sign_in_failed'),
      );
      expect(
        (await h.plugin.getTokens(email: 'ada@example.com')).accessToken,
        'ya29.access-1',
      );
    });
  });
}

/// The fake's own answer for [r], bypassing overrides.
Future<FakeAnswer> _default(Harness h, Recorded r) {
  final Map<String, Responder> saved = Map<String, Responder>.of(
    h.google.overrides,
  );
  h.google.overrides.clear();
  return h.google
      .answerFor(r)
      .whenComplete(() => h.google.overrides.addAll(saved));
}

class _MapStore extends Store {
  final Map<String, String> values = <String, String>{};

  @override
  void set(String key, String value) => values[key] = value;

  @override
  void remove(String key) => values.remove(key);

  @override
  String? get(String key) => values[key];

  @override
  void clearAll() => values.clear();
}
