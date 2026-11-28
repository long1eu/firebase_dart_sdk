import 'dart:async';
import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:secure_flow/secure_flow.dart';

import 'provider_app_exception.dart';

// The method channel of the Apple presenter. Each provider of this package has its own channel
// (`secure_flow_flutter/<provider>`), so that a new one changes nothing here.
const MethodChannel _channel = MethodChannel('secure_flow_flutter/apple');

/// Native Sign in with Apple (`ASAuthorizationAppleIDProvider`) as a [ProviderAppPresenter] of
/// kind [SecurePresenterKind.providerApp], for an [OAuthFlow] whose provider is `apple.com`.
///
/// Make one with [create], which asks the native side once whether Sign in with Apple is available
/// (iOS 13 or later, macOS 10.15 or later). Then pass it to [SecureFlow.run] or register it in
/// [SecureEnvironment.registered]:
///
/// ```dart
/// final AppleSignInPresenter apple = await AppleSignInPresenter.create();
/// final OAuthResult result = await OAuthFlow.authorization(
///   providerId: 'apple.com',
///   authorizationUrl: (String _) => throw UnsupportedError('native only'),
///   state: state,
///   scopes: const <String>['email', 'name'],
///   rawNonce: rawNonce,
///   hashedNonce: hashedNonce, // hex SHA-256 of rawNonce
/// ).run(presenter: apple);
/// ```
///
/// The sign-in:
///
/// * sends [OAuthAppRequest.hashedNonce] as `request.nonce`, and never sends
///   [OAuthAppRequest.rawNonce]: that one goes to Firebase only. A request without a hashed nonce,
///   with one that is not 64 lowercase hex digits, or (when the raw nonce is in the request) with
///   one that is not the SHA-256 of the raw nonce, fails with
///   [ProviderAppFailureReason.invalidRequest] before anything is shown.
/// * asks for the scopes of the request: `email` is `.email`, `name` (Apple's web name) or
///   `fullName` is `.fullName`, `openid` is implied and dropped; any other scope fails with
///   [ProviderAppFailureReason.invalidRequest].
/// * returns `OAuthTokens(idToken:)` with Apple's identity token once it has checked that the
///   token's `nonce` claim is the hashed nonce ([ProviderAppFailureReason.nonceMismatch]
///   otherwise). Firebase checks the signature and the raw nonce. What `OAuthTokens` has no field
///   for (the authorization code, the user identifier, the email and the name) comes from
///   [detailsOf].
/// * turns a cancel of the sheet into a [SecureFlowCancelled], and other errors into a
///   [ProviderAppSignInException] whose message never holds a token or a nonce.
///
/// Apple gives the name and the email only on the first sign-in of a person to the app; later
/// sign-ins have neither (see [AppleSignInDetails.fullName]).
///
/// When [SecureFlow.run] gives up (its timeout or its cancel; [OAuthAppRequest.abandoned]), the
/// presenter cancels the sign-in itself, and [cancelPending] does it on demand. On iOS 16 and
/// macOS 13 and later that closes the sheet (`ASAuthorizationController.cancel()`). Before that
/// Apple has no API for it: the sheet stays until the person closes it, and until then a new
/// sign-in fails with [ProviderAppFailureReason.busy] rather than open a second sheet. Either way
/// the late result of the abandoned sign-in is dropped, and can never complete a newer one.
final class AppleSignInPresenter implements ProviderAppPresenter {
  AppleSignInPresenter._(this.isAvailable);

  /// The Firebase provider id of Sign in with Apple.
  static const String providerId = 'apple.com';

  /// Asks the native side whether Sign in with Apple is available and returns a presenter that knows
  /// the answer ([isAvailable]). On a platform other than iOS and macOS the native side is not asked
  /// and the presenter is unavailable; so it is when the native side is missing.
  ///
  /// Calls [WidgetsFlutterBinding.ensureInitialized], so it may run before `runApp`.
  static Future<AppleSignInPresenter> create() async {
    WidgetsFlutterBinding.ensureInitialized();
    return AppleSignInPresenter._(await _available());
  }

  static Future<bool> _available() async {
    if (kIsWeb) {
      return false;
    }
    final String expected;
    final List<int> minimum;
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
        expected = 'ios';
        minimum = const <int>[13, 0];
      case TargetPlatform.macOS:
        expected = 'macos';
        minimum = const <int>[10, 15];
      case TargetPlatform.android:
      case TargetPlatform.fuchsia:
      case TargetPlatform.linux:
      case TargetPlatform.windows:
        return false;
    }
    final Map<Object?, Object?>? answer;
    try {
      answer = await _channel.invokeMapMethod<Object?, Object?>('availability');
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
    if (answer == null || answer['platform'] != expected) {
      return false;
    }
    final Object? major = answer['major'];
    final Object? minor = answer['minor'];
    if (major is! int || minor is! int) {
      return false;
    }
    final bool recentEnough =
        major > minimum[0] || (major == minimum[0] && minor >= minimum[1]);
    return recentEnough && answer['available'] == true;
  }

