# Testing and qualification

English · [Italiano](testing.it.md)

[MM-02](evidence-MM-02.md) qualified the standalone library. [MM-03](evidence-MM-03.md) qualified the external inventory consumer. MM-04 qualified product integration separately at the recorded revisions. [Qualification status](../README.md#qualification-status)

## Current MM-06 gate

See [README](../README.md#quick-start) for the current pin and setup. Use `scripts/gate-mm06.sh` for smoke/full, `scripts/gate-mm06-review.sh` for mutants and `scripts/gate-mm06-parallel.sh` for parallelism. No mandatory Python in these gates. FULL: 154,249 assertions, 78 stress scenarios, 449 zero-leak HeapTrc gates. [Evidence and scope](native-qualification-MM-06.md).

## Historical MM-02–MM-05 methodology

The counts, commands and Python references below document historical gates, not the recommended MM-06 path. Retained for reproducibility and comparison; Python retirement is not complete.

## Native tests

`migration-tests.lpr` calls `TSynTestsLogged.RunAsConsole` from `mormot.core.test`. Its published `Migration` group registers both `TSynTestCase` classes through `AddCase`. The framework discovers their published methods, counts assertions, and returns exit 1 for failed assertions or test exceptions.

| Case | Published methods | Assertions |
|---|---:|---:|
| `TMigrationManagerTests` | 6 | 56 |
| `TMigrationContractTests` | 8 | 57 |
| Total | 14 | 113 |

The manager case covers upgrade/retry, typed inspection, atomic rollback, drift, registry validation and baseline at a known version. The contract case covers SQL and UNIQUE failures, deferred foreign keys, connection policy, sealed registries, ledger gaps and extra objects, the backend boundary and instance-local fault isolation. Both cases use synthetic in-memory databases.

The gate runs the native executable without filters. Bash `pipefail` propagates a nonzero exit through `tee`. `preflight.py --native-log` checks the ordered method results and exact assertion counts, both case subtotals, the aggregate and the final success marker. Update the expectations alongside intentional coverage changes. The `-gh` build must report zero unfreed blocks in a separate HeapTrc log.

The fixture unit provides the subprocess CLI used by the physical oracle. The optimized benchmark provides separate processes for timing, deterministic crashes and concurrency. The demos and the inventory consumer CLI exercise their normal use paths. Preserve their process boundaries and keep the Python verification independent.

### Gate self-verification

[MM-04-QA](evidence-MM-04-QA.md) verifies that an omitted published method, a filtered case, a failed assertion and an unexpected exception cannot silently pass the completeness check. The full gate was rerun on the candidate and the consumer application was rebuilt and tested separately.

## Integration and crash

`tests/integration/migration-oracle.py` starts the real Pascal runner for each action and uses another Python process for each SQL snapshot. Two DELETE/WAL physical DB cases: init v1, false postcondition after DDL/DML, rollback, exact snapshot, change gate data only, same checksum retry, commit, replay. Verify full schema/data/ledger/application_id/user_version/FK/integrity. Sixteen deterministic SIGKILL cases (8 phases per journal): before DDL, after DDL, after DML, after validation, after ledger, after version, before commit, after commit. Parent waits for flushed marker with timeout, child blocks on stdin, parent kills and reaps before oracle opens database. No sleeps, no deletion of sidecars before recovery. HeapTrc zero required for normal exits only; killed process cannot report a normal shutdown.

## Stress and benchmarks

`tests/stress/migration-bench.lpr` and `migration-stress.py`: optimized instrumented binary, no HeapTrc; timestamp array, no logging inside measured successful phases. Seed and independent oracle outside Apply timer. Cache 10000 pages except deliberate spill test (64 pages). FULL, FK ON, locking NORMAL, WAL autocheckpoint 1000. Require spill counter >0 and actual sidecar bytes; SIGKILL before commit; recover and retry. Shared-file workers use URI vfs=unix; separate connections and barrier. Inspect each database and count exactly one committed migration per database.

| Campaign | Smoke | Full |
|---|---:|---:|
| Volume/chain benchmark | 8 | 60 |
| Failure/retry | 4 | 4 |
| Large spill crash | 2 | 2 |
| Race groups | 4 | 12 |
| Total stress scenarios | 18 | 78 |

Smoke sizes 1k/10k and chain 1/10; full sizes 1k/10k/100k/1M/5M and chain 1/10/50/100/500; three replicates per full configuration, one in smoke. Full 1M spill; 100k rows per race DB with 2/4/8 workers. Smoke requires >=512 MiB free, full >=5 GiB. Never run on real data. Measure wall, phase timings, CPU, peak RSS, heap snapshot and file sizes; p95/p99 null at low sample count. Compare independent DBs by aggregate work, not shared file wall alone.

## Reference compatibility

The optional independent cross-engine gate accepts a trusted prebuilt debug reference runner with the same synthetic fixture CLI and exact SQLite source ID. It does not import any reference source or real schema. Four cases: both directions for DELETE and WAL. First executable initializes baseline; second fails, rolls back, retries same definition and commits; first reopens and replays unchanged. The Python oracle independently recomputes framing/checksum and verifies DDL/data/ledger. Record both binary SHA256 values. A caller may set MM_REFERENCE_ROOT_VAR to the reference runner's environment variable for fixture root. If no reference executable is supplied, gate logs NOT RUN, not PASS.

```bash
MM_REFERENCE_BIN=/absolute/path/to/trusted/reference-tests \
MM_REFERENCE_ROOT_VAR=MM_MIGRATION_LAB_ROOT \
MM_PROFILE=smoke bash scripts/gate.sh
```

The reference runner uses the `--migration-manager-lab init|fail|apply|replay delete|wal` protocol, identical fixture marker, SQL/hash protocol and HeapTrc. This covers the shared synthetic definitions. Product integration uses its own gate.

## Release audit and evidence

Examples build without MM_NATIVE_TESTS and use separate unit directories. Gate checks nm output for presence of manager symbols and absence of named fault hooks, and presence of probe in native binary. Instrumented benchmark is not an ordinary release binary. The gate records checkout, toolchain, binary hashes, source ID, logs, JSON and a tar.xz even on ordinary failure. Fixture DBs and sidecars are removed from archive staging only after the test processes exit. Archive is private: inspect/redact before publishing. No public raw output by default.

## Remaining qualification

Independent source review, Debian 13 and the final release audit remain open. See the [qualification checklist](QUALIFICATION-CHECKLIST.md). Each new qualification records its revision, toolchain, SQLite source ID, binary digests, exit code and archive. The smoke profile exercises a reduced workload. Power-loss safety, termination during commit, encrypted databases, network filesystems, other compilers and live backup/restore remain outside this campaign.
