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

## Status and license

No release, tag or publication has been approved. Independent review, original product compatibility, Debian 13 and license selection are pending. [License status](LICENSE-PENDING.md). This is not an official Synopse project; mORMot2 is an external dependency, governed by its own license.
