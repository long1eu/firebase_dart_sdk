// Schema.object: an optionalProperties name that is not a key of properties is an ArgumentError, and
// `required` is the property names minus the optional ones.
import 'package:firebase_ai_dart/firebase_ai_dart.dart';
import 'package:test/test.dart';

Matcher _refusesOptional(String name) => isA<ArgumentError>()
    .having((ArgumentError e) => e.name, 'name', 'optionalProperties')
    .having((ArgumentError e) => e.invalidValue, 'invalidValue', name);

void main() {
  final Map<String, Schema> properties = <String, Schema>{
    'a': Schema.string(),
    'b': Schema.integer(),
  };

  group('an optional name that is not a property', () {
    test('is refused', () {
      expect(
        () => Schema.object(
          properties: properties,
          optionalProperties: const <String>['c'],
        ),
        throwsA(_refusesOptional('c')),
      );
    });

    test('is refused when others are valid, naming the first bad one', () {
      expect(
        () => Schema.object(
          properties: properties,
          optionalProperties: const <String>['a', 'x', 'y'],
        ),
        throwsA(_refusesOptional('x')),
      );
    });

    test('is refused when properties is empty', () {
      expect(
        () => Schema.object(
          properties: const <String, Schema>{},
          optionalProperties: const <String>['a'],
        ),
        throwsA(_refusesOptional('a')),
      );
    });

    test('is matched exactly, not by case or whitespace', () {
      for (final String name in <String>['A', 'a ', ' a', '']) {
        expect(
          () => Schema.object(
            properties: properties,
            optionalProperties: <String>[name],
          ),
          throwsA(_refusesOptional(name)),
          reason: '"$name"',
        );
      }
    });
  });

  group('valid optional names', () {
    test('all properties optional: required is empty', () {
      final ObjectSchema schema =
          Schema.object(
                properties: properties,
                optionalProperties: const <String>['a', 'b'],
              )
              as ObjectSchema;
      expect(schema.toJson()['required'], isEmpty);
      expect(schema.optionalProperties, <String>['a', 'b']);
    });

    test('some optional: required is the rest, in property order', () {
      final Schema schema = Schema.object(
        properties: properties,
        optionalProperties: const <String>['a'],
      );
      expect(schema.toJson()['required'], <String>['b']);
    });

    test('none optional: every property is required', () {
      expect(
        Schema.object(properties: properties).toJson()['required'],
        <String>['a', 'b'],
      );
      expect(
        Schema.object(
          properties: properties,
          optionalProperties: const <String>[],
        ).toJson()['required'],
        <String>['a', 'b'],
      );
    });

    test('empty properties: an empty object schema', () {
      final Map<String, Object?> json = Schema.object(
        properties: const <String, Schema>{},
      ).toJson();
      expect(json['type'], 'OBJECT');
      expect(json['properties'], isEmpty);
      expect(json['required'], isEmpty);
    });

    test('a repeated optional name is accepted', () {
      final Schema schema = Schema.object(
        properties: properties,
        optionalProperties: const <String>['a', 'a'],
      );
      expect(schema.toJson()['required'], <String>['b']);
    });
  });
}
