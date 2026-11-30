import 'dart:io';

import 'package:google_sign_in_relay/src/config.dart';
import 'package:google_sign_in_relay/src/google_endpoint.dart';
import 'package:google_sign_in_relay/src/limits.dart';
import 'package:google_sign_in_relay/src/shapes.dart';
import 'package:test/test.dart';

import 'harness.dart' show clientId, secret;

void main() {
  group('configuration', () {
    test('a good one', () {
      final RelayConfig config = RelayConfig(
        clientId: clientId,
        clientSecret: secret,
      );
      expect('$config', 'RelayConfig');
    });
    final Map<String, String> bad = <String, String>{
      'empty': '',
      'one character short': secret.substring(1),
      'a character too many': '${secret}x',
      'short at the end': secret.substring(0, 34),
      'something before': 'x$secret',
      'white space after': '$secret ',
      'a newline after': '$secret\n',
      'a newline instead of the last': '${secret.substring(0, 34)}\n',
      'white space within': secret.replaceRange(20, 21, ' '),
      'not a Google secret': 'x' * 35,
      'quoted': '"${secret.substring(0, 33)}"',
    };
    bad.forEach((String name, String value) {
      test('secret: $name', () {
        expect(
          () => RelayConfig(clientId: clientId, clientSecret: value),
          throwsA(
            isA<BadConfig>().having(
              (BadConfig e) => '$e',
              'text',
              'BadConfig: GOOGLE_OAUTH_DESKTOP_SECRET',
            ),
          ),
        );
      });
    });
    for (final String id in <String>[
      '',
      ' ',
      'x',
      '$clientId\n',
      ' $clientId',
      'https://$clientId',
    ]) {
      test('client id: $id', () {
        expect(
          () => RelayConfig(clientId: id, clientSecret: secret),
          throwsA(
            isA<BadConfig>().having(
              (BadConfig e) => e.name,
              'name',
              'GOOGLE_OAUTH_CLIENT_ID',
            ),
          ),
        );
      });
    }
  });

  test('Google is one fixed https address, without a proxy', () {
    expect('$tokenEndpoint', 'https://oauth2.googleapis.com/token');
    final String source = File(
      'lib/src/google_endpoint.dart',
    ).readAsStringSync();
    expect(source, contains("HttpClient()..findProxy = (_) => 'DIRECT';"));
    final String all = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .map((File f) => f.readAsStringSync())
        .join();
    expect(all, isNot(contains('badCertificateCallback')));
    expect('HttpClient('.allMatches(all), hasLength(1));
    expect(
      RegExp(r"environment\['?(\w+)").allMatches(all).map((Match m) => m[1]),
      isEmpty,
    );
  });

  group('redirects', () {
    const List<String> good = <String>[
      'http://127.0.0.1:1',
      'http://127.0.0.1:65535/',
      'http://127.0.0.1:54321/callback',
      'http://[::1]:8080/a/b-c_d.e~f/',
      'http://127.0.0.1:80/',
      'http://127.0.0.1:8080/...',
      'http://127.0.0.1:8080/.a/b.',
    ];
    final List<String> bad = <String>[
      '',
      'http://127.0.0.1',
      'http://127.0.0.1/',
      'http://127.0.0.1:0/',
      'http://127.0.0.1:65536/',
      'http://127.0.0.1:080/',
      'http://127.0.0.1:99999999999/',
      'https://127.0.0.1:8080/',
      'HTTP://127.0.0.1:8080/',
      'http://localhost:8080/',
      'http://127.0.0.2:8080/',
      'http://127.0.0.1.evil.example:8080/',
      'http://127.0.0.1:8080@evil.example/',
      'http://@127.0.0.1:8080/',
      'http://u:p@127.0.0.1:8080/',
      'http://127.0.0.1:8080?',
      'http://127.0.0.1:8080/?a=b',
      'http://127.0.0.1:8080/#',
      'http://127.0.0.1:8080//',
      'http://127.0.0.1:8080/a//b',
      'http://127.0.0.1:8080/.',
      'http://127.0.0.1:8080/..',
      'http://127.0.0.1:8080/a/../b',
      'http://127.0.0.1:8080/./',
      'http://127.0.0.1:8080/\n',
      'http://127.0.0.1:8080/callback\n',
      'http://127.0.0.1:8080\n',
      'http://127.0.0.1:8080/\t',
      r'http://127.0.0.1:8080/\',
      r'http://127.0.0.1:8080\@evil.example',
      'http://127.0.0.1:8080/%2e',
      'http://[::ffff:127.0.0.1]:8080/',
      'http://0x7f.1:8080/',
      'http://127.1:8080/',
      'http://%31%32%37.0.0.1:8080/',
      'com.example:/cb',
      'urn:ietf:wg:oauth:2.0:oob',
      ' http://127.0.0.1:1',
      'http://127.0.0.1:8080/${'a' * 235}', // 257
    ];
    for (final String r in good) {
      test('good: $r', () => expect(isRedirect(r), isTrue));
    }
    test(
      '256 characters',
      () => expect(isRedirect('http://127.0.0.1:8080/${'a' * 234}'), isTrue),
    );
    for (final String r in bad) {
      test(
        'bad: ${r.replaceAll('\n', r'\n')}',
        () => expect(isRedirect(r), isFalse),
      );
    }
  });

  group('limits', () {
    late int now;
    late Limits limits;
    setUp(() {
      now = 0;
      limits = Limits(() => now);
    });
    int admitted(int tries, String? Function(int) address) {
      int n = 0;
      for (int i = 0; i < tries; i++) {
        n += limits.admit(Caller(address(i))) ? 1 : 0;
      }
      return n;
    }

    test('60 a minute per IPv4 address, and a new window', () {
      expect(admitted(100, (_) => '192.0.2.1'), 60);
      expect(admitted(1, (_) => '192.0.2.2'), 1);
      now = 59999;
      expect(admitted(1, (_) => '192.0.2.1'), 0);
      now = 60000;
      expect(admitted(100, (_) => '192.0.2.1'), 60);
    });
    test('a spoofed prefix changes nothing: the last entry counts', () {
      expect(admitted(100, (int i) => '198.51.100.$i, 192.0.2.1'), 60);
    });
    test('the caller is one entry, the one the constant names', () {
      expect(callerFromTheRight, 1);
      expect(callerEntry(null), (entries: 0, used: ''));
      expect(callerEntry(' a , b '), (entries: 2, used: 'b'));
    });
    test('mapped IPv4 is the IPv4 address', () {
      expect(admitted(60, (_) => '192.0.2.1'), 60);
      expect(admitted(1, (_) => '::ffff:192.0.2.1'), 0);
    });
    test('60 per /64', () {
      expect(
        admitted(100, (int i) => '2001:db8:1:1::${i.toRadixString(16)}'),
        60,
      );
    });
    test(
      '300 per /48: 400 distinct /64s stop at 300 and leave 300 keys (and the /48)',
      () {
        expect(
          admitted(400, (int i) => '2001:db8:1:${i.toRadixString(16)}::1'),
          300,
        );
        expect(limits.keys, 301);
      },
    );
    test('a refused request creates no key', () {
      expect(admitted(60, (_) => '192.0.2.1'), 60);
      final int keys = limits.keys;
      expect(admitted(1000, (_) => '192.0.2.1'), 0);
      expect(limits.keys, keys);
    });
    test('no address, or none that parses: one bucket', () {
      expect(admitted(20, (_) => null), 20);
      expect(admitted(20, (int i) => 'junk$i'), 20);
      expect(admitted(60, (_) => ''), 20);
    });
    test('a full table still serves a new address, and is bounded', () {
      expect(admitted(10000, (int i) => '10.0.${i ~/ 250}.${i % 250}'), 10000);
      expect(limits.keys, 10000);
      expect(admitted(1, (_) => '192.0.2.1'), 1);
      expect(limits.keys, 10000);
      expect(admitted(500, (_) => '192.0.2.1'), 299); // its shared bucket: 300
      expect(admitted(1, (_) => '2001:db8::1'), 1);
      expect(limits.keys, 10000);
    });
    test('a full table does not free an address that is already limited', () {
      expect(admitted(60, (_) => '192.0.2.1'), 60);
      admitted(9999, (int i) => '10.0.${i ~/ 250}.${i % 250}');
      expect(limits.keys, 10000);
      expect(admitted(1, (_) => '192.0.2.1'), 0);
    });
    test('600 a minute in all, for calls to Google only', () {
      int n = 0;
      for (int i = 0; i < 700; i++) {
        n += limits.admitCall() ? 1 : 0;
      }
      expect(n, 600);
      now = 60000;
      expect(limits.admitCall(), isTrue);
    });
    test('4 reads per address, 60 in all, and released', () {
      final List<bool> one = <bool>[
        for (int i = 0; i < 5; i++) limits.startRead('a'),
      ];
      expect(one, <bool>[true, true, true, true, false]);
      limits.endRead('a');
      expect(limits.startRead('a'), isTrue);
      for (int a = 1; a < 15; a++) {
        for (int i = 0; i < 4; i++) {
          expect(limits.startRead('$a'), isTrue);
        }
      }
      expect(limits.startRead('new'), isFalse);
      limits.endRead('a');
      expect(limits.startRead('new'), isTrue);
      for (int i = 0; i < 3; i++) {
        limits.endRead('a');
      }
      expect(limits.startRead('a'), isTrue, reason: 'none is open');
    });
  });
}
