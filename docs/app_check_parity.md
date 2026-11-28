# App Check parity with the JS, Android, iOS and C++ SDKs

This document compares the public API and the behaviour of the App Check clients of four official
SDKs with `firebase_app_check_dart` (`firebase_app_check/firebase_app_check_dart`), feature by
feature:

- **JS**: `packages/app-check` of firebase-js-sdk at `a086865`. It is the reference for the
  protocol.
- **Android**: `appcheck` of firebase-android-sdk at `2cfdd03` (the `firebase-appcheck`, `-debug`,
  `-debug-testing`, `-interop`, `-playintegrity` and `-recaptcha` modules). It is the reference for
  the gating scope.
- **iOS**: `FirebaseAppCheck` of firebase-ios-sdk at `cef246f`, and the core it wraps,
  `AppCheckCore` and `AppCheckRecaptchaProvider` of google/app-check at `b5dc4a3`. It is the
  reference for the expiry origin; Android and iOS together for token validity.
- **C++**: `app_check` of firebase-cpp-sdk at `09d2e7a`. Its desktop code (`CD:`) has only the debug
  provider and speaks REST itself; the mobile builds wrap the native SDKs.
- **Dart**: `firebase_app_check_dart` 0.1.0. The Dart column states the behaviour of the package; it
  was checked against the code. To read a row quickly, start with the Dart and Notes columns.

The four SDKs were read as source clones on 2026-11-28; their code was read, not run. Line numbers
will drift. The reasons for each departure from upstream and the alternatives that were rejected are
in [app_check_decisions.md](app_check_decisions.md). How to use the package is in the
[guide](guides/app_check.md).

The Status column compares the Dart behaviour with the SDK named in the cell, or with all of them
when it names none:

- **same**: the behaviour of the SDK named in the cell, or of all four
- **different**: a deliberate change, with the reason in the notes
- **missing**: not in 0.1.0; the notes say whether it is planned
- **won't do**: the notes give the reason

Path shorthand:

- `J:` is JS `packages/app-check/src`, and `JU:` is `packages/util/src`.
- `A:` is Android `appcheck/firebase-appcheck/src/main/java/com/google/firebase/appcheck`, and `AI:`
  is `A:internal`. `AD:`, `AP:`, `AR:` and `AX:` are the same package path in the
  `firebase-appcheck-debug` (`.../appcheck/debug`), `-playintegrity` (`.../appcheck/playintegrity`),
  `-recaptcha` (`.../appcheck/recaptcha`) and `-interop` (`.../appcheck`) modules.
- `I:` is iOS `FirebaseAppCheck/Sources`, and `IH:` is `I:Public/FirebaseAppCheck`. `G:` is
  `AppCheckCore/Sources` and `GR:` is `AppCheckRecaptchaProvider/Sources` of google/app-check.
- `C:` is C++ `app_check/src`, `CH:` is `C:include/firebase` and `CD:` is `C:desktop`.

## Summary

89 feature rows in 12 groups.

| Status | Rows |
|---|---|
| same | 31 |
| different | 45 |
| missing | 2 |
| won't do | 11 |

## What the Dart package is for

FlutterFire's `firebase_app_check` has no Linux implementation. On Windows it offers only the C++
debug provider, which keeps the token in memory, never refreshes it in the background
(`CD:app_check_desktop.cc:32-36,154-188`) and has no custom provider. On a desktop or a server no
attestation service exists, so the only providers that can work there are debug and custom.
`firebase_app_check_dart` is an App Check client for the Dart VM (macOS, Windows, Linux) and the web
(dart2js, dart2wasm) with those two providers, automatic refresh, rate control, optional persistence
and installation on the app's token seam, which Firestore, Auth, Database, Storage and the later
products read.

## Instance and configuration

