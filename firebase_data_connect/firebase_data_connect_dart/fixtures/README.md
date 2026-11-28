# fixtures

Inputs of `test/generated_compile_test.dart`. Excluded from formatting and analysis
(`analysis_options.yaml`) and from the published package (`.pubignore`). Do not edit by hand: the
generated folders are copies, byte for byte, of the generator's output.

## generated/

| Folder | Source | What it is |
|---|---|---|
| `generated/plain/` | `firebase_dart_sdk_revival_ref/rc/next/research/data_connect_generated/r-dc-gen_proj_gen_dart/` | Dart output of the Data Connect generator (firebase-tools 15.18.0, emulator 3.4.8) for the schema and operations in `r-dc-gen_dataconnect/`, without `clientCache` |
| `generated/cache/` | `.../data_connect_generated/r-dc-gen_proj_gen_cache/` | the same connector with `clientCache`: adds `CacheSettings`, `CacheStorage.persistent`, `QueryFetchPolicy.preferCache` and `execute({fetchPolicy})` |
| `generated/ffgen/` | `firebase_dart_sdk_revival_ref/sdk/flutterfire/packages/firebase_data_connect/firebase_data_connect/example/lib/generated/` (FlutterFire at 6a80b1b) | the generated code of FlutterFire's own example (the `movies` connector), a second, larger sample of the same generator |

The `plain` and `cache` folders come from `r-dc-gen_dataconnect/` (`schema/schema.gql`,
`probe-connector/`): the connector `probe-connector` of the service `probe-service` in `us-central1`.

## stub_runtime/

A package named `firebase_data_connect` (the name generated code imports) with `meta` as its only
dependency. It declares the symbol inventory of generated code (spec 3.8) with FlutterFire 0.4.2's
signatures, and every body throws `UnimplementedError`. `generated_compile_test.dart` analyzes `plain`
and `cache` against it unchanged (imports as the generator wrote them) to prove that the inventory
is complete, then against `firebase_data_connect_dart` after `rewrite_generated`.

It differs from FlutterFire's library only where `meta`-only forces it: `instanceFor` has no `app`
parameter, `QueryRef` and `MutationRef` constructors take no transport, and the classes derive from
nothing in Firebase. `package:flutter/foundation.dart` is not available, so the test rewrites that
one import to `package:meta/meta.dart` (the only symbol the generator uses from it is `@immutable`)
before analyzing against the stub.
