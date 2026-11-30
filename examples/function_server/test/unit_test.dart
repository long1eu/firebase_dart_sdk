// What cannot be built, so that it cannot be sent or served.
@TestOn('vm')
library;

import 'package:function_server/function_server.dart';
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
        'relay_guard': () => options(
          service: s * 45,
          bodyCap: 64 * 1024,
          body: s * 10,
          watchdog: s * 40,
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

  final Uri to = Uri.parse('http://127.0.0.1:5000/a');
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
    'a 303 without a location': () => Answer(303),
    'a location of a 200': () => Answer(200, location: to),
    'a location of a 302': () => Answer(302, location: to),
    'a location without a host': () => Answer.seeOther(Uri.parse('/a')),
    'a javascript: location': () =>
        Answer.seeOther(Uri.parse('javascript:alert(1)')),
    'http to another host': () => Answer.seeOther(Uri.parse('http://a.b/')),
    'http to a host that looks like it': () =>
        Answer.seeOther(Uri.parse('http://127.0.0.1.a.b/')),
    'a location with a user': () =>
        Answer.seeOther(Uri.parse('https://a@b.c/')),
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
  test('good locations', () {
    for (final String good in <String>[
      'https://a.b/c?d=e',
      'http://127.0.0.1:5000/a?code=b',
      'http://[::1]:5000/',
    ]) {
      expect('${Answer.seeOther(Uri.parse(good)).location}', good);
    }
  });
  test('the server runs only inside guardProcess', () async {
    await expectLater(
      serveForEver((_) async => Answer(200), options()),
      throwsStateError,
    );
  });
}
