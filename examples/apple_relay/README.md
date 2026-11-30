# apple_relay

The reference relay of Sign in with Apple for desktop apps and command line tools: the `https` endpoint that
`AppleWebFlow` of [`secure_flow`](../../secure_flow/secure_flow/README.md#sign-in-with-apple-through-a-relay) needs on
Windows, Linux and the command line. One `package:shelf` handler with no state and **no Firebase dependency**
([`lib/apple_relay.dart`](lib/apple_relay.dart); it needs only `shelf`, `http`, `crypto` and `secure_flow`, whose
`verifyRs256Jwt` checks the token's signature and which has no dependencies itself), and a server around it
([`bin/server.dart`](bin/server.dart)) with a [`Dockerfile`](Dockerfile): it runs on any `https` host (Cloud Run, Fly,
a VPS, ...). For Firebase users, [`../apple_relay_firebase`](../apple_relay_firebase/) is an optional thin wrapper that
deploys the same handler as a Cloud Functions for Firebase function in Dart.

Apple sends its answer only to an `https` URL on a domain registered with your Services ID, never to
`127.0.0.1`. The relay receives it there and answers with a page whose form, submitted at once by a script (a
**Return to the app** button is the fallback), posts the same fields to the app's one-shot listener at
`http://127.0.0.1:<port>/<path>`. No token is ever put in a URL.

```
app (127.0.0.1:P/R) ── opens ──▶ appleid.apple.com/auth/authorize?state=P.R.S&nonce=<hash>&response_mode=form_post
Apple ── POST id_token, code, state, user ──▶ relay (https://<relay host>/apple)
relay ── 200: <form method=post action=http://127.0.0.1:P/R> state=S, id_token, code, user ──▶ browser ──▶ app
```

## What it does

It takes Apple's `form_post` (which `AppleWebFlow` always asks for) on one path, `/apple` by default:

- Takes only `POST`; any other method (a `GET` too) gets a 405, another path a 404, with the same headers and a page
  that does not echo the request.
- Takes only `application/x-www-form-urlencoded`, at most 64 KiB, that arrives within 30 seconds (408): Apple's form
  is a few KiB, so a phone at 140 bytes a second still makes it.
- Ends every connection, so that a client that stalls cannot hold one ([`lib/serve.dart`](lib/serve.dart)): 10
  seconds (up to 20) for the header, 60 for the request, and then 60 for the client to take the answer, which nothing
  else cuts once it was started. A refusal waits for the body it does not want for 2 seconds at most, and stays
  2 more after it unless the client finished its body. Every answer closes its connection. That is
  `bin/server.dart`; on the functions runtime (below) only the limits of the body and of a refusal hold, for the
  requests that reach the relay.
- `state` must match `^([0-9]{4,5})\.([A-Za-z0-9_-]{43})\.([A-Za-z0-9_-]{43})$`, the port from 1024 to 65535. The
  target is always `http://127.0.0.1:<port>/<path>`: nothing else of the request chooses it, so it is no open
  redirect.
- Checks the ID token before it forwards anything (on by default): its RS256 signature against Apple's keys
  (`https://appleid.apple.com/auth/keys`, cached as their `Cache-Control` says, for 5 minutes at least and a day at
  most; an unknown `kid` fetches them again,
  at most once a minute; a key under 2048 bits or with another exponent than 65537 is refused), `iss` is
  `https://appleid.apple.com`, `aud` is your Services ID, `exp` is in the future
  (60 seconds of skew). An answer with only `error` (the person cancelled) is forwarded without a token. The app
  and Firebase check the token again (and the nonce, which the relay never sees): this check is a filter, so that
  the relay forwards only real Apple tokens for your app.
- Forwards exactly `state` (the secret part only), `id_token`, `code`, `user` and `error`, each escaped for an HTML
  attribute (`&`, `"`, `'`, `<`, `>`).
- Headers, on every page: a `Content-Security-Policy` (on the form page with the hashes of its one script and one
  style, and `form-action http://127.0.0.1:<port>`; `base-uri 'none'`, `frame-ancestors 'none'`);
  `X-Frame-Options: DENY`; `Cache-Control: no-store`; `X-Content-Type-Options: nosniff`; `Referrer-Policy:
  origin` on the form page and `no-referrer` on the others. Measured in Chrome for this form (https page to
  `http://127.0.0.1`, a top-level navigation): under `no-referrer` and the `strict-*` policies the browser treats the
  step to http loopback as a downgrade and sends `Origin: null`, which the app's listener refuses; `origin` sends the
  relay's origin and nothing more; `unsafe-url` would put the full URL in the `Referer`. The page's URL holds no token
  anyway. Error pages never echo the request.
- **Stores nothing and logs nothing** of a request: no body, no field, no token. The host's access log
  (time, status, client IP, user agent, path) holds no token.

## What it sees

Apple's ID token of the person (their Apple user id, email or private relay email, and the hashed nonce), the
authorization code (single use, five minutes), on a first sign-in the `user` JSON with their name and email, and the
state. It does **not** see the raw nonce, so the token cannot sign in to your Firebase project, and it cannot use the
code (the exchange needs your Apple private key, which only the Firebase console holds). A relay that only
leaks what it sees exposes personal data. A relay that is compromised can do more: it can swap the answer for one of
an attacker's Apple account, so that the app signs in to that account, or, in a link, adds the attacker's identity to
the person's account (see "The relay is trusted for integrity" in the `secure_flow` README). Guard its deploy rights
like those of the app. If another backend of yours accepts Apple ID tokens for the same Services ID
without checking a nonce, a leaked token would work there: check nonces everywhere.

## Host it on its own origin

The app's listener accepts forms whose `Origin` is the relay's origin. Give the relay a host that serves nothing
else (`apple-relay.example.com`, or the `run.app` address of its own Cloud Run service), not a path of your web
site: any page on that origin, or a script injected into one, could post to the listener.

A function has two addresses. `https://<region>-<project>.cloudfunctions.net/<name>` is an origin it shares with
every other function of the project at that address, so do not use it as the relay's host: the listener would take
forms from any of them. Its `run.app` address is its own, and so is a Hosting site that serves only the relay (below).

## Configuration

| Variable | Meaning |
| --- | --- |
| `APPLE_SERVICES_ID` | Required. Your Services ID (the `client_id` and the `aud` of the tokens). |
| `APPLE_RELAY_PATH` | The path of the return URL; `/apple` by default. |
| `APPLE_RELAY_VERIFY_TOKENS` | `false` turns the token check off (`bin/server.dart` only). **For debugging only.** |
| `PORT` | The port to listen on; 8080 by default (Cloud Run sets it). |

```sh
cd examples/apple_relay
dart test
APPLE_SERVICES_ID=com.example.app.web dart run bin/server.dart
```

## Deploy it

The placeholders: `com.example.app.web` (your Services ID), `apple-relay.example.com` (the relay's host),
`my-project` (your Firebase project), `my-project-apple` (a Hosting site of its own), `us-central1` (a region).

### 1. Apple Developer account

You need the Apple Developer Program, and a primary App ID (iOS or macOS) with Sign in with Apple enabled.

1. Certificates, Identifiers & Profiles, Identifiers, **+**, **Services IDs**. Description of your choice,
   identifier `com.example.app.web`.
2. Enable **Sign in with Apple** on it, **Configure**: the primary App ID, and under **Website URLs**:
   - Domains and Subdomains: `apple-relay.example.com`
   - Return URLs: `https://apple-relay.example.com/apple` (exactly the relay's URL and path; no trailing `/`).

   Keep the URLs of Firebase's own handler there too if your web app uses it: a Services ID holds many. No file has
   to be uploaded to the domain.
3. Save. Apple's key (Keys, Sign in with Apple) is needed only for revocation, and goes into the Firebase console,
   never into the relay or the app.

### 2. Firebase Authentication (when the app signs in to Firebase)

Authentication, Sign-in method, **Apple**: enable it, and set the **Services ID** to `com.example.app.web` (Firebase
accepts ID tokens whose audience is this id). For `revokeToken`, fill in the OAuth code flow configuration (team ID,
key ID, private key). For the native sheet on iOS and macOS, the app's bundle ID must be among the provider's bundle
IDs too.

### 3. Any https host: the container

The relay is one process with no state and no secret: build the image and run it behind TLS anywhere.

```sh
# From the root of the repository: the relay takes secure_flow from the directory next to it.
docker build -f examples/apple_relay/Dockerfile -t apple-relay .
docker run -p 8080:8080 -e APPLE_SERVICES_ID=com.example.app.web apple-relay
```

The [`Dockerfile`](Dockerfile) compiles [`bin/server.dart`](bin/server.dart) to a native binary on an empty image;
[`Dockerfile.dockerignore`](Dockerfile.dockerignore) limits the build context to the two packages. Only BuildKit
(the default builder since Docker 23) reads that file: another builder, `gcloud builds submit` among them, sends the
whole repository as the context; the image is the same, the upload is larger. It
listens on `$PORT` (8080 by default). Put it behind your host's TLS at `https://apple-relay.example.com`, on a host
name of its own, and allow requests without credentials (Apple and the person's browser come without any).

### 3a. Firebase Hosting and a Dart function (experimental)

For a Firebase project, [`../apple_relay_firebase`](../apple_relay_firebase/) deploys the same handler as a Cloud
Functions for Firebase HTTP function in Dart (`onRequest`, named `applerelay`). It is a separate package so that the
relay never depends on Firebase.

**Dart in Cloud Functions for Firebase is experimental**: it needs the Firebase CLI 15.15.0 or later with the
`dartfunctions` experiment turned on, Dart 3.11 or later, and the Blaze plan. Only HTTP (`onRequest`) and callable
functions deploy; the Firebase console does not list Dart functions yet (the Google Cloud console's Cloud Run page
does), and the feature may change without notice. See
[Get started with Dart](https://firebase.google.com/docs/functions/start-dart).

```sh
firebase --version                       # 15.15.0 or later
firebase experiments:enable dartfunctions
gcloud iam service-accounts create apple-relay --project my-project   # the relay's own account; give it no role
cd examples/apple_relay_firebase
echo 'APPLE_SERVICES_ID=com.example.app.web' > .env
date > .deploy_nonce                     # a bare deploy is refused: for an update, close the function first (below)
RELAY_DEPLOY_NONCE="$(cat .deploy_nonce)" firebase deploy --only functions --project my-project
```

`APPLE_SERVICES_ID` is a deploy parameter: without it in `.env` the CLI asks for it, and `firebase deploy
--non-interactive` refuses to deploy. The path is `/apple` unless `.env` also sets `APPLE_RELAY_PATH` (a plain
variable). The package has `build_runner` as a dev dependency because the CLI runs it to build the function.

Its `firebase.json` names that directory as the source (`"runtime": "dart3"`). The CLI compiles `bin/server.dart` on
your machine and deploys it as the Cloud Run function `applerelay` in `europe-west1`, under the account
`apple-relay@my-project.iam.gserviceaccount.com`. It ends at start when `APPLE_SERVICES_ID` is missing.
`firebase emulators:start --only functions` runs it locally.

**A deploy never opens it** (`Invoker.private()`): it answers 403 to everyone without a role until you open it, once
you have checked what was deployed. Apple and the person's browser call it without credentials, so it has to be open
to work:

```sh
gcloud run services add-iam-policy-binding applerelay --project my-project --region europe-west1 \
  --member allUsers --role roles/run.invoker
```

`remove-iam-policy-binding` with the same arguments closes it. Close it **before** you deploy an update, and open it
again after its check: the CLI replaces the code first and closes the function only after that. An IAM change can
take ten minutes or more to reach every front end, so one 403 does not prove it closed. To stop it at once, delete
the service.

Give it its own origin with a Hosting site that serves nothing else (not the site of your web app): create the site
(`firebase hosting:sites:create my-project-apple`), connect `apple-relay.example.com` to it in the console (or use
`my-project-apple.web.app` itself as the relay's host), and deploy a `firebase.json` with a rewrite to the
function's Cloud Run service, the form the Dart SDK's own Hosting example uses:

```json
{
  "hosting": {
    "site": "my-project-apple",
    "public": "public",
    "rewrites": [
      {"source": "/apple", "run": {"serviceId": "applerelay", "region": "europe-west1"}}
    ]
  }
}
```

The service id is the function's name; check it on the Cloud Run page. Avoid paths under `/__/`, which Hosting keeps
for itself.

### 3b. Cloud Run directly

```sh
# From the root of the repository; the image goes to an Artifact Registry repository of the project.
docker build -f examples/apple_relay/Dockerfile -t us-central1-docker.pkg.dev/my-project/<repo>/apple-relay .
docker push us-central1-docker.pkg.dev/my-project/<repo>/apple-relay
gcloud run deploy apple-relay \
  --project my-project --region us-central1 \
  --image us-central1-docker.pkg.dev/my-project/<repo>/apple-relay \
  --allow-unauthenticated \
  --set-env-vars APPLE_SERVICES_ID=com.example.app.web \
  --cpu 1 --memory 256Mi --min-instances 0 --max-instances 2
```

It is the image of the [`Dockerfile`](Dockerfile) above (`gcloud run deploy --source` cannot build it: its build
context is one directory, and the relay needs `secure_flow` from the repository). Give it its host with a Cloud Run
domain mapping or a load balancer for `apple-relay.example.com`, use its `run.app` address as the host, or put the Hosting rewrite above in
front of it (`"serviceId": "apple-relay"`).

### 4. Check it

`curl -i -X POST https://apple-relay.example.com/apple` answers `400` with no echo, and a `GET` `405`, both with the
headers above.

### 5. The app

```dart
final AppleRelay relay = AppleRelay(
  servicesId: 'com.example.app.web',
  returnUrl: Uri.parse('https://apple-relay.example.com/apple'),
);
// Apple's token, for the app to use as it likes:
final AppleWebResult result = await AppleWebFlow(relay: relay, hashedNonce: hashedNonce).run();
// Or, with firebase_auth_providers_dart, a Firebase sign-in:
await auth.signInWithApple(relay: relay);
```

`tool/verify_production_secure_flow` (check `apple-web`) runs a real sign-in through your relay.

## Another relay

A relay written for another host must follow the same rules: the README of `secure_flow` lists them. The tests in
`test/relay_test.dart` show what each rule refuses; `test/server_test.dart` runs `bin/server.dart` and checks that it
writes nothing but its start line.
