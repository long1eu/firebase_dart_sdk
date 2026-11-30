// Tests of tool/analytics_probe.dart. Nothing here reaches the network: the validation server is a fake
// that decides from the body, the way the real one answered in the run of 2026-11-29.
import 'dart:convert';

import 'package:test/test.dart';

import '../../analytics_probe.dart';

const String secret = 's3cr3t-API-value';

ProbeRun newRun() => ProbeRun(
  clientId: '123456789.1764444707',
  controlClientId: null,
  sessionId: 1764444707,
  tag: 'abc234',
  start: DateTime.utc(2026, 11, 29, 19, 30),
);

int sizeOf(Map<String, Object?> body) => utf8.encode(jsonEncode(body)).length;

List<Map<String, Object?>> eventsOf(Map<String, Object?> body) =>
    (body['events']! as List).cast<Map<String, Object?>>();

Map<String, Object?> paramsOf(Map<String, Object?> body) =>
    eventsOf(body).first['params']! as Map<String, Object?>;

String validationAnswer(List<Map<String, String>> messages) =>
    jsonEncode(<String, Object?>{'validationMessages': messages});

/// A validation server with set limits: page_location up to [maxLocation] characters, other text values up
/// to [maxValue] UTF-8 bytes, bodies up to [maxBody] bytes, and no firebase_ user properties. It echoes the
/// secret in a long message, as a careless server could, and records every body it gets.
class FakeValidationServer {
  FakeValidationServer({
    this.maxLocation = 500,
    this.maxValue = 100,
    this.maxBody = 100000,
  });

  final int maxLocation;
  final int maxValue;
  final int maxBody;
  final List<Map<String, Object?>> received = <Map<String, Object?>>[];

  Future<ProbeResponse?> call(Map<String, Object?> body) async {
    received.add(body);
    expect(body['validation_behavior'], 'ENFORCE_RECOMMENDATIONS');
    final messages = <Map<String, String>>[];
    if (sizeOf(body) > maxBody) {
      messages.add(<String, String>{
        'fieldPath': '',
        'description':
            'The request size is larger than the maximum size supported by Google Analytics.',
        'validationCode': 'VALUE_OUT_OF_BOUNDS',
      });
    }
    final properties = body['user_properties']! as Map<String, Object?>;
    for (final name in properties.keys) {
      if (name.startsWith('firebase_')) {
        messages.add(<String, String>{
          'fieldPath': 'user_properties.$name',
          'description':
              'User property has name [$name] which starts with reserved prefix [firebase_]',
          'validationCode': 'NAME_RESERVED',
        });
      }
    }
    for (final event in eventsOf(body)) {
      final params = event['params']! as Map<String, Object?>;
      for (final MapEntry(:key, :value) in params.entries) {
        if (value is! String) {
          continue;
        }
        final max = key == 'page_location' ? maxLocation : maxValue;
        final length = key == 'page_location'
            ? value.length
            : utf8.encode(value).length;
        if (length > max) {
          messages.add(<String, String>{
            'fieldPath': 'events[0].params.$key',
            'description':
                'Event at index: [0] has parameter [$key] with value [$value] (key $secret) which is longer '
                'than max characters [$max].',
            'validationCode': 'VALUE_TOO_LONG',
          });
        }
      }
    }
    return ProbeResponse(200, 'application/json', validationAnswer(messages));
  }
}

