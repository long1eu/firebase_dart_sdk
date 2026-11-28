// Persistence (spec 5.16): the lazy load, the 500 ms limit, rejected records, the unconditional
// write, adoption by issue time, store failures, and close(), with a ScriptedStore.
import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:firebase_app_check_dart/src/app_check_token.dart';
import 'package:firebase_app_check_dart/src/token_record.dart';
import 'package:firebase_app_check_dart/src/token_store.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';

import 'support/fakes.dart';
import 'support/rig.dart';

const String _tokenA = 'fake-app-check-token-a';
const String _tokenB = 'fake-app-check-token-b';
const String _stored = 'fake-stored-token';
const Duration _hour = Duration(hours: 1);

/// The outcome of a future, readable synchronously once fake time has run it.
final class _Call<T> {
  _Call(Future<T> future) {
    future.then<void>(
      (T value) {
        _value = value;
        done = true;
      },
      onError: (Object error) {
        this.error = error;
        done = true;
      },
    );
  }

  bool done = false;
  T? _value;
  Object? error;

  T get value {
    if (!done || error != null) {
      throw StateError('Not a value: done $done, error $error');
    }
    return _value as T;
  }
}

_Call<T> _run<T>(FakeAsync async, Future<T> future) {
  final _Call<T> call = _Call<T>(future);
  async.flushMicrotasks();
  return call;
}

/// The stored form of [token] issued at [issued] (wall clock) with lifetime [ttl].
String _record(String token, DateTime issued, [Duration ttl = _hour]) =>
    encodeRecord(
      SessionToken(
        token: token,
        issuedWall: issued,
        issuedMono: Duration.zero,
        ttl: ttl,
      ),
    );

/// The token text of the stored value [value].
String? _tokenOf(String? value) => value == null
    ? null
    : (jsonDecode(value) as Map<String, Object?>)['token'] as String?;

/// A debug rig with a ScriptedStore holding [stored] under the app's key, if given.
AppCheckRig _rig(
  FakeAsync async, {
  String? stored,
  List<ScriptStep> script = const <ScriptStep>[],
  bool autoRefresh = false,
}) {
  final AppCheckRig rig = AppCheckRig.debug(
    fakeTime: async,
    autoRefresh: autoRefresh,
    script: script,
  );
  if (stored != null) {
    // The constructor read nothing, so the value is in place before the first load.
    rig.scriptedStore.values[recordKey(rig.app)] = stored;
  }
  return rig;
}

String _key(AppCheckRig rig) => recordKey(rig.app);

String _storeFailedLine(String app, String operation) =>
    'App Check token store failed for app $app ($operation); continuing in '
    'memory.';

String _ignoredLine(String app, String reason) =>
    'Stored App Check token for app $app ignored: $reason.';

/// Collects the token strings of the instance's stream and of the seam's stream.
(List<String>, List<String>) _listen(AppCheckRig rig) {
  final List<String> events = <String>[];
  final List<String> seamEvents = <String>[];
  rig.appCheck.onTokenChanged.listen(
    (AppCheckToken token) => events.add(token.token),
  );
  rig.appCheck.tokenProvider.onTokenChanged.listen(
    (AppCheckTokenResult result) => seamEvents.add(result.token),
  );
  return (events, seamEvents);
}

