# App Check: decisions and departures

This document records the design decisions of `firebase_app_check_dart` with the alternatives that
were considered, and every place where the package departs from the official SDKs. The comparison
with the official SDKs feature by feature is [app_check_parity.md](app_check_parity.md); the user
guide is [guides/app_check.md](guides/app_check.md).

Paths such as `lib/src/gate.dart` are in `firebase_app_check/firebase_app_check_dart/`. "The
token-provider contract" is the documented behaviour of `AppCheckTokenProvider` in
`firebase_app_dart`, which says what a token provider owes the services that read it.

## How the package works, in five paragraphs

Each decision below belongs to one of five mechanisms. They are described here so that a row of the
tables can be read on its own.

**The token manager** (`lib/src/token_manager.dart`) holds the session token and answers every call.
A token is *usable* while it has more than `min(5 min, lifetime / 2)` left; a call that finds a
usable token sends nothing. At most one session exchange is in flight, and a forced call joins it. A
forced call that arrives less than 30 seconds after the token's issue gets that token back: this
floor is the only forced-refresh limit for App Check, because a backend that rejects every token
would otherwise turn each request of each service into an exchange. Limited-use tokens skip all of
it: they are not cached, not shared and not announced. Waits and deadlines read a monotonic clock; a
token's age reads the wall clock and the monotonic clock and takes the larger.

**The refresher** (`lib/src/refresher.dart`) replaces the session token before it stops being
usable: half its life plus 5 minutes after issue (35 minutes for a one-hour token), earlier for
short lifetimes, never sooner than 30 seconds after issue, minus a random lead of at most two
minutes (or a tenth of the lifetime) so that browser tabs on one stored record do not all exchange
at the same moment. It has no retry ladder of its own: after a failure it runs again when the gate
opens. It starts with the first token, not at construction.

**The gates** (`lib/src/gate.dart`) are the only rate control for failures. There are two per
instance, one for session tokens and one for limited-use tokens. Every failed exchange of either
provider, a refused one, a timeout or a callback that throws, closes its gate for `min(1 s x 2^(n-1)
x (0.5 + random), cap)`, where the cap is 4 hours when the server refused the exchange and 5 minutes
when it could not be reached. A call inside the window fails with `throttled` and sends nothing. A
generation number on each gate makes fifteen concurrent failures count once.

**Rate control** is these three rules and nothing else: the usable margin, the forced floor and the
gates. With auto-refresh on, a healthy instance exchanges once per refresh period. A backend that
rejects every token while the services keep forcing a refresh costs one exchange per 30 seconds, 2
880 a day. A server that refuses every exchange costs one per window, about 6 a day once the windows
reach 4 hours. Limited-use tokens cost one exchange per call, by design. The gates are not stored,
so every process start and page load begins open and a restart loop is not bounded by this package.

**The seam object** (`lib/src/app_check_seam.dart`) is the implementation of `AppCheckTokenProvider`
that the other clients of this repository read from `FirebaseApp.appCheckProvider`. It never throws:
a token comes back as a result, a failure as the placeholder token plus the error. It survives
`close()` and is bound again by the next `FirebaseAppCheck`, because Auth and Database keep the
provider they read when they were created (Firestore reads it per request).

## Decisions and alternatives considered

Each row names the options, the one chosen, and why each other one was rejected. The owner decided
the debug token in release builds, persistence (on 2026-11-28) and native attestation. The rest are
the package's own choices and may be overruled; the debug token sources are the first to revisit.

