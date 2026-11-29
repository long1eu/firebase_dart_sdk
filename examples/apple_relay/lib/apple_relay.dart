/// The reference relay of Sign in with Apple for `AppleWebFlow` of `package:secure_flow`.
///
/// Apple posts its answer (`form_post`) only to an `https` URL on a registered domain. This relay
/// receives it there and answers with a page whose form, submitted at once by a script (or by a
/// button), posts the same fields to the app's one-shot listener at `http://127.0.0.1:<port>/<path>`.
/// The port and the path come from the `state`, which `AppleWebFlow` makes as
/// `<port>.<path>.<secret>`.
///
/// Its rules (the README of `secure_flow` lists them for anyone who writes their own relay):
///
/// 1. Only `POST <path>` with `application/x-www-form-urlencoded` and at most 64 KiB of body
///    (`response_mode=form_post`), or `GET <path>` (`response_mode=fragment`, a sign-in without
///    scopes), which gets the static page [fragmentPageHtml], whose script forwards the fragment.
/// 2. `state` must match `^(\d{4,5})\.([A-Za-z0-9_-]{43})\.([A-Za-z0-9_-]{43})$`, the port from
///    1024 to 65535.
/// 3. The target is always `http://127.0.0.1:<port>/<path>`: nothing of the request but the checked
///    state chooses it, so there is no open redirect.
/// 4. The page forwards exactly `state` (the secret only), `id_token`, `code`, `user` and `error`,
///    each escaped for an HTML attribute. CSP with hashes, `no-store`, `no-referrer`, no framing.
/// 5. Nothing is stored and nothing is logged: no body, no field, no token.
/// 6. An `id_token` is checked before anything is forwarded (on by default): its RS256 signature
///    against Apple's keys, `iss`, `aud` (the Services ID) and `exp` (60 seconds of skew). An answer
///    with only `error` is forwarded without a token.
///
/// Host it on an origin of its own: the app's listener takes forms from this origin.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:shelf/shelf.dart';

/// Where Apple publishes the keys of its ID tokens.
final Uri appleKeysUrl = Uri.parse('https://appleid.apple.com/auth/keys');

/// The issuer of Apple's ID tokens.
const String appleIssuer = 'https://appleid.apple.com';

/// The largest body the relay reads: 64 KiB.
const int maxBodyBytes = 64 * 1024;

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

/// Apple's keys, fetched with [client] and kept as long as their `Cache-Control` says (one hour
/// without one, at most a day). An unknown `kid` fetches them again, at most once a minute.
final class AppleKeys {
  /// Keys fetched from [url] with [client].
  AppleKeys(this._client, {Uri? url, DateTime Function()? now})
    : _url = url ?? appleKeysUrl,
      _now = now ?? DateTime.now;

  final http.Client _client;
  final Uri _url;
  final DateTime Function() _now;
  Map<String, _RsaKey> _keys = <String, _RsaKey>{};
  DateTime? _expires;
  DateTime? _fetched;
  Future<void>? _fetching;

  // The key kid, or null when Apple has none by that id.
  Future<_RsaKey?> _keyFor(String kid) async {
    final DateTime now = _now();
    final DateTime? expires = _expires;
    if (expires == null || !now.isBefore(expires)) {
      await _refresh();
    } else if (!_keys.containsKey(kid)) {
      final DateTime? fetched = _fetched;
      if (fetched == null ||
          now.difference(fetched) >= const Duration(minutes: 1)) {
        await _refresh();
      }
    }
    return _keys[kid];
  }

  Future<void> _refresh() => _fetching ??= _fetch().whenComplete(() {
    _fetching = null;
  });

  Future<void> _fetch() async {
    _fetched = _now();
    final http.Response response = await _client
        .get(_url)
        .timeout(const Duration(seconds: 10));
    if (response.statusCode != 200) {
      throw StateError('Apple\'s keys: HTTP ${response.statusCode}');
    }
    final Object? body = jsonDecode(response.body);
    final Object? list = body is Map<String, Object?> ? body['keys'] : null;
    if (list is! List<Object?>) {
      throw const FormatException('Apple\'s keys: no "keys" list');
    }
    final Map<String, _RsaKey> keys = <String, _RsaKey>{};
    for (final Object? key in list) {
      if (key is Map<String, Object?> &&
          key['kty'] == 'RSA' &&
          (key['alg'] == null || key['alg'] == 'RS256') &&
          key['kid'] is String &&
          key['n'] is String &&
          key['e'] is String) {
        keys[key['kid']! as String] = _RsaKey(
          _unsigned(_b64(key['n']! as String)),
          _unsigned(_b64(key['e']! as String)),
        );
      }
    }
    _keys = keys;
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
      seconds: seconds.clamp(0, const Duration(days: 1).inSeconds),
    );
  }
}

