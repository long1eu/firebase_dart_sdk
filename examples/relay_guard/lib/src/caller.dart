import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:firebase_admin_sdk/app_check.dart';
import 'package:firebase_admin_sdk/auth.dart';
import 'package:firebase_admin_sdk/firebase_admin_sdk.dart';
import 'package:http/http.dart' as http;
import 'package:meta/meta.dart';

/// Who sent a request, as far as its tokens prove.
final class Caller {
  /// A caller with the app id of its App Check token and the uid of its ID token.
  const Caller({this.appId, this.uid});

  /// The Firebase app id from the App Check token, or null when the request had none.
  final String? appId;

  /// The uid from the Firebase ID token, or null when nobody was signed in.
  final String? uid;

  @override
  String toString() => 'Caller(appId: $appId, uid: $uid)';
}

/// Thrown by a [CallerVerifier] when a token is not valid. [reason] is for the log of the relay: never send it
/// back to the caller.
final class CallerRejected implements Exception {
  /// A refusal for [reason].
  const CallerRejected(this.reason);

  /// Why the token was refused.
  final String reason;

  @override
  String toString() => 'CallerRejected: $reason';
}

/// Checks the tokens of a request.
abstract interface class CallerVerifier {
  /// The Firebase app id of a valid App Check [token]. Throws [CallerRejected] when it is not valid.
  Future<String> appIdOf(String token);

  /// The uid of a valid Firebase ID [token]. Throws [CallerRejected] when it is not valid.
  Future<String> uidOf(String token);
}

/// A [CallerVerifier] on Google's `firebase_admin_sdk`: `verifyToken` of `AppCheck` and `verifyIdToken` of
/// `Auth`.
///
/// Checking tokens needs no credential: the keys are public. A `FirebaseApp` with only a `projectId` in its
/// `AppOptions` works. [projectNumber] makes the App Check check exact: the issuer must be that project number
/// and the audience must hold `projects/<projectNumber>` (`firebase_admin_sdk` checks only the project id).
/// With [checkRevoked] the ID token check also looks the user up, which needs a credential with access to
/// Firebase Auth.
///
/// Before `firebase_admin_sdk` sees a token, its shape is checked here: at most [maxTokenLength] characters,
/// three base64url segments, a header that is a JSON object with `alg` `RS256`, `typ` `JWT` and a `kid` that
/// is a non-empty string, and a payload that is a JSON object. `firebase_admin_sdk` 0.5.6 answers some of
/// these shapes (a payload that is a string, a `kid` that is a number) with a `TypeError`, which the guard
/// could not tell from a failure of its own: anyone could then make the relay answer 503 at will, before any
/// rate limit.
///
/// Each check is bounded by [timeout] (10 seconds): `firebase_admin_sdk` fetches the public keys without a
/// time limit, and a check that runs out of time is the relay's failure (503), not the caller's. The fetches
/// of the keys go through this class (see [retryAfterFailure]): one at a time per key set, however many
/// requests wait for it, and none for 30 seconds after one that failed.
final class AdminCallerVerifier implements CallerVerifier {
  /// A verifier for the project of [app].
  ///
  /// `firebase_admin_sdk` skips the signature of ID tokens whenever `FIREBASE_AUTH_EMULATOR_HOST` is set in
  /// the environment, which would let anyone choose the user of a request: with it set, this throws an
  /// [ArgumentError] unless [allowEmulator] is set (for tests against the Auth emulator). A [projectNumber]
  /// that is not a number throws too.
  AdminCallerVerifier(
    FirebaseApp app, {
    String? projectNumber,
    bool checkRevoked = false,
    Duration timeout = const Duration(seconds: 10),
    bool allowEmulator = false,
  }) : this._(
         app,
         projectNumber: projectNumber,
         checkRevoked: checkRevoked,
         timeout: timeout,
         allowEmulator: allowEmulator,
         environment: Platform.environment,
         clock: DateTime.now,
       );

