#!/usr/bin/env bash
set -Eeuo pipefail
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
mkdir -p build/evidence build/work
STAGE="$(mktemp -d "$ROOT/build/evidence/.consumer.XXXXXX")"
ARCHIVE="$ROOT/build/evidence/MM-03-consumer.tar.xz"
finish() {
    local rc=$?
    trap - EXIT
    printf 'EXIT_CODE=%s\n' "$rc" >> "$STAGE/gate.log"
    tar -cJf "$ARCHIVE.new" -C "$STAGE" . && mv -f "$ARCHIVE.new" "$ARCHIVE"
    printf 'REPORT: %s\n' "$ARCHIVE"
    exit "$rc"
}
trap finish EXIT
(
    date -Is
    git rev-parse HEAD
    git submodule status
    bash -n scripts/build.sh scripts/gate.sh
    bash scripts/build.sh
    nm build/bin/inventory > "$STAGE/consumer-symbols.log"
    if grep -Ei 'SETMIGRATIONTESTPROBE|SETMIGRATIONCOMMITTESTFAILURE|NOTIFYMIGRATIONTESTPOINT' "$STAGE/consumer-symbols.log"; then
        echo "Test hooks found in consumer" >&2; exit 1
    fi
    python3 -u scripts/check.py build/bin/inventory "$STAGE" build/work
) 2>&1 | tee "$STAGE/gate.log"
