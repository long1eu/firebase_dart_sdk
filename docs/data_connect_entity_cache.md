# Data Connect: the normalised entity cache (design note)

Status: built on 2026-12-08, what is shared changed on 2026-12-25 (`D:cache/entities.dart`, `D:cache/query_cache.dart`, the two stores). It closes the row "Normalised entity cache" of
[data_connect_parity.md](data_connect_parity.md) and replaces option (b) of D18 in
[data_connect_decisions.md](data_connect_decisions.md) with option (a), behind the same store interface.
Path shorthand as in the parity document (`J:`, `A:`, `AP:`, `I:`, `IP:`, `D:`). The upstream sources are the
clones under `firebase_dart_sdk_revival_ref`: JS `a086865b4`, Android `2cfdd0389`, iOS `f06f9e3`.

**What was measured (P12, 2026-12-25).** The [production kit](../tool/verify_production_data_connect/README.md) ran
against a real project (Cloud SQL for PostgreSQL) and against the emulator 3.4.26. Both send the metadata of section 1,
on gRPC and REST, only for a connector with `clientCache` under `generate:` in `connector.yaml`; the CLI then deploys it
with `client_cache: { strict_validation_enabled: true, entity_id_included: true }`. An id is one row's: the same in every
query, for two users, on both transports and in two connectors, and different for two tables with one primary key. The
first rules of section 2, which were Android's, gave wrong data there (kit item P12-M): one query's count showed in
the cached result of another. They were changed the same day; the new rules have run against the emulator, not yet
against production.

A path segment that is neither a text nor an index, or an empty text among `entity_ids`, makes the whole list
malformed (section 5); an `entity_id` that is empty is the proto3 default and means "none".

## 1. The metadata the client reads

A query response carries `extensions.dataConnect`, a list of `DataConnectProperties`
(IP:graphql_response_extensions.proto; the Dart copy is `res/protos/graphql_response_extensions.proto`):

| Field | Meaning | Read |
|---|---|---|
| `path` | where under `data` the entry applies; strings are field names, numbers list indexes; `[]` is the root | yes |
| `entity_id` | the object at `path` is the entity with this opaque id | yes |
| `entity_ids` | the list at `path` holds entities; one id per element, by index | yes |
| `max_age` (`ttl` on iOS) | the server's max age | no: P16 and the row "Server max age" are unchanged |
| `action` | GET, LIST, CREATE, UPDATE, UPSERT, DELETE | no: no upstream SDK reads it, and production sends none (P17); the emulator does |

How the ids are matched to the data is Android's `getEntityIdForPathFunction` (A:core/DataConnectGrpcRPCs.kt:891-933):
an entry with an empty path or with neither id is skipped; a path's own `entity_id` wins; otherwise the
element at index *i* of a list whose path has `entity_ids` gets the *i*-th id. iOS flattens the same way
(I:Internal/ServerResponse.swift:31-63), JS builds a tree of `_id` keys with the same meaning
(J:cache/cacheUtils.ts:22-63).

Both transports pass the list on: gRPC from `ExecuteQueryResponse.extensions`, REST from the
`extensions.dataConnect` member of the body (proto3 JSON names `path`, `entityId`, `entityIds`). Today
`WireResponse` carried only `data` and `errors`; it now also carries the parsed list (`entityIds`), and nothing
else of `extensions`. A mutation's `extensions` are not read.

## 2. Normalising a result and rebuilding it

**The rule: only what the service gives an id is shared, and of that only the plain scalars** (texts, numbers, bools
and nulls that are direct fields of an entity). Everything else stays in the result that received it: every list,
every object without an id, and which entities stand in a relation. Those are values of the query, not of the row,
because two queries can give one field of one entity different ones:

- a relation takes arguments (`where`, `orderBy`, `limit`), as variables or under an alias, so one field holds other
  rows, or none, for another query; the aggregates of a relation (`_count`, `pages_sum`) are lists without ids
  with the same arguments, and one alias may name two of them;
- `_metadata { distance relevance }` belongs to a vector or full-text search (`_Metadata` in the emulator's
  `prelude.gql`): one row has another relevance in another search;
- an object of a `@view` has no id, and two queries select other parts of it.

The plain scalars are safe to share, checked on the emulator's compiler and schema: a table's own columns take no
arguments; the only scalars with arguments are aggregates (`pages_count(distinct:)`), and a row with an aggregate has
no id, also when it selects its key; and the compiler refuses one alias for two fields of a type, scalars or a scalar
and a relation, in a connector with `clientCache` ("Field Inconsistency"). It accepts one alias for two aggregates or two
argument sets of a relation, which is the case above. A list of scalars and an `Any` that holds a list or an object
are the row's own values, but nothing in a response tells them from the others, so they are not shared either.

