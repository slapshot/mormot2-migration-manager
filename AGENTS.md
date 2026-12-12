# Contributor and agent instructions

Read [technical manual](docs/TECHNICAL-MANUAL.md), [design](docs/architecture.md), [review](docs/review.md) and [qualification](docs/testing.md) before touching code. English is canonical; keep Italian documentation synchronized. This is an independent, pre-release SQLite migration library using mORMot2.

- Preserve the exact ledger schema, SQL/check byte framing, SHA-256, baseline IDs and transaction semantics. Never edit released migration definitions. New behavior requires explicit contract, test and decision.
- The caller owns database opening, backups, maintenance lease and connection lifetime. Do not mix VFS on the same live file; no implicit downgrade, schema adoption or distributed transaction.
- Native tests use TSynTestCase / TSynTestsLogged; independent process oracle is complementary. All fixtures synthetic, owned and private. Never test on existing user databases.
- Keep fault probes instance-local and behind MM_NATIVE_TESTS. Core units must not import SQLite; use the semantic backend contract. Separate debug/HeapTrc, instrumented benchmark and ordinary release builds. Never relax FULL or foreign keys to improve numbers.
- Record actual compiler, dependency, SQLite source ID, binary digest, exit code and archive. No PASS or compatibility claim before evidence. No p99 from three samples.
- Do not vendor third-party binaries, introduce new dependencies, publish or choose a license without owner approval. Do not add product-specific code or private links. Review independently before release.


## Shared Object Pascal standards (v0.2)

Before editing Object Pascal read [FORMATTING](docs/standards/FORMATTING.md) and [NAMING](docs/standards/NAMING.md); consult the relevant OOP, implementation, mORMot2, testing and documentation standards only on demand. See [source revision](docs/standards/SOURCE.md). Existing approved project contracts, ADRs, compiler profiles, conventions and mandatory gates take precedence. Apply the rules from the start to new code; no cosmetic refactoring or mechanical renaming. At task completion, if available, run `op-format-check` only on new or edited owned Pascal files. The check is advisory; do not reformat unrelated, dependency, historical fixture or concurrently edited files. Apply a reviewed diff only with explicit authorization, then compile and run normal tests. If the formatter is unavailable or blocked, report it without installing tools or blocking unrelated work. Written standards outrank JCF output. See [ADOPTION.md](docs/standards/ADOPTION.md).
