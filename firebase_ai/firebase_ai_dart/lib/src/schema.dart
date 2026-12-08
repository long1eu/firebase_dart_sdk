import 'package:firebase_ai_dart/src/json_value.dart';
import 'package:meta/meta.dart';

/// The type of a [Schema] value.
enum SchemaType {
  /// Text (`STRING`).
  string('STRING'),

  /// A number with a fraction (`NUMBER`).
  number('NUMBER'),

  /// A whole number (`INTEGER`).
  integer('INTEGER'),

  /// True or false (`BOOLEAN`).
  boolean('BOOLEAN'),

  /// A list (`ARRAY`).
  array('ARRAY'),

  /// An object with named properties (`OBJECT`).
  object('OBJECT'),

  /// One of several schemas; no `type` is sent.
  anyOf(null);

  const SchemaType(this._wire);

  final String? _wire;
}

/// The shape of a value: a function's parameters or a structured answer.
///
/// A subset of an OpenAPI 3.0 schema object. Build one with the constructors; switch over the
/// final subclasses to read the fields only some shapes have (`items` of an [ArraySchema], the
/// `properties` of an [ObjectSchema]). Properties of an object are required unless listed in
/// `optionalProperties`.
///
/// Adding a subtype is a breaking change and ships only in a major release.
@immutable
sealed class Schema {
  const Schema._({this.description, this.title, this.nullable});

  /// A text value. [format] is sent as it is.
  const factory Schema.string({
    String? description,
    String? title,
    bool? nullable,
    String? format,
  }) = StringSchema._;

  /// A text value that is one of [enumValues]; sends format `enum`.
  factory Schema.enumString({
    required Iterable<String> enumValues,
    String? description,
    String? title,
    bool? nullable,
  }) = EnumSchema._;

  /// A whole number. [format] may be `int32` or `int64`.
  const factory Schema.integer({
    String? description,
    String? title,
    bool? nullable,
    String? format,
    int? minimum,
    int? maximum,
  }) = IntegerSchema._;

  /// A number with a fraction. [format] may be `float` or `double`; [minimum] and [maximum] must be
  /// finite when the request is made.
  const factory Schema.number({
    String? description,
    String? title,
    bool? nullable,
    String? format,
    double? minimum,
    double? maximum,
  }) = NumberSchema._;

  /// True or false.
  const factory Schema.boolean({
    String? description,
    String? title,
    bool? nullable,
  }) = BooleanSchema._;

  /// A list whose elements match [items].
  const factory Schema.array({
    required Schema items,
    String? description,
    String? title,
    bool? nullable,
    int? minItems,
    int? maxItems,
  }) = ArraySchema._;

  /// An object with [properties]. Every property is required unless named in [optionalProperties].
  ///
  /// Throws [ArgumentError] when [optionalProperties] names a key that is not in [properties].
  factory Schema.object({
    required Map<String, Schema> properties,
    Iterable<String>? optionalProperties,
    Iterable<String>? propertyOrdering,
    String? description,
    String? title,
    bool? nullable,
  }) = ObjectSchema._;

  /// A value that matches at least one of [schemas].
  factory Schema.anyOf({required Iterable<Schema> schemas}) = AnyOfSchema._;

  /// What the value means; the model reads it.
  final String? description;

  /// A short name of the value.
  final String? title;

  /// Whether the value may be null.
  final bool? nullable;

  /// The type of the value.
  SchemaType get type;

  /// The JSON object. `required` lists every key of [ObjectSchema.properties] not in
  /// [ObjectSchema.optionalProperties].
  Map<String, Object?> toJson() => <String, Object?>{
    'type': ?type._wire,
    'description': ?description,
    'title': ?title,
    'nullable': ?nullable,
  };

