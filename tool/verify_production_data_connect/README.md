# Data Connect production verification kit

`firebase_data_connect_dart` was built against the Data Connect emulator and the source of the official SDKs. This
kit runs the client, and raw requests next to it, against a **real** Firebase project or the local emulator, and
prints `PASS`, `FAIL`, `INCONCLUSIVE` or `SKIPPED` with a one-line explanation for each item. It measures the facts of
[docs/data_connect_decisions.md](../../docs/data_connect_decisions.md) ("Facts still to be measured"). The most
important is **P12**, the entity metadata of query responses: the normalised entity cache
([docs/data_connect_entity_cache.md](../../docs/data_connect_entity_cache.md)) is built on it.

The code is `firebase_data_connect/firebase_data_connect_dart/tool/verify_production.dart` and the folder
`tool/verify_production/` beside it; `run.sh` here runs it from the right directory.

**Status:** it ran against a real project on 2026-12-25 (Cloud SQL for PostgreSQL; stage A once, stage B three times,
the last wholly on the finished instance). The answers are in the table of facts. Every item passed or was skipped,
except P2, which saw no push in the first run (see below), and P12-M, which failed: the cache rules of that day showed one query's count in the cached result of another. The
rules were changed; P12-M has passed since, on the emulator only.

**Do not run it against a real project without the owner's approval.** Stage B needs a deployed service with Cloud
SQL, which costs money until it is deleted.

## The two stages

**Stage A: no deploy, no Cloud SQL.** Requests to a service that does not exist (`kit-no-such-service`), so nothing can
be read or written. Items P3, P4, P6, P8, P1 and CORS; the rest prints `SKIPPED`.

**Stage B: the deployed fixture.** All items. It deploys nothing itself.

## The fixture

[dataconnect/](dataconnect/) is a self-contained service: two related tables and three connectors.

| Connector | `clientCache` under `generate:` | Operations |
|---|---|---|
| `kit-cache` | yes | all |
| `kit-plain` | no | the same files |
| `kit-cache-two` | yes | `BookById` only, to compare ids between connectors |

- **Every operation needs a signed-in user** (`@auth(level: USER)`); there is no public one.
- **A row belongs to the user who made it** (`owner` is `auth.uid`, set by the server). A user reads, changes and
  deletes only their own rows. The one exception: `BookById` also answers the one user named in `sharedWith`, so that
  the kit can compare the entity ids two users get for one row.
- While the fixture is deployed, anyone who can sign up in the project can write rows of their own into it. Delete it
  after the run.
- `alias_conflict.gql.txt` is not deployed: it holds a query the compiler refuses in a connector with `clientCache`.

`firebase-tools` reads `clientCache` in `lib/dataconnect/load.js` (`inferClientCache`): when any SDK under `generate:`
has it, the connector is deployed with `client_cache: { strict_validation_enabled: true, entity_id_included: true }`.
The key is not in the JSON schema of `connector.yaml`, which allows additional keys there. The Android and iOS SDKs'
own test connectors use it with `maxAge`.

## Against the emulator

`--emulator=host:port` takes an address of this machine only, needs no `--yes` and no project, and uses made-up users
with unsigned tokens. From the repository root:

    export DATA_CONNECT_FIXTURE="$PWD/tool/verify_production_data_connect/dataconnect"
    export DATA_CONNECT_READY=us-central1/dart-verify-kit/kit-cache/RunRows
    export DATA_CONNECT_READY_VARIABLES='{"runId": "ready"}'
    tool/start_data_connect_emulator.sh 9531
    tool/verify_production_data_connect/run.sh --stage b --emulator=127.0.0.1:9531
    tool/stop_data_connect_emulator.sh 9531

The tests of the kit's clean-up need the same emulator:
`FIREBASE_DATA_CONNECT_KIT_EMULATOR=127.0.0.1:9531 dart test test/tool/verify_production_test.dart` in the package.

What the emulator cannot show: it checks no token signature (P14 sends it a token without its third part instead), it
needs no API key and no routing header, and its answers to P1, P2 and P12 are those of one emulator version.

**Known result, 2026-12-25, emulators 3.4.26 and 3.4.29 (firebase-tools 15.36.0 and 15.38.1):** every item passes, and
P12-H, P10, P11, P15 and WEB are skipped. The emulator sends entity metadata for connectors with `clientCache` only, as
production does. It differs from production in three things: it opens the WebSocket on the slash form too, it gives
each metadata entry an `action`, and it pushes within about 0.1 s.

