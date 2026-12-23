import 'dart:async';

import 'package:_firebase_transport_dart/_firebase_transport_dart.dart'
    show EmulatorHost;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

import 'environment_stub.dart' if (dart.library.io) 'environment_io.dart';
import 'location.dart';
import 'reference.dart';
import 'request/requester.dart';
import 'retry_policy.dart';
import 'upload/upload_slots.dart';

/// Cloud Storage for Firebase over its REST API: the entry point to the objects of one bucket.
///
/// Requests run as the signed-in user of the app: they carry the token of `app.authProvider` (for example a
/// `FirebaseAuth` of `package:firebase_auth_providers_dart`), so the security rules see `request.auth`, and the
/// token of `app.appCheckProvider` when the app has one. Nobody signed in means no token. A request answered
/// with 401 is sent once more with a token fetched with `forceRefresh: true`. Tokens are only sent over HTTPS,
/// to the [emulatorHost], or to a loopback host; never in clear text to anybody else.
///
/// ```dart
/// import 'dart:convert';
///
/// import 'package:firebase_app_dart/firebase_app_dart.dart';
/// import 'package:firebase_storage_dart/firebase_storage_dart.dart';
///
/// Future<void> main() async {
///   final FirebaseApp app = FirebaseApp.withOptions(
///     const FirebaseOptions(
///       apiKey: '<the Web API key of the project>',
///       appId: '1:1234567890:dart:example',
///       projectId: 'my-project',
///       storageBucket: 'my-project.appspot.com',
///     ),
///   );
///   final FirebaseStorage storage = FirebaseStorage(app);
///   final Reference ref = storage.ref('notes/hello.txt');
///   await ref.putString('Hello!');
///   print(utf8.decode(await ref.getData()));
///   storage.close();
/// }
/// ```
///
/// The configuration is fixed at construction; there is no instance cache, create one instance per bucket and
/// keep it. Two instances are equal when they have the same [app] and [bucket] and send to the same server
/// ([emulatorHost]), as the Android and iOS SDKs compare theirs; the other settings do not count. Network errors and retryable responses are retried as [retry] says. [close] releases the HTTP
/// client.
class FirebaseStorage {
  /// Creates an instance for a bucket of [app].
  ///
  /// * [bucket] is a bucket name (`my-bucket`) or a `gs://my-bucket` URL; by default the `storageBucket` of the
  ///   app's options. An [ArgumentError] is thrown when there is neither, or when [bucket] has an object path
  ///   (`gs://my-bucket/a`).
  /// * [emulatorHost] (`host:port`, or `[ipv6]:port`) sends the requests to the Cloud Storage emulator over
  ///   plain HTTP; see [emulatorHostFromEnvironment]. It follows the one emulator host rule of these packages:
  ///   the host is a name of letters, digits, `.` and `-` or an IP address (an IPv4 address as four decimal
  ///   parts), the port is 1 to 65535, and a production host of Google or Firebase (`*.googleapis.com`,
  ///   `*.firebasestorage.app`, `*.appspot.com` and the like) is never an emulator. Anything else (a scheme, a
  ///   path, user info, `_`, `%`, a space, a missing port, an empty label such as a trailing dot) throws an
  ///   [ArgumentError], whose message never repeats the value. The
  ///   tokens of the app are sent to it in clear text: set it only for an emulator you run. A Cloud
  ///   Workstations host (a name ending in `.cloudworkstations.dev`, as in Firebase Studio) is reached over
  ///   HTTPS instead, as the JS SDK does.
  /// * [mockUserToken] is sent as the user token in place of the app's auth provider, as the
  ///   user of the requests. Only with [emulatorHost]; an
  ///   [ArgumentError] otherwise.
  /// * [retry] sets how long requests keep being retried.
  /// * [httpClient] sends the requests and is not closed by [close]; without it one is created and closed.
  /// * [requestTimeout] is an idle timeout: an attempt is retried like a network error when no byte of its
  ///   request body is sent for that long, when no response arrives that long after the body was sent, or
  ///   when a response body pauses that long. A long upload or download never times out while bytes flow. On
  ///   the web it bounds the time from the start of a request to its response.
  /// * [maxConcurrentUploads] is how many uploads of this instance run at once (`putData`, `putString` and
  ///   upload tasks); the others wait in a first-in, first-out queue. At least 1, else an [ArgumentError].
  /// * [maxUploadChunkSize] caps the size of the requests of a resumable upload. Null (the default) sends the
  ///   rest of an upload of bytes or of a file in one request on the VM, and chunks of up to 16 MiB on the web
  ///   and for streams. A value is rounded down to a multiple of 256 KiB, with 256 KiB as the minimum; zero
  ///   or less is an [ArgumentError].
  /// * [clock], [random] and [delay] are for tests; use [FirebaseStorage.test] for them.
  FirebaseStorage(
    FirebaseApp app, {
    String? bucket,
    String? emulatorHost,
    String? mockUserToken,
    StorageRetryPolicy retry = const StorageRetryPolicy(),
    http.Client? httpClient,
    Duration requestTimeout = const Duration(minutes: 1),
    int maxConcurrentUploads = 8,
    int? maxUploadChunkSize,
    @Deprecated('Use FirebaseStorage.test') DateTime Function()? clock,
    @Deprecated('Use FirebaseStorage.test') double Function()? random,
    @Deprecated('Use FirebaseStorage.test')
    Future<void> Function(Duration duration)? delay,
  }) : this.test(
         app,
         bucket: bucket,
         emulatorHost: emulatorHost,
         mockUserToken: mockUserToken,
         retry: retry,
         httpClient: httpClient,
         requestTimeout: requestTimeout,
         maxConcurrentUploads: maxConcurrentUploads,
         maxUploadChunkSize: maxUploadChunkSize,
         clock: clock,
         random: random,
         delay: delay,
       );

