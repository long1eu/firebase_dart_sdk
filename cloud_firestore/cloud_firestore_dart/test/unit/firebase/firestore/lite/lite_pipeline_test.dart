// The pipelines of Firestore Lite (`lite_pipelines.dart`) against a fake
// transport: what `execute` sends, how the responses come back, and that the
// stages are encoded exactly as by the pipelines of the main library.

import 'dart:async';

import 'package:cloud_firestore_dart/lite.dart';
import 'package:cloud_firestore_dart/lite_pipelines.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/database_info.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore.dart'
    as full
    show FirestoreInternal;
import 'package:cloud_firestore_dart/src/firebase/firestore/lite/firestore.dart'
    show liteTransportOverride;
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/expression.dart'
    show PipelineEncoder;
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/pipeline.dart'
    as full
    show Pipeline;
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/pipeline_source.dart'
    as full
    show PipelineSource;
import 'package:cloud_firestore_dart/src/firebase/firestore/pipeline/query_to_pipeline.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/datastore/channel_options_provider.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/grpc_status.dart';
import 'package:cloud_firestore_dart/src/proto/google/firestore/v1/index.dart'
    as proto;
import 'package:cloud_firestore_dart/src/proto/google/protobuf/index.dart'
    as protobuf;
import 'package:firebase_app_dart/firebase_app_dart.dart';
import 'package:fixnum/fixnum.dart';
import 'package:protobuf/protobuf.dart';
import 'package:test/test.dart';

import 'fake_lite_transport.dart';

const String database = 'projects/lite-project/databases/(default)';
const String documents = '$database/documents';

int _apps = 0;

