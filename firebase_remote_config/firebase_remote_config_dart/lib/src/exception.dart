import 'package:firebase_app_dart/firebase_app_dart.dart';

/// The codes of a [FirebaseRemoteConfigException], as returned by
/// [FirebaseRemoteConfigException.errorCode].
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or
/// wildcard) branch.
enum RemoteConfigErrorCode {
  /// The app options lack `projectId`, `apiKey` or `appId`.
  invalidAppConfig('invalid-app-config'),

  /// Getting the installation id or its token failed.
  installationsError('installations-error'),

  /// The request did not reach the server or its answer did not arrive.
  fetchClientNetwork('fetch-client-network'),

  /// The call took longer than its timeout.
  fetchTimeout('fetch-timeout'),

  /// Inside a throttle window, or the server answered 429.
  fetchThrottle('fetch-throttle'),

  /// The answer is not the JSON the client expects, or is too large.
  fetchClientParse('fetch-client-parse'),

  /// Another HTTP status.
  fetchStatus('fetch-status'),

  /// The store refused to start, or a write that must persist failed.
  storageError('storage-error'),

  /// Realtime: repeated failures, a status that will not change by retrying, or a configuration
  /// error.
  streamError('stream-error'),

  /// The server disabled realtime for this app.
  realtimeUnavailable('realtime-unavailable'),

  /// A realtime message could not be read.
  updateMessageInvalid('update-message-invalid'),

  /// The fetch after a realtime update failed or did not get the new template.
  updateNotFetched('update-not-fetched'),

  /// The instance was closed while the call was in flight. A call made after `close()` throws a
  /// `StateError` instead.
  remoteConfigClosed('remote-config-closed'),

  /// A code this version does not know.
  unknown('unknown');

  const RemoteConfigErrorCode(this.code);

  /// The string of [FirebaseRemoteConfigException.code].
  final String code;

  /// The value for [code], or [unknown] when it is none of the known codes.
  static RemoteConfigErrorCode fromCode(String code) {
    for (final RemoteConfigErrorCode value in values) {
      if (value.code == code) {
        return value;
      }
    }
    return unknown;
  }
}

/// Thrown when a Remote Config operation fails. The realtime failures that end
/// `FirebaseRemoteConfig.onConfigUpdated` are added to it as errors; the others go to
/// `FirebaseRemoteConfig.onRealtimeWarning`.
///
/// It extends [FirebaseException] with the [plugin] `firebase_remote_config`, so `on FirebaseException
/// catch (e)` catches it too. It is sealed: switch on the subtype for the fields that belong to one
/// kind of failure, or branch on [errorCode] (or on the string [code]); [message] is for people.
///
/// | Subtype | [errorCode] | When |
/// | --- | --- | --- |
/// | [RemoteConfigClientException] | `invalidAppConfig` | the app options lack `projectId`, `apiKey` or `appId` |
/// | [RemoteConfigClientException] | `installationsError` | getting the installation id or its token failed; [cause] is the Installations exception |
/// | [RemoteConfigClientException] | `fetchClientNetwork` | the request did not reach the server or its answer did not arrive (a refused redirect on the web too) |
/// | [RemoteConfigClientException] | `fetchTimeout` | the call took longer than its timeout |
/// | [RemoteConfigClientException] | `fetchClientParse` | the answer is not the JSON the client expects, or is too large |
/// | [RemoteConfigClientException] | `storageError` | the store refused to start, or a write that must persist failed |
/// | [RemoteConfigClientException] | `streamError` | realtime: eight failures in a row, or a configuration error |
/// | [RemoteConfigClientException] | `realtimeUnavailable` | the server disabled realtime for this app |
/// | [RemoteConfigClientException] | `updateMessageInvalid` | a realtime message could not be read |
/// | [RemoteConfigClientException] | `updateNotFetched` | the fetch after a realtime update failed or did not get the new template |
/// | [RemoteConfigClientException] | `remoteConfigClosed` | the instance was closed while the call was in flight |
/// | [RemoteConfigThrottledException] | `fetchThrottle` | inside a throttle window, or the server answered 429 |
/// | [RemoteConfigServerException] | `fetchStatus` | another HTTP status |
/// | [RemoteConfigServerException] | `streamError` | realtime: the server refused the stream with a status that will not change by retrying |
///
/// ```dart
/// try {
///   await remoteConfig.fetch();
/// } on RemoteConfigThrottledException catch (e) {
///   print('try again after ${e.throttledUntil}');
/// } on FirebaseRemoteConfigException catch (e) {
///   print(e.errorCode);
/// }
/// ```
///
/// Adding a subtype is a breaking change and ships only in a major release.
sealed class FirebaseRemoteConfigException extends FirebaseException {
  FirebaseRemoteConfigException._({
    required RemoteConfigErrorCode errorCode,
    required String message,
    this.cause,
    super.stackTrace,
  }) : super(
         plugin: 'firebase_remote_config',
         code: errorCode.code,
         message: message,
       );

  /// The error that caused this one (an Installations exception, a transport error). It is never part
  /// of [message] or [toString]: its text may hold a URL or request data, such as a header value
  /// (an ETag, the API key or the installation token). Do not log it.
  final Object? cause;

  /// The [code] as a [RemoteConfigErrorCode].
  RemoteConfigErrorCode get errorCode => RemoteConfigErrorCode.fromCode(code);

  @override
  String toString() => '[$plugin/$code] $message';
}

/// A failure that happened on this side of the wire, or one that has no server fields: see the table
/// of [FirebaseRemoteConfigException]. [cause] says what went wrong, when there is an error behind it.
final class RemoteConfigClientException extends FirebaseRemoteConfigException {
  RemoteConfigClientException._({
    required super.errorCode,
    required super.message,
    super.cause,
    super.stackTrace,
  }) : super._();
}

