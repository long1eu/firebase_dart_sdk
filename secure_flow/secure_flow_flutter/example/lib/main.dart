// Signs in with Apple natively (AppleSignInPresenter in an OAuthFlow) and then to Firebase with
// the Apple ID token and the raw nonce, through firebase_auth_providers_dart.
//
// With --dart-define=FACEBOOK_LOGIN=true it also shows Continue with Facebook
// (FacebookSignInPresenter of secure_flow_flutter_facebook, iOS and Android): Facebook's ID token
// and the raw nonce on iOS (Limited Login), its access token on Android (accepted here with
// acceptAccessTokenOnly). Without the flag the Facebook presenter is never created, and the app
// needs no Facebook configuration; with it, set the app id and the client token first (the
// README of secure_flow_flutter_facebook).
//
// Run it with the Web API key of a Firebase project whose Apple provider is enabled:
//
//   flutter run -d <device> --dart-define=FIREBASE_API_KEY=<key>
//
// Add --dart-define=AUTH_EMULATOR_HOST=127.0.0.1:9099 to sign in to the Auth emulator instead.
// Without a key, the app stops after the Apple step and shows what came back. The README of the
// package lists the Apple Developer and Firebase setup and the signing it needs.

import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:firebase_app_identity/firebase_app_identity.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:flutter/material.dart';
import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow_flutter/secure_flow_flutter.dart';
import 'package:secure_flow_flutter_facebook/secure_flow_flutter_facebook.dart';

const String _apiKey = String.fromEnvironment('FIREBASE_API_KEY');
const String _emulatorHost = String.fromEnvironment('AUTH_EMULATOR_HOST');
const bool _facebookLogin = bool.fromEnvironment('FACEBOOK_LOGIN');

void main() => runApp(const MaterialApp(home: SignInPage()));

/// Sign in with Apple (and, with FACEBOOK_LOGIN, Continue with Facebook), then Firebase.
class SignInPage extends StatefulWidget {
  /// The page.
  const SignInPage({super.key});

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  AppleSignInPresenter? _apple;
  FacebookSignInPresenter? _facebook;
  String _status = 'Checking Sign in with Apple...';
  bool _running = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final AppleSignInPresenter apple = await AppleSignInPresenter.create();
    // Android's classic login returns an access token that nothing ties to this sign-in; the
    // example accepts it explicitly. iOS ignores the option (Limited Login, an ID token).
    final FacebookSignInPresenter? facebook = _facebookLogin
        ? await FacebookSignInPresenter.create(acceptAccessTokenOnly: true)
        : null;
    if (!mounted) {
      return;
    }
    setState(() {
      _apple = apple;
      _facebook = facebook;
      _status = <String>[
        apple.canSignIn(AppleSignInPresenter.providerId)
            ? 'Sign in with Apple: ready.'
            : 'Sign in with Apple is not available here (iOS 15+ or macOS 10.15+ only).',
        if (facebook != null)
          facebook.canSignIn(FacebookSignInPresenter.providerId)
              ? 'Facebook Login: ready (${facebook.tokenKind!.name}).'
              : facebook.availability == ProviderAppAvailability.notConfigured
              ? 'Facebook Login is not configured (see the README).'
              : 'Facebook Login is not available here (${facebook.availability.name}).',
      ].join('\n');
    });
  }

  Future<void> _signIn(Future<String> Function() run) async {
    setState(() {
      _running = true;
      _status = 'Signing in...';
    });
    String status;
    try {
      status = await run();
    } on Object catch (e) {
      // An unexpected error (the network, for example) must not leave the button disabled.
      status = 'Sign-in failed: ${e.runtimeType}.';
    }
    if (mounted) {
      setState(() {
        _running = false;
        _status = status;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final AppleSignInPresenter? apple = _apple;
    final FacebookSignInPresenter? facebook = _facebook;
    final bool appleReady =
        !_running &&
        (apple?.canSignIn(AppleSignInPresenter.providerId) ?? false);
    final bool facebookReady =
        !_running &&
        (facebook?.canSignIn(FacebookSignInPresenter.providerId) ?? false);
    return Scaffold(
      appBar: AppBar(title: const Text('secure_flow_flutter')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            FilledButton(
              onPressed: appleReady ? () => _signIn(() => _run(apple!)) : null,
              child: const Text('Sign in with Apple'),
            ),
            if (_facebookLogin) ...<Widget>[
              const SizedBox(height: 8),
              FilledButton(
                onPressed: facebookReady
                    ? () => _signIn(() => _runFacebook(facebook!))
                    : null,
                child: const Text('Continue with Facebook'),
              ),
            ],
            const SizedBox(height: 16),
            Text(_status),
          ],
        ),
      ),
    );
  }
}

