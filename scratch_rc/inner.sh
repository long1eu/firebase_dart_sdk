#!/bin/bash
# Each check records PASS/FAIL in results.txt and goes on; the end fails if any failed.
WORK=$1; OUT=$2; HERE=$(cd "$(dirname "$0")" && pwd)
EX=$HERE/../examples/flutterfire_remote_config_on_linux
BIN=$EX/build/linux/x64/release/bundle/flutterfire_remote_config_on_linux
cp -r "$EX/build/linux/x64/release/bundle" "$WORK/bundle" && BIN=$WORK/bundle/flutterfire_remote_config_on_linux
R=$OUT/results.txt; : > "$R"
check() { if [ "$2" = 0 ]; then echo "PASS  $1"; else echo "FAIL  $1"; fi | tee -a "$R"; }
export LIBGL_ALWAYS_SOFTWARE=1 DISPLAY=:61 GDK_BACKEND=x11
Xvfb :61 -screen 0 1280x800x24 -nolisten tcp > "$OUT/xvfb.log" 2>&1 & sleep 2
id > "$OUT/whoami.txt"

server_up() {  # $1: log name; version back to 1
  SLOG=$OUT/server_$1.jsonl
  python3 "$HERE/fake.py" "$WORK/srv.pem" "$WORK/srv.key" "$SLOG" 443 8900 2>> "$OUT/server_stderr.log" & SPID=$!
  for i in $(seq 50); do grep -q server_start "$SLOG" 2>/dev/null && break; sleep 0.1; done
  curl -sS -o /dev/null -w "curl through the trusted CA: %{http_code}\n" -X POST https://firebaseremoteconfig.googleapis.com/ -d '{}' 2>&1
}
server_down() { kill -9 "$SPID"; wait "$SPID" 2>/dev/null; }
app_up() {  # $1: data home, $2: log
  XDG_DATA_HOME=$1 dbus-run-session -- "$BIN" > "$OUT/app_$2.log" 2>&1 & DPID=$!
  sleep 8
}
app_alive() { pgrep -f "^$BIN" > /dev/null; check "$1: process alive" $?; }
app_down() { pkill -TERM -f "^$BIN"; sleep 2; pkill -KILL -f "^$BIN"; wait "$DPID" 2>/dev/null; }
shot() { import -window root "$OUT/$1.png"; tesseract "$OUT/$1.png" "$OUT/$1" > /dev/null 2>&1; echo "--- $1"; cat "$OUT/$1.txt"; }
sees() { tr '\n' ' ' < "$OUT/$1.txt" | grep -qiE "$2"; check "$1: screen shows /$2/" $?; }
hidden() { ! tr '\n' ' ' < "$OUT/$1.txt" | grep -qiE "$2"; check "$1: screen does not show /$2/" $?; }

echo "=== A. release binary, first install"
server_up release
app_up "$WORK/d1" first; app_alive first
xdotool search --name '.*' getwindowname %@ > "$OUT/windows.txt" 2>&1
shot 01_first_fetch
sees 01_first_fetch 'Hello from Remote Config .side [AB]'; sees 01_first_fetch 'valueRemote'
sees 01_first_fetch 'success'; hidden 01_first_fetch 'changed while'
for i in 1 2 3; do sleep 5; shot "control_no_publish"; done; hidden control_no_publish 'changed while'
T0=$(date +%s.%N); curl -sS -X POST http://127.0.0.1:8900/publish; echo
SEEN=1
for i in $(seq 40); do shot 02_after_publish > /dev/null
  if tr '\n' ' ' < "$OUT/02_after_publish.txt" | grep -qi 'changed while'; then SEEN=0; break; fi; sleep 0.2; done
echo "publish to seen on screen (upper bound, with screenshot and OCR): $(echo "$(date +%s.%N) - $T0" | bc) s" | tee -a "$R"
check "realtime change reached the release app" $SEEN
shot 02_after_publish; sees 02_after_publish 'updated: welcome'
app_down
echo "=== B. release binary, restart offline, same store"
server_down
if curl -sS -m 3 https://firebaseremoteconfig.googleapis.com/ 2>> "$OUT/offline_proof.txt"; then check "server unreachable while offline" 1; else check "server unreachable while offline" 0; fi
app_up "$WORK/d1" offline; sleep 12; app_alive offline
shot 03_offline_restart
sees 03_offline_restart 'changed while running'; sees 03_offline_restart 'valueRemote'; sees 03_offline_restart 'error'
app_down
echo "=== C. control: offline with an empty store gives the in-app defaults"
app_up "$WORK/d_empty" offline_empty; sleep 12; shot 04_offline_empty_store
sees 04_offline_empty_store 'in-app defaults'; hidden 04_offline_empty_store 'valueRemote'
app_down
echo "=== D. fresh installs of the release binary"
SAVED=$SLOG; server_up release2
for n in 2 3 4 5 6 7; do app_up "$WORK/d$n" "fresh$n"; shot "05_fresh_$n"; app_down; done
server_down
cat "$OUT"/server_release*.jsonl > "$OUT/server_all_release.jsonl"
python3 - "$OUT/server_all_release.jsonl" <<'P' | tee -a "$R"
import json, sys
rows = [json.loads(l) for l in open(sys.argv[1])]
c = [r['fid'] for r in rows if r['call'] == 'create_installation']
f = {r['fid']: r['side'] for r in rows if r['call'] == 'fetch'}
print(('PASS' if len(c) == len(set(c)) == 7 else 'FAIL'), ' 7 installs made', len(c), 'registrations,', len(set(c)), 'distinct ids')
print('sides (the FAKE hashes the id; this is not Google percent()):', f)
P
echo "=== E. the example's own integration tests (official API asserts), debug build"
cd "$EX"; export XDG_DATA_HOME=$WORK/d_test
DEF="--dart-define=API_KEY=$(cat "$WORK/placeholder_key") --dart-define=APP_ID=1:123456789012:web:abcdef0123456789 --dart-define=PROJECT_ID=fake-project --dart-define=SENDER_ID=123456789012"
server_up test
timeout 420 dbus-run-session -- flutter test --no-pub integration_test/app_test.dart -d linux $DEF > "$OUT/test_app.log" 2>&1; check "integration_test/app_test.dart" $?
( for i in $(seq 400); do grep -q 'listening; ' "$OUT/test_realtime.log" 2>/dev/null && break; sleep 1; done; sleep 3; curl -sS -X POST http://127.0.0.1:8900/publish ) &
timeout 420 dbus-run-session -- flutter test --no-pub integration_test/realtime_test.dart -d linux $DEF > "$OUT/test_realtime.log" 2>&1; check "integration_test/realtime_test.dart" $?
server_down
cp "$HERE/offline_test.dart" integration_test/
timeout 300 dbus-run-session -- flutter test --no-pub integration_test/offline_test.dart -d linux $DEF --dart-define=EXPECT_REMOTE=true > "$OUT/test_offline.log" 2>&1; check "offline_test.dart (scratch), same store: activated typed values" $?
XDG_DATA_HOME=$WORK/d_test_empty timeout 300 dbus-run-session -- flutter test --no-pub integration_test/offline_test.dart -d linux $DEF > "$OUT/test_offline_empty.log" 2>&1; check "offline_test.dart (scratch), empty store: in-app defaults (control)" $?
rm integration_test/offline_test.dart
echo; cat "$R"; tail -n 25 "$OUT"/test_*.log
! grep -q '^FAIL' "$R"
