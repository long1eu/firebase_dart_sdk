#!/usr/bin/env bash
# Runs the Data Connect production verification kit. See README.md next to this file.
#
#   tool/verify_production_data_connect/run.sh --stage b --emulator=127.0.0.1:9531      # the local emulator
#   tool/verify_production_data_connect/run.sh --stage a --project-id=my-project --app-id=1:123:web:abc --api-key=...   # the plan only
#   FIREBASE_TEST_PROJECT_ID=... FIREBASE_TEST_APP_ID=... FIREBASE_API_KEY=... tool/verify_production_data_connect/run.sh --stage a --yes
#   ... tool/verify_production_data_connect/run.sh --stage b --yes                      # needs the deployed fixture
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT/firebase_data_connect/firebase_data_connect_dart"
dart pub get >/dev/null
exec dart run tool/verify_production.dart "$@"