  /// For the tests of this package: [environment] stands for `Platform.environment` and [clock] for
  /// `DateTime.now`. Not for a relay: an empty [environment] would switch the emulator check off.
  @visibleForTesting
  AdminCallerVerifier.forTesting(
    FirebaseApp app, {
    required Map<String, String> environment,
    String? projectNumber,
    bool checkRevoked = false,
    Duration timeout = const Duration(seconds: 10),
    bool allowEmulator = false,
    DateTime Function() clock = DateTime.now,
  }) : this._(
         app,
         projectNumber: projectNumber,
         checkRevoked: checkRevoked,
         timeout: timeout,
         allowEmulator: allowEmulator,
         environment: environment,
         clock: clock,
       );

  AdminCallerVerifier._(
    this.app, {
    required this.projectNumber,
    required this.checkRevoked,
    required this.timeout,
    required bool allowEmulator,
    required Map<String, String> environment,
    required DateTime Function() clock,
  }) : _emulator = environment[_emulatorVariable] != null,
       _keys = _KeyFetches(timeout, clock) {
    if (_emulator && !allowEmulator) {
      throw ArgumentError(
        '$_emulatorVariable is set: firebase_admin_sdk then accepts unsigned ID tokens; pass '
        'allowEmulator: true only in tests.',
      );
    }
    final String? number = projectNumber;
    if (number != null && !RegExp(r'^\d{1,30}$').hasMatch(number)) {
      throw ArgumentError.value(
        number,
        'projectNumber',
        'Not a project number',
      );
    }
  }

  /// The app whose project the tokens must belong to.
  final FirebaseApp app;

  /// The project number, when known.
  final String? projectNumber;

  /// Whether ID tokens of revoked sessions and disabled users are refused (one more request per check).
  final bool checkRevoked;

  /// How long one token check may take, the fetch of the keys included.
  final Duration timeout;

  /// The longest token that is looked at, in characters (which are bytes, in a token of the right shape).
  ///
  /// An App Check token is under 1 KiB. An ID token is 1 to 1.5 KiB for most users and grows with the custom
  /// claims (at most 1000 bytes, a third more once encoded), the linked providers and the length of the name
  /// and picture URL: 3 to 4 KiB at the far end. 8 KiB leaves room above that, is the limit many proxies put
  /// on one header line anyway, and keeps what an unauthenticated caller can make the relay decode small.
  static const int maxTokenLength = 8192;

  /// How long no fetch of a key set is tried after one that failed. Until then every token that needs those
  /// keys is the relay's failure (503) at once, so an outage at Google costs one request per 30 seconds instead
  /// of one per incoming request.
  static const Duration retryAfterFailure = Duration(seconds: 30);

  static const String _emulatorVariable = 'FIREBASE_AUTH_EMULATOR_HOST';

  /// Whether `firebase_admin_sdk` is in emulator mode, where ID tokens are unsigned.
  final bool _emulator;

  final _KeyFetches _keys;

  @override
  Future<String> appIdOf(String token) async {
    _checkShape(token, 'App Check', signed: true);
    final VerifyAppCheckTokenResponse response;
    try {
      response = await _withKeyFetches(
        () => app.appCheck().verifyToken(token),
      ).timeout(timeout);
    } on FirebaseAppCheckException catch (e) {
      // The token's own faults; anything else (keys that cannot be fetched, a timeout) is the relay's: 503.
      // `code` is prefixed with the service: `app-check/invalid-argument`.
      if (_appCheckVerdicts.contains(
        e.code.substring(e.code.indexOf('/') + 1),
      )) {
        throw CallerRejected('App Check: ${e.code}');
      }
      rethrow;
    }
    final String? number = projectNumber;
    if (number != null &&
        (response.token.iss != '$_appCheckIssuer$number' ||
            !response.token.aud.contains('projects/$number'))) {
      throw const CallerRejected('App Check: wrong project number');
    }
    return response.appId;
  }

