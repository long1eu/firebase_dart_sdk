// Guards whose loss no socket shows on this dart:io, because another guard or the platform covers
// it. They are pinned as source: this proves they are there, not what they do.
@TestOn('vm')
library;

import 'dart:io';

import 'package:test/test.dart';

void main() {
  final String source = File(
    'lib/src/server.dart',
  ).readAsStringSync().replaceAll(RegExp(r'\s+'), ' ');
  for (final String guard in <String>[
    'shared: false',
    '_body.pause();',
    '_pause(); await response.close();',
    '!_failed && !_upgrades && (declared < 0 || _bytes.length == declared)',
    'if (!_paused && !_ended) { _paused = true; _body.pause(); }',
    'Timer( drainTime + drainRest + const Duration(milliseconds: 500), () => exit(code), );',
    '}).timeout(const Duration(milliseconds: 200));',
    '..deadline = _options.answerTime ..statusCode',
    'await response.close(); // Of a connection that was gone before, '
        '`dart:io` would keep the timer, and all of this. response.deadline = null;',
    '} on Object catch (e) { fail(e); }',
  ]) {
    test('there: $guard', () => expect(guard.allMatches(source), hasLength(1)));
  }
  test('the body is never cancelled', () {
    expect(source, isNot(contains('_body.cancel')));
  });
}
