# Backend boundary — refactoring candidate

The pre-refactoring baseline is commit 94a1713457380159fe1fee22d3e8ad1d322d2194. This change is not yet compiled or qualified. SQLite remains the only implemented backend.

- `mormot.ext.migration.types`: report DTOs.
- `mormot.ext.migration.backend`: semantic persistence contract and streaming, caller-owned ledger reader.
- `mormot.ext.migration`: immutable definitions, registry and transaction orchestration; no concrete SQLite units.
- `mormot.ext.migration.sqlite`: SQLite adapter, exact legacy DDL, convenience registry and manager.
- `mmigration.sqlite` and `mmigration.types`: pre-release compatibility names for SQLite callers. Test probe configuration now belongs to the individual manager instance and is compiled only with MM_NATIVE_TESTS.

The generic manager borrows the backend and sealed registry. The SQLite convenience manager owns its adapter, but borrows the database and registry. The caller must free the manager before registry/database, and holds exclusive connection use. A history reader belongs to the caller of OpenHistory and must be freed before mutation. The reader streams ordered, type-checked rows; no materialized history array is introduced in the per-step validation path.

The registry takes a backend ledger identity; the SQLite registry supplies the exact old HISTORY_DDL byte string. Hash framing, baseline IDs, JSON fields, SQL checks, transaction boundaries, schema and version validation remain unchanged by design. Backend and registry must agree on ledger identity before the registry is sealed. No general SQL translation or PostgreSQL support is claimed. A PostgreSQL backend must independently implement the same transactional semantics and provide its own ledger identity.

GRASP Controller: manager coordinates; Information Expert: registry and definitions own version/hash information; Protected Variations and Polymorphism: backend isolates engine-specific operations; Creator: SQLite convenience manager owns adapter; Design by Contract: exact ledger, lease and transaction guarantees remain mandatory. No service locator or global test hooks.

Validation required: native suites, original physical oracle, crash matrix, compatibility with saved baseline, stress/benchmarks and static analysis. No release or integration into product repositories until qualified and reviewed. Existing historical documentation refers to the extracted baseline unless explicitly updated.
