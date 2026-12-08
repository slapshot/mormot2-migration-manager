# Architecture and design contract

**Historical extracted baseline (94a1713).** For the refactored candidate, see [Backend boundary](backend-boundary.md). The diagrams below describe the pre-refactoring design.

Status: extraction candidate, not qualified. The design is intentionally small; the database engine is SQLite and the API takes a mORMot2 TSqlDataBase. It does not abstract over arbitrary DBMSs.

## Business object model

| Object | Responsibility | Lifetime |
|---|---|---|
| TDatabaseMigration | Immutable ID, from/to version, SQL and checks, definition hash | Owned by registry |
| TMigrationRegistry | Linear version chain, family/application identity, baseline digest | Owned by caller; sealed on manager creation |
| TDatabaseMigrationManager | Coordinate validation, execution, ledger and transaction | Borrows registry and database |
| TDatabaseMigrationReport | Read-only projection of plan and history | Value record, managed arrays |
| TSqlDataBase | SQLite connection and transaction primitives | Owned and configured by caller |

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
 class TSqlDataBase
 class TDatabaseMigrationReport
 TMigrationRegistry "1" *-- "0..*" TDatabaseMigration : owns
 TDatabaseMigrationManager --> TMigrationRegistry : borrows
 TDatabaseMigrationManager --> TSqlDataBase : borrows
 TDatabaseMigrationManager ..> TDatabaseMigrationReport : returns
```

```mermaid
sequenceDiagram
 participant C as Caller
 participant M as Manager
 participant R as Registry
 participant D as SQLite connection
 C->>C: Lease, backup, validate schema
 C->>M: Baseline (explicit, when needed)
 C->>M: Apply
 loop One transaction per step
  M->>D: BEGIN IMMEDIATE
  M->>D: Inspect identity, version, history
  M->>R: StepTo(current+1)
  M->>D: Execute SQL and checks
  alt Valid
   M->>D: Integrity and FK checks
   M->>D: Ledger + user_version + Inspect
   M->>D: COMMIT
  else Exception with active transaction
   M->>D: ROLLBACK
   M-->>C: Propagate error
  end
 end
 M-->>C: Return after no pending steps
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

| Concept | Actual implementation | Boundary |
|---|---|---|
| GRASP Creator | Registry creates and frees migration definitions | No global factory |
| Information Expert | Definition stores its SQL/hash; registry knows ordered steps | Manager validates ledger |
| Pure Fabrication / Controller | Manager coordinates persistence use case | No domain or UI |
| Registry | Explicit ordered collection, sealed | Not Singleton |
| Constructor injection | Borrowed DB and registry | Not a DBMS abstraction |
| DTO | Typed report | No view coupling |
| Immutable definition | Private copied arrays and read-only properties | Not a claim of DDD value-object equality |
| Transaction Script | Explicit per-step workflow | Not a change-tracking Unit of Work |
| Observer-like probe | Single synchronous thread-local test callback | Not a runtime event bus or multi-subscriber GoF Observer |
| Design by Contract | Preconditions, checks, version and ledger invariants | Trusted SQL only |

SRP separates definitions, orchestration, reports and caller policies. OCP applies to adding new migration definitions without editing execution code. Dependency injection does not imply full DIP with respect to the concrete SQLite backend. No inheritance hierarchy invented to demonstrate LSP, no gratuitous interfaces for ISP. MGM/MVC, Strategy, Repository and Template Method are not claimed here.

## Contracts

The caller must validate identity and live schema before explicit baseline, set FK ON and synchronous FULL, serialize the connection, coordinate all other writers/maintenance, and manage backup and recovery. No arbitrary SQL input: one reviewed statement per entry; checks must be scalar read-only expressions returning integer 1; prohibit transaction control, ATTACH, VACUUM and configuration changes. The engine is not an SQL sandbox. History hashes are not signatures. No automatic rollback of committed versions; restore from backup is external. Sealed registry concurrent sharing is not qualified. Use independent registry/connection per worker unless separately verified.
