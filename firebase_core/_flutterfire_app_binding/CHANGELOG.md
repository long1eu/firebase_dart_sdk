## 0.1.0

- First version: `AppIdentity`, the identity of the platform app of a name (the object of the Dart core, or on the web
  the JavaScript app of `firebase_core_web`), with `of`, `firstOf`, `from`, `isCurrent` and `end`. The code is the one
  `firebase_auth_dart_platform` got for #346, moved here unchanged so that `cloud_firestore_dart_flutterfire` uses the
  same (#485); the plugin of the `unsupported-core` exception and the package its text names are arguments.
