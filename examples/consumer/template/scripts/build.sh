#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
MORMOT="$(realpath -e "${MORMOT_DIR:?Set MORMOT_DIR to a qualified upstream checkout}")"
FPC="$(command -v "${FPC_BIN:-fpc}")"
MORMOT_PIN="${MM_CONSUMER_MORMOT_SHA:-18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff}"
DEP="$ROOT/dependencies/mormot2-migration-manager"
PIN="$(cat migration-manager.pin)"
OUT="$ROOT/build/bin"
[[ "$(uname -s)" = Linux && "$(uname -m)" = x86_64 ]]
[[ "$("$FPC" -iV)" = 3.2.5 ]]
[[ "$(git -C "$MORMOT" rev-parse HEAD)" = "$MORMOT_PIN" ]]
[[ -z "$(git -C "$MORMOT" status --porcelain --untracked-files=no)" ]]
[[ "$(git -C "$DEP" rev-parse HEAD)" = "$PIN" ]]
[[ -z "$(git -C "$DEP" status --porcelain)" ]]
[[ "$(git ls-files --stage dependencies/mormot2-migration-manager | awk '{print $1" "$2}')" = "160000 $PIN" ]]
mkdir -p "$OUT/units"
echo "FPC=$("$FPC" -iV) MORMOT=$MORMOT_PIN MIGRATION_MANAGER=$PIN"
sha256sum "$FPC"
CMD=("$FPC" -MDelphi -O2 -g -gl -gh -B -Tlinux -Px86_64 -Se10 -dNOSQLITE3STATIC
    "-Fu$ROOT/src" "-Fu$DEP/src" "-FU$OUT/units" "-FE$OUT" "-o$OUT/inventory")
for DIR in src src/core src/net; do CMD+=("-Fi$MORMOT/$DIR"); done
for DIR in app core crypt db lib net orm rest soa script misc tools/mget tools/ecc; do
    CMD+=("-Fu$MORMOT/src/$DIR")
done
CMD+=("-Fl$MORMOT/static/x86_64-linux" "$ROOT/src/inventory.lpr")
"${CMD[@]}"
sha256sum "$OUT/inventory"