**Which objects are entities** follows Android (A:sqlite/QueryResultDehydrator.kt, A:util/ProtoPrune.kt). JS and iOS
differ in two places: they can make the root of `data` an entity (an entry with the path `[]`), and they judge each
element of a list on its own.

- An object that is the value of a field and has an id is an entity. A list that is the value of a field is a **list
  of entities** only when every element has an id (A:QueryResultDehydrator.kt:142-161). The root of `data` and the
  direct elements of a list are never tested themselves (`withPrunedDescendants`).
- The search goes on everywhere below, also inside entities and inline lists. A row below an inline list
  (`movie.credits[i].person`) is an entity like any other: the list belongs to the result, so the path by index
  always leads to the row it was made for.

**What is stored** departs from Android, which moves everything but nested entities into the entity
(A:sqlite/DataConnectCacheDatabase.kt:328-366, as JS does, J:cache/EntityDataObject.ts:57-66) and so has the fault of
P12-M in its rules (read, not run).

- The result keeps its data as it arrived, with null in place of each shared scalar, and a list of which paths are
  entities. The entity keeps the scalars, merged field by field, new values over old.
- Two places of one entity in one response each keep their own lists and objects. Two different scalars in one field
  store nothing of the response (section 5); Android keeps the last.
- Rebuilding puts the stored scalars back, in the key order the result arrived in. A missing entity, a missing field,
  or something else than a scalar there is a **miss**, and the entry is deleted (Android throws
  `EntityIdNotFoundException` / `EntityMissingFieldsException`). Fields the result did not receive are never added.

So a rebuilt result equals the received one, except that it shows the newest stored value of each **plain scalar of a
row it contains**: when query B brings a newer title of movie 42, the cached result of query A shows it. It does not show a
newer list, count, relation or object: query A's list of books stays the list A received until A is fetched again.

Two limits. A scalar that became a list or an object (an `Any`) keeps its old value in older results.

And the cache knows a value by its name in the response, not by the field of the schema. The compiler refuses one
alias for two fields of a type within one version of a connector, but not across versions. When an alias or a field
name gets another meaning, a result fetched before can show a value of the new meaning, until it is fetched again:

- after an update of the app, with the SQLite file of the earlier version: in `cacheOnly` and in the first event of
  `subscribe()`; such a result is of an earlier run, so it is not fresh;
- when the connector is deployed again while the app runs: also in `preferCache` within `maxAge`, and in a running
  `subscribe()` stream. The client is not told of a deployment, so the result counts as **fresh**.

An app avoids it by never giving a used alias to another field: a new meaning gets a new alias. If it happened, an
update of the app calls `clearCache()` once at its first start (or gives the SQLite store another directory); a
running app needs `serverOnly`, `clearCache()`, or `maxAge` to pass. No API names a version of the cache for now.

Upstream also republishes the other cached results whose entities a response changed to their subscribers
(J:cache/ImpactedQueryRefsAccumulator.ts, J:core/query/QueryManager.ts:385-410, I:Cache/Cache.swift:176-189).
We do the same for `subscribe()` streams of this instance, with `DataSource.cache` and the original `fetchTime` of
each result, but not by reading the stored result again. A stream is linked to the rows of the last answer of its own
query, in memory, with the number of the request that brought each scalar it shows (`SubscriptionHub.publish`). When the
cache stores the answer of another query, each linked stream takes the scalars of that answer that a later request
brought (`SubscriptionHub.refresh`). So the link does not depend on whether the cache stored the stream's own answer:
one that a mutation or a later request overtook is shown and linked, but not stored (section 4), and makes nothing fresh.
A scalar another instance or process stored is never pushed: its requests are not ordered with ours. No event is sent
when nothing the stream shows changes.

A stream shows no older value of a shared scalar after a newer one: when the answer of its own query arrives after
the answer of a request that was sent later, the stream takes the lists and other fields of that answer and the newer
scalars, those it already showed and those the cache holds. That includes an answer with one entity twice and two
scalars in one field, which is not stored: both places show the newer value. The caller of `execute()` gets the answer
as it arrived. A request is numbered when it is sent, and again when it is sent a second time after an Auth refusal.

Limits. The first event, from the cache, may hold any value another instance or process stored; and a stream is linked
only from the first answer of the server on: while its first fetch has not succeeded it stays at the cached result. An
answer whose entity ids do not fit its data is shown as it arrived, and links the stream to nothing.

