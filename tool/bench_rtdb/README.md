# Realtime Database benchmark harness

Measures Realtime Database clients against a private local emulator and counts what goes over the wire.

```
tool/bench_rtdb.sh                      # whole suite 5 times (--repeats=N); writes results/<date>/
                                        # {numbers.json,RESULTS.md}
tool/bench_rtdb.sh --quick              # without the 100k scenarios
tool/bench_rtdb.sh --drivers=rest,js --scenarios=snapshot_1k,write_set --rtt-override=0
tool/bench_rtdb.sh --warm-iterations=500   # warm-up of the *_warm scenarios (default in scenarios.json: 200)
```

The script starts the Database emulator (project `demo-rtdb-bench`, ports 9410, hub 9510, logging 9610, open rules
plus `.indexOn` in `rules.json`), runs the orchestrator `bin/run.dart`, and stops the emulator again (also on
failure). Needs: Dart, Node, Java, a working firebase-tools CLI (local npm install preferred; `FIREBASE_CLI` to
override) and the database emulator jar (`firebase setup:emulators:database`). Never logs in, never touches a real
project.

## Third-party code

The harness lives under `tool/` and is a dependency of none of the published packages.

- JS SDK leg: `js/package-lock.json` fixes every version (npm `firebase` 13.4.0, `@firebase/database` 1.1.6, 114
  packages, all from registry.npmjs.org). The script installs it with `npm ci --ignore-scripts`, so no install script
  runs. Two packages have one: `@firebase/util` (`postinstall.js`, which writes default app settings from the
  environment; the driver passes its settings itself) and `protobufjs` (a version check). Neither is needed here; the
  driver runs without them.
- `appsup/` pins `firebase_dart` to exactly 2.0.0-dev.14, in a package of its own so its dependency tree cannot touch
  this repository's.
- `ours/` uses this checkout's `firebase_database_dart` and `firebase_app_dart` by path.

To install the JS leg by hand: `cd tool/bench_rtdb/js && npm ci --ignore-scripts`.

| Piece | Path |
|---|---|
| Scenarios (shared by all drivers) | `scenarios.json` |
| Counting and delay proxy | `lib/proxy.dart` |
| Statistics, dataset generator, canonical hash, result line | `lib/kit.dart` |
| Orchestrator, loader | `bin/run.dart` |
| Expected hashes and write state | `lib/checks.dart` |
| Summary and RESULTS.md | `lib/report.dart` |
| `ps` sampler (own isolate) | `lib/rss_sampler.dart` |
| Second build of our driver (`ours_b`) | `build_ours_b.sh` |
| REST floor driver | `bin/driver_rest.dart` |
| Official JS SDK driver (npm `firebase` 13.4.0) | `js/driver.mjs` |
| appsup `firebase_dart` driver (own pubspec) | `appsup/bin/driver.dart` |
| Our client (firebase_database_dart of this repository) | `ours/bin/driver.dart` |

## Driver contract

`<driver> --scenario=NAME --scenarios=FILE --endpoint=HOST:PORT [--project=ID]` prints one JSON line (see
`DriverResult` in `lib/kit.dart`): status, per-metric values with p50/min/max/n/cv (p90 and p99 only from 20
values on), `ops_total`, `correct`, `extra`, and `rss_max_mb`, the process maximum the driver reads itself (Dart
`ProcessInfo.maxRss`; Node `process.resourceUsage().maxRSS`, in KiB). The endpoint is the counting proxy; the
orchestrator merges the proxy's counts and a `ps`-sampled peak (every 100 ms, in an isolate of its own so the
proxy is not stalled) into the result as `rss_ps_peak_mb`, a cross-check, and starts one fresh process per
scenario and RTT. The `baseline` scenario opens no client: its peak is the runtime with the client library
loaded, and RESULTS.md subtracts it per driver ("over baseline").

## Our client

`ours/` is its own package, like `appsup/`, so that the harness itself depends on no client. It depends on
`firebase_database_dart` of this checkout by path and connects to `http://HOST:PORT?ns=demo-rtdb-bench` over
plain `ws`. Its operations, metric names and checks mirror `js/driver.mjs`.

Dart drivers are compiled with `dart compile exe` (AOT) before running.

## What each cell checks

