#!/usr/bin/env bash
# P3 on the iOS simulator (not required by the design: the Keychain has no
# apply() window). Same rounds as tool/p3_android.sh.
set -u
source "$(dirname "$0")/ios.sh"
rounds=$1; shift
delays=("$@"); [ ${#delays[@]} -eq 0 ] && delays=(0 5 10 15 20 30 50 100)
for ((r = 1; r <= rounds; r++)); do
  ms=${delays[$(((r - 1) % ${#delays[@]}))]}
  i_run signin >/dev/null || { echo "round $r: signin failed"; continue; }
  i_stop
  n=$(i_lines); i_cmd "kill:$ms"; i_start
  i_wait "$n" KILL_ARMED 60 || { echo "round $r: not armed"; continue; }
  for i in $(seq 1 40); do xcrun simctl spawn "$SIM" launchctl list 2>/dev/null | grep -q "$BID" || break; sleep 0.25; done
  out=$(i_log | tail -n +$((n + 1)))
  ret=no; after=-
  if echo "$out" | grep -q SIGNOUT_RETURNED; then ret=yes; after=$(echo "$out" | sed -n 's/.*SIGNOUT_RETURNED after=\([0-9]*\)us.*/\1/p'); fi
  had=$(echo "$out" | sed -n 's/.*hadUser=\(.*\)/\1/p')
  s=$(i_run status | sed -n 's/.*RESTORED user=\(.*\)/\1/p')
  echo "round $r ms=$ms hadUser=$had returned=$ret after=${after}us restored=$s"
done
