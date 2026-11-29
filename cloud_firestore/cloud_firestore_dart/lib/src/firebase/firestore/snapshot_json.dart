// Copyright 2025 Google LLC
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

/// JSON serialization of [DocumentSnapshot] and [QuerySnapshot], and listening from a serialized snapshot.
///
/// Port of the JS SDK `DocumentSnapshot.toJSON()`, `QuerySnapshot.toJSON()`, `documentSnapshotFromJSON()`,
/// `querySnapshotFromJSON()` and `onSnapshotResume()`. The JSON object holds the snapshot as a Firestore bundle string
/// (the format of `FirebaseFirestore.loadBundle`), so it is interchangeable with the one of the JS SDK (Node).
///
/// This library is internal: apps use `DocumentSnapshot.toJson`, `QuerySnapshot.toJson`, their `fromJson`
/// constructors, and `FirebaseFirestore.documentSnapshotsFromJson` / `FirebaseFirestore.querySnapshotsFromJson`, which call it.
library;

import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore_dart/src/firebase/firestore/bundle/bundle_builder.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/bundle/bundle_document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/bundle/bundle_metadata.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/bundle/bundle_serializer.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/bundle/bundled_document_metadata.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/bundle/named_query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/order_by.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/core/query.dart'
    as core;
import 'package:cloud_firestore_dart/src/firebase/firestore/core/view_snapshot.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/document_reference.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/document_snapshot.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_data_converter.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/firestore_error.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_set.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/resource_path.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/value/field_value.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/query.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/query_snapshot.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/remote/remote_serializer.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/listen_source.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/util.dart';

const String _documentSource = 'DocumentSnapshot';
const String _querySource = 'QuerySnapshot';

/// The bundle the JS SDK writes in place of the data when it serializes a snapshot outside of Node.
const String _notSupported = 'NOT SUPPORTED';

/// Returns the JSON of the snapshot of the document [key], which is [document] (null when missing).
///
/// A missing document is written with an empty bundle (the JS SDK cannot read that back; this library can). Throws a
/// [FirestoreException] with [FirestoreErrorCode.failedPrecondition] if [hasPendingWrites] is true.
Map<String, Object?> documentSnapshotToJson(
  FirebaseFirestore firestore,
  DocumentKey key,
  Document? document, {
  required bool hasPendingWrites,
}) {
  if (hasPendingWrites) {
    throw FirestoreException(
      message:
          'DocumentSnapshot.toJson() attempted to serialize a document with pending writes. '
          'Await waitForPendingWrites() before invoking toJson().',
      errorCode: FirestoreErrorCode.failedPrecondition,
    );
  }
  String bundle = '';
  if (document != null) {
    final BundleBuilder builder = BundleBuilder(
      RemoteSerializer(firestore.modelDatabaseId),
      autoId(),
    )..addDocument(document);
    bundle = builder.build();
  }
  return <String, Object?>{
    'type': DocumentSnapshot.jsonType,
    'bundle': bundle,
    'bundleSource': _documentSource,
    'bundleName': key.path.canonicalString,
  };
}

/// Returns the JSON of the query snapshot [snapshot]: a bundle with the documents and a named query whose name is
/// the `bundleName` of the JSON.
///
/// Throws a [FirestoreException] with [FirestoreErrorCode.failedPrecondition] if [snapshot] has pending writes.
Map<String, Object?> querySnapshotToJson(
  FirebaseFirestore firestore,
  ViewSnapshot snapshot,
) {
  if (snapshot.hasPendingWrites) {
    throw FirestoreException(
      message:
          'QuerySnapshot.toJson() attempted to serialize a document with pending writes. '
          'Await waitForPendingWrites() before invoking toJson().',
      errorCode: FirestoreErrorCode.failedPrecondition,
    );
  }
  final String bundleName = autoId();
  final BundleBuilder builder =
      BundleBuilder(RemoteSerializer(firestore.modelDatabaseId), bundleName)
        ..addNamedQuery(
          bundleName,
          snapshot.query,
          snapshot.documents,
          snapshot.readTime,
        );
  return <String, Object?>{
    'type': QuerySnapshot.jsonType,
    'bundleSource': _querySource,
    'bundleName': bundleName,
    'bundle': builder.build(),
  };
}

