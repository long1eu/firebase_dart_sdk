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
(`InPageRecaptchaPresenter`). It is used by `firebase_auth_providers_dart` for its OAuth sign-in, its Facebook device
sign-in, its Sign in with Apple on desktops and its reCAPTCHA checks.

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
| `FacebookDeviceFlow` (Facebook Login for Devices) | `FacebookDeviceToken`: a user access token | console, other (a `DeviceCodePresenter`: no browser, no server) | none: the flow polls Facebook |
| `AppleWebFlow` (Sign in with Apple through a relay the app supplies) | `AppleWebResult`: Apple's ID token, the authorization code, the first-time name and email | systemBrowser, console | exactly `127.0.0.1`; POST of the relay's form (its `Origin` only), random path |

A **presenter** is a way to show a flow and collect its answer. It has a `SecurePresenterKind`
(`providerApp`, `systemBrowser`, `inAppBrowser`, `embeddedWebView`, `console`, `inPage`, `other`), and what
it can do is told by the interfaces it implements: `LoopbackPresenter` (shows a URL), `PromptPresenter` (reads a
line), `ProviderAppPresenter` (returns OAuth results itself), `RecaptchaPresenter` (returns a reCAPTCHA token
itself), `DeviceCodePresenter` (shows a code to type on another device). Flows rank kinds and check interfaces;
they never look at a presenter's class, and presenters never look at a flow's.

| Presenter | Kind | In the environment when |
| --- | --- | --- |
| `SystemBrowserPresenter()` | systemBrowser: `open`, `xdg-open` or `rundll32` (`openInSystemBrowser`) | macOS or Windows, or Linux with `DISPLAY` or `WAYLAND_DISPLAY`, not over SSH |
| `ConsolePresenter(sink:, input:)` | console: writes only the launch address to `sink` (stderr), which carries nothing of the flow (see [What it does not protect against](#what-it-does-not-protect-against)); prompts read a line from `input` (stdin); a device code is one line with the page and the code | stdin and stderr are terminals |
| `CallbackPresenter(show, kind:)` | the kind you declare (systemBrowser by default; not providerApp or inPage) | you register it |
| `DeviceCodeCallbackPresenter(show)` | other: `show` gets the `DeviceCode` (the user code, the page, the lifetime) | you register it |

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
  pkce: true,
).run(environment: environment);
switch (result) {
  case OAuthRedirect(:final Map<String, String> parameters, :final String? codeVerifier):
    // Exchange parameters['code'], sending codeVerifier as code_verifier.
    break;
  case OAuthTokens(:final String? idToken):
    // The SDK's tokens: no exchange.
    break;
}
```

`OAuthFlow` carries the request out and the result back. The code exchange, the nonce check and the
state value are the caller's; the flow checks the state and passes the scopes and both nonces to a
provider app. PKCE is built in: see [PKCE](#pkce). Its redirect URI is `http://127.0.0.1:<port>` for the path `/` (no
trailing `/`, the form GitHub OAuth Apps with the callback `http://127.0.0.1` and Google Desktop
clients accept). `flow.map(...)` runs work such as the code exchange while the browser waits, so
that the page it gets says whether the sign-in worked.

### PKCE

With `pkce: true`, `OAuthFlow.authorization` and `OAuthFlow.discovery` add PKCE (RFC 7636) with the
`S256` method to every run:

- Each run makes a verifier of 32 bytes from a cryptographically secure source (base64url without
  padding, 43 characters) and adds `code_challenge` and `code_challenge_method=S256` at the end of
  the query of the URL your `authorizationUrl` builds; the rest of that URL is sent as you wrote
  it. Don't set those two yourself (in any letter case); the run fails with an `ArgumentError`
  before anything is shown if you do.
- A flow object runs once: after a run that sent a browser to the authorization URL, a second `run` throws a
  `StateError` before anything is fetched, bound or shown, also when that run failed or timed out. The state and
  the nonces are yours and fixed in the object, so a second run would take the answer of the first; make a new
  flow, with a new state, for each sign-in. A run that gave nothing away (a refusal before the flow was prepared,
  a discovery document that could not be fetched, a port that is taken, a presenter that failed, a launch address
  that nothing fetched) does not use the flow up: run the same object again. The verifier and
  the challenge are made when the run starts, not with the object (RFC 7636 asks for one pair per authorization
  request), so a code issued for an earlier sign-in, for example from a tab left open after a timeout, fails at
  the provider's code exchange: the verifier of the new flow does not match it.
- The verifier comes back on `OAuthRedirect.codeVerifier`, for your code exchange
  (`code_verifier`). It never goes into the URL, a page, an error or `toString`; a
  `ConsolePresenter` prints neither it nor the challenge, only the launch address.
- With `OAuthFlow.discovery`, a document whose `code_challenge_methods_supported` lacks `S256` fails
  the run (`OidcDiscoveryException`, reason `document`) before the browser opens. A document without
  the field is accepted, because many providers leave it out.
- A provider app (`ProviderAppPresenter`) runs its own protocol and never sees the challenge, so its
  `OAuthRedirect` has no verifier (`codeVerifier` is null).
- The code exchange stays yours: providers differ in it, and some want a client secret as well.

`pkce` is off by default. An app that builds its own request can use `Pkce.generate()` (a verifier
and its challenge) or `Pkce.challengeOf(verifier)`.

