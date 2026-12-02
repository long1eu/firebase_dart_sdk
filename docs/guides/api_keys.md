# API keys limited to your app

An API key can be limited in Google Cloud to an Android app, an iOS app, web sites, or to some APIs. A key limited to
an app refuses a request that does not name the app. The native Firebase SDKs name it in headers; these packages do
the same when you give them the values.

**The headers are not a proof of who calls.** Any program can send them. The limit keeps a copied key from being used
by accident. Use security rules and App Check to protect data.

## The values

| `FirebaseOptions` | What it is | Where to find it |
| --- | --- | --- |
| `androidPackageName` | The package name of the Android app | `package_name` in `google-services.json` |
| `androidCertSha1` | The SHA-1 of the certificate the app is signed with | `certificate_hash` in `google-services.json` (in the entry of the Android OAuth client), or the Firebase console, *Project settings*, *Your apps*. One SHA-1 that is registered on the key is enough. |
| `iosBundleId` | The bundle id of the iOS or macOS app | `BUNDLE_ID` in `GoogleService-Info.plist` |

The two Android values are sent together, as `X-Android-Package` and `X-Android-Cert`; one alone is not sent. The
SHA-1 may have colons. The bundle id is sent as `X-Ios-Bundle-Identifier`.

## Dart

```dart
final FirebaseApp limited = FirebaseApp.withOptions(
  const FirebaseOptions(
    apiKey: '<the API key of the app>',
    appId: '1:1234567890:android:abc',
    projectId: 'my-project',
    androidPackageName: 'com.example.app',
    androidCertSha1: '0123456789abcdef0123456789abcdef01234567',
  ),
);
print(limited.options.apiKeyHeaders.keys); // (X-Android-Package, X-Android-Cert)
```

## Flutter

Keep FlutterFire's options. They hold the bundle id; give the Android values at the start of `main()`, before the first
Firebase call, with `package:firebase_app_dart`:

```dart
import 'dart:io';

if (Platform.isAndroid) {
  FirebaseOptions.setAndroidApp(
    packageName: 'com.example.app',
    certSha1: '0123456789abcdef0123456789abcdef01234567',
  );
}
// then Firebase.initializeApp(...) and runApp(...)
```

Or let the app read its own values, as the native SDKs do: the Flutter plugin
[`firebase_app_identity`](../../firebase_core/firebase_app_identity/) (in this repository, not on pub.dev yet) reads the
package name and the SHA-1 of the certificate that signed the installed app, or the bundle id, on the device.
`await AppIdentity.setAndroidApp()` replaces the call above; `AppIdentity.apply(options)` fills options you build
yourself. The examples `flutter_notes` and `secure_flow_flutter/example` use it.

In an app that also has a web build, check `!kIsWeb` first. Call it in a background isolate too. Firestore, Auth, App
Check, Installations and Remote Config read the values once, when they are created; AI Logic and Error Reporting read
them at each request.

## Limit the key

**Limit the key only once the app versions in users' hands send the headers:** others stop working.

1. Open the Google Cloud console, *APIs & Services*, *Credentials*, and the key.
2. Under *Application restrictions*, choose *Android apps* and add the package name with each SHA-1 you sign with
   (debug, upload, Play signing), or choose *iOS apps* and add the bundle id. A key takes one kind of app, so use one
   key per platform.
3. Under *API restrictions*, allow only the APIs the app uses: Identity Toolkit API and Token Service API (Auth),
   Cloud Firestore API, Firebase Installations API, Firebase Remote Config API, Firebase Remote Config Realtime API,
   Firebase App Check API, Firebase AI Logic API, Error Reporting API.

- **Linux and Windows:** there is no kind of app for them. Limit the key by API only.
- **The web:** choose *Websites*. The browser sends the HTTP referrer itself; a web build sends none of the headers
  above, and a program outside a browser cannot use such a key.

## Which clients send the headers

They go to Google, together with the key, and not to an emulator, a relay or another host.

| Client | Sent |
| --- | --- |
| `cloud_firestore_dart` (and Lite) | yes, to `firestore.googleapis.com` |
| `firebase_auth_providers_dart` (`FirebaseUserAuth`) | yes; with the constructor instead of `forApp`, pass `apiKeyHeaders: app.options.apiKeyHeaders` |
| The Flutter adapters | as the client below them; the Android values from `setAndroidApp` |
| `firebase_app_check_dart` (debug provider) | yes |
| `firebase_ai_dart` | yes |
| `firebase_installations_dart`, `firebase_remote_config_dart` | yes; the `androidPackage`, `androidCert` and `iosBundleId` of `FirebaseInstallations` win |
| `firebase_error_reporting_dart` | with `directWithApiKey` and the key of the app's options |
| Storage, Functions, Realtime Database, Analytics, Data Connect outside the web | no: they send no API key |
| Service accounts, OAuth tokens, a relay | no: they use no API key of the app |
| Any client in a browser build | no: the browser sends the referrer |
