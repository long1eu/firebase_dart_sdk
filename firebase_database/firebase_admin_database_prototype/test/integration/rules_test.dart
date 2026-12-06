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

@Tags(['firebase-emulator'])
library;

import 'package:firebase_admin_database_prototype/database.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  test('setRules then getRules and getRulesJSON round trip', () async {
    final db = createDatabaseForTest();
    const source = '''
{
  // Only signed-in users.
  "rules": {
    ".read": "auth != null",
    ".write": false
  }
}''';
    await db.setRules(source);
    final text = await db.getRules();
    expect(text, contains('"auth != null"'));
    expect(await db.getRulesJSON(), {
      'rules': {'.read': 'auth != null', '.write': false},
    });

    await db.setRulesJSON({
      'rules': {'.read': true, '.write': true},
    });
    expect(await db.getRulesJSON(), {
      'rules': {'.read': true, '.write': true},
    });
  });

  test('invalid rules are internal-error with the server message', () async {
    final db = createDatabaseForTest();
    await expectLater(
      db.setRules('{"rules": {".read": "nonsense("}}'),
      throwsA(
        isA<FirebaseDatabaseException>()
            .having((e) => e.code, 'code', 'database/internal-error')
            .having(
              (e) => e.message,
              'message',
              startsWith('Error while accessing security rules: '),
            ),
      ),
    );
  });
}
