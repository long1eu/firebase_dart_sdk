// OpenID Connect discovery: the configuration document of an issuer, its checks, and its cache.

import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:secure_flow/src/discovery_http_stub.dart'
    if (dart.library.io) 'package:secure_flow/src/discovery_http_io.dart'
    as platform;
import 'package:secure_flow/src/errors.dart';

/// The largest discovery document read: 64 KiB. A larger body fails with
/// [OidcDiscoveryFailureReason.document].
const int maxDiscoveryDocumentBytes = 64 * 1024;

/// The response of an [OidcHttpGet].
final class OidcHttpResponse {
  /// A response with [statusCode], [headers] (names in any case; they are lowercased here) and
  /// [body].
  OidcHttpResponse({
    required this.statusCode,
    required Map<String, String> headers,
    required this.body,
  }) : headers = UnmodifiableMapView<String, String>(<String, String>{
         for (final MapEntry<String, String> header in headers.entries)
           header.key.toLowerCase(): header.value,
       });

  /// The HTTP status.
  final int statusCode;

  /// The response headers, names lowercased; a repeated header is joined with `, `.
  final Map<String, String> headers;

  /// The body, as a single-subscription stream that is listened to once and does not replay. At most
  /// [maxDiscoveryDocumentBytes] of it are read; the subscription is cancelled after that.
  final Stream<List<int>> body;
}

/// The HTTP layer of [OidcDiscovery]: one GET of [url] with [headers], without following
/// redirects. [abort] completes when the fetch is over (done, failed, timed out or cancelled):
/// close the connection then. The default uses `dart:io`'s `HttpClient`; on the web there is no
/// default, pass one.
typedef OidcHttpGet =
    Future<OidcHttpResponse> Function(
      Uri url,
      Map<String, String> headers,
      Future<void> abort,
    );

/// Why [OidcDiscovery.fetch] failed.
enum OidcDiscoveryFailureReason {
  /// The request failed: no connection, TLS, a reset, a body that broke off (an [Exception] of the
  /// HTTP layer; an [Error], such as the [UnsupportedError] of the web without an `httpGet`, is
  /// rethrown as it is).
  network,

  /// No answer within [OidcDiscovery.timeout].
  timeout,

  /// The answer had another status than 200 (or 304 to a conditional request), a redirect
  /// included: redirects are not followed.
  status,

  /// The body is not a JSON object, is larger than [maxDiscoveryDocumentBytes], or lacks an
  /// `authorization_endpoint` or a `token_endpoint`.
  document,

  /// The `issuer` of the document is not exactly the requested issuer.
  issuerMismatch,

  /// An endpoint of the document is not an `https` URL.
  insecureEndpoint,
}

/// The discovery document of an issuer could not be fetched or used. Never a stale copy: when a
/// cached document needs revalidation and that fails, this is thrown.
///
/// The message names the issuer (a public URL) and never contains the body.
final class OidcDiscoveryException implements Exception {
  /// A failure for [reason], described by [message]; [statusCode] when an answer came.
  const OidcDiscoveryException(this.reason, this.message, {this.statusCode});

  /// What went wrong.
  final OidcDiscoveryFailureReason reason;

  /// What happened, for a person.
  final String message;

  /// The HTTP status of the answer, or null when none came.
  final int? statusCode;

  @override
  String toString() => 'OidcDiscoveryException(${reason.name}): $message';
}

/// The checked discovery document of an OpenID Connect issuer.
final class OidcConfiguration {
  OidcConfiguration._(
    this.issuer,
    this.authorizationEndpoint,
    this.tokenEndpoint,
    this.json,
  );

