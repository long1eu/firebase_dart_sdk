// GENERATED from the README files by
// test/unit/api/readme_snippets_test.dart. Do not edit: change the README
// and regenerate (see that file).
//
// This file is only analyzed, never run.

// ignore_for_file: type=lint, unused_local_variable, unused_import
// ignore_for_file: unused_element

import 'dart:convert';
import 'dart:io';
import 'package:cloud_firestore_dart/lite.dart';
import 'package:cloud_firestore_dart/lite_pipelines.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

late FirebaseApp app;
late Firestore firestore;

// ../../docs/guides/lite.md#usage/1
Future<void> liteGuide_usage_1() async {
  // Synchronous, and nothing is sent until the first call.
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app);

  final CollectionReference<Map<String, Object?>> cities = firestore.collection('cities');
  await cities.doc('LA').set({'name': 'Los Angeles', 'state': 'CA', 'population': 3900000});

  final QuerySnapshot<Map<String, Object?>> californian =
      await cities.where('state', isEqualTo: 'CA').get();
  print(californian.docs.map((QueryDocumentSnapshot<Map<String, Object?>> doc) => doc.id).toList());

  final WriteBatch batch = firestore.batch()
    ..update(cities.doc('LA'), {'population': FieldValue.increment(1000)})
    ..delete(cities.doc('old'));
  await batch.commit();

  final AggregateQuerySnapshot count = await cities.count().get();
  print(count.count);

  await firestore.terminate();
}

// ../../docs/guides/lite.md#pipelines/1
Future<void> liteGuide_pipelines_1() async {
  final PipelineSnapshot snapshot = await firestore
      .pipeline()
      .collection('books')
      .where(field('rating').greaterThan(4))
      .aggregate([field('rating').average().as('avg')], groups: ['genre'])
      .execute();
  for (final PipelineResult result in snapshot.results) {
    print(result.data());
  }

  // A classic Lite query as a pipeline.
  final Pipeline fromQuery = firestore
      .pipeline()
      .createFrom(firestore.collection('books').where('genre', isEqualTo: 'Fantasy'));
  print((await fromQuery.execute()).results.length);
}

// ../../docs/guides/pipelines.md#with-firestore-lite/1
Future<void> pipelinesGuide_with_firestore_lite_1() async {
  final PipelineSnapshot lite = await firestore
      .pipeline()
      .collection('books')
      .where(field('genre').equal('Fantasy'))
      .execute();
  print(lite.results.map((PipelineResult result) => result.ref?.path).toList());
}

// ../../docs/guides/server.md#request-and-response-handlers-firestore-lite/1
Future<void> serverGuide_request_and_response_handlers_firestore_lite_1() async {
  // This handler has no sign-in: only this machine reaches it. Cloud Run (K_SERVICE) needs every interface.
  final bool cloudRun = Platform.environment.containsKey('K_SERVICE');
  final HttpServer server = await HttpServer.bind(
    cloudRun ? InternetAddress.anyIPv4 : InternetAddress.loopbackIPv4,
    8080,
  );
  await for (final HttpRequest request in server) {
    final String id = request.uri.pathSegments.isEmpty ? '' : request.uri.pathSegments.last;
    try {
      final DocumentSnapshot<Map<String, Object?>> task =
          await firestore.collection('tasks').doc(id.isEmpty ? 'none' : id).get();
      request.response
        ..statusCode = task.exists ? HttpStatus.ok : HttpStatus.notFound
        ..write(jsonEncode(task.data() ?? <String, Object?>{}));
    } on FirestoreException catch (error) {
      request.response
        ..statusCode = HttpStatus.serviceUnavailable
        ..write('${error.code}');
    }
    await request.response.close();
  }
}

// ../../docs/guides/web.md#bundle-size-and-firestore-lite/1
Future<void> webGuide_bundle_size_and_firestore_lite_1() async {
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(app: app);
  final QuerySnapshot<Map<String, Object?>> notes =
      await firestore.collection('notes').limit(20).get();
}
