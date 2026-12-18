# mORMot2 Migration Manager

**Independent pre-release component — qualified SQLite development milestone.**  
A small, versioned SQLite migration engine for Object Pascal and mORMot2. No ORM, web framework or application domain dependency.

[Italiano](README.it.md) · [Technical manual](docs/TECHNICAL-MANUAL.md) · [Manuale tecnico](docs/TECHNICAL-MANUAL.it.md) · [Architecture / UML](docs/architecture.md) · [Testing](docs/testing.md) · [Benchmarks](docs/benchmarks.md)

## Why

Schema creation is not the same as schema evolution. Applications need repeatable, ordered data and schema changes, explicit adoption of existing databases, a verifiable ledger and predictable failure/recovery behavior. This library executes reviewed migration definitions, not automatically generated destructive schema diffs.

- Linear, immutable registry of migrations; SHA-256 definition checksums.
- Per-step transaction: DDL, DML, postconditions, integrity/FK validation, ledger and version.
- Read-only inspection, JSON plan/history and typed report.
- Explicit baseline, replay without duplicate committed steps, fail-closed history checks.
- Independent databases can use independent connections; no distributed transaction.
- Native mORMot2 tests, independent SQL oracle, deterministic process crash, stress and concurrency harness.

The extracted baseline (94a1713) passed standalone smoke/full campaigns on the two upstream revisions described in the qualification evidence. MM-02 passed the full functional gate and targeted A/B benchmark; see [qualification evidence](docs/evidence-MM-02.md). See [benchmarks](docs/benchmarks.md) for historical results. No guarantee of production readiness or Delphi/Windows support.

## Quick start

Requirements for the supplied gate: Linux x86_64, FPC 3.2.5, mORMot2 at the qualified revision `18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff` (override the historical script default), Python 3, GNU time, binutils, git, Bash, flock, tar/xz. A SQLite library >=3.51.3 is required for the proposed WAL/multiprocess campaign. This is a conservative gate restriction, not a claim about all SQLite releases. The pinned upstream static unit expects 3.51.2; do not silently use that for these tests.

```bash
export MM_MORMOT_DIR=/absolute/path/to/mORMot2
export FPC_BIN="$(command -v fpc)"
export MM_MORMOT_SHA=18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff
# Candidate independent dynamic-library path:
export MM_SQLITE_MODE=dynamic
bash scripts/gate.sh
```

For the exact previously measured static profile, set `MM_SQLITE_MODE=static` and `MM_SQLITE_SOURCE_DIR` to an explicitly supplied, verified 3.51.3 mORMot source/object snapshot. The build checks manifest, effective source and object hash. No private sibling repository is required by the dynamic path; neither profile downloads or patches dependencies. See [compatibility](docs/compatibility.md).

```bash
MM_PROFILE=full bash scripts/gate.sh
```

