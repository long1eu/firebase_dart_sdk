/// Firestore Pipelines for Firestore Lite: queries made of stages and
/// expressions that the server executes (Enterprise edition databases only).
/// The Dart counterpart of `firebase/firestore/lite/pipelines` of the JS SDK.
///
/// **Preview, Enterprise only**: this API is experimental, may change in any
/// release and needs a Firestore Enterprise edition database.
///
/// ```dart
/// import 'package:cloud_firestore_dart/lite.dart';
/// import 'package:cloud_firestore_dart/lite_pipelines.dart';
///
/// final snapshot = await firestore
///     .pipeline()
///     .collection('books')
///     .where(field('rating').greaterThan(4))
///     .aggregate([field('rating').average().as('avg')], groups: ['genre'])
///     .execute();
/// ```
///
/// The stages and expressions are those of
/// `package:cloud_firestore_dart/pipelines.dart`; `execute()` is one
/// `ExecutePipeline` request, over gRPC on native platforms and over REST on
/// the web. Use it with `lite.dart`, not with `cloud_firestore_dart.dart`:
/// `firestore.pipeline()` here is on the Firestore Lite `FirebaseFirestore`,
/// and results refer to Firestore Lite `DocumentReference`s. A program that
/// imports only `lite.dart` does not contain any of this.
///
/// The helper functions have short names (`field`, `and`, `or`, `not`, ...);
/// import the library with a prefix if they clash with your own names.
library;

export 'src/firebase/firestore/lite/pipeline.dart';
export 'src/firebase/firestore/pipeline/explain_options.dart';
export 'src/firebase/firestore/pipeline/expression.dart'
    hide PipelineEncoder, RawValueExpression, fieldOrExpression, toExpression;
export 'src/firebase/firestore/pipeline/functions.dart' hide FirestorePipelines;
export 'src/firebase/firestore/pipeline/pipeline.dart'
    show BasePipeline, PipelineIndexMode;
export 'src/firebase/firestore/pipeline/pipeline_result.dart'
    show BasePipelineResult, BasePipelineSnapshot, PipelineExplainStats;
export 'src/firebase/firestore/pipeline/pipeline_source.dart'
    show BasePipelineSource;
export 'src/firebase/firestore/pipeline/window.dart';