  /// Checks [json] as the discovery document of [issuer], as [OidcDiscovery.fetch] does: [issuer]
  /// must be an `https` URL with a host and no user info, query or fragment (otherwise an
  /// [ArgumentError] is thrown); the `issuer` of [json] must be exactly `issuer.toString()`, and
  /// `authorization_endpoint` and `token_endpoint` must be `https` URLs with a host and no
  /// fragment (otherwise an [OidcDiscoveryException] is thrown).
  factory OidcConfiguration.fromJson(
    Map<String, Object?> json, {
    required Uri issuer,
  }) {
    checkIssuer(issuer);
    final String expected = issuer.toString();
    final Object? claimed = json['issuer'];
    if (claimed is! String || claimed != expected) {
      throw OidcDiscoveryException(
        OidcDiscoveryFailureReason.issuerMismatch,
        'The discovery document of $expected names another issuer.',
      );
    }
    Uri endpoint(String name) {
      final Object? value = json[name];
      if (value is! String || value.isEmpty) {
        throw OidcDiscoveryException(
          OidcDiscoveryFailureReason.document,
          'The discovery document of $expected has no $name.',
        );
      }
      final Uri? url = Uri.tryParse(value);
      if (url == null || !_isHttpsUrl(url) || url.hasFragment) {
        throw OidcDiscoveryException(
          OidcDiscoveryFailureReason.insecureEndpoint,
          'The $name of the discovery document of $expected is not an https URL.',
        );
      }
      return url;
    }

    return OidcConfiguration._(
      issuer,
      endpoint('authorization_endpoint'),
      endpoint('token_endpoint'),
      Map<String, Object?>.unmodifiable(json),
    );
  }

  /// The issuer, as requested and as the document names it.
  final Uri issuer;

  /// `authorization_endpoint`: where the browser is sent. An `https` URL.
  final Uri authorizationEndpoint;

  /// `token_endpoint`: where the code is exchanged. An `https` URL.
  final Uri tokenEndpoint;

  /// The whole document (`jwks_uri`, `userinfo_endpoint`, `code_challenge_methods_supported`,
  /// ...). Only [authorizationEndpoint] and [tokenEndpoint] were checked: check any other URL you
  /// use from it.
  final Map<String, Object?> json;

  @override
  String toString() => 'OidcConfiguration($issuer)';
}

/// Throws an [ArgumentError] unless [issuer] is an `https` URL with a host and without user info,
/// query or fragment, as OpenID Connect Discovery requires.
void checkIssuer(Uri issuer) {
  if (!_isHttpsUrl(issuer) ||
      issuer.hasQuery ||
      issuer.hasFragment ||
      issuer.userInfo.isNotEmpty) {
    throw ArgumentError.value(
      issuer,
      'issuer',
      'must be an https URL without user info, query or fragment',
    );
  }
}

bool _isHttpsUrl(Uri url) =>
    url.isScheme('https') && url.hasAuthority && url.host.isNotEmpty;

/// A cached discovery document: its text as it came, the headers that decide its freshness and
/// its validators, and when it came.
final class OidcCacheEntry {
  /// An entry for [issuer].
  OidcCacheEntry({
    required this.issuer,
    required this.document,
    required this.receivedAt,
    required Map<String, String> headers,
  }) : headers = Map<String, String>.unmodifiable(<String, String>{
         for (final String name in cacheHeaderNames)
           if (headers[name] case final String value) name: value,
       });

  /// The headers kept: `cache-control`, `expires`, `date`, `age`, `etag` and `last-modified`.
  static const List<String> cacheHeaderNames = <String>[
    'cache-control',
    'expires',
    'date',
    'age',
    'etag',
    'last-modified',
  ];

  /// The issuer, the key of the entry.
  final Uri issuer;

  /// The body of the document as it came. It is checked again every time it is used.
  final String document;

  /// When the document (or its last revalidation) came, by the local clock.
  final DateTime receivedAt;

  /// The headers of [cacheHeaderNames] that came with it, names lowercased.
  final Map<String, String> headers;

  /// The entry as JSON, for a store.
  Map<String, Object?> toJson() => <String, Object?>{
    'issuer': issuer.toString(),
    'document': document,
    'receivedAt': receivedAt.toUtc().millisecondsSinceEpoch,
    'headers': headers,
  };

  /// The entry of [json] (made by [toJson]), or null when it is not one.
  static OidcCacheEntry? fromJson(Object? json) {
    if (json is! Map<String, Object?>) {
      return null;
    }
    final Object? issuer = json['issuer'];
    final Object? document = json['document'];
    final Object? receivedAt = json['receivedAt'];
    final Object? headers = json['headers'];
    if (issuer is! String ||
        document is! String ||
        receivedAt is! int ||
        headers is! Map<String, Object?>) {
      return null;
    }
    final Uri? issuerUrl = Uri.tryParse(issuer);
    if (issuerUrl == null) {
      return null;
    }
    final Map<String, String> values = <String, String>{};
    for (final MapEntry<String, Object?> header in headers.entries) {
      final Object? value = header.value;
      if (value is! String) {
        return null;
      }
      values[header.key] = value;
    }
    return OidcCacheEntry(
      issuer: issuerUrl,
      document: document,
      receivedAt: DateTime.fromMillisecondsSinceEpoch(receivedAt, isUtc: true),
      headers: values,
    );
  }
}

