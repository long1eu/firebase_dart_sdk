# Data Connect: the normalised entity cache (design note)

Status: built on 2026-12-08 (`D:cache/entities.dart`, `D:cache/query_cache.dart`, the two stores). It closes the row "Normalised entity cache" of
[data_connect_parity.md](data_connect_parity.md) and replaces option (b) of D18 in
[data_connect_decisions.md](data_connect_decisions.md) with option (a), behind the same store interface.
Path shorthand as in the parity document (`J:`, `A:`, `AP:`, `I:`, `IP:`, `D:`). The upstream sources are the
clones under `firebase_dart_sdk_revival_ref`: JS `a086865b4`, Android `2cfdd0389`, iOS `f06f9e3`.

**What nobody knows yet (P12 stays open).** Every rule below comes from reading upstream code. Nobody has
seen a production response with entity metadata, and the emulator sends none. Whether the server sends it
only when `clientCache` is set under `generate:` in `connector.yaml` (A:QuerySubscription.kt:40-50,
I:Queries/QueryFetchPolicy.swift:16-17) is also unmeasured. Until P12 is measured, the normalised path runs
only in unit tests with hand-built metadata, and the cache release stays blocked on P12 as it is today.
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
| `action` | GET, LIST, CREATE, UPDATE, UPSERT, DELETE | no: no upstream SDK reads it |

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

The rules are Android's (A:sqlite/QueryResultDehydrator.kt, A:util/ProtoPrune.kt,
A:sqlite/QueryResultRehydrator.kt), because Android is the upstream SDK with a SQLite store and its rules are
the strictest of the three. JS and iOS differ in two places: they can make the root of `data` an entity (an
entry with the path `[]`), and they judge each element of a list on its own, so a list that mixes objects with
and without ids is partly normalised there and stays inline here.

- An object that is the value of a field and has an id is an **entity**. It is cut out of its parent and
  stored by id; the result keeps, at that path, the id and the shape of what it received: the field names,
  and inside inline objects and lists their field names and lengths, at every depth.
- A list that is the value of a field becomes a **list of entities** only when every element has an id; a
  list with one element without an id stays inline whole (A:QueryResultDehydrator.kt:142-161).
- The root of `data` and the direct elements of a list are never tested themselves (A:util/ProtoPrune.kt,
  `withPrunedDescendants`); the search goes on inside entities, so an entity inside an entity is cut out too.
  **Departure from Android:** not from under an inline list (no ids) inside an entity. That list is stored in
  the entity and the next writer replaces it whole, maybe in another order; an entity cut out from under it
  would keep its place by index in this result and pair with a row of another response (`movie.credits[i]`
  with `person`). Such a subtree stays inline, whole, in the entity.
- Two places in one response with the same id merge their fields; then the entity is merged into the stored
  one field by field, new values over old (A:sqlite/DataConnectCacheDatabase.kt:328-366; JS does the same
  per key, J:cache/EntityDataObject.ts:57-66). **Departure from Android:** when the two places carry one
  field with values that differ at any depth (two selections or argument sets of one relation, or an alias),
  nothing of the response is stored (section 5); Android keeps the last.
- Rebuilding grafts each entity back at its path with exactly what this result received
  (A:QueryResultRehydrator.kt:79-117). A missing entity is a **miss**, and the entry is deleted (Android throws
  `EntityIdNotFoundException` / `EntityMissingFieldsException`). **Departure from Android:** Android checks only
  the top-level field names; here every path the result received is checked, nested ones included. A missing
  field anywhere, a list of another length, or a scalar where an object or list was (or the reverse) is a
  miss, and the entry is deleted. So when query B selects `stats { likes }` of an entity whose `stats { views }`
  query A received, A's next read is a miss, not a result without `views`. Fields the result did not receive
  are left out. Two queries that select different parts of one inline object of an entity (`stats { views }`
  and `stats { likes }`) therefore make each other miss on every fetch: correct, and a cost in hits. An alias of a scalar (`t: title` in one query, `t: genre` in another) cannot be told apart by
  shape; it is an assumption to check with P12, as is that an entity id is unique across types.
- A rebuilt result has the values it arrived with, or newer ones, up to key order: an entity's field is put
  back after the other keys of its parent.

So a result reads the newest stored value of every entity it contains: when query B brings a newer `Movie
42`, the cached result of query A shows it too. That is the gain over today.

