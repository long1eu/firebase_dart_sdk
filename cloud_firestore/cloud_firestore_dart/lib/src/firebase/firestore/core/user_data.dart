// File created by
// Lung Razvan <long1eu>
// on 15/10/2018

import 'package:cloud_firestore_dart/src/firebase/firestore/model/document_key.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/field_path.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/field_mask.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/field_transform.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/mutation.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/patch_mutation.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/precondition.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/set_mutation.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/mutation/transform_operation.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/model/value/field_value.dart';
import 'package:cloud_firestore_dart/src/firebase/firestore/util/assert.dart';

/// Represents what type of API method provided the data being parsed; useful for determining which error conditions
/// apply during parsing and providing better error messages.
class UserDataSource {
  const UserDataSource._(this._value);

  final int _value;

  /// The data comes from a regular Set operation, without merge.
  static const UserDataSource set = UserDataSource._(0);

  /// The data comes from a Set operation with merge enabled.
  static const UserDataSource mergeSet = UserDataSource._(1);

  /// The data comes from an Update operation.
  static const UserDataSource update = UserDataSource._(2);

  /// Indicates the source is a where clause, cursor bound, arrayUnion() element, etc. Of note,
  /// UserDataParseContext.isWrite() will return false.
  static const UserDataSource argument = UserDataSource._(3);

  /// Indicates that the source is an argument that may directly contain nested arrays (e.g. the operand of a `whereIn`
  /// or `whereNotIn` query).
  static const UserDataSource arrayArgument = UserDataSource._(4);

  /// => The name of the source, as it is shown in the error messages about invalid data.
  String get name => _stringValues[_value];

  /// All the sources, in declaration order, which is the order of their internal value.
  static const List<UserDataSource> values = <UserDataSource>[
    set,
    mergeSet,
    update,
    argument,
    arrayArgument,
  ];

  static const List<String> _stringValues = <String>[
    'set',
    'mergeSet',
    'update',
    'argument',
    'arrayArgument',
  ];
}

/// A `context` object that wraps a [UserDataParseAccumulator] and refers to a specific location in a user-supplied
/// document. Instances are created and passed around while traversing user data during parsing in order to conveniently
/// accumulate data in the [UserDataParseAccumulator].
class UserDataParseContext {
  /// Initializes a [UserDataParseContext] with the given source and path.
  ///
  /// The [path] within the object being parsed, which could be an empty path (in which case the context represents the
  /// root of the data being parsed), or a nonempty path (indicating the context represents a nested location within the
  /// data). The [arrayElement] specifies whether or not this context corresponds to an element of an array.
  // TODO(long1eu): We don't support array paths right now, so path can be null to indicate the context represents any
  //  location within an array (in which case certain features will not work and errors will be somewhat compromised).
  const UserDataParseContext._(
    this._accumulator,
    this.path, {
    required this.arrayElement,
  });

  static const String _reservedFieldDesignator = '__';

  final UserDataParseAccumulator _accumulator;

  /// The current path being parsed.
  // TODO(long1eu): path should never be null, but we don't support array paths right now.
  final FieldPath? path;

  /// Whether or not this context corresponds to an element of an array.
  final bool arrayElement;

  /// What type of API method provided the data being parsed; useful for determining which error conditions apply during
  /// parsing and providing better error messages.
  UserDataSource get dataSource => _accumulator.dataSource;

  /// The public API method the data is parsed for, see
  /// [UserDataParseAccumulator.methodName].
  String? get methodName => _accumulator.methodName;

  /// The document the data is written to, if any.
  DocumentKey? get targetDoc => _accumulator.targetDoc;

  /// Returns true for the non-query parse contexts (Set, MergeSet and Update).
  bool get isWrite {
    switch (_accumulator.dataSource) {
      case UserDataSource.set:
      case UserDataSource.mergeSet:
      case UserDataSource.update:
        return true;
      case UserDataSource.argument:
      case UserDataSource.arrayArgument:
        return false;
      default:
        throw fail(
          'Unexpected case for UserDataSource: '
          '${_accumulator.dataSource.name}',
        );
    }
  }

  /// Returns the context of the child field [fieldName] of this location, which validates the segment.
  UserDataParseContext childContextForSegment(String fieldName) {
    final FieldPath? path = this.path;
    final FieldPath? childPath = path?.appendSegment(fieldName);
    final UserDataParseContext context = UserDataParseContext._(
      _accumulator,
      childPath,
      arrayElement: false,
    );
    return context.._validatePathSegment(fieldName);
  }

