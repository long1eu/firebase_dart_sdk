# Data Connect decisions

The decisions behind `firebase_data_connect_dart` (`firebase_data_connect/firebase_data_connect_dart`): where the
package differs from the official SDKs and why, and which alternatives were considered and rejected.
[remote_config_decisions.md](remote_config_decisions.md), [database_decisions.md](database_decisions.md) and
[storage_decisions.md](storage_decisions.md) are the models of this document; [contributing_a_product.md](contributing_a_product.md)
has the rules every product client follows. The comparison with the official SDKs, feature by feature, is in
[data_connect_parity.md](data_connect_parity.md); the user-facing description is the
[guide](guides/data_connect.md).

The document has five parts:

1. departures from the upstream SDKs (numbers 1 to 10, 12, 13 and 15 to 18);
2. a departure from the repository's shared rules (number 11);
3. a departure from the core client's first design (number 14), so the entries are numbers 1 to 18;
4. the alternatives considered, D1 to D18;
5. the facts to measure against a real service, P1 to P17, with what was measured.

Which SDK each area follows:

- the REST protocol and the web headers: the JS SDK;
- the gRPC protocol, the routing headers and the protos: the iOS SDK (its protos are a superset of Android's);
- unary retry: none of them (see departure 1);
- the generated-code surface: FlutterFire's `firebase_data_connect` 0.4.2, which is what the generator targets.

Every entry ends with a "Pinned by" line that names the tests that assert what the entry says, or says "not pinned
yet", and an "Implemented in" line that names the code that does it. Tests are named by file and by the name of a
test or group in it, under `firebase_data_connect/firebase_data_connect_dart/test/` unless a path says otherwise.

Path shorthand for upstream code:

| Short | Meaning |
|---|---|
| `JS/` | `firebase-js-sdk/packages/data-connect/src/` at a086865 |
| `AND/` | `firebase-android-sdk/firebase-dataconnect/src/main/kotlin/com/google/firebase/dataconnect/` at 2cfdd03 |
| `IOS/` | `data-connect-ios-sdk/Sources/` at f06f9e3 |
| `FF/` | `flutterfire/packages/firebase_data_connect/firebase_data_connect/` at 6a80b1b (0.4.2) |

"Implemented in" names files under `firebase_data_connect/firebase_data_connect_dart/lib/src/`.

## Departures from upstream

### 1. Retry after `unauthenticated`

**What differs.** The client retries a unary call after `unauthenticated` only if it sent an ID token. It then
invalidates the Auth token (forced at most once per 60 seconds), never the App Check token in 0.1.0, and sends the
call once more if a different token came back.

**The failure it fixes.** Android forces both tokens and retries unconditionally, spending an App Check attestation
per failure; its own TODO says so (`AND/core/DataConnectGrpcClient.kt:109-136`, comment at `:128-129`). JS retries
only when this call's token differs from the previous call's (`JS/network/transport.ts:315-332`), so a cached token
revoked on the server fails every call until it expires. iOS never retries.

**Consequences.** A signed-out user calling an `@auth(level: USER)` operation costs one request and no attestation.
A second refusal within 60 seconds of a forced refresh is not retried: the token source does not force again, the
tokens come back unchanged and the call ends `unauthenticated`. Mutations follow the same rule on the assumption that
the server refuses before it runs the operation (Android does the same). Production does: a refused insert left its primary key free (fact P14).

If the forced Auth token cannot be had on the second attempt, the call ends with that token failure and no cause, not
with the `unauthenticated` refusal of the first attempt: a forced token that is too long is `failed-precondition`, and a
forced refresh that throws gives the code of that failure.

**Pinned by.** `retry_test.dart`: "auth changed: sent once more with the new token", "unchanged (sameTokensAs): no
second request", "second refusal within 60 s: no retry", "only TokenKind.auth is invalidated, never appCheck", "an app
without an Auth provider". The 60-second rule: `_firebase_transport_dart/test/tokens_test.dart`. Mutations: "mutation
retried once" in `retry_test.dart`; fact P14 (the server refuses before it runs the operation) is measured in production. The second-attempt token failure: the group "a token
failure on the second attempt is returned as it is" in `retry_test.dart`.

Implemented in: `retry.dart` (`OperationRunner.run`); the 60-second rule is `TokenSource.authForcedRefreshMinInterval` of `_firebase_transport_dart`.

### 2. Integers beyond ±(2^53 − 1) in variables

**What differs.** An `int` outside ±(2^53 − 1) in variables throws `ArgumentError` from `execute()`, naming the path
and not the value. On dart2js, where every integral number is an `int` (`jsonDecode('1e20') is int`), a number beyond
that bound cannot be told from a double, so it is sent as the finite double it is, as the VM and dart2wasm send 1e20;
only an infinite one is refused there.

**The failure it fixes.** A `google.protobuf.Struct` holds numbers as doubles, so the value would be rounded on its
way to the server. GraphQL `Int64` is not affected: generated helpers send it as a decimal string.

**Pinned by.** `values_test.dart`: "2^53 + 1 throws, naming the path and not the value" (VM and dart2wasm), "2^53 - 1
and -(2^53 - 1) are sent", and "1e20 decoded from JSON is a finite double and is sent, on every platform".

Implemented in: `value/json_values.dart` (`checkVariables`), called by `api/refs.dart`.

### 3. Integral doubles become `int`

**What differs.** In results, a number is an `int` when it is integral and within ±(2^53 − 1), on gRPC and on REST.

**The failure it fixes.** gRPC would give `3.0` where JSON gives `3`, so one app would decode differently on the VM
and on the web. The rule makes both platforms agree; a `Float` is read as `(v as num).toDouble()`. Whether
production writes `3` or `3.0` is fact P5; the rule handles both.

**Pinned by.** `values_test.dart`: the group "results: numbers, on both decoders".

Implemented in: `value/json_values.dart` (`resultNumber`, `normalizedResult`), used by both `transport/grpc/struct_codec.dart` and `transport/rest/rest_decode.dart`.

### 4. `cacheOnly` on a miss, and with no cache

**What differs.** `FetchPolicy.cacheOnly` throws a `DataConnectException` with the code `cacheMiss` and sends
nothing when the cache has no result for the caller, and also when the instance has no cache (no `CacheSettings`,
or a store that could not be used). Without a cache `preferCache` and `serverOnly` go to the server and report
`DataSource.server`. The FlutterFire-shaped library maps its `QueryFetchPolicy` to the core's and reports the
miss as a `DataConnectError` of kind `cacheMiss`.

**The failure it fixes.** FlutterFire sends `cacheOnly` to the server (`FF/lib/src/core/ref.dart:281-296`); iOS
returns null data, which typed code cannot tell from an empty result; JS throws `other`, which an application cannot
tell from any other failure. JS also answers a later `preferCache` from an implicit last-result map that never
expires when no cache is configured (`JS/core/query/QueryManager.ts:77-91,262-271`); that is not done here.

**Pinned by.** `cache/cache_policy_test.dart`: the group "without a cache" and "nothing cached: preferCache and
serverOnly ask the server, cacheOnly is cache-miss without a request"; `query_execute_test.dart`: "execute asks the
server again: no result is kept"; `compat/compat_test.dart`: "through a ref: cacheOnly is cacheMiss with no call".

Implemented in: `api/data_connect.dart` (`DataConnect.fetchQuery`); the compat mapping is `compat/refs.dart`.

### 5. REST error codes from the body first

**What differs.** On REST the status of a failed call is taken from the body (`error.status`, then the
grpc-gateway form's integer `code`) before the HTTP status.

**The failure it fixes.** JS maps every status but 401 to `other` (`JS/network/rest/fetch.ts:130-136`), so a caller
cannot tell `not-found` from `permission-denied`.

**Pinned by.** `rest_errors_test.dart`: the group "order" and "every row of SHARED's table".

Implemented in: `transport/rest/rest_decode.dart` (`decodeErrorBody`).

### 6. Compat: refs made before `useDataConnectEmulator` use the emulator

**What differs.** In the FlutterFire-compatible library, `useDataConnectEmulator` closes the core client and the next
operation creates one for the emulator; references made earlier use it.

**The failure it fixes.** FlutterFire references keep the old transport (`FF/lib/src/firebase_data_connect.dart:184-199`),
so a ref made at import time of generated code keeps talking to production after the emulator is selected.

**Pinned by.** `compat/compat_emulator_test.dart`: the group "departure 6.1-6: refs made before the switch use the
emulator".

Implemented in: `compat/firebase_data_connect.dart` (`useDataConnectEmulator`, `coreClientOf`).

### 7. Security rules

**What differs.** Response caps (16 MiB on success, 16 KiB for REST error bodies), refused redirects, a data depth
limit of 100, redaction (no token, key, URL query, variables or result data in a
`DataConnectException.message`, `toString` or log line) and
the shared token rules (providers read per call, tokens bound to one origin and single-use).

**The failure it fixes.** JS reads `response.json()` with no cap (`JS/network/rest/fetch.ts:118`) and logs the whole
error body (`:131`). `package:http` prints the request URI in a `ClientException`, and the REST URL carries the API
key, so no transport exception ever becomes a `cause`: for a transport failure `cause` is null and the message names
only the failure.

**Pinned by.** `security/limits_test.dart` (the caps and the refused redirects), `security/leakage_test.dart` (no
secret in a message, `cause` or `toString`), `grpc_depth_test.dart` and `values_test.dart` (the depth limit), and
`_firebase_transport_grpc_dart/test/channel_test.dart` "with isTimelineLoggingEnabled, no timeline event records the
token".

Implemented in: `transport/rest/rest_transport.dart` (the REST caps, no redirects: gRPC has none), `transport/grpc/grpc_transport.dart` and `InboundLimitStream` of `_firebase_transport_grpc_dart` (the gRPC cap), `_UntracedChannel` in `_firebase_transport_grpc_dart/lib/src/grpc_channel.dart` (no timeline events), `value/json_values.dart` (depth), `errors.dart` (messages), and the shared `TokenSource` and `applyTokens` of `_firebase_transport_dart`.

### 8. Client identification headers

**What differs.** `x-client-version: dart/<package version>` and `x-goog-api-client` with `gl-dart/<runtime>`.

**The failure it fixes.** FlutterFire writes its package version where the Dart version belongs
(`FF/lib/src/common/common_library.dart:30-31`), and the headers say `flutter/` on a program that has no Flutter.
Production accepts `dart/<version>` (fact P8).

**Pinned by.** `metadata_test.dart`: "exact headers, in order, for a" and "exact headers for a"; `version_test.dart`:
"packageVersion is the version of pubspec.yaml".

Implemented in: `transport/transport.dart` (`TransportConfig.apiClient`, `clientVersion`), `version.dart`.

### 9. A deadline for every attempt

**What differs.** Each attempt has a deadline of 60 seconds by default (`requestTimeout`), token wait included; a
call retried after `unauthenticated` can take up to twice that.

**The failure it fixes.** No SDK sets a unary deadline. A REST request has no keepalive, so without a deadline its
wait has no bound. A timed-out mutation may have run; it is never retried.

**Pinned by.** `deadline_test.dart`: "60 s default", "zero or negative throws ArgumentError", "the token wait counts
against the attempt", "a timed-out mutation is not retried".

Implemented in: `api/data_connect.dart` (`requestTimeout`) and `retry.dart`.

### 10. Compat: subscribe streams across an emulator switch

**What differs.** Subscribe streams made before `useDataConnectEmulator` end with `client-closed`.

**The failure it fixes.** FlutterFire's keep the old transport and stay attached to production.

**Pinned by.** `compat/compat_emulator_test.dart`: the group "departure 6.1-10: subscribe streams from before the
switch".

Implemented in: `compat/firebase_data_connect.dart` (`useDataConnectEmulator`) and `compat/refs.dart` (`QueryRef.subscribe`).

### 12. Error extensions differ between platforms

**What differs.** An unknown key of a GraphQL error's `extensions` appears on the web (REST keeps every key of the
JSON object) and not on the VM (gRPC drops fields newer than the copied protos).

**Why it is listed.** It is not a fix: it is the cost of two decoders (D3 in the table below). It is listed so the asymmetry is
known. For the six known keys (`file`, `code`, `debugDetails`, `resource`, `warningLevel`, `workarounds`) both
platforms drop the default values and give the same map when the server writes names (`"code":"NOT_FOUND"`). They
differ in two places: REST keeps a numeric `code` (`5`) as the number the server
sent, where gRPC writes the name (`NOT_FOUND`); and REST keeps each `workarounds` entry as sent, including fields
that hold their default, where gRPC leaves an empty field out of the entry. `GraphqlError.errorCode` reads both forms and
gives the same `DataConnectExceptionCode`.

**Pinned by.** `extensions_test.dart`: "unknown key, web only" (the asymmetry), "the six known keys" (the agreement).
The two gaps in the paragraph above (a numeric `code`, a `workarounds` entry) are not pinned yet.

Implemented in: `transport/grpc/struct_codec.dart` (`decodeGraphqlError`) and `transport/rest/rest_decode.dart` (`restExtensions`).

### 13. Compat: `Timestamp` writes fractions and negative times correctly

**What differs.** FlutterFire's `Timestamp.toJson` pads the fraction on the right, so 12 ms is written as `.120`
(120 ms): every fraction below 0.1 s is corrupted when a mutation writes it. Its `Timestamp.fromJson` truncates
the seconds of a time before the epoch towards zero, so `1969-12-31T23:59:59.5Z` reads as second 0 instead of −1.
This package's `toJson` pads on the left to nine digits, and its `fromJson` uses floor division, so the value
written is the value given and the value read is the value written. Nanoseconds outside 0 to 999999999 given to the
constructor are not checked.

**Why.** A port that copies the bug writes wrong data silently. Parity with FlutterFire is kept for the API, not
for this arithmetic.

**Pinned by.** `compat/compat_test.dart`, the group "Timestamp departure from FlutterFire (lead ruling 2)": "toJson
pads the fraction on the left: 12 ms is .012", "12 ms survives fromJson and toJson", "fromJson floors the seconds of a
time before the epoch", "a negative time survives toJson and fromJson".

Implemented in: `compat/timestamp.dart` (`Timestamp.toJson` pads on the left; `Timestamp.fromJson` floors).

### 15. A connection lost mid-call is `unavailable` on gRPC

**What differs.** When the connection drops while a gRPC call is open (a keepalive ping left unanswered, a reset
socket), the call ends `unavailable`. `package:grpc` 5.2.0 reports some of these losses as `UNKNOWN`: it wraps any
non-gRPC error of the response stream in `GrpcError.unknown` (`client/call.dart`, `ClientCall._onResponseError`).
An `UNKNOWN` that `package:grpc` made itself (see `isFromServer`) becomes `unavailable`; an `UNKNOWN` the server sent
stays `unknown` and keeps its sanitized message.

`package:grpc` makes three more local `UNKNOWN` errors for a reply that is not a gRPC reply, and they are also
`unavailable`: an HTTP 200 with a content-type that is not gRPC (a captive portal), a response with no content-type,
and one with no HTTP status. A portal that answers with another status (302, 500) is different: `package:grpc` builds
that error from the server's trailers, so it stays `unknown` and its message ("HTTP connection completed with N
instead of 200") is kept as `serverMessage`.

**The failure it fixes.** The same network failure would surface as `unavailable` or `unknown` depending on where in
the call it struck, so an application could not treat a dropped connection as retryable with one check. The REST
transport already reports a network failure as `unavailable`.

**Pinned by.** `grpc_errors_test.dart`: "a keepalive timeout mid-call fails unavailable", "a connection reset
mid-call fails unavailable" and "a server-sent UNKNOWN stays unknown with its message" (the group "each server status
code" checks every code from 1 to 16 as well); the group "a reply that is not a gRPC reply (departure 15)" for the
200 with another content-type, the missing content-type, the missing status, and the 302 and 500 portals. The
precondition, that `package:grpc` reports the keepalive timeout as
a local `UNKNOWN` or `UNAVAILABLE`, is pinned by "a ping left unanswered terminates the connection and fails the call"
in `_firebase_transport_grpc_dart/test/channel_test.dart`.

Implemented in: `transport/grpc/grpc_transport.dart` (`GrpcTransport._failureOf`).

### 16. The cache of a user is bound to the start of a request

**What differs.** The cache has one partition per user id and one for requests made with nobody signed in. A cache
read answers only from the partition of the user who is signed in when the call is made. A response is stored only
when three things hold: the user is the same when the response arrives as when the request started; no change of
user was seen in between (a switch to another user and back counts); and the Auth token the request carried named
that user, or it carried no Auth token and nobody is signed in. Otherwise the caller still gets its response and
nothing is stored. A caller that holds a token and has no user id (an access token of a service account, a provider
that does not say who the user is) has no cache: it reads nothing and stores nothing, decided for each request. A
caller with nobody signed in asks its provider for the token before a cache read, and gets no cache when the provider
fails or does not answer within two seconds. An instance whose provider cannot report changes of user has no cache.

What the runner reports about the token of the attempt that got the answer (`RequestTokens.authUserId`, departure 1)
is what the third condition reads; the cache keeps no second record of who the user is.

**The failure it fixes.** JS and iOS store a response under whoever is signed in when it arrives
(`JS/cache/Cache.ts:109-116`, `IOS/Cache/Cache.swift:89,139-173`): a response that A's request started and that
arrives after B signed in is B's cached result from then on. Android stores it under the user captured before the
call (`AND/core/DataConnectGrpcRPCs.kt:235,258`), which is right but writes into the cache of a user who has
already signed out.

**Pinned by.** `cache/isolation_suite.dart` (rules I1 to I9 by name, run by `cache/memory_isolation_test.dart` and,
on real SQLite files, by `firebase_data_connect_dart_sqlite/test/sqlite_isolation_test.dart`);
`cache/isolation_sweep.dart` (every position of an announced or silent change of user around one request, with ID
tokens and with opaque tokens); `cache/grpc_cache_identity_test.dart` (the same cases against a `package:grpc`
server that answers with the user its Auth header names); `cache/cache_policy_test.dart`: "a provider that does not
answer keeps a caller without a user from the cache after two seconds".

Implemented in: `cache/query_cache.dart` (`QueryCache.partitionFor`, `holdsNoToken`), `api/data_connect.dart`
(the store rule after a query), `retry.dart` (`RunOutcome`).

### 17. What "fresh" means

**What differs.** A cached result answers `preferCache` only while it is fresh, and fresh means: this instance
fetched it, at most `maxAge` ago, and since then the instance sent no mutation and saw no token event. The age is
read on two clocks, the monotonic clock of the run and the clock of the device, and the larger one counts. So:

- a result of an earlier run of the program, or one that another instance or process stored, is never fresh,
  whatever `maxAge` is. `cacheOnly` returns it, and `subscribe()` gives it as the first event;
- a mutation of the instance ends the freshness of everything fetched before it was sent or before it ended,
  whether it succeeded or failed;
- a token event for the same user (a refresh, new claims) ends the freshness of everything fetched before it;
- a response with entities (docs/data_connect_entity_cache.md) whose request started before a mutation, or
  before a later request that wrote one of its entities, stores nothing, so that no shared entity moves back under a
  result fresh after it; the older entry of its query stays for `cacheOnly`, not fresh. The answer of a request that a
  new token of the same user overtook is stored, not fresh: a cached result is what the user was answered with the
  claims of its `fetchTime`, and new claims do not delete it (`clearCache()` does); and a result whose entity another instance or process wrote last is not
  fresh;
- the clock of the device can end the freshness of a result and can never give it: a clock set back leaves the
  decision to the monotonic clock, and a clock set forward makes the result old;
- the default `maxAge` is zero: nothing is fresh, and `preferCache` always asks the server (as upstream).

Nothing about freshness is written to a store. The time a result arrived is stored (it is its `fetchTime`), and
it is compared only with entries this instance wrote.

**Why two clocks.** The monotonic clock of the Dart VM stops while the device is suspended (`CLOCK_MONOTONIC` on
Linux and Android, `mach_absolute_time` on macOS and iOS; from the VM sources, not measured on a device). With it
alone, a phone that slept for eight hours with the app alive would answer `preferCache` with a result that is five
minutes old by its count. The clock of the device does count the sleep, so a result must be young on both.

**The failure it fixes.** Upstream compares the wall clock with a stored time (`JS/cache/ResultTree.ts:36-45`,
`AND/sqlite/DataConnectCacheDatabase.kt:779-783`, `IOS/Cache/Cache.swift:113-115`): a device clock set back makes
an old result fresh for as long as the user likes. No upstream SDK connects mutations with the cache
(`JS/api/Mutation.ts:80-124`), so with a `maxAge` of five minutes a list read after the user's own insert is the list
from before it. And a result fetched with claims the user no longer has stays fresh upstream.

The cost: `preferCache` at the start of an app always asks the server. An app that wants the last result on screen
first uses `cacheOnly` or `subscribe()`.

**Pinned by.** `cache/cache_policy_test.dart`: "a wall clock set back does not make a result fresh", "time the
monotonic clock did not count (the device slept) makes a result old: the wall clock counts too", "at exactly maxAge
on the wall clock a result is fresh", "a result of
an earlier instance is not fresh, though the clocks say it is young", "an entry another writer stored under the same
key is not taken for a fresh one", "at exactly maxAge a result is fresh", the groups "mutations" and "token events";
`cache/isolation_suite.dart`: "a token event of the same user keeps the partition; preferCache asks the server,
cacheOnly still answers (I8)", "close keeps the results; the next instance reads them with cacheOnly only".

Implemented in: `cache/query_cache.dart` (`IdentityPartition`: the write id, generation and time of each entry it
wrote, in memory).

### 18. A user's cache is deleted when the user leaves; the rules of a cache file

**What differs.** A partition holds the results of one user and the entities they contain; no entity is shared
between partitions. When the signed-in user changes to another user or to nobody, the partition of the user who left
is deleted: the memory store forgets it and the SQLite store deletes the file. The sign-in of a user also deletes
the files that other users left in the same scope (a sign-out that happened while no instance was running). The
results fetched with nobody signed in are kept across sign-ins. `clearCache()` deletes every partition of the
instance's scope, and `clearSqliteCache(directory)` every cache file in a directory.

The SQLite store (`firebase_data_connect_dart_sqlite`) writes clear text, as Android and iOS do, and holds to these
rules, each of which means "no cache" when it cannot be met, never a cache with weaker protection:

- a file is named by SHA-256 digests of the scope and of the user id; the store is given digests, never an
  operation name or variables;
- on macOS and Linux the directory is created with mode 0700 and a file with mode 0600, set before SQLite opens it;
  an existing directory that its group or others can write to is refused, and so is a file whose mode cannot be set;
- a directory or file that is a link is refused on every platform;
- a file that is not a cache of this schema version (now 2, which added the entities), or is damaged, is deleted and
  never moved aside;
- one user's results and entities together are bounded in size (16 MiB in memory, 64 MiB in SQLite by default),
  each entity counted once; the oldest results go first, and an entity no result refers to goes with them.

When a store fails, the instance logs one warning with a fixed text and the type of the failure, never a path or a
user id, and goes on without a cache; after three failures in a row it stops using the store.

**The failure it fixes.** No upstream SDK deletes anything at sign-out: on Android the rows of every user who ever
signed in stay in one database that Auto Backup copies (`AND/CacheSettings.kt:53-56`), and on iOS every user's file
stays under `Documents`. On a shared device the next user of the app, or anyone who reads its backup, finds them.

What it does not fix: deletion removes the file, not the blocks of a flash disk; a user who signs out while no
instance runs keeps a file until the next sign-in, `clearCache()` or `clearSqliteCache`; and on Android, iOS and
Windows no mode is set, so the app sandbox or the user profile is the only protection there. Nothing of the SQLite
store has run on those three platforms.

**Pinned by.** `cache/isolation_suite.dart`: "a sign-out deletes the partition of the user when it is announced,
before any query (I3)", "a switch to another user deletes the partition of the first (I3)", "the sign-in of B
deletes the file A left while no instance ran (I4)", "clearCache deletes every partition of the scope, and a
response in flight is not stored after it"; `cache/cache_policy_test.dart`: the group "the store";
`firebase_data_connect_dart_sqlite/test/file_rules_test.dart`, `test/sqlite_cache_store_test.dart` and
`test/two_processes_test.dart` (two isolates and two processes on one file; a file deleted by another process's
sign-in while this one has it open). The entities: `cache/entity_suite.dart` ("the partition boundary" tests, run on both stores).

Implemented in: `cache/query_cache.dart`, `cache/memory_cache_store.dart`; the SQLite store is
`firebase_data_connect_dart_sqlite/lib/src/sqlite_cache_store.dart` and `cache_files.dart`.

## Departure from the shared rules

### 11. The API key in the REST URL

**What differs.** On REST the API key goes in the `key` query parameter, as JS does. It never goes on gRPC and never
into a message or log. The repository's shared rule for product clients is "no secret in a URL"; this is the one place the package departs from it.

**Why.** JS sends it this way (`JS/util/url.ts:67-75`), and a header that JS does not send may fail the browser's CORS
preflight. Production answered the same without the key and with it in `X-Goog-Api-Key` (fact P4,
measured on the VM with one project), so the key could be dropped from the URL. That is not decided: nothing shows that it holds
for every project.

**Pinned by.** `metadata_test.dart`: "the REST URL carries the key as its only query parameter", "no API key on gRPC";
`browser/cors_test.dart` (emulator only).

Implemented in: `transport/rest/rest_transport.dart` (`execute`).

## Departure from the first design

### 14. `GraphqlError.errorCode` is a `DataConnectExceptionCode`

**What differs.** The first design of the core client gave a GraphQL error's code the type `RpcStatus`. The code is
`GraphqlError.errorCode`, a `DataConnectExceptionCode` (`internal` when the server sent none, `OK`, or a value that is
neither a status name nor a code from 1 to 16). An earlier version of this entry made it a kebab-case `String`
(`GraphqlError.code`); the enum replaced the string before the first release, as `DataConnectException.errorCode`
did for the exception.

**Why.** An application would otherwise depend on an internal package's enum (`RpcStatus` lives in the shared
transport package). The product's own enum carries the same value, can be compared without string literals, and is
the type of `DataConnectException.errorCode`, so one `switch` covers both. Its kebab text is still
`errorCode.code`.