```dart
final OAuthResult result = await OAuthFlow.authorization(
  providerId: 'oidc.example',
  authorizationUrl: (String redirectUri) => authorizationEndpoint.replace(
    queryParameters: <String, String>{
      'client_id': clientId,
      'redirect_uri': redirectUri,
      'response_type': 'code',
      'scope': 'openid email',
      'state': state,
    },
  ),
  state: state,
  pkce: true,
).run();
final OAuthRedirect redirect = result as OAuthRedirect;
// POST the token endpoint: grant_type=authorization_code, code=redirect.parameters['code'],
// redirect_uri=redirect.redirectUri, code_verifier=redirect.codeVerifier.
```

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
        },
      ),
  state: state,
  pkce: true,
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
  host). Keep the file in a directory only this user can write. On Linux and macOS
  `FileOidcConfigurationCache` writes the file owner-only (`0600`) whatever the umask, and does not
  use a file that the group or other users can open in any way (any bit of `0077`), nor a directory
  that they can write; on Windows the file inherits the ACL of its folder (use one in the user's
  profile).
- A missing cache directory is created by the first write, `0700` whatever the umask; a new
  directory that another user wrote into before its `chmod 700` is refused (the write throws). An app
  whose umask is `002` (user-private groups, the default of several Linux distributions) makes
  `0775` directories, which the cache does not use (writes throw "chmod 700 it"): let the cache
  create its directory, or `chmod 700` it. Only the mode of the directory is checked, not its
  owner, and symbolic links are followed, so every directory above the file must belong to the
  user too; a program run as root must not cache inside a directory an ordinary user owns.
- On the web there is no default HTTP layer (pass `httpGet`, an `OidcHttpGet`), and
  `FileOidcConfigurationCache` throws an `UnsupportedError`. Tests pass their own `httpGet`.

### Timeouts

The timeout and `cancel` of `run` bound the whole run with every presenter, `map` included: when
either comes while the code exchange runs, `run` throws at once, the browser gets the failed page,
and the late result is dropped. The exchange itself is not stopped, so give it its own timeout,
shorter than the run's.

