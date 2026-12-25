# firebase_admin_database_prototype

A prototype of the Realtime Database module for the official Dart Admin SDK
([firebase-admin-dart](https://github.com/firebase/firebase-admin-dart), package
`firebase_admin_sdk`), built on the Realtime Database REST API: plain requests for reads and
writes, server-sent events for listeners, `ETag`/`if-match` for transactions. It is how the
Python and Go Admin SDKs work. Not published (`publish_to: none`), not a member of this
repository's pub workspace, and it depends on none of this repository's packages.

The code is written as it would live upstream (`lib/src/database/`, one library of `part`
files, `dart_flutter_team_lints` with strict casts, inference and raw types, typed errors with
Node's `database/...` codes, upstream's license header, Dart `^3.9.0`, no dependency upstream does
not already have) so that it can move there with the changes listed in
[Moving it upstream](#moving-it-upstream).

## Use

[`example/main.dart`](example/main.dart) writes, queries, runs a transaction and listens:

```dart
final service = DatabaseService(
  client: client, // an AuthClient with firebase.database + userinfo.email
  databaseURL: 'https://my-project-default-rtdb.firebaseio.com',
);
final db = service.database();
await db.ref('users/ada').set({'name': 'Ada', 'score': 10});
final top = await db.ref('users').orderByChild('score').limitToLast(3).get();
final result = await db.ref('counter').transaction(
  (current) => TransactionUpdate.set(((current as int?) ?? 0) + 1),
);
final subscription = db.ref('users').onChildAdded.listen(print);
```

The seam in front of `firebase_admin_sdk` is `DatabaseService`:

| Parameter | Upstream source |
| --- | --- |
| `client`: an authenticated `http.Client` with the scopes `firebase.database` and `userinfo.email` (a `googleapis_auth` `AuthClient`) | `app.client` |
| `databaseURL` | `AppOptions.databaseURL` |
| `databaseAuthVariableOverride`: omitted = admin, `null` = unauthenticated, a map = that `auth` | `AppOptions.databaseAuthVariableOverride` (after the sentinel fix, below) |
| `emulatorHost` (strictly `host:port`): every request goes there with `Authorization: Bearer owner`, through `emulatorHttpClient` (default: a new `http.Client`), never through `client` | `FIREBASE_DATABASE_EMULATOR_HOST` through `Environment` (zone-injected) and upstream's `EmulatorClient` |

## What it covers

- Service: one `Database` per normalised URL. A production URL is
  `https://<ns>.firebaseio.com` or `https://<ns>.<region>.firebasedatabase.app` and nothing else
  (see [The token only goes to Realtime Database hosts](#the-token-only-goes-to-realtime-database-hosts));
  an explicit emulator URL is `http://host:port?ns=<ns>`. `database/invalid-argument`, before any
  request, for a URL that is neither, and with Node's messages for a missing URL or one with a
  path. `databaseAuthVariableOverride` is checked (JSON values only) and copied when the service
  is created. `delete()` closes every listener.
- Security rules: `getRules()` (source text, comments kept), `getRulesJSON()` (`format=strict`),
  `setRules(String)`, `setRulesJSON(Map)`; failures are `database/internal-error` with Node's
  "Error while accessing security rules: ..." message.
- Data: `ref`, `refFromURL`, `child`/`parent`/`root`/`key`; `get()`/`once()`; `set`, `update`
  (multi-path, overlapping paths rejected, an empty map sends nothing, `.priority` allowed as
  the last segment of a path as in Node), `remove`, `push` (Node's
  push-ID algorithm; `ThenableReference.future`), `setWithPriority`, `setPriority`;
  `ServerValue.timestamp` and `ServerValue.increment`. Values are checked before any request
  (`NaN`, invalid keys and non-JSON types are `ArgumentError`s).
- Queries: `orderByChild/Key/Value/Priority`, `startAt/startAfter/endAt/endBefore/equalTo` with
  an optional `key:` tie-breaker, `limitToFirst/Last`, encoded as the JS SDK's REST client does
  (an `orderBy` of `$priority` when only a range or limit is set); misuse is a `StateError` or
  `ArgumentError` with the JS SDK's messages. Results are re-sorted on the client: `children`,
  `forEach` and child events follow the query's index; `val()` turns array-like objects into
  lists as Node does; `exportVal()` keeps priorities.
- Transactions: `transaction(handler)`, where the handler returns `TransactionUpdate.set(value)`
  (`null` deletes) or `TransactionUpdate.abort()`. One `GET` with `X-Firebase-ETag`, then `PUT`
  with `if-match`; a `412` carries the new data and ETag, so the handler reruns without another
  `GET`; 25 attempts, then `database/max-retries`. An abort resolves with `committed: false`; an
  exception from the handler propagates and nothing is written. The existing priority is kept.
- Listeners: `on(EventType)`, `onValue`, `onChildAdded/Changed/Removed/Moved` and
  `once(EventType.childX)`, as `Stream`s. One HTTP event stream per distinct query, shared by its
  listeners, opened on the first `listen` and aborted when the last one cancels. Own SSE parser
  (`sse_parser.dart`, internal). `put`/`patch` events update a cache, and events are derived by
  diffing it in Node's order (removed, added, moved, changed, value); a late listener gets the
  current data at once. `cancel` (rules) ends the streams with `database/permission-denied`, as
  does a denial at connect. `auth_revoked` on a connection that delivered data reconnects at
  once (the client sends a fresh token), at most once per 30 s; any other `auth_revoked` waits
  for the backoff, and three connections in a row revoked before any data end the streams with
  `database/unauthenticated`. No bytes for 60 s (the server sends `keep-alive` about every 30 s;
  the bytes of an event still arriving count), no response headers within 60 s (the request is
  aborted) or a dropped connection reconnects with exponential backoff from 1 s to 30 s with
  jitter, reset after data; a `retry:` field is honoured up to 30 s. A line, or the data of one
  event, longer than 16 MiB (UTF-16 code units) ends the streams with `database/too-big` instead
  of buffering without limit. A reconnect's full `put` is diffed against the cache, so only real
  changes are reported.
- Errors: `FirebaseDatabaseException` (`database/<code>`): `internal-error`, `invalid-argument`,
  `permission-denied`, `unauthenticated`, `not-found`, `too-big`, `unavailable`, `max-retries`,
  `unknown-error`. Bodies are `{"error": "..."}` with no code, so the status decides: 400
  `invalid-argument` (`too-big` for "exceeds the maximum size"), 401 `permission-denied` when the
  message says "Permission denied" and `unauthenticated` otherwise, 403 `permission-denied`, 404
  `not-found`, 413 `too-big`, 5xx `unavailable`. Network errors are `unavailable`, as is a
  request that makes no progress for 60 s (no response headers, then no body bytes; it is
  aborted). A 2xx whose body is not JSON, not UTF-8 or broken gzip is `unknown-error`. A response
  body longer than 256 MiB, or a gzip body that inflates past that, is `too-big` and is not read
  or inflated to the end (the service sends at most 256 MB in one response, so this refuses no
  real read).
- Redirects (RTDB answers some requests, notably streams, with a `307` to a namespace server) are
  followed by hand, up to 5, through the same client, and only to a URL that passes the same rule
  as the database URL (below), or to the same scheme, host and port for an emulator. A refused
  or malformed `Location` is `database/unavailable`.

### The token only goes to Realtime Database hosts

The authenticated client adds the access token to every request it sends, so one predicate
(`isRealtimeDatabaseUri`) decides where it may send one, for the database URL
(`DatabaseTarget.resolve`) and for every redirect:

- scheme `https`; no user info (`user@`); port absent or 443;
- the host is made of plain labels (ASCII letters, digits, `-`; upper case is lower-cased) and
  ends in `.firebaseio.com` or `.firebasedatabase.app`, matched as whole labels. So
  `my-db.firebaseio.com.evil.example`, `evilfirebaseio.com`, the bare `firebaseio.com`, a
  trailing dot, an IP address, any `%` escape and any non-ASCII character are refused;
- the text has no control character, space or backslash (URL parsers disagree on them).

**This is stricter than Node.** Node (and Python and Go) accept any `databaseURL` and send the
token to its host; `https://my-db.firebaseio.com@evil.example` or a URL built from tenant or
request data would hand the project's admin token to another server. Here such a URL throws
`database/invalid-argument` in `database()`, before any request. What it costs: a database
behind a proxy or on a custom domain, and Node's legacy `firebaseio-demo.com`, cannot be used
with the real client. An emulator is unaffected: `emulatorHost` and explicit
`http://host:port?ns=` URLs go through the plain client with `Bearer owner`, never the token
(so `https://my-db.firebaseio.com?ns=my-db` is also treated as an emulator URL and gets no
token, where Node treats it as production).

Not possible over REST, as the design note says: `onDisconnect()`, `goOffline()`/`goOnline()`,
`useEmulator()`, local events before the server confirms a write, an offline queue. `.info`
paths do not exist over REST. `enableLogging` is left out.

## Verified against the emulator

Realtime Database emulator 4.11.2 (firebase-tools), started with `tool/start_database_emulator.sh`
on a private port, reached through `package:http`'s default `IOClient` (HTTP/1.1). The design
note's open questions:

| Question | Emulator answer |
| --- | --- |
| Does `{".sv": {"increment": n}}` work over REST? | Yes: in `PUT`, in multi-path `PATCH` and in a transaction's conditional `PUT`; a missing value counts as 0 (`data_test`, `transaction_test`). |
| Does a stream send `auth_revoked`? | Not on the emulator. It accepts an unsigned ID token as `Authorization: Bearer` or `auth=`, does not enforce its expiry, and kept a stream open past it with no `auth_revoked` (probe: `exp` 6 s ahead, stream held 15 s). The reconnect path is covered by a unit test only. |
| 401 or 403 for rule denials? | 401, for reads and writes: `{"error" : "Permission denied"}` on a REST request, `text/plain` "Permission denied" on an event-stream request. A stream whose read is revoked later gets `event: cancel` with `data: Permission denied`. All three end as `database/permission-denied` (`data_test`, `listen_test`). |
| Does the streamed body arrive incrementally with `package:http`'s streamed response? | Yes with `IOClient`: each write arrives as its own event on the open response (`listen_test`, "initial data, then live changes"). Cancelling the last listener aborts the request (`AbortableRequest`). |
| SSE with `format=export` and with `orderBy`/`limitTo*`? | Export streams carry `.priority` (and `{".value", ".priority"}` leaves); a priority change arrives as a `put` on `<path>/.priority`. A limited window sends the children that enter it but **not** those that leave: when `b` leaves a `limitToFirst(2)` window the server patches `b`'s new value and `a`'s entry, with no `null` for `b`. So the client trims the cache to the query's range and limit after each event (`listen_test`, "a limited query keeps its window"). |
| Keep-alive | `event: keep-alive` with `data: null` about every 30 s (two in a 75 s probe). |

Also seen: the REST API accepts `startAfter`/`endBefore`, with and without a key;
`X-Firebase-ETag: true` returns an `ETag` (`null_etag` when there is no data); a `412` body is the
current data in the requested format, with its `ETag`, so `format=export` works on transaction
`PUT`s and keeps priorities; `print=silent` answers `204`; `auth_variable_override` is honoured (a
map acts as that user, `null` as unauthenticated); the emulator does not reject an unknown
`Bearer` token.

Still needs a real project (none was contacted):

- `ServerValue.increment` over REST in production (the REST docs still list only `timestamp`).
- `auth_revoked` when the access token in the `Authorization` header expires (about one hour),
  and a reconnect with a refreshed token that reports no spurious events.
- Rule denials: whether production also answers 401 (or 403), and with which bodies.
- `307` redirects on streams; a regional `firebasedatabase.app` URL. That every redirect
  production sends passes the host rule (a namespace server under `firebaseio.com` or
  `firebasedatabase.app`, default port); one that does not is refused, and the request fails
  with `database/unavailable`.
- Whether `cloud-platform` alone is enough, or `firebase.database` and `userinfo.email` are
  needed.
- Streaming through upstream's pooled HTTP/2 client (`Http2Client`): incremental delivery, and
  that aborting one stream leaves the connection up.
- The same window behaviour (entries without exits) for limited listeners.

## Tests

    dart test                                      # unit tests, fake HTTP clients
    ../../tool/start_database_emulator.sh 9351
    FIREBASE_DATABASE_EMULATOR_HOST=127.0.0.1:9351 dart test -P firebase-emulator --concurrency=1
    ../../tool/stop_database_emulator.sh 9351

The unit tests (395) use `MockClient` and fake event-stream clients. The emulator tests (27,
tag `firebase-emulator`) give each test its own namespace, refuse to run without
`FIREBASE_DATABASE_EMULATOR_HOST`, and use a production client that fails every request.

`test/unit/host_check_test.dart` pins the host rule with one table of hostile URLs, run against
the predicate, the database URL and the `Location` of a redirect, with a client that records
every request it would have sent the token with. Weakening the rule fails it: a substring or
boundary-less suffix match, `http`, user info, another port, an unchecked database URL,
unchecked redirects, or an emulator that follows redirects elsewhere each fail between 1 and 77
tests. `test/unit/hardening_test.dart` covers the limits and timeouts.

## Differences from Node

- **The database URL must be a Realtime Database host**; Node sends the token to any
  `databaseURL`. See
  [The token only goes to Realtime Database hosts](#the-token-only-goes-to-realtime-database-hosts).
- `FIREBASE_DATABASE_EMULATOR_HOST` must be exactly `host:port` (a name, an IPv4 address or a
  bracketed IPv6 address, and a port from 1 to 65535); Node only rejects a value with `//`.
- No error repeats the database URL or the emulator host; Node quotes both. Either may hold a
  password (user info) or a legacy database secret (`?auth=`), and error messages reach logs. The
  message says which rule the value broke.
- An `https` URL with `ns` is an emulator URL (plain client, `Bearer owner`), whatever its host.
- Listener and request limits Node's WebSocket client does not have: the 16 MiB event limit, the
  256 MiB limit of one response body (as sent and as inflated), the
  60 s no-progress timeout, the end of a listener after three `auth_revoked` in a row.

## Differences from the design note

- **Limited and ranged listeners trim on the client.** The design assumed the server reports
  children leaving a window; the emulator does not, so the cache is filtered by the query's range
  and limit after each event.
- **The SSE parser is a sink behind `Stream.eventTransformed`**, over `Utf8Decoder` and
  `LineSplitter`, not an `async*` generator: cancelling an `async*` stream that waits in
  `await for` neither cancels the byte stream nor completes, and the abort error then surfaces as
  an uncaught error.
- **Rules requests carry no `auth_variable_override`**, as in Node's rules client.
- **Redirects are followed only to Realtime Database hosts** (the design said "up to 5"), and
  the database URL must be one too.
- **`auth_revoked` is bounded** (the design said "reconnect at once"): see Listeners above.
- **Transactions also send `format=export` on the `PUT`** and re-attach the existing priority to
  the new value, as Node keeps it; a `ServerValue` with a priority is sent as
  `{".value": {".sv": ...}, ".priority": p}`.
- `equalTo` is sent as `startAt` + `endAt`, as the JS SDK's REST client does.
- A 400 whose message says "exceeds the maximum size" maps to `too-big` (the design had 413 or
  the message).
- No `databaseErrorCodeMapping` table: RTDB error bodies carry no codes to map.
- Listener errors other than `unavailable` and `unknown-error` (400, 401, 403, 404) end the
  stream; the others reconnect.
- No `Database.app`: the prototype has no `FirebaseApp`.

## Moving it upstream

1. Move `lib/src/database/*` to `packages/firebase_admin_sdk/lib/src/database/`; replace
   `import '../seam.dart'` with `import '../app.dart'` and delete `lib/src/seam.dart`; add
   `database(name: 'database')` to `FirebaseServiceType` (the seam's `databaseServiceName`).
2. Barrel `lib/database.dart`: export the library hiding `DatabaseHttpClient`,
   `DatabaseHttpResult`, `DatabaseRequestHandler`, `DatabaseStreamTiming`, `DatabaseTarget`,
   `isRealtimeDatabaseUri` and also `DatabaseService` (the prototype exports it as its entry point).
3. Turn `DatabaseService` into an upstream service: `implements FirebaseService`,
   `@internal factory DatabaseService.internal(FirebaseApp app, {...})` through
   `getOrInitService`, no public constructor. It takes `app.client`, `app.options.databaseURL`
   and `databaseAuthVariableOverride`, reads the emulator host from a new
   `Environment.firebaseDatabaseEmulatorHost` (zone-injected) and sends emulator requests through
   `EmulatorClient` (the prototype adds `Bearer owner` itself; `EmulatorClient` would need to keep
   `followRedirects` and the abort trigger, which its request copy drops today). Its `delete()`
   becomes `FirebaseService.delete`. Add `Database database({String? url})` to `FirebaseApp`, and
   `Database.app`.
4. `AppOptions.databaseAuthVariableOverride`: give the constructor (and `copyWith`) a private
   sentinel default so that `null` (unauthenticated) differs from omitted (admin), as Auth's
   `_sentinel`/`_Box`; the prototype's `_unset` shows the shape.
5. Add `firebase.database` and `userinfo.email` to the default client's scopes, or document
   `additionalScopes`.
6. Tests: move `test/unit/*` to `test/unit/database/`, replacing `DatabaseService(client: ...)`
   with `createApp(client: ...)`; move `test/integration/*` to `test/integration/database/` with
   a guarded helper like the other products'; add `"database": {"port": 9000}` to
   `test/firebase.json` and `database` to the emulator command's `--only`. Move the example to
   `example/lib/`.
7. CHANGELOG entry, the README "Supported Services" row, and knowledge-base concepts (RTDB
   transport and Node differences, the override sentinel).
8. Before any of it: the maintainers' decision on hand-written REST as the transport (#245), and
   the API questions of the design note (override shape, extra error codes and the exception's
   name, `URL`/`JSON` casing, `TransactionUpdate` naming).
