#!/usr/bin/env bash
# MM05P: identical independent product workloads, isolated processes, 1/2/4 jobs.
set -Eeuo pipefail
umask 077
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT"
[[ $# == 1 ]] || { echo "Usage: $0 <reporting checkout>" >&2; exit 2; }
export MM_MORMOT_DIR="$(realpath -e "$1")"
export MM_MORMOT_SHA=fb7f175d1e6ad398e6a66dda417a6ceef5a192c9
export MM_SQLITE_MODE=dynamic TERM=xterm-256color SHELL=/bin/bash
unset NO_COLOR HEAPTRC MM_ORACLE_PYTHON MM_ORACLE_EVIDENCE
[[ "$(git -C "$MM_MORMOT_DIR" rev-parse HEAD)" == "$MM_MORMOT_SHA" ]]
[[ -z "$(git status --porcelain)" && -z "$(git -C "$MM_MORMOT_DIR" status --porcelain)" ]]
E="$ROOT/build/evidence"
mkdir -p "$E"
exec 9>"$E/.migration-gate.lock"
flock -n 9 || { echo 'Gate already running' >&2; exit 1; }
OUT="$(mktemp -d "$E/MM05P-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXXXX")"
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
HEALTHY_SHA=$(git rev-parse HEAD)
{ printf 'migration_sha=%s\nmormot_sha=%s\n' "$HEALTHY_SHA" "$MM_MORMOT_SHA"; uname -a; lscpu; } > "$OUT/metadata.txt"
printf 'phase\twall_ms\n' > "$OUT/builds.tsv"
for target in tests oracle; do
  heading "===== BUILD $target ====="
  start=$(date +%s%N)
  bash scripts/build.sh "$target" 2>&1 | tee "$OUT/build-$target.log"
  end=$(date +%s%N)
  printf '%s\t%s\n' "$target" "$(((end-start)/1000000))" >> "$OUT/builds.tsv"
done
TEST="$ROOT/build/bin/migration-tests/migration-tests"
ORACLE="$ROOT/build/bin/migration-oracle-native/migration-oracle-native"
sha256sum "$TEST" "$ORACLE" > "$OUT/binaries.sha256"
export MM_EXPECT_SQLITE_VERSION="$(HEAPTRC="log=$OUT/version.heap.log" "$TEST" --sqlite-version)"
export MM_EXPECT_SQLITE_SOURCE_ID="$(HEAPTRC="log=$OUT/source.heap.log" "$TEST" --sqlite-source-id)"
HEAPTRC="log=$OUT/runtime.heap.log" "$ORACLE" --runtime > "$OUT/oracle-runtime.json"
python3 - "$OUT/oracle-runtime.json" "$MM_EXPECT_SQLITE_VERSION" "$MM_EXPECT_SQLITE_SOURCE_ID" <<'PY'
import json,sys
r=json.load(open(sys.argv[1]))
if r['sqlite']!=sys.argv[2] or r['sqlite_source_id']!=sys.argv[3]:
    raise SystemExit('SQLite runtime mismatch: '+repr(r))
print('SQLite runtime:',r)
PY
for name in version source runtime; do heap_zero "$OUT/$name.heap.log"; done
export MM_ORACLE_BINARY="$TEST"
export MM_ORACLE_PYTHON_SCRIPT="$ROOT/tests/integration/migration-oracle.py"
PYTHON=$(command -v python3)
run_case() (
  set -Eeuo pipefail
  trap - EXIT
  local batch=$1 kind=$2 dir cmd start end rc=0 expected heaps file
  dir="$batch/$kind"
  mkdir "$dir"
  cd "$dir"
  trap 'printf "\033[1;31mCASE FAIL %s (line %s)\033[0m\n" "$kind" "$LINENO" >&2' ERR
  export MM_ORACLE_PYTHON=''
  unset HEAPTRC
  case "$kind" in
    native-suite) export HEAPTRC="log=$dir/suite.heap.log"; set -- "$TEST"; expected=1 ;;
    native|parity)
      export HEAPTRC="log=$dir/suite.heap.log" MM_ORACLE_EVIDENCE="$dir/evidence"
      mkdir "$MM_ORACLE_EVIDENCE"
      if [[ "$kind" == parity ]]; then export MM_ORACLE_PYTHON="$PYTHON"; fi
      set -- "$ORACLE"; expected=21 ;;
    python) mkdir "$dir/evidence"; set -- "$PYTHON" "$MM_ORACLE_PYTHON_SCRIPT" --normal-only "$TEST" "$dir/evidence"; expected=8 ;;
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
    native-suite) "$PYTHON" "$ROOT/scripts/preflight.py" --native-log "$dir/run.log" ;;
    native|parity)
      local assertions=358
      [[ "$kind" != parity ]] || assertions=418
      grep -Fxq "NATIVE_RESULT assertions=$assertions failed=0 cases_failed=0" "$dir/run.log"
      for journal in delete wal; do grep -Fxq "MM_NATIVE_ORACLE_CASE journal=$journal snapshots=5 result=PASS" "$dir/run.log"; done ;;
    python) grep -Fxq '===== LAB-MIGRATION-01A ORACLE PASS (2 profiles) =====' "$dir/run.log" ;;
  esac
  mapfile -d '' -t heaps < <(find "$dir" -type f -name '*.heap.log' -print0)
  [[ "${#heaps[@]}" == "$expected" ]]
  for file in "${heaps[@]}"; do heap_zero "$file"; done
  sha256sum -c "$OUT/binaries.sha256"
  printf '%s\n' "$(((end-start)/1000000))" > "$dir/wall-ms.txt"
  printf 'PASS\n' > "$dir/status.txt"
)
run_batch() {
  local round=$1 jobs=$2 batch="$OUT/r$1-j$2" start end i k failure=0
  local -a pids=() kinds=(native-suite native parity python) group=()
  mkdir "$batch"
  heading "===== ROUND $round / JOBS $jobs ====="
  start=$(date +%s%N)
  for ((i=0;i<4;i+=jobs)); do
    pids=(); group=()
    for ((k=i;k<i+jobs && k<4;k++)); do
      kind=${kinds[k]}
      (run_case "$batch" "$kind") > "$batch/$kind.driver.log" 2>&1 &
      pids+=("$!"); group+=("$kind")
    done
    for k in "${!pids[@]}"; do
      if ! wait "${pids[k]}"; then failure=1; fi
    done
    if (( failure )); then break; fi
  done
  end=$(date +%s%N)
  # Replay complete logs after joining, without interleaved colors.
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
[[ "$(find "$OUT" -name '*.heap.log' -type f | wc -l)" == 462 ]]
[[ "$(git rev-parse HEAD)" == "$HEALTHY_SHA" && -z "$(git status --porcelain)" ]]
printf 'MM05P_RESULT batches=9 runs=36 assertions=8100 heaptrc_gates=462\n' | tee "$OUT/summary.txt"
printf 'PASS\n' > "$OUT/status.txt"
