import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:secure_flow/crypto.dart';
import 'package:secure_flow/secure_flow.dart';

import 'provider_app_availability.dart';
import 'provider_app_channel.dart';
import 'provider_app_exception.dart';
import 'provider_app_messages.dart';

// The method channel of the Apple presenter. Each provider of this package has its own channel
// (`secure_flow_flutter/<provider>`), so that a new one changes nothing here.
const MethodChannel _channel = MethodChannel('secure_flow_flutter/apple');

/// Native Sign in with Apple (`ASAuthorizationAppleIDProvider`) as a [ProviderAppPresenter] of
/// kind [SecurePresenterKind.providerApp], for an [OAuthFlow] whose provider is `apple.com`.
///
/// Make one with [create], which asks the native side once whether Sign in with Apple is available
/// (iOS 15 or later, macOS 10.15 or later). Then pass it to [SecureFlow.run] or register it in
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
/// * returns an [AppleOAuthTokens] with Apple's identity token once it has checked that the
///   token's `nonce` claim is the hashed nonce ([ProviderAppFailureReason.nonceMismatch]
///   otherwise). Firebase checks the signature and the raw nonce. What `OAuthTokens` has no field
///   for (the authorization code, the user identifier, the email and the name) is in
///   [AppleOAuthTokens.details]; [OAuthFlow.run] gives an [OAuthResult], so match it:
///   `if (result case AppleOAuthTokens(:final details))`.
/// * turns a cancel of the sheet into a [SecureFlowCancelled], and other errors into a
///   [ProviderAppSignInException] whose message never holds a token or a nonce.
///
/// Apple gives the name and the email only on the first sign-in of a person to the app; later
/// sign-ins have neither (see [AppleSignInDetails.fullName]).
///
/// When [SecureFlow.run] gives up (its timeout or its cancel; [OAuthAppRequest.abandoned]), the
/// presenter cancels the sign-in itself, and [cancelPending] does it on demand. On iOS 16 and
/// macOS 13 and later that closes the sheet (`ASAuthorizationController.cancel()`), and a new
/// sign-in waits for it to be gone. Before that Apple has no API for it: the sheet stays until the
/// person closes it, and until then a new sign-in fails with [ProviderAppFailureReason.busy]
/// rather than open a second sheet. The abandoned sign-in's late answer goes to its own method
/// call, which [SecureFlow.run] no longer listens to: it can never complete a newer sign-in. The
/// generation of each sign-in keeps a cancel from closing a newer sign-in's sheet.
///
/// Known limits of the native side, none of which can deliver a credential to the wrong sign-in:
///
/// * A hot restart, or an engine that goes away, does not cancel the native request: the plugin
///   is not told of either. The old sheet stays, its answer is dropped, and a new sign-in fails
///   with [ProviderAppFailureReason.busy] until the person closes it.
/// * On iOS 16 and macOS 13 and later, if Apple never reports the sheet gone after the cancel,
///   the native side never answers that cancel and stays busy until the app restarts. The Dart
///   side stops waiting after [ProviderAppChannel.cancelWait].
final class AppleSignInPresenter implements ProviderAppPresenter {
  AppleSignInPresenter._(this.availability);

  /// The Firebase provider id of Sign in with Apple.
  static const String providerId = 'apple.com';

  /// Asks the native side whether Sign in with Apple is available and returns a presenter that knows
  /// the answer ([availability]). On a platform other than iOS and macOS the native side is not asked
  /// and the presenter is [ProviderAppAvailability.unsupportedPlatform]; when the native side is
  /// missing it is [ProviderAppAvailability.pluginMissing].
  ///
  /// Calls [WidgetsFlutterBinding.ensureInitialized], so it may run before `runApp`.
  static Future<AppleSignInPresenter> create() async {
    WidgetsFlutterBinding.ensureInitialized();
    return AppleSignInPresenter._(await _probe());
  }

