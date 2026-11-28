// Signs in with Apple natively (AppleSignInPresenter in an OAuthFlow) and then to Firebase with
// the Apple ID token and the raw nonce, through firebase_auth_providers_dart.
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
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:flutter/material.dart';
import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow_flutter/secure_flow_flutter.dart';

const String _apiKey = String.fromEnvironment('FIREBASE_API_KEY');
const String _emulatorHost = String.fromEnvironment('AUTH_EMULATOR_HOST');

void main() => runApp(const MaterialApp(home: SignInPage()));

/// One button: Sign in with Apple, then Firebase.
class SignInPage extends StatefulWidget {
  /// The page.
  const SignInPage({super.key});

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  AppleSignInPresenter? _apple;
  String _status = 'Checking Sign in with Apple...';
  bool _running = false;

  @override
  void initState() {
    super.initState();
    AppleSignInPresenter.create().then((AppleSignInPresenter apple) {
      setState(() {
        _apple = apple;
        _status = apple.canSignIn(AppleSignInPresenter.providerId)
            ? 'Ready.'
            : 'Sign in with Apple is not available here (iOS 13+ or macOS 10.15+ only).';
      });
    });
  }

  Future<void> _signIn() async {
    setState(() {
      _running = true;
      _status = 'Signing in...';
    });
    String status;
    try {
      status = await _run(_apple!);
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
    final bool ready =
        !_running &&
        (_apple?.canSignIn(AppleSignInPresenter.providerId) ?? false);
    return Scaffold(
      appBar: AppBar(title: const Text('secure_flow_flutter')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            FilledButton(
              onPressed: ready ? _signIn : null,
              child: const Text('Sign in with Apple'),
            ),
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
  final OAuthTokens tokens;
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
    tokens = result as OAuthTokens;
  } on SecureFlowCancelled {
    return 'Cancelled.';
  } on SecureFlowException catch (e) {
    return e.message;
  } on ProviderAppSignInException catch (e) {
    return e.message;
  }

  final AppleSignInDetails? details = apple.detailsOf(tokens);
  final AppleFullName? name = details?.fullName;
  if (_apiKey.isEmpty) {
    return 'Apple sign-in worked (an ID token came back; name: '
        '${name == null ? 'not sent, not a first sign-in' : 'sent'}). '
        'Pass --dart-define=FIREBASE_API_KEY=<key> to sign in to Firebase.';
  }

  final FirebaseUserAuth auth = FirebaseUserAuth(
    apiKey: _apiKey,
    emulatorHost: _emulatorHost.isEmpty ? null : _emulatorHost,
  );
  try {
    final UserCredential user = await auth.signInWithCredential(
      AppleAuthProvider.credentialWithIDToken(
        tokens.idToken!,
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

/// 32 random bytes, base64url without padding.
String _random() {
  final Random random = Random.secure();
  return base64Url
      .encode(List<int>.generate(32, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}
