// On the web with firebase_core_web the Dart object of an app is new at each
// lookup, but the JavaScript app behind it is one object for as long as the
// app lives: deleteApp() removes it at once, and initializeApp() with the same
// name makes another. The same code as in cloud_firestore_dart_flutterfire,
// which this package cannot depend on.

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

/// The JavaScript app, wrapped so that the common code holds a Dart object.
final class _JsApp {
  _JsApp(this.app);

  final JSObject app;
}

/// The JavaScript app of [name] (`firebase_core.getApp(name)` of the JS SDK
/// that firebase_core_web loads), or null when there is none, the SDK is not
/// loaded, or the call throws.
Object? jsAppOf(String name) {
  try {
    final JSAny? core = globalContext['firebase_core'];
    if (core == null || !core.typeofEquals('object')) {
      return null;
    }
    final JSAny? app = (core as JSObject).callMethod<JSAny?>(
      'getApp'.toJS,
      name.toJS,
    );
    if (app == null || !app.typeofEquals('object')) {
      return null;
    }
    return _JsApp(app as JSObject);
  } on Object {
    return null;
  }
}

/// Whether two answers of [jsAppOf] are the same JavaScript app (`===`). False
/// for anything else, and when the comparison throws.
bool sameJsApp(Object a, Object b) {
  try {
    return a is _JsApp && b is _JsApp && a.app.strictEquals(b.app).toDart;
  } on Object {
    return false;
  }
}

/// Whether an answer of [jsAppOf] has this name, API key and app id (`name`,
/// `options.apiKey` and `options.appId` of the JavaScript app). An API key or
/// app id the JavaScript options do not have is the empty string, as
/// firebase_core_web reads it. False for anything else, and when a read
/// throws.
bool jsAppIs(Object app, String name, String apiKey, String appId) {
  try {
    if (app is! _JsApp) {
      return false;
    }
    final JSAny? options = app.app['options'];
    if (options == null || !options.typeofEquals('object')) {
      return false;
    }
    return _isString(app.app['name'], name) &&
        _isOption((options as JSObject)['apiKey'], apiKey) &&
        _isOption(options['appId'], appId);
  } on Object {
    return false;
  }
}

bool _isOption(JSAny? value, String expected) =>
    value == null ? expected.isEmpty : _isString(value, expected);

bool _isString(JSAny? value, String expected) =>
    value != null &&
    value.typeofEquals('string') &&
    (value as JSString).toDart == expected;