  static Future<ProviderAppAvailability> _probe() async {
    if (kIsWeb) {
      return ProviderAppAvailability.unsupportedPlatform;
    }
    final String expected;
    final List<int> minimum;
    switch (defaultTargetPlatform) {
      case TargetPlatform.iOS:
        expected = 'ios';
        minimum = const <int>[15, 0];
      case TargetPlatform.macOS:
        expected = 'macos';
        minimum = const <int>[10, 15];
      case TargetPlatform.android:
      case TargetPlatform.fuchsia:
      case TargetPlatform.linux:
      case TargetPlatform.windows:
        return ProviderAppAvailability.unsupportedPlatform;
    }
    final Map<Object?, Object?>? answer;
    try {
      answer = await _channel.invokeMapMethod<Object?, Object?>('availability');
    } on MissingPluginException {
      return ProviderAppAvailability.pluginMissing;
    } on PlatformException {
      return ProviderAppAvailability.pluginMissing;
    }
    if (answer == null || answer['platform'] != expected) {
      return ProviderAppAvailability.pluginMissing;
    }
    final Object? major = answer['major'];
    final Object? minor = answer['minor'];
    if (major is! int || minor is! int) {
      return ProviderAppAvailability.pluginMissing;
    }
    final bool recentEnough =
        major > minimum[0] || (major == minimum[0] && minor >= minimum[1]);
    if (!recentEnough) {
      return ProviderAppAvailability.unsupportedVersion;
    }
    // The native side answers true on every version it reports as recent enough: any other value
    // is a malformed answer.
    return answer['available'] == true
        ? ProviderAppAvailability.available
        : ProviderAppAvailability.pluginMissing;
  }

  /// Whether Sign in with Apple can run here, as the native side reported it to [create]; the
  /// reason when it cannot.
  final ProviderAppAvailability availability;

  final ProviderAppChannel _native = ProviderAppChannel(
    providerId,
    _channel,
    messages: const ProviderAppMessages(
      cancelled: 'The person cancelled Sign in with Apple.',
      unavailable: 'Sign in with Apple is not available on this device.',
      appCancelled: 'The app cancelled Sign in with Apple.',
    ),
  );

  @override
  SecurePresenterKind get kind => SecurePresenterKind.providerApp;

  /// True for `apple.com` only, and only when [availability] is
  /// [ProviderAppAvailability.available].
  @override
  bool canSignIn(String providerId) =>
      providerId == AppleSignInPresenter.providerId &&
      availability == ProviderAppAvailability.available;

  /// The result is an [AppleOAuthTokens]: Apple's ID token and the [AppleSignInDetails] of this
  /// sign-in, in one object, so that a late result of an earlier run that timed out can never be
  /// mistaken for the current one.
  @override
  Future<AppleOAuthTokens> signIn(OAuthAppRequest request) async {
    if (!canSignIn(request.providerId)) {
      throw SecureFlowRefused(
        'Sign in with Apple cannot sign in with ${request.providerId} here.',
      );
    }
    final String hashedNonce = _native.checkedHashedNonce(request);
    final List<String> scopes = appleScopes(request.scopes);
    final Map<Object?, Object?>? answer = await _native.signIn(
      request,
      <String, Object>{'nonce': hashedNonce, 'scopes': scopes},
    );
    return _tokens(answer, hashedNonce);
  }

  /// Cancels the sign-in in progress, if any: its [signIn] then fails with a [SecureFlowCancelled]
  /// ("The app cancelled Sign in with Apple."), unless Apple's answer was already on its way, which
  /// is kept (a run's own timeout or cancel is different: once it has thrown, a result that comes
  /// later is dropped). On iOS 16 and macOS 13 and later
  /// the sheet closes; before that it stays until the person closes it, and a new sign-in fails
  /// with [ProviderAppFailureReason.busy] until then. [SecureFlow.run] does this by itself when its
  /// timeout or cancel ends the run.
  Future<void> cancelPending() => _native.cancelPending();

  AppleOAuthTokens _tokens(Map<Object?, Object?>? answer, String hashedNonce) {
    final String idToken = _native.checkedIdToken(
      answer?['identityToken'],
      hashedNonce,
    );
    // The user identifier and the email come next to the token, unsigned: each is kept only when
    // the token carries the same value, so that the details never name another person than the
    // token does.
    final Map<String, Object?>? claims = unverifiedJwtClaims(idToken);
    final String? user = _string(answer!['user']);
    final String? email = _string(answer['email']);
    return AppleOAuthTokens(
      idToken: idToken,
      details: AppleSignInDetails(
        user: user != null && user == claims?['sub'] ? user : null,
        authorizationCode: _string(answer['authorizationCode']),
        email: email != null && email == claims?['email'] ? email : null,
        fullName: AppleFullName._fromMap(answer['fullName']),
      ),
    );
  }

