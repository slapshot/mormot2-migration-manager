#!/usr/bin/env bash
# Suite qualification: isolated product mutations, not modified expectations.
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
E="$ROOT/build/evidence"
mkdir -p "$E"
exec 8>"$E/.mm05-review.lock"
flock -n 8 || { echo 'Review already running' >&2; exit 1; }
OUT="$(mktemp -d "$E/MM05-REVIEW-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXXXX")"
printf 'INCOMPLETE\n' > "$OUT/status.txt"
finish() {
  local rc=$? label=analysis archive
  trap - EXIT
  if (( rc != 0 )); then label=failure; printf 'FAIL exit=%s\n' "$rc" > "$OUT/status.txt"; fi
  archive="$OUT-$label.tar.xz"
  if tar --exclude='./work' --exclude='lab-migration-01-*' -C "$OUT" -cJf "$archive" . && xz -t "$archive" && (cd "$E"; sha256sum "$(basename "$archive")" > "$(basename "$archive").sha256"); then
    printf 'ARCHIVE=%s\nCHECKSUM=%s.sha256\n' "$archive" "$archive"
  else
    echo 'Archive failed; raw evidence retained' >&2; rc=1
  fi
  exit "$rc"
}
trap finish EXIT
trap 'printf "\033[1;31mERROR line=%s: %s\033[0m\n" "$LINENO" "$BASH_COMMAND" >&2' ERR
heading() { printf '\033[1;36m%s\033[0m\n' "$*"; }
heap_zero() { grep -Eq '^[[:space:]]*0 unfreed memory blocks[[:space:]]*:[[:space:]]*0[[:space:]]*$' "$1"; }
HEAD=$(git rev-parse HEAD)
printf 'migration_sha=%s\nmormot_sha=%s\n' "$HEAD" "$MM_MORMOT_SHA" > "$OUT/metadata.txt"
heading '===== HEALTHY CONTROL: FULL MM05 TRANSACTIONAL GATE ====='
bash scripts/gate-mm05.sh "$MM_MORMOT_DIR" | tee "$OUT/healthy.log"
archive=$(sed -n 's/^ARCHIVE=//p' "$OUT/healthy.log")
[[ -f "$archive" && -f "$archive.sha256" && "$(dirname "$archive")" == "$E" ]]
(cd "$E"; sha256sum -c "$(basename "$archive").sha256")
cp "$archive" "$archive.sha256" "$OUT/"
exec 9>"$E/.migration-gate.lock"
flock -n 9 || { echo 'Gate already running' >&2; exit 1; }
mkdir "$OUT/work"
ORACLE="$OUT/work/migration-oracle-native"
cp "$ROOT/build/bin/migration-oracle-native/migration-oracle-native" "$ORACLE"
sha256sum "$ORACLE" > "$OUT/oracle.sha256"
TEST="$ROOT/build/bin/migration-tests/migration-tests"
export MM_EXPECT_SQLITE_VERSION="$(HEAPTRC="log=$OUT/version.heap.log" "$TEST" --sqlite-version)"
export MM_EXPECT_SQLITE_SOURCE_ID="$(HEAPTRC="log=$OUT/source.heap.log" "$TEST" --sqlite-source-id)"
heap_zero "$OUT/version.heap.log"; heap_zero "$OUT/source.heap.log"
export MM_ORACLE_PYTHON='' MM_ORACLE_PYTHON_SCRIPT=''
replace_line() {
  local file=$1 old=$2 new=$3
  awk -v old="$old" -v new="$new" '$0==old {print new; n++; next} {print} END {if(n!=1) exit 1}' "$file" > "$file.tmp"
  mv "$file.tmp" "$file"
}
run_case() (
  local name=$1 kind=$2 expected=$3 diagnostic=$4 dir src original cmd rc=0 start end
  dir="$OUT/work/$name"
  # Replay the original colored log on ANY unexpected gate failure.
  trap 'printf "\033[1;31mQUALIFICATION FAIL: %s (line %s)\033[0m\n" "$name" "$LINENO" >&2; if [[ -f "$OUT/$name/run.ansi.log" ]]; then cat "$OUT/$name/run.ansi.log" >&2; fi; if [[ -f "$OUT/$name/run.heap.log" ]]; then cat "$OUT/$name/run.heap.log" >&2; fi' ERR
  mkdir "$dir" "$OUT/$name"
  git archive "$HEAD" | tar -x -C "$dir"
  src="$dir/src/mormot.ext.migration.pas"
  original="$OUT/$name/original.pas"
  cp "$src" "$original"
  case "$name" in
    family) replace_line "$src" "  Require(FBackend.ApplicationId=FRegistry.FApplicationId,'Wrong migration database family');" "  Require(true,'Wrong migration database family');" ;;
    version) replace_line "$src" '  Require((Version>=FRegistry.FBaseVersion) and (Version<=FRegistry.TargetVersion),' '  Require(true,' ;;
    plan-family) replace_line "$src" "  Result := '{\"family\":\"'+FRegistry.FFamily+'\",\"currentVersion\":'+Num(S.CurrentVersion)+" "  Result := '{\"family\":\"calibration-other\",\"currentVersion\":'+Num(S.CurrentVersion)+" ;;
    replay-target) replace_line "$src" "    ',\"targetVersion\":'+Num(S.TargetVersion)+',\"hasHistory\":'+State+" "    ',\"targetVersion\":'+Num(S.TargetVersion+Ord(S.Pending=0))+',\"hasHistory\":'+State+" ;;
    equivalent) replace_line "$src" "  Require(FBackend.ApplicationId=FRegistry.FApplicationId,'Wrong migration database family');" "  Require(FRegistry.FApplicationId=FBackend.ApplicationId,'Wrong migration database family');" ;;
    *) exit 2 ;;
  esac
  diff -u --label original --label "$name" "$original" "$src" > "$OUT/$name/mutation.diff" || [[ $? == 1 ]]
  rm "$original"
  [[ -s "$OUT/$name/mutation.diff" ]]
  heading "===== $name: BUILD ====="
  start=$(date +%s%N)
  (cd "$dir"; bash scripts/build.sh tests) > "$OUT/$name/build.log" 2>&1 || { cat "$OUT/$name/build.log"; return 1; }
  end=$(date +%s%N)
  printf '%s\tbuild\t%s\n' "$name" "$(((end-start)/1000000))" >> "$OUT/times.tsv"
  TEST="$dir/build/bin/migration-tests/migration-tests"
  sha256sum "$TEST" > "$OUT/$name/binary.sha256"
  mkdir "$OUT/$name/run"
  export MM_ORACLE_BINARY="$TEST" MM_ORACLE_EVIDENCE="$OUT/$name/run"
  if [[ "$kind" == native ]]; then cmd="$TEST"; else cmd="$ORACLE"; fi
  heading "===== $name: $kind ====="
  start=$(date +%s%N)
  local command
  printf -v command '%q ' timeout --kill-after=5 180 "$cmd"
  (cd "$OUT/$name/run"; HEAPTRC="log=$OUT/$name/run.heap.log" script --quiet --return --flush --command "exec $command" /dev/null </dev/null) > "$OUT/$name/run.ansi.log" 2>&1 || rc=$?
  end=$(date +%s%N)
  sed -E $'s/\033\\[[0-9;]*m//g;s/\r+$//' "$OUT/$name/run.ansi.log" > "$OUT/$name/run.log"
  printf '%s\t%s\t%s\n' "$name" "$kind" "$(((end-start)/1000000))" >> "$OUT/times.tsv"
  printf '%s\n' "$rc" > "$OUT/$name/exit-code.txt"
  [[ "$rc" == "$expected" ]]
  heap_zero "$OUT/$name/run.heap.log"
  if [[ "$expected" == 1 ]]; then
    grep -Fxq '! Some tests FAILED: please correct the code.' "$OUT/$name/run.log"
    case "$name" in
      family)
        grep -Eq '^!  - Reject wrong family: 1 / 4 FAILED' "$OUT/$name/run.log"
        grep -Eq '^Total assertions failed for all test suits: +1 / 124$' "$OUT/$name/run.log" ;;
      version)
        grep -Eq '^!  - Reject unsupported version: 2 / 6 FAILED' "$OUT/$name/run.log"
        grep -Eq '^Total assertions failed for all test suits: +2 / 124$' "$OUT/$name/run.log" ;;
      plan-family|replay-target)
        local count=98
        [[ "$name" != replay-target ]] || count=314
        grep -Fxq "NATIVE_RESULT assertions=$count failed=2 cases_failed=4" "$OUT/$name/run.log"
        grep -Eq "^Total assertions failed for all test suits: +2 / $count$" "$OUT/$name/run.log"
        [[ "$(grep -Fc "! Raised Exception: $diagnostic" "$OUT/$name/run.log")" == 2 ]]
        grep -Eq "^Delete journal: .* $diagnostic +! Physical oracle tests - Delete journal$" "$OUT/$name/run.log"
        grep -Eq "^Wal journal: .* $diagnostic +! Physical oracle tests - Wal journal$" "$OUT/$name/run.log" ;;
      *) exit 2 ;;
    esac
  else
    cat "$OUT/$name/run.ansi.log"
    python3 "$ROOT/scripts/preflight.py" --native-log "$OUT/$name/run.log"
  fi
  sha256sum -c "$OUT/$name/binary.sha256"
  sha256sum -c "$OUT/oracle.sha256"
  if [[ "$expected" == 1 ]]; then
    printf '%s\tKILLED\n' "$name" >> "$OUT/results.tsv"
    printf '\033[1;32mPASS [EXPECTED FAILURE]: %s — defect detected; raw ANSI log: %s\033[0m\n' "$name" "$OUT/$name/run.ansi.log"
  else
    printf '%s\tEQUIVALENT_PASS\n' "$name" >> "$OUT/results.tsv"
    printf '\033[1;32mPASS [EQUIVALENT]: %s\033[0m\n' "$name"
  fi
)
printf 'case\tphase\twall_ms\n' > "$OUT/times.tsv"
printf 'case\tclassification\n' > "$OUT/results.tsv"
run_case family native 1 'Reject wrong family:'
run_case version native 1 'Reject unsupported version:'
run_case plan-family oracle 1 'plan family'
run_case replay-target oracle 1 'replay target'
run_case equivalent native 0 ''
[[ "$(grep -c $'\tKILLED$' "$OUT/results.tsv")" == 4 ]]
[[ "$(grep -c $'\tEQUIVALENT_PASS$' "$OUT/results.tsv")" == 1 ]]
[[ -z "$(git status --porcelain)" && "$(git rev-parse HEAD)" == "$HEAD" ]]
printf 'MM05_REVIEW_RESULT healthy=PASS killed=4 equivalent=PASS\n' | tee "$OUT/summary.txt"
printf 'PASS\n' > "$OUT/status.txt"
rm -rf -- "$OUT/work"
