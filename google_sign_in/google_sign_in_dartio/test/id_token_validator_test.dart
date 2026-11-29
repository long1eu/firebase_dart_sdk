import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:google_sign_in_dartio/src/id_token_validator.dart';

const String clientId = '1234-abc.apps.googleusercontent.com';
const String nonce = 'kN3q~raw.nonce_of-this-sign-in-0123456789abc';
const String subject = '110169484474386276334';

/// 2026-11-29T12:00:00Z, in seconds.
const int nowSeconds = 1795953600;
final DateTime now =
    DateTime.fromMillisecondsSinceEpoch(nowSeconds * 1000, isUtc: true);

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

String segment(Object? json) =>
    base64Url.encode(utf8.encode(jsonEncode(json))).replaceAll('=', '');

/// An unsigned-looking JWT with [claims]: what the token endpoint's answer carries, as far as the
/// direct source reads it.
String jwt(Map<String, Object?> claims) =>
    '${segment(<String, Object?>{'alg': 'RS256', 'kid': 'k1'})}.'
    '${segment(claims)}.c2lnbmF0dXJl';

Checked<ValidatedIdToken> signIn(
  Map<String, Object?>? claims, {
  String? hostedDomain,
  String expectedNonce = nonce,
  DateTime? at,
}) =>
    validateSignInIdToken(
      claims,
      clientId: clientId,
      nonce: expectedNonce,
      hostedDomain: hostedDomain,
      now: at ?? now,
    );

Checked<ValidatedIdToken> refresh(
  Map<String, Object?>? claims, {
  String storedSubject = subject,
  String? hostedDomain,
}) =>
    validateRefreshedIdToken(
      claims,
      clientId: clientId,
      storedSubject: storedSubject,
      hostedDomain: hostedDomain,
      now: now,
    );

void expectRefused<T extends Object>(
    Checked<T> result, IdTokenFailureReason reason) {
  expect(result.isAccepted, isFalse, reason: 'accepted, expected $reason');
  expect(result.value, isNull);
  expect(result.failure!.reason, reason);
}

ValidatedIdToken expectAccepted(Checked<ValidatedIdToken> result) {
  expect(result.failure, isNull, reason: '${result.failure}');
  expect(result.isAccepted, isTrue);
  return result.value!;
}