  /// Creates an instance like the main constructor, with the [clock], [random] and [delay] that the retry
  /// logic uses, so a test can run without waiting. The other parameters are those of the main constructor.
  ///
  /// [clock] is the current time, [random] the jitter source (a value in [0, 1)) and [delay] waits between
  /// attempts.
  @visibleForTesting
  FirebaseStorage.test(
    FirebaseApp app, {
    String? bucket,
    String? emulatorHost,
    String? mockUserToken,
    StorageRetryPolicy retry = const StorageRetryPolicy(),
    http.Client? httpClient,
    Duration requestTimeout = const Duration(minutes: 1),
    int maxConcurrentUploads = 8,
    int? maxUploadChunkSize,
    DateTime Function()? clock,
    double Function()? random,
    Future<void> Function(Duration duration)? delay,
  }) : this._(
         app,
         _emulatorOf(emulatorHost),
         bucket: bucket,
         emulatorHost: emulatorHost,
         mockUserToken: mockUserToken,
         retry: retry,
         httpClient: httpClient,
         requestTimeout: requestTimeout,
         maxConcurrentUploads: maxConcurrentUploads,
         maxUploadChunkSize: maxUploadChunkSize,
         clock: clock,
         random: random,
         delay: delay,
       );

  /// [emulator] is the parsed [emulatorHost]: the only form of it that requests are built from.
  FirebaseStorage._(
    this.app,
    EmulatorHost? emulator, {
    required String? bucket,
    required this.emulatorHost,
    required String? mockUserToken,
    required this.retry,
    required http.Client? httpClient,
    required Duration requestTimeout,
    required this.maxConcurrentUploads,
    required int? maxUploadChunkSize,
    required DateTime Function()? clock,
    required double Function()? random,
    required Future<void> Function(Duration duration)? delay,
  }) : _emulator = emulator,
       host = emulator?.authority ?? defaultHost,
       bucket = _bucketOf(
         bucket ?? app.options.storageBucket,
         emulator?.authority ?? defaultHost,
       ),
       maxUploadChunkSize = _chunkSizeOf(maxUploadChunkSize),
       uploadSlots = UploadSlots(_checkConcurrency(maxConcurrentUploads)) {
    if (mockUserToken != null && emulator == null) {
      // The token is not put in the error.
      throw ArgumentError('Only valid with an emulatorHost', 'mockUserToken');
    }
    requester = Requester(
      app: app,
      client: httpClient ?? http.Client(),
      ownsClient: httpClient == null,
      requestTimeout: requestTimeout,
      emulator: emulator,
      mockUserToken: mockUserToken,
      clock: clock,
      random: random,
      delay: delay,
    );
    // A broadcast stream that closes with the app: nothing is held once the
    // app is deleted.
    _appDeleted = app.onDeleteApp.listen((_) => close());
  }

  /// Closes this instance when [app] is deleted.
  late final StreamSubscription<String> _appDeleted;

  /// The `host:port` of the Cloud Storage emulator from the `FIREBASE_STORAGE_EMULATOR_HOST` environment
  /// variable, or null when it is not set (always null on the web, which has no environment).
  static String? get emulatorHostFromEnvironment =>
      environmentVariable('FIREBASE_STORAGE_EMULATOR_HOST');

  /// The app whose options and tokens this instance uses.
  final FirebaseApp app;

  /// The name of the bucket, without `gs://`.
  final String bucket;

  /// The `host:port` of the emulator as it was given, or null for Google's servers.
  final String? emulatorHost;

