#!/usr/bin/env bash
# Real-library tests of the keyring gate of Linux (tests 1, 5, 6 and 7 to 9 of the design note of 2026-12-07): a
# Flutter Linux app (keyring_prompt_app.dart) writes a session through SecureAuthStorage while gnome-keyring shows a
# prompt in Xvfb, and xdotool answers it, late, or dismisses it.
#
#   h1         no keyring yet, nobody answers (the report): the timers keep running, KeyringTimeout after the real
#              60 s, unavailable (a caller keeps the session in memory), and the app quits with 0 while the helper
#              is still blocked in libsecret
#   n1         no session bus: the plugin is called and fails as before (Libsecret error, unavailable), no wait
#   d1         a locked login keyring, the password typed at 3 s: stored; timers ran while the prompt was open
#   d2         no keyring yet, the "new keyring" prompt answered at 3 s: stored
#   d3-locked  a locked login keyring, the prompt dismissed (Escape): KeyringLocked, unavailable, one prompt only
#   d3-new     no keyring yet, the prompt dismissed (Escape): KeyringUnreachable, unavailable, one prompt only
#   l1-late    a locked keyring, the password typed 5 s after the timeout: KeyringTimeout; afterwards no `.gate-`
#              item is left and the plugin's item is byte for byte what it was
#   l1-after   the same, typed 1 s after the timeout
#   l1-before  typed 4 s before the timeout: stored
#
# Each case runs in `xvfb-run -a dbus-run-session` with a HOME and XDG_RUNTIME_DIR of its own, so the user's keyring
# is never touched. Needs Linux with Flutter (FLUTTER, default /opt/flutter/bin/flutter) and its Linux desktop
# toolchain, libsecret-1-dev, xvfb (xvfb-run), dbus (dbus-run-session), gnome-keyring, gcr (gcr-prompter),
# libsecret-tools (secret-tool), libglib2.0-bin (gdbus) and xdotool.
#
#   test/linux/keyring_prompt_test.sh [case ...]     # every case when none is named
#
# L1_TIMEOUT (seconds, default 10, at least 5) shortens the gate's 60 s for the l1 cases only; every other case runs
# with the package's 60 s (a GATE_TIMEOUT of the calling shell is removed). The app is built once into WORK
# (default a new temporary directory); the log of each case is WORK/<case>/log. Exits 1 when a case fails.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
pkg="$(cd "$here/../.." && pwd)"
root="$(cd "$pkg/../.." && pwd)"
FLUTTER="${FLUTTER:-/opt/flutter/bin/flutter}"
PW="${KEYRING_PASSWORD:-keyring-test-password}"
L1_TIMEOUT="${L1_TIMEOUT:-10}"
all_cases=(h1 n1 d1 d2 d3-locked d3-new l1-late l1-after l1-before)

# ---------------------------------------------------------------------------------------------------------------
# Inside one case: Xvfb and a session bus of its own are running; cwd is the case's directory.
# ---------------------------------------------------------------------------------------------------------------

failed=0
check() { # description, then a command that must succeed
  local what="$1"
  shift
  if "$@"; then echo "CHECK ok   $what"; else echo "CHECK FAIL $what"; failed=1; fi
}

start_unlocked() { printf '%s' "$PW" | gnome-keyring-daemon --unlock --components=secrets > /dev/null; }
start_without_keyring() { gnome-keyring-daemon --start --components=secrets > /dev/null; }
lock_login() {
  gdbus call --session --dest org.freedesktop.secrets --object-path /org/freedesktop/secrets \
    --method org.freedesktop.Secret.Service.Lock "['/org/freedesktop/secrets/collection/login']" > /dev/null
}

# The visible prompt window, waiting up to $1 seconds; fails when none appears.
prompt_window() {
  local id
  for _ in $(seq 1 $(($1 * 4))); do
    id="$(xdotool search --onlyvisible --class gcr-prompter 2> /dev/null | tail -1 || true)"
    if [ -n "$id" ]; then
      echo "$id"
      return 0
    fi
    sleep 0.25
  done
  return 1
}

# At $1 seconds after the start of the app: "unlock" types the password, "new" types it twice (Tab between the two
# fields of the new-keyring prompt), "dismiss" presses Escape.
answer() {
  local at="$1" how="$2" id
  sleep "$at"
  if ! id="$(prompt_window 10)"; then
    echo "driver: no prompt to answer at ${at}s" | tee -a driver.txt
    return 0
  fi
  xdotool windowfocus "$id"
  sleep 0.3
  case "$how" in
    unlock) xdotool type --delay 30 "$PW" && xdotool key Return ;;
    new) xdotool type --delay 30 "$PW" && xdotool key Tab && xdotool type --delay 30 "$PW" && xdotool key Return ;;
    dismiss) xdotool key Escape ;;
  esac
  echo "driver: ${how} at ${at}s (window $id)" | tee -a driver.txt
}