/// Where [OidcDiscovery] keeps documents, keyed by issuer (`issuer.toString()`).
///
/// A store is trusted with the endpoints: whoever can write it chooses where the browser goes and
/// where the code is exchanged, as long as the `issuer` of the document still matches and the
/// endpoints are `https`. Keep a persistent store where only this user can write.
abstract interface class OidcConfigurationCache {
  /// The entry of [issuer], or null.
  FutureOr<OidcCacheEntry?> read(Uri issuer);

  /// Stores [entry] under its issuer, replacing the one there.
  FutureOr<void> write(OidcCacheEntry entry);

  /// Removes the entry of [issuer], if any.
  FutureOr<void> remove(Uri issuer);
}

/// An [OidcConfigurationCache] in memory, for the life of the object.
final class MemoryOidcConfigurationCache implements OidcConfigurationCache {
  /// An empty cache.
  MemoryOidcConfigurationCache();

  final Map<String, OidcCacheEntry> _entries = <String, OidcCacheEntry>{};

  @override
  OidcCacheEntry? read(Uri issuer) => _entries[issuer.toString()];

  @override
  void write(OidcCacheEntry entry) => _entries[entry.issuer.toString()] = entry;

  @override
  void remove(Uri issuer) => _entries.remove(issuer.toString());
}

/// Fetches and caches the discovery documents of OpenID Connect issuers
/// (`<issuer>/.well-known/openid-configuration`).
///
/// * The issuer must be an `https` URL (see [checkIssuer]). The document's `issuer` must equal it
///   exactly (a trailing `/` counts), and its
///   `authorization_endpoint` and `token_endpoint` must be `https` URLs.
/// * One GET, redirects not followed, at most [maxDiscoveryDocumentBytes] of body, within
///   [timeout].
/// * A fresh cached document is used without a request. Freshness: `Cache-Control: max-age`, or
///   else `Expires` minus `Date`, minus `Age`; none of them, `no-cache`, or a value that does not
///   parse means stale. A stale one is revalidated with one conditional GET (`If-None-Match`,
///   `If-Modified-Since`, from its `ETag` and `Last-Modified`): a 304 renews it, a 200 replaces it
///   (and is checked again). When that fails, [fetch] throws; it never returns the stale copy.
///   `no-store` is not stored (and removes the entry). A cached document is checked again every
///   time it is used; one that fails the checks is dropped and fetched anew.
/// * An [Exception] of the cache's `write` and `remove` (a file that cannot be written) is
///   ignored: the document was checked, only the caching is lost. An [Error] is a bug of the cache
///   and fails the call.
final class OidcDiscovery {
  /// Discovery with [cache] ([MemoryOidcConfigurationCache] by default), [httpGet] (`dart:io` by
  /// default; none on the web) and [timeout]. [now] is the clock of the freshness (for tests).
  OidcDiscovery({
    OidcConfigurationCache? cache,
    OidcHttpGet? httpGet,
    this.timeout = defaultTimeout,
    DateTime Function()? now,
  }) : cache = cache ?? MemoryOidcConfigurationCache(),
       _httpGet = httpGet ?? platform.defaultHttpGet,
       _now = now ?? DateTime.now {
    if (timeout <= Duration.zero) {
      throw ArgumentError.value(timeout, 'timeout', 'must be positive');
    }
  }

  /// The discovery an `OAuthFlow.discovery` uses when it is given none: one per program, with a
  /// memory cache.
  static final OidcDiscovery standard = OidcDiscovery();

  /// How long a fetch may take when no timeout is given: 30 seconds.
  static const Duration defaultTimeout = Duration(seconds: 30);

  /// Where documents are kept.
  final OidcConfigurationCache cache;

  /// How long a [fetch] may take, revalidation included.
  final Duration timeout;

  final OidcHttpGet _httpGet;
  final DateTime Function() _now;

