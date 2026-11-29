import 'package:firebase_app_dart/firebase_app_dart.dart';

/// The codes of a [FirebaseInstallationsException], as returned by
/// [FirebaseInstallationsException.errorCode].
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or
/// wildcard) branch.
enum InstallationsErrorCode {
  /// The app's `apiKey`, `appId` or `projectId` is missing or malformed.
  invalidAppConfig('invalid-app-config'),

  /// The server refused the configuration (400 or 403, or 401 or 404 to a registration).
  badConfig('bad-config'),

  /// The server forgot the installation twice in one call.
  installationNotFound('installation-not-found'),

  /// The server answered 429, or the call fell inside a backoff window.
  tooManyRequests('too-many-requests'),

  /// The server kept failing, the call took too long, or the record kept changing under it.
  unavailable('unavailable'),

  /// The request could not be sent or took too long.
  networkError('network-error'),

  /// The server's answer could not be used.
  invalidResponse('invalid-response'),

  /// The store is misconfigured, in use by another process, or could not be written.
  storageError('storage-error'),

  /// The instance was closed while the call was in flight. A call made after `close()` throws a
  /// `StateError` instead.
  installationsClosed('installations-closed'),

  /// A code this version does not know.
  unknown('unknown');

  const InstallationsErrorCode(this.code);

  /// The string of [FirebaseInstallationsException.code].
  final String code;

  /// The value for [code], or [unknown] when it is none of the known codes.
  static InstallationsErrorCode fromCode(String code) {
    for (final InstallationsErrorCode value in values) {
      if (value.code == code) {
        return value;
      }
    }
    return unknown;
  }
}

/// Thrown when an operation of `FirebaseInstallations` or of a store fails.
///
/// It extends [FirebaseException] with the plugin `firebase_installations`. Switch on the subtype for
/// the fields that belong to one kind of failure, or branch on [errorCode] (or the string [code]):
///
/// | Subtype | [errorCode] | When |
/// | --- | --- | --- |
/// | [InstallationsClientException] | `invalidAppConfig` | the app's `apiKey`, `appId` or `projectId` is missing or malformed |
/// | [InstallationsClientException] | `networkError` | the request could not be sent or took more than 10 s |
/// | [InstallationsClientException] | `storageError` | the store is misconfigured, in use by another process, or could not be written |
/// | [InstallationsClientException] | `installationsClosed` | the instance was closed |
/// | [InstallationsBadConfigException] (an [InstallationsBackoffException]) | `badConfig` | the server answered 400 or 403 (no request for 24 h), or 401 or 404 to a registration |
/// | [InstallationsThrottledException] (an [InstallationsBackoffException]) | `tooManyRequests` | the server answered 429, or the call fell inside a backoff window opened by a 429, 5xx, 3xx, unexpected 4xx or 409 (windows opened by `badConfig` rethrow it) |
/// | [InstallationsServiceException] | `installationNotFound` | the server forgot the installation twice in one call (401 or 404 to a token request) |
/// | [InstallationsServiceException] | `unavailable` | the server kept failing (5xx), the call took more than 60 s, or the record kept changing under the call |
/// | [InstallationsServiceException] | `invalidResponse` | the server's answer could not be used (a bad body, a redirect, an unexpected 4xx status), or it rejected a new installation id twice (409) |
///
/// ```dart
/// try {
///   await installations.getToken();
/// } on InstallationsBackoffException catch (e) {
///   print('${e.errorCode}: retry after ${e.retryAfter}');
/// } on FirebaseInstallationsException catch (e) {
///   print(e.errorCode);
/// }
/// ```
///
/// The package creates these; you catch them. [message] and [toString] never hold a token, the API key or
/// a request body; text from the server is only in [InstallationsServerException.serverStatus] and
/// [InstallationsServerException.serverMessage].
///
/// Adding a subtype is a breaking change and ships only in a major release.
sealed class FirebaseInstallationsException extends FirebaseException {
  FirebaseInstallationsException._({
    required InstallationsErrorCode errorCode,
    required String message,
    this.cause,
    super.stackTrace,
  }) : super(
         plugin: 'firebase_installations',
         code: errorCode.code,
         message: message,
       );

  /// The error that caused this one (for example a transport exception), or null. It is never part of
  /// [message] or [toString]: its text may hold a URL.
  final Object? cause;

  /// The [code] as an [InstallationsErrorCode].
  InstallationsErrorCode get errorCode => InstallationsErrorCode.fromCode(code);

  @override
  String toString() => '[$plugin/$code] $message';
}

/// A failure that happened on this side of the wire: `invalid-app-config`, `network-error`,
/// `storage-error` or `installations-closed`. It carries no server fields; see [cause].
final class InstallationsClientException
    extends FirebaseInstallationsException {
  InstallationsClientException._({
    required super.errorCode,
    required super.message,
    super.cause,
    super.stackTrace,
  }) : super._();
}