/// `fetch-throttle`: the fetch was refused inside a throttle window, or the server answered 429. No
/// request is sent before [throttledUntil].
final class RemoteConfigThrottledException
    extends FirebaseRemoteConfigException {
  RemoteConfigThrottledException._({
    required super.message,
    required this.throttledUntil,
    this.httpStatus,
    this.serverStatus,
    this.serverMessage,
    super.cause,
    super.stackTrace,
  }) : super._(errorCode: RemoteConfigErrorCode.fetchThrottle);

  /// The end of the throttle window that this error started, extended or ran into.
  final DateTime throttledUntil;

  /// The HTTP status of the response that caused the error (429), or null when the call ran into a
  /// window an earlier failure started and sent nothing.
  final int? httpStatus;

  /// The `error.status` of the server's error body (for example `RESOURCE_EXHAUSTED`), when it had one.
  final String? serverStatus;

  /// The `error.message` of the server's error body, control characters removed, at most 1 KiB. It is
  /// not part of [message] or [toString].
  final String? serverMessage;

  @override
  String toString() {
    final int? status = httpStatus;
    final String suffix = status == null ? '' : ' (HTTP $status)';
    return '[$plugin/$code] $message$suffix '
        'Throttled until ${throttledUntil.toUtc().toIso8601String()}.';
  }
}

/// `fetch-status` (or `stream-error` for a refused realtime stream): the server answered with an HTTP
/// status the client does not handle.
final class RemoteConfigServerException extends FirebaseRemoteConfigException {
  RemoteConfigServerException._({
    required super.errorCode,
    required super.message,
    required this.httpStatus,
    this.serverStatus,
    this.serverMessage,
    this.throttledUntil,
    super.cause,
    super.stackTrace,
  }) : super._();

  /// The HTTP status of the response that caused the error.
  final int httpStatus;

  /// The `error.status` of the server's error body (for example `PERMISSION_DENIED`), when it had one.
  final String? serverStatus;

  /// The `error.message` of the server's error body, control characters removed, at most 1 KiB. It is
  /// not part of [message] or [toString].
  final String? serverMessage;

  /// The end of the throttle window this status started (502, 503 and 504 do), or null when it
  /// started none.
  final DateTime? throttledUntil;

  @override
  String toString() {
    final DateTime? until = throttledUntil;
    final String throttle = until == null
        ? ''
        : ' Throttled until ${until.toUtc().toIso8601String()}.';
    return '[$plugin/$code] $message (HTTP $httpStatus)$throttle';
  }
}

/// Builds the exception for [errorCode]; the only way the package creates one.
///
/// Not exported: users catch these, they do not create them. The server fields are kept for the
/// kinds that have them: a [httpStatus] with `fetchStatus`, `streamError` or `fetchThrottle` gives a
/// [RemoteConfigServerException] (a `fetchThrottle` one is a raw 429, which [withThrottle] turns into
/// a [RemoteConfigThrottledException]); a `fetchThrottle` with [throttledUntil] gives that type.
FirebaseRemoteConfigException remoteConfigError(
  RemoteConfigErrorCode errorCode,
  String message, {
  int? httpStatus,
  String? serverStatus,
  String? serverMessage,
  DateTime? throttledUntil,
  Object? cause,
  StackTrace? stackTrace,
}) {
  if (errorCode == RemoteConfigErrorCode.fetchThrottle &&
      throttledUntil != null) {
    return RemoteConfigThrottledException._(
      message: message,
      throttledUntil: throttledUntil,
      httpStatus: httpStatus,
      serverStatus: serverStatus,
      serverMessage: serverMessage,
      cause: cause,
      stackTrace: stackTrace,
    );
  }
  if (httpStatus != null &&
      (errorCode == RemoteConfigErrorCode.fetchStatus ||
          errorCode == RemoteConfigErrorCode.streamError ||
          errorCode == RemoteConfigErrorCode.fetchThrottle)) {
    return RemoteConfigServerException._(
      errorCode: errorCode,
      message: message,
      httpStatus: httpStatus,
      serverStatus: serverStatus,
      serverMessage: serverMessage,
      throttledUntil: throttledUntil,
      cause: cause,
      stackTrace: stackTrace,
    );
  }
  return RemoteConfigClientException._(
    errorCode: errorCode,
    message: message,
    cause: cause,
    stackTrace: stackTrace,
  );
}

/// [error] with the throttle window [until] it started: a raw 429 becomes a
/// [RemoteConfigThrottledException]; another status keeps its type and gets [until].
FirebaseRemoteConfigException withThrottle(
  RemoteConfigServerException error,
  DateTime until,
) => error.errorCode == RemoteConfigErrorCode.fetchThrottle
    ? RemoteConfigThrottledException._(
        message: error.message ?? '',
        throttledUntil: until,
        httpStatus: error.httpStatus,
        serverStatus: error.serverStatus,
        serverMessage: error.serverMessage,
        cause: error.cause,
        stackTrace: error.stackTrace,
      )
    : RemoteConfigServerException._(
        errorCode: error.errorCode,
        message: error.message ?? '',
        httpStatus: error.httpStatus,
        serverStatus: error.serverStatus,
        serverMessage: error.serverMessage,
        throttledUntil: until,
        cause: error.cause,
        stackTrace: error.stackTrace,
      );

/// The exception of a call that `close()` interrupted.
FirebaseRemoteConfigException closedException() => remoteConfigError(
  RemoteConfigErrorCode.remoteConfigClosed,
  'The FirebaseRemoteConfig instance was closed.',
);
