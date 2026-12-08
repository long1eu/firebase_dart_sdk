## Unreleased

- **Breaking: `RecaptchaRequest` is made with `RecaptchaRequest.v2(...)` or
  `RecaptchaRequest.enterprise(siteKey:, action:)`.** The unnamed constructor, `enterpriseAction` and `isEnterprise`
  are gone; a request has a `kind` (`RecaptchaKind.v2`, `RecaptchaKind.enterprise`) and one `action` (null for v2).
  Both constructors check the site key (and the action) and throw an `ArgumentError` that does not repeat the value,
  so code that calls a `RecaptchaPresenter` without a `RecaptchaFlow` gets the same checks. A language code that is
  not a plain language tag becomes null in the request. `RecaptchaFlow` keeps its two constructors.
- **`InPageRecaptchaPresenter.isSupported`** (static): true in a web page with a `document`, false in a web worker
  and off the web.
- `InPageRecaptchaPresenter`: a page that enforces Trusted Types throws when the address of the script is set. That
  throw is now a `RecaptchaFailure` with `scriptLoad`: the load timer is cancelled, the global `onload` callback is
  deleted, nothing is appended to the page and the load is forgotten. Before, the throw escaped and left the timer
  and the callback behind. Trusted Types pages stay unsupported.
- `InPageRecaptchaPresenter` checks that `grecaptcha.render` and `grecaptcha.execute` (v2), and
  `grecaptcha.enterprise.ready` and `grecaptcha.enterprise.execute` (Enterprise), are functions before it skips a
  load or calls them. A page global of another type under the name `grecaptcha` (an element with that id) no longer
  makes it skip Google's script. A script that loads without its functions is `scriptLoad`, and the next check loads
  it again. The v2 load is no longer remembered after it ended: the functions of the page say whether it is loaded.
- `InPageRecaptchaPresenter`: the address of the script (and `scriptAddress`) is computed before the load timer and
  the global callback exist, so a `scriptAddress` that throws leaves nothing behind.
- `InPageRecaptchaPresenter`: an answer of the page that is not a string (what `grecaptcha.enterprise.execute`
  resolves with, or what the v2 widget passes to its callback) is a `RecaptchaFailure` with `noToken`. Before, code
  compiled to JavaScript passed such a value on as if it were a `String`, and code compiled to WebAssembly failed
  with a type error.
- `InPageRecaptchaPresenter` keeps the script element of each Enterprise site key (and of the v2 script) and removes
  it when the load is forgotten: after a refused `execute`, or when the functions of the page are gone. Before, each
  retry of a key that kept failing added one more script element to the page. A presenter adds at most one element
  per key now, however often a check is retried.
- Tests: two overlapping Enterprise checks each get their own token from one script load, and one that fails does
  not fail the other.

## 0.4.3

- No change in the API. The documentation of `AppleWebResult.authorizationCode` names
  `FirebaseAuth.revokeTokenWithAuthorizationCode` of `firebase_auth_providers_dart` 0.6.0 (was
  `FirebaseUserAuth.revokeToken`).

## 0.4.2

- **New library `package:secure_flow/crypto.dart`**: `randomUnreservedString`, `constantTimeEquals` and
  `unverifiedJwtClaims`, the helpers the flows use for their secrets, for packages that build a sign-in on top of
  them and copied them until now. `unverifiedJwtClaims` returns the claims of a JWT **without verifying it** (no
  signature, issuer, audience or expiry check): read its documentation, and never use it to trust a token.
  `package:secure_flow/secure_flow.dart` exports nothing new.
- **`verifyRs256Jwt` in `package:secure_flow/crypto.dart`**: verifies the RS256 signature of a JWT (an ID token of
  Google or Apple) against the `keys` of the issuer's JWK Set and returns its claims, or throws an
  `Rs256JwtException` with an `Rs256JwtFailure` (`malformed`, `header`, `unknownKey`, `key`, `signature`). It checks
  the header and the signature only: **`iss`, `aud` and `exp` stay the caller's to check.** `alg` must be exactly
  `RS256` and the key is chosen by `kid`; the key must be an RSA signature key of 2048 to 8192 bits with the exponent
  65537 (any other exponent is refused); the signature must have the length of the modulus, be smaller than it, and
  give, byte for byte, the one PKCS#1 v1.5 block of the token's SHA-256 hash (the block is built and compared, never
  parsed). Segments are base64url without padding. A token is read up to 32 KiB, its header segment up to 4 KiB (the
  header is the only JSON parsed before the signature holds). `n` and `e` of the key are taken in their shortest form
  or with one zero byte in front, not with more. No new dependency: `BigInt` and the SHA-256 the package already has
  for PKCE.
