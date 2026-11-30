// What cannot be built, so that it cannot be sent or served.
@TestOn('vm')
library;

import 'package:function_server/function_server.dart';
import 'package:function_server/src/log.dart'
    show LogLimit, lineCap, lineOf, maxLines;
import 'package:test/test.dart';

const Duration s = Duration(seconds: 1);
ServerOptions options({
  String buildId = 'b1',
  Duration? service,
  int bodyCap = 8192,
  Duration? body,
  Duration? watchdog,
  Duration? answer,
  int answerCap = 1024,
  Answer? timedOut,
  Answer? failed,
}) => ServerOptions(
  buildId: buildId,
  serviceTimeout: service ?? s * 20,
  bodyCap: bodyCap,
  bodyTime: body ?? s * 2,
  watchdog: watchdog ?? s * 12,
  answerTime: answer ?? s * 2,
  answerCap: answerCap,
  timedOut: timedOut,
  failed: failed,
);

void main() {
  final Map<String, ServerOptions Function()> good =
      <String, ServerOptions Function()>{
        'google_sign_in_relay': options,
        'it fits to the second': () => options(service: s * 15),
        'apple_relay': () => options(
          service: s * 60,
          bodyCap: 64 * 1024,
          body: s * 30,
          watchdog: s * 52,
          answer: s * 5,
        ),
        'error_reporting_relay': () => options(
          service: s * 30,
          bodyCap: 64 * 1024,
          body: s * 10,
          watchdog: s * 27,
        ),
        'analytics_relay': () => options(
          service: s * 45,
          bodyCap: 128 * 1024,
          body: s * 10,
          watchdog: s * 42,
        ),
      };
  good.forEach((String name, ServerOptions Function() make) {
    test('good: $name', () => expect(make(), isNotNull));
  });
  final Map<String, ServerOptions Function()> bad =
      <String, ServerOptions Function()>{
        'a watchdog that does not fit': () => options(service: s * 14),
        'a watchdog over the service timeout': () => options(watchdog: s * 21),
        'an answer time that does not fit': () => options(answer: s * 8),
        'a body time up to the watchdog': () => options(body: s * 12),
        'a body time too near to it': () =>
            options(body: s * 11 + const Duration(milliseconds: 1)),
        'no body time': () => options(body: Duration.zero),
        'a negative watchdog': () => options(body: s * -3, watchdog: s * -2),
        'an answer time without room for the linger': () =>
            options(answer: const Duration(milliseconds: 1999)),
        'a body cap over the most': () => options(bodyCap: maxCap + 1),
        'a negative body cap': () => options(bodyCap: -1),
        'an answer cap over the most': () => options(answerCap: maxCap + 1),
        'an answer cap that {} exceeds': () => options(answerCap: 1),
        'no build id': () => options(buildId: ''),
        'a build id that ends the header': () => options(buildId: 'a\r\nb: c'),
        'a 504 that is a 200': () => options(timedOut: Answer.json(200, 1)),
        'a 500 that is a 504': () => options(failed: Answer.json(504, 1)),
        'a 504 over the cap': () =>
            options(timedOut: Answer.json(504, 'a' * 1024)),
        'a 500 over the cap': () =>
            options(failed: Answer.json(500, 'a' * 1024)),
      };
  bad.forEach((String name, ServerOptions Function() make) {
    test('refused: $name', () => expect(make, throwsArgumentError));
  });

  final Map<String, Answer Function()> answers = <String, Answer Function()>{
    'a status below 200': () => Answer(199),
    'a status over 599': () => Answer(600),
    '304': () => Answer(304),
    'a body without a type': () => Answer(200, body: 'a'),
    'a type without a body': () => Answer(200, contentType: 'text/plain'),
    'a body of a 204': () => Answer.json(204, 1),
    'a body of a 205': () => Answer.json(205, 1),
    'a page without a policy': () =>
        Answer(200, body: 'a', contentType: 'TEXT/HTML'),
    'a page in another form': () =>
        Answer(200, body: 'a', contentType: ' text/html;x'),
    'XHTML': () => Answer(200, body: 'a', contentType: 'application/xhtml+xml'),
    'SVG': () => Answer(200, body: 'a', contentType: 'image/svg+xml'),
    'plain text with a lie': () =>
        Answer(200, body: 'a', contentType: 'text/plain, text/html'),
    for (final int status in <int>[300, 301, 302, 303, 307, 308, 399])
      '$status, which only Redirects makes': () => Answer(status),
    'retry-after 0': () => Answer(503, retryAfter: Duration.zero),
    'retry-after over a day': () => Answer(503, retryAfter: s * 86401),
    for (final String bad in <String>[
      '',
      'a\r\nb: c',
      'a\n',
      'a\r',
      'é',
      '\x00',
      'a' * 8193,
    ]) ...<String, Answer Function()>{
      'type ${bad.length} ${bad.hashCode}': () => Answer(
        200,
        body: 'a',
        contentType: 'text/plain;$bad${bad.isEmpty ? '\n' : ''}',
      ),
      'allow ${bad.length} ${bad.hashCode}': () => Answer(405, allow: bad),
      'csp ${bad.length} ${bad.hashCode}': () =>
          Answer.page(200, 'a', contentSecurityPolicy: bad),
      'referrer ${bad.length} ${bad.hashCode}': () =>
          Answer(200, referrerPolicy: bad),
    },
  };
  answers.forEach((String name, Answer Function() make) {
    test('no answer: $name', () {
      expect(
        make,
        throwsA(
          isA<ArgumentError>().having(
            (ArgumentError e) => '$e',
            'without the value',
            isNot(contains('b: c')),
          ),
        ),
      );
    });
  });
  final Redirects redirects = Redirects(
    origins: <String>{'https://a.b', 'https://c.d:8443'},
    loopback: true,
  );
  for (final String good in <String>[
    'https://a.b/c?d=e',
    'https://a.b',
    'https://c.d:8443/x#y',
    'http://127.0.0.1:5000/a?code=b',
    'http://[::1]:5000/',
  ]) {
    test('a redirect to $good', () {
      expect('${redirects.seeOther(Uri.parse(good))?.location}', good);
    });
  }
  for (final String bad in <String>[
    '/a',
    '//a.b/',
    'https:///a',
    'https:a.b',
    'javascript:alert(1)',
    'http://a.b/',
    'https://a.b.evil/',
    'https://evil/',
    'https://a.b:444/',
    'https://c.d/',
    'https://x.a.b/',
    'https://user@a.b/',
    'https://a.b@evil/',
    'http://127.0.0.1/',
    'http://127.0.0.1.a.b:80/',
    'http://127.0.0.2:80/',
    'http://localhost:80/',
    'http://u@127.0.0.1:5000/',
    'https://127.0.0.1:5000/',
    'https://a.b/${'a' * 8200}',
  ]) {
    test('no redirect to ${bad.length > 60 ? 'a long one' : bad}', () {
      expect(redirects.seeOther(Uri.parse(bad)), isNull);
    });
  }
  test('without loopback, none to it', () {
    expect(
      Redirects(
        origins: const <String>{},
        loopback: false,
      ).seeOther(Uri.parse('http://127.0.0.1:5000/')),
      isNull,
    );
  });
  for (final String bad in <String>[
    '',
    'a.b',
    'http://a.b',
    'https://',
    'https://a.b/',
    'https://a.b/c',
    'https://A.b',
    'https://u@a.b',
    'https://a.b?',
    'https://a.b:443',
    '*',
  ]) {
    test('no origin: $bad', () {
      expect(
        () => Redirects(origins: <String>{bad}, loopback: false),
        throwsArgumentError,
      );
    });
  }
  test('log does not fit where a text is expected', () {
    expect(log, isNot(isA<void Function(String)>()));
    expect(log, isNot(isA<void Function(String, Map<String, Object>)>()));
  });
  test('log: 60 lines a minute, 400 in all', () {
    final LogLimit limit = LogLimit();
    int admitted(int minute) => <int>[
      for (int i = 0; i < 100; i++)
        if (limit.admit(minute)) i,
    ].length;
    expect(
      <int>[for (int m = 0; m < 9; m++) admitted(m)],
      <int>[60, 60, 60, 60, 60, 60, 40, 0, 0],
    );
    final LogLimit other = LogLimit();
    for (int i = 0; i < 100; i++) {
      other.admit(5);
    }
    expect(other.admit(6), isTrue);
  });
  test('log: every line fits', () {
    for (final int n in <int>[0, 1, 3, 10, 1000]) {
      for (final String key in <String>['k', 'k' * 500, 'é\n']) {
        final String line = lineOf(Word(key), <String, Object>{
          for (int i = 0; i < n; i++) '$i$key': Word(key),
        });
        expect(line.length, lessThanOrEqualTo(lineCap));
        expect(line, matches(RegExp(r'^[\x20-\x7e]+\n$')));
      }
    }
    expect(lineCap * maxLines, lessThanOrEqualTo(64 * 1024));
  });
  test('the server runs only inside guardProcess', () async {
    await expectLater(
      serveForEver((_) async => Answer(200), options()),
      throwsStateError,
    );
  });
}
