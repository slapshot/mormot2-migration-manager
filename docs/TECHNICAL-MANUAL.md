# mORMot2 Migration Manager — Technical Manual

**Historical manual of baseline 94a1713.** The refactoring candidate and canonical units are documented in [Backend boundary](backend-boundary.md). Legacy SQLite APIs remain available through aliases; test hooks are now per-instance.


**Architecture, contracts, implementation and experimental validation**  
Edition 0.1, candidate, 7 December 2026  
[Italiano](TECHNICAL-MANUAL.it.md) · [Project README](../README.md)

> Status: private standalone extraction, not a released library. Historical results refer to the original engine; new build, native tests, examples, compatibility and benchmarks require execution. No license or production certification is implied.

## Contents

1. [Problem and scope](#1-problem-and-scope)
2. [Requirements](#2-requirements)
3. [Business object model and architecture](#3-business-object-model-and-architecture)
4. [Patterns and engineering principles](#4-patterns-and-engineering-principles)
5. [Registry, identity and versioning](#5-registry-identity-and-versioning)
6. [Ledger and checksum protocol](#6-ledger-and-checksum-protocol)
7. [Transaction algorithm and contracts](#7-transaction-algorithm-and-contracts)
8. [Ownership and failure handling](#8-ownership-and-failure-handling)
9. [Concurrency and multiple databases](#9-concurrency-and-multiple-databases)
10. [API and practical example](#10-api-and-practical-example)
11. [Testing methodology](#11-testing-methodology)
12. [Performance and complexity](#12-performance-and-complexity)
13. [Build, compatibility and qualification](#13-build-compatibility-and-qualification)
14. [Limitations and roadmap](#14-limitations-and-roadmap)

## 1. Problem and scope

Persistent applications evolve. A new executable may need to add columns, change data, create indexes or establish new constraints. Creating missing tables through an ORM is useful, but it does not express a complete, ordered and auditable data migration. The engine executes explicit, reviewed migration definitions. It maintains a durable history and refuses incompatible versions or changed definitions. It can be used by mORMot2 applications that use ORM or raw SQL, provided that application controls access during maintenance.

The initial scope is one SQLite database per manager and one linear registry per database family. Multiple files can be migrated independently. This is not a general database abstraction, schema diff generator, SQL sandbox, automatic downgrade system, database backup manager, distributed transaction manager or ORM replacement.

## 2. Requirements

| ID | Requirement | Evidence or proposed test |
|---|---|---|
| F1 | Explicit family, base version and ordered definitions | Registry and RejectRegistryErrors |
| F2 | Immutable definition and checksum | RejectDrift, independent hash oracle |
| F3 | Explicit adoption of verified existing schema | BaselineAtCurrent |
| F4 | Atomic DDL/DML, checks, ledger and version per step | AtomicFailure, physical rollback and fault injection |
| F5 | Read-only plan/history/report | TypedInspection |
| F6 | Retry and replay without duplicate committed steps | UpgradeAndRetry, independent oracle |
| F7 | Fail closed on incompatible identity/version/history | RejectDrift; added ledger tests |
| F8 | Support multiple independent DB files | Multiple-databases example, concurrency harness |
| NF1 | Explicit ownership and bounded test fixtures | try/finally, HeapTrc, private fixtures |
| NF2 | Full durability policy, FK and integrity checks | BeginWrite/CheckIntegrity; added policy tests |
| NF3 | Performance measured without heap tracing | Instrumented benchmark, per-phase timers |
| NF4 | Reproducible, traceable evidence | Gate archive, pin, source IDs, binary hashes |
| NF5 | Reusable without product dependency | Clean standalone build and reference compatibility |

Tests named in the table are implemented or ported; new repository execution is pending.

## 3. Business object model and architecture

The model is deliberately compact. A migration is an immutable instruction, a registry holds a family of instructions, a manager performs the persistence use case, and the report is a read projection.

```mermaid
classDiagram
 class TDatabaseMigration {
   -FId : RawUtf8
   -FHash : RawUtf8
   -FFrom : Integer
   -FTo : Integer
   -FSql
   -FChecks
   +Id
   +DefinitionHash
   +FromVersion
   +ToVersion
 }
 class TMigrationRegistry {
   -FFamily
   -FApplicationId
   -FBaseVersion
   -FBaseHash
   -FSteps
   -FSealed
   +Add()
   +Seal()
   +TargetVersion
 }
 class TDatabaseMigrationManager {
   -FDb : TSqlDataBase
   -FRegistry : TMigrationRegistry
   -FBuild : RawUtf8
   +Inspect()
   +Baseline()
   +Apply()
   +StatusJson()
   +HistoryJson()
   +ReadReport()
 }
 class TDatabaseMigrationReport {
   +CurrentVersion
   +TargetVersion
   +Pending
   +HasHistory
   +Steps
   +History
 }
 class TSqlDataBase
 TMigrationRegistry "1" *-- "0..*" TDatabaseMigration : owns
 TDatabaseMigrationManager --> TMigrationRegistry : borrowed
 TDatabaseMigrationManager --> TSqlDataBase : borrowed
 TDatabaseMigrationManager ..> TDatabaseMigrationReport : returns
```

```mermaid
flowchart TD
 A[Application or CLI] --> B[Migration Registry]
 A --> C[Migration Manager]
 A --> D[DB lifecycle, lease, backup]
 C --> B
 C --> E[mmigration.types]
 C --> F[mORMot2 raw SQLite API]
 D --> F
 F --> G[(SQLite database)]
```

Only [mmigration.sqlite](../src/mmigration.sqlite.pas) depends on the raw SQLite and cryptographic primitives; [mmigration.types](../src/mmigration.types.pas) is a small DTO unit. The caller defines schema and SQL. Dependency direction is from application to component to mORMot2, not from domain objects to HTTP or ORM. The code does not establish a new database session or application service.

## 4. Patterns and engineering principles

| Concept | Where | Why |
|---|---|---|
| GRASP Creator | TMigrationRegistry.Add/Destroy | Registry knows and owns definitions |
| Information Expert | TDatabaseMigration and TMigrationRegistry | Definitions know SQL/hash; registry knows order |
| GRASP Controller / Pure Fabrication | TDatabaseMigrationManager | Coordinate a use case outside the business domain |
| Registry | Linear family-specific collection | Deterministic lookup; no global Singleton |
| Constructor injection | Manager.Create(Db, Registry, BuildId) | Externalizes database ownership and configuration |
| Immutable definition | Copied arrays/private fields/read-only properties | Prevent modification after registration |
| DTO | TDatabaseMigrationReport | Projection independent of GUI and transport |
| Transaction Script | Apply / per-step Execute | Explicit transactional operation sequence |
| Design by Contract | BeginWrite, Inspect, ValidateHistory, checks | Reject invalid context and validate durable state |
| Observer-like test probe | MM_NATIVE_TESTS callback | Deterministic instrumentation, not a runtime event bus |

SRP separates definition, catalog, orchestration, reports and caller policies. OCP allows addition of steps without changing the execution mechanism. Injection is not full backend-independent DIP: TSqlDataBase is a deliberate dependency. No artificial inheritance hierarchy for LSP or empty interfaces for ISP. The transaction boundary is analogous to a Unit of Work, but this is not Fowler's object change-tracking pattern. No Strategy, MGM/MVC or GoF Observer multi-subscriber claim without real participants. See [architecture](architecture.md).

## 5. Registry, identity and versioning

A registry specifies Family (ASCII token <=80), ApplicationId (>0), BaseVersion (>0), BaseManifest (stable nonempty definition string). Each migration has unique Id (ASCII token <=120, not prefixed baseline-), contiguous FromVersion/ToVersion, reviewed SQL statements and scalar checks. Each check must return integer 1; statements/checks are nonempty and contain no NUL. The manager seals the registry during construction. TargetVersion equals base version plus number of steps. A future database version or wrong application_id is rejected.

`BaseManifest` is not a digest of the live schema. Before Baseline the application validates its actual schema and data. A baseline can be made at a later known version when adoption is explicitly authorized; it does not fabricate earlier execution records. New applications can create a current schema and baseline it, while old databases upgrade from earlier validated versions.

## 6. Ledger and checksum protocol

The ledger is `main.SchemaMigration`, exact STRICT DDL, with fields ToVersion (PK), FromVersion, MigrationId (UNIQUE), DefinitionHash, AppliedAtUtc, DurationMs (>=0), BuildId; FromVersion <= ToVersion. One table and its unique autoindex are expected. Exact DDL, row storage types, ordered chain, IDs, checksums and metadata shape are validated. First row is an explicit baseline; subsequent rows are contiguous; last version equals user_version.

`Frame(s)` is decimal byte length, colon, then the original UTF-8 bytes. Concatenate frames, hash with SHA-256. Step protocol: Frame("sql-v1"), family, ID, from, to, statement count, statements in order, check count, checks in order. All values framed, counts/versions decimal. Baseline base hash: framed "baseline-v1", family, application ID, base version, manifest, exact ledger DDL. Final baseline hash: framed base hash, adopted version, then framed definition hashes for all steps covered by adoption. Do not normalize SQL whitespace, IDs or UTF-8 before hashing. The independent Python oracle implements the same protocol independently. See source for exact DDL, including whitespace. Hash mismatch detects inconsistency with known definitions, not an attacker controlling both DB and program. UTC/duration/build metadata are not part of step definition hash. DurationMs is recorded before commit and does not include full end-to-end migration time.

## 7. Transaction algorithm and contracts

```mermaid
sequenceDiagram
 participant C as Caller
 participant M as Manager
 participant R as Registry
 participant D as SQLite
 C->>C: Lease, backup, validate live schema
 C->>M: Baseline (only explicit adoption)
 C->>M: Apply
 loop Each step / final idle transaction
  M->>D: BEGIN IMMEDIATE
  M->>D: Inspect identity/version/ledger
  alt Pending
   M->>R: StepTo(current+1)
   M->>D: DDL / DML / scalar checks
   M->>D: integrity_check / foreign_key_check
   M->>D: RecordSuccess / user_version
   M->>D: Inspect again
  else No pending
   Note over M,D: No definition executed
  end
  alt Successful path
   M->>D: COMMIT
  else Exception with active transaction
   M->>D: ROLLBACK
   M-->>C: Propagate error
  end
 end
```

Preconditions: owned caller context, no active transaction, FK ON, synchronous FULL, serialized connection, correct VFS and stable SQL definitions. BeginWrite uses tbImmediate only after rejecting caller transaction, because mORMot TransactionBegin can discard an existing transaction. Each SQL statement must keep the transaction active; checks are read-only and return 1. Integrity, ledger and version update happen before commit. No automatic baseline in Apply. Existing valid history at target leads to no-op replay (still a short transaction). A chain is not one giant transaction; if v2 commits and v3 fails, v2 remains committed.

Invariants: identity constant, version monotonically increases one step at a time, history is consistent with definition chain, no published migration history changes, no partial step visible after successful rollback. Commit exception/unknown outcome requires reopen and verification. SQL is trusted; a malicious statement could bypass contracts. The engine is not an SQL sandbox. See [contracts](contracts.md).

## 8. Ownership and failure handling

Free manager first, registry and DB afterward. Use try/finally for each successful acquisition. Report managed arrays have normal Pascal value lifetime. Manager borrows both objects; registry owns steps; no ownership of filesystem or connection. The test callback is thread-local and compiled only with MM_NATIVE_TESTS. It must not issue SQL, mutate registry or DB, or serve as runtime callback. Measurement uses monotonic microseconds and preallocated sample buffer. Fail injection and probe are absent in ordinary build; gate audits symbols.

```mermaid
stateDiagram-v2
 [*] --> Unbaselined
 Unbaselined --> Ready: explicit verified baseline
 Ready --> Applying: pending migration
 Applying --> Ready: rollback current step
 Applying --> Ready: commit and more pending
 Applying --> Current: commit last step
 Ready --> Current: no pending steps
 Current --> Current: replay
 Applying --> Unknown: process death or uncertain result
 Unknown --> Ready: reopen, earlier valid version
 Unknown --> Current: reopen, committed version
```

Conceptual states, not a runtime FSM. If integrity/history checks fail, stop, do not auto-repair. Preserve DB/journal/WAL/SHM, coordinate all other writers, reopen and inspect. Restore from verified backup if needed. No deletion of sidecars and no downgrade by mutating user_version. [Recovery](recovery.md).

## 9. Concurrency and multiple databases

SQLite serializes writers to one database. Different database files can progress independently. Each worker should own its own connection and registry unless another sharing contract is explicitly tested. A caller must still manage lease, memory/IO budgets, maintenance and retries. No cross-file atomicity.

```mermaid
flowchart LR
 S[Application maintenance scheduler] --> W1[Worker 1 / Manager]
 S --> W2[Worker 2 / Manager]
 S --> W3[Worker N / Manager]
 W1 --> D1[(Customer 1)]
 W2 --> D2[(Customer 2)]
 W3 --> D3[(Customer N)]
```

At the verified mORMot2 pin, POSIX DBOpen chooses unix-excl for unencrypted files. It can hold an OS exclusive lock after access, preventing another process from opening/reading the same file. DBOpen may convert failure of its initial sqlite_master read to SQLITE_NOTADB. This error is not proof of corruption. Locking mode NORMAL does not change VFS. For the test requiring cooperating processes, use `file:fixture.sqlite3?mode=rw&vfs=unix` with SQLITE_OPEN_READWRITE or SQLITE_OPEN_URI. Validate and encode real paths, avoid mixing VFSs, never disable locking. BusyTimeout set after open does not fix a failed constructor. WAL is not multi-writer magic. See [mORMot2 integration](integration-mormot2.md) for verified source and SQLite documentation.

## 10. API and practical example

| Operation | Purpose |
|---|---|
| Registry.Create / Add / Seal | Configure immutable definitions |
| Manager.Create | Borrow resources and seal registry |
| Inspect | Current/target/pending/history flag, read-only |
| StatusJson | Pending plan and hashes |
| HistoryJson | Verified durable ledger |
| ReadReport | Typed DTO |
| Baseline | Explicit adoption |
| Apply | Upgrade and replay |

[Full API](api.md). Errors are currently exceptions; do not rely on diagnostic text as a stable public error-code API.

The [inventory project](../examples/common/mmigration.example.inventory.pas) creates a fresh v1 physical file with Item(ID,Name), validates the synthetic schema, adds Quantity at v2, creates a UNIQUE Name index at v3, prints plan/history, verifies replay. Simplified ownership excerpt:

```pascal
R := NewInventoryRegistry;
try
  // Only for the fresh synthetic file created by this example.
  UpgradeInventory('demo.sqlite3', R);
finally
  R.Free;
end;
```

Inside UpgradeInventory the caller configures FK/FULL, validates known schema and seed, creates manager, calls Inspect, explicitly Baseline, Apply, ReadReport and then Apply again; manager is freed before DB. The two-database example reuses registry sequentially across two separate physical files. Neither demo accepts arbitrary user files or overwrites existing databases. For actual integration validate the complete application schema, coordinate lease and backup before adoption. Build and run using README instructions.

## 11. Testing methodology

The original unit test already verified rollback after DDL, DML and false postcondition. Physical DB tests were added to verify real process boundaries, recovery and large volumes rather than replace unit tests.

| Level | Candidate coverage |
|---|---|
| Native | 6 original TSynTestCase methods, 6 added negative methods; HeapTrc |
| Physical integration | 2 journals, exact snapshots before failure, rollback, retry and replay |
| Crash | 16 deterministic SIGKILL checkpoints (8 per journal) |
| Dirty spill | 2 large crash cases, counter and sidecar observed |
| Volume/chain | 60 full benchmark runs, 4 negative/retry workloads |
| Concurrency | 12 full groups, 2/4/8 processes shared/independent |
| Reference | Optional 4 bidirectional physical cases |
| Ordinary build | 2 sample programs, no test hooks, symbol audit |

The independent oracle executes in a separate process, uses its own SQLite library, verifies complete row predicates, exact schema, version and ledger digests. It does not merely trust manager's output. Fault injection uses flushed marker + blocked stdin + SIGKILL + wait, no arbitrary delay. No HeapTrc requirement for killed processes. Inspect snapshot after first reopen before retry. Test on private synthetic files only. [Test matrix and gate](testing.md). Smoke is reduced coverage, full required before release.

## 12. Performance and complexity

Historical results on Linux x86_64 / Ryzen 9 6900HX, FPC 3.2.5, mORMot2 pinned, SQLite 3.51.3, FULL, 10000 cache pages, 128-byte payload. New standalone results pending.

| Rows | DELETE median | WAL median |
|---:|---:|---:|
| 1k | 19.597 ms | 6.299 ms |
| 10k | 35.472 ms | 24.162 ms |
| 100k | 169.436 ms | 197.965 ms |
| 1M | 1.541 s | 2.270 s |
| 5M | 7.612 s | 10.411 s |

At 5M: ALTER + UPDATE all rows + UNIQUE index + postcondition + integrity/FK + ledger + commit, peak RSS ~116 MiB. Main DB ~675→821 MiB. Approximately 657k / 480k migrated rows/s (not pure insert). Three samples; no p95/p99. 500-step chain: 2.871s DELETE / 0.850s WAL. Inspection rereads growing prefix; theoretical cumulative history cost can be quadratic in steps. Measured totals do not prove asymptotic complexity. No premature weakening of checks. Dirty spill: 39336/38847 spill counts at 1M rows with 64-page cache, rollback/retry verified. Eight independent 100k-row DBs: 233ms DELETE / 303ms WAL, one observation, 800k aggregate rows. Shared groups do less useful work; no equal-work speedup comparison. See [benchmark tables, phases and provenance](benchmarks.md).

The benchmark binary uses -O2 and conditional instrumentation but not HeapTrc; ordinary release demo has no hooks. Each phase uses monotonic microsecond timestamps, recorded in preallocated memory and printed after Apply. Process wall/CPU/RSS include startup/teardown; Apply excludes seed/oracle. Medians of separate phases need not sum to total median. Repeat on actual hardware with identical durability/cache/SQLite source ID. No production SLA.

## 13. Build, compatibility and qualification

See [README](../README.md) and [compatibility](compatibility.md). Scripts build four independent output directories: native HeapTrc tests, instrumented bench, basic and multi-db ordinary demo. Linux x86_64 first; FPC 3.2.5 and exact mORMot2 pin. Static profile requires supplied verified 3.51.3 source/object snapshot, no private paths; dynamic profile candidate uses pinned NOSQLITE3STATIC and a compatible SQLite >=3.51.3. No download, no automatic patch. Gate smoke/full creates private tar.xz, including error marker on ordinary failure. Optional reference gate tests old→new and new→old on identical synthetic definitions, comparing oracle snapshots and hashes. The extraction preserves SQL, framing and exact ledger DDL; source equality checked after reversing namespace/define/comments. Actual binary compatibility is not yet attested.

Before publication: execute clean clone gate and full suite; inspect all evidence, review independently, qualify Debian 13, demonstrate independent dynamic or public static dependency setup, validate reference compatibility and product integration separately, confirm license and inspect repository/history for private material. No untested Delphi/Windows claim. No source or binary redistribution of mORMot2 here.

## 14. Limitations and roadmap

No automatic schema diff/downgrade; no generic DBMS adapter; no cryptographic authenticity, SQL sandbox or permission system; no distributed transaction; no backup engine. Existing history is not proof of all live schema invariants. FULL setting and SIGKILL tests do not certify physical power-loss safety, storage cache failure or a crash inside COMMIT. Native-first recovery, concurrent worker crash, live backup/restore under stress, encrypted DB and network filesystems unqualified. Avoid API expansion until a concrete need and test exists.

Release criteria and independent review remain pending. Proposed alpha after evidence and owner approval; report community feedback on API, portability, SQLite integration and failure semantics. Contributions should preserve small scope, contracts and reproducibility.

## References

- [mORMot2 pinned source](https://github.com/synopse/mORMot2/tree/ead6470c0c4abba78c11ca8bc157e5cfee804972), [Synopse forum](https://synopse.info/forum/), [blog](https://blog.synopse.info/).
- SQLite official [transactions](https://sqlite.org/lang_transaction.html), [atomic commit](https://sqlite.org/atomiccommit.html), [WAL](https://sqlite.org/wal.html), [VFS](https://sqlite.org/vfs.html), [URI](https://sqlite.org/uri.html), [PRAGMA](https://sqlite.org/pragma.html).
- [Original schema-diff example by flydev](https://github.com/flydev-fr/mormot-migration): complementary approach, not code dependency.
- [Source review](review.md), [architecture](architecture.md), [contracts](contracts.md), [tests](testing.md), [historical benchmarks](benchmarks.md).

