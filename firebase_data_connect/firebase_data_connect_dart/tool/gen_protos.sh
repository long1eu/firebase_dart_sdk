#!/usr/bin/env bash
# Regenerates lib/src/proto from res/protos: the message classes, plus the `ConnectorServiceApi`
# client class that protoc_plugin always writes into connector_service.pb.dart (nothing calls it:
# calls go through GrpcCaller with RpcMethod). Recorded with protoc 36.2 and protoc_plugin 25.1.0
# (matches protobuf 6.x):
#   dart pub global activate protoc_plugin 25.1.0
# and either a working `protoc` or `python -m grpc_tools.protoc` (set PROTOC to override). protoc's
# own include directory supplies the well-known types (google/protobuf/*.proto). Running it twice
# leaves `git status` unchanged.
#
# The plugin version is checked twice before lib/src/proto is touched. Without PROTOC_GEN_DART, the
# globally activated protoc_plugin must be 25.1.0, and it is passed to protoc by path, so another
# protoc-gen-dart earlier on PATH is never used. With PROTOC_GEN_DART (a protoc-gen-dart executable
# built from protoc_plugin 25.1.0), the version cannot be asked. In both cases the output must carry
# the marks of 25.x after 25.0.0: `$_createMessage` in every *.pb.dart that declares a message
# (25.0.0 writes none), and no relative import of a well-known type (21.x writes
# `import 'google/protobuf/...'`).
set -euo pipefail
cd "$(dirname "$0")/.."
PLUGIN_VERSION=25.1.0
PROTOC="${PROTOC:-protoc}"
OUT=lib/src/proto
if ! $PROTOC --version >/dev/null 2>&1; then
  echo "protoc not usable; set PROTOC, e.g. PROTOC='python -m grpc_tools.protoc'" >&2
  exit 1
fi
if [ -n "${PROTOC_GEN_DART:-}" ]; then
  PLUGIN_PATH="$PROTOC_GEN_DART"
else
  if ! dart pub global list 2>/dev/null | grep -qx "protoc_plugin $PLUGIN_VERSION"; then
    ACTIVE=$(dart pub global list 2>/dev/null | grep '^protoc_plugin ' || echo none)
    echo "protoc_plugin $PLUGIN_VERSION is not the globally active version (active: $ACTIVE)." >&2
    echo "Run: dart pub global activate protoc_plugin $PLUGIN_VERSION" \
      "(or set PROTOC_GEN_DART to a protoc-gen-dart built from it)." >&2
    exit 1
  fi
  PLUGIN_PATH="${PUB_CACHE:-$HOME/.pub-cache}/bin/protoc-gen-dart"
fi
if [ ! -x "$PLUGIN_PATH" ]; then
  echo "protoc-gen-dart not found or not executable at $PLUGIN_PATH." >&2
  exit 1
fi
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
# field_behavior.proto only declares an option: it is needed on the include path and has no Dart
# consumer. The well-known types are not generated: the generated code imports them from
# package:protobuf/well_known_types, and the barrel lib/src/proto/google/protobuf/index.dart
# (written below) re-exports them from there.
EXCLUDE='^google/api/field_behavior\.proto$|^google/protobuf/'
PROTOS=$(cd res/protos && find . -name '*.proto' | sed 's|^\./||' | sort | grep -Ev "$EXCLUDE")
# shellcheck disable=SC2086 # one argument per proto file; the names hold no spaces
(cd res/protos && $PROTOC -I. --plugin="protoc-gen-dart=$PLUGIN_PATH" $PROTOS --dart_out="$TMP")
# The output check, before anything in lib/src/proto changes. Only files that declare a message are
# checked (google/rpc/code.pb.dart holds only an enum).
# shellcheck disable=SC2016 # `$pb` and `$_createMessage` are literal text, not expansions
while read -r f; do
  grep -q 'extends \$pb.GeneratedMessage' "$f" || continue
  if ! grep -q '\$_createMessage' "$f"; then
    echo "$f has no \$_createMessage: the plugin is not protoc_plugin $PLUGIN_VERSION." >&2
    exit 1
  fi
done < <(find "$TMP" -name '*.pb.dart')
if grep -rlq "^import 'google/protobuf/" "$TMP"; then
  echo "The output imports well-known types by relative path: the plugin is not protoc_plugin" \
    "$PLUGIN_VERSION." >&2
  exit 1
fi
# A first run has no output folder yet.
mkdir -p "$OUT/google/protobuf"
# Drop the old output, barrels included: every file in lib/src/proto is written by this script.
find "$OUT" \( -name '*.pb*.dart' -o -name index.dart \) -delete
cp -R "$TMP"/. "$OUT"/
# The JSON descriptors (*.pbjson.dart) are for reflection, which nothing here uses, and the server
# bases (*.pbserver.dart, written for every service even without the grpc option) are service stubs,
# which nothing calls: neither is kept, and the barrels below do not export them.
find "$OUT" \( -name '*.pbjson.dart' -o -name '*.pbserver.dart' \) -delete
# One index.dart barrel per folder that holds generated files, the root included.
find "$OUT" -type d | sort | while read -r d; do
  files=$(cd "$d" && find . -maxdepth 1 -name '*.pb*.dart' | sed 's|^\./||' | sort)
  [ -z "$files" ] && continue
  for f in $files; do echo "export '$f';"; done >"$d/index.dart"
done
# The well-known types that res/protos imports, from package:protobuf.
WKT=package:protobuf/well_known_types/google/protobuf
{
  for t in duration struct; do
    echo "export '$WKT/$t.pb.dart';"
    [ "$t" = struct ] && echo "export '$WKT/$t.pbenum.dart';"
  done
} >"$OUT/google/protobuf/index.dart"
# The barrels are written by this script: format them so that the output is what `dart format lib`
# leaves (the generated .pb files are already formatted by the plugin).
find "$OUT" -name index.dart -print0 | xargs -0 dart format >/dev/null
