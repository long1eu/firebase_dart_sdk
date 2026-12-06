// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

part of 'database.dart';

/// Redirects followed per request; RTDB answers some requests (notably
/// streams) with a `307` to the server that holds the namespace.
const _maxRedirects = 5;

/// Result of a Realtime Database HTTP call: status, body text and the `ETag`
/// header (sent only when the request asked for it).
@internal
typedef DatabaseHttpResult = ({int status, String body, String? etag});

/// Where the requests of one [Database] go: the origin, the namespace and
/// whether it is an emulator.
@internal
final class DatabaseTarget {
  DatabaseTarget._({
    required this.origin,
    required this.namespace,
    required this.isEmulator,
  });

  /// Resolves a database URL the way Node and Python do.
  ///
  /// `https://<ns>.firebaseio.com` and `https://<ns>.<region>.firebasedatabase.app`
  /// are production URLs; `http://host:port?ns=<ns>` is an explicit emulator
  /// URL. A non-null [emulatorHost] (`FIREBASE_DATABASE_EMULATOR_HOST`) sends
  /// every request to that emulator, with the namespace taken from the URL.
  factory DatabaseTarget.resolve(String? url, {String? emulatorHost}) {
    if (url == null || url.isEmpty) {
      throw FirebaseDatabaseException(
        DatabaseErrorCode.invalidArgument,
        "Can't determine Firebase Database URL.",
      );
    }
    final uri = Uri.tryParse(url);
    if (uri == null ||
        !(uri.isScheme('http') || uri.isScheme('https')) ||
        uri.host.isEmpty) {
      throw FirebaseDatabaseException(
        DatabaseErrorCode.invalidArgument,
        'Invalid Firebase Database URL: "$url".',
      );
    }
    if (uri.path.isNotEmpty && uri.path != '/') {
      throw FirebaseDatabaseException(
        DatabaseErrorCode.invalidArgument,
        'Database URL must point to root of a Firebase Database '
        '(not including a child path).',
      );
    }
    final nsParameter = uri.queryParameters['ns'];
    final namespace = nsParameter ?? uri.host.split('.').first;
    if (emulatorHost != null) {
      if (emulatorHost.isEmpty || emulatorHost.contains('//')) {
        throw FirebaseDatabaseException(
          DatabaseErrorCode.invalidArgument,
          'Invalid FIREBASE_DATABASE_EMULATOR_HOST: "$emulatorHost". '
          'It must follow format "host:port".',
        );
      }
      return DatabaseTarget._(
        origin: Uri.parse('http://$emulatorHost'),
        namespace: namespace,
        isEmulator: true,
      );
    }
    if (uri.isScheme('http') || nsParameter != null) {
      if (nsParameter == null || nsParameter.isEmpty) {
        throw FirebaseDatabaseException(
          DatabaseErrorCode.invalidArgument,
          'Invalid Firebase Database URL: "$url". An emulator URL must name '
          'its namespace with the "ns" query parameter.',
        );
      }
      return DatabaseTarget._(
        origin: Uri(scheme: uri.scheme, host: uri.host, port: uri.port),
        namespace: namespace,
        isEmulator: true,
      );
    }
    return DatabaseTarget._(
      origin: Uri(scheme: 'https', host: uri.host, port: uri.port),
      namespace: namespace,
      isEmulator: false,
    );
  }

  /// Scheme and authority of every request.
  final Uri origin;

  /// The database namespace (the first label of a production host).
  final String namespace;

  /// Whether requests go to an emulator (`Bearer owner`, `ns` parameter).
  final bool isEmulator;

  /// The normalised database URL: the cache key of [Database]s.
  String get url => isEmulator ? '$origin?ns=$namespace' : '$origin';

  /// The URL of [path] as Node's `Reference.toString()` prints it.
  String urlOf(List<String> path) {
    final encoded = path.map(Uri.encodeComponent).join('/');
    return '$origin/$encoded${isEmulator ? '?ns=$namespace' : ''}';
  }

  @override
  String toString() => url;
}

/// Low-level HTTP client for the Realtime Database REST API.
///
/// Builds URLs (path, `.json`, `ns`, `auth_variable_override`), follows
/// redirects through the same authenticated client and returns raw results;
/// error mapping is the request handler's.
@internal
class DatabaseHttpClient {
  DatabaseHttpClient({
    required this.client,
    required this.target,
    required this.hasAuthOverride,
    required this.authOverride,
  });