  /// Returns the context of the child at [fieldPath] below this location, which validates the path.
  UserDataParseContext childContextForField(FieldPath fieldPath) {
    final FieldPath? path = this.path;
    final FieldPath? childPath = path?.appendField(fieldPath);
    final UserDataParseContext context = UserDataParseContext._(
      _accumulator,
      childPath,
      arrayElement: false,
    );
    return context.._validatePath();
  }

  /// Returns the context of an element of an array at this location. The path
  /// is lost (null) because array paths are not supported.
  UserDataParseContext childContextForArrayIndex(int arrayIndex) {
    // TODO(long1eu): We don't support array paths right now; so make path null.
    return UserDataParseContext._(
      _accumulator,
      /*path:*/ null,
      arrayElement: true,
    );
  }

  /// Adds the given [fieldPath] to the accumulated FieldMask.
  void addToFieldMask(FieldPath fieldPath) {
    _accumulator.addToFieldMask(fieldPath);
  }

  /// Adds a transformation for the given field path.
  void addToFieldTransforms(
    FieldPath fieldPath,
    TransformOperation transformOperation,
  ) {
    _accumulator.addToFieldTransforms(fieldPath, transformOperation);
  }

  /// Creates an error including the given reason, the API method, the current
  /// field path and the target document.
  Error createError(String reason) {
    return createUserDataError(
      reason,
      methodName: _accumulator.methodName,
      hasConverter: _accumulator.hasConverter,
      path: path,
      targetDoc: _accumulator.targetDoc,
    );
  }

  void _validatePath() {
    // TODO(long1eu): Remove null check once we have proper paths for fields within arrays.
    final FieldPath? path = this.path;
    if (path == null) {
      return;
    }
    for (int i = 0; i < path.length; i++) {
      _validatePathSegment(path.getSegment(i));
    }
  }

  void _validatePathSegment(String segment) {
    if (segment.isEmpty) {
      throw createError('Document fields must not be empty');
    }

    if (isWrite &&
        segment.startsWith(_reservedFieldDesignator) &&
        segment.endsWith(_reservedFieldDesignator)) {
      throw createError('Document fields cannot begin and end with "__"');
    }
  }
}

/// The result of parsing document data (e.g. for a setData call).
class UserDataParsedSetData {
  /// Holds the data, the optional field mask (non-null only for a merge) and the transforms of a set.
  UserDataParsedSetData(this._data, this._fieldMask, this._fieldTransforms);

  final ObjectValue _data;
  final FieldMask? _fieldMask;
  final List<FieldTransform> _fieldTransforms;

  /// Builds the mutation for [key]: a patch when a field mask is set (merge), a
  /// set otherwise.
  Mutation toMutation(DocumentKey key, Precondition precondition) {
    final FieldMask? fieldMask = _fieldMask;
    if (fieldMask != null) {
      return PatchMutation(
        key,
        _data,
        fieldMask,
        precondition,
        _fieldTransforms,
      );
    } else {
      return SetMutation(key, _data, precondition, _fieldTransforms);
    }
  }
}

/// The result of parsing 'update' data (i.e. for an updateData call).
class UserDataParsedUpdateData {
  /// Holds the data, the field mask of the fields to change and the transforms of an update.
  UserDataParsedUpdateData(this._data, this._fieldMask, this.fieldTransforms);

  final ObjectValue _data;

  final FieldMask _fieldMask;

  /// The transforms, such as server timestamps and increments, that the backend computes when the update is applied.
  final List<FieldTransform> fieldTransforms;

  /// Builds the patch mutation that applies the update to [key].
  Mutation toMutation(DocumentKey key, Precondition precondition) {
    return PatchMutation(key, _data, _fieldMask, precondition, fieldTransforms);
  }
}

/// Accumulates the side-effect results of parsing user input. These include:
///
/// * The field mask naming all the fields that have values.
/// * The transform operations that must be applied in the batch to implement server-generated behavior. In the wire
/// protocol these are encoded separately from the Value.
class UserDataParseAccumulator {
  /// [dataSource] indicates what kind of API method this data came from.
  /// [methodName], [targetDoc] and [hasConverter] describe the call in the
  /// error messages, see [createUserDataError].
  UserDataParseAccumulator(
    this.dataSource, {
    this.methodName,
    this.targetDoc,
    this.hasConverter = false,
  }) : _fieldMask = <FieldPath>{},
       fieldTransforms = <FieldTransform>[];

  /// What type of API method provided the data being parsed; useful for determining which error conditions apply during
  /// parsing and providing better error messages.
  final UserDataSource dataSource;

  /// The public API method that received the data, for example
  /// `DocumentReference.set`, or null when the data is not parsed for one.
  final String? methodName;

  /// The document the data is written to, if any.
  final DocumentKey? targetDoc;

  /// Whether the data was produced by the `toFirestore()` of a converter.
  final bool hasConverter;

