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

Give each platform its own key and values, before `runApp`:

```dart
import 'dart:io';

FirebaseOptions optionsOfThisPlatform() {
  if (Platform.isAndroid) {
    return const FirebaseOptions(
      apiKey: '<the Android key>',
      appId: '1:1234567890:android:abc',
      projectId: 'my-project',
      androidPackageName: 'com.example.app',
      androidCertSha1: '0123456789abcdef0123456789abcdef01234567',
    );
  }
  if (Platform.isIOS || Platform.isMacOS) {
    return const FirebaseOptions(
      apiKey: '<the iOS key>',
      appId: '1:1234567890:ios:abc',
      projectId: 'my-project',
      iosBundleId: 'com.example.app',
    );
  }
  return const FirebaseOptions(
    apiKey: '<a key limited by API only>',
    appId: '1:1234567890:web:abc',
    projectId: 'my-project',
  );
}

final FirebaseApp app = FirebaseApp.withOptions(optionsOfThisPlatform());
```

(`dart:io` is not there on the web; a web build has its own options.)

**With the FlutterFire adapters** (`..._dart_platform`, `..._dart_flutterfire`), the options come from FlutterFire's
`FirebaseOptions`. They hold `iosBundleId`, which is sent, and no Android values, so a key limited to an Android app
does not work through the adapters. An app made by hand for an adapter must keep FlutterFire's options: an adapter
throws a `StateError` when an app of that name has other ones.

## Limit the key

**Release the version of your app that sends the values first, and limit the key afterwards.** The key stops working at
once for every installed version that does not send them.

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
| `firebase_auth_dart_platform` | the bundle id |
| `firebase_app_check_dart` (debug provider) | yes |
| `firebase_ai_dart` | yes |
| `firebase_installations_dart`, `firebase_remote_config_dart` | yes; the `androidPackage`, `androidCert` and `iosBundleId` of `FirebaseInstallations` win |
| `firebase_error_reporting_dart` | with `directWithApiKey` and the key of the app's options |
| Storage, Functions, Realtime Database, Analytics, Data Connect outside the web | no: they send no API key |
| Service accounts, OAuth tokens, a relay | no: they use no API key of the app |
| Any client in a browser build | no: the browser sends the referrer |
