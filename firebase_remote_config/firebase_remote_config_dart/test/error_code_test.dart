// The typed view of the exception codes, and the null-versus-default split of the values.
import 'package:firebase_remote_config_dart/firebase_remote_config_dart.dart';
import 'package:test/test.dart';

FirebaseRemoteConfigException _with(String code) =>
    FirebaseRemoteConfigException(code: code, message: 'm');

void main() {
  group('RemoteConfigErrorCode', () {
    test('maps every code the package uses and round-trips its string', () {
      // ignore: deprecated_member_use_from_same_package
      for (final String code in firebaseRemoteConfigExceptionCodes) {
        final RemoteConfigErrorCode value = _with(code).errorCode;
        expect(value, isNot(RemoteConfigErrorCode.unknown), reason: code);
        expect(value.code, code);
      }
      expect(
        RemoteConfigErrorCode.values.length - 1,
        // ignore: deprecated_member_use_from_same_package
        firebaseRemoteConfigExceptionCodes.length,
      );
    });

    test('maps kebab case to camel case names', () {
      expect(
        _with('fetch-throttle').errorCode,
        RemoteConfigErrorCode.fetchThrottle,
      );
      expect(
        _with('remote-config-closed').errorCode,
        RemoteConfigErrorCode.remoteConfigClosed,
      );
    });

    test('an unrecognised code is unknown', () {
      expect(_with('new-code').errorCode, RemoteConfigErrorCode.unknown);
      expect(_with('').errorCode, RemoteConfigErrorCode.unknown);
    });
  });

  test(
    'as* give null where the typed getters of the instance give a default',
    () {
      const RemoteConfigValue value = RemoteConfigValue(
        'maybe',
        ValueSource.valueRemote,
      );
      expect(value.asBool(), isNull);
      expect(value.asInt(), isNull);
      expect(value.asDouble(), isNull);
      expect(value.asString(), 'maybe');
    },
  );
}
