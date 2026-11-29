import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow_flutter/provider_app.dart';

/// What the Facebook Login of this platform returns, named by the result and not by Meta's product.
///
/// New values may be added in any minor release: a `switch` over this enum needs a `default` (or
/// wildcard) branch.
enum FacebookTokenKind {
  /// An OpenID Connect ID token whose `nonce` claim is the hashed nonce of the request (Limited
  /// Login, iOS). No access token, no Graph API.
  idToken,

  /// A Graph API access token only, which carries neither the nonce nor the state of the request
  /// (classic login, Android). Used only with [FacebookSignInPresenter.acceptAccessTokenOnly].
  accessToken,
}

/// Facebook Login through Meta's SDK as a [ProviderAppPresenter] of kind
/// [SecurePresenterKind.providerApp], for an [OAuthFlow] whose provider is `facebook.com`.
///
/// Make one with [create], which asks the native side once whether the SDK is configured (an app id
/// and a client token in `Info.plist` or `AndroidManifest.xml`). Then pass it to [SecureFlow.run] or
/// register it in [SecureEnvironment.registered].
///
/// What the sign-in returns depends on the platform ([tokenKind]):
///
/// * **iOS, [FacebookTokenKind.idToken].** Limited Login with `OAuthAppRequest.hashedNonce` as the
///   nonce of the `LoginConfiguration`. Facebook copies that string, unchanged, into the `nonce`
///   claim of the ID token it returns, and Firebase checks that the SHA-256 of the raw nonce (sent
///   with the credential) equals the claim: so Facebook must get the hash, never the raw nonce.
///   [OAuthAppRequest.rawNonce] is never read. A request without a hashed nonce, or with one that is
///   not 64 lowercase hex digits, fails with [ProviderAppFailureReason.invalidRequest] before
///   anything is shown. The result is `OAuthTokens(idToken:)` once the token's `nonce` claim was
///   checked to be the hashed nonce ([ProviderAppFailureReason.nonceMismatch] otherwise).
/// * **Android, [FacebookTokenKind.accessToken].** The Android SDK returns a Graph API access token,
///   which is bound to nothing of this request: Firebase accepts any valid access token of the app,
///   so the client cannot tell it from one issued earlier or taken from elsewhere. The presenter
///   therefore runs on Android only when the app opts in with
///   `create(acceptAccessTokenOnly: true)`; without it [canSignIn] is false and [signIn] throws a
///   [SecureFlowRefused] that names the option. The result is `OAuthTokens(accessToken:)`; the
///   nonce of the request is not used. `firebase_auth_providers_dart` asks for the same opt-in a
///   second time, on its side (`OAuthLoopbackProvider.acceptAccessTokenOnly`).
///
/// The scopes of the request are Facebook permissions (`email`, `public_profile`, ...). `openid` is
/// implied and dropped; a scope that is not lowercase letters and underscores (a space or comma
/// separated list passed as one scope, for example) fails with
/// [ProviderAppFailureReason.invalidRequest]. Limited Login grants only the permissions Meta allows
/// for it.
///
/// A cancel by the person is a [SecureFlowCancelled]; an SDK that is not configured is a
/// [SecureFlowRefused]; anything else is a [ProviderAppSignInException] whose message never holds a
/// token, a nonce or text of the native side. The native side logs nothing.
///
/// The native side runs one sign-in at a time per engine, whichever presenter started it: a second
/// one fails with [ProviderAppFailureReason.busy]. Each presenter guards and numbers its own
/// sign-ins. A cancel, by the person or by the app, is a
/// [SecureFlowCancelled] with the same neutral message.
///
/// When [SecureFlow.run] gives up (its timeout or its cancel; [OAuthAppRequest.abandoned]), the
/// presenter cancels the sign-in itself, and [cancelPending] does it on demand: the pending
/// [signIn] fails with a [SecureFlowCancelled] at once. Facebook's own login screen cannot be closed
/// from the app (the SDK has no API for that): until the SDK reports it closed (the person closes
/// it or returns to the app), a new sign-in fails with [ProviderAppFailureReason.busy] from the
/// native side, and the late result is dropped.
final class FacebookSignInPresenter implements ProviderAppPresenter {
  FacebookSignInPresenter._({
    required this.availability,
    required this.tokenKind,
    required this.acceptAccessTokenOnly,
  });

