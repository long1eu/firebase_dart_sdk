// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

// Pipelines of Firestore Lite (`package:cloud_firestore_dart/lite_pipelines.dart`)
// against the Enterprise edition emulator of
// `FIRESTORE_ENTERPRISE_EMULATOR_HOST` (tool/start_enterprise_emulator.sh).
// Without that variable every test in this file is skipped. Only the
// emulator: Firestore Lite has no Application Default Credentials for a real
// project.
//
// Runs over gRPC by default and over REST (the transport of the web) with
// FIRESTORE_TEST_TRANSPORT=rest. The stages and expressions are the ones of
// the main library, tested in pipeline_test.dart; this file checks what Lite
// adds: its transport, its result types, `createFrom` with Lite queries and
// pipelines in Lite transactions.

import 'package:cloud_firestore_dart/lite.dart';
import 'package:cloud_firestore_dart/lite_pipelines.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/grpc_transport.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/web/rest_transport.dart';
import 'package:test/test.dart';
import 'package:uuid/uuid.dart';

import '../util/integration_test_util.dart' show IntegrationTestUtil;
import '../util/lite_test_util.dart';
import '../util/test_backend.dart';

const Map<String, Map<String, Object?>> books = <String, Map<String, Object?>>{
  'book1': <String, Object?>{
    'title': "The Hitchhiker's Guide to the Galaxy",
    'author': 'Douglas Adams',
    'genre': 'Science Fiction',
    'published': 1979,
    'rating': 4.2,
    'awards': <String, Object?>{'hugo': true, 'nebula': false},
  },
  'book2': <String, Object?>{
    'title': 'Pride and Prejudice',
    'author': 'Jane Austen',
    'genre': 'Romance',
    'published': 1813,
    'rating': 4.5,
    'awards': <String, Object?>{'none': true},
  },
  'book3': <String, Object?>{
    'title': 'Dune',
    'author': 'Frank Herbert',
    'genre': 'Science Fiction',
    'published': 1965,
    'rating': 4.6,
    'awards': <String, Object?>{'hugo': true, 'nebula': true},
  },
};

/// A Firestore Lite instance with an app of its own, talking to the
/// Enterprise edition emulator, in the database of this file
/// ([IntegrationTestUtil.enterpriseDatabaseId]). It is terminated when the
/// test ends.
FirebaseFirestore newLiteEnterpriseFirestore() {
  useLiteWebTransportIfRequested();
  final EmulatorAddress address = EmulatorAddress.parse(
    TestBackend().enterpriseEmulatorHost!,
  );
  final FirebaseFirestore firestore = FirebaseFirestore.instanceFor(
    app: newLiteTestApp(projectId: IntegrationTestUtil.enterpriseProjectId),
    databaseId: IntegrationTestUtil.enterpriseDatabaseId,
    settings: Settings().withEmulator(address.host, address.port),
  );
  addTearDown(firestore.terminate);
  return firestore;
}