/// Builds the [DocumentSnapshot] serialized in [json] by [DocumentSnapshot.toJson], typed with [converter].
///
/// The snapshot is not from the cache and has no pending writes; nothing is written to the cache. Throws a
/// [FirestoreException] with [FirestoreErrorCode.invalidArgument] if [json] is not such an object or its bundle does not
/// hold exactly the document it names.
DocumentSnapshot<T> documentSnapshotFromJson<T>(
  FirebaseFirestore firestore,
  Map<String, Object?> json,
  FirestoreDataConverter<T>? converter,
) {
  final _SnapshotJson parsed = _SnapshotJson.validate(
    json,
    DocumentSnapshot.jsonType,
    _documentSource,
  );
  final DocumentKey key = _documentKey(parsed.bundleName);
  if (parsed.bundle.isEmpty) {
    // PORTING NOTE: toJson() of a missing document writes an empty bundle, which the JS SDK fails to parse. The port
    // reads it back as the missing document.
    return DocumentSnapshotInternal.fromNoDocument<T>(
      firestore,
      key,
      isFromCache: false,
      hasPendingWrites: false,
      converter: converter,
    );
  }

  final _ParsedBundle bundle = _ParsedBundle.parse(firestore, parsed.bundle);
  if (bundle.documents.length != 1) {
    throw FirestoreException(
      message:
          'Expected bundle data to contain 1 document, but it contains ${bundle.documents.length} documents.',
      errorCode: FirestoreErrorCode.invalidArgument,
    );
  }
  final Document document = bundle.documents.single;
  if (document.key != key) {
    throw FirestoreException(
      message:
          'The bundle holds the document ${document.key.path}, but the snapshot is of ${key.path}.',
      errorCode: FirestoreErrorCode.invalidArgument,
    );
  }
  return DocumentSnapshotInternal.fromDocument<T>(
    firestore,
    document,
    isFromCache: false,
    hasPendingWrites: false,
    converter: converter,
  );
}

/// Builds the [QuerySnapshot] serialized in [json] by [QuerySnapshot.toJson], typed with [converter].
///
/// Nothing is written to the cache. Throws a [FirestoreException] with [FirestoreErrorCode.invalidArgument] if [json] is
/// not such an object, its bundle does not hold exactly one query, or a document lacks a field the query orders by.
QuerySnapshot<T> querySnapshotFromJson<T>(
  FirebaseFirestore firestore,
  Map<String, Object?> json,
  FirestoreDataConverter<T>? converter,
) {
  final _SnapshotJson parsed = _SnapshotJson.validate(
    json,
    QuerySnapshot.jsonType,
    _querySource,
  );
  final _ParsedBundle bundle = _ParsedBundle.parse(firestore, parsed.bundle);
  if (bundle.queries.length != 1) {
    throw FirestoreException(
      message:
          'Snapshot data expected 1 query but found ${bundle.queries.length} queries.',
      errorCode: FirestoreErrorCode.invalidArgument,
    );
  }
  final NamedQuery namedQuery = bundle.queries.single;
  final core.Query query = namedQuery.bundledQuery.toQuery();

  DocumentSet documents = DocumentSet.emptySet(query.comparator);
  for (final Document document in bundle.documents) {
    // PORTING NOTE: the JS SDK sorts the documents without this check, and fails an internal assertion of the
    // comparator for a document that lacks a field the query orders by. The JSON is untrusted input: such a bundle is
    // invalid.
    _checkOrderByFields(query, document);
    documents = documents.add(document);
  }
  final ViewSnapshot snapshot = ViewSnapshot.fromInitialDocuments(
    query,
    documents,
    DocumentKey.emptyKeySet, // No mutated keys: no pending writes.
    isFromCache: false,
    excludesMetadataChanges: false,
    hasCachedResults: false,
    readTime: namedQuery.readTime,
  );
  return QuerySnapshotInternal.create<T>(
    QueryInternal.create<T>(query, firestore, converter),
    snapshot,
    firestore,
  );
}