/// A failure whose cause is a reply of the server, or the lack of one the server owes: the HTTP status
/// and the server's own error text, when it had them.
///
/// Adding a subtype is a breaking change and ships only in a major release.
sealed class InstallationsServerException
    extends FirebaseInstallationsException {
  InstallationsServerException._({
    required super.errorCode,
    required super.message,
    this.httpStatus,
    this.serverStatus,
    this.serverMessage,
    super.cause,
    super.stackTrace,
  }) : super._();

  /// The HTTP status of the response that caused the error, or null when there was none (a call that
  /// ran out of time, a record that kept changing).
  final int? httpStatus;

  /// The `error.status` of the server's error body (for example `PERMISSION_DENIED`), when it had one.
  final String? serverStatus;

  /// The `error.message` of the server's error body, control characters removed, at most 1 KiB.
  final String? serverMessage;

  @override
  String toString() {
    final int? status = httpStatus;
    return status == null
        ? '[$plugin/$code] $message'
        : '[$plugin/$code] $message (HTTP $status)';
  }
}

/// `bad-config` or `too-many-requests`: a refusal that opened a backoff window. Requests are not
/// repeated before [retryAfter]; catch this type to read it for both.
///
/// Adding a subtype is a breaking change and ships only in a major release.
sealed class InstallationsBackoffException
    extends InstallationsServerException {
  InstallationsBackoffException._({
    required super.errorCode,
    required super.message,
    super.httpStatus,
    super.serverStatus,
    super.serverMessage,
    this.retryAfter,
    super.cause,
    super.stackTrace,
  }) : super._();

  /// When requests are allowed again: 24 h after a 400 or 403, the end of the window after a 429 or
  /// another failure. Null only on a failure of `delete`, which opens no window.
  final DateTime? retryAfter;
}

/// `bad-config`: the server refused the app's configuration (the API key, its restrictions, the project
/// or app id).
final class InstallationsBadConfigException
    extends InstallationsBackoffException {
  InstallationsBadConfigException._({
    required super.message,
    super.httpStatus,
    super.serverStatus,
    super.serverMessage,
    super.retryAfter,
    super.cause,
    super.stackTrace,
  }) : super._(errorCode: InstallationsErrorCode.badConfig);
}

/// `too-many-requests`: the server answered 429, or the call fell inside a backoff window.
final class InstallationsThrottledException
    extends InstallationsBackoffException {
  InstallationsThrottledException._({
    required super.message,
    super.httpStatus,
    super.serverStatus,
    super.serverMessage,
    super.retryAfter,
    super.cause,
    super.stackTrace,
  }) : super._(errorCode: InstallationsErrorCode.tooManyRequests);
}

/// `installation-not-found`, `unavailable` or `invalid-response`; [errorCode] tells which.
final class InstallationsServiceException extends InstallationsServerException {
  InstallationsServiceException._({
    required super.errorCode,
    required super.message,
    super.httpStatus,
    super.serverStatus,
    super.serverMessage,
    super.cause,
    super.stackTrace,
  }) : super._();
}

/// Builds the exception for [errorCode]; the only way the package creates one.
///
/// Not exported: users catch these, they do not create them. [retryAfter] is used for `bad-config`
/// and `too-many-requests` only; the server fields for the kinds that have them.
FirebaseInstallationsException installationsError(
  InstallationsErrorCode errorCode,
  String message, {
  int? httpStatus,
  String? serverStatus,
  String? serverMessage,
  DateTime? retryAfter,
  Object? cause,
  StackTrace? stackTrace,
}) => switch (errorCode) {
  InstallationsErrorCode.badConfig => InstallationsBadConfigException._(
    message: message,
    httpStatus: httpStatus,
    serverStatus: serverStatus,
    serverMessage: serverMessage,
    retryAfter: retryAfter,
    cause: cause,
    stackTrace: stackTrace,
  ),
  InstallationsErrorCode.tooManyRequests => InstallationsThrottledException._(
    message: message,
    httpStatus: httpStatus,
    serverStatus: serverStatus,
    serverMessage: serverMessage,
    retryAfter: retryAfter,
    cause: cause,
    stackTrace: stackTrace,
  ),
  InstallationsErrorCode.installationNotFound ||
  InstallationsErrorCode.unavailable ||
  InstallationsErrorCode.invalidResponse => InstallationsServiceException._(
    errorCode: errorCode,
    message: message,
    httpStatus: httpStatus,
    serverStatus: serverStatus,
    serverMessage: serverMessage,
    cause: cause,
    stackTrace: stackTrace,
  ),
  InstallationsErrorCode.invalidAppConfig ||
  InstallationsErrorCode.networkError ||
  InstallationsErrorCode.storageError ||
  InstallationsErrorCode.installationsClosed ||
  InstallationsErrorCode.unknown => InstallationsClientException._(
    errorCode: errorCode,
    message: message,
    cause: cause,
    stackTrace: stackTrace,
  ),
};
