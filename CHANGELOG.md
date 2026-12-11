# Changelog

## MM-04-QA — Native test completeness (2026-12-11)

- Harden the native test-result preflight and exercise negative gate checks.
- Full standalone and downstream product qualification passed; preserve exact qualified source tree.
- Add conservative Pascal token checker and formatter runbook; bulk formatting deferred.
- Clarify native mORMot2 testing versus independent Python oracles in bilingual documentation.
- No Pascal source or migration behavior changes. [Evidence](docs/evidence-MM-04-QA.md).

## Licensing and MM-04 adoption — 2026-12-08

- Adopt upstream-style MPL/GPL/LGPL tri-license, Free Pascal linking exception, and GPL 3.0 documentation license.
- Record qualified application integration, historical ledger compatibility and GUI smoke.
- Documentation/license change only; no migration engine behavior changes.

## MM-03 — Namespace cleanup and independent consumer (2026-12-08)

- Remove unused pre-release compatibility units; use canonical `mormot.ext.migration.*` names only.
- No migration algorithm, ledger format, hash framing or transaction changes. Independent consumer gate passed on DELETE and WAL; 19/19 zero-leak exits. [Evidence](docs/evidence-MM-03.md).

## MM-02 — SQLite foundation milestone (2026-12-08)

- Isolate core from SQLite using semantic backend contract and streaming ledger reader.
- Adopt `mormot.ext.migration.*` namespace, preserve pre-release SQLite aliases.
- Move fault hooks to individual manager instances, test builds only.
- Qualify 113 assertions, 78 stress scenarios, 4 standalone compatibility cases and 40 A/B workloads.
- Update BOM, UML, contracts and bilingual documentation.
- Internal milestone; PostgreSQL, independent review, Debian 13, product integration and licensing remain.

[Qualification evidence](docs/evidence-MM-02.md).

## Earlier standalone extraction

- Extract versioned SQLite migration engine and DTOs.
- Port native, physical-DB, crash and performance tests; qualify standalone baseline 94a1713.
