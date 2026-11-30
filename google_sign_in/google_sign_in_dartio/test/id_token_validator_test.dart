import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_dartio/src/id_token_validator.dart';
import 'package:secure_flow/crypto.dart';

import 'support/test_keys.dart';

const String clientId = '1234-abc.apps.googleusercontent.com';
const String nonce = 'kN3q~raw.nonce_of-this-sign-in-0123456789abc';
const String subject = '110169484474386276334';

/// 2026-11-29T12:00:00Z, in seconds.
const int nowSeconds = 1795953600;
final DateTime now = DateTime.fromMillisecondsSinceEpoch(
  nowSeconds * 1000,
  isUtc: true,
);

/// The claims of a good Google ID token for [clientId], issued a minute ago.
Map<String, Object?> goodClaims() => <String, Object?>{
  'iss': 'https://accounts.google.com',
  'azp': clientId,
  'aud': clientId,
  'sub': subject,
  'hd': 'example.com',
  'email': 'token@example.com',
  'nonce': nonce,
  'iat': nowSeconds - 60,
  'exp': nowSeconds + 3540,
};

/// [goodClaims] with [changes] applied; a null value removes the claim.
Map<String, Object?> claimsWith(Map<String, Object?> changes) {
  final Map<String, Object?> claims = goodClaims();
  changes.forEach((String name, Object? value) {
    if (value == null) {
      claims.remove(name);
    } else {
      claims[name] = value;
    }
  });
  return claims;
}

String segment(String json) =>
    base64Url.encode(utf8.encode(json)).replaceAll('=', '');

/// A JWT whose payload is [payloadJson], signed with the test key A as `k1`.
String jwtOfJson(String payloadJson) => signedJwtOfJson(
  <String, Object?>{'alg': 'RS256', 'kid': 'k1'},
  payloadJson,
  key: testKeyA,
);

String jwt(Map<String, Object?> claims) => jwtOfJson(jsonEncode(claims));

/// The source of direct mode.
const IdTokenClaimsSource direct = DirectIdTokenClaims();

/// A source of endpoint mode with the key that signs every [jwt]: it accepts them all.
final IdTokenClaimsSource verified = VerifiedIdTokenClaims.google(
  ({required bool refetch}) async => <Map<String, Object?>>[testKeyA.jwk('k1')],
);

Future<Checked<ValidatedIdToken>> signInToken(
  String idToken, {
  IdTokenClaimsSource source = direct,
  IdTokenExchangeMode mode = IdTokenExchangeMode.direct,
  String? hostedDomain,
  String expectedNonce = nonce,
  DateTime? at,
}) async => validateSignInIdToken(
  await source.claimsOf(idToken),
  mode: mode,
  clientId: clientId,
  nonce: expectedNonce,
  hostedDomain: hostedDomain,
  now: at ?? now,
);

Future<Checked<ValidatedIdToken>> signIn(
  Map<String, Object?> claims, {
  IdTokenClaimsSource source = direct,
  IdTokenExchangeMode mode = IdTokenExchangeMode.direct,
  String? hostedDomain,
  String expectedNonce = nonce,
  DateTime? at,
}) => signInToken(
  jwt(claims),
  source: source,
  mode: mode,
  hostedDomain: hostedDomain,
  expectedNonce: expectedNonce,
  at: at,
);

Future<Checked<ValidatedIdToken>> refresh(
  Map<String, Object?> claims, {
  IdTokenClaimsSource source = direct,
  IdTokenExchangeMode mode = IdTokenExchangeMode.direct,
  String storedSubject = subject,
  String? hostedDomain,
}) async => validateRefreshedIdToken(
  await source.claimsOf(jwt(claims)),
  mode: mode,
  clientId: clientId,
  storedSubject: storedSubject,
  hostedDomain: hostedDomain,
  now: now,
);

void expectRefused<T extends Object>(
  Checked<T> result,
  IdTokenFailureReason reason,
) {
  expect(result.isAccepted, isFalse, reason: 'accepted, expected $reason');
  expect(result.value, isNull);
  expect(result.failure!.reason, reason);
}

