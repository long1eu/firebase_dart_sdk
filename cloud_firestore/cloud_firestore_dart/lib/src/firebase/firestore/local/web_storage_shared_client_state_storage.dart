/// The [SharedClientStateStorage] over `window.localStorage`, without importing `dart:js_interop` where it does not
/// exist.
/// @docImport 'package:cloud_firestore_dart/src/firebase/firestore/local/shared_client_state_storage.dart';
library;

export 'web_storage_shared_client_state_storage_web.dart'
    if (dart.library.io) 'web_storage_shared_client_state_storage_io.dart';
