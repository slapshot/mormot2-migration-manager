#!/usr/bin/env bash
# MM-06P: Zero-Python parallel qualification across 4 independent native suites (1/2/4 jobs).
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
[[ $# == 1 ]] || { echo "Usage: $0 <mORMot2 checkout>" >&2; exit 2; }
export MM_MORMOT_DIR="$(realpath -e "$1")"
export MM_MORMOT_SHA="${MM_MORMOT_SHA:-9f0c138b68c6442b9071a0a0fb7922990f5e6aa7}"
export MM_SQLITE_MODE="${MM_SQLITE_MODE:-dynamic}"
export TERM=xterm-256color SHELL=/bin/bash
unset NO_COLOR HEAPTRC MM_ORACLE_PYTHON MM_ORACLE_PYTHON_SCRIPT MM_ORACLE_EVIDENCE
[[ "$(git -C "$MM_MORMOT_DIR" rev-parse HEAD)" == "$MM_MORMOT_SHA" ]]
[[ -z "$(git -C "$MM_MORMOT_DIR" status --porcelain --untracked-files=no)" ]]
E="$ROOT/build/evidence"
mkdir -p "$E"
exec 9>"$E/.migration-gate.lock"
flock -n 9 || { echo 'Gate already running' >&2; exit 1; }
OUT="$(mktemp -d "$E/MM06P-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXXXX")"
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

{ printf 'migration_sha=%s\nmormot_sha=%s\n' "$(git rev-parse HEAD)" "$MM_MORMOT_SHA"; uname -a; lscpu; } > "$OUT/metadata.txt"
printf 'phase\twall_ms\n' > "$OUT/builds.tsv"
for target in tests oracle preflight; do
  heading "===== BUILD $target ====="
  start=$(date +%s%N)
  bash scripts/build.sh "$target" 2>&1 | tee "$OUT/build-$target.log"
  end=$(date +%s%N)
  printf '%s\t%s\n' "$target" "$(((end-start)/1000000))" >> "$OUT/builds.tsv"
done

TEST="$ROOT/build/bin/migration-tests/migration-tests"
ORACLE="$ROOT/build/bin/migration-oracle-native/migration-oracle-native"
PREFLIGHT="$ROOT/build/bin/migration-preflight/migration-preflight"
sha256sum "$TEST" "$ORACLE" "$PREFLIGHT" > "$OUT/binaries.sha256"

export MM_EXPECT_SQLITE_VERSION="$(HEAPTRC="log=$OUT/version.heap.log" "$TEST" --sqlite-version)"
export MM_EXPECT_SQLITE_SOURCE_ID="$(HEAPTRC="log=$OUT/source.heap.log" "$TEST" --sqlite-source-id)"
HEAPTRC="log=$OUT/runtime.heap.log" "$ORACLE" --runtime > "$OUT/oracle-runtime.json"
HEAPTRC="log=$OUT/check-rt.heap.log" "$PREFLIGHT" --check-runtime "$OUT/oracle-runtime.json" "$MM_EXPECT_SQLITE_VERSION" "$MM_EXPECT_SQLITE_SOURCE_ID"
for name in version source runtime check-rt; do heap_zero "$OUT/$name.heap.log"; done

export MM_ORACLE_BINARY="$TEST"

run_case() (
  set -Eeuo pipefail
  trap - EXIT
  local batch=$1 kind=$2 dir cmd start end rc=0 heaps file
  dir="$batch/$kind"
  mkdir "$dir"
  cd "$dir"
  trap 'printf "\033[1;31mCASE FAIL %s (line %s)\033[0m\n" "$kind" "$LINENO" >&2' ERR
  unset HEAPTRC
  case "$kind" in
    native-suite)
      export HEAPTRC="log=$dir/suite.heap.log"
      set -- "$TEST" ;;
    oracle-normal)
      export HEAPTRC="log=$dir/suite.heap.log" MM_ORACLE_EVIDENCE="$dir/evidence"
      mkdir "$MM_ORACLE_EVIDENCE"
      set -- "$ORACLE" --normal ;;
    crash-delete)
      export HEAPTRC="log=$dir/suite.heap.log" MM_ORACLE_EVIDENCE="$dir/evidence"
      mkdir "$MM_ORACLE_EVIDENCE"
      set -- "$ORACLE" --crash-delete ;;
    crash-wal)
      export HEAPTRC="log=$dir/suite.heap.log" MM_ORACLE_EVIDENCE="$dir/evidence"
      mkdir "$MM_ORACLE_EVIDENCE"
      set -- "$ORACLE" --crash-wal ;;
    *) exit 2 ;;
  esac
  printf -v cmd '%q ' timeout --kill-after=5 180 "$@"
  start=$(date +%s%N)
  script --quiet --return --flush --command "exec $cmd" /dev/null </dev/null > "$dir/run.ansi.log" 2>&1 || rc=$?
  end=$(date +%s%N)
  printf '%s\n' "$rc" > "$dir/exit-code.txt"
  sed -E $'s/\033\\[[0-9;]*m//g;s/\r+$//' "$dir/run.ansi.log" > "$dir/run.log"
  [[ "$rc" == 0 ]]
  case "$kind" in
    native-suite)
      HEAPTRC="log=$dir/preflight.heap.log" "$PREFLIGHT" --native-log "$dir/run.log"
      heap_zero "$dir/preflight.heap.log" ;;
    oracle-normal)
      grep -Fxq 'NATIVE_RESULT assertions=358 failed=0 cases_failed=0' "$dir/run.log"
      for journal in delete wal; do grep -Fxq "MM_NATIVE_ORACLE_CASE journal=$journal snapshots=5 result=PASS" "$dir/run.log"; done ;;
    crash-delete|crash-wal)
      local j="${kind#crash-}"
      grep -Eq '^NATIVE_RESULT assertions=[0-9]+ failed=0 cases_failed=0$' "$dir/run.log"
      for phase in before-ddl after-ddl after-dml after-validation after-ledger after-version before-commit after-commit; do
        grep -Fxq "MM_NATIVE_CRASH_CASE journal=$j phase=$phase result=PASS" "$dir/run.log"
      done ;;
  esac
  # Check HeapTrc zero on all normal-exit logs (exclude crash.heap.log from SIGKILLed children)
  mapfile -d '' -t heaps < <(find "$dir" -type f -name '*.heap.log' ! -name 'crash.heap.log' -print0)
  (( "${#heaps[@]}" >= 1 ))
  for file in "${heaps[@]}"; do heap_zero "$file"; done
  sha256sum -c "$OUT/binaries.sha256"
  printf '%s\n' "$(((end-start)/1000000))" > "$dir/wall-ms.txt"
  printf 'PASS\n' > "$dir/status.txt"
)