Upstream also republishes the other cached results whose entities a response changed to their subscribers
(J:cache/ImpactedQueryRefsAccumulator.ts, J:core/query/QueryManager.ts:385-410, I:Cache/Cache.swift:176-189).
We do the same for `subscribe()` streams of this instance, with `DataSource.cache` and the original
`fetchTime` of each result, and only for a stream whose last event came from the very entry this instance
wrote (`SubscriptionHub.refreshFromCache`, `QueryCache.readRewritten`): an entry another process wrote, or
one older than what the stream showed, is never pushed.

## 3. Mutations: departure 17 stays as it is

No upstream SDK lets a mutation touch the cache: JS `J:api/Mutation.ts:80-124`, Android's
`ExecuteMutationResponse` has no `extensions` (AP:connector_service.proto), iOS's mutation ref holds no
cache (I:MutationRef.swift). The iOS proto copy does give `ExecuteMutationResponse` an `extensions` field and
every entry an `action`, but no SDK reads them and nobody knows what production sends there.

Writing a mutation's returned entities into the cache, or narrowing departure 17 to the results that hold
those entities, would be a rule of our own on unmeasured data. Neither is done: a mutation of the instance
still ends the freshness of everything fetched before it. What changes is that the next `preferCache` answer
also refreshes the shared entities, so other results read the new values. A new fact to measure is added:
**P17, entity metadata and `action` on a production mutation response**; narrowing departure 17 is decided
after it.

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
  never move back in time under a result that is fresh: the partition object keeps, in memory, the generation
  and request number of the response that last wrote each entity. A response with entities whose request
  started before the current generation (a mutation or a token event since), or before the request that last
  wrote one of its entities, stores nothing: not its result and not its entities, and the older entry of its
  query is removed. A response without entities is stored as before (it changes no other result). Those
  records are dropped with the entities they name.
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
- **Size bound.** A partition's size counts each result's skeleton and each entity once, with every field it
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
  is what the emulator produces, so every emulator test keeps running the path that exists now.
- **Metadata that does not fit the data** (metadata the transport could not read, a path to nothing,
  an `entity_id` at something that is not an object, `entity_ids` at something that is not a list of objects
  of the same length, two entries for one path, one entity with two values of one field): nothing of that
  response is stored, the older entry of the
  query is removed, the caller still gets its data, and the instance logs one warning with fixed text.
  Upstream skips such entries silently; storing a partly normalised result could merge unrelated objects, so
  we fail closed.

## 6. SQLite store: schema 2

The file gets `PRAGMA user_version = 2`, with `meta.shape = 'entities'` and three tables: `results`
(digest key, skeleton JSON, `refs` (where the entities go back; null for a result stored whole),
`fetched_at_ms`, `size_bytes`, `write_id`), `entities` (digest key, JSON of the merged fields, `size_bytes`, `write_id` of the last write) and
`result_entities` (result key, entity key, with an index on the entity key). The links are kept by the
partition in the same transaction as the rows, without foreign keys.

A file of version 2 is also checked for the exact columns of its four tables (`PRAGMA table_info`) and `meta.shape = 'entities'`; one without them is
deleted and started empty under the same rule. A schema-1 file is deleted, not converted, by the rule that already exists (`cacheSchemaVersion`: "a cache
has nothing worth converting"; departure 18: a file of another schema version is deleted). Android migrates
in place from 1.0.0 to 1.1.0 (A:sqlite/DataConnectCacheDatabaseMigrator.kt:266-291) and iOS refuses any major
version but 1; deleting loses only cached data, and no user has a schema-1 file worth keeping.

## 7. The memory store and the web

The memory store implements the same interface with the same rules: entities in maps inside the partition
object, counted in its size bound. On the web it stays the only store, as today; JS too has only a memory
provider (J:cache/InMemoryCacheProvider.ts). `CacheStore` and `CachePartition` change to carry entities;
the API breaks freely, since the packages have no users.

## 8. Where it is pinned

`T:cache/entities_test.dart` (normalising, rebuilding, and reading the metadata on REST and gRPC, each malformed
shape); `T:cache/entity_suite.dart`, run on the memory store by `T:cache/memory_entity_test.dart` and on SQLite
files by `firebase_data_connect_dart_sqlite/test/sqlite_entity_test.dart` (production-shaped metadata, no
metadata, each fail-closed case through the client, the partition boundary through the client and in the store,
the size bound counting an entity once and holding when an entity gathers fields, `subscribe()` and a late
listener, no entity moved back by a response that started before a mutation, a token event or a later request,
an inline object of another selection, a provider without a user that gets a token);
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
