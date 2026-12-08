# Inventory — independent Migration Manager consumer

A small Object Pascal console application using the migration engine as a Git submodule. The product owns its registry, schema and connection; the engine is compiled from its pinned source. No source copy, private snapshot, database server or ORM required.

## Build and run

Linux x86_64, FPC 3.2.5, mORMot2 official commit 18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff, matching native crypto/compression objects and dynamic SQLite 3.54.1. The build checks the recorded submodule gitlink and actual SHA. Other profiles are not qualified by this example.

```bash
git submodule update --init --recursive
export MORMOT_DIR=/absolute/path/to/mORMot2
export FPC_BIN="$(command -v fpc)"
bash scripts/gate.sh
```

The gate tests DELETE and WAL, each across separate process invocations: v1 baseline, v2 add quantity, v3 unique index, duplicate init rejection, actual uniqueness failure and rollback, repair and retry, history, replay and downgrade rejection. An independent Python SQLite oracle checks physical state, with HeapTrc for normal exits. It archives logs/JSON, not fixture databases. The default gate requires native and oracle SQLite source IDs to agree. No build downloads dependencies. The build of this consumer is diagnostic (HeapTrc), without component fault hooks.

For manual demonstration, use a fresh, private directory:

```bash
BIN="$PWD/build/bin/inventory"
DEMO="$(mktemp -d)"
cd "$DEMO"
"$BIN" init wal
"$BIN" status
"$BIN" upgrade 2
"$BIN" status
"$BIN" upgrade 3
"$BIN" history
"$BIN" upgrade 3
```

Do not use the example on real data. Only init creates/adopts a fresh synthetic v1 schema. It refuses to overwrite an existing database. Other commands require a matching identity and ledger. Do not run simultaneous commands on the same demo file. A failed initialization may leave a fixture; inspect or choose another fresh directory, never automatically delete unknown data.

The SQLite convenience manager owns its backend; the application owns the DB and registry and destroys the manager first. The core is independent of SQLite; PostgreSQL is not implemented. See the pinned component for contracts and license status. This sample is a development candidate, not yet tested on the user's toolchain.
