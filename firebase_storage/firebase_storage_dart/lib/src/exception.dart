import 'package:firebase_app_dart/firebase_app_dart.dart';

import 'metadata.dart';

/// The failure codes of [FirebaseStorageException], as a type you can `switch` on.
///
/// Each value carries the string of [FirebaseException.code] in [code]; [StorageErrorCode.fromCode] maps the
/// string back. A code this version does not know maps to [unknown].
///
/// New values may be added in any minor release: a switch over this enum needs a default (or wildcard) branch.
enum StorageErrorCode {
  /// There is no object at the reference (HTTP 404 on an object operation).
  objectNotFound('object-not-found'),

  /// The security rules need a signed-in user, or the token was refused (HTTP 401).
  unauthenticated('unauthenticated'),

  /// The backend refused the App Check token (HTTP 401).
  unauthorizedApp('unauthorized-app'),

  /// The security rules deny the operation (HTTP 403).
  unauthorized('unauthorized'),

  /// The quota of the bucket is used up (HTTP 402).
  quotaExceeded('quota-exceeded'),

  /// The operation kept failing with retryable errors for longer than its `StorageRetryPolicy` time.
  retryLimitExceeded('retry-limit-exceeded'),

  /// The operation was canceled.
  canceled('canceled'),

  /// An argument is out of range.
  invalidArgument('invalid-argument'),

  /// The string of `Reference.putString` does not match its format.
  invalidFormat('invalid-format'),

  /// `FirebaseStorage.refFromUrl` was given something that is not a Cloud Storage URL.
  invalidUrl('invalid-url'),

  /// The operation needs an object and the reference is the root of the bucket.
  invalidRootOperation('invalid-root-operation'),

  /// The object has no download token.
  noDownloadUrl('no-download-url'),

  /// The object is larger than the `maxSize` of `Reference.getData`.
  downloadSizeExceeded('download-size-exceeded'),

  /// The server reports a different size for an uploaded file than the client sent.
  serverFileWrongSize('server-file-wrong-size'),

  /// A state the client believes impossible; it points at a bug, worth reporting.
  internalError('internal-error'),

  /// The object got a new generation during a download to a file.
  objectChanged('object-changed'),

  /// An upload reached the server with other data than was sent: the MD5 of the data differs from the
  /// `md5Hash` the server returned (or from the `md5Hash` of the `SettableMetadata`). The exception is a
  /// [FirebaseStorageChecksumException].
  invalidChecksum('invalid-checksum'),

  /// Anything else, or a code this version does not know.
  unknown('unknown');

  const StorageErrorCode(this.code);

  /// The string of [FirebaseException.code] for this value, for example `object-not-found`.
  final String code;

  /// The value for [code], or [unknown] when no value has it.
  static StorageErrorCode fromCode(String code) {
    for (final StorageErrorCode value in values) {
      if (value.code == code) {
        return value;
      }
    }
    return unknown;
  }
}

