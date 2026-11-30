# google_sign_in_dart

This package replaces `google_sign_in_dartio`, which is discontinued (see the CHANGELOG to migrate).

[Google Sign-In](https://developers.google.com/identity/) for Flutter desktop apps (macOS,
Windows, Linux), in pure Dart. It implements the `google_sign_in` plugin's platform, so the app
keeps using `GoogleSignIn`. Android and iOS are not supported: use `google_sign_in` there.

The sign-in is an authorization code flow with PKCE on
[`secure_flow`](https://pub.dev/packages/secure_flow)'s loopback server, and every ID token is
checked (issuer, audience, expiry, nonce, hosted domain) before it is accepted.

## Getting Started

### Install and initialization
1. Depend on it
    ```yaml
    dependencies:
      google_sign_in: ^6.2.0
      google_sign_in_dart: ^0.4.0
    ```
1. Run `flutter pub get`
1. Register the package before the first `GoogleSignIn` call, on desktop only
    ```dart
    import 'dart:io';

    import 'package:flutter/material.dart';
    import 'package:google_sign_in_dart/google_sign_in_dart.dart';

    Future<void> main() async {
      if (Platform.isMacOS || Platform.isWindows || Platform.isLinux) {
        await GoogleSignInDart.register(
          clientId: '<client id of a Desktop app client>',
          // The secret of that Desktop app client, for example from
          // --dart-define. Never the secret of a Web client.
          clientSecret: const String.fromEnvironment('GOOGLE_CLIENT_SECRET'),
        );
      }
      runApp(const MyApp());
    }
    ```

`register` needs exactly one of `clientSecret` (the exchange goes straight to Google) and
`exchangeEndpoint` (your server makes it; see below).

###  Usage
You can use the normal `GoogleSignIn` methods.
```dart
final GoogleSignInAccount? account = await GoogleSignIn().signIn();
```

## Set up the OAuth client

The sign-in opens the browser and receives Google's answer on a local server at
`http://127.0.0.1:<port>` (the loopback IP address flow). Only one OAuth client type allows
that redirect:

1. In the Google Cloud console, open your
   [project](https://console.cloud.google.com/projectselector2/home/dashboard), then
   **APIs & Services** -> **Credentials**.
1. Configure the OAuth consent screen if the console asks for it.
1. **Create credentials** -> **OAuth client ID**, application type **Desktop app**
   (called "Other" in older consoles).
1. Pass its client ID and its client secret to `GoogleSignInDart.register`. Google does not
   treat the secret of a Desktop app client as confidential
   ([native apps](https://developers.google.com/identity/protocols/oauth2/native-app)); the secret
   of a Web application client is, and must never ship in an app.

A Desktop app client has no list of redirect URIs: you register none, and the local server
picks a free port each time (or the `port` you pass to `register`).

Do not use the client ID of an Android, iOS or Chrome app client. Google
[blocked the loopback flow](https://developers.google.com/identity/protocols/oauth2/resources/loopback-migration)
for those client types in 2022, and the browser then shows `Error 400: invalid_request`.

### Or: a code exchange endpoint
Instead of shipping the secret, the package can hand the authorization code to a server of
yours: the `exchangeEndpoint`, an `https` URL. It holds the client secret, calls Google's token
endpoint for the code exchange and for each refresh, and returns Google's JSON answer. The package
sends it JSON (`code`, `codeVerifier`, `clientId` and `redirectUrl`, or `refreshToken` and
`clientId`). The [example endpoint](https://github.com/long1eu/firebase_dart_sdk/tree/main/google_sign_in/google_sign_in_dart/example/gcp)
documents both requests and has a Cloud Function you can deploy.

When Google refuses a request, the endpoint answers with a 400, a 401 or a 403 and Google's
error JSON as it is (`{"error": "invalid_grant", ...}`). The package reads only the `error`
code of such an answer.

The ID token then comes through your server, so the package verifies its signature against
Google's keys. It still trusts the TLS connections to Google and to your endpoint: do not install
a global `HttpOverrides` that accepts any certificate.

## Sessions

The session, refresh token included, is kept in the secret store of the system: the login keychain
on macOS, the Secret Service (libsecret, for example GNOME Keyring or KWallet) on Linux, and files
encrypted with DPAPI on Windows. A signed-in user stays signed in across restarts. `signOut`
removes this client's session; `disconnect` also revokes the grant at Google.

Where a run has no secret store (a Linux desktop without a Secret Service), the session lives in
memory for that run only. Where the store is there but cannot be read (a locked keychain),
`signInSilently` fails with `sign_in_failed` instead of reporting no session. A custom `store:` is
plaintext and never receives the refresh token.

On macOS and Windows a signed-in user of 0.3 stays signed in: the refresh token moves into the
secret store. On Linux it is revoked instead, and the user signs in once.

`signOut` and `disconnect` leave the plugin signed out even when they throw (a store that cannot
delete, or a revoke Google did not confirm: `revoke_unconfirmed`). `GoogleSignIn` keeps its
`currentUser` when a platform call throws, so call `signOut()` after such an error.

`GoogleSignInTokenData.serverAuthCode` is always null: the code is exchanged by the package.

## Setup checklist

1. A **Desktop app** OAuth client in the Google Cloud project: its client ID, and its secret or
   your exchange endpoint.
1. `GoogleSignInDart.register(...)` awaited before the first `GoogleSignIn` call, on desktop.
1. On macOS, the `com.apple.security.network.server` and `com.apple.security.network.client`
   entitlements, so that the app may run the local server and call Google.
