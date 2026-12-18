# MM05P — Parallel product test qualification

QUALIFIED with real FPC 3.2.5 on Linux x86_64, 18 December 2026 (recorded evidence below). Base milestone abae8434d5adca6138fc276daad3ceffffc630ad; candidate commit 046f5d35f5a94ac8a758e147af3fb60134a6124e; downstream pin fb7f175d1e6ad398e6a66dda417a6ceef5a192c9. Preserve the qualified sequential product and mutation gates. No production/test-source changes, no automatic parallel assertions on a shared TSynTestCase, no dependency promotion.

Four independent workloads: existing native suite (124), native transactional oracle (358), parity oracle (418), original Python normal-only DELETE/WAL. Each process has its own working directory, fixture root, environment, PTY output, HeapTrc, exit code and status; executables are shared read-only and built once, serially, before measurement. Each of three rounds runs all four workloads at 1, 2 and 4 jobs (reverse order in middle round); fixed batches, no nested parallelization requested. Compare median batch wall time at equal coverage, not sum of individual times. Timings include process startup, log writing, validation, hashes and join, exclude compilation and terminal log replay. 36 executions, 8100 repeated Pascal assertions, 462 HeapTrc reports (459 + 3 runtime probes). Python coverage is additional. No promised speedup, no claim of independent CPU measurements. Keep genuine red output; logs are replayed complete after group join, with nonzero gate exit and failure archive if any unexpected result. Mutation testing remains separate and sequential; crash matrix and intra-oracle DELETE/WAL splitting are deferred.

Exact script blob 0c592ec9ac502c7809a924355d9aa10d0d33a2ac. Whole script bash -n PASS. Synthetic end-to-end harness: all 36 simulated executions, summary and archive/checksum PASS, second campaign injects nonzero native process with red diagnostic at round 1/jobs 4, failure visible after join and failure archive checksum PASS. These are harness simulations, not Pascal results. Real execution pending.

## Operator run

From a clean feature/mm-05p-parallel-testing checkout, with a clean existing pinned reporting checkout (the previous Labs A/B campaign):

```bash
bash -n scripts/gate-mm05-parallel.sh
test "$(git hash-object scripts/gate-mm05-parallel.sh)" = 0c592ec9ac502c7809a924355d9aa10d0d33a2ac
bash scripts/gate-mm05-parallel.sh "$MORMOT"
```

Expected summary: MM05P_RESULT batches=9 runs=36 assertions=8100 heaptrc_gates=462. Send MM05P-*-analysis.tar.xz and .sha256, or failure archive and checksum. Both directly in build/evidence. No merge before recorded actual qualification.

## Recorded qualification — 18 December 2026

Executed unmodified `scripts/gate-mm05-parallel.sh` (blob `0c592ec9ac502c7809a924355d9aa10d0d33a2ac`) on clean `feature/mm-05p-parallel-testing` at commit `046f5d35f5a94ac8a758e147af3fb60134a6124e` with clean downstream mORMot2 pin `fb7f175d1e6ad398e6a66dda417a6ceef5a192c9`.

- **Host / Toolchain**: Linux 7.3.6-17-omarchy x86_64, AMD Ryzen 9 6900HX (8 cores / 16 threads), FPC 3.2.5 (`1720852b9415e8db1257310527223fd2868e0c3246f2e4756acfb59e19bcc07b`), Python 3.14.10, SQLite 3.54.1 (`2026-10-16 14:45:20 555e07ef33f69a0957d24d8e555b702464a131d6f1607f4c3c1e4551e8e6alt1`, dynamic mode).
- **Binary digests**:
  - `migration-tests`: `40e5d373e4a1de7a51cbb5778f27695fc11f38301d4ee2b71d00ee9dce9a5be0` (build 6,864 ms)
  - `migration-oracle-native`: `6492ddae21bd4202120a5327c5990badad5c558b71dfc0c009df11770f6b1d41` (build 6,446 ms)
- **Summary**: `MM05P_RESULT batches=9 runs=36 assertions=8100 heaptrc_gates=462`, exit code `0`.
- **Correctness & Isolation**: All 36 isolated process runs PASS, all 8,100 repeated Pascal assertions PASS (0 failed), all 462 HeapTrc reports show `0 unfreed memory blocks : 0`, binary SHA-256 verified after every run, no cross-fixture interference.
- **Evidence archive**: `build/evidence/MM05P-20261218T164652Z-SQwA3e4z-analysis.tar.xz`
- **Archive SHA-256**: `0769f890314957e9ba34c62eb06e73479630db4a7326d2ab430a9dbe1c6a7192` (`sha256sum -c` OK)

### Measured batch wall times (ms)

| Jobs | Round 1 | Round 2 (rev) | Round 3 | Median | Speedup vs 1 job | Wall reduction |
|---:|---:|---:|---:|---:|---:|---:|
| 1 | 2,568 | 2,528 | 2,539 | 2,539 | 1.000x | 0.0% |
| 2 | 1,460 | 1,391 | 1,404 | 1,404 | 1.808x | -44.7% |
| 4 | 1,227 | 1,056 | 1,057 | 1,057 | 2.402x | -58.4% |

Note: At 4 jobs, wall time is bounded by the longest single workload (`parity`, 976–1,145 ms including 10 Python reference subprocesses). Three samples per concurrency level; no p95/p99 claims.
