#!/usr/bin/env bash
# Build all standalone programs. No downloads, installs or external mutations.
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
MORMOT="${MM_MORMOT_DIR:-${MORMOT_DIR:-}}"
FPC="${FPC_BIN:-fpc}"
PIN="${MM_MORMOT_SHA:-ead6470c0c4abba78c11ca8bc157e5cfee804972}"
EXPECTED_FPC="${MM_FPC_VERSION:-3.2.5}"
MODE="${MM_SQLITE_MODE:-dynamic}"
[[ "$(uname -s)" = Linux && "$(uname -m)" = x86_64 ]] || { echo "Candidate build scripts target Linux x86_64"; exit 1; }
[[ -n "$MORMOT" ]] || { echo "Set MM_MORMOT_DIR to a local mORMot2 checkout"; exit 1; }
MORMOT="$(realpath -e "$MORMOT")"
FPC="$(command -v "$FPC")"
[[ "$("$FPC" -iV)" = "$EXPECTED_FPC" ]] || { echo "Expected FPC $EXPECTED_FPC"; exit 1; }
[[ "$(git -C "$MORMOT" rev-parse HEAD)" = "$PIN" ]] || { echo "Unexpected mORMot2 revision; expected $PIN"; exit 1; }
[[ -z "$(git -C "$MORMOT" status --porcelain --untracked-files=no)" ]] || { echo "mORMot2 tracked sources must be clean"; exit 1; }
SOURCE="$MORMOT"
FLAGS=()
case "$MODE" in
  dynamic)
    # Pinned mORMot2 static unit supports dynamic loading under this define.
    FLAGS+=(-dNOSQLITE3STATIC)
    ;;
  static)
    # Explicit, previously verified SQLite 3.51.3 source/static-object snapshot.
    # No assumption about sibling repositories, and no patching the checkout.
    SOURCE="$(realpath -e "${MM_SQLITE_SOURCE_DIR:?Set MM_SQLITE_SOURCE_DIR to the verified 3.51.3 snapshot}")"
    [[ "$(cat "$SOURCE/effective-source.txt")" = bc6e36666effe869b50ddeb9b396d11078e790d4 ]]
    (cd "$SOURCE"; sha256sum -c SHA256SUMS >/dev/null)
    printf '%s  %s\n' 9e4fc53daec07e057b957c604becc65dfdc7a205a7411cfd4c887d9403bdc043 "$SOURCE/static/x86_64-linux/sqlite3.o" | sha256sum -c -
    grep -Fq "EXPECTED_SQLITE3_VERSION = '3.51.3';" "$SOURCE/src/db/mormot.db.raw.sqlite3.static.pas"
    echo "Static manifest SHA256: $(sha256sum "$SOURCE/SHA256SUMS" | cut -d ' ' -f1)"
    ;;
  *) echo "Invalid MM_SQLITE_MODE: $MODE"; exit 2 ;;
esac
[[ -f "$SOURCE/src/db/mormot.db.raw.sqlite3.pas" ]]
echo "FPC=$("$FPC" -iV) mORMot2=$PIN SQLite mode=$MODE"
echo "Compiler SHA256: $(sha256sum "$FPC" | cut -d ' ' -f1)"
echo "Source root: $SOURCE"
build() {
  local name=$1 target=$2 out="$ROOT/build/bin/$1" dir
  shift 2
  mkdir -p "$out/units"
  local cmd=("$FPC" -MDelphi -O2 -g -gl -Tlinux -Px86_64 -Se10 -B)
  cmd+=("${FLAGS[@]}" "$@" "-Fu$ROOT/src" "-Fu$ROOT/tests/native" "-Fu$ROOT/examples/common")
  for dir in "$SOURCE/src" "$SOURCE/src/core" "$SOURCE/src/net"; do cmd+=("-Fi$dir"); done
  for dir in app core crypt db lib net orm rest soa script misc tools/mget tools/ecc; do
    cmd+=("-Fu$SOURCE/src/$dir")
  done
  if [[ -d "$SOURCE/static/x86_64-linux" ]]; then cmd+=("-Fl$SOURCE/static/x86_64-linux"); fi
  cmd+=("-FU$out/units" "-FE$out" "-o$out/$name" "$ROOT/$target")
  "${cmd[@]}"
  sha256sum "$out/$name"
}
case "${1:-all}" in
  all)
    build migration-tests tests/native/migration-tests.lpr -gh -dMM_NATIVE_TESTS
    build migration-bench tests/stress/migration-bench.lpr -dMM_NATIVE_TESTS
    build migration-demo examples/basic/migration-demo.lpr
    build migration-multi examples/multiple-databases/migration-multi.lpr
    ;;
  tests) build migration-tests tests/native/migration-tests.lpr -gh -dMM_NATIVE_TESTS ;;
  bench) build migration-bench tests/stress/migration-bench.lpr -dMM_NATIVE_TESTS ;;
  oracle) build migration-oracle-native tests/integration/migration-oracle-native.lpr -gh "-Fu$ROOT/tests/integration" ;;
  stress) build migration-stress-native tests/stress/migration-stress-native.lpr -gh "-Fu$ROOT/tests/stress" ;;
  preflight) build migration-preflight tests/native/migration-preflight.lpr -gh ;;
  native-all)
    build migration-tests tests/native/migration-tests.lpr -gh -dMM_NATIVE_TESTS
    build migration-bench tests/stress/migration-bench.lpr -dMM_NATIVE_TESTS
    build migration-demo examples/basic/migration-demo.lpr
    build migration-multi examples/multiple-databases/migration-multi.lpr
    build migration-oracle-native tests/integration/migration-oracle-native.lpr -gh "-Fu$ROOT/tests/integration"
    build migration-stress-native tests/stress/migration-stress-native.lpr -gh "-Fu$ROOT/tests/stress"
    build migration-preflight tests/native/migration-preflight.lpr -gh
    ;;
  examples)
    build migration-demo examples/basic/migration-demo.lpr
    build migration-multi examples/multiple-databases/migration-multi.lpr
    ;;
  *) echo "Usage: build.sh [all|tests|bench|examples|oracle|stress|preflight|native-all]"; exit 2 ;;
esac