| Question | Chosen | Rejected, and why |
|---|---|---|
| Transport | REST | gRPC on a hand-written proto: no published contract, no SDK uses it, no web |
| Host | `firebaseappcheck.googleapis.com` everywhere | JS's `content-` host: only JS uses it; two hosts mean two request shapes to test |
| API key | Header | `?key=`: the key lands in every recorded URL |
| Body casing | snake_case | camelCase: `limitedUse` is sent by no shipping client. Android's mix: two conventions in one body |
| Day-long block on some statuses | None; every status backs off to a 4 h cap | 400/404 (Android, iOS) or 403/404 (JS): no exit without a restart, and no evidence those statuses never clear on the server |
| Debug token in release builds (owner) | This package has no guard. A guard belongs in the FlutterFire bridge, which is a separate package that does not exist yet | Refusing on `dart.vm.product` in this package: breaks servers and tools that use a debug token on purpose. No guard anywhere: a Flutter release build is almost always distributed |
| Debug token sources | Constructor, plus one explicit environment constructor (`DebugAppCheckProvider.fromProcessEnvironment`) | Constructor only: every server would write the same three lines. The CLI's configstore file, a page global, generate-and-store: hidden sources of a secret |
| Persistence (owner, 2026-11-28) | An optional `store`; null means memory | Memory only: one exchange per start and per tab. A required store (as Installations): the token is an optimization, not an identity, so memory is a valid choice |
| Usable margin | `min(5 min, ttl/2)` | 0 (JS): a token can expire on the way. A flat 5 min: a token living under 5 minutes would never be usable |
| Auto-refresh | On by default; starts after the first token | Off (JS's code): every token is then fetched inside a request. Eager at construction (JS): a constructor that uses the network, and an exchange spent by a tool that never needs a token |
| Failure on the seam | Placeholder and error | An empty token (C++): callers then send no header, and the token-provider contract requires the placeholder |
| What feeds a gate | Every failed exchange, both providers | Statuses only (JS, Android, iOS): a fast transport error or a throwing callback repeats at the app's request rate. Not the debug path (JS, iOS): the same for a refused debug token |
| Forced-refresh floor | 30 s, the only forced-refresh limit for App Check | None: one exchange per request against a backend that rejects everything. A limit in each caller instead: Firestore and Database have none, and several callers would each spend their own |
| `ttl` bounds | Under 60 s refused; over 7 days clamped | Accepting any positive value: a 1 s lifetime means an exchange per request. Rejecting over 7 days: clients would fail if Google raised the maximum |
| JWT `iat` of custom tokens | Not parsed | Trusting it within bounds (JS): a claim nobody verified, and JS's own comparison mixes seconds and milliseconds (see "Issue time" in the parity page) |
| How the client meets the seam | A separate seam object that survives `close()` and is bound again | `FirebaseAppCheck` extending the seam class: the public `getToken` throws and returns `AppCheckToken`, the seam's never throws and returns a result. A seam object removed at `close()`: services that captured it never reach a later instance |
| Provider type | `sealed`, a closed set in one library: a `switch` over it is exhaustive, so adding a subtype is a breaking change and ships only in a breaking release (`RecaptchaEnterpriseAppCheckProvider` was the first) | `abstract final` marker with `@internal` accessors: the same closed set without exhaustive switches in the package itself. An open interface: that is an attestation seam, published before anything needs it |
| Native attestation (owner) | Not planned; no attestation seam | A seam now: six more endpoints, three of them the stateful App Attest calls, with no plugin to use them |
| reCAPTCHA on the web | Built through `secure_flow`, Enterprise first; v3 later with its own review | In 0.1.0: needs a v3 path that does not exist and a site-key check. An own script loader: a second place that injects Google scripts. v3 together with Enterprise: v3 needs a widget rendered once and a `dispose()` that `secure_flow` does not have yet |
| reCAPTCHA script load | Lazy: at the first token request, once per site key; nothing at construction | At construction (JS loads in `initializeAppCheck`): a page that never asks for a token still loads Google's script, and a constructor that touches the page cannot be created before the page is ready |
| reCAPTCHA deadline | One 7 s deadline for the script, the reCAPTCHA token and the exchange; the script load outlives it (the loader keeps its own 30 s), a late reCAPTCHA token is dropped, the exchange gets the time that is left and is not sent with under 1 s left | A longer deadline or a `warmUp()` call (owner: no). Passing the 7 s to the loader: a slow first load would be cancelled and started again at every request, and never finish. Exchanging a late token: a token nobody waits for, spent on an exchange whose answer may be dropped |
| reCAPTCHA failures | One code, `recaptcha-error`, with a fixed message per step and no `cause`; counted on the gate in the "no answer" class (5 min) | `provider-error`: that code carries a `cause`, and what a page-defined `grecaptcha` throws is page-controlled text. The 4 h class: a blocked script or a slow network is not a refusal by the server |
| reCAPTCHA off the web | The constructor throws an `UnsupportedError` that names the debug and custom providers | A provider that fails at the first token: the mistake shows late, under enforcement, as refused requests. A native bridge: not pure Dart |
| Trusted Types pages (owner) | Not supported: the script address cannot be set, the result is `recaptcha-error`, nothing is left in the page | A Trusted Types policy of the package (JS has one): a policy name every page would have to allow, for a page type nobody asked for yet |
| A reCAPTCHA provider without the web check, for tests (deviation from the design note) | `uncheckedRecaptchaEnterpriseProvider` in `lib/src/provider.dart`: `@internal`, `@visibleForTesting`, not exported, reachable only through a `src/` import. It builds the provider without the refusal off the web, so the mint step, the gates, the one deadline and the leak tests run on the VM under fake time with a presenter of the test. Off the web without such a presenter it gets no token: the default presenter throws, and every request is `recaptcha-error` (tested) | The design note's plan, the VM asserting only that the constructor throws: the deadline, gate and sentinel tests would run in a browser only, where fake time cannot drive a real page. A fake of `isSupported`: a global switch in `secure_flow` that production code could flip |
| Debug mode on the web | None: no page variable or global replaces the reCAPTCHA provider by a debug token | JS's `self.FIREBASE_APPCHECK_DEBUG_TOKEN`: any script of the page (or an extension) could switch the provider and read or set the debug token |
| FlutterFire bridge (not built) | To register itself on Linux only; the provider to come from one function of the app | Also Windows automatically: replaces a working native implementation silently. Mapping FlutterFire's provider classes and reading environment variables: rules for platforms where the app opts in anyway, and an implicit secret source |
| Clocks | One per purpose: waits (gate windows, the forced floor, deadlines, timers) on the monotonic source only; a token's age on both, the larger winning | Both clocks for everything: a wall clock moved forward ended every gate window and the floor at once. Wall only (Installations, Remote Config): a clock set back stretches a cached token and holds a window closed. Monotonic only for tokens: a suspended machine can stop a `Stopwatch`, and a stored record has no monotonic age |
| Gate persistence | Memory; storing them is deferred | Stored next to the token now: no upstream SDK does; it needs a configuration fingerprint so that a fixed configuration starts open, and a planted gate record could delay exchanges |
| Provider deadline | 7 s for the answer, exchange and custom callback alike; a late session answer of the callback is kept | None (every official SDK): a hung request holds every caller of the shared exchange. 7 s with the late answer dropped: a callback that always needs longer could never deliver. A longer limit for the callback (30 s) with the seam answering early: the same outcome as keeping the late answer, with a second number to tune. 10 s or more: the caller's own 10 s wait ends first and the request goes out with no header instead of the placeholder. The seam must answer within 8 s (`AppCheckTokenProvider.responseDeadline`); its own timer fires at 7.75 s, and 7 s leaves a second for the answer |
| Refresh moment | issued + ttl/2 + 5 min, clamped | Expiry − 5 min (iOS in effect): 5 minutes to survive a failing server. Never (C++ desktop): every expiry is paid inside a request |
| Token stream | New tokens only; no replay; no errors | Replay (JS, Android, C++) and error events (JS): the token-provider contract forbids both; an error event is an unhandled stream error for a listener without `onError` |
| Backoff formula | `min(1 s × 2^(n−1) × (0.5 + random), cap)` in this package, with two caps | One cap: the 5-minute class would wait up to 4 h after a network outage. A cap before the jitter: waits of up to 6 h, longer than any upstream SDK. A shared calculator: `_firebase_transport_dart` has none |
| Stopping an idle refresher | Not done; the class documentation says the timer keeps the process alive until `close()` | Stop after a period with no `getToken`: Database follows `onTokenChanged` on an open socket without calling `getToken`, so it would lose its tokens. Arm the refresher only while the stream has a listener: deferred, because Storage, Auth and the other products that read the token seam never listen and would then pay an exchange inside a request each period, and Database listens on an open socket anyway, so few programs would gain the clean exit (Firestore no longer listens: it reads the provider per request) |
| Refresher retry | When the gate opens, not sooner than 30 s | Its own 30 s to 16 min ladder (JS, Android, iOS): a second backoff next to the gate's, with different numbers |
| What the custom callback is told | `limitedUse` and `forceRefresh` | Neither (JS): a limited-use request would get a session token, and a forced request the token just rejected |
| Expiry counted from | Before the request (iOS) | After the response (JS, Android): the token is believed to live longer by the request's duration |
| Identity headers for restricted keys | Owner's decision of 2026-12-01: the `apiKeyHeaders` of the app's `FirebaseOptions`, sent with the key to the production server; nothing on the web | None (the first decision), because the values are an unchecked claim. They are no proof of who calls; they let a key limited to an app work, as in the native SDKs |
| Concurrent session calls | One exchange; forced calls join it | Forced calls starting their own (iOS): two services reacting to one revocation spend two exchanges |
| Accepted status | Exactly 200 (JS) | Any 2xx (Android): a 204 or 202 has no token to read |
| `close()` and a request in flight | Cancelled through `sendCapped`'s `cancel` future; pending calls answered at once; a late result dropped | Not cancelling: an owned client could be closed only after up to 7 s. Waiting for the request before answering callers: `close()` and app deletion would block on the network |
| Default logger | None | `print` or `stderr` for the debug notice: an output channel the library opens unasked, in programs whose output is piped or collected |
| Gates | Two: session and limited-use | One: a burst of limited-use failures stops session tokens for every service |
| Order of stored records | By issue time; own exchange always overwrites; adopt only a later-issued record | By expiry: discards a forced exchange whenever an older or planted record expires later. A write counter: a second number to keep consistent across tabs, when the issue time already orders exchanges |
| Load and write timing | Lazy load at the first call, at most 500 ms; writes not awaited; every store failure caught, `Error`s included | Load in the constructor: a constructor that does I/O, and an unhandled failure with no caller. No deadline: a blocked store stops every token request and breaks the seam's 8 s. Awaited writes: a slow store delays every caller for an optimization |
| Instances on one store at refresh time | Adoption by issue time, plus a random lead per instance on the due time (`random × min(2 min, ttl/10)`) | No lead: instances holding one record are due at the same millisecond and each exchanges. Dropping live adoption (load once, write always): each tab then exchanges every period, which the store was meant to save on the web. A Web Lock around the refresh: browser-only code and frozen-tab cases. Installations' marker-and-wait pattern: built for a one-time registration, not a recurring refresh; a second protocol on the same store |
| Services that keep the provider they read at creation (Auth, Database) | A seam object that survives `close()` and is bound again; the class documentation says to create App Check before those services. Firestore was one of them until `cloud_firestore_dart` moved to reading `app.appCheckProvider` per request (its next release after 0.3.5); for Firestore the order no longer matters | Those services reading `app.appCheckProvider` per request, as Firestore, Storage, Analytics and Error Reporting do: the right fix, done for Firestore; Auth and Database are follow-ups in their own packages, not this package's to make. A forwarding slot created with every `FirebaseApp`: a change to `firebase_app_dart` beyond the seam, and one more async call per request for apps without App Check. A warning from those services when they capture no provider: it would fire in every app that does not use App Check |
| The constants | 7 s: the deadline above. 30 s (forced floor, refresher minimum): the first retry delay of the refresh in JS, Android and iOS. 4 h: the upstream backoff cap. 5 min margin: Android and iOS. 60 s `ttl` floor, 500 ms store read, 5 min unreachable cap, the 2 min lead: this package's own, not measured | For each of the four own values the alternative considered was "none" (no floor, no read limit, one cap, no lead); the paragraphs and rows above give the failure "none" allows |

## Departures from upstream

Reference per area: protocol JS; token validity Android and iOS; expiry origin iOS; gating scope
Android.

| Area | Departure | Failure it fixes |
|---|---|---|
| Secrets | the debug token is never logged, printed or stored. A server message that echoes it is cleaned before it is kept: control characters and invisible Unicode characters (Unicode's Default_Ignorable_Code_Point set, such as U+200B, U+00AD, U+FE0F, U+034F, U+180B and the tag characters, plus the line, paragraph and interlinear marks U+2028, U+2029 and U+FFF9 to U+FFFB) are removed first, then the token is redacted, so a character inserted into the echoed token cannot hide it. Only a verbatim echo (ignoring case) is redacted: a server that encodes, splits or respells the token is not caught. A 200 whose token contains the debug token is refused | JS, Android and C++ log it. Redacting before removing those characters lets a split token survive |
| Secrets | explicit sources only | a production page enters debug mode from a global |
| Gate | every failure counts, for both providers | JS and iOS do not throttle debug exchanges; no SDK counts transport errors |
| Gate | no day-long block | a 400 or 404 blocks Android and iOS for a day with no exit |
| Gate | a generation per gate; separate gates | none upstream; one burst of failures would otherwise count many times |
| Gate | the failing call keeps its own code | JS replaces it with `initial-throttle` |
| Manager | usable margin `min(5 min, ttl/2)` | JS hands out a token that expires on the way |
| Manager | forced floor of 30 s | none upstream; one exchange per request against a rejecting backend |
| Manager | no request from the constructor | JS exchanges at `initializeAppCheck` when auto-refresh is on |
| Manager | expiry counted from before the request (iOS) | JS and Android count from after the response |
| Manager | waits on a monotonic source; a token's age on two clocks | Installations and Remote Config of this repository use the wall clock alone; upstream guards only its backoff |
| Request | a 7 s deadline | no official SDK sets one |
| Request | API key in a header, one host | JS and Android put the key in the URL |
| Parsing | strict `ttl` grammar, 60 s floor, 7-day clamp | JS passes `1.2.3s` to `Number()`; C++ truncates |
| Custom | told `limitedUse` and `forceRefresh`; JWT not parsed; expiry bounded | JS tells it neither and trusts `iat` |
| Seam | a limited-use failure is the placeholder and an error (Android, iOS) | JS rejects; the seam's contract is "no throw" |
| Seam | the seam object survives `close()` | none upstream; services here capture the provider once |
| Stream | no error events, no replay | JS sends errors to listeners and replays |
| Refresher | no retry ladder of its own | a second backoff beside the gate |
| Errors | fixed messages; server text only in a field | Android and C++ put the body in the message |
| Storage | opt-in; the debug token never stored | JS always writes IndexedDB, the debug token included |
| Security | caps, refused redirects, constructor-only origin | JS reads the body with no cap (`packages/app-check/src/client.ts:80-88`) |
| Storage | records ordered by issue time; a deadline on the load; failures survived | none upstream to compare for the order; JS swallows storage failures without a deadline |
| Refresher | a random lead on the due time | none upstream; instances on one stored record would refresh together |
| Custom | a late answer to a session request is kept | none upstream (no deadline exists there) |
