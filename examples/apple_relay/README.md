# apple_relay

The reference relay of Sign in with Apple for desktop apps and command line tools: the `https` endpoint that
`AppleWebFlow` of [`secure_flow`](../../secure_flow/secure_flow/README.md#sign-in-with-apple-through-a-relay) needs on
Windows, Linux and the command line. One `package:shelf` handler with no state and **no Firebase dependency**
([`lib/apple_relay.dart`](lib/apple_relay.dart); it needs only `shelf`, `http` and `crypto`), and a server around it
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

It answers Apple's two response modes on the same path (`/apple` by default):

- **`POST` (`response_mode=form_post`)**: what `AppleWebFlow` asks for whenever it requests `name` or `email`
  (Apple requires `form_post` then). The answer is in the body; the relay checks it and returns the form page.
- **`GET` (`response_mode=fragment`)**: what `AppleWebFlow` asks for without scopes. Apple redirects the browser to
  the return URL with the answer in the URL fragment, which browsers never send to a server. The relay returns the
  same static page to every such request; its one script (allowed by a CSP hash) reads `location.hash`, removes it
  from the address bar and the history entry (`history.replaceState`), checks the state against the same pattern,
  and posts the same fields to `http://127.0.0.1:<port>/<path>`. **The relay cannot check the token in this mode**:
  the app checks its issuer, audience, expiry and nonce, and Firebase its signature. Between Apple's redirect and the
  script, the token is in the browser's address bar (never in a request, a `Referer` or a server log); ask for a
  scope if that matters to you.

For the `POST`:

- Takes only `application/x-www-form-urlencoded`, at most 64 KiB.
- `state` must match `^([0-9]{4,5})\.([A-Za-z0-9_-]{43})\.([A-Za-z0-9_-]{43})$`, the port from 1024 to 65535. The
  target is always `http://127.0.0.1:<port>/<path>`: nothing else of the request chooses it, so it is no open
  redirect.
- Checks the ID token before it forwards anything (on by default): its RS256 signature against Apple's keys
  (`https://appleid.apple.com/auth/keys`, cached as their `Cache-Control` says; an unknown `kid` fetches them again,
  at most once a minute), `iss` is `https://appleid.apple.com`, `aud` is your Services ID, `exp` is in the future
  (60 seconds of skew). An answer with only `error` (the person cancelled) is forwarded without a token. The app
  and Firebase check the token again (and the nonce, which the relay never sees): this check is a filter, so that
  the relay forwards only real Apple tokens for your app.
- Forwards exactly `state` (the secret part only), `id_token`, `code`, `user` and `error`, each escaped for an HTML
  attribute (`&`, `"`, `'`, `<`, `>`).
- Headers, on both pages: a `Content-Security-Policy` with the hashes of its one script and one style, `form-action
  http://127.0.0.1:<port>` (`http://127.0.0.1:*` on the fragment page, whose port only the browser knows),
  `frame-ancestors 'none'`; `Cache-Control: no-store`; `Referrer-Policy: no-referrer`; `X-Content-Type-Options:
  nosniff`. Error pages never echo the request.
- **Stores nothing and logs nothing** of a request: no body, no field, no fragment, no token. The host's access log
  (time, status, client IP, user agent, path) holds no token.

## What it sees

Apple's ID token of the person (their Apple user id, email or private relay email, and the hashed nonce), the
authorization code (single use, five minutes), on a first sign-in the `user` JSON with their name and email, and the
state. It does **not** see the raw nonce, so the token cannot sign in to your Firebase project, and it cannot use the
code (the exchange needs your Apple private key, which only the Firebase console holds). A compromise of the relay
exposes personal data, not access. If another backend of yours accepts Apple ID tokens for the same Services ID
without checking a nonce, a leaked token would work there: check nonces everywhere.

## Host it on its own origin

The app's listener accepts forms whose `Origin` is the relay's origin. Give the relay a host that serves nothing
else (`apple-relay.example.com`, or the `run.app` address of its own Cloud Run service), not a path of your web
site: any page on that origin, or a script injected into one, could post to the listener.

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
docker build -t apple-relay examples/apple_relay
docker run -p 8080:8080 -e APPLE_SERVICES_ID=com.example.app.web apple-relay
```

The [`Dockerfile`](Dockerfile) compiles [`bin/server.dart`](bin/server.dart) to a native binary on an empty image. It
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
cd examples/apple_relay_firebase
echo 'APPLE_SERVICES_ID=com.example.app.web' > .env
firebase deploy --only functions --project my-project
```

`APPLE_SERVICES_ID` is a deploy parameter: without it in `.env` the CLI asks for it, and `firebase deploy
--non-interactive` refuses to deploy. The path is `/apple` unless `.env` also sets `APPLE_RELAY_PATH` (a plain
variable). The package has `build_runner` as a dev dependency because the CLI runs it to build the function.

Its `firebase.json` names that directory as the source (`"runtime": "dart3"`). The CLI compiles `bin/server.dart` on
your machine and deploys it as the Cloud Run function `applerelay`, which anyone may call (`Invoker.public()`).
`firebase emulators:start --only functions` runs it locally.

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
      {"source": "/apple", "run": {"serviceId": "applerelay", "region": "us-central1"}}
    ]
  }
}
```

The service id is the function's name; check it on the Cloud Run page. Avoid paths under `/__/`, which Hosting keeps
for itself.

### 3b. Cloud Run directly

```sh
gcloud run deploy apple-relay \
  --project my-project --region us-central1 \
  --source examples/apple_relay \
  --allow-unauthenticated \
  --set-env-vars APPLE_SERVICES_ID=com.example.app.web \
  --cpu 1 --memory 256Mi --min-instances 0 --max-instances 2
```

`--source` builds the same [`Dockerfile`](Dockerfile). Give it its host with a Cloud Run domain mapping or a load
balancer for `apple-relay.example.com`, use its `run.app` address as the host, or put the Hosting rewrite above in
front of it (`"serviceId": "apple-relay"`).

### Optional: the fragment page on a static host

The `GET` page is also a file, [`static/apple/index.html`](static/apple/index.html) (a test keeps it equal to what
the relay serves). A sign-in without scopes needs nothing else, so a static `https` host can serve that file at the
return URL instead of the relay. It carries its content security policy and `no-referrer` in `<meta>` tags; set
`Cache-Control: no-store`, `X-Content-Type-Options: nosniff` and `frame-ancestors 'none'` (or `X-Frame-Options:
DENY`) in the host's headers. This works only for sign-ins without scopes: with `name` or `email` Apple posts to the
return URL, which a static file cannot receive, so those need the relay. It is a variant, not the default.

### 4. Check it

`curl -i -X POST https://apple-relay.example.com/apple` answers `400` with no echo, a `PUT` `405`, and a `GET` the
fragment page (`200`, with the headers above).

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
`test/relay_test.dart` show what each rule refuses (the fragment script runs there in a fake DOM under Node.js, when
Node.js is installed).
