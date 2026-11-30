// The predeploy hook of firebase.json: a bare `firebase deploy` is refused, because over an open function it would serve
// the new build before anything is checked. Whoever deploys closes first, and then, for that one deploy, writes a random
// nonce to `.deploy_nonce` and passes the same one in RELAY_DEPLOY_NONCE. The file is deleted here, whatever it holds.

import 'dart:io';

void main() {
  Never refuse(String why) {
    stderr.writeln(
      'REFUSED: $why. Deploy with the steps of README.md, not with a bare `firebase deploy`.',
    );
    exit(1);
  }

  final File file = File('.deploy_nonce');
  if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
      FileSystemEntityType.file) {
    refuse('no one-time nonce');
  }
  final Duration age = DateTime.now().difference(file.lastModifiedSync());
  final String nonce = file.readAsStringSync().trim();
  // Before any verdict: it is good for one attempt.
  file.deleteSync();
  if (!RegExp(r'^[0-9a-f]{32,128}$').hasMatch(nonce)) {
    refuse('the nonce is not one');
  }
  if (age > const Duration(minutes: 5)) {
    refuse('the nonce is old');
  }
  if (Platform.environment['RELAY_DEPLOY_NONCE'] != nonce) {
    refuse('the nonce is of another deploy');
  }
}