/// The handler of the relay. [keys] are Apple's keys (made with [client], or a new
/// `http.Client`, when null); [now] is the clock of the `exp` check.
Handler relayHandler(
  RelayConfig config, {
  AppleKeys? keys,
  http.Client? client,
  DateTime Function()? now,
}) {
  final AppleKeys appleKeys = keys ?? AppleKeys(client ?? http.Client());
  final DateTime Function() clock = now ?? DateTime.now;
  return (Request request) async {
    if (request.url.path != config.path.substring(1)) {
      return _problem(404, 'Not found.');
    }
    if (request.method == 'GET' || request.method == 'HEAD') {
      return _fragmentPage();
    }
    if (request.method != 'POST') {
      return _problem(405, 'Only Apple\'s answer is received here.');
    }
    if (request.mimeType != 'application/x-www-form-urlencoded') {
      return _problem(400, 'Not a form.');
    }
    final Uint8List? body = await _readBody(request);
    if (body == null) {
      return _problem(413, 'Too large.');
    }
    final Map<String, String> form;
    try {
      form = Uri.splitQueryString(utf8.decode(body));
    } on FormatException {
      return _problem(400, 'Not a form.');
    } on ArgumentError {
      return _problem(400, 'Not a form.');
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
        valid = await _verify(idToken, config, appleKeys, clock());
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
  };
}

/// Whether [jwt] is an RS256 token signed by one of Apple's keys, issued by Apple for the Services
/// ID, and not expired at [now] (with the configured skew).
Future<bool> _verify(
  String jwt,
  RelayConfig config,
  AppleKeys keys,
  DateTime now,
) async {
  final List<String> parts = jwt.split('.');
  if (parts.length != 3) {
    return false;
  }
  final Map<String, Object?>? header = _json(parts[0]);
  final Map<String, Object?>? claims = _json(parts[1]);
  final List<int>? signature = _tryB64(parts[2]);
  if (header == null || claims == null || signature == null) {
    return false;
  }
  final Object? kid = header['kid'];
  if (header['alg'] != 'RS256' || kid is! String) {
    return false;
  }
  if (claims['iss'] != appleIssuer || claims['aud'] != config.servicesId) {
    return false;
  }
  final Object? exp = claims['exp'];
  if (exp is! num ||
      !exp.isFinite ||
      exp * 1000 <=
          now.millisecondsSinceEpoch - config.clockSkew.inMilliseconds) {
    return false;
  }
  final _RsaKey? key = await keys._keyFor(kid);
  return key != null &&
      key.verifyRs256(ascii.encode('${parts[0]}.${parts[1]}'), signature);
}

/// The page that hands the answer to the app's listener.
Response _forward({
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
  return Response.ok(
    html,
    headers: <String, String>{
      ..._securityHeaders,
      'content-type': 'text/html; charset=utf-8',
      'content-security-policy':
          "default-src 'none'; script-src '${_hash(_script)}'; style-src '${_hash(_style)}'; "
          "form-action http://127.0.0.1:$port; base-uri 'none'; frame-ancestors 'none'",
    },
  );
}

/// The page of `response_mode=fragment` (a sign-in without scopes): Apple redirects the browser to
/// the return URL with the answer in the fragment, which never reaches this server. The page is the
/// same for every request and holds nothing of it; its script reads the fragment, removes it from
/// the address bar and the history entry (`history.replaceState`), checks the state against
/// [stateFormat], and posts the same fields as the `form_post` page to
/// `http://127.0.0.1:<port>/<path>`. The token cannot be checked here: the app checks its issuer,
/// audience, expiry and nonce, and Firebase its signature.
Response _fragmentPage() => Response.ok(
  fragmentPageHtml,
  headers: <String, String>{
    ..._securityHeaders,
    'content-type': 'text/html; charset=utf-8',
    'content-security-policy':
        "$fragmentPageContentSecurityPolicy; frame-ancestors 'none'",
  },
);

/// The content security policy of the fragment page, as its `<meta>` carries it (a `<meta>` cannot
/// carry `frame-ancestors`, which the relay adds to its header).
final String fragmentPageContentSecurityPolicy =
    "default-src 'none'; script-src '${_hash(fragmentScript)}'; style-src '${_hash(_style)}'; "
    "form-action http://127.0.0.1:*; base-uri 'none'";

/// The fragment page, byte for byte what `static/apple/index.html` holds (a test keeps them equal):
/// the relay serves it on a GET of its path, and a static host can serve the file instead.
final String fragmentPageHtml =
    '<!doctype html><html lang="en"><head><meta charset="utf-8">'
    '<meta http-equiv="Content-Security-Policy" content="$fragmentPageContentSecurityPolicy">'
    '<meta name="referrer" content="no-referrer">'
    '<meta name="viewport" content="width=device-width, initial-scale=1">'
    '<meta name="color-scheme" content="light dark">'
    '<title>Return to the app</title><style>$_style</style></head><body>'
    '<p id="m">Signed in with Apple. If the app does not continue by itself, press the button.</p>'
    '<script>$fragmentScript</script></body></html>\n';

/// The script of the fragment page. Public for tests.
const String fragmentScript =
    '(function(){var d=document,h=location.hash.slice(1);'
    "history.replaceState(null,'',location.pathname);"
    'var p=new URLSearchParams(h),'
    "s=/^([0-9]{4,5})\\.([A-Za-z0-9_-]{43})\\.([A-Za-z0-9_-]{43})\$/.exec(p.get('state')||''),"
    "m=d.getElementById('m');"
    "if(!s||+s[1]<1024||+s[1]>65535||(p.get('id_token')===null&&p.get('error')===null)){"
    "m.textContent='This is not an answer of a sign-in in progress. Return to the app and try again.';return;}"
    "var f=d.createElement('form');f.method='post';f.action='http://127.0.0.1:'+s[1]+'/'+s[2];"
    "function a(n,v){var i=d.createElement('input');i.type='hidden';i.name=n;i.value=v;f.appendChild(i);}"
    "a('state',s[3]);['id_token','code','user','error'].forEach(function(n){var v=p.get(n);if(v!==null)a(n,v);});"
    "var b=d.createElement('button');b.type='submit';b.textContent='Return to the app';f.appendChild(b);"
    'd.body.appendChild(f);f.submit();})();';

/// The script that submits the form at once.
const String _script = 'document.forms[0].submit();';

const String _style =
    ':root{color-scheme:light dark}'
    'body{font:16px/1.5 system-ui,sans-serif;max-width:32em;margin:15vh auto;padding:0 16px}';

const Map<String, String> _securityHeaders = <String, String>{
  'cache-control': 'no-store',
  'referrer-policy': 'no-referrer',
  'x-content-type-options': 'nosniff',
  'x-frame-options': 'DENY',
};

/// A page with [text], which never echoes the request.
Response _problem(int status, String text) => Response(
  status,
  body:
      '<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Sign in with Apple</title>'
      '</head><body><p>${escapeAttribute(text)}</p></body></html>',
  headers: <String, String>{
    ..._securityHeaders,
    'content-type': 'text/html; charset=utf-8',
    'content-security-policy':
        "default-src 'none'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'",
  },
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

/// The body of [request], or null when it is larger than [maxBodyBytes].
Future<Uint8List?> _readBody(Request request) async {
  final int? length = request.contentLength;
  if (length != null && length > maxBodyBytes) {
    return null;
  }
  final BytesBuilder bytes = BytesBuilder(copy: false);
  await for (final List<int> chunk in request.read()) {
    bytes.add(chunk);
    if (bytes.length > maxBodyBytes) {
      return null;
    }
  }
  return bytes.takeBytes();
}

Map<String, Object?>? _json(String part) {
  final List<int>? bytes = _tryB64(part);
  if (bytes == null) {
    return null;
  }
  try {
    final Object? value = jsonDecode(utf8.decode(bytes));
    return value is Map<String, Object?> ? value : null;
  } on FormatException {
    return null;
  }
}

List<int>? _tryB64(String part) {
  try {
    return _b64(part);
  } on FormatException {
    return null;
  }
}

List<int> _b64(String value) => base64Url.decode(base64Url.normalize(value));

BigInt _unsigned(List<int> bytes) {
  BigInt value = BigInt.zero;
  for (final int byte in bytes) {
    value = (value << 8) | BigInt.from(byte);
  }
  return value;
}

/// The ASN.1 DigestInfo prefix of a SHA-256 hash (RFC 8017, section 9.2).
const List<int> _sha256DigestInfo = <int>[
  0x30, 0x31, 0x30, 0x0d, 0x06, 0x09, 0x60, 0x86, 0x48, 0x01, 0x65, 0x03, //
  0x04, 0x02, 0x01, 0x05, 0x00, 0x04, 0x20,
];

/// An RSA public key of Apple's JWKS.
final class _RsaKey {
  _RsaKey(this.modulus, this.exponent);

  final BigInt modulus;
  final BigInt exponent;

  /// RSASSA-PKCS1-v1_5 with SHA-256: s^e mod n compared byte for byte with the expected encoding.
  bool verifyRs256(List<int> data, List<int> signature) {
    if (modulus <= BigInt.one || exponent <= BigInt.one) {
      return false;
    }
    final int length = (modulus.bitLength + 7) ~/ 8;
    if (signature.length != length) {
      return false;
    }
    final BigInt s = _unsigned(signature);
    if (s >= modulus) {
      return false;
    }
    final List<int> digest = sha256.convert(data).bytes;
    final int padding = length - _sha256DigestInfo.length - digest.length - 3;
    if (padding < 8) {
      return false;
    }
    final Uint8List expected = Uint8List(length)
      ..[1] = 0x01
      ..fillRange(2, 2 + padding, 0xff)
      ..setRange(
        3 + padding,
        3 + padding + _sha256DigestInfo.length,
        _sha256DigestInfo,
      )
      ..setRange(length - digest.length, length, digest);
    BigInt m = s.modPow(exponent, modulus);
    final Uint8List actual = Uint8List(length);
    final BigInt mask = BigInt.from(0xff);
    for (int i = length - 1; i >= 0; i--) {
      actual[i] = (m & mask).toInt();
      m = m >> 8;
    }
    int difference = 0;
    for (int i = 0; i < length; i++) {
      difference |= actual[i] ^ expected[i];
    }
    return difference == 0;
  }
}