void main() {
  final String? skip = TestBackend().enterpriseEmulatorHost == null
      ? 'FIRESTORE_ENTERPRISE_EMULATOR_HOST is not set'
      : null;

  late FirebaseFirestore firestore;
  late CollectionReference<Map<String, Object?>> collection;

  List<String?> ids(PipelineSnapshot snapshot) =>
      snapshot.results.map((PipelineResult r) => r.id).toList();

  List<Map<String, Object?>> rows(PipelineSnapshot snapshot) =>
      snapshot.results.map((PipelineResult r) => r.data()).toList();

  Matcher failsWith(FirestoreErrorCode code, [String? message]) => throwsA(
    isA<FirestoreException>()
        .having((FirestoreException e) => e.errorCode, 'code', code)
        .having(
          (FirestoreException e) => e.message,
          'message',
          message == null ? anything : contains(message),
        ),
  );

  Pipeline source() => firestore.pipeline().collection(collection);

  setUp(() async {
    if (skip != null) {
      return;
    }
    firestore = newLiteEnterpriseFirestore();
    collection = firestore.collection('lite_books_${const Uuid().v4()}');
    final WriteBatch batch = firestore.batch();
    for (final MapEntry<String, Map<String, Object?>> book in books.entries) {
      batch.set(collection.doc(book.key), book.value);
    }
    await batch.commit();
  });

  group('Lite pipelines', () {
    test('return the documents of a collection', () async {
      final PipelineSnapshot snapshot = await source().sort(<Ordering>[
        field('__name__').ascending(),
      ]).execute();

      expect(ids(snapshot), books.keys);
      expect(snapshot.executionTime, isNotNull);
      expect(snapshot.pipeline.firestore, same(firestore));
      final PipelineResult first = snapshot.results.first;
      expect(first.ref, collection.doc('book1'));
      expect(first.ref, isA<DocumentReference<Map<String, Object?>>>());
      expect(first.data(), books['book1']);
      expect(first.createTime, isNotNull);
      expect(first.updateTime, isNotNull);
      expect(first.get('awards.hugo'), isTrue);
      expect(first.get(field('rating')), 4.2);
    });

    test('where, sort, select', () async {
      final PipelineSnapshot snapshot = await source()
          .where(field('rating').greaterThan(4.3))
          .sort(<Ordering>[field('rating').descending()])
          .select(<Object>['title', field('author').toUpper().as('author')])
          .execute();

      expect(rows(snapshot), <Map<String, Object?>>[
        <String, Object?>{'title': 'Dune', 'author': 'FRANK HERBERT'},
        <String, Object?>{
          'title': 'Pride and Prejudice',
          'author': 'JANE AUSTEN',
        },
      ]);
      // A projected row is no longer a document.
      expect(snapshot.results.first.ref, isNull);
      expect(snapshot.results.first.createTime, isNull);
    });

    test('aggregate with groups', () async {
      final PipelineSnapshot snapshot = await source()
          .aggregate(
            <AliasedAggregate>[
              countAll().as('count'),
              field('rating').average().as('avg'),
            ],
            groups: <Object>['genre'],
          )
          .where(field('count').greaterThan(1))
          .execute();

      final Map<String, Object?> row = rows(snapshot).single;
      expect(row['genre'], 'Science Fiction');
      expect(row['count'], 2);
      expect(row['avg'], closeTo(4.4, 1e-9));
    });

    test('accept Lite references and paths as sources', () async {
      final PipelineSnapshot byPath = await firestore
          .pipeline()
          .collection(collection.path)
          .limit(2)
          .execute();
      expect(byPath.results, hasLength(2));

      final PipelineSnapshot documents = await firestore
          .pipeline()
          .documents(<Object>[
            collection.doc('book2'),
            '${collection.path}/book3',
          ])
          .sort(<Ordering>[field('__name__').ascending()])
          .execute();
      expect(ids(documents), <String>['book2', 'book3']);
    });

    test('collectionGroup', () async {
      final String groupId = 'group_${const Uuid().v4()}';
      await firestore.collection('a/b/$groupId').doc('x').set(<String, Object?>{
        'n': 1,
      });
      await firestore.collection('c/d/$groupId').doc('y').set(<String, Object?>{
        'n': 2,
      });

      final PipelineSnapshot snapshot = await firestore
          .pipeline()
          .collectionGroup(groupId)
          .sort(<Ordering>[field('n').ascending()])
          .execute();
      expect(ids(snapshot), <String>['x', 'y']);
      expect(snapshot.results.first.ref!.path, 'a/b/$groupId/x');
    });

    test('return references in the data as Lite references', () async {
      await collection.doc('link').set(<String, Object?>{
        'to': collection.doc('book1'),
        'list': <Object?>[collection.doc('book2')],
      });
      final PipelineResult result = (await firestore.pipeline().documents(
        <Object>[collection.doc('link')],
      ).execute()).results.single;
      expect(result.get('to'), collection.doc('book1'));
      expect(result.data()['list'], <Object?>[collection.doc('book2')]);
    });

    test('createFrom(query) returns what the query returns', () async {
      Future<void> check(Query<Map<String, Object?>> query) async {
        final List<String> expected = (await query.get()).docs
            .map((QueryDocumentSnapshot<Map<String, Object?>> d) => d.id)
            .toList();
        final PipelineSnapshot snapshot = await firestore
            .pipeline()
            .createFrom(query)
            .execute();
        expect(ids(snapshot), expected);
        expect(expected, isNotEmpty, reason: 'the case must match something');
      }

      await check(collection);
      await check(collection.where('genre', isEqualTo: 'Science Fiction'));
      await check(collection.orderBy('published', descending: true).limit(2));
      await check(collection.orderBy('rating').startAfter(<Object?>[4.2]));
      await check(collection.orderBy('published').limitToLast(2));
    });

    test('createFromAggregateQuery', () async {
      final PipelineSnapshot snapshot = await firestore
          .pipeline()
          .createFromAggregateQuery(
            collection
                .where('genre', isEqualTo: 'Science Fiction')
                .aggregateWithAliases(<String, AggregateField>{
                  'n': AggregateField.count(),
                  'years': AggregateField.sum('published'),
                }),
          )
          .execute();
      expect(rows(snapshot).single, <String, Object?>{
        'n': 2,
        'years': 1979 + 1965,
      });
    });

    test('a write stage changes the database', () async {
      await source()
          .where(field('genre').equal('Romance'))
          .delete()
          .execute(atomic: true);
      expect((await collection.doc('book2').get()).exists, isFalse);
      expect((await collection.doc('book1').get()).exists, isTrue);
    });

    test('reject references of another database', () {
      final FirebaseFirestore other = FirebaseFirestore.instanceFor(
        app: newLiteTestApp(projectId: IntegrationTestUtil.enterpriseProjectId),
        databaseId: 'other',
      );
      addTearDown(other.terminate);
      expect(
        () => firestore.pipeline().collection(other.collection('x')),
        throwsArgumentError,
      );
      expect(
        () => firestore.pipeline().createFrom(other.collection('x')),
        throwsArgumentError,
      );
    });

    test('fail once the instance is terminated', () async {
      final Pipeline pipeline = source();
      await firestore.terminate();
      await expectLater(
        pipeline.execute(),
        failsWith(FirestoreErrorCode.failedPrecondition),
      );
    });

    test('use the transport of the run', () async {
      final int clientsBefore = liteTestHttpClients.length;
      final FirebaseFirestore fresh = newLiteEnterpriseFirestore();
      await fresh.pipeline().collection(collection).limit(1).execute();
      if (liteWebTransportRequested) {
        expect(liteTestTransports.last, isA<RestTransport>());
        expect(liteTestHttpClients, hasLength(clientsBefore + 1));
        expect(liteTestHttpClients.last.log, <String>[
          'POST /v1/projects/${fresh.projectId}/databases/'
              '${fresh.databaseId}/documents:executePipeline',
        ]);
      } else {
        expect(liteTestTransports.last, isA<GrpcTransport>());
      }
    });
  }, skip: skip);

  group('Lite pipelines in a transaction', () {
    test('read the snapshot of a read-only transaction', () async {
      final List<Object?> seen = await firestore.runTransaction<List<Object?>>((
        Transaction transaction,
      ) async {
        final DocumentSnapshot<Map<String, Object?>> book = await transaction
            .get(collection.doc('book1'));
        final PipelineSnapshot snapshot = await transaction.execute(
          source().where(field('genre').equal('Science Fiction')).sort(
            <Ordering>[field('__name__').ascending()],
          ),
        );
        expect(snapshot.results.first.data(), book.data());
        return ids(snapshot);
      }, readOnly: true);
      expect(seen, <String>['book1', 'book3']);
    });

    test('a read-write transaction rejects pipelines', () async {
      await expectLater(
        firestore.runTransaction<void>(
          (Transaction transaction) => transaction.execute(source()),
        ),
        failsWith(FirestoreErrorCode.invalidArgument, 'read-only'),
      );
    });

    test('write stages are rejected and nothing is written', () async {
      await expectLater(
        firestore.runTransaction<void>(
          (Transaction transaction) => transaction.execute(source().delete()),
          readOnly: true,
        ),
        failsWith(FirestoreErrorCode.invalidArgument, 'delete'),
      );
      expect((await source().execute()).results, hasLength(books.length));
    });
  }, skip: skip);
}