## Against a real project

**What it costs.** The first deploy can use the free trial of Cloud SQL for Data Connect, and there is **one free trial
per project**: it is not given again after the instance is deleted. A second run in the same project makes a paid
instance, and costs money until the instance is deleted.

**Wait for the instance.** The deploy returns while Cloud SQL is still being created, and the service answers from a
temporary database until then. Queries and mutations work there, but no push came (P2 `INCONCLUSIVE`). Run stage B
again when the instance is ready.

### 1. Prepare

1. Use a project you can spare, on the Blaze plan. Register a web app in it (project settings, "Your apps"): that
   gives the **app id** (`1:<project number>:web:<hash>`) and the **API key**. The key must be allowed to call the
   Firebase Data Connect API and the Identity Toolkit API.
2. For stage B turn on email and password sign-in (Authentication > Sign-in method).
3. Set the values; the kit reads these variables or the options `--project-id`, `--app-id` and `--api-key`:

       export FIREBASE_TEST_PROJECT_ID=my-project
       export FIREBASE_TEST_APP_ID=1:123456789:web:abc123
       export FIREBASE_API_KEY=...

### 2. Stage A

    tool/verify_production_data_connect/run.sh --stage a                 # the plan; sends nothing
    tool/verify_production_data_connect/run.sh --stage a --yes | tee -i verify_data_connect_a.txt

### 3. Deploy the fixture (stage B; creates a billed Cloud SQL instance)

Edit the placeholders in `dataconnect/dataconnect.yaml` (location, service id, database, instance id) to what the owner
agreed to. The CLI creates a missing instance itself, with the tier `db-f1-micro` (firebase-tools 15.36.0).

    cd tool/verify_production_data_connect
    firebase deploy --only dataconnect --project "$FIREBASE_TEST_PROJECT_ID"
    cd ../..

The CLI writes generated code to `.generated/` here; it is ignored by git and not used. If the deploy refuses
`live.gql`, keep the text for the report, delete the file from both connectors and deploy again; P2 then cannot start
its subscription and says so.

### 4. Stage B

    tool/verify_production_data_connect/run.sh --stage b                 # the plan; sends nothing
    tool/verify_production_data_connect/run.sh --stage b --yes | tee -i verify_data_connect_b.txt

With other names than the fixture's, add `--location=`, `--service=`, `--connector=`, `--plain-connector=` and
`--second-connector=`. `--push-wait=` is how many seconds P2 waits for a push (default 15). `tee -i` keeps `tee` alive
on Ctrl-C, so that the end of the clean-up is in the file.

### 5. Delete everything

The kit deletes its rows and its two users itself. The service and the instance stay until you delete them:

    # The Cloud SQL instance, which is what costs money (this also deletes the tables):
    gcloud sql instances delete dart-verify-kit-db --project="$FIREBASE_TEST_PROJECT_ID"

    # The Data Connect service with its schema and connectors. firebase-tools 15.36.0 has no command for it; the
    # Firebase console has (Data Connect > the service > delete), or:
    curl -X DELETE -H "Authorization: Bearer $(gcloud auth print-access-token)" \
      "https://firebasedataconnect.googleapis.com/v1/projects/$FIREBASE_TEST_PROJECT_ID/locations/us-central1/services/dart-verify-kit?force=true"

Then check that both are gone in the console, turn email and password sign-in off again if it was off before, and undo
the edits of `dataconnect.yaml`.

## What it does to your project

- Stage A changes nothing.
- Stage B signs up two throwaway users (`data-connect-verify-<run id>-a@example.com` and `-b@`) with random passwords,
  writes about 20 small rows as the first one, and deletes the rows and both users at the end: also when an item
  failed and after Ctrl-C, SIGTERM or SIGHUP (a closed terminal; Windows has no SIGTERM). SIGKILL leaves them. It then asks for the rows of the run and says that none is left. What it could not delete
  is named, and the exit code is 1. A second Ctrl-C during the clean-up stops it and prints what to delete by hand.
- It never prints a token, the API key, a password, an email address other than those of the throwaway users, or a
  value of a response. Field names, paths, actions and max ages are printed; values, row ids and entity ids are
  printed as digests (`s#` text, `n#` number, `id#` entity id with its length, `row#` row id). Equal values have equal
  digests within one report; the key of the digests is random and is not kept. The numbers of P5 are the kit's own
  constants and are printed. Server messages and error bodies are printed without tokens, keys, addresses and row ids,
  and `debugDetails` (which can hold SQL) only as its length.
