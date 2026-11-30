import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_dart/src/google_keys.dart';
import 'package:google_sign_in_dart/src/id_token_validator.dart';
import 'package:google_sign_in_dart/src/token_client.dart';

import 'support/fakes.dart';
import 'support/test_keys.dart';

void main() {
  late FakeGoogle google;
  late DateTime now;
  late GoogleSigningKeyCache cache;
  const Duration timeout = Duration(seconds: 5);

  setUp(() {
    google = FakeGoogle();
    now = DateTime.utc(2026, 11, 30, 12);
    cache = GoogleSigningKeyCache(
      GoogleTokenClient.endpoint(
        clientId: clientId,
        exchangeEndpoint: relay,
        httpClientFactory: google.client,
      ),
      now: () => now,
    );
  });

  void serve(String? cacheControl, [List<Map<String, Object?>>? keys]) {
    google.overrides['certs'] = (_) async => FakeAnswer.json(
      <String, Object?>{'keys': keys ?? google.jwks},
      headers: <String, String>{'cache-control': ?cacheControl},
    );
  }

  int fetches() => google.at('certs').length;

  test('the set is kept for its max-age', () async {
    serve('public, max-age=3600');
    await cache.keys(refetch: false, timeout: timeout);
    now = now.add(const Duration(minutes: 59));
    await cache.keys(refetch: false, timeout: timeout);
    expect(fetches(), 1);
    now = now.add(const Duration(minutes: 2));
    await cache.keys(refetch: false, timeout: timeout);
    expect(fetches(), 2);
  });

  test('a short or missing max-age counts as 5 minutes', () async {
    for (final String? header in <String?>['max-age=10', null]) {
      serve(header);
      final int before = fetches();
      await cache.keys(refetch: true, timeout: timeout);
      now = now.add(const Duration(minutes: 4));
      await cache.keys(refetch: false, timeout: timeout);
      expect(fetches(), before + 1);
      now = now.add(const Duration(minutes: 2));
      await cache.keys(refetch: false, timeout: timeout);
      expect(fetches(), before + 2);
      now = now.add(const Duration(minutes: 10));
    }
  });

  test('a long max-age counts as a day', () async {
    serve('max-age=99999999');
    await cache.keys(refetch: false, timeout: timeout);
    now = now.add(const Duration(hours: 23));
    await cache.keys(refetch: false, timeout: timeout);
    expect(fetches(), 1);
    now = now.add(const Duration(hours: 2));
    await cache.keys(refetch: false, timeout: timeout);
    expect(fetches(), 2);
  });

  test('a refetch within a minute of the last fetch is not made', () async {
    serve('max-age=3600');
    await cache.keys(refetch: false, timeout: timeout);
    now = now.add(const Duration(seconds: 30));
    await cache.keys(refetch: true, timeout: timeout);
    expect(fetches(), 1);
    now = now.add(const Duration(seconds: 31));
    await cache.keys(refetch: true, timeout: timeout);
    expect(fetches(), 2);
  });

  test('callers share one fetch', () async {
    final Completer<void> release = Completer<void>();
    google.overrides['certs'] = (_) async {
      await release.future;
      return FakeAnswer.json(<String, Object?>{'keys': google.jwks});
    };
    final Future<Object?> a = cache.keys(refetch: false, timeout: timeout);
    final Future<Object?> b = cache.keys(refetch: true, timeout: timeout);
    release.complete();
    await Future.wait(<Future<Object?>>[a, b]);
    expect(fetches(), 1);
  });

  test('a caller waits no longer than its own timeout', () async {
    google.overrides['certs'] = (_) => Completer<FakeAnswer>().future;
    final Stopwatch clock = Stopwatch()..start();
    await expectLater(
      cache.keys(refetch: false, timeout: const Duration(milliseconds: 200)),
      throwsA(isA<TokenClientException>()),
    );
    expect(clock.elapsed, lessThan(const Duration(seconds: 2)));
  });

  test('a rotated key is accepted after the refetch interval', () async {
    final List<Map<String, Object?>> keys = <Map<String, Object?>>[
      testKeyA.jwk('kA'),
    ];
    google.overrides['certs'] = (_) async => FakeAnswer.json(
      <String, Object?>{'keys': List<Object?>.of(keys)},
      headers: <String, String>{'cache-control': 'max-age=3600'},
    );
    final IdTokenClaimsSource source = VerifiedIdTokenClaims.google(
      ({required bool refetch}) =>
          cache.keys(refetch: refetch, timeout: timeout),
    );
    final String token = signedJwt(
      <String, Object?>{'alg': 'RS256', 'kid': 'kB'},
      <String, Object?>{'sub': 's'},
      key: testKeyB,
    );

    await cache.keys(refetch: false, timeout: timeout);
    keys.add(testKeyB.jwk('kB'));
    expect(await source.claimsOf(token), isNull);
    expect(fetches(), 1);

    now = now.add(const Duration(minutes: 2));
    expect(await source.claimsOf(token), isNotNull);
    expect(fetches(), 2);
  });
}
