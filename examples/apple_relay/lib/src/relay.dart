// What the relay decides: a function of a request to a page. No server is in it, no I/O but the fetch of Apple's keys
// (which has its 10 seconds), and nothing of a request stays.

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:secure_flow/crypto.dart';

/// Where Apple publishes the keys of its ID tokens.
final Uri appleKeysUrl = Uri.parse('https://appleid.apple.com/auth/keys');

/// The issuer of Apple's ID tokens.
const String appleIssuer = 'https://appleid.apple.com';

/// The largest body the relay reads: 64 KiB.
const int maxBodyBytes = 64 * 1024;

/// The largest answer of Apple's keys endpoint that is read: 64 KiB.
const int maxKeysBytes = 64 * 1024;

/// The shortest time Apple's keys are kept, whatever `Cache-Control` says (`max-age=0`): the keys
/// are never fetched for every request.
const Duration minKeysAge = Duration(minutes: 5);

/// The format of the `state` that `AppleWebFlow` makes.
final RegExp stateFormat = RegExp(
  r'^([0-9]{4,5})\.([A-Za-z0-9_-]{43})\.([A-Za-z0-9_-]{43})$',
);

/// The fields the relay forwards, besides `state`.
const List<String> forwardedFields = <String>[
  'id_token',
  'code',
  'user',
  'error',
];

/// The relay's settings.
final class RelayConfig {
  /// A relay for [servicesId] that receives Apple's answer on [path] (`/apple` by default).
  ///
  /// [verifyTokens] is true by default; false forwards ID tokens without checking them, for
  /// debugging only.
  RelayConfig({
    required this.servicesId,
    this.path = '/apple',
    this.verifyTokens = true,
    this.clockSkew = const Duration(seconds: 60),
  }) {
    if (servicesId.isEmpty) {
      throw ArgumentError.value(servicesId, 'servicesId', 'must not be empty');
    }
    if (!path.startsWith('/')) {
      throw ArgumentError.value(path, 'path', 'must start with /');
    }
  }

  /// The settings from the environment of the process: `APPLE_SERVICES_ID` (required),
  /// `APPLE_RELAY_PATH` (`/apple` by default) and `APPLE_RELAY_VERIFY_TOKENS` (`false` turns the
  /// token check off: for debugging only).
  factory RelayConfig.fromEnvironment(Map<String, String> environment) {
    final String? servicesId = environment['APPLE_SERVICES_ID'];
    if (servicesId == null || servicesId.trim().isEmpty) {
      throw StateError('Set APPLE_SERVICES_ID to the Services ID.');
    }
    final String path = environment['APPLE_RELAY_PATH']?.trim() ?? '';
    return RelayConfig(
      servicesId: servicesId.trim(),
      path: path.isEmpty ? '/apple' : path,
      verifyTokens:
          environment['APPLE_RELAY_VERIFY_TOKENS']?.trim().toLowerCase() !=
          'false',
    );
  }

  /// The Services ID: the `aud` of the ID tokens.
  final String servicesId;

  /// The path of the return URL.
  final String path;

  /// Whether ID tokens are checked before they are forwarded.
  final bool verifyTokens;

  /// How far in the past `exp` may be.
  final Duration clockSkew;
}

/// Apple's keys, fetched with `client` and kept as long as their `Cache-Control` says (one hour
/// without one, at least [minKeysAge], at most a day; an answer over [maxKeysBytes] is a failed
/// fetch). An unknown `kid` fetches them again, at most once a minute. After a
/// failed fetch, requests fail at once (502) for [retryAfterFailure] instead of fetching again.
final class AppleKeys {
  /// Keys fetched from [url] with `client`.
  AppleKeys(
    this._client, {
    Uri? url,
    DateTime Function()? now,
    this.retryAfterFailure = const Duration(seconds: 10),
  }) : _url = url ?? appleKeysUrl,
       _now = now ?? DateTime.now;

  /// How long after a failed fetch the keys are not fetched again.
  final Duration retryAfterFailure;

