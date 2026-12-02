// Run by abandoned_port_test.dart as a process of its own: a command line tool whose sign-in
// times out and whose main then returns. It prints the port it left held.

import 'dart:io';

import 'package:secure_flow/secure_flow.dart';

Future<void> main() async {
  late Uri shown;
  try {
    await OAuthFlow.authorization(
      providerId: 'oidc.fake',
      authorizationUrl: Uri.parse,
      state: 'the-state',
    ).run(
      presenter: CallbackPresenter((Uri url) => shown = url),
      timeout: const Duration(milliseconds: 200),
    );
  } on SecureFlowTimeout {
    stdout.writeln('TIMEOUT ${shown.port}');
  }
}