void main() {
  late List<FakeLiteTransport> transports;
  late FirebaseApp app;
  late FirebaseFirestore firestore;

  FakeLiteTransport transport() => transports.single;

  /// The pipelines of the main library for the same database, to compare
  /// the encoding with.
  full.PipelineSource mainSource() => full.PipelineSource(
    full.FirestoreInternal.detached(firestore.modelDatabaseId),
  );

  PipelineEncoder encoder() => PipelineEncoder(firestore.modelDatabaseId);

  proto.StructuredPipeline sent() => transport()
      .requests<proto.ExecutePipelineRequest>('ExecutePipeline')
      .single
      .structuredPipeline;

  void answer(List<proto.ExecutePipelineResponse> responses) {
    liteAnswers['ExecutePipeline'] = (GeneratedMessage _) => responses;
  }

  setUp(() {
    transports = <FakeLiteTransport>[];
    liteAnswers.clear();
    liteTransportOverride =
        (DatabaseInfo databaseInfo, ChannelOptionsProvider options) {
          final FakeLiteTransport transport = FakeLiteTransport(
            databaseInfo,
            options,
          )..handlers.addAll(liteAnswers);
          transports.add(transport);
          return transport;
        };
    addTearDown(() => liteTransportOverride = null);
    app = FirebaseApp.withOptions(
      const FirebaseOptions(
        apiKey: 'key',
        appId: 'appId',
        projectId: 'lite-project',
      ),
      dependencies: null,
      name: 'lite-pipeline-unit-${_apps++}',
    );
    addTearDown(app.delete);
    firestore = FirebaseFirestore.instanceFor(app: app);
    addTearDown(firestore.terminate);
  });

  group('execute', () {
    test('sends one ExecutePipeline request with the stages of the main '
        'library', () async {
      final Pipeline pipeline = firestore
          .pipeline()
          .collection('books')
          .where(field('rating').greaterThan(4))
          .sort(<Ordering>[field('rating').descending()])
          .limit(2);
      final full.Pipeline expected = mainSource()
          .collection('books')
          .where(field('rating').greaterThan(4))
          .sort(<Ordering>[field('rating').descending()])
          .limit(2);

      await pipeline.execute();

      final proto.ExecutePipelineRequest request = transport()
          .requests<proto.ExecutePipelineRequest>('ExecutePipeline')
          .single;
      expect(request.database, database);
      expect(request.hasNewTransaction(), isFalse);
      expect(
        request.structuredPipeline,
        expected.toExecuteRequest(encoder()).structuredPipeline,
      );
      expect(transport().calls, hasLength(1));
    });

    test('sends the options', () async {
      await firestore.pipeline().database().delete().execute(
        atomic: true,
        indexMode: PipelineIndexMode.recommended,
        explainOptions: const PipelineExplainOptions(),
        rawOptions: <String, Object?>{'custom': 1},
      );
      final proto.ExecutePipelineRequest request = transport()
          .requests<proto.ExecutePipelineRequest>('ExecutePipeline')
          .single;
      expect(request.newTransaction.hasReadWrite(), isTrue);
      expect(request.autoCommitTransaction, isTrue);
      expect(sent().options.keys, <String>[
        'index_mode',
        'explain_options',
        'custom',
      ]);
    });

    test('returns the results with Lite references', () async {
      answer(<proto.ExecutePipelineResponse>[
        proto.ExecutePipelineResponse()
          ..executionTime = (protobuf.Timestamp()..seconds = Int64(7))
          ..results.add(
            proto.Document()
              ..name = '$documents/books/a'
              ..fields.addAll(<String, proto.Value>{
                'n': proto.Value()..integerValue = Int64(1),
                'link': proto.Value()..referenceValue = '$documents/books/b',
              })
              ..createTime = (protobuf.Timestamp()..seconds = Int64(3))
              ..updateTime = (protobuf.Timestamp()..seconds = Int64(4)),
          ),
        proto.ExecutePipelineResponse()
          ..executionTime = (protobuf.Timestamp()..seconds = Int64(8))
          ..results.add(
            proto.Document()
              ..fields['count'] = (proto.Value()..integerValue = Int64(2)),
          ),
      ]);

      final Pipeline pipeline = firestore.pipeline().collection('books');
      final PipelineSnapshot snapshot = await pipeline.execute();

      expect(snapshot.pipeline, same(pipeline));
      expect(snapshot.executionTime, Timestamp(7, 0));
      expect(snapshot.results, hasLength(2));
      final PipelineResult document = snapshot.results.first;
      expect(document.id, 'a');
      expect(document.ref, firestore.doc('books/a'));
      expect(document.createTime, Timestamp(3, 0));
      expect(document.updateTime, Timestamp(4, 0));
      expect(document.get('n'), 1);
      expect(document.get('link'), firestore.doc('books/b'));
      expect(document.data()['link'], isA<DocumentReference<Object?>>());
      final PipelineResult row = snapshot.results.last;
      expect(row.ref, isNull);
      expect(row.id, isNull);
      expect(row.data(), <String, Object?>{'count': 2});
    });

    test('fails with the error of the backend', () async {
      liteAnswers['ExecutePipeline'] = (GeneratedMessage _) =>
          throw const GrpcError.invalidArgument('bad function');
      await expectLater(
        firestore.pipeline().collection('books').execute(),
        throwsA(
          isA<FirestoreException>().having(
            (FirestoreException e) => e.errorCode,
            'code',
            FirestoreErrorCode.invalidArgument,
          ),
        ),
      );
    });

    test('a subcollection pipeline cannot be executed', () {
      expect(
        () => firestore.pipeline().subcollection('reviews').execute(),
        throwsStateError,
      );
    });

    test('fails once the instance is terminated', () async {
      final Pipeline pipeline = firestore.pipeline().collection('books');
      await firestore.terminate();
      await expectLater(
        pipeline.execute(),
        throwsA(
          isA<FirestoreException>().having(
            (FirestoreException e) => e.errorCode,
            'code',
            FirestoreErrorCode.failedPrecondition,
          ),
        ),
      );
    });
  });

  group('sources', () {
    test('take Lite references', () {
      final Pipeline pipeline = firestore
          .pipeline()
          .collection(firestore.collection('books'))
          .union(
            firestore.pipeline().documents(<Object>[
              firestore.doc('books/a'),
              'books/b',
            ]),
          )
          .insert(collection: firestore.collection('copies'));
      final full.Pipeline expected = mainSource()
          .collection('books')
          .union(mainSource().documents(<Object>['books/a', 'books/b']))
          .insert(collection: 'copies');
      expect(pipeline.toProto(encoder()), expected.toProto(encoder()));
    });

    test('reject references of another database', () {
      final FirebaseFirestore other = FirebaseFirestore.instanceFor(
        app: app,
        databaseId: 'other',
      );
      addTearDown(other.terminate);
      expect(
        () => firestore.pipeline().collection(other.collection('books')),
        throwsArgumentError,
      );
      expect(
        () => firestore.pipeline().documents(<Object>[other.doc('books/a')]),
        throwsArgumentError,
      );
      expect(
        () => firestore.pipeline().createFrom(other.collection('books')),
        throwsArgumentError,
      );
      expect(
        () => firestore.pipeline().database().insert(
          collection: other.collection('books'),
        ),
        throwsArgumentError,
      );
    });

    test('createFrom converts a Lite query as the main library does', () {
      final Query<Map<String, Object?>> query = firestore
          .collection('books')
          .where('genre', isEqualTo: 'Fantasy')
          .orderBy('rating', descending: true)
          .startAfter(<Object?>[4.2])
          .limitToLast(3);
      expect(
        firestore.pipeline().createFrom(query).toProto(encoder()),
        queryToPipeline(mainSource(), query.query).toProto(encoder()),
      );
    });

    test('createFromAggregateQuery names the fields after the aliases', () {
      final AggregateQuery aggregate = firestore
          .collection('books')
          .aggregateWithAliases(<String, AggregateField>{
            'n': AggregateField.count(),
            'total.pages': AggregateField.sum('pages'),
          });
      final full.Pipeline expected =
          queryToPipeline(mainSource(), aggregate.query.query).aggregate(
            <AliasedAggregate>[
              countAll().as('n'),
              field('pages').sum().as('`total.pages`'),
            ],
          );
      expect(
        firestore
            .pipeline()
            .createFromAggregateQuery(aggregate)
            .toProto(encoder()),
        expected.toProto(encoder()),
      );
    });
  });

  group('transactions', () {
    test('a read-only transaction sends the pipeline with its id', () async {
      await firestore.runTransaction<void>((Transaction transaction) async {
        await transaction.execute(
          firestore.pipeline().collection('books'),
          indexMode: PipelineIndexMode.recommended,
        );
      }, readOnly: true);
      final proto.ExecutePipelineRequest request = transport()
          .requests<proto.ExecutePipelineRequest>('ExecutePipeline')
          .single;
      expect(request.transaction, <int>[1, 2, 3]);
      expect(request.hasNewTransaction(), isFalse);
      expect(sent().options.keys, <String>['index_mode']);
      expect(
        transport()
            .requests<proto.BeginTransactionRequest>('BeginTransaction')
            .single
            .options
            .hasReadOnly(),
        isTrue,
      );
    });

    Matcher invalidArgument(String message) => throwsA(
      isA<FirestoreException>()
          .having(
            (FirestoreException e) => e.errorCode,
            'code',
            FirestoreErrorCode.invalidArgument,
          )
          .having(
            (FirestoreException e) => e.message,
            'message',
            contains(message),
          ),
    );

    test('a read-write transaction rejects pipelines', () async {
      await expectLater(
        firestore.runTransaction<void>(
          (Transaction transaction) =>
              transaction.execute(firestore.pipeline().collection('books')),
        ),
        invalidArgument('read-only'),
      );
      expect(
        transports.expand(
          (FakeLiteTransport t) =>
              t.requests<GeneratedMessage>('ExecutePipeline'),
        ),
        isEmpty,
      );
    });

    test('write stages are rejected before anything is sent', () async {
      await expectLater(
        firestore.runTransaction<void>(
          (Transaction transaction) => transaction.execute(
            firestore.pipeline().collection('books').delete(),
          ),
          readOnly: true,
        ),
        invalidArgument('delete'),
      );
      expect(
        transports.expand(
          (FakeLiteTransport t) =>
              t.requests<GeneratedMessage>('ExecutePipeline'),
        ),
        isEmpty,
      );
    });

    test('a pipeline of another instance is rejected', () async {
      final FirebaseFirestore other = FirebaseFirestore.instanceFor(
        app: app,
        databaseId: 'other',
      );
      addTearDown(other.terminate);
      await expectLater(
        firestore.runTransaction<void>(
          (Transaction transaction) =>
              transaction.execute(other.pipeline().collection('books')),
          readOnly: true,
        ),
        throwsArgumentError,
      );
    });
  });
}

/// The answers of the transports made in the current test, by RPC.
final Map<String, FutureOr<List<GeneratedMessage>> Function(GeneratedMessage)>
liteAnswers =
    <String, FutureOr<List<GeneratedMessage>> Function(GeneratedMessage)>{};
