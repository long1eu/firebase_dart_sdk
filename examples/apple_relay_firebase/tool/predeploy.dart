// The predeploy hook of firebase.json: refuses a `firebase deploy` unless the file .deploy_nonce next to firebase.json
// holds the value of RELAY_DEPLOY_NONCE. The file is deleted whatever the result, so that each deploy is prepared
// anew: an update replaces the code of an open function before the CLI closes it (README.md, "What a deploy makes").

import 'dart:io';

void main() {
  final File file = File('.deploy_nonce');
  final String nonce = file.existsSync() ? file.readAsStringSync().trim() : '';
  if (file.existsSync()) {
    file.deleteSync();
  }
  if (nonce.isEmpty || Platform.environment['RELAY_DEPLOY_NONCE'] != nonce) {
    stderr.writeln(
      'Not deployed: close the function first, then write a new value to .deploy_nonce and give it in '
      'RELAY_DEPLOY_NONCE (README.md).',
    );
    exitCode = 1;
  }
}
