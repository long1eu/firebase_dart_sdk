/// The interleaving sweep of the cache: every kind of identity change, announced or not, at
/// every point of a query that is in flight, on every store.
///
/// One invariant is checked after each case: no entry exists, and nothing is returned from the
/// cache, whose data was fetched with another identity's credentials. The service answers with
/// the owner of the Auth token of each request, so the data says whose credentials fetched it.
library;

import 'dart:async';

import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:test/test.dart';

import 'support/cache_harness.dart';

/// A change of identity in one or two steps. `null` is nobody; `'='` replaces the provider by
/// another one with the same user.
typedef _Kind = ({String name, String? start, List<String?> steps});

const List<_Kind> _kinds = <_Kind>[
  (name: 'no change', start: 'A', steps: <String?>[]),
  (name: 'A to B', start: 'A', steps: <String?>['B']),
  (name: 'A to none', start: 'A', steps: <String?>[null]),
  (name: 'A to none to A', start: 'A', steps: <String?>[null, 'A']),
  (name: 'A to B to A', start: 'A', steps: <String?>['B', 'A']),
  (name: 'none to A', start: null, steps: <String?>['A']),
  (name: 'none to A to none', start: null, steps: <String?>['A', null]),
  (name: 'replaced provider, same user', start: 'A', steps: <String?>['=']),
  (
    name: 'replaced provider and back to a new one',
    start: 'A',
    steps: <String?>['=', '='],
  ),
];

/// The points of a query at which a step is applied.
const List<String> _points = <String>[
  'before the provider answers',
  'after the provider answered, before the client goes on',
  'as the request is sent',
  'while the request is in flight',
  'before the provider answers the retry',
  'after the provider answered the retry, before the client goes on',
  'while the second request is in flight',
];

/// Runs the sweep on the stores of [newHarness], named [storeName] in the test names.
void isolationSweep(String storeName, StoreHarness Function() newHarness) {
  group('interleaving sweep on $storeName:', () {
    int cases = 0;
    int stored = 0;

    for (final _Kind kind in _kinds) {
      for (final bool announce in <bool>[true, false]) {
        for (final bool opaque in <bool>[false, true]) {
          // A token that names nobody, from a provider that changes its user without a word,
          // cannot be told apart by anyone: the open case the runner documents.
          if (opaque && !announce) {
            continue;
          }
          test('${kind.name}, ${announce ? 'announced' : 'not announced'}, '
              '${opaque ? 'tokens that name nobody' : 'ID tokens'}', () async {
            // A request of nobody carries no Auth token and is never sent twice.
            final List<bool> retries = kind.start == null
                ? <bool>[false]
                : <bool>[false, true];
            for (final bool retry in retries) {
              final int points = retry ? 7 : 4;
              final List<List<int>> placements = <List<int>>[
                if (kind.steps.isEmpty) <int>[],
                if (kind.steps.length == 1)
                  for (int i = 0; i < points; i++) <int>[i],
                if (kind.steps.length == 2)
                  for (int i = 0; i < points; i++)
                    for (int j = i; j < points; j++) <int>[i, j],
              ];
              for (final List<int> placement in placements) {
                final StoreHarness harness = newHarness();
                try {
                  final bool wrote = await _runCase(
                    harness,
                    kind,
                    placement,
                    announce: announce,
                    opaque: opaque,
                    retry: retry,
                  );
                  cases++;
                  if (wrote) {
                    stored++;
                  }
                } finally {
                  harness.dispose();
                }
              }
            }
          });
        }
      }
    }

    test('the sweep ran, and the cases without a change stored their '
        'response', () {
      expect(cases, greaterThan(300));
      expect(stored, greaterThan(0));
    });
  });
}

