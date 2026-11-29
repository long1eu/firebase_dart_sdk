// The additive Dart-style names: FirestoreErrorCode.fromCode, SetOptions.merge/mergeFields, Iterable arguments of
// Filter.or/and and FieldValue.arrayUnion/arrayRemove, and the deprecated spelling of setIndexConfigurationFromJson.
// ignore_for_file: deprecated_member_use_from_same_package

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:test/test.dart';

void main() {
  group('FirestoreErrorCode.fromCode', () {
    test('maps every code string to its constant', () {
      for (final FirestoreErrorCode code in FirestoreErrorCode.values) {
        expect(FirestoreErrorCode.fromCode(code.code), code);
      }
    });

    test('maps an unknown string to unknown', () {
      expect(
        FirestoreErrorCode.fromCode('no-such-code'),
        FirestoreErrorCode.unknown,
      );
      expect(FirestoreErrorCode.fromCode(''), FirestoreErrorCode.unknown);
    });

    test('errorCode of an exception agrees with its code string', () {
      for (final FirestoreErrorCode code in FirestoreErrorCode.values) {
        final FirestoreException e = FirestoreException(
          errorCode: code,
          message: 'm',
        );
        expect(e.code, code.code);
        expect(FirestoreErrorCode.fromCode(e.code), e.errorCode);
      }
    });
  });

  group('SetOptions', () {
    test('merge() is SetOptions(merge: true)', () {
      expect(const SetOptions.merge(), const SetOptions(merge: true));
      expect(
        const SetOptions.merge().hashCode,
        const SetOptions(merge: true).hashCode,
      );
      expect(const SetOptions.merge().merge, isTrue);
      expect(const SetOptions.merge().mergeFields, isNull);
    });

    test('mergeFields() is SetOptions(mergeFields: ...)', () {
      const SetOptions options = SetOptions.mergeFields(<Object>['a', 'b.c']);
      expect(options, const SetOptions(mergeFields: <Object>['a', 'b.c']));
      expect(
        options.hashCode,
        const SetOptions(mergeFields: <Object>['a', 'b.c']).hashCode,
      );
      expect(options.merge, isTrue);
      expect(options.mergeFields, hasLength(2));
    });
  });

  group('Iterable arguments', () {
    test('Filter.or and Filter.and take any Iterable', () {
      final Filter a = Filter('a', isEqualTo: 1);
      final Filter b = Filter('b', isEqualTo: 2);
      expect(Filter.or(<Filter>[a, b]), Filter.or(<Filter>{a, b}));
      expect(
        Filter.and(<Filter>[a, b]),
        Filter.and(<Filter>[a, b].map((Filter f) => f)),
      );
      expect(Filter.and(<Filter>[a, b]), isNot(Filter.or(<Filter>[a, b])));
    });

    test('the filters are copied', () {
      final List<Filter> filters = <Filter>[Filter('a', isEqualTo: 1)];
      final Filter or = Filter.or(filters);
      filters.add(Filter('b', isEqualTo: 2));
      expect(or, Filter.or(<Filter>[Filter('a', isEqualTo: 1)]));
    });

    test('arrayUnion and arrayRemove take any Iterable', () {
      expect(
        FieldValue.arrayUnion(<int>{1, 2}),
        FieldValue.arrayUnion(<Object?>[1, 2]),
      );
      expect(
        FieldValue.arrayRemove(<int>[1, 2].map((int i) => i)),
        FieldValue.arrayRemove(<Object?>[1, 2]),
      );
      expect(
        FieldValue.arrayUnion(<Object?>[1]),
        isNot(FieldValue.arrayRemove(<Object?>[1])),
      );
    });

    test('the elements are copied', () {
      final List<Object?> elements = <Object?>[1];
      final FieldValue value = FieldValue.arrayUnion(elements);
      elements.add(2);
      expect(value, FieldValue.arrayUnion(<Object?>[1]));
    });
  });
}