/// Thrown when a Cloud Storage operation fails.
///
/// It extends [FirebaseException] with the [plugin] `firebase_storage`, like FlutterFire's exception of the same
/// package, so `on FirebaseException catch (e)` catches it too. Branch on [errorCode] (or on the string [code]); [message] is for people,
/// [httpStatus] and [serverResponse] are for logs.
///
/// The codes are those of the Firebase SDKs without the `storage/` prefix:
///
/// | Code | Meaning |
/// | --- | --- |
/// | `object-not-found` | there is no object at the reference (HTTP 404 on an object operation) |
/// | `unauthenticated` | the security rules need a signed-in user, or the token was refused (HTTP 401) |
/// | `unauthorized-app` | the backend refused the App Check token (HTTP 401) |
/// | `unauthorized` | the security rules deny the operation (HTTP 403) |
/// | `quota-exceeded` | the quota of the bucket is used up (HTTP 402) |
/// | `retry-limit-exceeded` | the operation kept failing with retryable errors for longer than the time of its [StorageRetryPolicy](see `FirebaseStorage`) |
/// | `canceled` | the operation was canceled |
/// | `invalid-argument` | an argument is out of range (`maxResults` of `Reference.list`, `maxSize` of `Reference.getData`) |
/// | `invalid-format` | the string of `Reference.putString` does not match its format |
/// | `invalid-url` | `FirebaseStorage.refFromUrl` was given something that is not a Cloud Storage URL |
/// | `invalid-root-operation` | the operation needs an object and the reference is the root of the bucket |
/// | `no-download-url` | the object has no download token |
/// | `download-size-exceeded` | the object is larger than the `maxSize` of `Reference.getData` |
/// | `internal-error` | a state the client believes impossible, such as an upload session that reports bytes it was never sent; it points at a bug, worth reporting |
/// | `object-changed` | the object got a new generation during a download of `startDownloadToFile` or `writeToFile` (`package:firebase_storage_dart/io.dart`), so its parts would come from two versions |
/// | `invalid-checksum` | the MD5 of the data of an upload is not the `md5Hash` the server returned for the new object, the server returned none, or the `md5Hash` given in `SettableMetadata` is not that of the data; a [FirebaseStorageChecksumException] with the [FirebaseStorageChecksumException.metadata] of the object, which was written |
/// | `unknown` | anything else, for example HTTP 400 or a response that cannot be read; see [httpStatus] and [serverResponse] |
///
/// Every error that comes from a response carries its [httpStatus], and [serverResponse] holds the body of
/// that response.
///
/// ```dart
/// try {
///   await storage.ref('avatars/me.png').getMetadata();
/// } on FirebaseStorageException catch (e) {
///   if (e.errorCode == StorageErrorCode.objectNotFound) {
///     print('No avatar yet.');
///   } else {
///     rethrow;
///   }
/// }
/// ```
class FirebaseStorageException extends FirebaseException {
  /// Creates an exception with the [code] (for example `object-not-found`) and a [message]. The package creates
  /// them; you need this only in tests.
  const FirebaseStorageException({
    required String code,
    required String message,
    this.httpStatus,
    this.serverResponse,
    this.cause,
    super.stackTrace,
  }) : super(plugin: 'firebase_storage', code: code, message: message);

  /// The failure as an enum, derived from [code]: [StorageErrorCode.unknown] for a code this version does not
  /// know. Use it to `switch` exhaustively; [code] stays for compatibility with `FirebaseException`.
  StorageErrorCode get errorCode => StorageErrorCode.fromCode(code);

  /// The HTTP status of the response that caused the error, or null when there was no response (a network
  /// error, a cancellation, a check before the request).
  final int? httpStatus;

  /// The body of the response that caused the error, cut at 16 KiB. It never holds request or response
  /// headers, so no token.
  final String? serverResponse;

  /// The error that caused this one, when it came from outside the package (for example the auth provider
  /// that failed to hand out a token). It is never part of [message] or [toString]: its text may hold
  /// credentials. Inspect it yourself when you know it is safe to log.
  final Object? cause;

  @override
  String toString() {
    final String? body = serverResponse;
    final String status = httpStatus == null ? '' : ' (HTTP $httpStatus)';
    final String base = '[$plugin/$code] $message$status';
    return body == null || body.isEmpty ? base : '$base\n$body';
  }
}

/// An upload whose data did not arrive as it was sent (`invalid-checksum`).
///
/// Every upload hashes its data (MD5) as it sends it and compares the hash with the `md5Hash` of the metadata
/// the server returns for the new object. Cloud Storage computes that hash from the bytes it received; it does
/// not check the `md5Hash` an upload sends. The upload fails with this exception when:
///
/// * the server's `md5Hash` differs from the hash of the data (bytes changed on the way, or the data changed
///   while it was uploaded, such as a file written to meanwhile, or a resumed session that holds other data);
/// * the server returned no `md5Hash` (fail closed; Cloud Storage and its emulator always return it);
/// * the `SettableMetadata.md5Hash` given with the upload is not the hash of the data.
///
/// The object was written all the same, and is not deleted: [metadata] is what the server returned for it,
/// with its `generation`, so you can delete that generation or upload again.
///
/// ```dart
/// try {
///   await storage.ref('backups/db.sqlite').putData(bytes);
/// } on FirebaseStorageChecksumException catch (e) {
///   print('Stored ${e.metadata.md5Hash}, sent ${e.md5Hash}; uploading again.');
///   await storage.ref('backups/db.sqlite').putData(bytes);
/// }
/// ```
class FirebaseStorageChecksumException extends FirebaseStorageException {
  /// Creates the exception. The package creates them; you need this only in tests.
  const FirebaseStorageChecksumException({
    required super.message,
    required this.metadata,
    required this.md5Hash,
  }) : super(code: 'invalid-checksum');

  /// The metadata the server returned for the object the upload wrote.
  final FullMetadata metadata;

  /// The MD5 of the data the client sent, in base64.
  final String md5Hash;
}
