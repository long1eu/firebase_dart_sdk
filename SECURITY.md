# Security policy

## Reporting a vulnerability

Report it privately with GitHub's form:
<https://github.com/long1eu/firebase_dart_sdk/security/advisories/new>
(the "Report a vulnerability" button under the repository's Security tab). The report is visible only to the
maintainer and to you.

Do not open a public issue for a security problem, and do not put credentials, tokens or service account keys
in a report.

Useful in a report: the package and version, where it runs (Dart VM, Flutter platform, browser), what an
attacker needs to have, and the smallest steps that show the problem.

## What to expect

- A first answer within 48 hours: that the report was read, and what happens next.
- No fixed date for a fix. A security fix takes priority over everything else in the project.
- The fix is released as a new version of the affected package, with a note in its changelog. You are credited
  unless you ask not to be.

The project has one maintainer.

## Which versions get fixes

The latest release of each package on pub.dev, and `main`. Older versions are not patched; the fix is in the next release.

## What is in scope

The packages published from this repository (the list with their versions is in the [README](README.md)):
`cloud_firestore_dart`, `cloud_firestore_dart_sqlite`, `cloud_firestore_dart_platform`,
`cloud_firestore_dart_flutterfire`, `firebase_app_dart`, `firebase_auth_providers_dart`,
`firebase_auth_dart_platform`, `firebase_auth_secure_storage_dart`, `firebase_auth_secure_storage_flutter`,
`secure_flow`, `google_sign_in_dartio`, `firebase_storage_dart`, `firebase_storage_dart_platform`,
`firebase_database_dart`, `firebase_database_dart_sqlite`, `firebase_database_dart_platform`,
`firebase_remote_config_dart`, `firebase_remote_config_dart_platform`, `firebase_installations_dart`,
`firebase_error_reporting_dart`, `firebase_app_check_dart`, `firebase_ai_dart` and `_firebase_transport_dart`, and the
packages that are on `main` and not yet published (Analytics, Functions, Data Connect). The Sign in with Apple server in `examples/cloud_functions` is in scope as reference code.

Problems in the Firebase backend, in the official Firebase SDKs or in the Firestore emulator belong to Google:
<https://www.google.com/about/appsecurity/>.
