# MM-06 — Zero-Python Native Qualification & Parallel Execution

English · [Italiano](native-qualification-MM-06.it.md)

QUALIFIED for the recorded Linux x86_64 / FPC 3.2.5 / SQLite 3.54.1 smoke, FULL, compatibility, mutation, and parallel scope (18 December 2026). No production code (`src/*`) changes; no modifications to the MM-05P baseline (`scripts/gate-mm05-parallel.sh`).

## Upstream `TExternalProcess` Patch Adoption (EP01-A7)

MM-06 adopts official upstream mORMot2 commit `9f0c138b68c6442b9071a0a0fb7922990f5e6aa7` (Arnaud Bouchez, 18 December 2026, introducing `TExternalProcess.CallbackFailures` and background pipe drain on callback exceptions), previously qualified in `mormot2-labs` EP01-A7C (`PASS`, 634 official assertions, 0 HeapTrc leaks). Because MM-06 uses strict process-level isolation (never sharing a `TSynTestCase` across threads), it runs cleanly on official upstream mORMot2 without needing the downstream `fb7f175d` reporting fork. Every native `TExternalProcess` invocation enforces `P.CallbackFailures = []` fail-closed.

## Python-to-Native Correspondence Matrix

Python scripts (`tests/integration/migration-oracle.py`, `tests/stress/migration-stress.py`, `scripts/preflight.py`, `scripts/gate.sh`) are temporarily retained as comparative reference only; mandatory Python dependency is eliminated in MM-06 gates (`python_used=0`).

| Former Python component | Native Object Pascal / mORMot2 replacement | Oracle independence & verification | Status |
|---|---|---|---|
| `scripts/preflight.py` (`--source`, `--native-log`) + inline SQLite version/runtime checks | `tests/native/migration-preflight.lpr` (`TPreflightVerifier`, `TPreflightSelfTests`, `--source`, `--native-log`, `--check-sqlite`, `--check-runtime`, `--self-test`) | `TExternalProcess` (`bash -n`), `fpjson`, 13 self-test assertions (positive + negative defects), HeapTrc 0 | PASS |
| `tests/integration/migration-oracle.py` normal DELETE/WAL | `tests/integration/migration-oracle-native.lpr` (`TPhysicalOracleTests`, `--normal`) + `mmigration.oracle.sqlite.pas` | Direct `libsqlite3` + `fpjson` in separate `--snapshot` processes, fixed SHA-256 vectors, 358 assertions, HeapTrc 0 | PASS |
| `tests/integration/migration-oracle.py` 16 SIGKILL crash recovery cases | `tests/integration/migration-oracle-native.lpr` (`TPhysicalCrashDeleteTests`, `TPhysicalCrashWalTests`, `--crash`, `--crash-delete`, `--crash-wal`) | `TExternalProcess` (`roStdinPipe`), flushed `CRASH_READY` marker, `P.Kill` (`-SIGKILL`), full reap before first independent oracle open, 2,742 assertions (1,371 DELETE + 1,371 WAL), HeapTrc 0 on all normal exits | PASS |
| `tests/integration/migration-oracle.py --compatibility` (4 bidirectional cases) | `tests/integration/migration-oracle-native.lpr` (`TPhysicalCompatibilityTests`, `--compatibility`) | Distinct candidate/reference binaries (`MM_REFERENCE_BIN`, `MM_REFERENCE_ROOT_VAR`), native SHA-256 (`mormot.crypt.core`), 692 assertions (173 × 4), HeapTrc 0 | PASS |
| `tests/stress/migration-stress.py` workloads, failure/retry, spill crash, multiprocess races | `tests/stress/migration-stress-native.lpr` (`TStressWorkloadsTests`, `TStressSpillCrashTests`, `TStressConcurrencyTests`) + `mmigration.stress.oracle.pas` | Independent `libsqlite3` seeder & separate-process `--snapshot` oracle, independent framed SHA-256, `/usr/bin/time` resource capture, `SPILL_READY` + `SIGKILL`, `RACE_READY` barrier + concurrent `TExternalProcess` release (`vfs=unix`), 3,898 assertions (smoke: 18 scenarios), HeapTrc 0 on orchestrator and every snapshot | PASS |
| `scripts/gate.sh` (ordinary & full qualification) | `scripts/gate-mm06.sh` (`MM_PROFILE=smoke\|full`, zero Python) | Builds all 7 targets, runs preflight, native suite, symbol audit, examples, physical/crash oracle, optional compatibility, stress suite; archives `.tar.xz` + `.sha256` | PASS (smoke + compat) |
| `scripts/gate-mm05-review.sh` (mutation testing) | `scripts/gate-mm06-review.sh` (zero Python) | Healthy control + 5 isolated product mutants killed (including `crash-after-commit-probe`) + 1 equivalent mutant PASS, HeapTrc 0 | PASS |
| `scripts/gate-mm05-parallel.sh` (parallelism) | `scripts/gate-mm06-parallel.sh` (zero Python) | 4 independent native suites (`native-suite`, `oracle-normal`, `crash-delete`, `crash-wal`), 3 rounds × 1/2/4 jobs, 36 runs, 1,489 HeapTrc gates, 29,016 repeated assertions | PASS |

## Recorded Qualification Evidence — 18 December 2026