  final http.Client _client;
  final Uri _url;
  final DateTime Function() _now;
  List<Map<String, Object?>> _keys = const <Map<String, Object?>>[];
  DateTime? _expires;
  DateTime? _fetched;
  DateTime? _failed;
  Future<void>? _fetching;

  // Apple's keys, fetched first when there are none or they are too old.
  Future<List<Map<String, Object?>>> _current() async {
    final DateTime now = _now();
    final DateTime? expires = _expires;
    if (expires == null || !now.isBefore(expires)) {
      final DateTime? failed = _failed;
      if (failed != null && now.difference(failed) < retryAfterFailure) {
        throw StateError('Apple\'s keys failed to load a moment ago.');
      }
      await _refresh();
    }
    return _keys;
  }

  // Apple's keys fetched again for a kid that [_current] did not have, or null when they were
  // fetched less than a minute ago.
  Future<List<Map<String, Object?>>?> _refetched() async {
    final DateTime? fetched = _fetched;
    if (fetched != null &&
        _now().difference(fetched) < const Duration(minutes: 1)) {
      return null;
    }
    await _refresh();
    return _keys;
  }

  Future<void> _refresh() => _fetching ??= _fetch()
      .then<void>(
        (_) => _failed = null,
        onError: (Object error, StackTrace stackTrace) {
          _failed = _now();
          Error.throwWithStackTrace(error, stackTrace);
        },
      )
      .whenComplete(() {
        _fetching = null;
      });

  Future<void> _fetch() async {
    _fetched = _now();
    final (http.StreamedResponse response, Uint8List bytes) = await () async {
      final http.StreamedResponse response = await _client.send(
        http.Request('GET', _url),
      );
      // Apple's set is a few KiB: an answer larger than maxKeysBytes is not read to its end.
      final BytesBuilder bytes = BytesBuilder(copy: false);
      await for (final List<int> chunk in response.stream) {
        bytes.add(chunk);
        if (bytes.length > maxKeysBytes) {
          throw StateError('Apple\'s keys: more than $maxKeysBytes bytes');
        }
      }
      return (response, bytes.takeBytes());
    }().timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw StateError('Apple\'s keys: HTTP ${response.statusCode}');
    }
    final Object? body = jsonDecode(utf8.decode(bytes));
    final Object? list = body is Map<String, Object?> ? body['keys'] : null;
    if (list is! List<Object?>) {
      throw const FormatException('Apple\'s keys: no "keys" list');
    }
    // Kept as Apple sent them: verifyRs256Jwt judges the key it uses.
    _keys = list.whereType<Map<String, Object?>>().toList();
    _expires = _fetched!.add(_maxAge(response.headers['cache-control']));
  }

  static Duration _maxAge(String? cacheControl) {
    final Match? match = RegExp(
      r'max-age=(\d+)',
    ).firstMatch(cacheControl ?? '');
    final int? seconds = match == null ? null : int.tryParse(match[1]!);
    if (seconds == null) {
      return const Duration(hours: 1);
    }
    return Duration(
      seconds: seconds.clamp(
        minKeysAge.inSeconds,
        const Duration(days: 1).inSeconds,
      ),
    );
  }
}

/// A page of the relay: its status, its HTML and the two headers that differ between pages. Whoever sends it also
/// sends [constantHeaders], and no other header of its own that a browser acts on.
final class RelayPage {
  const RelayPage._(
    this.status, {
    required this.html,
    required this.contentSecurityPolicy,
    required this.referrerPolicy,
  });

  /// The headers of every page.
  static const Map<String, String> constantHeaders = <String, String>{
    'content-type': 'text/html; charset=utf-8',
    'cache-control': 'no-store',
    'x-content-type-options': 'nosniff',
    'x-frame-options': 'DENY',
  };

  /// The status.
  final int status;

  /// The whole page.
  final String html;

  /// `Content-Security-Policy`.
  final String contentSecurityPolicy;

  /// `Referrer-Policy`.
  final String referrerPolicy;
}