  @override
  Future<String> uidOf(String token) async {
    // The Auth emulator's tokens have `alg` `none`, no `kid` and no signature.
    _checkShape(token, 'ID token', signed: !_emulator);
    try {
      return (await _withKeyFetches(
        () => app.auth().verifyIdToken(token, checkRevoked: checkRevoked),
      ).timeout(timeout)).uid;
    } on FirebaseAuthAdminException catch (e) {
      // Only verdicts about the token or the user are the caller's fault; anything else (keys, quota, the
      // permission of the relay's credential with checkRevoked) is the relay's, and becomes 503.
      if (_idTokenVerdicts.contains(e.errorCode)) {
        throw CallerRejected('ID token: ${e.code}');
      }
      rethrow;
    }
  }

  /// Runs [check] with the key fetches of `firebase_admin_sdk` routed through [_keys]. It fetches the keys
  /// with the top-level `http.get`, whose client `http.runWithClient` replaces for a zone.
  Future<T> _withKeyFetches<T>(Future<T> Function() check) {
    final Zone outer = Zone.current;
    return http.runWithClient(check, () => _KeyClient(_keys, outer));
  }

  /// Throws [CallerRejected] for a [token] that does not have the shape of a signed JWT of Firebase. Without
  /// [signed] (the Auth emulator) the algorithm, the key id and the signature are not looked at.
  ///
  /// Nothing here is a verdict that the token is good: that stays with `firebase_admin_sdk`. A `TypeError`
  /// it throws for a token that passes (a missing `exp` or an `aud` of the wrong type, both read only after
  /// the signature held) is not turned into a refusal: Google signed such a token, so it is not the caller's
  /// doing.
  static void _checkShape(String token, String kind, {required bool signed}) {
    if (token.length > maxTokenLength) {
      throw CallerRejected('$kind: longer than $maxTokenLength characters');
    }
    final List<String> parts = token.split('.');
    if (parts.length != 3 ||
        !_segment.hasMatch(parts[0]) ||
        !_segment.hasMatch(parts[1]) ||
        (signed
            ? !_segment.hasMatch(parts[2])
            : !_optionalSegment.hasMatch(parts[2]))) {
      throw CallerRejected('$kind: not three base64url segments');
    }
    final Map<String, Object?>? header = _jsonObject(parts[0]);
    if (header == null) {
      throw CallerRejected('$kind: the header is not a JSON object');
    }
    if (header['typ'] != 'JWT') {
      throw CallerRejected('$kind: the header is not of a JWT');
    }
    if (signed) {
      if (header['alg'] != 'RS256') {
        throw CallerRejected('$kind: the algorithm is not RS256');
      }
      final Object? kid = header['kid'];
      if (kid is! String || kid.isEmpty) {
        throw CallerRejected('$kind: no key id');
      }
    }
    if (_jsonObject(parts[1]) == null) {
      throw CallerRejected('$kind: the payload is not a JSON object');
    }
  }

  static final RegExp _segment = RegExp(r'^[A-Za-z0-9_-]+$');
  static final RegExp _optionalSegment = RegExp(r'^[A-Za-z0-9_-]*$');

  /// The JSON object in a base64url [segment], or null when it holds anything else.
  static Map<String, Object?>? _jsonObject(String segment) {
    try {
      final Object? value = jsonDecode(
        utf8.decode(base64Url.decode(base64Url.normalize(segment))),
      );
      return value is Map<String, Object?> ? value : null;
    } on FormatException {
      return null;
    }
  }

  static const String _appCheckIssuer =
      'https://firebaseappcheck.googleapis.com/';

  static final Set<String> _appCheckVerdicts = <String>{
    AppCheckErrorCode.invalidArgument.code,
    AppCheckErrorCode.appCheckTokenExpired.code,
  };

  static const Set<AuthClientErrorCode> _idTokenVerdicts =
      <AuthClientErrorCode>{
        AuthClientErrorCode.invalidArgument,
        AuthClientErrorCode.idTokenExpired,
        AuthClientErrorCode.idTokenRevoked,
        AuthClientErrorCode.userDisabled,
        AuthClientErrorCode.userNotFound,
      };
}

/// What a fetch of a key set answered.
final class _KeySet {
  const _KeySet(this.body, this.headers);

