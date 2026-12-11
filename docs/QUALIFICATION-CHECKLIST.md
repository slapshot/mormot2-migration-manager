# Qualification checklist / checklist di qualifica

- [x] Extraction and baseline standalone qualification (94a1713).
- [x] Backend isolation, namespace, BOM/UML, English/Italian docs.
- [x] Four targets compiled on Omarchy, full native and physical gate (113 assertions, 78 stress scenarios).
- [x] Four bidirectional standalone compatibility cases with identical SQLite source ID.
- [x] A/B performance comparison: 40 verified workloads.
- [x] MM-04-QA: native method completeness, negative gate checks, full standalone and downstream regression ([evidence](evidence-MM-04-QA.md)).
- [ ] Select community-aligned formatter profile; qualify formatting separately.
- [ ] Independent review and remediation.
- [x] Standalone external-consumer project, [MM-03 evidence](evidence-MM-03.md).
- [x] Original product registry compatibility and isolated product integration (MM-04; see README qualification status).
- [ ] Debian 13 and other build profiles.
- [ ] PostgreSQL implementation and its own qualification.
- [x] Owner-approved tri-license and documentation license; see [LICENSE](../LICENSE.md).
- [ ] Formal versioned release approval and final publication audit.

Evidence: [MM-02 milestone](evidence-MM-02.md). Internal milestone only; no production DBs or public tag implied.