A new token of the same user leaves these streams connected to the newer values; a listener that
joins later gets nothing, neither a replay nor newer values, until the next answer of the query. A change of user, a sign-out and a replaced provider end both.

## 3. Mutations: departure 17 stays as it is

No upstream SDK lets a mutation touch the cache: JS `J:api/Mutation.ts:80-124`, Android's
`ExecuteMutationResponse` has no `extensions` (AP:connector_service.proto), iOS's mutation ref holds no
cache (I:MutationRef.swift). The iOS proto copy does give `ExecuteMutationResponse` an `extensions` field and
every entry an `action`, but no SDK reads them. Production sends the entries for a connector with `clientCache`, with the ids of the queries and
without an `action` (P17, 2026-12-25); the emulator also gives CREATE, UPDATE or DELETE.

Writing a mutation's returned entities into the cache, or narrowing departure 17 to the results that hold
those entities, would be a rule of our own: a created row changes lists that do not hold it yet, and a count names no row at all. Neither is done: a mutation of the instance
still ends the freshness of everything fetched before it. What changes is that the next `preferCache` answer
also refreshes the shared entities, so other results read the new values. Narrowing departure 17 is still
undecided: P17 is measured, and without an `action` a created row cannot be told from a changed one.

## 4. What stays the same

- **Partitions and file rules (departures 16 and 18).** Entities live inside the partition of one scope and
  one user, in the same object (memory) or the same file (SQLite) as that user's results. There is no
  shared entity table; an id seen by two users is two rows in two partitions. A partition still has no
  method that names a user. Deletion at sign-out, `clearCache()`, `clearSqliteCache`, the file names, modes,
  link refusal and deletion of a damaged file are unchanged.
- **Store keys.** An entity is stored under the SHA-256 digest of its id, like results under the digest of
  operation and variables: the store receives no id in clear text. Data stays clear text, as today.
- **One write.** A result, its entities and its links are written in one transaction, under the same rule of
  departure 16 that decides whether a response is stored at all.
- **Freshness (departure 17).** It is per result, as today: write id, generation, both clocks. An entity must
  never move back in time under a result that is fresh: the partition object keeps, in memory, the number
  of the request that last wrote each entity. A response with entities whose request
  started before a mutation of the instance was sent or ended, or before the request that last wrote one of its
  entities, stores nothing: not its result and not its entities. The older entry of its query stays, not fresh, so
  that `cacheOnly` still answers.
- **A new token of the same user during a request** (a refresh, also of an expired token) does not stop the answer
  from being stored; it is not fresh. That is safe: every change of user leaves the partition the request started
  with, also when the first user comes back; the request's own token must have named the user; a mutation still
  counts; and what was fetched with the new token started later, so the rule per entity keeps the older answer off
  it. Without a user id a token event may be another identity, and counts like a mutation. A cached result
  therefore says what this **user** was answered at `fetchTime`, with the claims of that moment. New claims (a role
  taken away) do not remove it from `cacheOnly` or the first event of `subscribe()`: an app for which that matters
  calls `clearCache()` when the claims change.
- **Without entities.** A response without entities is stored as before (it changes no other result). The
  records of who wrote an entity are dropped with the entities they name.
- **Another writer only ends freshness.** Another instance or process of the same user writes into the same
  partition, and its requests are not ordered with this instance's. So every entity carries, in the store,
  the write id of the write that last merged into it (random, 128 bits, unique across instances and
  processes). A result is fresh only when, besides the rules above, each entity it reads carries the write id
  this partition object last wrote it with: its own write, or a later write of this instance that the rule
  above ordered. Otherwise `preferCache` asks the server; `cacheOnly` and `subscribe()` still answer with what
  is stored. A write here does not adopt what another writer left either: when the stored write id of an
  entity is not the one this partition object last wrote it with, the write replaces the entity with its own
  fields instead of merging, and a result here that needs a dropped field misses. (An entity this object never
  wrote is merged: no result here can be fresh on it until this write, which brings every field its own result
  reads.) With both rules, every field a fresh result here reads was written by this instance, in an order the
  rule above checked: data another writer stored is never fresh here.
- **Size bound.** A partition's size counts each result's own data and each entity once, with every scalar it
  holds. Results fetched longest ago are removed first; an entity no remaining result refers to is removed in
  the same transaction (Android keeps the same link, `entity_query_map`,
  A:sqlite/DataConnectCacheDatabaseMigrator.kt:251-257). When only the new result is left and the bound is
  still passed, its entities are cut back to the fields this write brought (no other result needs the rest),
  which fits: a write larger than a quarter of the bound is not stored. Until then, fields that no remaining
  result reads stay in an entity and count against the bound: a cost in capacity, accepted for now.