After a timeout or a cancel the loopback port stays bound for one hour
(`SecureFlow.abandonedPortHold`), and every request to it gets the flow's failed page with status
400. The page the person was sent to may still be open; with the port free, the next program to
bind it could receive the answer when they finish (see
[What the loopback server checks](#what-the-loopback-server-checks)). The hold does not keep a
command line tool from exiting, and a new run on the same fixed port takes the port over at once.
While a run is going on, a second run on the same fixed port fails with the `SocketException` of a
port in use.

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
  `grecaptcha.enterprise.execute(siteKey, {action})`, with Google's badge and no widget. Enterprise checks are
  independent: each call is its own `execute`, and checks that overlap each get their own token.
- Google's script is loaded once per page (`api.js`, unless the page has the functions `grecaptcha.render` and
  `grecaptcha.execute`) or once per site key (`enterprise.js?render=<site key>`, also when another key's script is
  there, and again after a failed execute). A value of another type under those names does not count as the script
  (an element with the id `grecaptcha` gives the page such a global): the script is loaded anyway, and a script that
  loads without its functions is `scriptLoad`.
  `scriptAddress` maps Google's address to another one (a mirror, tests). A script that fails or times out has its tag
  removed, so a retry loads it again. Its failures are a `RecaptchaFailure`: `scriptLoad` (blocked, offline, or refused
  by the page's content security policy, which must allow `https://www.google.com/recaptcha/` and
  `https://www.gstatic.com/recaptcha/`), `loadTimeout` (30 seconds by default), `widget` (the widget's error callback,
  or Enterprise refusing to make a token), `noToken` and `superseded` (v2 only).
- A page that enforces Trusted Types (`require-trusted-types-for 'script'`) is not supported: the address of the
  script cannot be set there. The check fails with `scriptLoad` and nothing is added to the page.
- Code that needs no flow calls the presenter itself: `presenter.recaptcha(RecaptchaRequest.enterprise(siteKey:,
  action:))` or `RecaptchaRequest.v2(siteKey:, ...)`. Both constructors check the site key (and the action) and
  throw an `ArgumentError` that does not repeat the value. `InPageRecaptchaPresenter.isSupported` says whether the
  program is a web page with a `document`: false off the web and in a web worker.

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

## Facebook Login for Devices

`FacebookDeviceFlow` signs a person in to Facebook without a browser on this machine: the app shows a short code,
the person opens Facebook's device page on any device, signs in and types it, and the flow polls Facebook until it
has a user access token. It suits command line tools, SSH sessions, containers and desktop apps on macOS, Windows
and Linux.

```dart
final FacebookDeviceToken token = await FacebookDeviceFlow(
  clientAccessToken: '<app id>|<client token>',
  scopes: <String>['public_profile'],
).run(presenter: ConsolePresenter());
```

1. `POST https://graph.facebook.com/<facebookGraphApiVersion>/device/login` with `access_token=<app id>|<client
   token>` and `scope` gives the device code, the user code, the verification URL, its lifetime and the interval.
2. The presenter gets a `DeviceCode`: the user code, the verification URL (an `https` page of `facebook.com` or a
   subdomain of it, printable ASCII only; any other URL fails the run with `response` and nothing is shown), the
   lifetime, and the app's name when the flow was given one (`appName:`). Nothing else of the flow reaches it.
3. `POST .../device/login_status` with the device code, at Facebook's interval and never more often than every
   five seconds (`facebookMinimumPollInterval`). Each `slow_down` adds five seconds for that poll and every later one
   (RFC 8628, section 3.5). Facebook's documented errors are matched on the subcode, or on the code when there is no
   subcode: 1349174 / 31 (authorization pending), 1349172 / 17 (polling too fast) and 1349152 / 463 (code expired).
   Facebook documents no HTTP status for them, and no error for a person who declines: that run ends when the code
   expires, or with whatever error Facebook sends.

`run` throws a `SecureFlowTimeout` when the code expires (Facebook says so, or its `expires_in` passes) or the run's
timeout comes first, and a `SecureFlowCancelled` when `cancel` completes. In each case the wait is cancelled, the
request in flight is aborted, and no request is sent afterwards (`SecureFlow.presentDirectlyUntil`). Other failures are
a `FacebookDeviceFailure`: `network` (no connection, or no answer in 30 seconds), `status` (an HTTP error without
Facebook's error object), `response` (not a JSON object, larger than 64 KiB, or a field missing or unsafe, such as a
user code with control characters or a verification URL that is not Facebook's), `deviceLoginDisabled` ("Invalid API
method", error 3: Login from Devices is off; the message names the setting) and `refused` (any other error of Facebook:
its `code` and `error_subcode` are kept, its text is not). No message, `toString` or presenter call holds the client
token, the device code or the access token.

**The client token is not a secret.** Facebook's [access token
guide](https://developers.facebook.com/docs/facebook-login/guides/access-tokens) says: "Because client tokens are
embedded in apps, they are not secret." Facebook's SDKs embed it in every app (`FacebookClientToken` in an iOS
`Info.plist`, `com.facebook.sdk.ClientToken` on Android); it lets anyone who has it start a device sign-in for your Meta
app that a person must approve. That is enough for device-code phishing: see [What it does not protect
against](#what-it-does-not-protect-against). It is under App settings, Advanced, Security, Client token. The **app
secret** is a secret: no API here has a secret parameter, and the value must be the *client* token, `<app id>|<client
token>`. A value without exactly one `|` is refused, but an app access token (`<app id>|<app secret>`) has the same
shape and passes: passing one is a misuse the library cannot detect. Never put the app secret in an app.

**Meta app settings.** Facebook Login, Settings: **Login from Devices** set to **Yes**. In live mode, permissions
other than `public_profile` need App Review, and `email` may need it too.

**Graph API version.** `facebookGraphApiVersion` is pinned to `v25.0` (supported until 2028-07-29; the newest on
2026-11-04 was `v27.0`), so that a new Graph version never changes what a released app sends. Meta keeps a version
for about two years. To move it forward: read the Graph API changelog for changes to `device/login` and
`device/login_status`, change the constant in `lib/src/flows/facebook_device_flow.dart`, run the unit tests and the
kit's `facebook-device` check, and note it in the CHANGELOG; it moves only with a release.

**The app's name and a caution.** `FacebookDeviceFlow(appName: 'Example Notes')` puts the name on the code
(`DeviceCode.appName`) and in its text, with `DeviceCode.caution`: `ConsolePresenter` then writes "Open
https://www.facebook.com/device on any device and enter the code A1NWZ9 to sign in to Example Notes. Enter a code only
if you asked for it yourself, just now." A presenter of your own shows both next to the code. Without `appName` the text
has no "to sign in to ..." but still ends with the caution: it is printed always. The flow does not ask Facebook for the
app's name or for the account that signed in (each would be one more request, the second with the user's token): the
name is yours to give, and the account is yours to show after the sign-in (`signInWithFacebookDevice` of
`firebase_auth_providers_dart` returns the user).

**A QR code.** `DeviceCode.verificationUriWithCode` is the device page with the code filled in
(`https://www.facebook.com/device?user_code=<code>`), a form Facebook documents for QR codes.

The HTTP layer is `dart:io`'s `HttpClient` (certificates checked, no redirects followed) and can be replaced with
`post:` (a `DeviceHttpPost`). On the web there is none: without `post:`, `run` fails with an `UnsupportedError`.

Polling starts as soon as the code is handed to the presenter; it does not wait for the presenter to return (a
dialog or a QR code may stay up until the sign-in ends), and an error of the presenter ends the run. `run` waits
`facebookDeviceDefaultTimeout` (ten minutes) when no timeout is given, so the code's own expiry (420 seconds at
Facebook) ends it first. A run that ends, with a token or not, leaves no timer behind. An interval above 60
seconds or a code lifetime above one hour is refused as an unusable answer. To sign in to Firebase with the token, use
`signInWithFacebookDevice` of `firebase_auth_providers_dart`.

## Sign in with Apple through a relay

`AppleWebFlow` signs a person in with Apple on Windows, Linux and the command line, and returns **Apple's** tokens: the
ID token, the authorization code, and on a first sign-in the name and email. What the app does with them is its own
choice: sign in to Firebase (`signInWithApple` of `firebase_auth_providers_dart`, or
`AppleAuthProvider.credentialWithIDToken` with the raw nonce), or send them to a backend of its own. On macOS and iOS
use Apple's native sheet instead (`AppleSignInPresenter` of `secure_flow_flutter`).

