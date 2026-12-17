// The browser side of the Chrome tests: JavaScript apps made the way a page
// makes them.

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

/// Whether firebase_core_web has loaded the JavaScript SDK.
bool get hasJsSdk => globalContext['firebase_core'] != null;

/// Makes a JavaScript app of [name] with exactly the fields of [config]:
/// `firebase_core.initializeApp(config, name)`.
void jsInitializeApp(String name, Map<String, String> config) {
  (globalContext['firebase_core']! as JSObject).callMethod<JSAny?>(
    'initializeApp'.toJS,
    config.jsify(),
    name.toJS,
  );
}
