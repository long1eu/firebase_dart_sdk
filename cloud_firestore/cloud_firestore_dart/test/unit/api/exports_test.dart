// Names the public library exports.

import 'package:cloud_firestore_dart/cloud_firestore_dart.dart';
import 'package:test/test.dart';

import '../../util/test_hygiene.dart';

void main() {
  checkTestsLeaveNothingBehind();

  test('ServerTimestampBehavior is exported from the library', () {
    expect(ServerTimestampBehavior.values, hasLength(3));
  });
}
