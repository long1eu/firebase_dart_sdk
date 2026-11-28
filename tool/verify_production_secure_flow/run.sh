#!/usr/bin/env bash
# Runs the secure_flow production verification kit. See README.md next to this file.
#
#   tool/verify_production_secure_flow/run.sh                          # the plan only
#   tool/verify_production_secure_flow/run.sh --yes                    # every check whose variables are set
#   tool/verify_production_secure_flow/run.sh --yes --only=github      # one check
set -euo pipefail
cd "$(dirname "$0")"
dart pub get >/dev/null
exec dart run bin/verify_production_secure_flow.dart "$@"
