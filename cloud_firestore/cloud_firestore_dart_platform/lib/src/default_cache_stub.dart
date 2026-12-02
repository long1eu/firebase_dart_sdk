import 'package:cloud_firestore_dart/cloud_firestore_dart.dart' as fs;

/// The web: no default disk cache (see `defaultOpenDatabase`).
fs.OpenDatabase? defaultOpenDatabase() => null;
