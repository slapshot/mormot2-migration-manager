# MM05P — Parallel product test qualification

CANDIDATE / NOT_RUN with real FPC, 17 December 2026. Base milestone abae8434d5adca6138fc276daad3ceffffc630ad; downstream pin fb7f175d1e6ad398e6a66dda417a6ceef5a192c9. Preserve the qualified sequential product and mutation gates. No production/test-source changes, no automatic parallel assertions on a shared TSynTestCase, no dependency promotion.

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
