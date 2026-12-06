#!/usr/bin/env bash
# P7 on a physical iPhone (design_mobile_signout_marker, P7a to P7d).
# One subcommand per step; the owner locks and unlocks the phone by hand.
#
#   tool/ios_device.sh <subcommand> [args]
#
#   ip                 the Mac's LAN IP the app is built with ($IP or en0)
#   emu | emu-stop     Auth emulator (firebase-tools via node) on 0.0.0.0:9099,
#                      project demo-marker; log in $EMU_DIR/emu.log
#   build | install    release build with EMU_HOST=<ip>, install on $UDID
#   lockstate          passcodeRequired / unlockedSinceBoot from the phone
#   wait-locked [s]    wait until passcodeRequired is true (default 120 s)
#   wait-unlocked [s]  wait until passcodeRequired is false
#   cmd <c>            write the command every start runs (proof/cmd)
#   arm <c>            write the one-shot command of the next start (proof/bgcmd)
#   start              foreground launch (fails with "Locked" while locked)
#   bg-launch          launch with --no-activate (no foreground; tried while
#                      locked). Pairs with `arm`
#   kill               SIGKILL the app (devicectl terminate --kill)
#   run <c>            cmd <c>, kill, start, wait for DONE, print the new lines
#   log | log-new      the whole log | the lines since the last log/log-new/run
#   wait <pattern> [s] read the log until <pattern> shows (default 120 s)
#   clear-log          empty the log on the phone
#   marker             the marker file
set -euo pipefail

UDID=${UDID:-00008140-00167539362B001C}
BID=dev.upcode.proofs.signoutmarker
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
WORK=${WORK:-"${TMPDIR:-/tmp}/signout_marker_ios_device"}
EMU_DIR=${EMU_DIR:-"$WORK/emu"}
FIREBASE_JS=${FIREBASE_JS:-/opt/homebrew/lib/node_modules/firebase-tools/lib/bin/firebase.js}
FLUTTER=${FLUTTER:-flutter}
SUP="Library/Application Support"
mkdir -p "$WORK"

dc() { xcrun devicectl "$@"; }
ip() { echo "${IP:-$(ipconfig getifaddr en0)}"; }

