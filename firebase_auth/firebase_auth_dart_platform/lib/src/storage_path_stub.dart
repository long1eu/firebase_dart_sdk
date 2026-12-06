import 'dart:typed_data';

/// No file system here: there is no default file.
String? defaultSessionFile() => null;

/// No file system here: there is no marker of the secure store.
Future<String> Function()? defaultMarkerFile({bool? mobile}) => null;

/// No file system here: the path itself.
String markerFileId(String path) => path;

/// No file system here: a marker cannot be read.
Future<Uint8List?> readMarkerFile(String path) =>
    throw UnsupportedError('No dart:io');

/// No file system here: a marker cannot be written.
Future<void> replaceMarkerFile(
  String path,
  String text, {
  void Function()? beforeRename,
}) => throw UnsupportedError('No dart:io');

/// A failed read or write of the marker file, with [message] only.
Exception markerFileException(String message) => Exception(message);

/// No file system here: never a file error.
bool isFileSystemException(Object error) => false;

/// No environment here: never under `flutter test`.
bool runningUnderFlutterTest() => false;