  /// Accumulates a list of the field paths found while parsing the data.
  final Set<FieldPath> _fieldMask;

  /// Accumulates a list of field transforms found while parsing the data.
  final List<FieldTransform> fieldTransforms;

  /// Returns a new [UserDataParseContext] representing the root of a user document.
  UserDataParseContext get rootContext {
    return UserDataParseContext._(
      this,
      FieldPath.emptyPath,
      arrayElement: false,
    );
  }

  /// Returns true if the given [fieldPath] was encountered in the current document.
  bool contains(FieldPath fieldPath) {
    for (final FieldPath field in _fieldMask) {
      if (fieldPath.isPrefixOf(field)) {
        return true;
      }
    }

    for (final FieldTransform fieldTransform in fieldTransforms) {
      if (fieldPath.isPrefixOf(fieldTransform.fieldPath)) {
        return true;
      }
    }

    return false;
  }

  /// Adds the given [fieldPath] to the accumulated [FieldMask].
  void addToFieldMask(FieldPath fieldPath) {
    _fieldMask.add(fieldPath);
  }

  /// Adds a transformation for the given field path.
  void addToFieldTransforms(
    FieldPath fieldPath,
    TransformOperation transformOperation,
  ) {
    fieldTransforms.add(FieldTransform(fieldPath, transformOperation));
  }

  /// Wraps the given [data] and (Optional) [userFieldMask] along with any accumulated transforms that are covered by
  /// the given field mask into a [UserDataParsedSetData] that represents a user-issued merge.
  ///
  /// [data] represents the converted user values and the (Optional) [userFieldMask] is the user-supplied field mask
  /// that masks out any changes that have been accumulated so far.
  ///
  /// Returns [UserDataParsedSetData] that wraps the contents of this [UserDataParseAccumulator].
  ///
  /// (Optional) The field mask in the result will be the [userFieldMask] and only transforms that are covered by the
  /// mask will be included.
  UserDataParsedSetData toMergeData(
    ObjectValue data, [
    FieldMask? userFieldMask,
  ]) {
    if (userFieldMask == null) {
      return UserDataParsedSetData(
        data,
        FieldMask(_fieldMask),
        fieldTransforms.toList(growable: false),
      );
    }

    final List<FieldTransform> coveredFieldTransforms = <FieldTransform>[];

    for (final FieldTransform parsedTransform in fieldTransforms) {
      if (userFieldMask.covers(parsedTransform.fieldPath)) {
        coveredFieldTransforms.add(parsedTransform);
      }
    }

    return UserDataParsedSetData(
      data,
      userFieldMask,
      coveredFieldTransforms.toList(growable: false),
    );
  }

  /// Wraps the given [data] along with any accumulated transforms into a [UserDataParsedSetData] that represents a
  /// user-issued Set.
  ///
  /// Return [UserDataParsedSetData] that wraps the contents of this [UserDataParseAccumulator].
  UserDataParsedSetData toSetData(ObjectValue data) {
    return UserDataParsedSetData(
      data,
      /*fieldMask:*/ null,
      fieldTransforms.toList(growable: false),
    );
  }

  /// Wraps the given [data] along with any accumulated field mask and transforms into a [UserDataParsedUpdateData] that
  /// represents a user-issued Update.
  ///
  /// Returns [UserDataParsedSetData] that wraps the contents of this [UserDataParseAccumulator].
  UserDataParsedUpdateData toUpdateData(ObjectValue data) {
    return UserDataParsedUpdateData(
      data,
      FieldMask(_fieldMask),
      fieldTransforms.toList(growable: false),
    );
  }
}

/// Creates the error for invalid user data, worded like the JS SDK:
/// "Function DocumentReference.set() called with invalid data. REASON (found
/// in field a in document c/d)", with " (via `toFirestore()`)" after "invalid
/// data" when [hasConverter] is set. Without a [methodName] the message starts
/// with "Invalid data." instead.
Error createUserDataError(
  String reason, {
  String? methodName,
  bool hasConverter = false,
  FieldPath? path,
  DocumentKey? targetDoc,
}) {
  final StringBuffer message = StringBuffer();
  if (methodName == null) {
    message.write('Invalid data');
  } else {
    message.write('Function $methodName() called with invalid data');
  }
  if (hasConverter) {
    message.write(' (via `toFirestore()`)');
  }
  message.write('. $reason');
  final bool hasPath = path != null && path.isNotEmpty;
  if (hasPath || targetDoc != null) {
    message.write(' (found');
    if (hasPath) {
      message.write(' in field $path');
    }
    if (targetDoc != null) {
      message.write(' in document ${targetDoc.path}');
    }
    message.write(')');
  }
  return ArgumentError(message.toString());
}