void main() {
  test('the constructor reads nothing', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = _rig(
        async,
        stored: _record(_stored, fakeWallStart),
        autoRefresh: true,
      );

      async.elapse(const Duration(minutes: 10));

      expect(rig.scriptedStore.calls, isEmpty);
      expect(rig.scriptedStore.hasChangeListener, isFalse);
      rig.tearDownInFake(async);
    });
  });

  test('the first call loads, and a usable record needs no request', () {
    fakeAsync((FakeAsync async) {
      final DateTime issued = fakeWallStart.subtract(
        const Duration(minutes: 10),
      );
      final AppCheckRig rig = _rig(async, stored: _record(_stored, issued));

      final AppCheckToken token = _run(async, rig.appCheck.getToken()).value;

      expect(token.token, _stored);
      expect(token.expireTime, issued.add(_hour));
      expect(rig.client.requests, isEmpty);
      expect(rig.scriptedStore.callsOf(StoreOp.read), hasLength(1));
      expect(rig.scriptedStore.callsOf(StoreOp.read).single.key, _key(rig));
      expect(rig.scriptedStore.hasChangeListener, isTrue);
      rig.tearDownInFake(async);
    });
  });

  test('two calls during the load make no request', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = _rig(
        async,
        stored: _record(_stored, fakeWallStart),
      );
      final Completer<void> read = rig.scriptedStore.hold(StoreOp.read);

      final _Call<AppCheckToken> one = _run(async, rig.appCheck.getToken());
      final _Call<AppCheckTokenResult> two = _run(
        async,
        rig.appCheck.tokenProvider.getToken(forceRefresh: false),
      );
      expect(one.done, isFalse);
      expect(two.done, isFalse);

      read.complete();
      async.flushMicrotasks();

      expect(one.value.token, _stored);
      expect(two.value.token, _stored);
      expect(rig.client.requests, isEmpty);
      expect(rig.scriptedStore.callsOf(StoreOp.read), hasLength(1));
      rig.tearDownInFake(async);
    });
  });

  test('an unexpired but unusable record is not announced', () {
    fakeAsync((FakeAsync async) {
      final PendingStep exchange = PendingStep();
      final AppCheckRig rig = _rig(
        async,
        stored: _record(
          _stored,
          fakeWallStart.subtract(const Duration(minutes: 57)),
        ),
        script: <ScriptStep>[exchange],
        autoRefresh: true,
      );
      final (List<String> events, List<String> seamEvents) = _listen(rig);

      final _Call<AppCheckTokenResult> call = _run(
        async,
        rig.appCheck.tokenProvider.getToken(forceRefresh: false),
      );
      // The refresher took the unannounced record at once: it read the store before its refresh
      // and joined the exchange in flight instead of starting another.
      async.elapse(Duration.zero);
      expect(rig.scriptedStore.callsOf(StoreOp.read), hasLength(2));
      expect(rig.client.requests, hasLength(1));
      expect(call.done, isFalse);

      exchange.completer.complete(
        ScriptedClient.responseFor(
          exchange.request!,
          200,
          body: jsonEncode(<String, String>{'token': _tokenA, 'ttl': '3600s'}),
        ),
      );
      async.flushMicrotasks();

      expect(call.value.token, _tokenA);
      expect(call.value.error, isNull);
      expect(events, <String>[_tokenA]);
      expect(seamEvents, <String>[_tokenA]);
      expect(rig.client.requests, hasLength(1));
      rig.tearDownInFake(async);
    });
  });

  group('a load slower than 500 ms', () {
    test('the call exchanges, and an earlier record is not adopted', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = _rig(
          async,
          stored: _record(
            _stored,
            fakeWallStart.subtract(const Duration(minutes: 10)),
          ),
          script: <ScriptStep>[ScriptStep.token(_tokenA)],
        );
        rig.scriptedStore.delays[StoreOp.read] = const Duration(
          milliseconds: 800,
        );
        // The instance's own write would land before the slow read: hold it.
        rig.scriptedStore.hold(StoreOp.write);
        final (List<String> events, _) = _listen(rig);

        final _Call<AppCheckToken> call = _Call<AppCheckToken>(
          rig.appCheck.getToken(),
        );
        async.elapse(const Duration(milliseconds: 499));
        expect(call.done, isFalse);
        async.elapse(const Duration(milliseconds: 1));
        expect(call.value.token, _tokenA);
        expect(rig.client.requests, hasLength(1));

        async.elapse(const Duration(milliseconds: 300));
        expect(rig.scriptedStore.callsOf(StoreOp.read), hasLength(1));
        expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
        expect(events, <String>[_tokenA]);
        rig.tearDownInFake(async);
      });
    });

    test('the call exchanges, and a record issued later is adopted', () {
      fakeAsync((FakeAsync async) {
        // Issued 600 ms after the start: after the exchange's token (500 ms), and in the past
        // when the slow read ends (800 ms).
        final AppCheckRig rig = _rig(
          async,
          stored: _record(
            _stored,
            fakeWallStart.add(const Duration(milliseconds: 600)),
          ),
          script: <ScriptStep>[ScriptStep.token(_tokenA)],
        );
        rig.scriptedStore.delays[StoreOp.read] = const Duration(
          milliseconds: 800,
        );
        // The instance's own write would land before the slow read: hold it.
        rig.scriptedStore.hold(StoreOp.write);
        final (List<String> events, List<String> seamEvents) = _listen(rig);

        final _Call<AppCheckToken> call = _Call<AppCheckToken>(
          rig.appCheck.getToken(),
        );
        async.elapse(const Duration(milliseconds: 500));
        expect(call.value.token, _tokenA);

        async.elapse(const Duration(milliseconds: 300));
        expect(_run(async, rig.appCheck.getToken()).value.token, _stored);
        expect(rig.client.requests, hasLength(1));
        expect(events, <String>[_tokenA, _stored]);
        expect(seamEvents, <String>[_tokenA, _stored]);
        rig.tearDownInFake(async);
      });
    });
  });

  group('rejected records', () {
    test('a rejected value is removed', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = _rig(
          async,
          stored: 'fake value that is not JSON',
          script: <ScriptStep>[ScriptStep.token(_tokenA)],
        );
        final String name = rig.app.name;
        // The instance's own write would replace the value anyway: hold it to see the removal.
        rig.scriptedStore.hold(StoreOp.write);

        expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);

        expect(rig.scriptedStore.callsOf(StoreOp.update), hasLength(1));
        expect(rig.scriptedStore.values.containsKey(_key(rig)), isFalse);
        expect(rig.logger.at(AppCheckLogLevel.info), <String>[
          _ignoredLine(name, 'not JSON'),
        ]);
        rig.tearDownInFake(async);
      });
    });

    test('a rejected value is not removed when it changed meanwhile', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = _rig(
          async,
          stored: 'fake value that is not JSON',
          script: <ScriptStep>[ScriptStep.token(_tokenA)],
        );
        rig.scriptedStore.hold(StoreOp.write);
        final Completer<void> update = rig.scriptedStore.hold(StoreOp.update);

        expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
        expect(rig.scriptedStore.callsOf(StoreOp.update), hasLength(1));

        // Another writer stores a record before the removal runs.
        final String other = _record('fake-other-writer-token', fakeWallStart);
        rig.scriptedStore.values[_key(rig)] = other;
        update.complete();
        async.flushMicrotasks();

        expect(rig.scriptedStore.values[_key(rig)], other);
        rig.tearDownInFake(async);
      });
    });

    test('an expired record is removed and not logged', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = _rig(
          async,
          stored: _record(
            _stored,
            fakeWallStart.subtract(const Duration(hours: 2)),
          ),
          script: <ScriptStep>[ScriptStep.token(_tokenA)],
        );
        rig.scriptedStore.hold(StoreOp.write);

        expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);

        expect(rig.scriptedStore.values.containsKey(_key(rig)), isFalse);
        expect(rig.logger.at(AppCheckLogLevel.info), isEmpty);
        expect(rig.logger.text, isNot(contains('expired')));
        rig.tearDownInFake(async);
      });
    });

    test(
      'a record whose v is 1.0 is ignored',
      () {
        fakeAsync((FakeAsync async) {
          final String value = _record(
            _stored,
            fakeWallStart,
          ).replaceFirst('"v":1', '"v":1.0');
          expect(value, contains('"v":1.0'));
          final AppCheckRig rig = _rig(
            async,
            stored: value,
            script: <ScriptStep>[ScriptStep.token(_tokenA)],
          );

          expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
          expect(rig.logger.at(AppCheckLogLevel.info), <String>[
            _ignoredLine(rig.app.name, 'unknown version'),
          ]);
          rig.tearDownInFake(async);
        });
      },
      skip: identical(1, 1.0)
          ? 'dart2js and dart2wasm cannot tell 1.0 from 1'
          : false,
    );
  });

  test('the write is unconditional', () {
    fakeAsync((FakeAsync async) {
      final PendingStep exchange = PendingStep();
      final AppCheckRig rig = _rig(async, script: <ScriptStep>[exchange]);
      final _Call<AppCheckToken> call = _run(async, rig.appCheck.getToken());

      // While the exchange runs, another writer stores a later record with a far expiry.
      rig.scriptedStore.values[_key(rig)] = _record(
        'fake-other-writer-token',
        fakeWallStart,
        const Duration(days: 7),
      );
      final Completer<void> write = rig.scriptedStore.hold(StoreOp.write);
      exchange.completer.complete(
        ScriptedClient.responseFor(
          exchange.request!,
          200,
          body: jsonEncode(<String, String>{'token': _tokenA, 'ttl': '3600s'}),
        ),
      );
      async.flushMicrotasks();

      expect(
        call.value.token,
        _tokenA,
        reason: 'no caller waits for the write',
      );
      expect(rig.scriptedStore.callsOf(StoreOp.write), hasLength(1));

      write.complete();
      async.flushMicrotasks();
      expect(_tokenOf(rig.scriptedStore.values[_key(rig)]), _tokenA);
      expect(rig.scriptedStore.callsOf(StoreOp.update), isEmpty);
      rig.tearDownInFake(async);
    });
  });

  test('a forced refresh replaces a record that expires later', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = _rig(
        async,
        stored: _record(
          _stored,
          fakeWallStart.subtract(const Duration(minutes: 1)),
          const Duration(days: 7),
        ),
        script: <ScriptStep>[ScriptStep.token(_tokenA)],
      );
      expect(_run(async, rig.appCheck.getToken()).value.token, _stored);

      // The stored token keeps its issue time: a minute old, past the forced floor.
      final AppCheckToken forced = _run(
        async,
        rig.appCheck.getToken(forceRefresh: true),
      ).value;

      expect(forced.token, _tokenA);
      expect(forced.expireTime, fakeWallStart.add(_hour));
      expect(_tokenOf(rig.scriptedStore.values[_key(rig)]), _tokenA);
      expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
      expect(rig.client.requests, hasLength(1));
      rig.tearDownInFake(async);
    });
  });

  test(
    'a planted record with a far expiry is overwritten and does not return',
    () {
      fakeAsync((FakeAsync async) {
        const String planted = 'fake-planted-token';
        final AppCheckRig rig = _rig(
          async,
          script: <ScriptStep>[
            ScriptStep.token(_tokenA),
            ScriptStep.token(_tokenB),
          ],
        );
        expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);

        async.elapse(const Duration(seconds: 10));
        final String plantedValue = _record(
          planted,
          rig.clocks.wallNow(),
          const Duration(days: 7),
        );
        rig.scriptedStore
          ..values[_key(rig)] = plantedValue
          ..emitChange(_key(rig));
        async.flushMicrotasks();
        expect(_run(async, rig.appCheck.getToken()).value.token, planted);

        async.elapse(const Duration(seconds: 31));
        expect(
          _run(async, rig.appCheck.getToken(forceRefresh: true)).value.token,
          _tokenB,
        );
        expect(_tokenOf(rig.scriptedStore.values[_key(rig)]), _tokenB);

        rig.scriptedStore
          ..values[_key(rig)] = plantedValue
          ..emitChange(_key(rig));
        async.flushMicrotasks();
        expect(_run(async, rig.appCheck.getToken()).value.token, _tokenB);
        expect(rig.client.requests, hasLength(2));
        rig.tearDownInFake(async);
      });
    },
  );

  test('adoption on a change event only when issued later', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = _rig(
        async,
        script: <ScriptStep>[ScriptStep.token(_tokenA)],
      );
      final (List<String> events, _) = _listen(rig);
      expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
      async.elapse(const Duration(minutes: 1));

      void change(String token, DateTime issued) {
        rig.scriptedStore
          ..values[_key(rig)] = _record(token, issued)
          ..emitChange(_key(rig));
        async.flushMicrotasks();
      }

      change(
        'fake-earlier-token',
        fakeWallStart.subtract(const Duration(minutes: 1)),
      );
      expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
      change('fake-same-time-token', fakeWallStart);
      expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
      // A change of another key is not this app's record.
      rig.scriptedStore
        ..values['app_check/another-app/token'] = _record(
          'fake-other-key-token',
          rig.clocks.wallNow(),
        )
        ..emitChange('app_check/another-app/token');
      async.flushMicrotasks();
      expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);

      change(
        'fake-later-token',
        fakeWallStart.add(const Duration(seconds: 30)),
      );
      expect(
        _run(async, rig.appCheck.getToken()).value.token,
        'fake-later-token',
      );
      expect(events, <String>[_tokenA, 'fake-later-token']);
      expect(rig.client.requests, hasLength(1));
      rig.tearDownInFake(async);
    });
  });

  test('an adopted record is announced only when it is usable', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = _rig(
        async,
        script: <ScriptStep>[
          ScriptStep.token(_tokenA),
          ScriptStep.token(_tokenB),
        ],
      );
      final (List<String> events, List<String> seamEvents) = _listen(rig);
      expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);

      // Issued later than A, but 40 s into a 60 s life: unexpired, not usable.
      async.elapse(const Duration(minutes: 10));
      rig.scriptedStore
        ..values[_key(rig)] = _record(
          'fake-short-lived-token',
          rig.clocks.wallNow().subtract(const Duration(seconds: 40)),
          const Duration(seconds: 60),
        )
        ..emitChange(_key(rig));
      async.flushMicrotasks();
      expect(events, <String>[_tokenA]);
      expect(seamEvents, <String>[_tokenA]);

      // It was adopted (A is usable, yet this call exchanges) and is replaced at once.
      expect(_run(async, rig.appCheck.getToken()).value.token, _tokenB);
      expect(rig.client.requests, hasLength(2));
      async.flushMicrotasks();
      expect(events, <String>[_tokenA, _tokenB]);
      expect(seamEvents, <String>[_tokenA, _tokenB]);
      rig.tearDownInFake(async);
    });
  });

  test('adoption before a refresh saves the exchange', () {
    fakeAsync((FakeAsync async) {
      const String other = 'fake-other-instance-token';
      final AppCheckRig rig = _rig(
        async,
        script: <ScriptStep>[ScriptStep.token(_tokenA)],
        autoRefresh: true,
      );
      expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);

      // Another instance on the store refreshed at 20 min; no change event (a memory store).
      async.elapse(const Duration(minutes: 20));
      rig.scriptedStore.values[_key(rig)] = _record(
        other,
        rig.clocks.wallNow(),
      );
      // A's refresh is due at 34 min (35 min less a lead of 1 min).
      async.elapse(const Duration(minutes: 14));

      expect(rig.client.requests, hasLength(1));
      expect(rig.client.unscripted, isEmpty);
      expect(_run(async, rig.appCheck.getToken()).value.token, other);
      rig.tearDownInFake(async);
    });
  });

  group('a failing store', () {
    for (final (String kind, Object failure) in <(String, Object)>[
      ('an Exception', Exception('fake store failure')),
      ('an Error', StateError('fake store failure')),
    ]) {
      test('$kind on read: logged once, tokens from memory', () {
        fakeAsync((FakeAsync async) {
          final AppCheckRig rig = _rig(
            async,
            stored: _record(_stored, fakeWallStart),
            script: <ScriptStep>[ScriptStep.token(_tokenA)],
          );
          rig.scriptedStore.failures[StoreOp.read] = failure;

          expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
          // The adoption read fails too.
          rig.scriptedStore.emitChange(_key(rig));
          async.flushMicrotasks();
          expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);

          expect(rig.client.requests, hasLength(1));
          expect(rig.scriptedStore.callsOf(StoreOp.read), hasLength(2));
          expect(rig.logger.at(AppCheckLogLevel.warning), <String>[
            'App Check debug provider in use for app ${rig.app.name}. A debug '
                'token is a secret: do not ship it in a distributed build.',
            _storeFailedLine(rig.app.name, 'read'),
          ]);
          rig.tearDownInFake(async);
        });
      });

      test('$kind on write: logged once, tokens from memory', () {
        fakeAsync((FakeAsync async) {
          final AppCheckRig rig = _rig(
            async,
            script: <ScriptStep>[
              ScriptStep.token(_tokenA),
              ScriptStep.token(_tokenB),
            ],
          );
          rig.scriptedStore.failures[StoreOp.write] = failure;

          expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
          async.elapse(const Duration(seconds: 31));
          expect(
            _run(async, rig.appCheck.getToken(forceRefresh: true)).value.token,
            _tokenB,
          );
          expect(_run(async, rig.appCheck.getToken()).value.token, _tokenB);

          expect(rig.scriptedStore.callsOf(StoreOp.write), hasLength(2));
          expect(
            rig.logger
                .at(AppCheckLogLevel.warning)
                .where((String line) => line.contains('store failed')),
            <String>[_storeFailedLine(rig.app.name, 'write')],
          );
          rig.tearDownInFake(async);
        });
      });

      test('$kind on update: logged once, tokens from memory', () {
        fakeAsync((FakeAsync async) {
          final AppCheckRig rig = _rig(
            async,
            stored: 'fake value that is not JSON',
            script: <ScriptStep>[ScriptStep.token(_tokenA)],
          );
          rig.scriptedStore.failures[StoreOp.update] = failure;

          expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
          expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);

          expect(rig.client.requests, hasLength(1));
          expect(
            rig.logger
                .at(AppCheckLogLevel.warning)
                .where((String line) => line.contains('store failed')),
            <String>[_storeFailedLine(rig.app.name, 'remove')],
          );
          rig.tearDownInFake(async);
        });
      });
    }
  });

  test('L6 "remove" is logged once when a second removal fails too', () {
    fakeAsync((FakeAsync async) {
      // One instance removes at most once, at its first load; the TokenStore is driven directly
      // to fail a second removal and see that the line is still written once.
      const String key = 'app_check/fake-key/token';
      final ScriptedStore store = ScriptedStore()
        ..failures[StoreOp.update] = Exception('fake store failure');
      final RecordingLogger logger = RecordingLogger();
      final TokenStore tokens = TokenStore(
        store: store,
        key: key,
        clocks: FakeClocks.following(async).clocks,
        logger: logger.log,
        appName: 'fake-app',
      );

      for (final String refused in <String>[
        'fake value that is not JSON',
        '{"v":2}',
      ]) {
        store.values[key] = refused;
        expect(_run(async, tokens.load()).value, isNull);
      }

      expect(store.callsOf(StoreOp.update), hasLength(2));
      expect(
        logger.messages.where((String line) => line.contains('store failed')),
        <String>[_storeFailedLine('fake-app', 'remove')],
      );
    });
  });

  group('a token issued inside a millisecond expires like its record', () {
    // The wall clock reads 200 µs into a millisecond. The issue time is cut to whole
    // milliseconds, as the record keeps it, so the token and its record agree: the expiry has no
    // sub-millisecond part. Only the expiry shows the cut: a record is stored in whole
    // milliseconds and adoption needs a strictly later issue time, so an adoption check gives the
    // same answer with or without it.
    final DateTime inside = fakeWallStart.add(
      const Duration(microseconds: 200),
    );
    // The test reads the platform itself: a DateTime that drops the microseconds (dart2js)
    // cannot hold a clock inside a millisecond.
    final Object skip = inside.microsecond == 0
        ? 'this platform keeps no microseconds in a DateTime'
        : false;

    test('with a debug provider', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = AppCheckRig.debug(
          clocks: FakeClocks.following(async, wall: inside),
          autoRefresh: false,
          script: <ScriptStep>[ScriptStep.token(_tokenA)],
        );
        final AppCheckToken token = _run(async, rig.appCheck.getToken()).value;
        expect(token.expireTime, fakeWallStart.add(_hour));
        expect(token.expireTime.microsecond, 0);
        // The token's expiry is the one its record gives.
        final String record = rig.scriptedStore.values[_key(rig)]!;
        final Map<String, Object?> fields =
            jsonDecode(record) as Map<String, Object?>;
        expect(
          DateTime.fromMillisecondsSinceEpoch(
            (fields['issuedAt']! as int) + (fields['ttl']! as int),
            isUtc: true,
          ),
          token.expireTime,
        );
        rig.tearDownInFake(async);
      });
    }, skip: skip);

    test('with a custom provider', () {
      fakeAsync((FakeAsync async) {
        late final AppCheckRig rig;
        rig = AppCheckRig.custom(
          clocks: FakeClocks.following(async, wall: inside),
          autoRefresh: false,
          useStore: false,
          getToken: ({required bool limitedUse, required bool forceRefresh}) =>
              Future<AppCheckToken>.value(
                AppCheckToken(
                  token: _tokenA,
                  expireTime: fakeWallStart.add(
                    _hour + const Duration(microseconds: 700),
                  ),
                ),
              ),
        );

        final AppCheckToken token = _run(async, rig.appCheck.getToken()).value;
        expect(token.expireTime, fakeWallStart.add(_hour));
        rig.tearDownInFake(async);
      });
    }, skip: skip);
  });

  test('no store, no writes', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = _rig(async);
      final ScriptedClient client = ScriptedClient(<ScriptStep>[
        ScriptStep.token(_tokenB),
      ]);
      // A second instance of the same app, without a store.
      final FirebaseAppCheck second = FirebaseAppCheck(
        rig.app,
        provider: DebugAppCheckProvider(debugToken: fakeDebugToken),
        install: false,
        autoRefresh: false,
        httpClient: client,
        clock: rig.clocks.wallNow,
        elapsed: rig.clocks.elapsedNow,
      );

      expect(_run(async, second.getToken()).value.token, _tokenB);
      async.elapse(const Duration(minutes: 40));

      expect(rig.scriptedStore.calls, isEmpty);
      unawaited(second.close());
      rig.tearDownInFake(async);
    });
  });

  test('close() leaves the store open and the record in place', () {
    fakeAsync((FakeAsync async) {
      final AppCheckRig rig = _rig(
        async,
        script: <ScriptStep>[ScriptStep.token(_tokenA)],
      );
      expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
      expect(rig.scriptedStore.hasChangeListener, isTrue);

      unawaited(rig.appCheck.close());
      async.flushMicrotasks();

      expect(rig.scriptedStore.isClosed, isFalse);
      expect(rig.scriptedStore.callsOf(StoreOp.close), isEmpty);
      expect(_tokenOf(rig.scriptedStore.values[_key(rig)]), _tokenA);
      expect(rig.scriptedStore.hasChangeListener, isFalse);
      rig.tearDownInFake(async);
    });
  });

  group('close() leaves no timer', () {
    test('close() cancels the 500 ms adoption timer', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = _rig(
          async,
          script: <ScriptStep>[ScriptStep.token(_tokenA)],
        );
        expect(_run(async, rig.appCheck.getToken()).value.token, _tokenA);
        expect(async.pendingTimers, isEmpty);

        rig.scriptedStore.hold(StoreOp.read);
        rig.scriptedStore.emitChange(_key(rig));
        async.flushMicrotasks();
        expect(async.pendingTimers, hasLength(1), reason: 'the adoption read');

        unawaited(rig.appCheck.close());
        async.flushMicrotasks();

        expect(async.pendingTimers, isEmpty);
        rig.tearDownInFake(async);
      });
    });

    test('close() cancels the 500 ms timer of the first load', () {
      fakeAsync((FakeAsync async) {
        final AppCheckRig rig = _rig(async);
        rig.scriptedStore.hold(StoreOp.read);
        final _Call<AppCheckToken> call = _run(async, rig.appCheck.getToken());
        expect(async.pendingTimers, hasLength(1), reason: 'the first load');

        unawaited(rig.appCheck.close());
        async.flushMicrotasks();

        expect(async.pendingTimers, isEmpty);
        expect(
          call.error,
          isA<FirebaseAppCheckException>().having(
            (FirebaseAppCheckException e) => e.code,
            'code',
            'app-check-closed',
          ),
        );
        expect(rig.client.requests, isEmpty);
        rig.tearDownInFake(async);
      });
    });
  });
}
