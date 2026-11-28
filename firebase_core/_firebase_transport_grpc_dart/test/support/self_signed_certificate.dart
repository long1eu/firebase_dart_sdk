// A self-signed certificate and its key, made by the test that needs them with
// the `openssl` command line tool. Nothing is checked in: the files live in a
// temporary directory until [SelfSignedCertificate.delete].

import 'dart:io';

import 'package:test/test.dart';

/// A self-signed server certificate for a test server.
class SelfSignedCertificate {
  SelfSignedCertificate._(this._directory);

  /// Why no certificate can be made on this machine (openssl is missing), or
  /// null. Use it as the `skip` reason of the tests that need one.
  static final String? unavailableReason = _unavailableReason();

  /// Whether the tests run on CI (GitHub Actions sets `CI`). There a test that
  /// needs a certificate must run: a missing openssl fails it instead of
  /// skipping it, so a TLS test cannot pass unnoticed.
  static final bool onCi = Platform.environment['CI'] != null;

  /// The `skip` reason of the tests that need a certificate: [unavailableReason],
  /// or null on CI, where they run and [ensureAvailable] fails them.
  static final String? skipReason = onCi ? null : unavailableReason;

  /// For the `setUpAll` of the tests that need a certificate: whether one can
  /// be made. On CI, fails with `On CI this test must run: <reason>` instead
  /// of returning false.
  static bool ensureAvailable() {
    final String? reason = unavailableReason;
    if (reason == null) {
      return true;
    }
    if (onCi) {
      fail('On CI this test must run: $reason');
    }
    return false;
  }

  static String? _unavailableReason() {
    try {
      if (Process.runSync('openssl', <String>['version']).exitCode != 0) {
        return '`openssl version` failed: the test needs openssl to make a '
            'certificate';
      }
    } on ProcessException {
      return 'openssl is not installed: the test needs it to make a '
          'self-signed certificate';
    }
    return null;
  }

  /// Makes a certificate for [name] (and the IP addresses in [ips]) that is
  /// valid for two days. Throws a [StateError] when openssl fails.
  factory SelfSignedCertificate.create(
    String name, {
    List<String> ips = const <String>[],
  }) {
    final Directory directory = Directory.systemTemp.createTempSync(
      'grpc_transport_test_tls_',
    );
    final SelfSignedCertificate result = SelfSignedCertificate._(directory);
    final ProcessResult process = Process.runSync('openssl', <String>[
      'req', '-x509', '-newkey', 'rsa:2048', '-nodes', '-days', '2',
      '-keyout', result.keyPath,
      '-out', result.certificatePath,
      '-subj', '/CN=$name',
      '-addext',
      'subjectAltName=${<String>['DNS:$name', for (final String ip in ips) 'IP:$ip'].join(',')}',
      // The platform verifier (macOS) only accepts a server certificate with this extension.
      '-addext', 'extendedKeyUsage=serverAuth',
    ]);
    if (process.exitCode != 0) {
      directory.deleteSync(recursive: true);
      throw StateError('openssl failed: ${process.stderr}');
    }
    return result;
  }

  final Directory _directory;

  String get certificatePath => '${_directory.path}/cert.pem';

  String get keyPath => '${_directory.path}/key.pem';

  /// The certificate, PEM encoded.
  List<int> get certificate => File(certificatePath).readAsBytesSync();

  /// The private key, PEM encoded.
  List<int> get privateKey => File(keyPath).readAsBytesSync();

  /// Deletes the files.
  void delete() {
    if (_directory.existsSync()) {
      _directory.deleteSync(recursive: true);
    }
  }
}
