#!/usr/bin/env bash
# Compiles the three sample applications of tool/size (the same program with Firestore Lite,
# with Firestore Lite plus lite_pipelines.dart, and with the main library) with
# `dart compile js -O2` and prints their sizes, raw and gzipped. Fails if either lite
# application contains code of the local store, the sync engine, the remote store or the
# WebChannel transport (read from the compiler's --dump-info output), if the plain lite
# application contains pipeline code, or if one grew past its budget stated in
# tool/size/check_size.dart.
#
# Usage: tool/check_size.sh
#
# Environment:
#   SIZE_OUT_DIR  where the compiled programs and the dumps go (default: a new temp dir)
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PKG="$ROOT/cloud_firestore/cloud_firestore_dart"
OUT="${SIZE_OUT_DIR:-$(mktemp -d)}"

(cd "$PKG" && dart pub get >/dev/null) || exit 2

# find_up <dir> <path>: <dir>/<path>, or <path> in the closest parent of <dir> that has it. pub
# writes pubspec.lock and .dart_tool/package_config.json in the package, or only at the root of
# the pub workspace the package is in.
find_up() {
  local dir="$1"
  until [ -e "$dir/$2" ]; do
    [ "$dir" = / ] && return 1
    dir="$(dirname "$dir")"
  done
  echo "$dir/$2"
}
CONFIG="$(find_up "$PKG" .dart_tool/package_config.json)" || exit 2
dart "$ROOT/tool/size/check_size.dart" "$CONFIG" "$OUT"
rc=$?
echo "Output in $OUT"
exit $rc
