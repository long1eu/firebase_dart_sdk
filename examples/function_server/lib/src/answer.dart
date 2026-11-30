import 'dart:convert';
import 'dart:io' show HttpHeaders;
import 'dart:typed_data' show Uint8List;

/// A status and a whole body, and the few headers a function may choose. A header has a parameter or
/// it cannot be sent: there is no way to name one. What cannot be sent safely throws an
/// [ArgumentError] here, where the server answers it with 500, and never while it is written.
///
/// The server adds `cache-control: no-store`, `pragma: no-cache`, `x-content-type-options: nosniff`,
/// `x-build` and the length to every answer.
final class Answer {
  /// [contentType] is required with a [body]. An HTML page must have a [contentSecurityPolicy], and
  /// a 303 is made by [Redirects] only.
  Answer(
    this.status, {
    String body = '',
    this.contentType,
    this.retryAfter,
    this.allow,
    this.contentSecurityPolicy,
    this.referrerPolicy,
  }) : _body = body,
       _location = null {
    // ignore: avoid_positional_boolean_parameters
    void require(bool ok, String what) {
      if (!ok) {
        throw ArgumentError(what); // never the value
      }
    }

    require(
      status >= 200 && status <= 599 && (status < 300 || status > 399),
      'status',
    );
    require(
      body.isEmpty ? contentType == null : contentType != null,
      'contentType: with a body, and only then',
    );
    require(body.isEmpty || (status != 204 && status != 205), 'body');
    final int? seconds = _seconds(retryAfter);
    require(
      seconds == null || (seconds >= 1 && seconds <= 86400),
      'retryAfter',
    );
    require(status != 303, 'status: Redirects makes a 303');
    final bool page =
        contentType != null &&
        !_notHtml.hasMatch(contentType!.toLowerCase().trim());
    require(!page || contentSecurityPolicy != null, 'contentSecurityPolicy');
    _page = page;
    for (final String? value in <String?>[
      contentType,
      allow,
      contentSecurityPolicy,
      referrerPolicy,
    ]) {
      require(value == null || _value.hasMatch(value), 'a header');
    }
  }

  /// [json], encoded.
  Answer.json(int status, Object? json, {Duration? retryAfter, String? allow})
    : this(
        status,
        body: jsonEncode(json),
        contentType: 'application/json; charset=utf-8',
        retryAfter: retryAfter,
        allow: allow,
      );

  /// An HTML page. It is never framed, and sends no referrer unless [referrerPolicy] says otherwise.
  Answer.page(
    int status,
    String html, {
    required String contentSecurityPolicy,
    String referrerPolicy = 'no-referrer',
    Duration? retryAfter,
    String? allow,
  }) : this(
         status,
         body: html,
         contentType: 'text/html; charset=utf-8',
         contentSecurityPolicy: contentSecurityPolicy,
         referrerPolicy: referrerPolicy,
         retryAfter: retryAfter,
         allow: allow,
       );

  /// [empty] with a body, which every client may ignore.
  Answer._filled(Answer empty)
    : status = empty.status == 204 || empty.status == 205 ? 200 : empty.status,
      contentType = 'application/json; charset=utf-8',
      retryAfter = empty.retryAfter,
      allow = empty.allow,
      contentSecurityPolicy = empty.contentSecurityPolicy,
      referrerPolicy = empty.referrerPolicy,
      _location = empty._location,
      _body = '{}' {
    _page = false;
  }

  Answer._seeOther(Uri this._location)
    : status = 303,
      contentType = null,
      retryAfter = null,
      allow = null,
      contentSecurityPolicy = null,
      referrerPolicy = 'no-referrer',
      _body = '' {
    _page = false;
  }

  // One line of printable ASCII. Everything else could end the header, or the server.
  static final RegExp _value = RegExp(
    r'^[\x21-\x7e](?:[\x20-\x7e]{0,8190}[\x21-\x7e])?$',
  );