# Runs the app with the given environment (NAME=value ...) in the background: $app_pid, output in app.out. The app
# has the package's 60 s timeout unless GATE_TIMEOUT is among the arguments.
run_app() {
  env -u GATE_TIMEOUT "$@" "$APP" > app.out 2>&1 &
  app_pid=$!
}

# Samples the prompt while the app runs, into prompts.txt: the id of the visible prompt window (the last one the
# search lists, as answer does), or "-" when none is visible.
watch_prompts() {
  : > prompts.txt
  local id
  while kill -0 "$app_pid" 2> /dev/null; do
    id="$(xdotool search --onlyvisible --class gcr-prompter 2> /dev/null | tail -1 || true)"
    echo "${id:--}" >> prompts.txt
    sleep 0.25
  done
}

wait_app() {
  local rc=0
  wait "$app_pid" || rc=$?
  cat app.out
  check "the app exits with 0 (rc $rc)" test "$rc" -eq 0
}

has() { grep -q -- "$1" app.out; }
result_at() { sed -n 's/^\[\([0-9.]*\)\] result=.*/\1/p' app.out | head -1; }
# The number of prompts seen: a prompt is one lifetime of a visible window, so a sample counts when it shows a window
# and the sample before showed none or another one.
prompts() { awk 'BEGIN { prev = "-" } { if ($0 != "-" && $0 != prev) n++; prev = $0 } END { print n + 0 }' prompts.txt; }
ticks_before_result() { awk '/result=/ { exit } / tick / { n++ } END { print n + 0 }' app.out; }
plugin_item() { secret-tool lookup account "$APP_ID.secureStorage" 2> /dev/null || true; }
gate_items() { secret-tool search --all service firebase_auth_secure_storage 2>&1 | grep -c '\.gate-' || true; }

# Seeds the plugin's item with a first run on an unlocked keyring, then locks the keyring.
seed_and_lock() {
  run_app VALUE=before
  wait "$app_pid"
  grep -q 'result=stored' app.out || { cat app.out; echo "CHECK FAIL the seed run stored"; exit 1; }
  plugin_item > item.before
  lock_login
}

inside() {
  local name="$1"
  cd "$CASE_DIR"
  case "$name" in
    h1)
      start_without_keyring
      run_app VALUE=after LINGER=2
      watch_prompts
      wait_app
      check "refused as KeyringTimeout, unavailable" has 'result=error code=KeyringTimeout unavailable=true'
      check "the timers ran until the 60 s timeout (ticks before the result: $(ticks_before_result))" \
        test "$(ticks_before_result)" -ge 59
      # The last sample taken while the app ran: gnome-keyring closes the prompt once its caller is gone, so a look
      # after the app quit cannot tell.
      check "the prompt was still open when the app quit (the helper was blocked at exit)" \
        test "$(tail -1 prompts.txt)" != -
      check "one prompt ($(prompts))" test "$(prompts)" -eq 1
      ;;
    n1)
      run_app VALUE=after DBUS_SESSION_BUS_ADDRESS=unix:path=/nonexistent
      wait_app
      check "the plugin's own error, unavailable" has 'result=error code=Libsecret error unavailable=true'
      check "no wait (result at $(result_at) s)" awk -v t="$(result_at)" 'BEGIN { exit !(t != "" && t < 3) }'
      ;;
    d1)
      start_unlocked
      seed_and_lock
      run_app VALUE=after
      answer 3 unlock &
      watch_prompts
      wait_app
      check "stored after the password was typed" has 'result=stored'
      check "read back" has 'read=after'
      check "timers ran while the prompt was open (ticks before the result: $(ticks_before_result))" \
        test "$(ticks_before_result)" -ge 2
      check "one prompt ($(prompts))" test "$(prompts)" -eq 1
      ;;
    d2)
      start_without_keyring
      run_app VALUE=after
      answer 3 new &
      watch_prompts
      wait_app
      check "stored after the new keyring was made" has 'result=stored'
      check "read back" has 'read=after'
      check "timers ran while the prompt was open" test "$(ticks_before_result)" -ge 2
      check "one prompt ($(prompts))" test "$(prompts)" -eq 1
      ;;
    d3-locked | d3-new)
      if [ "$name" = d3-locked ]; then
        start_unlocked
        seed_and_lock
        code=KeyringLocked
      else
        start_without_keyring
        code=KeyringUnreachable
      fi
      run_app VALUE=after LINGER=5
      answer 3 dismiss &
      watch_prompts
      wait_app
      check "refused as $code, unavailable" has "result=error code=$code unavailable=true"
      check "no second prompt ($(prompts) seen)" test "$(prompts)" -eq 1
      if [ "$name" = d3-locked ]; then
        # Still locked: secret-tool opens an unlock prompt, which the driver answers with the password.
        answer 1 unlock &
        plugin_item > item.after
        wait
        check "the plugin's item was read back" test -s item.after
        check "the plugin's item was not touched" diff -q item.before item.after
      fi
      ;;
    l1-late | l1-after | l1-before)
      start_unlocked
      seed_and_lock
      case "$name" in
        l1-late) at=$((L1_TIMEOUT + 5)) ;;
        l1-after) at=$((L1_TIMEOUT + 1)) ;;
        l1-before) at=$((L1_TIMEOUT - 4)) ;;
      esac
      run_app VALUE=after GATE_TIMEOUT="$L1_TIMEOUT" LINGER=10
      answer "$at" unlock &
      watch_prompts
      wait_app
      # The answer unlocked the keyring: what is in it can be read now.
      sleep 2
      check "the driver answered" grep -q 'driver: unlock' driver.txt
      check "no .gate- item is left ($(gate_items))" test "$(gate_items)" -eq 0
      if [ "$name" = l1-before ]; then
        check "stored (answered before the timeout)" has 'result=stored'
      else
        check "refused as KeyringTimeout, unavailable" has 'result=error code=KeyringTimeout unavailable=true'
        check "the plugin's item is byte for byte what it was" diff -q item.before <(plugin_item)
      fi
      check "timers ran until the timeout (ticks before the result: $(ticks_before_result))" \
        test "$(ticks_before_result)" -ge $((at < L1_TIMEOUT ? at - 1 : L1_TIMEOUT - 1))
      ;;
    *)
      echo "unknown case: $name"
      exit 2
      ;;
  esac
  return "$failed"
}

