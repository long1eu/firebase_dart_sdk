/// The MD5 check of every upload: the client hashes the data it sends and compares the hash with the
/// `md5Hash` of the metadata the server returns. No Firebase SDK does this, and the server does not check the
/// `md5Hash` an upload sends: it stores the hash of what arrived.
@internal
library;

import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:meta/meta.dart';

import '../exception.dart';
import '../metadata.dart';

/// The MD5 of [data] in base64, as Cloud Storage writes `md5Hash`.
@internal
String md5Base64(List<int> data) => base64Encode(md5.convert(data).bytes);

/// The MD5 of the data of an upload, fed by offset as the bytes are handed to the HTTP client.
///
/// The data is the same at every offset (the task reads the same source), so only the bytes past [hashed]
/// are hashed: a range sent again (after a failure, a pause, or a body sent again after a 401) is not counted
/// twice, and the hash is always that of the bytes `0..hashed`, each counted once. Bytes past a gap (an
/// offset after [hashed]) are ignored; the task fills the gap first (`UploadTask` reads the bytes a resumed
/// session already has before it sends more).
///
/// When a source gives other bytes for a range the second time (a file changed during the upload), the hash
/// keeps the first ones, and the server, which keeps the bytes of the attempt it accepted, ends up with
/// another hash: the upload fails with `invalid-checksum`, which is what happened.
@internal
final class UploadHasher {
  final _DigestSink _digest = _DigestSink();
  late final ByteConversionSink _input = md5.startChunkedConversion(_digest);
  int _hashed = 0;
  String? _result;

  /// The number of bytes hashed: the data from offset 0 to here.
  int get hashed => _hashed;

  /// Hashes the part of [bytes] (the data at [offset]) past [hashed].
  void add(int offset, List<int> bytes) {
    if (_result != null) {
      throw StateError('The hash is already finished.');
    }
    final int end = offset + bytes.length;
    if (offset > _hashed || end <= _hashed) {
      return;
    }
    final int skip = _hashed - offset;
    _input.add(
      skip == 0
          ? bytes
          : bytes is Uint8List
          ? Uint8List.sublistView(bytes, skip)
          : bytes.sublist(skip),
    );
    _hashed = end;
  }

  /// The MD5 of the bytes hashed, in base64; no more bytes can be added after.
  String finish() {
    final String? done = _result;
    if (done != null) {
      return done;
    }
    _input.close();
    return _result = base64Encode(_digest.value!.bytes);
  }
}

final class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) => value = data;

  @override
  void close() {}
}

/// Checks the [metadata] the server returned for an upload against [computed], the MD5 of the data sent (in
/// base64), and against the `md5Hash` of [sent], the metadata given with the upload. Returns [metadata], or
/// throws a [FirebaseStorageChecksumException] (`invalid-checksum`): when the server's `md5Hash` differs, when
/// the server returned none (fail closed: Cloud Storage returns it for every object an upload creates), and
/// when [sent] has an `md5Hash` that is not that of the data. The object is not deleted.
@internal
FullMetadata verifyUploadHash(
  FullMetadata metadata,
  String computed,
  SettableMetadata? sent,
) {
  final String? server = metadata.md5Hash;
  final String? given = sent?.md5Hash;
  final String? problem = switch (server) {
    null => 'the server returned no md5Hash for it',
    _ when server != computed => 'it has md5Hash $server on the server',
    _ when given != null && given != computed =>
      'the md5Hash of its SettableMetadata is $given',
    _ => null,
  };
  if (problem == null) {
    return metadata;
  }
  throw FirebaseStorageChecksumException(
    message:
        "Uploaded object '${metadata.fullPath}' does not match the data sent: "
        '$problem, but the MD5 of the data is $computed. The object was '
        'written (generation ${metadata.generation}); upload it again.',
    metadata: metadata,
    md5Hash: computed,
  );
}
