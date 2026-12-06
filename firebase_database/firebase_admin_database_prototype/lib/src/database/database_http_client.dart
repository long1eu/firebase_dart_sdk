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

/// The domains Realtime Database serves from: `<ns>.firebaseio.com` and
/// `<ns>.<region>.firebasedatabase.app` (and the servers both redirect to).
final _databaseHost = RegExp(
  r'^[a-z0-9-]+(\.[a-z0-9-]+)*\.(firebaseio\.com|firebasedatabase\.app)$',
);

/// Control characters, space and backslash: never part of a URL this module
/// sends a request to.
final _unsafeUrlChars = RegExp(r'[\x00-\x20\x7f\\]');

/// `host:port` of an emulator: a name, an IPv4 address or a bracketed IPv6
/// address, then a port.
final _emulatorHostPort = RegExp(
  r'^([A-Za-z0-9]([A-Za-z0-9.-]*[A-Za-z0-9])?|\[[0-9A-Fa-f:.]+\]):([0-9]{1,5})$',
);

/// Parses [url], refusing text with control characters, spaces or a
/// backslash (which URL parsers do not agree on).
Uri? _parseUrl(String url) =>
    _unsafeUrlChars.hasMatch(url) ? null : Uri.tryParse(url);

/// Whether [uri] is a production Realtime Database URL: the only kind of URL
/// the authenticated client (and so the access token) is used for.
///
/// `https` only, no user info, the default port, and a host made of plain
/// labels (lower-case letters, digits, `-`; [Uri] lower-cases ASCII and
/// percent-encodes the rest, so `%` never matches) that ends in
/// `.firebaseio.com` or `.firebasedatabase.app`. A trailing dot, an IP
/// address and the bare domains do not match.
///
/// The one rule for both the database URL and every redirect.
@internal
bool isRealtimeDatabaseUri(Uri uri) =>
    uri.isScheme('https') &&
    uri.hasAuthority &&
    uri.userInfo.isEmpty &&
    uri.port == 443 &&
    _databaseHost.hasMatch(uri.host);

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

  /// Resolves a database URL.
  ///
  /// `https://<ns>.firebaseio.com` and `https://<ns>.<region>.firebasedatabase.app`
  /// are production URLs; `http://host:port?ns=<ns>` is an explicit emulator
  /// URL. A non-null [emulatorHost] (`FIREBASE_DATABASE_EMULATOR_HOST`) sends
  /// every request to that emulator, with the namespace taken from the URL.
  ///
  /// Stricter than Node, which accepts any host: a production URL must pass
  /// [isRealtimeDatabaseUri], because the authenticated client sends the
  /// access token to it. Anything else is `invalid-argument`, before any
  /// request.
  factory DatabaseTarget.resolve(String? url, {String? emulatorHost}) {
    if (url == null || url.isEmpty) {
      throw FirebaseDatabaseException(
        DatabaseErrorCode.invalidArgument,
        "Can't determine Firebase Database URL.",
      );
    }
    final uri = _parseUrl(url);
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
      final match = _emulatorHostPort.firstMatch(emulatorHost);
      final port = match == null ? null : int.parse(match[3]!);
      if (port == null || port < 1 || port > 65535) {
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
    if (!isRealtimeDatabaseUri(uri)) {
      throw FirebaseDatabaseException(
        DatabaseErrorCode.invalidArgument,
        'Invalid Firebase Database URL: "$url". It must be '
        'https://<namespace>.firebaseio.com or '
        'https://<namespace>.<region>.firebasedatabase.app, with no user '
        'info and no port (the access token is sent to it).',
      );
    }
    return DatabaseTarget._(
      origin: Uri(scheme: 'https', host: uri.host),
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
    this.requestTimeout = const Duration(seconds: 60),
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

  /// How long a request may make no progress (no response headers, then no
  /// body bytes) before it is aborted.
  final Duration requestTimeout;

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
    final abort = Completer<void>();
    try {
      final response = await _sendFollowingRedirects(
        method,
        uri,
        body: body,
        headers: headers,
        abortTrigger: abort.future,
      ).timeout(requestTimeout);
      final bytes = await ByteStream(
        response.stream.timeout(requestTimeout),
      ).toBytes();
      return (
        status: response.statusCode,
        body: _decodeBody(bytes),
        etag: response.headers['etag'],
      );
    } on TimeoutException {
      abort.complete();
      throw FirebaseDatabaseException(
        DatabaseErrorCode.unavailable,
        'The request made no progress for ${requestTimeout.inSeconds} s and '
        'was aborted.',
      );
    }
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
      if (hops == _maxRedirects) {
        throw FirebaseDatabaseException(
          DatabaseErrorCode.unavailable,
          'Too many redirects for ${uri.origin}${uri.path}.',
        );
      }
      final next = _resolveRedirect(current, location);
      if (next == null || !_isTrustedRedirect(next)) {
        throw FirebaseDatabaseException(
          DatabaseErrorCode.unavailable,
          'Refusing to follow a redirect to ${jsonEncode(location)}.',
        );
      }
      current = next;
    }
  }

  /// [location] resolved against [current], or `null` when it is malformed.
  Uri? _resolveRedirect(Uri current, String location) {
    final reference = _parseUrl(location);
    if (reference == null) return null;
    try {
      return current.resolveUri(reference);
    } on FormatException {
      return null;
    }
  }

  /// A redirect is followed only to a Realtime Database host
  /// ([isRealtimeDatabaseUri], the rule the database URL passed) or, for an
  /// emulator, to the same scheme, host and port: the authenticated client
  /// adds the access token to every request, so following one elsewhere
  /// would leak it.
  bool _isTrustedRedirect(Uri next) {
    if (!target.isEmulator) return isRealtimeDatabaseUri(next);
    final origin = target.origin;
    return next.scheme == origin.scheme &&
        next.hasAuthority &&
        next.userInfo.isEmpty &&
        next.host == origin.host &&
        next.port == origin.port;
  }

  /// The body as text, inflating it when it is still gzip (a pooled HTTP/2
  /// client passes gzip bytes through; see Remote Config's `_decodeBody`).
  String _decodeBody(List<int> bytes) {
    final isGzip = bytes.length >= 2 && bytes[0] == 0x1f && bytes[1] == 0x8b;
    try {
      return utf8.decode(isGzip ? gzip.decode(bytes) : bytes);
    } on FormatException {
      throw FirebaseDatabaseException(
        DatabaseErrorCode.unknownError,
        'The server sent a body that is not valid '
        '${isGzip ? 'gzip or ' : ''}UTF-8.',
      );
    }
  }
}
