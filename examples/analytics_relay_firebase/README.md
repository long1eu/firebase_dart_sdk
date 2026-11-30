# analytics_relay_firebase

An optional wrapper that deploys [`examples/analytics_relay`](../analytics_relay/) as a Cloud Functions for Firebase HTTP function in
Dart, named `analyticsrelay`. The relay and the checks of [`relay_guard`](../relay_guard/) are used as they are; this package adds
`package:firebase_functions` (0.8.0, exactly) and the settings of the function.

**Dart in Cloud Functions for Firebase is experimental.** It needs the Firebase CLI with the `dartfunctions`
experiment (tried with 15.37.0), Dart 3.11 or later, and the Blaze plan.

## What it enforces

- **App Check is always required**, and no variable turns it off (`REQUIRE_APP_CHECK` is not read). **A signed-in user
  is required too** (an ID token), unless `REQUIRE_USER=false`.
- **Without its configuration it never listens.** A missing or wrong setting, or `FIREBASE_AUTH_EMULATOR_HOST`
  (unsigned ID tokens), ends the process with code 64 before the port is bound, and prints the name of the setting only.
- **It is private.** The code says `Invoker.private()`; opening it is a separate step (below).
- Region, account, memory, timeout (45 s), concurrency (40) and `maxInstances` (1) are literals in
  [`bin/server.dart`](bin/server.dart): the builder drops an option it cannot read, without a message, and reads every
  `.dart` file of the package, `test/` included, where a second function of the same name replaces the first. The test
  compares the whole of `functions.yaml` with `test/functions.golden.yaml`.
- The text of an error is never logged, only its type: it could hold the URL with the API secret. The secret is bound with `defineSecret`, read when the process starts in Cloud Run, and never while building.
- Every answer of the relay has an `x-build` header, which a deploy can set (`lib/build_id.dart`).

## What must be set

In `.env` in this directory (ignored by git and not uploaded):

| Variable | Meaning |
| --- | --- |
| `PROJECT_NUMBER` | the number of the project. Required |
| `GA_MEASUREMENT_ID` | the `G-...` id of the web data stream. Required |
| `FIREBASE_SECRET_REF_GA_API_SECRET` | which secret and version the function gets, for example `ga4-api-secret:1` (any name in Secret Manager; the version is pinned by its number). The value itself never goes into `.env`: the CLI would then deploy it as a plain variable |
| `ALLOWED_APP_IDS` | the Firebase app ids that may send, comma-separated. Optional for the code; set it before opening |
| `GA_REGION` | `eu` or `global` (the default) |
| `REQUIRE_USER` | `false` also lets requests without a user through. Default `true` |

The account needs no project role. It needs one binding, on the one secret: `roles/secretmanager.secretAccessor`
(Secret Manager Secret Accessor) on the secret that line names. The CLI adds that binding itself when it is missing. The
secret must exist before the deploy; do not let the CLI create one. Use an account of its own, never the default compute account.

## Deploy

Replace `my-project` in `bin/server.dart` (and in the golden manifest), then:

```
gcloud services enable run.googleapis.com secretmanager.googleapis.com firebaseappcheck.googleapis.com
gcloud iam service-accounts create analytics-relay
gcloud secrets add-iam-policy-binding ga4-api-secret \
  --member serviceAccount:analytics-relay@my-project.iam.gserviceaccount.com --role roles/secretmanager.secretAccessor
dart test
N=$(openssl rand -hex 32); echo "$N" > .deploy_nonce
RELAY_DEPLOY_NONCE=$N FIREBASE_CLI_EXPERIMENTS=dartfunctions firebase deploy --non-interactive --only functions:analytics-relay
```

A bare `firebase deploy` is refused: the predeploy hook ([`tool/predeploy.dart`](tool/predeploy.dart)) wants that nonce,
once and within five minutes. Accept no error of the CLI: "successfully deployed but could not set up cleanup policy" is
printed before the errors of the deploy itself. Afterwards check the **serving** revision, not the template: one, at
100 %, without tags.

The app posts to `https://<service URL>/collect`. While the function is private, a caller with the Cloud Run Invoker role
sends its identity token in `X-Serverless-Authorization`, so that `Authorization` stays free for the Firebase ID token.

**An update of an open function is public before it is checked**: the CLI puts the new revision in service first and
applies `private` afterwards, and not at all if it fails in between. Close it first and wait until it is closed (below).

## Open and close

Desktop apps call without a Google identity, so to serve them the function must be open. Check first, still closed: the
account, the settings, and that a request without App Check gets 401 with your `x-build`.

```
gcloud run services add-iam-policy-binding analyticsrelay --region europe-west1 --member allUsers --role roles/run.invoker
gcloud run services remove-iam-policy-binding analyticsrelay --region europe-west1 --member allUsers --role roles/run.invoker
```

The second line closes it, but not at once: a removed binding can take 7 minutes or longer to reach every front end. It
is closed after an unbroken run of at least 10 minutes of anonymous 403; until then it is closing. One 403 proves
nothing. Deleting the service is the fast stop.

## What stops a stranger from spending the quota of Google Analytics

A request is forwarded only with an App Check token that Google signed for an app of this project (one of `ALLOWED_APP_IDS`) and, by default, an ID token of a user of this project. Every other request
ends in `relay_guard`, with no call to Google Analytics. A caller that has both is bounded by the rate limits: 60 requests a minute per App Check token and per user, 600 per app, 3000 in all, each per
instance, and there is one instance (during an update, briefly, two; a cold start resets the counters).

What this does not stop: somebody who runs a real app, or extracts an App Check token from one, may send valid requests
up to those limits. App Check is only as strong as its provider: a debug token, or a custom provider that gives tokens to
anyone, makes the app's identity free. An open sign-up (anonymous or with a password) makes users free, and then the
limits per token, per app and in all are what is left. The limits do not bound a day: at the limit in all, one instance
forwards 4.3 million requests a day. Set a quota on the API in the console if that matters.

## What the runtime leaves open

`firebase_functions` runs its own HTTP server and answers some requests **before our handler**: `/__/health` and
`/__/quitquitquit` answer 200 without any check (they forward nothing and stop nothing). On every path its server has no
deadline for headers or for a body that does not arrive, and a refusal that does not read the body waits for it; each
such request can hold one of the 40 slots until the timeout of the function. Nobody gets Google Analytics this way, but **one
computer can make an open function unavailable**, and its requests are billed. **Being private is the protection**; an
owner who opens it accepts that risk until a server of our own replaces the one of the runtime. Cloud Run's request log
also holds the URL of every request, the query included.

```
dart test        # compiles the function and runs it on 127.0.0.1; no request to Google
```
