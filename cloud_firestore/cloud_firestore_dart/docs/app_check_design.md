# App Check

Firestore sends an App Check token in the `x-firebase-appcheck` metadata header of every RPC when the app has an
App Check source. Without one nothing changes: no header, no extra requests. This package contains only the plumbing;
it does not attest a device. Reference: Android SDK `ff414cb2c` (AppCheck integration), `3e5cd47` (rename only).

## Usage

Implement `InternalAppCheckTokenProvider` (from `firebase_app_dart/lib/src/internal`, re-exported by `firebase_app_dart`):

```dart
class MyAppCheck implements InternalAppCheckTokenProvider {
  @override
  Future<AppCheckTokenResult> getToken({required bool forceRefresh}) async { ... }

  @override
  Stream<AppCheckTokenResult> get onTokenChanged => ...;
}

app.appCheckProvider = MyAppCheck();            // or PlatformDependencies.appCheckProvider
final firestore = Firestore.getInstance(app);
```

Firestore reads `app.appCheckProvider` at each request, from the `FirebaseApp` object the instance was made with
(never by name), so it may be set, replaced or removed after the instance is created. The internal
`FirestoreInternal.newInstance(..., appCheckProvider:)` accepts one explicitly; it wins over the app's and is never
re-read. Lite has no explicit parameter.

## Behaviour (same as upstream)

* `AppCheckTokenResult` carries a token and an optional error. A result with an error but a non-empty (placeholder)
  token is logged and the token is still sent; the backend rejects it. An empty token sends no header.
* If `getToken` itself throws, or does not answer within 10 s, the request goes out without the header and a
  warning names the error's runtime type (never its text). This is the repository's contract S3, not upstream's:
  Android fails the call.
* An app without a provider, a deleted app, a provider that outlived its host, or a closed instance: no header, and
  no provider is called. A token whose source changed, or whose app was deleted, while it was fetched is dropped.
* A request with a token over a connection without TLS to a host that is not this machine logs one warning per
  instance.
* Auth and App Check tokens are fetched concurrently; an auth error wins.
* When the backend answers `UNAUTHENTICATED`, `ChannelOptionsProvider.invalidateToken()` invalidates both providers:
  the next request calls `getToken(forceRefresh: true)` once.
* `onTokenChanged` is not subscribed. Streams are not restarted when the provider or its token changes (Android's
  behaviour; JS restarts them): an open listen or write stream keeps the token it opened with until it reconnects.

## Where it lives

* `firebase_app_dart/lib/src/internal/app_check.dart`: the interface and result.
* `firebase_app_dart`: `FirebaseApp.appCheckProvider`, `PlatformDependencies.appCheckProvider`.
* `auth/app_check_token_provider.dart`: the wrapper that resolves the source per request, bounds the call, maps the
  result and keeps the `forceRefresh` flag.
* `remote/clear_text_token_warning.dart` and `util/loopback.dart` (a copy of the transport's `isLoopbackHost`): the
  warning for tokens in clear text.
* `remote/firestore_call_credentials.dart` sets the header; `remote/datastore/channel_options_provider.dart` passes the
  provider in and forwards `invalidateToken()`; `Datastore`, `core/FirestoreClient`, `Firestore` thread it through.

## Tests

`test/unit/firebase/firestore/auth/app_check_token_provider_test.dart` (fake provider): header present/absent,
empty token, error result, throwing provider, refresh after invalidate, no change subscription.
`app_check_per_request_test.dart`: the per-request read through `instanceFor`, the explicit parameter, the swap and
race rules, deleted apps, hosts, close, streams, the 10 s bound and the logs. `app_check_real_stack_test.dart`:
`firebase_app_check_dart` with its debug provider against an in-process server. `lite/lite_app_check_test.dart` and
`remote/clear_text_token_warning_test.dart`. The emulator ignores
the header, so enforcement can only be verified against a real project.
