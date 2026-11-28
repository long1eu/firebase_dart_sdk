// The two public libraries export through `show` lists only, and no list holds a name that the
// code generator defines itself (spec 3.8, 5.13.2): generated code declares those names in its
// own library, and a runtime export of one would blur the two namespaces.
@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

const String _compat = 'lib/flutterfire.dart';
const String _core = 'lib/firebase_data_connect_dart.dart';

/// The names the generator defines in every output (spec 3.8), besides each enum and its
/// serializers, which the fixtures supply below.
const List<String> _generatorDefined = <String>[
  'bigIntToJson',
  'bigIntFromJson',
  'enumSerializer',
  'EnumValue',
  'Known',
  'Unknown',
];

/// What generated code needs from the runtime (spec 3.8, the inventory).
const List<String> _inventory = <String>[
  'AnyValue',
  'CacheSettings',
  'CacheStorage',
  'CallerSDKType',
  'ConnectorConfig',
  'Deserializer',
  'FirebaseDataConnect',
  'MutationRef',
  'Optional',
  'OptionalState',
  'OperationResult',
  'QueryFetchPolicy',
  'QueryRef',
  'QueryResult',
  'Serializer',
  'Timestamp',
  'defaultSerializer',
  'emptySerializer',
  'listDeserializer',
  'listSerializer',
  'nativeFromJson',
  'nativeToJson',
];

final RegExp _export = RegExp(r'''export\s+'([^']+)'([^;]*);''');
final RegExp _show = RegExp(r'\bshow\s');
final RegExp _declaration = RegExp(
  r'^\s*(?:sealed\s+|abstract\s+|final\s+)*(?:class|enum|typedef|mixin)\s+(\w+)',
  multiLine: true,
);

/// The exported names of [path], by export directive.
Map<String, List<String>> _shown(String path) {
  final String source = File(path).readAsStringSync();
  final Map<String, List<String>> shown = <String, List<String>>{};
  for (final RegExpMatch match in _export.allMatches(source)) {
    final String clause = match.group(2)!;
    final RegExpMatch? show = _show.firstMatch(clause);
    if (show == null) {
      shown[match.group(1)!] = const <String>[];
      continue;
    }
    shown[match.group(1)!] = <String>[
      for (final String name in clause.substring(show.end).split(','))
        if (name.trim().isNotEmpty) name.trim(),
    ];
  }
  return shown;
}

Set<String> _allNames(String path) => <String>{
  for (final List<String> names in _shown(path).values) ...names,
};

/// The classes, enums and typedefs that the generator wrote into the fixtures.
Set<String> _declaredByFixtures() {
  final Set<String> names = <String>{};
  final Directory fixtures = Directory('fixtures/generated');
  for (final FileSystemEntity entity in fixtures.listSync(recursive: true)) {
    if (entity is File && entity.path.endsWith('.dart')) {
      for (final RegExpMatch match in _declaration.allMatches(
        entity.readAsStringSync(),
      )) {
        names.add(match.group(1)!);
      }
    }
  }
  return names;
}

void main() {
  for (final String library in <String>[_compat, _core]) {
    group(library, () {
      test('every export has a show list', () {
        final Map<String, List<String>> shown = _shown(library);
        expect(shown, isNotEmpty);
        for (final MapEntry<String, List<String>> entry in shown.entries) {
          expect(
            entry.value,
            isNotEmpty,
            reason: '${entry.key} is exported without a show list',
          );
        }
      });

      test('exports no name the generator defines', () {
        final Set<String> names = _allNames(library);
        for (final String defined in _generatorDefined) {
          expect(names, isNot(contains(defined)), reason: defined);
        }
      });

      test(
        'exports no class, enum or typedef declared in the generated fixtures',
        () {
          final Set<String> declared = _declaredByFixtures();
          expect(declared, contains('EnumValue'));
          expect(declared, contains('Known'));
          expect(
            _allNames(library).intersection(declared),
            isEmpty,
            reason:
                'a runtime export collides with a name generated code declares',
          );
        },
      );
    });
  }

  test('a show list that dart format wraps onto the next line is parsed', () {
    expect(_allNames(_compat), contains('Optional'));
    expect(
      _show.hasMatch('\n    show\n        AnyValue'),
      isTrue,
      reason: 'dart format writes `show` followed by a line break',
    );
  });

  test('the compat library exports every name of the inventory', () {
    expect(_allNames(_compat), containsAll(_inventory));
  });

  test('the fixtures confirm the generator-defined names of the inventory', () {
    final Set<String> declared = _declaredByFixtures();
    expect(declared, containsAll(<String>['EnumValue', 'Known', 'Unknown']));
    final String plain = File(
      'fixtures/generated/plain/probe_connector.dart',
    ).readAsStringSync();
    expect(plain, contains('String? bigIntToJson('));
    expect(plain, contains('BigInt bigIntFromJson('));
    expect(plain, contains('String enumSerializer('));
  });
}
