# google_sign_in_relay

The token relay of `google_sign_in` for desktop apps: a small HTTPS endpoint that holds the client
secret of a "Desktop app" OAuth client. Google refuses the code exchange and the refresh of such a
client without its secret, PKCE or not. The app sends the authorization code and the PKCE verifier
(or the refresh token); the relay adds the secret, asks Google, and passes the answer back.

**Experimental.** It deploys as a Cloud Functions for Firebase function in Dart, which is
experimental in the Firebase CLI. The web server of that runtime is never used: the only server is
[function_server](../function_server), started inside the registration callback, which never returns. If it ever
ends, the process ends (exit 70); the registered handler is dead code that answers 500.

## What it protects, and what not

The secret is not in the app. But anyone may use the public client id through the relay, for **their
own** account: there is no App Check and no key. A code is useless without its verifier, and a stolen
refresh token works while its grant lives. Rotating the secret does not stop the relay; closing it does.

## Contract

`POST /`, `text/plain` or `application/json`, at most 8192 bytes, a JSON object of strings with exactly
one of these key sets:

| | Keys |
|---|---|
| Exchange | `code`, `codeVerifier`, `clientId`, `redirectUrl` (`http://127.0.0.1:<port>` or `http://[::1]:<port>`, with a path) |
| Refresh | `refreshToken`, `clientId` |

The client, the secret and Google's endpoint come from the function; nothing of a request changes them.

| Cause | Status | Body |
|---|---|---|
| Google answered with tokens | 200 | `access_token`, `expires_in`, `refresh_token`, `id_token`, `token_type`, `scope`, nothing else |
| Google answered 400, 401 or 403 with a known error code (`invalid_grant` only at 400) | the same | `{"error":"<code>"}` |
| Google answered 400, 401 or 403 otherwise | the same | `{}` |
| Any other answer of Google | 502 | `{}` |
| Google did not answer in 8 seconds, or cannot be reached | 504 | `{}` |
| The request has another form | 400 | `{"error":"invalid_request"}` |
| Another client | 401 | `{"error":"invalid_client"}` |
| Path, method, type, size, slow body, a browser's headers, a limit | 404, 405, 415, 413, 408, 403, 429 | `{}` |
| A fault of the relay | 500 | `{}` |

A code is sent to Google at most once, and only for a request that arrived whole. **After a 500, a 502, a
504, a reset or no answer at all the code may be spent: start a new sign-in.** A refresh can be repeated.

Limits, per instance and lost with it (a speed bump): 60 requests a minute for an address (an IPv6 /64;
300 for a /48), 600 calls to Google a minute, 4 bodies at a time for an address and 60 in all.

Who the caller is, is an assumption: the entry of `X-Forwarded-For` that `callerFromTheRight` names. If it were a
proxy's, everybody would share one limit; if a client could set it, there would be none. Before the relay is opened,
send a request with the `x-relay-check` key of the build from two networks, each with an `X-Forwarded-For` of its own:
the entry it answers with must be the address of each network. The deploy scripts refuse to open it otherwise.

## Configuration

- `GOOGLE_OAUTH_CLIENT_ID`, in `.env` (not in git).
- `GOOGLE_OAUTH_DESKTOP_SECRET`, in Secret Manager, bound by name and read when the process starts. A
  value that is missing or has the wrong form ends the process (exit 64) before it listens; its name
  is logged, never the value.

## Deploy

Only with a deploy script that builds a reviewed commit with Dart 3.13.7, closes the relay before it
deploys, compares what serves with what was decided, and leaves opening it to the public to a separate
step. The code says `Invoker.private()`. `firebase.json` has a `predeploy` hook that refuses a `firebase
deploy` typed by hand. Keep every option of the function a literal (the builder drops what it cannot
read) and keep one declaration in the package (a second one replaces the first, silently).

`firebase_functions` is pinned to 0.8.0 and the SDK to 3.13.7: do not move either without the tests.

## Tests

    dart test -j 1

They compile the function with one file replaced (`lib/src/google_endpoint.dart`, the only place
that names Google) and run it as a process against a fake Google on `127.0.0.1`. They need `openssl`,
`lsof` and `ps`, and about ten minutes.
