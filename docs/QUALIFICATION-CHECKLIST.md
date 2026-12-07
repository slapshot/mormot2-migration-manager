# Qualification checklist / checklist di qualifica

- [x] Design, BOM/UML, contract and preliminary author review.
- [x] Engine relocated; only namespaces/test macro/comments changed.
- [x] Original native and independent test protocols ported.
- [x] Additional negative contract cases, reference compatibility, build and examples authored.
- [x] English and Italian technical manuals.
- [ ] Compile all four targets on Omarchy and inspect warnings.
- [ ] Smoke gate: 12 native methods, original + new assertion counts, HeapTrc, A/B, 18 stress scenarios, 2 examples, symbol audit.
- [ ] Four reference compatibility cases, with original trusted runner and same SQLite source ID.
- [ ] Full gate: 78 stress scenarios on a single standalone revision; compare historical results.
- [ ] Independent Codex review and remediation.
- [ ] Debian 13 build and gate; independent dynamic/public dependency route.
- [ ] Product integration separately, with actual product registry and fixtures.
- [ ] License and publication review; no public tag or forum post until approved.

The checked boxes indicate authored/inspected artifacts, not successful compilation or tests. Keep smoke/full archives and commit SHA. Review warnings, test count, actual SQLite version/source, binary hashes, fixture cleanup, and leaks. If a failure occurs, diagnose first native error, preserve evidence and rerun appropriate gate. No production DBs.