  /// The schema written as JSON Schema, as server prompt templates take a function's
  /// `inputSchema`: the type in lower case, joined with `null` in a list when [nullable] is true;
  /// an enum as `enum` (with `null` among the values when nullable) instead of format `enum`; an
  /// object with `required` and `additionalProperties: false`. The conversion of the iOS SDK.
  Map<String, Object?> toJsonSchema() {
    final String? type = this.type._wire?.toLowerCase();
    final Schema schema = this;
    return <String, Object?>{
      if (type != null)
        'type': nullable == true ? <String>[type, 'null'] : type,
      'title': ?title,
      'description': ?description,
      ...switch (schema) {
        StringSchema(:final String? format) => <String, Object?>{
          'format': ?format,
        },
        EnumSchema(:final List<String> enumValues) => <String, Object?>{
          'enum': <Object?>[...enumValues, if (nullable == true) null],
        },
        IntegerSchema(
          :final String? format,
          :final int? minimum,
          :final int? maximum,
        ) =>
          <String, Object?>{
            'format': ?format,
            'minimum': ?minimum,
            'maximum': ?maximum,
          },
        NumberSchema(
          :final String? format,
          :final double? minimum,
          :final double? maximum,
        ) =>
          <String, Object?>{
            'format': ?format,
            'minimum': ?minimum,
            'maximum': ?maximum,
          },
        BooleanSchema() => const <String, Object?>{},
        ArraySchema(
          :final Schema items,
          :final int? minItems,
          :final int? maxItems,
        ) =>
          <String, Object?>{
            'items': items.toJsonSchema(),
            'minItems': ?minItems,
            'maxItems': ?maxItems,
          },
        ObjectSchema(
          :final Map<String, Schema> properties,
          :final List<String>? optionalProperties,
          :final List<String>? propertyOrdering,
        ) =>
          <String, Object?>{
            'properties': <String, Object?>{
              for (final MapEntry<String, Schema> entry in properties.entries)
                entry.key: entry.value.toJsonSchema(),
            },
            'required': <String>[
              for (final String key in properties.keys)
                if (!(optionalProperties ?? const <String>[]).contains(key))
                  key,
            ],
            'additionalProperties': false,
            'propertyOrdering': ?propertyOrdering,
          },
        AnyOfSchema(:final List<Schema> anyOf) => <String, Object?>{
          'anyOf': <Object?>[for (final Schema s in anyOf) s.toJsonSchema()],
        },
      },
    };
  }

  /// Equal when [other] is of the same class and sends the same JSON.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Schema &&
          other.runtimeType == runtimeType &&
          jsonEquals(other.toJson(), toJson());

  @override
  int get hashCode => jsonHash(toJson());
}

/// A text [Schema].
final class StringSchema extends Schema {
  const StringSchema._({
    super.description,
    super.title,
    super.nullable,
    this.format,
  }) : super._();

  /// The format, for example `date-time`; sent as it is.
  final String? format;

  @override
  SchemaType get type => SchemaType.string;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    ...super.toJson(),
    'format': ?format,
  };
}

/// A text [Schema] with a fixed set of values; its format is `enum`.
final class EnumSchema extends Schema {
  EnumSchema._({
    required Iterable<String> enumValues,
    super.description,
    super.title,
    super.nullable,
  }) : enumValues = List<String>.unmodifiable(enumValues),
       super._();

  /// The allowed values; unmodifiable.
  final List<String> enumValues;

  @override
  SchemaType get type => SchemaType.string;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    ...super.toJson(),
    'format': 'enum',
    'enum': enumValues,
  };
}

/// A whole-number [Schema].
final class IntegerSchema extends Schema {
  const IntegerSchema._({
    super.description,
    super.title,
    super.nullable,
    this.format,
    this.minimum,
    this.maximum,
  }) : super._();

  /// The format: `int32` or `int64`.
  final String? format;

  /// The smallest allowed number.
  final int? minimum;

  /// The largest allowed number.
  final int? maximum;

  @override
  SchemaType get type => SchemaType.integer;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    ...super.toJson(),
    'format': ?format,
    'minimum': ?minimum,
    'maximum': ?maximum,
  };
}