/// The page of a refusal that has nothing more to say than its [status], the server's own too: 408 and 413 for a body,
/// 504 and 500 for what became of a request.
RelayPage relayProblem(int status) => _problem(status, switch (status) {
  400 => 'Not a form.',
  404 => 'Not found.',
  405 => 'Only Apple\'s answer is received here.',
  408 => 'Too slow.',
  413 => 'Too large.',
  504 => 'This took too long. Start again in the app.',
  _ => 'Something went wrong. Start again in the app.',
});

/// The refusal of a request by its head, or null when its body is to be read. [path] starts with `/`. [headers] have
/// names in lower case. The query is not looked at.
RelayPage? refuseHead(
  RelayConfig config, {
  required String method,
  required String path,
  required Map<String, List<String>> headers,
}) {
  if (path != config.path) {
    return relayProblem(404);
  }
  if (method != 'POST') {
    return relayProblem(405);
  }
  final List<String> types = headers['content-type'] ?? const <String>[];
  if (types.length != 1 || !_formType.hasMatch(types.single)) {
    return relayProblem(400);
  }
  final List<String> lengths = headers['content-length'] ?? const <String>[];
  if (lengths.any((String l) => (int.tryParse(l) ?? 0) > maxBodyBytes)) {
    return relayProblem(413);
  }
  return null;
}

final RegExp _formType = RegExp(
  r'^[ \t]*application/x-www-form-urlencoded[ \t]*(;[^\r\n]*)?$',
  caseSensitive: false,
);

/// The page that answers a whole request: what [refuseHead] says, or the answer to the form [body]. The [query] changes
/// nothing. [keys] are Apple's, [now] is the clock of the `exp` check.
Future<RelayPage> answerApple(
  RelayConfig config, {
  required AppleKeys keys,
  required DateTime Function() now,
  required String method,
  required String path,
  required Map<String, List<String>> headers,
  required String query,
  required Uint8List body,
}) async {
  final RelayPage? refusal = refuseHead(
    config,
    method: method,
    path: path,
    headers: headers,
  );
  if (refusal != null) {
    return refusal;
  }
  if (body.length > maxBodyBytes) {
    return relayProblem(413);
  }
  final Map<String, String> form;
  try {
    form = Uri.splitQueryString(utf8.decode(body));
  } on FormatException {
    return relayProblem(400);
  } on ArgumentError {
    return relayProblem(400);
  }
  final Match? state = stateFormat.firstMatch(form['state'] ?? '');
  final int port = state == null ? 0 : int.parse(state[1]!);
  if (state == null || port < 1024 || port > 65535) {
    return _problem(400, 'This is not an answer of a sign-in in progress.');
  }
  final String? idToken = form['id_token'];
  if (idToken == null && form['error'] == null) {
    return _problem(400, 'The answer carries neither a token nor an error.');
  }
  if (idToken != null && config.verifyTokens) {
    final bool valid;
    try {
      valid = await _verify(idToken, config, keys, now());
    } on Object {
      return _problem(502, 'Apple\'s keys could not be read. Try again.');
    }
    if (!valid) {
      return _problem(
        400,
        'The ID token is not a valid Apple token for this app.',
      );
    }
  }
  return _forward(
    port: port,
    path: state[2]!,
    fields: <String, String>{
      'state': state[3]!,
      for (final String name in forwardedFields)
        if (form[name] != null) name: form[name]!,
    },
  );
}

/// Whether [jwt] is an RS256 token signed by one of Apple's keys, issued by Apple for the Services
/// ID, and not expired at [now] (with the configured skew).
Future<bool> _verify(
  String jwt,
  RelayConfig config,
  AppleKeys keys,
  DateTime now,
) async {
  // Only to refuse early, before the keys are looked at (and, when they are too old, fetched).
  // Nothing is believed before the signature holds: the claims are checked again below.
  final Map<String, Object?>? claimed = unverifiedJwtClaims(jwt);
  if (claimed == null || !_claimsFit(claimed, config, now)) {
    return false;
  }
  Map<String, Object?> claims;
  try {
    claims = verifyRs256Jwt(jwt, await keys._current());
  } on Rs256JwtException catch (e) {
    if (e.failure != Rs256JwtFailure.unknownKey) {
      return false;
    }
    // Apple may have a new key.
    final List<Map<String, Object?>>? fresh = await keys._refetched();
    if (fresh == null) {
      return false;
    }
    try {
      claims = verifyRs256Jwt(jwt, fresh);
    } on Rs256JwtException {
      return false;
    }
  }
  return _claimsFit(claims, config, now);
}

