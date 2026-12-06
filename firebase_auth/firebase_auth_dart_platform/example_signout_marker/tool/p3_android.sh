#!/usr/bin/env bash
# P3 / P3c: sign in, then signOut() with a self SIGKILL <ms> after the call
# began, then a fresh start. Prints one line per round:
#   round ms returned=<yes|no> after=<us> restored=<uid|null>
# Usage: tool/p3_android.sh <rounds> [delays...]
set -u
source "$(dirname "$0")/android.sh"
rounds=$1; shift
delays=("$@"); [ ${#delays[@]} -eq 0 ] && delays=(0 5 10 15 20 25 30 35 40 50 60 80 100 130 160 200)
for ((r = 1; r <= rounds; r++)); do
  ms=${delays[$(((r - 1) % ${#delays[@]}))]}
  a_run signin >/dev/null || { echo "round $r: signin failed"; continue; }
  sleep 0.5; a_stop
  n=$(a_lines); a_cmd "kill:$ms"; a_start
  a_wait "$n" KILL_ARMED 40 || { echo "round $r: not armed"; continue; }
  for i in $(seq 1 40); do adb shell pidof $PKG >/dev/null || break; sleep 0.25; done
  out=$(a_log | tail -n +$((n + 1)))
  ret=no; after=-
  if echo "$out" | grep -q SIGNOUT_RETURNED; then ret=yes; after=$(echo "$out" | sed -n 's/.*SIGNOUT_RETURNED after=\([0-9]*\)us.*/\1/p'); fi
  had=$(echo "$out" | sed -n 's/.*hadUser=\(.*\)/\1/p')
  s=$(a_run status | sed -n 's/.*RESTORED user=\(.*\)/\1/p')
  echo "round $r ms=$ms hadUser=$had returned=$ret after=${after}us restored=$s"
done