| Feature | JS | Android | iOS | C++ | Dart | Status | Notes |
|---|---|---|---|---|---|---|---|
| Get an instance | `initializeAppCheck(app, options)` J:api.ts:66-120 | `getInstance(app)` A:FirebaseAppCheck.java:28-39; Kotlin `Firebase.appCheck` A:FirebaseAppCheck.kt:26-30 | `appCheckWithApp:` IH:FIRAppCheck.h:47-53 | `GetInstance(App*)` CH:app_check.h:130 | `FirebaseAppCheck(app, provider: ...)`, a factory constructor; `FirebaseAppCheck` is a `final class` | different | No instance cache and no static lookup; the constructor reads and sends nothing and does no I/O. The class is `final`, so it cannot be extended or implemented. |
| Install the provider | `options.provider`, per app J:public-types.ts:59-68 | `installAppCheckProviderFactory`, per instance AI:DefaultFirebaseAppCheck.java:111-123 | `setAppCheckProviderFactory:`, one per process I:Core/FIRAppCheck.m:56,180-182 | `SetAppCheckProviderFactory`, global CD:app_check_desktop.cc:30,79-83 | the required `provider:` constructor argument; `AppCheckProvider` is `abstract final`, with `DebugAppCheckProvider` and `CustomAppCheckProvider` | different | A closed set, so a provider added later cannot break an app's exhaustive `switch`. Per instance, as JS and Android. |
| No provider installed | the provider is a required option J:public-types.ts:63; a call before activation throws `use-before-activation` J:util.ts:32-38 | "No AppCheckProvider installed." AI:DefaultFirebaseAppCheck.java:195-199,259-261 | a default factory: debug on the simulator, DeviceCheck on a device I:DefaultProviderFactory/FIRDefaultProviderFactory.m:25-43 | `kAppCheckErrorInvalidConfiguration` CD:app_check_desktop.cc:110-113 | the constructor requires a provider; nothing is installed by default | same (JS) | A missing provider is a compile error. |
| Required options | `projectId`, `appId`, `apiKey`, unchecked J:client.ts:142-145 | `projectId` must not be null AI:NetworkClient.java:104-106 | `APIKey`, `projectID`, `googleAppID` non-empty I:Core/FIRAppCheckValidator.m:23-39 | `project_id`, `app_id`, `api_key`, unchecked CD:debug_token_request.h:42-51 | debug provider only: a malformed `apiKey`, `appId` or `projectId` is an `ArgumentError` at construction, a missing or empty one a `StateError` at the first exchange; the custom provider needs none | different | No error text contains the value. Through the token seam a `StateError` reaches the service as a failed result, not as a throw. |
| Auto-refresh default | `false` in code, ANDed with `automaticDataCollectionEnabled` J:api.ts:133-135,152-163 | the data-collection flag AI:DefaultFirebaseAppCheck.java:111-114 | stored value, then Info.plist, then data collection I:Core/FIRAppCheckSettings.m:60-95 | `true` CD:app_check_desktop.cc:36 | `autoRefresh` constructor argument, `true` by default, not tied to data collection | different | Upstream has four rules. A refresh sends no user data. |
| Auto-refresh switch | `setTokenAutoRefreshEnabled` J:api.ts:177-193 | `setTokenAutoRefreshEnabled` A:FirebaseAppCheck.java:72 | `isTokenAutoRefreshEnabled` I:Core/FIRAppCheck.m:184-190 | `SetTokenAutoRefreshEnabled` CH:app_check.h:152 | `setTokenAutoRefreshEnabled(bool)` and `isTokenAutoRefreshEnabled` | same | `false` cancels the timer; `true` schedules from the current token, if there is one. Both do nothing after `close()`. |
| Auto-refresh setting persisted | - | - | in UserDefaults I:Core/FIRAppCheckSettings.m:97-103 | - | in memory only: the `autoRefresh` constructor argument and the setter | same (JS, Android, C++) | iOS keeps the setting in UserDefaults (I:Core/FIRAppCheckSettings.m:97-103); Dart does not save it. |
| Network at activation | a listener that fetches when auto-refresh is on J:api.ts:107-117 | none at install AI:DefaultFirebaseAppCheck.java:116-123 | the refresher runs at once at init G:Core/AppCheckCore.swift:52-62 | - | the constructor sends nothing; the refresher starts when the first token is cached, from a request or from the store | different | No constructor uses the network, and a tool that never needs a token spends no exchange. |
| Close | `_delete()` removes listeners J:factory.ts:38-44 | `resetAppCheckState()`, test only AI:DefaultFirebaseAppCheck.java:136-142 | - | the destructor removes the instance C:common/app_check.cc:127-143 | `Future<void> close()`: idempotent; cancels the refresh timer and a request in flight; answers every waiting call; runs when the app is deleted | different | Every client in this repository has a `close()`. A custom callback that is running cannot be cancelled; its answer is dropped. |
| Several apps | state per app J:state.ts:52 | per app AI:StorageHelper.java:53-58 | per app I:Core/FIRAppCheck.m:266-273 | a map per app C:common/app_check.cc:65,105-110 | one instance and one stored record per app; nothing static | same | |
| Second instance for one app | `already-initialized` unless the options are equal J:api.ts:89-103 | one per app A:FirebaseAppCheck.java:37-39 | one per app I:Core/FIRAppCheck.m:148-151 | one per app C:common/app_check.cc:105-110 | `install: true` (the default) throws `StateError` while another instance is open on the app; `install: false` gives an independent instance that is not set on the app | different | An app that wants a private instance, such as the FlutterFire bridge, uses `install: false`. A closed instance does not block a new one. |

## Tokens

