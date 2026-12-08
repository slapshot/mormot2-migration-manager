# API reference

Canonical units: `mormot.ext.migration.sqlite`, `mormot.ext.migration`, `mormot.ext.migration.types`, and `mormot.ext.migration.backend`. Use `TSqliteMigrationRegistry` and `TSqliteMigrationManager` for SQLite. The table and example below use the original names, available through the compatibility units `mmigration.sqlite` and `mmigration.types`. See [Backend boundary](backend-boundary.md) for generic construction and ownership. The MM-02 qualified SQLite API uses the convenience types above; the old names are aliases.

| Type / method | Contract |
|---|---|
| TMigrationRegistry.Create(Family, ApplicationId, BaseVersion, BaseManifest) | Create a family-specific registry; caller owns it |
| Add(Id, FromVersion, ToVersion, Statements, Checks) | Append contiguous immutable definition; copies arrays; each check returns integer 1 |
| Seal | Freeze the registry; manager also calls Seal |
| TargetVersion | Base version + number of steps |
| TDatabaseMigrationManager.Create(Db, Registry, BuildId) | Borrow DB and registry, reject active transaction, seal registry |
| Inspect: TMigrationStatus | Read identity/version/history; returns CurrentVersion, TargetVersion, Pending, HasHistory |
| StatusJson: RawUtf8 | Plan with family, currentVersion, targetVersion, hasHistory, pending and migrations (id/from/to/sha256) |
| HistoryJson: RawUtf8 | Verified history (id/from/to/sha256/appliedAtUtc/durationMs/buildId) |
| ReadReport: TDatabaseMigrationReport | Typed report with pending Steps and History arrays |
| Baseline | Explicit adoption of caller-validated known version; checks integrity, records baseline if no history |
| Apply | Upgrade to target; one atomic transaction per step; no implicit baseline |

TDatabaseMigration definitions are registry-owned. Their properties Id, DefinitionHash, FromVersion and ToVersion are read-only; constructor is private to the core unit; execution is coordinated by the manager. Do not free steps manually.

Report DTO: TMigrationStepInfo (Id, DefinitionHash, FromVersion, ToVersion), TMigrationHistoryEntry (Step, AppliedAtUtc, BuildId, DurationMs), TDatabaseMigrationReport (CurrentVersion, TargetVersion, Pending, HasHistory, Steps, History). Managed strings/arrays; no connection or raw SQL in the report. Status and history JSON are built from validated tokens; no general-purpose JSON serialization API is promised.

Exceptions: the current implementation raises ordinary Exception for contract violations and propagates SQLite exceptions. Error strings are diagnostic, not yet a stable programmatic error-code API. The caller must not classify every exception as retryable. Inspect after an uncertain commit; reject history mismatch. See [contracts](contracts.md).

```pascal
R := TMigrationRegistry.Create('inventory', 1234567, 1, 'inventory-base-v1');
try
  R.Add('stock', 1, 2,
    ['ALTER TABLE Item ADD COLUMN Quantity INTEGER NOT NULL DEFAULT 0',
     'UPDATE Item SET Quantity=10 WHERE ID=1'],
    ['SELECT count(*)=1 FROM Item WHERE ID=1 AND Quantity=10']);
  M := TDatabaseMigrationManager.Create(Db, R, 'build-1');
  try
    // Db is already configured and schema validated by the caller.
    M.Baseline; // explicitly authorized, caller-validated fresh fixture
    M.Apply;
  finally M.Free; end;
finally R.Free; end;
```

The fragment illustrates ownership, not a generic adoption policy. In production do not baseline automatically on absence of history. Use the complete [example](../examples/common/mmigration.example.inventory.pas) for a freshly created synthetic DB.