  static int? _seconds(Duration? d) =>
      d == null ? null : (d.inMilliseconds / 1000).ceil();

  // What no browser shows as a page. SVG and XML run scripts too.
  static final RegExp _notHtml = RegExp(
    r'^(application/json|text/plain|application/octet-stream)\s*(;|$)',
  );

  /// The status.
  final int status;

  /// The type of the body.
  final String? contentType;

  /// `Retry-After`, in seconds, rounded up.
  final Duration? retryAfter;

  /// `Allow`, of a 405.
  final String? allow;

  /// `Content-Security-Policy`.
  final String? contentSecurityPolicy;

  /// `Referrer-Policy`.
  final String? referrerPolicy;

  /// `Location`, of a 303.
  Uri? get location => _location;

  final Uri? _location;

  /// The whole body.
  String get body => _body;

  final String _body;
  late final bool _page;
}

/// [answer], never empty: `dart:io` writes the head of an empty answer only when it closes, which for a
/// request with an unread body is after the linger, with the reset right behind it.
Answer filled(Answer answer) =>
    answer._body.isEmpty ? Answer._filled(answer) : answer;

/// Where a function may send a browser: fixed when the function starts, never by a request.
final class Redirects {
  /// To these [origins] (`https://host` or `https://host:port`), and with [loopback] to
  /// `http://127.0.0.1` and `http://[::1]` on the port of the address.
  Redirects({required Set<String> origins, required bool loopback})
    : _origins = Set<String>.unmodifiable(origins),
      _loopback = loopback {
    for (final String origin in origins) {
      final Uri? uri = Uri.tryParse(origin);
      if (uri == null || !uri.isScheme('https') || _originOf(uri) != origin) {
        throw ArgumentError('origins: an https origin, as a browser writes it');
      }
    }
  }

  final Set<String> _origins;
  final bool _loopback;

  static String? _originOf(Uri uri) => uri.host.isEmpty
      ? null
      : '${uri.scheme}://${uri.host.contains(':') ? '[${uri.host}]' : uri.host}'
            '${uri.hasPort ? ':${uri.port}' : ''}';

  /// 303 to [location], without a referrer, or null when that is not one of the origins, has a user, or is
  /// longer than a header may be. Throws never: [location] may come from a request.
  Answer? seeOther(Uri location) {
    final bool known =
        location.isScheme('https') && _origins.contains(_originOf(location)) ||
        _loopback &&
            location.isScheme('http') &&
            location.hasPort &&
            (location.host == '127.0.0.1' || location.host == '::1');
    final String text = '$location';
    return known && location.userInfo.isEmpty && Answer._value.hasMatch(text)
        ? Answer._seeOther(location)
        : null;
  }
}

/// The body of [answer], or null when it has more than [cap] bytes.
Uint8List? bodyOf(Answer answer, int cap) {
  if (answer._body.length > cap) {
    return null; // not even encoded
  }
  final Uint8List bytes = utf8.encode(answer._body);
  return bytes.length > cap ? null : bytes;
}

/// Writes the headers of [answer] to [headers]. Every value was checked when it was made.
void writeHeaders(Answer answer, HttpHeaders headers) {
  final Map<String, String?> all = <String, String?>{
    'content-type': answer.contentType,
    'cache-control': 'no-store',
    'pragma': 'no-cache',
    'x-content-type-options': 'nosniff',
    'x-frame-options': answer._page ? 'DENY' : null,
    'retry-after': Answer._seconds(answer.retryAfter)?.toString(),
    'allow': answer.allow,
    'content-security-policy': answer.contentSecurityPolicy,
    'referrer-policy': answer.referrerPolicy,
    'location': answer.location?.toString(),
  };
  for (final MapEntry<String, String?>(:String key, :String? value)
      in all.entries) {
    if (value != null) {
      headers.set(key, value);
    }
  }
}
