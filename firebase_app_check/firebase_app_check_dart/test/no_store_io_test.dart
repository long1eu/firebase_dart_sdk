// "No store, no writes" on the VM (spec 5.12, 5.16): an instance built without a store creates no
// file, directory or link, through a token, a refresh, a failure and close().
@TestOn('vm')
library;

import 'dart:async';
import 'dart:io';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

/// Ends [call] in fake time; returns its value, or null when it threw.
T? _settle<T>(FakeAsync async, Future<T> call) {
  T? value;
  bool done = false;
  unawaited(
    call.then<void>((T v) {
      value = v;
      done = true;
    }, onError: (Object _) => done = true),
  );
  async.flushMicrotasks();
  expect(done, isTrue, reason: 'the call did not end');
  return value;
}

void main() {
  test('no store: no file, directory or link is created', () {
    final List<String> touched = <String>[];
    Never refuse(String kind, String path) {
      touched.add('$kind $path');
      throw UnsupportedError('No $kind is expected here.');
    }

    IOOverrides.runZoned(
      () {
        fakeAsync((FakeAsync async) {
          // An app of its own, so nothing is shared with another instance.
          final FirebaseApp app = FirebaseApp.withOptions(
            fakeOptions(),
            name: uniqueAppName(),
          );
          final FakeClocks clocks = FakeClocks.following(async);
          final ScriptedClient client = ScriptedClient(<ScriptStep>[
            ScriptStep.token(fakeAppCheckToken),
            ScriptStep.token('fake-app-check-token-2'),
            ScriptStep.respond(503),
            ScriptStep.token('fake-app-check-token-limited'),
          ]);
          final FirebaseAppCheck appCheck = FirebaseAppCheck.test(
            app,
            provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
            httpClient: client,
            clock: clocks.wallNow,
            elapsed: clocks.elapsedNow,
            random: fixedRandom(0.5),
          );

          expect(_settle(async, appCheck.getToken())?.token, fakeAppCheckToken);
          // The proactive refresh at 34 min, then a failed forced call.
          async.elapse(const Duration(minutes: 34, seconds: 31));
          expect(client.requests, hasLength(2));
          _settle(async, appCheck.getToken(forceRefresh: true));
          expect(client.requests, hasLength(3));
          expect(
            _settle(async, appCheck.getLimitedUseToken())?.token,
            'fake-app-check-token-limited',
          );

          unawaited(appCheck.close());
          unawaited(app.delete());
          async.flushMicrotasks();
        });
      },
      createFile: (String path) => refuse('file', path),
      createDirectory: (String path) => refuse('directory', path),
      createLink: (String path) => refuse('link', path),
    );

    expect(touched, isEmpty);
  });
}