  /// The address of the discovery document of [issuer]: its trailing `/` removed, then
  /// `/.well-known/openid-configuration`.
  static Uri documentUrl(Uri issuer) {
    final String base = issuer.toString().replaceFirst(RegExp(r'/+$'), '');
    return Uri.parse('$base/.well-known/openid-configuration');
  }

  /// The checked configuration of [issuer], from the cache while it is fresh, otherwise from the
  /// network (see the class documentation).
  ///
  /// Throws an [ArgumentError] for an [issuer] that [checkIssuer] refuses, an
  /// [OidcDiscoveryException] when the document cannot be fetched or used (also when no answer
  /// came within [timeout]), and a [SecureFlowCancelled] when [cancel] completes first.
  Future<OidcConfiguration> fetch(Uri issuer, {Future<void>? cancel}) {
    checkIssuer(issuer);
    final Completer<void> abort = Completer<void>();
    final Completer<OidcConfiguration> result = Completer<OidcConfiguration>();
    void fail(Object error, StackTrace stackTrace) {
      if (!result.isCompleted) {
        result.completeError(error, stackTrace);
      }
    }

    final Timer timer = Timer(
      timeout,
      () => fail(
        OidcDiscoveryException(
          OidcDiscoveryFailureReason.timeout,
          'The discovery document of $issuer did not come within '
          '${timeout.inSeconds >= 1 ? '${timeout.inSeconds} seconds' : '${timeout.inMilliseconds} milliseconds'}.',
        ),
        StackTrace.current,
      ),
    );
    if (cancel != null) {
      void cancelled([Object? _]) =>
          fail(const SecureFlowCancelled(), StackTrace.current);
      unawaited(cancel.then<void>(cancelled, onError: cancelled));
    }
    _fetch(issuer, abort.future).then<void>((OidcConfiguration value) {
      if (!result.isCompleted) {
        result.complete(value);
      }
    }, onError: fail);
    return result.future.whenComplete(() {
      timer.cancel();
      if (!abort.isCompleted) {
        abort.complete();
      }
    });
  }

  Future<OidcConfiguration> _fetch(Uri issuer, Future<void> abort) async {
    OidcCacheEntry? cached = await cache.read(issuer);
    if (cached != null && cached.issuer.toString() != issuer.toString()) {
      cached = null;
    }
    if (cached != null) {
      final OidcConfiguration? configuration = _tryParse(
        cached.document,
        issuer,
      );
      if (configuration == null) {
        // Not a usable document of this issuer (the store was changed): fetch it anew.
        await _ignoreErrors(() => cache.remove(issuer));
        cached = null;
      } else if (isFresh(cached.headers, cached.receivedAt, _now())) {
        return configuration;
      }
    }

    final Map<String, String> request = <String, String>{
      'accept': 'application/json',
    };
    if (cached != null) {
      if (cached.headers['etag'] case final String etag) {
        request['if-none-match'] = etag;
      }
      if (cached.headers['last-modified'] case final String lastModified) {
        request['if-modified-since'] = lastModified;
      }
    }
    final bool conditional = request.length > 1;

    final OidcHttpResponse response;
    try {
      response = await _httpGet(documentUrl(issuer), request, abort);
    } on Exception catch (e) {
      throw OidcDiscoveryException(
        OidcDiscoveryFailureReason.network,
        'Could not fetch the discovery document of $issuer (${e.runtimeType}).',
      );
    }
    final DateTime receivedAt = _now();

    if (response.statusCode == 304 && conditional && cached != null) {
      await _discard(response.body);
      final Map<String, String> headers = <String, String>{
        ...cached.headers,
        for (final String name in <String>[
          'cache-control',
          'expires',
          'etag',
          'last-modified',
        ])
          if (response.headers[name] case final String value) name: value,
      };
      // The age and the date are those of this answer, not of the first one.
      headers.remove('date');
      headers.remove('age');
      if (response.headers['date'] case final String date) {
        headers['date'] = date;
      }
      if (response.headers['age'] case final String age) {
        headers['age'] = age;
      }
      final OidcConfiguration configuration = _parse(cached.document, issuer);
      await _store(issuer, cached.document, headers, receivedAt);
      return configuration;
    }
    if (response.statusCode != 200) {
      await _discard(response.body);
      throw OidcDiscoveryException(
        OidcDiscoveryFailureReason.status,
        'The discovery document of $issuer came with HTTP ${response.statusCode}.',
        statusCode: response.statusCode,
      );
    }
    final String body = await _readBody(response, issuer);
    final OidcConfiguration configuration = _parse(body, issuer);
    await _store(issuer, body, response.headers, receivedAt);
    return configuration;
  }

