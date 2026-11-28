// App Check specification v3, 5.2 and 5.11 rules 8 and 9: the debug provider accepts only a
// version 4 UUID, never shows it, and generates new ones.
import 'package:firebase_app_check_dart/firebase_app_check_dart.dart';
import 'package:test/test.dart';

final RegExp _lowercaseUuid4 = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$',
);

/// Every text of [error] a caller could print.
List<String> _textsOf(ArgumentError error) => <String>[
  '$error',
  '${error.message}',
  '${error.name}',
  '${error.invalidValue}',
];

void main() {
  group('accepted', () {
    const List<String> accepted = <String>[
      'deb00000-0000-4000-8000-00000000dead',
      'DEB00000-0000-4000-8000-00000000DEAD',
      'DeB00000-0000-4000-B000-00000000dEaD',
      '01234567-89ab-4cde-9f01-23456789abcd',
      'ffffffff-ffff-4fff-afff-ffffffffffff',
      '00000000-0000-4000-b000-000000000000',
    ];
    for (final String value in accepted) {
      test(value, () {
        expect(
          DebugAppCheckProvider(debugToken: value),
          isA<DebugAppCheckProvider>(),
        );
      });
    }
  });

  group('refused, with no value in the error', () {
    const Map<String, String> refused = <String, String>{
      'a version 1 UUID': 'd9428888-122b-11e1-b85c-61cd3cbb3210',
      'a version 5 UUID': 'a6edc906-2f9f-5fb2-a373-efac406f0ef2',
      'variant c': 'deb00000-0000-4000-c000-00000000dead',
      'variant 7': 'deb00000-0000-4000-7000-00000000dead',
      'no dashes': 'deb000000000400080000000000dead1',
      'in braces': '{deb00000-0000-4000-8000-00000000dead}',
      'a leading space': ' deb00000-0000-4000-8000-00000000dead',
      'a trailing new line': 'deb00000-0000-4000-8000-00000000dead\n',
      'a letter that is not hex': 'deb0000g-0000-4000-8000-00000000dead',
      'one digit short': 'deb00000-0000-4000-8000-00000000dea',
      'one digit long': 'deb00000-0000-4000-8000-00000000dead0',
      'a word': 'not-a-debug-token-at-all',
    };
    refused.forEach((String name, String value) {
      test(name, () {
        expect(
          () => DebugAppCheckProvider(debugToken: value),
          throwsA(
            isA<ArgumentError>()
                .having((ArgumentError e) => e.name, 'name', 'debugToken')
                .having(
                  (ArgumentError e) => _textsOf(e)
                      .where(
                        (String text) => text.toLowerCase().contains(
                          value.trim().toLowerCase(),
                        ),
                      )
                      .toList(),
                  'texts that hold the value',
                  isEmpty,
                ),
          ),
        );
      });
    });

    test('the empty string', () {
      expect(
        () => DebugAppCheckProvider(debugToken: ''),
        throwsA(
          isA<ArgumentError>()
              .having((ArgumentError e) => e.name, 'name', 'debugToken')
              .having(
                (ArgumentError e) => e.invalidValue,
                'invalidValue',
                isNull,
              ),
        ),
      );
    });
  });

  test('toString shows no debug token', () {
    const String value = 'deb00000-0000-4000-8000-00000000dead';
    final DebugAppCheckProvider provider = DebugAppCheckProvider(
      debugToken: value,
    );

    expect('$provider', 'DebugAppCheckProvider(<redacted>)');
  });

  group('generateDebugToken()', () {
    test('is a lowercase version 4 UUID', () {
      final String token = DebugAppCheckProvider.generateDebugToken();

      expect(token, hasLength(36));
      expect(token, matches(_lowercaseUuid4));
    });

    test('is accepted by the constructor', () {
      expect(
        DebugAppCheckProvider(
          debugToken: DebugAppCheckProvider.generateDebugToken(),
        ),
        isA<DebugAppCheckProvider>(),
      );
    });

    test('is new each time, and its random digits take every value', () {
      final Set<String> tokens = <String>{
        for (int i = 0; i < 256; i++)
          DebugAppCheckProvider.generateDebugToken(),
      };

      expect(tokens, hasLength(256));
      for (final String token in tokens) {
        expect(token, matches(_lowercaseUuid4));
      }
      // The variant digit is one of 8, 9, a, b; with 256 draws each one appears (the chance
      // that one is missing is about 4 × 0.75^256).
      expect(
        <String>{for (final String token in tokens) token[19]},
        <String>{'8', '9', 'a', 'b'},
      );
      // A free digit takes all sixteen values.
      expect(<String>{
        for (final String token in tokens) token[0],
      }, hasLength(16));
    });
  });
}