void main() {
  group('sign-in', () {
    test('a good token is accepted, with its subject, expiry and domain', () {
      final ValidatedIdToken token = expectAccepted(signIn(goodClaims()));

      expect(token.subject, subject);
      expect(
        token.expiry,
        DateTime.fromMillisecondsSinceEpoch((nowSeconds + 3540) * 1000,
            isUtc: true),
      );
      expect(token.hostedDomain, 'example.com');
    });

    test('the short issuer form is accepted', () {
      expectAccepted(
          signIn(claimsWith(<String, Object?>{'iss': 'accounts.google.com'})));
    });

    test('a token without azp and without hd is accepted', () {
      final ValidatedIdToken token = expectAccepted(
          signIn(claimsWith(<String, Object?>{'azp': null, 'hd': null})));

      expect(token.hostedDomain, isNull);
    });

    test('no claims (not a JWT, or not verified) are refused', () {
      expectRefused(signIn(null), IdTokenFailureReason.unreadable);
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
        test('$iss is refused', () {
          expectRefused(signIn(claimsWith(<String, Object?>{'iss': iss})),
              IdTokenFailureReason.issuer);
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
        <String>[],
        <String>['other.apps.googleusercontent.com'],
        <Object?>[clientId, 7],
      ]) {
        test('$aud is refused', () {
          expectRefused(signIn(claimsWith(<String, Object?>{'aud': aud})),
              IdTokenFailureReason.audience);
        });
      }

      test('an array with the client id and azp equal to it is accepted', () {
        expectAccepted(signIn(claimsWith(<String, Object?>{
          'aud': <String>[clientId, 'other.apps.googleusercontent.com'],
        })));
        expectAccepted(signIn(claimsWith(<String, Object?>{
          'aud': <String>[clientId],
        })));
      });

      test('an array with the client id but without azp is refused', () {
        expectRefused(
          signIn(claimsWith(<String, Object?>{
            'aud': <String>[clientId],
            'azp': null,
          })),
          IdTokenFailureReason.authorizedParty,
        );
      });

      test('an array with the client id and another azp is refused', () {
        expectRefused(
          signIn(claimsWith(<String, Object?>{
            'aud': <String>[clientId, 'other.apps.googleusercontent.com'],
            'azp': 'other.apps.googleusercontent.com',
          })),
          IdTokenFailureReason.authorizedParty,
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
        test('$azp is refused', () {
          expectRefused(signIn(claimsWith(<String, Object?>{'azp': azp})),
              IdTokenFailureReason.authorizedParty);
        });
      }

      test('a JSON null is refused: the claim is present', () {
        final Map<String, Object?> claims = goodClaims()..['azp'] = null;

        expectRefused(signIn(claims), IdTokenFailureReason.authorizedParty);
      });
    });

    group('exp', () {
      test('a missing exp is refused', () {
        expectRefused(signIn(claimsWith(<String, Object?>{'exp': null})),
            IdTokenFailureReason.expiry);
      });

      for (final Object exp in <Object>[
        '${nowSeconds + 3540}',
        true,
        <int>[nowSeconds + 3540],
        double.infinity,
        double.nan,
      ]) {
        test('$exp (${exp.runtimeType}) is refused', () {
          expectRefused(signIn(claimsWith(<String, Object?>{'exp': exp})),
              IdTokenFailureReason.expiry);
        });
      }

      test('an expired token is refused', () {
        expectRefused(
          signIn(claimsWith(<String, Object?>{
            'iat': nowSeconds - 7200,
            'exp': nowSeconds - 3600,
          })),
          IdTokenFailureReason.expiry,
        );
      });

      test('the skew is 60 seconds, and the end of it is refused', () {
        expect(idTokenClockSkew, const Duration(seconds: 60));
        expectAccepted(signIn(claimsWith(<String, Object?>{
          'exp': nowSeconds - 59,
        })));
        expectRefused(
            signIn(claimsWith(<String, Object?>{'exp': nowSeconds - 60})),
            IdTokenFailureReason.expiry);
      });

      test('a fractional exp is read', () {
        expectAccepted(signIn(claimsWith(<String, Object?>{
          'exp': nowSeconds + 10.5,
        })));
        expectRefused(
            signIn(claimsWith(<String, Object?>{'exp': nowSeconds - 60.5})),
            IdTokenFailureReason.expiry);
      });

      test('an exp no DateTime can hold is refused, not thrown', () {
        expectRefused(signIn(claimsWith(<String, Object?>{'exp': 1e300})),
            IdTokenFailureReason.expiry);
        expectRefused(
            signIn(claimsWith(<String, Object?>{'exp': 9223372036854775807})),
            IdTokenFailureReason.expiry);
      });
    });

    group('iat', () {
      for (final Object? iat in <Object?>[
        null,
        '${nowSeconds - 60}',
        double.nan,
        -1,
      ]) {
        test('$iat is refused', () {
          expectRefused(signIn(claimsWith(<String, Object?>{'iat': iat})),
              IdTokenFailureReason.issuedAt);
        });
      }

      test('an iat in the future is refused, past the skew', () {
        expectAccepted(signIn(claimsWith(<String, Object?>{
          'iat': nowSeconds + 60,
        })));
        expectRefused(
            signIn(claimsWith(<String, Object?>{'iat': nowSeconds + 61})),
            IdTokenFailureReason.issuedAt);
      });

      test('an iat after exp is refused', () {
        expectRefused(
          signIn(claimsWith(<String, Object?>{
            'iat': nowSeconds + 30,
            'exp': nowSeconds + 20,
          })),
          IdTokenFailureReason.issuedAt,
        );
      });
    });

    group('nonce', () {
      test('a missing nonce is refused', () {
        expectRefused(signIn(claimsWith(<String, Object?>{'nonce': null})),
            IdTokenFailureReason.nonce);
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
        test('$wrong is refused', () {
          expectRefused(signIn(claimsWith(<String, Object?>{'nonce': wrong})),
              IdTokenFailureReason.nonce);
        });
      }

      test('an empty expected nonce is a programming error', () {
        expect(
            () => signIn(goodClaims(), expectedNonce: ''), throwsArgumentError);
        expect(
          () => signIn(claimsWith(<String, Object?>{'nonce': ''}),
              expectedNonce: ''),
          throwsArgumentError,
        );
      });
    });

    group('hd', () {
      test('without a hostedDomain, hd is not looked at', () {
        expectAccepted(
            signIn(claimsWith(<String, Object?>{'hd': 'other.example'})));
      });

      test('the configured domain is accepted', () {
        expectAccepted(signIn(goodClaims(), hostedDomain: 'example.com'));
        expectAccepted(signIn(goodClaims(), hostedDomain: 'Example.COM'));
      });

      for (final Object? hd in <Object?>[
        null,
        'other.example',
        'example.com.evil.example',
        'sub.example.com',
        'EXAMPLE.COM',
        '*',
        '',
        7,
      ]) {
        test('$hd is refused for example.com', () {
          expectRefused(
            signIn(claimsWith(<String, Object?>{'hd': hd}),
                hostedDomain: 'example.com'),
            IdTokenFailureReason.hostedDomain,
          );
        });
      }

      test('* accepts any domain', () {
        final ValidatedIdToken token = expectAccepted(signIn(
            claimsWith(<String, Object?>{'hd': 'other.example'}),
            hostedDomain: '*'));

        expect(token.hostedDomain, 'other.example');
      });

      for (final Object? hd in <Object?>[null, '', 7]) {
        test('* refuses hd $hd: a consumer account', () {
          expectRefused(
            signIn(claimsWith(<String, Object?>{'hd': hd}), hostedDomain: '*'),
            IdTokenFailureReason.hostedDomain,
          );
        });
      }

      test('an empty hostedDomain is a programming error', () {
        expect(
            () => signIn(goodClaims(), hostedDomain: ''), throwsArgumentError);
      });
    });

    group('sub', () {
      for (final Object? sub in <Object?>[null, '', 110169484474386276]) {
        test('$sub is refused', () {
          expectRefused(signIn(claimsWith(<String, Object?>{'sub': sub})),
              IdTokenFailureReason.subject);
        });
      }
    });

    test('an empty client id is a programming error', () {
      expect(
        () => validateSignInIdToken(
          claimsWith(<String, Object?>{'aud': '', 'azp': ''}),
          clientId: '',
          nonce: nonce,
          now: now,
        ),
        throwsArgumentError,
      );
    });
  });

  group('refresh', () {
    test('a good token for the stored subject is accepted without a nonce', () {
      final ValidatedIdToken token =
          expectAccepted(refresh(claimsWith(<String, Object?>{'nonce': null})));

      expect(token.subject, subject);
    });

    test('a refresh that returns another sub is refused', () {
      expectRefused(
        refresh(claimsWith(<String, Object?>{
          'nonce': null,
          'sub': '999999999999999999999',
        })),
        IdTokenFailureReason.subjectChanged,
      );
      expectRefused(refresh(goodClaims(), storedSubject: '42'),
          IdTokenFailureReason.subjectChanged);
    });

    test('every other check still runs', () {
      final Map<String, IdTokenFailureReason> cases =
          <String, IdTokenFailureReason>{
        'iss': IdTokenFailureReason.issuer,
        'aud': IdTokenFailureReason.audience,
        'exp': IdTokenFailureReason.expiry,
        'iat': IdTokenFailureReason.issuedAt,
        'sub': IdTokenFailureReason.subject,
      };
      cases.forEach((String claim, IdTokenFailureReason reason) {
        expectRefused(
            refresh(claimsWith(<String, Object?>{claim: null})), reason);
      });
      expectRefused(refresh(claimsWith(<String, Object?>{'azp': 'other'})),
          IdTokenFailureReason.authorizedParty);
      expectRefused(
        refresh(claimsWith(<String, Object?>{'hd': 'other.example'}),
            hostedDomain: 'example.com'),
        IdTokenFailureReason.hostedDomain,
      );
      expectRefused(refresh(null), IdTokenFailureReason.unreadable);
    });

    test('an empty stored subject is a programming error', () {
      expect(
          () => refresh(goodClaims(), storedSubject: ''), throwsArgumentError);
    });
  });

  group('userinfo bind', () {
    late ValidatedIdToken token;

    setUp(() => token = expectAccepted(signIn(goodClaims())));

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
      expect(identity.subject, subject);
      expect(identity.email, 'userinfo@example.com');
      expect(identity.displayName, 'Ada Lovelace');
      expect(identity.photoUrl, 'https://lh3.googleusercontent.com/a/photo');
      expect(identity.hostedDomain, 'example.com');
      expect(identity.idTokenExpiry, token.expiry);
    });

    test('a userinfo sub that differs from the token is refused', () {
      for (final Object? sub in <Object?>[
        '999999999999999999999',
        '$subject ',
        '',
        null,
        110169484474386276,
      ]) {
        final Map<String, Object?> userinfo = <String, Object?>{
          'email': 'userinfo@example.com',
        };
        if (sub != null) {
          userinfo['sub'] = sub;
        }
        expectRefused(bindUserinfo(token, userinfo),
            IdTokenFailureReason.userinfoSubject);
      }
    });

    test('no userinfo is refused', () {
      expectRefused(
          bindUserinfo(token, null), IdTokenFailureReason.userinfoSubject);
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
  });

  group('claims source', () {
    test('the direct source reads the claims of a token', () async {
      const IdTokenClaimsSource source = DirectIdTokenClaims();

      final Map<String, Object?>? claims =
          await source.claimsOf(jwt(goodClaims()));

      expect(claims, goodClaims());
      expectAccepted(signIn(claims));
    });

    test('the direct source gives nothing for what is not a JWT', () async {
      const IdTokenClaimsSource source = DirectIdTokenClaims();

      expect(await source.claimsOf('not.a-jwt'), isNull);
      expect(await source.claimsOf(''), isNull);
    });

    test('another source plugs in', () async {
      final IdTokenClaimsSource verified = _FixedSource(goodClaims());
      final IdTokenClaimsSource refusing = _FixedSource(null);

      expectAccepted(signIn(await verified.claimsOf('opaque')));
      expectRefused(signIn(await refusing.claimsOf('opaque')),
          IdTokenFailureReason.unreadable);
    });
  });

  test('a failure prints its reason and nothing of the token', () {
    final IdTokenFailure failure =
        signIn(claimsWith(<String, Object?>{'nonce': 'secret-nonce'})).failure!;

    expect('$failure', 'IdTokenFailure(nonce)');
  });
}

class _FixedSource implements IdTokenClaimsSource {
  _FixedSource(this.claims);

  final Map<String, Object?>? claims;

  @override
  Future<Map<String, Object?>?> claimsOf(String idToken) async => claims;
}