**It needs a relay that the app supplies; without one, Sign in with Apple is not available on these systems.** Apple
sends its answer only to an `https` return URL on a domain registered with the app's Services ID, never to
`127.0.0.1` ("can't be an IP address or localhost"), and Firebase's own `/__/auth/handler` hands its result only to
the Firebase JavaScript SDK in a page. So something on an `https` domain must receive Apple's answer and hand it to the
app. `AppleRelay` names it; there is no `AppleWebFlow` without one. `examples/cloud_functions` of the repository has a
reference relay: a Cloud Functions for Firebase function, or a plain Dart server for any `https` host.

```dart
final AppleWebResult result = await AppleWebFlow(
  relay: AppleRelay(
    servicesId: 'com.example.app.web',
    returnUrl: Uri.parse('https://apple-relay.example.com/apple'),
  ),
  hashedNonce: hashedNonce, // hex SHA-256 of a raw nonce the app keeps
).run();
```

1. The flow binds `127.0.0.1` on a free port and makes two values of 32 random bytes each, base64url without padding
   (43 characters of `[A-Za-z0-9_-]`): the path of its listener and a secret. It opens
   `https://appleid.apple.com/auth/authorize` with the Services ID, the return URL, `response_type=code id_token`,
   the scopes, the hashed nonce, `state=<port>.<path>.<secret>` and always `response_mode=form_post` (with or
   without scopes), so that **no token is ever in a URL**: not in the address bar, the history, a `Referer` or a log.
2. Apple posts the answer to the relay. The relay's page posts `state=<secret>`, `id_token`, `code`, `user` and
   `error` as a top-level form to `http://127.0.0.1:<port>/<path>`.