ValidatedIdToken expectAccepted(Checked<ValidatedIdToken> result) {
  expect(result.failure, isNull, reason: '${result.failure}');
  expect(result.isAccepted, isTrue);
  return result.value!;
}

DateTime atSeconds(num seconds) =>
    DateTime.fromMillisecondsSinceEpoch((seconds * 1000).floor(), isUtc: true);

void main() {
  group('sign-in', () {
    test('a good token is accepted, with the token itself', () async {
      final String idToken = jwt(goodClaims());

      final ValidatedIdToken token = expectAccepted(await signInToken(idToken));

      expect(token.idToken, idToken);
      expect(token.subject, subject);
      expect(token.expiry, atSeconds(nowSeconds + 3540));
      expect(token.hostedDomain, 'example.com');
      expect(token.signatureVerified, isFalse);
    });

    test('the short issuer form is accepted', () async {
      expectAccepted(
        await signIn(
          claimsWith(<String, Object?>{'iss': 'accounts.google.com'}),
        ),
      );
    });

    test('a token without azp and without hd is accepted', () async {
      final ValidatedIdToken token = expectAccepted(
        await signIn(claimsWith(<String, Object?>{'azp': null, 'hd': null})),
      );

      expect(token.hostedDomain, isNull);
    });

    test('what is not a JWT is refused', () async {
      expectRefused(
        await signInToken('not.a-jwt'),
        IdTokenFailureReason.unreadable,
      );
      expectRefused(await signInToken(''), IdTokenFailureReason.unreadable);
    });

    group('iss', () {
      for (final Object? iss in <Object?>[
        null,
        'https://accounts.google.com/',
        'http://accounts.google.com',
        'https://accounts.google.com.evil.example',
        'https://evil.example',
        'ACCOUNTS.GOOGLE.COM',
        '',
        7,
        <String>['https://accounts.google.com'],
      ]) {
        test('$iss is refused', () async {
          expectRefused(
            await signIn(claimsWith(<String, Object?>{'iss': iss})),
            IdTokenFailureReason.issuer,
          );
        });
      }
    });

    group('aud', () {
      for (final Object? aud in <Object?>[
        null,
        'other.apps.googleusercontent.com',
        '$clientId ',
        '',
        7,
        <String, Object?>{clientId: true},
        // An array is refused whatever it holds, with azp equal to the client id (goodClaims).
        <String>[],
        <String>[clientId],
        <String>[clientId, 'other.apps.googleusercontent.com'],
        <String>['other.apps.googleusercontent.com'],
        <Object?>[clientId, 7],
      ]) {
        test('$aud is refused', () async {
          expectRefused(
            await signIn(claimsWith(<String, Object?>{'aud': aud})),
            IdTokenFailureReason.audience,
          );
        });
      }

      test('an array without azp is refused as an audience too', () async {
        expectRefused(
          await signIn(
            claimsWith(<String, Object?>{
              'aud': <String>[clientId],
              'azp': null,
            }),
          ),
          IdTokenFailureReason.audience,
        );
      });
    });

    group('azp', () {
      for (final Object azp in <Object>[
        'other.apps.googleusercontent.com',
        '',
        7,
        <String>[clientId],
      ]) {
        test('$azp is refused', () async {
          expectRefused(
            await signIn(claimsWith(<String, Object?>{'azp': azp})),
            IdTokenFailureReason.authorizedParty,
          );
        });
      }

      test('a JSON null is refused: the claim is present', () async {
        final Map<String, Object?> claims = goodClaims()..['azp'] = null;

        expectRefused(
          await signIn(claims),
          IdTokenFailureReason.authorizedParty,
        );
      });
    });

    group('exp', () {
      test('a missing exp is refused', () async {
        expectRefused(
          await signIn(claimsWith(<String, Object?>{'exp': null})),
          IdTokenFailureReason.expiry,
        );
      });

      for (final Object exp in <Object>[
        '${nowSeconds + 3540}',
        true,
        <int>[nowSeconds + 3540],
        -1,
      ]) {
        test('$exp (${exp.runtimeType}) is refused', () async {
          expectRefused(
            await signIn(claimsWith(<String, Object?>{'exp': exp})),
            IdTokenFailureReason.expiry,
          );
        });
      }

      test('an expired token is refused', () async {
        expectRefused(
          await signIn(
            claimsWith(<String, Object?>{
              'iat': nowSeconds - 7200,
              'exp': nowSeconds - 3600,
            }),
          ),
          IdTokenFailureReason.expiry,
        );
      });

      test('the skew is 60 seconds, and the end of it is refused', () async {
        expect(idTokenClockSkew, const Duration(seconds: 60));
        expectAccepted(
          await signIn(
            claimsWith(<String, Object?>{
              'iat': nowSeconds - 3600,
              'exp': nowSeconds - 59,
            }),
          ),
        );
        expectRefused(
          await signIn(
            claimsWith(<String, Object?>{
              'iat': nowSeconds - 3600,
              'exp': nowSeconds - 60,
            }),
          ),
          IdTokenFailureReason.expiry,
        );
      });

      test('a fractional exp is read, and rounded down', () async {
        final ValidatedIdToken token = expectAccepted(
          await signIn(
            claimsWith(<String, Object?>{'exp': nowSeconds + 100.0007}),
          ),
        );

        expect(token.expiry, atSeconds(nowSeconds + 100));
        expectRefused(
          await signIn(
            claimsWith(<String, Object?>{
              'iat': nowSeconds - 3600,
              'exp': nowSeconds - 60.5,
            }),
          ),
          IdTokenFailureReason.expiry,
        );
      });

      test('an exp more than a day ahead is refused', () async {
        expect(idTokenMaxLifetime, const Duration(days: 1));
        expectAccepted(
          await signIn(
            claimsWith(<String, Object?>{'exp': nowSeconds + 86400}),
          ),
        );
        for (final Object exp in <Object>[
          nowSeconds + 86401,
          8640000000000,
          1e300,
          9223372036854775807,
        ]) {
          expectRefused(
            await signIn(claimsWith(<String, Object?>{'exp': exp})),
            IdTokenFailureReason.expiry,
          );
        }
      });

      test('an infinite exp is refused, not thrown', () async {
        final String token = jwtOfJson(
          jsonEncode(
            goodClaims(),
          ).replaceFirst('"exp":${nowSeconds + 3540}', '"exp":1e999'),
        );

        expect(unverifiedJwtClaims(token)!['exp'], double.infinity);
        expectRefused(await signInToken(token), IdTokenFailureReason.expiry);
      });
    });

    group('iat', () {
      for (final Object? iat in <Object?>[
        null,
        '${nowSeconds - 60}',
        true,
        -1,
      ]) {
        test('$iat is refused', () async {
          expectRefused(
            await signIn(claimsWith(<String, Object?>{'iat': iat})),
            IdTokenFailureReason.issuedAt,
          );
        });
      }

      test(
        'an iat ahead of this clock is accepted: the clock may be slow',
        () async {
          expectAccepted(
            await signIn(claimsWith(<String, Object?>{'iat': nowSeconds + 61})),
          );
          expectAccepted(
            await signIn(
              claimsWith(<String, Object?>{
                'iat': nowSeconds + 1800,
                'exp': nowSeconds + 5400,
              }),
            ),
          );
        },
      );

      test(
        'an iat equal to exp is accepted, one after it is refused',
        () async {
          expectAccepted(
            await signIn(
              claimsWith(<String, Object?>{
                'iat': nowSeconds + 20,
                'exp': nowSeconds + 20,
              }),
            ),
          );
          expectRefused(
            await signIn(
              claimsWith(<String, Object?>{
                'iat': nowSeconds + 21,
                'exp': nowSeconds + 20,
              }),
            ),
            IdTokenFailureReason.issuedAt,
          );
        },
      );
    });

    group('nonce', () {
      test('a missing nonce is refused', () async {
        expectRefused(
          await signIn(claimsWith(<String, Object?>{'nonce': null})),
          IdTokenFailureReason.nonce,
        );
      });

      for (final Object wrong in <Object>[
        'another-nonce',
        '$nonce.',
        nonce.substring(1),
        nonce.toUpperCase(),
        '',
        7,
        <String>[nonce],
      ]) {
        test('$wrong is refused', () async {
          expectRefused(
            await signIn(claimsWith(<String, Object?>{'nonce': wrong})),
            IdTokenFailureReason.nonce,
          );
        });
      }

      test('it is checked when a hosted domain is configured too', () async {
        for (final String hostedDomain in <String>['example.com', '*']) {
          expectRefused(
            await signIn(
              claimsWith(<String, Object?>{'nonce': null}),
              hostedDomain: hostedDomain,
            ),
            IdTokenFailureReason.nonce,
          );
          expectRefused(
            await signIn(
              claimsWith(<String, Object?>{'nonce': 'another-nonce'}),
              hostedDomain: hostedDomain,
            ),
            IdTokenFailureReason.nonce,
          );
        }
      });

      test('an empty expected nonce is a programming error', () async {
        await expectLater(
          signIn(goodClaims(), expectedNonce: ''),
          throwsArgumentError,
        );
        await expectLater(
          signIn(claimsWith(<String, Object?>{'nonce': ''}), expectedNonce: ''),
          throwsArgumentError,
        );
      });

      // The time a comparison takes cannot be asserted, so this pins the source: the nonce claim
      // meets the expected nonce in constantTimeEquals and nowhere else.
      test('the comparison is constantTimeEquals, claim first', () {
        final String source = File(
          'lib/src/id_token_validator.dart',
        ).readAsStringSync();
        final RegExp comparison = RegExp(
          r"final Object\? claimed = claims\['nonce'\];\s*"
          r'if \(claimed is! String \|\| !constantTimeEquals\(claimed, nonce\)\) \{',
        );

        expect(comparison.allMatches(source), hasLength(1));
        expect(RegExp(r'\bclaimed\b').allMatches(source), hasLength(3));
        expect(
          RegExp(r'claimed\s*[!=]=|[!=]=\s*claimed').hasMatch(source),
          isFalse,
        );
      });
    });

    group('hd', () {
      test('without a hostedDomain, hd is not looked at', () async {
        expectAccepted(
          await signIn(claimsWith(<String, Object?>{'hd': 'other.example'})),
        );
      });

      test('without a hostedDomain, an empty hd is no domain', () async {
        final ValidatedIdToken token = expectAccepted(
          await signIn(claimsWith(<String, Object?>{'hd': ''})),
        );

        expect(token.hostedDomain, isNull);
      });

      test('the configured domain is accepted, ASCII case ignored', () async {
        expectAccepted(await signIn(goodClaims(), hostedDomain: 'example.com'));
        expectAccepted(await signIn(goodClaims(), hostedDomain: 'Example.COM'));
        final ValidatedIdToken token = expectAccepted(
          await signIn(
            claimsWith(<String, Object?>{'hd': 'EXAMPLE.Com'}),
            hostedDomain: 'example.com',
          ),
        );

        expect(token.hostedDomain, 'EXAMPLE.Com');
      });

      for (final Object? hd in <Object?>[
        null,
        'other.example',
        'example.com.evil.example',
        'sub.example.com',
        'example.com.',
        ' example.com',
        '*',
        '',
        7,
      ]) {
        test('"$hd" is refused for example.com', () async {
          expectRefused(
            await signIn(
              claimsWith(<String, Object?>{'hd': hd}),
              hostedDomain: 'example.com',
            ),
            IdTokenFailureReason.hostedDomain,
          );
        });
      }

      test(
        'a character that only lower-cases to ASCII is not a match',
        () async {
          // U+212A KELVIN SIGN: toLowerCase() makes it "k".
          expect('Kexample.com'.toLowerCase(), 'kexample.com');
          expectRefused(
            await signIn(
              claimsWith(<String, Object?>{'hd': 'Kexample.com'}),
              hostedDomain: 'kexample.com',
            ),
            IdTokenFailureReason.hostedDomain,
          );
          await expectLater(
            signIn(
              claimsWith(<String, Object?>{'hd': 'kexample.com'}),
              hostedDomain: 'Kexample.com',
            ),
            throwsArgumentError,
          );
        },
      );

      test('* accepts any domain', () async {
        final ValidatedIdToken token = expectAccepted(
          await signIn(
            claimsWith(<String, Object?>{'hd': 'other.example'}),
            hostedDomain: '*',
          ),
        );

        expect(token.hostedDomain, 'other.example');
      });

      for (final Object? hd in <Object?>[null, '', 7]) {
        test('* refuses hd "$hd": a consumer account', () async {
          expectRefused(
            await signIn(
              claimsWith(<String, Object?>{'hd': hd}),
              hostedDomain: '*',
            ),
            IdTokenFailureReason.hostedDomain,
          );
        });
      }

      test('an empty hostedDomain is a programming error', () async {
        await expectLater(
          signIn(goodClaims(), hostedDomain: ''),
          throwsArgumentError,
        );
      });
    });

    group('sub', () {
      for (final Object? sub in <Object?>[null, '', 110169484474386276]) {
        test('$sub is refused', () async {
          expectRefused(
            await signIn(claimsWith(<String, Object?>{'sub': sub})),
            IdTokenFailureReason.subject,
          );
        });
      }
    });

    test('an empty client id is a programming error', () async {
      final IdTokenClaims? claims = await direct.claimsOf(
        jwt(claimsWith(<String, Object?>{'aud': '', 'azp': ''})),
      );

      expect(
        () => validateSignInIdToken(
          claims,
          mode: IdTokenExchangeMode.direct,
          clientId: '',
          nonce: nonce,
          now: now,
        ),
        throwsArgumentError,
      );
    });
  });

  group('exchange mode', () {
    test('endpoint mode refuses claims that were only read', () async {
      expectRefused(
        await signIn(goodClaims(), mode: IdTokenExchangeMode.endpoint),
        IdTokenFailureReason.unverified,
      );
      expectRefused(
        await refresh(goodClaims(), mode: IdTokenExchangeMode.endpoint),
        IdTokenFailureReason.unverified,
      );
    });

    test('endpoint mode accepts verified claims, and says so', () async {
      final String idToken = jwt(goodClaims());

      final ValidatedIdToken token = expectAccepted(
        await signInToken(
          idToken,
          source: verified,
          mode: IdTokenExchangeMode.endpoint,
        ),
      );

      expect(token.signatureVerified, isTrue);
      expect(token.idToken, idToken);
      expect(
        bindUserinfo(token, <String, Object?>{
          'sub': subject,
        }).value!.signatureVerified,
        isTrue,
      );
      expectAccepted(
        await refresh(
          goodClaims(),
          source: verified,
          mode: IdTokenExchangeMode.endpoint,
        ),
      );
    });

    test('verified claims still pass every check', () async {
      expectRefused(
        await signIn(
          claimsWith(<String, Object?>{'nonce': 'another-nonce'}),
          source: verified,
          mode: IdTokenExchangeMode.endpoint,
        ),
        IdTokenFailureReason.nonce,
      );
      expectRefused(
        await signIn(
          claimsWith(<String, Object?>{'aud': 'other'}),
          source: verified,
          mode: IdTokenExchangeMode.endpoint,
        ),
        IdTokenFailureReason.audience,
      );
    });

    test('direct mode accepts verified claims as well', () async {
      expectAccepted(await signIn(goodClaims(), source: verified));
    });

    test('a token whose signature does not verify is unreadable; the keys are '
        'fetched once', () async {
      final List<bool> asked = <bool>[];
      // Another key under the same kid: the signature does not match.
      final IdTokenClaimsSource refusing = VerifiedIdTokenClaims.google(({
        required bool refetch,
      }) async {
        asked.add(refetch);
        return <Map<String, Object?>>[testKeyB.jwk('k1')];
      });
      final String idToken = jwt(goodClaims());

      expectRefused(
        await signInToken(
          idToken,
          source: refusing,
          mode: IdTokenExchangeMode.endpoint,
        ),
        IdTokenFailureReason.unreadable,
      );
      expect(asked, <bool>[false]);
    });

    test('an unknown kid refetches the keys once, and the fresh set can '
        'accept it', () async {
      final List<bool> asked = <bool>[];
      final IdTokenClaimsSource rotating = VerifiedIdTokenClaims.google(({
        required bool refetch,
      }) async {
        asked.add(refetch);
        return refetch
            ? <Map<String, Object?>>[testKeyB.jwk('k0'), testKeyA.jwk('k1')]
            : <Map<String, Object?>>[testKeyB.jwk('k0')];
      });

      expectAccepted(
        await signInToken(
          jwt(goodClaims()),
          source: rotating,
          mode: IdTokenExchangeMode.endpoint,
        ),
      );
      expect(asked, <bool>[false, true]);
    });

    test('an unknown kid in the fresh set too is unreadable, after one '
        'refetch only', () async {
      final List<bool> asked = <bool>[];
      final IdTokenClaimsSource stale = VerifiedIdTokenClaims.google(({
        required bool refetch,
      }) async {
        asked.add(refetch);
        return <Map<String, Object?>>[testKeyA.jwk('other')];
      });

      expectRefused(
        await signInToken(
          jwt(goodClaims()),
          source: stale,
          mode: IdTokenExchangeMode.endpoint,
        ),
        IdTokenFailureReason.unreadable,
      );
      expect(asked, <bool>[false, true]);
    });

    test('alg none and an unsigned token are unreadable', () async {
      final IdTokenClaimsSource keys = verified;
      final String none = signedJwt(<String, Object?>{
        'alg': 'none',
        'kid': 'k1',
      }, goodClaims());
      final String unsigned = signedJwt(<String, Object?>{
        'alg': 'RS256',
        'kid': 'k1',
      }, goodClaims());

      for (final String token in <String>[none, unsigned]) {
        expectRefused(
          await signInToken(
            token,
            source: keys,
            mode: IdTokenExchangeMode.endpoint,
          ),
          IdTokenFailureReason.unreadable,
        );
      }
    });

    test('a verifier that cannot decide throws through', () async {
      final IdTokenClaimsSource offline = VerifiedIdTokenClaims.google(
        ({required bool refetch}) async => throw StateError('no keys'),
      );

      await expectLater(offline.claimsOf(jwt(goodClaims())), throwsStateError);
    });
  });

  group('refresh', () {
    test('a good token for the stored subject is accepted without a '
        'nonce', () async {
      final ValidatedIdToken token = expectAccepted(
        await refresh(claimsWith(<String, Object?>{'nonce': null})),
      );

      expect(token.subject, subject);
    });

    test('a refresh that returns another sub is refused', () async {
      expectRefused(
        await refresh(
          claimsWith(<String, Object?>{
            'nonce': null,
            'sub': '999999999999999999999',
          }),
        ),
        IdTokenFailureReason.subjectChanged,
      );
      expectRefused(
        await refresh(goodClaims(), storedSubject: '42'),
        IdTokenFailureReason.subjectChanged,
      );
    });

    test('a sub that only starts with, or starts, the stored one is '
        'refused', () async {
      expectRefused(
        await refresh(goodClaims(), storedSubject: subject.substring(0, 6)),
        IdTokenFailureReason.subjectChanged,
      );
      expectRefused(
        await refresh(goodClaims(), storedSubject: '${subject}0'),
        IdTokenFailureReason.subjectChanged,
      );
    });

    test('wrong values are refused as in a sign-in', () async {
      final Map<IdTokenFailureReason, Map<String, Object?>> cases =
          <IdTokenFailureReason, Map<String, Object?>>{
            IdTokenFailureReason.issuer: <String, Object?>{
              'iss': 'https://evil.example',
            },
            IdTokenFailureReason.audience: <String, Object?>{
              'aud': 'other.apps.googleusercontent.com',
            },
            IdTokenFailureReason.authorizedParty: <String, Object?>{
              'azp': 'other.apps.googleusercontent.com',
            },
            IdTokenFailureReason.expiry: <String, Object?>{
              'iat': nowSeconds - 7200,
              'exp': nowSeconds - 3600,
            },
            IdTokenFailureReason.issuedAt: <String, Object?>{
              'iat': nowSeconds + 3541,
            },
            IdTokenFailureReason.subject: <String, Object?>{'sub': ''},
          };
      for (final MapEntry<IdTokenFailureReason, Map<String, Object?>> entry
          in cases.entries) {
        expectRefused(await refresh(claimsWith(entry.value)), entry.key);
      }
      expectRefused(
        await refresh(claimsWith(<String, Object?>{'exp': nowSeconds - 60})),
        IdTokenFailureReason.expiry,
      );
      expectRefused(
        await refresh(claimsWith(<String, Object?>{'exp': nowSeconds + 86401})),
        IdTokenFailureReason.expiry,
      );
      expectRefused(
        await refresh(
          claimsWith(<String, Object?>{
            'aud': <String>[clientId],
          }),
        ),
        IdTokenFailureReason.audience,
      );
      expectRefused(
        await refresh(
          claimsWith(<String, Object?>{'hd': 'other.example'}),
          hostedDomain: 'example.com',
        ),
        IdTokenFailureReason.hostedDomain,
      );
    });

    test('missing claims are refused as in a sign-in', () async {
      final Map<String, IdTokenFailureReason> cases =
          <String, IdTokenFailureReason>{
            'iss': IdTokenFailureReason.issuer,
            'aud': IdTokenFailureReason.audience,
            'exp': IdTokenFailureReason.expiry,
            'iat': IdTokenFailureReason.issuedAt,
            'sub': IdTokenFailureReason.subject,
          };
      for (final MapEntry<String, IdTokenFailureReason> entry
          in cases.entries) {
        expectRefused(
          await refresh(claimsWith(<String, Object?>{entry.key: null})),
          entry.value,
        );
      }
      expectRefused(
        validateRefreshedIdToken(
          null,
          mode: IdTokenExchangeMode.direct,
          clientId: clientId,
          storedSubject: subject,
          now: now,
        ),
        IdTokenFailureReason.unreadable,
      );
    });

    test('an empty stored subject is a programming error', () async {
      await expectLater(
        refresh(goodClaims(), storedSubject: ''),
        throwsArgumentError,
      );
    });
  });

  group('a stored ID token', () {
    final DateTime expiry = atSeconds(nowSeconds);

    test('is handed out until 60 seconds before its exp', () {
      expect(idTokenHandOutMargin, const Duration(seconds: 60));
      expect(idTokenUsableAt(expiry, atSeconds(nowSeconds - 3600)), isTrue);
      expect(idTokenUsableAt(expiry, atSeconds(nowSeconds - 60.001)), isTrue);
      expect(idTokenUsableAt(expiry, atSeconds(nowSeconds - 60)), isFalse);
      expect(idTokenUsableAt(expiry, atSeconds(nowSeconds - 1)), isFalse);
    });

    test('is not handed out at or after its exp, skew or not', () {
      expect(idTokenUsableAt(expiry, atSeconds(nowSeconds)), isFalse);
      expect(idTokenUsableAt(expiry, atSeconds(nowSeconds + 59)), isFalse);
      expect(idTokenUsableAt(expiry, atSeconds(nowSeconds + 3600)), isFalse);
    });

    test(
      'the expiry of an accepted identity is the one to ask about',
      () async {
        final ValidatedIdToken token = expectAccepted(
          await signIn(goodClaims()),
        );
        final AcceptedIdentity identity = bindUserinfo(token, <String, Object?>{
          'sub': subject,
        }).value!;

        expect(idTokenUsableAt(identity.idTokenExpiry, now), isTrue);
        expect(
          idTokenUsableAt(identity.idTokenExpiry, atSeconds(nowSeconds + 3480)),
          isFalse,
        );
      },
    );
  });

  group('userinfo bind', () {
    late ValidatedIdToken token;
    late String idToken;

    setUp(() async {
      idToken = jwt(goodClaims());
      token = expectAccepted(await signInToken(idToken));
    });

    test('the profile comes from userinfo, never from the token', () {
      final Checked<AcceptedIdentity> result =
          bindUserinfo(token, <String, Object?>{
            'sub': subject,
            'email': 'userinfo@example.com',
            'name': 'Ada Lovelace',
            'picture': 'https://lh3.googleusercontent.com/a/photo',
          });

      expect(result.isAccepted, isTrue);
      final AcceptedIdentity identity = result.value!;
      expect(identity.idToken, idToken);
      expect(identity.subject, subject);
      expect(identity.email, 'userinfo@example.com');
      expect(identity.displayName, 'Ada Lovelace');
      expect(identity.photoUrl, 'https://lh3.googleusercontent.com/a/photo');
      expect(identity.hostedDomain, 'example.com');
      expect(identity.idTokenExpiry, token.expiry);
      expect(identity.signatureVerified, isFalse);
      // No email_verified in the answer.
      expect(identity.emailVerified, isFalse);
    });

    test('emailVerified is true only for the JSON boolean true', () {
      bool verified(Object? value) => bindUserinfo(token, <String, Object?>{
        'sub': subject,
        'email': 'userinfo@example.com',
        'email_verified': value,
      }).value!.emailVerified;

      expect(verified(true), isTrue);
      expect(verified(false), isFalse);
      expect(verified('true'), isFalse);
      expect(verified(1), isFalse);
      expect(verified(null), isFalse);
    });

    test('the hosted domain is the token\'s, never userinfo\'s', () async {
      expect(
        bindUserinfo(token, <String, Object?>{
          'sub': subject,
          'hd': 'victim.example',
        }).value!.hostedDomain,
        'example.com',
      );
      final ValidatedIdToken consumer = expectAccepted(
        await signIn(claimsWith(<String, Object?>{'hd': null})),
      );
      expect(
        bindUserinfo(consumer, <String, Object?>{
          'sub': subject,
          'hd': 'victim.example',
        }).value!.hostedDomain,
        isNull,
      );
    });

    test('a userinfo sub that differs from the token is refused', () {
      for (final Object? sub in <Object?>[
        '999999999999999999999',
        '$subject ',
        '${subject}0',
        subject.substring(0, 6),
        '',
        null,
        110169484474386276,
      ]) {
        final Map<String, Object?> userinfo = <String, Object?>{
          'email': 'userinfo@example.com',
          'sub': ?sub,
        };
        expectRefused(
          bindUserinfo(token, userinfo),
          IdTokenFailureReason.userinfoSubject,
        );
      }
    });

    test('no userinfo is refused', () {
      expectRefused(
        bindUserinfo(token, null),
        IdTokenFailureReason.userinfoSubject,
      );
    });

    test('profile fields of the wrong type are left out', () {
      final AcceptedIdentity identity = bindUserinfo(token, <String, Object?>{
        'sub': subject,
        'email': 7,
        'name': <String>['Ada'],
      }).value!;

      expect(identity.email, isNull);
      expect(identity.displayName, isNull);
      expect(identity.photoUrl, isNull);
    });

    test('an empty email is no email', () {
      final AcceptedIdentity identity = bindUserinfo(token, <String, Object?>{
        'sub': subject,
        'email': '',
      }).value!;

      expect(identity.email, isNull);
    });
  });

  group('register configuration', () {
    test('a client id and an optional domain or * pass', () {
      validateRegisterConfig(clientId: clientId);
      validateRegisterConfig(clientId: clientId, hostedDomain: 'example.com');
      validateRegisterConfig(
        clientId: clientId,
        hostedDomain: 'Sub.Example.co',
      );
      validateRegisterConfig(
        clientId: clientId,
        hostedDomain: 'xn--bcher-kva.example',
      );
      validateRegisterConfig(clientId: clientId, hostedDomain: '*');
    });

    for (final String bad in <String>[
      '',
      ' ',
      '$clientId ',
      'a b',
      'a\nb',
      'clïent',
    ]) {
      test('client id "$bad" is refused', () {
        expect(
          () => validateRegisterConfig(clientId: bad),
          throwsArgumentError,
        );
      });
    }

    for (final String bad in <String>[
      '',
      ' ',
      ' example.com',
      'example.com ',
      'example.com.',
      '.example.com',
      'example',
      'example..com',
      '-example.com',
      '*.example.com',
      '**',
      'https://example.com',
      'bücher.example',
      'Kexample.com',
    ]) {
      test('hosted domain "$bad" is refused', () {
        expect(
          () => validateRegisterConfig(clientId: clientId, hostedDomain: bad),
          throwsArgumentError,
        );
      });
    }
  });

  test('a failure prints its reason and nothing of the token', () async {
    final IdTokenFailure failure = (await signIn(
      claimsWith(<String, Object?>{'nonce': 'secret-nonce'}),
    )).failure!;

    expect('$failure', 'IdTokenFailure(nonce)');
  });
}
