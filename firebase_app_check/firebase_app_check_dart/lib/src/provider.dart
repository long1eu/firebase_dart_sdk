import 'dart:math';

import 'package:firebase_app_check_dart/src/app_check_token.dart';
import 'package:firebase_app_check_dart/src/environment.dart';
import 'package:meta/meta.dart';
import 'package:secure_flow/secure_flow.dart'
    show InPageRecaptchaPresenter, RecaptchaRequest;

final RegExp _uuid4Pattern = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
  caseSensitive: false,
);

/// What produces App Check tokens for a `FirebaseAppCheck`: a [DebugAppCheckProvider], a
/// [CustomAppCheckProvider] or, in a web page, a [RecaptchaEnterpriseAppCheckProvider].
///
/// It is sealed: it cannot be extended or implemented outside this package, and a `switch` over it
/// is exhaustive.
///
/// Adding a subtype is a breaking change and ships only in a breaking release.
sealed class AppCheckProvider {
  const AppCheckProvider();
}

/// Exchanges a debug token for App Check tokens.
///
/// A debug token is a secret: whoever holds it gets App Check tokens for the app until the token
/// is deleted in the Firebase console. Do not ship it in a distributed build. This class has no
/// member that returns it, and [toString] does not print it.
final class DebugAppCheckProvider extends AppCheckProvider {
  /// A provider that exchanges [debugToken], which must be registered for the app in the Firebase
  /// console (App Check, Apps, Manage debug tokens).
  ///
  /// Throws an [ArgumentError] (without the value) unless [debugToken] is a version 4 UUID:
  /// `^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$`, ignoring case.
  DebugAppCheckProvider({required String debugToken})
    : _debugToken = _checked(debugToken);

  /// A provider whose debug token is the value of the environment variable [name].
  ///
  /// It reads the process environment (`Platform.environment`) when it is called, at run time. It
  /// does not read a compile-time `-D` or `--dart-define` value, unlike `String.fromEnvironment`;
  /// to use one of those, pass it to the [DebugAppCheckProvider.new] constructor.
  ///
  /// A debug token is a secret: set the variable outside the program and keep it out of source
  /// control and logs.
  ///
  /// Throws a [FormatException] that names the variable, and never its value, when the variable
  /// is unset, empty or not a version 4 UUID. On the web, which has no process environment, it
  /// reads nothing and throws an [UnsupportedError] that says to pass the debug token to the
  /// constructor instead.
  ///
  /// [name] is the name of the variable, never the debug token. A [name] that is itself a version
  /// 4 UUID is taken for a token passed by mistake: it throws an [ArgumentError] that says so
  /// without the value. The [FormatException] prints [name] only when it is made of ASCII letters,
  /// digits and `_`; any other name is described, not printed.
  factory DebugAppCheckProvider.fromProcessEnvironment({
    String name = 'FIREBASE_APPCHECK_DEBUG_TOKEN',
  }) => debugProviderFromMap(processEnvironment(), name);

  final String _debugToken;

  /// A new random version 4 UUID (lowercase) from [Random.secure].
  ///
  /// It is returned to the caller; this package never logs or stores it. Register it in the
  /// Firebase console, which accepts a token you supply.
  static String generateDebugToken() {
    final Random random = Random.secure();
    final List<int> bytes = List<int>.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    final StringBuffer text = StringBuffer();
    for (int index = 0; index < bytes.length; index++) {
      if (index == 4 || index == 6 || index == 8 || index == 10) {
        text.write('-');
      }
      text.write(bytes[index].toRadixString(16).padLeft(2, '0'));
    }
    return text.toString();
  }

  static String _checked(String debugToken) {
    if (!isValidDebugToken(debugToken)) {
      throw ArgumentError('must be a version 4 UUID', 'debugToken');
    }
    return debugToken;
  }

  @override
  String toString() => 'DebugAppCheckProvider(<redacted>)';
}

/// What a [CustomAppCheckProvider]'s callback is asked for.
///
/// - [limitedUse]: the token is for `getLimitedUseToken` and must be minted for one use;
/// - [forceRefresh]: the previous token was rejected; return a different one.
///
/// New fields may be added in a later release without breaking a callback.
final class AppCheckTokenRequest {
  /// A request for a token with [limitedUse] and [forceRefresh].
  const AppCheckTokenRequest({
    this.limitedUse = false,
    this.forceRefresh = false,
  });

  /// True when the token is for one request to a backend that consumes App Check tokens.
  final bool limitedUse;

  /// True when the previous session token was rejected and a different one is wanted.
  final bool forceRefresh;

  @override
  bool operator ==(Object other) =>
      other is AppCheckTokenRequest &&
      other.limitedUse == limitedUse &&
      other.forceRefresh == forceRefresh;

  @override
  int get hashCode => Object.hash(limitedUse, forceRefresh);

  @override
  String toString() =>
      'AppCheckTokenRequest(limitedUse: $limitedUse, forceRefresh: $forceRefresh)';
}

/// The function of a [CustomAppCheckProvider]: gets a token for [request].
typedef AppCheckTokenCallback =
    Future<AppCheckToken> Function(AppCheckTokenRequest request);

/// Gets App Check tokens from the app's own function, for example one that asks the app's server.
///
/// The callback is called for every exchange, with a deadline of 7 s; see [AppCheckTokenRequest].
///
/// The token must be 1 to 8192 printable ASCII characters without a space and must expire at
/// least 60 s from now; an expiry later than 7 days from now is treated as 7 days.
final class CustomAppCheckProvider extends AppCheckProvider {
  /// A provider that calls [getToken] for every exchange.
  const CustomAppCheckProvider({required AppCheckTokenCallback getToken})
    : _getToken = getToken;

