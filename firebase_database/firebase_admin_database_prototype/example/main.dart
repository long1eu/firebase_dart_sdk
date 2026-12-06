// Copyright 2026 Google LLC
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//     http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.

import 'package:firebase_admin_database_prototype/database.dart';
import 'package:googleapis_auth/auth_io.dart';

Future<void> main() async {
  final client = await clientViaApplicationDefaultCredentials(
    scopes: [
      'https://www.googleapis.com/auth/firebase.database',
      'https://www.googleapis.com/auth/userinfo.email',
    ],
  );
  final service = DatabaseService(
    client: client,
    databaseURL: 'https://my-project-default-rtdb.firebaseio.com',
  );
  final db = service.database();

  await db.ref('users/ada').set({'name': 'Ada', 'score': 10});
  final top = await db.ref('users').orderByChild('score').limitToLast(3).get();
  for (final user in top.children) {
    print('${user.key}: ${user.child('score').val()}');
  }

  final result = await db
      .ref('counter')
      .transaction(
        (current) => TransactionUpdate.set(((current as int?) ?? 0) + 1),
      );
  print('committed: ${result.committed}, now ${result.snapshot.val()}');

  final subscription = db.ref('users').onChildAdded.listen((event) {
    print('added ${event.snapshot.key} after ${event.previousChildKey}');
  });
  await Future<void>.delayed(const Duration(seconds: 30));
  await subscription.cancel();
  await service.delete();
  client.close();
}
