import 'package:firebase_remote_config_dart/firebase_remote_config_dart.dart';

/// The fields that only some subtypes of the sealed [FirebaseRemoteConfigException] carry, null on the
/// others, so a test can read them from the base type.
extension ErrorFields on FirebaseRemoteConfigException {
  int? get httpStatus => switch (this) {
    RemoteConfigServerException(:final httpStatus) => httpStatus,
    RemoteConfigThrottledException(:final httpStatus) => httpStatus,
    RemoteConfigClientException() => null,
  };

  String? get serverStatus => switch (this) {
    RemoteConfigServerException(:final serverStatus) => serverStatus,
    RemoteConfigThrottledException(:final serverStatus) => serverStatus,
    RemoteConfigClientException() => null,
  };

  String? get serverMessage => switch (this) {
    RemoteConfigServerException(:final serverMessage) => serverMessage,
    RemoteConfigThrottledException(:final serverMessage) => serverMessage,
    RemoteConfigClientException() => null,
  };

  DateTime? get throttledUntil => switch (this) {
    RemoteConfigServerException(:final throttledUntil) => throttledUntil,
    RemoteConfigThrottledException(:final throttledUntil) => throttledUntil,
    RemoteConfigClientException() => null,
  };
}