The enum is named `DataConnectExceptionCode`, not `DataConnectErrorCode` as the `XxxErrorCode` enums of the other
packages would suggest: `flutterfire.dart` already exports a FlutterFire `DataConnectErrorCode` with other values
(`unavailable`, `unauthorized`, `cacheMiss`, `codecFailed`, `other`), and an application that imports both libraries
must not meet two enums of the same name. The name follows the exception it belongs to.

**Pinned by.** `extensions_test.dart`: "a present code is its kebab name on both decoders", "absent code → internal".

Implemented in: `errors.dart` (`GraphqlError.errorCode`, `DataConnectExceptionCode`).

## Alternatives considered

Each row gives the reason against every candidate not chosen.

| # | Question | Candidates | Chosen | Why |
|---|---|---|---|---|
| D1 | Transports in 0.1.0 | (a) gRPC on the VM, REST on the web; (b) REST everywhere, gRPC with the realtime stream later; (c) both on the VM | (a) | The owner's line ("prefer gRPC where possible, Firestore already uses it") rejects (b). A second VM transport doubles the VM test matrix and puts departure 11 on the VM (c). (a) costs the protoc pipeline, the gRPC package, the Struct codec and its recursion limit, departures 3 and 12, the extensions normaliser and two decoder test tables. (c) returns as an option only if the gRPC round trip against production (P9) or the routing headers (P6) fail |
| D2 | Realtime in 0.1.0 | (a) yes; (b) later, behind production probes | (b) | The reason at the time: no push had been seen from the emulator, and the production WebSocket path was unmeasured. Both are known since 2026-12-25 (P1, P2), and the emulator 3.4.26 pushes, so it can be built and tested |
| D3 | Message classes on the web | (a) generated classes via proto3 JSON on both platforms; (b) generated classes on the VM, a JSON decoder on the web | (b) | (a) puts `package:protobuf` into every web build, round-trips data through `Struct` doubles, and drops unknown error-extension keys on the web too, where (b) keeps them |
| D4 | gRPC channel | (a) the shared `_firebase_transport_grpc_dart`; (b) copy Firestore's three files into this package | (a) | Against (b): a third copy of the keepalive code, outside the package the shared design owns |
| D5 | Service stubs | (a) generate them; (b) messages only | (b) | Calls go through `GrpcCaller` with an `RpcMethod`, so stubs would be dead generated code |
| D6 | Entity cache in 0.1.0 | (a) none; (b) memory; (c) persistent | (a) | Superseded by D18 after 0.1.0. The reason at the time: no entity metadata had been seen from the emulator (it sends it only with `clientCache`), so neither (b) nor (c) could be tested locally; (c) also needs a store per platform. Queries are correct without a cache |
| D7 | Unary retry rule | (a) Android's (force both, always retry); (b) JS's (force Auth, retry if this call's token is new); (c) no retry (iOS); (d) departure 1 | (d) | Against (a): an attestation per failure; against (b): a token revoked server-side is never refreshed; against (c): one expired token fails the call |
| D8 | Package name | (a) `firebase_data_connect_dart`; (b) `firebase_dataconnect_dart` | (a) | The repository names packages `<FlutterFire name>_dart`, and FlutterFire's is `firebase_data_connect` |
| D9 | `x-client-version` | (a) `dart/<ver>`; (b) `flutter/<ver>` (FlutterFire); (c) `web/<ver>` on the web (JS) | (a) | (b) is wrong for programs without Flutter; (c) is wrong on the VM and different per platform. Acceptance is fact P8 |
| D10 | Where the compat surface lives | (a) a library of the core package (`flutterfire.dart`); (b) a separate pure-Dart package | (a) | One more package to publish and pin, with no user of the core package that must avoid the compat code |
| D11 | Generated code in Flutter apps | (a) an override package named `firebase_data_connect`; (b) the rewrite command only | (a), with (b) documented | (b) alone makes the app create and wire the `firebase_app_dart` app by hand and rerun the command after each generate; (a) maps the FlutterFire app with its providers and needs no edit. The generator has no runtime-package option. (a) is built in `firebase_data_connect/firebase_data_connect`, from git only (`publish_to: none`: the name is FlutterFire's on pub.dev) |
| D12 | API key on REST | (a) `?key=` as JS; (b) `X-Goog-Api-Key` header; (c) none | (a) | (b): a header JS does not send may fail the browser preflight; (c): production accepted it in one project (P4), which does not show it for all |
| D13 | Per-attempt deadline | (a) none (every SDK); (b) 60 s, configurable | (b) | Departure 9 |
| D14 | Proto source | (a) the Android copy; (b) the iOS copy | (b) | The Android copy is a subset of the iOS one, without the error-extension fields the emulator sends |
| D15 | Fetch policies with no cache | (a) JS (implicit last-result map); (b) Android (server; `cacheOnly` throws); (c) iOS (server; `cacheOnly` returns null) | (b) | Two SDKs go to the server for `preferCache`; a throw with a public code is the only `cacheOnly` result typed code can handle |
| D16 | App mapping in the override package | (a) Storage's `dartAppFor`; (b) Database's; (c) a shared library | (b)'s behaviour, through a copy of Storage's | When this row was written, (a) could not add a token provider to an app another package created; Storage's copy has since gained that, and differs from Database's only by `TokenOnChangeProvider`, a pass-through wrapper that marks the provider as installed by that package (until 2026-12 it put the token into the change events for the realtime connection). Data Connect reads those events as signals only, so the override package copies Storage's (as the Functions adapter does) and is listed among its copies. (c) cannot live in the pure-Dart shared packages and would change five adapters |
| D17 | gRPC buffering before the size cap | (a) accept it; (b) check the announced length in the shared connection wrapper | (b), falling back to (a) | Against (a) when (b) is possible: a peer could make the client allocate up to 4 GiB. (b) is built: `InboundLimitStream` in `_firebase_transport_grpc_dart` follows the gRPC framing of the incoming data and ends the call with `RESOURCE_EXHAUSTED` before the buffer is allocated, which the client reports as `invalid-response`. It was checked in the source and not measured against a hostile peer |
| D18 | The shape of the cache | (a) a normalised entity cache, as upstream; (b) whole query results per operation and variables, with the store behind an interface (memory in the core, SQLite in a sibling package, nothing persistent on the web); (c) a store inside the core package | (b) for 0.1.0, then (a) on 2026-12-08 | (a) is built, behind the same store interface ([data_connect_entity_cache.md](data_connect_entity_cache.md)); only the plain scalars of an entity are shared, because upstream's rule, which shares its lists and inline objects too, gave wrong data in production (P12); a response without entity metadata is still stored whole, as in (b), and metadata that does not fit its data stores nothing. Against (c): every user of the client would depend on `package:sqlite3`, and the web build cannot. A mutation does not update cached results, as upstream; it ends the freshness of all of them (departure 17). The server's max age is not read, as on Android, and production sends none (P16) |

## Facts still to be measured

Only the maintainer runs these, against a real project, with the owner's word (the
[production kit](../tool/verify_production_data_connect/README.md)). They ran on **2026-12-25** against a real
project with Cloud SQL for PostgreSQL: stage A once and stage B three times, the first while the new service still
answered from its temporary database, the last wholly on the finished instance. "Measured" below is what those runs
showed. Open are P11, P15 and P2's `data_etag` and `cancelled`; the changed cache rules (P12-M) have passed on the
emulator only.

| # | Fact | Stage | Measured | Decides |
|---|---|---|---|---|
| P1 | The production WebSocket path: JS's dot form or the slash form | A | Only the dot form as JS builds it (`.../ConnectorStreamService.Connect/{project}/locations/...`). The slash form and the dot form with `projects/` are not upgraded. The emulator differs: it takes the slash form too | realtime |
| P2 | Push after a mutation; the meaning of `resume`, `data_etag`, `cancelled` | B | A push 0.8 to 1.1 s after the mutation was sent, on gRPC and the WebSocket, with and without `clientCache`. None within 15 s in the first run, on the temporary database. `resume` sends the data again; `cancel` gets no answer and ends the pushes. `data_etag` was always empty and `cancelled` always false, so their meaning is open | realtime |
| P3 | The production REST error body form | A | `{"error": {"code", "message", "status", "details"?}}`; `not-found` on both transports. The emulator sends the members without `error` | nothing (both forms are accepted) |
| P4 | REST without `?key=`; gRPC with no key | A | The key makes no difference: none, `?key=` and `X-Goog-Api-Key` give one answer | D12 |
| P5 | Whether production writes integral numbers without a fraction | B | Yes: a `Float` 3.0 arrives as `3`, an `Int64` as a text. The same values on both transports | nothing (departure 3 handles both) |
| P6 | Whether `x-goog-request-params` and `x-firebase-sqlconnect-affinity` are required on gRPC | A | The first is: `unimplemented` without it. The affinity header is not | nothing (both are sent) |
| P8 | `x-client-version: dart/<ver>` accepted | A | Accepted, and not required | D9 |
| P9 | A Dart `package:grpc` round trip against production | B | Works, as does REST | nothing |
| P10 | `Uri(pathSegments:)` keeps `:` in `{connector}:executeQuery` on the VM, dart2js and dart2wasm | unit test | - | the REST URL |
| P11 | The REST mapping is a supported interface | owner | open | the web support claim |
| P12 | Entity metadata with and without `clientCache` | B | Only with `clientCache`. One id per row: the same across queries, users, transports and connectors, different for two tables with one primary key. An empty list has an entry without ids; a null relation and an aggregate have none. The cache rules of that day failed (P12-M: a count and a sum of another query showed in a cached result) and were changed | the cache release |
| P14 | `UNAUTHENTICATED` on a mutation is returned before the operation runs | B | Yes: after an insert refused for no token or a wrong signature, its primary key was free | departure 1 for mutations |
| P15 | The form of a refusal caused by App Check, so that the App Check token can be invalidated when the backend names it | B | open: it needs App Check enforcement | departure 1 |
| P16 | Whether a production response carries a max age (`extensions.dataConnect[].maxAge`, or iOS's `ttl`), and for which connectors | B | None, with or without `clientCache` | reading the server's max age (D18) |
| P17 | Entity metadata and `action` on a production mutation response (`ExecuteMutationResponse.extensions`, in the iOS proto only) | B | With `clientCache`, create, update and delete responses name the row with the id of the queries. No `action`, neither here nor on queries; the emulator sends one | narrowing departure 17 to the results that hold a mutation's entities |
