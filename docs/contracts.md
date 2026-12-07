# Contracts and invariants

## Before creation and Apply

- Connection and registry are non-nil; the build ID is an ASCII token (1–120 chars, letters/digits/hyphen/underscore/dot). Family is limited to 80 chars. Migration IDs cannot begin with `baseline-`. Application ID and base version are positive. Each step is exactly from target to target+1, IDs unique. Each definition has nonempty statements and checks, no embedded NUL. The registry copies arrays and is sealed by manager creation.
- The caller owns the DB and registry and serializes access for the entire operation, including Inspect/ReadReport. No active caller transaction. Write operations require foreign_keys=ON and synchronous=FULL (numeric 2). The caller sets both and coordinates other writers, backup and maintenance. Cache coherence is external; disable result cache with external writers.
- Statements/checks are trusted, reviewed definitions. Checks return one scalar integer 1; must not mutate data. Do not use COMMIT, ROLLBACK, BEGIN, SAVEPOINT, ATTACH, DETACH, VACUUM or configuration PRAGMAs. These are semantic preconditions, not a parser/security sandbox. No user-supplied SQL.
- The caller must explicitly verify the live application schema, data and identity before Baseline. The manifest is a stable definition string, not a schema fingerprint. The manager does not create initial application tables or infer a schema.

## Durable invariants

The ledger lives in main.SchemaMigration. It uses exact STRICT DDL, unique MigrationId, ordered versions, first row a baseline, contiguous subsequent steps, version equal to the last row, matching ID/hash, nonnegative duration, safe build token and canonical UTC timestamp shape. Baseline at a later known version hashes all covered definitions but does not fabricate historical executions. Inspect rejects incompatible family/version and invalid existing history; it does not validate all application schema invariants.

Apply requires explicit history. One transaction per step: begin immediate, inspect, execute SQL and checks, integrity and FK checks, record ledger, update user_version, inspect again, commit. If an exception occurs with transaction active, attempt rollback and propagate. Earlier committed steps remain. The no-pending path still begins and commits a short transaction. Never infer absence of side effects after an uncertain result: close safely, reopen, inspect, reconcile before retry.

## Caller responsibilities

Backup/restore, schema bootstrap, selection of journal and VFS, file access/URI encoding, locking, authorization, retries and operator decisions are outside the engine. A rollback of an uncommitted step is not a downgrade of a committed migration. The ledger detects mismatch against trusted definitions, not an attacker who can rewrite database and trusted executable. No distributed transaction or concurrent sharing of a connection.
