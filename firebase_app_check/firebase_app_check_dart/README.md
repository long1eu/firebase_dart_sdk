# firebase_app_check_dart

An unofficial pure-Dart client of Firebase App Check. It gets App Check tokens, caches them, replaces them before they
expire, and hands them to the other Firebase clients of this repository through the `FirebaseApp`. It is meant for
programs the official SDKs do not cover: Linux and Windows desktop apps, command-line tools, Dart servers and web
apps. It runs on the Dart VM and in the browser (dart2js and dart2wasm).

**Status: first release.** The
[App Check guide](../../docs/guides/app_check.md) covers setup step by step, the comparison with the official SDKs is
in [docs/app_check_parity.md](../../docs/app_check_parity.md), and the reasons for each choice are in
[docs/app_check_decisions.md](../../docs/app_check_decisions.md).

There are three providers:

- **Debug**: exchanges a debug token, which you register in the Firebase console, for App Check tokens.
- **Custom**: calls a function of your app, usually one that asks your own server for a token.
- **reCAPTCHA Enterprise**, on web pages only: exchanges a reCAPTCHA Enterprise token of the page. Not yet verified
  against Google with a real key; see [its section](#the-recaptcha-enterprise-provider-web).

There is no reCAPTCHA v3 provider and no native attestation (Play Integrity, App Attest, DeviceCheck). On Android, iOS
and macOS use FlutterFire's `firebase_app_check`. A FlutterFire adapter for Linux and Windows,
`firebase_app_check_dart_platform`, is planned and not part of this release.

## Install

```yaml
dependencies:
  firebase_app_check_dart: ^0.1.0
  firebase_app_dart: ^0.2.4
```

## Use

Create `FirebaseAppCheck` **before** Auth and Database. Those two read the app's provider when they are created and
keep it; one created earlier sends no App Check token and reports nothing, until it is created again. Firestore,
Storage, Analytics and Error Reporting read the provider at each request, as do the clients of Firebase products added
later that use the shared token helper; they have no such order. A Firestore listener opened before App Check keeps its
stream without the token until the stream reconnects.

```dart
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

Future<void> main() async {
  final FirebaseApp app = await Firebase.initializeApp(
    options: const FirebaseOptions(
      apiKey: 'AIzaXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX',
      appId: '1:1234567890:web:0123456789abcdef',
      projectId: 'my-project',
    ),
  );
  final FirebaseAppCheck appCheck = FirebaseAppCheck(
    app,
    provider: DebugAppCheckProvider.fromProcessEnvironment(),
    logger: (AppCheckLogLevel level, String message) => print('[${level.name}] $message'),
  );
  final AppCheckToken token = await appCheck.getToken();
  print('token of ${token.token.length} characters, expires ${token.expireTime}');
  await appCheck.close();
}
```

The constructor reads and sends nothing. By default the instance installs itself as `app.appCheckProvider`, so the
clients created afterwards send the token without further code; `install: false` leaves the app alone.

## The debug provider

A debug token is a version 4 UUID that you register for your app in the Firebase console (App Check, Apps, Manage debug
tokens). Whoever holds it gets App Check tokens for that app until you delete it, so it is a **secret**:

- Do not ship it in an app that other people run. The Dart package does not detect a release build, because servers
  and tools use debug tokens on purpose. For apps you distribute, use a custom provider backed by your own server, or
  FlutterFire's native providers on mobile.
- `DebugAppCheckProvider(debugToken: …)` takes it from the constructor; nothing else is read. There is no global switch,
  no page variable and the Firebase CLI's configuration file is not read.
- On the VM, `DebugAppCheckProvider.fromProcessEnvironment()` reads the variable `FIREBASE_APPCHECK_DEBUG_TOKEN` (or the
  one named by its `name` argument) from the process environment when it is called, not a `-D`/`--dart-define` value. When it is unset, empty or not a version 4 UUID it throws a `FormatException`
  that names the variable, never its value. On the web, which has no environment, it throws an `UnsupportedError`.
- `DebugAppCheckProvider.generateDebugToken()` returns a new random UUID for you to register. The package never logs
  or stores it, and nothing prints it for you.
- Pass a `logger` while developing. Without one the package prints and logs nothing. With one it writes a warning that
  a debug provider is in use, a debug line for each token the refresher receives (with auto-refresh on), a warning for
  each failed session request, a warning once per window when the gate pauses requests, a warning when a closed
  instance's services keep asking, a warning once per operation when the store fails (the package carries on in
  memory) and an info line once per reason when a stored record is ignored. No line ever contains a token, the API key
  or a response body.

