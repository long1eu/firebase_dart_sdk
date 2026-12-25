# google_sign_in_dartio

A Flutter package that implements [Google Sign In](https://developers.google.com/identity/)
in pure Dart. This package is compatible with `google_sign_in` plugin
and works on all platforms Flutter supports but it's intended to be
mainly used on Desktop.

## Getting Started

### Install and initialization
1. Depend on it
    ```yaml
    dependencies:
      google_sign_in: ^6.2.0
      google_sign_in_dartio: ^0.3.2
    ```
1. Run `flutter pub get`
1. Import
    ```dart
    import 'package:google_sign_in/google_sign_in.dart';
    import 'package:google_sign_in_dartio/google_sign_in_dartio.dart';
    ```        
1. Register the package
    ```dart 
    import 'package:flutter/material.dart';
    import 'package:google_sign_in/google_sign_in.dart';
    import 'package:google_sign_in_dartio/google_sign_in_dartio.dart';
    
    void main() {
      if (isDesktop) {
        GoogleSignInDart.register(clientId: <clientId>);
      }
    
      runApp(MyApp());
    }
    ``` 
    Note: You might want to `await` for the `register` method to finish before calling any `GoogleSignIn` methods when your app starts.  

###  Usage
You can use the normal `GoogleSignIn` methods.
```dart 
final GoogleSignInAccount account = await GoogleSignIn().signIn();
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
1. Pass its client ID to `GoogleSignInDart.register(clientId: ...)`. The plugin runs no setup
   of its own, so call `register` before the first `GoogleSignIn` call, on every platform
   where you use this package.

A Desktop app client has no list of redirect URIs: you register none, and the local server
picks a free port each time (or the `port` you pass to `register`). Google's guide for
[desktop apps](https://developers.google.com/identity/protocols/oauth2/native-app#redirect-uri_loopback)
uses this flow for macOS, Linux and Windows.

Do not use the client ID of an Android, iOS or Chrome app client. Google
[blocked the loopback flow](https://developers.google.com/identity/protocols/oauth2/resources/loopback-migration)
for those client types in 2022, and the browser then shows `Error 400: invalid_request`. A Web
application client needs each exact redirect URI registered, port included; use a Desktop app
client instead.

### Provide a code exchange endpoint
The user `accessToken` expires after about one hour, after which you need to ask the user to
login again. To keep the user logged in you need a refresh token, and getting one needs the
client secret, which an app cannot keep secret. So the package can hand the authorization code
to a server of yours: the `exchangeEndpoint`.

The endpoint is your own HTTPS endpoint (for example a Cloud Function). It holds the client
secret, calls Google's token endpoint (`https://oauth2.googleapis.com/token`) for the code
exchange and for each refresh, and returns Google's JSON answer. The package sends it JSON
(`code`, `codeVerifier`, `clientId` and `redirectUrl`, or `refreshToken` and `clientId`), not
the form fields Google's token endpoint expects, so pointing `exchangeEndpoint` at Google's
token URL fails with `invalid_grant`. The [example endpoint](https://github.com/long1eu/firebase_dart_sdk/tree/main/google_sign_in/google_sign_in_dartio/example/gcp)
documents both requests and has a Cloud Function you can deploy.

When Google refuses a request, the endpoint answers with a 400, a 401 or a 403 and Google's
error JSON as it is (`{"error": "invalid_grant", ...}`). The package reads only the `error`
code of such an answer; an error in any other form (plain text, another status) is a failure
without a code.

The package trusts the TLS connection to your endpoint and to Google. Do not install a global
`HttpOverrides` that accepts any certificate (a `badCertificateCallback` that returns `true`),
not even for another host: it removes that check for the sign-in as well.

Without an `exchangeEndpoint` the package gets the tokens straight from the browser, and the
user signs in again when the access token expires. The package accepts the ID token of such a
sign-in only when its `iss`, `aud` and `nonce` claims match the sign-in. It does not compare the
token's times with the clock of the machine, which may be wrong, and it does not verify the
signature of an ID token, with or without an `exchangeEndpoint`: a server that trusts the token
must verify both.

A failed sign-in or refresh reports a message the package wrote, with the `error` code of the
answer at most; the body of an answer is never part of the exception or of the page shown in the
browser.

One stored session belongs to one Google account. A sign-in as another account replaces the
stored tokens, scopes and profile; a refresh that answers for another account ends the session;
and when the user picks another account in the browser during `requestScopes` or while
`getTokens` recovers, nothing is stored (`requestScopes` returns `false`, `getTokens` fails with
`user_recoverable_auth`).

`signOut`, `disconnect` and a completed sign-in win over a request that is still running. A
refresh or a sign-in that they overtake stores nothing and fails: `signIn`, `requestScopes` and
`getTokens` with `failed_to_recover_auth`, `signInSilently` with `sign_in_failed`; `isSignedIn`
answers for the session that is there afterwards.

#### NOTE:
If you use this only for FirebaseAuth you don't need the code exchange since the token must be valid only when you
use the `signInWithCredentials` method.

```dart
    import 'package:flutter/material.dart';
    import 'package:google_sign_in/google_sign_in.dart';
    import 'package:google_sign_in_dartio/google_sign_in_dartio.dart';
    
    void main() {
      if (isDesktop) {
        GoogleSignInDart.register(
            clientId: <clientId>, 
            exchangeEndpoint: <endpoint>,
        );
      }
    
      runApp(MyApp());
    }
```

#### NOTE:
`GoogleSignInTokenData` exposes `serverAuthCode` field that should
contain the exchange code from the authorization request. This will
always be null when using this package because we already allow you to
provide a code exchange endpoint witch exposes the code and code
verifier in a trusted environment and encourages not to do the code
exchange on the client.

See instruction on how to [deploy a code exchange endpoint](https://github.com/long1eu/firebase_dart_sdk/tree/main/google_sign_in/google_sign_in_dartio/example/gcp).

## Setup checklist

1. A **Desktop app** OAuth client in the Google Cloud project, and its client ID.
1. `GoogleSignInDart.register(clientId: ...)` awaited before the first `GoogleSignIn` call.
1. On macOS, the `com.apple.security.network.server` and `com.apple.security.network.client`
   entitlements, so that the app may run the local server and call Google.
1. To keep users signed in for more than an hour: your own exchange endpoint, holding the
   client secret, passed as `exchangeEndpoint`.
1. `signOut` removes only this package's values from the shared preferences (keys starting with
   `DataStorage___`). A custom `Store` should do the same in `clearAll`.    