/// One case; returns whether the response of the query was stored.
Future<bool> _runCase(
  StoreHarness harness,
  _Kind kind,
  List<int> placement, {
  required bool announce,
  required bool opaque,
  required bool retry,
}) async {
  final String description =
      '${kind.name} at ${<String>[for (final int point in placement) _points[point]]}, '
      'announce: $announce, opaque: $opaque, retry: $retry';
  IdentityAuth auth = IdentityAuth(kind.start, opaque: opaque);
  final List<IdentityAuth> providers = <IdentityAuth>[auth];
  final FirebaseApp app = appWith(auth);
  final OwnerTransport transport = OwnerTransport();
  final DataConnect dc = cachedClient(app, transport, harness.store());
  String ownerOf(String? uid) => uid ?? 'nobody';

  // What the first identity cached before: nobody else may ever read it.
  await ownerQuery(dc).execute(fetchPolicy: FetchPolicy.serverOnly);
  expect(transport.count, 1, reason: description);

  void apply(String? step) {
    if (step == '=') {
      auth = IdentityAuth(auth.uid, opaque: opaque);
      providers.add(auth);
      app.authProvider = auth;
    } else {
      auth.become(step, announce: announce);
    }
  }

  void fire(int point) {
    for (int i = 0; i < placement.length; i++) {
      if (placement[i] == point) {
        apply(kind.steps[i]);
      }
    }
  }

  void releaseAuth() {
    for (final IdentityAuth provider in providers) {
      provider.release();
    }
  }

  // Requests 1 and 2 are the query under test and its retry.
  transport
    ..hold.addAll(<int>[1, if (retry) 2])
    ..onSend = (int number) {
      if (number == 1) {
        fire(2);
      }
    };
  if (retry) {
    transport.refuse.add(1);
  }
  auth.holding = true;
  Object? returned;
  Object? failure;
  bool done = false;
  unawaited(
    ownerQuery(dc)
        .execute(fetchPolicy: FetchPolicy.serverOnly)
        .then<void>(
          (QueryResult<Map<String, Object?>, Map<String, Object?>> result) {
            returned = result.data;
          },
          onError: (Object error) {
            failure = error;
          },
        )
        .whenComplete(() => done = true),
  );
  await settle();
  fire(0);
  releaseAuth();
  // In the same turn: the answer is on its way to the client.
  fire(1);
  await settle();
  fire(3);
  if (retry) {
    // The forced refresh of the retry waits.
    for (final IdentityAuth provider in providers) {
      provider.holding = true;
    }
  }
  transport.release(1);
  await settle();
  if (retry) {
    fire(4);
    releaseAuth();
    fire(5);
    await settle();
    fire(6);
    transport.release(2);
    await settle();
  }
  releaseAuth();
  for (int number = 0; number < transport.count + 2; number++) {
    transport.release(number);
  }
  for (int i = 0; i < 200 && !done; i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(done, isTrue, reason: 'the query never ended: $description');
  // A query that was not sent leaves its numbers to the checks below: they are plain requests.
  transport
    ..onSend = null
    ..hold.clear()
    ..refuse.clear();
  if (kind.steps.isEmpty) {
    expect(failure, isNull, reason: description);
    expect(
      (returned! as Map<String, Object?>)['owner'],
      ownerOf(kind.start),
      reason: description,
    );
  }

  // 1. No partition holds data that another identity's credentials fetched.
  void checkStore() {
    for (final String? uid in <String?>['A', 'B', null]) {
      final List<Object?> owners =
          ownersStoredFor(harness, uid) ?? const <Object?>[];
      expect(
        owners,
        everyElement(ownerOf(uid)),
        reason: 'the partition of ${ownerOf(uid)} after $description',
      );
    }
  }

  checkStore();

  // 2. The cache answers the identity of now only with its own data: on this instance, and on
  //    one that starts on the same store.
  final String? now = auth.uid;
  final QueryResult<Map<String, Object?>, Map<String, Object?>>? cached =
      await cachedOrNull(dc);
  if (cached != null) {
    expect(cached.data['owner'], ownerOf(now), reason: description);
  }
  final bool wrote = cached != null && cached.data['n'] != 0;
  final QueryResult<Map<String, Object?>, Map<String, Object?>> preferred =
      await ownerQuery(dc).execute();
  expect(preferred.data['owner'], ownerOf(now), reason: description);
  await dc.close();

  final DataConnect next = cachedClient(app, transport, harness.store());
  final QueryResult<Map<String, Object?>, Map<String, Object?>>? afterRestart =
      await cachedOrNull(next);
  if (afterRestart != null) {
    expect(afterRestart.data['owner'], ownerOf(now), reason: description);
  }
  checkStore();
  await next.close();

  if (kind.steps.isEmpty) {
    expect(wrote, isTrue, reason: 'nothing changed, so it is stored');
  }
  return wrote;
}