Smoke and full archives: `build/evidence/MM-smoke.tar.xz` and `MM-full.tar.xz`. These contain private diagnostic evidence, not automatically publication-ready files. An optional reference binary runs the [cross-engine compatibility checks](docs/testing.md#reference-compatibility). Build outputs are separated by target; no generated file is versioned.

## A small example

See [inventory demo](examples/basic/README.md) and [multiple databases](examples/multiple-databases/README.md). The example creates a new physical v1 DB, explicitly baselines after checking the synthetic schema, adds a stock quantity, builds a UNIQUE index, prints typed/JSON reports and verifies idempotent replay. It refuses to overwrite an existing DB.

```bash
bash scripts/build.sh examples
ROOT="$PWD"
mkdir -p build/demo
DEMO_DIR="$(mktemp -d "$ROOT/build/demo/inventory.XXXXXX")"
(cd "$DEMO_DIR"; "$ROOT/build/bin/migration-demo/migration-demo")
```

For new application integration, use `mormot.ext.migration.types`, `mormot.ext.migration`, and `mormot.ext.migration.sqlite` and initialize mORMot2's SQLite library. Only the canonical namespace is exported. See [Backend boundary](docs/backend-boundary.md) for the current architecture. The caller owns the database, registry, schema verification, backup, maintenance lease and connection policy. Free the manager first. Do not feed untrusted SQL, mix incompatible VFSs or run a migration within an existing transaction. See the [API](docs/api.md) and [contracts](docs/contracts.md).

## Independent consumer

Generate a separate application with a pinned Git submodule: [external consumer template](examples/consumer/README.md). Unlike the internal examples, it builds solely against its own dependency checkout. [MM-03 consumer qualification](docs/evidence-MM-03.md) passed for the recorded environment.

## Testing strategy

All Pascal unit and contract tests use the native mORMot2 framework, `mormot.core.test`, with `TSynTestsLogged`, `TSynTestCase`, `Check` and `CheckEqual`. The unfiltered runner registers both test classes: 14 published methods, 113 assertions. The gate checks every method, its exact assertion count, case subtotals, aggregate, success marker, process exit and zero unfreed HeapTrc blocks.

Python is deliberately complementary: independent SQL verification, external process orchestration, physical DELETE/WAL database checks, deterministic SIGKILL recovery, compatibility, concurrency and stress. These checks do not replace the native Pascal tests; they independently verify the real compiled executables and database state.

See [native tests and external oracles](docs/testing.md), [Italian testing documentation](docs/testing.it.md) and [MM-04-QA evidence](docs/evidence-MM-04-QA.md). Formatter selection is still open; see [formatting runbook](docs/formatting.md).

## Qualification status

- MM-02: 113 native assertions, 78 stress scenarios, 16 process-kill tests, four bidirectional standalone compatibility cases and 40 alternating A/B workloads. No material median regression observed in the four tested A/B scenarios ([evidence](docs/evidence-MM-02.md)).
- MM-03: independent inventory consumer via pinned Git submodule, DELETE/WAL, actual uniqueness failure, rollback/retry/replay; 19 normal process exits with zero HeapTrc unfreed blocks ([evidence](docs/evidence-MM-03.md)).
- MM-04: integrated into an existing application, replacing its duplicated engine. 2,029 native product assertions and 55 black-box tests passed. Historical qualification on three existing databases preserved all 16 ledger records; a new test-only migration on each isolated copy passed rollback, retry and replay. Original database hashes were unchanged. Manual GUI smoke passed on restored data. These are consumer-level results, not additional standalone library assertions.

- MM-04-QA (11 December 2026): full standalone gate and downstream application regression passed; 113 native assertions in 14 methods, 78 stress scenarios, 16 SIGKILL checkpoints, four compatibility cases, 73 zero-leak normal-exit HeapTrc reports. Separate downstream qualification: 5,563 native assertions and 64 black-box tests. No Pascal source changes. [Evidence](docs/evidence-MM-04-QA.md).
- MM-05 / MM-05P (17–18 December 2026): native physical DB oracle (`migration-oracle-native`, 358/418 assertions, 4/4 mutants killed) and isolated parallel execution qualification across 1/2/4 jobs (9 batches, 36 runs, 8,100 repeated assertions, 462 zero-leak HeapTrc gates; median 2,539 ms → 1,057 ms, 2.402x speedup at 4 jobs). [MM-05](docs/native-oracle-MM-05.md) · [MM-05P](docs/parallel-MM-05P.md).
- MM-06 (18 December 2026): complete zero-Python native qualification (`scripts/gate-mm06.sh`, `gate-mm06-review.sh`, `gate-mm06-parallel.sh`) on official upstream mORMot2 `9f0c138b` (EP01-A7 `TExternalProcess.CallbackFailures`): native preflight + self-tests (13), native unit/contract tests (124), physical DB + 16 SIGKILL crash recovery (3,100), bidirectional compatibility (692), native stress/spill/concurrency smoke (3,898) — 7,827 total assertions, 0 leaks, 5/5 mutants killed + equivalent PASS, parallel 4-job speedup 2.195x (1,489 HeapTrc gates). Legacy Python scripts retained temporarily as comparative reference. [MM-06 qualification](docs/native-qualification-MM-06.md).

Qualified profile: Linux x86-64, FPC 3.2.5, official upstream mORMot2 18b2c462, dynamic SQLite 3.54.1. PostgreSQL is planned; no PostgreSQL backend is available yet. Independent review, Debian 13, other compilers/platforms and a formal release remain pending.

## Namespace

The `mormot.ext.*` convention follows flydev's proposal for independent extensions in [this Synopse forum discussion](https://synopse.info/forum/viewtopic.php?id=7572). See [architecture and UML](docs/architecture.md).

## License

Open source under the same disjunctive MPL 1.1+/GPL 2.0+/LGPL 2.1+ (Free Pascal linking exception) scheme as mORMot2. Documentation: GPL 3.0 only. See [licensing terms and full texts](LICENSE.md). This is an independent development milestone, not an official Synopse project or a tagged release.
