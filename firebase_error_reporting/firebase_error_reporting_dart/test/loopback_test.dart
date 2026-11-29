// The loopback rule of the transport's isLoopbackHost (firebase_core/_firebase_transport_dart), which this package
// copies for mayCarryTokens.

import 'package:firebase_error_reporting_dart/src/loopback.dart';
import 'package:firebase_error_reporting_dart/src/transport.dart';
import 'package:test/test.dart';

void main() {
  test('loopback: localhost, 127.x.y.z up to 255, every spelling of ::1', () {
    for (final String host in <String>[
      'localhost',
      'LOCALHOST',
      'LocalHost',
      '[localhost]',
      '127.0.0.1',
      '127.0.0.0',
      '127.1.2.3',
      '127.10.100.255',
      '127.255.255.255',
      '::1',
      '[::1]',
      '0:0:0:0:0:0:0:1',
      '[0:0:0:0:0:0:0:1]',
      '0000:0000:0000:0000:0000:0000:0000:0001',
      '::0001',
      '::0.0.0.1',
      '0:0:0:0:0:0:0.0.0.1',
    ]) {
      expect(isLoopbackHost(host), isTrue, reason: host);
    }
  });

  test('not loopback', () {
    for (final String host in <String>[
      // A subdomain of localhost, or localhost with a dot.
      'a.localhost',
      'x.y.localhost',
      'localhost.',
      'localhost.localdomain',
      'notlocalhost',
      // IPv4 parts beyond 255, too few or too many, not decimal.
      '127.999.1.1',
      '127.0.0.256',
      '127.1',
      '127.0.0',
      '127.0.0.1.',
      '127.0.0.1.1',
      '1127.0.0.1',
      '127.0.0.-1',
      '127.0.0.+1',
      '127.0x0.0.1',
      '127.0.0.1e0',
      '0x7f.0.0.1',
      '2130706433',
      '128.0.0.1',
      '0.0.0.0',
      // A leading zero, which some resolvers read as octal.
      '127.0.0.09',
      '127.00.0.1',
      '127.0.0.01',
      '0127.0.0.1',
      '127.0.0.001',
      '127.000.000.001',
      // IPv6 addresses that are not ::1, mapped addresses and zones.
      '::',
      '::2',
      '1::1',
      '::ffff:127.0.0.1',
      '::127.0.0.1',
      '::ffff:7f00:1',
      '::0.0.0.01',
      '::0.0.0.256',
      '::1%eth0',
      '[::1%eth0]',
      '[::1',
      '::1]',
      '[[::1]]',
      // A port, spaces, or nothing.
      'localhost:8080',
      '127.0.0.1:8080',
      ' localhost',
      'localhost ',
      'localhost\n',
      '',
    ]) {
      expect(isLoopbackHost(host), isFalse, reason: '"$host"');
    }
  });

  test('never throws', () {
    for (final String host in <String>[
      '[',
      ']',
      '[]',
      ':',
      ':::',
      '%',
      '...',
      '::1::1',
      '1:2:3:4:5:6:7:8:9',
      '\u0000',
    ]) {
      expect(isLoopbackHost(host), isFalse, reason: '"$host"');
    }
  });

  test('mayCarryTokens: https, or http to a loopback host', () {
    for (final String url in <String>[
      'https://example.com/errors',
      'http://localhost:8080/errors',
      'http://127.0.0.1:8080/errors',
      'http://[::1]:8080/errors',
      'http://[0:0:0:0:0:0:0:1]:8080/errors',
    ]) {
      expect(mayCarryTokens(Uri.parse(url)), isTrue, reason: url);
    }
    for (final String url in <String>[
      'http://a.localhost:8080/errors',
      'http://127.999.1.1:8080/errors',
      'http://127.0.0.01:8080/errors',
      'http://[::2]:8080/errors',
      'http://example.com/errors',
      'ftp://localhost/errors',
    ]) {
      expect(mayCarryTokens(Uri.parse(url)), isFalse, reason: url);
    }
  });
}
