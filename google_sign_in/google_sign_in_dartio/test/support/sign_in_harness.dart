// What the sign-in tests share: an in-memory store, the plugin registered with a presenter that
// records the authorization URL, and the browser's requests to the loopback listener on a real
// socket. Nothing here leaves the machine.
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:google_sign_in_dartio/google_sign_in_dartio.dart';
import 'package:google_sign_in_platform_interface/google_sign_in_platform_interface.dart';
import 'package:http/http.dart' as http;

const String clientId = 'client.apps.googleusercontent.com';

/// The key of [field] in the store: `DataStorage___<clientId>__<field>`.
String key(String field) => 'DataStorage___${clientId}__$field';

class MapStore extends Store {
  final Map<String, String> values = <String, String>{};

  /// Called before every write (a set or a remove); a test makes it throw to end a save in the
  /// middle.
  void Function()? beforeWrite;

  @override
  void set(String key, String value) {
    beforeWrite?.call();
    values[key] = value;
  }

  @override
  void remove(String key) {
    beforeWrite?.call();
    values.remove(key);
  }

  @override
  String? get(String key) => values[key];

  @override
  void clearAll() => values.clear();
}

/// What the browser got back from the loopback listener.
class BrowserAnswer {
  BrowserAnswer(this.status, this.body, this.contentType, this.noSniff);

  final int status;
  final String body;
  final String? contentType;

  /// The value of the `X-Content-Type-Options` header.
  final String? noSniff;
}

/// The browser's request to the package's loopback listener.
Future<BrowserAnswer> browserGet(Uri uri) async {
  final HttpClient client = HttpClient();
  try {
    final HttpClientRequest request = await client.getUrl(uri);
    final HttpClientResponse response = await request.close();
    final String body = await utf8.decodeStream(response);
    return BrowserAnswer(
      response.statusCode,
      body,
      response.headers.value('content-type'),
      response.headers.value('x-content-type-options'),
    );
  } finally {
    client.close(force: true);
  }
}

/// An unsigned token in the shape of a JWT with [claims]. The package does not verify the
/// signature of a token the browser hands over, so any signature segment will do.
String jwt(Map<String, Object?> claims) {
  String segment(Object value) =>
      base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
  return '${segment(<String, String>{'alg': 'RS256', 'typ': 'JWT'})}.${segment(claims)}.c2ln';
}

/// The claims of a Google ID token for [subject] that answers the sign-in of [authUri].
Map<String, Object?> idTokenClaims(Uri authUri, {String subject = 'sub-A'}) {
  final int now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
  return <String, Object?>{
    'iss': 'https://accounts.google.com',
    'aud': clientId,
    'azp': clientId,
    'sub': subject,
    'iat': now,
    'exp': now + 3600,
    'nonce': authUri.queryParameters['nonce'],
  };
}

/// The plugin, registered with [store] and a presenter that records the authorization URLs
/// instead of opening a browser.
class SignInHarness {
  SignInHarness._(this.store);

  static Future<SignInHarness> register({
    MapStore? store,
    String? exchangeEndpoint,
    int? port,
    List<String> scopes = const <String>[],
  }) async {
    final SignInHarness harness = SignInHarness._(store ?? MapStore());
    await GoogleSignInDart.register(
      clientId: clientId,
      store: harness.store,
      exchangeEndpoint: exchangeEndpoint,
      port: port,
      presenter: harness._presented.add,
    );
    await harness.plugin.init(scopes: scopes);
    return harness;
  }

  final MapStore store;
  final StreamController<Uri> _presented = StreamController<Uri>();
  late final StreamIterator<Uri> _authUris = StreamIterator<Uri>(
    _presented.stream,
  );

  GoogleSignInPlatform get plugin => GoogleSignInPlatform.instance;

  /// The authorization URL of the next sign-in that opens the browser.
  Future<Uri> nextAuthUri() async {
    if (!await _authUris.moveNext().timeout(const Duration(seconds: 10))) {
      throw StateError('no sign-in opened the browser');
    }
    return _authUris.current;
  }

  /// The URL of the redirect back to the listener of [authUri] with [parameters].
  static Uri responseUri(Uri authUri, Map<String, String> parameters) {
    return Uri.parse(
      authUri.queryParameters['redirect_uri']!,
    ).replace(path: '/response', queryParameters: parameters);
  }

  /// The redirect of a sign-in without an exchange endpoint: the tokens of [subject], with an ID
  /// token that answers [authUri].
  static Uri tokenResponseUri(
    Uri authUri, {
    String subject = 'sub-A',
    String accessToken = 'AT_A',
    String? idToken,
    String scope = 'openid',
  }) {
    return responseUri(authUri, <String, String>{
      'state': authUri.queryParameters['state']!,
      'access_token': accessToken,
      'id_token': idToken ?? jwt(idTokenClaims(authUri, subject: subject)),
      'expires_in': '3600',
      'scope': scope,
    });
  }

  /// The redirect of a sign-in with an exchange endpoint.
  static Uri codeResponseUri(Uri authUri, {String code = 'code'}) {
    return responseUri(authUri, <String, String>{
      'state': authUri.queryParameters['state']!,
      'code': code,
    });
  }
}

/// A port nothing listens on, for a test that registers a fixed port.
Future<int> freePort() async {
  final ServerSocket socket = await ServerSocket.bind(
    InternetAddress.loopbackIPv4,
    0,
  );
  final int port = socket.port;
  await socket.close();
  return port;
}

/// The exchange endpoint of the tests. Only a fake client answers for it.
const String exchangeEndpoint = 'https://exchange.invalid/x';

bool isExchange(http.Request request) => request.url.host == 'exchange.invalid';

bool isUserinfo(http.Request request) =>
    request.url.host == 'openidconnect.googleapis.com';

/// Google's userinfo answer for the access token of [request]: `AT_A` is the token of user A
/// (`sub-A`, `a@example.com`), `AT_B` that of user B.
http.Response userinfoOf(http.Request request) {
  final String token = request.headers['Authorization']!.substring(
    'Bearer '.length,
  );
  final String user = token.substring('AT_'.length, 'AT_'.length + 1);
  return http.Response(
    jsonEncode(<String, String>{
      'sub': 'sub-$user',
      'email': '${user.toLowerCase()}@example.com',
      'name': 'User $user',
    }),
    200,
  );
}