- **Host / Toolchain**: Linux 7.3.6-17-omarchy x86_64, AMD Ryzen 9 6900HX (8C/16T), FPC 3.2.5 (`1720852b9415e8db1257310527223fd2868e0c3246f2e4756acfb59e19bcc07b`), official upstream mORMot2 `9f0c138b68c6442b9071a0a0fb7922990f5e6aa7`, dynamic SQLite 3.54.1 (`2026-10-16 14:45:20 555e07ef33f69a0957d24d8e555b702464a131d6f1607f4c3c1e4551e8e6alt1`).
- **Smoke + Bidirectional Compatibility Gate** (`MM_PROFILE=smoke`, `MM_REFERENCE_BIN` built against MM-05P pin `fb7f175d`):
  - Summary: `MM06_RESULT profile=smoke python_used=0 native_suite=PASS oracle_all=PASS compat=PASS stress=PASS`
  - Assertions: `preflight-selftest` 13 + `native-suite` 124 + `oracle-all` 3,100 + `compatibility` 692 + `stress-all` 3,898 = **7,827 assertions**, 0 failed, 0 HeapTrc leaks.
  - Wall times: build-all 37,268 ms, preflight-selftest 162 ms, preflight-source 59 ms, native-suite 163 ms, examples 98 ms, oracle-all 2,373 ms, compatibility 588 ms, stress-all 2,055 ms.
  - Archive: `build/evidence/MM06-smoke-20261218T170327Z-hWHs49KK-analysis.tar.xz`
  - SHA-256: `20a0b063b8eb33787fd41f80791d4bb198409881ef383ea497367721084f957c` (`sha256sum -c` OK).
- **Mutation Testing Gate** (`scripts/gate-mm06-review.sh`):
  - Summary: `MM06_REVIEW_RESULT healthy=PASS killed=5 equivalent=PASS python_used=0`
  - Killed mutants: `family`, `version`, `plan-family`, `replay-target`, `crash-after-commit-probe`; Equivalent control: `equivalent` PASS (124/124).
  - Archive: `build/evidence/MM06-REVIEW-20261218T170618Z-ReSPu5Yh-analysis.tar.xz`
  - SHA-256: `e2f0c85ddb37adf7155cf704aa35187c8e36ffaac885f4750ef69bd1c4c62c54` (`sha256sum -c` OK).
- **Parallel Qualification Gate** (`scripts/gate-mm06-parallel.sh`):
  - Summary: `MM06P_RESULT batches=9 runs=36 heaptrc_gates=1489 python_used=0`
  - Archive: `build/evidence/MM06P-20261218T170803Z-6iNVjhor-analysis.tar.xz`
  - SHA-256: `9dc8d108dc74a4791077a24a9f4305a4f5e322f9a2fd1c0af4fa10bb68673731` (`sha256sum -c` OK).

### MM-06P Measured Batch Wall Times (ms)

| Jobs | Round 1 | Round 2 (rev) | Round 3 | Median | Speedup vs 1 job | Wall reduction |
|---:|---:|---:|---:|---:|---:|---:|
| 1 | 3,083 | 3,203 | 3,156 | 3,156 | 1.000x | 0.0% |
| 2 | 1,772 | 1,809 | 1,772 | 1,772 | 1.781x | -43.9% |
| 4 | 1,438 | 1,426 | 1,441 | 1,438 | 2.195x | -54.4% |

Three samples per concurrency level; no p95/p99 claims.

## FULL campaign — independent evidence review

Operator run at application commit `8b68518cd4becf7328075490dfb716d48fe83350`, framework `9f0c138b68c6442b9071a0a0fb7922990f5e6aa7`. Archive `MM06-full-20261218T171937Z-XrGw6pf0-analysis.tar.xz`, SHA-256 `2f4f53b562a6619c4597b886b7707a6d257bf6552fb000b2216b537b907d376f`; checksum, XZ, logs and JSON results independently checked. Summary `MM06_RESULT profile=full python_used=0 native_suite=PASS oracle_all=PASS compat=NOT_RUN stress=PASS`.

154,249 assertions (13 preflight + 124 unit/contract + 3,100 oracle/crash + 151,012 stress), zero failures. All 64 workloads, 2 spill crashes and 12 races verified. 449 zero-leak HeapTrc reports; 16 empty logs expected for SIGKILL excluded. Build 38.570 s; stress 215.083 s; sum of timed phases 258.851 s. Compatibility not repeated in FULL; reported PASS in prior smoke, archive still awaiting independent verification.

Development milestone accepted by the owner for promotion of the native gates with no production changes. This does not imply Python retirement, full parity or formal release. Qwen and ChatGPT review: historical gate, optional Python paths and JSON duplication remain; close parity/retirement (MM-06R) and assess JSON harness (MM-07) separately. Prior smoke/mutation/parallel evidence above is reported by the earlier campaign and awaits separate archive audit.

## Scope Limits and Residual Dependencies

- `MM_PROFILE=full` (78 stress scenarios) passed the subsequent operator campaign documented above.
- Legacy Python scripts remain as comparative references; historical gate.sh and MM-05 still require Python until the retirement increment is qualified.
- System tools still required by shell gates: `bash`, `flock`, `script`, `timeout`, `nm`, `tar`, `xz`, `sha256sum`, `/usr/bin/env`, `/usr/bin/time`, system `libsqlite3`.
