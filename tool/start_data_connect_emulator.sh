#!/usr/bin/env bash
# Starts a private Firebase Data Connect emulator (part of firebase-tools; the emulator binary and an
# embedded PGLite database) in the background, on 127.0.0.1:<port>, for project demo-test. It serves
# the fixture of tool/data_connect_emulator/dataconnect: service test-service, connector
# test-connector, location us-central1. One port serves REST, gRPC (plaintext h2c only) and WebSocket.
#
# Usage: tool/start_data_connect_emulator.sh [port]     (default 9499; the CLI's own default is 9399)
#
# The pid file and the log are in EMULATOR_DIR. Stop it with tool/stop_data_connect_emulator.sh [port].
#
# Four ports are used and each must be free before the start:
#   port                      the Data Connect emulator
#   port + 100                the emulator hub        (DATA_CONNECT_HUB_PORT)
#   port + 200                its logging server      (DATA_CONNECT_LOGGING_PORT)
#   port + 300                the embedded PGLite     (DATA_CONNECT_POSTGRES_PORT; the CLI's own is 5432)
#
# Environment:
#   EMULATOR_DIR   directory for the pid file, log and generated firebase.json
#                  (default: <repo>/.emulator)
#   FIREBASE_CLI   the firebase command (default: the first of
#                  $EMULATOR_DIR/node_modules/.bin/firebase,
#                  <repo>/.emulator/node_modules/.bin/firebase (in a git worktree also the
#                  one of the main checkout), and `firebase` on the PATH)
#
#   DATA_CONNECT_FIXTURE  the absolute path of another fixture directory (the one with dataconnect.yaml);
#                  the production kit's is tool/verify_production_data_connect/dataconnect
#   DATA_CONNECT_READY    location/service/connector/query of that fixture, asked (as the made-up user
#                  "ready", with an unsigned token only an emulator accepts) until it answers 200
#   DATA_CONNECT_READY_VARIABLES  the JSON object of that query's variables (default: none)
#
# The Data Connect emulator binary (dataconnect-emulator-* in ~/.cache/firebase/emulators) must
# already be downloaded, in the version the CLI runs; the script refuses to start otherwise, so that
# nothing is fetched.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
EMU="${EMULATOR_DIR:-$ROOT/.emulator}"
FIXTURE="${DATA_CONNECT_FIXTURE:-$ROOT/tool/data_connect_emulator/dataconnect}"
READY="${DATA_CONNECT_READY:-us-central1/test-service/test-connector/ListItems}"
PORT="${1:-9499}"
HUB_PORT="${DATA_CONNECT_HUB_PORT:-}"
LOGGING_PORT="${DATA_CONNECT_LOGGING_PORT:-}"
POSTGRES_PORT="${DATA_CONNECT_POSTGRES_PORT:-}"
case "$PORT" in
'' | *[!0-9]*)
  echo "Usage: $0 [port] (the port is a number: $PORT)"
  exit 2
  ;;
esac
HUB_PORT="${HUB_PORT:-$((PORT + 100))}"
LOGGING_PORT="${LOGGING_PORT:-$((PORT + 200))}"
POSTGRES_PORT="${POSTGRES_PORT:-$((PORT + 300))}"
for P in "$PORT" "$HUB_PORT" "$LOGGING_PORT" "$POSTGRES_PORT"; do
  case "$P" in
  '' | *[!0-9]*)
    echo "Usage: $0 [port] (ports are numbers: $P)"
    exit 2
    ;;
  8080 | 8181 | 9000 | 9099 | 9199 | 4400 | 4500 | 9399 | 5432)
    echo "$P is a shared or default emulator port; pick another one."
    exit 2
    ;;
  esac
  if [ "$P" -gt 65535 ]; then
    echo "$P is not a port number; pick a lower port."
    exit 2
  fi
done
if [ ! -d "$FIXTURE" ]; then
  echo "The fixture $FIXTURE does not exist."
  exit 2
