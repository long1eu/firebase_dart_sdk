// `FallbackStorage` in front of the browser's own storage when that storage throws: what a
// browser throws (a `DOMException`) is a JS object, neither a Dart `Exception` nor a Dart `Error`,
// on dart2js and dart2wasm alike. The sign-in is kept in memory all the same.
//
//   flutter test --platform chrome test/web/fallback_storage_js_error_web_test.dart
//   flutter test --platform chrome --wasm test/web/fallback_storage_js_error_web_test.dart

@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:firebase_auth_dart_platform/src/storage.dart';
import 'package:firebase_auth_providers_dart/firebase_auth_providers_dart.dart'
    show WebAuthStorage;
import 'package:flutter_test/flutter_test.dart';

@JS('eval')
external JSAny? _eval(JSString code);

const String _key = 'fallback_storage_js_error_web_test:session';

String _session(String uid) =>
    '{"version":2,"uid":"$uid","refreshToken":"${'r' * 4096}"}';

/// What the raw storage throws for [body].
Object? _thrownBy(void Function() body) {
  try {
    body();
  } on Object catch (e) {
    return e;
  }
  return null;
}

void main() {
  tearDown(() {
    _eval(
      '''
      (function () {
        if (globalThis.__fallbackTestUndo) {
          globalThis.__fallbackTestUndo();
          delete globalThis.__fallbackTestUndo;
        }
        sessionStorage.clear();
      })()
    '''
          .toJS,
    );
  });

  test(
    'a sessionStorage that is full: the sign-in is kept in memory',
    () async {
      // Fills the sessionStorage of the tab until it refuses a write.
      _eval(
        '''
      (function () {
        var chunk = new Array(1024 * 512 + 1).join('x');
        try { for (var i = 0; i < 100; i++) sessionStorage.setItem('fill' + i, chunk); }
        catch (e) {}
        var small = new Array(1024 + 1).join('y');
        try { for (var j = 0; j < 100000; j++) sessionStorage.setItem('s' + j, small); }
        catch (e) {}
      })()
    '''
            .toJS,
      );
      final Object? thrown = _thrownBy(
        () => WebAuthStorage.session().write(_key, _session('u1')),
      );
      expect(thrown, isNotNull, reason: 'the storage is not full');
      expect(thrown, isNot(isA<Exception>()));
      expect(thrown, isNot(isA<Error>()));

      final FallbackStorage storage = sessionStorageFor(
        web: true,
        customStorage: false,
      )!;
      await storage.write(_key, _session('u1'));
      expect(await storage.read(_key), _session('u1'));
      expect(WebAuthStorage.session().read(_key), isNull);
    },
  );

  test('a sessionStorage that refuses the write and the delete: the sign-in is '
      'kept in memory, and the delete of an older session does not fail '
      'it', () async {
    _eval(
      '''
      (function () {
        const proto = Storage.prototype;
        const setItem = proto.setItem;
        const removeItem = proto.removeItem;
        const refuse = function (original) {
          return function (...args) {
            if (this === sessionStorage && String(args[0]) === '$_key') {
              throw new DOMException('injected by the test', 'SecurityError');
            }
            return original.apply(this, args);
          };
        };
        proto.setItem = refuse(setItem);
        proto.removeItem = refuse(removeItem);
        globalThis.__fallbackTestUndo = function () {
          proto.setItem = setItem;
          proto.removeItem = removeItem;
        };
      })()
    '''
          .toJS,
    );
    expect(
      _thrownBy(() => WebAuthStorage.session().write(_key, null)),
      isNot(anyOf(isNull, isA<Exception>(), isA<Error>())),
    );

    final FallbackStorage storage = sessionStorageFor(
      web: true,
      customStorage: false,
    )!;
    // Nothing was read before: the storage may hold an older session, so its delete is tried.
    await storage.write(_key, _session('u1'));
    expect(await storage.read(_key), _session('u1'));
    // In memory mode the delete is tried again at the next sign-in, and fails again.
    await storage.write(_key, _session('u2'));
    expect(await storage.read(_key), _session('u2'));
  });
}