Future<String> _run(AppleSignInPresenter apple) async {
  // The raw nonce stays here and goes to Firebase; Apple gets its SHA-256 hash only.
  final String rawNonce = _random();
  final String hashedNonce = sha256.convert(utf8.encode(rawNonce)).toString();
  final AppleOAuthTokens tokens;
  try {
    final OAuthResult result = await OAuthFlow.authorization(
      providerId: AppleSignInPresenter.providerId,
      // Never called: the presenter completes the flow natively, without a browser.
      authorizationUrl: (String _) =>
          throw UnsupportedError('Sign in with Apple runs natively.'),
      state: _random(),
      scopes: const <String>['email', 'name'],
      rawNonce: rawNonce,
      hashedNonce: hashedNonce,
    ).run(presenter: apple, timeout: const Duration(minutes: 3));
    if (result is! AppleOAuthTokens) {
      return 'Sign in with Apple returned an unexpected result.';
    }
    tokens = result;
  } on SecureFlowCancelled {
    return 'Cancelled.';
  } on SecureFlowException catch (e) {
    return e.message;
  } on ProviderAppSignInException catch (e) {
    return e.message;
  }

  final AppleFullName? name = tokens.details.fullName;
  if (_apiKey.isEmpty) {
    return 'Apple sign-in worked (an ID token came back; name: '
        '${name == null ? 'not sent, not a first sign-in' : 'sent'}). '
        'Pass --dart-define=FIREBASE_API_KEY=<key> to sign in to Firebase.';
  }

  final FirebaseUserAuth auth = FirebaseUserAuth(
    apiKey: _apiKey,
    apiKeyHeaders: await AppIdentity.apiKeyHeaders(),
    emulatorHost: _emulatorHost.isEmpty ? null : _emulatorHost,
  );
  try {
    final UserCredential user = await auth.signInWithCredential(
      AppleAuthProvider.credentialWithIdToken(
        tokens.idToken,
        rawNonce,
        name == null
            ? null
            : AppleFullPersonName(
                givenName: name.givenName,
                familyName: name.familyName,
                middleName: name.middleName,
                nickname: name.nickname,
                namePrefix: name.namePrefix,
                nameSuffix: name.nameSuffix,
              ),
      ),
    );
    // Apple sends the name on the first sign-in only and Firebase does not store it from the
    // credential: keep it as the display name now, or it is gone.
    final String? displayName = name?.displayName;
    if (displayName != null && (user.displayName ?? '').isEmpty) {
      await auth.updateProfile(displayName: displayName);
    }
    return 'Signed in to Firebase as ${user.uid} '
        '(new user: ${user.additionalUserInfo?.isNewUser}, '
        'display name: ${auth.currentUser?.displayName ?? 'none'}).';
  } on FirebaseAuthException catch (e) {
    return 'Firebase refused the sign-in: ${e.code}.';
  } finally {
    await auth.dispose();
  }
}

Future<String> _runFacebook(FacebookSignInPresenter facebook) async {
  // The raw nonce stays here and goes to Firebase; Facebook gets its SHA-256 hash only (iOS).
  final String rawNonce = _random();
  final String hashedNonce = sha256.convert(utf8.encode(rawNonce)).toString();
  final OAuthTokens tokens;
  try {
    final OAuthResult result = await OAuthFlow.authorization(
      providerId: FacebookSignInPresenter.providerId,
      // Never called: the presenter completes the flow natively, without a browser.
      authorizationUrl: (String _) =>
          throw UnsupportedError('Facebook Login runs natively.'),
      state: _random(),
      scopes: const <String>['public_profile', 'email'],
      rawNonce: rawNonce,
      hashedNonce: hashedNonce,
    ).run(presenter: facebook, timeout: const Duration(minutes: 3));
    tokens = result as OAuthTokens;
  } on SecureFlowCancelled {
    return 'Cancelled.';
  } on SecureFlowException catch (e) {
    return e.message;
  } on ProviderAppSignInException catch (e) {
    return e.message;
  }

  final String? idToken = tokens.idToken;
  final String? accessToken = tokens.accessToken;
  if (_apiKey.isEmpty) {
    return 'Facebook Login worked (${idToken != null ? 'an ID token' : 'an access token'} '
        'came back). Pass --dart-define=FIREBASE_API_KEY=<key> to sign in to Firebase.';
  }

  final FirebaseUserAuth auth = FirebaseUserAuth(
    apiKey: _apiKey,
    apiKeyHeaders: await AppIdentity.apiKeyHeaders(),
    emulatorHost: _emulatorHost.isEmpty ? null : _emulatorHost,
  );
  try {
    final UserCredential user = await auth.signInWithCredential(
      idToken != null
          // Limited Login (iOS): the ID token and the raw nonce whose hash it carries.
          ? OAuthProvider(
              FacebookSignInPresenter.providerId,
            ).credential(idToken: idToken, rawNonce: rawNonce)
          // Classic login (Android): the access token alone.
          : FacebookAuthProvider.credential(accessToken!),
    );
    return 'Signed in to Firebase as ${user.uid} '
        '(new user: ${user.additionalUserInfo?.isNewUser}).';
  } on FirebaseAuthException catch (e) {
    return 'Firebase refused the sign-in: ${e.code}.';
  } finally {
    await auth.dispose();
  }
}

/// 32 random bytes, base64url without padding.
String _random() {
  final Random random = Random.secure();
  return base64Url
      .encode(List<int>.generate(32, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}
