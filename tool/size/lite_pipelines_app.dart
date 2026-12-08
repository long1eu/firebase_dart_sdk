// The sample application of the size check (tool/check_size.sh) with
// Firestore Lite and its pipelines: lite_app.dart plus a few pipelines, with
// `lite_pipelines.dart`. Keep the part before the pipelines in step with
// lite_app.dart, so that the difference of the two is the pipelines.
//
// It is compiled, never run.

import 'package:cloud_firestore_dart/lite.dart';
import 'package:cloud_firestore_dart/lite_pipelines.dart';
import 'package:firebase_app_dart/firebase_app_dart.dart';

Future<void> main() async {
  final FirebaseApp app = FirebaseApp.withOptions(
    const FirebaseOptions(
      apiKey: 'key',
      appId: 'appId',
      projectId: 'demo-size',
    ),
    name: 'size',
  );
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: app,
    settings: Settings().withEmulator('127.0.0.1', 8080),
  );
  final CollectionReference<Map<String, Object?>> cities = firestore.collection(
    'cities',
  );
  await cities.doc('SF').set(<String, Object?>{
    'name': 'San Francisco',
    'population': 800000,
  });
  await cities.doc('SF').update(<String, Object?>{
    'visits': FieldValue.increment(1),
  });
  print((await cities.doc('SF').get()).data());
  final QuerySnapshot<Map<String, Object?>> big = await cities
      .where('population', isGreaterThan: 100000)
      .orderBy('population')
      .limitToLast(2)
      .get();
  print(big.docs.length);
  print((await cities.count().get()).count);
  await (firestore.batch()..delete(cities.doc('LA'))).commit();
  await firestore.runTransaction<void>((Transaction transaction) async {
    final DocumentSnapshot<Map<String, Object?>> snapshot = await transaction
        .get(cities.doc('SF'));
    transaction.update(cities.doc('SF'), <String, Object?>{
      'seen': snapshot.exists,
    });
  });
  final PipelineSnapshot snapshot = await firestore
      .pipeline()
      .collection('cities')
      .where(field('population').greaterThan(100000))
      .sort(<Ordering>[field('population').descending()])
      .limit(2)
      .execute();
  for (final PipelineResult result in snapshot.results) {
    print('${result.ref?.path} ${result.data()}');
  }
  final PipelineSnapshot counted = await firestore
      .pipeline()
      .createFromAggregateQuery(cities.count())
      .execute();
  print(counted.results.single.data());
  await firestore.runTransaction<void>((Transaction transaction) async {
    final PipelineSnapshot inTransaction = await transaction.execute(
      firestore.pipeline().createFrom(cities.limit(1)),
    );
    print(inTransaction.results.length);
  }, readOnly: true);
  await firestore.terminate();
}
