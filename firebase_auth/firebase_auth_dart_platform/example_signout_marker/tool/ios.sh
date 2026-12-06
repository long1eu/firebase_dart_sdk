# Helpers for the iOS simulator proofs; source this file. Needs one booted
# simulator ($SIM, default "booted") and the Auth emulator on 127.0.0.1:9099.
BID=dev.upcode.proofs.signoutMarkerProofs
SIM=${SIM:-booted}
APP="$(dirname "${BASH_SOURCE[0]:-$0}")/../build/ios/iphonesimulator/Runner.app"

i_sup() { echo "$(xcrun simctl get_app_container "$SIM" $BID data)/Library/Application Support"; }
i_cmd() { local d; d="$(i_sup)/proof"; mkdir -p "$d"; echo "$1" > "$d/cmd"; }
i_log() { cat "$(i_sup)/proof/log.txt" 2>/dev/null; }
i_lines() { i_log | wc -l | tr -d ' '; }
i_stop() { xcrun simctl terminate "$SIM" $BID >/dev/null 2>&1; true; }
i_start() { xcrun simctl launch "$SIM" $BID >/dev/null; }
i_marker() { cat "$(i_sup)/firebase_auth_dart_platform/sessions.json.secure" 2>/dev/null || echo "<no marker file>"; }
i_wait() {
  local from=$1 pat=$2 max=${3:-30} i
  for ((i = 0; i < max * 4; i++)); do
    if i_log | tail -n +$((from + 1)) | grep -q -- "$pat"; then return 0; fi
    sleep 0.25
  done
  echo "TIMEOUT waiting for $pat" >&2; return 1
}
i_run() {
  local n; n=$(i_lines); i_stop; i_cmd "$1"; i_start; i_wait "$n" "${2:-DONE}" "${3:-60}"
  i_log | tail -n +$((n + 1))
}