  /// Whether Sign in with Apple is available here, as the native side reported it to [create].
  final bool isAvailable;

  final Expando<AppleSignInDetails> _details = Expando<AppleSignInDetails>(
    'AppleSignInDetails',
  );

  int _generation = 0;

  /// The sign-in the native side is answering, or null.
  _Attempt? _pending;

  @override
  SecurePresenterKind get kind => SecurePresenterKind.providerApp;

  /// True for `apple.com` only, and only when [isAvailable].
  @override
  bool canSignIn(String providerId) =>
      providerId == AppleSignInPresenter.providerId && isAvailable;

  /// What Apple returned next to the ID token of [tokens], when [tokens] came from a sign-in of this
  /// presenter; null otherwise. The details belong to that result object, so a late result of an
  /// earlier run that timed out can never be mistaken for the current one.
  AppleSignInDetails? detailsOf(OAuthTokens tokens) => _details[tokens];

  @override
  Future<OAuthResult> signIn(OAuthAppRequest request) async {
    if (!canSignIn(request.providerId)) {
      throw SecureFlowRefused(
        'Sign in with Apple cannot sign in with ${request.providerId} here.',
      );
    }
    final String? hashedNonce = request.hashedNonce;
    final String? rawNonce = request.rawNonce;
    if (hashedNonce == null ||
        !_sha256Hex.hasMatch(hashedNonce) ||
        (rawNonce != null &&
            sha256.convert(utf8.encode(rawNonce)).toString() != hashedNonce)) {
      throw ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.invalidRequest,
      );
    }
    final List<String> scopes = appleScopes(request.scopes);
    if (_pending != null) {
      throw ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.busy,
      );
    }
    final _Attempt attempt = _Attempt(++_generation);
    _pending = attempt;
    unawaited(request.abandoned?.then((_) => _cancel(attempt)));
    final Map<Object?, Object?>? answer;
    try {
      answer = await _channel.invokeMapMethod<Object?, Object?>(
        'signIn',
        <String, Object>{
          'nonce': hashedNonce,
          'scopes': scopes,
          'generation': attempt.generation,
        },
      );
    } on PlatformException catch (e) {
      throw _failure(e);
    } on MissingPluginException {
      throw ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.missingPlugin,
      );
    } finally {
      if (identical(_pending, attempt)) {
        _pending = null;
      }
    }
    return _tokens(answer, hashedNonce);
  }

  /// Cancels the sign-in in progress, if any: its [signIn] then fails with a [SecureFlowCancelled],
  /// unless Apple's answer was already on its way, which is kept. On iOS 16 and macOS 13 and later
  /// the sheet closes; before that it stays until the person closes it, and a new sign-in fails
  /// with [ProviderAppFailureReason.busy] until then. [SecureFlow.run] does this by itself when its
  /// timeout or cancel ends the run.
  Future<void> cancelPending() async {
    final _Attempt? attempt = _pending;
    if (attempt != null) {
      await _cancel(attempt);
    }
  }

  Future<void> _cancel(_Attempt attempt) async {
    if (!identical(_pending, attempt)) {
      return; // answered already: nothing to cancel, and the result stands
    }
    _pending = null;
    try {
      await _channel.invokeMethod<void>('cancel', <String, Object>{
        'generation': attempt.generation,
      });
    } on PlatformException {
      // Nothing to do: the sign-in is no longer this presenter's.
    } on MissingPluginException {
      // Same.
    }
  }

  OAuthTokens _tokens(Map<Object?, Object?>? answer, String hashedNonce) {
    final Object? idToken = answer?['identityToken'];
    if (idToken is! String || idToken.isEmpty) {
      throw ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.invalidResponse,
      );
    }
    final Map<String, Object?>? claims = _claimsOf(idToken);
    if (claims == null) {
      throw ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.invalidResponse,
      );
    }
    if (claims['nonce'] != hashedNonce) {
      throw ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.nonceMismatch,
      );
    }
    final OAuthTokens tokens = OAuthTokens(idToken: idToken);
    _details[tokens] = AppleSignInDetails(
      user: _string(answer!['user']),
      authorizationCode: _string(answer['authorizationCode']),
      email: _string(answer['email']),
      fullName: AppleFullName._fromMap(answer['fullName']),
    );
    return tokens;
  }

  Exception _failure(PlatformException e) {
    // Only the code and an integer are read: the native message and details are never forwarded.
    final Object? details = e.details;
    final Object? native = details is Map ? details['nativeCode'] : null;
    final int? nativeCode = native is int ? native : null;
    return switch (e.code) {
      'canceled' => const SecureFlowCancelled(
        'The person cancelled Sign in with Apple.',
      ),
      'unavailable' => const SecureFlowRefused(
        'Sign in with Apple is not available on this device.',
      ),
      'busy' => ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.busy,
      ),
      'noWindow' => ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.noWindow,
      ),
      'invalidRequest' => ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.invalidRequest,
      ),
      'invalidResponse' => ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.invalidResponse,
        nativeCode: nativeCode,
      ),
      'notHandled' => ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.notHandled,
        nativeCode: nativeCode,
      ),
      'failed' => ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.failed,
        nativeCode: nativeCode,
      ),
      'notInteractive' => ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.notInteractive,
        nativeCode: nativeCode,
      ),
      _ => ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.unknown,
        nativeCode: nativeCode,
      ),
    };
  }

  /// Leaves out everything but the availability.
  @override
  String toString() => 'AppleSignInPresenter(available: $isAvailable)';
}