run_batch() {
  local round=$1 jobs=$2 batch="$OUT/r$1-j$2" start end i k failure=0
  local -a pids=() kinds=(native-suite oracle-normal crash-delete crash-wal)
  mkdir "$batch"
  heading "===== ROUND $round / JOBS $jobs ====="
  start=$(date +%s%N)
  for ((i=0;i<4;i+=jobs)); do
    pids=()
    for ((k=i;k<i+jobs && k<4;k++)); do
      kind=${kinds[k]}
      (run_case "$batch" "$kind") > "$batch/$kind.driver.log" 2>&1 &
      pids+=("$!")
    done
    for k in "${!pids[@]}"; do
      if ! wait "${pids[k]}"; then failure=1; fi
    done
    if (( failure )); then break; fi
  done
  end=$(date +%s%N)
  for kind in "${kinds[@]}"; do
    [[ -f "$batch/$kind.driver.log" ]] || continue
    if [[ -f "$batch/$kind/run.ansi.log" ]]; then cat "$batch/$kind/run.ansi.log"; fi
    cat "$batch/$kind.driver.log"
    if [[ -f "$batch/$kind/status.txt" ]] && grep -Fxq PASS "$batch/$kind/status.txt"; then
      printf '\033[1;32mPASS %s (%s ms)\033[0m\n' "$kind" "$(cat "$batch/$kind/wall-ms.txt")"
    else
      printf '\033[1;31mFAIL %s — see %s\033[0m\n' "$kind" "$batch/$kind" >&2
      failure=1
    fi
  done
  (( failure == 0 ))
  printf '%s\t%s\t%s\n' "$round" "$jobs" "$(((end-start)/1000000))" >> "$OUT/batches.tsv"
}

printf 'round\tjobs\twall_ms\n' > "$OUT/batches.tsv"
for round in 1 2 3; do
  if (( round % 2 )); then order=(1 2 4); else order=(4 2 1); fi
  for jobs in "${order[@]}"; do run_batch "$round" "$jobs"; done
done
[[ "$(wc -l < "$OUT/batches.tsv")" == 10 ]]
[[ "$(find "$OUT" -mindepth 3 -name status.txt -type f | wc -l)" == 36 ]]
HEAP_COUNT="$(find "$OUT" -type f -name '*.heap.log' ! -name 'crash.heap.log' | wc -l)"
printf 'MM06P_RESULT batches=9 runs=36 heaptrc_gates=%s python_used=0\n' "$HEAP_COUNT" | tee "$OUT/summary.txt"
printf 'PASS\n' > "$OUT/status.txt"