if [ "${1:-}" = --inside ]; then
  inside "$2"
  exit $?
fi

# ---------------------------------------------------------------------------------------------------------------
# Outside: build the app once, then run each case in a display and a session bus of its own.
# ---------------------------------------------------------------------------------------------------------------

work="${WORK:-$(mktemp -d -t keyring_prompt.XXXXXX)}"
app_dir="$work/keyring_prompt_check"
bundle="$app_dir/build/linux/x64/release/bundle/keyring_prompt_check"
if [ ! -x "$bundle" ]; then
  rm -rf "$app_dir"
  "$FLUTTER" create --platforms=linux --org com.example --project-name keyring_prompt_check "$app_dir" > /dev/null
  rm -rf "$app_dir/test" "$app_dir/analysis_options.yaml"
  cp "$here/keyring_prompt_app.dart" "$app_dir/lib/main.dart"
  cat > "$app_dir/pubspec.yaml" << EOF
name: keyring_prompt_check
publish_to: none
environment:
  sdk: ^3.8.0
dependencies:
  flutter:
    sdk: flutter
  firebase_auth_secure_storage_flutter:
    path: $pkg
dependency_overrides:
  _firebase_transport_dart:
    path: $root/firebase_core/_firebase_transport_dart
  firebase_auth_providers_dart:
    path: $root/firebase_auth/firebase_auth_providers_dart
  firebase_app_dart:
    path: $root/firebase_core/firebase_app_dart
  secure_flow:
    path: $root/secure_flow/secure_flow
  secure_flow_store:
    path: $root/secure_flow/secure_flow_store
EOF
  (cd "$app_dir" && "$FLUTTER" pub get > /dev/null && "$FLUTTER" build linux --release)
fi
app_id="$(sed -n 's/^set(APPLICATION_ID "\(.*\)")$/\1/p' "$app_dir/linux/CMakeLists.txt")"
echo "app: $bundle ($app_id); logs in $work"

cases=("$@")
if [ ${#cases[@]} -eq 0 ]; then cases=("${all_cases[@]}"); fi
status=0
for name in "${cases[@]}"; do
  dir="$work/$name"
  rm -rf "$dir"
  mkdir -p "$dir/home" "$dir/run"
  chmod 700 "$dir/run"
  rc=0
  env HOME="$dir/home" XDG_RUNTIME_DIR="$dir/run" CASE_DIR="$dir" APP="$bundle" APP_ID="$app_id" \
    PW="$PW" L1_TIMEOUT="$L1_TIMEOUT" \
    timeout 300 xvfb-run -a dbus-run-session -- bash "$0" --inside "$name" > "$dir/log" 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then
    echo "PASS $name"
  else
    echo "FAIL $name (rc $rc):"
    grep -E '^CHECK FAIL|^driver:' "$dir/log" | sed 's/^/  /' || true
    status=1
  fi
done
exit "$status"