| Feature | JS | Android | iOS | C++ | Dart | Status | Notes |
|---|---|---|---|---|---|---|---|
| Get a token | `getToken(appCheck, forceRefresh)` J:api.ts:206-221 | `getAppCheckToken(forceRefresh)` A:FirebaseAppCheck.java:86 | `tokenForcingRefresh:completion:` IH:FIRAppCheck.h:93-96 | `GetAppCheckToken(force_refresh)` CH:app_check.h:157 | `Future<AppCheckToken> getToken({bool forceRefresh = false})`; throws `FirebaseAppCheckException` | same | A forced call whose exchange failed throws, even while the cached token is usable. A call that is not forced gets the cached token when the request fails while it has not expired. |
| Token fields | `{token}` only J:public-types.ts:86-91 | `getToken`, `getExpireTimeMillis` A:AppCheckToken.java:24-31 | `token`, `expirationDate` IH:FIRAppCheckToken.h:26-29 | `token`, `expire_time_millis` CH:app_check.h:52-58 | `AppCheckToken(token:, expireTime:)`, a `const` class; the time is UTC | same (Android, iOS, C++) | JS's `getToken` hides the expiry. |
| Limited-use token | `getLimitedUseToken` J:api.ts:238-242 | `getLimitedUseAppCheckToken` A:FirebaseAppCheck.java:99 | `limitedUseTokenWithCompletion:` IH:FIRAppCheck.h:106 | `GetLimitedUseAppCheckToken` CH:app_check.h:165 | `Future<AppCheckToken> getLimitedUseToken()`: one exchange with `limited_use: true`, never cached, stored or announced | same | Not shared between callers: a replay-protected backend consumes each token. |
| Validity margin | until expiry J:internal-api.ts:426-428 | 5 min AI:DefaultFirebaseAppCheck.java:47,326-329 | 5 min G:Core/AppCheckCore.swift:114,174-178 | until expiry CD:app_check_desktop.cc:56-62 | usable while more than `min(5 min, ttl/2)` remain | same (Android, iOS) | JS can hand out a token that expires on the way. The `ttl/2` term only matters below a 10-minute lifetime. |
| Shared exchange | one `exchangeTokenPromise` J:internal-api.ts:161-173 | `cachedTokenTask` reused AI:DefaultFirebaseAppCheck.java:200-204 | non-forced calls only G:Core/AppCheckCore.swift:121-153 | none CD:app_check_desktop.cc:90-117 | one session exchange in flight; forced calls join it | same (JS, Android) | A forced call that joined an unforced exchange and got the token it was asked to replace runs its own forced exchange. |
| Forced-refresh floor | - | - | - | - | a forced call within 30 s of the token's issue, while the token is usable, gets the cached token | different | A backend that rejects every token costs one exchange per 30 s, not one per request. |
| Token string check | - | must not be empty AI:DefaultAppCheckToken.java:59-62 | must be a string G:Core/APIService/AppCheckCoreToken+APIResponse.swift:41-44 | - | 1 to 8192 characters in U+0021 to U+007E; the JWT is not parsed | different | A token from the server or from a callback is untrusted input. A server token that fails it, or that contains the debug token (case-insensitive), is `fetch-parse-error`; a callback's is `provider-error`. |
| Clocks | wall clock J:internal-api.ts:426-428 | wall clock AI:DefaultFirebaseAppCheck.java:326-329 | wall clock G:Core/AppCheckCore.swift:174-184 | `std::time` CD:app_check_desktop.cc:56-62 | waits (gate windows, deadlines, timers, the forced floor) read a monotonic source; a token's age is the larger of the wall and monotonic readings | different | A clock moved forward or back neither ends a wait nor stretches a cached token. |

## Token stream

| Feature | JS | Android | iOS | C++ | Dart | Status | Notes |
|---|---|---|---|---|---|---|---|
| Listener API | `onTokenChanged` J:api.ts:261-330 | `addAppCheckListener`, `removeAppCheckListener` A:FirebaseAppCheck.java:106-117 | `FIRAppCheckAppCheckTokenDidChangeNotification` IH:FIRAppCheck.h:29-35 | `AddAppCheckListener`, `RemoveAppCheckListener` CH:app_check.h:175-178 | `Stream<AppCheckToken> get onTokenChanged`: broadcast, asynchronous, done after `close()` | different | A stream replaces the observer. A token equal to the last one emitted is dropped, and a stored token that is already in its last minutes is not announced. |
| Event contents | `{token}` J:public-types.ts:97 | `AppCheckToken` A:FirebaseAppCheck.java:111-116 | token string and app name I:Core/FIRAppCheck.m:255-262 | `AppCheckToken` CH:app_check.h:71 | `AppCheckToken`, token and expiry | same (Android, C++) | |
| Replay to a new listener | the valid cached token J:internal-api.ts:270-282 | the valid cached token AI:DefaultFirebaseAppCheck.java:171-174 | - | the valid cached token CD:app_check_desktop.cc:215-224 | none | same (iOS) | Products that read the token seam get their stream from the seam, which does not replay either. |
| Errors to listeners | to the observer's `error` J:internal-api.ts:401-424 | successes only AI:DefaultFirebaseAppCheck.java:285-302 | successes only G:Core/AppCheckCore.swift:189-206 | successes only CD:app_check_desktop.cc:64-70 | never | same (Android, iOS, C++) | An error event is an unhandled error for a listener without `onError`. |
| Listeners drive refresh | the first listener starts the refresher, the last stops it J:internal-api.ts:298-334 | refresh only while listeners exist AI:TokenRefreshManager.java:112-133 | not tied to listeners G:Core/TokenRefresh/AppCheckCoreTokenRefresher.swift:63-79 | - | not tied to listeners | same (iOS) | Storage, Auth and the other products that read the token seam never listen. |

## Refresh