pull() { # <path in the container> <local file>; empty file when missing
  rm -f "$2"
  dc device copy from --device "$UDID" --domain-type appDataContainer \
    --domain-identifier "$BID" --source "$1" --destination "$2" -q >/dev/null 2>&1 || true
  [ -f "$2" ] || : >"$2"
}
push() { # <text> <path in the container>
  local f="$WORK/push.txt"
  if [ -n "$1" ]; then printf '%s\n' "$1" >"$f"; else : >"$f"; fi
  dc device copy to --device "$UDID" --domain-type appDataContainer \
    --domain-identifier "$BID" --source "$f" --destination "$2" -q >/dev/null
}
log_all() { pull "$SUP/proof/log.txt" "$WORK/log.txt"; cat "$WORK/log.txt"; }
lines() { log_all | wc -l | tr -d ' '; }
seen() { cat "$WORK/seen" 2>/dev/null || echo 0; }
log_new() {
  local n; n=$(seen); log_all | tail -n +$((n + 1)); lines >"$WORK/seen"
}
passcode_required() {
  dc device info lockState --device "$UDID" 2>/dev/null | awk '/passcodeRequired/ {print $3}'
}
wait_lock() { # <true|false> <max s>
  local want=$1 max=$2 i
  for ((i = 0; i < max; i++)); do
    [ "$(passcode_required)" = "$want" ] && { echo "passcodeRequired=$want after ${i}s"; return 0; }
    sleep 1
  done
  echo "TIMEOUT: passcodeRequired never became $want" >&2; return 1
}
app_url() {
  local j="$WORK/apps.json"
  dc device info apps --device "$UDID" --bundle-id "$BID" --json-output "$j" -q >/dev/null 2>&1
  python3 -c 'import json,sys; a=json.load(open(sys.argv[1]))["result"]["apps"]; print(a[0]["url"] if a else "")' "$j"
}
kill_app() {
  local j="$WORK/procs.json" url pid
  url=$(app_url)
  dc device info processes --device "$UDID" --json-output "$j" -q >/dev/null 2>&1
  pid=$(python3 -c '
import json, sys
d = json.load(open(sys.argv[1]))
for p in d["result"]["runningProcesses"]:
    if p.get("executable", "") == sys.argv[2] + "Runner":
        print(p["processIdentifier"])' "$j" "$url")
  if [ -n "$pid" ]; then
    dc device process terminate --device "$UDID" --pid "$pid" --kill -q >/dev/null 2>&1 || true
    echo "killed pid=$pid"
  else
    echo "not running"
  fi
}
wait_for() { # <pattern> <max s>, in lines after $WORK/seen
  local pat=$1 max=$2 i n; n=$(seen)
  for ((i = 0; i < max; i += 2)); do
    # Not grep -q in the pipe: with pipefail its early exit fails the pipe.
    if log_all | tail -n +$((n + 1)) | grep -- "$pat" >/dev/null; then return 0; fi
    sleep 2
  done
  echo "TIMEOUT waiting for $pat" >&2; return 1
}

case "${1:-}" in
  ip) ip ;;
  emu)
    mkdir -p "$EMU_DIR"
    echo '{"emulators":{"auth":{"host":"0.0.0.0","port":9099},"ui":{"enabled":false}}}' >"$EMU_DIR/firebase.json"
    (cd "$EMU_DIR" && nohup node "$FIREBASE_JS" emulators:start --only auth --project demo-marker \
      >"$EMU_DIR/emu.log" 2>&1 &)
    for ((i = 0; i < 60; i++)); do
      curl -s -m 2 "http://$(ip):9099/" | grep -q '"ready": true' && { echo "emulator up on $(ip):9099"; exit 0; }
      sleep 1
    done
    echo "emulator did not come up; see $EMU_DIR/emu.log" >&2; exit 1 ;;
  emu-stop) pkill -f "firebase.js emulators:start --only auth --project demo-marker" || true ;;
  build) cd "$HERE" && "$FLUTTER" build ios --release "--dart-define=EMU_HOST=$(ip)" ;;
  install) dc device install app --device "$UDID" "$HERE/build/ios/iphoneos/Runner.app" ;;
  lockstate) dc device info lockState --device "$UDID" | grep -E 'passcodeRequired|unlockedSinceBoot' ;;
  wait-locked) wait_lock true "${2:-120}" ;;
  wait-unlocked) wait_lock false "${2:-300}" ;;
  cmd) push "$2" "$SUP/proof/cmd" ;;
  arm) push "$2" "$SUP/proof/bgcmd" ;;
  start) dc device process launch --device "$UDID" --terminate-existing "$BID" -q ;;
  bg-launch) dc device process launch --device "$UDID" --no-activate "$BID" ;;
  kill) kill_app ;;
  run)
    lines >"$WORK/seen"; push "$2" "$SUP/proof/cmd"; kill_app >/dev/null
    dc device process launch --device "$UDID" --terminate-existing "$BID" -q
    wait_for DONE "${3:-120}" || true; log_new ;;
  log) log_all; lines >"$WORK/seen" ;;
  log-new) log_new ;;
  wait) wait_for "$2" "${3:-120}" && log_new ;;
  clear-log) push "" "$SUP/proof/log.txt"; echo 0 >"$WORK/seen" ;;
  marker)
    pull "$SUP/firebase_auth_dart_platform/sessions.json.secure" "$WORK/marker"
    if [ -s "$WORK/marker" ]; then cat "$WORK/marker"; echo; else echo "<no marker file>"; fi ;;
  *) sed -n '2,27p' "$0"; exit 2 ;;
esac
