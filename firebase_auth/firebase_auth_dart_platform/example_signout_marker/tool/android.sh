# Helpers for the Android proofs; source this file. Needs adb, one device,
# the debug APK (run-as) and the Auth emulator on the host's port 9099.
PKG=dev.upcode.proofs.signout_marker_proofs
APK="$(dirname "${BASH_SOURCE[0]:-$0}")/../build/app/outputs/flutter-apk/app-debug.apk"

a_sh() { adb shell "run-as $PKG sh -c '$1'"; }
a_cmd() { a_sh "umask 077; mkdir -p files/proof && echo $1 > files/proof/cmd"; }
a_lines() { a_sh 'cat files/proof/log.txt 2>/dev/null' | wc -l | tr -d ' '; }
a_log() { a_sh 'cat files/proof/log.txt 2>/dev/null'; }
a_clearlog() { a_sh 'rm -f files/proof/log.txt'; }
a_stop() { adb shell am force-stop $PKG; }
a_start() { adb shell am start -n $PKG/.MainActivity >/dev/null; }
a_marker() { a_sh 'cat files/firebase_auth_dart_platform/sessions.json.secure 2>/dev/null || echo "<no marker file>"'; }
a_prefs() { a_sh 'ls shared_prefs; grep -o "name=\"[^\"]*\"" shared_prefs/FlutterSecureStorage.xml 2>/dev/null'; }
# Waits until the log has a line after line $1 matching $2 (max $3 s).
a_wait() {
  local from=$1 pat=$2 max=${3:-30} i
  for ((i = 0; i < max * 4; i++)); do
    if a_log | tail -n +$((from + 1)) | grep -q -- "$pat"; then return 0; fi
    sleep 0.25
  done
  echo "TIMEOUT waiting for $pat" >&2; return 1
}
# Runs one command in a fresh process; waits for $2 (default DONE).
a_run() {
  local n; n=$(a_lines); a_stop; a_cmd "$1"; a_start; a_wait "$n" "${2:-DONE}" "${3:-40}"
  a_log | tail -n +$((n + 1))
}