- `unverifiedJwtClaims` (and so `AppleWebFlow`) returns null for a token whose header or payload begins with a byte
  order mark, which `utf8.decode` dropped silently before.
- `constantTimeEquals` (the state, the path and the nonce checks of the flows) no longer returns early when the
  lengths differ: it reads every code unit of the received value whatever the secret's length is, so the time taken
  does not tell the length of the secret. Results are unchanged.
- `randomUnreservedString` (state, paths, nonces) draws whole bytes and draws again those that would favour some
  characters, instead of relying on `Random.nextInt(66)` being uniform; a negative length is a `RangeError`.
- **`AppleWebFlow` reads the ID token more strictly.** A token whose header or payload is not base64url without
  padding (it has `=`, `+`, `/` or a percent escape), whose header is not a JSON object, or whose signature segment
  has other characters than base64url, now fails with `AppleWebFailureReason.response` ("The ID token is not a
  JWT."). Apple's tokens are not affected.
- **`FileOidcConfigurationCache` writes on Windows while the file is being read.** Windows refuses to rename a
  file over one that another handle has open, so a write that met a reader (of this program or another, a virus
  scanner) failed with `Access is denied`. The rename is now tried again for up to 250 ms when Windows answers
  `ERROR_ACCESS_DENIED` or `ERROR_SHARING_VIOLATION`; it stays a single atomic rename, so a reader still sees the
  old file or the new one, never a part. A write that still fails throws as before and leaves the old file; the
  temporary file is deleted, the delete also tried again for up to 250 ms, and stays only when Windows still
  refuses it then. `OidcDiscovery` ignores a failed cache write, so the sign-in goes on. Linux and macOS try the
  rename once, as before. A read that comes while the rename runs is refused by Windows (a sharing violation)
  and is a miss. Before a write, the file is read again for up to 250 ms while Windows refuses the read.
- **`FileOidcConfigurationCache` no longer drops the other issuers' entries when the file cannot be read.** A file
  that exists but cannot be read is still a miss, but a write now throws and leaves it, instead of replacing it
  with a file that holds only the new entry. A missing, oversized or corrupt file is replaced as before.
- **`FileOidcConfigurationCache` keeps the file owner-only on Linux and macOS.** The new file of each write took
  the permissions of the umask, and the rename put them on the cache file, so with a umask of `002` or `000` the
  group or every user could write the endpoints a sign-in uses. Each new file is now created in a new directory
  that only this user can open and made `0600` (with `chmod`, which must be on the `PATH`) before anything is
  written to it; a write that cannot do that throws. A cache file that the group or other users can open in any
  way (any bit of `0077`: the store writes `0600`, so a readable file is not its own) is a miss, and the next write
  replaces it with an owner-only one; while the group or other users can write its directory, every read is a miss
  and every write throws. The owner of the file is not checked (`dart:io` does not tell it). Windows is unchanged:
  the file inherits the ACL of its folder (use one in the user's profile).
- **`FileOidcConfigurationCache` creates a missing directory, owner-only.** The first write creates the
  directory of the file (its parent must exist), `0700` whatever the umask. A directory that the group or other
  users can write is still not used: with a umask of `002` (user-private groups, the default of several Linux
  distributions) an app's own directories are `0775`, so let the cache create its directory or `chmod 700` it;
  the write's `FileSystemException` says so. Only the directory's mode is checked, not its owner, and symbolic
  links are followed: every directory above the file must belong to the user (a program run as root must not
  cache inside a directory an ordinary user owns).
- **Security: `FileOidcConfigurationCache` refuses a new directory that another user wrote into.** On SDKs where
  `Directory.createTemp` gives a new directory the umask's mode (Dart 3.8 on Linux), a user of the group could
  create a file in it before the `chmod 700`, and the new cache directory was then renamed into place with that
  file in it: a planted `oidc.json` chose the endpoints. A new directory (the cache directory, or the one a write
  makes for its new file) is now checked to be empty once it is owner-only. When it is not, the write throws
  (`OidcDiscovery` ignores it), nothing is renamed into place, and the directory is left as it is (it is only
  deleted when empty, never recursively, so the other user's files are not touched).
- `FileOidcConfigurationCache`: a file nested more than 32 levels deep is a miss, and the next write replaces it
  (a file nested thousands of levels deep made every write overflow the stack and fail the fetch). A write whose
  rename went through no longer throws when the empty temporary directory cannot be deleted; a failed write
  reports its own failure when the cleanup fails too.
- `OidcDiscovery` ignores an `Exception` of the cache's `write` and `remove` as before, but no longer an `Error`:
  that is a bug of the cache, and the fetch now fails with it.
- Tests: the check that no API takes a secret reads the identifiers of `lib/` instead of using `dart:mirrors`,
  which Dart 3.14 deprecates.
- Documentation: the example relay is in `examples/cloud_functions` (it was `examples/apple_relay`).

## 0.4.1

Fixes from independent reviews of 0.4.0.

- **Security: the URL of a flow is no longer in the arguments of the opener or the browser.** A presenter of the
  loopback server (`SystemBrowserPresenter`, `ConsolePresenter`, `CallbackPresenter`, your own `LoopbackPresenter`)
  is shown a one-time launch address, `http://<host>:<port>/<22 random characters>`, and the server answers its
  first GET with a redirect to the URL of the flow. Before, the authorization URL (state, PKCE challenge, nonce)
  could be read by other accounts of the machine from the process list (`ps` on macOS, `/proc` on Linux), and
  whoever read it could finish the flow with an account of their own. The launch address is good once: a second
  GET of it, or a request to it that is not a GET or names another `Host`, ends the run with a `SecureFlowRefused`,
  and no answer is accepted after that. A `HEAD` of it gets a 405 and does not use it up. An answer that comes
  before the launch address was fetched is refused. A request to any other path gets a 404 and changes nothing, as
  before: a web page in any browser of the machine must not be able to end a sign-in by requesting a port it
  guesses. **What changes for callers:** a presenter that reads the URL it is shown (its query, its host) now sees
  the launch address; open it as it is.
- **An answer is taken no sooner than 3 seconds after the launch address was fetched**, on every system. If someone
  else fetched the address first (through a program of the person's own account that relays connections, which the
  check of the account cannot see through), the person's browser makes the second fetch within that time and the
  run ends before the first one's answer is read. A flow that completes faster waits out the rest, so a result can
  arrive up to 3 seconds later than before.
- **Security: on Linux and macOS the loopback server accepts connections of its own account only.** For the fetch of
  the launch address, the flow's page and the answer, it looks up the owner of the client's end of the connection:
  `/proc/net/tcp` and `/proc/net/tcp6` on Linux, `/usr/sbin/lsof` on macOS, compared with the effective user id
  (`/proc/self/status` on Linux, `/usr/bin/id -u` on macOS). A connection of user id 0 (root) counts as the app's
  own: root can read the app anyway, and WSL2 relays a Windows browser's connection through a root process (so
  does any other forwarder that runs as root, a VPN with userspace networking for example; see the README). A
  connection of another account (or one the system does not list for this account, or the overflow id 65534, or on
  Linux a row of a socket that no process holds) is refused and ends the run with a `SecureFlowRefused`. On every
  system, a connection that does not come from 127.0.0.1, ::1 or ::ffff:127.0.0.1 exactly is refused and ends the
  run before any lookup: a local client can connect to 127.0.0.1 from another of the machine's addresses, which
  the lookup would not find. Windows has no check: other accounts cannot read the launch
  address there without administrator rights. Android and iOS have no check and hold nothing: the browser is opened
  through the system and apps are sandboxed from each other. On any other system, and where the lookup fails (no
  readable `/proc/net`, `lsof` cannot run, as in a macOS app with the App Sandbox), the answer is held, unparsed,
  until 15 seconds have passed since the launch address was fetched; a second fetch of it ends the run. So on those
  systems a result can arrive up to 15 seconds later than before. The README has the table of what each system
  guarantees.
- New: `flow.runWithAccountCheck(...)`, an extension (`SecureFlowAccountCheck`) with the parameters of `run`. A
  run on the loopback server then throws a `SecureFlowRefused` before the flow is prepared (no discovery request),
  before the server is bound and before anything is shown where the system cannot tell the account of a
  connection (the 15 second case), and a connection it cannot check during the run ends it.
  `SecureFlowRefused.accountCheckUnavailable` (new, false otherwise) is true for that refusal. Use it for a flow
  whose result changes an account for good, such as a link. `SecureFlow.run` and `FacebookDeviceFlow.run` keep
  their 0.4.0 signatures, so a class of your own that implements or overrides `run` compiles as before.
- The page of a flow is built only after the state of the request was checked, so a GET of a pageless flow's path
  without the state now gets the 400 `state` refusal instead of a 404. The session path is compared in constant
  time.
- The opener is started by its absolute path: `/usr/bin/open`, `%SystemRoot%\System32\rundll32.exe` (`C:\Windows`
  when the variable is missing or not an absolute path), and `xdg-open` from `/usr/bin`, `/bin`, `/usr/local/bin` or
  an absolute folder of `PATH`. When it is in none of them, `openInSystemBrowser` throws a `StateError` that says
  so; the bare name is never run, since it would be looked up in relative folders of `PATH` too.
- `openInSystemBrowser` opens `http` and `https` URLs with a host only; anything else is an `ArgumentError` before a
  process starts.
- **Fix: after a timeout or a cancel, the loopback port is no longer released while the person may still be on the
  provider's page.** In 0.4.0 the port was free the moment `run` threw, so another program on the machine (another
  local account's too) could bind it and receive the answer when the person finished: for `AppleWebFlow` the ID
  token and the authorization code. Now a run that showed its launch address and ended without a taken answer (the
  timeout, the cancel, a presenter that throws after the launch address was fetched, or a request that ended the
  run, such as a second fetch of the launch address) keeps its port bound for one hour
  (`SecureFlow.abandonedPortHold`) and answers every request there, the old launch address included, with the
  flow's failed page and status 400, without reading the request. A redirect that comes late is taken out of the
  browser's history by that page, as by the page of an answer, and each response has a CSP nonce of its own.
  This applies to every loopback flow. The hold runs in an isolate of its own, so it does not keep a command line
  tool from exiting; it ends after the hour, when the process exits, or when a new run binds the same fixed port. A
  run that ended with an answer closes its port at once, as before, and so does a run whose presenter threw before
  anything fetched the launch address: nobody was sent to a page. An isolate holds at most four ports; a fifth
  abandoned run releases the oldest hold. A hold that cannot be set up no longer replaces the error of the run,
  and the server is closed in any case. Not covered: an app that exits while the page is open, and an answer that
  comes after the hour (see "What it does not protect against" in the README).
- A new run on a held port takes it over inside the process, and the port is never free in between. It has a launch
  address and a state of its own: the launch address of the ended run is a 404 there and ends nothing, and an
  answer with the old state is refused. For the takeover the server's sockets are bound with `shared: true`, which
  only lets this process bind the port again (`dart:io` then hands out the socket that is already open); it sets no
  socket option, and another process is refused as before (`SO_EXCLUSIVEADDRUSE` on Windows; on Linux and macOS a
  second bind of a listening address fails). The README names the Dart SDK sources. A hold made by another isolate
  of the process, or by one that has ended, stops answering when the new run asks it to, and keeps the port bound
  until its time is over; a `localhost` flow on a machine without ::1 releases the hold it takes over too.
- While a run is going on, a second run on the same fixed port fails at once with the `SocketException` of a port in
  use, as it did in 0.4.0. With `shared: true` alone both would have bound, and each would have got a part of the
  connections. A run of another isolate is found through the port itself; two isolates that bind the same free
  fixed port in the same instant are not told apart (see the README).
- **Fix: an `OAuthFlow` runs once, and with `pkce: true` its verifier and challenge are made for that run.** In
  0.4.0 a flow object could be run again with the same state and, with `pkce: true`, the same PKCE pair (made with
  the object), so an answer or a code issued for an earlier run (a tab left open after a timeout) was good in the
  next one. Now, once a run sent a browser to the authorization URL (or gave the request to a provider's app), a
  second `run` of the same object throws a `StateError` before anything is fetched, bound or shown, also when that
  run failed or timed out: the state and the nonces are the caller's and fixed in the object, so only a new flow
  has new ones. Make a new flow, with a new state, for each sign-in. A run that gave nothing away does not use the
  flow up, so a failure that can pass may be tried again with the same object: a refusal before the flow was
  prepared, a discovery document that could not be fetched, a port that is taken, a presenter that failed, or a
  launch address that nothing fetched. `AppleWebFlow` follows the same rule. The PKCE pair is made by
  `prepare`, on the flow of the run: `start` and `parse` of an `OAuthFlow` with `pkce: true` that `prepare` has not
  prepared throw a `StateError` (`run` prepares it; this only matters to code that calls them directly).
- With `pkce: true` the challenge is added at the end of the query, and the rest of the authorization URL is sent
  as the caller built it. In 0.4.0 the whole query was decoded and encoded again: repeated keys were regrouped,
  `key=` became `key`, `%20` became `+`, and a percent escape that is not UTF-8 threw a `FormatException`.
- With `pkce: true` a URL that sets `code_challenge` or `code_challenge_method` in another letter case
  (`Code_Challenge`) is refused too.
- Fix: a request on the flow's path with two `Origin` headers, or with a `Content-Type` that `dart:io` cannot
  parse, threw an error that nothing handled, which ends a command line tool. It is now refused with status 400
  (`x-secure-flow-refusal: origin` or `malformed`) and the run goes on.
- `AppleRelay` refuses a return URL whose host has letters outside ASCII (give the `xn--` form): the browser sends
  that form as its `Origin`, so no answer could ever match the other. An underscore is taken in a subdomain
  (`my_app.pages.example`), where real hosts have one, and refused in the last two labels.
- Docs: what PKCE cannot prove, that a relay makes the Services ID usable by any local program (RFC 8252 section
  8.6), and that the listener's `Origin` rule is not a barrier against other web pages.
- Tests: the SHA-256 is compared with `package:crypto` for every length from 0 to 300 (`crypto` is a dev
  dependency; the package still has no dependencies), verifiers are checked for 32 bytes and all byte values, and
  an Apple ID token without `exp` is refused.
- The page that answers a redirect replaces its entry in the browser's history with the address without the query,
  so `code` and `state` do not stay there.
- Docs: the relay of `AppleWebFlow` is trusted for integrity. A compromised relay can make the app sign in to, or
  link, an Apple account of an attacker; the README said it exposed personal data only. A function relay must not
  use the `cloudfunctions.net` address it shares with the project's other functions. The reference relay's dartdoc
  names the `Referrer-Policy` it really sends (`origin` on the form page).
- The package description is shorter (180 characters at most), as pub.dev scores it.
- `OAuthTokens` is a `base class` instead of a `final class`, so that a presenter can return a subclass with the
  provider's extra data (`AppleOAuthTokens` of `secure_flow_flutter`). Not breaking: it only opens the class, and
  nothing changes for code that uses it.
- Docs: `SecureFlowException` names what sits outside it. An `on SecureFlowException` clause does not catch every
  failure of a flow: `FacebookDeviceFailure`, `AppleWebFailure`, `ProviderAppException`, `RecaptchaFailure`,
  `OidcDiscoveryException` and the errors of a flow's parser are exceptions of their own. Adding a subtype to the
  sealed `SecureFlowException` is a breaking change and ships only in a major release.
- Security, docs: device-code phishing (RFC 8628, section 5.4) is documented for `FacebookDeviceFlow`, in its doc
  and under "What it does not protect against" of the README. The client token is public, so anyone can start a
  device sign-in for a Meta app and send its code to a user with Facebook's real page; the README no longer says
  the client token allows "nothing more". Turn on "Login from Devices" only for a Meta app that needs it, show the
  app's name and a caution next to the code, and show which account signed in.
- `FacebookDeviceFlow(appName:)` and `FacebookDeviceFlow.appName`, `DeviceCode.appName` and `DeviceCode.caution`:
  with an app name, the text of the code (`DeviceCode.toString`, what `ConsolePresenter` writes) ends with "to sign
  in to <app name>. Enter a code only if you asked for it yourself, just now." A name
  longer than 64 characters, or with control or text direction characters, is an `ArgumentError`.
- Security: `FacebookDeviceFlow` shows a verification URL only when it is an `https` page of `facebook.com` or a
  subdomain of it (default port, printable ASCII). It checked `https`, a host and no user info before. Any other
  answer fails with `FacebookDeviceFailureReason.response` and nothing is shown.
- Security: the host of that verification URL must also be made of `a-z`, `0-9`, `.` and `-` only, after
  lowercasing. Dart's `Uri` keeps an escape in a host, so `https://evil.example%2F.facebook.com/device` passed the
  `facebook.com` check before; it is now a `FacebookDeviceFailureReason.response`.
- `DeviceCode.toString` (what `ConsolePresenter` writes) always ends with the caution, `DeviceCode.caution`: "Enter
  a code only if you asked for it yourself, just now." With an app name it says which app before it; without one
  the text had no caution before.
- `FacebookDeviceFlow`: the `ArgumentError` of a malformed scope no longer repeats the value (a token pasted there by
  mistake stayed in the error text).
- Docs: the README named `SecureFlow.presentDirectlyCancellable`, which does not exist; it is `presentDirectlyUntil`.

## 0.4.0

- PKCE (RFC 7636, `S256`) is built in: `OAuthFlow.authorization` and `OAuthFlow.discovery` take
  `pkce: true` (off by default). The flow makes a verifier of 32 secure random bytes (base64url,
  43 characters), adds `code_challenge` and `code_challenge_method=S256` to the authorization URL
  the caller builds (an `ArgumentError` if the caller set them), and returns the verifier on the new
  `OAuthRedirect.codeVerifier`; never in a URL, page, error or `toString`. With discovery, a document
  whose `code_challenge_methods_supported` lacks `S256` fails the run before the browser opens; a
  document without the field is accepted. A provider app's redirect has no verifier. `Pkce.generate()`
  and `Pkce.challengeOf(verifier)` are public for apps that build their own request. secure_flow
  still has no dependencies: it carries its own SHA-256 (FIPS 180-4 vectors, VM and web).
- **Breaking:** `SecureFlowPurpose.deviceCode`, the purpose of a device sign-in. A `switch` over
  `SecureFlowPurpose` without a `default` (or a wildcard) no longer compiles until it handles the new case.
- `FacebookDeviceFlow`: Facebook Login for Devices, for desktop apps and command line tools.
  `POST graph.facebook.com/<facebookGraphApiVersion>/device/login` with `access_token=<app id>|<client token>` and
  `scope`; the user code and the verification URL go to a `DeviceCodePresenter`, and polling of
  `device/login_status` starts at once (it does not wait for the presenter to return; an error of the presenter
  ends the run). Polls come at Facebook's interval, never more often than every five seconds, plus five seconds
  for good after each `slow_down`. The result is a `FacebookDeviceToken`. A code that expires (Facebook's subcode or
  its `expires_in`) is a `SecureFlowTimeout`, the app's cancel or the run's timeout a `SecureFlowCancelled` or
  `SecureFlowTimeout`; on each, the wait and the expiry timer are cancelled, the request in flight is aborted, and
  nothing is sent afterwards (the flow overrides `SecureFlow.presentDirectlyUntil`). A granted sign-in leaves no
  timer behind. Facebook's documented errors are matched on the subcode, or the code without one (1349174 / 31
  pending, 1349172 / 17 too fast, 1349152 / 463 expired). An interval above 60 seconds or a lifetime above one hour
  is refused as an unusable answer. Other failures are a `FacebookDeviceFailure` (`network`, `status`, `response`,
  `deviceLoginDisabled` for "Invalid API method" (error 3), `refused`) whose message holds the HTTP status and
  Facebook's numeric codes, never the body or a token. No API takes a secret parameter: the value must be
  `<app id>|<client token>`, and one without exactly one `|` is refused. An app access token
  (`<app id>|<app secret>`) has the same shape, so passing one is a misuse the library cannot detect. The Graph API
  version is pinned (`facebookGraphApiVersion`, `v25.0`). The HTTP layer is `dart:io`'s `HttpClient` and can be
  replaced (`post`, a `DeviceHttpPost`); on the web there is none, so `run` fails with an `UnsupportedError` unless
  `post` is given.
- `AppleWebFlow` and `AppleRelay`: Sign in with Apple on Windows, Linux and the command line, through a relay the app
  supplies (an `https` return URL of its Services ID; Apple never redirects to `127.0.0.1`). There is no
  `AppleWebFlow` without a relay. The result is Apple's tokens (`AppleWebResult`: the ID token, the authorization code,
  the redirect URI it was issued for, and `AppleWebUser` with the first-time name and email); the app decides what to
  do with them. The flow makes its own listener path and secret (32 random bytes each, base64url without padding)
  and sends `state=<port>.<path>.<secret>`, `response_type=code id_token`, the hashed nonce (64 lowercase hex
  digits), and always `response_mode=form_post`, so that no token is ever in a URL. Its listener takes only
  a form of the relay's origin (or one without `Origin`) carrying the secret; the first one decides the run (no
  retry). It checks `iss`, `aud` (the Services ID), `exp` (60 seconds of skew) and the nonce (constant time), not the
  signature. Apple's cancel is a `SecureFlowCancelled`; other failures an `AppleWebFailure` (`response`, `refused`,
  `claims`, `nonceMismatch`) whose message holds no token, code or nonce. A flow runs once. Presenters: the system
  browser and the console. The README has the relay's rules, what the relay sees, and a paragraph on shared machines
  in "What it does not protect against".
