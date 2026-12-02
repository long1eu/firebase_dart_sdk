// Unit tests of ProviderAppMessages and of the checks that ProviderAppChannel owns.

import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow_flutter/provider_app.dart';

ProviderAppChannel _channel() => ProviderAppChannel(
  'test.com',
  const MethodChannel('secure_flow_flutter/test'),
  messages: const ProviderAppMessages(
    cancelled: 'by the person',
    unavailable: 'not here',
  ),
);

String _jwt(Map<String, Object?> claims) {
  String part(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${part(<String, String>{'alg': 'none'})}.${part(claims)}.c2ln';
}

/// [token] with its payload padded with `=`, as base64 (not base64url of a JWT) writes it. The
/// claims are the same ones; a `pad` claim makes the length need padding.
String _padded(String token) {
  final List<String> parts = token.split('.');
  final Map<String, Object?> claims =
      jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))))
          as Map<String, Object?>;
  for (int i = 0; ; i++) {
    final String payload = base64Url.encode(
      utf8.encode(jsonEncode(<String, Object?>{...claims, 'pad': 'x' * i})),
    );
    if (payload.endsWith('=')) {
      return '${parts[0]}.$payload.${parts[2]}';
    }
  }
}

/// [token] with a header that is JSON but not an object.
String _withStringHeader(String token) {
  final List<String> parts = token.split('.');
  return '${base64Url.encode(utf8.encode(jsonEncode('RS256'))).replaceAll('=', '')}.${parts[1]}.${parts[2]}';
}

