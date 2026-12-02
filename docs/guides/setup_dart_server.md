# Setup: a Dart server or command-line tool

A Dart program with no Flutter: a server, a job or a tool. Three packages and one file. This is the shortest path
from an empty project to a working call.

Use another guide when the program is a Flutter app:
[FlutterFire API](setup_flutterfire_apps.md) or [pure-Dart clients](setup_flutter_dart.md).

## 1. The pubspec

```yaml
dependencies:
  cloud_firestore_dart: ^0.3.4
  firebase_app_dart: ^0.2.4
  firebase_auth_providers_dart: ^0.4.4
```

or `dart pub add cloud_firestore_dart firebase_app_dart firebase_auth_providers_dart`. The third package holds the
credentials of the server.

## 2. The code

Credentials come from Application Default Credentials: the service account of Cloud Run, Compute Engine or GKE, or
`gcloud auth application-default login` on your machine. Set them on the app before the Firestore instance is created.
Close the instance when the work is done: until `terminate()` runs, the process does not exit.

```dart
import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_auth_providers_dart/adc.dart'; // needs dart:io

Future<void> main() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: '', // an empty key is not sent
      appId: '1:1234567890:dart:server',
      projectId: 'my-project',
    ),
  );
  app.authProvider = applicationDefaultCredentials();
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app);
  try {
    await firestore.doc('cities/SF').set(<String, Object?>{'name': 'San Francisco'});
    final DocumentSnapshot<Map<String, Object?>> snapshot = await firestore.doc('cities/SF').get();
    print(snapshot.data());
  } finally {
    await firestore.terminate(); // without it the process does not exit
  }
}
```

Run it with `dart run`.

- Application Default Credentials bypass the security rules. For a server that must follow the rules, use
  `FirebaseUserAuth` instead ([Authentication](authentication.md)).
- The cache is in memory. For a disk cache add `cloud_firestore_dart_sqlite` and pass `openDatabase:`
  ([Offline persistence](offline_persistence.md)).
- Against the emulator, drop the credentials line and pass `Settings().withEmulator(host, port)` to `instanceFor`.
- A long-running worker also stops on `SIGTERM` and Ctrl-C and calls `terminate()` there: see
  [Servers, jobs and command-line tools](server.md).

## What to read next

- [Getting started](getting_started.md): reads, writes and queries.
- [Servers, jobs and command-line tools](server.md): credentials per environment, listeners, containers.
