#!/usr/bin/env bash
# Generate a separate, local Git consumer. No remote repository is created.
set -Eeuo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PIN=56b696a55e5273ecd34ac5dcdd4fca1a894025b3
[[ $# -eq 1 ]] || { echo "Usage: $0 NEW_PROJECT_DIRECTORY" >&2; exit 2; }
DEST="$1"
[[ ! -e "$DEST" && ! -L "$DEST" ]] || { echo "Destination already exists: $DEST" >&2; exit 1; }
mkdir -p "$DEST"
DEST="$(realpath -e "$DEST")"
cp -a "$HERE/template/." "$DEST/"
git -C "$DEST" init -b main
git -C "$DEST" submodule add -- https://github.com/slapshot/mormot2-migration-manager.git dependencies/mormot2-migration-manager
DEP="$DEST/dependencies/mormot2-migration-manager"
git -C "$DEP" fetch origin "$PIN"
git -C "$DEP" checkout --detach "$PIN"
printf '%s\n' "$PIN" > "$DEST/migration-manager.pin"
git -C "$DEST" add -- .gitignore .gitmodules migration-manager.pin README.md README.it.md src scripts dependencies/mormot2-migration-manager
git -C "$DEST" commit -m "Initial independent Migration Manager consumer"
echo "PROJECT=$DEST"
git -C "$DEST" submodule status
echo "Next: cd \"$DEST\"; set MORMOT_DIR and FPC_BIN; bash scripts/gate.sh"
