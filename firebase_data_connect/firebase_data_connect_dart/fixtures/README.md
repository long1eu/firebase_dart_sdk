# fixtures

Inputs of `test/generated_compile_test.dart`. Excluded from formatting and analysis
(`analysis_options.yaml`) and from the published package (`.pubignore`). Do not edit by hand: the
generated folders are copies, byte for byte, of the generator's output.

## generated/

| Folder | Source | What it is |
|---|---|---|
| `generated/plain/` | the output of the Data Connect generator (firebase-tools 15.18.0, emulator 3.4.8) for a probe connector, without `clientCache` | Dart output for the connector `probe-connector` of the service `probe-service` in `us-central1`: the operations `CreateEverything`, `CreateOwner`, `ListEverything`, `ListOwners` and `ListOwnersLive`, over a schema with `Any`, enum, list and optional fields |
| `generated/cache/` | the same connector, generated with `clientCache` | adds `CacheSettings`, `CacheStorage.persistent`, `QueryFetchPolicy.preferCache` and `execute({fetchPolicy})` |
| `generated/ffgen/` | `packages/firebase_data_connect/firebase_data_connect/example/lib/generated/` of FlutterFire at `6a80b1b` | the generated code of FlutterFire's own example (the `movies` connector), a second, larger sample of the same generator |

The schema and the connector files of the probe are not in this repository. The generator's output
is what the test needs; regenerate it with `firebase dataconnect:sdk:generate` from a connector
whose `connector.yaml` asks for the Dart SDK, and copy the output byte for byte.

## stub_runtime/

A package named `firebase_data_connect` (the name generated code imports) with `meta` as its only
dependency. It declares the symbol inventory of generated code (the "Runtime contract for generated code" row of
`docs/data_connect_parity.md`) with FlutterFire 0.4.2's
signatures, and every body throws `UnimplementedError`. `generated_compile_test.dart` analyzes `plain`
and `cache` against it unchanged (imports as the generator wrote them) to prove that the inventory
is complete, then against `firebase_data_connect_dart` after `rewrite_generated`.

It differs from FlutterFire's library only where `meta`-only forces it: `instanceFor` has no `app`
parameter, `QueryRef` and `MutationRef` constructors take no transport, and the classes derive from
nothing in Firebase. `package:flutter/foundation.dart` is not available, so the test rewrites that
one import to `package:meta/meta.dart` (the only symbol the generator uses from it is `@immutable`)
before analyzing against the stub.
