#!/usr/bin/env bash
# MM-06: Complete zero-Python native qualification gate (smoke or full).
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
[[ $# == 1 ]] || { echo "Usage: $0 <mORMot2 checkout>" >&2; exit 2; }
PROFILE="${MM_PROFILE:-smoke}"
case "$PROFILE" in smoke|full) ;; *) echo "MM_PROFILE must be smoke or full" >&2; exit 2 ;; esac
export MM_MIGRATION_C_PROFILE="$PROFILE"
export MM_MORMOT_DIR="$(realpath -e "$1")"
export MM_MORMOT_SHA="${MM_MORMOT_SHA:-9f0c138b68c6442b9071a0a0fb7922990f5e6aa7}"
export MM_SQLITE_MODE="${MM_SQLITE_MODE:-dynamic}"
export TERM=xterm-256color SHELL=/bin/bash
unset NO_COLOR HEAPTRC MM_ORACLE_PYTHON MM_ORACLE_PYTHON_SCRIPT MM_ORACLE_EVIDENCE MM_STRESS_EVIDENCE
[[ "$(git -C "$MM_MORMOT_DIR" rev-parse HEAD)" == "$MM_MORMOT_SHA" ]]
[[ -z "$(git -C "$MM_MORMOT_DIR" status --porcelain --untracked-files=no)" ]]
E="$ROOT/build/evidence"
mkdir -p "$E"
exec 9>"$E/.migration-gate.lock"
flock -n 9 || { echo 'Gate already running' >&2; exit 1; }
OUT="$(mktemp -d "$E/MM06-$PROFILE-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXXXX")"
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
trap 'printf "\033[1;31mERROR line=%s: %s\033[0m\n" "$LINENO" "$BASH_COMMAND" >&2' ERR
heading() { printf '\033[1;36m%s\033[0m\n' "$*"; }
heap_zero() { [[ "$(grep -Ec '^[[:space:]]*0 unfreed memory blocks[[:space:]]*:[[:space:]]*0[[:space:]]*$' "$1")" == 1 ]]; }
run_tty() {
  local label="$1" timeout_s="$2" cmd start end
  shift 2
  heading "===== $label ====="
  printf -v cmd '%q ' timeout --kill-after=5 "$timeout_s" "$@"
  start=$(date +%s%N)
  script --quiet --return --flush --command "exec $cmd" /dev/null </dev/null | tee "$OUT/$label.ansi.log"
  end=$(date +%s%N)
  sed -E $'s/\033\\[[0-9;]*m//g;s/\r+$//' "$OUT/$label.ansi.log" > "$OUT/$label.log"
  printf '%s\t%s\n' "$label" "$(((end-start)/1000000))" >> "$OUT/times.tsv"
}
printf 'phase\twall_ms\n' > "$OUT/times.tsv"
{
  printf 'migration_sha=%s\nmormot_sha=%s\nprofile=%s\n' "$(git rev-parse HEAD)" "$MM_MORMOT_SHA" "$PROFILE"
  git status --short --branch
  uname -a
} > "$OUT/metadata.txt"

run_tty build-all 300 bash scripts/build.sh native-all

TEST="$ROOT/build/bin/migration-tests/migration-tests"
BENCH="$ROOT/build/bin/migration-bench/migration-bench"
DEMO="$ROOT/build/bin/migration-demo/migration-demo"
MULTI="$ROOT/build/bin/migration-multi/migration-multi"
ORACLE="$ROOT/build/bin/migration-oracle-native/migration-oracle-native"
STRESS="$ROOT/build/bin/migration-stress-native/migration-stress-native"
PREFLIGHT="$ROOT/build/bin/migration-preflight/migration-preflight"

sha256sum "$TEST" "$BENCH" "$DEMO" "$MULTI" "$ORACLE" "$STRESS" "$PREFLIGHT" > "$OUT/binaries.sha256"

# Native preflight self-test and static source checks (zero Python)
HEAPTRC="log=$OUT/preflight-selftest.heap.log" run_tty preflight-selftest 60 "$PREFLIGHT" --self-test
heap_zero "$OUT/preflight-selftest.heap.log"
grep -Fxq 'PREFLIGHT_SELFTEST assertions=13 failed=0 cases_failed=0' "$OUT/preflight-selftest.log"