- The report holds the project id and the app id.

## Items

| # | What it shows | Stage |
|---|---|---|
| P3 | The raw REST error body (redacted), and `not-found` on both transports for an unknown operation | A, B |
| P4 | REST without `?key=`, REST with `X-Goog-Api-Key` instead, gRPC with a key (the client sends none there), each compared with the ordinary call | A, B |
| P6 | gRPC without `x-goog-request-params`, without `x-firebase-sqlconnect-affinity`, without both | A, B |
| P8 | `x-client-version: dart/<version>` is accepted; whether it is needed | A, B |
| P1 | The WebSocket path: the dot form JS builds, the same with `projects/`, the slash form. In stage A a path counts when the error names what was asked for | A, B |
| P9 | The client creates, reads and deletes a book, on gRPC and on REST | B |
| P5 | How REST writes `Int`, `Float` and `Int64`, and that the client reads the same values on both transports | B |
| AUTH | A signed-out client: `unauthenticated` after one request, on both transports | B |
| ERR | A missing variable, a duplicate primary key and an unknown operation give the same codes on both transports | B |
| P14 | An insert with no token and one with a wrong signature are refused, and the same primary key is still free afterwards; the client then sends a refused insert once more with a new token | B |
| CORS | The preflight of a browser (REST) allows the origin and every header of the client | A, B |
| P12-A | The raw metadata of ten queries on `kit-cache`, on gRPC and REST | B |
| P12-B | The same on `kit-plain` | B |
| P12-C | The client's decoder and normaliser accept every response and put each object under the id the raw metadata gives it | B |
| P12-D | One row has one id and one id is one row: across queries, two orders of one list, and a book and an author with the same primary key | B |
| P12-E | The cached result of one query shows the newer value another query brought (`kit-cache`); without metadata it stays as received | B |
| P12-F | A rebuilt result equals the received one, for each response alone and with all of them in one cache | B |
| P12-G | Two queries that select different parts of one object do not disturb each other | B |
| P12-H | One alias for two scalars of a row. Skipped while the compiler refuses it (`alias_conflict.gql.txt`) | B |
| P12-I | What the metadata says about an empty list, a null relation and an aggregate | B |
| P12-M | Lists without ids inside an entity, of one shape with other values: a relation whose argument is a variable, and one alias for two sums | B |
| P12-J | The id of one row for two users | B |
| P12-K | The id of one row on gRPC and REST | B |
| P12-L | The id of one row in two connectors | B |
| P16 | Whether an entry carries `maxAge`, on which connectors; the actions seen | B |
| P17 | Metadata and `action` of create, update and delete responses, and whether the ids are those of the queries | B |
| P2 | A push after a mutation, on the gRPC stream and on each WebSocket path; then `resume`, `cancel`, `data_etag`, `cancelled` | B |
| P10 | Skipped: a unit test pins it | - |
| P11 | Skipped: a question for the owner | - |
| P15 | Skipped: it needs App Check enforcement, which changes the project for every app | - |
| WEB | Skipped: the kit runs no browser. It runs the web build's REST transport on the VM | - |

## How to read the result

| Result | Meaning |
|---|---|
| `PASS` | the service behaved as the client assumes, or the measurement gave an answer (it then says "Measured") |
| `FAIL` | it did not, or the client mishandled the answer. Send the whole report to the maintainer |
| `INCONCLUSIVE` | the item could not tell; it says nothing against the client |
| `SKIPPED` | not run, with the reason |

Exit code: 0 when no item failed; 1 when one is `FAIL` or something of the kit is still in the project; 2 for a missing
or bad option, a missing `--yes` or a failed start; 64 for an unknown option; 130 after Ctrl-C, 143 after
SIGTERM and 129 after SIGHUP.

- **P12-A `FAIL`**: production sends no ids with `clientCache`; the normalised cache would never be used.
- **P12-D or P12-M `FAIL`**: a cached result can show data of another row or another query. The cache must not be
  released with the rules it has.
- P1, P2 and P4 decide what a later release does; no answer of theirs breaks the published client.

## Not verified

- Realtime beyond a few seconds: reconnects, token refresh on a stream, long-running streams.
- A connector with App Check enforced (P15).
- The client in a browser, on Android or on iOS.
