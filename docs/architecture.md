# Architecture and design contract — MM-02

SQLite foundation milestone. See [qualification evidence](evidence-MM-02.md) and [backend contract](backend-boundary.md).

## Business object model

| Object | Responsibility | Lifetime |
|---|---|---|
| TDatabaseMigration | Immutable SQL/check definitions and hash | Registry-owned |
| TMigrationRegistry | Family identity, ordered chain, baseline digest, ledger identity | Caller-owned, sealed |
| TDatabaseMigrationManager | Coordinate validation, execution, ledger and transaction | Borrows backend and registry |
| TMigrationBackend | Semantic persistence contract | Caller-owned unless convenience manager owns it |
| TSqliteMigrationBackend | SQLite operations and exact ledger DDL | Borrows connection |
| TMigrationHistoryReader | Ordered typed streaming ledger | Owned by caller of OpenHistory |
| TSqliteMigrationManager | SQLite convenience construction | Owns adapter, borrows DB/registry |
| TDatabaseMigrationReport | Read-only projection | Managed value record |

```mermaid
classDiagram
 class TDatabaseMigration {
   +Id
   +DefinitionHash
   +FromVersion
   +ToVersion
 }
 class TMigrationRegistry {
   +Add()
   +Seal()
   +TargetVersion
 }
 class TDatabaseMigrationManager {
   +Inspect()
   +Baseline()
   +Apply()
   +ReadReport()
   +StatusJson()
   +HistoryJson()
 }
 class TMigrationBackend {
   <<abstract>>
   +LedgerIdentity()
   +BeginWrite()
   +CommitWrite()
   +RollbackWrite()
   +OpenHistory()
   +RecordSuccess()
 }
 class TMigrationHistoryReader {
   <<abstract>>
   +Next()
 }
 class TSqliteMigrationBackend
 class TSqliteMigrationHistoryReader
 class TSqliteMigrationRegistry
 class TSqliteMigrationManager
 class TSqlDataBase
 class TDatabaseMigrationReport
 TMigrationRegistry "1" *-- "0..*" TDatabaseMigration : owns
 TDatabaseMigrationManager --> TMigrationRegistry : borrows
 TDatabaseMigrationManager --> TMigrationBackend : borrows
 TDatabaseMigrationManager ..> TDatabaseMigrationReport : returns
 TMigrationBackend ..> TMigrationHistoryReader : creates
 TMigrationBackend <|-- TSqliteMigrationBackend
 TMigrationHistoryReader <|-- TSqliteMigrationHistoryReader
 TMigrationRegistry <|-- TSqliteMigrationRegistry
 TDatabaseMigrationManager <|-- TSqliteMigrationManager
 TSqliteMigrationManager *-- TSqliteMigrationBackend : owns
 TSqliteMigrationBackend --> TSqlDataBase : borrows
```

```mermaid
flowchart TD
 A[Application / lease / backups] --> S[SQLite convenience API]
 S --> C[Migration core]
 S --> B[SQLite adapter]
 C --> P[Abstract backend contract]
 C --> R[Report DTOs]
 B --> P
 B --> D[mORMot2 raw SQLite]
 A --> D
 D --> F[(Database)]
```

## Transaction collaboration

```mermaid
sequenceDiagram
 participant C as Caller
 participant M as Core manager
 participant R as Registry
 participant B as Backend contract
 participant D as SQLite connection
 C->>C: Lease, backup, validate schema
 C->>M: Baseline (explicit adoption)
 C->>M: Apply
 loop One step or terminal idle transaction
  M->>B: BeginWrite
  B->>D: BEGIN IMMEDIATE
  M->>B: Inspect identity, version, history
  alt Pending
   M->>R: StepTo(current+1)
   M->>B: ExecuteStatement / CheckStatement
   M->>B: CheckIntegrity
   M->>B: RecordSuccess / SetVersion
   M->>B: Inspect again
  else No pending
   Note over M,B: No definition executed
  end
  alt Success
   M->>B: CommitWrite
   B->>D: COMMIT
  else Exception with active transaction
   M->>B: RollbackWrite
   B->>D: ROLLBACK
   M-->>C: Propagate error
  end
 end
```

```mermaid
stateDiagram-v2
 [*] --> Unbaselined
 Unbaselined --> Ready: explicit verified baseline
 Ready --> Applying: pending step
 Applying --> Ready: rollback of current step
 Applying --> Ready: commit and more pending
 Applying --> Current: commit last step
 Ready --> Current: no pending steps
 Current --> Current: replay
 Applying --> Unknown: process death or uncertain result
 Unknown --> Ready: reopen and validate old version
 Unknown --> Current: reopen and validate committed version
```

These are conceptual states, not a runtime state-machine class. Inspect rejects incompatible identity/version/history rather than repairing them. A completed step is not rolled back when a later step fails.


## Patterns and principles

GRASP Creator: registry owns definitions; convenience manager owns adapter. Information Expert: registry knows version/hash chain; adapter knows SQLite representation. Controller: core coordinates migrations. Protected Variations and Polymorphism/Strategy: semantic backend boundary. DIP: core depends on abstract backend, not SQLite. DTO: report independent of UI. Design by Contract: lease, transaction, schema, version and ledger invariants. Test probes are instance-local and test-build-only. No Singleton, event bus or generic SQL translation. PostgreSQL is not implemented.

## Contracts

The caller must validate identity and live schema before explicit baseline, set FK ON and synchronous FULL, serialize the connection, coordinate all other writers/maintenance, and manage backup and recovery. No arbitrary SQL input: one reviewed statement per entry; checks must be scalar read-only expressions returning integer 1; prohibit transaction control, ATTACH, VACUUM and configuration changes. The engine is not an SQL sandbox. History hashes are not signatures. No automatic rollback of committed versions; restore from backup is external. Sealed registry concurrent sharing is not qualified. Use independent registry/connection per worker unless separately verified.

