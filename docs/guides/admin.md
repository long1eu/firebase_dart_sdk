# Admin calls: firebase_admin_sdk

This guide is for code that acts as an administrator of a Firebase project: a server, a command line
tool, a CI job, or an integration test that needs users on demand. After reading it you will know
which package to use and how the usual loop works: mint a token, sign in, verify, delete.

Use Google's official [`firebase_admin_sdk`](https://pub.dev/packages/firebase_admin_sdk) (Dart ^3.9).
This repository's own `firebase_admin_dart` is discontinued; its
[README](../../firebase_admin/firebase_admin_dart/README.md) has a migration table, and the relays in
[`examples/`](../../examples/) moved to `firebase_admin_sdk`.

**Admin credentials bypass security rules and can act as any user.** Keep them on machines you
control. Never put a service account key in an app you ship, a web page, a Flutter asset or a
repository.

## Which package

| You need | Use |
| --- | --- |
| Firebase Auth admin (custom tokens, users, custom claims, revocation, ID token checks, session cookies, email action links, tenants), App Check token checks, Firestore with admin rights, Cloud Messaging, Storage, Functions task queues, security rules | [`firebase_admin_sdk`](https://pub.dev/packages/firebase_admin_sdk) |
| Firestore with a service account, as a client (listeners, offline cache) | `cloud_firestore_dart` with `OAuthTokenProvider` (see [Servers](server.md)) |
| A raw REST call that no SDK wraps | [`googleapis`](https://pub.dev/packages/googleapis) (generated clients of every endpoint, no custom tokens and no token verification) |

What `firebase_admin_sdk` costs: `dart:io` and `dart:ffi` (no web), and `googleapis`,
`google_cloud_firestore`, `google_cloud_storage`, `pointycastle` and their dependencies.

## The loop

The common case of a test or a job: create a user, mint a custom token for it, let the client sign
in with it, verify the ID token the client gets, delete the user.

```mermaid
sequenceDiagram
    participant T as Test or job
    participant A as Auth (firebase_admin_sdk)
    participant C as Client (FirebaseUserAuth or FlutterFire)
    participant G as Firebase Auth
    T->>A: createUser, setCustomUserClaims
    A->>G: accounts (create), accounts:update (claims)
    G-->>A: the new uid
    T->>A: createCustomToken(uid)
    Note over A: RS256 with the key, or IAM signBlob, or unsigned for the emulator
    A-->>T: custom token
    T->>C: signInWithCustomToken(token)
    C->>G: accounts:signInWithCustomToken
    G-->>C: ID token with the claims
    T->>A: verifyIdToken(idToken, checkRevoked)
    Note over A: Google keys cached for max-age, then signature and claims
    A->>G: accounts:lookup (checkRevoked)
    A-->>T: DecodedIdToken
    T->>A: deleteUser(uid)
    A->>G: accounts:delete
```

In code, against the Auth emulator. `firebase_admin_sdk` uses the emulator when the environment
variable `FIREBASE_AUTH_EMULATOR_HOST` is set, so run it as
`FIREBASE_AUTH_EMULATOR_HOST=127.0.0.1:9099 dart run`:

```dart admin
import 'package:firebase_admin_sdk/auth.dart';
import 'package:firebase_admin_sdk/firebase_admin_sdk.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart';

Future<void> main() async {
  final FirebaseApp app = FirebaseApp.initializeApp(
    options: const AppOptions(projectId: 'demo-test'),
  );
  final FirebaseUserAuth client = FirebaseUserAuth(
    apiKey: 'fake-api-key',
    emulatorHost: '127.0.0.1:9099',
  );

  final UserRecord user = await app.auth().createUser(CreateRequest());
  try {
    await app.auth().setCustomUserClaims(
      user.uid,
      customUserClaims: <String, Object?>{'role': 'tester'},
    );
    await client.signInWithCustomToken(
      await app.auth().createCustomToken(user.uid),
    );
    final String idToken = (await client.getAccessToken(forceRefresh: false)).token;
    final DecodedIdToken verified = await app.auth().verifyIdToken(
      idToken,
      checkRevoked: true,
    );
    print(verified.claims['role']); // tester
  } finally {
    await app.auth().deleteUser(user.uid);
    await client.dispose();
    await app.close();
  }
}
```

With a real project, unset `FIREBASE_AUTH_EMULATOR_HOST` and give the app a credential:

```dart admin
final FirebaseApp app = FirebaseApp.initializeApp(
  options: AppOptions(
    projectId: 'my-project',
    credential: Credential.fromServiceAccount(File(keyFilePath)),
  ),
);
```

On Google Cloud, without a key: `Credential.fromApplicationDefaultCredentials()`. Custom tokens are
then signed by the IAM Credentials API (`signBlob`) as the service account of the runtime, which
needs the API enabled and the role Service Account Token Creator on itself.

## Choosing the credential

| Where the code runs | Credential | Notes |
| --- | --- | --- |
| Your machine or CI, with a key file | `Credential.fromServiceAccount(File(...))` | Keep the file out of the repository |
| Cloud Run, Cloud Functions, GKE, Compute Engine | `Credential.fromApplicationDefaultCredentials()` | No key held; one IAM request per custom token |
| A person's `gcloud auth application-default login` | `Credential.fromApplicationDefaultCredentials(serviceAccountId: ...)` | No key held; admin calls run as the person; signing as the service account needs Token Creator on it. The README of `firebase_admin_sdk` lists the extra steps for end user credentials |
| The Auth emulator | none, with `FIREBASE_AUTH_EMULATOR_HOST` set | Unsigned tokens, accepted only in this mode |

The service account needs the role Firebase Authentication Admin (`roles/firebaseauth.admin`).

## Checking App Check tokens

A backend of your own (an API, or the relay of an error reporter or of Analytics) can refuse requests that do
not come from your app: `app.appCheck().verifyToken(token)` from `package:firebase_admin_sdk/app_check.dart`
checks the `X-Firebase-AppCheck` header and returns the app id of the caller. It needs no credential: the keys
are public, fetched from the App Check JWKS and kept for six hours. It throws a `FirebaseAppCheckException`
with the code `app-check/app-check-token-expired` or `app-check/invalid-argument` for a bad token; a failed
key fetch throws a plain exception. Pass `VerifyAppCheckTokenOptions()..consume = true` for replay protection.

Two things to know about `firebase_admin_sdk` 0.5.6 before you put it in front of a server:

- Some malformed tokens make `verifyToken` and `verifyIdToken` throw a `TypeError` instead of their own
  exception: an ID token whose payload is not a JSON object, or a token whose `kid` is not a string. Code that
  answers 401 for the library's exceptions and 5xx for anything else then lets anyone cause a 5xx. Check the
  shape of the token first.
- The App Check keys are not fetched again when a token names a key that is not in the cached set. After
  Google rotates the keys, valid tokens signed with a key published within the last six hours may be refused
  until the cache runs out. It is to be reported upstream.

[`examples/relay_guard`](../../examples/relay_guard/) wraps both checks for a `package:shelf` relay: it checks
the shape of a token before the library sees it, and adds a time limit, one shared key fetch with a pause
after a failure, a project number check and a refusal to start with `FIREBASE_AUTH_EMULATOR_HOST` set.

## Pitfalls

- **`FIREBASE_AUTH_EMULATOR_HOST` turns off ID token signatures for the whole process.** Never set it
  where real tokens arrive.
- `revokeRefreshTokens` ends sessions at their next token refresh. ID tokens already issued stay
  valid for up to an hour unless the verifier passes `checkRevoked: true` or the rules compare
  `auth_time`. The cut-off has second precision.
- New custom claims reach a client only with its next ID token: call
  `getAccessToken(forceRefresh: true)` (or `getIdToken(true)` in FlutterFire) to see them at once.
- Custom claims are at most 1000 bytes and travel in every ID token.
- `getUserByEmail` throws `auth/user-not-found` for an unknown address.
