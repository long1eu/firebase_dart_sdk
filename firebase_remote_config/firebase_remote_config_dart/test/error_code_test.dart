// The typed view of the exception codes, the sealed family and the null-versus-default split of the values.
import 'package:firebase_remote_config_dart/firebase_remote_config_dart.dart';
import 'package:firebase_remote_config_dart/src/exception.dart'
    show remoteConfigError, withThrottle;
import 'package:test/test.dart';

FirebaseRemoteConfigException _with(RemoteConfigErrorCode code) =>
    remoteConfigError(code, 'm');

/// An exhaustive switch over the sealed family: it stops compiling when a subtype is added.
String _kind(FirebaseRemoteConfigException error) => switch (error) {
  RemoteConfigClientException() => 'client',
  RemoteConfigThrottledException() => 'throttled',
  RemoteConfigServerException() => 'server',
};

void main() {
  group('RemoteConfigErrorCode', () {
    test(
      'every known code builds an exception that round-trips its string',
      () {
        for (final RemoteConfigErrorCode value
            in RemoteConfigErrorCode.values) {
          final FirebaseRemoteConfigException error = _with(value);
          expect(error.errorCode, value);
          expect(error.code, value.code);
          expect(RemoteConfigErrorCode.fromCode(value.code), value);
        }
      },
    );

    test('maps kebab case to camel case names', () {
      expect(
        RemoteConfigErrorCode.fromCode('fetch-throttle'),
        RemoteConfigErrorCode.fetchThrottle,
      );
      expect(
        RemoteConfigErrorCode.fromCode('remote-config-closed'),
        RemoteConfigErrorCode.remoteConfigClosed,
      );
    });

    test('an unrecognised code is unknown', () {
      expect(
        RemoteConfigErrorCode.fromCode('new-code'),
        RemoteConfigErrorCode.unknown,
      );
      expect(RemoteConfigErrorCode.fromCode(''), RemoteConfigErrorCode.unknown);
    });
  });

  group('the sealed family', () {
    test('a code without server fields is a client exception', () {
      for (final RemoteConfigErrorCode code in <RemoteConfigErrorCode>[
        RemoteConfigErrorCode.invalidAppConfig,
        RemoteConfigErrorCode.installationsError,
        RemoteConfigErrorCode.fetchClientNetwork,
        RemoteConfigErrorCode.fetchTimeout,
        RemoteConfigErrorCode.fetchClientParse,
        RemoteConfigErrorCode.storageError,
        RemoteConfigErrorCode.realtimeUnavailable,
        RemoteConfigErrorCode.updateMessageInvalid,
        RemoteConfigErrorCode.updateNotFetched,
        RemoteConfigErrorCode.remoteConfigClosed,
        RemoteConfigErrorCode.streamError,
      ]) {
        expect(_kind(_with(code)), 'client', reason: code.code);
      }
    });

    test('a status gives a server exception that keeps its fields', () {
      final FirebaseRemoteConfigException error = remoteConfigError(
        RemoteConfigErrorCode.fetchStatus,
        'm',
        httpStatus: 403,
        serverStatus: 'PERMISSION_DENIED',
        serverMessage: 'no',
      );
      expect(_kind(error), 'server');
      final RemoteConfigServerException server =
          error as RemoteConfigServerException;
      expect(server.httpStatus, 403);
      expect(server.serverStatus, 'PERMISSION_DENIED');
      expect(server.serverMessage, 'no');
      expect(server.throttledUntil, isNull);
      expect(server.toString(), contains('HTTP 403'));
    });

    test('a client error drops the server fields', () {
      final FirebaseRemoteConfigException error = remoteConfigError(
        RemoteConfigErrorCode.storageError,
        'm',
        httpStatus: 500,
        throttledUntil: DateTime.utc(2026),
      );
      expect(_kind(error), 'client');
      expect(error.toString(), isNot(contains('HTTP')));
      expect(error.toString(), isNot(contains('Throttled')));
    });

    test('withThrottle turns a raw 429 into a throttled exception', () {
      final DateTime until = DateTime.utc(2026, 1, 2);
      final RemoteConfigServerException raw =
          remoteConfigError(
                RemoteConfigErrorCode.fetchThrottle,
                'm',
                httpStatus: 429,
                serverStatus: 'RESOURCE_EXHAUSTED',
              )
              as RemoteConfigServerException;
      final FirebaseRemoteConfigException error = withThrottle(raw, until);
      expect(error, isA<RemoteConfigThrottledException>());
      final RemoteConfigThrottledException throttled =
          error as RemoteConfigThrottledException;
      expect(throttled.throttledUntil, until);
      expect(throttled.httpStatus, 429);
      expect(throttled.serverStatus, 'RESOURCE_EXHAUSTED');
      expect(throttled.code, 'fetch-throttle');
      expect(throttled.toString(), contains('Throttled until 2026-01-02'));
    });

    test('withThrottle keeps a 503 a status exception and adds the window', () {
      final DateTime until = DateTime.utc(2026, 1, 2);
      final RemoteConfigServerException raw =
          remoteConfigError(
                RemoteConfigErrorCode.fetchStatus,
                'm',
                httpStatus: 503,
              )
              as RemoteConfigServerException;
      final FirebaseRemoteConfigException error = withThrottle(raw, until);
      expect(error, isA<RemoteConfigServerException>());
      expect(error.code, 'fetch-status');
      expect((error as RemoteConfigServerException).throttledUntil, until);
    });
  });

  test(
    'the parsing as* methods give null where the typed getters of the instance give a default',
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
