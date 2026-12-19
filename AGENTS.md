# Contributor and agent instructions

Read [technical manual](docs/TECHNICAL-MANUAL.md), [design](docs/architecture.md), [review](docs/review.md) and [qualification](docs/testing.md) before touching code. English is canonical; keep Italian documentation synchronized. This is an independent, pre-release SQLite migration library using mORMot2.

- Preserve the exact ledger schema, SQL/check byte framing, SHA-256, baseline IDs and transaction semantics. Never edit released migration definitions. New behavior requires explicit contract, test and decision.
- The caller owns database opening, backups, maintenance lease and connection lifetime. Do not mix VFS on the same live file; no implicit downgrade, schema adoption or distributed transaction.
- Native tests use TSynTestCase / TSynTestsLogged; independent process oracle is complementary. All fixtures synthetic, owned and private. Never test on existing user databases.
- Keep fault probes instance-local and behind MM_NATIVE_TESTS. Core units must not import SQLite; use the semantic backend contract. Separate debug/HeapTrc, instrumented benchmark and ordinary release builds. Never relax FULL or foreign keys to improve numbers.
- Record actual compiler, dependency, SQLite source ID, binary digest, exit code and archive. No PASS or compatibility claim before evidence. No p99 from three samples.
- Do not vendor third-party binaries, introduce new dependencies, publish or choose a license without owner approval. Do not add product-specific code or private links. Review independently before release.

## Object Pascal formatting

- Follow the mORMot2 coding style in production code, tests, fixtures, examples and tools: two-space indentation, `begin` and `end` on separate lines, never inline with a routine header or `then`, `else`, or `do`. Write one executable statement per line and separate routine implementations with a blank line.
- Formatting-only changes must preserve Pascal tokens, literals, comments, directives, encoding and line endings. Review the diff, compile and run the relevant regression tests; avoid indiscriminate regex rewrites.
