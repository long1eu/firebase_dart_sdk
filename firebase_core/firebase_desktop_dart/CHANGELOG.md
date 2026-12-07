## 0.1.0

First release: `useFirebaseDart()` selects the `*_dart_platform` adapters of this repository as the implementations of
the official FlutterFire packages on Linux, Windows and macOS, in one call before `Firebase.initializeApp`.

- `FirebaseDartProduct` names the products: Firestore, Auth, Storage, Realtime Database, Cloud Functions and Remote
  Config by default; Analytics only through `only:`, since it has no default transport.
- Does nothing on Android, iOS and the web, where the native FlutterFire plugins stay.