```dart
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';

final String debugToken = DebugAppCheckProvider.generateDebugToken();
```

A web app has no environment: pass the token to the constructor. A token given through `--dart-define` is compiled into
the JavaScript file, so such a build must never be deployed.

## The reCAPTCHA Enterprise provider (web)

On a web page, `RecaptchaEnterpriseAppCheckProvider` gets a reCAPTCHA Enterprise token from Google's script in the
page and exchanges it for an App Check token. It needs a score-based reCAPTCHA Enterprise site key that is registered
for your web app in the Firebase console (App Check, Apps). The site key is public: it is not a secret.

```dart
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';

final FirebaseAppCheck appCheck = FirebaseAppCheck(
  app,
  provider: RecaptchaEnterpriseAppCheckProvider(siteKey: '6LcXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXXX'),
);
```

- **Web pages only.** Off the web, and in a web worker, the constructor throws an `UnsupportedError`: use a debug or
  a custom provider there. A malformed site key is an `ArgumentError` that does not repeat the value.
- **Not verified against Google yet.** The provider is tested against a fake `grecaptcha` and a scripted exchange. The
  checks with a real key (a real exchange, a refused one, the time to the first token, two keys on one page, a page
  with the content security policy below) are still to be done; until then treat it as a preview.
- Nothing is loaded when the provider or `FirebaseAppCheck` is created. Google's script
  (`https://www.google.com/recaptcha/enterprise.js`) is added to the page at the first token request. While the
  checks work it is loaded once per site key. After a check that reCAPTCHA refused, the next attempt loads the
  script again; the script element of the earlier load is removed first, so the page holds at most one script
  element of this package per site key (Google's own loader adds one more element of its own on each retry after a refused check). Every App Check token uses a
  new reCAPTCHA token with the action `fire_app_check`, as the official JS SDK.
- One token request has 7 seconds for the script, the reCAPTCHA token and the exchange together. A script that is
  still loading when the time ends keeps loading (for up to 30 seconds), so a later request finds it. On a slow first
  load the first request can fail with `recaptcha-error`; the automatic refresh and the next request try again.
- A failure of the reCAPTCHA step is `recaptcha-error`. The message says which step failed and nothing else; no token
  is requested from the server, and there is never a fallback to another provider. These failures count on the same
  gate as an unreachable server (waits up to 5 minutes); a refused exchange (a low score, an unregistered key) waits
  up to 4 hours.
- **There is no debug mode switch.** The official JS SDK replaces the reCAPTCHA provider by a debug token when the
  page sets `self.FIREBASE_APPCHECK_DEBUG_TOKEN`. This package reads no page variable: for local development or
  tests, give `FirebaseAppCheck` a `DebugAppCheckProvider` in that build, and never deploy that build.
- Google's script shows the reCAPTCHA badge on the page. Google allows hiding it (`.grecaptcha-badge { visibility:
  hidden; }`) only when the page shows the reCAPTCHA notice with links to Google's Privacy Policy and Terms of Service
  instead; see "I'd like to hide the reCAPTCHA badge" in Google's reCAPTCHA FAQ.

### Content security policy

A page with a content security policy must allow:

```
script-src  https://www.google.com/recaptcha/ https://www.gstatic.com/recaptcha/
frame-src   https://www.google.com/recaptcha/ https://recaptcha.google.com/recaptcha/
connect-src https://firebaseappcheck.googleapis.com
```

This is Google's published list for reCAPTCHA plus the exchange host; it has not been checked yet on a page that
enforces it. A policy that blocks the script gives `recaptcha-error`. Two kinds of page are **not supported**, and get
`recaptcha-error` for every token:

- a nonce-only `script-src` without `'strict-dynamic'`: the script element is created at run time and carries no nonce;
- a page that enforces Trusted Types (`require-trusted-types-for 'script'`).

## The custom provider

```dart
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';