3. The listener takes that form only on its path, with `Host: 127.0.0.1:<port>`, with no `Origin` or exactly the
   relay's origin (`SecureAnswer.crossOriginForm`; `Origin: null` never), and with the secret, compared in constant
   time. The first such form decides the run: there is no retry, every later request gets a 404, and the listener
   closes when the run ends with an answer. A refused request gets a 400 page that names the check that refused it
   (`host`, `origin`, `content-type`, `malformed`, `state`, `launch`, also in the `x-secure-flow-refusal` header),
   never a value.

   When the run ends without an answer (its timeout, or your app's cancel), Apple's page may still be open in the
   browser. The listener then takes no answer, but its port stays bound for one hour
   (`SecureFlow.abandonedPortHold`): a form that arrives in that time gets the "Sign-in failed" page with status
   400, and its body is dropped unread. Before 0.4.1 the port was released at once, and another program on the
   machine (another local account's too: listening ports are visible to all) could bind it and receive the ID token
   and the code when the person finished. The hold ends with the process: an app that exits while Apple's page is
   open releases the port (see [What it does not protect against](#what-it-does-not-protect-against)).
4. `error=user_cancelled_authorize` is a `SecureFlowCancelled`; another error, no ID token, or a token whose `iss` is
   not `https://appleid.apple.com`, whose `aud` is not the Services ID, whose `exp` passed (60 seconds of skew), or
   whose `nonce` is not the hashed nonce, is an `AppleWebFailure`. The signature is checked by whoever accepts the
   token (Firebase does).

A flow runs once (after a run that sent a browser to Apple's page, a second `run` throws a `StateError`). The `user` JSON comes through the browser unsigned: a field
longer than 256 characters or with control characters is dropped. The code is single use and valid five minutes:
pass it right away to whatever revokes it (`FirebaseAuth.revokeTokenWithAuthorizationCode(code, redirectUri: result.redirectUri)`
after a fresh sign-in, before deleting an account), and never store it. On macOS and iOS the native sheet's code is
read from the `details` of the `AppleOAuthTokens` that `AppleSignInPresenter` returns, and revoked without a
`redirectUri`; store that one neither.

### The relay's rules

A relay of your own must keep all of them; the reference relay does, with a test for each.

0. Run on an origin of its own (a host that serves nothing else): the listener takes forms from that origin.
1. Only `POST <return path>` with `application/x-www-form-urlencoded`, at most 64 KiB. Any other method (a `GET`
   too) gets a 405 and another path a 404, with the same headers and a page that does not echo the request.
2. `state` must match `^([0-9]{4,5})\.([A-Za-z0-9_-]{43})\.([A-Za-z0-9_-]{43})$`, with the port from 1024 to 65535.
3. The target is always `http://127.0.0.1:<port>/<path>` from the checked state; no URL or host is read from the
   request.
4. Forward exactly `state` (the secret only), `id_token`, `code`, `user` and `error`, each escaped for a
   double-quoted HTML attribute (`&`, `"`, `'`, `<`, `>`), in a form submitted at once by a script allowed by a CSP
   hash, with a "Return to the app" button. Headers: that CSP (`default-src 'none'`, `form-action
   http://127.0.0.1:<port>`, `base-uri 'none'`, `frame-ancestors 'none'`), `Cache-Control: no-store`,
   `Referrer-Policy: origin` (measured in Chrome: under `no-referrer` and the `strict-*` policies the https page's
   form to `http://127.0.0.1` goes with `Origin: null`, which the listener refuses; never `unsafe-url`, which sends the
   full URL), `X-Content-Type-Options: nosniff`. Never a redirect: a 307 would send
   `Origin: null`, and a GET would put the token in a URL.
5. Store nothing; never log the body or a field.
6. Check the ID token before forwarding it, by default: its RS256 signature against Apple's keys
   (`https://appleid.apple.com/auth/keys`), `iss`, `aud` and `exp`. Forward an answer with only `error` without a
   token.

### What the relay sees

Apple's ID token (the person's Apple user id, their email or private relay email, and the hashed nonce), the
authorization code, on a first sign-in the `user` JSON with their name and email, or an `error`, and the state; and the
usual request metadata (IP address, user agent, time). It never sees the raw nonce, so the token alone cannot sign in to
Firebase, which refuses an Apple token with a nonce unless the matching raw nonce comes with it; and it cannot use the
code, whose exchange needs the Apple private key that only the Firebase console holds. So a relay that only leaks what
it sees exposes personal data, and nobody can sign in as the person with it. If another backend of yours accepts Apple
ID tokens for the same Services ID without checking a nonce, a leaked token works there: check nonces everywhere.

### The relay is trusted for integrity

The listener takes the answer from the relay's origin as it comes, and the app cannot tell an answer the relay
changed from Apple's own: the state and the hashed nonce both pass through the relay. A relay that is compromised (its
code, its deploy credentials, its domain, or anything else served from its origin) can therefore swap the answer for
one of an Apple account of the attacker's, made for the same nonce:

- a sign-in then signs the app in to the attacker's account, and what the person saves there is the attacker's to
  read;
- a link (`linkWithApple` of `firebase_auth_providers_dart`) adds the attacker's Apple identity to the person's
  account, and the attacker can sign in to that account from then on. This is access, not only personal data.

What it still cannot do is sign in as the person with the person's own token, for the reason above. Treat the relay
like the app's own sign-in code: an origin of its own that serves nothing else, deploy rights for few people, and no
third-party script or page on it. A relay deployed as a Cloud Function has two addresses: its own `run.app` host, and
`https://<region>-<project>.cloudfunctions.net/<name>`, an origin it shares with every other function of the project
at that address. Never give the shared one as `AppleRelay.returnUrl`: the listener would take forms from any of those
functions. Use the `run.app` host, or a Hosting site or domain that serves only the relay
(`examples/cloud_functions` shows both).

## What the loopback server checks

- It binds 127.0.0.1, plus ::1 on the same port for `localhost` flows (so that no other process can
  answer on ::1 in its place), and no other interface. No other process can bind the same address and port while
  it listens. On Linux and macOS a second bind of a listening address fails. Windows refuses an `SO_REUSEADDR`
  bind over another listener: the test (`holds its port alone` in `test/launch_test.dart`, Windows only) checks
  that the server's port cannot be taken by a second process. It starts PowerShell, which tries to bind the
  server's port with `SO_REUSEADDR` set and exclusive use off, and expects a refusal, next to three controls of
  its own: a port whose holder shares it (taken), one whose holder set no option (refused) and one whose holder
  asked for exclusive use (refused). On the CI runner the listener with no option is refused too, so the test
  does not show which socket option keeps the port, and so not that Dart sets `SO_EXCLUSIVEADDRUSE` (the Dart
  SDK's `runtime/bin/socket_win.cc` does, read in the source); it shows that the port cannot be taken over. It
  runs in the `secure-flow-windows` CI job only and has not run on a developer's Windows machine.
- The presenter is not shown the URL of the flow. It is shown a **launch address**,
  `http://<host>:<port>/<22 random characters>` (128 bits), and the first GET of it is answered with a redirect to
  the URL of the flow. So the state, the PKCE challenge and the nonce never appear in the arguments of the opener or
  of the browser, nor in a terminal. The launch address is good once. A second GET of it ends the run with a
  `SecureFlowRefused`, and so does a request to it that is not a GET or names another `Host`. After that no answer
  is accepted. A `HEAD` of it gets a 405 and does not use it up (a link preview or a scanner must not spend it). An
  answer that comes before the launch address was fetched is refused (`launch`).
- A request to any other path (not the launch address, not the flow's path) gets a 404 and changes nothing, before
  and after the launch: a web page open in any browser of the machine can send requests to a port it guesses, and
  must not be able to end a sign-in that way. Only someone who has the launch address can end the run.
- An answer is never taken sooner than **3 seconds** after the launch address was fetched (15 seconds where the
  account of a connection cannot be told, see the table below). If someone else fetched the address first, the
  person's browser makes the second fetch within that time, and the run ends before the first one's answer is
  read. The cost: a flow that completes in under 3 seconds (a provider that redirects straight back) waits out the
  rest.
- A connection that does not come from `127.0.0.1`, `::1` or `::ffff:127.0.0.1` exactly is refused and ends the
  run, on every system and before any lookup: a client of the same machine can connect to 127.0.0.1 from another
  local address (a LAN address, or any of 127.0.0.0/8 on Linux), and the lookup of the owner would not find it.
- On Linux and macOS it takes part only in connections of its own account or of root: for the fetch of the launch
  address, the page and the answer it looks up who owns the other end of the connection (see the table below). A
  connection of another account is refused and ends the run.
- The session path is compared in constant time, and the page of a flow is built only for a request that carries
  the state.
- The page is served only to a GET of the flow's path that carries the state of this run.
- The answer must come to the flow's path (random unless the flow fixes it), with the flow's method
  and encoding, with `Host: <host>:<port>` exactly (a page of another site whose name resolves to
  the loopback address sends its own name), with the page's `Origin` for form answers when the
  browser sends one (a request with two `Origin` headers is refused), and with the state of this run, compared in
  constant time. Anything else on the flow's path gets an error page, and the server keeps waiting.
- One answer is accepted, ever: while an answer is being handled and after it, every request gets a
  404. A flow can reject an answer (an empty token) and keep the state for a retry.
- Request bodies are limited to 64 KiB. Pages are not cached, cannot be framed, and carry a content
  security policy with a new nonce in every response (for the styles of the message and code pages;
  for the scripts of the reCAPTCHA page, whose widget needs inline style attributes). The reCAPTCHA
  page sends `Referrer-Policy: strict-origin` (Google sees the origin, not the path or the state);
  the other pages load nothing and send `no-referrer`. Pages follow the system's light or dark
  setting.
- The page that answers a redirect (`?code=...&state=...`) replaces its entry in the browser's history with the
  address without the query, so the code and the state do not stay in the history. A browser with scripts off keeps
  the entry: the code is spent by then (single use), and the state is good for one run.
- A request whose headers cannot be read (a `Content-Type` that does not parse) is refused with status 400
  (`malformed`), and so is a form with two `Origin` headers (`origin`); neither ends the run or the program.
- The server takes no answer after any exit: result, error, timeout, cancel, a presenter that throws, or a request
  that ended the run. After a result or an answer that failed, its port is closed. After a run that showed its
  launch address and took no answer (timeout, cancel, a presenter that throws after the launch address was
  fetched, a second fetch of the launch address, a connection of another account), the port stays bound for one
  hour (`SecureFlow.abandonedPortHold`) and answers every request with the failed page and status 400 without
  reading it, so that no other program can bind the port and receive an answer that comes late. The launch address
  of the ended run gets that page too, not a redirect; a GET with a query (a redirect that comes late) gets the
  page with the script that takes the query out of the history, and every response has a CSP nonce of its own. A
  presenter that throws before anything fetched the launch address sent nobody to a page: that port is closed.
  The hold lives in an isolate of its own: it ends after the hour, when the process exits (it does not keep a
  command line tool running), or when a new run of the same isolate binds the same fixed port. An isolate holds at
  most four ports (a browser sign-in is one at a time; four leaves room for a few abandoned tries on different
  ports); a fifth abandoned run releases the oldest hold. If the hold cannot be set up, the run still ends with
  its own error and the port is closed.
- One fixed port has one running server. A second run on a fixed port that a run of the same isolate has fails at
  once with the `SocketException` a bind without `shared` gives. Isolates share no memory, so the list of running
  and held ports is each isolate's own, and a run asks the port itself: a bind without `shared` tells whether the
  process has the port, and if so a request with a header of its own gets either the answer of a hold, which then
  stops answering and keeps the port bound until its time is over (also when the isolate that made it has ended),
  or the answer of a running server of another isolate, and then the run fails with that `SocketException`. Not
  covered: two isolates that bind the same free fixed port in the same instant both bind; run sign-ins from one
  isolate. The request that asks a hold to stop frees nothing for another program: the port stays bound, and what
  arrives there afterwards is answered by nobody.
- A new run on a held port has a launch address and a state of its own, and the checks above are those of the new
  run: the launch address of the ended run is a 404 there (it is not a fetch of the new one and ends nothing), and
  an answer with the old state is refused (`state`). An `OAuthFlow` object does not run twice (its state is fixed),
  so the new run is always a new flow.
- The takeover happens inside the process. The server's sockets are bound with `shared: true` of `dart:io`, which
  sets no socket option: a second bind of the same address and port in the same process (any isolate) gets the
  socket that is already open, so the port is never free between the run, the hold and the next run. Another
  process gets no part of it: its bind fails as it does against any listener (on Windows `dart:io` asks for
  exclusive use, `SO_EXCLUSIVEADDRUSE`, with and without `shared`; on Linux and macOS it sets `SO_REUSEADDR`,
  never `SO_REUSEPORT`, with and without `shared`, and a second bind of a listening address fails). Read in the
  Dart SDK 3.12.2: `runtime/bin/socket.cc` (`ListeningSocketRegistry::CreateBindListen`) and
  `runtime/bin/socket_{linux,macos,win}.cc` (`ServerSocket::CreateBindListen`).
- Nothing is logged, and no error message contains the state, the path, a token or a site key.

## What it does not protect against

- **Other programs of the same account.** A program that runs as the person can read the browser's memory and
  profile, drive the browser, read the app's own memory, and connect to the loopback port as that account. Nothing
  here separates the app from it.
- **Other accounts of the machine: what is closed, and what is left.** The arguments of the opener (`/usr/bin/open`,
  `xdg-open`, `rundll32.exe`) and, when the browser was not running yet, of the browser are visible to other accounts
  (`ps` on macOS, `/proc/<pid>/cmdline` on Linux). They now hold the launch address only. Whoever reads it and
  fetches it first gets the URL of the flow, and could finish the flow with an account of their own: the app would
  sign in to their account, or, in a link, add their identity to the person's account. What stops that depends on
  the system:

  | System | Who may fetch the launch address and answer | What is left |
  | --- | --- | --- |
  | Linux | Connections of the app's own effective user id (read from `/proc/self/status`) or of user id 0 (root) only. The owner is read from `/proc/net/tcp` and `/proc/net/tcp6` (the row of the client's end; a missing row, another id or the overflow id 65534 is refused and ends the run; a row of a socket that no process holds, in time-wait or without an inode, prints user id 0 whoever owned it and is not counted). | Closed for direct connections of accounts other than root. Root is accepted because it can read the app's memory anyway, and because some systems relay loopback connections through a root process (WSL2, below). Where `/proc/net` cannot be read: the last row. An app that runs as root with a browser of another account refuses its own browser. |
  | macOS | Connections of the app's own user id (`/usr/bin/id -u`) or of root only. `/usr/sbin/lsof`, which lists only the caller's own sockets, must list the client's end (a socket it does not list is refused and ends the run). `lsof` has 5 seconds (measured: 0.08 seconds); when it takes longer or fails, the last row. | Closed for direct connections. In an app with the App Sandbox (measured with a sandboxed build: `lsof` exits with "can't get PID byte count: Operation not permitted"), and wherever else `lsof` cannot run: the last row. |
  | Windows | Any connection (no check). | Windows relies on per-user process protection; an administrator can see everything. An account without administrator rights cannot read the arguments of another account's processes, so it does not learn the launch address. A check of the connection's owner (`GetExtendedTcpTable`) is a possible follow-up. |
  | Android and iOS | Any connection (no check, nothing held). | The browser or the custom tab is opened through the system (an intent, `UIApplication`, an authentication session), not by a process with the address in its arguments, and each app runs in a sandbox of its own: there is no list of processes from which another app or another person of the device could read the launch address. |
  | Anything else (Fuchsia, a system this package does not know), and Linux or macOS when the lookup fails | Any connection from a loopback address, but the answer is **held**, unparsed, until 15 seconds have passed since the launch address was fetched, and a second fetch of it ends the run. | A window: another account wins only if it fetches the launch address first **and** the person's browser does not fetch it within those 15 seconds (it is then the second fetch: the run ends, and the page says the address was opened again). A cold browser start was measured at 0.4 to 2.1 seconds. The cost: an answer that comes sooner than 15 seconds after the launch waits out the rest. |

  In the last row, a flow that would give another account lasting access should not run at all. Say so with
  `flow.runWithAccountCheck(...)` in place of `flow.run(...)` (an extension, `SecureFlowAccountCheck`, with the
  parameters of `run`): the run then throws a `SecureFlowRefused` whose `accountCheckUnavailable` is true before
  the flow is prepared (no discovery document is fetched), before the server is bound and before anything is
  shown, and a connection whose account cannot be told during the run ends it instead of being held.
  `linkWithOAuthLoopback` and `linkWithApple` of `firebase_auth_providers_dart` always use it;
  `authorizeWithOAuthLoopback` and `authorizeWithApple` take `requireAccountCheck: true` for it, for a link you
  compose yourself with `linkWithCredential`. A plain `run` does not require the check, and a sign-in goes on,
  so show the person which account they signed in to. A Linux app in a snap or a flatpak was not
  measured: where its `/proc/net/tcp` does not show the server's own socket, it is in the last row too.

  **In every row: a forwarder of the person's own account.** The check sees who made the connection to the
  loopback server, not who is behind it. A program of the person's account that relays connections (`ssh -D` or
  `ssh -L`, a debugging proxy, a container's port forward) makes a connection of anyone who can reach it read as
  the person's own; it is "another program of the same account" from the bullet above. What is left against it is
  the launch address being used once and the 3 seconds: a foreign fetch through the forwarder is followed by the
  person's own fetch, which ends the run, unless the person's browser never gets to fetch the address at all.

  **A forwarder that runs as root** reads as the app's own in the same way, on Linux and macOS: a VPN or a
  container runtime that does its networking in a root process (userspace networking), a system-wide proxy.
  Whoever can reach such a forwarder, another account or another machine included, then counts as root, and what
  is left is again the launch address being used once and the 3 seconds.

  **WSL2.** With a browser on the Windows side, the connection reaches the Linux loopback server through WSL's
  localhost relay, which runs as root inside the distribution: one such root forwarder. That is why a connection
  of user id 0 is accepted on Linux; before, such a sign-in was refused as another account's. **Not measured on
  a WSL2 machine**: that the relay's connection reads as user id 0 is taken from how WSL2 is built, not seen. With
  `networkingMode=mirrored` or a relay that connects from another address than 127.0.0.1 or ::1, the connection is
  refused; use a `ConsolePresenter` and a browser inside the distribution, or forward the port.

  Not chosen: writing the URL to a file readable by the person only (mode 0600) and opening the file. A browser
  installed as a snap or a flatpak cannot read such a file, and the file would outlive a crash.
- **Sign in with Apple through a relay (`AppleWebFlow`).** Everything that binds the answer to this run (the port,
  the random path and the secret) travels in the `state` of the authorization URL, with the hashed nonce next to it,
  and there is no code exchange or PKCE behind it: whoever has that URL needs only a browser and an Apple account of
  their own to make the app sign in to their account (login CSRF), or to link it. The URL is no longer in any
  argument list, and the table above says who can still fetch it. The relay itself is trusted too (see "The relay
  is trusted for integrity").
- **A late answer after the app has exited, or after the hold.** The port of a run that ended without an answer
  stays bound for one hour, in the same process. If the app exits while the provider's page is still open, or the
  person finishes there more than an hour later, the port is free, and a program that binds it receives the answer:
  for `AppleWebFlow` the ID token (good at any backend that accepts Apple tokens of your Services ID without a
  nonce) and the authorization code; for an OAuth redirect the code, which is useless without the verifier only if
  you use PKCE. That another process cannot bind a held port is tested on macOS and Linux
  (`test/abandoned_port_test.dart`); on Windows only the port of a running server is tested (`holds its port
  alone`, above), not a held one.
- **Any program on the machine can ask for a token of your Services ID through your relay.** The relay forwards
  every valid Apple answer for the Services ID to whatever listens on the browser's own `127.0.0.1`, so a local
  program can open Apple's genuine page for your app with a nonce and a port of its own; if the person approves, it
  gets an ID token it can sign in to your Firebase project with. This is the client impersonation of RFC 8252
  section 8.6, the same as for any desktop OAuth client, and it comes with deploying a relay at all. For the same
  reason the listener's `Origin` rule is not a barrier against other web pages: a page anywhere can post to the
  relay, which forwards with its own origin. The path and the secret are what bind an answer to a run.
- **Device-code phishing (`FacebookDeviceFlow`; RFC 8628, section 5.4).** The client token is public, so an attacker
  takes `<app id>|<client token>` out of your app, starts a device sign-in of their own, and sends the user code to
  one of your users together with Facebook's real device page ("enter this code to verify your account"). The user
  approves it on the genuine `facebook.com` page, and the attacker's poll gets that user's access token for your
  Meta app: with `signInWithIdp` it is the user's Firebase session in your project. Nothing in this library takes
  part in that attack, and nothing in it can stop it. What helps:
  - set **Login from Devices** to Yes only for a Meta app that needs it. The setting exposes every Facebook user of
    that Meta app (and of the Firebase project behind it), not only the people who use the device sign-in. A Meta
    app of its own for the desktop or command line client keeps the others out of reach;
  - show the app's name next to the code, and tell the person to enter only a code they asked for themselves, just now
    (`appName:`; the text of a `DeviceCode` always ends with `DeviceCode.caution`). Facebook's page names the app as
    well; people who have seen your wording know that a code arriving by message is not yours;
  - after the sign-in, show which account signed in.
- **Whoever sees the terminal or its logs** of a `ConsolePresenter`, before the person opens the address. It
  prints the launch address only: no state, no challenge, no nonce. When stderr is captured (a CI log, `journald`, a
  log shipper, `script`, a terminal multiplexer's scrollback), someone who reads the log and fetches the address
  before the person does gets the URL of the flow; the table above says which connections are accepted. The person
  then finds the address used, and the run ends. Where stderr is recorded, pass `ConsolePresenter(sink:)` a sink that
  is not, or use another presenter.
- **What PKCE does not cover.** `pkce: true` binds the code to this run's verifier, so a code that someone else
  intercepts is useless to them. It sends the challenge; it cannot prove that the provider checks it, and a
  discovery document without `code_challenge_methods_supported` is no evidence either way. It does not stop
  someone who has the state from sending a code for an account of their own (the launch address and the check of
  the account do that), and it does nothing for a
  provider app's result or for a URL you build without `pkce: true`. The code exchange, and keeping
  `OAuthRedirect.codeVerifier` out of your own logs, are yours.
- **A remote browser.** The answer must reach this machine's loopback interface. Over SSH, forward
  the port while the flow waits (`ssh -L <port>:127.0.0.1:<port> <host>`, or `localhost` for a
  reCAPTCHA flow); without that, the run ends with a `SecureFlowTimeout` whose message says so.
  A forwarded port weakens the check of the account on Linux and macOS: a connection that comes through the forward
  is made by the SSH server under the account of the session, so the loopback server sees its own account, whoever
  connected to the forwarded port (measured on Linux: a client of another user through `ssh -L` reads as own). The
  forward listens on the machine with the browser; when that machine is shared, its other accounts can reach it.
  What still holds there is the one-time launch address, which is not in any process's arguments, and the 3
  seconds in which a second fetch of it ends the run.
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

`AppleWebFlow` is tested against a fake Apple and a fake relay (the state format over 5,000 flows, the one delivery,
the relay's `Origin`, every check of the ID token, both response modes). That the port of a run without an answer
cannot be bound by another program is tested with a second process, on macOS and Linux as CI runs them; not on
Windows, where the second-process test covers the port of a running server only. It has not been run against the
real Apple; the kit's `apple-web` check does that with your Services ID and relay.

`FacebookDeviceFlow` is tested against a fake Graph API in fake time (the interval, `slow_down`, expiry, the run's
timeout and cancel, every failure). It has not been run against the real Facebook; the kit's `facebook-device` check
does that with your app.

The fix that drains the request body before answering `413` on Windows (#131) has not been run on Windows
since the fix.

## License

Apache 2.0; see `LICENSE` and `NOTICE`.