  /// The parsed [emulatorHost]; null for Google's servers.
  final EmulatorHost? _emulator;

  /// How long requests keep being retried.
  final StorageRetryPolicy retry;

  /// How many uploads run at once; the others wait their turn.
  final int maxConcurrentUploads;

  /// The largest request of a resumable upload, a multiple of 256 KiB; null for one request on the VM (see
  /// the constructor).
  ///
  /// This is the value after rounding, not the one passed: the constructor rounds it down to a multiple of
  /// 256 KiB (at least 256 KiB), so `FirebaseStorage(app, maxUploadChunkSize: 300 * 1024)` reports 262144.
  final int? maxUploadChunkSize;

  /// The queue that [maxConcurrentUploads] sets.
  @internal
  final UploadSlots uploadSlots;

  /// The host requests go to: `firebasestorage.googleapis.com`, or the `host:port` of the emulator as the
  /// emulator host rule returned it (lowercase, an IPv6 address in brackets and in its shortest text), never the
  /// text of [emulatorHost] itself.
  @internal
  final String host;

  /// Sends the requests of this instance; for the upload and download code of the package.
  @internal
  late final Requester requester;

  /// The scheme and host of the REST API: `https://firebasestorage.googleapis.com`, `http://<host:port>` of the
  /// emulator, or `https://<host:port>` for a Cloud Workstations host (`EmulatorHost.httpScheme`).
  @internal
  String get origin {
    final EmulatorHost? emulator = _emulator;
    return emulator == null
        ? 'https://$host'
        : '${emulator.httpScheme}://${emulator.authority}';
  }

  @override
  bool operator ==(Object other) =>
      other is FirebaseStorage &&
      other.app == app &&
      other.bucket == bucket &&
      other.origin.toLowerCase() == origin.toLowerCase();

  @override
  int get hashCode => Object.hash(app, bucket, origin.toLowerCase());

  /// The reference at [path] in [bucket]; the root of the bucket by default. Leading, trailing and repeated
  /// slashes are dropped. A URL is taken as a path; use [refFromUrl] for those.
  Reference ref([String path = '']) =>
      Reference.fromLocation(this, Location(bucket, '')).child(path);

  /// The reference of a `gs://bucket/path` URL, a download URL (`https://firebasestorage.googleapis.com/v0/b/...`,
  /// or the emulator's `http://<emulatorHost>/v0/b/...`) or a Cloud Storage URL
  /// (`https://storage.googleapis.com/bucket/path`). The bucket of the URL is kept, even when it is not [bucket].
  /// For an emulator on a loopback host, `localhost`, `127.0.0.1` and `[::1]` with its port are the same host.
  ///
  /// The path of an HTTP URL is percent-decoded and its query (a download token) is dropped; the path of a
  /// `gs://` URL is taken as it is. Throws a `FirebaseStorageException` (`invalid-url`) for anything else.
  Reference refFromUrl(String url) =>
      Reference.fromLocation(this, Location.fromUrl(url, host));

  /// Closes the HTTP client when this instance created it. Later operations throw a [StateError], and so do
  /// those in flight when they would retry.
  ///
  /// The instance also closes itself when [app] is deleted (`FirebaseApp.delete`): it does not go on for an app
  /// that is gone, with the token providers that app still holds. That [StateError] is an
  /// `AppDeletedException` (`core/app-deleted`).
  void close() {
    unawaited(_appDeleted.cancel());
    requester.close();
  }

  static int _checkConcurrency(int value) {
    if (value < 1) {
      throw ArgumentError.value(value, 'maxConcurrentUploads', 'At least 1');
    }
    return value;
  }

  static int? _chunkSizeOf(int? value) {
    if (value == null) {
      return null;
    }
    if (value <= 0) {
      throw ArgumentError.value(
        value,
        'maxUploadChunkSize',
        'Must be positive',
      );
    }
    const int unit = 256 * 1024;
    return value < unit ? unit : value - value % unit;
  }

  /// [emulatorHost] read by the emulator host rule (`EmulatorHost.parse`), or null without one. The error
  /// holds the message of the rule that failed and never the value, which may hold a password.
  static EmulatorHost? _emulatorOf(String? emulatorHost) {
    if (emulatorHost == null) {
      return null;
    }
    try {
      return EmulatorHost.parse(emulatorHost);
    } on ArgumentError catch (e) {
      throw ArgumentError(
        '${e.message} (for example 127.0.0.1:9199)',
        'emulatorHost',
      );
    }
  }

  static String _bucketOf(String? spec, String host) {
    if (spec == null || spec.isEmpty) {
      throw ArgumentError(
        'No bucket: pass one, or set storageBucket in the options of the app.',
      );
    }
    return Location.bucketOf(spec, host);
  }
}
