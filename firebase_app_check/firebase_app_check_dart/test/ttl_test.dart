import 'package:firebase_app_check_dart/src/ttl.dart';
import 'package:test/test.dart';

void main() {
  group('parseTtl', () {
    const Duration sevenDays = Duration(days: 7);
    final Map<String, Duration> accepted = <String, Duration>{
      '3600s': const Duration(seconds: 3600),
      '60s': const Duration(seconds: 60),
      '61.5s': const Duration(milliseconds: 61500),
      '61.123456789s': const Duration(milliseconds: 61123),
      '604800s': sevenDays,
      '604801s': sevenDays,
      '999999999s': sevenDays,
    };
    accepted.forEach((String input, Duration expected) {
      test('"$input" gives $expected', () {
        expect(parseTtl(input), expected);
      });
    });

    const List<String> refused = <String>[
      '59.999s',
      '0.5s',
      '3600',
      '-3600s',
      '1e3s',
      ' 3600s',
      '3600s ',
      '٣٦٠٠s',
      '3600S',
      '.5s',
      '3600.s',
      '1.2.3s',
      '1234567890s',
    ];
    for (final String input in refused) {
      test('"$input" gives null', () {
        expect(parseTtl(input), isNull);
      });
    }

    test('a value that is not a string gives null', () {
      expect(parseTtl(3600), isNull);
      expect(parseTtl(null), isNull);
      expect(parseTtl(<Object>['3600s']), isNull);
    });
  });
}