- `SecureAnswer.crossOriginForm(path:, allowedOrigin:)`: a form answer that a page of one other `https` origin may
  post. The origin must be `https` with a host and no user info, path, query or fragment (`ArgumentError`
  otherwise), and is compared as `Uri.origin`; `Origin: null` is never taken. `SecureAnswer.allowedOrigin` is null for
  the other answers, whose behaviour does not change.
- A request the loopback server refuses (400) names the check that refused it, at the end of a message page and in
  the `x-secure-flow-refusal` header: `host`, `origin`, `content-type` or `state`. No value of the request or of the
  run is in it.
- `DeviceCode`, `DeviceCodePresenter` and `DeviceCodeCallbackPresenter` (kind `other`): a code for the person to
  type on another device; `DeviceCode.verificationUriWithCode` is the page with the code filled in, for a QR code.
  `ConsolePresenter` is a `DeviceCodePresenter` too: it writes one line with the page and the code.
- Dev dependency: `fake_async`.
- `OAuthAppRequest(abandoned:)` and `OAuthAppRequest.abandoned`: a future that completes when `SecureFlow.run` gives
  up on a provider-app sign-in because its timeout or cancel came first (never after a result or an error), so that
  the presenter can close its sheet and free itself for the next sign-in. It completes before `run` throws its
  `SecureFlowTimeout` or `SecureFlowCancelled`, so the presenter is free by the time the caller retries.