| Feature | JS | Android | iOS | C++ | Dart | Status | Notes |
|---|---|---|---|---|---|---|---|
| Refresh moment | issued + ttl/2 + 5 min, at most expiry − 5 min J:internal-api.ts:374-395 | received + ttl/2 + 5 min; past expiry, expiry − 60 s AI:TokenRefreshManager.java:97-106 | the same time, but a non-forced call that keeps the token while 5 min remain G:Core/TokenRefresh/AppCheckCoreTokenRefresher.swift:142-161, G:Core/AppCheckCore.swift:84-96 | none CD:app_check_desktop.cc:154-188 | issue + `min(ttl/2 + 5 min, ttl − min(5 min, ttl/2))`, less the random lead below, and not earlier than 30 s after issue | same (JS, Android) | 35 minutes for a one-hour token. The second term covers lifetimes of 20 minutes or less. iOS in effect refreshes about 5 minutes before expiry. |
| Random lead | - | - | - | - | the due time minus `random × min(2 min, ttl/10)` | different | Instances on one store would otherwise refresh at the same moment and each exchange; the first one's new token is adopted by the others. |
| Retry after a failed refresh | 30 s doubling to 16 min J:constants.ts:31-39 | 30 s doubling to 16 min AI:DefaultTokenRefresher.java:36-37,84-90 | 30 s doubling to 16 min, plus up to 1 s G:Core/TokenRefresh/AppCheckCoreTokenRefresher.swift:27-28,175-190 | - | when the session gate opens, and not sooner than 30 s | different | One backoff, the gate's, not a second one beside it. |
| Pause in the background | - | cancelled when the app is backgrounded AI:TokenRefreshManager.java:66-83 | - | - | none | won't do | A late timer only delays the proactive refresh, and every call judges the token at its own time. |
| Expiry counted from | the response J:client.ts:102-107 | the response AI:DefaultAppCheckToken.java:54-57 | before the request G:Core/APIService/AppCheckCoreAPIService.swift:171, G:Core/APIService/AppCheckCoreToken+APIResponse.swift:56-58 | the response's fetch time CD:debug_provider_desktop.cc:352-353 | both clocks are read before the request is sent | same (iOS) | The token is never believed to live longer than it does. |
| `ttl` parsing | `^([\d.]+)(s)$`, then `Number()` J:client.ts:92-100 | `s` removed, `parseDouble`; JWT claims on failure AI:DefaultAppCheckToken.java:72-84 | every `s` removed, must be > 0 G:Core/APIService/AppCheckCoreToken+APIResponse.swift:52-55 | `strtol`, fraction dropped CD:debug_provider_desktop.cc:352 | `^([0-9]{1,9})(\.[0-9]{1,9})?s$` in integer arithmetic; under 60 s is `fetch-parse-error`, over 7 days is clamped to 7 days | different | JS accepts `1.2.3s`; a 1 s lifetime would mean an exchange per request. |

## Rate control

| Feature | JS | Android | iOS | C++ | Dart | Status | Notes |
|---|---|---|---|---|---|---|---|
| What is throttled | reCAPTCHA providers only J:providers.ts:66-112; not custom J:providers.ts:247-262 or debug J:internal-api.ts:119-154 | every provider, HTTP failures only AI:NetworkClient.java:130-132,196-197 | DeviceCheck, App Attest, reCAPTCHA G:DeviceCheckProvider/AppCheckCoreDeviceCheckProvider.swift:101; not debug G:DebugProvider/AppCheckCoreDebugProvider.swift:244-275 | - | every failed exchange of both providers, transport errors and callback failures included | different | A fast transport error or a throwing callback would otherwise repeat at the app's request rate. |
| Day-long block | 403, 404 J:providers.ts:309-314 | 400, 404 AI:RetryManager.java:91-97 | 400, 404 G:Core/Backoff/AppCheckCoreBackoffWrapper.swift:175-177 | - | none | different | Such a block ends only with a restart, and nothing shows those statuses never clear on the server. |
| Backoff formula | `1 s × 2^n ± 50 %`, cap 4 h JU:exponential_backoff.ts:34-75 | `2^(n × jitter) s`, jitter 1 to 1.5, cap 4 h AI:RetryManager.java:78-89 | `2^(n−1) s × (1 + r/2)`, cap 4 h G:Core/Backoff/AppCheckCoreBackoffWrapper.swift:152-159 | - | `min(1 s × 2^(n−1) × (0.5 + r), cap)`; cap 4 h when the server refused (a status other than 200, or a body that breaks a rule), 5 min otherwise | different | JS's shape with the cap after the jitter. The 5-minute class (no answer, or a custom callback failing) is this package's own. |
| Separate limited-use throttle | one per provider J:providers.ts:55 | one per provider AD:internal/DebugAppCheckProvider.java:228-241 | one per provider G:DeviceCheckProvider/AppCheckCoreDeviceCheckProvider.swift:52 | - | two gates per instance, session and limited-use, each with a generation number | different | A burst of limited-use failures counts once and does not stop session tokens. |
| Code of the failing call | `initial-throttle` J:errors.ts:30,58 | the server error AI:NetworkClient.java:196-205 | the server error G:Core/Backoff/AppCheckCoreBackoffWrapper.swift:96-99 | - | its own code, with `retryAfter` set; later calls get `throttled` | different | `throttled` also carries the `httpStatus` of the failure that started the pause. |
| Throttle persisted | in memory J:providers.ts:55 | in memory AI:RetryManager.java:38-39 | in memory G:Core/Backoff/AppCheckCoreBackoffWrapper.swift:39-40 | - | in memory | same | Every start begins open; a restart loop sends one refused exchange per start. The README states this. |

## Debug provider

