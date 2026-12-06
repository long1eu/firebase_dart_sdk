// A stored event names the client id it was logged under (`ci`), and is sent only under that id. One that
// names another id, or none (the queue of an earlier version, or a state that is gone), is dropped: it
// leaves the store, and is reported.

import 'dart:convert';

import 'package:firebase_analytics_dart/firebase_analytics_dart.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:test/test.dart';

const String _id = 'G-TEST1234';
int _n = 0;

/// Longer than the delay after which a client saves its queue.
const Duration _saved = Duration(milliseconds: 1300);

class _MapStore implements AnalyticsStore {
  _MapStore(this.values);

  final Map<String, String> values;

  @override
  Future<String?> read(String key) async => values[key];

  @override
  Future<void> write(String key, String? value) async =>
      value == null ? values.remove(key) : values[key] = value;
}

void main() {
  late Map<String, String> disk;
  late String name;
  late List<String> sent;
  late List<AnalyticsWarning> warnings;
  late int status;

  setUp(() {
    disk = <String, String>{};
    name = 'ci-${_n++}';
    sent = <String>[];
    warnings = <AnalyticsWarning>[];
    status = 503;
  });

  String stateKey() => '$name/$_id/state';
  String queueKey() => '$name/$_id/queue2';
  String legacyKey() => '$name/$_id/queue';

  /// One run of the program: a new app and a new store object on what is stored.
  Future<FirebaseAnalytics> run() async {
    final FirebaseApp app = FirebaseApp.withOptions(
      const FirebaseOptions(apiKey: 'k', appId: '1:1:web:a', projectId: 'p'),
      name: name,
    );
    addTearDown(() async {
      try {
        await app.delete();
      } on Object {
        // Deleted by the test.
      }
    });
    return FirebaseAnalytics.test(
      app,
      measurementId: _id,
      transport: AnalyticsTransport.relay(Uri.parse('https://r.example/c')),
      store: _MapStore(disk),
      onWarning: warnings.add,
      options: const AnalyticsOptions(batchDelay: Duration(hours: 1)),
      httpClient: MockClient((http.Request request) async {
        if (status == 204) {
          sent.add(request.body);
        }
        return http.Response('', status);
      }),
    );
  }

  /// Ends a run: the client and its app.
  Future<void> end(FirebaseAnalytics analytics) async {
    await analytics.close();
    await analytics.app.delete();
  }

  /// A run that leaves [events] queued and stored; answers its client id.
  Future<String> leave(List<String> events) async {
    status = 503;
    final FirebaseAnalytics analytics = await run();
    for (final String event in events) {
      await analytics.logEvent(name: event);
    }
    final String id = (await analytics.appInstanceId)!;
    await end(analytics);
    return id;
  }

  /// The next run, with a working endpoint: logs `next`, sends everything, and ends.
  Future<String> next() async {
    status = 204;
    final FirebaseAnalytics analytics = await run();
    await analytics.logEvent(name: 'next');
    await analytics.flush();
    final String id = (await analytics.appInstanceId)!;
    await end(analytics);
    return id;
  }

  List<int> dropped() => warnings
      .whereType<StoredEventsDropped>()
      .map((StoredEventsDropped w) => w.count)
      .toList();

  List<Map<String, Object?>> stored(String key) =>
      (jsonDecode(disk[key]!) as List<Object?>).cast<Map<String, Object?>>();

  /// `id:name` of every event sent.
  List<String> pairs() => <String>[
    for (final String body in sent)
      for (final Object? event
          in (jsonDecode(body) as Map<String, Object?>)['events']!
              as List<Object?>)
        '${(jsonDecode(body) as Map<String, Object?>)['client_id']}:'
            '${(event! as Map<String, Object?>)['name']}',
  ];

  test('every stored event names the client id, the request does not, and '
      'the event is sent under that id by the next run', () async {
    final FirebaseAnalytics analytics = await run();
    await analytics.logEvent(name: 'e1');
    await analytics.logEvent(name: 'e2');
    await Future<void>.delayed(_saved);
    final String id = (await analytics.appInstanceId)!;
    expect(stored(queueKey()), hasLength(2));
    expect(
      stored(queueKey()).map((Map<String, Object?> e) => e['ci']),
      everyElement(id),
    );
    await end(analytics);
    expect(await next(), id);
    expect(pairs(), <String>['$id:e1', '$id:e2', '$id:next']);
    expect(sent.join(), isNot(contains('"ci"')));
    expect(dropped(), isEmpty);
  });

  test('a reset: the events logged after it name the new id', () async {
    final FirebaseAnalytics analytics = await run();
    await analytics.logEvent(name: 'e1');
    final String oldId = (await analytics.appInstanceId)!;
    await analytics.resetAnalyticsData();
    final String newId = (await analytics.appInstanceId)!;
    await analytics.logEvent(name: 'e2');
    await end(analytics);
    expect(stored(queueKey()).single['ci'], newId);
    await next();
    expect(pairs(), <String>['$newId:e2', '$newId:next']);
    expect(sent.join(), isNot(contains(oldId)));
  });

  test('an event that names another client id is not sent: it leaves the '
      'store and is reported', () async {
    final String id = await leave(<String>['of_other']);
    disk[queueKey()] = disk[queueKey()]!.replaceAll(
      '"ci":"$id"',
      '"ci":"1000000001.1700000000"',
    );
    expect(disk[queueKey()], contains('1000000001.1700000000'));
    status = 204;
    final FirebaseAnalytics analytics = await run();
    expect(await analytics.queuedEventCount, 0);
    expect(dropped(), <int>[1]);
    await Future<void>.delayed(_saved);
    expect(disk.containsKey(queueKey()), isFalse, reason: 'removed');
    await analytics.logEvent(name: 'next');
    await analytics.flush();
    await end(analytics);
    expect(pairs(), <String>['$id:next']);
    expect(jsonEncode(disk), isNot(contains('of_other')));
  });

  test('a queue that mixes ids keeps only the events of the stored '
      'id', () async {
    final String oldId = await leave(<String>['old1']);
    final String oldQueue = disk[queueKey()]!;
    final FirebaseAnalytics resetting = await run();
    await resetting.resetAnalyticsData();
    await resetting.logEvent(name: 'new1');
    final String newId = (await resetting.appInstanceId)!;
    await end(resetting);
    // What a stale writer does: the events from before the reset are back.
    disk[queueKey()] = jsonEncode(<Object?>[
      ...stored(queueKey()),
      ...jsonDecode(oldQueue) as List<Object?>,
    ]);
    status = 204;
    final FirebaseAnalytics analytics = await run();
    expect(await analytics.queuedEventCount, 1);
    await Future<void>.delayed(_saved);
    expect(disk[queueKey()], isNot(contains('old1')));
    expect(disk[queueKey()], contains('new1'));
    await analytics.flush();
    await end(analytics);
    expect(pairs(), <String>['$newId:new1']);
    expect(sent.join(), isNot(contains(oldId)));
    expect(dropped(), <int>[1]);
  });

  test('an event of this queue without a client id is not sent', () async {
    final String id = await leave(<String>['unlabelled']);
    disk[queueKey()] = disk[queueKey()]!.replaceAll(',"ci":"$id"', '');
    expect(disk[queueKey()], isNot(contains('"ci"')));
    expect(await next(), id);
    expect(pairs(), <String>['$id:next']);
    expect(dropped(), <int>[1]);
    expect(jsonEncode(disk), isNot(contains('unlabelled')));
  });

  for (final Object? label in <Object?>[
    7,
    '',
    null,
    <String>['x'],
    true,
    <String, Object?>{},
  ]) {
    test('a client id label that is ${jsonEncode(label)} is none', () async {
      final String id = await leave(<String>['e1']);
      disk[queueKey()] = jsonEncode(<Object?>[
        <String, Object?>{...stored(queueKey()).single, 'ci': label},
      ]);
      expect(await next(), id);
      expect(pairs(), <String>['$id:next']);
      expect(dropped(), <int>[1]);
    });
  }

  test('the queue of an earlier version is not sent: its key is removed, and '
      'its events are nowhere in the store', () async {
    final String id = await leave(<String>['of_earlier', 'of_earlier']);
    // An earlier version stored no label and no user, under the key `queue`.
    disk[legacyKey()] = jsonEncode(<Object?>[
      for (final Map<String, Object?> event in stored(queueKey()))
        <String, Object?>{...event}
          ..remove('ci')
          ..remove('au'),
    ]);
    disk.remove(queueKey());
    status = 204;
    final FirebaseAnalytics analytics = await run();
    expect(await analytics.queuedEventCount, 0);
    expect(dropped(), <int>[2]);
    await Future<void>.delayed(_saved);
    expect(disk.containsKey(legacyKey()), isFalse, reason: 'removed');
    expect(disk.containsKey(queueKey()), isFalse);
    expect(jsonEncode(disk), isNot(contains('of_earlier')));
    await analytics.logEvent(name: 'next');
    await analytics.flush();
    await end(analytics);
    expect(pairs(), <String>['$id:next']);
  });

  test('the queue of an earlier version whose events name the stored client '
      'id (as a later version would write it there) is not sent '
      'either', () async {
    final String id = await leave(<String>['under_old_key']);
    disk[legacyKey()] = disk.remove(queueKey())!;
    expect(disk[legacyKey()], contains('"ci":"$id"'));
    expect(await next(), id);
    expect(pairs(), <String>['$id:next']);
    expect(dropped(), <int>[1]);
    expect(disk.containsKey(legacyKey()), isFalse);
  });

  for (final String text in <String>['[]', '{not json']) {
    test('the key of an earlier version that holds $text is removed '
        'too', () async {
      await leave(<String>['kept']);
      disk[legacyKey()] = text;
      final FirebaseAnalytics analytics = await run();
      expect(await analytics.queuedEventCount, 1);
      await Future<void>.delayed(_saved);
      expect(disk.containsKey(legacyKey()), isFalse);
      expect(disk[queueKey()], contains('kept'));
      await end(analytics);
    });
  }

  for (final bool legacy in <bool>[false, true]) {
    test('the state is gone and the queue '
        '${legacy ? 'of an earlier version ' : ''}is there: nothing of it is '
        'sent, and the old id is in no request', () async {
      final String oldId = await leave(<String>['orphan']);
      disk.remove(stateKey());
      if (legacy) {
        disk[legacyKey()] = disk.remove(queueKey())!;
      }
      final String newId = await next();
      expect(newId, isNot(oldId));
      expect(pairs(), <String>['$newId:next']);
      expect(sent.join(), isNot(contains(oldId)));
      expect(dropped(), <int>[1]);
      expect(jsonEncode(disk), isNot(contains('orphan')));
    });
  }

  test('a state without a client id, and a queue: dropped', () async {
    final String oldId = await leave(<String>['orphan']);
    final Map<String, Object?> state =
        jsonDecode(disk[stateKey()]!) as Map<String, Object?>;
    disk[stateKey()] = jsonEncode(state..remove('clientId'));
    final String newId = await next();
    expect(newId, isNot(oldId));
    expect(pairs(), <String>['$newId:next']);
    expect(dropped(), <int>[1]);
  });

  test('the queue of an earlier version, a load, a reset, and a stale copy of '
      'what was loaded put back: not sent under the new id', () async {
    final String oldId = await leave(<String>['before_reset']);
    final List<Map<String, Object?>> old = stored(queueKey());
    disk[legacyKey()] = jsonEncode(<Object?>[
      for (final Map<String, Object?> event in old)
        <String, Object?>{...event}..remove('ci'),
    ]);
    disk.remove(queueKey());
    final FirebaseAnalytics analytics = await run();
    expect(await analytics.queuedEventCount, 0);
    await Future<void>.delayed(_saved);
    // Nothing of the legacy queue is written under the key of this version.
    expect(disk.containsKey(queueKey()), isFalse);
    await analytics.resetAnalyticsData();
    final String newId = (await analytics.appInstanceId)!;
    await end(analytics);
    // A stale writer puts back what it had read: under both keys, with and without the old label.
    disk[legacyKey()] = jsonEncode(<Object?>[
      for (final Map<String, Object?> event in old)
        <String, Object?>{...event}..remove('ci'),
    ]);
    disk[queueKey()] = jsonEncode(<Object?>[
      ...old,
      for (final Map<String, Object?> event in old)
        <String, Object?>{...event}..remove('ci'),
    ]);
    warnings.clear();
    expect(await next(), newId);
    expect(pairs(), <String>['$newId:next']);
    expect(sent.join(), isNot(contains(oldId)));
    expect(dropped(), <int>[3]);
    expect(jsonEncode(disk), isNot(contains('before_reset')));
  });
}