/// Whether [claims] name Apple as the issuer and the Services ID as the audience, and are not
/// expired at [now] (with the configured skew).
bool _claimsFit(Map<String, Object?> claims, RelayConfig config, DateTime now) {
  if (claims['iss'] != appleIssuer || claims['aud'] != config.servicesId) {
    return false;
  }
  final Object? exp = claims['exp'];
  // In seconds, so that a forged huge exp cannot overflow.
  return exp is num &&
      exp.isFinite &&
      exp > now.millisecondsSinceEpoch ~/ 1000 - config.clockSkew.inSeconds;
}

/// The page that hands the answer to the app's listener.
RelayPage _forward({
  required int port,
  required String path,
  required Map<String, String> fields,
}) {
  final String inputs = fields.entries
      .map(
        (MapEntry<String, String> e) =>
            '<input type="hidden" name="${escapeAttribute(e.key)}" '
            'value="${escapeAttribute(e.value)}">',
      )
      .join();
  final String html =
      '<!doctype html><html lang="en"><head><meta charset="utf-8">'
      '<meta name="viewport" content="width=device-width, initial-scale=1">'
      '<meta name="color-scheme" content="light dark">'
      '<title>Return to the app</title><style>$_style</style></head><body>'
      '<form method="post" action="http://127.0.0.1:$port/$path">$inputs'
      '<p>Signed in with Apple. If the app does not continue by itself, press the button.</p>'
      '<button type="submit">Return to the app</button></form>'
      '<script>$_script</script></body></html>';
  return RelayPage._(
    200,
    html: html,
    // `origin`, measured in Chrome for this form (auto-submitted from the https page to
    // http://127.0.0.1, a top-level navigation): under no-referrer and the strict-* policies
    // Chrome treats https -> http loopback as a downgrade and sends `Origin: null` (and no
    // Referer), which the app's listener refuses, as it must; under `origin` it sends
    // `Origin: https://<relay>` and a Referer of that origin only; unsafe-url would add the full
    // URL to the Referer. The page's URL carries no token anyway.
    referrerPolicy: formPageReferrerPolicy,
    contentSecurityPolicy:
        "default-src 'none'; script-src '${_hash(_script)}'; style-src '${_hash(_style)}'; "
        "form-action http://127.0.0.1:$port; base-uri 'none'; frame-ancestors 'none'",
  );
}

/// The `Referrer-Policy` of the page that posts the form to the app: one that keeps the `Origin` of
/// the form (see [answerApple]). Error pages send `no-referrer`.
const String formPageReferrerPolicy = 'origin';

/// The script that submits the form at once.
const String _script = 'document.forms[0].submit();';

const String _style =
    ':root{color-scheme:light dark}'
    'body{font:16px/1.5 system-ui,sans-serif;max-width:32em;margin:15vh auto;padding:0 16px}';

/// A page with [text], which never echoes the request.
RelayPage _problem(int status, String text) => RelayPage._(
  status,
  html:
      '<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Sign in with Apple</title>'
      '</head><body><p>${escapeAttribute(text)}</p></body></html>',
  referrerPolicy: 'no-referrer',
  contentSecurityPolicy:
      "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
);

String _hash(String source) =>
    'sha256-${base64.encode(sha256.convert(utf8.encode(source)).bytes)}';

/// [value] escaped for a double-quoted HTML attribute: `&`, `"`, `'`, `<` and `>`.
String escapeAttribute(String value) => value
    .replaceAll('&', '&amp;')
    .replaceAll('"', '&quot;')
    .replaceAll("'", '&#39;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;');
