# firebase_admin_database_prototype

A prototype of the Realtime Database module for the official Dart Admin SDK
([firebase-admin-dart](https://github.com/firebase/firebase-admin-dart), package
`firebase_admin_sdk`), built on the Realtime Database REST API. Not published
(`publish_to: none`), not a member of this repository's pub workspace.

Status: security rules; references, reads, writes, push, priorities, `ServerValue`, queries ordered on the client; transactions (ETag, 25 attempts).

## Tests

    dart test                                      # unit tests, fake HTTP client
    ../../tool/start_database_emulator.sh 9351
    FIREBASE_DATABASE_EMULATOR_HOST=127.0.0.1:9351 dart test -P firebase-emulator --concurrency=1
    ../../tool/stop_database_emulator.sh 9351