/// Throws a [FirestoreException] if [document] lacks a field that [query] orders by: it cannot be among the results.
void _checkOrderByFields(core.Query query, Document document) {
  for (final OrderBy orderBy in query.orderByConstraints) {
    if (!orderBy.field.isKeyField && document.getField(orderBy.field) == null) {
      throw FirestoreException(
        message:
            'The bundle holds the document ${document.key.path}, which has no field ${orderBy.field} to order the '
            'query by.',
        errorCode: FirestoreErrorCode.invalidArgument,
      );
    }
  }
}

/// Loads the bundle of a [DocumentSnapshot.toJson] result and listens to the document from there.
///
/// The bundle is loaded when the stream is listened to, so the first event can come from the cache. Throws a
/// [FirestoreException] with [FirestoreErrorCode.invalidArgument] if [json] lacks a field; errors of loading the bundle
/// are delivered on the stream.
Stream<DocumentSnapshot<T>> documentSnapshotsFromJson<T>(
  FirebaseFirestore firestore,
  Map<String, Object?> json, {
  required bool includeMetadataChanges,
  required ListenSource source,
  FirestoreDataConverter<T>? converter,
}) {
  final _SnapshotJson parsed = _SnapshotJson.forResume(json, _documentSource);
  final DocumentKey key = _documentKey(parsed.bundleName);
  final DocumentReference<T> reference = DocumentReferenceInternal.create<T>(
    key,
    firestore,
    converter,
  );
  if (parsed.bundle.isEmpty) {
    // The document was missing: there is nothing to load.
    return reference.snapshots(
      includeMetadataChanges: includeMetadataChanges,
      source: source,
    );
  }
  return _resume<DocumentSnapshot<T>>(firestore, parsed.bundle, () async {
    return reference.snapshots(
      includeMetadataChanges: includeMetadataChanges,
      source: source,
    );
  });
}

/// Loads the bundle of a [QuerySnapshot.toJson] result and listens to its query from there.
///
/// The bundle is loaded when the stream is listened to. Throws a [FirestoreException] with
/// [FirestoreErrorCode.invalidArgument] if [json] lacks a field or has an empty bundle; errors of loading the bundle,
/// and a bundle without the named query, are delivered on the stream.
Stream<QuerySnapshot<T>> querySnapshotsFromJson<T>(
  FirebaseFirestore firestore,
  Map<String, Object?> json, {
  required bool includeMetadataChanges,
  required ListenSource source,
  FirestoreDataConverter<T>? converter,
}) {
  final _SnapshotJson parsed = _SnapshotJson.forResume(json, _querySource);
  if (parsed.bundle.isEmpty) {
    throw FirestoreException(
      message: "snapshotJson field 'bundle' cannot be an empty string.",
      errorCode: FirestoreErrorCode.invalidArgument,
    );
  }
  return _resume<QuerySnapshot<T>>(firestore, parsed.bundle, () async {
    final Query<Map<String, Object?>>? namedQuery = await firestore.namedQuery(
      parsed.bundleName,
    );
    if (namedQuery == null) {
      throw FirestoreException(
        message: 'The bundle does not contain the query ${parsed.bundleName}.',
        errorCode: FirestoreErrorCode.invalidArgument,
      );
    }
    return QueryInternal.create<T>(
      namedQuery.query,
      firestore,
      converter,
    ).snapshots(includeMetadataChanges: includeMetadataChanges, source: source);
  });
}

/// Returns a stream that loads [bundle] into the cache when listened to, and then forwards the events of the stream
/// returned by [listen].
Stream<S> _resume<S>(
  FirebaseFirestore firestore,
  String bundle,
  Future<Stream<S>> Function() listen,
) {
  late StreamController<S> controller;
  StreamSubscription<S>? subscription;
  bool cancelled = false;

  Future<void> start() async {
    try {
      await firestore.loadBundle(utf8.encode(bundle)).future;
      if (cancelled) {
        return;
      }
      final Stream<S> stream = await listen();
      if (cancelled) {
        return;
      }
      subscription = stream.listen(
        controller.add,
        onError: controller.addError,
        onDone: controller.close,
      );
      if (controller.isPaused) {
        subscription!.pause();
      }
    } catch (error, stackTrace) {
      if (!cancelled) {
        controller.addError(error, stackTrace);
        unawaited(controller.close());
      }
    }
  }

  controller = StreamController<S>(
    onListen: start,
    onPause: () => subscription?.pause(),
    onResume: () => subscription?.resume(),
    onCancel: () {
      cancelled = true;
      return subscription?.cancel();
    },
  );
  return controller.stream;
}

