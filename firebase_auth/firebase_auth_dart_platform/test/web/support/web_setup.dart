// The browser side of the Chrome tests of #346: a JavaScript component of
// the apps of firebase_core_web whose delete can be held, which is the
// platform phase of a delete on the web (the JavaScript app is gone at once,
// `FirebaseApp.delete` has not returned). As in the Chrome tests of
// cloud_firestore_dart_flutterfire.

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

@JS('eval')
external JSAny? _eval(JSString code);

/// Whether firebase_core_web has loaded the JavaScript SDK.
bool get hasJsSdk => globalContext['firebase_core'] != null;

/// Registers the component; call it after the JavaScript SDK is loaded (after
/// the first `Firebase.initializeApp`). Apps made afterwards get it.
void registerHoldComponent() {
  _eval(
    r'''
(() => {
  if (window.__a1HoldRegistered) return;
  window.__a1HoldRegistered = true;
  window.__a1Hold = null;
  window.firebase_core._registerComponent({
    name: 'a1-hold',
    instanceFactory: () => ({_delete: async () => {
      if (window.__a1Hold) await window.__a1Hold;
    }}),
    type: 'PRIVATE', multipleInstances: false, serviceProps: {},
    instantiationMode: 'EAGER', onInstanceCreated: null,
  });
})()'''
        .toJS,
  );
}

/// Holds the JavaScript delete of the apps made after
/// [registerHoldComponent] until the result is called.
void Function() holdJsDelete() {
  final Completer<void> hold = Completer<void>();
  globalContext['__a1Hold'] = hold.future.toJS;
  return () {
    if (!hold.isCompleted) {
      globalContext['__a1Hold'] = null;
      hold.complete();
    }
  };
}

/// Makes a JavaScript app of [name] the way a page does, with exactly the
/// fields of [config]: `firebase_core.initializeApp(config, name)`.
void jsInitializeApp(String name, Map<String, String> config) {
  (globalContext['firebase_core']! as JSObject).callMethod<JSAny?>(
    'initializeApp'.toJS,
    config.jsify(),
    name.toJS,
  );
}
