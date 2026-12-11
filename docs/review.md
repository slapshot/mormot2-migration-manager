# Extraction review — preliminary source inspection

This is an author-side static review, not independent review or execution. The original implementation was exercised by native tests, physical-DB oracle, SIGKILL and volume/concurrency campaigns. Extraction invalidates any automatic claim of qualification.

| ID | Risk | Disposition before release |
|---|---|---|
| R01 | Caller has active transaction; mORMot TransactionBegin may roll it back | Preserve explicit precondition; existing native test |
| R02 | SQL/checks could control transactions or mutate state | Trusted reviewed SQL contract, not sandbox; do not accept user input |
| R03 | Baseline manifest is definition, not live schema fingerprint | Caller validates schema; explicit baseline only |
| R04 | Inspect and reports are multiple reads, potentially inconsistent under external writer | Exclusive/cooperative maintenance access required; review snapshot semantics |
| R05 | Repeated history validation grows with chain length | Preserve checks; measure before refactoring |
| R06 | POSIX DBOpen uses unix-excl by default; NOTADB may mask lock error | Document URI vfs=unix for multiprocess and no mixed VFS; race test |
| R07 | Commit/rollback exception and uncertain durability | Reopen and inspect; crash tests not power-loss proof; independent review |
| R08 | Public use of static dependency built against different SQLite revision | Fail closed at build/gate; version + source ID + provenance; no unqualified WAL race |
| R09 | Report string encoding, prepared statement lifetime and exception paths | Preserve code; independent review plus native and integration checks |
| R10 | Hooks accidentally in release | Separate outputs and macro; symbol audit in gate |
| R11 | Public licensing and attribution | Tri-license selected by owner on 2026-12-08; attribution audit remains part of release review |
| R12 | Compatibility after unit relocation | Exact engine source comparison after normalizing names/comments, independent hash oracle, old/new physical DB test |

MM-02 passed the full standalone gate with 113 assertions and standalone reference compatibility. MM-04 separately qualified integration with the original product and recorded 2,029 native product assertions. Debian 13 and independent review remain open. [MM-02 evidence](evidence-MM-02.md) · [Qualification status](../README.md#qualification-status)