final RegExp _sha256Hex = RegExp(r'^[0-9a-f]{64}$');

/// One sign-in of a presenter; its generation goes to the native side, which ties its request and
/// a cancel to it.
final class _Attempt {
  _Attempt(this.generation);

  final int generation;
}

/// The native scopes (`email`, `fullName`) for the OAuth [scopes] of a request, without duplicates:
/// `email` is `email`; `name` (Apple's web scope) and `fullName` are `fullName`; `openid` is implied
/// and dropped. Any other scope throws a [ProviderAppSignInException] with
/// [ProviderAppFailureReason.invalidRequest]. Public for tests.
@visibleForTesting
List<String> appleScopes(List<String> scopes) {
  final Set<String> mapped = <String>{};
  for (final String scope in scopes) {
    switch (scope) {
      case 'email':
        mapped.add('email');
      case 'name':
      case 'fullName':
        mapped.add('fullName');
      case 'openid':
        break;
      default:
        throw ProviderAppSignInException(
          AppleSignInPresenter.providerId,
          ProviderAppFailureReason.invalidRequest,
        );
    }
  }
  return mapped.toList();
}

/// The claims of the JWT [token], unverified, or null when it is not a JWT.
Map<String, Object?>? _claimsOf(String token) {
  final List<String> parts = token.split('.');
  if (parts.length != 3) {
    return null;
  }
  try {
    final Object? claims = jsonDecode(
      utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))),
    );
    return claims is Map<String, Object?> ? claims : null;
  } on FormatException {
    return null;
  }
}

String? _string(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

/// What Sign in with Apple returned next to the ID token ([AppleSignInPresenter.detailsOf]).
final class AppleSignInDetails {
  /// Details; made by the presenter, public for tests.
  const AppleSignInDetails({
    this.user,
    this.authorizationCode,
    this.email,
    this.fullName,
  });

  /// Apple's stable identifier of the person for this team (the `sub` claim of the ID token).
  final String? user;

  /// The short-lived authorization code (valid for five minutes, once). Firebase does not need it
  /// to sign in; `FirebaseUserAuth.revokeToken` of `firebase_auth_providers_dart` takes it when the
  /// person deletes their account, as Apple requires. A secret: do not log it.
  final String? authorizationCode;

  /// The email address, on the first sign-in only (it may be a private relay address).
  final String? email;

  /// The name the person shared, on the first sign-in only: Apple never sends it again, and it is
  /// not in the ID token. Keep it (for example as the display name of the Firebase user) when it is
  /// there.
  final AppleFullName? fullName;

  /// Leaves out the code, the email and the name.
  @override
  String toString() =>
      'AppleSignInDetails(authorizationCode: ${authorizationCode == null ? 'none' : 'present'}, '
      'email: ${email == null ? 'none' : 'present'}, '
      'fullName: ${fullName == null ? 'none' : 'present'})';
}

/// The parts of the name the person shared (`PersonNameComponents`).
final class AppleFullName {
  /// A name.
  const AppleFullName({
    this.givenName,
    this.familyName,
    this.middleName,
    this.nickname,
    this.namePrefix,
    this.nameSuffix,
  });

  static AppleFullName? _fromMap(Object? value) {
    if (value is! Map) {
      return null;
    }
    final AppleFullName name = AppleFullName(
      givenName: _string(value['givenName']),
      familyName: _string(value['familyName']),
      middleName: _string(value['middleName']),
      nickname: _string(value['nickname']),
      namePrefix: _string(value['namePrefix']),
      nameSuffix: _string(value['nameSuffix']),
    );
    return name.isEmpty ? null : name;
  }

  /// The given name.
  final String? givenName;

  /// The family name.
  final String? familyName;

  /// The middle name.
  final String? middleName;

  /// The nickname.
  final String? nickname;

  /// The prefix (`Dr.`).
  final String? namePrefix;

  /// The suffix (`Jr.`).
  final String? nameSuffix;

  /// Whether every part is null.
  bool get isEmpty =>
      givenName == null &&
      familyName == null &&
      middleName == null &&
      nickname == null &&
      namePrefix == null &&
      nameSuffix == null;

  /// The given and family names joined with a space, or null when both are missing. A simple
  /// display form; use the parts for locale-aware formatting.
  String? get displayName {
    final String joined = <String?>[
      givenName,
      familyName,
    ].whereType<String>().join(' ');
    return joined.isEmpty ? null : joined;
  }

  /// Leaves out the name.
  @override
  String toString() => 'AppleFullName(${isEmpty ? 'empty' : 'present'})';
}
