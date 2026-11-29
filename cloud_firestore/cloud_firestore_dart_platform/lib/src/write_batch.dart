import 'package:cloud_firestore_dart/cloud_firestore_dart.dart' as fs;
import 'package:cloud_firestore_platform_interface/cloud_firestore_platform_interface.dart';

import 'document_reference.dart';
import 'errors.dart';
import 'firestore.dart';
import 'value_codec.dart';

/// A [WriteBatchPlatform] backed by `cloud_firestore_dart`.
class DartWriteBatch extends WriteBatchPlatform {
  /// A new batch of `firestore`, on its current `cloud_firestore_dart`
  /// instance.
  DartWriteBatch(DartFirebaseFirestore firestore) : this._(firestore.delegate);

  DartWriteBatch._(this._delegate) : _batch = _delegate.batch();

  /// The instance that created [_batch]. Its writes are made on it also after
  /// a new one replaced it (when its `firebase_app_dart` app was deleted):
  /// the commit then fails as on that instance, with `failed-precondition`.
  final fs.FirebaseFirestore _delegate;
  final fs.WriteBatch _batch;

  @override
  Future<void> commit() => guard(_batch.commit);

  @override
  void delete(String documentPath) {
    guardSync(() => _batch.delete(_delegate.doc(documentPath)));
  }

  @override
  void set(
    String documentPath,
    Map<String, dynamic> data, [
    SetOptions? options,
  ]) {
    guardSync(() {
      final fs.DocumentReference<Map<String, Object?>> ref = _delegate.doc(
        documentPath,
      );
      final Map<String, Object?> encoded = ValueCodec.encodeMap(data);
      final fs.SetOptions? setOptions = setOptionsOf(options);
      return setOptions == null
          ? _batch.set(ref, encoded)
          : _batch.set(ref, encoded, setOptions);
    });
  }

  @override
  void update(String documentPath, Map<FieldPath, dynamic> data) {
    guardSync(() {
      final fs.DocumentReference<Map<String, Object?>> ref = _delegate.doc(
        documentPath,
      );
      return _batch.update(ref, ValueCodec.encodeUpdate(data));
    });
  }
}