  final Uint8List body;
  final Map<String, String> headers;
}

/// The fetches of the public keys of one [AdminCallerVerifier]: one at a time per URL, shared by every check
/// that waits for it, and none for [AdminCallerVerifier.retryAfterFailure] after one that failed. Nothing is
/// kept after a fetch that worked: `firebase_admin_sdk` caches the keys itself.
final class _KeyFetches {
  _KeyFetches(this._timeout, this._clock);

  /// Where `firebase_admin_sdk` 0.5.6 gets the keys of ID tokens and of App Check tokens. A fetch of any other
  /// URL is left alone.
  static final Set<Uri> urls = <Uri>{
    Uri.parse(
      'https://www.googleapis.com/robot/v1/metadata/x509/securetoken@system.gserviceaccount.com',
    ),
    Uri.parse('https://firebaseappcheck.googleapis.com/v1/jwks'),
  };

  /// Either key set is a few KiB.
  static const int _maxBytes = 1024 * 1024;

  final Duration _timeout;
  final DateTime Function() _clock;
  final Map<Uri, Future<_KeySet>> _flights = <Uri, Future<_KeySet>>{};
  final Map<Uri, DateTime> _failedAt = <Uri, DateTime>{};

  /// The key set at [url], fetched with a client made in [zone] unless a fetch is already on its way.
  Future<_KeySet> fetch(Uri url, Zone zone) {
    final Future<_KeySet>? flight = _flights[url];
    if (flight != null) {
      return flight;
    }
    final DateTime? failedAt = _failedAt[url];
    if (failedAt != null) {
      final Duration since = _clock().difference(failedAt);
      // A clock that went backwards must not stretch the pause.
      if (!since.isNegative && since < AdminCallerVerifier.retryAfterFailure) {
        return Future<_KeySet>.error(
          http.ClientException(
            'The last fetch of the keys failed; not trying again yet',
            url,
          ),
        );
      }
    }
    return _flights[url] = _fetch(url, zone).whenComplete(() {
      _flights.remove(url);
    });
  }

  Future<_KeySet> _fetch(Uri url, Zone zone) async {
    final http.Client client = zone.run(http.Client.new);
    try {
      final _KeySet keys = await _read(client, url).timeout(_timeout);
      _failedAt.remove(url);
      return keys;
    } on Object {
      _failedAt[url] = _clock();
      rethrow;
    } finally {
      // Also what stops a fetch that ran out of time.
      client.close();
    }
  }

  static Future<_KeySet> _read(http.Client client, Uri url) async {
    final http.StreamedResponse response = await client.send(
      http.Request('GET', url),
    );
    if (response.statusCode != 200) {
      throw http.ClientException(
        'The fetch of the keys was answered ${response.statusCode}',
        url,
      );
    }
    final BytesBuilder body = BytesBuilder(copy: false);
    await for (final List<int> chunk in response.stream) {
      if (body.length + chunk.length > _maxBytes) {
        throw http.ClientException('The keys are over $_maxBytes bytes', url);
      }
      body.add(chunk);
    }
    return _KeySet(body.takeBytes(), response.headers);
  }
}

/// The client `firebase_admin_sdk` gets while a token is checked: a fetch of a key set goes through
/// [_KeyFetches], anything else to a client of the zone the check was started in.
final class _KeyClient extends http.BaseClient {
  _KeyClient(this._keys, this._zone);

  final _KeyFetches _keys;
  final Zone _zone;
  http.Client? _inner;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (request.method != 'GET' || !_KeyFetches.urls.contains(request.url)) {
      final http.Client inner = _inner ??= _zone.run<http.Client>(
        http.Client.new,
      );
      return inner.send(request);
    }
    final _KeySet keys = await _keys.fetch(request.url, _zone);
    return http.StreamedResponse(
      Stream<List<int>>.value(keys.body),
      200,
      contentLength: keys.body.length,
      request: request,
      headers: keys.headers,
    );
  }

  @override
  void close() {
    _inner?.close();
    _inner = null;
  }
}