- `SecureFlow.presentDirectlyUntil(presenter, abandoned:)`, which `run` now calls instead of `presentDirectly`. Its
  default calls `presentDirectly`, so a flow that extends `SecureFlow` and was written for 0.3.0 works unchanged.
  Breaking for a class that `implements SecureFlow` (rather than extending it): it must add
  `presentDirectlyUntil`. `OAuthFlow` and `map` pass the signal on.
- `ProviderAppException`: an `abstract base class` for the errors of provider apps, with a coarse `kind`, a
  `ProviderAppExceptionKind` (`nonceMismatch`, `invalidRequest`, `other`; `other` by default), for callers to map.
  A new kind comes only in a breaking version.
- `SecureFlowCancelled` also covers a person's cancel in a provider app.
- Documentation: the README and the `RecaptchaFlow` dartdoc record the real runs of 2026-11-28 (Google through
  `OAuthFlow.discovery`, the discovery cache, GitHub, a reCAPTCHA v2 token on localhost); the README warns that
  `CallbackPresenter` defaults to `kind: systemBrowser`, so an embedded web view must pass its true kind; and it
  notes that the Windows `413` drain fix (#131) has not been run on Windows since the fix.
- Docs: the public doc comments no longer carry RFC and OpenID section numbers; the streams that callers pass in
  (`ConsolePresenter.input`, the `body` of `OidcHttpResponse` and `DeviceHttpResponse`) say they are listened to once
  and do not replay. Doc-only references use `@docImport` instead of imports.

## 0.3.0

- Breaking: `OAuthFlow`'s unnamed constructor is now `OAuthFlow.authorization`, with the same arguments.
  Migration: replace `OAuthFlow(` with `OAuthFlow.authorization(`. The `authorizationUrl` field is gone (the
  builder is private).
- `OAuthFlow.discovery(providerId:, issuer:, authorizationUrl:, state:, discovery:, ...)`: an OpenID Connect
  sign-in whose endpoints come from the issuer's discovery document. `run` fetches it before the loopback server
  starts, within the run's timeout and cancel (a provider app needs none, and none is fetched), and calls
  `authorizationUrl(configuration, redirectUri)`; the caller still builds the query. `OAuthRedirect.configuration`
  carries the document, so that `map` can exchange the code at its `tokenEndpoint`.
- `OidcDiscovery`: fetches and caches discovery documents. The issuer must be `https` (no user info, query or
  fragment), the document's `issuer` must equal it exactly (OpenID Connect Discovery 1.0, section 4.3), and its
  `authorization_endpoint` and `token_endpoint` must be `https`. One GET, no redirects followed, a 64 KiB body cap,
  a 30 second timeout (`timeout`), and `cancel`. Freshness: `Cache-Control: max-age`, or else `Expires` minus
  `Date`, minus `Age`; `no-store` is not stored, `no-cache` is revalidated every time. A stale document is
  revalidated with one conditional GET (`If-None-Match`, `If-Modified-Since`): a 304 renews it, a 200 replaces it
  after the same checks, and a failure throws `OidcDiscoveryException` (a stale copy is never returned). A cached
  document is checked again whenever it is used. `OidcConfiguration` has `issuer`, `authorizationEndpoint`,
  `tokenEndpoint` and the whole `json`.
- Caches (`OidcConfigurationCache`, keyed by issuer): `MemoryOidcConfigurationCache` (the default) and
  `FileOidcConfigurationCache(path)`, one JSON file at a path the app chooses (a corrupt file is a miss; writes go
  to a temporary file renamed over it). The HTTP layer is `dart:io`'s `HttpClient` and can be replaced
  (`httpGet`, an `OidcHttpGet`). On the web there is no default HTTP layer (pass `httpGet`), and the file cache
  throws an `UnsupportedError`; the library still compiles there.
- `SecureFlow.prepare`: the step before the loopback server starts (the fetch of `OAuthFlow.discovery`), bounded
  by the run's timeout and cancel. It returns the flow itself by default.

- Changed behaviour: the timeout and the `cancel` of `SecureFlow.run` now bound the work of `map` (and
  of `parse`) on the loopback server too, as they already did with a direct presenter. When either
  comes while an answer is being parsed, `run` throws `SecureFlowTimeout` or `SecureFlowCancelled` at
  once, the browser that sent the answer gets the failed page, and the late result is dropped (the
  work itself is not stopped: give a code exchange its own, shorter timeout). Before, the timeout
  waited for the parser, so a hanging exchange hung `run`, while the cancel did not wait; the
  dartdoc said neither applied.
- `ConsolePresenter`'s timeout hint no longer tells the person to forward the port of the run that
  just ended and open its URL again (that server is closed, and the next run gets a new port): it
  says to run the flow again and forward the port of the new URL while it waits.
- Docs: the security scope names other local programs and, on Linux, other local users (the URL is
  in the opener's and a freshly started browser's arguments, which `/proc` shows to every local
  account by default), with `hidepid` as a mitigation. reCAPTCHA keys, v2 and Enterprise, do not
  allow `localhost` by default: add it to the key's domain list.
- The browser tests (`test/browser`) run in CI, in Chrome with dart2js and dart2wasm.

## 0.2.0

- Breaking for exhaustive `switch` statements: `SecurePresenterKind` has the new value `inPage`, and
  `RecaptchaAction` has new values for the Enterprise actions.

- `RecaptchaFlow.enterprise(siteKey:, action:)`: a reCAPTCHA Enterprise token for an action. Its loopback page
  loads `enterprise.js?render=<site key>` and posts the token of `grecaptcha.enterprise.execute` as soon as it is
  ready. The action is checked (letters, digits, `/` and `_`).
- `RecaptchaFlow` takes the `size` (`RecaptchaSize`: normal, compact, invisible) and `theme` (`RecaptchaTheme`)
  of the v2 widget; the loopback page starts an invisible widget at once. Its script keeps its names out of the
  page's global scope.
- `InPageRecaptchaPresenter` (web builds, `dart:js_interop` only): renders the v2 widget into an
  element of the app's page (invisible without a container), or runs the Enterprise execute, and returns the
  token without the loopback server; `render`, `clear`, and `onVerified`/`onExpired`/`onError` callbacks.
  The Enterprise script loads once per site key (also next to App Check's), and again after a failed execute;
  a script that fails or times out loses its tag; without a container the widget's element is removed after
  each check; a newer check fails the waiting one (`superseded`); `scriptAddress` replaces Google's address.
  `SecureEnvironment.current()` offers one on the web, and `RecaptchaFlow` ranks it first, so a reCAPTCHA runs in
  the page there. Tested in Chrome against a fake `grecaptcha`.
- New presenter kind `SecurePresenterKind.inPage` and interface `RecaptchaPresenter` (a presenter that returns a
  reCAPTCHA token itself; `RecaptchaFlow` takes one of any kind it ranks). `CallbackPresenter` refuses the
  `inPage` kind.
- `RecaptchaFailure` (`scriptLoad`, `loadTimeout`, `widget`, `noToken`, `superseded`) for a presenter that could not make a
  token; `RecaptchaFlow` throws it for an empty token of a `RecaptchaPresenter`.

## 0.1.0

First release.

- `SecureFlow<T>`: a self-contained browser round trip (what to open or serve, which request
  answers it, its host, how the answer becomes a `T`) that ranks the presenter kinds it accepts and
  runs itself: `flow.run(presenter:, environment:, timeout:, cancel:)` takes the best presenter of
  the environment, or checks the given one and throws `SecureFlowRefused` when it does not accept
  it. `map` runs work, such as a code exchange, before the browser is told the outcome. Third
  parties can write flows and presenters.
- Flows: `OAuthFlow` (result `OAuthResult`: the redirect of a code request on
  `http://127.0.0.1:<port>`, or the tokens of a provider app; ranks provider app, system browser,
  in-app browser, console), `RecaptchaFlow` (a reCAPTCHA v2 token from a page on
  `http://localhost:<port>`; ranks embedded web view, system browser, console) and
  `CodeEntryFlow` (a code typed at the terminal or into a form; ranks console, then the system browser).
- Presenters with a `SecurePresenterKind` (`providerApp`, `systemBrowser`, `inAppBrowser`,
  `embeddedWebView`, `console`, `other`) and capability interfaces (`LoopbackPresenter`,
  `PromptPresenter`, `ProviderAppPresenter`): `SystemBrowserPresenter`, `ConsolePresenter` (only
  the URL, on stderr by default; prompts read the injected input, stdin by default) and
  `CallbackPresenter` (the app shows the URL and declares the kind). `SecureEnvironment` lists
  what is on offer: registered presenters, the system browser with a display, the console with a
  terminal.
- The loopback server: binds 127.0.0.1 (and ::1 for `localhost` flows), random path, the page only
  for a GET with the state, single-use state compared in constant time, one accepted answer,
  `Host` checked against the flow's host, `Origin` checked for form answers, 64 KiB body limit,
  a CSP nonce in every response, timeout, cancel, closed on every exit; pages follow the system's
  light or dark setting.
- Typed errors: `SecureFlowTimeout` (with an `ssh -L` hint from `ConsolePresenter`),
  `SecureFlowCancelled`, `SecureFlowRefused`, `SecureFlowNoPresenter`.
