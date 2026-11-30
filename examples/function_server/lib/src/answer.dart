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
  /// a 303, and nothing else, a [location].
  Answer(
    this.status, {
    String body = '',
    this.contentType,
    this.retryAfter,
    this.allow,
    this.contentSecurityPolicy,
    this.referrerPolicy,
    this.location,
  }) : _body = body {
    // ignore: avoid_positional_boolean_parameters
    void require(bool ok, String what) {
      if (!ok) {
        throw ArgumentError(what); // never the value
      }
    }

    require(status >= 200 && status <= 599 && status != 304, 'status');
    require(
      body.isEmpty ? contentType == null : contentType != null,
      'contentType: with a body, and only then',
    );
    require(body.isEmpty || (status != 204 && status != 205), 'body');
    final int? seconds = retryAfter?.inSeconds;
    require(
      seconds == null || (seconds >= 1 && seconds <= 86400),
      'retryAfter',
    );
    require((location != null) == (status == 303), 'location: with a 303');
    final Uri? to = location;
    require(
      to == null ||
          to.userInfo.isEmpty &&
              to.host.isNotEmpty &&
              (to.isScheme('https') ||
                  to.isScheme('http') &&
                      (to.host == '127.0.0.1' || to.host == '::1')),
      'location: https, or http on the loopback address',
    );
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
      to?.toString(),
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

  /// 303: the browser gets [location], without a referrer.
  Answer.seeOther(Uri location)
    : this(303, location: location, referrerPolicy: 'no-referrer');

  // One line of printable ASCII. Everything else could end the header, or the server.
  static final RegExp _value = RegExp(r'^[\x20-\x7e]{1,8192}$(?![\r\n])');

  // What no browser shows as a page. SVG and XML run scripts too.
  static final RegExp _notHtml = RegExp(
    r'^(application/json|text/plain|application/octet-stream)\s*(;|$)',
  );

  /// The status.
  final int status;

  /// The type of the body.
  final String? contentType;

  /// `Retry-After`, in whole seconds.
  final Duration? retryAfter;

  /// `Allow`, of a 405.
  final String? allow;

  /// `Content-Security-Policy`.
  final String? contentSecurityPolicy;

  /// `Referrer-Policy`.
  final String? referrerPolicy;

  /// `Location`.
  final Uri? location;

  final String _body;
  late final bool _page;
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
    'retry-after': answer.retryAfter?.inSeconds.toString(),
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
