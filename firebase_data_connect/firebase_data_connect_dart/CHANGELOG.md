## 0.1.0

Unreleased.

- `DataConnect` for a `FirebaseApp` and a `ConnectorConfig`: `executeQuery`, `executeMutation` and typed
  `QueryRef` and `MutationRef`, with GraphQL errors and partial data, Auth and App Check tokens, the emulator
  and `close()`.
- gRPC on the Dart VM and REST on the web.
- `QueryResult.fetchTime` and `MutationResult.fetchTime`: when the response arrived, in UTC.
- Identical queries in flight on one instance, for the same signed-in user, share one request; mutations are never
  shared.
- `QueryRef.subscribe()` emits only the results this instance fetched; server-pushed updates and the
  entity cache are not part of 0.1.0.
- A `subscribe()` stream drops the response of a request that started before the one it last got, so
  a slow older request, for example one sent before a mutation, cannot replace newer data, live or on
  replay.
- `package:firebase_data_connect_dart/flutterfire.dart`: the symbols code from `firebase dataconnect:sdk:generate`
  uses, and `dart run firebase_data_connect_dart:rewrite_generated <directory>`, which points generated code at it
  so that it runs on the VM without Flutter.
