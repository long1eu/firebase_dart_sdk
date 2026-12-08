// Pipelines of Firestore Lite in a real browser: `ExecutePipeline` over the
// REST transport (`:executePipeline` over `fetch`), through the public API of
// `package:cloud_firestore_dart/lite.dart` and `lite_pipelines.dart`, against
// the Enterprise edition emulator (tool/start_enterprise_emulator.sh, port
// 8181):
//
//   tool/start_enterprise_emulator.sh
//   tool/test_browser.sh both test/browser/web_lite_pipelines_test.dart
//
// tool/test_browser.sh writes the address of the Enterprise emulator to
// test/browser/enterprise_emulator.txt when one answers; without that file
// the tests skip themselves.

@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:math';

import 'package:cloud_firestore_dart/lite.dart';
import 'package:cloud_firestore_dart/lite_pipelines.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

/// `host:port` of the Enterprise emulator, or null when there is none.
String? enterpriseHost;

Future<void> loadEnterpriseEmulator() async {
  try {
    final web.Response response = await web.window
        .fetch(Uri.base.resolve('enterprise_emulator.txt').toString().toJS)
        .toDart;
    if (response.ok) {
      final String text = (await response.text().toDart).toDart.trim();
      enterpriseHost = text.isEmpty ? null : text;
    }
  } catch (_) {
    // No file: the tests skip themselves.
  }
}

final Random _random = Random();

/// A new instance with an app of its own, in a database of its own (the
/// emulator creates it on first use). It is terminated when the test ends,
/// and its app is deleted.
FirebaseFirestore newFirestore() {
  final String host = enterpriseHost!;
  final int colon = host.lastIndexOf(':');
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: 'demo-key',
      appId: '1:1234567890:dart:browser',
      projectId: 'demo-test',
    ),
    name: 'browser-lite-pipelines-${_random.nextInt(0x7fffffff)}',
  );
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: app,
    databaseId: 'browser-lite-pipelines-${_random.nextInt(0x7fffffff)}',
    settings: Settings().withEmulator(
      host.substring(0, colon),
      int.parse(host.substring(colon + 1)),
    ),
  );
  addTearDown(() async {
    await firestore.terminate();
    await app.delete();
  });
  return firestore;
}

void main() {
  setUpAll(loadEnterpriseEmulator);

  void enterpriseTest(String name, Future<void> Function() body) {
    test(name, () async {
      if (enterpriseHost == null) {
        markTestSkipped(
          'No Enterprise emulator (test/browser/enterprise_emulator.txt)',
        );
        return;
      }
      await body();
    });
  }

  enterpriseTest('executes a pipeline over REST', () async {
    final FirebaseFirestore firestore = newFirestore();
    final CollectionReference<Map<String, Object?>> cities = firestore
        .collection('cities');
    final WriteBatch batch = firestore.batch()
      ..set(cities.doc('SF'), <String, Object?>{
        'name': 'San Francisco',
        'population': 800000,
      })
      ..set(cities.doc('LA'), <String, Object?>{
        'name': 'Los Angeles',
        'population': 3900000,
      })
      ..set(cities.doc('X'), <String, Object?>{'name': 'X', 'population': 10});
    await batch.commit();

    final PipelineSnapshot snapshot = await firestore
        .pipeline()
        .collection(cities)
        .where(field('population').greaterThan(1000))
        .sort(<Ordering>[field('population').descending()])
        .execute();
    expect(snapshot.results.map((PipelineResult r) => r.id), <String>[
      'LA',
      'SF',
    ]);
    expect(snapshot.results.first.ref, cities.doc('LA'));
    expect(snapshot.results.first.get('name'), 'Los Angeles');
    expect(snapshot.executionTime, isNotNull);

    final PipelineSnapshot counted = await firestore
        .pipeline()
        .createFromAggregateQuery(cities.count())
        .execute();
    expect(counted.results.single.data(), <String, Object?>{'count': 3});
  });

  enterpriseTest('executes a pipeline in a read-only transaction', () async {
    final FirebaseFirestore firestore = newFirestore();
    final CollectionReference<Map<String, Object?>> cities = firestore
        .collection('cities');
    await cities.doc('SF').set(<String, Object?>{'name': 'San Francisco'});
    final List<String?> ids = await firestore.runTransaction<List<String?>>(
      (Transaction transaction) async => (await transaction.execute(
        firestore.pipeline().createFrom(cities),
      )).results.map((PipelineResult r) => r.id).toList(),
      readOnly: true,
    );
    expect(ids, <String>['SF']);
  });
}