| Feature | JS | Android | iOS | C++ | Dart | Status | Notes |
|---|---|---|---|---|---|---|---|
| Shape | a global `FIREBASE_APPCHECK_DEBUG_TOKEN` that bypasses the provider J:debug.ts:28,49-71, J:internal-api.ts:119-154 | `DebugAppCheckProviderFactory.getInstance()` AD:DebugAppCheckProviderFactory.java:40 | `FIRAppCheckDebugProviderFactory` IH:FIRAppCheckDebugProviderFactory.h:26 | `DebugAppCheckProviderFactory::GetInstance()` CH:app_check/debug_provider.h:47 | `DebugAppCheckProvider(debugToken: ...)` | same (Android, iOS, C++) | No page global switches a production page into debug mode. |
| Token sources | the global's string, else IndexedDB, else a new UUID J:debug.ts:67-71, J:storage.ts:66-122 | test provider, string resource, SharedPreferences, new UUID AD:internal/DebugAppCheckProvider.java:160-214 | `AppCheckDebugToken`, `FIRAAppCheckDebugToken`, the CLI configstore file on the simulator, a UserDefaults UUID G:DebugProvider/AppCheckCoreDebugProvider.swift:23-24,289-297,310-330, I:DebugProvider/FIRAppCheckDebugTokenConfigStore.m:28-39 | `SetDebugToken`, three environment variables, the CLI configstore file, a new UUID CD:debug_provider_desktop.cc:237-284 | the `debugToken:` constructor argument, or `debugProviderFromEnvironment({name, environment})` from `package:firebase_app_check_dart/io.dart`, which reads `FIREBASE_APPCHECK_DEBUG_TOKEN` by default and throws a `StateError` that names the variable, never its value | different | Explicit sources only. The configstore file is not read. The helper is not available on the web. |
| Token format check | - | - | not empty G:DebugProvider/AppCheckCoreDebugProviderAPIService.swift:53-56 | - | `ArgumentError`, without the value, unless the token is a version 4 UUID (case ignored) | different | The Firebase console issues and accepts UUID4 debug tokens. |
| Generate a token | `crypto.randomUUID()`, stored and printed J:storage.ts:80-118 | `UUID.randomUUID()`, stored AD:internal/DebugAppCheckProvider.java:206-209 | `UUID()`, stored in UserDefaults G:DebugProvider/AppCheckCoreDebugProvider.swift:289-297 | a new UUID each run CD:debug_provider_desktop.cc:283-284 | `DebugAppCheckProvider.generateDebugToken()`, a static method, returns a lowercase version 4 UUID from `Random.secure()`; never stored or printed | different | The caller registers the token in the Firebase console. `Random.secure()` also works outside a secure context on the web. |
| Token printed | `console.log` J:api.ts:80-86 | `Log.d` AD:internal/DebugAppCheckProvider.java:91-110 | a warning I:DebugProvider/FIRAppCheckDebugProvider.m:128-132 | a warning CD:debug_provider_desktop.cc:288-299 | never; with a `logger`, one warning that a debug provider is in use, without the token | won't do | Whoever holds the debug token gets App Check tokens until it is deleted. |
| Failure hints | throttle warnings only J:internal-api.ts:141-150 | a 403 hint by source, with the token AD:internal/DebugAppCheckProvider.java:250-284 | a hint by source I:DebugProvider/FIRAppCheckDebugProvider.m:148-165 | a 403 hint CD:debug_provider_desktop.cc:356-361 | with a `logger`, a warning for a failed exchange with the code, the HTTP status and the `serverStatus` | different | No log line carries a token. |
| Release-build guard | - | the string resource is ignored in a non-debuggable build AD:internal/DebugAppCheckProvider.java:184-196 | the configstore file only on the simulator I:DebugProvider/FIRAppCheckDebugTokenConfigStore.m:28-34 | - | none in this package | different | Servers, CI jobs and tools use a debug token on purpose, and `dart.vm.product` cannot tell them from a shipped app. The FlutterFire bridge (`firebase_app_check_dart_platform`, a separate package that does not exist yet) is the place for a release-mode check. |
| Read the debug token back | `getDebugToken`, internal J:debug.ts:36-47 | - | `localDebugToken`, `currentDebugToken` IH:FIRAppCheckDebugProvider.h:76,89 | - | no getter | won't do | No public member returns the secret. |

## Custom provider

| Feature | JS | Android | iOS | C++ | Dart | Status | Notes |
|---|---|---|---|---|---|---|---|
| Custom provider | `new CustomProvider({getToken})` J:providers.ts:239-285 | implement `AppCheckProvider` A:AppCheckProvider.java:33-42 | implement `FIRAppCheckProvider` IH:FIRAppCheckProvider.h:26-45 | subclass `AppCheckProvider` CH:app_check.h:79-106 | `CustomAppCheckProvider(getToken: ...)`, a callback that returns an `AppCheckToken` | same (JS) | A callback, not a subclass. It makes no HTTP request and needs no API key. |
| Told it is limited-use | not told J:providers.ts:247, J:internal-api.ts:250 | a second method that defaults to `getToken` A:AppCheckProvider.java:40-42 | an optional method that falls back I:Core/FIRInternalAppCheckProvider.m:47-53 | the default warns and falls back C:common/app_check.cc:73-81 | the callback's required named `limitedUse` argument; no fallback | different | A session token consumed by a replay-protected backend breaks later calls. |
| Told it is forced | - | - | - | - | the callback's required named `forceRefresh` argument; for a forced session request, returning the token it was asked to replace is `provider-error` | different | `getToken(forceRefresh: true)` then throws. A service that reads the token seam gets the cached token while it is usable. |
| Issue time | JWT `iat`, seconds compared with milliseconds J:providers.ts:252-262 | JWT `iat`, for a raw token AI:DefaultAppCheckToken.java:136-146 | `receivedAtDate`, default now I:Core/FIRAppCheckToken.m:35-36 | - | the moment the callback returns; no claim is read | different | A JWT claim nobody verified is not trusted. |
| Result checks | - | - | - | - | the token rule (1 to 8192 characters in U+0021 to U+007E); at least 60 s of life; an expiry over 7 days is clamped to 7 days | different | A callback's result is validated like server data. A failing result is `provider-error`. |
| Deadline and late answer | - | - | - | - | 7 s, then `provider-timeout`; a late session answer that passes the checks is cached and resets the session gate, a late limited-use answer is dropped | different | A bridge to a native attestation may need more than 7 s. |

