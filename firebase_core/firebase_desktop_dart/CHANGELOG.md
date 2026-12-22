## 0.1.2

- No change in the API. Requires firebase_auth_dart_platform ^0.6.0, which no longer serves an app
  with the user of an earlier app of the same name.

## 0.1.1

- No change in the API. Requires firebase_auth_dart_platform ^0.5.0.

## 0.1.0

First release: `useFirebaseDart()` selects the `*_dart_platform` adapters of this repository as the implementations of
the official FlutterFire packages on Linux, Windows and macOS, in one call before `Firebase.initializeApp`.

- `FirebaseDartProduct` names the products: Firestore, Auth, Storage, Realtime Database, Cloud Functions and Remote
  Config by default; Analytics only through `only:`, since it has no default transport.
- Does nothing on Android, iOS and the web, where the native FlutterFire plugins stay.