  /// Leaves out everything but the availability.
  @override
  String toString() =>
      'AppleSignInPresenter(availability: ${availability.name})';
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

String? _string(Object? value) =>
    value is String && value.isNotEmpty ? value : null;

/// The result of [AppleSignInPresenter.signIn]: Apple's ID token, as `OAuthTokens(idToken:)`, with
/// what Apple returned next to it in [details].
///
/// Match it on the result of an `OAuthFlow`:
///
/// ```dart
/// if (result case AppleOAuthTokens(:final details)) {
///   final AppleFullName? name = details.fullName;
/// }
/// ```
final class AppleOAuthTokens extends OAuthTokens {
  /// Tokens with Apple's [idToken] and the [details] of the same sign-in; made by the presenter,
  /// public for tests.
  AppleOAuthTokens({required String idToken, required this.details})
    : super(idToken: idToken);

  /// What Apple returned next to the ID token. See [AppleSignInDetails.authorizationCode] for the
  /// one use of the code.
  final AppleSignInDetails details;

  /// Apple's ID token; never null.
  @override
  String get idToken => super.idToken!;

  /// Leaves out the tokens and every field of [details], the authorization code included.
  @override
  String toString() => 'AppleOAuthTokens(idToken: present, details: $details)';
}

/// What Sign in with Apple returned next to the ID token ([AppleOAuthTokens.details]).
///
/// None of it is signed. The presenter keeps [user] and [email] only when the ID token of the same
/// result carries the same value, so they say what the token says and no more: the token itself is
/// proof of nothing until its signature is verified (by Firebase, or by a backend). Key an account
/// on the claims of the verified token, not on these fields. [fullName] and [authorizationCode] are
/// not in the token at all.
final class AppleSignInDetails {
  /// Details; made by the presenter, public for tests.
  const AppleSignInDetails({
    this.user,
    this.authorizationCode,
    this.email,
    this.fullName,
  });

  /// Apple's stable identifier of the person for this team. From the presenter it is equal to the
  /// `sub` claim of the ID token of the same result (whose signature this package does not check),
  /// and null when the native side sent a value that the token does not carry.
  final String? user;

  /// The authorization code: a credential, single-use, that expires in about five minutes, so never
  /// store it. For token revocation only: Firebase does not need it to sign in. At account deletion,
  /// reauthenticate with Apple (the two-step path: a new Sign in with Apple, then
  /// `reauthenticateWithCredential`) to get a fresh code, call `FirebaseUserAuth.revokeToken(code)`
  /// of `firebase_auth_providers_dart` at once, then delete the user. For a code from iOS or macOS,
  /// the app's bundle ID must be among the bundle IDs of the Apple provider in Firebase. Do not log
  /// or send it elsewhere: [toString] and every error of this package leave it out.
  final String? authorizationCode;

  /// The email address, on the first sign-in only (it may be a private relay address). From the
  /// presenter it is equal to the `email` claim of the ID token of the same result (whose signature
  /// this package does not check), and null when the token has no such claim or another address.
  final String? email;

  /// The name the person shared, on the first sign-in only: Apple never sends it again, and it is
  /// not in the ID token, so nothing signs it. Keep it (for example as the display name of the
  /// Firebase user) when it is there.
  final AppleFullName? fullName;

  @override
  bool operator ==(Object other) =>
      other is AppleSignInDetails &&
      other.user == user &&
      other.authorizationCode == authorizationCode &&
      other.email == email &&
      other.fullName == fullName;

  @override
  int get hashCode => Object.hash(user, authorizationCode, email, fullName);

  /// Leaves out the authorization code, the user identifier, the email and the name.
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

  @override
  bool operator ==(Object other) =>
      other is AppleFullName &&
      other.givenName == givenName &&
      other.familyName == familyName &&
      other.middleName == middleName &&
      other.nickname == nickname &&
      other.namePrefix == namePrefix &&
      other.nameSuffix == nameSuffix;

  @override
  int get hashCode => Object.hash(
    givenName,
    familyName,
    middleName,
    nickname,
    namePrefix,
    nameSuffix,
  );

  /// Leaves out the name.
  @override
  String toString() => 'AppleFullName(${isEmpty ? 'empty' : 'present'})';
}