DocumentKey _documentKey(String path) {
  final ResourcePath resourcePath;
  try {
    resourcePath = ResourcePath.fromString(path);
  } on ArgumentError catch (e) {
    // The JS ResourcePath.fromString() throws a FirestoreError (invalid-argument) itself.
    throw FirestoreException(
      message:
          "The JSON field 'bundleName' must be a document path, but was '$path': ${e.message}",
      errorCode: FirestoreErrorCode.invalidArgument,
      cause: e,
    );
  }
  if (resourcePath.length == 0 || !DocumentKey.isDocumentKey(resourcePath)) {
    throw FirestoreException(
      message:
          "The JSON field 'bundleName' must be a document path, but was '$path'.",
      errorCode: FirestoreErrorCode.invalidArgument,
    );
  }
  return DocumentKey.fromPath(resourcePath);
}

/// The validated fields of a snapshot JSON object.
class _SnapshotJson {
  _SnapshotJson(this.bundleName, this.bundle);

  /// Validates [json] like the JS `validateJSON()` with the snapshot schema.
  factory _SnapshotJson.validate(
    Map<String, Object?> json,
    String type,
    String source,
  ) {
    final Map<String, String?> schema = <String, String?>{
      'type': type,
      'bundleSource': source,
      'bundleName': null,
      'bundle': null,
    };
    for (final MapEntry<String, String?> field in schema.entries) {
      if (!json.containsKey(field.key)) {
        throw FirestoreException(
          message: "JSON missing required field: '${field.key}'",
          errorCode: FirestoreErrorCode.invalidArgument,
        );
      }
      final Object? value = json[field.key];
      if (value is! String) {
        throw FirestoreException(
          message: "JSON field '${field.key}' must be a string.",
          errorCode: FirestoreErrorCode.invalidArgument,
        );
      }
      if (field.value != null && value != field.value) {
        throw FirestoreException(
          message: "Expected '${field.key}' field to equal '${field.value}'",
          errorCode: FirestoreErrorCode.invalidArgument,
        );
      }
    }
    final String bundle = json['bundle']! as String;
    if (bundle == _notSupported) {
      throw FirestoreException(
        message:
            'The provided JSON object was created in a client environment, which is not supported.',
        errorCode: FirestoreErrorCode.invalidArgument,
      );
    }
    return _SnapshotJson(json['bundleName']! as String, bundle);
  }

  /// Validates [json] like the JS `onSnapshotResume()` (which does not check the `type`).
  factory _SnapshotJson.forResume(Map<String, Object?> json, String source) {
    for (final String key in <String>['bundle', 'bundleName', 'bundleSource']) {
      if (!json.containsKey(key)) {
        throw FirestoreException(
          message: 'snapshotJson missing required field: $key',
          errorCode: FirestoreErrorCode.invalidArgument,
        );
      }
      final Object? value = json[key];
      if (value is! String) {
        throw FirestoreException(
          message: "snapshotJson field '$key' must be a string.",
          errorCode: FirestoreErrorCode.invalidArgument,
        );
      }
      // PORTING NOTE: the JS SDK also rejects an empty 'bundle', which toJSON() writes for a missing document. The
      // port listens to that document directly instead; a query snapshot always has a bundle.
      if (value.isEmpty && key != 'bundle') {
        throw FirestoreException(
          message: "snapshotJson field '$key' cannot be an empty string.",
          errorCode: FirestoreErrorCode.invalidArgument,
        );
      }
    }
    if (json['bundleSource'] != source) {
      throw FirestoreException(
        message:
            "Expected 'bundleSource' field to equal '$source', but was '${json['bundleSource']}'.",
        errorCode: FirestoreErrorCode.invalidArgument,
      );
    }
    final String bundle = json['bundle']! as String;
    if (bundle == _notSupported) {
      throw FirestoreException(
        message:
            'The provided JSON object was created in a client environment, which is not supported.',
        errorCode: FirestoreErrorCode.invalidArgument,
      );
    }
    return _SnapshotJson(json['bundleName']! as String, bundle);
  }

  final String bundleName;
  final String bundle;
}