- Snapshot, connect and query cells compare every value read with the dataset: the orchestrator computes a hash
  (`canonicalHash` in `lib/kit.dart`, the same function in `js/driver.mjs`) of the dataset and of the expected
  answer of each query run, passes it in the cell's scenario (`expect_hash`, `expect_hashes`), and the driver
  hashes what it read after the timer stopped. A mismatch sets `correct` false and `extra.data_mismatch`.
- Write cells: after the driver exits, the orchestrator reads the cell's path from the emulator (not through the
  proxy) and compares it with the writes the scenario made (`expectedWriteState` in `lib/checks.dart`).
- Transactions: the ledger below.

## Timers

- Connect and fresh-connection reads: the timer starts before the client object is created. Each run records
  `open_ms` (client objects created), `connected_ms` (`.info/connected` true, handshake done) and
  `read_after_connect_ms` (the read after that), plus the total as before (`connect_to_first_value_ms`,
  `fresh_connection_get_ms`). The read is issued after the handshake, so the total has no overlap of the two.
- `first_val_ms` and `second_val_ms`: two reads of the value of one snapshot. Ours builds the value once per node
  and keeps it; the JS `val()` builds a new tree on every call. A collection that runs inside the first read
  adds its whole pause to that run (about 12 ms at 10k), and whether one does depends on where the run's
  allocations fall against the new space, not on the client's code; so a median over runs flips between two
  modes. The Dart drivers of this client also report `first_val_no_gc_ms`, the runs with no collection in the
  window (seen through a `WeakReference` that any collection clears), and `extra.first_val_runs_with_gc`;
  compare two builds of this client on `first_val_no_gc_ms`.
- `cold_connect_warm` and `snapshot_1k_warm` repeat `cold_connect` and `snapshot_1k` after `--warm-iterations`
  runs of the same operation in the same process, so V8 has optimised the connect and read path.
- `write_update` pipelined is 1000 in-flight multi-path updates of disjoint children under one parent;
  `write_update_spread` updates a parent of its own each time, `write_update_same` writes the same child each time.

## A, B, A, B: two builds of our client in one session

`build_ours_b.sh TREE` compiles this checkout's `ours/bin/driver.dart` against the client of checkout `TREE`
(written to `build/driver_ours_b`). With `OURS_B_TREE` set, `tool/bench_rtdb.sh` builds it and runs it as driver
`ours_b` (`--ours-b=PATH` or `BENCH_OURS_B` for a driver built otherwise); the header records its commit. From
the repository root, with the "before" commit in a worktree of its own:

```
git worktree add /tmp/rtdb_before <before-commit>
OURS_B_TREE=/tmp/rtdb_before tool/bench_rtdb.sh --drivers=js,appsup,ours,ours_b --repeats=5 \
  --out=results/$(date +%F)-ab
```

`ours` is this checkout (after), `ours_b` the before commit.

## Driver order

In every cell of repeat r the drivers run rotated by r / 2 and, on odd repeats, reversed
(`driverOrder` in `bin/run.dart`); the order of every repeat is in the header (`driver_order_per_repeat`) and each
result has its `order_position`. Two drivers run A,B / B,A / B,A / A,B / A,B; of four, every pair swaps order from
one repeat to the next.

## Repeats and spread

The orchestrator runs the whole suite `--repeats=N` times (default 5), restarting the emulator before each repeat
(fresh process, empty namespace). `numbers.json` has `summary` (one cell per scenario, driver and rtt: the median
over the repeats of the per-run p50, with `p50_min` and `p50_max` across the repeats) and `per_repeat` (every raw
result). `RESULTS.md` is generated from the summary and says how many repeats were measured. A metric names a
winner only when its p50 range across repeats overlaps no other driver's (the REST floor does not compete);
otherwise it says "no winner". `header.schema_version` is 2: `rss_peak_mb` is the driver's own maximum (before:
the larger of it and the `ps` samples), p90 and p99 are absent below 20 values, `rss_ps_peak_mb` and
`order_position` are new.

## Transaction ledger

Every driver must keep each transaction's outcome (`TxLedger` in `lib/kit.dart`, mirrored in `js/driver.mjs`):
committed, aborted, failed by error code, and the counter's value on the server after each run. A run is `correct`
only when that final value equals the number of committed transactions.

## Emulator bug reproduction

`repro/emulator_npe.dart` and `repro/emulator_npe_log.txt`: the emulator's rules evaluator throws under concurrent
REST writes with a large dataset loaded; see `research/11_bench_harness_baseline.md`.