## Other providers

| Feature | JS | Android | iOS | C++ | Dart | Status | Notes |
|---|---|---|---|---|---|---|---|
| reCAPTCHA v3 | `ReCaptchaV3Provider(siteKey)` J:providers.ts:48-137 | - | - | - | none | missing | Planned for the web through `secure_flow`; the README says "later". |
| reCAPTCHA Enterprise | `ReCaptchaEnterpriseProvider(siteKey)` J:providers.ts:145-233 | `RecaptchaAppCheckProviderFactory.getInstance(siteKey)` AR:RecaptchaAppCheckProviderFactory.java:40 | `FIRRecaptchaProvider initWithApp:siteKey:` IH:FIRRecaptchaProvider.h:41 | - | none | missing | Planned with reCAPTCHA v3. The action is `fire_app_check` (JS J:recaptcha.ts:128, Android AR:internal/RecaptchaAppCheckProvider.java:54), not iOS's `app_check_ios` GR:Public/AppCheckRecaptchaProvider.swift:34. |
| Play Integrity | - | `PlayIntegrityAppCheckProviderFactory.getInstance()` AP:PlayIntegrityAppCheckProviderFactory.java:35 | - | a stub on desktop C:stub/play_integrity_provider_stub.cc:22-23 | none | won't do | The attestation call is native. A `CustomAppCheckProvider` can bridge FlutterFire's native tokens. |
| DeviceCheck | - | - | `FIRDeviceCheckProvider initWithApp:` IH:FIRDeviceCheckProvider.h:42 | a stub on desktop C:stub/device_check_provider_stub.cc:22-23 | none | won't do | The attestation call is native. |
| App Attest | - | - | `FIRAppAttestProvider initWithApp:` IH:FIRAppAttestProvider.h:41; resets after a 403 G:AppAttestProvider/AppCheckCoreAppAttestProvider.swift:350-356 | a stub on desktop C:stub/app_attest_provider_stub.cc:22-23 | none | won't do | Three stateful endpoints and no plugin to use them. |

## Exchange request

| Feature | JS | Android | iOS | C++ | Dart | Status | Notes |
|---|---|---|---|---|---|---|---|
| Transport | REST, JSON, `fetch` J:client.ts:60-67 | REST, JSON, `HttpURLConnection` AI:NetworkClient.java:156-167 | REST, JSON, `URLSession` G:Core/APIService/AppCheckCoreAPIService.swift:145-147 | REST, JSON, libcurl CD:debug_provider_desktop.cc:341-345 | one JSON POST of the `exchangeDebugToken` method through the shared `sendCapped` of `_firebase_transport_dart` | same | No published proto, and the web cannot speak gRPC. |
| Host | `content-firebaseappcheck.googleapis.com` J:constants.ts:17-18 | `firebaseappcheck.googleapis.com` AI:NetworkClient.java:55-62 | the same G:Core/APIService/AppCheckCoreAPIService.swift:19 | the same CD:debug_token_request.h:31-32 | `firebaseappcheck.googleapis.com` on every platform | same (Android, iOS, C++) | Only JS uses the `content-` host. |
| API key | `?key=` J:client.ts:145 | `?key=` AI:NetworkClient.java:133 | `X-Goog-Api-Key` G:Core/APIService/AppCheckCoreAPIService.swift:17,149-151 | `X-Goog-Api-Key` CD:debug_token_request.h:34,51 | the `X-Goog-Api-Key` header | same (iOS, C++) | Proxies, browser histories and HTTP library errors record URLs. |
| Debug body field | `debug_token` J:client.ts:146-149 | `debugToken` AD:internal/ExchangeDebugTokenRequest.java:27 | `debug_token` G:DebugProvider/AppCheckCoreDebugProviderAPIService.swift:27 | `debug_token` CD:debug_token_request.fbs:18 | `{"debug_token": ...}` | same (JS, iOS, C++) | |
| `limited_use` | only when true J:internal-api.ts:242, J:providers.ts:89-91 | only when true AD:internal/ExchangeDebugTokenRequest.java:42-44 | always G:DebugProvider/AppCheckCoreDebugProviderAPIService.swift:58-61 | always CD:debug_provider_desktop.cc:393 | only when true | same (JS, Android) | |
| Heartbeat header | `X-Firebase-Client` J:client.ts:50-59 | `X-Firebase-Client` AI:NetworkClient.java:168-171 | `X-firebase-client` I:Core/FIRHeartbeatLogger+AppCheck.m:20-24 | - | not sent | won't do | C++ desktop does not send it either. The package keeps `packageVersion` in `lib/src/version.dart`, but nothing sends it. |
| Platform identity headers | - | `X-Android-Package`, `X-Android-Cert` AI:NetworkClient.java:173-175 | `X-Ios-Bundle-Identifier` G:Core/APIService/AppCheckCoreAPIService.swift:18,153-155 | - | none | won't do | A value typed into a Dart program is a claim nobody checked. A key restricted to a platform may refuse the request; the README says so. |
| Accepted status | exactly 200 J:client.ts:74-78 | any 2xx AI:NetworkClient.java:265-267 | any 2xx G:Core/APIService/AppCheckCoreAPIService.swift:208 | `HttpSuccess` CD:debug_provider_desktop.cc:347 | exactly 200; any other is `fetch-status-error` | same (JS) | A 204 has no token to read. |
| Error body | not read J:client.ts:74-78 | `error.code` and `error.message` into the message AI:HttpErrorResponse.java:32-40 | kept raw in the error G:Core/Errors/AppCheckCoreHTTPError.swift:23-37 | in the message CD:debug_provider_desktop.cc:363-370 | `error.status` (as `serverStatus`, only if it is 1 to 64 capital letters or underscores) and `error.message` (as `serverMessage`), with control and invisible characters removed, a verbatim echo of the debug token replaced by `<redacted>` and 1 KiB kept; in fields only, never in `message`. A 200 whose token contains the debug token is refused | different | Server text is not part of the exception's message or `toString`. |
| Deadline | none J:client.ts:67 | none AI:NetworkClient.java:260-263 | - | - | 7 s from the send to the end of the body, one attempt; `fetch-timeout` | different | Inside the 8 s response deadline of the token seam, so a caller gets an answer before it gives up. |
| Caps and redirects | no cap J:client.ts:80-88 | no cap AI:NetworkClient.java:187-194 | - | - | 16 KiB caps on the body; redirects refused (`fetch-network-error`); the origin is fixed at construction | different | A body over the cap on a 200 is `fetch-parse-error`. |
| Base URL override | - | - | staging from `_AppCheckUseStaging` G:Core/APIService/AppCheckCoreAPIService.swift:22-23 | - | `serverOrigin`, `@visibleForTesting`: `https`, or `http` to a loopback host | different | No environment variable or page global changes it. |

