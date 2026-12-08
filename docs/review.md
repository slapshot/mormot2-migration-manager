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

No change to the original application's repository. Full and standalone compatibility campaigns passed (see [MM-02](evidence-MM-02.md)); Original product compatibility passed in MM-04 (see README); Debian 13 and independent review remain required. Do not treat 2024 product assertions as library assertions. No source-level claim of Delphi support until tested.
