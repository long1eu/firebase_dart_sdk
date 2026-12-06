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

/// Stand-ins for the parts of `firebase_admin_sdk`'s app library that the
/// database module uses.
///
/// Upstream, the database library imports `../app.dart` instead and this file
/// goes away. Only what the module needs is reproduced, with upstream's names
/// and shapes, so that the module's code moves unchanged.
library;

/// The base class of every exception the Admin SDK throws (upstream:
/// `lib/src/app/exception.dart`).
abstract class FirebaseAdminException implements Exception {
  FirebaseAdminException(this.service, this._code, [this._message]);

  final String service;
  final String _code;
  final String? _message;

  /// Error codes are strings using the following format:
  /// `"service/String-code"`.
  String get code => '$service/${_code.replaceAll('_', '-').toLowerCase()}';

  /// An explanatory message for the error that just occurred.
  String get message => _message ?? code;

  /// Converts this exception to a JSON-serializable map.
  Map<String, dynamic> toJson() {
    return {'code': code, 'message': message};
  }
}

/// The service name in the database error codes (upstream:
/// `FirebaseServiceType.database.name`, a new value of that enum).
const databaseServiceName = 'database';