  Future<void> _store(
    Uri issuer,
    String document,
    Map<String, String> headers,
    DateTime receivedAt,
  ) async {
    if (cacheDirectives(headers['cache-control']).containsKey('no-store')) {
      await _ignoreErrors(() => cache.remove(issuer));
      return;
    }
    await _ignoreErrors(
      () => cache.write(
        OidcCacheEntry(
          issuer: issuer,
          document: document,
          receivedAt: receivedAt,
          headers: headers,
        ),
      ),
    );
  }

  /// Runs a cache [write] and ignores an [Exception] (a file that cannot be written): only the
  /// caching is lost. An [Error] is a bug of the cache and is thrown.
  static Future<void> _ignoreErrors(FutureOr<void> Function() write) async {
    try {
      await write();
    } on Exception {
      // Only the caching is lost.
    }
  }

  static Future<void> _discard(Stream<List<int>> body) async {
    try {
      await body.listen(null).cancel();
    } on Object {
      // The body is not used.
    }
  }

  static Future<String> _readBody(OidcHttpResponse response, Uri issuer) async {
    OidcDiscoveryException tooLarge() => OidcDiscoveryException(
      OidcDiscoveryFailureReason.document,
      'The discovery document of $issuer is larger than '
      '${maxDiscoveryDocumentBytes ~/ 1024} KiB.',
      statusCode: response.statusCode,
    );
    final int? declared = int.tryParse(
      response.headers['content-length'] ?? '',
    );
    if (declared != null && declared > maxDiscoveryDocumentBytes) {
      await _discard(response.body);
      throw tooLarge();
    }
    final BytesBuilder bytes = BytesBuilder(copy: false);
    final Completer<void> done = Completer<void>();
    late final StreamSubscription<List<int>> subscription;
    subscription = response.body.listen(
      (List<int> chunk) {
        if (bytes.length + chunk.length > maxDiscoveryDocumentBytes) {
          unawaited(subscription.cancel().then<void>((_) {}, onError: (_) {}));
          if (!done.isCompleted) {
            done.completeError(tooLarge());
          }
          return;
        }
        bytes.add(chunk);
      },
      onError: (Object e) {
        unawaited(subscription.cancel().then<void>((_) {}, onError: (_) {}));
        if (!done.isCompleted) {
          done.completeError(
            OidcDiscoveryException(
              OidcDiscoveryFailureReason.network,
              'The discovery document of $issuer broke off (${e.runtimeType}).',
              statusCode: response.statusCode,
            ),
          );
        }
      },
      onDone: () {
        if (!done.isCompleted) {
          done.complete();
        }
      },
      cancelOnError: true,
    );
    await done.future;
    try {
      return utf8.decode(bytes.takeBytes());
    } on FormatException {
      throw OidcDiscoveryException(
        OidcDiscoveryFailureReason.document,
        'The discovery document of $issuer is not UTF-8.',
        statusCode: response.statusCode,
      );
    }
  }

  static OidcConfiguration _parse(String document, Uri issuer) {
    final Object? json;
    try {
      json = jsonDecode(document);
    } on FormatException {
      throw OidcDiscoveryException(
        OidcDiscoveryFailureReason.document,
        'The discovery document of $issuer is not JSON.',
      );
    }
    if (json is! Map<String, Object?>) {
      throw OidcDiscoveryException(
        OidcDiscoveryFailureReason.document,
        'The discovery document of $issuer is not a JSON object.',
      );
    }
    return OidcConfiguration.fromJson(json, issuer: issuer);
  }

  static OidcConfiguration? _tryParse(String document, Uri issuer) {
    try {
      return _parse(document, issuer);
    } on OidcDiscoveryException {
      return null;
    }
  }
}

