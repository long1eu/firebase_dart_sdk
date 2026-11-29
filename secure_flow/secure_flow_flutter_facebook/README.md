# secure_flow_flutter_facebook

A native Facebook Login presenter for [`secure_flow`](../secure_flow/) in Flutter apps: Meta's Facebook SDK signs the
person in and hands its token to an `OAuthFlow`, with no browser and no loopback server of the app's own.
`FacebookSignInPresenter` is a `ProviderAppPresenter` of kind `providerApp` for `facebook.com`. It is not affiliated
with or endorsed by Meta, Apple, Google or Firebase.

It is its own package, next to [`secure_flow_flutter`](../secure_flow_flutter/), so that an app that only wants Sign in
with Apple does not link the Facebook SDK (native SDKs cannot be tree-shaken). It reuses that package's shared parts
(`package:secure_flow_flutter/provider_app.dart`): the error type `ProviderAppSignInException`, the channel with its
busy guard and cancel, the mapping of native errors, and the nonce checks.

**Privacy defaults.** The Facebook SDK starts only when the app signs in with it, and App Events, the advertising id,
and the SDK's automatic logging are off unless the app opts in (see
[What the SDK does besides logging in](#what-the-sdk-does-besides-logging-in)).

> **Status: 0.1.0-dev.1, not published.** Unit-tested with `flutter test` against a fake of the plugin's method
> channel, the Swift side with XCTest on the iOS simulator and the Kotlin side with JVM tests, each against a fake of
> Meta's SDK. No real Facebook Login has been run: that needs a Meta app, a Firebase project and a device (see
> [Running a real sign-in](#running-a-real-sign-in)).

## What it supports

| Platform | Login (`tokenKind`) | What comes back | Firebase credential |
|---|---|---|---|
| iOS 15 or later | Limited Login (`FacebookTokenKind.idToken`) | an OpenID Connect ID token whose `nonce` claim is the hashed nonce | `OAuthProvider('facebook.com').credential(idToken:, rawNonce:)` |
| Android (API 24 or later) | classic login (`FacebookTokenKind.accessToken`), **only with `acceptAccessTokenOnly: true`** | a Graph API access token | `FacebookAuthProvider.credential(accessToken)` |
| macOS, web, Windows, Linux | none: `canSignIn` is false | | |

`presenter.availability` is a `ProviderAppAvailability`: `available`, or why not (`unsupportedPlatform`,
`pluginMissing`, `notConfigured`); `canSignIn('facebook.com')` is true only for `available` and, on Android, with
`acceptAccessTokenOnly`.

Facebook SDK 19 on both platforms: on iOS 19.0.1 or later from Swift Package Manager (`facebook-ios-sdk`) and
19.0.0 or later from CocoaPods (`FBSDKLoginKit`; Meta published 19.0.1 to Swift Package Manager only), and on Android
19.0.1 (`com.facebook.android:facebook-login`, Maven Central). CI builds the iOS example with both Swift Package
Manager and CocoaPods.

> **CocoaPods and the anonymous ID (not verified on a device yet).** FBSDKLoginKit 19.0.0, the newest version on
> CocoaPods, creates the SDK's anonymous ID when the SDK starts; 19.0.1 (Swift Package Manager only) creates it only
> when App Events are first used, which this package keeps off. Since the plugin starts the SDK at the first Facebook
> sign-in, an app built with CocoaPods may create that anonymous ID then, and an app built with Swift Package Manager
> does not. With CocoaPods, make the app's privacy disclosure (App Store privacy details) cover it. Swift Package
> Manager is recommended. **iOS 15 is the floor**: Facebook's iOS SDK 19
needs it, so an app that adds this package must target iOS 15 or later. The plugin needs Flutter 3.38 or later.

`canSignIn('facebook.com')` is true only when the SDK is configured: on iOS an app id, a client token, the URL scheme
`fb<app id>` and explicit `FacebookAutoLogAppEventsEnabled` and `FacebookAdvertiserIDCollectionEnabled` entries in
`Info.plist`; on Android an app id and a client token in the manifest. Asking does not start the SDK.

`canSignIn` checks the configuration only, **not whether the Facebook app is installed**. Without the app, Facebook's
SDK signs the person in through the browser itself, which is just as safe: the result is bound the same way (the nonce
of the ID token on iOS, the explicit opt-in on Android). Requiring the app would turn people away for no security
gain.

## How to use it

```yaml
dependencies:
  secure_flow: ^0.3.0
  secure_flow_flutter_facebook: ^0.1.0-dev.1
```

```dart
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';
import 'package:secure_flow/secure_flow.dart';
import 'package:secure_flow_flutter_facebook/secure_flow_flutter_facebook.dart';

Future<void> signInWithFacebook(FirebaseUserAuth auth) async {
  // Opt in to Android's access token only where it is the only result (see below).
  final FacebookSignInPresenter facebook = await FacebookSignInPresenter.create(
    acceptAccessTokenOnly: Platform.isAndroid,
  );
  if (!facebook.canSignIn(FacebookSignInPresenter.providerId)) {
    return; // not iOS or Android, or the SDK is not configured
  }
  // The raw nonce goes to Firebase only; Facebook gets its SHA-256 hash.
  final String rawNonce = base64Url.encode(
    List<int>.generate(32, (_) => Random.secure().nextInt(256)),
  );
  final String hashedNonce = sha256.convert(utf8.encode(rawNonce)).toString();

  final OAuthTokens tokens = await OAuthFlow.authorization(
    providerId: FacebookSignInPresenter.providerId,
    authorizationUrl: (String _) => throw UnsupportedError('native only'),
    state: base64Url.encode(List<int>.generate(16, (_) => Random.secure().nextInt(256))),
    scopes: const <String>['public_profile', 'email'],
    rawNonce: rawNonce,
    hashedNonce: hashedNonce,
  ).run(presenter: facebook) as OAuthTokens;

  await auth.signInWithCredential(
    tokens.idToken != null
        ? OAuthProvider('facebook.com').credential(idToken: tokens.idToken, rawNonce: rawNonce)
        : FacebookAuthProvider.credential(tokens.accessToken!),
  );
}
```

The `authorizationUrl` of the flow is never called: a provider app completes the flow itself. The presenter can also
be registered (`SecureEnvironment.current(registered: [facebook])`), and `OAuthFlow` then picks it first for
`facebook.com` whenever `canSignIn` is true.

Or let `firebase_auth_providers_dart` run the flow and the Firebase sign-in, with its Facebook provider:

```dart
final UserCredential user = await auth.signInWithOAuthLoopback(
  OAuthLoopbackProvider.facebook(
    clientId: '000000000000000',
    acceptAccessTokenOnly: Platform.isAndroid,
  ),
  presenter: facebook,
);
```

An app with its own server holding the app secret can use the generic `OAuthLoopbackProvider` with `exchangeCode`;
desktop and CLI apps without a server use `signInWithFacebookDevice`.

Use `OAuthLoopbackProvider.facebook`, not a generic `OAuthLoopbackProvider`: it sends the raw nonce to Firebase with
the credential (`sendNonceToFirebase`), and Firebase refuses a Limited Login ID token without it. Its
`acceptAccessTokenOnly` is the same opt-in as the presenter's, a second time, for the Android access token; without
it that package refuses the token with `invalid-oauth-response`.

### The nonce (iOS)

Limited Login takes a nonce in its `LoginConfiguration` and copies that string, unchanged, into the `nonce` claim of
the ID token. Firebase, given the raw nonce with the credential, checks that its SHA-256 (lowercase hex) equals that
claim. So Facebook must get the **hash**: the presenter sends `OAuthAppRequest.hashedNonce` and never reads
`rawNonce`. A request with no hashed nonce, or one that is not 64 lowercase hex digits (a raw nonce passed by
mistake), fails with `invalidRequest` before anything is shown. When the token comes back, its `nonce` claim must be
the hashed nonce, or the sign-in fails with `nonceMismatch`; the SDK has already checked the token's signature.

### The access token (Android): an explicit opt-in

Facebook's Android SDK returns a Graph API access token. Nothing in it is tied to this sign-in: it carries neither the
nonce nor the state, and Firebase accepts any valid access token of the app, so the client cannot tell it from one
issued earlier or taken from elsewhere. The presenter therefore runs on Android only when the app says so:

- `FacebookSignInPresenter.create()` (the default): on Android `canSignIn('facebook.com')` is false and `signIn`
  throws a `SecureFlowRefused` naming `acceptAccessTokenOnly`. Nothing is shown, and the presenter never turns to
  another login on its own. `run(presenter: facebook)` fails with that refusal; a presenter that is only registered
  in the environment is passed over, as any presenter whose `canSignIn` is false.
- `FacebookSignInPresenter.create(acceptAccessTokenOnly: true)`: the classic login runs and returns
  `OAuthTokens(accessToken:)`. The nonce of the request is not used.

Only opt in when the app trusts the token it is handed, as with any other access-token provider (GitHub, for
example).

### Scopes

The scopes of the request are Facebook permissions (`public_profile`, `email`, `user_birthday`, ...). `openid` is
implied and dropped; duplicates are removed. A scope that is not lowercase letters and underscores (a comma or space
separated list passed as one scope, for example) fails the request with `invalidRequest`. Limited Login grants only
the permissions Meta allows for it; others are declined, not an error.

### Errors

| What happened | What `run` throws |
|---|---|
| The person closed the login | `SecureFlowCancelled` |
| The run's `cancel` future or timeout came first | `SecureFlowCancelled` or `SecureFlowTimeout` (from `secure_flow`) |
| A provider other than `facebook.com`, a platform without the SDK, the SDK not configured, or Android without `acceptAccessTokenOnly` | `SecureFlowRefused` |
| Anything else | `ProviderAppSignInException`, with a `reason` (`invalidRequest`, `invalidResponse`, `nonceMismatch`, `failed`, `busy`, `noWindow`, `missingPlugin`, `unknown`) and, for `failed`, the numeric `nativeCode` of the SDK's error when there was one |

The messages are written by this package from the reason. The text of the native error is never passed on, and no
message, `toString` or log holds a token or a nonce. The native code logs nothing.

### Timeouts and cancels

When `SecureFlow.run` gives up (its timeout, or its `cancel` future), the presenter cancels the native sign-in itself;
`facebook.cancelPending()` does the same on demand (for a page that closes, for example). The pending `signIn` fails
at once with `SecureFlowCancelled`, whose message is neutral: it is the same for a cancel by the person and by the
app. The SDK cannot close Facebook's login screen from the app, so on both platforms the native side stays busy until
the SDK reports that login over (the person closes the screen or comes back to the app; Facebook's screen covers the
app until then), drops that late result (after a late success it still logs out of the SDK, so the dropped token is
not kept), and is free again. A result of one login never answers another.

One sign-in runs at a time: the native side has one slot per Flutter engine and answers `busy` to a second sign-in
whichever presenter starts it. Each `FacebookSignInPresenter` (like `AppleSignInPresenter`) has its own channel object
with its own busy guard and its own generation counter, which starts at a random value, so one presenter's cancel
names its own sign-in.

### What the SDK does besides logging in

- **The SDK starts on the first sign-in**, not at launch and not in `create`.
  - iOS: the plugin starts it (`ApplicationDelegate`) when a sign-in begins, and only when `Info.plist` configures
    it. It forwards the return URL (`fb<app id>://`) to the SDK from both the app delegate and the scene delegate,
    once the SDK has started.
  - Android: the plugin's manifest removes the SDK's init provider (`com.facebook.internal.FacebookInitProvider`,
    `tools:node="remove"`) and sets `com.facebook.sdk.AutoInitEnabled` to false; the plugin calls
    `FacebookSdk.sdkInitialize` and `fullyInitialize` when a sign-in begins.
- **App Events, the advertising id and automatic logging are off unless the app opts in.**
  - Android: the plugin's manifest sets `com.facebook.sdk.AutoLogAppEventsEnabled`,
    `AdvertiserIDCollectionEnabled`, `AutoLogMetaDataEnabled` and `AutoLogProductImprovementEnabled` to false, and
    removes the advertising permissions the SDK asks for (`AD_ID`, `ACCESS_ADSERVICES_*`). An app opts in by declaring
    the entry in its own manifest with `tools:replace="android:value"` (or the permission again).
  - iOS: a plugin cannot change an app's `Info.plist`, and the SDK turns App Events and the advertising id on when
    their keys are missing. So the plugin starts the SDK only when `Info.plist` has explicit
    `FacebookAutoLogAppEventsEnabled` and `FacebookAdvertiserIDCollectionEnabled` entries; otherwise
    `canSignIn` is false. The checklist sets them, with `FBSDKAutoLogMetaDataEnabled` and
    `FBSDKAutoLogProductImprovementEnabled`, to false; an app opts in by setting one to true.
- **No SDK session is kept.** After a successful login the plugin reads the token and logs out of the SDK
  (`LoginManager.logOut()`), so the SDK holds no `AccessToken` or `AuthenticationToken` of its own: the app's session
  is Firebase's. An app that also uses the SDK for its own purposes (the Graph API) should not rely on the SDK's
  current token after a sign-in with this presenter.
- **Return URLs.** On iOS only URLs with the scheme `fb<app id>` (plus `FacebookUrlSchemeSuffix`) reach the SDK; the
  app's other URLs are not forwarded to it. On Android, activity results reach the SDK only while one of the
  plugin's logins is on screen.

## Setup checklist

Every value below is a placeholder: `000000000000000` for the app id, `<client token>` for the client token,
`com.example.app` for the bundle identifier and the package name.

### 1. The Meta app

1. At [Meta for Developers](https://developers.facebook.com/apps), create an app with the use case
   **Authenticate and request data from users with Facebook Login**.
2. **App settings, Basic**: note the **App ID** (`000000000000000`) and the **App secret** (for Firebase only; never
   put it in the app).
3. **App settings, Advanced, Security**: note the **Client token** (`<client token>`).
4. **Add platform, iOS**: the bundle identifier (`com.example.app`).
5. **Add platform, Android**: the package name (`com.example.app`), the class name of the activity
   (`com.example.app.MainActivity`) and the key hashes of your debug and release signing keys
   (`keytool -exportcert -alias <alias> -keystore <keystore> | openssl sha1 -binary | openssl base64`).
6. Facebook Login, Settings: add the OAuth redirect URI that Firebase shows (step 2.2) to **Valid OAuth Redirect
   URIs**. Native login does not use it, but Firebase's own web flow does.
7. Publish the app (Live mode) before people outside its roles can sign in.

### 2. Firebase

1. Authentication, Sign-in method: enable **Facebook** with the App ID and the App secret.
2. Copy the OAuth redirect URI shown there into the Meta app (step 1.6).
3. The app needs the project's Web API key at run time (for `FirebaseUserAuth(apiKey:)`). Do not commit it; pass it
   with `--dart-define`.

### 3. iOS (`ios/Runner/Info.plist`)

```xml
<key>FacebookAppID</key>
<string>000000000000000</string>
<key>FacebookClientToken</key>
<string><client token></string>
<key>FacebookDisplayName</key>
<string>My App</string>
<key>CFBundleURLTypes</key>
<array>
  <dict>
    <key>CFBundleURLSchemes</key>
    <array>
      <string>fb000000000000000</string>
    </array>
  </dict>
</array>
<key>LSApplicationQueriesSchemes</key>
<array>
  <string>fbapi</string>
  <string>fb-messenger-share-api</string>
</array>
<!-- Required by the plugin, as an explicit choice; false keeps App Events and the advertising id off. -->
<key>FacebookAutoLogAppEventsEnabled</key>
<false/>
<key>FacebookAdvertiserIDCollectionEnabled</key>
<false/>
<!-- Recommended: SKAdNetwork reports and the SDK 19 metadata and product-improvement logging, off. -->
<key>FacebookSKAdNetworkReportEnabled</key>
<false/>
<key>FBSDKAutoLogMetaDataEnabled</key>
<false/>
<key>FBSDKAutoLogProductImprovementEnabled</key>
<false/>
```

The URL scheme is `fb` followed by the app id (plus `FacebookUrlSchemeSuffix`, if you set one). Without it the SDK
raises an exception that ends the app as soon as a login starts, so the presenter checks for it and reports the SDK as
not configured instead. Do not put `fbapi` or `fb-messenger-share-api` in `CFBundleURLSchemes`: the SDK raises an
exception for that too. The deployment target must be iOS 15 or later (`ios/Podfile` and the Runner target).

### 4. Android

`android/app/src/main/res/values/strings.xml`:

```xml
<resources>
    <string name="facebook_app_id" translatable="false">000000000000000</string>
    <string name="fb_login_protocol_scheme" translatable="false">fb000000000000000</string>
    <string name="facebook_client_token" translatable="false"><client token></string>
</resources>
```

`android/app/src/main/AndroidManifest.xml`:

```xml
<uses-permission android:name="android.permission.INTERNET" />

<application ...>
    <meta-data android:name="com.facebook.sdk.ApplicationId" android:value="@string/facebook_app_id" />
    <meta-data android:name="com.facebook.sdk.ClientToken" android:value="@string/facebook_client_token" />
    <activity android:name="com.facebook.CustomTabActivity" android:exported="true">
        <intent-filter>
            <action android:name="android.intent.action.VIEW" />
            <category android:name="android.intent.category.DEFAULT" />
            <category android:name="android.intent.category.BROWSABLE" />
            <data android:scheme="@string/fb_login_protocol_scheme" />
        </intent-filter>
    </activity>
</application>

<queries>
    <provider android:authorities="com.facebook.katana.provider.PlatformProvider" />
</queries>
```

Nothing else is needed for the privacy defaults: the plugin's manifest keeps the SDK from starting at launch, turns
App Events, the advertising id and automatic logging off, and removes the advertising permissions (see above). To opt
in to App Events, for example, add
`<meta-data android:name="com.facebook.sdk.AutoLogAppEventsEnabled" android:value="true" tools:replace="android:value" />`
(with `xmlns:tools` on `<manifest>`).

Use `@string/...` for the app id: a numeric literal in `android:value` is read as a number. The SDK declares
`FacebookActivity` itself. The plugin forwards activity results to the SDK, so the app's activity
(`FlutterActivity` or `FlutterFragmentActivity`) needs no code.

## The example

The example of `secure_flow_flutter` ([`../secure_flow_flutter/example`](../secure_flow_flutter/example/)) shows a
**Continue with Facebook** button next to Sign in with Apple when it runs with `--dart-define=FACEBOOK_LOGIN=true`.
Without the flag the Facebook presenter is never created, and the example needs no Facebook configuration. With it,
the example creates the presenter with
`acceptAccessTokenOnly: true` and signs in to Firebase with the ID token and the raw nonce on iOS, or the access token
on Android. Its files carry the placeholders above, with an empty client token, so the button stays off until you add
your own values:

- **iOS**: write `example/ios/Flutter/Facebook.local.xcconfig` (ignored by git):

  ```
  FACEBOOK_APP_ID = 000000000000000
  FACEBOOK_CLIENT_TOKEN = <client token>
  ```

  `Info.plist` reads both, and the URL scheme is `fb$(FACEBOOK_APP_ID)`.
- **Android**: write them to `example/android/local.properties` (ignored by git); `app/build.gradle.kts` turns them
  into the string resources `facebook_app_id`, `fb_login_protocol_scheme` and `facebook_client_token`:

  ```
  facebook.appId=000000000000000
  facebook.clientToken=<client token>
  ```

### Running a real sign-in

1. A Meta app and a Firebase project set up as in the checklist, for the example's bundle identifier and package name
   (`dev.upcode.secureFlowFlutterExample` on iOS, `dev.upcode.secure_flow_flutter_example` on Android; use your own
   when you run it under another account), with the debug key hash of your machine on Android.
2. ```sh
   cd ../secure_flow_flutter/example
   flutter run -d <iphone, simulator or android device> --dart-define=FACEBOOK_LOGIN=true \
     --dart-define=FIREBASE_API_KEY=<web api key>
   ```
3. Tap **Continue with Facebook**. The page shows the Firebase uid. Add `--dart-define=AUTH_EMULATOR_HOST=127.0.0.1:9099`
   to sign in to the Auth emulator instead. Without `FIREBASE_API_KEY` the app stops after the Facebook step and says
   which token came back.

## How it is tested

- `flutter test`: the presenter against a fake of its method channel (`secure_flow_flutter/facebook`): `canSignIn`
  per platform, configuration and opt-in; on iOS the hashed nonce and the permissions sent, the raw nonce never, the
  nonce check of the returned token and the result `OAuthTokens(idToken:)`; on Android no nonce sent, the result
  `OAuthTokens(accessToken:)`, and the refusal without `acceptAccessTokenOnly`; the error mapping (cancel, refusal,
  every reason, the native code), no token, nonce or native text in any error, the busy guard, the cancel of a run
  that times out and `cancelPending`, the scope mapping.
- XCTest (`../secure_flow_flutter/example/ios/RunnerTests/FacebookRunnerTests.swift`, on the iOS simulator, with a
  fake in place of Meta's LoginManager that holds each started login until the test calls back): the configuration
  check, the error and outcome mappings (a `FlutterError` with a fixed message and only an integer code), each refusal
  before any login with every other argument valid, a successful login (Limited Login with tracking `.limited`, the
  hashed nonce and the permissions; the SDK started once, and never by availability checks or refusals; the SDK's ID
  token as the answer, then a logout), a success without an ID token, busy, noWindow, a cancel of a started login
  that answers once (`appCanceled`) and stays busy until the SDK's callback frees it (a late success is dropped and
  logged out all the same), a late callback that leaves a newer login alone, and the return-URL filter. CI runs it with the Apple XCTests (`secure-flow-flutter-apple`) and requires at
  least 13 of them to pass.
- JVM tests (`android/src/test`, run with `./gradlew :secure_flow_flutter_facebook:testDebugUnitTest` in
  `../secure_flow_flutter/example/android`, with a fake in place of the SDK and the activity): availability without
  starting the SDK, each refusal with every other argument valid, a successful login (the access token, then a
  logout), busy, a cancel that answers once (`appCanceled`) and stays busy until the late outcome (a late success is
  dropped and logged out all the same), the activity going away, any
  exception from the login answered once, and errors with a fixed message and only an integer code. CI runs them
  with an APK build of the example and a check of its merged manifest (`tool/check_facebook_manifest.sh`, CI job
  `secure-flow-flutter-android`).
- Not tested: a real login against Facebook.

## License

Apache 2.0; see `LICENSE` and `NOTICE`.