void main() {
  group('Redactor', () {
    final redact = Redactor(secret);

    test('leaves a short text as it is, without the secret', () {
      expect(redact('fine'), 'fine');
      expect(
        redact('key=$secret&x=${Uri.encodeQueryComponent(secret)}'),
        'key=<api secret>&x=<api secret>',
      );
    });

    test(
      'cuts a long text in the middle and keeps the stated maximum at its end',
      () {
        final long =
            'VALUE_TOO_LONG at events[0].params.page_location: Event at index: [0] has parameter '
            '[page_location] with value [https://probe.example/${'a' * 978}] (secret $secret) which is '
            'longer than max characters [420].';
        final out = redact(long);
        expect(out.length, Redactor.maxTextLength);
        expect(
          out,
          startsWith('VALUE_TOO_LONG at events[0].params.page_location'),
        );
        expect(out, endsWith('longer than max characters [420].'));
        expect(out, contains('…'));
        expect(out, contains('<api secret>'));
        expect(out, isNot(contains(secret)));
        expect(statedMax(<String>[out]), 420);
      },
    );

    test('removes control characters', () {
      expect(redact('a\x1b[31mb'), 'a[31mb');
    });
  });

  group('statedMax', () {
    test('reads the number of "max characters [N]"', () {
      expect(
        statedMax(<String>[
          'VALUE_TOO_LONG: ... longer than max characters [100].',
        ]),
        100,
      );
      expect(statedMax(<String>['no limit here', 'maximum length [36]']), 36);
    });

    test('is null when no message states one', () {
      expect(
        statedMax(<String>['starts with reserved prefix [firebase_]']),
        isNull,
      );
      expect(
        statedMax(<String>[
          'The request size is larger than the maximum size supported.',
        ]),
        isNull,
      );
    });
  });

  group('informationalChecks', () {
    final checks = newRun().informationalChecks();
    final byId = <String, ProbeCheck>{
      for (final check in checks) check.id: check,
    };

    test('numbers the steps 1b to 1q, each once, in the order they run', () {
      expect(checks.map((check) => check.id), <String>[
        for (final letter in 'bcdefghijklmnopq'.split('')) '1$letter',
      ]);
      for (final check in checks) {
        expect(check.title, startsWith('${check.id}. Question '));
        expect(check.body['validation_behavior'], 'ENFORCE_RECOMMENDATIONS');
      }
    });

    test('sends page_location values of the stated lengths', () {
      for (final MapEntry(key: id, value: length)
          in ProbeRun.pageLocationSteps.entries) {
        final params = paramsOf(byId[id]!.body);
        expect(eventsOf(byId[id]!.body).single['name'], 'page_view');
        expect((params['page_location']! as String).length, length, reason: id);
        expect(byId[id]!.title, contains('$length characters'));
      }
    });

    test(
      'sends non-ASCII values of 100, 50, 34 and 33 ă and names their byte and encoded sizes',
      () {
        const expected = <String, (int, int, int)>{
          '1h': (100, 200, 600),
          '1n': (50, 100, 300),
          '1o': (34, 68, 204),
          '1p': (33, 66, 198),
        };
        for (final MapEntry(key: id, value: (count, bytes, encoded))
            in expected.entries) {
          expect(ProbeRun.nonAsciiSteps[id], count);
          expect(paramsOf(byId[id]!.body)['probe_text'], 'ă' * count);
          expect(byId[id]!.title, contains('$count non-ASCII characters'));
          expect(
            byId[id]!.title,
            contains('$bytes UTF-8 bytes, $encoded percent-encoded'),
          );
        }
      },
    );

    test('builds bodies of exactly 130,000, 133,120 and 129,999 bytes', () {
      expect(sizeOf(byId['1i']!.body), 130000);
      expect(sizeOf(byId['1j']!.body), 133120);
      expect(sizeOf(byId['1q']!.body), 129999);
    });

    test('sends a device block in 1b only', () {
      for (final check in checks) {
        expect(
          check.body.containsKey('device'),
          check.id == '1b',
          reason: check.id,
        );
      }
    });
  });

  group('searchBodySize', () {
    Future<List<String>?> Function(int, int) serverWithLimit(
      int limit,
      List<int> asked,
    ) => (bytes, request) async {
      asked.add(bytes);
      expect(request, asked.length);
      return bytes <= limit
          ? <String>[]
          : <String>['VALUE_OUT_OF_BOUNDS at : The request size is larger.'];
    };
    const sizeRefusal = <String>[
      'VALUE_OUT_OF_BOUNDS at : The request size is larger than the maximum.',
    ];

    test(
      'brackets the limit to within 512 bytes in at most 10 requests',
      () async {
        for (final limit in <int>[
          60000,
          60001,
          64000,
          99999,
          100000,
          128999,
          129998,
        ]) {
          final asked = <int>[];
          final result = await searchBodySize(
            at129999: sizeRefusal,
            at130000: sizeRefusal,
            probe: serverWithLimit(limit, asked),
          );
          expect(asked.first, 60000);
          expect(result.requests, asked.length);
          expect(result.requests, lessThanOrEqualTo(10));
          expect(result.accepted, lessThanOrEqualTo(limit), reason: '$limit');
          expect(result.refused, greaterThan(limit), reason: '$limit');
          expect(result.refused! - result.accepted!, lessThanOrEqualTo(512));
          expect(
            result.summary,
            contains('The largest accepted body is between'),
          );
        }
      },
    );

    test('is skipped when 129,999 bytes were accepted', () async {
      final result = await searchBodySize(
        at129999: const <String>[],
        at130000: sizeRefusal,
        probe: (_, _) => fail('no request expected'),
      );
      expect(
        (result.accepted, result.refused, result.requests),
        (129999, 130000, 0),
      );
    });

    test('is skipped when 129,999 bytes were not refused for size', () async {
      final result = await searchBodySize(
        at129999: null,
        at130000: sizeRefusal,
        probe: (_, _) => fail('no request expected'),
      );
      expect(result.requests, 0);
      expect(result.accepted, isNull);
    });

    test('stops when the lower bound is refused too', () async {
      final asked = <int>[];
      final result = await searchBodySize(
        at129999: sizeRefusal,
        at130000: sizeRefusal,
        probe: serverWithLimit(50000, asked),
      );
      expect(asked, <int>[60000]);
      expect(result.refused, 60000);
      expect(result.summary, contains('below the search range'));
    });

    test('stops at a refusal that is not for size', () async {
      var calls = 0;
      final result = await searchBodySize(
        at129999: sizeRefusal,
        at130000: sizeRefusal,
        probe: (bytes, _) async {
          calls++;
          return calls == 1
              ? <String>[]
              : <String>['VALUE_INVALID at events: something else'];
        },
      );
      expect(calls, 2);
      expect(result.summary, contains('the search stopped there'));
    });
  });

  group('nonAsciiReading', () {
    const tooLong = <String>[
      'VALUE_TOO_LONG at events[0].params.probe_text: longer than max characters [100].',
    ];
    const ok = <String>[];

    test('names UTF-8 bytes when 50 ă pass and 100 do not', () {
      final reading = nonAsciiReading(<int, List<String>?>{
        100: tooLong,
        50: ok,
        34: ok,
        33: ok,
      }, control: tooLong);
      expect(reading, contains('consistent with UTF-8 bytes (2 per ă)'));
      expect(reading, isNot(contains('percent-encoded')));
    });

    test('names the percent-encoded length when all are refused', () {
      final reading = nonAsciiReading(<int, List<String>?>{
        100: tooLong,
        50: tooLong,
        34: tooLong,
        33: tooLong,
      }, control: tooLong);
      expect(
        reading,
        contains('consistent with the percent-encoded length (6 per ă)'),
      );
    });

    test('says something else when 33 pass and 34 do not', () {
      final reading = nonAsciiReading(<int, List<String>?>{
        100: tooLong,
        50: tooLong,
        34: tooLong,
        33: ok,
      }, control: tooLong);
      expect(reading, contains('something else'));
    });

    test('tells nothing when the ASCII control was accepted', () {
      expect(
        nonAsciiReading(<int, List<String>?>{100: ok}, control: ok),
        contains('tell nothing'),
      );
    });
  });

  group('pageLocationReading', () {
    test(
      'names the largest accepted and smallest refused length and the stated maximum',
      () {
        final reading = pageLocationReading(<int, List<String>?>{
          100: const <String>[],
          420: const <String>[],
          999: const <String>[
            'VALUE_TOO_LONG: longer than max characters [500].',
          ],
          1000: const <String>[
            'VALUE_TOO_LONG: longer than max characters [500].',
          ],
        });
        expect(
          reading,
          'accepted up to 420 characters; refused from 999; the server states a maximum of 500.',
        );
      },
    );
  });

  test(
    'runValidationChecks sends 1b to 1r to the validation server and summarises them',
    () async {
      final server = FakeValidationServer();
      final out = StringBuffer();
      final results = await runValidationChecks(
        newRun(),
        server.call,
        Redactor(secret),
        out,
      );
      final text = out.toString();

      // 16 fixed steps, then the search: 60,000 and then halving towards 100,000 until 512 bytes apart.
      expect(results.keys.length, 16);
      final searched = server.received.skip(16).map(sizeOf).toList();
      expect(searched.first, 60000);
      expect(searched.length, lessThanOrEqualTo(maxSearchRequests));
      for (final (index, bytes) in searched.indexed) {
        expect(
          text,
          contains(
            '1r.${index + 1}. Question 5, search: a body of exactly $bytes bytes',
          ),
        );
      }

      expect(results['1b'], isEmpty);
      expect(results['1c'], hasLength(1));
      expect(
        results['1c']!.single,
        startsWith('NAME_RESERVED at user_properties.firebase_exp_1'),
      );
      expect(
        results['1f']!.single,
        endsWith('longer than max characters [500].'),
      );
      expect(text, contains('Stated maximum: 500'));
      expect(
        text,
        contains(
          'Question 3 (page_location): accepted up to 420 characters; refused from 999; '
          'the server states a maximum of 500.',
        ),
      );
      expect(text, contains('Question 4 (non-ASCII):'));
      expect(text, contains('consistent with UTF-8 bytes'));
      expect(
        text,
        contains(
          'Question 5 (body size): The largest accepted body is between',
        ),
      );
      expect(text, isNot(contains(secret)));
    },
  );
}