  /// The Firebase provider id of Facebook.
  static const String providerId = 'facebook.com';

  // The method channel of the Facebook presenter (`secure_flow_flutter/<provider>`, as the Apple
  // one of secure_flow_flutter). The native side has one sign-in slot per engine and answers `busy`
  // to a second one, whichever presenter asked.
  static const MethodChannel _channel = MethodChannel(
    'secure_flow_flutter/facebook',
  );

  final ProviderAppChannel _native = ProviderAppChannel(
    providerId,
    _channel,
    // Also the text of a cancel by the app (a timeout, cancelPending): neutral on who cancelled.
    messages: const ProviderAppMessages(
      cancelled: 'Facebook Login was cancelled.',
      unavailable:
          'The Facebook SDK is not configured: set the app id, the client token and the App '
          'Events settings (see the README of secure_flow_flutter_facebook).',
      appCancelled: 'Facebook Login was cancelled.',
    ),
  );

  /// Asks the native side whether the SDK is configured and returns a presenter that knows the
  /// answer ([availability]). On a platform other than iOS and Android the native side is not asked
  /// and [tokenKind] is null; when the native side is missing, [availability] is
  /// [ProviderAppAvailability.pluginMissing].
  ///
  /// [acceptAccessTokenOnly] lets the presenter run the classic login of Android, which returns an
  /// access token that nothing ties to this sign-in (see the class documentation). It changes
  /// nothing on iOS.
  ///
  /// Calls [WidgetsFlutterBinding.ensureInitialized], so it may run before `runApp`.
  static Future<FacebookSignInPresenter> create({
    bool acceptAccessTokenOnly = false,
  }) async {
    WidgetsFlutterBinding.ensureInitialized();
    final FacebookTokenKind? kind = _tokenKindOfPlatform();
    return FacebookSignInPresenter._(
      availability: kind == null
          ? ProviderAppAvailability.unsupportedPlatform
          : await _probe(kind),
      tokenKind: kind,
      acceptAccessTokenOnly: acceptAccessTokenOnly,
    );
  }

  static FacebookTokenKind? _tokenKindOfPlatform() {
    if (kIsWeb) {
      return null;
    }
    return switch (defaultTargetPlatform) {
      TargetPlatform.iOS => FacebookTokenKind.idToken,
      TargetPlatform.android => FacebookTokenKind.accessToken,
      TargetPlatform.fuchsia ||
      TargetPlatform.linux ||
      TargetPlatform.macOS ||
      TargetPlatform.windows => null,
    };
  }

  static Future<ProviderAppAvailability> _probe(FacebookTokenKind kind) async {
    final String expected = kind == FacebookTokenKind.idToken
        ? 'ios'
        : 'android';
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
    return answer['configured'] == true
        ? ProviderAppAvailability.available
        : ProviderAppAvailability.notConfigured;
  }

  /// Whether the SDK can run here, as the native side reported it to [create]; the reason when it
  /// cannot. [ProviderAppAvailability.available] means the SDK is configured. On iOS:
  /// `FacebookAppID`, `FacebookClientToken`, the URL scheme `fb<app id>` in `CFBundleURLTypes`
  /// (without it the SDK ends the app on login), and explicit `FacebookAutoLogAppEventsEnabled` and
  /// `FacebookAdvertiserIDCollectionEnabled` entries in `Info.plist`, so that App Events and the
  /// advertising id are the app's choice. On Android: `com.facebook.sdk.ApplicationId` and
  /// `com.facebook.sdk.ClientToken` in `AndroidManifest.xml`. Asking does not start the SDK; the
  /// first sign-in does.
  final ProviderAppAvailability availability;

  /// What the login of this platform returns, or null on a platform without one.
  final FacebookTokenKind? tokenKind;

  /// Whether the app accepts an access token alone, the only result of the classic login of
  /// Android; given to [create].
  final bool acceptAccessTokenOnly;

  @override
  SecurePresenterKind get kind => SecurePresenterKind.providerApp;

  /// True for `facebook.com` only, when the SDK is configured, and, for the classic login of
  /// Android, only with [acceptAccessTokenOnly].
  @override
  bool canSignIn(String providerId) =>
      providerId == FacebookSignInPresenter.providerId &&
      availability == ProviderAppAvailability.available &&
      switch (tokenKind) {
        FacebookTokenKind.idToken => true,
        FacebookTokenKind.accessToken => acceptAccessTokenOnly,
        null => false,
      };