HEAPTRC="log=$OUT/preflight-source.heap.log" run_tty preflight-source 60 "$PREFLIGHT" --source "$ROOT"
heap_zero "$OUT/preflight-source.heap.log"
grep -Fxq '===== SOURCE PREFLIGHT PASS =====' "$OUT/preflight-source.log"

# SQLite version and source ID verification across all native binaries (zero Python)
export MM_EXPECT_SQLITE_VERSION="$(HEAPTRC="log=$OUT/version.heap.log" "$TEST" --sqlite-version)"
export MM_EXPECT_SQLITE_SOURCE_ID="$(HEAPTRC="log=$OUT/source.heap.log" "$TEST" --sqlite-source-id)"
[[ -n "$MM_EXPECT_SQLITE_VERSION" && -n "$MM_EXPECT_SQLITE_SOURCE_ID" ]]
HEAPTRC="log=$OUT/check-sqlite.heap.log" "$PREFLIGHT" --check-sqlite "$MM_EXPECT_SQLITE_VERSION" "${MM_REQUIRED_SQLITE_VERSION:-}"
[[ "$("$BENCH" --sqlite-version)" == "$MM_EXPECT_SQLITE_VERSION" ]]
HEAPTRC="log=$OUT/oracle-runtime.heap.log" "$ORACLE" --runtime > "$OUT/oracle-runtime.json"
HEAPTRC="log=$OUT/stress-runtime.heap.log" "$STRESS" --runtime > "$OUT/stress-runtime.json"
HEAPTRC="log=$OUT/check-oracle-rt.heap.log" "$PREFLIGHT" --check-runtime "$OUT/oracle-runtime.json" "$MM_EXPECT_SQLITE_VERSION" "$MM_EXPECT_SQLITE_SOURCE_ID"
HEAPTRC="log=$OUT/check-stress-rt.heap.log" "$PREFLIGHT" --check-runtime "$OUT/stress-runtime.json" "$MM_EXPECT_SQLITE_VERSION" "$MM_EXPECT_SQLITE_SOURCE_ID"
for name in version source check-sqlite oracle-runtime stress-runtime check-oracle-rt check-stress-rt; do
  heap_zero "$OUT/$name.heap.log"
done

# Native unit & contract tests (HeapTrc)
mkdir "$OUT/native-work"
(cd "$OUT/native-work"; HEAPTRC="log=$OUT/native-suite.heap.log" run_tty native-suite 120 "$TEST")
HEAPTRC="log=$OUT/preflight-log.heap.log" "$PREFLIGHT" --native-log "$OUT/native-suite.log"
heap_zero "$OUT/native-suite.heap.log"
heap_zero "$OUT/preflight-log.heap.log"

# Release symbol audit
heading "===== release-symbol-audit ====="
nm "$TEST" > "$OUT/native-symbols.log"
grep -iq 'SETMIGRATIONTESTPROBE' "$OUT/native-symbols.log"
for exe in "$DEMO" "$MULTI"; do
  nm "$exe" > "$OUT/$(basename "$exe").symbols.log"
  grep -iq 'TSQLITEMIGRATIONMANAGER' "$OUT/$(basename "$exe").symbols.log"
  if grep -Eiq 'SETMIGRATIONTESTPROBE|SETMIGRATIONCOMMITTESTFAILURE|NOTIFYMIGRATIONTESTPOINT|FAILMIGRATIONCOMMIT|FFAILCOMMIT|FTESTPROBE' "$OUT/$(basename "$exe").symbols.log"; then
    printf '\033[1;31mTest hooks found in ordinary build: %s\033[0m\n' "$exe" >&2
    exit 1
  fi
done