/// A [Schema] of numbers with a fraction.
final class NumberSchema extends Schema {
  const NumberSchema._({
    super.description,
    super.title,
    super.nullable,
    this.format,
    this.minimum,
    this.maximum,
  }) : super._();

  /// The format: `float` or `double`.
  final String? format;

  /// The smallest allowed number.
  final double? minimum;

  /// The largest allowed number.
  final double? maximum;

  @override
  SchemaType get type => SchemaType.number;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    ...super.toJson(),
    'format': ?format,
    'minimum': ?minimum,
    'maximum': ?maximum,
  };
}

/// A true-or-false [Schema].
final class BooleanSchema extends Schema {
  const BooleanSchema._({super.description, super.title, super.nullable})
    : super._();

  @override
  SchemaType get type => SchemaType.boolean;
}

/// A [Schema] of lists.
final class ArraySchema extends Schema {
  const ArraySchema._({
    required this.items,
    super.description,
    super.title,
    super.nullable,
    this.minItems,
    this.maxItems,
  }) : super._();

  /// The schema of the elements.
  final Schema items;

  /// The fewest elements.
  final int? minItems;

  /// The most elements.
  final int? maxItems;

  @override
  SchemaType get type => SchemaType.array;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    ...super.toJson(),
    'items': items.toJson(),
    'minItems': ?minItems,
    'maxItems': ?maxItems,
  };
}

/// A [Schema] of objects with named properties.
final class ObjectSchema extends Schema {
  ObjectSchema._({
    required Map<String, Schema> properties,
    Iterable<String>? optionalProperties,
    Iterable<String>? propertyOrdering,
    super.description,
    super.title,
    super.nullable,
  }) : properties = Map<String, Schema>.unmodifiable(properties),
       optionalProperties = _checkOptional(properties, optionalProperties),
       propertyOrdering = propertyOrdering == null
           ? null
           : List<String>.unmodifiable(propertyOrdering),
       super._();

  /// The properties; unmodifiable.
  final Map<String, Schema> properties;

  /// The properties that may be absent; null when every property is required.
  final List<String>? optionalProperties;

  /// The order the model should write the properties in.
  final List<String>? propertyOrdering;

  @override
  SchemaType get type => SchemaType.object;

  @override
  Map<String, Object?> toJson() {
    final List<String> optional = optionalProperties ?? const <String>[];
    return <String, Object?>{
      ...super.toJson(),
      'properties': <String, Object?>{
        for (final MapEntry<String, Schema> entry in properties.entries)
          entry.key: entry.value.toJson(),
      },
      'required': <String>[
        for (final String key in properties.keys)
          if (!optional.contains(key)) key,
      ],
      'propertyOrdering': ?propertyOrdering,
    };
  }
}

/// A [Schema] of values that match at least one of several schemas; no `type` is sent.
final class AnyOfSchema extends Schema {
  AnyOfSchema._({required Iterable<Schema> schemas})
    : anyOf = List<Schema>.unmodifiable(schemas),
      super._();

  /// The alternatives; unmodifiable.
  final List<Schema> anyOf;

  @override
  SchemaType get type => SchemaType.anyOf;

  @override
  Map<String, Object?> toJson() => <String, Object?>{
    ...super.toJson(),
    'anyOf': <Object?>[for (final Schema schema in anyOf) schema.toJson()],
  };
}

/// A JSON Schema written by hand, sent as it is in `responseJsonSchema`.
@immutable
final class JsonSchema {
  /// Wraps [json]. The map is kept as given; do not change it afterwards.
  const JsonSchema(this.json);

  /// The schema as a JSON object.
  final Map<String, Object?> json;
}

List<String>? _checkOptional(
  Map<String, Schema> properties,
  Iterable<String>? optionalProperties,
) {
  if (optionalProperties == null) {
    return null;
  }
  final List<String> names = List<String>.unmodifiable(optionalProperties);
  for (final String name in names) {
    if (!properties.containsKey(name)) {
      throw ArgumentError.value(
        name,
        'optionalProperties',
        'Not a key of properties',
      );
    }
  }
  return names;
}