Future<String> mintTokenOnMyServer({required bool limitedUse}) async {
  // Ask your own server; it decides who gets a token.
  return 'a-token-from-your-server';
}

final FirebaseAppCheck appCheck = FirebaseAppCheck(
  app,
  provider: CustomAppCheckProvider(
    getToken: (AppCheckTokenRequest request) async {
      final String token = await mintTokenOnMyServer(limitedUse: request.limitedUse);
      return AppCheckToken(
        token: token,
        expireTime: DateTime.now().toUtc().add(const Duration(hours: 1)),
      );
    },
  ),
);
```

- The callback gets an `AppCheckTokenRequest` for every exchange. `request.limitedUse` is true for
  `getLimitedUseToken()`: mint a token for one use. `request.forceRefresh` is true when a service says the backend
  refused the previous token: return a different one. A callback that returns the token it was asked to replace gets a
  `provider-error`, and so does one that answers a limited-use request with the session token, or a session request
  with a limited-use token it gave before (one of the last 16 that have not expired). New request fields can be
  added later without breaking a callback.
- It is not called while a gate window is open (after a failure, calls fail with `throttled` until the window ends).
- It has 7 seconds. After that the call fails with `provider-timeout`, but a **late answer to a session request is
  kept**: a valid token becomes the session token and is announced. A late answer to a limited-use request is dropped.
- The token must be 1 to 8192 characters from U+0021 to U+007E (printable ASCII without space) and expire at least 60 seconds from now; an expiry more than
  7 days away counts as 7 days. The package does not read the JWT.

## Limited-use tokens

`getLimitedUseToken()` makes a new exchange on every call and returns a token meant to be consumed once by a backend
with replay protection. It is never cached, never shared between callers and never announced on `onTokenChange`.
Each call costs one exchange; do not call it in a loop.

```dart
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';

