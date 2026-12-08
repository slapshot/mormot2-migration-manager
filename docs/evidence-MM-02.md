# MM-02 — SQLite foundation milestone (2026-12-08)

Qualified source revision: `0a89abb6780209462867dbedf9cb7c87c69a80a6` (refactoring baseline). Documentation-only descendants are not new binary qualifications.

Environment: Omarchy Linux 7.2.15-1 x86_64; FPC 3.2.5; official mORMot2 `18b2c4628cd520324a22d1b39a57f7cdd1c9d0ff`; dynamic SQLite 3.54.1, source ID `2026-10-16 14:45:20 555e07ef33f69a0957d24d8e555b702464a131d6f1607f4c3c1e4551e8e6alt1`.

## Full gate

113/113 native assertions (56 original + 57 contracts; 31.57 ms for the two case totals), four targets built, two examples, release symbol audit, two physical oracle profiles, 16 SIGKILL points, four bidirectional standalone compatibility cases, 64 workloads (including failures), two dirty-spill crashes, 12 races = 78 stress scenarios. 73 HeapTrc reports with zero unfreed blocks; process-kill cases are not normal leak checks. Reference is standalone 94a1713 with same SQLite source ID, NOT the original product runner. No power-loss guarantee.

- MM-02-full.tar.xz SHA256: `d01d74b1cfbccd0835b6b7fe920608d9d76f366274d86b456e0544067e58cc89`
- Native candidate SHA256: `9c13ddab2e99cb67cc6bd2282dc9bec943cafc52d3809e1310a596d1b8d02df7`
- Native reference SHA256: `242eb84cbeb252a3203c5c1a5b0d23f4edb5a1e69e1c3472fe30f440d32067e0`

## A/B performance

40 verified workloads; five samples per implementation and scenario, alternated order. Median apply time in ms:

| Journal / steps | 94a1713 | 0a89abb | Change |
|---|---:|---:|---:|
| DELETE 10 | 50.633 | 50.982 | +0.69% |
| DELETE 50 | 263.061 | 264.034 | +0.37% |
| WAL 100 | 157.246 | 153.328 | -2.49% |
| WAL 500 | 862.884 | 870.888 | +0.93% |

No material median regression observed in these scenarios; five samples do not establish statistical equivalence or p99. Full-run I/O variability is not proven causal. Full refactored 5M-row workload medians: DELETE 7.828435 s, WAL 10.210185 s.

MM-02B.tar.xz SHA256: `209af2beed22af8cee14cb50cdd5af841507e4350f0e6900a5930ecd754ec2d4`. Raw evidence remains with the operator; only summary and digests versioned.

## Scope

Internal development milestone, SQLite only. No official Synopse endorsement, release/tag, license approval, PostgreSQL, Debian 13, independent review or product integration claimed. Next: independent external-consumer example, then a separately qualified product integration, including the original product ledger/registry and disposable databases. PostgreSQL follows as separate backend work.
