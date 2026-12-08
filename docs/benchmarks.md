# Experimental baseline and reproducibility

**Historical evidence, measured on the original engine on 7 December 2026. These are not measurements of the extracted library.** The original full run passed all 64 serial workload/failure cases and two spill crashes, but stopped at the first shared-file race. The corrected VFS runner passed 12/12 races in a separate run. For the subsequent full standalone and refactored A/B campaign see [MM-02 evidence](evidence-MM-02.md).

Environment: Linux x86_64 / Omarchy, Ryzen 9 6900HX (16 logical CPUs), FPC 3.2.5, mORMot2 2.4.18232 pinned ead6470c0c4abba78c11ca8bc157e5cfee804972, native SQLite 3.51.3, source ID `2026-03-13 10:38:09 737ae4a34738ffa0c3ff7f9bb18df914dd1cad163f28fd6b6e114a344fe6d618`. Independent oracle Python 3.14.9 / SQLite 3.54.1. No DBMS comparison. Workload synthetic.

## Volume (median of three independent fixtures)

| Rows | DELETE ms | WAL ms |
|---:|---:|---:|
| 1,000 | 19.597 | 6.299 |
| 10,000 | 35.472 | 24.162 |
| 100,000 | 169.436 | 197.965 |
| 1,000,000 | 1541.231 | 2270.131 |
| 5,000,000 | 7612.188 | 10410.809 |

Each row has 128-byte payload. ALTER ADD COLUMN, update every row, CREATE UNIQUE INDEX, postcondition, full integrity/FK checks, ledger/version, commit. FULL durability setting; 4096-byte pages and 10000-page cache. At 5M, main DB grows from about 675 to 821 MiB. Peak RSS median 118564/119428 KiB (about 116 MiB); ~656841/480270 migrated rows per second (DELETE/WAL). This is aggregate workload throughput, not insert speed. Apply includes terminal no-op transaction; seed and oracle excluded. Min/median/max at 5M: DELETE 7.512/7.612/8.721 s; WAL 9.913/10.411/10.415 s. No p95/p99 from three samples.

| Phase median, 5M | DELETE | WAL |
|---|---:|---:|
| ALTER | 162 µs | 96 µs |
| UPDATE | 4.490327 s | 5.531433 s |
| CREATE INDEX | 1.136959 s | 1.460610 s |
| Postconditions | 0.180932 s | 0.182236 s |
| Integrity/FK | 1.588747 s | 1.791232 s |
| Ledger | 105 µs | 44 µs |
| Commit | 0.207486 s | 1.337107 s |

Independent medians per phase do not necessarily sum to median total. Integrity checking has measurable cost; no reason to remove it. Different workloads may prefer different journal settings.

## Chain (three rows, median of three)

| Steps | DELETE ms | WAL ms |
|---:|---:|---:|
| 1 | 5.514 | 19.590 |
| 10 | 46.592 | 13.917 |
| 50 | 255.324 | 63.916 |
| 100 | 508.497 | 144.356 |
| 500 | 2871.355 | 850.165 |

History inspection cost grows with chain length. Validation rereads the full committed prefix twice per step; potential cumulative quadratic component, not a proof of overall O(n²). 500-step total Inspect medians 100269+92535 µs DELETE and 70502+65105 µs WAL. Commit dominates DELETE chain. Preserve correctness before profiling changes.

## Crash and dirty spill

16 small physical DB crashes: 14 pre-commit states exactly restored, two committed v2 states survive. Two 1M-row crash cases with 64-page cache: 39336 and 38847 spill counts for DELETE/WAL, nonempty journal/WAL, exact rollback, successful retry/replay. These are counters, not necessarily distinct pages. Process death is not power failure or crash inside COMMIT.

## Concurrency (one sample per group)

100k rows per DB. Shared workers: exactly one migration commits, others inspect latest history. Independent files: each worker migrates one DB. Times from release barrier to completion/drain; exclude startup/open/seed/oracle.

| Workers | DELETE shared ms | WAL shared ms | DELETE independent ms | WAL independent ms |
|---:|---:|---:|---:|---:|
| 2 | 180.546 | 233.976 | 169.293 | 208.903 |
| 4 | 331.350 | 235.766 | 186.581 | 231.053 |
| 8 | 732.938 | 635.048 | 233.002 | 302.605 |

34 databases / 56 workers / 68 before-after snapshots across 12 groups. At eight independent DBs, 800k records in 233/303 ms, ~3.43M/~2.64M rows/s aggregate. One observation only. Shared file groups perform 100k total useful migrated rows, so not an equal-work speedup comparison. Serial benchmarks use default VFS, races use unix; no causal isolation of VFS. No SLA.

## Reproduce

Run `MM_PROFILE=full bash scripts/gate.sh` with documented dependency settings, on an otherwise idle machine. Use exact source ID, binary hashes, raw JSON and phase results. New archive results take precedence only for the matching new commit/profile; preserve historical evidence. Original private evidence archive hashes: atomicity 23bcf15346791b9cd93c7447ae9ce3a2f5ba74c9ac0493c800a59904d65381f4, crash e03898685ca4f575f32df4400df97766edf76635b6e9dd36e53680b0a76ed98c, partial full 292a7411de6c5ed7501f05bc96cac6802c6018a589b8cd3efc5b3d236c2c2dfc, race 0a7dab9f762ea904fe55bc12536417fa5e86e31a8106933f612e40ab8784f286. Hashes provide internal audit correlation; the original archives are not redistributed. Publish only reviewed, sanitized new evidence.
