# Testing and qualification

**MM-02 standalone results:** see [qualification evidence](evidence-MM-02.md). Subsequent revisions require their own gates.

## Native tests

Six original TSynTestCase methods are preserved: UpgradeAndRetry, TypedInspection, AtomicFailure, RejectDrift, RejectRegistryErrors and BaselineAtCurrent. They cover the original 56 assertions; actual standalone assertion count will come from the runner. Six new negative methods cover SQL failure after DDL, UNIQUE failure, deferred foreign key violation, unsafe connection policy, sealed registry and altered ledger objects/gaps. The new cases are unexecuted candidates. TSynTestsLogged, -gh and separate HeapTrc evidence; the gate requires no unfreed blocks and a successful native exit. The old application's 2024 assertions are not a library test count.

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

Reference runner must use the `--migration-manager-lab init|fail|apply|replay delete|wal` protocol, identical fixture marker, SQL/hash protocol and HeapTrc. This proves compatibility for the shared synthetic definitions, not all application migrations. Product integration still requires its own gate.

## Release audit and evidence

Examples build without MM_NATIVE_TESTS and use separate unit directories. Gate checks nm output for presence of manager symbols and absence of named fault hooks, and presence of probe in native binary. Instrumented benchmark is not an ordinary release binary. The gate records checkout, toolchain, binary hashes, source ID, logs, JSON and a tar.xz even on ordinary failure. Fixture DBs and sidecars are removed from archive staging only after the test processes exit. Archive is private: inspect/redact before publishing. No public raw output by default.

## Remaining qualification

Full Omarchy gate and standalone reference test passed; see [MM-02 evidence](evidence-MM-02.md). Remaining: original product runner, independent source review, Debian 13, public dependency installation instructions and license review. No claims of power-loss safety, crash within commit, encrypted DB, network filesystems, untested compiler, or live backup/restore. No merge into a product or release based on a smoke run alone.