  final AppCheckTokenCallback _getToken;

  @override
  String toString() => 'CustomAppCheckProvider()';
}

/// The action of the reCAPTCHA tokens App Check asks for, as the JS and Android SDKs.
@internal
const String recaptchaAction = 'fire_app_check';

/// Gets App Check tokens for a web app from reCAPTCHA Enterprise: each token request runs one
/// reCAPTCHA Enterprise check in the page (action `fire_app_check`) and trades its token at the
/// App Check server.
///
/// **Web pages only.** The check runs in the page the app runs in, through Google's script
/// (`https://www.google.com/recaptcha/enterprise.js`), which is loaded by the first token request
/// and not before. A content security policy of the page must allow it; see the README of this
/// package for the list. A page that enforces Trusted Types is not supported.
///
/// There is no mode that skips the check, and no debug mode: to run without reCAPTCHA (on
/// localhost, in a test), give the `FirebaseAppCheck` a [DebugAppCheckProvider] instead.
final class RecaptchaEnterpriseAppCheckProvider extends AppCheckProvider {
  /// A provider for the reCAPTCHA Enterprise key [siteKey], which must be registered for the app
  /// in the Firebase console (App Check, Apps, reCAPTCHA Enterprise) and allow the page's domain.
  ///
  /// Throws an [UnsupportedError] when the program is not a web page (on Android, iOS, desktop, a
  /// server, and in a web worker): use a [DebugAppCheckProvider] or a [CustomAppCheckProvider]
  /// there. Throws an [ArgumentError] (without the value) unless [siteKey] is 1 to 100 letters,
  /// digits, `-` or `_`.
  RecaptchaEnterpriseAppCheckProvider({required String siteKey})
    : _request = _enterpriseRequest(siteKey, checkPlatform: true);

  RecaptchaEnterpriseAppCheckProvider._unchecked(String siteKey)
    : _request = _enterpriseRequest(siteKey, checkPlatform: false);

  final RecaptchaRequest _request;

  static RecaptchaRequest _enterpriseRequest(
    String siteKey, {
    required bool checkPlatform,
  }) {
    if (checkPlatform && !InPageRecaptchaPresenter.isSupported) {
      throw UnsupportedError(
        'RecaptchaEnterpriseAppCheckProvider needs a web page: reCAPTCHA runs in the page of a '
        'web app. On other platforms (and in a web worker) use a DebugAppCheckProvider or a '
        'CustomAppCheckProvider.',
      );
    }
    return RecaptchaRequest.enterprise(
      siteKey: siteKey,
      action: recaptchaAction,
    );
  }

  @override
  String toString() => 'RecaptchaEnterpriseAppCheckProvider';
}

/// True when [value] is a version 4 UUID, ignoring case.
@internal
bool isValidDebugToken(String value) => _uuid4Pattern.hasMatch(value);

/// The debug token of [provider], as it was given. The only reader of the private field: the
/// value goes to the exchange client and nowhere else.
@internal
String debugTokenOf(DebugAppCheckProvider provider) => provider._debugToken;

/// The reCAPTCHA check of [provider]: its site key and the action, checked at construction. The
/// only reader of the private field: it goes to the reCAPTCHA presenter and nowhere else.
@internal
RecaptchaRequest recaptchaRequestOf(
  RecaptchaEnterpriseAppCheckProvider provider,
) => provider._request;

/// A reCAPTCHA Enterprise provider made without the check that the program is a web page, for
/// the tests of this package: with a presenter of the test (`FirebaseAppCheck.test`) the mint
/// step, the gates and the deadline run on the VM too. It is not exported. Without a presenter of
/// the test, off the web, every token request of such a provider fails with `recaptcha-error`:
/// the presenter of a program that is not a web page throws.
@internal
@visibleForTesting
RecaptchaEnterpriseAppCheckProvider uncheckedRecaptchaEnterpriseProvider(
  String siteKey,
) => RecaptchaEnterpriseAppCheckProvider._unchecked(siteKey);

/// The callback of [provider].
@internal
AppCheckTokenCallback customCallbackOf(CustomAppCheckProvider provider) =>
    provider._getToken;

/// The debug provider for the variable [name] of [environment]; see
/// [DebugAppCheckProvider.fromProcessEnvironment].
@internal
DebugAppCheckProvider debugProviderFromMap(
  Map<String, String> environment,
  String name,
) {
  if (isValidDebugToken(name.trim())) {
    // The token itself, passed where the name of its variable belongs: say so, without it.
    throw ArgumentError(
      'is a version 4 UUID, which looks like the debug token itself and not the name of an '
          'environment variable; it is not printed here. Pass the name of the variable that holds '
          'the token, or pass the token to the DebugAppCheckProvider constructor',
      'name',
    );
  }
  final String shown = _variableNamePattern.hasMatch(name)
      ? 'The environment variable $name'
      : 'The environment variable given as name (not printed: it is not made of ASCII letters, '
            'digits and "_" only)';
  final String? value = environment[name];
  if (value == null) {
    throw FormatException('$shown is not set.');
  }
  if (value.isEmpty) {
    throw FormatException('$shown is empty.');
  }
  if (!isValidDebugToken(value)) {
    throw FormatException('$shown does not hold a version 4 UUID.');
  }
  return DebugAppCheckProvider(debugToken: value);
}

/// The names of environment variables that an error may print: ASCII letters, digits and `_`. A
/// debug token, or a text that holds one, never has this form (a UUID has hyphens), so a secret
/// passed as the name is not echoed.
final RegExp _variableNamePattern = RegExp(r'^[A-Za-z0-9_]+$');
