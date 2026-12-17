# MM-05 — Native physical database oracle

QUALIFIED for 01A transactional profiles in the recorded Linux/FPC scope (evidence below). The first conversion covers both 01A transactional profiles (DELETE/WAL): the existing real fixture executable, four normal actions, five independent SQL snapshots, explicit gate mutation, full rollback comparison, ledger/checksum, commit and replay. No production source changes. The independent SQL oracle links system libsqlite3 directly and uses FPC fpjson, not the migration adapter or ORM; each snapshot runs in a new process. Static fixture hash vectors were independently computed from the exact published Python framing protocol. A reference Python snapshot can optionally run against the same physical DB after each native snapshot (ten comparisons). Native-only mode does not invoke Python. Crash-first-reopen, sixteen SIGKILL cases, cross-engine reference compatibility, stress, and preflight checks remain in the existing Python gate until converted and qualified. The existing default build/gate remains unchanged; oracle is an explicit build target. Tests require FPC 3.2.5, Linux x86_64, system SQLite development linker library and FPC FCL JSON units. Use dynamic SQLite and compare source IDs. No unqualified adoption or deletion of Python. All evidence must remain under build/evidence/.


## Recorded qualification — 17 December 2026

Archive MM05-20261217T214815Z-SNFkxFlD-analysis.tar.xz, SHA-256 3a09a9a35b8abbd09add161273e2f5c360a739f67b1a6509e479cad9ef62232b. Checksum, XZ decoding and all 221 regular file payloads read; 54/54 HeapTrc reports show zero unfreed blocks and matching allocated/freed block and byte counts. All six profile/journal snapshot sequences independently checked for rollback, gate-only mutation, commit, replay, integrity and foreign keys. All ten Pascal/Python snapshots on the same fixtures exactly equal as parsed JSON. Recorded gate PASS.

Migration Manager 32067e5ccfb8f385fdfa0d0f9e9e5c28edccb784; downstream mORMot2 fb7f175d1e6ad398e6a66dda417a6ceef5a192c9. FPC 3.2.5 x86_64 Linux, Python 3.14.10, SQLite 3.54.1 same source ID in native and Python oracle: 2026-10-16 14:45:20 555e07ef33f69a0957d24d8e555b702464a131d6f1607f4c3c1e4551e8e6alt1. Reported fixture binary SHA-256 dfaa0e99363807d3ae1ad22b018b7477d9917b1ed456e0ad42673f775b54640f; oracle e0c40bd784d90bf60f8935d5412c87d9133054438c12234827fd7e155a399394. Executables absent from archive; not independently rehashed.

| Phase | Wall ms | Assertions |
|---|---:|---:|
| Build tests | 6563 | — |
| Build oracle | 6025 | — |
| Existing native suite | 167 | 113/113 |
| Parity (10 snapshots) | 958 | 404/404 |
| Native-only oracle | 291 | 344/344 |
| Python normal-only oracle | 834 | not instrumented |

Native-only vs Python normal-only observed speedup 2.866x, wall reduction 65.1%. Single sequential measurement per profile including PTY/startup/logging; same fixture binary and SQLite source ID, same two transactional scenarios, native oracle built with HeapTrc; not a statistical benchmark or general language comparison. 861 successful Pascal assertion executions including overlapping checks, not unique requirements. Native suite internal 35.87 ms, native oracle 269.64 ms.

Decision: advance to native crash/recovery and compatibility coverage; retain Python until all original responsibilities are qualified. No production code change, no default gate replacement, no merge to dev/main or production dependency promotion in this evidence update. All archives stay in build/evidence/.