  /// The authenticated client (production) or the plain client the emulator
  /// requests go through with `Authorization: Bearer owner`.
  final Client client;

  /// Where the requests go.
  final DatabaseTarget target;

  /// Whether `databaseAuthVariableOverride` was given (even as `null`).
  final bool hasAuthOverride;

  /// The `auth` variable the rules see; `null` means unauthenticated.
  final Map<String, Object?>? authOverride;

  /// The URL of `<path>.json` (or of [suffix] after the path) with [query].
  ///
  /// Query values are sent as they are; callers JSON-encode what the REST
  /// API expects as JSON. [withAuthOverride] is false for the security rules,
  /// which Node's rules client also sends with admin privileges.
  Uri uri(
    List<String> path, {
    Map<String, String> query = const {},
    String suffix = '.json',
    bool withAuthOverride = true,
  }) {
    final segments = [
      ...path.take(path.length - 1),
      if (path.isEmpty) suffix else '${path.last}$suffix',
    ];
    final parameters = <String, String>{
      ...query,
      if (target.isEmulator) 'ns': target.namespace,
      if (withAuthOverride && hasAuthOverride)
        'auth_variable_override': jsonEncode(authOverride),
    };
    return target.origin.replace(
      pathSegments: segments,
      query: parameters.isEmpty
          ? null
          : parameters.entries
                .map(
                  (e) =>
                      '${Uri.encodeQueryComponent(e.key)}='
                      '${Uri.encodeComponent(e.value)}',
                )
                .join('&'),
    );
  }

  /// Sends one request and reads the whole response.
  Future<DatabaseHttpResult> send(
    String method,
    Uri uri, {
    String? body,
    Map<String, String> headers = const {},
  }) async {
    final response = await _sendFollowingRedirects(
      method,
      uri,
      body: body,
      headers: headers,
    );
    final bytes = await response.stream.toBytes();
    return (
      status: response.statusCode,
      body: _decodeBody(bytes),
      etag: response.headers['etag'],
    );
  }

  /// Opens a server-sent-events stream on [uri]; the caller reads the body.
  ///
  /// Completing [abortTrigger] aborts the request.
  Future<StreamedResponse> openStream(
    Uri uri, {
    required Future<void> abortTrigger,
  }) {
    return _sendFollowingRedirects(
      'GET',
      uri,
      headers: const {'Accept': 'text/event-stream'},
      abortTrigger: abortTrigger,
    );
  }

  Future<StreamedResponse> _sendFollowingRedirects(
    String method,
    Uri uri, {
    String? body,
    Map<String, String> headers = const {},
    Future<void>? abortTrigger,
  }) async {
    var current = uri;
    for (var hops = 0; ; hops++) {
      final request = AbortableRequest(
        method,
        current,
        abortTrigger: abortTrigger,
      )..followRedirects = false;
      request.headers.addAll(headers);
      if (target.isEmulator) {
        request.headers['Authorization'] = 'Bearer owner';
      }
      if (body != null) {
        request.headers['Content-Type'] = 'application/json; charset=utf-8';
        request.body = body;
      }
      final response = await client.send(request);
      final location = response.headers['location'];
      if (!const {301, 302, 307, 308}.contains(response.statusCode) ||
          location == null) {
        return response;
      }
      await response.stream.drain<void>();
      final next = current.resolve(location);
      if (hops == _maxRedirects || !_isTrustedRedirect(next)) {
        throw FirebaseDatabaseException(
          DatabaseErrorCode.unavailable,
          hops == _maxRedirects
              ? 'Too many redirects for $uri.'
              : 'Refusing to follow a redirect to $next.',
        );
      }
      current = next;
    }
  }

  /// A redirect is followed only to a Realtime Database host (or, for an
  /// emulator, the same origin): the authenticated client adds the access
  /// token to every request, so following one elsewhere would leak it.
  bool _isTrustedRedirect(Uri next) {
    if (target.isEmulator) return next.origin == target.origin.origin;
    return next.isScheme('https') &&
        (next.host.endsWith('.firebaseio.com') ||
            next.host.endsWith('.firebasedatabase.app'));
  }

  /// The body as text, inflating it when it is still gzip (a pooled HTTP/2
  /// client passes gzip bytes through; see Remote Config's `_decodeBody`).
  String _decodeBody(List<int> bytes) {
    final isGzip = bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b;
    return utf8.decode(isGzip ? gzip.decode(bytes) : bytes);
  }
}