## Persistence

| Feature | JS | Android | iOS | C++ | Dart | Status | Notes |
|---|---|---|---|---|---|---|---|
| Store | IndexedDB J:indexeddb.ts:21-24 | SharedPreferences AI:StorageHelper.java:39-58 | Keychain G:Core/Storage/AppCheckCoreStorage.swift:33,48-51 | memory CD:app_check_desktop.cc:32-36 | an optional `store:` (`KeyValueStore`, re-exported from `firebase_installations_dart`); none means memory | different | The token is an optimization, so memory is a valid choice. The README lists `FileKeyValueStore` for the VM and `IndexedDbKeyValueStore` for the browser. The store is never closed here. |
| Record | `{token, expireTimeMillis, issuedAtTimeMillis}` under `<appId>-<appName>` J:client.ts:103-107, J:indexeddb.ts:149-151 | `{token, receivedAt, expiresIn}` AI:DefaultAppCheckToken.java:36-38,108-120 | token, expiry, received date under `app_check_token.<service>.<resource>` G:Core/AppCheckCore.swift:50-51 | - | `{"v":1,"token","issuedAt","ttl"}` (times in milliseconds) under `app_check/<persistenceKey>/token`; only the session token | same (Android) | An issue time and a lifetime, as Android's received time and duration. No limited-use token, debug token or throttle state is written. |
| Stored record checks | an expired token is dropped J:internal-api.ts:89-99 | an unreadable token is cleared AI:StorageHelper.java:94-119 | refused under 5 min or received in the future G:Core/AppCheckCore.swift:174-184 | - | a record is rejected for one of seven reasons (too long, not JSON, unknown version, invalid token, invalid times, issued in the future, expired); a rejected record is removed unless another writer replaced it | different | Anyone who can write the store can plant a record, so every field is untrusted. Each reason except "expired" is logged once. |
| Load | at activation J:api.ts:143-150 | at construction, in the background; calls wait AI:DefaultFirebaseAppCheck.java:90,94-109,188 | Keychain on every call G:Core/AppCheckCore.swift:165-172 | - | at the first call, for at most 500 ms | different | A constructor does no I/O, and a blocked store cannot break the 8 s response deadline. |
| Write | awaited J:internal-api.ts:215-218 | in the background AI:DefaultFirebaseAppCheck.java:319-321 | awaited G:Core/AppCheckCore.swift:192 | - | not awaited; every token of the instance's own exchange is written | same (Android) | |
| Store failure | a warning, then memory J:storage.ts:32-64 | cleared, never thrown AI:StorageHelper.java:94-119 | a Keychain error; a read error falls through to an exchange G:Core/AppCheckCore.swift:155-163 | - | caught, logged once per operation, memory continues | same (JS) | `Error`s are caught too. |
| Sharing between instances and tabs | tabs share IndexedDB, read at activation J:api.ts:143-150 | - | - | - | a record issued later than the cached token is adopted at the load, before each proactive refresh and when `store.changes` reports the key (IndexedDB only) | different | Records are ordered by issue time, so a forced refresh is never discarded for a record that expires later. |
| Encryption at rest | - | - | Keychain G:Core/Storage/AppCheckCoreStorage.swift:30-33 | - | none; the record is not encrypted | different | Other processes of the same user (file store) and every script of the origin (IndexedDB) can read it, as in JS. The README says so. |

## Errors, logging and secrets

