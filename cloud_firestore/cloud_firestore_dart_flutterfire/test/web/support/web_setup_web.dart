// The browser side of the Chrome tests: firebase_core_web (which loads the JS SDK of its pinned version from
// gstatic, as in an app), the official firebase_auth_web or the pure-Dart Auth of this repository, a stub of
// fetch() for the Identity Toolkit and Secure Token requests of the JS SDK, and a JS component whose delete can be
// held or rejected (the platform phase of a delete).

import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:firebase_auth_dart_platform/firebase_auth_dart_platform.dart';
import 'package:firebase_auth_web/firebase_auth_web.dart';
import 'package:firebase_core_web/firebase_core_web.dart';
import 'package:flutter_web_plugins/flutter_web_plugins.dart';
import 'package:http/http.dart' as http;

import '../../support/harness.dart' show countingStorageFor;

@JS('eval')
external JSAny? _eval(JSString code);

/// The requests of the JS SDK that the stub of fetch() did not answer, as JSON: `[]` when there were none.
String externalRequests() =>
    (_eval('JSON.stringify(window.__unhandled || [])'.toJS)! as JSString)
        .toDart;

Future<void> setUpWebAuth({
  required bool official,
  required http.Client client,
}) async {
  FirebaseCoreWeb.registerWith(webPluginRegistrar);
  if (official) {
    FirebaseAuthWeb.registerWith(webPluginRegistrar);
    _eval(_fetchStub.toJS);
  } else {
    FirebaseAuthDart.use(
      httpClient: client,
      useDartCore: false,
      storageFor: countingStorageFor,
    );
  }
}

/// Registers the JS component whose delete can be held; call it after the JS SDK is loaded (after the first
/// `Firebase.initializeApp`). Apps made afterwards get it.
void registerHoldComponent() {
  _eval(
    r'''
(() => {
  if (window.__holdRegistered) return;
  window.__holdRegistered = true;
  window.__hold = null; window.__holdReject = false;
  window.firebase_core._registerComponent({
    name: 'f3-hold',
    instanceFactory: () => ({_delete: async () => {
      const reject = window.__holdReject;
      if (window.__hold) await window.__hold;
      if (reject) throw new Error('f3 hold: rejected');
    }}),
    type: 'PRIVATE', multipleInstances: false, serviceProps: {},
    instantiationMode: 'EAGER', onInstanceCreated: null,
  });
})()'''
        .toJS,
  );
}

/// Holds the JS deleteApp of the apps made after [registerHoldComponent] until the result is called; with
/// [reject] the delete then fails.
void Function() holdJsDelete({bool reject = false}) {
  final Completer<void> hold = Completer<void>();
  globalContext['__hold'] = hold.future.toJS;
  globalContext['__holdReject'] = reject.toJS;
  return () {
    if (!hold.isCompleted) {
      globalContext['__hold'] = null;
      globalContext['__holdReject'] = false.toJS;
      hold.complete();
    }
  };
}

const String _fetchStub = r'''
(() => {
  window.__unhandled = [];
  const realFetch = window.fetch.bind(window);
  let serial = 0;
  const b64 = o => btoa(JSON.stringify(o)).replace(/=/g, '').replace(/\+/g, '-').replace(/\//g, '_');
  const tok = (uid, email) => {
    const n = Math.floor(Date.now() / 1000);
    return b64({alg: 'none', typ: 'JWT'}) + '.' + b64({sub: uid, user_id: uid, email: email, iat: n,
      auth_time: n, exp: n + 3600, iss: 'x', aud: 'x', serial: ++serial,
      firebase: {sign_in_provider: 'password', identities: {}}}) + '.sig';
  };
  const res = o => new Response(JSON.stringify(o), {status: 200, headers: {'content-type': 'application/json'}});
  window.fetch = async (input, init) => {
    const url = typeof input === 'string' ? input : (input.url || String(input));
    if (url.includes('identitytoolkit') || url.includes('securetoken')) {
      const body = init && init.body ? init.body : (input.text ? await input.text() : '');
      if (url.includes('accounts:signUp') || url.includes('signInWithPassword')) {
        const e = JSON.parse(body).email; const uid = 'uid-of-' + e;
        return res({localId: uid, email: e, idToken: tok(uid, e), refreshToken: 'refresh:' + uid, expiresIn: '3600'});
      }
      if (url.includes('accounts:lookup')) {
        const c = JSON.parse(atob(JSON.parse(body).idToken.split('.')[1].replace(/-/g, '+').replace(/_/g, '/')));
        return res({users: [{localId: c.sub, email: c.email, passwordHash: 'x',
          providerUserInfo: [{providerId: 'password', rawId: c.email, email: c.email}],
          createdAt: '1700000000000', lastLoginAt: '1700000001000'}]});
      }
      if (url.includes('/v1/token')) {
        const uid = new URLSearchParams(body).get('refresh_token').split(':')[1];
        const t = tok(uid, uid.replace('uid-of-', ''));
        return res({id_token: t, access_token: t, refresh_token: 'refresh:' + uid, expires_in: '3600',
          user_id: uid, project_id: 'x', token_type: 'Bearer'});
      }
      window.__unhandled.push(url);
      throw new TypeError('f3 fetch stub: no answer for ' + url);
    }
    return realFetch(input, init);
  };
})()''';

/// Makes a JavaScript app of [name] the way a page does, with exactly the fields of [config]:
/// `firebase_core.initializeApp(config, name)`. The JS SDK must be loaded.
void jsInitializeApp(String name, Map<String, String> config) {
  (globalContext['firebase_core']! as JSObject).callMethod<JSAny?>(
    'initializeApp'.toJS,
    config.jsify(),
    name.toJS,
  );
}
