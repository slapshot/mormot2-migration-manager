#!/usr/bin/env bash
# Standalone qualification. Every run publishes a private evidence archive.
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
PROFILE="${MM_PROFILE:-smoke}"
case "$PROFILE" in smoke|full) ;; *) echo "MM_PROFILE must be smoke or full"; exit 2;; esac
export MM_MIGRATION_C_PROFILE="$PROFILE"
mkdir -p build/evidence
exec 9>build/evidence/.migration-gate.lock
flock -n 9 || { echo "Qualification already running"; exit 1; }
STAGE="$(mktemp -d "$ROOT/build/evidence/.migration-$PROFILE.XXXXXX")"
ARCHIVE="$ROOT/build/evidence/MM-$PROFILE.tar.xz"
# Preserve previous evidence on failure to publish; archive replacement is atomic.
publish() {
  local rc=$1 temp
  trap - EXIT
  if (( rc != 0 )); then printf '\n===== MM GATE FAIL (exit=%s) =====\n' "$rc" >> "$STAGE/gate.log"; fi
  rm -rf -- "$STAGE/native-work" "$STAGE/example-work"
  find "$STAGE" -type d -name 'lab-migration-01-*' -prune -exec rm -rf -- {} +
  if find "$STAGE" -type f ! -name '*.log' ! -name '*.json' -print -quit | grep -q .; then
    echo "Unexpected evidence file: staging retained, no archive" >&2; exit 1
  fi
  # Only private diagnostic evidence is exported; publication requires separate review.
  temp="$(mktemp "$ROOT/build/evidence/.archive.XXXXXX")"
  if tar -cJf "$temp" -C "$STAGE" . && mv -f -- "$temp" "$ARCHIVE"; then
    echo "===== EVIDENCE: build/evidence/MM-$PROFILE.tar.xz ====="
    rm -rf -- "$STAGE"
  else
    rm -f -- "$temp"; echo "Publication failed; staging retained" >&2; rc=1
  fi
  exit "$rc"
}
trap 'publish "$?"' EXIT
run() {
  date -Is
  uname -srmo
  git rev-parse HEAD
  git status --short --branch
  echo "===== STATIC PREFLIGHT ====="
  python3 scripts/preflight.py
  echo "===== BUILD $PROFILE ====="
  bash scripts/build.sh all
  TEST="$ROOT/build/bin/migration-tests/migration-tests"
  BENCH="$ROOT/build/bin/migration-bench/migration-bench"
  DEMO="$ROOT/build/bin/migration-demo/migration-demo"
  MULTI="$ROOT/build/bin/migration-multi/migration-multi"
  MM_EXPECT_SQLITE_VERSION="$(HEAPTRC="log=$STAGE/version.heap.log" "$TEST" --sqlite-version)"
  MM_EXPECT_SQLITE_SOURCE_ID="$(HEAPTRC="log=$STAGE/source.heap.log" "$TEST" --sqlite-source-id)"
  export MM_EXPECT_SQLITE_VERSION MM_EXPECT_SQLITE_SOURCE_ID
  [[ -n "$MM_EXPECT_SQLITE_SOURCE_ID" ]]
  python3 - "$MM_EXPECT_SQLITE_VERSION" "${MM_REQUIRED_SQLITE_VERSION:-}" <<'PY'
import re,sys
v,required=sys.argv[1:]
if not re.fullmatch(r"3\.\d+\.\d+",v) or tuple(map(int,v.split("."))) < (3,51,3):
    raise SystemExit("Require SQLite >=3.51.3 for this WAL/multiprocess campaign; got "+v)
if required and v!=required:
    raise SystemExit("Required SQLite "+required+", got "+v)
PY
  [[ "$("$BENCH" --sqlite-version)" = "$MM_EXPECT_SQLITE_VERSION" ]]
  if [[ "${MM_SQLITE_MODE:-dynamic}" = static ]]; then
    [[ "$MM_EXPECT_SQLITE_VERSION" = 3.51.3 ]]
    [[ "$MM_EXPECT_SQLITE_SOURCE_ID" = '2026-03-13 10:38:09 737ae4a34738ffa0c3ff7f9bb18df914dd1cad163f28fd6b6e114a344fe6d618' ]]
  fi
  echo "Native SQLite: $MM_EXPECT_SQLITE_VERSION / $MM_EXPECT_SQLITE_SOURCE_ID"
  echo "===== NATIVE TESTS (HeapTrc) ====="
  mkdir "$STAGE/native-work"
  (cd "$STAGE/native-work"; HEAPTRC="log=$STAGE/native-suite.heap.log" "$TEST") | tee "$STAGE/native-suite.log"
  python3 scripts/preflight.py --native-log "$STAGE/native-suite.log"
  grep -E '^[[:space:]]*0 unfreed memory blocks' "$STAGE/native-suite.heap.log"
  echo "===== RELEASE SYMBOL AUDIT ====="
  nm "$TEST" > "$STAGE/native-symbols.log"
  grep -i 'SETMIGRATIONTESTPROBE' "$STAGE/native-symbols.log"
  for exe in "$DEMO" "$MULTI"; do
    nm "$exe" > "$STAGE/$(basename "$exe").symbols.log"
    grep -i 'TSQLITEMIGRATIONMANAGER' "$STAGE/$(basename "$exe").symbols.log" >/dev/null
    if grep -Ei 'SETMIGRATIONTESTPROBE|SETMIGRATIONCOMMITTESTFAILURE|NOTIFYMIGRATIONTESTPOINT|FAILMIGRATIONCOMMIT|FFAILCOMMIT|FTESTPROBE' "$STAGE/$(basename "$exe").symbols.log"; then
      echo "Test hooks in ordinary build"; return 1
    fi
  done
  echo "===== EXAMPLES ====="
  mkdir -p "$STAGE/example-work/basic" "$STAGE/example-work/multi"
  (cd "$STAGE/example-work/basic"; "$DEMO") | tee "$STAGE/example-basic.log"
  (cd "$STAGE/example-work/multi"; "$MULTI") | tee "$STAGE/example-multi.log"
  for f in "$STAGE/example-basic.log" "$STAGE/example-multi.log"; do
    grep -Fx "SQLITE_VERSION=$MM_EXPECT_SQLITE_VERSION" "$f"
    grep -Fx "SQLITE_SOURCE_ID=$MM_EXPECT_SQLITE_SOURCE_ID" "$f"
  done
  grep -Fx 'DEMO_PASS=basic' "$STAGE/example-basic.log"
  grep -Fx 'DEMO_PASS=multiple-databases' "$STAGE/example-multi.log"
  echo "===== PHYSICAL DATABASE AND CRASH ORACLE ====="
  python3 tests/integration/migration-oracle.py "$TEST" "$STAGE"
  if [[ -n "${MM_REFERENCE_BIN:-}" ]]; then
    echo "===== BIDIRECTIONAL REFERENCE COMPATIBILITY ====="
    python3 tests/integration/migration-oracle.py --compatibility "$TEST" "$MM_REFERENCE_BIN" "$STAGE"
  else
    echo "===== REFERENCE COMPATIBILITY NOT RUN (MM_REFERENCE_BIN unset) ====="
  fi
  echo "===== STRESS $PROFILE ====="
  python3 tests/stress/migration-stress.py "$BENCH" "$STAGE"
  echo "===== MM GATE $PROFILE PASS ====="
}
run 2>&1 | tee "$STAGE/gate.log"