| Feature | JS | Android | iOS | C++ | Dart | Status | Notes |
|---|---|---|---|---|---|---|---|
| Error type | `FirebaseError` `appCheck/<code>` J:errors.ts:20-32 | `FirebaseException` with a message AI:NetworkClient.java:198-204 | `NSError`, codes 0 to 4 IH:FIRAppCheckErrors.h:22-39 | `AppCheckError`, codes 0 to 5 CH:app_check.h:28-46 | `FirebaseAppCheckException extends FirebaseException`, plugin `firebase_app_check`, with `httpStatus`, `serverStatus`, `serverMessage`, `retryAfter` and `cause` | different | Kebab-case codes, as every client of the repository. |
| Codes | 11 codes J:errors.ts:20-32 | none | 5 codes IH:FIRAppCheckErrors.h:22-39 | 6 codes CH:app_check.h:28-46 | `fetch-network-error`, `fetch-timeout`, `fetch-status-error`, `fetch-parse-error`, `throttled`, `provider-error`, `provider-timeout`, `app-check-closed`; listed in `firebaseAppCheckExceptionCodes` | different | JS's fetch names and `throttled` are kept. `storage-*`, `recaptcha-error`, `initial-throttle`, `already-initialized` and `use-before-activation` are not used. Programming errors are `ArgumentError` and `StateError`. |
| Messages | the original error text and the raw `ttl` J:errors.ts:43-50, J:client.ts:94-98 | the server body AI:NetworkClient.java:200-204 | the response body G:Core/Errors/AppCheckCoreHTTPError.swift:29-37 | the response body CD:debug_provider_desktop.cc:365-369 | fixed texts; server text only in `serverMessage`; `cause` is never rendered | different | A callback's own text may hold a secret, so `cause` is kept as an object and never printed. |
| Request URL in errors | the `fetch` error text, which can name the `?key=` URL J:client.ts:66-71 | an `IOException` from the connection propagates AI:NetworkClient.java:125-136 | - | - | never: a transport exception is not kept as `cause`, because an HTTP library's text prints the URL | different | Errors never carry the URL, so a `?key=` could not leak; the key is in a header anyway. |
| Logging | a logger and `console.log` J:storage.ts:41,59,108 | `Log` AD:internal/DebugAppCheckProvider.java:109 | the Firebase logger level I:Core/FIRAppCheck.m:73-74 | `LogWarning` CD:debug_provider_desktop.cc:245-248 | the `logger:` argument, an `AppCheckLogger` function of `(AppCheckLogLevel, String)`; seven fixed lines; silent without one | different | The library opens no output channel unasked. No line holds a token, the API key, a URL, a body or a server's or callback's text. |
| `toString` | - | - | - | - | `AppCheckToken` and `DebugAppCheckProvider` print `<redacted>` for the secret; `FirebaseAppCheckException` prints code, message and HTTP status only | different | No `toString` in the package prints a debug token, an App Check token or the API key. |

## Use by other products and emulator

| Feature | JS | Android | iOS | C++ | Dart | Status | Notes |
|---|---|---|---|---|---|---|---|
| Interface for products | `FirebaseAppCheckInternal` J:types.ts:22-39 | `InteropAppCheckTokenProvider` AX:interop/InteropAppCheckTokenProvider.java:22-49 | `FIRAppCheckInterop` I:Core/FIRAppCheck.m:208-243 | a function registry CD:app_check_desktop.cc:238-247 | a seam object, `FirebaseAppCheck.tokenProvider` (an `AppCheckTokenProvider` that is also a `LimitedUseAppCheckTokenProvider`, from `firebase_app_dart`), set as `app.appCheckProvider` when `install` is true | same | It never throws and answers within the 8 s response deadline: its own timer fires at 7.75 s. |
| Failure on the interface | the placeholder and the error J:internal-api.ts:40-54,430-435 | the placeholder and the error AI:DefaultAppCheckTokenResult.java:30,43-45 | the placeholder and the error G:Core/AppCheckCoreTokenResult.swift:17,38-43 | an error, no token CD:app_check_desktop.cc:166-174 | `AppCheckTokenResult.failure(error)`, whose token is the placeholder | same (JS, Android, iOS) | A limited-use failure is also the placeholder (Android, iOS AI:DefaultFirebaseAppCheck.java:226-248); JS rejects. |
| Last minutes of a token | the still-valid token with `internalError` J:internal-api.ts:193-205 | the placeholder once under 5 min AI:DefaultFirebaseAppCheck.java:191-221 | the placeholder G:Core/AppCheckCore.swift:174-178 | - | when the request fails, the unexpired cached token: without the error while it is usable, with the error in its last minutes | same (JS) | Dropping the token would not make the request succeed. |
| After `close()` | - | - | - | - | the seam object stays on the app, unbound, and answers an empty token with a `StateError`, so services send no header; a new `FirebaseAppCheck` on the app binds it again | different | Firestore, Auth and Database keep the provider they read at creation. Create App Check before them. |
| Emulator | - | - | - | - | none | same | No App Check emulator exists. An app on emulators creates no instance or uses a custom provider with a fixed string. |
| Library version registration | `registerVersion` J:index.ts:85 | `fire-app-check` A:FirebaseAppCheckRegistrar.java:47,78 | `fire-app-check` I:Core/FIRAppCheckComponent.m:34 | `DEFINE_FIREBASE_VERSION_STRING` C:common/app_check.cc:62 | none | won't do | There is no platform logging service in this repository. Upstream it feeds the heartbeat header, which this package does not send. |
| Token supplied by a server app | `FirebaseServerApp.settings.appCheckToken`, read by Functions JS `packages/functions/src/context.ts:58-59` | - | - | - | none; a server passes a `CustomAppCheckProvider` that returns its token | won't do | Dart has no `FirebaseServerApp`. |
| Language idioms | - | Kotlin `Firebase.appCheck`, `component1`, `component2` A:FirebaseAppCheck.kt:26-44 | Swift names IH:FIRAppCheck.h:30-53 | `...LastResult()` futures CH:app_check.h:160,169 | none | won't do | As on the other parity tabs. |
