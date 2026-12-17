#!/usr/bin/env bash
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
[[ $# == 1 ]] || { echo "Usage: $0 <reporting checkout>" >&2; exit 2; }
export MM_MORMOT_DIR="$(realpath -e "$1")"
export MM_MORMOT_SHA=fb7f175d1e6ad398e6a66dda417a6ceef5a192c9
export MM_SQLITE_MODE=dynamic TERM=xterm-256color SHELL=/bin/bash
unset NO_COLOR HEAPTRC
[[ "$(git -C "$MM_MORMOT_DIR" rev-parse HEAD)" == "$MM_MORMOT_SHA" ]]
[[ -z "$(git status --porcelain)" ]]
[[ -z "$(git -C "$MM_MORMOT_DIR" status --porcelain)" ]]
E="$ROOT/build/evidence"
mkdir -p "$E"
exec 9>"$E/.migration-gate.lock"
flock -n 9 || { echo 'Gate already running' >&2; exit 1; }
OUT="$(mktemp -d "$E/MM05-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXXXX")"
printf 'INCOMPLETE\n' > "$OUT/status.txt"
finish() {
  local rc=$? label=analysis archive
  trap - EXIT
  if (( rc != 0 )); then label=failure; printf 'FAIL exit=%s\n' "$rc" > "$OUT/status.txt"; fi
  archive="$OUT-$label.tar.xz"
  if tar --exclude='lab-migration-01-*' -C "$OUT" -cJf "$archive" . && xz -t "$archive" && (cd "$E"; sha256sum "$(basename "$archive")" > "$(basename "$archive").sha256"); then
    printf 'ARCHIVE=%s\nCHECKSUM=%s.sha256\n' "$archive" "$archive"
  else
    echo 'Archive failed; raw evidence retained' >&2
    rc=1
  fi
  exit "$rc"
}
trap finish EXIT
trap 'printf "ERROR line=%s: %s\n" "$LINENO" "$BASH_COMMAND" >&2' ERR
heading() { printf '\033[1;36m%s\033[0m\n' "$*"; }
heap_zero() { grep -Eq '^[[:space:]]*0 unfreed memory blocks[[:space:]]*:[[:space:]]*0[[:space:]]*$' "$1"; }
run_tty() {
  local label="$1" cmd start end
  shift
  heading "===== $label ====="
  printf -v cmd '%q ' timeout --kill-after=5 180 "$@"
  start=$(date +%s%N)
  script --quiet --return --flush --command "exec $cmd" /dev/null </dev/null | tee "$OUT/$label.ansi.log"
  end=$(date +%s%N)
  sed -E $'s/\033\\[[0-9;]*m//g;s/\r+$//' "$OUT/$label.ansi.log" > "$OUT/$label.log"
  printf '%s\t%s\n' "$label" "$(((end-start)/1000000))" >> "$OUT/times.tsv"
}
printf 'phase\twall_ms\n' > "$OUT/times.tsv"
{ git rev-parse HEAD; git -C "$MM_MORMOT_DIR" rev-parse HEAD; uname -a; } > "$OUT/metadata.txt"
run_tty build-tests bash scripts/build.sh tests
run_tty build-oracle bash scripts/build.sh oracle
TEST="$ROOT/build/bin/migration-tests/migration-tests"
ORACLE="$ROOT/build/bin/migration-oracle-native/migration-oracle-native"
sha256sum "$TEST" "$ORACLE" > "$OUT/binaries.sha256"
export MM_EXPECT_SQLITE_VERSION="$(HEAPTRC="log=$OUT/version.heap.log" "$TEST" --sqlite-version)"
export MM_EXPECT_SQLITE_SOURCE_ID="$(HEAPTRC="log=$OUT/source.heap.log" "$TEST" --sqlite-source-id)"
HEAPTRC="log=$OUT/runtime.heap.log" "$ORACLE" --runtime > "$OUT/oracle-runtime.json"
python3 - "$OUT/oracle-runtime.json" "$MM_EXPECT_SQLITE_VERSION" "$MM_EXPECT_SQLITE_SOURCE_ID" <<'PY'
import json,sys
r=json.load(open(sys.argv[1]))
assert r['sqlite']==sys.argv[2] and r['sqlite_source_id']==sys.argv[3], r
print('SQLite runtime:',r)
PY
for name in version source runtime; do heap_zero "$OUT/$name.heap.log"; done
mkdir "$OUT/native-work"
(cd "$OUT/native-work"; HEAPTRC="log=$OUT/native-suite.heap.log" run_tty native-suite "$TEST")
python3 scripts/preflight.py --native-log "$OUT/native-suite.log"
heap_zero "$OUT/native-suite.heap.log"
export MM_ORACLE_BINARY="$TEST"
export MM_ORACLE_PYTHON_SCRIPT="$ROOT/tests/integration/migration-oracle.py"
for profile in parity native; do
  export MM_ORACLE_EVIDENCE="$OUT/$profile"
  mkdir "$MM_ORACLE_EVIDENCE"
  export MM_ORACLE_PYTHON=''
  if [[ "$profile" == parity ]]; then export MM_ORACLE_PYTHON="$(command -v python3)"; fi
  HEAPTRC="log=$OUT/$profile.heap.log" run_tty "$profile" "$ORACLE"
  heap_zero "$OUT/$profile.heap.log"
  expected=358
  [[ "$profile" != parity ]] || expected=418
  grep -Fxq "NATIVE_RESULT assertions=$expected failed=0 cases_failed=0" "$OUT/$profile.log"
  for journal in delete wal; do grep -Fxq "MM_NATIVE_ORACLE_CASE journal=$journal snapshots=5 result=PASS" "$OUT/$profile.log"; done
done
mkdir "$OUT/python"
run_tty python python3 "$MM_ORACLE_PYTHON_SCRIPT" --normal-only "$TEST" "$OUT/python"
grep -Fxq '===== LAB-MIGRATION-01A ORACLE PASS (2 profiles) =====' "$OUT/python.log"
sha256sum -c "$OUT/binaries.sha256"
printf 'MM05_RESULT native_suite=PASS parity=PASS native=PASS python=PASS\n' | tee "$OUT/summary.txt"
printf 'PASS\n' > "$OUT/status.txt"