fi
case "$FIXTURE$EMU" in
*[\"\\]*)
  echo "The repository path must not contain a double quote or a backslash (it goes into firebase.json)."
  exit 2
  ;;
esac
PID="$EMU/data_connect_emulator_$PORT.pid"
LOG="$EMU/data_connect_emulator_$PORT.log"
CFG="$EMU/data_connect_emulator_$PORT"

if [ -f "$PID" ] && kill -0 "$(cat "$PID")" 2>/dev/null; then
  echo "Data Connect emulator already running on port $PORT (pid $(cat "$PID"))"
  echo "export FIREBASE_DATA_CONNECT_EMULATOR_HOST=127.0.0.1:$PORT"
  exit 0
fi
# A plain TCP connect: the PGLite port does not speak HTTP.
for P in "$PORT" "$HUB_PORT" "$LOGGING_PORT" "$POSTGRES_PORT"; do
  if (exec 3<>"/dev/tcp/127.0.0.1/$P") 2>/dev/null; then
    echo "Port $P is already in use by a process this script did not start; not starting."
    exit 1
  fi
done

CLI="${FIREBASE_CLI:-}"
if [ -z "$CLI" ]; then
  # The local installs come before the PATH, which may hold a firebase binary for another
  # architecture. In a git worktree <repo> is the worktree; the main checkout is tried too.
  MAIN_ROOT="$(cd "$ROOT" && git rev-parse --path-format=absolute --git-common-dir 2>/dev/null || true)"
  MAIN_ROOT="${MAIN_ROOT%/.git}"
  for C in "$EMU/node_modules/.bin/firebase" "$ROOT/.emulator/node_modules/.bin/firebase" \
    ${MAIN_ROOT:+"$MAIN_ROOT/.emulator/node_modules/.bin/firebase"}; do
    if [ -x "$C" ]; then
      CLI="$C"
      break
    fi
  done
  [ -n "$CLI" ] || CLI="$(command -v firebase || true)"
fi
if [ -z "$CLI" ]; then
  echo "The firebase CLI was not found. Install it (mkdir -p .emulator && cd .emulator &&"
  echo "npm init -y && npm install firebase-tools) or set FIREBASE_CLI."
  exit 1
fi
if ! CLI_CHECK="$("$CLI" --version 2>&1)"; then
  echo "The firebase CLI $CLI cannot run:"
  echo "  $CLI_CHECK"
  echo "Install firebase-tools locally or set FIREBASE_CLI to a firebase command that runs here."
  exit 1
fi

# Each version of the CLI runs one version of the binary, and downloads it (deleting the other one) when
# the cache holds another. The name is in the CLI's package; a standalone CLI does not show it, and then
# any version counts.
CACHE="$HOME/.cache/firebase/emulators"
INFO="$(dirname "$(readlink -f "$CLI" 2>/dev/null || echo "$CLI")")/../emulator/downloadableEmulatorInfo.json"
BINARY=""
if [ -f "$INFO" ]; then
  BINARY="$(sed -n 's/.*"downloadPathRelativeToCacheDir": "\(dataconnect-emulator-[0-9.]*[0-9]\).*/\1/p' "$INFO" | head -n 1)"
fi
if ! ls "$CACHE/${BINARY:-dataconnect-emulator-}"* >/dev/null 2>&1; then
  echo "${BINARY:-The Data Connect emulator} is not in ~/.cache/firebase/emulators; the CLI would download it"
  echo "(and delete another version of it)."
  echo "Fetch it once with: $CLI setup:emulators:dataconnect"
  exit 1
fi

mkdir -p "$EMU" "$CFG"
# A configuration of its own: only the Data Connect emulator, every port off the CLI defaults, no UI.
cat >"$CFG/firebase.json" <<JSON
{
  "dataconnect": {"source": "$FIXTURE"},
  "emulators": {
    "dataconnect": {"host": "127.0.0.1", "port": $PORT, "postgresPort": $POSTGRES_PORT},
    "hub": {"host": "127.0.0.1", "port": $HUB_PORT},
    "logging": {"host": "127.0.0.1", "port": $LOGGING_PORT},
    "ui": {"enabled": false}
  }
}
JSON
cat >"$CFG/.firebaserc" <<'JSON'
{
  "projects": {"default": "demo-test"}
}
JSON
# exec: the pid file holds the pid of the CLI (node) itself.
(cd "$CFG" && exec nohup "$CLI" emulators:start --only dataconnect --project demo-test \
  --config "$CFG/firebase.json" >"$LOG" 2>&1) &
echo $! >"$PID"
# The port answers before the connector is served (503 or not-found for a few seconds), so ready
# means a real query of the fixture returns 200.
IFS=/ read -r READY_LOCATION READY_SERVICE READY_CONNECTOR READY_QUERY <<<"$READY"
RESOURCE="projects/demo-test/locations/$READY_LOCATION/services/$READY_SERVICE/connectors/$READY_CONNECTOR"
BODY="{\"name\": \"$RESOURCE\", \"operationName\": \"$READY_QUERY\"${DATA_CONNECT_READY_VARIABLES:+, \"variables\": $DATA_CONNECT_READY_VARIABLES}}"
# {"alg":"none","typ":"JWT"}.{"sub":"ready","user_id":"ready"}. without a signature.
READY_TOKEN="eyJhbGciOiJub25lIiwidHlwIjoiSldUIn0.eyJzdWIiOiJyZWFkeSIsInVzZXJfaWQiOiJyZWFkeSJ9."
ready() {
  # The body is built beforehand and the code goes to a variable: bash 3.2 (macOS) brace-expands a
  # `{a, b}` inside "$(...)" inside `[ ]`, runs curl twice and fails with `[: too many arguments`.
  local code
  code="$(curl -s -o /dev/null -w '%{http_code}' -X POST -H 'Content-Type: application/json' \
    ${DATA_CONNECT_FIXTURE:+-H "X-Firebase-Auth-Token: $READY_TOKEN"} \
    -d "$BODY" "http://127.0.0.1:$PORT/v1/$RESOURCE:executeQuery")"
  [ "$code" = 200 ]
}
for _ in $(seq 1 120); do
  ready && break
  kill -0 "$(cat "$PID")" 2>/dev/null || {
    echo "The Data Connect emulator died, see $LOG"
    tail -20 "$LOG"
    rm -f "$PID"
    exit 1
  }
  sleep 1
done
ready || {
  echo "Timed out after 120 s waiting for $READY_QUERY to answer on the Data Connect emulator, see $LOG"
  exit 1
}
echo "Data Connect emulator up on 127.0.0.1:$PORT, hub $HUB_PORT, logging $LOGGING_PORT, PGLite $POSTGRES_PORT (pid $(cat "$PID"), log $LOG)"
echo "export FIREBASE_DATA_CONNECT_EMULATOR_HOST=127.0.0.1:$PORT"