  @override
  Future<OAuthResult> signIn(OAuthAppRequest request) async {
    final FacebookTokenKind kind = _check(request.providerId);
    final List<String> permissions = facebookPermissions(request.scopes);
    final Map<String, Object> arguments = <String, Object>{
      'permissions': permissions,
    };
    if (kind == FacebookTokenKind.accessToken) {
      final Map<Object?, Object?>? answer = await _native.signIn(
        request,
        arguments,
      );
      return _accessToken(answer);
    }
    final String hashedNonce = _native.checkedHashedNonce(request);
    arguments['nonce'] = hashedNonce;
    final Map<Object?, Object?>? answer = await _native.signIn(
      request,
      arguments,
    );
    return OAuthTokens(
      idToken: _native.checkedIdToken(answer?['idToken'], hashedNonce),
    );
  }

  /// Cancels the sign-in in progress, if any: its [signIn] then fails with a [SecureFlowCancelled],
  /// unless Facebook's answer was already on its way, which is kept. [SecureFlow.run] does this by
  /// itself when its timeout or cancel ends the run; call it when the app gives up on a sign-in in
  /// another way (a page that is closed, for example). Facebook's login screen, if it is still up,
  /// is not closed (the SDK has no API for that); a new sign-in is busy until it is.
  Future<void> cancelPending() => _native.cancelPending();

  /// The kind of token to get for a sign-in with [requested], or a [SecureFlowRefused] that says why
  /// there is none.
  FacebookTokenKind _check(String requested) {
    if (requested != providerId) {
      throw SecureFlowRefused('Facebook Login cannot sign in with $requested.');
    }
    final FacebookTokenKind? kind = tokenKind;
    switch (availability) {
      case ProviderAppAvailability.available:
        break;
      case ProviderAppAvailability.notConfigured:
        throw SecureFlowRefused(_native.messages.unavailable);
      // A wildcard: the enum belongs to secure_flow_flutter, which may add values in a minor
      // release (unsupportedPlatform, unsupportedVersion, pluginMissing and any later one).
      case _:
        throw const SecureFlowRefused(
          'Facebook Login is not available here (iOS and Android only).',
        );
    }
    if (kind == null) {
      throw const SecureFlowRefused(
        'Facebook Login is not available here (iOS and Android only).',
      );
    }
    if (kind == FacebookTokenKind.accessToken && !acceptAccessTokenOnly) {
      throw const SecureFlowRefused(
        'Facebook Login on Android returns only an access token, which nothing ties to this '
        'sign-in. Create the presenter with acceptAccessTokenOnly: true to accept it.',
      );
    }
    return kind;
  }

  OAuthTokens _accessToken(Map<Object?, Object?>? answer) {
    final Object? accessToken = answer?['accessToken'];
    if (accessToken is! String || accessToken.isEmpty) {
      throw ProviderAppSignInException(
        providerId,
        ProviderAppFailureReason.invalidResponse,
      );
    }
    return OAuthTokens(accessToken: accessToken);
  }

  /// Leaves out everything but the availability, the platform's token kind and the options.
  @override
  String toString() =>
      'FacebookSignInPresenter(availability: ${availability.name}, '
      'tokenKind: ${tokenKind?.name ?? 'none'}, acceptAccessTokenOnly: $acceptAccessTokenOnly)';
}

final RegExp _permission = RegExp(r'^[a-z_]+$');

/// The Facebook permissions for the OAuth [scopes] of a request, in order and without duplicates:
/// `openid` is implied and dropped, every other scope must be lowercase letters and underscores.
/// Any other scope throws a [ProviderAppSignInException] with
/// [ProviderAppFailureReason.invalidRequest]. Public for tests.
@visibleForTesting
List<String> facebookPermissions(List<String> scopes) {
  final Set<String> permissions = <String>{};
  for (final String scope in scopes) {
    if (scope == 'openid') {
      continue;
    }
    if (!_permission.hasMatch(scope)) {
      throw ProviderAppSignInException(
        FacebookSignInPresenter.providerId,
        ProviderAppFailureReason.invalidRequest,
      );
    }
    permissions.add(scope);
  }
  return permissions.toList();
}
