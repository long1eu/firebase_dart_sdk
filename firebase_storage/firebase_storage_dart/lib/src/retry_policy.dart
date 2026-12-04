import 'package:meta/meta.dart';

/// How long an operation keeps retrying after network errors and retryable responses (HTTP 5xx, 408 and 429).
///
/// Each request is retried with exponential backoff (2, 4, 8, ... up to 64 seconds between attempts, plus up to a
/// second of jitter) until it succeeds, fails with an error that is not retryable, or runs out
/// of its time. When the time is up while waiting between attempts, one last attempt is made right away; when it
/// fails too, the operation throws `retry-limit-exceeded`. An attempt in flight is never cut short by this time
/// (see the `requestTimeout` of `FirebaseStorage` for that).
///
/// ```dart
/// final FirebaseStorage storage = FirebaseStorage(
///   app,
///   retry: const StorageRetryPolicy(operation: Duration(seconds: 30)),
/// );
/// ```
@immutable
class StorageRetryPolicy {
  /// Creates a policy; the defaults are 2 minutes for operations, 10 minutes for uploads and downloads, and
  /// 60 seconds for one chunk of a resumable upload.
  ///
  /// A zero (or negative) duration means a single attempt.
  const StorageRetryPolicy({
    this.operation = const Duration(minutes: 2),
    this.upload = const Duration(minutes: 10),
    this.download = const Duration(minutes: 10),
    this.uploadChunk = const Duration(seconds: 60),
  });

  /// The retry time of the operations without a payload: metadata, download URL, delete and list.
  final Duration operation;

  /// The retry time of each request of an upload. A chunk of a resumable upload is also given up once its waits
  /// reach [uploadChunk].
  final Duration upload;

  /// The retry time of a download (`getBytes`). It is separate from [operation].
  final Duration download;

  /// How long one chunk of a resumable upload may wait between its failed attempts; 60 seconds by default, as
  /// `maxChunkUploadRetry` of the Android SDK.
  ///
  /// Only the waits count (1, 2, 4, ... seconds), not the time the attempts and the status queries take: with
  /// 60 seconds a chunk is given up when the next wait would take the waits past it, after 1+2+4+8+16 = 31
  /// seconds of waiting. The sum starts over once a chunk succeeds. [upload] still bounds the whole time a chunk
  /// keeps failing. Zero means a single attempt. The other requests of an upload (starting the session, asking
  /// the server how much it has) keep the [upload] time each.
  final Duration uploadChunk;

  @override
  bool operator ==(Object other) =>
      other is StorageRetryPolicy &&
      other.operation == operation &&
      other.upload == upload &&
      other.download == download &&
      other.uploadChunk == uploadChunk;

  @override
  int get hashCode => Object.hash(operation, upload, download, uploadChunk);

  @override
  String toString() =>
      'StorageRetryPolicy(operation: $operation, upload: $upload, download: $download, '
      'uploadChunk: $uploadChunk)';
}