# Examples
mkdir -p "$OUT/example-work/basic" "$OUT/example-work/multi"
(cd "$OUT/example-work/basic"; run_tty example-basic 60 "$DEMO")
(cd "$OUT/example-work/multi"; run_tty example-multi 60 "$MULTI")
for f in "$OUT/example-basic.log" "$OUT/example-multi.log"; do
  grep -Fxq "SQLITE_VERSION=$MM_EXPECT_SQLITE_VERSION" "$f"
  grep -Fxq "SQLITE_SOURCE_ID=$MM_EXPECT_SQLITE_SOURCE_ID" "$f"
done
grep -Fxq 'DEMO_PASS=basic' "$OUT/example-basic.log"
grep -Fxq 'DEMO_PASS=multiple-databases' "$OUT/example-multi.log"

# Physical DB transactional oracle + 16 SIGKILL crash recovery cases
export MM_ORACLE_BINARY="$TEST"
export MM_ORACLE_EVIDENCE="$OUT/oracle"
mkdir "$MM_ORACLE_EVIDENCE"
HEAPTRC="log=$OUT/oracle-all.heap.log" run_tty oracle-all 300 "$ORACLE" --all
heap_zero "$OUT/oracle-all.heap.log"
grep -Eq '^NATIVE_RESULT assertions=[0-9]+ failed=0 cases_failed=0$' "$OUT/oracle-all.log"
for journal in delete wal; do
  grep -Fxq "MM_NATIVE_ORACLE_CASE journal=$journal snapshots=5 result=PASS" "$OUT/oracle-all.log"
  for phase in before-ddl after-ddl after-dml after-validation after-ledger after-version before-commit after-commit; do
    grep -Fxq "MM_NATIVE_CRASH_CASE journal=$journal phase=$phase result=PASS" "$OUT/oracle-all.log"
  done
done

# Optional bidirectional cross-engine compatibility
COMPAT_STATUS="NOT_RUN"
if [[ -n "${MM_REFERENCE_BIN:-}" ]]; then
  export MM_ORACLE_EVIDENCE="$OUT/compatibility"
  mkdir "$MM_ORACLE_EVIDENCE"
  HEAPTRC="log=$OUT/compatibility.heap.log" run_tty compatibility 300 "$ORACLE" --compatibility
  heap_zero "$OUT/compatibility.heap.log"
  grep -Eq '^NATIVE_RESULT assertions=[0-9]+ failed=0 cases_failed=0$' "$OUT/compatibility.log"
  for journal in delete wal; do
    for dir in reference-to-candidate candidate-to-reference; do
      grep -Fxq "MM_NATIVE_COMPAT_CASE journal=$journal direction=$dir result=PASS" "$OUT/compatibility.log"
    done
  done
  COMPAT_STATUS="PASS"
else
  heading "===== compatibility NOT_RUN (MM_REFERENCE_BIN unset) ====="
fi

# Native stress, spill-crash, and multiprocess concurrency suite
export MM_STRESS_BINARY="$BENCH"
export MM_STRESS_EVIDENCE="$OUT/stress"
mkdir "$MM_STRESS_EVIDENCE"
STRESS_TIMEOUT=600
[[ "$PROFILE" != full ]] || STRESS_TIMEOUT=3600
HEAPTRC="log=$OUT/stress-all.heap.log" run_tty stress-all "$STRESS_TIMEOUT" "$STRESS" --all
heap_zero "$OUT/stress-all.heap.log"
grep -Eq '^STRESS_RESULT assertions=[0-9]+ failed=0 cases_failed=0$' "$OUT/stress-all.log"
[[ -f "$OUT/stress/provenance.json" && -f "$OUT/stress/benchmark-results.json" && -f "$OUT/stress/benchmark-summary.json" && -f "$OUT/stress/spill-summary.json" && -f "$OUT/stress/race-summary.json" && -f "$OUT/stress/runtime-verification.json" ]]

sha256sum -c "$OUT/binaries.sha256"
rm -rf -- "$OUT/native-work" "$OUT/example-work"
printf 'MM06_RESULT profile=%s python_used=0 native_suite=PASS oracle_all=PASS compat=%s stress=PASS\n' "$PROFILE" "$COMPAT_STATUS" | tee "$OUT/summary.txt"
printf 'PASS\n' > "$OUT/status.txt"
