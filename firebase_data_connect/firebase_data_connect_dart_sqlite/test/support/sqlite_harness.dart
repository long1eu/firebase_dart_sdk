/// The harness of the client's cache tests on real SQLite files in a temporary directory.
library;

import 'dart:io';

import 'package:firebase_data_connect_dart/firebase_data_connect_dart.dart';
import 'package:firebase_data_connect_dart_sqlite/firebase_data_connect_dart_sqlite.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../../firebase_data_connect_dart/test/cache/support/cache_harness.dart';

/// 64 hexadecimal digits that start with [digit]: a key as the client makes them.
String keyOf(String digit) => digit * 64;

/// A directory of cache files that a test can look into.
final class SqliteHarness implements StoreHarness {
  /// A harness in a new directory, which does not exist yet: the store creates it.
  SqliteHarness()
    : _root = Directory.systemTemp.createTempSync('fdc_sqlite_test_') {
    directory = '${_root.path}${Platform.pathSeparator}cache';
  }

  final Directory _root;

  /// The directory of the store.
  late final String directory;

  /// The directory above [directory], for files a test puts next to it.
  String get root => _root.path;

  @override
  CacheStore store() => sqliteCacheStore(directory);

  /// The names in [directory], sorted; empty when it does not exist.
  List<String> names() {
    final Directory dir = Directory(directory);
    if (!dir.existsSync()) {
      return <String>[];
    }
    return <String>[
      for (final FileSystemEntity entity in dir.listSync(followLinks: false))
        entity.uri.pathSegments.lastWhere((String s) => s.isNotEmpty),
    ]..sort();
  }

  /// The path of [name] in [directory].
  String pathOf(String name) => '$directory${Platform.pathSeparator}$name';

  @override
  Map<String, List<String>> dump() {
    final RegExp file = RegExp(r'^fdc-(.*)\.sqlite$');
    final Map<String, List<String>> partitions = <String, List<String>>{};
    for (final String name in names()) {
      final RegExpMatch? match = file.firstMatch(name);
      if (match == null) {
        continue;
      }
      final sqlite.Database db = sqlite.sqlite3.open(pathOf(name));
      try {
        partitions[match.group(1)!] = <String>[
          for (final sqlite.Row row in db.select(
            'SELECT data FROM results ORDER BY rowid',
          ))
            row.columnAt(0) as String,
          for (final sqlite.Row row in db.select(
            'SELECT data FROM entities ORDER BY rowid',
          ))
            row.columnAt(0) as String,
        ];
      } finally {
        // ignore: deprecated_member_use
        db.dispose();
      }
    }
    return partitions;
  }

  @override
  void dispose() {
    if (_root.existsSync()) {
      _root.deleteSync(recursive: true);
    }
  }
}
