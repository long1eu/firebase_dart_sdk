# secure_flow

Browser round trips for Dart desktop apps and command line tools: a flow opens a URL for the
person (or asks at the terminal, or hands over to the provider's app), takes the answer, and
returns a typed result.

```dart
import 'package:secure_flow/secure_flow.dart';

Future<void> main() async {
  final String code = await const CodeEntryFlow(prompt: 'The code from the email').run();
  print('${code.length} characters');
}
```

Pure Dart, no dependencies. The library compiles on the web: there the loopback server and its
presenters throw an `UnsupportedError`, and a `RecaptchaFlow` runs in the app's own page
(`InPageRecaptchaPresenter`). It is used by `firebase_auth_providers_dart` for its OAuth sign-in and its reCAPTCHA checks.

## Flows choose their presenters

A **flow** (`SecureFlow<T>`) is self-contained: what to open or serve, which request answers it
(method, path, query or form), the host the browser uses, how the answer becomes a `T`, and the
**presenter kinds** it accepts, best first. `flow.run()` starts it:

- without a presenter, the flow takes the best one the `SecureEnvironment` offers;
- with `presenter:`, the flow uses it if it accepts it, and throws `SecureFlowRefused` otherwise.
  It never switches to another presenter on its own.

`run` is a method of the flow, not a function of the presenter, because the flow is what knows how
to drive each kind: a browser over the loopback server, a terminal prompt, or a provider's SDK.

| Flow | Result | Presenter kinds, best first | Loopback host and answer |
| --- | --- | --- | --- |
| `OAuthFlow.authorization`, and `OAuthFlow.discovery` (endpoints from the issuer's discovery document) | `OAuthResult`: `OAuthRedirect` (code or error, the redirect URI, and the discovery document) or `OAuthTokens` (from a provider app) | providerApp (if it can sign in to this provider), systemBrowser, inAppBrowser, console; never embeddedWebView or other | exactly `127.0.0.1`; GET on the redirect path, query |
| `RecaptchaFlow` (v2 widget) and `RecaptchaFlow.enterprise` (an Enterprise token for an action) | the token | inPage (a `RecaptchaPresenter`: no server), embeddedWebView, systemBrowser, console | `localhost` (127.0.0.1 and ::1 bound); POST of the page's form, random path |
| `CodeEntryFlow` | the code, trimmed | console (a prompt from the injected input: no browser, no server), systemBrowser | exactly `127.0.0.1`; POST of the page's form, random path |

A **presenter** is a way to show a flow and collect its answer. It has a `SecurePresenterKind`
(`providerApp`, `systemBrowser`, `inAppBrowser`, `embeddedWebView`, `console`, `inPage`, `other`), and what
it can do is told by the interfaces it implements: `LoopbackPresenter` (shows a URL), `PromptPresenter` (reads a
line), `ProviderAppPresenter` (returns OAuth results itself), `RecaptchaPresenter` (returns a reCAPTCHA token
itself). Flows rank kinds and check interfaces;
they never look at a presenter's class, and presenters never look at a flow's.

| Presenter | Kind | In the environment when |
| --- | --- | --- |
| `SystemBrowserPresenter()` | systemBrowser: `open`, `xdg-open` or `rundll32` (`openInSystemBrowser`) | macOS or Windows, or Linux with `DISPLAY` or `WAYLAND_DISPLAY`, not over SSH |
| `ConsolePresenter(sink:, input:)` | console: writes only the URL to `sink` (stderr), which carries the state and the PKCE challenge (see [What it does not protect against](#what-it-does-not-protect-against)); prompts read a line from `input` (stdin) | stdin and stderr are terminals |
| `CallbackPresenter(show, kind:)` | the kind you declare (systemBrowser by default; not providerApp or inPage) | you register it |

**Pass the true `kind:`.** `CallbackPresenter` claims `systemBrowser` unless told otherwise. If `show` opens an
embedded web view or an in-app browser and you leave `kind:` out, the presenter claims a system browser, which is
the RFC 8252 bypass described in [What it does not protect against](#what-it-does-not-protect-against). Pass
`SecurePresenterKind.embeddedWebView` or `SecurePresenterKind.inAppBrowser` as it is.
| `InPageRecaptchaPresenter(containerId:, onVerified:, onExpired:, onError:)` | inPage: the reCAPTCHA in the page of a web app | on the web (`SecureEnvironment.current()`) |
| a `ProviderAppPresenter` of yours | providerApp | you register it |

```dart
final SecureEnvironment environment = SecureEnvironment.current(
  registered: <SecurePresenter>[myFacebookSdkPresenter],
);
final OAuthResult result = await OAuthFlow.authorization(
  providerId: 'facebook.com',
  authorizationUrl: (String redirectUri) => buildAuthorizationUrl(redirectUri),
  state: state,
  rawNonce: rawNonce,
  hashedNonce: hashedNonce,
).run(environment: environment);
switch (result) {
  case OAuthRedirect(:final Map<String, String> parameters):
    // Exchange parameters['code'] with your PKCE verifier.
    break;
  case OAuthTokens(:final String? idToken):
    // The SDK's tokens: no exchange.
    break;
}
```

`OAuthFlow` only carries the request out and the result back: PKCE, the code exchange, the nonce
check and the state value are the caller's; the flow checks the state and passes the scopes and both
nonces to a provider app. Its redirect URI is `http://127.0.0.1:<port>` for the path `/` (no
trailing `/`, the form GitHub OAuth Apps with the callback `http://127.0.0.1` and Google Desktop
clients accept). `flow.map(...)` runs work such as the code exchange while the browser waits, so
that the page it gets says whether the sign-in worked.

### OpenID Connect discovery

`OAuthFlow.discovery` takes the issuer of an OpenID Connect provider instead of its endpoints. `run`
fetches `<issuer>/.well-known/openid-configuration` before the loopback server starts, within the
run's timeout and cancel, and hands the checked document to `authorizationUrl`; the caller still
builds the query. The redirect carries the document, so `map` can exchange the code at its token
endpoint. A provider app needs no document, and none is fetched.

```dart
final OAuthFlow flow = OAuthFlow.discovery(
  providerId: 'oidc.example',
  issuer: Uri.parse('https://accounts.google.com'),
  discovery: OidcDiscovery(cache: FileOidcConfigurationCache(cachePath)),
  authorizationUrl: (OidcConfiguration configuration, String redirectUri) =>
      configuration.authorizationEndpoint.replace(
        queryParameters: <String, String>{
          'client_id': clientId,
          'redirect_uri': redirectUri,
          'response_type': 'code',
          'scope': 'openid email',
          'state': state,
          'code_challenge': codeChallenge,
          'code_challenge_method': 'S256',
        },
      ),
  state: state,
);
final String idToken = await flow.map((OAuthResult result) async {
  final OAuthRedirect redirect = result as OAuthRedirect;
  return exchangeCode(redirect.configuration!.tokenEndpoint, redirect);
}).run();
```

`OidcDiscovery` (also usable on its own: `fetch(issuer)`) checks and caches the document:

- The issuer must be an `https` URL without user info, query or fragment. The document's `issuer`
  must equal it exactly (OpenID Connect Discovery 1.0, section 4.3; a trailing `/` counts), and its
  `authorization_endpoint` and `token_endpoint` must be `https` URLs. Other URLs of the document
  (`OidcConfiguration.json`) are not checked.
- One GET with `dart:io`'s `HttpClient` (certificates checked, redirects not followed), at most
  64 KiB of body, within 30 seconds (`timeout`, or the run's deadline when it is sooner).
- Freshness: `Cache-Control: max-age`, or else `Expires` minus `Date`, minus `Age`. Without either,
  with `no-cache`, or with a value that does not parse, the copy is stale at once; `no-store` is not
  stored. Google's document (`public, max-age=3600` with `Expires` and `Last-Modified`, no `ETag`)
  is used for an hour, then revalidated.
- A stale copy is revalidated with one conditional GET (`If-None-Match` from its `ETag`,
  `If-Modified-Since` from its `Last-Modified`). A 304 renews it; a 200 replaces it, after the same
  checks. When the revalidation fails (no connection, another status, a document that fails the
  checks), `fetch` throws an `OidcDiscoveryException`: a stale copy is never used.
- Caches, keyed by issuer: `MemoryOidcConfigurationCache` (the default; `OidcDiscovery.standard`,
  which `OAuthFlow.discovery` uses without a `discovery`, keeps one for the program) and
  `FileOidcConfigurationCache(path)`, one JSON file at a path the app chooses: the library never
  picks a place on disk. A corrupt file is a miss; a write goes to a temporary file that is renamed
  over it. A cached document is checked again every time it is used.
- Whoever can write the cache chooses the endpoints, within those checks (an `https` URL of any
  host). Keep the file in a directory only this user can write.
- On the web there is no default HTTP layer (pass `httpGet`, an `OidcHttpGet`), and
  `FileOidcConfigurationCache` throws an `UnsupportedError`. Tests pass their own `httpGet`.

### Timeouts

The timeout and `cancel` of `run` bound the whole run with every presenter, `map` included: when
either comes while the code exchange runs, `run` throws at once, the browser gets the failed page,
and the late result is dropped. The exchange itself is not stopped, so give it its own timeout,
shorter than the run's.

`run(presenter:, environment:, timeout:, cancel:)` throws `SecureFlowTimeout` (five minutes by
default; a console presenter adds a hint to forward the port of the next run over SSH),
`SecureFlowCancelled`, `SecureFlowRefused` or
`SecureFlowNoPresenter` (nothing in the environment fits: on Android, iOS and, except for reCAPTCHA,
the web, register or pass one). Errors of the parser and of the presenter are rethrown as they are.

## reCAPTCHA in the page of a web app

On the web, `RecaptchaFlow(...).run()` takes the `InPageRecaptchaPresenter` of the environment:

- **v2**: the widget goes into a new element inside the element `containerId`, in the flow's `size`
  (`normal`, `compact`, `invisible`) and `theme` (the system's light or dark setting without one).
  Without a `containerId` it is invisible, in a new element at the end of the document. A visible
  widget waits for the check; an invisible one starts at once. The widget is reset after each token
  (the element the presenter made without a `containerId` is removed, so repeated checks leave
  nothing); `render` renders it ahead of time and `clear` removes it. One check runs at a time: a
  newer one fails the one still waiting with `superseded`.
- **Enterprise** (`RecaptchaFlow.enterprise(siteKey:, action:)`):
  `grecaptcha.enterprise.execute(siteKey, {action})`, with Google's badge and no widget.
- Google's script is loaded once per page (`api.js`, unless the page has `grecaptcha.render`) or once
  per site key (`enterprise.js?render=<site key>`, also when another key's script is there, and again
  after a failed execute). `scriptAddress` maps Google's address to another one (a mirror, tests).
  A script that fails or times out has its tag removed, so a retry loads it again. Its failures are a `RecaptchaFailure`: `scriptLoad` (blocked, offline,
  or refused by the page's content security policy, which must allow `https://www.google.com/recaptcha/`
  and `https://www.gstatic.com/recaptcha/`), `loadTimeout` (30 seconds by default), `widget` (the
  widget's error callback, or Enterprise refusing to make a token), `noToken` and `superseded`.

```dart
final String token = await RecaptchaFlow(
  siteKey: siteKey,
  size: RecaptchaSize.compact,
).run(presenter: InPageRecaptchaPresenter(containerId: 'recaptcha'));
```

Tested in Chrome (dart2js and dart2wasm) against a fake `grecaptcha`; Google's scripts were not loaded.
On desktop and command line, `RecaptchaFlow.enterprise` serves a page on `localhost` that asks for the
token as soon as `enterprise.js` is ready. reCAPTCHA keys, v2 and Enterprise, do not allow `localhost`
by default: add it to the key's domain list (Google advises doing so only on a development key).

## What the loopback server checks

- It binds 127.0.0.1, plus ::1 on the same port for `localhost` flows (so that no other process can
  answer on ::1 in its place), and no other interface.
- The page is served only to a GET of the flow's path that carries the state of this run.
- The answer must come to the flow's path (random unless the flow fixes it), with the flow's method
  and encoding, with `Host: <host>:<port>` exactly (a page of another site whose name resolves to
  the loopback address sends its own name), with the page's `Origin` for form answers when the
  browser sends one, and with the state of this run, compared in constant time. Anything else gets
  an error page, and the server keeps waiting.
- One answer is accepted, ever: while an answer is being handled and after it, every request gets a
  404. A flow can reject an answer (an empty token) and keep the state for a retry.
- Request bodies are limited to 64 KiB. Pages are not cached, cannot be framed, and carry a content
  security policy with a new nonce in every response (for the styles of the message and code pages;
  for the scripts of the reCAPTCHA page, whose widget needs inline style attributes). The reCAPTCHA
  page sends `Referrer-Policy: strict-origin` (Google sees the origin, not the path or the state);
  the other pages load nothing and send `no-referrer`. Pages follow the system's light or dark
  setting.
- The server is closed on every exit: result, error, timeout, cancel, or a presenter that throws.
- Nothing is logged, and no error message contains the state, the path, a token or a site key.

## What it does not protect against

- **Other local programs, and on Linux other local users.** The URL is in the arguments of the
  opener (`xdg-open`, `open`, `rundll32`) and, when the browser was not running yet, in the
  arguments of the browser for as long as it runs. On Linux `/proc/<pid>/cmdline` shows them to
  every local account by default, so other users can read the state and, for OAuth, the code
  challenge. Any local account can connect to the loopback port, and a program of the same user
  can drive the browser. PKCE keeps an intercepted OAuth code useless to them, but someone who has
  the state can send a code for an account of their own (see the console case below); nothing here
  hides a URL from them. On a Linux machine shared with other people, mount `/proc` with
  `hidepid=invisible` (or `hidepid=2`) so that other users cannot read the arguments, or start the
  browser yourself before the flow so that only the short-lived opener carries the URL.
- **Whoever sees the terminal or its logs** of a `ConsolePresenter`. The URL it prints carries the
  state of the run and, for an OAuth request with PKCE, the code challenge (and the nonce hash when
  one is sent).
  When stderr is captured (a CI log, `journald`, a log shipper, `script`, a terminal multiplexer's
  scrollback), the log holds them, and they stay good for the life of the flow (five minutes by
  default). Someone who reads the log in that time and can reach the loopback port (a program on
  this machine) can get an authorization code for an account of their own, issued for that
  challenge, and send it with the state: the app then signs in to their account. PKCE keeps a code
  of the user's useless to them, because the verifier is never printed. Where stderr is recorded,
  pass `ConsolePresenter(sink:)` a sink that is not, or use another presenter.
- **A remote browser.** The answer must reach this machine's loopback interface. Over SSH, forward
  the port while the flow waits (`ssh -L <port>:127.0.0.1:<port> <host>`, or `localhost` for a
  reCAPTCHA flow); without that, the run ends with a `SecureFlowTimeout` whose message says so.
- **A presenter that lies about its kind.** A web view registered as a system browser would be used
  for OAuth; kinds are declarations, not checks. A web view the app controls can read and change
  the page.
- **A provider app.** Its result is trusted as the app returns it; the caller checks the nonce of an
  ID token, and Firebase checks the token. An access token alone carries no nonce, so nothing ties
  it to the request: `firebase_auth_providers_dart` refuses one unless its provider opts in.
- **Firebase's verdict on a localhost token.** Google issues a reCAPTCHA v2 token on a localhost page
  (checked on 2026-11-28 with the project's own key). Whether Firebase accepts it was not checked: it
  depends on the site key and the project, and the one request that takes a v2 token sends an SMS.

## How it is tested

The unit tests run the flows against fake identity providers and a fake `grecaptcha`. On 2026-11-28 the
[production verification kit](../../tool/verify_production_secure_flow/README.md) ran against a real Firebase
project with `secure_flow` 0.3.0: Google through `OAuthFlow.discovery`, the discovery cache on disk, the GitHub
loopback sign-in and a reCAPTCHA v2 token on localhost passed; reCAPTCHA Enterprise was not run. See the
[report](../../tool/verify_production_secure_flow/reports/2026-11-28.md).

The fix that drains the request body before answering `413` on Windows (#131) has not been run on Windows
since the fix.

## License

Apache 2.0; see `LICENSE` and `NOTICE`.