- **Logging.** Nothing of the data, no entity id, no path is logged. (iOS logs whole trees at debug level,
  I:Cache/ResultTreeProcessor.swift; we do not.)

## 5. Without metadata, and with metadata that does not fit

- **No `extensions.dataConnect`, or no entry with an id:** the result is stored whole, exactly as today. This
  is what a connector without `clientCache` gives, in production and on the emulator.
- **Metadata that does not fit the data** (metadata the transport could not read, a path to nothing,
  an `entity_id` at something that is not an object, `entity_ids` at something that is not a list of objects
  of the same length, two entries for one path, one entity with two scalars in one field): nothing of that
  response is stored, the older entry of the
  query is removed, the caller still gets its data, and the instance logs one warning with fixed text.
  Upstream skips such entries silently; storing a partly normalised result could merge unrelated objects, so
  we fail closed.

## 6. SQLite store: schema 2

The file gets `PRAGMA user_version = 2`, with `meta.shape = 'shared-scalars'` and three tables: `results`
(digest key, skeleton JSON, `refs` (which paths are entities; null for a result stored whole),
`fetched_at_ms`, `size_bytes`, `write_id`), `entities` (digest key, JSON of the merged scalars, `size_bytes`, `write_id` of the last write) and
`result_entities` (result key, entity key, with an index on the entity key). The links are kept by the
partition in the same transaction as the rows, without foreign keys.

A file of version 2 is also checked for the exact columns of its four tables (`PRAGMA table_info`) and `meta.shape = 'shared-scalars'`; one without them is
deleted and started empty under the same rule. That includes the files of the first form of schema 2, which was
never published: their entities (`meta.shape = 'entities'`) could hold the lists of another query. A schema-1 file is deleted, not converted, by the rule that already exists (`cacheSchemaVersion`: "a cache
has nothing worth converting"; departure 18: a file of another schema version is deleted). Android migrates
in place from 1.0.0 to 1.1.0 (A:sqlite/DataConnectCacheDatabaseMigrator.kt:266-291) and iOS refuses any major
version but 1; deleting loses only cached data, and nobody has a file worth keeping: a file of the published 0.1.0 is of schema 1 and
opens as an empty cache.

## 7. The memory store and the web

The memory store implements the same interface with the same rules: entities in maps inside the partition
object, counted in its size bound. On the web it stays the only store, as today; JS too has only a memory
provider (J:cache/InMemoryCacheProvider.ts). `CacheStore` and `CachePartition` change to carry entities;
the API breaks freely, since the packages have no users.

## 8. Where it is pinned

What two results may share: `T:cache/entity_values_suite.dart`, run on the memory store and on SQLite files, each through
the REST and the gRPC response decoder: one test for each case of section 2, and random queries over a small model
(ids, inline lists, variables, aliases, rows that change) whose every cached result is compared with what the query
received plus the newest scalars. "two instances, held answers, token refreshes, mutations and refusals" runs streams on two instances of
one store with answers that arrive out of order, and checks that no stream shows an older value than it showed before, and that
at the end none is behind what its instance stored.

`T:cache/entities_test.dart` (normalising, rebuilding, and reading the metadata on REST and gRPC, each malformed
shape); `T:cache/entity_suite.dart`, run on the memory store by `T:cache/memory_entity_test.dart` and on SQLite
files by `firebase_data_connect_dart_sqlite/test/sqlite_entity_test.dart` (production-shaped metadata, no
metadata, each fail-closed case through the client, the partition boundary through the client and in the store,
the size bound counting an entity once and holding when an entity gathers fields, `subscribe()` and a late
listener, no entity moved back by a response that started before a mutation or a later request, the group
"review of 2026-12-25" for new tokens, changes of user and streams,
two selections of an inline object, a provider without a user that gets a token);
`firebase_data_connect_dart_sqlite/test/sqlite_cache_store_test.dart` "a file of schema 1 (results only, before
the entities) is deleted, not converted" and "a file of this version whose tables or shape differ is deleted and
started empty".

## 9. Two processes on one file

A result and its entities are read in two statements, not one read transaction. When another process of the
same user replaces the result in between and drops an entity only the old version used, this process sees a
missing entity and deletes the entry, which is now the other process's valid one. This can only lose a cache
entry, never return wrong data: the next query asks the server.

An entity the other process writes is marked with that process's write id, so a result here that reads it is
not fresh (section 4); the same holds for two `DataConnect` instances of one app in one process. Pinned by the
group "two instances of one user on one store" of the entity suite, on the memory store and on one SQLite file.