/// The directives of a `Cache-Control` value, names lowercased, values unquoted (null without
/// one).
Map<String, String?> cacheDirectives(String? value) {
  final Map<String, String?> directives = <String, String?>{};
  if (value == null) {
    return directives;
  }
  for (final String part in value.split(',')) {
    final String directive = part.trim();
    if (directive.isEmpty) {
      continue;
    }
    final int equals = directive.indexOf('=');
    if (equals < 0) {
      directives[directive.toLowerCase()] = null;
    } else {
      String argument = directive.substring(equals + 1).trim();
      if (argument.length >= 2 &&
          argument.startsWith('"') &&
          argument.endsWith('"')) {
        argument = argument.substring(1, argument.length - 1);
      }
      directives[directive.substring(0, equals).trim().toLowerCase()] =
          argument;
    }
  }
  return directives;
}

/// The largest freshness lifetime taken from a header, 2^31 seconds.
// RFC 9111, section 1.2.2.
const int _maxSeconds = 2147483648;

/// How long a response with [headers] (names lowercased) stays fresh after it came: `max-age`,
/// or else `Expires` minus `Date`, minus `Age`; zero with `no-cache`, without either, or with a
/// value that does not parse. Never negative.
Duration freshnessLifetime(Map<String, String> headers, DateTime receivedAt) {
  final Map<String, String?> directives = cacheDirectives(
    headers['cache-control'],
  );
  if (directives.containsKey('no-cache') ||
      directives.containsKey('no-store')) {
    return Duration.zero;
  }
  final int lifetimeSeconds;
  if (directives.containsKey('max-age')) {
    final int? maxAge = _deltaSeconds(directives['max-age']);
    if (maxAge == null) {
      return Duration.zero;
    }
    lifetimeSeconds = maxAge;
  } else if (headers['expires'] case final String expiresValue) {
    final DateTime? expires = parseHttpDate(expiresValue);
    if (expires == null) {
      return Duration.zero;
    }
    final DateTime date =
        parseHttpDate(headers['date'] ?? '') ?? receivedAt.toUtc();
    final int seconds = expires.difference(date).inSeconds;
    lifetimeSeconds = seconds > _maxSeconds ? _maxSeconds : seconds;
  } else {
    return Duration.zero;
  }
  final int age = _deltaSeconds(headers['age']) ?? 0;
  final int remaining = lifetimeSeconds - age;
  return remaining <= 0 ? Duration.zero : Duration(seconds: remaining);
}

/// Whether a response with [headers] that came at [receivedAt] is still fresh at [now].
bool isFresh(Map<String, String> headers, DateTime receivedAt, DateTime now) {
  final Duration lifetime = freshnessLifetime(headers, receivedAt);
  return lifetime > Duration.zero &&
      !now.isBefore(receivedAt) &&
      now.isBefore(receivedAt.add(lifetime));
}

/// A delta-seconds value (digits only), capped at 2^31; null when it is not one.
int? _deltaSeconds(String? value) {
  if (value == null || value.isEmpty || !RegExp(r'^[0-9]+$').hasMatch(value)) {
    return null;
  }
  if (value.length > 10) {
    return _maxSeconds;
  }
  final int seconds = int.parse(value);
  return seconds > _maxSeconds ? _maxSeconds : seconds;
}

const List<String> _months = <String>[
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];

/// An IMF-fixdate (`Sun, 06 Nov 1994 08:49:37 GMT`) in UTC, or null for
/// anything else (the obsolete formats too).
DateTime? parseHttpDate(String value) {
  final RegExpMatch? match = RegExp(
    r'^(?:Mon|Tue|Wed|Thu|Fri|Sat|Sun), ([0-9]{2}) '
    r'(Jan|Feb|Mar|Apr|May|Jun|Jul|Aug|Sep|Oct|Nov|Dec) ([0-9]{4}) '
    r'([0-9]{2}):([0-9]{2}):([0-9]{2}) GMT$',
  ).firstMatch(value.trim());
  if (match == null) {
    return null;
  }
  final int day = int.parse(match[1]!);
  final int month = _months.indexOf(match[2]!) + 1;
  final int year = int.parse(match[3]!);
  final int hour = int.parse(match[4]!);
  final int minute = int.parse(match[5]!);
  final int second = int.parse(match[6]!);
  if (day < 1 || day > 31 || hour > 23 || minute > 59 || second > 60) {
    return null;
  }
  final DateTime date = DateTime.utc(year, month, day, hour, minute, second);
  return date.day == day ? date : null;
}