void main() {
  test('ProviderAppMessages has a default for the cancel by the app, and '
      'value equality', () {
    const ProviderAppMessages a = ProviderAppMessages(
      cancelled: 'c',
      unavailable: 'u',
    );
    expect(a.appCancelled, ProviderAppMessages.defaultAppCancelled);
    expect(a, const ProviderAppMessages(cancelled: 'c', unavailable: 'u'));
    expect(
      a.hashCode,
      const ProviderAppMessages(cancelled: 'c', unavailable: 'u').hashCode,
    );
    expect(
      a,
      isNot(
        const ProviderAppMessages(
          cancelled: 'c',
          unavailable: 'u',
          appCancelled: 'x',
        ),
      ),
    );
  });

  group('failureOf', () {
    test('maps the codes with the messages of the channel', () {
      final ProviderAppChannel channel = _channel();
      final Exception person = channel.failureOf(
        PlatformException(code: 'canceled'),
      );
      expect(person, isA<SecureFlowCancelled>());
      expect((person as SecureFlowCancelled).message, 'by the person');
      final Exception app = channel.failureOf(
        PlatformException(code: 'appCanceled'),
      );
      expect(
        (app as SecureFlowCancelled).message,
        'The app cancelled the sign-in.',
      );
      final Exception refused = channel.failureOf(
        PlatformException(code: 'unavailable'),
      );
      expect((refused as SecureFlowRefused).message, 'not here');
    });

    test('other codes are ProviderAppSignInException, never a cancel', () {
      final Exception e = _channel().failureOf(
        PlatformException(
          code: 'surprise',
          details: <String, Object?>{'nativeCode': 7},
        ),
      );
      expect(e, isA<ProviderAppSignInException>());
      expect(
        (e as ProviderAppSignInException).reason,
        ProviderAppFailureReason.unknown,
      );
      expect(e.nativeCode, 7);
      expect(e.providerId, 'test.com');
    });
  });

  test(
    'the first generation of a channel is at most 2^30, so 2^30 sign-ins '
    'later it is still below 2^31 (an Int, not a Long, on the native side)',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const MethodChannel method = MethodChannel('secure_flow_flutter/test');
      final List<int> generations = <int>[];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(method, (MethodCall call) async {
            generations.add(
              (call.arguments as Map<Object?, Object?>)['generation']! as int,
            );
            return <String, Object?>{};
          });
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(method, null),
      );
      const OAuthAppRequest request = OAuthAppRequest(
        providerId: 'test.com',
        scopes: <String>[],
        state: 's',
      );
      // 256 channels: a start drawn from a range of 2^31 would land above 2^30 for one of them
      // with a probability of 1 - 2^-256.
      for (int i = 0; i < 256; i++) {
        await _channel().signIn(request, const <String, Object>{});
      }
      expect(generations, hasLength(256));
      for (final int generation in generations) {
        expect(generation, inInclusiveRange(1, 1 << 30));
        expect(generation + (1 << 30) - 1, lessThan(1 << 31));
      }
    },
  );

  group('checks', () {
    final String hashed = sha256.convert(utf8.encode('raw')).toString();

    test('checkedHashedNonce wants 64 lowercase hex digits that match the raw '
        'nonce', () {
      final ProviderAppChannel channel = _channel();
      OAuthAppRequest request({String? raw, String? hash}) => OAuthAppRequest(
        providerId: 'test.com',
        scopes: const <String>[],
        state: 's',
        rawNonce: raw,
        hashedNonce: hash,
      );
      expect(
        channel.checkedHashedNonce(request(raw: 'raw', hash: hashed)),
        hashed,
      );
      expect(channel.checkedHashedNonce(request(hash: hashed)), hashed);
      for (final OAuthAppRequest bad in <OAuthAppRequest>[
        request(),
        request(hash: 'abc'),
        request(hash: hashed.toUpperCase()),
        request(raw: 'other', hash: hashed),
      ]) {
        expect(
          () => channel.checkedHashedNonce(bad),
          throwsA(
            isA<ProviderAppSignInException>().having(
              (ProviderAppSignInException e) => e.reason,
              'reason',
              ProviderAppFailureReason.invalidRequest,
            ),
          ),
        );
      }
    });

    test('checkedIdToken wants a JWT with the hashed nonce', () {
      final ProviderAppChannel channel = _channel();
      final String token = _jwt(<String, Object?>{'nonce': hashed});
      expect(channel.checkedIdToken(token, hashed), token);
      ProviderAppFailureReason reasonOf(Object? idToken) {
        try {
          channel.checkedIdToken(idToken, hashed);
        } on ProviderAppSignInException catch (e) {
          return e.reason;
        }
        throw StateError('accepted');
      }

      expect(reasonOf(null), ProviderAppFailureReason.invalidResponse);
      expect(reasonOf(''), ProviderAppFailureReason.invalidResponse);
      expect(reasonOf('a.b'), ProviderAppFailureReason.invalidResponse);
      // The nonce is the right one in both: only the strict reading of
      // package:secure_flow/crypto.dart refuses them.
      expect(
        reasonOf(_padded(token)),
        ProviderAppFailureReason.invalidResponse,
      );
      expect(
        reasonOf(_withStringHeader(token)),
        ProviderAppFailureReason.invalidResponse,
      );
      final ({String idToken, Map<String, Object?> claims}) checked = channel
          .checkedIdTokenAndClaims(token, hashed);
      expect(checked.idToken, token);
      expect(checked.claims, <String, Object?>{'nonce': hashed});
      expect(
        reasonOf(_jwt(<String, Object?>{'nonce': 'other'})),
        ProviderAppFailureReason.nonceMismatch,
      );
      // The same length, another last character; a longer value that starts with the nonce; a
      // claim that is not a string, or absent.
      final String lastDiffers =
          hashed.substring(0, hashed.length - 1) +
          (hashed.endsWith('0') ? '1' : '0');
      for (final Map<String, Object?> claims in <Map<String, Object?>>[
        <String, Object?>{'nonce': lastDiffers},
        <String, Object?>{'nonce': '${hashed}0'},
        <String, Object?>{'nonce': hashed.substring(1)},
        <String, Object?>{'nonce': hashed.toUpperCase()},
        <String, Object?>{'nonce': 1},
        <String, Object?>{
          'nonce': <String>[hashed],
        },
        <String, Object?>{'nonce': null},
        <String, Object?>{'sub': 'someone'},
      ]) {
        expect(
          reasonOf(_jwt(claims)),
          ProviderAppFailureReason.nonceMismatch,
          reason: '$claims',
        );
      }
    });
  });
}
