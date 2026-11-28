#!/usr/bin/env bash
# Runs the Firebase AI Logic production verification kit. See README.md next to this file.
# Every check costs money: each runs at least one paid Gemini request.
#
# The API key is read from FIREBASE_API_KEY only, never from the command line:
#
#   read -rs FIREBASE_API_KEY && export FIREBASE_API_KEY   # paste the key; it is not echoed or kept in history
#   tool/verify_production_ai/run.sh --project-id=my-project --app-id=1:123:web:abc --model=gemini-x
#   tool/verify_production_ai/run.sh --yes --project-id=... --app-id=... --model=gemini-x
#   FIREBASE_TEST_PROJECT_ID=... FIREBASE_TEST_APP_ID=... \
#     tool/verify_production_ai/run.sh --yes --model=gemini-x --backend=google-ai --backend=agent-platform
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$ROOT/firebase_ai/firebase_ai_dart"
dart pub get >/dev/null
exec dart run tool/verify_production.dart "$@"