/// The elements of a bundle held in memory, read synchronously (the JS `BundleReaderSync`).
class _ParsedBundle {
  _ParsedBundle(this.queries, this.documents);

  factory _ParsedBundle.parse(FirebaseFirestore firestore, String bundle) {
    final BundleSerializer serializer = BundleSerializer(
      RemoteSerializer(firestore.modelDatabaseId),
    );
    final List<NamedQuery> queries = <NamedQuery>[];
    final List<Document> documents = <Document>[];
    try {
      final List<int> bytes = utf8.encode(bundle);
      int position = 0;
      bool first = true;
      while (position < bytes.length) {
        final int openBracket = bytes.indexOf(0x7B /* { */, position);
        if (openBracket == -1) {
          throw const FormatException(
            'Reached the end of bundle when a length string is expected.',
          );
        }
        final String prefix = utf8.decode(
          bytes.sublist(position, openBracket),
          allowMalformed: true,
        );
        // Plain decimal digits, as BundleReader requires: int.tryParse also
        // takes signs, white space and hexadecimal.
        final int? length = _lengthPrefix.hasMatch(prefix)
            ? int.tryParse(prefix)
            : null;
        if (length == null) {
          throw FormatException('Invalid length prefix: "${_excerpt(prefix)}"');
        }
        final int end = openBracket + length;
        if (end > bytes.length) {
          throw const FormatException(
            'Reached the end of bundle when more data was expected.',
          );
        }
        final Object? element = jsonDecode(
          utf8.decode(bytes.sublist(openBracket, end)),
        );
        position = end;
        if (element is! Map<String, dynamic>) {
          throw FormatException(
            'Cannot decode unknown Bundle element: ${_describe(element)}',
          );
        }

        if (first) {
          if (!element.containsKey('metadata')) {
            throw const FormatException(
              'Expected first element in bundle to be a metadata object',
            );
          }
          final BundleMetadata _ = serializer.decodeBundleMetadata(
            _object(element, 'metadata'),
          );
          first = false;
        } else if (element.containsKey('namedQuery')) {
          queries.add(
            serializer.decodeNamedQuery(_object(element, 'namedQuery')),
          );
        } else if (element.containsKey('documentMetadata')) {
          final BundledDocumentMetadata _ = serializer
              .decodeBundledDocumentMetadata(
                _object(element, 'documentMetadata'),
              );
        } else if (element.containsKey('document')) {
          final BundleDocument document = serializer.decodeDocument(
            _object(element, 'document'),
          );
          // The fields are decoded lazily: decode them here, so that a malformed one is reported as an invalid
          // bundle.
          final ObjectValue _ = document.document.data;
          documents.add(document.document);
        } else {
          throw FormatException(
            'Cannot decode unknown Bundle element: ${_describe(element)}',
          );
        }
      }
      if (first) {
        throw const FormatException(
          'Expected first element in bundle to be a metadata object',
        );
      }
    } on FirestoreException {
      rethrow;
    } on Object catch (e, stackTrace) {
      // The error may repeat the input, which can be megabytes long.
      throw FirestoreException(
        message: 'Invalid snapshot bundle: ${_excerpt('$e')}',
        errorCode: FirestoreErrorCode.invalidArgument,
        cause: e,
        stackTrace: stackTrace,
      );
    }
    return _ParsedBundle(queries, documents);
  }

  static final RegExp _lengthPrefix = RegExp(r'^[0-9]{1,10}$');

  /// The start of [text], for error messages.
  static String _excerpt(String text) => text.length <= 200
      ? text
      : '${text.substring(0, 200)}... (${text.length} characters)';

  final List<NamedQuery> queries;
  final List<Document> documents;

  static Map<String, dynamic> _object(
    Map<String, dynamic> element,
    String key,
  ) {
    final Object? value = element[key];
    if (value is! Map<String, dynamic>) {
      throw FormatException('"$key" must be a JSON object');
    }
    return value;
  }

  /// [element] for error messages: printing all of its JSON could take megabytes, or overflow the stack for a deeply
  /// nested one.
  static String _describe(Object? element) {
    if (element is Map) {
      return 'a JSON object with the fields [${element.keys.take(10).join(', ')}]';
    }
    if (element is List) {
      return 'a JSON array of ${element.length} elements';
    }
    return _excerpt('$element');
  }
}