final AppCheckToken limitedUse = await appCheck.getLimitedUseToken();
```

## Refresh, `close()` and the process

- The session token is reused while it has more than `min(5 minutes, lifetime / 2)` left. Concurrent calls share one
  exchange.
- Auto-refresh is on by default and starts with the first token: about 35 minutes after a one-hour token was issued
  the instance gets a new one. `autoRefresh: false`, or `appCheck.autoRefresh = false` later, turns it off.
- `onTokenChange` emits each new session token. It does not replay to a new listener and never emits an error.
- **An instance that holds a token keeps a timer, so the process does not exit until `close()` is called.** A
  command-line tool calls `close()` when done, or passes `autoRefresh: false`. After `close()`, services created
  earlier send no App Check header until a new `FirebaseAppCheck` with `install: true` is created for the same app.
- An idle process with auto-refresh on spends one exchange per refresh, every 35 minutes for a one-hour token.

## Errors

A failed public call throws `FirebaseAppCheckException` (plugin `firebase_app_check`, kebab-case `code`, a fixed
`message`). Server text and the cause are in fields (`serverMessage`, `cause`), never in the message. A token is never
in a message, a `toString` or a log line.

| Code | When |
|---|---|
| `fetch-network-error` | The exchange could not be sent or read (a refused redirect included). |
| `fetch-timeout` | No complete response in 7 seconds. |
| `fetch-status-error` | The server answered with a status other than 200 (`httpStatus`, `serverStatus`, `serverMessage`). |
| `fetch-parse-error` | A 200 whose body is oversized, not JSON, has no valid token or has an invalid `ttl`. |
| `throttled` | A gate refused the call after a failure (`retryAfter`; it can be null on the `fetch-*` and `provider-*` codes when an older exchange's failure was ignored). |
| `provider-error` | The custom callback threw or broke a rule (`cause`). |
| `provider-timeout` | The custom callback did not answer in 7 seconds. |
| `recaptcha-error` | The reCAPTCHA Enterprise provider got no reCAPTCHA token: the script did not load, reCAPTCHA refused, the token was unusable, or the 7 seconds ended. Nothing was sent to the App Check server. |
| `app-check-closed` | A call that was still waiting when `close()` ran. A call made after `close()` throws a `StateError` instead; `isClosed` tells. |

With a debug or a reCAPTCHA Enterprise provider, a missing, empty or malformed API key, app id or project id is an `ArgumentError` in the
`FirebaseAppCheck` constructor (it names the option, never the value), so a configuration mistake fails at startup and
not at the first token. A custom provider needs none of the three. `FirebaseAppCheckException.errorCode` gives the code as an `AppCheckErrorCode` value to `switch` on.

## Persistence

Without a `store` the token lives in memory: every process start and every page load costs one exchange, and every
browser tab holds its own token. With a `store` the session token survives a restart and is shared by the tabs of a
web origin. The store is a `KeyValueStore` of `firebase_installations_dart`, whose type and `MemoryKeyValueStore` this
package re-exports:

| Platform | Store |
|---|---|
| Dart VM | `FileKeyValueStore` from `package:firebase_installations_dart/io.dart` |
| Browser | `IndexedDbKeyValueStore` from `package:firebase_installations_dart/web.dart` |
| Tests, or no persistence | `MemoryKeyValueStore` |

Only the session token is stored (its token string, issue time and lifetime), under a key made from the app. Limited-use
tokens, debug tokens and the rate-control state are never written. The record is **not encrypted**: other processes of
the same user on a desktop, and every script of a web origin, can read it. A pure-Dart app that also uses Installations
passes both the same store object, because one process owns a file store's directory.

## Limits

- Only the debug and custom providers exist. On a desktop or a server nothing else can.
- A debug token is a shared secret; see above.
- Rate control is forgotten at restart. A misconfigured app (a wrong app id, an unregistered debug token) sends one
  refused exchange per process start or page load; nothing here bounds a restart loop.
- After repeated refusals an instance waits up to 4 hours between attempts, also after the cause was fixed on the
  server. Closing the instance and creating a new one starts open.
- Against a backend that refuses every token while services keep forcing a refresh, an instance exchanges once per 30
  seconds: 2 880 exchanges a day.
- On Linux and macOS a file store's lock does not separate isolates. A second isolate of one process passes
  `store: MemoryKeyValueStore()` or its own directory.
- Token strings longer than 8192 characters are refused. A token lifetime under 60 seconds is refused.

## Emulators

The Firebase CLI has no App Check emulator. A program that talks only to the emulators should create no
`FirebaseAppCheck`, or use a `CustomAppCheckProvider` that returns a fixed string: a debug provider calls the real
exchange endpoint. A fixed-string callback answers a forced refresh with the same token, which is a `provider-error`:
a direct `getToken(forceRefresh: true)` throws it, while a service that reads the token through the app's provider keeps
using the cached token as long as it is usable. `getLimitedUseToken()` is a `provider-error` too once that string is
the session token.

## Restricted API keys

A debug or reCAPTCHA Enterprise exchange sends the API key of the app in the `X-Goog-Api-Key` header. An API key limited to an Android or Apple app works when the app's `FirebaseOptions` name it: [guide](https://github.com/long1eu/firebase_dart_sdk/blob/main/docs/guides/api_keys.md).
On Linux, Windows and servers use a key limited by API only, or a custom provider, which needs no API key.

## What is not here

- reCAPTCHA v3 on the web: later. reCAPTCHA Enterprise off the web: not possible in pure Dart.
- Play Integrity, App Attest and DeviceCheck: not planned.
- gRPC: the exchange is a plain HTTPS request.
- The FlutterFire bridge: `firebase_app_check_dart_platform`, planned.

Examples are in [example/](example/): `main.dart` is the one pub.dev shows; the others cover the debug provider,
limited-use tokens and a custom provider that asks an HTTP endpoint.
